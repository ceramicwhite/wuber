-- Module: Net.Provider
-- Purpose: WuberAPI, the public API for driver addons.
-- API: WuberAPI, W.API, WuberAPI.version, WuberAPI.Driving, WuberAPI.SetDriver,
--   WuberAPI.Accept, WuberAPI.Decline, WuberAPI.Status, WuberAPI.Beacon, WuberAPI.Drivers,
--   WuberAPI.IsOnNetwork, WuberAPI.Queue
-- Internals: (none)
-- Uses: Net.Base
-- Later: (none)
-- Events: listens (none); fires PROVIDER, PROVIDER_ACCEPT, PROVIDER_STAGE
-- Standalone: no
-- Test: tests/net/provider_test.lua
-- From: Net.lua 4665-4745 (Wuber 2.2.1)
--
---------------------------------------------------------------------------
-- WuberAPI: for driver addons
---------------------------------------------------------------------------

-- Wraps fn so a call from another addon never raises an error (it returns nil instead).
local _, W = ...
local Mod = W.Module("Net.Provider", { "Net.Base" })
local BaseMod = W.Mod("Net.Base")
local copy = BaseMod.copy

local function guarded(where, fn)
	return function(...)
		local res = { pcall(fn, ...) }
		if not res[1] then
			W.Error("WuberAPI." .. where, res[2])
			return nil
		end
		return unpack(res, 2, table.maxn(res))
	end
end

WuberAPI = {}
W.API = WuberAPI

-- The API's version: 2 adds WuberAPI.Queue and the beacon's badge and queue keys; 3 adds
-- WuberAPI.Driving(); 4 adds WuberAPI.Accept's noCharge.
WuberAPI.version = 4

-- Who drives for this client: "provider" (another addon), "engine" (Wuber's own) or nil.
WuberAPI.Driving = guarded("Driving", function()
	if type(W.provider) == "table" then return "provider" end
	if type(W.engine) == "table" then return "engine" end
	return nil
end)

-- Sets the driver addon (nil removes it). provider = { name, beacon() -> beacon table with
-- named keys or nil, onRequest(ride), onCancel(rideId, buyer), onRating(rideId, buyer,
-- stars) }. ride = { id, buyer (the address to whisper/invite), name, buyerKey, dest,
-- price, at }. While set, Wuber's own driver mode stays off. Fires "PROVIDER".
-- Returns true, or false for something that is not a table.
WuberAPI.SetDriver = guarded("SetDriver", function(provider)
	if provider ~= nil and type(provider) ~= "table" then return false end
	W.provider = provider
	W.Fire("PROVIDER", provider)
	return true
end)

-- The ride W.incoming holds for this id (and buyer, when given).
local function incoming(id, buyer)
	local key = buyer and W.Key(buyer)
	for _, r in ipairs(W.incoming) do
		if r.id == id and (not key or r.buyerKey == key) then return r end
	end
end

-- Accepts a ride: whispers A (price, eta) to the buyer. eta: seconds until the invite. noCharge (API version 4): the ride
-- is free; price is ignored and the buyer is shown nothing to pay (a buyer's Wuber older than 2.7.0 shows the lowest fare).
WuberAPI.Accept = guarded("Accept", function(id, buyer, eta, price, noCharge)
	noCharge = noCharge == true
	if noCharge then price = 0 end
	local r = incoming(id, buyer)
	local sent = W.AcceptRequest(id, eta, buyer, price, nil, noCharge or nil)
	if sent and r then
		-- a raincheck they hold would still leave them a fare to pay: only a gift clears that
		if noCharge and r.voucher then W.SendGift(id, buyer) end
		W.Fire("PROVIDER_ACCEPT", r, noCharge and 0 or r.price)
	end
	return sent
end)

-- Declines a ride: whispers N to the buyer (reason busy, full, closed, blocked, price, helper, crew, hold).
WuberAPI.Decline = guarded("Decline", function(id, buyer, reason)
	return W.DeclineRequest(id, reason, buyer)
end)

-- Tells the buyer how the ride is going (stage invited, summoning, portal, arrived, paid,
-- done; "waiting" is taken as portal).
WuberAPI.Status = guarded("Status", function(id, buyer, stage)
	W.Fire("PROVIDER_STAGE", id, stage)
	return W.SendStage(id, stage, buyer)
end)

-- Sends a beacon now (after a change of price, place, state...); at most one per 5 s.
WuberAPI.Beacon = guarded("Beacon", function()
	return W.SendBeacon()
end)

-- A copy of the driver list, sorted by price then name.
WuberAPI.Drivers = guarded("Drivers", function()
	local out = {}
	for i, d in ipairs(W.DriversSorted()) do out[i] = copy(d) end
	if W.RINGS_ON then out = W.Mod("Net.RingRider").noTold(out) end -- rings
	return out
end)

-- Whether this client is in the network's channel.
WuberAPI.IsOnNetwork = guarded("IsOnNetwork", function()
	return W.OnNetwork()
end)

-- Tells the buyer their place in the queue (position 1 = next, eta seconds): whispers P,
-- only when the position changed since the last for that ride. (API version 2.)
WuberAPI.Queue = guarded("Queue", function(id, buyer, position, eta)
	return W.SendQueue(id, position, eta, buyer)
end)
