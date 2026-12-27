-- Module: Drive.ProviderStats
-- Purpose: the driver's figures while another addon drives (WuberAPI.SetDriver). Wuber counts them itself, never from the
--   other addon's word: summon time and verified summons from the rider's own arrival report (kind L) on a ride that was
--   accepted through WuberAPI.Accept and had a summon started (WuberAPI.Status), GLOW UP from the money a completed trade
--   with that rider brought over the fare. Net.Beacons puts the figures in the beacon.
-- API: (none)
-- Internals: Mod.rides (accepted rides in memory), Mod.reset (tests)
-- Uses: (none)
-- Later: Drive.Rank (DR.CountSummon), Drive.Log (DR.AddSummon), Drive.Glow (DR.GlowRide) (through the DR table at run time)
-- Events: listens Listen PROVIDER_ACCEPT, Listen PROVIDER_STAGE, Listen PROVIDER_LANDED, On TRADE_SHOW, On
--   TRADE_ACCEPT_UPDATE, On UI_INFO_MESSAGE, On TRADE_CLOSED; fires (none)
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
	for id, ride in pairs(rides) do
		if W.Now() - ride.asked > KEEP_SECS then rides[id] = nil end
	end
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
	for _, other in pairs(rides) do
		if not other.landed then alone = false end
	end
	rides[r.id] = { id = r.id, key = r.buyerKey, asked = r.at or W.Now(), alone = alone, fare = fare, paid = 0 }
end)

W.Listen("PROVIDER_STAGE", function(id, stage)
	local ride = rides[id]
	if not ride then return end
	if stage == "summoning" or stage == "portal" or stage == "waiting" then
		ride.cast = ride.cast or W.Now()
	elseif stage == "failed" then
		ride.cast = nil
	end
end)

W.Listen("PROVIDER_LANDED", function(key, id)
	local ride = rides[id]
	if not ride or ride.landed or ride.key ~= key or not ride.cast then return end
	ride.landed = true
	call("CountSummon", key, id)
	if ride.alone then
		local t = W.Now()
		call("AddSummon", t - ride.asked, t - ride.cast)
	end
end)

---------------------------------------------------------------------------
-- Tips: what a completed trade with the rider brought
---------------------------------------------------------------------------

local function money()
	return type(GetMoney) == "function" and W.Num(GetMoney()) or nil
end

local function settle(t)
	if trade ~= t then return end
	trade = nil
	local now = money()
	if not (t.complete and t.before and now) then return end
	local got = now - t.before
	if got <= 0 then return end
	local ride = t.ride
	ride.paid = ride.paid + got
	call("GlowRide", ride.key, ride.id, ride.paid - ride.fare, ride.fare)
end

W.On("TRADE_SHOW", function()
	if trade and trade.closed then settle(trade) end
	trade = nil
	if type(W.provider) ~= "table" then return end
	local who = W.Str(W.UnitName("npc"))
	local key = who and W.Key(who)
	if not key then return end
	local mine
	for _, ride in pairs(rides) do
		if ride.key == key and (not mine or ride.asked > mine.asked) then mine = ride end
	end
	local before = mine and money()
	if before then trade = { ride = mine, before = before } end
end)

-- (the last to accept sees (1, 1); the first sees only the game's own line)
W.On("TRADE_ACCEPT_UPDATE", function(mine, theirs)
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
