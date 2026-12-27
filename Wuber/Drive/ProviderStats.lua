-- Module: Drive.ProviderStats
-- Purpose: the driver's figures while another addon drives (WuberAPI.SetDriver). Wuber counts them itself, never from the
--   other addon's word. A ride counts when it was accepted through WuberAPI.Accept, a summon was started for it
--   (WuberAPI.Status), the rider's own app reports the arrival (kind L) and this window then sees the rider beside it, who
--   was not there when the summon started. That gives the summon time and the verified summon; the money completed trades
--   with that rider brought over the fare gives GLOW UP. Net.Beacons puts the figures in the beacon.
-- API: (none)
-- Internals: Mod.rides (accepted rides in memory), Mod.reset (tests)
-- Uses: (none)
-- Later: Drive.Rank (DR.CountSummon), Drive.Log (DR.AddSummon), Drive.Glow (DR.GlowRide) (through the DR table at run time)
-- Events: listens Listen PROVIDER_ACCEPT, Listen PROVIDER_STAGE, Listen PROVIDER_LANDED, On TRADE_SHOW, On
--   TRADE_MONEY_CHANGED, On TRADE_PLAYER_ITEM_CHANGED, On TRADE_ACCEPT_UPDATE, On UI_INFO_MESSAGE, On TRADE_CLOSED; fires (none)
-- Standalone: no
-- Test: tests/drive/provider_stats_test.lua
-- From: new
--
local _, W = ...
local Mod = W.Module("Drive.ProviderStats", {})
W.Drive = W.Drive or {}
local DR = W.Drive

-- A ride is forgotten this long after it was accepted (a /reload forgets them all: that ride counts nothing).
local KEEP_SECS = 1800
-- Money from the rider counts towards a ride until this long after its arrival; later it is some other sale.
local TIP_SECS = 300
-- How long after the arrival report to keep looking for the rider beside us (they may still be loading in).
local LOOK_SECS = { 0, 3, 8, 20 }
-- After the trade window closes, how long for the completed line and the purse to follow.
local SETTLE_SECS = 2

local rides = {} -- ride id -> { id, key, asked, alone, fare, paid, cast, landed }
local trade -- the open (or just closed) trade with the rider of one of them: { ride, before, complete }
Mod.rides = rides

function Mod.reset()
	for id in pairs(rides) do rides[id] = nil end
	trade = nil
end

local function call(name, ...)
	local fn = DR[name]
	if type(fn) == "function" then W.Safe("provider stats " .. name, fn, ...) end
end

local function prune()
	local t = W.Now()
	for id, ride in pairs(rides) do
		if t - ride.asked > KEEP_SECS or (ride.landed and t - ride.landed > TIP_SECS) then rides[id] = nil end
	end
end

-- Still on the books: cancelled and declined rides leave W.incoming.
local function waiting(id)
	for _, r in ipairs(W.incoming) do
		if r.id == id then return true end
	end
	return false
end

-- Is this group member standing where we can see them?
local function beside(key)
	if type(UnitIsVisible) ~= "function" then return false end
	for prefix, n in pairs({ party = 4, raid = 40 }) do
		for i = 1, n do
			local name = W.UnitName(prefix .. i)
			if name and W.Key(name) == key then
				local ok, v = pcall(UnitIsVisible, prefix .. i)
				return ok and W.Plain(v) == true
			end
		end
	end
	return false
end

W.Listen("PROVIDER_ACCEPT", function(r, fare)
	if type(W.provider) ~= "table" or not r.buyerKey then return end
	prune()
	local ride = rides[r.id]
	if ride and ride.key == r.buyerKey then
		ride.fare = fare -- (accepted again: a lower fare)
		return
	end
	-- the time is only counted for a summon nothing else was waiting on, as Wuber's own driving counts it
	local alone = true
	for id, other in pairs(rides) do
		if not other.arrived and waiting(id) then alone = false end
	end
	rides[r.id] = { id = r.id, key = r.buyerKey, asked = r.at or W.Now(), alone = alone, fare = fare, paid = 0 }
end)

-- What came over the fare, once the ride is a verified one.
local function glow(ride)
	if ride.landed and ride.paid > ride.fare then call("GlowRide", ride.key, ride.id, ride.paid - ride.fare, ride.fare) end
end

W.Listen("PROVIDER_STAGE", function(id, stage)
	local ride = rides[id]
	if not ride then return end
	-- a ride that leaves W.incoming with none of these was cancelled or declined
	if stage == "arrived" or stage == "paid" or stage == "done" then ride.over = true end
	if ride.landed then return end
	if stage == "summoning" or stage == "portal" or stage == "waiting" then
		if not ride.cast then
			ride.cast = W.Now()
			ride.here = beside(ride.key) -- already beside us: nobody is being summoned
		end
	elseif stage == "failed" then
		ride.cast = nil
	end
end)

local function look(ride, i)
	if rides[ride.id] ~= ride or ride.landed then return end
	if not beside(ride.key) then
		local wait = LOOK_SECS[i + 1]
		if wait then W.After(wait - LOOK_SECS[i], function() look(ride, i + 1) end) end
		return
	end
	ride.landed = ride.arrived
	call("CountSummon", ride.key, ride.id)
	if ride.alone then call("AddSummon", ride.arrived - ride.asked, ride.arrived - ride.cast) end
	glow(ride)
end

W.Listen("PROVIDER_LANDED", function(key, id)
	prune()
	local ride = rides[id]
	if not ride or ride.arrived or ride.key ~= key or not ride.cast or ride.here then return end
	ride.arrived = W.Now()
	look(ride, 1)
end)

---------------------------------------------------------------------------
-- Tips: what a completed trade with the rider brought
---------------------------------------------------------------------------

local function money()
	return type(GetMoney) == "function" and W.Num(GetMoney()) or nil
end

-- Do we put items into this trade? Then the money is for them.
local function giving()
	if type(GetTradePlayerItemInfo) ~= "function" then return false end
	for slot = 1, 6 do
		local ok, name = pcall(GetTradePlayerItemInfo, slot)
		if ok and W.Str(name) then return true end
	end
	return false
end

-- The money goes to their rides still owing, oldest first; what is left over tips the last one.
local function settle(t)
	if trade ~= t then return end
	trade = nil
	local now = money()
	if not (t.complete and t.before and now) or t.giving then return end
	local got = now - t.before
	if t.offered then got = math.min(got, t.offered) end
	if got <= 0 then return end
	local list = t.rides
	for i, ride in ipairs(list) do
		local part = i == #list and got or math.min(got, math.max(0, ride.fare - ride.paid))
		ride.paid, got = ride.paid + part, got - part
		glow(ride)
	end
end

local function noteOffer()
	if not trade or trade.closed then return end
	trade.giving = giving()
	if type(GetTargetTradeMoney) == "function" then
		local v = W.Num(GetTargetTradeMoney())
		if v and v > 0 then trade.offered = v end
	end
end

W.On("TRADE_SHOW", function()
	if trade and trade.closed then settle(trade) end
	trade = nil
	if type(W.provider) ~= "table" then return end
	prune()
	local who = W.Str(W.UnitName("npc"))
	local key = who and W.Key(who)
	if not key then return end
	local list = {}
	for _, ride in pairs(rides) do
		if ride.key == key and (ride.over or ride.arrived or waiting(ride.id)) then list[#list + 1] = ride end
	end
	table.sort(list, function(a, b) return a.asked < b.asked end)
	local before = list[1] and money()
	if before then trade = { rides = list, before = before } end
end)

-- (the last to accept sees (1, 1); the first sees only the game's own line)
W.On("TRADE_MONEY_CHANGED", noteOffer)
W.On("TRADE_PLAYER_ITEM_CHANGED", noteOffer)

W.On("TRADE_ACCEPT_UPDATE", function(mine, theirs)
	noteOffer()
	if trade and W.Num(mine) == 1 and W.Num(theirs) == 1 then trade.complete = true end
end)

W.On("UI_INFO_MESSAGE", function(a, b)
	if not trade then return end
	local message = W.Str(b) or (type(a) == "string" and W.Str(a)) or nil
	local done = rawget(_G, "ERR_TRADE_COMPLETE")
	if message and ((done and message == done) or message == "Trade complete.") then trade.complete = true end
end)

W.On("TRADE_CLOSED", function()
	local t = trade
	if not t or t.closed then return end -- (the game sends TRADE_CLOSED twice)
	t.closed = true
	W.After(SETTLE_SECS, function() settle(t) end)
end)
