-- With another addon driving (WuberAPI.SetDriver), Wuber counts the driver's summon time, verified summons and GLOW UP
-- itself (from what the rider's app reports and what arrives in a trade), and WuberAPI.Accept can say a ride is free.
-- Loaded by tests/run.lua with its helper table T.
local T = ...
local test, eq, ok = T.test, T.eq, T.ok

local FARE = 20000

-- A Warlock whose driving is done by another addon: it accepts each request, and the test calls Status as it goes.
local function setup(opts)
	opts = opts or {}
	local w = T.newWorld()
	local d = w:addClient(T.ANITA, { spot = "Ratchet", class = "WARLOCK", allowMissing = not T.HAVE_UI })
	local api = d.env.WuberAPI
	local asked = {}
	w:advance(1)
	api.SetDriver({
		name = "Stand-in",
		-- (it claims figures of its own: Wuber must not take them)
		beacon = function()
			return { dest = "Ratchet", price = FARE, state = "open", avgSummon = 11, rank = 999, glow = "X" }
		end,
		onRequest = function(ride)
			asked[#asked + 1] = ride
			api.Accept(ride.id, ride.buyer, 5, ride.price, opts.free)
		end,
	})
	local r = T.rider(w, T.TESTCHAR)
	T.settle(w, 20)
	return w, d, r, api, asked
end

local function summonRide(w, d, r, api, asked, opts)
	opts = opts or {}
	local before = #asked
	r.W.RequestRide("anita lift")
	w:advance(3)
	eq(#asked, before + 1, "the request reached the other addon")
	local ride = asked[#asked]
	w:invite(d, T.TESTCHAR)
	w:advance(5)
	if not opts.noSummon then api.Status(ride.id, ride.buyer, "summoning") end
	w:advance(15)
	w:move(T.TESTCHAR, "Ratchet")
	r.W.ride.summonAccepted = true
	r.W.CheckArrival()
	w:advance(2)
	return ride
end

local function reset(w, r)
	if r.W.RideActive() then r.W.EndRide() end
	r.W.ClearRide()
	w:leave(T.TESTCHAR)
	w:move(T.TESTCHAR, "Orgrimmar")
	w:advance(120)
end

local function pay(w, copper)
	local rider, driver = w:player(T.TESTCHAR), w:player(T.ANITA)
	rider.zone = driver.zone
	ok(w:openTrade(rider, driver), "trade opened")
	w:tradeMoney(rider, copper)
	w:tradeAccept(rider)
	w:tradeAccept(driver)
	w:advance(8)
end

test("provider stats: the beacon carries what Wuber counted, never what the other addon claims", function()
	local w, d, r, api, asked = setup()
	local b = d.W.DriverBeacon()
	eq(b.rank, nil, "no rank before a ride")
	eq(b.avgSummon, nil, "no time before three rides")
	eq(b.glow, nil, "no glow before a tip")
	summonRide(w, d, r, api, asked)
	eq(d.W.DriverBeacon().rank, 1, "one verified summon")
	for _ = 2, 3 do
		reset(w, r)
		local dayInfo = d.W.DayInfo -- the next day: one rider counts once a day
		d.W.DayInfo = function(at) -- stub: the real one reads the server's date; a day's wait in the fake game takes minutes
			local day, hour, wday = dayInfo(at)
			return day and day + 1, hour, wday
		end
		summonRide(w, d, r, api, asked)
	end
	b = d.W.DriverBeacon()
	eq(b.rank, 3)
	ok(b.avgSummon and b.avgSummon >= 20 and b.avgSummon <= 40, "request to arrival, whole seconds: " .. tostring(b.avgSummon))
	T.clean(w)
end)

test("provider stats: an arrival with no summon started counts nothing", function()
	local w, d, r, api, asked = setup()
	summonRide(w, d, r, api, asked, { noSummon = true })
	eq(d.W.DriverBeacon().rank, nil)
	T.clean(w)
end)

test("provider stats: a tip over the fare in a completed trade lights GLOW UP, the fare alone does not", function()
	local w, d, r, api, asked = setup()
	summonRide(w, d, r, api, asked)
	pay(w, FARE)
	eq(d.W.DriverBeacon().glow, nil, "the fare alone")
	pay(w, 10000)
	eq(d.W.DriverBeacon().glow, "1", "a tip of half the fare")
	T.clean(w)
end)

test("provider stats: WuberAPI.Accept with noCharge shows the rider nothing to pay", function()
	local w, d, r, api, asked = setup({ free = true })
	r.W.RequestRide("anita lift")
	w:advance(3)
	eq(d.env.WuberAPI.version, 4)
	eq(r.W.ride.price, 0, "a free ride")
	T.clean(w)
end)

local function quiet(w, d, what) eq(d.W.DriverBeacon().glow, nil, what) end

test("provider stats: an arrival only the other addon claims counts nothing", function()
	local w, d, r, api, asked = setup()
	r.W.RequestRide("anita lift")
	w:advance(3)
	local ride = asked[#asked]
	api.Status(ride.id, ride.buyer, "summoning")
	api.Status(ride.id, ride.buyer, "arrived") -- (never invited, still in Orgrimmar)
	w:advance(30)
	eq(d.W.Drive.RankCount(), 0)
	T.clean(w)
end)

test("provider stats: a cancelled ride takes no tip and does not stop later summon times", function()
	local w, d, r, api, asked = setup()
	r.W.RequestRide("anita lift")
	w:advance(3)
	r.W.CancelRide()
	w:advance(3)
	r.W.ClearRide()
	pay(w, 40000)
	quiet(w, d, "money from a rider who cancelled")
	w:move(T.TESTCHAR, "Orgrimmar")
	w:advance(30)
	summonRide(w, d, r, api, asked)
	eq(#(d.W.db.drive.summons or {}), 1, "the time was recorded")
	T.clean(w)
end)

test("provider stats: money long after the ride is not a tip", function()
	local w, d, r, api, asked = setup()
	summonRide(w, d, r, api, asked)
	pay(w, FARE)
	w:advance(600)
	pay(w, FARE)
	quiet(w, d, "a later sale to the same player")
	T.clean(w)
end)

test("provider stats: a cancelled ride takes none of the next ride's payment", function()
	local w, d, r, api, asked = setup()
	r.W.RequestRide("anita lift")
	w:advance(3)
	r.W.CancelRide()
	w:advance(3)
	r.W.ClearRide()
	w:move(T.TESTCHAR, "Orgrimmar")
	w:advance(30)
	summonRide(w, d, r, api, asked)
	pay(w, FARE + 10000)
	eq(d.W.DriverBeacon().glow, "1", "the tip on the ride that happened")
	T.clean(w)
end)
