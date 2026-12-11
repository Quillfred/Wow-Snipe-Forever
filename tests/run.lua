-- Run from the addon folder:  lua5.1 tests/run.lua
-- 1. Pricing maths.  2. The whole addon against a fake game client (scan, checks, Buy next).
local failures, passed = 0, 0
local function check(cond, name)
    if cond then
        passed = passed + 1
    else
        failures = failures + 1
        print("FAIL: " .. name)
    end
end
local function near(a, b, tol)
    return a and b and math.abs(a - b) <= (tol or 0.5)
end

local ns = {}
local function load(file)
    local chunk = assert(loadfile(file))
    chunk("ForeverSniper", ns)
end

-- 1. Pricing ---------------------------------------------------------------------------------
load("Pricing.lua")
local P = ns.Pricing
local S = { maxPct = 0.70, minProfit = 50000, maxSpend = 5000000, maxUnits = 20, maxCopies = 3, minDays = 3,
    staleDays = 2, maxSellerShare = 0.8, depositRate = 0.15, relists = 1, recheckAge = 8, quoteTolerance = 0.05,
    testCap = 50000, sound = 0 }

check(P.median({ 3, 1, 2 }) == 2 and P.median({ 4, 1, 3, 2 }) == 2.5 and P.median({}) == nil, "median")
check(P.weightedMedian({ 1, 100 }, { 3, 1 }) == 1 and P.weightedMedian({ 1, 100 }, { 1, 3 }) == 100, "weighted median")

local function rows(spec) -- { {price, count, owner}, ... }
    local t = {}
    for i, r in ipairs(spec) do
        t[i] = { u = r[1], c = r[2], o = r[3] }
    end
    return t
end

do -- even market: price is the cheap part
    local r = {}
    for i = 1, 20 do
        r[i] = { 100 + i, 1, "s" .. i }
    end
    local price, units, share = P.scanPrice(rows(r))
    check(units == 20, "scanPrice units")
    check(price >= 101 and price <= 106, "scanPrice takes the cheapest part: " .. tostring(price))
    check(near(share, 1 / 6, 0.01), "scanPrice seller share")
end
do -- one absurd listing among the cheap part is dropped as an outlier
    local r = { { 100, 5, "a" }, { 101, 5, "b" }, { 102, 5, "c" }, { 103, 5, "d" }, { 104, 5, "e" }, { 104, 5, "f" },
        { 104, 5, "g" }, { 9999999, 5, "x" } }
    local price = P.scanPrice(rows(r))
    check(price < 110, "scanPrice ignores a wall above the cheap part: " .. tostring(price))
end
do -- a single big stack can't stretch the window past 30%
    local price = P.scanPrice(rows({ { 50, 1000, "a" }, { 500, 1, "b" } }))
    check(price == 50, "scanPrice big stack")
end
do -- seller share: one seller owns the cheap part
    local _, _, share = P.scanPrice(rows({ { 10, 50, "w" }, { 11, 50, "w" }, { 30, 100, "z" } }))
    check(share == 1, "scanPrice one seller share")
end

local function day(prices, share)
    local s = {}
    for i = 1, #prices do
        s[i] = share or 0.2
    end
    return { p = prices, s = s }
end

do -- a sell-out wall of 9,999g for one day doesn't move the 14-day value
    local days = {}
    for d = 100, 112 do
        days[d] = day({ 10000, 10200, 9800 })
    end
    days[113] = day({ 99990000, 99990000 }, 1) -- today, only the wall left
    local m = P.marketValue(days, 113)
    check(m.value <= 10200 and m.value >= 9800, "market value ignores a one-day wall: " .. m.value)
    check(m.days == 14 and m.scans == 41 and m.lastDay == 113, "market value counts")
end
do -- recent days weigh more: a price change shows after enough recent days
    local days = {}
    for d = 100, 107 do
        days[d] = day({ 10000 })
    end
    for d = 108, 113 do
        days[d] = day({ 20000 })
    end
    check(P.marketValue(days, 113).value == 20000, "recency weighting")
    check(P.marketValue({ [80] = day({ 5 }) }, 113) == nil, "data older than 14 days ignored")
end
do -- trust rules
    local m = { value = 1, days = 2, lastDay = 10, share = 0.2 }
    check(P.marketProblem(m, 10, S) == "building market data", "too few days")
    m.days = 5
    check(P.marketProblem(m, 13, S) == "stale data", "stale")
    check(P.marketProblem(m, 11, S) == nil, "trusted")
    m.share = 0.9
    check(P.marketProblem(m, 11, S) == "one seller makes the market", "one seller")
end
do -- profit: 5% cut and lost deposit
    -- market 100g, vendor 1g: worth = 95g - 15s deposit; limit = min(70g, worth - 1c)
    local limit, reason, worth = P.buyLimit(1000000, 10000, S)
    check(worth == 950000 - 1500, "worth after cut and deposit: " .. tostring(worth))
    check(limit == 700000 and reason == "market", "limit is 70% of market")
    -- maxPct 0.99: the cut and deposit bind instead
    local s2 = setmetatable({ maxPct = 0.95 }, { __index = S })
    check(P.buyLimit(1000000, 10000, s2) == 950000 - 1500 - 1, "limit never above value after costs")
    -- no market: only vendor deals
    local l2, r2, w2 = P.buyLimit(nil, 5000, S)
    check(l2 == 4999 and r2 == "vendor" and w2 == 5000, "vendor deal")
    check(P.buyLimit(nil, 0, S) == nil, "no value, no deal")
    check(P.profit(948500, 2, 1000000) == 897000, "profit")
end
do -- random suffix from links, and price keys
    check(P.suffixOf("|cnIQ2:|Hitem:7919::::::-24:12345:60:::::|h[x]|h|r") == -24, "suffix from a Forever link")
    check(P.suffixOf("|cff1eff00|Hitem:7919:0:0:0:0:0:1017:0:60|h[x]|h|r") == 1017, "suffix with zero fields")
    check(P.suffixOf("item:7919::::::::") == 0 and P.suffixOf(nil) == 0, "no suffix")
    check(P.validKey(5) and P.validKey("5:-24") and P.validKey("5:of the Eagle") and not P.validKey("5:")
        and not P.validKey("x:5") and not P.validKey(0) and not P.validKey(1.5), "valid price keys")
    local S2 = setmetatable({ vendorMinProfit = 1000, deMinProfit = 2000 }, { __index = S })
    check(P.minProfit("vendor", S2) == 1000 and P.minProfit("disenchant", S2) == 2000 and P.minProfit("market", S2) == 50000,
        "minimum profit per deal type")
end
do -- quantile and the early price rules
    check(P.quantile({ 5, 1, 4, 2, 3, 6, 7, 8 }, 0.25) == 2 and P.quantile({}, 0.5) == nil, "quantile")
    local s2 = setmetatable({ deMinScans = 8 }, { __index = S })
    local m = { low = 100, recentScans = 8, lastDay = 10, share = 0.2 }
    check(P.earlyPrice(m, 10, s2) == 100, "early price")
    m.recentScans = 7
    check(P.earlyPrice(m, 10, s2) == nil, "early price needs enough scans")
    m.recentScans, m.share = 8, 0.9
    check(P.earlyPrice(m, 10, s2) == nil, "early price: one seller")
    m.share = 0.2
    check(P.earlyPrice(m, 13, s2) == nil, "early price: stale")
end
do -- commodity picking respects limit, own listings, units, spend and money
    local r = { { u = 100, c = 5 }, { u = 110, c = 5, own = true }, { u = 120, c = 50 }, { u = 900, c = 5 } }
    local q, t = P.pickCommodity(r, 150, 20, 1e9, 1e9)
    check(q == 20 and t == 5 * 100 + 15 * 120, "commodity units cap")
    q, t = P.pickCommodity(r, 150, 100, 1e9, 1e9)
    check(q == 55 and t == 500 + 50 * 120, "commodity limit stops at 900")
    q, t = P.pickCommodity(r, 150, 100, 1000, 1e9)
    check(q == 9 and t == 500 + 4 * 120, "commodity spend cap")
    q = P.pickCommodity(r, 150, 100, 1e9, 99)
    check(q == 0, "commodity money cap")
end
do -- quote check
    check(P.quoteOk(1000000, 1040000, 100000, 20, S), "quote within 5%")
    check(not P.quoteOk(1000000, 1060000, 100000, 20, S), "quote above 5%")
    check(not P.quoteOk(1000000, 1000000, 52000, 20, S), "quote leaves too little profit")
    check(not P.quoteOk(1000000, 0 / 0, 100000, 20, S), "quote NaN")
end
do -- saved data cleaning
    local clean, bad = P.cleanDays({ [10] = { p = { 5, -1, 0 / 0, 7 }, s = { 0.1, 0.1, 0.1, 2 } }, [11] = "x",
        [-1] = { p = {}, s = {} } }, 12)
    check(clean and #clean[10].p == 1 and clean[10].p[1] == 5, "clean keeps good numbers")
    check(bad == 4, "clean counts bad entries: " .. tostring(bad))
    check(P.cleanDays("junk", 12) == nil, "clean rejects junk")
end

do -- disenchant value: chance x average count x material price; unpriced outcomes
    local loot = { { 1, 0.75, 1, 2 }, { 2, 0.2, 1, 2 }, { 3, 0.05, 1, 1 } }
    local prices = { [1] = 100, [2] = 500 }
    check(P.deValue(loot, function(i) return prices[i] end) == 262, "disenchant value")
    prices[2] = nil
    check(P.deValue(loot, function(i) return prices[i] end) == nil, "disenchant value needs 90% priced")
    check(P.deValue(nil, function() end) == nil, "no loot, no value")
    -- the main material: most value; units per item over all its outcomes
    local loot2 = { { 1, 0.75, 1, 2 }, { 2, 0.2, 1, 2 }, { 1, 0.05, 3, 3 } }
    local mat, per = P.deMain(loot2, function(i) return ({ [1] = 100, [2] = 300 })[i] end)
    check(mat == 1 and math.abs(per - (0.75 * 1.5 + 0.05 * 3)) < 1e-9, "disenchant main material and units per item")
    mat = P.deMain(loot2, function(i) return ({ [1] = 100, [2] = 5000 })[i] end)
    check(mat == 2, "main material follows value, not count")
    check(P.deMain(loot2, function() end) == nil, "no priced material, no main")
    -- room: sales in the days, less recent buys, in items
    local room, full = P.deRoom(10, 2, 6, 2)
    check(room == 7 and full == 10, "disenchant room: (10/day x 2 days - 6) / 2 per item")
    check(P.deRoom(nil, 2, 0, 2) == nil, "no sale speed: no cap")
    check(P.deRoom(1, 2, 6, 2) < 1, "room used up")
    local s3 = setmetatable({ dePct = 0.85 }, { __index = S })
    local l, r, w = P.buyLimit(nil, 100, s3, 10000)
    check(l == 8500 and r == "disenchant" and w == 10000, "disenchant deal limit")
    check(select(2, P.buyLimit(1000000, 100, s3, 10000)) == "market", "market beats a smaller disenchant value")
end
do -- sale speed
    local days = { [10] = { p = { 100 }, s = { 0.1 }, sold = 6, secs = 10800 }, [11] = { p = { 100 }, s = { 0.1 }, sold = 2, secs = 10800 } }
    check(P.marketValue(days, 11).rate == 8 / 21600 * 86400, "sale rate per day")
    check(P.marketValue({ [11] = { p = { 100 }, s = { 0.1 }, sold = 2, secs = 3600 } }, 11).rate == nil,
        "rate needs 6 hours watched (2 gone in 1 hour is not 48 a day)")
    check(P.marketValue({ [11] = { p = { 100 }, s = { 0.1 }, sold = 2, secs = 3600 } }, 11).watched == 3600,
        "watched time kept for /snipe price")
    check(P.marketValue({ [2] = { p = { 100 }, s = { 0.1 }, sold = 5, secs = 9000 }, [11] = { p = { 100 }, s = { 0.1 } } }, 11).rate == nil,
        "sales older than 7 days ignored")
    -- 0.2.60: sales by seller. A snapshot keeps the cheap listings with their sellers and each
    -- seller's total units; a unit counts as sold only as far as its seller's total fell.
    local function R(t) local o = {} for i, x in ipairs(t) do o[i] = { u = x[1], c = x[2], o = x[3] } end return o end
    local function snapOf(rows, level)
        local lv, sl, tt = P.snapLevels(R(rows), level)
        return { levels = lv, sellers = sl, totals = tt }
    end
    local sn = snapOf({ { 10, 3, "a" }, { 12, 2, "b" }, { 20, 9, "a" } }, 12)
    check(table.concat(sn.levels, ",") == "10,3,1,12,2,2" and table.concat(sn.sellers, ",") == "a,b"
        and table.concat(sn.totals, ",") == "12,2", "snapshot: cheap listings with sellers, and each seller's total")
    local sold, gp, gn = P.salesBetween(sn, R({ { 10, 1, "a" }, { 20, 9, "a" } }))
    check(sold == 4 and gp == 10 and gn == 4, "2 of a's and b's 2 gone, totals fell: 4 sold, median 10")
    sold = P.salesBetween(sn, R({ { 11, 3, "a" }, { 12, 2, "b" }, { 20, 9, "a" } }))
    check(sold == 0, "a reposted cheaper (same total): no sale")
    sold = P.salesBetween(sn, R({ { 15, 3, "a" }, { 12, 2, "b" }, { 20, 9, "a" } }))
    check(sold == 0, "a reposted dearer, above the cheap level (same total): no sale")
    sold, gp = P.salesBetween(sn, R({ { 9, 2, "c" }, { 12, 2, "b" }, { 20, 9, "a" } }))
    check(sold == 3 and gp == 10, "another seller undercuts, a's 3 cheap gone: 3 sold")
    sold = P.salesBetween(sn, R({ { 12, 2, "b" }, { 20, 9, "a" }, { 25, 3, "a" } }))
    check(sold == 0, "a's cheap units gone but a still lists as many (repost): no sale")
    sold, gp = P.salesBetween(sn, R({ { 12, 2, "b" }, { 20, 9, "a" }, { 25, 2, "a" } }))
    check(sold == 1 and gp == 10, "a's total fell by 1: only 1 of its 3 cheap ones sold")
    sold = P.salesBetween(sn, R({}))
    check(sold == 5, "all gone: every cheap unit sold")
    sold = P.salesBetween(sn, R({ { 10, 3, "a" }, { 12, 2, "b" }, { 20, 8, "a" } }))
    check(sold == 0, "a sold a dear one, its cheap ones still listed: no cheap sale")
    check(table.concat(snapOf({ { 10, 1, "a" }, { 10, 2, "a" } }, 10).levels, ",") == "10,3,1",
        "snapshot: one seller's listings at one price kept as one")
    check(P.salesBetween({ levels = { 10, 3 } }, {}) == nil, "an older snapshot without sellers: no count")
    local same = snapOf({ { 10, 1, "a" }, { 10, 1, "b" }, { 10, 1, "a" } }, 10)
    check(P.salesBetween(same, R({ { 10, 1, "a" }, { 10, 1, "b" } })) == 1, "the same price twice for one seller: no double count")
    local many = {}
    for i = 1, 10 do many[i] = { i, 1, "s" .. i } end
    check(#snapOf(many, 100).levels == 3 * P.SNAP_ROWS, "snapshot: at most SNAP_ROWS listings kept")
    check(snapOf({ { 10, 1 } }, 10).sellers[1] == "", "an unknown seller is kept as one")
    -- 0.2.63: flips. A seller with none of it at the last look lists it, above the cheapest unit
    -- gone: another reseller bought those units, no end buyer
    local _, _, _, set = P.snapLevels(R({ { 10, 3, "a" }, { 12, 2, "b" }, { 20, 9, "a" }, { 30, 1, "d" }, { 31, 1 } }), 12)
    check(set == "\1a\1b\1d\1", "every seller of it, once each, unknown ones left out")
    check(select(4, P.snapLevels(R({ { 10, 1 } }), 10)) == nil, "no known seller: no seller list")
    local flipSnap = snapOf({ { 10, 3, "a" }, { 12, 2, "b" }, { 20, 9, "a" } }, 12)
    local before = "\1a\1b\1d\1"
    local s0, p0, n0, f0, to0, from0 = P.salesBetween(flipSnap, R({ { 12, 2, "b" }, { 15, 1, "e" }, { 20, 9, "a" } }), before)
    check(s0 == 2 and f0 == 1 and to0 == 15 and from0 == 10 and p0 == 10 and n0 == 2,
        "a's 3 gone, a new seller lists 1 at 15: 1 flip (the cheapest), 2 sold")
    local s1 = select(1, P.salesBetween(flipSnap, R({ { 12, 2, "b" }, { 15, 1, "e" }, { 20, 9, "a" } })))
    check(s1 == 3, "no list of the last look's sellers (after a reload): every unit gone is sold")
    local s2, _, _, f2 = P.salesBetween(flipSnap, R({ { 12, 2, "b" }, { 15, 1, "d" }, { 20, 9, "a" } }), before)
    check(s2 == 3 and f2 == 0, "a seller who already listed it (dearer) lists again: no flip")
    local s3, _, _, f3 = P.salesBetween(flipSnap, R({ { 9, 1, "e" }, { 12, 2, "b" }, { 20, 9, "a" } }), before)
    check(s3 == 3 and f3 == 0, "a new seller under the units gone: an undercut, no flip")
    local s4, _, _, f4 = P.salesBetween(flipSnap, R({ { 12, 2, "b" }, { 15, 1, "b" }, { 20, 9, "a" } }), before)
    check(s4 == 3 and f4 == 0, "a seller of the cheap listings lists more: no flip")
    local s5, p5, n5, f5, to5 = P.salesBetween(flipSnap, R({ { 12, 2, "b" }, { 13, 4, "f" }, { 14, 2, "e" }, { 20, 9, "a" } }), before)
    check(s5 == 0 and p5 == nil and n5 == nil and f5 == 3 and to5 == 13, "more relisted than went: all 3 flips, the lowest relist 13")
    local s6, _, _, f6 = P.salesBetween(flipSnap, R({ { 12, 2, "b" }, { 15, 1, "" }, { 20, 9, "a" } }), before)
    check(s6 == 3 and f6 == 0, "an unknown seller is no flip")
    local s7, _, _, f7 = P.salesBetween(flipSnap, R({ { 10, 1, "e" }, { 12, 2, "b" }, { 20, 9, "a" } }), before)
    check(s7 == 3 and f7 == 0, "a new seller at the very price that went: no flip")
    local medSnap = snapOf({ { 10, 2, "a" }, { 12, 1, "b" } }, 12)
    local s8, p8 = P.salesBetween(medSnap, R({ { 15, 2, "e" } }), "\1a\1b\1")
    check(s8 == 1 and p8 == 12, "flips take the cheapest units gone: the sold price is of the rest")
    -- 0.2.115: Medium time left (30 min to 2 h) may have run out when the looks are over 30 min apart
    local function tl(rows) -- { price, count, seller, "s"|"m" }
        local out = R(rows)
        for k, r in ipairs(rows) do
            if r[4] then out[k][r[4]] = r[2] end
        end
        return out
    end
    local mlv, msl, mtt, _, msh, mmd = P.snapLevels(tl({ { 10, 2, "a", "m" }, { 10, 1, "a", "s" }, { 12, 3, "b", "m" }, { 14, 1, "c" } }), 14)
    check(msh[1] == 1 and mmd[1] == 2 and mmd[4] == 3 and mmd[7] == nil,
        "snapshot: Medium units per entry, beside the Short ones")
    check(select(6, P.snapLevels(R({ { 10, 1, "a" } }), 10)) == nil, "no Medium unit: no medium map")
    local mSnap = { levels = mlv, sellers = msl, totals = mtt, short = msh, medium = mmd }
    local ms, _, _, _, _, _, me = P.salesBetween(mSnap, R({ { 14, 1, "c" } }), nil, 1801)
    check(ms == 0 and me == 6, "45 min apart: a's and b's Short and Medium units may have run out, none sold")
    ms, _, _, _, _, _, me = P.salesBetween(mSnap, R({ { 14, 1, "c" } }), nil, 1800)
    check(ms == 5 and me == 1, "30 min apart: Medium units had time left, gone means sold")
    ms = P.salesBetween(mSnap, R({ { 14, 1, "c" } }))
    check(ms == 5, "no gap given: Medium units counted as before")
    local m2 = snapOf({ { 10, 4, "a" } }, 10)
    m2.medium = { [1] = 1 }
    ms, _, _, _, _, _, me = P.salesBetween(m2, R({}), nil, 3600)
    check(ms == 3 and me == 1, "only the Medium units are taken as expired, the rest sold")
    m2.short, m2.medium = { [1] = 3 }, { [1] = 3 }
    ms, _, _, _, _, _, me = P.salesBetween(m2, R({ { 10, 2, "a" } }), nil, 3600)
    check(ms == 0 and me == 2, "Short first, then Medium, never more than went")
    local kept = { to = 5, from = 4, n = 1, at = 1000 }
    check(P.keepFlip(nil, kept, 1000 + 86399) == kept and P.keepFlip(nil, kept, 1000 + 86400) == nil
        and P.keepFlip("new", kept, 1000) == "new" and P.keepFlip(nil, nil, 1000) == nil, "a flip is kept a day")
    local wv = P.marketValue({ [11] = { p = { 100 }, s = { 0.1 }, sold = 2, secs = 30000, flips = 3 },
        [10] = { p = { 100 }, s = { 0.1 }, sold = 1, secs = 3000, flips = 1 } }, 11)
    check(wv.flips == 4 and wv.sold == 3 and wv.rate == 3 / 33000 * 86400, "flips summed apart: not in the sale speed")
    local cd = P.cleanDays({ [11] = { p = { 100 }, s = { 0.1 }, sold = 2, secs = 300, flips = 3 },
        [10] = { p = { 100 }, s = { 0.1 }, sold = 2, secs = 300, flips = "x" } }, 11)
    check(cd[11].flips == 3 and cd[10].flips == nil, "saved flips kept when sound, dropped when not")
    check(P.speedCap(2.4, 3) == 7 and P.speedCap(nil, 3) == 0, "speed cap")
    local clean, bad = P.cleanDays({ [10] = { p = {}, s = {}, sold = 3, secs = 100 }, [11] = { p = { 5 }, s = { 0.1 }, sold = -1 } }, 12)
    check(clean[10].sold == 3 and clean[11].sold == nil and bad == 1, "sales kept and checked in saved data")
end

-- 2. The addon against a fake client -----------------------------------------------------------
local clock, wall = 1000, 1700000000
local events, frames = {}, {}
local calls = {} -- protected calls: { name, args, inPress }
local inPress = false
local money = 100000000 -- 10,000g
local replicate = {} -- rows { id, count, buyout, owner }
local searchResults = {} -- itemID -> { commodity = rows } or { item = rows }
local items = {} -- itemID -> { name, vendor }

local function fire(event, ...)
    for _, f in ipairs(frames) do
        if f.events[event] and f.scripts.OnEvent then
            f.scripts.OnEvent(f, event, ...)
        end
    end
end
local frameStub
function frameStub()
    local f = { events = {}, scripts = {} }
    function f:RegisterEvent(e) self.events[e] = true end
    function f:SetScript(k, fn)
        -- the cursor's place, as the motion scripts say (a real frame answers from its position)
        if k == "OnEnter" and fn then
            self.scripts[k] = function(s, ...) s.over = true; return fn(s, ...) end
        elseif k == "OnLeave" and fn then
            self.scripts[k] = function(s, ...) s.over = false; return fn(s, ...) end
        else
            self.scripts[k] = fn
        end
    end
    function f:IsMouseOver() return self.over == true end
    function f:HookScript(k, fn) local h = rawget(self, "hooks") or {}; self.hooks = h; h[k] = fn end
    f.shown = true -- WoW frames start shown
    function f:Show() self.shown = true end
    function f:Hide() self.shown = false end
    function f:SetShown(on) self.shown = on and true or false end
    function f:IsShown() return self.shown end
    function f:SetNormalTexture(t) self.normalTexture = t end
    function f:SetPushedTexture(t) self.pushedTexture = t end
    function f:SetValue(v) self.value = v end
    function f:SetMinMaxValues(a, b) self.min, self.max = a, b end
    function f:SetEnabled(on) self.enabled = on and true or false end
    function f:GetFrameLevel() return 1 end
    function f:SetPoint(...) local p = rawget(self, "points") or {}; self.points = p; p[#p + 1] = { ... } end
    function f:CreateTexture() return frameStub() end -- its own, so showing one doesn't show the frame
    function f:CreateFontString() return frameStub() end
    setmetatable(f, { __index = function()
        return function() return f end
    end })
    frames[#frames + 1] = f
    return f
end
_G.CreateFrame = function() return frameStub() end
_G.UIParent = {}
_G.UISpecialFrames = {}
_G.tinsert = table.insert
_G.GetTime = function() return clock end
_G.time = function() return wall end
_G.GetServerTime = function() return wall end
_G.debugprofilestop = function() return os.clock() * 1000 end
_G.GetMoney = function() return money end
_G.GetRealmName = function() return "Test" end
_G.UnitFactionGroup = function() return "Horde" end
_G.PlaySound = function() end
_G.DEFAULT_CHAT_FRAME = { AddMessage = function(_, m) _G.lastChat = m end }
_G.SlashCmdList = {}
_G.date = os.date
_G.GetAddOnMetadata = function(_, field) return field == "Version" and "test" or nil end
_G.hooksecurefunc = function(t, name, fn)
    if type(t) == "string" then -- the global form: hooksecurefunc("Name", fn)
        t, name, fn = _G, t, name
    end
    local orig = t[name]
    t[name] = function(...)
        local r = orig(...)
        fn(...)
        return r
    end
end
local linkVendor = {} -- a link's own sell price, when it differs from its base item's
_G.GetItemInfo = function(id)
    if type(id) == "string" then -- a link: its item, with the link's own sell price if set
        local it = items[tonumber(id:match("item:(%d+)"))]
        if it and not it.unloaded and not linkVendor[id .. "|unloaded"] then
            return id:match("|h%[(.-)%]|h") or it.name, id, it.quality or 1, nil, it.reqLevel or 0, nil, nil, it.stack,
                nil, "icon", linkVendor[id] or it.vendor
        end
        return nil
    end
    local it = items[id]
    if it and not it.unloaded then
        return it.name, nil, it.quality or 1, nil, it.reqLevel or 0, nil, nil, it.stack, nil, "icon", it.vendor
    end
end
_G.GetItemInfoInstant = function(id)
    local it = items[id]
    return id, nil, nil, nil, nil, it and it.classID
end
_G.ERR_ITEM_NOT_FOUND = "Item not found."
_G.Enum = { AuctionHouseError = { NotEnoughMoney = 0, ItemNotFound = 4 }, AuctionHouseSortOrder = { Price = 0 }, AuctionHouseFilter = { PoorQuality = 1, CommonQuality = 2,
    UncommonQuality = 3, RareQuality = 4, EpicQuality = 5, LegendaryQuality = 6 } } -- no ArtifactQuality: skipped
local function protected(name)
    return function(...)
        calls[#calls + 1] = { name = name, args = { ... }, inPress = inPress }
    end
end
local pendingAnswers = {}
addedArgs, browseReads = true, 0 -- the ADDED event carries its rows; GetBrowseResults calls made
browseAll, browseShown = {}, 0 -- the whole-house browse list (rows of { itemKey, minPrice }), 2 per page
honourFilters = false -- true: the fake server applies browse quality and category filters
local browseQuery
local function browseList()
    if not honourFilters or not browseQuery then return browseAll end
    local F = Enum.AuctionHouseFilter
    local qOf = { [0] = F.PoorQuality, [1] = F.CommonQuality, [2] = F.UncommonQuality, [3] = F.RareQuality }
    local qs, cs, anyQ, anyC = {}, {}, false, false
    for _, f in ipairs(browseQuery.filters or {}) do qs[f], anyQ = true, true end
    for _, c in ipairs(browseQuery.itemClassFilters or {}) do cs[c.classID], anyC = true, true end
    local lo, hi = browseQuery.minLevel or 0, browseQuery.maxLevel or 999
    local out = {}
    for _, r in ipairs(browseAll) do
        local it = items[r.itemKey.itemID] or {}
        local req = it.reqLevel or 1
        if (not anyQ or qs[qOf[it.quality or 1]]) and (not anyC or cs[it.classID]) and req >= lo and req <= hi then
            out[#out + 1] = r
        end
    end
    return out
end
_G.C_AuctionHouse = {
    IsThrottledMessageSystemReady = function() return true end,
    ReplicateItems = function() calls[#calls + 1] = { name = "ReplicateItems" } end,
    GetNumReplicateItems = function() return #replicate end,
    GetReplicateItemLink = function(i)
        local r = replicate[i + 1]
        if not r or r.lazy == "never" or (r.lazy and not (items[r[1]] or {}).loaded) then return nil end
        return r[5]
    end,
    GetReplicateItemTimeLeft = function(i) -- a row's tl (0 = Short), else none known
        local r = replicate[i + 1]
        return r and r.tl
    end,
    GetReplicateItemInfo = function(i)
        local r = replicate[i + 1]
        if not r then return nil end
        return r.name or "n", nil, r[2], 2, true, 1, 0, 1, 1, r[3], 0, false, nil, r[4], nil, 0, r[1], true
    end,
    SendSearchQuery = function(key)
        calls[#calls + 1] = { name = "SendSearchQuery", args = { key } }
        pendingAnswers[#pendingAnswers + 1] = key
    end,
    HasFullBrowseResults = function()
        return _G.lastBrowse ~= "" or browseShown >= #browseList()
    end,
    RequestMoreBrowseResults = function()
        calls[#calls + 1] = { name = "RequestMoreBrowseResults" }
        browseShown = browseShown + 2
        pendingAnswers[#pendingAnswers + 1] = { browse = "", more = true }
    end,
    SendBrowseQuery = function(q)
        browseShown = 2
        if q.searchString == "" then browseQuery = q end
        calls[#calls + 1] = { name = "SendBrowseQuery", args = { q } }
        pendingAnswers[#pendingAnswers + 1] = { browse = q.searchString }
    end,
    GetBrowseResults = function()
        browseReads = browseReads + 1
        local out = {}
        if _G.lastBrowse == "" then
            local list = browseList()
            for i = 1, math.min(browseShown, #list) do
                out[i] = list[i]
            end
            return out
        end
        for id, it in pairs(items) do
            if it.name == _G.lastBrowse and it.gearLevel then
                out[#out + 1] = { itemKey = { itemID = id, itemLevel = it.gearLevel, itemSuffix = it.suffixKey or 0 } }
            end
        end
        return out
    end,
    GetItemKeyInfo = function(key)
        local it = items[key.itemID]
        if it and it.hiddenQ then return nil end -- not loaded yet
        return it and it.quality and { quality = it.quality } or nil
    end,
    GetNumCommoditySearchResults = function(id) return #(searchResults[id].commodity or {}) end,
    GetCommoditySearchResultInfo = function(id, i)
        local r = searchResults[id].commodity[i]
        return { unitPrice = r[1], quantity = r[2], auctionID = i }
    end,
    GetNumItemSearchResults = function(key)
        local it = items[key.itemID]
        if it.gearLevel and key.itemLevel ~= it.gearLevel then return 0 end
        return #(searchResults[key.itemID].item or {})
    end,
    GetItemSearchResultInfo = function(key, i)
        local r = searchResults[key.itemID].item[i]
        return { buyoutAmount = r[1], quantity = r[2], auctionID = r[3], itemLink = r[4], bidAmount = r.bid,
            containsOwnerItem = r.own }
    end,
    PlaceBid = protected("PlaceBid"),
    StartCommoditiesPurchase = protected("StartCommoditiesPurchase"),
    ConfirmCommoditiesPurchase = protected("ConfirmCommoditiesPurchase"),
    CancelCommoditiesPurchase = protected("CancelCommoditiesPurchase"),
}
-- The server answers each sent search on the next tick.
local function serverTick()
    local a = table.remove(pendingAnswers, 1)
    if not a then return end
    if not a.browse and items[a.itemID] and items[a.itemID].silent and (a.itemLevel or 0) == 0 then
        return -- this server never answers the plain key of this item
    end
    if a.browse then
        _G.lastBrowse = a.browse
        if a.more and addedArgs then
            -- the game's next page: AUCTION_HOUSE_BROWSE_RESULTS_ADDED with the rows it added
            local all = C_AuctionHouse.GetBrowseResults()
            local added = {}
            for i = browseShown - 1, #all do added[#added + 1] = all[i] end
            browseReads = browseReads - 1 -- that copy was the fake server's own, not the addon's
            fire("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", added)
        elseif a.more then
            fire("AUCTION_HOUSE_BROWSE_RESULTS_ADDED") -- a client without the added rows
        else
            fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
        end
    elseif not searchResults[a.itemID] then
        print("unexpected search for " .. tostring(a.itemID))
    elseif searchResults[a.itemID].commodity then
        fire("COMMODITY_SEARCH_RESULTS_UPDATED", a.itemID)
    else
        fire("ITEM_SEARCH_RESULTS_UPDATED", a)
    end
end
local timers = {}
_G.C_Timer = { After = function(secs, fn) timers[#timers + 1] = { at = clock + secs, fn = fn } end }
_G.C_Item = _G.C_Item or {}
C_Item.RequestLoadItemDataByID = function(id)
    if items[id] then items[id].hiddenQ, items[id].loaded = nil, true end
    fire("ITEM_DATA_LOAD_RESULT", id, items[id] ~= nil) -- the game answers every load
end
local function tick(n, dt)
    for _ = 1, n or 1 do
        clock = clock + (dt or 0.1)
        for i = #timers, 1, -1 do
            if clock >= timers[i].at then table.remove(timers, i).fn() end
        end
        serverTick()
        for _, f in ipairs(frames) do
            if f.scripts.OnUpdate then f.scripts.OnUpdate(f, dt or 0.1) end
        end
    end
end
local function press()
    inPress = true
    ForeverSniper.BuyNext()
    inPress = false
end
local function callsNamed(name)
    local out = {}
    for _, c in ipairs(calls) do
        if c.name == name then out[#out + 1] = c end
    end
    return out
end

ns = {}
local tocFiles = {} -- the addon's files, as the game loads them (the toc's order)
for line in io.lines("ForeverSniper.toc") do
    if line:match("%.lua$") then
        tocFiles[#tocFiles + 1] = line
    end
end
for _, f in ipairs(tocFiles) do
    load(f)
end
check(ForeverSniper == ns, "global entry for the key binding")

-- Saved data with a corrupt entry and 5 days of history for two items.
local today = math.floor(wall / 86400)
local hist = {}
local COMMODITY, GEAR, JUNK, VENDOR = 2000, 3000, 4000, 5000
items[COMMODITY] = { name = "Thorium Bar", vendor = 100 }
items[GEAR] = { name = "Blade of Testing", vendor = 5000, gearLevel = 40, classID = 2 }
items[JUNK] = { name = "Steady", vendor = 10 }
items[VENDOR] = { name = "Shiny Trinket", vendor = 200000 }
for d = today - 5, today - 1 do
    hist[d] = { p = { 20000 }, s = { 0.1 }, sold = 10, secs = 7200 } -- 120 a day
end
local gearHist = {}
for d = today - 5, today - 1 do
    gearHist[d] = { p = { 1000000 }, s = { 0.1 }, sold = 2, secs = 7200 } -- 24 a day
end
_G.ForeverSniperDB = { version = 1, settings = { minProfit = 50000, maxPct = "bad" }, lastReplicate = 0,
    realms = { ["Test-Horde"] = { items = { [COMMODITY] = hist, [GEAR] = gearHist, [JUNK] = "corrupt" },
        firstDay = today - 5 } } }
fire("ADDON_LOADED", "ForeverSniper")
check(ns.db.settings.maxPct == 0.70, "invalid setting reset on load")
check(ns.db.settings.depositRate == 0.6, "measured deposit rate is the default")
check(ns.db.settings.resaleNeedsSales == 1, "a resale needs seen sales by default")
check(ns.db.settings.dealHold == 8, "a new deal holds searches 8 s by default")
-- most tests below price resales from listings alone; the 0.2.68 block tests the sales gate
ns.db.settings.resaleNeedsSales = 0
-- and most search on through new deals; the 0.2.70 block tests the deal hold
ns.db.settings.dealHold = 0
fire("PLAYER_LOGIN")
check(ns.realm.items[JUNK] == nil and ns.realm.items[COMMODITY] ~= nil, "corrupt item dropped, good kept")

fire("AUCTION_HOUSE_SHOW")
tick(5)
check(#callsNamed("ReplicateItems") == 0, "no full scan before Start")
clock = clock + ns.Scan.OPEN_DELAY -- the AH open a while (the delay after opening: tested on its own)
ns.setRunning(true)
tick(1)
check(ns.UI.scanLine():find("\nstart%-up 1/2"), "window shows the start-up round\n" .. ns.UI.scanLine())
local nStart = 0
repeat tick(1); nStart = nStart + 1 until #callsNamed("ReplicateItems") > 0 or nStart > 600
check(#callsNamed("ReplicateItems") == 1 and ns.db.lastReplicate == wall, "full scan called, cooldown saved")
do -- Start: a Rare+ round, then a greenHigh round, then the full scan
    local seq, F = {}, Enum.AuctionHouseFilter
    for _, c in ipairs(calls) do
        if c.name == "ReplicateItems" then
            seq[#seq + 1] = "scan"
        elseif c.name == "SendBrowseQuery" and c.args[1].searchString == "" then
            local q = c.args[1]
            seq[#seq + 1] = (q.filters[1] == F.RareQuality and "rare")
                or ((q.filters[1] == F.UncommonQuality and q.minLevel) and "greenHigh") or "other"
        end
    end
    local su = ns.startup
    check(table.concat(seq, " ") == "rare greenHigh scan" and su.at["round 2 done"] <= su.at["scan called"],
        "Start: Rare+ and greenHigh rounds before the full scan: " .. table.concat(seq, " ") .. " (" .. nStart .. " ticks)")
end

-- The answer: a big house; a cheap commodity, a cheap gear piece, a vendor deal, normal items.
replicate = {}
for i = 1, 250000 do
    replicate[i] = { 10000 + (i % 3000), 1 + i % 5, (200 + i % 50) * (1 + i % 5), "s" .. (i % 97) }
end
replicate[#replicate + 1] = { COMMODITY, 20, 20 * 8000, "cheap" } -- 40% of 2g market
replicate[#replicate + 1] = { COMMODITY, 20, 20 * 20000, "a" }
replicate[#replicate + 1] = { GEAR, 1, 300000, "b" } -- 30g, market 100g
replicate[#replicate + 1] = { VENDOR, 1, 100000, "c" } -- 10g, vendors for 20g, no market data
-- 0.2.63: a flip between the two scans (a new seller relists dearer) and a repost (a known seller)
local FLIPI, REPOST = 6100, 6101
items[FLIPI] = { name = "Flip Pattern", vendor = 100 }
items[REPOST] = { name = "Repost Pattern", vendor = 100 }
replicate[#replicate + 1] = { FLIPI, 1, 50000, "seller1" }
replicate[#replicate + 1] = { FLIPI, 1, 150000, "seller2" }
replicate[#replicate + 1] = { REPOST, 1, 50000, "a1" }
replicate[#replicate + 1] = { REPOST, 1, 150000, "a2" }
local SFX = 6500 -- random-suffix gear: priced per suffix, from each auction's link
items[SFX] = { name = "Bandit Cloak", vendor = 5000, gearLevel = 40, classID = 4 }
local function sfxLink(sfx) return "|cnIQ2:|Hitem:" .. SFX .. "::::::" .. sfx .. ":12345:40|h[Bandit Cloak]|h|r" end
replicate[#replicate + 1] = { SFX, 1, 900000, "d", sfxLink(5) }
replicate[#replicate + 1] = { SFX, 1, 90000, "e", sfxLink(6) }
replicate[#replicate + 1] = { SFX, 1, 800000, "f", sfxLink(7), lazy = true } -- link once the item loads
replicate[#replicate + 1] = { SFX, 1, 50, "g", sfxLink(8), lazy = "never" } -- never a link
-- An item whose own name isn't loaded: rows go by the suffix in their name, only into versions
-- already known; its plain row (no suffix) and an unknown suffix are left out.
local SFX2 = 6501
items[SFX2] = { name = "Raider Belt", vendor = 3000, gearLevel = 30, classID = 4, unloaded = true }
local function belt(n, bonus) return "|cnIQ2:|Hitem:" .. SFX2 .. "::::::::30:1490:::1:" .. bonus .. "::::::|h[Raider Belt" .. n .. "]|h|r" end
ns.realm.items[SFX2 .. ":of the Bear"] = { [today - 1] = { p = { 400000 }, s = { 1 } } } -- a version priced before
replicate[#replicate + 1] = { SFX2, 1, 400000, "i", belt(" of the Bear", 12736) } -- link, base unknown
replicate[#replicate + 1] = { SFX2, 1, 410000, "j", belt(" of the Bear", 12736), lazy = "never", name = "Raider Belt of the Bear" }
replicate[#replicate + 1] = { SFX2, 1, 420000, "k", belt(" of the Owl", 12740), lazy = "never", name = "Raider Belt of the Owl" }
searchResults[COMMODITY] = { commodity = { { 8000, 20 }, { 20000, 40 } } }
searchResults[GEAR] = { item = { { 300000, 1, 777 }, { 1100000, 1, 778 } } }
searchResults[VENDOR] = { item = { { 100000, 1, 900 } } }
tick(1)
check(ns.Scan.state == "waiting", "waits for the answer to settle")
clock = clock + 6
local t0 = os.clock()
local n = 0
local passSub -- 0.2.121: the card while gear rows wait for their links
repeat
    tick(1, 0.016)
    n = n + 1
    if not passSub and ns.Scan.state == "reading" then
        local sub = ns.UI.tiles()[1].sub
        passSub = sub:find("^gear links loading") and sub or nil
    end
until ns.Scan.state == "idle" or n > 5000
local cpu = os.clock() - t0
check(passSub == "gear links loading \194\183 pass 1 in 3 s", "the card: the wait for gear links: " .. tostring(passSub))

check(ns.Scan.state == "idle" and ns.Scan.last and ns.Scan.last.rows == 250015, "full scan read")
print(("full scan of %d rows: %.2fs CPU in this test (Lua 5.1), %d frames; read %.0fms, evaluate %.0fms")
    :format(ns.Scan.last.rows, cpu, n, ns.Scan.last.readMs, ns.Scan.last.evalMs))
check(ns.realm.items[10001] and ns.realm.items[10001][today], "scan recorded into history")
check(ns.realm.items[SFX .. ":5"][today].p[1] == 900000 and ns.realm.items[SFX .. ":6"][today].p[1] == 90000
    and ns.realm.items[SFX] == nil, "gear priced per random suffix")
check(ns.realm.items[SFX .. ":7"] and ns.realm.items[SFX .. ":7"][today].p[1] == 800000, "a row without a link is read again once its item loads")
check(ns.Scan.last.links.dropped == 2 and ns.realm.items[SFX .. ":8"] == nil,
    "a row that never gets a link is left out when its item has versions")
local bear = ns.realm.items[SFX2 .. ":of the Bear"]
check(bear and bear[today] and #bear[today].p == 1 and ns.realm.items[SFX2 .. ":of the Owl"] == nil
    and ns.realm.items[SFX2] == nil and ns.Scan.last.links.byName == 2 and ns.Scan.last.links.noBase == 1,
    "item name not loaded: rows go by their name's suffix into known versions only")
check(ns.Scan.last.links.bonus and ns.Scan.last.links.bonus >= 1 and ns.Scan.last.links.bonusMulti == 0,
    "bonus IDs counted per version")

-- Candidate checks run (gear needs a browse for its key) and become deals.
tick(40)
local deals = {}
for _, d in ipairs(ns.Deals.list) do deals[d.id] = d end
check(deals[COMMODITY] and deals[COMMODITY].qty == 20 and deals[COMMODITY].total == 160000, "commodity deal checked")
check(deals[GEAR] and deals[GEAR].auctions[1].auctionID == 777 and #deals[GEAR].auctions == 1, "gear deal via browse")
check(deals[VENDOR] and deals[VENDOR].reason == "vendor", "vendor deal without market data")
check(#callsNamed("SendBrowseQuery") >= 1, "gear key learned by name")
for _, c in ipairs(calls) do
    if c.name == "PlaceBid" or c.name:find("Commodities") then
        check(false, "purchase call outside a key press")
    end
end
-- 0.2.60: vendor before resale; resales by profit: gear (95g - 10s deposit - 30g = 64.9g) >
-- commodity (20 x (1.9g - 5c) - 16g = 21.99g). The deposits: 2 h posts (1/12 of the 24 h 60%;
-- 0.2.106, 8 h before: 10s and 20c).
check(ns.Deals.list[1].id == VENDOR and ns.Deals.list[2].id == GEAR and ns.Deals.list[2].profit == 649750
    and ns.Deals.list[3].id == COMMODITY and ns.Deals.list[3].profit == 219900, "vendor first, then resale by profit, exact profits")
-- Buy on a deal's own row: here gear, then the commodity (Buy next would take the vendor deal first).
local function pressId(id)
    inPress = true
    ns.Buy.press(id)
    inPress = false
end

-- Gear buys with one press, at the checked price.
pressId(GEAR)
local bids = callsNamed("PlaceBid")
check(#bids == 1 and bids[1].args[1] == 777 and bids[1].args[2] == 300000 and bids[1].inPress, "press buys gear at checked price")
pressId(GEAR)
check(#callsNamed("PlaceBid") == 1, "no second purchase while the first is unanswered")
fire("AUCTION_HOUSE_PURCHASE_COMPLETED", 777)
check(ns.Buy.stats.bought == 1, "purchase recorded")
searchResults[GEAR] = { item = { { 1100000, 1, 778 } } } -- the cheap one is gone
tick(10)
check(ns.Deals.list[1].id == VENDOR and ns.Deals.list[2].id == COMMODITY and #ns.Deals.list == 2,
    "bought gear re-checked and dropped")
check(ns.Deals.missedCount == 0, "our own purchase is not a missed deal")

-- Commodity: quote, then confirm; a quote that rose too much is cancelled.
-- (Two presses: onePress 0. One-press is tested after the buy test.)
ns.db.settings.onePress = 0
pressId(COMMODITY)
check(#callsNamed("StartCommoditiesPurchase") == 1, "quote asked")
pressId(COMMODITY)
check(#callsNamed("ConfirmCommoditiesPurchase") == 0, "no confirm before the quote")
fire("COMMODITY_PRICE_UPDATED", 9000, 180000) -- 12.5% above what was seen
pressId(COMMODITY)
check(#callsNamed("ConfirmCommoditiesPurchase") == 0 and #callsNamed("CancelCommoditiesPurchase") == 1, "risen quote cancelled")
tick(10)
pressId(COMMODITY)
fire("COMMODITY_PRICE_UPDATED", 8000, 160000)
pressId(COMMODITY)
local conf = callsNamed("ConfirmCommoditiesPurchase")
check(#conf == 1 and conf[1].args[1] == COMMODITY and conf[1].args[2] == 20 and conf[1].inPress, "good quote confirmed in a press")
fire("COMMODITY_PURCHASE_SUCCEEDED")
searchResults[COMMODITY] = { commodity = { { 20000, 40 } } } -- the cheap units are gone
check(ns.Buy.stats.bought == 2, "commodity purchase recorded")


-- A stale deal is checked again before buying.
clock = clock + 30
press()
check(#callsNamed("PlaceBid") == 1, "stale deal not bought")
tick(3)
press()
check(#callsNamed("PlaceBid") == 2 and callsNamed("PlaceBid")[2].args[1] == 900, "fresh deal bought after re-check")
fire("AUCTION_HOUSE_PURCHASE_COMPLETED", 900)
check(ns.Buy.stats.bought == 3, "vendor deal bought")
tick(10)
check(ns.Deals.missedCount == 0, "bought deals are not missed")

-- Missed deals: a deal whose listings are gone when re-checked is noted (chat, window, report);
-- a new cheap auction in its place keeps it a deal, a repricing is not a miss.
do
    local D_ = ns.Deals
    local wall0 = wall
    local function recheck(id)
        D_.check(id, true)
        tick(5)
    end
    searchResults[VENDOR] = { item = { { 100000, 1, 901 } } }
    recheck(VENDOR)
    local d = nil
    for _, x in ipairs(D_.list) do if x.id == VENDOR then d = x end end
    check(d and d.firstAt and d.seenAt, "deal listed with its first and last seen times")
    local first = d and d.firstAt
    wall = wall + 20
    searchResults[VENDOR] = { item = { { 100000, 1, 902 } } } -- 901 gone, another at the same price
    recheck(VENDOR)
    d = nil
    for _, x in ipairs(D_.list) do if x.id == VENDOR then d = x end end
    check(d and d.firstAt == first and d.seenAt == wall and D_.missedCount == 0,
        "a replacement auction keeps the deal (first seen kept), no miss")
    wall = wall + 30
    _G.lastChat = nil
    searchResults[VENDOR] = { item = { { 9000000, 1, 903 } } } -- 902 gone; only a dear one left
    recheck(VENDOR)
    local m = D_.missed[1]
    check(D_.missedCount == 1 and m and m.id == VENDOR and m.firstAt == first and m.seenAt == wall - 30
        and m.goneAt == wall and tostring(_G.lastChat):find("missed"), "gone listing noted as missed, with times")
    -- the item not listed at all any more: dropped at once and noted
    searchResults[VENDOR] = { item = { { 100000, 1, 904 } } }
    recheck(VENDOR)
    searchResults[VENDOR] = { item = {} }
    recheck(VENDOR)
    local still = false
    for _, x in ipairs(D_.list) do if x.id == VENDOR then still = true end end
    check(not still and D_.missedCount == 2, "a listing gone with nothing left: dropped and missed")
    -- repriced but still listed (here: the value fell): no longer a deal, not a miss
    searchResults[VENDOR] = { item = { { 100000, 1, 905 } } }
    recheck(VENDOR)
    local realVendor = items[VENDOR].vendor
    items[VENDOR].vendor = 1
    ns.db.vendor[VENDOR] = nil
    recheck(VENDOR)
    items[VENDOR].vendor = realVendor
    ns.db.vendor[VENDOR] = nil
    check(D_.missedCount == 2, "no longer a deal while still listed: not a miss")
    -- a commodity: its cheap units bought by someone else, only dear ones left
    local realC = searchResults[COMMODITY]
    searchResults[COMMODITY] = { commodity = { { 8000, 20 }, { 20000, 40 } } }
    recheck(COMMODITY)
    local cd = nil
    for _, x in ipairs(D_.list) do if x.id == COMMODITY then cd = x end end
    searchResults[COMMODITY] = { commodity = { { 20000, 40 } } }
    recheck(COMMODITY)
    check(cd and D_.missedCount == 3 and D_.missed[1].id == COMMODITY, "commodity units gone: missed")
    searchResults[COMMODITY] = realC
    -- the window's bottom row and the report show it
    ns.UI.refresh()
    local st = {}
    ns.status(function(x) st[#st + 1] = x end)
    local stx = table.concat(st, "\n")
    check(stx:find("missed deals: 3 this session") and stx:find("listed .- still there .- gone by"),
        "report lists missed deals")
    searchResults[VENDOR] = { item = { { 100000, 1, 900 } } }
    wall = wall0 -- the cooldown tests below count from the first scan
end

-- Cooldown: no second full scan before 15:20.
wall = wall + 900
tick(2)
check(#callsNamed("ReplicateItems") == 1, "no full scan before the cooldown")
wall = wall + 21
_G.AuctionHouseFrame = { IsShown = function() return true end, IsMouseOver = function() return true end }
tick(2)
check(#callsNamed("ReplicateItems") == 1, "0.2.62: no full scan while the pointer is on the AH window")
_G.AuctionHouseFrame = nil
tick(2)
check(#callsNamed("ReplicateItems") == 2, "next full scan after the cooldown")

-- While that scan's answer is awaited, no search is sent (it could stop the answer coming).
local sent = #callsNamed("SendSearchQuery")
ns.Deals.check(VENDOR, true)
tick(5)
check(#callsNamed("SendSearchQuery") == sent, "no searches while the full scan answer is awaited")
replicate[#replicate + 1] = { 6000, 1, 100, "z" } -- the answer arrives
-- 0.2.115: Medium time left (30 min to 2 h), two listings of one seller at one price
replicate[#replicate + 1] = { 6010, 1, 500, "m1", tl = 1 }
replicate[#replicate + 1] = { 6010, 2, 1000, "m1", tl = 1 }
replicate[#replicate + 1] = { 6010, 1, 900, "m2" }
for i, r in ipairs(replicate) do -- the cheap gear sold since the first scan
    if r[1] == GEAR then replicate[i] = { 6002, 1, 100, "q" } end
    if r[1] == COMMODITY and r[3] == 20 * 8000 then replicate[i] = { COMMODITY, 16, 16 * 8000, "cheap" } end -- 4 sold at 8000 (under SOLD_MIN)
    if r[1] == FLIPI and r[4] == "seller1" then replicate[i] = { FLIPI, 1, 90000, "flipper" } end
    if r[1] == REPOST and r[4] == "a1" then replicate[i] = { REPOST, 1, 90000, "a2" } end
    if r[1] == REPOST and r[4] == "a2" then replicate[i] = { REPOST, 1, 1, "gone" } end
    if r[1] == SFX and r[4] == "e" then r.tl = 0 end -- 0.2.68: under 30 min left at this look
end
for i = #replicate, 1, -1 do
    if replicate[i][4] == "gone" then table.remove(replicate, i) end
end
local sit10001 = ns.realm.snap[10001] and ns.realm.snap[10001].sitSince
clock = clock + 6
n = 0
repeat tick(1, 0.016); n = n + 1 until ns.Scan.state == "idle" or n > 5000
check(ns.Scan.state == "idle", "second scan read")
do -- sale speed from the two scans 921 s apart
    local d = ns.realm.items[GEAR][today]
    check(d and d.sold == 1 and d.secs == 921, "gone gear counted as sold: " .. tostring(d and d.sold))
    local c = ns.realm.items[10001][today]
    check(c.sold == 0 and c.secs == 921, "unchanged item: nothing sold")
    check(ns.realm.snap[GEAR] == nil and ns.realm.snap[10001] ~= nil, "snapshots follow the house")
    local m6 = ns.realm.snap[6010]
    check(m6 and m6.medium and m6.medium[1] == 3 and m6.short == nil, "the snapshot keeps the Medium units per entry")
    -- 0.2.56: what the gone units sold for, and how long the cheapest level has sat
    local cm = ns.realm.items[COMMODITY][today]
    local cp = ns.realm.snap[COMMODITY].pend
    check(cm.gp == nil and (cm.sold or 0) == 0 and cm.secs == 921 and cp and cp.sold == 4 and cp.gp == 8000
        and cp.by.cheap[1] == 4 and cp.by.cheap[2] == 16,
        "0.2.68: units gone between scans held a look (their seller may list them again); watched time counted now")
    check(c.gp == nil, "nothing gone: no sold price recorded")
    local s1, sc = ns.realm.snap[10001], ns.realm.snap[COMMODITY]
    check(sit10001 and s1.sitSince == sit10001 and s1.sitSince < s1.at, "cheapest level unchanged: its sitting time kept")
    check(sc.sitU == 8000 and sc.sitC == 16 and sc.sitSince == sc.at, "cheapest level changed: sitting from this scan")
    check(#s1.levels % 3 == 0 and #s1.levels <= 3 * ns.Pricing.SNAP_ROWS and #s1.sellers == #s1.totals,
        "listings saved flat, with sellers, capped")
    local fd, fs = ns.realm.items[FLIPI][today], ns.realm.snap[FLIPI]
    check(fd.flips == 1 and fd.sold == 0 and fd.gp == nil, "bought and relisted by a new seller: a flip, no sale")
    check(fs.flip and fs.flip.from == 50000 and fs.flip.to == 90000 and fs.flip.n == 1 and fs.flip.at == fs.at,
        "the flip kept with the snapshot")
    local rd = ns.realm.items[REPOST][today]
    local rp = ns.realm.snap[REPOST].pend
    check((rd.sold or 0) == 0 and rd.flips == nil and ns.realm.snap[REPOST].flip == nil and rp and rp.sold == 1
        and rp.by.a1 and rp.by.a1[1] == 1, "a known seller's relist: no flip; its sale held a look")
end

-- Test buy: buys one, capped.
check(ns.UI.isShown(), "window open with the AH")
fire("AUCTION_HOUSE_CLOSED")
check(not ns.UI.isShown(), "window closes when the AH closes")
fire("AUCTION_HOUSE_SHOW")
check(ns.UI.isShown(), "window opens again with the AH")
ns.setRunning(false)
searchResults[COMMODITY] = { commodity = { { 4000, 3 } } }
SlashCmdList.FOREVERSNIPER("test |cffffffff|Hitem:" .. COMMODITY .. "::::::::40:::::|h[Thorium Bar]|h|r")
tick(5)
check(ns.Deals.list[1] and ns.Deals.list[1].test and ns.Deals.list[1].qty == 1, "test deal: one unit, on top")
press()
local st = callsNamed("StartCommoditiesPurchase")
check(st[#st].args[2] == 1, "test asks for one unit")
-- A test quote above what was seen (4000 + 5%) is not confirmed, and the message says so.
local confirms = #callsNamed("ConfirmCommoditiesPurchase")
fire("COMMODITY_PRICE_UPDATED", 4500, 4500)
press()
check(#callsNamed("ConfirmCommoditiesPurchase") == confirms, "risen test quote not confirmed")
-- Seen price followed: a re-check that saw 4500 lets a 4500 quote through.
searchResults[COMMODITY] = { commodity = { { 4500, 3 } } }
SlashCmdList.FOREVERSNIPER("test " .. COMMODITY)
tick(5)
press()
fire("COMMODITY_PRICE_UPDATED", 4500, 4500)
press()
check(#callsNamed("ConfirmCommoditiesPurchase") == confirms + 1, "test quote at the seen price confirmed")
fire("COMMODITY_PURCHASE_SUCCEEDED")

-- One press (the default): the quote is confirmed when it arrives, if it passes the same checks.
do
    ns.db.settings.onePress = 1
    local function newTest()
        searchResults[COMMODITY] = { commodity = { { 4500, 3 } } }
        SlashCmdList.FOREVERSNIPER("test " .. COMMODITY)
        tick(5)
        press()
    end
    local bought0, c0 = ns.Buy.stats.bought, #callsNamed("ConfirmCommoditiesPurchase")
    newTest()
    check(#callsNamed("ConfirmCommoditiesPurchase") == c0, "one press: nothing confirmed before the quote")
    fire("COMMODITY_PRICE_UPDATED", 4500, 4500)
    local cf = callsNamed("ConfirmCommoditiesPurchase")
    check(#cf == c0 + 1 and cf[#cf].args[1] == COMMODITY and cf[#cf].args[2] == 1,
        "one press: good quote confirmed when it arrives")
    fire("COMMODITY_PURCHASE_SUCCEEDED")
    check(ns.Buy.stats.bought == bought0 + 1, "one press: purchase recorded")
    -- a risen quote is cancelled, not confirmed
    local cancels = #callsNamed("CancelCommoditiesPurchase")
    newTest()
    fire("COMMODITY_PRICE_UPDATED", 5000, 5000)
    check(#callsNamed("ConfirmCommoditiesPurchase") == c0 + 1 and #callsNamed("CancelCommoditiesPurchase") == cancels + 1,
        "one press: risen quote cancelled")
    -- the game blocks the confirm outside a key press: the quote waits for the next press, two presses from now on
    tick(10)
    newTest()
    fire("COMMODITY_PRICE_UPDATED", 4500, 4500)
    check(#callsNamed("ConfirmCommoditiesPurchase") == c0 + 2, "one press: confirm sent")
    _G.lastChat = nil
    fire("ADDON_ACTION_BLOCKED", "ForeverSniper", "C_AuctionHouse.ConfirmCommoditiesPurchase()")
    check(ns.db.settings.onePress == 0 and not tostring(_G.lastChat):find("does not work"),
        "blocked confirm: one-press off, no 'buying does not work' alarm")
    press()
    cf = callsNamed("ConfirmCommoditiesPurchase")
    check(#cf == c0 + 3 and cf[#cf].inPress, "blocked confirm: the next press confirms the same quote")
    fire("COMMODITY_PURCHASE_SUCCEEDED")
    check(ns.Buy.stats.bought == bought0 + 2, "blocked confirm: bought on the second press")
    ns.db.settings.onePress = 1
end

-- /snipe price: the item's days, sale speed and buy limit; a suffix link gives that version.
do
    local out = {}
    local realAdd = DEFAULT_CHAT_FRAME.AddMessage
    DEFAULT_CHAT_FRAME.AddMessage = function(_, m) out[#out + 1] = m end
    SlashCmdList.FOREVERSNIPER("price " .. COMMODITY)
    local t1 = table.concat(out, "\n")
    out = {}
    SlashCmdList.FOREVERSNIPER("price " .. sfxLink(6))
    local t2 = table.concat(out, "\n")
    out = {}
    SlashCmdList.FOREVERSNIPER("price")
    local t3 = table.concat(out, "\n")
    DEFAULT_CHAT_FRAME.AddMessage = realAdd
    check(t1:find("Thorium Bar:") and t1:find("14%-day value") and t1:find("%d%d%d%d%-%d%d%-%d%d: ")
        and (t1:find("sells [%d.]+/day") or t1:find("sale speed unknown")) and t1:find("buys at"),
        "price report: value, days, sale speed, limit\n" .. t1)
    check(t2:find("Bandit Cloak %(") and t2:find("14%-day value"), "price report for a suffix version\n" .. t2)
    check(t3:find("usage: /snipe price"), "price report usage")
end

-- Test by name (an item the game has loaded): finds the id.
_G.GetItemInfo = (function(orig)
    return function(x)
        if type(x) == "string" and x:find("|H", 1, true) then
            return orig(x) -- a link
        end
        if type(x) == "string" then
            for id, it in pairs(items) do
                if it.name == x then
                    return it.name, "|Hitem:" .. id .. "|h[" .. it.name .. "]|h"
                end
            end
            return nil
        end
        return orig(x)
    end
end)(_G.GetItemInfo)
ns.Buy.cancelQuote()
ns.Deals.clear()
SlashCmdList.FOREVERSNIPER("test [Thorium Bar]")
tick(5)
check(ns.Deals.list[1] and ns.Deals.list[1].id == COMMODITY and ns.Deals.list[1].test, "test by item name")
SlashCmdList.FOREVERSNIPER("test nonsense")
check(_G.lastChat:find("usage"), "unknown item shows usage")

-- Gear is looked up by name first (no plain-key search), and a test buy of gear uses PlaceBid.
local WAND, SILENT = 7000, 7100
items[WAND] = { name = "Lesser Magic Wand", vendor = 500, gearLevel = 15, classID = 2 }
items[SILENT] = { name = "Odd Trinket", vendor = 100, gearLevel = 20, silent = true } -- not marked gear
searchResults[WAND] = { item = { { 30000, 1, 4242 } } }
searchResults[SILENT] = { item = { { 20000, 1, 4343 } } }
ns.Buy.cancelQuote()
ns.Deals.clear()
local plainBefore = 0
for _, c in ipairs(callsNamed("SendSearchQuery")) do
    if c.args[1].itemID == WAND and c.args[1].itemLevel == 0 then plainBefore = plainBefore + 1 end
end
SlashCmdList.FOREVERSNIPER("test " .. WAND)
tick(10)
local plainAfter = 0
for _, c in ipairs(callsNamed("SendSearchQuery")) do
    if c.args[1].itemID == WAND and c.args[1].itemLevel == 0 then plainAfter = plainAfter + 1 end
end
check(plainAfter == plainBefore, "gear: no plain-key search")
check(ns.Deals.list[1] and ns.Deals.list[1].id == WAND and ns.Deals.list[1].test, "gear test deal found by name")
local bidsBefore = #callsNamed("PlaceBid")
press()
local b = callsNamed("PlaceBid")
check(#b == bidsBefore + 1 and b[#b].args[1] == 4242 and b[#b].args[2] == 30000, "gear test buys with PlaceBid")
fire("AUCTION_HOUSE_PURCHASE_COMPLETED", 4242)
-- An item whose plain search is never answered falls back to the name lookup after the timeout.
ns.Deals.clear()
SlashCmdList.FOREVERSNIPER("test " .. SILENT)
tick(170) -- 17 s
check(ns.Deals.list[1] and ns.Deals.list[1].id == SILENT, "unanswered search falls back to the name lookup")

-- The test refuses anything above its cap (5g): the cheapest gear is 110g.
local why
ns.Buy.cancelQuote()
ns.Deals.check(GEAR, true, true, function(_, w) why = w end)
tick(5)
check(why == "cheapest is above the test cap", "test cap: " .. tostring(why))

-- Stopped: no background searches.
sent = #callsNamed("SendSearchQuery")
ns.Deals.clear()
ns.Deals.candidate(VENDOR)
tick(20)
check(#callsNamed("SendSearchQuery") == sent, "no background searches while stopped")

-- Another addon's full scan: cooldown set, its answer read into our history.
wall = wall + 2000
local scansBefore = ns.realm.scans
local apiU0 = ForeverSniperAPI.Updated()
C_AuctionHouse.ReplicateItems() -- not ours: the hook sees it
check(ns.db.lastReplicate == wall and ns.Scan.state == "waiting", "foreign scan: cooldown and wait")
local ours = #callsNamed("ReplicateItems")
replicate[#replicate + 1] = { 6001, 2, 300, "y" }
for i = #replicate, 1, -1 do
    if replicate[i][4] == "m1" then table.remove(replicate, i) end -- 2000 s on: its Medium units may have run out
end
replicate[#replicate + 1] = { REPOST, 1, 95000, "a1" } -- a1 lists one again: the unit gone was no sale
local neverRow
for i = #replicate, 1, -1 do
    if replicate[i][1] == SFX and replicate[i][4] == "e" then table.remove(replicate, i) end -- its Short unit went
    if replicate[i] and replicate[i][4] == "g" then neverRow = table.remove(replicate, i) end -- (every row read: below)
end
local heldDay = today
clock = clock + 6
n = 0
repeat tick(1, 0.016); n = n + 1 until ns.Scan.state ~= "waiting" or n > 5000
-- 0.2.71: the player using the game's AH window: reading (it loads item data) waits
check(ns.Scan.state == "reading", "foreign scan: reading")
ns.AH.pauseUntil = clock + 100
local scanCalls = 0
local realGRI = C_AuctionHouse.GetReplicateItemInfo
C_AuctionHouse.GetReplicateItemInfo = function(...) scanCalls = scanCalls + 1; return realGRI(...) end
tick(20, 0.016)
check(ns.Scan.state == "reading" and scanCalls == 0, "the player's AH use: the scan's reading waits")
check(ns.UI.tiles()[1].sub == "|cffffd100waits: your AH use|r" and ns.UI.tiles()[1].tip, "the card says so")
ns.AH.pauseUntil = 0
tick(1, 0.016)
check(scanCalls > 0, "and goes on after")
C_AuctionHouse.GetReplicateItemInfo = realGRI
repeat tick(1, 0.016); n = n + 1 until ns.Scan.state == "idle" or n > 5000
check(ns.realm.scans == scansBefore + 1 and ns.Scan.last.source == "another addon's", "foreign scan read")
check(ForeverSniperAPI.Updated() == apiU0 + 1, "ForeverSniperAPI.Updated goes up after a full scan")
check(ns.realm.items[6001] and ns.realm.items[6001][math.floor(wall / 86400)], "foreign scan recorded")
do -- 0.2.68: the held sales settled at this look
    local function dayOf(key)
        local t, d = ns.realm.items[key], ns.Data.today()
        return t and t[d] or {}, d
    end
    local cm = dayOf(COMMODITY)
    check(cm.sold == 4 and cm.gp and cm.gp[#cm.gp] == 8000 and cm.gn[#cm.gn] == 4 and ns.realm.snap[COMMODITY].pend == nil,
        "held sales counted once the seller didn't list them again")
    local rd = dayOf(REPOST)
    local before = ns.realm.items[REPOST][heldDay]
    check((rd.sold or 0) == 0 and (before.sold or 0) == 0 and ns.realm.snap[REPOST].pend == nil,
        "the seller listed one again by the next look: no sale")
    check(ns.Scan.last.counts and ns.Scan.last.counts.relisted == 0, "relists of gear only in the gear tally")
    check((dayOf(6010).sold or 0) == 0 and ns.realm.snap[6010].pend == nil, "Medium units gone over 30 min after the last look: not sold")
    local e6 = dayOf(SFX .. ":6")
    local c = ns.Scan.last.counts
    check((e6.sold or 0) == 0 and c.expired == 1 and c.keys >= 1 and c.timeLeft and ns.realm.snap[SFX .. ":6"] == nil,
        "a gear version gone, its unit Short: not a sale, in the gear tally")
    local out = {}
    local realPrint = ns.print
    ns.print = function(t) out[#out + 1] = t end
    SlashCmdList.FOREVERSNIPER("status")
    ns.print = realPrint
    local txt = table.concat(out, "\n")
    check(txt:find("not counted: 1 with too little time left (likely expired), 0 listed again by their seller", 1, true),
        "/snipe status: what wasn't counted as sales:\n" .. txt:sub(1, 300))
end
replicate[#replicate + 1] = neverRow -- (out for the look above: its item's versions would be unsure)
ns.Scan.seenMark = nil -- (the test's list changed without a call: no new answer)
check(#callsNamed("ReplicateItems") == ours, "no own call during the cooldown")

-- Saved data from 0.1.5 with the old deposit default and a last scan summary.
do
    local db = ns.Data.load({ version = 1, settings = { depositRate = 0.15 }, lastScan = { at = 5, rows = 1, items = 1,
        candidates = 0, waitS = 3 } }, 100)
    check(db.settings.depositRate == 0.6 and db.settingsRev == 4, "old deposit default moved to 0.6")
    check(db.lastScan and db.lastScan.rows == 1, "last scan summary kept")
    local db2 = ns.Data.load({ version = 1, settings = { depositRate = 0.2 }, settingsRev = 2, lastScan = { at = "x" } }, 100)
    check(db2.settings.depositRate == 0.2 and db2.lastScan == nil, "chosen rate kept, bad summary dropped")
end
check(ns.db.lastScan == ns.Scan.last and ns.db.lastScan.rows, "last scan saved for /reload")

-- Disenchant deals through SkillRouteAPI: no market for the item, materials priced by our history.
local DEGEAR, DUST, ESSENCE = 8000, 8100, 8200
items[DEGEAR] = { name = "Bracers of Dust", vendor = 50, gearLevel = 25, classID = 4 }
searchResults[DEGEAR] = { item = { { 10000, 1, 5555 } } } -- 1g
for _, mat in ipairs({ { DUST, 20000 }, { ESSENCE, 40000 } }) do
    local h = {}
    for d = today - 4, today do h[d] = { p = { mat[2] }, s = { 0.1 } } end
    ns.realm.items[mat[1]] = h
end
ns.Data.clearCache()
_G.SkillRouteAPI = { version = 1,
    DisenchantOf = function(id) return id == DEGEAR and 7 or nil end,
    NeverDisenchant = function() return false end,
    DisenchantLoot = function(key) return key == 7 and { { DUST, 0.75, 2, 5 }, { ESSENCE, 0.25, 1, 2 } } or nil end,
    AHPrice = function() return nil end }
ns.Value.clear()
-- worth: 0.75 x 3.5 x 1.9g + 0.25 x 1.5 x 3.8g = 4.9875g + 1.425g = 6.4125g
check(ns.Value.de(DEGEAR, today) == 64125, "disenchant value from SkillRoute loot: " .. tostring(ns.Value.de(DEGEAR, today)))
-- 0.2.94: a material is worth no more than its cheapest listing in the last full scan
do
    local sn0 = ns.realm.snap[DUST]
    ns.realm.snap[DUST] = { at = clock, level = 1, sitU = 1300 }
    ns.Value.clear()
    check(ns.Value.matPrice(DUST, today) == math.floor(1300 * 0.95), "dust listed at 13s: worth 12s 35c, not its 2g market")
    check(ns.Value.de(DEGEAR, today) == math.floor(0.75 * 3.5 * 1235 + 0.25 * 1.5 * 38000), "and the disenchant value follows")
    ns.realm.snap[DUST] = { at = clock, level = 1, sitU = 30000 }
    ns.Value.clear()
    check(ns.Value.matPrice(DUST, today) == 19000, "listed above its market value: its market value")
    ns.realm.snap[DUST] = sn0
    ns.Value.clear()
end
ns.Deals.clear()
ns.Deals.check(DEGEAR, true)
tick(10)
local dd = ns.Deals.list[1]
check(dd and dd.id == DEGEAR and dd.reason == "disenchant" and dd.profit == 64125 - 10000, "disenchant deal")
local goodLoot0 = SkillRouteAPI.DisenchantLoot
-- 0.2.92: one material only, profitable at the price: disenchanting goes before a resale
do
    local realOf = ns.Value.of
    ns.Value.of = function(id, ...)
        local v = realOf(id, ...)
        if id == DEGEAR then
            v.market, v.why, v.rate, v.rate7, v.rateFast = 150000, nil, 5, 5, 5
        end
        return v
    end
    local function run(rows)
        searchResults[DEGEAR] = { item = rows }
        ns.Deals.clear()
        ns.Deals.check(DEGEAR, true)
        tick(10)
        local out = {}
        for _, a in ipairs(ns.Deals.list[1] and ns.Deals.list[1].auctions or {}) do out[#out + 1] = a.reason .. "@" .. a.u end
        return table.concat(out, ",")
    end
    ns.Value.clear()
    local two = run({ { 10000, 1, 5555 } })
    check(two == "market@10000", "two materials: the resale, worth more, goes first: " .. two)
    SkillRouteAPI.DisenchantLoot = function(key) return key == 7 and { { DUST, 1, 3, 3 } } or nil end
    ns.Value.clear()
    check(ns.Value.deSingle(DEGEAR) == true and ns.Value.of(DEGEAR, today).deSingle == true, "one material: known as such")
    local one = run({ { 10000, 1, 5555 }, { 50000, 1, 5556 } })
    check(one == "disenchant@10000,market@50000",
        "one material: disenchanted where it profits, resold where only a resale does: " .. one)
    -- Disenchant next agrees: a bought one is disenchanted when its one material beats its cost
    local deV = ns.Value.of(DEGEAR, today).de
    check(ns.DE.worth(DEGEAR, DEGEAR, deV - 1) == deV, "Disenchant next: one material worth more than it cost")
    check(ns.DE.worth(DEGEAR, DEGEAR, deV) == nil and ns.DE.worth(DEGEAR, DEGEAR) == nil,
        "not when it cost as much, or its cost is unknown: the resale, worth more, stays")
    -- a vendor paying as much (Thaumaturgist Staff: vendor 3g 57s, disenchant about 1g 62s): never disenchanted
    local of1 = ns.Value.of
    local vend, noMarket
    ns.Value.of = function(id, ...)
        local v = of1(id, ...)
        if id == DEGEAR then
            local c = {}
            for k, x in pairs(v) do c[k] = x end
            c.vendor = vend
            if noMarket then c.market = nil end
            v = c
        end
        return v
    end
    vend = deV
    check(ns.DE.worth(DEGEAR, DEGEAR, 1) == nil, "a vendor paying as much as the disenchant: not disenchanted")
    noMarket = true
    check(ns.DE.worth(DEGEAR, DEGEAR, 1) == nil, "nor with no market value")
    vend = deV - 1
    check(ns.DE.worth(DEGEAR, DEGEAR, 1) == deV, "a vendor paying less: disenchanted")
    ns.Value.of = of1
    -- with a bought one in the bags: Disenchant next takes it, Post next leaves it
    local realC, realIPS, realII = _G.C_Container, _G.IsPlayerSpell, _G.GetItemInfoInstant
    local L0 = ns.realm.ledger
    ns.realm.ledger = { buys = { { at = wall, id = DEGEAR, key = DEGEAR, name = "DE Gear", qty = 1, cost = 10000, reason = "market", left = 1 } },
        mats = {}, sales = {}, expired = {}, posts = {} }
    _G.C_Container = { GetContainerNumSlots = function(b) return b == 0 and 1 or 0 end,
        GetContainerItemInfo = function(b, sl) if b == 0 and sl == 1 then
            return { itemID = DEGEAR, hyperlink = "|cff1eff00|Hitem:" .. DEGEAR .. "::::::::|h[DE Gear]|h|r", stackCount = 1 } end end }
    _G.IsPlayerSpell = function() return true end
    _G.GetItemInfoInstant = function(x) return x, "Armor", "Cloth", "", 1, 4 end
    local pick = ns.DE.pick()
    check(pick and pick.id == DEGEAR, "Disenchant next takes a bought one (it cost less than its one material)")
    check(#ns.Sell.candidates() == 0, "and Post next leaves it to Disenchant next")
    ns.realm.ledger.buys[1].cost = deV
    check(ns.DE.pick() == nil and #ns.Sell.candidates() == 1, "costing as much: resold, as before")
    ns.realm.ledger, _G.C_Container, _G.IsPlayerSpell, _G.GetItemInfoInstant = L0, realC, realIPS, realII
    SkillRouteAPI.DisenchantLoot = goodLoot0
    ns.Value.clear()
    check(ns.DE.worth(DEGEAR, DEGEAR, 1) == nil, "two materials: the resale stays")
    SkillRouteAPI.DisenchantLoot = goodLoot0
    ns.Value.of = realOf
    ns.Value.clear()
    searchResults[DEGEAR] = { item = { { 10000, 1, 5555 } } }
    ns.Deals.clear()
end
-- A malformed or failing answer gives no disenchant value (never an error or a guess).
local goodLoot = SkillRouteAPI.DisenchantLoot
for _, bad in ipairs({ { { DUST, 0.75, 2, 5 }, { ESSENCE, 0.9, 1, 2 } }, { { DUST, "x", 2, 5 } }, { { DUST, 0.5, 5, 2 } }, "junk" }) do
    SkillRouteAPI.DisenchantLoot = function() return bad end
    ns.Value.clear()
    check(ns.Value.de(DEGEAR, today) == nil, "bad loot rejected")
end
SkillRouteAPI.DisenchantLoot = function() error("boom") end
ns.Value.clear()
check(ns.Value.de(DEGEAR, today) == nil, "failing interface rejected")
SkillRouteAPI.DisenchantLoot = goodLoot
-- Before minDays: materials need deMinScans scans (today and yesterday); the lower quartile is used.
do
    local function oneDay(prices)
        local s = {}
        for i = 1, #prices do s[i] = 0.1 end
        return { [today] = { p = prices, s = s } }
    end
    local saved = { ns.realm.items[DUST], ns.realm.items[ESSENCE] }
    ns.realm.items[DUST] = oneDay({ 20000, 20000, 20000, 20000, 20000, 20000, 20000 }) -- 7 scans
    ns.realm.items[ESSENCE] = oneDay({ 40000, 40000, 40000, 40000, 40000, 40000, 40000, 40000 })
    ns.Data.clearCache(); ns.Value.clear()
    check(ns.Value.de(DEGEAR, today) == nil, "too few material scans: no early disenchant value")
    ns.realm.items[DUST] = oneDay({ 30000, 16000, 20000, 20000, 25000, 22000, 18000, 21000 }) -- quartile 18000
    ns.Data.clearCache(); ns.Value.clear()
    -- 0.75 x 3.5 x floor(18000 x 0.95) + 0.25 x 1.5 x 38000 = 44887.5 + 14250
    check(ns.Value.de(DEGEAR, today) == 59137, "early value uses the lower quartile: " .. tostring(ns.Value.de(DEGEAR, today)))
    SkillRouteAPI.AHPrice = function(id) return id == DUST and 10000 or nil end
    ns.Value.clear()
    check(ns.Value.de(DEGEAR, today) == math.floor(0.75 * 3.5 * 9500 + 14250), "SkillRoute's cheaper price lowers it")
    SkillRouteAPI.AHPrice = function() error("boom") end
    ns.Value.clear()
    check(ns.Value.de(DEGEAR, today) == 59137, "a failing AHPrice is ignored")
    ns.realm.items[ESSENCE] = nil
    SkillRouteAPI.AHPrice = function() return 50000 end
    ns.Data.clearCache(); ns.Value.clear()
    check(ns.Value.de(DEGEAR, today) == nil, "SkillRoute's price alone is not enough")
    SkillRouteAPI.AHPrice = function() return nil end
    ns.realm.items[DUST], ns.realm.items[ESSENCE] = saved[1], saved[2]
    ns.Data.clearCache(); ns.Value.clear()
end
ns.db.settings.disenchant = 0
ns.Value.clear()
check(ns.Value.de(DEGEAR, today) == nil, "disenchant setting off")
ns.db.settings.disenchant = 1
_G.SkillRouteAPI = nil
ns.Value.clear()
check(ns.Value.de(DEGEAR, today) == nil, "no SkillRoute, no disenchant value")
check(ns.UI.scanLine():find("disenchant deals need SkillRoute"), "window says disenchant deals need SkillRoute")

-- Gear deals judge each auction by its own suffix: a cheap "of the Monkey" isn't a deal
-- just because "of the Eagle" sells for 100g.
do
    local function hist(price)
        local h = {}
        for d = today - 5, today - 1 do h[d] = { p = { price }, s = { 0.1 }, sold = 2, secs = 7200 } end
        return h
    end
    ns.realm.items[SFX .. ":5"], ns.realm.items[SFX .. ":6"], ns.realm.items[SFX] = hist(1000000), hist(100000), nil
    ns.Data.clearCache(); ns.Value.clear(); ns.Deals.clear()
    items[SFX].suffixKey = 14309
    searchResults[SFX] = { item = { { 200000, 1, 61, "|cnIQ2:|Hitem:" .. SFX .. "::::::::40|h[Bandit Cloak of the Monkey]|h|r" },
        { 500000, 1, 62, sfxLink(5) } } }
    ns.Deals.check(SFX, true)
    tick(10)
    local d = ns.Deals.list[1]
    check(d and d.id == SFX and #d.auctions == 1 and d.auctions[1].auctionID == 62 and d.reason == "market"
        and d.profit == 949750 - 500000, "gear deal judged per suffix")
    check(ns.db.suffixNames[SFX .. ":14309"] == SFX .. ":of the Monkey" and ns.AH.suffixes.learned >= 1,
        "a deal check names its key's suffix")
    -- browse keys number suffixes their own way: the name is learned from a check's links
    local key = { itemID = SFX, itemLevel = 40, itemSuffix = 14308 }
    check(ns.Value.browseKey(key) == nil, "unknown browse suffix: no version key yet")
    local k0 = ns.Value.lookups.key
    local other = { itemID = SFX, itemLevel = 40, itemSuffix = 777 }
    ns.Value.browseKey(other); ns.Value.browseKey(other)
    check(ns.Value.lookups.key == k0 + 1, "an unnamed key's name is asked for at most once per 10 minutes")
    ns.db.settings.keyNames = 0
    ns.Value.browseKey({ itemID = SFX, itemLevel = 40, itemSuffix = 778 })
    check(ns.Value.lookups.key == k0 + 1, "keyNames 0: no key name lookups")
    ns.db.settings.keyNames = 1
    -- 0.2.71: the player using the game's AH window: no key name asked; asked once it ends
    ns.AH.pauseUntil = clock + 5
    ns.Value.browseKey({ itemID = SFX, itemLevel = 40, itemSuffix = 779 })
    check(ns.Value.lookups.key == k0 + 1, "the player's AH use: no key name lookups")
    ns.AH.pauseUntil = 0
    ns.Value.browseKey({ itemID = SFX, itemLevel = 40, itemSuffix = 779 })
    check(ns.Value.lookups.key == k0 + 2, "asked once the player's use ends (not marked asked meanwhile)")
    check(ns.Value.learnSuffix(key, "|cnIQ2:|Hitem:" .. SFX .. "::::::::40:1490:::1:12719|h[Bandit Cloak of the Whale]|h|r")
        and ns.Value.browseKey(key) == SFX .. ":of the Whale", "browse suffix named from a check's link")
    ns.Value.clear()
    local cv = ns.Value.cheapestVersion(SFX, today)
    check(cv and cv.market == 100000 and ns.Value.cheapestVersion(COMMODITY, today) == nil,
        "an unnamed browse suffix is judged against the item's cheapest priced version")
    check(ns.Value.hasVersions(SFX) and not ns.Value.hasVersions(COMMODITY), "items priced per suffix before are known")
    local L = ns.loads
    local a0, n0, f0 = L.asked, L.answered, L.failed
    local realLoad = C_Item.RequestLoadItemDataByID
    C_Item.RequestLoadItemDataByID = function() end -- answers come by the events below
    ns.requestLoad(424242); ns.requestLoad(424242); ns.requestLoad(424243)
    C_Item.RequestLoadItemDataByID = realLoad
    fire("ITEM_DATA_LOAD_RESULT", 424242, true)
    fire("GET_ITEM_INFO_RECEIVED", 424243, false)
    fire("GET_ITEM_INFO_RECEIVED", 515151, true) -- not ours: not counted
    check(L.asked == a0 + 2 and L.answered == n0 + 1 and L.failed == f0 + 1, "item loads counted once per item")
    check(ns.Value.browseKey({ itemID = SFX, itemSuffix = 0 }) == SFX and ns.Value.browseKey({ itemID = COMMODITY, itemSuffix = 3 }) == COMMODITY,
        "no suffix, or not gear: per item")
    -- no suffix number in the link: the name in the link, else the scan's own name
    local V = ns.Value
    check(V.priceKey(SFX, 0, "|cnIQ2:|Hitem:" .. SFX .. "::::::::|h[Bandit Cloak of the Eagle]|h|r") == SFX .. ":of the Eagle",
        "suffix from the link's name")
    check(V.priceKey(SFX, 0, "|cnIQ2:|Hitem:" .. SFX .. "::::::::|h[Bandit Cloak]|h|r", "Bandit Cloak of the Owl")
        == SFX .. ":of the Owl", "suffix from the scan's name")
    check(V.priceKey(SFX, 0, nil, "Bandit Cloak") == SFX and V.priceKey(COMMODITY, 7) == COMMODITY,
        "no suffix, or not gear: per item")
    -- the item's own name not loaded: a known version takes its name's last "of ..." part
    check(V.priceKey(SFX2, 0, nil, "Raider Belt of the Bear", true) == SFX2 .. ":of the Bear"
        and V.priceKey(SFX2, 0, nil, "Raider Belt of the Bear") == SFX2
        and V.priceKey(SFX2, 0, nil, "Raider Belt", true) == SFX2, "unloaded base: suffix from the name's last 'of'")
    check(P.bonusOf("|cnIQ2:|Hitem:863::::::::38:1490:::1:12726::::::|h[Gloom Reaper of the Wolf]|h|r") == "12726"
        and P.bonusOf("|Hitem:12031::::::::38:1490::11:1:12728:::::|h[x]|h") == "12728"
        and P.bonusOf("|Hitem:5::::::::38:1490:::2:7:-9|h[x]|h") == "7.-9"
        and P.bonusOf("|Hitem:5::::::::40|h[x]|h") == nil and P.bonusOf(nil) == nil, "bonus IDs read from links")
    -- a key name the AH answers later (ITEM_KEY_ITEM_INFO_RECEIVED) is read from its cache then
    local realKI = C_AuctionHouse.GetItemKeyInfo
    local answered = false
    C_AuctionHouse.GetItemKeyInfo = function(key)
        if key.itemID == SFX2 then return answered and { itemName = "Raider Belt of the Boar", quality = 2 } or nil end
        return realKI(key)
    end
    local lateKey = { itemID = SFX2, itemSuffix = 4242, itemLevel = 30 }
    local late0 = V.lookups.keyLate
    check(V.browseKey(lateKey) == nil, "key name not cached: asked, no name yet")
    answered = true
    fire("ITEM_KEY_ITEM_INFO_RECEIVED", SFX2)
    C_AuctionHouse.GetItemKeyInfo = realKI
    check(ns.db.suffixNames[SFX2 .. ":4242"] == SFX2 .. ":of the Boar" and V.lookups.keyLate == late0 + 1
        and V.browseKey(lateKey) == SFX2 .. ":of the Boar", "late key name answer learned")
    -- vendor flips need 10s, not the 5g of a resale
    local vd = ns.Deals.evaluate(VENDOR, "item", { { u = 5000, c = 1, auctionID = 1 } }, { vendor = 10000 },
        ns.db.settings, 1e9)
    check(vd and vd.reason == "vendor" and vd.profit == 5000, "a 50s vendor flip is offered")
    check(ns.Deals.evaluate(VENDOR, "item", { { u = 9500, c = 1, auctionID = 1 } }, { vendor = 10000 },
        ns.db.settings, 1e9) == nil, "a 5s vendor flip is not")
    -- resale ceiling: worth at most the first listing left after ours (Sacred Cloth Leggings, 0.2.22:
    -- 17g 98s against a 14-day 28g 65s, with a wall at 17g 99s behind it)
    check(P.nextUnit({ { u = 5, c = 2 }, { u = 7, c = 1, own = true }, { u = 9, c = 3 } }, 2) == 9
        and P.nextUnit({ { u = 5, c = 2 } }, 2) == nil and P.nextUnit({ { u = 5, c = 3 } }, 2) == 5,
        "next unit after a pick (own listings skipped)")
    local mv = { market = 286500, vendor = 0, rate = 10 }
    local function gearRows(list)
        local out = {}
        for i, u in ipairs(list) do out[i] = { u = u, c = 1, auctionID = 100 + i } end
        return out
    end
    check(ns.Deals.evaluate(VENDOR, "item", gearRows({ 179800, 179900, 179900, 179900, 184999 }), mv,
        ns.db.settings, 1e9) == nil, "a wall right behind: the market has come down, no deal")
    local cd = ns.Deals.evaluate(VENDOR, "item", gearRows({ 120000, 280000 }), mv, ns.db.settings, 1e9)
    check(cd and #cd.auctions == 1 and cd.market == 280000, "a real snipe: valued at the next listing (28g)")
    cd = ns.Deals.evaluate(VENDOR, "item", gearRows({ 120000, 120000, 280000 }), mv, ns.db.settings, 1e9)
    check(cd == nil, "two cheap ones at the same price: a bulk, no deal (0.2.52: one listing per resale)")
    check(ns.Deals.evaluate(VENDOR, "item", gearRows({ 120000, 120000, 120000, 120000, 280000 }), mv,
        ns.db.settings, 1e9) == nil, "more cheap ones than we'd buy (maxCopies 3): no deal")
    cd = ns.Deals.evaluate(VENDOR, "item", gearRows({ 120000 }), mv, ns.db.settings, 1e9)
    check(cd and cd.market == 286500, "the only listing: the 14-day value stands")
    -- a bucket of identical auctions (quantity 6): buying one leaves 5 at that price (Pattern: Warbear
    -- Harness, 0.2.44: 6 at 5g20, 1 at 5g30, 3 at 5g55, then 9g; valued at 9g, +3g10 shown)
    local harness = { { u = 52054, c = 6, auctionID = 1 }, { u = 53054, c = 1, auctionID = 2 },
        { u = 55555, c = 3, auctionID = 3 }, { u = 90000, c = 1, auctionID = 4 }, { u = 94500, c = 1, auctionID = 5 } }
    local mfloor = ns.db.settings.minProfit
    ns.db.settings.minProfit = 10000 -- 1g, as in that run
    check(ns.Deals.evaluate(14010, "item", harness, { market = 90000, vendor = 0, rate = 26.6 }, ns.db.settings, 1e9) == nil,
        "a bucket's other copies cap the resale: no deal")
    items[14011] = { name = "Stacked Thing", vendor = 0, stack = 20, classID = 7 }
    cd = ns.Deals.evaluate(14011, "item", { { u = 52054, c = 5, auctionID = 1 }, { u = 90000, c = 1, auctionID = 4 } },
        { market = 90000, vendor = 0, rate = 26.6 }, ns.db.settings, 1e9)
    check(cd and cd.market == 90000, "a stackable item's quantity is one auction's stack: nothing left behind")
    cd = ns.Deals.evaluate(14010, "item", { { u = 52054, c = 1, auctionID = 1 }, { u = 90000, c = 1, auctionID = 4 } },
        { market = 90000, vendor = 0, rate = 26.6 }, ns.db.settings, 1e9)
    check(cd and cd.market == 90000, "a single cheap copy before 9g is still a deal")
    ns.db.settings.minProfit = mfloor
    check(ns.Deals.evaluate(COMMODITY, "commodity", { { u = 8000, c = 20 }, { u = 9000, c = 100 } },
        { market = 20000, vendor = 0, rate = 100 }, ns.db.settings, 1e9) == nil, "commodity wall right behind: no deal")
    cd = ns.Deals.evaluate(COMMODITY, "commodity", { { u = 8000, c = 20 }, { u = 19000, c = 100 } },
        { market = 20000, vendor = 0, rate = 100 }, ns.db.settings, 1e9)
    check(cd and cd.qty == 20 and cd.market == 19000, "commodity snipe: valued at the next unit")
    -- the full scan's first look uses the same ceiling, so a wall costs no deal search
    local lim = ns.Value.limitAt(mv, gearRows({ 179800, 179900, 179900, 179900, 179900 }), GEAR)
    check(lim and lim < 179800, "full scan: a wall behind the cheapest is not a candidate")
    lim = ns.Value.limitAt(mv, gearRows({ 120000, 280000 }), GEAR)
    check(lim and lim >= 120000, "full scan: a real snipe is")
    -- disenchant cap: the main material's room; used up, the next best value (here none) takes over
    local realRoom = ns.Value.deRoom
    local deVal = { vendor = 0, de = 100000, deLikely = 100000, deMat = 1, dePer = 2, day = today }
    ns.Value.deRoom = function() return 2, 5 end
    local dd = ns.Deals.evaluate(GEAR, "item", { { u = 50000, c = 1, auctionID = 1 } }, deVal, ns.db.settings, 1e9)
    check(dd and dd.reason == "disenchant" and dd.room == 2 and dd.full == 5, "disenchant deal shows its room")
    ns.Value.deRoom = function() return 0, 5 end
    check(ns.Deals.evaluate(GEAR, "item", { { u = 50000, c = 1, auctionID = 1 } }, deVal, ns.db.settings, 1e9) == nil,
        "room used up: no disenchant deal")
    deVal.vendor = 60000
    dd = ns.Deals.evaluate(GEAR, "item", { { u = 50000, c = 1, auctionID = 1 } }, deVal, ns.db.settings, 1e9)
    check(dd and dd.reason == "vendor", "room used up: the vendor price still counts")
    deVal.vendor = 0
    ns.Value.deRoom = function() return nil end
    dd = ns.Deals.evaluate(GEAR, "item", { { u = 50000, c = 1, auctionID = 1 } }, deVal, ns.db.settings, 1e9)
    check(dd and dd.reason == "disenchant" and dd.room == nil, "material sale speed unknown: no cap")
    ns.Value.deRoom = realRoom
    -- the real room: material sales from saved data, recent disenchant buys saved per realm
    local MAT = 55555
    ns.realm.items[MAT] = { [today] = { p = { 1000 }, s = { 0.1 }, sold = 10, secs = 86400 } }
    local r1, f1 = ns.Value.deRoom(MAT, 2, today)
    ns.Value.noteDE(MAT, 2, 3)
    local r2 = ns.Value.deRoom(MAT, 2, today)
    check(r1 == 10 and f1 == 10 and r2 == 7, "room from the material's sales, less recent disenchant buys")
    ns.realm.deBuys[MAT][1][1] = wall - 3 * 86400 -- older than deSellDays: no longer counted
    check(ns.Value.deRoom(MAT, 2, today) == 10, "old disenchant buys stop counting")
    local db2 = ns.Data.load({ version = ns.Data.VERSION, realms = { R = { items = {}, deBuys = {
        [MAT] = { { wall, 2 } }, [7] = { { "x", 1 } }, junk = {} } } } }, today)
    check(db2.realms.R.deBuys[MAT] and db2.realms.R.deBuys[7] == nil and db2.realms.R.deBuys.junk == nil,
        "saved disenchant buys checked on load")
    -- a material's price: the 14-day value, or its newest day when that is lower (a falling market)
    local MAT2, MAT3 = 55556, 55557
    local function d(v) return { p = { v }, s = { 0.1 } } end
    ns.realm.items[MAT2] = { [today - 2] = d(1000), [today - 1] = d(1000), [today] = d(500) }
    ns.realm.items[MAT3] = { [today - 2] = d(1000), [today - 1] = d(1000), [today] = d(1200) }
    check(ns.Value.matPrice(MAT2, today) == 475, "falling material priced by its newest day (500 less the cut)")
    check(ns.Value.matPrice(MAT3, today) == 950, "rising material keeps the 14-day value (1000 less the cut)")
    ns.realm.items[MAT], ns.realm.deBuys[MAT], ns.realm.items[MAT2], ns.realm.items[MAT3] = nil, nil, nil, nil
    ns.Deals.clear()
end

-- Browse rounds: paged, a cheap row makes a candidate, gear keys are learned.
ns.Deals.clear()
local CHEAPV = 9000
items[CHEAPV] = { name = "Golden Idol", vendor = 300000 }
searchResults[CHEAPV] = { item = { { 100000, 1, 6666 } } }
browseAll = {
    { itemKey = { itemID = 10001, itemLevel = 0 }, minPrice = 999999 },
    { itemKey = { itemID = 10002, itemLevel = 0 }, minPrice = 999999 },
    { itemKey = { itemID = DEGEAR, itemLevel = 25 }, minPrice = 999999 },
    { itemKey = { itemID = CHEAPV, itemLevel = 0 }, minPrice = 100000 }, -- 10g, vendors for 30g
    { itemKey = { itemID = 10003, itemLevel = 0 }, minPrice = 999999 },
}
local pages = #callsNamed("RequestMoreBrowseResults")
ns.setRunning(true)
wall = wall + 10 -- keep the full scan on cooldown
ns.db.lastReplicate = wall
for _ = 1, 60 do tick(1) end
check(#callsNamed("RequestMoreBrowseResults") - pages >= 2, "browse round pages through the house")
check(ns.Browse.last and ns.Browse.last.items == 5 and ns.Browse.last.found == 0,
    "browse rounds repeat; the same item at the same price is not queued again")
check(ns.Deals.list[1] and ns.Deals.list[1].id == CHEAPV and ns.Deals.list[1].reason == "vendor", "browse candidate checked into a deal")
-- A round that outlasts the top deal's freshness lets its re-check in between pages, and still finishes.
do
    ns.db.settings.recheckAge = 1 -- due every 0.6 s: any round of several pages outlasts it
    local from = #calls
    local rounds0 = ns.Browse.rounds or 0
    for _ = 1, 60 do tick(1) end
    local between, inRound = false, false
    for i = from + 1, #calls do
        local c = calls[i]
        if c.name == "SendBrowseQuery" and c.args[1].searchString == "" then
            inRound = true
        elseif c.name == "SendSearchQuery" and inRound and c.args[1].itemID == CHEAPV then
            for j = i + 1, #calls do
                if calls[j].name == "RequestMoreBrowseResults" then between = true break end
                if calls[j].name == "SendBrowseQuery" then break end
            end
        end
    end
    check(between, "top deal re-checked between a browse round's pages")
    check((ns.Browse.rounds or 0) > rounds0 and ns.Browse.last.pages == 3, "the round still finishes all its pages")
    ns.db.settings.recheckAge = 8
end
-- the learned gear key is searched directly (no name lookup) next time
local browsesBefore = 0
for _, c in ipairs(callsNamed("SendBrowseQuery")) do if c.args[1].searchString ~= "" then browsesBefore = browsesBefore + 1 end end
ns.setRunning(false)
ns.Deals.check(DEGEAR, true)
tick(10)
local browsesAfter = 0
for _, c in ipairs(callsNamed("SendBrowseQuery")) do if c.args[1].searchString ~= "" then browsesAfter = browsesAfter + 1 end end
check(browsesAfter == browsesBefore, "gear key from the browse round reused")
-- the player's own browse interrupts a round
ns.setRunning(true)
for _ = 1, 30 do tick(1) end
check(ns.UI.scanLine():find("%a+ %d+ items %d+s") or ns.UI.scanLine():find("%a+ took %d+s"), "round progress shown")
for _ = 1, 30 do tick(1) end
C_AuctionHouse.SendBrowseQuery({ searchString = "Linen" }) -- the player's own search
for _ = 1, 5 do tick(1) end
check(not ns.Browse.running() or ns.AH.pauseUntil > clock, "player search pauses the sniper")
check((ns.Browse.rounds or 0) >= 1, "completed rounds counted")
check(ns.Browse.last.pages == 3 and ns.Browse.last.ids == 5 and ns.Browse.last.answerWait > 0, "round timing recorded")
check(ns.AH.pausedBy.SendBrowseQuery == 1, "pause recorded by caller")
local printed = {}
local realAdd = DEFAULT_CHAT_FRAME.AddMessage
DEFAULT_CHAT_FRAME.AddMessage = function(_, m) printed[#printed + 1] = m end
SlashCmdList.FOREVERSNIPER("status")
DEFAULT_CHAT_FRAME.AddMessage = realAdd
local all = table.concat(printed, "\n")
check(all:find("checked, not a deal: ") ~= nil, "status shows why checks found no deal")
-- (3, not 4: the foreign scan's ":6" version went, 0.2.68's Short time-left case; 1 left out, not 2:
-- that look had the never-linked row out)
check(all:find("3 versions priced separately") and all:find("1 left out"), "status: gear versions priced per suffix")
SlashCmdList.FOREVERSNIPER("report")
local rep = ns.UI.reportText or ""
check(not rep:find("|4") and rep:find("%dm %d%ds ago"), "report: plain time format")
check(rep:find("server lookups during it: %d+ key names asked") and rep:find("s per page%)"), "report: lookups and throttle per page per round")
check(rep:find("^Forever Sniper test report") and rep:find("where the time went") and rep:find("census")
    and not rep:find("|c%x%x%x%x%x%x%x%x"), "report window holds status and census, without colour codes")
check(all:find("where the time went") and all:find("paused by other callers: SendBrowseQuery 1"), "status shows round timing")
-- A page that never answers: the round stops early, and says why.
local realMore = C_AuctionHouse.RequestMoreBrowseResults
C_AuctionHouse.RequestMoreBrowseResults = function() end -- the server never answers
local stoppedBefore = ns.Browse.stopped or 0
clock = clock + 20 + ns.AH.BROWSE_KEEP -- past the player's own browse above (0.2.72)
for _ = 1, 250 do tick(1) end -- 25 s
check((ns.Browse.stopped or 0) > stoppedBefore and ns.Browse.lastStop.why == "no answer", "stopped round recorded with its reason")
C_AuctionHouse.RequestMoreBrowseResults = realMore
ns.setRunning(false)

-- Filtered rounds: goods and gear in turn; gear alternates Rare+ and high-level greens, with
-- low-level greens every lowEvery-th gear round; greys/whites replace every vendorEvery-th goods round.
do
    local function roundQueries()
        local out = {}
        for _, c in ipairs(callsNamed("SendBrowseQuery")) do
            if c.args[1].searchString == "" then out[#out + 1] = c.args[1] end
        end
        return out
    end
    local function classesOf(q)
        local t = {}
        for _, c in ipairs(q.itemClassFilters) do t[#t + 1] = c.classID end
        return table.concat(t, ",")
    end
    local F = Enum.AuctionHouseFilter
    for _ = 1, 200 do tick(1) end -- let the last block's unanswered page time out
    ns.Deals.clear()
    ns.Browse.ignored = nil
    ns.Browse.censusBy = {}
    local q0 = #roundQueries()
    local G1, G2, W1, T1 = 11001, 11002, 11003, 11004
    items[G1] = { name = "Green Sword", vendor = 100, classID = 2, quality = 2, reqLevel = 45 }
    items[G2] = { name = "Blue Helm", vendor = 100, classID = 4, quality = 3 }
    items[W1] = { name = "Grey Junk", vendor = 400000, classID = 15, quality = 0 } -- vendor flip
    items[T1] = { name = "Linen Cloth", vendor = 10, classID = 7, quality = 1 }
    searchResults[W1] = { item = { { 100000, 1, 7777 } } }
    browseAll = {
        { itemKey = { itemID = W1, itemLevel = 0 }, minPrice = 100000 },
        { itemKey = { itemID = T1, itemLevel = 0 }, minPrice = 999999 },
        { itemKey = { itemID = G1, itemLevel = 20 }, minPrice = 999999 },
        { itemKey = { itemID = G2, itemLevel = 30 }, minPrice = 999999 },
    }
    honourFilters = true
    ns.db.settings.vendorEvery = 3
    ns.db.settings.lowEvery = 3
    ns.db.settings.greenLevel = 41 -- fixed: the tiny test rounds would tune it down
    local apiU1 = ForeverSniperAPI.Updated()
    ns.setRunning(true)
    for _ = 1, 200 do tick(1) end -- 20 s: several short rounds
    ns.setRunning(false)
    local tp, tat, tun, tsrc = ForeverSniperAPI.Price(T1)
    check(tp == 999999 and tat == wall and tun == nil and tsrc == "goods round" and select(4, ForeverSniperAPI.Price(G1)) ~= "goods round"
        and ForeverSniperAPI.Updated() > apiU1, "ForeverSniperAPI: a goods round's commodity price, Updated up; gear not")
    local wp, _, wun, wsrc = ForeverSniperAPI.Price(W1)
    check(wp == 100000 and wun == 1 and wsrc == "deal check", "ForeverSniperAPI: the round's deal check of the junk flip")
    ns.db.settings.greenLevel = 0
    local qs = roundQueries()
    local kinds = {}
    for i = q0 + 1, #qs do
        local q = qs[i]
        local cl = classesOf(q)
        if cl == "2,4" and q.filters[1] == F.RareQuality then
            kinds[#kinds + 1] = "rare"
            check(#q.filters == 3 and not q.minLevel and not q.maxLevel, "rare round: Rare and above, every level")
        elseif cl == "2,4" and q.minLevel and not q.maxLevel then
            kinds[#kinds + 1] = "greenHigh"
            check(#q.filters == 1 and q.filters[1] == F.UncommonQuality and q.minLevel == 41 and not q.maxLevel,
                "greenHigh round: Uncommon from level 41")
        elseif cl == "2,4" and q.maxLevel then
            kinds[#kinds + 1] = "greenLow"
            check(#q.filters == 1 and q.maxLevel == 40 and q.minLevel == 21, "greenLow round: Uncommon 21-40")
        elseif cl == "7,9" then
            kinds[#kinds + 1] = "goods"
            check(#q.filters == 0, "goods round: every quality (trade goods are mostly white)")
        elseif cl == "" then
            kinds[#kinds + 1] = "vendor"
            check(#q.filters == 2 and q.filters[1] == F.PoorQuality, "vendor round: greys and whites only")
        end
    end
    local seq = table.concat(kinds, " ")
    -- rare before each of the others; between rares, goods (or vendor) and big gear rounds take turns
    local alternate, rareFirst = #kinds >= 8, #kinds >= 8
    local others = {}
    local phase = kinds[1] == "rare" and 1 or 0 -- the cycle may be caught mid-way
    for i, k in ipairs(kinds) do
        if (i % 2 == phase) ~= (k == "rare") then rareFirst = false end
        if k ~= "rare" then others[#others + 1] = k end
    end
    -- (the first is Start's extra greenHigh round, outside the cycle: what follows it depends on
    -- where the cycle stood)
    for i = 2, #others - 1 do
        local a, b = others[i] == "goods" or others[i] == "vendor", others[i + 1] == "goods" or others[i + 1] == "vendor"
        if a == b then alternate = false end
    end
    check(rareFirst, "Rare+ round before every other round: " .. seq)
    -- the full cycle: 4 x lcm(vendorEvery 3, midEvery 3, lowEvery 3) = 12 rounds here; the order
    -- really repeats every 12, and the position is shown
    local x, n = ns.Browse.cycle()
    check(n == 12 and x >= 1 and x <= 12 and ns.UI.scanLine():find("round " .. x .. "/12", 1, true),
        "cycle position shown: round " .. tostring(x) .. " of " .. tostring(n))
    local repeats = #kinds >= 2 * n + 1
    for i = n + 1, #kinds - n do
        if kinds[i] ~= kinds[i + n] then repeats = false end
    end
    check(repeats, "round order repeats every cycle (" .. #kinds .. " rounds seen)")
    ns.db.settings.vendorEvery, ns.db.settings.midEvery, ns.db.settings.lowEvery = 5, 3, 5
    check(select(2, ns.Browse.cycle()) == 60, "default settings: a 60-round cycle")
    local l1, l2 = ns.UI.scanLine():match("^([^\n]*)\n(.*)$")
    check(l1 and l1:find("full scan") and not l1:find("|", 1, true) and l2:find("^round %d+/60 "),
        "header: full scan alone on line 1, line 2 starts with the round\n" .. ns.UI.scanLine())
    check(alternate and seq:find("rare") and seq:find("greenHigh") and seq:find("greenLow") and seq:find("vendor"),
        "round cycle: " .. seq)
    check(ns.Browse.lastBy.rare and ns.Browse.lastBy.rare.items == 1 and ns.Browse.lastBy.greenHigh.items == 1
        and ns.Browse.lastBy.greenLow.items == 0, "split rounds read only their rows")
    check(ns.Browse.lastBy.goods and ns.Browse.lastBy.goods.items == 1, "goods round sees the white cloth")
    check(ns.Browse.ignored == nil, "honoured filters are not flagged")
    local found
    for _, d in ipairs(ns.Deals.list) do if d.id == W1 and d.reason == "vendor" then found = true end end
    check(found, "vendor round finds a grey vendor flip")
    local vr = ns.Browse.vendorRows
    check(vr.rounds >= 1 and vr.grey >= 1 and vr.white >= 1, "vendor rounds count their grey and white rows")
    C_Item.GetItemQualityByID = function(id) return items[id] and items[id].quality end
    do -- 0.2.71: quality from the item cache first; the AH's key cache only when that has none, and
        -- never while the player uses the game's AH window
        local qo, realKI, kc = ns.Browse.qualityOf, C_AuctionHouse.GetItemKeyInfo, 0
        C_AuctionHouse.GetItemKeyInfo = function() kc = kc + 1; return { quality = 3 } end
        check(qo({ itemID = W1 }) == items[W1].quality and kc == 0, "quality from the item cache: no AH key lookup")
        local realQ = C_Item.GetItemQualityByID
        C_Item.GetItemQualityByID = function() return nil end
        check(qo({ itemID = W1 }) == 3 and kc == 1, "item cache empty: the AH's key cache")
        ns.AH.pauseUntil = clock + 5
        check(qo({ itemID = W1 }) == nil and kc == 1, "the player's AH use: no AH key lookup")
        ns.AH.pauseUntil = 0
        C_Item.GetItemQualityByID = realQ
        C_AuctionHouse.GetItemKeyInfo = realKI
    end
    ns.Deals.clear()
    ns.Deals.candidate(W1, nil, 100000, 300000, "vendor")
    check(ns.Deals.found["vendor grey"] == 1 and ns.Deals.queueOrder()[1] == W1, "a grey candidate's source says grey")
    ns.Deals.clear()
    C_Item.GetItemQualityByID = nil
    -- /snipe census: the last gear round by quality and green required level
    local cen = {}
    ns.Browse.censusReport(function(m) cen[#cen + 1] = m end)
    local ctext = table.concat(cen, "\n")
    check(ctext:find("rounds: 2 rows, 2 items") and ctext:find("Uncommon: 1 rows")
        and ctext:find("Rare: 1 rows") and ctext:find("41%-45: 1 rows.*greenHigh starts here"), "census counts: " .. ctext)
    -- a rare round's item whose quality isn't loaded counts as Rare and above (the round's filter)
    items[G2].unloaded, items[G2].hiddenQ = true, true
    cen = {}
    local loads0 = ns.loads.asked
    ns.Browse.censusReport(function(m) cen[#cen + 1] = m end)
    items[G2].unloaded, items[G2].hiddenQ = nil, nil
    ctext = table.concat(cen, "\n")
    check(ctext:find("Rare and above: 1 rows.*own filter") and not ctext:find("not loaded yet %(asked")
        and ns.loads.asked == loads0, "census: unloaded rare-round items count as Rare and above: " .. ctext)
    -- a green round's item that never loaded still counts, under the round's level range
    items[G1].unloaded = true
    cen = {}
    ns.Browse.censusReport(function(m) cen[#cen + 1] = m end)
    items[G1].unloaded = nil
    ctext = table.concat(cen, "\n")
    check(ctext:find("41%-60 %(items not loaded yet") and ctext:find("Uncommon: 1 rows"), "census: unloaded greens by round range: " .. ctext)
    -- vendorGreys 0: vendor rounds browse whites only; greys are left to the full scan
    ns.db.settings.vendorGreys = 0
    local q1 = #roundQueries()
    ns.setRunning(true)
    for _ = 1, 200 do tick(1) end
    ns.setRunning(false)
    local vq
    local qs2 = roundQueries()
    for i = q1 + 1, #qs2 do
        if classesOf(qs2[i]) == "" then vq = qs2[i] end
    end
    check(vq and #vq.filters == 1 and vq.filters[1] == F.CommonQuality, "vendorGreys 0: vendor round browses whites only")
    ns.db.settings.vendorGreys = 1
    local lines = {}
    ns.status(function(l) lines[#lines + 1] = l end)
    local all = table.concat(lines, "\n")
    check(all:find("vendor rounds: %d+, avg") and all:find("rows by quality: grey %d+")
        and all:find("vendor grey: found %d+, checked %d+ %(avg [%d.]+s%), deals %d+, bought %d+"),
        "report: vendor rounds' greys and grey deals found, checked, bought")
    -- greenHigh's level follows its round time, 5 levels at a time, never above 41
    local B = ns.Browse
    B.level = 41
    B.tuneLevel(20)
    check(B.level == 41, "level never above 41")
    B.tuneLevel(3)
    check(B.level == 36 and ns.db.greenLevel == 36, "fast round: more greens in it")
    B.tuneLevel(9)
    check(B.level == 36, "a round near 10 s keeps the level")
    B.tuneLevel(15)
    check(B.level == 41, "slow round: fewer greens")
    for _ = 1, 20 do B.tuneLevel(1) end
    check(B.level == 11, "level floor 11")
    B.level = 41
    -- greenHigh fixed at 51: greenMid covers 41-50 every midEvery-th big round, greenLow below 41
    -- every lowEvery-th, each in place of a greenHigh; when both fall on one round, greenLow goes first.
    local G3, G4, G5 = 11005, 11006, 11007
    items[G3] = { name = "Green Mace", vendor = 100, classID = 2, quality = 2, reqLevel = 48 }
    items[G4] = { name = "Green Bow", vendor = 100, classID = 2, quality = 2, reqLevel = 53 }
    items[G5] = { name = "Green Boots", vendor = 100, classID = 4, quality = 2, reqLevel = 30 }
    for _, id in ipairs({ G3, G4, G5 }) do
        browseAll[#browseAll + 1] = { itemKey = { itemID = id, itemLevel = 30 }, minPrice = 999999 }
    end
    q0 = #roundQueries()
    ns.db.settings.greenLevel = 51
    ns.db.settings.midEvery = 3
    ns.db.settings.lowEvery = 5
    ns.setRunning(true)
    for _ = 1, 400 do tick(1) end
    ns.setRunning(false)
    qs = roundQueries()
    local big, bad = {}, nil
    for i = q0 + 1, #qs do
        local q = qs[i]
        if classesOf(q) == "2,4" and q.filters[1] == F.UncommonQuality then
            local k = q.minLevel == 51 and not q.maxLevel and "H" or q.minLevel == 41 and q.maxLevel == 50 and "M"
                or q.minLevel == 21 and q.maxLevel == 40 and "L" or "?"
            big[#big + 1] = k
        end
    end
    local bigSeq = table.concat(big)
    local nM, nL = select(2, bigSeq:gsub("M", "")), select(2, bigSeq:gsub("L", ""))
    local nH = #big - nM - nL
    -- per 15 big rounds: 5 greenMid, 3 greenLow, 7 greenHigh
    check(#big >= 15 and not bigSeq:find("?", 1, true) and math.abs(nM - #big / 3) <= 1.5
        and math.abs(nL - #big / 5) <= 1.5 and nH >= #big * 7 / 15 - 2, "big rounds with greenMid: " .. bigSeq)
    check(B.lastBy.greenMid and B.lastBy.greenMid.items == 2 and B.lastBy.greenHigh.items == 1
        and B.lastBy.greenLow.items == 1, "greenMid reads 41-50 (45 and 48), greenHigh 51+, greenLow 21-40")
    local st = {}
    ns.status(function(m) st[#st + 1] = m end)
    check(table.concat(st, "\n"):find("41%-50 every 3rd big round, below 41 every 5th big round"),
        "status names the green bands")
    -- /snipe census levels: one round per band with the AH's level filter
    local G6 = 11008
    items[G6] = { name = "Green Ring", vendor = 100, classID = 4, quality = 2, reqLevel = 58 }
    browseAll[#browseAll + 1] = { itemKey = { itemID = G6, itemLevel = 30 }, minPrice = 999999 }
    local said = {}
    B.bandCensus(function(m) said[#said + 1] = m end)
    q0 = #roundQueries()
    ns.setRunning(true)
    for _ = 1, 200 do tick(1) end
    ns.setRunning(false)
    qs = roundQueries()
    check(qs[q0 + 1] and qs[q0 + 1].minLevel == 41 and qs[q0 + 1].maxLevel == 45 and qs[q0 + 4]
        and qs[q0 + 4].minLevel == 56 and qs[q0 + 4].maxLevel == 60, "level census sends one query per band first")
    local btext = table.concat(said, "\n")
    check(B.bands.done and btext:find("41%-45: 1 rows") and btext:find("46%-50: 1 rows") and btext:find("51%-55: 1 rows")
        and btext:find("56%-60: 1 rows") and btext:find("greenHigh from 51: 2 rows.*greenMid 41%-50"),
        "level census reports each band and each start: " .. btext)
    ns.db.settings.greenLevel, ns.db.settings.midEvery, ns.db.settings.lowEvery = 0, 3, 5
    B.level = 41
    -- the game holds each request 0.5 s: the round says so
    local realReady = C_AuctionHouse.IsThrottledMessageSystemReady
    local held = 0
    C_AuctionHouse.IsThrottledMessageSystemReady = function()
        held = held + 1
        return held % 6 == 0 -- ready on every 6th frame
    end
    local rounds0 = ns.Browse.rounds
    ns.setRunning(true)
    for _ = 1, 150 do tick(1) end
    ns.setRunning(false)
    for _ = 1, 50 do tick(1) end
    C_AuctionHouse.IsThrottledMessageSystemReady = realReady
    local lg = ns.Browse.last
    check(ns.Browse.rounds > rounds0 and lg.throttleWait > 0.3 * lg.pages and lg.throttleWait <= lg.queueWait + 1e-9,
        ("throttle wait recorded: %.2fs over %d pages, %.2fs waiting"):format(lg.throttleWait, lg.pages, lg.queueWait))
    -- /snipe filtertest: both checks pass on a server that honours the filters
    local printed = {}
    local realAdd = DEFAULT_CHAT_FRAME.AddMessage
    DEFAULT_CHAT_FRAME.AddMessage = function(_, m) printed[#printed + 1] = m end
    SlashCmdList.FOREVERSNIPER("filtertest")
    tick(10)
    local out = table.concat(printed, "\n")
    check(select(2, out:gsub("honoured", "")) == 2, "filter test: both filters honoured")
    -- qualities not loaded yet: it asks for them and judges after they arrive
    items[G1].hiddenQ, items[G2].hiddenQ = true, true
    printed = {}
    SlashCmdList.FOREVERSNIPER("filtertest")
    tick(5)
    check(#printed == 2, "filter test waits for item qualities before judging")
    tick(30)
    out = table.concat(printed, "\n")
    check(select(2, out:gsub("honoured", "")) == 2 and out:find("0 not known"), "filter test judges once loaded: " .. out)
    -- ...and says IGNORED when the server sends everything back
    honourFilters = false
    printed = {}
    SlashCmdList.FOREVERSNIPER("filtertest")
    tick(10)
    out = table.concat(printed, "\n")
    DEFAULT_CHAT_FRAME.AddMessage = realAdd
    check(select(2, out:gsub("IGNORED", "")) == 2, "filter test: ignored filters reported: " .. out)
    -- A server that ignores the category filter: rounds notice and go unfiltered.
    browseAll = {}
    for i = 1, 30 do
        local id = 12000 + i
        items[id] = { name = "Misc " .. i, vendor = 1, classID = 15, quality = 1 }
        browseAll[i] = { itemKey = { itemID = id, itemLevel = 0 }, minPrice = 999999 }
    end
    ns.db.settings.vendorEvery = 0
    q0 = #roundQueries()
    ns.setRunning(true)
    for _ = 1, 200 do tick(1) end
    ns.setRunning(false)
    check(ns.Browse.ignored ~= nil, "ignored category filter detected")
    qs = roundQueries()
    check(#qs > q0 and classesOf(qs[#qs]) == "" and #qs[#qs].filters == 0, "rounds go unfiltered after that")
    ns.Browse.ignored = nil
    ns.db.settings.vendorEvery = 5
    browseAll = {}
end

-- The full scan waits for a quiet AH, gives up early on a spoiled wait, and still reads a late answer.
ns.Deals.clear()
browseAll = {}
ns.setRunning(true)
for _ = 1, 30 do tick(1) end -- let any round finish
wall = wall + 2000
ns.db.lastReplicate = wall - 1000
ns.AH.pauseUntil = clock + 5 -- someone just searched
local calls0 = #callsNamed("ReplicateItems")
tick(10) -- 1 s
check(#callsNamed("ReplicateItems") == calls0, "no full scan call into a busy AH")
clock = clock + 6
tick(2)
check(#callsNamed("ReplicateItems") == calls0 + 1 and ns.Scan.state == "waiting", "called once the AH is quiet")
C_AuctionHouse.SendSearchQuery({ itemID = 10001, itemLevel = 0 }) -- another addon searches during the wait
pendingAnswers = {}
clock = clock + 121
tick(2)
check(ns.Scan.state == "idle" and ns.Scan.watch and not ns.Scan.blocking(), "spoiled wait ends after 2 minutes; searching resumes")
check(ns.UI.scanLine():find("late answer"), "window says it still watches for the answer")
local scans0 = ns.realm.scans
replicate[#replicate + 1] = { 6003, 1, 100, "late" } -- the answer comes after all
clock = clock + 3
tick(2)
check(ns.Scan.state == "waiting" and ns.Scan.watch == nil, "late answer noticed")
check(not ns.UI.tiles()[1].sub:find("lost at", 1, true), "a late answer: no lost time shown")
clock = clock + 6
n = 0
repeat tick(1, 0.016); n = n + 1 until ns.Scan.state == "idle" or n > 5000
check(ns.realm.scans == scans0 + 1 and ns.Scan.last.source == "our, late", "late answer read")
do -- 0.2.116: an answer with no rows at all, nobody else searching: taken as lost after 90 s
    local log = ns.db.scanLog
    local spoiled = log[#log]
    check(spoiled.by == "our" and spoiled.late and spoiled.wait and spoiled.wait > 121 and spoiled.lost == nil,
        "the call's log: the late answer's wait")
    for i = #log, 1, -1 do log[i] = nil end
    log[1] = { at = wall - 9000, by = "our", wait = 21 }
    log[2] = { at = wall - 8000, by = "our", wait = 7 }
    log[3] = { at = wall - 7000, by = "our", lost = "no answer in 10 minutes" }
    log[4] = { at = wall - 6000, by = "our", wait = 23 }
    check(ns.Scan.silentWait() == 90, "answers in 7-23 s here: lost after 90 s (4x the median 21, never under 90)")
    log[5] = { at = wall - 5000, by = "our", wait = 60 }
    log[6] = { at = wall - 4000, by = "our", wait = 70 }
    log[7] = { at = wall - 3500, by = "our", wait = 80 }
    check(ns.Scan.silentWait() == 240, "slower answers: a longer wait (4x the median 60)")
    log[8] = { at = wall - 3000, by = "our", wait = 1 }
    log[9] = { at = wall - 2500, by = "our", wait = 1 }
    log[10] = { at = wall - 2400, by = "our", wait = 1 }
    check(ns.Scan.silentWait() == 90, "only the last 5 answers count")
    for i = #log, 1, -1 do log[i] = nil end
    log[1], log[2] = { at = 1, by = "our", wait = 20 }, { at = 2, by = "our", wait = 40 }
    check(ns.Scan.silentWait() == 120, "two answers: 4x their mean")
    for i = #log, 1, -1 do log[i] = nil end
    check(ns.Scan.silentWait() == 90, "no answers known: 90 s")
    wall = wall + 2000
    ns.db.lastReplicate = wall - 1000
    ns.AH.pauseUntil = 0
    local c0 = #callsNamed("ReplicateItems")
    tick(2)
    check(#callsNamed("ReplicateItems") == c0 + 1 and ns.Scan.state == "waiting", "called")
    local e = log[#log]
    check(e.by == "our" and e.gap == 1000 and e.wait == nil and e.at == wall, "the call logged, 1000 s after the last")
    clock = clock + 89
    tick(2)
    check(ns.Scan.state == "waiting", "89 s without a row: still waiting")
    clock = clock + 2
    tick(2)
    check(ns.Scan.state == "idle" and ns.Scan.watch and not ns.Scan.blocking() and e.lost == "answer lost? sniping meanwhile",
        "91 s without a row and nobody else searching: lost, searching resumes, still watching")
    check(ns.Scan.last.failed:find("no rows in 91s", 1, true) and ns.Scan.last.short == "answer lost? sniping meanwhile",
        "the window says why")
    clock = clock + 9 -- 100 s after the call: the rows come after all
    replicate[#replicate + 1] = { 6005, 1, 100, "late2" }
    tick(2)
    check(ns.Scan.state == "waiting" and ns.Scan.watch == nil, "late answer noticed at 100 s")
    clock = clock + 6
    local k = 0
    repeat tick(1, 0.016); k = k + 1 until ns.Scan.state == "idle" or k > 5000
    check(ns.Scan.last.source == "our, late" and e.late and e.wait >= 100 and e.lost == nil, "and read like any other")
    -- rows coming in: not lost, however long the list takes to settle
    wall = wall + 2000
    ns.db.lastReplicate = wall - 1000
    tick(2)
    check(ns.Scan.state == "waiting", "called again")
    clock = clock + 50
    replicate[#replicate + 1] = { 6006, 1, 100, "part" }
    tick(2)
    local realX = ns.Scan.SILENT_X
    ns.Scan.SILENT_X = 0.5 -- the lost limit at 90 s
    clock = clock + 45
    replicate[#replicate + 1] = { 6007, 1, 100, "part" }
    tick(2)
    check(ns.Scan.state == "waiting" and ns.Scan.watch == nil, "rows coming in at 95 s: still waiting for the rest")
    ns.Scan.SILENT_X = realX
    clock = clock + 6
    k = 0
    repeat tick(1, 0.016); k = k + 1 until ns.Scan.state == "idle" or k > 5000
    check(ns.Scan.last.source == "our" and log[#log].wait >= 95, "read")
    -- another addon's call, its addon told by the call stack
    check(ns.AH.callerAddon("Interface/AddOns/ForeverSniper/AH.lua:210: in function <...>\n"
        .. "[C]: in function `ReplicateItems'\nInterface\\AddOns\\CheapUpgrades\\Scanner.lua:55: in function") == "CheapUpgrades"
        and ns.AH.callerAddon("[C]: ?") == nil and ns.AH.callerAddon(nil) == nil, "the calling addon from the stack")
    wall = wall + 100
    _G.debugstack = function() return "Interface/AddOns/ForeverSniper/AH.lua:210: in function <...>\n"
        .. "[C]: in function `ReplicateItems'\nInterface/AddOns/CheapUpgrades/Scanner.lua:55: in function" end
    C_AuctionHouse.ReplicateItems() -- another addon's call, through the hook
    _G.debugstack = nil
    local f = log[#log]
    check(ns.Scan.state == "waiting" and f.by == "CheapUpgrades" and ns.Scan.waitInfo().source == "CheapUpgrades's",
        "another addon's call logged by name")
    wall = wall + 5
    ns.Scan.onForeignReplicate()
    check(f.lost == "another call replaced it" and log[#log].by == "another addon", "a second call while waiting replaces the first")
    check(ns.Scan.silentWait() > 300, "the slow answers just read (about 100 s): a longer wait before taking one as lost")
    clock = clock + ns.Scan.silentWait() + 1
    tick(2)
    check(ns.Scan.state == "idle" and log[#log].lost == "answer lost? sniping meanwhile", "lost as well: "
        .. ns.Scan.state .. " " .. tostring(log[#log].lost) .. " " .. tostring(ns.Scan.last.failed))
    clock = clock + 601
    tick(2)
    check(ns.Scan.watch == nil, "the watch ends after 10 minutes")
    -- the list changes with no call seen: someone called a copy kept from before the hook
    tick(2)
    clock = clock + 3
    tick(2)
    check(ns.Scan.state == "idle", "an unchanged list: nothing")
    wall = wall + 300
    replicate[#replicate + 1] = { 6008, 1, 100, "unseen" }
    clock = clock + 3
    tick(2)
    check(ns.Scan.state == "waiting" and ns.db.lastReplicate == wall and log[#log].by == "unseen caller"
        and log[#log].gap == 300, "an answer nobody called for: its call starts the cooldown, and it is read")
    clock = clock + 6
    k = 0
    repeat tick(1, 0.016); k = k + 1 until ns.Scan.state == "idle" or k > 5000
    check(ns.Scan.last.source == "an unseen caller's" and log[#log].read and log[#log].wait == nil, "read; its call's time unknown")
    clock = clock + 3
    tick(2)
    check(ns.Scan.state == "idle", "the list it read is no new answer")
    local out = {}
    local realPrint = ns.print
    ns.print = function(t) out[#out + 1] = t end
    SlashCmdList.FOREVERSNIPER("status")
    ns.print = realPrint
    local txt = table.concat(out, "\n")
    check(txt:find("full scan calls (last 5): 2 without an answer; answer taken as lost after", 1, true)
        and txt:find("s without a row; others' calls: CheapUpgrades 1, another addon 1, unseen caller 1", 1, true)
        and txt:find(" our, 16m 40s after the last call: answer in 1", 1, true)
        and txt:find(" unseen caller, 5m 00s after the last call: read (when it was called isn't known)", 1, true)
        and txt:find(" CheapUpgrades, 1m 4", 1, true) and txt:find(": another call replaced it", 1, true),
        "/snipe status: the calls:\n" .. txt:sub(1, 1200))
    local saved = replicate
    replicate = {}
    clock = clock + 3
    tick(2)
    check(ns.Scan.state == "idle", "an emptied list is no answer")
    replicate = saved
    clock = clock + 3
    tick(2)
    check(ns.Scan.state == "idle", "the same list back: no answer")
    -- the log keeps the last 20 calls; a refused call is logged as such
    for _ = 1, 25 do ns.Scan.onForeignReplicate("x") end
    check(#log == ns.Scan.LOG_MAX and log[#log].by == "x", "the log keeps the last 20 calls")
    local lastLogged = log[#log]
    clock = clock + 601
    tick(2)
    check(ns.Scan.state == "idle", "given up")
    local realRI = C_AuctionHouse.ReplicateItems
    C_AuctionHouse.ReplicateItems = function() error("refused") end
    ns.db.lastReplicate = wall - 1000
    ns.AH.pauseUntil = 0
    tick(2)
    C_AuctionHouse.ReplicateItems = realRI
    check(ns.Scan.state == "idle" and log[#log] ~= lastLogged and log[#log].lost == "refused", "a refused call: logged")
    -- an answer that lands while the last one is still evaluated is no less new
    ns.db.lastReplicate = wall - 1000
    tick(2)
    check(ns.Scan.state == "waiting", "called")
    replicate[#replicate + 1] = { 6009, 1, 100, "next" }
    clock = clock + 6
    repeat tick(1, 0.016) until ns.Scan.state ~= "waiting"
    replicate[#replicate + 1] = { 6011, 1, 100, "unseen2" } -- lands before the reader is done
    k = 0
    repeat tick(1, 0.016); k = k + 1 until ns.Scan.state == "idle" or k > 5000
    clock = clock + 3
    tick(2)
    check(ns.Scan.state == "waiting" and log[#log].by == "unseen caller", "a change from the answer read is noticed: "
        .. ns.Scan.state .. " " .. tostring(ns.Scan.last.failed))
    clock = clock + 6
    k = 0
    repeat tick(1, 0.016); k = k + 1 until ns.Scan.state == "idle" or k > 5000
end
ns.setRunning(false)

-- 0.2.120: our full scan call waits 5 s after the AH window opens; once open, no delay
do
    ns.setRunning(true)
    for _ = 1, 30 do tick(1) end
    fire("AUCTION_HOUSE_CLOSED")
    ns.db.lastReplicate = wall - 1000 -- ready while away from the AH
    ns.AH.pauseUntil = 0
    local c0 = #callsNamed("ReplicateItems")
    fire("AUCTION_HOUSE_SHOW")
    ns.setRunning(true)
    tick(1)
    check(ns.UI.tiles()[1].sub == "|cffffd100waits: the AH opening (5 s)|r" and ns.UI.scanLine():find("full scan ready, starts in 5 s", 1, true),
        "the window says when it starts: " .. tostring(ns.UI.tiles()[1].sub))
    local sent
    for _ = 1, 48 do
        tick(1)
        sent = sent or #callsNamed("ReplicateItems") > c0
    end
    check(not sent and ns.Scan.state == "idle", "no call in the 5 s after the AH opened")
    local k = 0
    repeat tick(1); k = k + 1 until #callsNamed("ReplicateItems") > c0 or k > 600
    check(#callsNamed("ReplicateItems") == c0 + 1 and clock - ns.AH.openedAt >= ns.Scan.OPEN_DELAY
        and clock - ns.AH.openedAt < ns.Scan.OPEN_DELAY + 1, "called once 5 s have passed")
    -- 0.2.121: the card counts the wait, then shows the reading and evaluating done
    local t1 = ns.UI.tiles()[1]
    check(t1.value == "waiting 0:00" and t1.sub == "for the server \194\183 our call \194\183 lost at 1:30",
        "the card: waiting, its time, and when it is taken as lost: " .. t1.value .. " / " .. t1.sub)
    clock = clock + 45
    tick(1)
    local t2, d2 = ns.UI.tiles()
    check(t2[1].value == "waiting 0:45" and math.abs(d2 - 0.5) < 0.01, "counting, the bar half way to lost")
    replicate[#replicate + 1] = { 6012, 1, 100, "open" }
    tick(6)
    t2 = ns.UI.tiles()[1]
    check(t2.sub:find(" rows coming in \194\183 read once they stop", 1, true), "rows coming in: " .. t2.sub)
    clock = clock + 6
    local seen = {}
    k = 0
    repeat
        tick(1, 0.016); k = k + 1
        local t, d = ns.UI.tiles()
        local v = t[1].value
        if v:find("^reading %d+%%$") or v:find("^evaluating %d+%%$") then
            seen[v:match("^%a+")] = seen[v:match("^%a+")] or { v = v, sub = t[1].sub, d = d }
        end
    until ns.Scan.state == "idle" or k > 5000
    check(seen.reading and seen.reading.sub:find("^[%d,]+ of [%d,]+ rows \194\183 %d:%d%d$") and seen.reading.d >= 0,
        "reading: its share done: " .. tostring(seen.reading and (seen.reading.v .. " / " .. seen.reading.sub)))
    check(seen.evaluating and seen.evaluating.sub:find("^[%d,]+ of [%d,]+ items$") and seen.evaluating.d,
        "evaluating: its share done: " .. tostring(seen.evaluating and (seen.evaluating.v .. " / " .. seen.evaluating.sub)))
    -- the AH already open when the cooldown ends: no delay
    ns.db.lastReplicate = wall - ns.Scan.COOLDOWN
    c0 = #callsNamed("ReplicateItems")
    for _ = 1, 30 do tick(1) end
    k = 0
    repeat tick(1); k = k + 1 until #callsNamed("ReplicateItems") > c0 or k > 600
    check(#callsNamed("ReplicateItems") == c0 + 1 and k < 30, "AH open a while: called without the delay (" .. k .. " ticks)")
    replicate[#replicate + 1] = { 6013, 1, 100, "open" }
    clock = clock + 6
    k = 0
    repeat tick(1, 0.016); k = k + 1 until ns.Scan.state == "idle" or k > 5000
    ns.setRunning(false)
end

-- Browse rounds and the full scan: no round while the answer is awaited; rounds go on while it is
-- read; a list that changes under the reader drops that scan and stops rounds during later reads.
do
    ns.Deals.clear()
    browseAll = {
        { itemKey = { itemID = 10001, itemLevel = 0 }, minPrice = 999999 },
        { itemKey = { itemID = 10002, itemLevel = 0 }, minPrice = 999999 },
        { itemKey = { itemID = 10003, itemLevel = 0 }, minPrice = 999999 },
    }
    local function browses() local k = 0 for _, c in ipairs(calls) do if c.name == "SendBrowseQuery" then k = k + 1 end end return k end
    local function untilState(st, dt)
        local k = 0
        repeat tick(1, dt); k = k + 1 until ns.Scan.state == st or k > 6000
        return ns.Scan.state == st
    end
    local function toAnswer()
        wall = wall + 2000
        ns.db.lastReplicate = wall - 1000
        ns.AH.pauseUntil = 0
        check(untilState("waiting"), "scan called")
        replicate[#replicate + 1] = { 6004, 1, 100, "x" .. #replicate } -- the answer arrives
        clock = clock + 6
        return untilState("reading", 0.016)
    end
    ns.setRunning(true)
    local scans0 = ns.realm.scans
    wall = wall + 2000
    ns.db.lastReplicate = wall - 1000
    ns.AH.pauseUntil = 0
    check(untilState("waiting"), "full scan called after the start-up rounds")
    local b0 = browses()
    for _ = 1, 30 do tick(1) end
    check(browses() == b0, "no browse round while the answer is awaited")
    replicate[#replicate + 1] = { 6004, 1, 100, "y" }
    clock = clock + 6
    check(untilState("reading", 0.016), "answer being read")
    local sawRound, k = false, 0
    repeat
        tick(1, 0.016); k = k + 1
        sawRound = sawRound or (ns.Browse.running() and ns.Scan.state ~= "waiting")
    until ns.Scan.state == "idle" or k > 6000
    check(sawRound and ns.realm.scans == scans0 + 1 and not ns.Scan.last.failed,
        "browse rounds run while the answer is read and evaluated; the scan is recorded")
    -- a browse that replaces the list while it is read: the scan is dropped, nothing half-read kept
    check(toAnswer(), "second answer being read")
    local row1 = replicate[1]
    replicate[1] = { 10001, 1, 123456, "replaced" }
    untilState("idle", 0.016)
    replicate[1] = row1
    check(ns.realm.scans == scans0 + 1 and ns.Scan.last.failed and ns.Scan.last.failed:find("changed")
        and ns.db.noBrowseWhileReading == true, "a list changed under the reader: scan dropped, learned")
    -- from then on rounds pause while an answer is read
    check(toAnswer(), "third answer being read")
    local roundWhileReading = false
    k = 0
    repeat
        tick(1, 0.016); k = k + 1
        if ns.Scan.state == "reading" and ns.Browse.running() then roundWhileReading = true end
    until ns.Scan.state == "idle" or k > 6000
    -- (rounds are blocked while the answer is awaited, so none is under way when it arrives)
    check(not roundWhileReading and ns.realm.scans == scans0 + 2, "after that, no round while an answer is read")
    ns.db.noBrowseWhileReading = nil
    -- the start-up timeline in the report
    local out = {}
    local realAdd = DEFAULT_CHAT_FRAME.AddMessage
    DEFAULT_CHAT_FRAME.AddMessage = function(_, m) out[#out + 1] = m end
    SlashCmdList.FOREVERSNIPER("status")
    DEFAULT_CHAT_FRAME.AddMessage = realAdd
    local t = table.concat(out, "\n")
    check(t:find("start%-up %(Start at %d+:%d+:%d+%): Start %+0%.0s, round 1 started %+[%d.]+s %(rare%), round 1 done")
        and t:find("scan called %+") and t:find("answer %+") and t:find("read done %+") and t:find("evaluated %+"),
        "report shows the start-up timeline\n" .. (t:match("start%-up[^\n]*") or t))
    ns.setRunning(false)
    browseAll = {}
end

-- A full scan's candidates don't hold rounds up: rounds start with candidates still waiting, and
-- plain-search candidates are checked between pages (best first), the rest between rounds.
do
    ns.Deals.clear()
    browseAll = {}
    for i = 1, 7 do
        browseAll[i] = { itemKey = { itemID = 10000 + i, itemLevel = 0 }, minPrice = 999999 }
    end
    local C = { 12001, 12002, 12003, 12004 }
    for i, id in ipairs(C) do
        items[id] = { name = "Candidate " .. i, vendor = 1, classID = 7 }
        searchResults[id] = { item = { { 9999999, 1, 50000 + i } } }
    end
    ns.db.lastReplicate = wall -- no full scan now
    ns.setRunning(true)
    for _ = 1, 30 do tick(1) end -- the start-up rounds
    local w = 0
    repeat tick(1, 0.02); w = w + 1 until not ns.Browse.running() or w > 1000 -- in the gap between rounds
    local from = #calls
    for _, id in ipairs(C) do ns.Deals.candidate(id, nil, 1, 1, "rare") end -- priority: from a Rare+ round
    local startedWith, k = nil, 0
    repeat
        tick(1); k = k + 1
        if ns.Browse.running() and startedWith == nil then startedWith = ns.Deals.waiting() end
    until (ns.Deals.waiting() == 0 and not ns.Deals.checkingAny()) or k > 600
    check(startedWith and startedWith > 0, "a round starts with candidates still waiting: " .. tostring(startedWith))
    local between = false
    for i = from + 1, #calls do
        local c = calls[i]
        if c.name == "SendSearchQuery" and c.args[1].itemID and c.args[1].itemID >= 12001 and c.args[1].itemID <= 12004 then
            local prev, nxt
            for j = i - 1, from + 1, -1 do if calls[j].name ~= "SendSearchQuery" then prev = calls[j].name break end end
            for j = i + 1, #calls do if calls[j].name ~= "SendSearchQuery" then nxt = calls[j].name break end end
            if (prev == "SendBrowseQuery" or prev == "RequestMoreBrowseResults") and nxt == "RequestMoreBrowseResults" then
                between = true
            end
        end
    end
    check(between, "candidates checked between a round's pages")
    local run, most = 0, 0 -- the most candidate checks between two pages
    for i = from + 1, #calls do
        local c = calls[i]
        if c.name == "RequestMoreBrowseResults" or c.name == "SendBrowseQuery" then
            run = 0
        elseif c.name == "SendSearchQuery" and c.args[1].itemID and c.args[1].itemID >= 12001 and c.args[1].itemID <= 12004 then
            run = run + 1
            most = math.max(most, run)
        end
    end
    check(most == ns.Browse.PRIORITY_PER_PAGE, "priority candidates: up to 2 checks before the next page (" .. most .. ")")
    check(ns.Deals.waiting() == 0, "all candidates checked")
    ns.setRunning(false)
    browseAll = {}
end

-- A search answer that arrives while a browse page is out (late, or another addon's) is ignored.
do
    ns.AH.request({ all = true, purpose = "browse", round = "x", seen = 0, filters = {}, cb = function() end })
    ns.AH.step() -- sends it
    local ok1, e1 = pcall(ns.AH.onItemResults, { itemID = GEAR, itemLevel = 0 })
    local ok2, e2 = pcall(ns.AH.onCommodityResults, COMMODITY)
    check(ok1 and ok2, "an item or commodity answer during a browse page is ignored: " .. tostring(e1 or e2))
    tick(5)
end

do
    local sum = 0
    for _, n in pairs(ns.Buy.stats.bySrc or {}) do sum = sum + n end
    check(sum == ns.Buy.stats.bought and ns.Buy.stats.bySrc.scan >= 1, "every purchase counted by its source")
end

-- Window positions: a finished drag is saved; bad saved entries are dropped at load.
local dragged = 0
for i, f in ipairs(frames) do
    if f.scripts.OnDragStop then
        f.GetPoint = function() return "TOPLEFT", UIParent, "BOTTOMLEFT", 100 + i, 200 end
        f.scripts.OnDragStop(f)
        dragged = dragged + 1
    end
end
local w = ns.db.windows
check(dragged == 2 and w.main and w.report and not w.de and w.main[1] == "TOPLEFT" and w.report[2] == "BOTTOMLEFT"
    and w.main[3] ~= w.report[3], "the windows save their spot when dragged (the disenchant button no longer drags)")
local wdb = ns.Data.load({ version = 1, windows = { main = { "TOPLEFT", "BOTTOMLEFT", 5, 6 },
    report = { "NOWHERE", "CENTER", 0, 0 }, other = { "TOP", "TOP", 1, 1 }, de = { "CENTER", "CENTER", 300, -60 } } }, 100)
check(wdb.windows.main and wdb.windows.main[3] == 5 and not wdb.windows.report and not wdb.windows.other
    and not wdb.windows.de, "saved window spots validated at load; the old disenchant button spot dropped")
check(type(ns.Data.load({ version = 1, windows = "x" }, 100).windows) == "table", "bad windows table reset")

-- The report window resizes from its corner grip: the size is saved, the text follows the width.
do
    local grip, report
    for _, f in ipairs(frames) do
        if f.scripts.OnMouseUp then grip = f end
        if f.scripts.OnSizeChanged then report = f end
    end
    check(grip and report, "report window has a resize grip")
    if grip and report then
        report.GetWidth, report.GetHeight = function() return 900.4 end, function() return 700 end
        grip.scripts.OnMouseDown(grip)
        grip.scripts.OnMouseUp(grip)
        local sz = ns.db.sizes.report
        check(sz and sz[1] == 900 and sz[2] == 700, "report size saved when resized")
    end
    local sdb = ns.Data.load({ version = 1, sizes = { report = { 900, 700 }, main = { 900, 700 } } }, 100)
    check(sdb.sizes.report and sdb.sizes.report[1] == 900 and not sdb.sizes.main, "saved sizes: report only")
    check(not ns.Data.load({ version = 1, sizes = { report = { 50, 700 } } }, 100).sizes.report,
        "a size under the minimum is dropped")
    check(type(ns.Data.load({ version = 1, sizes = "x" }, 100).sizes) == "table", "bad sizes table reset")
end

-- Deal checks search only the keys they need (0.2.30): a full-scan candidate its version's keys,
-- a browse candidate the row's own key, a re-check the keys its auctions are under.
do
    local function hist(price)
        local h = {}
        for d = today - 5, today - 1 do h[d] = { p = { price }, s = { 0.1 }, sold = 2, secs = 7200 } end
        return h
    end
    ns.realm.items[SFX .. ":5"], ns.realm.items[SFX .. ":6"] = hist(1000000), hist(100000)
    ns.Data.clearCache(); ns.Value.clear(); ns.Deals.clear()
    ns.db.settings.keyNames = 0 -- no name lookups here: unnamed keys stay unnamed
    ns.db.suffixNames[SFX .. ":105"], ns.db.suffixNames[SFX .. ":106"] = SFX .. ":5", SFX .. ":6"
    local k5 = { itemID = SFX, itemLevel = 40, itemSuffix = 105 }
    local k6 = { itemID = SFX, itemLevel = 40, itemSuffix = 106 }
    local k7 = { itemID = SFX, itemLevel = 40, itemSuffix = 107 } -- not named yet
    ns.Deals.learnKey(SFX, k5); ns.Deals.learnKey(SFX, k6); ns.Deals.learnKey(SFX, k7)
    local realNum = C_AuctionHouse.GetNumItemSearchResults
    C_AuctionHouse.GetNumItemSearchResults = function(key) -- the cheap one is listed under k5 only
        if key.itemID == SFX and key.itemSuffix ~= 105 then return 0 end
        return realNum(key)
    end
    searchResults[SFX] = { item = { { 500000, 1, 62, sfxLink(5) } } }
    local function searches(f)
        local before = #calls
        f()
        tick(10)
        local n, b = 0, 0
        for i = before + 1, #calls do
            local c = calls[i]
            if c.name == "SendSearchQuery" and c.args[1].itemID == SFX then n = n + 1 end
            if c.name == "SendBrowseQuery" and c.args[1].searchString ~= "" then b = b + 1 end
        end
        return n, b
    end
    local function dealOf(id)
        for _, d in ipairs(ns.Deals.list) do if d.id == id then return d end end
    end
    local n, b = searches(function()
        ns.Deals.candidate(SFX, SFX .. ":5", 500000)
        ns.Deals.checkQuick()
    end)
    local d = dealOf(SFX)
    check(n == 2 and b == 0, "full-scan candidate: its version's key and the unnamed one, not every version")
    check(d and d.keys and #d.keys == 1 and d.keys[1].itemSuffix == 105, "a deal keeps the keys its auctions are under")
    check(ns.Deals.lastCheck and ns.Deals.lastCheck.purpose == "deal check" and ns.Deals.lastCheck.stat.searches == 2,
        "a check counts its own searches")
    local r0 = (ns.AH.uses["re-check"] or { n = 0 }).n
    n = searches(function() ns.Deals.check(SFX, true) end)
    check(n == 1 and ns.Deals.lastCheck.purpose == "re-check" and ns.AH.uses["re-check"].n == r0 + 1,
        "a re-check searches only the deal's own keys")
    -- a browse candidate: just the row's key, no name browse
    ns.Deals.clear()
    searchResults[SFX] = { item = {} }
    n, b = searches(function()
        ns.Deals.candidate(SFX, k6)
        ns.Deals.checkQuick()
    end)
    check(n == 1 and b == 0, "browse candidate: one search for the row's own key")
    -- nothing worth buying at that price: the next scan's same price is not checked again
    ns.Deals.clear()
    searchResults[SFX] = { item = { { 2000000, 1, 63, sfxLink(5) } } }
    n = searches(function()
        ns.Deals.candidate(SFX, SFX .. ":5", 2000000)
        ns.Deals.checkQuick()
    end)
    local sk = ns.Deals.skipped
    ns.Deals.candidate(SFX, SFX .. ":5", 2000000)
    check(n == 2 and not dealOf(SFX) and ns.Deals.skipped == sk + 1 and ns.Deals.waiting() == 0,
        "a scan candidate with nothing at that price is not checked again at that price")
    ns.Deals.candidate(SFX, SFX .. ":5", 1900000)
    check(ns.Deals.waiting() == 1, "a new price is checked")
    clock = clock + ns.Deals.NOTHING_KEEP + 1
    ns.Deals.clear()
    ns.Deals.candidate(SFX, SFX .. ":5", 2000000)
    check(ns.Deals.waiting() == 1, "the same price is checked again after an hour")
    ns.Deals.clear()
    C_AuctionHouse.GetNumItemSearchResults = realNum
    ns.db.settings.keyNames = 1
    -- the report: what the searches were for, the last and slowest check, rounds seen
    local lines = {}
    ns.status(function(l) lines[#lines + 1] = l end)
    local all = table.concat(lines, "\n")
    check(all:find("last deal check: %d+ ms, deal check of") and all:find("slowest deal check:"),
        "report: last and slowest deal check, with searches and waits")
    check(all:find("searches: %d+ sent %(browse pages included%)"), "report: searches count browse pages")
end

-- 0.2.31: candidates are judged as the check judges them; the queue puts priority first; failed
-- checks are classed.
do
    local V, Dl, st = ns.Value, ns.Deals, ns.db.settings
    -- a market value with no sale speed is no market deal at the check, so not a candidate either
    local lim, reason = V.limit({ market = 1000000, vendor = 100 })
    check(reason ~= "market" and lim == 99, "no sale speed: the limit falls to the vendor price, as in the check")
    local l2, r2, w2, c2 = V.limit({ market = 1000000, vendor = 100, rate = 1 })
    check(r2 == "market" and c2 == math.floor(st.sellDays), "with sale speed: market limit and its cap")
    -- gear needs the full minimum profit from one copy
    check(not V.mayPay(SFX, l2, l2, r2, l2 + st.minProfit - 1, c2) and V.mayPay(SFX, l2, l2, r2, l2 + st.minProfit, c2),
        "gear candidate needs the full minimum profit")
    check(V.mayPay(COMMODITY, 100, 200, "market", 100 + math.ceil(st.minProfit / math.min(st.maxUnits, 3)), 3)
        and not V.mayPay(COMMODITY, 100, 200, "market", 100 + math.floor(st.minProfit / math.min(st.maxUnits, 3)) - 1, 3),
        "commodity candidate: profit over the units its cap allows")
    -- bounds the check applies too: the spend cap, your gold, the quantity listed
    local realMoney = GetMoney
    GetMoney = function() return 150 end
    check(not V.mayPay(COMMODITY, 200, 300, "market", 300 + st.minProfit, 3), "a price above your gold is no candidate")
    GetMoney = realMoney
    check(not V.mayPay(GEAR, st.maxSpend + 1, st.maxSpend + 10, "market", st.maxSpend * 2, 3), "a price above the spend cap is no candidate")
    local per = math.ceil(st.minProfit / 4) -- 4 units at this margin reach the minimum
    check(V.mayPay(COMMODITY, 100, 200, "market", 100 + per, 10, 4) and not V.mayPay(COMMODITY, 100, 200, "market", 100 + per, 10, 3),
        "commodity: no more units than are listed")
    check(V.mayPay(COMMODITY, 100, 200, "market", 100 + per, 10, nil), "commodity: quantity not known, the caps bound it")
    -- a full scan's commodity: the units actually listed under the limit
    local m = st.minProfit
    local deep = { { u = 100, c = 10 }, { u = 150, c = 10 } } -- 10 units at 100, then 10 over the limit
    check(V.scanMay(COMMODITY, deep, 120, "market", 100 + math.ceil(m / 10), 20), "scan: enough units under the limit")
    check(not V.scanMay(COMMODITY, { { u = 100, c = 3 }, { u = 150, c = 30 } }, 120, "market", 100 + math.ceil(m / 10), 20),
        "scan: too few units under the limit is no candidate")
    local dc = ns.Scan.depth[COMMODITY]
    check(dc and dc.total == 36 and dc.cheapest == 8000 and dc.rows[1].c == 16, "a full scan keeps each commodity's depth")
    -- order: priority (Rare+/greenHigh round, or 2x minProfit expected) first, then by profit
    Dl.clear()
    Dl.candidate(VENDOR, nil, 100, 10, "scan")
    Dl.candidate(GEAR, nil, 100, 20, "rare")
    Dl.candidate(COMMODITY, nil, 100, 2 * st.minProfit, "goods")
    Dl.candidate(SFX, nil, 100, 30, "goods")
    local o = Dl.queueOrder()
    check(o[1] == COMMODITY and o[2] == GEAR and o[3] == SFX and o[4] == VENDOR, "priority candidates first, then by profit")
    check(o[4] == VENDOR, "full-scan candidates wait behind browse candidates")
    Dl.candidate(SFX, nil, 100, 5 * st.minProfit, "goods")
    check(Dl.queueOrder()[1] == SFX and #Dl.queueOrder() == 4, "a candidate seen again moves up, once")
    Dl.candidate(VENDOR, nil, 100, 50 * st.minProfit, "scan")
    check(Dl.queueOrder()[4] == VENDOR, "even a full-scan candidate with a big profit waits behind browse candidates")
    -- a full-scan candidate waiting too long is dropped
    Dl.clear()
    Dl.candidate(VENDOR, VENDOR, 100, 10, "scan")
    Dl.candidate(GEAR, nil, 100, 10, "goods")
    local d0 = Dl.dropped
    clock = clock + Dl.SCAN_MAX_AGE + 1
    Dl.checkQuick(true)
    check(Dl.dropped == d0 + 1 and Dl.waiting() == 1 and Dl.queueOrder()[1] == GEAR, "stale full-scan candidates dropped")
    Dl.clear()
    -- failed checks classed: a seen price that was a bid; a buyout over the limit
    local function hist(price)
        local h = {}
        for d = today - 5, today - 1 do h[d] = { p = { price }, s = { 0.1 }, sold = 2, secs = 7200 } end
        return h
    end
    ns.realm.items[SFX .. ":5"] = hist(1000000)
    ns.Data.clearCache(); V.clear()
    st.keyNames = 0
    local k5 = { itemID = SFX, itemLevel = 40, itemSuffix = 105 }
    searchResults[SFX] = { item = { { 800000, 1, 70, sfxLink(5) }, { nil, 1, 71, sfxLink(5), bid = 500000 } } }
    local f0 = #Dl.fails
    Dl.candidate(SFX, k5, 500000, 400000, "rare")
    Dl.checkQuick()
    tick(5)
    local f = Dl.fails[1]
    check(f and f.class == "seen price was a bid" and f.seen == 500000 and f.cheapest == 800000 and f.minBid == 500000
        and f.src == "rare" and Dl.failWhy["seen price was a bid"] == 1, "a check classes a bid seen as a price")
    searchResults[SFX] = { item = { { 800000, 1, 72, sfxLink(5) } } }
    Dl.candidate(SFX, k5, 800000, 100000, "greenHigh")
    Dl.checkQuick()
    tick(5)
    check(Dl.fails[1].class == "over the limit at check" and Dl.fails[1].limit < 800000, "a buyout over the check's limit")
    searchResults[SFX] = { item = {} }
    Dl.candidate(SFX, k5, 800000, 100000, "rare")
    Dl.checkQuick()
    tick(5)
    check(Dl.fails[1].class == "not listed now" and #Dl.fails == f0 + 3, "not listed now")
    check(Dl.bySrc.rare and Dl.bySrc.rare.checks >= 2 and Dl.bySrc.greenHigh.checks >= 1, "checks counted by source")
    st.keyNames = 1
    local lines = {}
    ns.status(function(l) lines[#lines + 1] = l end)
    local all = table.concat(lines, "\n")
    check(all:find("candidate checks with no deal, why: ") and all:find("seen price was a bid")
        and all:find("lowest bid") and all:find("by source "), "report: failed checks with their class")
    check(all:find("before its first search"), "report: a check's wait before its first search")
    -- greens below greenLowFrom are left to the full scan
    st.greenLowFrom = 21
    local lo, hi = ns.Browse.levelsOf("greenLow")
    check(lo == 21 and hi == math.min(ns.Browse.level, ns.Browse.MID) - 1, "greenLowFrom sets greenLow's lowest level")
    st.greenLowFrom = 1
    check(ns.Browse.levelsOf("greenLow") == nil, "greenLowFrom 1: no lowest level")
    st.greenLowFrom = 21
    local mdb = ns.Data.load({ version = 1, settingsRev = 2, settings = { greenLowFrom = 1 } }, 100)
    check(mdb.settings.greenLowFrom == 21 and mdb.settingsRev == 4, "the old greenLowFrom default moves to 21, once")
    -- 0.2.106: Post next lists for 2 hours; a saved 8 h (the old default) moves along, once
    local pdb, pnotes = ns.Data.load({ version = 1, settingsRev = 3, settings = { postDuration = 2 } }, 100)
    check(pdb.settings.postDuration == 1 and pdb.settingsRev == 4, "a saved 8 h moves to 2 h")
    check(ns.Data.load({ version = 1, settingsRev = 4, settings = { postDuration = 2 } }, 100).settings.postDuration == 2,
        "set back to 8 h afterwards: kept")
    check(ns.Data.load({ version = 1, settingsRev = 3, settings = { postDuration = 3 } }, 100).settings.postDuration == 3,
        "24 h, chosen: kept")
    check(ns.Data.load({ version = 1, settings = {} }, 100).settings.postDuration == 1, "a new install: 2 h")
    check(ns.Data.load({ version = 1, settingsRev = 3, settings = { greenLowFrom = 1 } }, 100).settings.greenLowFrom == 1,
        "greenLowFrom set to 1 after that stays")
end

-- Greys (0.2.34): a vendor flip or nothing, wherever they are judged; a browse row whose item
-- isn't loaded is held and judged again when it loads.
do
    local V, Dl = ns.Value, ns.Deals
    local l, r = V.limit({ market = 1000000, rate = 10, vendor = 5000, de = 800000, poor = true })
    check(r == "vendor" and l == 4999, "a grey's limit is its vendor price only")
    local GRY = 13001
    items[GRY] = { name = "Ancient Trinket", vendor = 5000, classID = 15, quality = 0 }
    local h = {}
    for d = today - 5, today - 1 do h[d] = { p = { 1000000 }, s = { 0.1 }, sold = 20, secs = 7200 } end
    ns.realm.items[GRY] = h
    ns.Data.clearCache(); V.clear(); Dl.clear()
    check(ns.isPoor(GRY) and ns.db.poor[GRY] == true, "a grey is known from its item data")
    searchResults[GRY] = { item = { { 300000, 1, 81 } } } -- 30g: a third of its 100g history, 0.5g vendor
    Dl.check(GRY, true)
    tick(5)
    check(not Dl.get(GRY), "a grey with a market history is no resale deal")
    searchResults[GRY] = { item = { { 2000, 1, 82 } } }
    Dl.check(GRY, true)
    tick(5)
    local d = Dl.get(GRY)
    check(d and d.reason == "vendor", "a grey under its vendor price is a vendor flip")
    Dl.clear()
    ns.realm.items[GRY] = nil
    -- held while not loaded, judged once it loads
    local HLD = 13002
    items[HLD] = { name = "Gilded Relic", vendor = 200000, classID = 15, quality = 0, unloaded = true }
    searchResults[HLD] = { item = { { 50000, 1, 83 } } }
    ns.db.vendor[HLD], ns.db.poor[HLD] = nil, nil
    local realLoad = C_Item.RequestLoadItemDataByID
    local asked = 0
    C_Item.RequestLoadItemDataByID = function() asked = asked + 1 end -- the answer comes below
    browseAll = { { itemKey = { itemID = HLD, itemLevel = 0 }, minPrice = 50000 } }
    local bf = ns.db.settings.browseFilters
    ns.db.settings.browseFilters = 0 -- "all" rounds: greys included
    local hs = ns.Browse.holdStats
    local held0, found0 = hs.held, hs.found
    ns.db.lastReplicate = wall
    ns.setRunning(true)
    local k = 0
    repeat tick(1); k = k + 1 until hs.held > held0 or k > 300
    check(hs.held == held0 + 1 and asked >= 1 and Dl.waiting() == 0, "an unloaded row is held and its item load asked")
    items[HLD].unloaded = nil
    fire("ITEM_DATA_LOAD_RESULT", HLD, true)
    check(hs.found == found0 + 1 and (Dl.waiting() == 1 or Dl.checkingAny() or Dl.get(HLD)),
        "the held row is judged again once loaded, and becomes a candidate")
    ns.setRunning(false)
    C_Item.RequestLoadItemDataByID = realLoad
    ns.db.settings.browseFilters = bf
    browseAll = {}
    Dl.clear()
    -- a hold whose load never comes expires
    local e0 = hs.expired
    ns.Browse.onItemLoaded(999999) -- not held: nothing
    check(hs.expired == e0, "a load for an item not held changes nothing")
    local lines = {}
    ns.status(function(l) lines[#lines + 1] = l end)
    check(table.concat(lines, "\n"):find("browse rows held until their item loaded"), "report: held rows")
end

-- A reload doesn't restart the cycle: its position is saved as each round ends.
do
    local B = ns.Browse
    local c = ns.db.cycle
    local pos = B.cycle()
    check(type(c) == "table" and c.turn and pos and (c.turn - 1) % select(2, B.cycle()) + 1 == pos,
        "the cycle position is saved as rounds end")
    check(ns.Data.load({ version = 1, cycle = { turn = 39, goods = 9, big = 10, mid = false } }, 100).cycle.turn == 39,
        "the saved cycle position survives loading the saved data")
    -- a reload at round 39 of 60 (a Rare+ round just done)
    local st = ns.db.settings
    local ve, me, le = st.vendorEvery, st.midEvery, st.lowEvery
    st.vendorEvery, st.midEvery, st.lowEvery = 5, 3, 5
    ns.db.cycle = { turn = 39, goods = 9, big = 10, mid = false }
    B.load()
    check(B.cycle() == 39, "after a reload the cycle is where it was")
    ns.db.lastReplicate = wall
    ns.setRunning(true)
    local positions, k = {}, 0
    repeat
        tick(1)
        k = k + 1
        local p = B.cycle()
        if p and positions[#positions] ~= p then positions[#positions + 1] = p end
    until #positions >= 4 or k > 600
    ns.setRunning(false)
    check(positions[1] == 38 and positions[2] == 39 and positions[3] == 40,
        "after the start-up rounds the cycle goes on from the Rare+ round: " .. table.concat(positions, " "))
    ns.db.cycle = { turn = -3, goods = 1, big = 1, mid = false }
    B.load()
    check(ns.db.cycle == nil, "a bad saved cycle position is dropped")
    st.vendorEvery, st.midEvery, st.lowEvery = ve, me, le
end

-- A bought copy leaves its deal at once; copies someone else took are what a missed note counts.
do
    local Dl = ns.Deals
    local MG = 13101
    items[MG] = { name = "Triple Bracers", vendor = 300000, gearLevel = 30, classID = 4, quality = 2 }
    local h = {}
    for d = today - 5, today - 1 do h[d] = { p = { 1000000 }, s = { 0.1 }, sold = 20, secs = 7200 } end
    ns.realm.items[MG] = nil -- vendor copies: each a deal on its own (0.2.52)
    ns.Data.clearCache(); ns.Value.clear(); Dl.clear()
    searchResults[MG] = { item = { { 200000, 1, 901 }, { 210000, 1, 902 }, { 220000, 1, 903 } } }
    Dl.check(MG, true)
    tick(10)
    local d = Dl.get(MG)
    check(d and #d.auctions == 3 and Dl.top() == d, "a gear deal holds up to maxCopies copies")
    local m0 = Dl.missedCount
    press()
    fire("AUCTION_HOUSE_PURCHASE_COMPLETED", 901)
    d = Dl.get(MG)
    check(d and #d.auctions == 2 and d.unit == 210000 and d.auctions[1].auctionID == 902 and d.bought == 1
        and d.profit == (d.auctions[1].worth - 210000) + (d.auctions[2].worth - 220000) and d.cost == 430000,
        "a bought copy leaves the deal at once; the next copy shows; the profit is the copies left")
    searchResults[MG] = { item = { { 210000, 1, 902 } } } -- one of the two left is gone
    Dl.check(MG, true)
    tick(10)
    d = Dl.get(MG)
    check(d and #d.auctions == 1 and Dl.missedCount == m0, "a copy still listed keeps the deal")
    searchResults[MG] = { item = {} } -- someone took the last one
    Dl.check(MG, true)
    tick(10)
    local m = Dl.missed[1]
    check(not Dl.get(MG) and Dl.missedCount == m0 + 1 and m.copies == 1 and m.bought == 1
        and m.profit == d.worth - 210000 and Dl.copiesText(m) == ", 1 copy, after you bought 1",
        "missed: only the copies someone else took, after ours")
    -- buying the only copy: the deal goes, nothing is missed
    searchResults[MG] = { item = { { 200000, 1, 904 } } }
    Dl.clear()
    Dl.check(MG, true)
    tick(10)
    press()
    fire("AUCTION_HOUSE_PURCHASE_COMPLETED", 904)
    searchResults[MG] = { item = {} }
    tick(30)
    check(not Dl.get(MG) and Dl.missedCount == m0 + 1, "buying the only copy: the deal goes, nothing missed")
    Dl.clear()
    ns.realm.items[MG] = nil
end

-- The window shows a deal's copies; a press on an auction already gone says so, notes it missed and
-- moves to the next copy.
do
    local Dl = ns.Deals
    local MG = 13102
    items[MG] = { name = "Magister Belt", vendor = 300000, gearLevel = 30, classID = 4, quality = 2 }
    local h = {}
    for d = today - 5, today - 1 do h[d] = { p = { 1000000 }, s = { 0.1 }, sold = 20, secs = 7200 } end
    ns.realm.items[MG] = nil -- vendor copies: each a deal on its own (0.2.52)
    ns.Data.clearCache(); ns.Value.clear(); Dl.clear()
    searchResults[MG] = { item = { { 200000, 1, 911 }, { 210000, 1, 912 } } }
    Dl.check(MG, true)
    tick(10)
    local d = Dl.get(MG)
    check(d and #d.auctions == 2 and ns.UI.copies(d):find("%(2 copies%)") and ns.UI.copies({ auctions = { {} } }) == "",
        "the window shows a deal's copies")
    local m0 = Dl.missedCount
    press()
    fire("AUCTION_HOUSE_SHOW_ERROR", Enum.AuctionHouseError.ItemNotFound)
    d = Dl.get(MG)
    local m = Dl.missed[1]
    check(d and #d.auctions == 1 and d.auctions[1].auctionID == 912 and Dl.missedCount == m0 + 1 and m.atPress
        and m.copies == 1 and Dl.copiesText(m):find("gone when you pressed"), "gone at the press: missed, the next copy shows")
    check(ns.UI.statusText():find("already gone when you pressed") and ns.UI.statusText():find("1 more copy"),
        "the window says the auction was already gone")
    -- the game's own message says the same
    press()
    fire("UI_ERROR_MESSAGE", 1, ERR_ITEM_NOT_FOUND)
    check(not Dl.get(MG) and Dl.missedCount == m0 + 2 and ns.Buy.lastAnswer.what:find("Item not found"),
        "the game's item-not-found message: missed too; no copy left, the deal goes")
    -- another error is no missed deal
    searchResults[MG] = { item = { { 200000, 1, 913 } } }
    Dl.clear()
    Dl.check(MG, true)
    tick(10)
    press()
    fire("AUCTION_HOUSE_SHOW_ERROR", Enum.AuctionHouseError.NotEnoughMoney)
    check(Dl.missedCount == m0 + 2 and ns.UI.statusText():find("purchase failed %(NotEnoughMoney%)"),
        "another error: named, not counted missed")
    Dl.clear()
    -- 0.2.139: "You must meet the min bid": refused; the wait ends, that auction is skipped from then on
    searchResults[MG] = { item = { { 200000, 1, 8921 }, { 210000, 1, 8922 } } }
    Dl.check(MG, true)
    tick(10)
    press()
    check(ns.Buy.busy(), "a purchase out")
    fire("UI_ERROR_MESSAGE", 1, "You must meet the min bid.")
    local dm = Dl.get(MG)
    check(not ns.Buy.busy() and dm and #dm.auctions == 1 and dm.auctions[1].auctionID == 8922 and Dl.missedCount == m0 + 2
        and ns.UI.statusText():find("wouldn't sell Magister Belt at its buyout", 1, true)
        and ns.UI.statusText():find("press again", 1, true), "refused: no longer waiting, not missed, the next copy shows")
    Dl.clear()
    Dl.check(MG, true)
    tick(10)
    dm = Dl.get(MG)
    check(dm and #dm.auctions == 1 and dm.auctions[1].auctionID == 8922, "checked again: the refused auction stays out")
    check(ns.Buy.isMinBid("You must meet the minimum bid.") and not ns.Buy.isMinBid("Item not found"), "the words matched")
    fire("UI_ERROR_MESSAGE", 1, "You must meet the min bid.") -- nothing out: ignored
    Dl.clear()
    ns.realm.items[MG] = nil
end

-- A browse row's listed quantity bounds a commodity's profit: too few listed is no candidate.
do
    local Dl, st = ns.Deals, ns.db.settings
    local TQ = 13201
    items[TQ] = { name = "Bolt of Test Cloth", vendor = 1, classID = 7, quality = 1 }
    local h = {}
    for d = today - 5, today - 1 do h[d] = { p = { 100000 }, s = { 0.1 }, sold = 200, secs = 7200 } end
    ns.realm.items[TQ] = h
    ns.Data.clearCache(); ns.Value.clear(); Dl.clear()
    local v = ns.Value.of(TQ, today)
    local limit, _, worth = ns.Value.limit(v)
    local price = limit -- the margin per unit: worth - limit; units needed to reach the minimum:
    local need = math.ceil(st.minProfit / (worth - price))
    check(need > 1 and need <= st.maxUnits, "test item needs several units (" .. need .. ")")
    local bf = st.browseFilters
    st.browseFilters = 0
    local function round(qty)
        Dl.clear()
        browseAll = { { itemKey = { itemID = TQ, itemLevel = 0 }, minPrice = price, totalQuantity = qty } }
        ns.db.lastReplicate = wall
        ns.setRunning(true)
        local f0 = Dl.found.all or 0
        for _ = 1, 40 do tick(1) end
        ns.setRunning(false)
        return (Dl.found.all or 0) - f0
    end
    -- the last full scan's depth: 3 units at this price, the rest far above the limit
    local few = need - 1
    ns.Scan.depth[TQ] = { rows = { { u = price, c = few }, { u = price * 3, c = 200 } }, total = few + 200, cheapest = price,
        cap = st.maxUnits, at = time() }
    local V = ns.Value
    local sk = V.depthSkips
    local function thin(p, listed) return V.depthTooThin(TQ, p, listed, limit, "market", worth, nil) end
    check(thin(price, few + 200) and V.depthSkips == sk + 1, "scan depth: too few units under the limit, nothing changed: skipped")
    check(thin(price, few + 200) and V.depthSkips == sk + 1, "the same item at the same price counts once")
    check(not thin(price, few + 201) and not thin(price, few + 199), "scan depth: the listed total changed: checked")
    check(not thin(price - 1, few + 200), "scan depth: a price under the scan's cheapest (a new listing): checked")
    check(not thin(price, nil), "scan depth: listed quantity not known: checked")
    ns.Scan.depth[TQ].at = time() - V.DEPTH_AGE - 1
    check(not thin(price, few + 200), "scan depth: an old scan: checked")
    ns.Scan.depth[TQ] = { rows = { { u = price, c = need } }, total = need, cheapest = price, cap = st.maxUnits, at = time() }
    check(not thin(price, need), "scan depth: enough units under the limit: checked")
    ns.Scan.depth[TQ] = { rows = { { u = price, c = few } }, total = few + 200, cheapest = price, cap = 1, at = time() }
    check(not thin(price, few + 200), "scan depth kept for fewer units than now allowed: checked")
    check(V.depthSkips == sk + 1, "only the thin, unchanged case was skipped")
    -- a browse round honours it
    ns.Scan.depth[TQ] = { rows = { { u = price, c = few }, { u = price * 3, c = 200 } }, total = few + 200, cheapest = price,
        cap = st.maxUnits, at = time() }
    V.depthSeen[TQ] = nil
    check(round(few + 200) == 0 and V.depthSkips == sk + 2, "browse: a thin, unchanged commodity is not checked")
    wall = wall + 4000
    ns.Scan.depth[TQ] = nil
    check(round(need - 1) == 0, "too few listed to reach the minimum: no candidate")
    wall = wall + 4000 -- past the browse re-check memory
    check(round(need) == 1, "enough listed: a candidate")
    st.browseFilters = bf
    browseAll = {}
    Dl.clear()
    ns.realm.items[TQ] = nil
end

-- Per cycle: requests by purpose, time idle and waiting, and how often each kind of round starts.
do
    local B = ns.Browse
    local A = ns.AH
    check(A.uses.browse and A.uses.browse.n > 0, "browse pages counted as browse")
    local st = ns.db.settings
    local ve, me, le = st.vendorEvery, st.midEvery, st.lowEvery
    st.vendorEvery, st.midEvery, st.lowEvery = 1, 1, 1 -- a 4-round cycle
    B.lastCycle = nil
    ns.setRunning(true)
    local guard = 0
    repeat
        tick(1, 0.5)
        guard = guard + 1
    until (B.lastCycle and B.lastCycle.rounds == 4) or guard > 4000
    local lc = B.lastCycle
    check(lc and lc.rounds == 4 and (lc.sum["browse|n"] or 0) >= 4 and lc.secs > 0
        and (lc.sum.idle or 0) + (lc.sum.busy or 0) + (lc.sum.scanWait or 0) <= lc.secs + 0.01,
        "a full cycle's requests and time are summed from its round 1 to the next")
    ns.setRunning(false)
    st.vendorEvery, st.midEvery, st.lowEvery = ve, me, le
    B.kindSeen = { rare = { n = 3, first = 100, last = 120 }, greenHigh = { n = 1, first = 105, last = 105 } }
    B.lastCycle = { secs = 480, rounds = 60, sum = { ["browse|n"] = 300, ["browse|queue"] = 40, ["browse|answer"] = 150,
        ["re-check|n"] = 12, ["re-check|queue"] = 3, ["re-check|answer"] = 6, idle = 20, busy = 400, scanWait = 60,
        fullScans = 1, keyNames = 5, loads = 9, skipped = 2, topChecks = 7 } }
    local lines = {}
    ns.status(function(l) lines[#lines + 1] = l end)
    local all = table.concat(lines, "\n")
    check(all:find("last full cycle: 60 rounds in 8m 00s: browse 300 %(queued 40s, answers 150s%); re%-check 12"),
        "report: last cycle's searches by purpose")
    check(all:find("idle %(nothing to send%) 20s, waiting on the full scan 60s; full scans called 1"),
        "report: cycle's idle and scan-wait time")
    check(all:find("top%-deal re%-checks this cycle: 7"), "report: top-deal re-checks per cycle")
    check(all:find("rounds since Start: rare every 10s %(3%), greenHigh once"), "report: how often each round kind starts")
end

-- 0.2.48: the round line is short: "round x/n kind ...", and "to check" only when something waits.
do
    ns.Deals.clear()
    local line = ns.UI.scanLine()
    check(not line:find("to check") and not line:find("done,") and not line:find("stopped"),
        "nothing waiting: no \"0 to check\"; rounds done and stopped only in the report\n" .. line)
    ns.Deals.candidate(GEAR, nil, 100, 10, "goods")
    check(ns.UI.scanLine():find("1 to check"), "a waiting check is shown")
    ns.Deals.clear()
end

-- 0.2.46: a minimum-profit slider in the window; a new minimum takes effect at once.
do
    local Dl, B, st = ns.Deals, ns.Browse, ns.db.settings
    local slider = ns.UI.minSlider
    local shown = {}
    slider.SetValue = function(_, v) shown.value = v end
    slider.SetMinMaxValues = function(_, lo, hi) shown.lo, shown.hi = lo, hi end
    local m0 = st.minProfit
    local MG = 13108
    items[MG] = { name = "Middling Bracers", vendor = 100, gearLevel = 30, classID = 4, quality = 3 }
    local h = {}
    for d = today - 5, today - 1 do h[d] = { p = { 100000 }, s = { 0.1 }, sold = 20, secs = 7200 } end
    ns.realm.items[MG] = h
    ns.Data.clearCache(); ns.Value.clear(); Dl.clear()
    st.minProfit = 10000
    searchResults[MG] = { item = { { 60000, 1, 9801 } } } -- worth 9g50 less a deposit: about 3g49 profit
    Dl.check(MG, true)
    tick(10)
    local d = Dl.get(MG)
    check(d and d.profit > 30000 and d.profit < 40000, "a deal of about 3g40")
    slider.scripts.OnValueChanged(slider, 52300)
    check(st.minProfit == 52500, "the slider sets minProfit, in 25s steps")
    check(not Dl.get(MG), "a raised minimum drops the deals under it at once")
    B.remember(GEAR, 777)
    slider.scripts.OnValueChanged(slider, 10000)
    check(st.minProfit == 10000 and B.fresh(GEAR, 777), "a lowered minimum: items held back are checked again")
    SlashCmdList.FOREVERSNIPER("set minProfit 300000")
    check(st.minProfit == 300000 and shown.value == 300000 and shown.hi == 300000,
        "/snipe set moves the slider (its range grows past 5g)")
    SlashCmdList.FOREVERSNIPER("set minProfit 20000")
    check(shown.value == 20000 and shown.hi == ns.UI.MIN_TOP and ns.UI.MIN_TOP == 50000 and ns.UI.MIN_STEP == 2500,
        "back under 5g: the usual range, 0 to 5g")
    -- 0.2.51: green weapons and armour are back on the slider (greenMinProfit is gone)
    local V = ns.Value
    st.minProfit = 10000
    items[MG + 1] = { name = "Green Bracers", vendor = 100, gearLevel = 30, classID = 4, quality = 2 }
    items[MG + 2] = { name = "Unloaded Bracers", vendor = 100, gearLevel = 30, classID = 4, quality = 2, unloaded = true }
    check(V.minProfit("market", st, MG + 1) == 10000 and V.minProfit("market", st, MG) == 10000
        and V.minProfit("market", st, MG + 2) == 10000 and V.minProfit("market", st, COMMODITY) == 10000,
        "greens, blues, unknown quality and goods: the slider's minimum")
    check(V.minProfit("vendor", st, MG + 1) == st.vendorMinProfit and V.minProfit("disenchant", st, MG + 1) == st.deMinProfit,
        "vendor and disenchant minimums unchanged")
    check(st.greenMinProfit == nil, "the old green setting is gone")
    ns.realm.items[MG + 1] = h
    ns.Data.clearCache(); ns.Value.clear()
    searchResults[MG + 1] = { item = { { 60000, 1, 9802 } } }
    Dl.check(MG + 1, true)
    tick(10)
    check(Dl.get(MG + 1), "a green at 3g49 profit is a deal under a 1g slider")
    check(V.mayPay(MG + 1, 60000, 70000, "market", 94940, 3), "the pre-check uses the same minimum")
    slider.scripts.OnValueChanged(slider, 50000)
    check(not Dl.get(MG + 1), "slider raised to 5g: the green deal leaves at once")
    st.minProfit = m0
    ns.UI.syncSettings()
    Dl.clear()
    ns.realm.items[MG], ns.realm.items[MG + 1] = nil, nil
end

-- 0.2.44: Disenchant next: the sniper's unsold gear in the bags whose disenchant value beats resale.
do
    local E, G = ns.DE, ns.Ledger
    local DEG, DST, ESS = 8000, 8100, 8200
    local day = ns.Data.today()
    local savedMats = { ns.realm.items[DST], ns.realm.items[ESS], ns.realm.items[DEG] }
    for _, mat in ipairs({ { DST, 20000 }, { ESS, 40000 } }) do
        local hh = {}
        for d = day - 4, day do hh[d] = { p = { mat[2] }, s = { 0.1 } } end
        ns.realm.items[mat[1]] = hh
    end
    ns.realm.items[DEG] = nil
    _G.SkillRouteAPI = { version = 1,
        DisenchantOf = function(id) return id == DEG and 7 or nil end,
        NeverDisenchant = function() return false end,
        DisenchantLoot = function(key) return key == 7 and { { DST, 0.75, 2, 5 }, { ESS, 0.25, 1, 2 } } or nil end,
        AHPrice = function() return nil end }
    ns.Data.clearCache(); ns.Value.clear()
    local combat, bags = false, { [0] = {}, {}, {}, {}, {} }
    _G.InCombatLockdown = function() return combat end
    _G.IsPlayerSpell = function(id) return id == 13262 end
    _G.GetSpellInfo = function(id) return id == 13262 and "Disenchant" or nil end
    _G.NUM_BAG_SLOTS = 4
    _G.C_Container = { GetContainerNumSlots = function(b) return bags[b] and 16 or 0 end,
        GetContainerItemInfo = function(b, sl) return bags[b] and bags[b][sl] end }
    local btn
    for _, f in ipairs(frames) do
        if f.scripts.PreClick then btn = f end
    end
    local attr = {}
    btn.SetAttribute = function(_, k, v) attr[k] = v end
    local led = ns.realm.ledger
    ns.realm.ledger = G.clean(nil, wall)
    G.bought(DEG, DEG, "Bracers of Dust", 2, 20000, "disenchant")
    local link = "|cff1eff00|Hitem:8000::::::::|h[Bracers of Dust]|h|r"
    bags[1][3] = { itemID = DEG, hyperlink = link }
    bags[2][5] = { itemID = 9999, hyperlink = "|Hitem:9999|h[Rock]|h" }
    E.onBags()
    check(E.next and E.next.bag == 1 and E.next.slot == 3 and attr.type == "macro"
        and attr.macrotext == "/cast Disenchant\n/use 1 3", "the next item to disenchant, as a macro")
    check(ns.UI.scanLine():find("disenchant next: Bracers of Dust %(6g 41s vs resale none%)"), "the window names it")
    -- in combat the macro is not touched; it is set when combat ends
    combat = true
    bags[1][3], bags[3][1] = nil, { itemID = DEG, hyperlink = link }
    E.onBags()
    check(attr.macrotext == "/cast Disenchant\n/use 1 3", "no attribute change in combat")
    combat = false
    E.onCombatEnd()
    check(attr.macrotext == "/cast Disenchant\n/use 3 1", "set again after combat")
    -- a press, then the cast: out of the ledger's stock with its value
    btn.scripts.PreClick(btn)
    fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast-1", 13262)
    local b = ns.realm.ledger.buys[1]
    check(b.left == 1 and b.de == 1 and b.deValue == 64125 and ns.UI.statusText():find("disenchanted Bracers of Dust"),
        "a disenchant leaves the stock with its value")
    -- 0.2.63: its materials, looted just after, go into the ledger at the item's cost (10000 here)
    _G.LOOT_ITEM_SELF, _G.LOOT_ITEM_SELF_MULTIPLE = "You receive loot: %s.", "You receive loot: %sx%d."
    local dustLink = "|cffffffff|Hitem:8100::::::::|h[Strange Dust]|h|r"
    local essLink = "|cff1eff00|Hitem:8200::::::::|h[Lesser Essence]|h|r"
    check(select(2, E.parseLoot("You receive loot: " .. dustLink .. "x3.")) == 3
        and E.parseLoot("You receive loot: " .. essLink .. ".") == essLink and E.parseLoot("Hello") == nil,
        "loot messages read: the link and count")
    check(E.lootPattern("Vous recevez le butin : %s.") == "^Vous recevez le butin : %(%.%+%)%.$"
        or E.lootPattern("Vous recevez le butin : %s.") == "^Vous recevez le butin : (.+)%.$", "a localized text as a pattern")
    local spent0 = select(2, G.items(wall)).spent
    fire("CHAT_MSG_LOOT", "You receive loot: " .. dustLink .. "x3.")
    fire("CHAT_MSG_LOOT", "You receive loot: |Hitem:9999::::::::|h[Rock]|h.") -- not one of its materials
    fire("CHAT_MSG_LOOT", "You receive loot: " .. essLink .. ".")
    local mats = ns.realm.ledger.mats
    local pd, pe = ns.Value.matPrice(DST, day), ns.Value.matPrice(ESS, day)
    local dustCost = math.floor(10000 * pd * 3 / (pd * 3 + pe) + 0.5)
    check(mats and #mats == 2 and mats[1].name == "Strange Dust" and mats[1].qty == 3 and mats[1].left == 3
        and mats[2].name == "Lesser Essence" and mats[2].qty == 1 and mats[1].from == "Bracers of Dust",
        "the materials of the disenchant recorded, not the rock")
    check(mats[1].cost == dustCost and mats[1].cost + mats[2].cost == 10000,
        "the item's cost split by the materials' value, adding up exactly: " .. mats[1].cost .. "+" .. mats[2].cost)
    local list, tot = G.items(wall)
    local dustRow
    for _, it in ipairs(list) do if it.name == "Strange Dust" then dustRow = it end end
    check(tot.spent == spent0 and dustRow and dustRow.left == 3 and dustRow.bought == 0 and dustRow.stock == dustCost,
        "materials are stock at cost, not more spending")
    fire("CHAT_MSG_LOOT", "You receive loot: " .. dustLink .. "x2.")
    check(mats[1].qty == 5 and #mats == 2 and mats[1].cost + mats[2].cost == 10000, "more of a material: one record, cost split again")
    -- Post next offers them from the bags, at their share of the cost
    bags[2][7] = { itemID = DST, hyperlink = dustLink, stackCount = 5 }
    local offer
    for _, c in ipairs(ns.Sell.candidates()) do if c.id == DST then offer = c end end
    check(offer and offer.qty == 5 and offer.bag == 2 and offer.slot == 7 and offer.costPer == mats[1].cost / 5,
        "Post next offers the disenchanted materials")
    bags[2][7] = nil
    -- a sale by mail is matched to them
    _G.AUCTION_SOLD_MAIL_SUBJECT = "Auction successful: %s"
    local box = { { subject = "Auction successful: Strange Dust (2)", daysLeft = 29.9,
        invoice = { name = "Strange Dust", bid = 30000, cut = 1500, count = 2 } } }
    _G.GetInboxNumItems = function() return #box, #box end
    _G.GetInboxHeaderInfo = function(i) return nil, nil, "Auction House", box[i].subject, 0, 0, box[i].daysLeft, 0 end
    _G.GetInboxInvoiceInfo = function(i) local v = box[i].invoice return "seller", v.name, "Buyer", v.bid, v.bid, 100, v.cut, 0, 0, 0, v.count end
    G.readInbox()
    local sale = ns.realm.ledger.sales[#ns.realm.ledger.sales]
    check(sale.name == "Strange Dust" and sale.matched == 2 and sale.cost == math.floor(mats[1].cost / 5 * 2 + 0.5)
        and mats[1].left == 3, "a sale of the materials matched to their cost")
    -- an expiry of the materials is filed under their own key
    _G.AUCTION_EXPIRED_MAIL_SUBJECT = "Auction expired: %s"
    box[2] = { subject = "Auction expired: Strange Dust", daysLeft = 29.95, items = { { name = "Strange Dust", count = 1 } } }
    _G.GetInboxHeaderInfo = function(i) return nil, nil, "Auction House", box[i].subject, 0, 0, box[i].daysLeft, #(box[i].items or {}) end
    _G.GetInboxInvoiceInfo = function(i) local v = box[i].invoice if v then return "seller", v.name, "Buyer", v.bid, v.bid, 100, v.cut, 0, 0, 0, v.count end end
    _G.GetInboxItem = function(i, j) local it = box[i].items and box[i].items[j] if it then return it.name, 1, nil, it.count end end
    G.readInbox()
    local ex = ns.realm.ledger.expired[#ns.realm.ledger.expired]
    check(ex and ex.name == "Strange Dust" and ex.key == DST, "an expiry of the materials: under their key")
    _G.GetInboxNumItems, _G.GetInboxHeaderInfo, _G.GetInboxInvoiceInfo, _G.AUCTION_SOLD_MAIL_SUBJECT = nil, nil, nil, nil
    _G.GetInboxItem, _G.AUCTION_EXPIRED_MAIL_SUBJECT = nil, nil
    -- materials with no value known: the cost split by units, the shares adding up exactly
    local nb = { from = "X", cost = 10001, recs = {} }
    G.deMat(nb, 91001, "Unpriced A", 1)
    G.deMat(nb, 91002, "Unpriced B", 1)
    check(nb.recs[1].cost + nb.recs[2].cost == 10001 and math.abs(nb.recs[1].cost - nb.recs[2].cost) <= 1,
        "no values known: split by units, rounding kept exact: " .. nb.recs[1].cost .. "+" .. nb.recs[2].cost)
    local mb = { from = "X", cost = 9000, recs = {} }
    G.deMat(mb, DST, "Strange Dust", 1)
    G.deMat(mb, 91003, "Unpriced C", 2)
    check(mb.recs[1].cost == 3000 and mb.recs[2].cost == 6000, "one value unknown: split by units")
    for _ = 1, 4 do table.remove(ns.realm.ledger.mats) end
    -- loot long after the disenchant is not its
    clock = clock + E.LOOT_SECS + 1
    fire("CHAT_MSG_LOOT", "You receive loot: " .. essLink .. ".")
    check(mats[2].qty == 1 and #mats == 2, "loot after LOOT_SECS: not the disenchant's")
    -- saved materials are checked on load
    mats[#mats + 1] = { at = wall, id = DST, key = DST, name = "Strange Dust", qty = 1, left = 2, cost = 1 }
    ns.realm.ledger = G.clean(ns.realm.ledger, wall)
    check(#ns.realm.ledger.mats == 2, "a bad saved material (more left than looted) dropped")
    fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast-2", 13262)
    check(b.left == 1 and b.de == 1, "a disenchant not started by the button changes nothing")
    btn.scripts.PreClick(btn)
    clock = clock + E.ARMED_SECS + 1
    fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast-5", 13262)
    check(b.left == 1 and b.de == 1, "a disenchant long after the press is not that press's")
    -- another version (suffix) of the item in the bags is not the bought one
    local keep = bags[3][1]
    bags[3][1] = { itemID = DEG, hyperlink = "|cff1eff00|Hitem:8000::::::::|h[Bracers of Dust of the Bear]|h|r" }
    E.onBags()
    check(E.next == nil, "a different version in the bags is not offered")
    bags[3][1] = keep
    E.onBags()
    local lines = {}
    G.report(function(l) lines[#lines + 1] = l end)
    check(table.concat(lines, "\n"):find("disenchanted: 1 items for 1g 00s (worth about 6g 41s in materials then): 6 materials, 2 sold for", 1, true),
        "ledger: disenchanted items and their profit")
    -- failing twice: skipped
    btn.scripts.PreClick(btn)
    fire("UNIT_SPELLCAST_FAILED", "player", "cast-3", 13262)
    btn.scripts.PreClick(btn)
    fire("UNIT_SPELLCAST_FAILED", "player", "cast-4", 13262)
    check(b.deFails == 2 and E.next == nil and attr.macrotext == "", "an item that fails twice is skipped")
    b.deFails = nil
    -- resale wins: not offered
    local hh = {}
    for d = day - 5, day - 1 do hh[d] = { p = { 1000000 }, s = { 0.1 }, sold = 20, secs = 7200 } end
    ns.realm.items[DEG] = hh
    ns.Data.clearCache(); ns.Value.clear()
    E.onBags()
    check(E.next == nil, "resale beats disenchanting: not offered")
    -- no Disenchant spell: nothing
    ns.realm.items[DEG] = nil
    ns.Data.clearCache(); ns.Value.clear()
    _G.IsPlayerSpell = function() return false end
    E.onBags()
    check(E.next == nil and attr.macrotext == "", "without Disenchant nothing is offered")
    -- the button shows only over Post next, while the ledger window shows; hidden otherwise
    _G.IsPlayerSpell = function(id) return id == 13262 end
    b.left = 1
    bags[3][1] = keep
    local W = ns.LedgerWindow
    local realPB = W.postButton
    local visible = true
    W.postButton = { IsVisible = function() return visible end, GetLeft = function() return 100 end,
        GetBottom = function() return 50 end, GetWidth = function() return 80 end, GetHeight = function() return 22 end,
        GetEffectiveScale = function() return 1.5 end }
    local placed = {}
    btn.GetEffectiveScale = function() return 1 end
    btn.SetPoint = function(_, ...) placed.point = { ... } end
    btn.SetSize = function(_, w, h) placed.w, placed.h = w, h end
    btn.SetFrameStrata = function(_, st) placed.strata = st end
    btn.ClearAllPoints = function() end
    E.onBags()
    check(E.next and btn:IsShown() and E.docked() and placed.point[4] == 150 and placed.point[5] == 75
        and placed.w == (80 + E.DOCK_EXTRA) * 1.5 and placed.h == 33,
        "something to disenchant, ledger open: the button covers Post next")
    visible = false
    placed.w = nil
    E.place()
    check(not btn:IsShown() and not E.docked() and placed.w == nil and attr.macrotext:find("/use 3 1", 1, true),
        "ledger closed: hidden, not floating; its key binding still has the item")
    E.onBags()
    check(not btn:IsShown() and E.next and attr.macrotext:find("/use 3 1", 1, true), "bags change, ledger closed: still hidden")
    visible = true
    combat = true
    E.place()
    check(not btn:IsShown() and not E.docked(), "in combat: not shown or moved")
    combat = false
    E.onCombatEnd()
    check(btn:IsShown() and E.docked(), "shown over Post next once combat ends")
    combat = true
    visible = false
    E.place()
    check(btn:IsShown(), "ledger closed in combat: can't hide yet")
    combat = false
    E.onCombatEnd()
    check(not btn:IsShown() and not E.docked(), "hidden once combat ends")
    visible = true
    E.place()
    b.left = 0
    E.onBags()
    check(not btn:IsShown() and not E.docked(), "nothing left to disenchant: Post next shows again")
    W.postButton = realPB
    b.left = 1 -- one to disenchant again, for the timing below
    -- cost of one pick with full bags
    for bg = 0, 4 do for sl = 1, 16 do bags[bg][sl] = bags[bg][sl] or { itemID = 9999, hyperlink = "|Hitem:9999|h[Rock]|h" } end end
    local t0 = os.clock()
    for _ = 1, 100 do E.pick() end
    print(("disenchant next: %.2f ms per pick over 80 bag slots (Lua 5.1)"):format((os.clock() - t0) * 10))
    ns.realm.ledger = led
    _G.SkillRouteAPI, _G.C_Container, _G.InCombatLockdown, _G.IsPlayerSpell = nil, nil, nil, nil
    ns.realm.items[DST], ns.realm.items[ESS], ns.realm.items[DEG] = savedMats[1], savedMats[2], savedMats[3]
    ns.Data.clearCache(); ns.Value.clear()
    E.onBags()
end

-- 0.2.43: the same deal staying on top is re-checked less often: 3 s, then 6, 12 and 30 s.
do
    local Dl = ns.Deals
    local MG = 13106
    items[MG] = { name = "Idle Bracers", vendor = 100, gearLevel = 30, classID = 4, quality = 2 }
    items[MG + 1] = { name = "Other Bracers", vendor = 100, gearLevel = 30, classID = 4, quality = 2 }
    local h = {}
    for d = today - 5, today - 1 do h[d] = { p = { 1000000 }, s = { 0.1 }, sold = 20, secs = 7200 } end
    ns.realm.items[MG], ns.realm.items[MG + 1] = h, h
    ns.Data.clearCache(); ns.Value.clear(); Dl.clear()
    searchResults[MG] = { item = { { 200000, 1, 991 } } }
    Dl.check(MG, true)
    tick(10)
    check(Dl.top() and Dl.top().id == MG and Dl.topInterval() == 3, "a new top deal: every 3 s")
    -- three minutes on top, unbought: count the re-checks
    local n0, t0 = Dl.topChecks, clock
    local cyc0 = ns.Browse.cycleNow
    ns.Browse.cycleNow = { at = clock, rounds = 1, c = { topChecks = Dl.topChecks } }
    local steps = {}
    while clock - t0 < 180 do
        local due = Dl.topDue()
        if due then
            Dl.checkTop(due)
            steps[#steps + 1] = Dl.topInterval()
        end
        tick(5) -- 0.5 s
    end
    local n = Dl.topChecks - n0
    print(("top deal 3 min on top, unbought: %d re-checks (fixed 3 s: about 50)"):format(n))
    check(n >= 18 and n <= 26, "3 min on top: about 22 re-checks, not 60 (" .. n .. ")")
    local _, cnow = ns.Browse.cycleCost()
    check(cnow.sum.topChecks == n, "the cycle counts its top-deal re-checks")
    ns.Browse.cycleNow = cyc0
    local every, on = Dl.topInterval()
    check(every == 30 and on >= 179, "after 2 min on top: every 30 s")
    check(steps[1] == 3 and steps[#steps] == 30, "the interval steps up while the same deal stays on top")
    -- another deal on top: back to 3 s
    searchResults[MG + 1] = { item = { { 100000, 1, 992 } } }
    Dl.check(MG + 1, true)
    tick(10)
    check(Dl.top().id == MG + 1 and Dl.topInterval() == 3, "a different top deal: every 3 s again")
    -- the report counts them per cycle
    local lines = {}
    ns.status(function(l) lines[#lines + 1] = l end)
    local all = table.concat(lines, "\n")
    check(all:find("top deal: Other Bracers, on top .-, re%-checked every 3s"), "report: the top deal's re-check interval")
    Dl.clear()
    ns.realm.items[MG], ns.realm.items[MG + 1] = nil, nil
end

-- 0.2.42: items sold one per auction (recipes, librams: stack 1) are judged on one copy, like gear.
do
    local V, st = ns.Value, ns.db.settings
    local RECIPE, ORE, NEW = 14001, 14002, 14003
    items[RECIPE] = { name = "Libram of Speed", vendor = 0, stack = 1, classID = 9 }
    items[ORE] = { name = "Some Ore", vendor = 0, stack = 20, classID = 7 }
    items[NEW] = { name = "Odd Thing", vendor = 0, classID = 15 } -- stack unknown
    local per = math.ceil(st.minProfit / 4)
    check(V.single(RECIPE) and not V.single(ORE) and not V.single(NEW) and V.single(GEAR), "one per auction: gear and stack 1")
    check(not V.mayPay(RECIPE, 100, 200, "market", 100 + per, 10, 20)
        and V.mayPay(RECIPE, 100, st.minProfit + 200, "market", 100 + st.minProfit, 10, 20),
        "a stack-1 item needs the full minimum from one copy")
    check(V.mayPay(ORE, 100, 200, "market", 100 + per, 10, 20), "a stackable good keeps the multi-unit allowance")
    local rows = {}
    for i = 1, 20 do rows[i] = { u = 100, c = 1 } end
    check(not V.scanMay(RECIPE, rows, 200, "market", 100 + per, 20) and V.scanMay(ORE, rows, 200, "market", 100 + per, 20),
        "full scan: stack-1 items judged on one copy too")
    V.noteKind(NEW, "item")
    V.noteKind(ORE, "commodity")
    check(V.single(NEW) and not V.single(ORE), "the AH's answer to a check decides when known")
    V.noteKind(NEW, nil)
    check(V.single(NEW), "an empty answer changes nothing")
    local NEW2 = 14004
    items[NEW2] = { name = "Odd Pattern", vendor = 0, classID = 9 }
    check(not V.single(NEW2), "stack unknown: judged as a commodity")
    searchResults[NEW2] = { item = { { 5000, 1, 4401 } } }
    ns.Deals.check(NEW2, true)
    tick(10)
    check(V.single(NEW2), "a deal check that finds it listed as items teaches it")
    ns.Deals.clear()
end

-- 0.2.41: a gear press the game doesn't answer: its auction is searched for after 2 s; late
-- answers, the "You won" message and the mail still count; the top deal is re-checked every 3 s.
do
    local Dl, Bu = ns.Deals, ns.Buy
    local MG = 13103
    items[MG] = { name = "Arcane Tome", vendor = 300000, gearLevel = 30, classID = 4, quality = 2 }
    local h = {}
    for d = today - 5, today - 1 do h[d] = { p = { 1000000 }, s = { 0.1 }, sold = 20, secs = 7200 } end
    ns.realm.items[MG] = nil -- vendor copies: each a deal on its own (0.2.52)
    _G.ERR_AUCTION_WON_S = "You won an auction for %s"
    local function fresh(rows)
        ns.Data.clearCache(); ns.Value.clear(); Dl.clear()
        searchResults[MG] = { item = rows }
        Dl.check(MG, true)
        tick(10)
        return Dl.get(MG)
    end
    -- gone: someone was faster; the next copy shows
    local d = fresh({ { 200000, 1, 921 }, { 210000, 1, 922 } })
    check(d and Dl.topDue() == nil, "a just-checked top deal is not due")
    clock = clock + Dl.TOP_RECHECK + 0.1
    check(Dl.topDue() == d, "the top deal is re-checked every 3 s while it waits for a press")
    d = fresh({ { 200000, 1, 921 }, { 210000, 1, 922 } })
    local m0, b0, n0 = Dl.missedCount, Bu.stats.bought, #callsNamed("PlaceBid")
    press()
    searchResults[MG] = { item = { { 210000, 1, 922 } } }
    tick(15) -- 1.5 s: not yet
    check(ns.UI.statusText():find("buying"), "no probe before 2 s")
    tick(15)
    d = Dl.get(MG)
    check(d and #d.auctions == 1 and d.auctions[1].auctionID == 922 and Dl.missedCount == m0 + 1
        and ns.UI.statusText():find("gone, someone was faster; 1 more copy"), "no answer in 2 s, auction gone: missed, next copy")
    check(Bu.lastAnswer.what:find("its auction gone"), "last press: no answer, auction gone")
    -- still listed: press again at once
    d = fresh({ { 200000, 1, 931 } })
    press()
    tick(30)
    check(ns.UI.statusText():find("still listed") and Dl.get(MG) and Dl.age(Dl.get(MG)) < 1,
        "no answer, auction still listed: press again (the deal is fresh)")
    press()
    check(#callsNamed("PlaceBid") == n0 + 3 and callsNamed("PlaceBid")[n0 + 3].args[1] == 931, "the press goes again at once")
    fire("AUCTION_HOUSE_PURCHASE_COMPLETED", 931)
    check(Bu.stats.bought == b0 + 1, "the second press bought it, counted once")
    fire("AUCTION_HOUSE_PURCHASE_COMPLETED", 931)
    check(Bu.stats.bought == b0 + 1, "a repeated answer is not counted again")
    -- a late answer still counts
    d = fresh({ { 200000, 1, 941 } })
    press()
    tick(30)
    fire("AUCTION_HOUSE_PURCHASE_COMPLETED", 941)
    check(Bu.stats.bought == b0 + 2 and ns.UI.statusText():find("bought Arcane Tome after all %(the game answered late%)"),
        "an answer after the probe still counts")
    -- the "You won" message is an answer
    d = fresh({ { 200000, 1, 951 } })
    press()
    fire("CHAT_MSG_SYSTEM", "You won an auction for Arcane Tome")
    fire("AUCTION_HOUSE_PURCHASE_COMPLETED", 951)
    check(Bu.stats.bought == b0 + 3 and Bu.lastAnswer.what == "bought (won message)", "the won message counts as bought, once")
    -- an unanswered press, then a normal purchase: its own message doesn't confirm the old one
    -- (another item: this session's buys of the first are at its cap)
    ns.realm.items[MG] = nil
    MG = 13104
    items[MG] = { name = "Arcane Codex", vendor = 300000, gearLevel = 30, classID = 4, quality = 2 }
    ns.realm.items[MG] = nil -- vendor copies: each a deal on its own
    d = fresh({ { 200000, 1, 961 }, { 200000, 1, 962 } })
    press()
    searchResults[MG] = { item = { { 200000, 1, 962 } } }
    tick(30) -- 961 gone (maybe ours: kept for the message or mail)
    press()
    fire("AUCTION_HOUSE_PURCHASE_COMPLETED", 962)
    fire("CHAT_MSG_SYSTEM", "You won an auction for Arcane Codex")
    check(Bu.stats.bought == b0 + 4, "a normal purchase's own message is not proof of the older press")
    -- ...but its mail is: an "Auction won" invoice no recorded purchase accounts for
    local led = ns.realm.ledger
    ns.Ledger.wonMail(led, "Arcane Codex", 200000, wall) -- the recorded purchase's own mail
    check(Bu.stats.bought == b0 + 4, "a recorded purchase's mail matches it")
    ns.Ledger.wonMail(led, "Arcane Codex", 190000, wall)
    check(Bu.stats.bought == b0 + 4, "a mail at another price confirms nothing")
    ns.Ledger.wonMail(led, "Arcane Codex", 200000, wall)
    check(Bu.stats.bought == b0 + 5 and ns.UI.statusText():find("after all %(mail%)"), "the unanswered press's mail: bought")
    ns.Ledger.wonMail(led, "Arcane Codex", 200000, wall)
    check(Bu.stats.bought == b0 + 5, "a third mail confirms nothing")
    -- a press answered by its message, then another message: that one is the unanswered press's
    ns.realm.items[MG] = nil
    MG = 13105
    items[MG] = { name = "Arcane Folio", vendor = 300000, gearLevel = 30, classID = 4, quality = 2 }
    ns.realm.items[MG] = nil -- vendor copies: each a deal on its own
    d = fresh({ { 200000, 1, 981 }, { 200000, 1, 982 } })
    press()
    searchResults[MG] = { item = { { 200000, 1, 982 } } }
    tick(30) -- 981: no answer, gone
    press()
    fire("CHAT_MSG_SYSTEM", "You won an auction for Arcane Folio") -- 982's
    check(Bu.stats.bought == b0 + 6, "the pending press's message")
    fire("CHAT_MSG_SYSTEM", "You won an auction for Arcane Folio")
    check(Bu.stats.bought == b0 + 7 and ns.UI.statusText():find("after all %(won message%)"),
        "a second message: the unanswered press was bought")
    Dl.clear()
    ns.realm.items[MG] = nil
end

-- 0.2.40: a check that failed only on gold is not remembered; watched time; the ledger.
do
    local V, Dl, B, G, st = ns.Value, ns.Deals, ns.Browse, ns.Ledger, ns.db.settings
    -- browse memory: a money-only failure may be taken again after 5 min, or once gold rises
    B.remember(GEAR, 5000)
    check(not B.fresh(GEAR, 5000) and B.fresh(GEAR, 5001), "browse memory: same price not taken again")
    B.forget(GEAR, money)
    check(not B.fresh(GEAR, 5000), "money-only failure: not at once with the same gold")
    money = money + 1
    check(B.fresh(GEAR, 5000), "money-only failure: taken again once gold rises")
    money = money - 1
    wall = wall + B.MONEY_RECHECK + 1
    check(B.fresh(GEAR, 5000), "money-only failure: taken again after 5 min")
    B.remember(GEAR, 5000)
    wall = wall + B.MONEY_RECHECK + 1
    check(not B.fresh(GEAR, 5000), "other failures: still an hour")
    -- a full-scan candidate that failed on gold is not put in the "nothing at this price" memory
    local function hist(price)
        local h = {}
        for d = today - 5, today - 1 do h[d] = { p = { price }, s = { 0.1 }, sold = 2, secs = 7200 } end
        return h
    end
    ns.realm.items[SFX .. ":5"] = hist(1000000)
    ns.Data.clearCache(); V.clear()
    Dl.clear()
    searchResults[SFX] = { item = { { 400000, 1, 80, sfxLink(5) } } }
    local realMoney = money
    money = 300000
    B.remember(SFX, 400000)
    Dl.candidate(SFX, SFX .. ":5", 400000, 300000, "scan")
    Dl.checkQuick()
    tick(5)
    check(Dl.fails[1] and Dl.fails[1].class == "spend cap or money", "a check failing on gold is classed so")
    local sk = Dl.skipped
    Dl.candidate(SFX, SFX .. ":5", 400000, 300000, "scan")
    check(Dl.skipped == sk and Dl.waiting() >= 1, "a full-scan candidate that failed on gold is not skipped later")
    money = realMoney
    check(B.fresh(SFX, 400000), "the check tells browse memory: taken again once gold rose")
    Dl.clear()
    -- watched scan pairs: the window says resale deals wait for them
    local r = ns.realm
    local w0, f0 = r.watch, r.firstDay
    r.firstDay = today - 10
    r.watch = { [today] = 3600 }
    check(ns.Data.watched(r, today) == 3600, "watched time summed")
    check(ns.UI.scanLine():find("resale deals need 6 h of watched scans %(1.0 h so far%)"), "window: resale deals wait for watched scans")
    r.watch = { [today] = 3 * 3600, [today - 1] = 3 * 3600, [today - 7] = 99999 }
    check(ns.Data.watched(r, today) == 6 * 3600 and not ns.UI.scanLine():find("resale deals need"),
        "6 h within 7 days: no notice")
    check(r.lastScanAt ~= nil, "full scans note their time for the next pair")
    r.watch, r.firstDay = w0, f0
    local raw = { version = 1, realms = { x = { items = { [10] = { [today] = { p = { 5 }, s = { 0.1 }, sold = 1, secs = 9000 } },
        [11] = { [today] = { p = { 5 }, s = { 0.1 }, sold = 1, secs = 5000 } } } } } }
    local db = ns.Data.load(raw, today)
    check(db.realms.x.watch[today] == 9000 and type(db.realms.x.ledger.buys) == "table",
        "upgrade: watched time from the saved data; an empty ledger")
    -- the ledger from mailbox invoices
    check(G.subjectPattern("Auction expired: %s") == "^Auction expired: (.+)$"
        and ("Auction expired: Bolt (3)"):match(G.subjectPattern("Auction expired: %s")) == "Bolt (3)",
        "mail subject pattern")
    local led = r.ledger
    r.ledger = G.clean(nil, wall)
    G.rebuild()
    _G.AUCTION_SOLD_MAIL_SUBJECT, _G.AUCTION_EXPIRED_MAIL_SUBJECT = "Auction successful: %s", "Auction expired: %s"
    local inbox = {}
    _G.GetInboxNumItems = function() return #inbox, #inbox end
    _G.GetInboxHeaderInfo = function(i)
        local m = inbox[i]
        return nil, nil, "Auction House", m.subject, m.money or 0, 0, m.daysLeft, m.items and #m.items or 0
    end
    _G.GetInboxInvoiceInfo = function(i)
        local m = inbox[i]
        if m.invoice then
            local v = m.invoice
            return v.kind or "seller", v.name, "Buyer", v.bid, v.bid, 100, v.cut, 0, 0, 0, v.count
        end
    end
    _G.GetInboxItem = function(i, j)
        local it = inbox[i].items and inbox[i].items[j]
        if it then return it.name, 1, nil, it.count end
    end
    _G.GetInboxItemLink = function(i, j)
        local it = inbox[i].items and inbox[i].items[j]
        return it and it.link
    end
    G.bought(2000, 2000, "Thorium Bar", 10, 100000, "market", wall - 3600) -- 10000 each
    G.bought(2000, 2000, "Thorium Bar", 10, 150000, "market", wall - 1800) -- 15000 each
    G.bought(SFX, SFX .. ":5", "Bandit Cloak", 1, 400000, "market", wall - 900)
    inbox = {
        { subject = "Auction successful: Thorium Bar (12)", daysLeft = 29.9, invoice = { name = "Thorium Bar", bid = 240000, cut = 12000, count = 12 } },
        { subject = "Auction successful: Thorium Bar (12)", daysLeft = 29.8, invoice = { name = "Thorium Bar", bid = 240000, cut = 12000, count = 12 } },
        { subject = "Auction expired: Bandit Cloak", daysLeft = 29.95, items = { { name = "Bandit Cloak", count = 1, link = sfxLink(5) } } },
        { subject = "Auction successful: Unknown Thing", daysLeft = 29.5 }, -- invoice not loaded yet
        { subject = "Hello", daysLeft = 3 },
        { subject = "Auction won: Thorium Bar", daysLeft = 29.7, invoice = { kind = "buyer", name = "Thorium Bar", bid = 9000, cut = 0, count = 1 } },
    }
    G.readInbox()
    check(#r.ledger.sales == 2 and #r.ledger.expired == 1 and G.stats.noInvoice == 1, "sales and expiries read from the mail")
    local s1, s2 = r.ledger.sales[1], r.ledger.sales[2]
    -- first sale: 10 at 10000 and 2 at 15000 = 130000 cost; second: 8 left at 15000 = 120000 for 8 of 12
    check(s1.matched == 12 and s1.cost == 130000 and s1.net == 228000 and s2.matched == 8 and s2.cost == 120000,
        "sales matched to the oldest purchases first")
    check(s2.qty == 8 and s2.net == 152000, "0.2.124: only the sniper's 8 of 12 sold are kept, with their share of the net")
    G.readInbox()
    wall = wall + 60 -- read a minute later: the same mails
    inbox[1].daysLeft, inbox[2].daysLeft, inbox[3].daysLeft = 29.9 - 60 / 86400, 29.8 - 60 / 86400, 29.95 - 60 / 86400
    G.readInbox()
    check(#r.ledger.sales == 2 and #r.ledger.expired == 1, "a mail read again is counted once")
    -- two equal sales in the same minute are two sales
    G.bought(2770, 2770, "Copper Ore", 3, 1425, "market", wall - 100) -- 475 each: what they sell for
    inbox[#inbox + 1] = { subject = "Auction successful: Copper Ore", daysLeft = 29.99, invoice = { name = "Copper Ore", bid = 500, cut = 25, count = 1 } }
    inbox[#inbox + 1] = { subject = "Auction successful: Copper Ore", daysLeft = 29.99, invoice = { name = "Copper Ore", bid = 500, cut = 25, count = 1 } }
    G.readInbox()
    G.readInbox()
    -- the same sale a week later is another sale (read after the first two were taken)
    local taken = { table.remove(inbox), table.remove(inbox) }
    inbox[#inbox + 1] = { subject = "Auction successful: Copper Ore", daysLeft = 22.99, invoice = { name = "Copper Ore", bid = 500, cut = 25, count = 1 } }
    G.readInbox()
    check(#r.ledger.sales == 5, "the same sale a week apart is counted again")
    table.remove(r.ledger.sales)
    table.remove(inbox)
    inbox[#inbox + 1], inbox[#inbox + 2] = taken[1], taken[2]
    check(#r.ledger.sales == 4 and r.ledger.sales[3].cost == 475, "equal mails both counted")
    -- 0.2.124: the ledger is for snipes: a sale of an item the sniper never bought isn't recorded
    inbox[#inbox + 1] = { subject = "Auction successful: Linen Cloth", daysLeft = 29.98, invoice = { name = "Linen Cloth", bid = 900, cut = 45, count = 3 } }
    G.readInbox()
    check(#r.ledger.sales == 4, "a sale of what the sniper never bought: not in the ledger")
    table.remove(inbox)
    local e = r.ledger.expired[1]
    check(e.key == SFX .. ":5" and e.name == "Bandit Cloak" and e.qty == 1, "an expiry under the bought version")
    -- sell-through: Thorium sold 24 (20 matched), never expired
    local t, so, ex = G.sellThrough(2000)
    check(t and so == 20 and ex == 0 and near(t, 21 / 22, 1e-9) and G.sellThrough(SFX .. ":5") == nil,
        "sell-through from 3 outcomes, smoothed")
    for i = 1, 3 do
        inbox[#inbox + 1] = { subject = "Auction expired: Bandit Cloak", daysLeft = 29.5 - i / 100, items = { { name = "Bandit Cloak", count = 1, link = sfxLink(5) } } }
    end
    G.readInbox()
    local t2 = G.sellThrough(SFX .. ":5")
    check(t2 and near(t2, 1 / 6, 1e-9), "4 expiries, no sale: 1/6")
    -- it scales the version's sale speed
    ns.Data.clearCache(); V.clear()
    local v = V.of(SFX, today, SFX .. ":5")
    check(v.sellThrough and near(v.rate, v.m.rate * t2, 1e-9), "sale speed scaled by sell-through")
    -- report
    local lines = {}
    G.report(function(l) lines[#lines + 1] = l end)
    local all = table.concat(lines, "\n")
    check(all:find("profit on sold sniper buys: 13g 00s") and not all:find("sales not bought by the sniper")
        and all:find("not sold by mail yet %(at cost%): resale 1 units, 40g 00s") and all:find("sell%-through"),
        "ledger report: profit, other sales, stock, sell-through")
    -- saved records are checked and old ones dropped
    r.ledger.buys[#r.ledger.buys + 1] = { at = wall - 61 * 86400, name = "Old", qty = 1, cost = 1, left = 1 }
    r.ledger.sales[#r.ledger.sales + 1] = { at = wall, name = "Bad", qty = 1, net = "x", matched = 0 }
    local nb, ns_ = #r.ledger.buys, #r.ledger.sales
    G.clean(r.ledger, wall)
    check(#r.ledger.buys == nb - 1 and #r.ledger.sales == ns_ - 1, "ledger cleaned on load")
    -- cost of one reading of a full inbox (50 mails) with 500 mails already counted
    inbox = {}
    for i = 1, 50 do
        inbox[i] = { subject = "Auction successful: Item " .. i, daysLeft = 29 - i / 100,
            invoice = { name = "Item " .. i, bid = 1000 + i, cut = 50, count = 1 } }
    end
    for i = 1, 500 do
        r.ledger.seen["s|Old " .. i .. "|1|1"] = { wall - i * 3600 }
    end
    G.readInbox()
    local t0 = os.clock()
    for _ = 1, 100 do G.readInbox() end
    print(("mail reading: %.2f ms per reading of 50 mails (Lua 5.1)"):format((os.clock() - t0) * 10))
    r.ledger = led
    G.rebuild()
    _G.GetInboxNumItems = nil
end

-- 0.2.49: each row has its own Buy; a row click searches the AH; shift-click links it in chat.
do
    local Dl, Bu, U = ns.Deals, ns.Buy, ns.UI
    local HI, LO = 13301, 13302
    items[HI] = { name = "Gilded Cuirass", vendor = 100, gearLevel = 30, classID = 4, quality = 3 }
    items[LO] = { name = "Plain Gloves", vendor = 100, gearLevel = 30, classID = 4, quality = 3 }
    for _, id in ipairs({ HI, LO }) do
        local h = {}
        for d = today - 5, today - 1 do h[d] = { p = { 1000000 }, s = { 0.1 }, sold = 20, secs = 7200 } end
        ns.realm.items[id] = h
    end
    clock = clock + 30 -- any earlier press is long over
    ns.Data.clearCache(); ns.Value.clear(); Dl.clear()
    searchResults[HI] = { item = { { 100000, 1, 5201 }, { 900000, 1, 5202 } } }
    searchResults[LO] = { item = { { 600000, 1, 5301 } } }
    Dl.check(HI, true); Dl.check(LO, true)
    tick(10)
    local hi, lo = Dl.get(HI), Dl.get(LO)
    check(hi and lo and Dl.top() == hi, "two deals, the cuirass on top")
    -- the row shows the item as a chat link, its copies, type and profit
    hi.auctions[1].link = "|cff0070dd|Hitem:13301::::::::30|h[Gilded Cuirass]|h|r"
    local c = U.cells(hi)
    check(c.name:find("|Hitem:13301", 1, true) and not c.name:find("\195\151") and c.type:find("Resale")
        and c.profit:find("^|cff40ff40%+"), "row cells: link, type, profit")
    check(U.cells({ id = HI, kind = "item", name = "x", unit = 1, profit = 1, reason = "vendor", checkedAt = clock,
        auctions = { { u = 1 }, { u = 1 } } }).name:find("\195\1512"), "vendor copies: x2")
    check(U.linkOf(lo):find("[Plain Gloves]", 1, true), "no link yet: the name in brackets")
    -- Buy on the lower row buys that deal, not the top one
    local n0 = #callsNamed("PlaceBid")
    ns.realm.ledger = ns.realm.ledger or { buys = {}, sales = {}, expired = {}, seen = {} }
    local rows = U.rows()
    check(rows and #rows >= 2, "the window has rows")
    U.fillRow(rows[2], lo)
    rows[2].buy.scripts.OnEnter(rows[2].buy) -- the cursor comes onto the button before a click
    inPress = true
    rows[2].buy.scripts.OnClick(rows[2].buy)
    inPress = false
    local b = callsNamed("PlaceBid")
    check(#b == n0 + 1 and b[#b].args[1] == 5301 and b[#b].inPress, "a row's Buy buys its own deal")
    fire("AUCTION_HOUSE_PURCHASE_COMPLETED", 5301)
    -- 0.2.112: bought, with the cursor still on its Buy: the row stays, marked, its Buy off
    check(rows[2].deal.id == LO and rows[2].gone == "bought" and rows[2].buy.enabled == false and rows[2].tag.shown,
        "bought under the cursor: the row stays, marked bought")
    rows[2].buy.scripts.OnLeave(rows[2].buy)
    tick(1, 0)
    check(rows[2].gone ~= "bought" and (rows[2].deal == nil or rows[2].deal.id ~= LO or Dl.get(LO) ~= nil),
        "off the button: the bought row goes")
    Bu.press(LO)
    check(U.statusText():find("that deal is gone") or U.statusText():find("checking"),
        "Buy on a deal that is gone says so")
    -- a stale row: hovering re-checks it
    clock = clock + ns.db.settings.recheckAge
    U.fillRow(rows[1], Dl.get(HI))
    local s0 = #callsNamed("SendSearchQuery") + #callsNamed("SendBrowseQuery")
    rows[1].frame.scripts.OnEnter(rows[1].frame)
    tick(10)
    check(Dl.age(Dl.get(HI)) < 2 and #callsNamed("SendSearchQuery") + #callsNamed("SendBrowseQuery") > s0,
        "hovering a stale row re-checks it")
    rows[1].frame.scripts.OnLeave(rows[1].frame)
    tick(1, 0)
    Dl.get(HI).auctions[1].link = "|cff0070dd|Hitem:13301::::::::30|h[Gilded Cuirass]|h|r"
    -- the row click: the AH's search box
    local searched
    _G.AuctionHouseFrameDisplayMode = { Buy = 1 }
    _G.AuctionHouseFrame = { IsShown = function() return true end, SetDisplayMode = function(_, m) searched = { mode = m } end,
        SearchBar = { SearchBox = { SetText = function(_, t) searched.text = t end },
            StartSearch = function() searched.started = true end } }
    rows[1].frame.scripts.OnClick(rows[1].frame)
    check(searched and searched.mode == 1 and searched.text == "Gilded Cuirass" and searched.started,
        "a row click searches the AH for the item")
    -- no search box (another AH UI): the link goes to the chat box
    local inserted
    _G.AuctionHouseFrame = { IsShown = function() return true end, SearchBar = {} } -- StartSearch missing: errors
    _G.ChatEdit_InsertLink = function(l) inserted = l end
    rows[1].frame.scripts.OnClick(rows[1].frame)
    check(inserted and inserted:find("Gilded Cuirass") and U.statusText():find("chat box"), "no search box: link to chat")
    -- shift-click: the game's own modified click (chat link)
    local handled
    _G.IsModifiedClick = function() return true end
    _G.HandleModifiedItemClick = function(l) handled = l end
    rows[1].frame.scripts.OnClick(rows[1].frame)
    check(handled and handled:find("|Hitem:13301", 1, true), "shift-click links the item")
    _G.IsModifiedClick, _G.HandleModifiedItemClick, _G.ChatEdit_InsertLink = nil, nil, nil
    _G.AuctionHouseFrame, _G.AuctionHouseFrameDisplayMode = nil, nil
    -- a commodity quote outstanding: another row's Buy cancels it and buys that one
    ns.db.settings.onePress = 0
    searchResults[COMMODITY] = { commodity = { { 8000, 20 }, { 20000, 40 } } }
    ns.Data.clearCache(); ns.Value.clear()
    local sitC = ns.realm.snap[COMMODITY] and ns.realm.snap[COMMODITY].sitSince
    if sitC then ns.realm.snap[COMMODITY].sitSince = wall end -- a fresh cheapest listing (not sitting)
    Dl.check(COMMODITY, true)
    tick(10)
    if Dl.get(COMMODITY) then
        local q0, c0 = #callsNamed("StartCommoditiesPurchase"), #callsNamed("CancelCommoditiesPurchase")
        inPress = true; Bu.press(COMMODITY); inPress = false
        check(#callsNamed("StartCommoditiesPurchase") == q0 + 1, "a commodity row's Buy asks for a quote")
        local p0 = #callsNamed("PlaceBid")
        inPress = true; Bu.press(HI); inPress = false
        check(#callsNamed("CancelCommoditiesPurchase") == c0 + 1 and #callsNamed("PlaceBid") == p0 + 1
            and callsNamed("PlaceBid")[p0 + 1].args[1] == 5201, "another row's Buy: the quote is cancelled, that deal bought")
        fire("AUCTION_HOUSE_PURCHASE_COMPLETED", 5201)
    else
        check(false, "commodity deal for the quote test")
    end
    Dl.clear()
end

-- 0.2.50: the ledger window, docked under the sniper window.
do
    local G, W = ns.Ledger, ns.LedgerWindow
    local led = ns.realm.ledger
    local day = 86400
    ns.realm.ledger = {
        buys = {
            { at = wall - 9 * day, id = 13301, key = 13301, name = "Gilded Cuirass", qty = 1, cost = 100000, reason = "market", left = 0 },
            { at = wall - 2 * day, id = 13301, key = 13301, name = "Gilded Cuirass", qty = 1, cost = 120000, reason = "market", left = 1 },
            { at = wall - 12 * day, id = COMMODITY, key = COMMODITY, name = "Copper Ore", qty = 20, cost = 40000, reason = "market", left = 0 },
            { at = wall - 3 * day, id = 13302, key = 13302, name = "Plain Gloves", qty = 1, cost = 50000, reason = "disenchant",
                left = 0, de = 1, deValue = 70000 },
        },
        sales = {
            { at = wall - day, name = "Gilded Cuirass", key = 13301, qty = 1, net = 300000, matched = 1, cost = 100000 },
            { at = wall - 10 * day, name = "Copper Ore", key = COMMODITY, qty = 20, net = 60000, matched = 20, cost = 40000 },
            { at = wall - day, name = "Linen Cloth", qty = 5, net = 2000, matched = 0 },
        },
        expired = {
            { at = wall - 4 * day, name = "Gilded Cuirass", key = 13301, qty = 2 },
        },
        seen = {},
    }
    G.rebuild()
    local list, t = G.items(wall)
    check(#list == 4 and t.spent == 310000 and t.units == 23 and t.profit == 220000 and t.week == 200000
        and t.net == 362000 and t.sales == 3, "ledger totals: spent, profit, last 7 days, sales net")
    check(t.left == 1 and t.stock == 120000 and t.deN == 1 and t.deValue == 70000 and t.deCost == 50000
        and t.otherN == 5 and t.otherNet == 2000, "ledger totals: unsold, disenchanted, other sales")
    -- opened from the sniper window's Ledger button (or /snipe ledger); remembered
    local reads = 0
    local realItems = G.items
    G.items = function(...) reads = reads + 1 return realItems(...) end
    W.changed() -- the test swapped the ledger
    check(reads == 0, "closed: the ledger isn't read")
    SlashCmdList.FOREVERSNIPER("ledger")
    check(W.isShown() and ns.db.ledgerOpen == true and reads == 1, "/snipe ledger opens the window, read once")
    local l = W.list()
    check(l[1].name == "Gilded Cuirass" and l[2].name == "Copper Ore" and l[3].name == "Linen Cloth" and l[4].name == "Plain Gloves",
        "rows by profit, largest first")
    W.refresh(); W.refresh()
    check(reads == 1, "refreshing without a change doesn't read the ledger again")
    local c = W.cells(l[1])
    check(c.profit:find("+20g 00s", 1, true) and c.rate == "40%" and c.left == "1" and c.name:find("[Gilded Cuirass]", 1, true),
        "item row: profit, sell-through, unsold")
    local gl = W.cells(l[4])
    local hd = W.heads
    for _, k in ipairs({ "de", "vendor", "ah", "left" }) do
        hd[k].label.SetText = function(self, x) rawset(self, "_text", x) end
    end
    W.refresh()
    check(hd.de.tag and hd.de.tag.shown and hd.vendor.tag and hd.vendor.tag.shown and hd.ah.tag and hd.ah.tag.shown
        and not rawget(hd.left, "tag") and hd.de.label._text == "" and hd.vendor.label._text == "" and hd.ah.label._text == ""
        and hd.left.label._text == "UNSOLD", "AH, Vendor and DE'd headers: coloured tags (AH like Resale), no plain title beside them")
    local sk0, sd0 = W.sortKey, W.sortDesc
    W.sortBy("de")
    check(hd.de.label._text == " \226\150\188" and hd.ah.label._text == "", "sorted by DE'd: the arrow beside its tag")
    W.sortKey, W.sortDesc = sk0, sd0
    W.sort(); W.filter(); W.refresh()
    check(W.cells(l[3]).profit:find("-", 1, true) and gl.de:find("1", 1, true) and gl.de:find("|cff", 1, true) and gl.left:find("-", 1, true),
        "other sale: no profit; disenchanted shown in DE, not as unsold")
    check(W.summary(t):find("Profit |cff40ff40+22g 00s|r  (7 days |cff40ff40+20g 00s|r)", 1, true)
        and W.summary(t):find("Disenchanted 1 for 5g 00s:", 1, true), "summary line")
    -- 0.2.83: the tiles, the disenchanting strip, the tabs and the search box
    local tl = W.tiles(t)
    check(#tl == 6 and tl[1].value:find("+22g 00s", 1, true) and tl[1].sub:find("+20g 00s", 1, true)
        and tl[3].value == "36g 20s" and tl[3].sub == "3 sold, net \194\183 5 other" and tl[3].tip:find("5 for 20s 00c", 1, true)
        and tl[4].value == "12g 00s" and tl[5].value == "-" and tl[6].sub == "open mailbox to update",
        "the six tiles: profit (7 days under it), sold (other sales in its tooltip), unsold, vendors, mail")
    local wt = setmetatable({ waitN = 16, waitNet = 69500 }, { __index = function() return 0 end })
    check(ns.LedgerWindow.tiles(wt)[6].sub == "16 sold, not collected", "the mail tile's line is short enough for the tile")
    check(ns.LedgerWindow.tiles(wt)[6].value:find("~6g 95s", 1, true) and not ns.LedgerWindow.tiles(wt)[6].value:find("about", 1, true),
        "the mail tile's value: ~ for about")
    check(W.deLine(t):find("1 items for 5g 00s", 1, true) and W.deLine({ deN = 0 }) == "", "the disenchanting strip, only when some were")
    local n = W.tabCounts()
    check(n.all == 4 and n.unsold == 1 and n.sold == 3 and n.de == 1 and n.vendor == 0, "each tab's count")
    W.setTab("de")
    check(#W.shown() == 1 and W.shown()[1].name == "Plain Gloves" and W.offset == 0, "the Disenchanted tab: those items only")
    W.setTab("sold")
    check(#W.shown() == 3 and W.shown()[1].name == "Gilded Cuirass" and W.shown()[3].name == "Linen Cloth",
        "the Sold tab, still by profit")
    W.setTab("de")
    W.scrollTo(5)
    check(W.offset == 0, "scrolling stops at the tab's own rows")
    local keep = {}
    for _, tab in ipairs(W.TABS) do keep[tab.key] = tab.keep end
    check(keep.sold({ sold = 0, waitN = 1 }) and keep.de({ de = 0, deGot = 2 }) and not keep.sold({ sold = 0, waitN = 0 }),
        "sold includes gold in the mail; disenchanted includes the materials")
    W.setTab("all")
    W.setFind("ORE")
    check(#W.shown() == 1 and W.shown()[1].name == "Copper Ore", "the search box: names holding it, any case")
    W.setFind("")
    check(#W.shown() == 4 and reads == 1, "cleared: every item again, the ledger not read again")
    -- 0.2.85: shift-right-click takes an item out; /snipe ledger undo puts it back where it was
    local L0 = ns.realm.ledger
    local before = { buys = #L0.buys, sales = #L0.sales, expired = #L0.expired }
    local firstBuy = L0.buys[1]
    _G.IsShiftKeyDown = function() return false end
    W.remove({ name = "nothing here" })
    check(#W.list() == 4, "an item the ledger doesn't hold: nothing taken out")
    local n = W.remove({ name = "Gilded Cuirass" })
    local l2, t2 = W.list()
    check(n == 4 and #l2 == 3 and #L0.buys == before.buys - 2 and #L0.sales == before.sales - 1 and #L0.expired == 0
        and t2.spent == 310000 - 220000 and lastChat:find("removed Gilded Cuirass", 1, true), "taken out: its buys, sales and expiries")
    SlashCmdList.FOREVERSNIPER("ledger undo")
    check(#W.list() == 4 and L0.buys[1] == firstBuy and #L0.buys == before.buys and #L0.sales == before.sales
        and #L0.expired == before.expired and select(2, W.list()).profit == 220000 and lastChat:find("put Gilded Cuirass back", 1, true),
        "undo: every record back where it was, the totals as before")
    SlashCmdList.FOREVERSNIPER("ledger undo")
    check(lastChat:find("nothing taken out", 1, true), "undo twice: nothing more")
    local r1 = W.rows[1]
    local first = r1.item.name
    r1.frame.scripts.OnClick(r1.frame, "RightButton")
    check(#W.list() == 4, "a right-click without shift: nothing taken out")
    _G.IsShiftKeyDown = function() return true end
    r1.frame.scripts.OnClick(r1.frame, "RightButton")
    check(#W.list() == 3 and W.list()[1].name ~= first, "shift-right-click on a row: that item taken out")
    SlashCmdList.FOREVERSNIPER("ledger undo")
    check(#W.list() == 4 and W.list()[1].name == first, "and back")
    _G.IsShiftKeyDown = nil
    W.sortBy("name")
    l = W.list()
    check(l[1].name == "Copper Ore" and l[4].name == "Plain Gloves", "a column title sorts (names A-Z)")
    W.sortBy("name")
    check(W.list()[1].name == "Plain Gloves", "the same title again: reversed")
    W.sortBy("profit")
    -- a new buy shows at once
    local reads0 = reads
    G.bought(13303, 13303, "Silk Cloth", 10, 9000, "market", wall)
    check(reads == reads0 + 1 and #W.list() == 5, "a buy updates the open window")
    check(not W.bar:IsShown() and not W.barUp:IsShown(), "every item fits: no scroll bar")
    -- an item with no id (a sale of something the sniper never bought): click doesn't error
    local gi = _G.GetItemInfo
    _G.GetItemInfo = function(id) assert(id, "Usage: GetItemInfo(itemID|\"name\"|\"itemlink\")") return gi(id) end
    local put
    _G.ChatEdit_InsertLink = function(x) put = x end
    local ok = pcall(ns.UI.searchAH, { name = "Linen Cloth" })
    local ok2 = pcall(W.cells, W.list()[3])
    _G.GetItemInfo, _G.ChatEdit_InsertLink = gi, nil
    ok = ok and put and put:find("[Linen Cloth]", 1, true)
    check(ok and ok2, "an item known only by name: no GetItemInfo(nil)")
    -- closing it: stays closed with the sniper window
    W.show(false)
    check(not W.isShown() and ns.db.ledgerOpen == nil, "closed: remembered closed")
    W.toggle()
    check(W.isShown(), "toggle opens it")
    -- cost of reading a large ledger: 2000 buys, 2000 sales, 500 expiries
    local L = ns.realm.ledger
    for i = 1, 2000 do
        L.buys[#L.buys + 1] = { at = wall - i * 600, id = 20000 + i % 300, key = 20000 + i % 300, name = "Item " .. i % 300,
            qty = 1, cost = 10000, reason = "market", left = i % 2 }
        L.sales[#L.sales + 1] = { at = wall - i * 600, name = "Item " .. i % 300, qty = 1, net = 15000, matched = 1, cost = 10000 }
    end
    for i = 1, 500 do
        L.expired[#L.expired + 1] = { at = wall - i * 600, name = "Item " .. i % 300, qty = 1 }
    end
    local t0 = os.clock()
    for _ = 1, 20 do W.changed() end
    print(("ledger window: %.1f ms to rebuild from 4500 records (Lua 5.1)"):format((os.clock() - t0) * 1000 / 20))
    -- 0.2.76: the scroll bar
    local bar, up, down = W.bar, W.barUp, W.barDown
    local nItems = #W.list()
    check(bar:IsShown() and up:IsShown() and bar.min == 0 and bar.max == nItems - W.ROWS and bar.value == 0
        and up.enabled == false and down.enabled == true, "more items than rows: the scroll bar, at the top")
    bar.scripts.OnValueChanged(bar, 40.4)
    check(W.offset == 40 and bar.value == 40 and up.enabled,
        "dragging the knob scrolls the rows")
    down.scripts.OnClick(down)
    check(W.offset == 40 + W.ROWS and bar.value == 40 + W.ROWS, "the next-page arrow: a page")
    up.scripts.OnClick(up)
    up.scripts.OnClick(up)
    check(W.offset == 40 - W.ROWS, "the previous-page arrow: a page")
    bar.scripts.OnMouseWheel(bar, -1)
    check(W.offset == 43 - W.ROWS and bar.value == 43 - W.ROWS, "the wheel on the bar scrolls, and the bar follows")
    bar.scripts.OnValueChanged(bar, nItems + 50)
    check(W.offset == nItems - W.ROWS and down.enabled == false, "past the end: the last rows")
    local refresh, draws = W.refresh, 0
    W.refresh = function() draws = draws + 1 refresh() end
    bar.scripts.OnValueChanged(bar, W.offset)
    bar.scripts.OnMouseWheel(bar, -1) -- at the end already
    bar.scripts.OnValueChanged(bar, W.offset - 1)
    W.refresh = refresh
    check(draws == 1, "the same value, or the wheel past the end: nothing redrawn; a new one: once")
    W.show(false)
    G.items = realItems
    ns.realm.ledger = led
    G.rebuild()
end

-- 0.2.76: Profit counts disenchanting (on the disenchanted item's row), vendor sales, and sales
-- whose gold is still in the mail.
do
    local G, W = ns.Ledger, ns.LedgerWindow
    local led = ns.realm.ledger
    local day = 86400
    local function row(list, name)
        for _, it in ipairs(list) do if it.name == name then return it end end
    end
    local function colSum(list)
        local n = 0
        for _, it in ipairs(list) do n = n + it.profit end
        return n
    end
    -- two belts (10g, 6g) disenchanted into shards; some shards sold
    ns.realm.ledger = {
        buys = {
            { at = wall - 3 * day, id = 14001, key = 14001, name = "Belt A", qty = 1, cost = 100000, reason = "disenchant",
                left = 0, de = 1, deValue = 150000 },
            { at = wall - 3 * day, id = 14002, key = 14002, name = "Belt B", qty = 1, cost = 60000, reason = "disenchant",
                left = 0, de = 1, deValue = 90000 },
        },
        mats = {
            { at = wall - 3 * day, id = 14100, key = 14100, name = "Shard", qty = 2, left = 2, cost = 100000, from = "Belt A" },
            { at = wall - 3 * day, id = 14100, key = 14100, name = "Shard", qty = 1, left = 1, cost = 60000, from = "Belt B" },
        },
        sales = {}, expired = {}, posts = {}, seen = {},
    }
    local L = ns.realm.ledger
    local s, parts = G.sold(L, "Shard", 2, 130000, wall - day)
    check(s.deN == 2 and s.deCost == 100000 and s.matched == 2 and #parts == 1 and parts[1][2] == 2,
        "a sale of materials notes its disenchanted part")
    local list, t = G.items(wall)
    local a, b, sh = row(list, "Belt A"), row(list, "Belt B"), row(list, "Shard")
    check(a.profit == 30000 and a.matSold == 2 and a.matNet == 130000 and b.profit == 0 and sh.profit == 0,
        "the materials' profit is on the disenchanted item's row: " .. a.profit .. " / " .. sh.profit)
    check(t.profit == 30000 and colSum(list) == t.profit, "the Profit column adds up to the total, counted once")
    check(t.matGot == 3 and t.matSold == 2 and t.matNet == 130000 and t.matProfit == 30000 and t.matLeft == 1
        and t.matStock == 60000, "disenchanting totals: materials, sold, net, profit, unsold at cost")
    local c, cs = W.cells(a), W.cells(sh)
    check(c.de:find("1", 1, true) and c.net:find("13g 00s") and c.profit:find("+3g 00s", 1, true),
        "the disenchanted item's row: DE'd, its materials' sales and profit")
    check(cs.bought:find("-", 1, true) and cs.ah:find("-", 1, true) and cs.de:find("-", 1, true) and cs.spent:find("-", 1, true)
        and cs.net:find("-", 1, true) and cs.profit:find("-", 1, true) and cs.left == "1",
        "the material's row: only its own (one still held); its sales are on the belt's row, not twice")
    local sum = W.summary(t)
    check(sum:find("Disenchanted 2 for 16g 00s:|r 3 materials, 2 sold for 13g 00s net, profit |cff40ff40+3g 00s|r; 1 unsold (6g 00s at cost)", 1, true),
        "the disenchanting line: " .. sum)
    local tip = table.concat(W.details(a), "\n") .. "\n" .. table.concat(W.details(sh), "\n")
    check(tip:find("its materials: Shard x2 (2 sold)", 1, true) and tip:find("counted on this row", 1, true)
        and tip:find("3 from disenchanting Belt A x2, Belt B x1", 1, true)
        and tip:find("2 of those sold for 13g 00s net: shown on the disenchanted items' rows, with their profit (|cff40ff40+3g 00s|r)", 1, true),
        "tooltips say where the numbers come from")
    -- 0.2.86: one place for each amount
    check(not sh.folded and sh.ownSold == 0 and sh.ownNet == 0, "a material still held stays in the list, with nothing of its own sold")
    -- two belts of different cost, one shard each, both sold: each row's profit is its net less its own cost
    local saved = { L.buys, L.mats, L.sales }
    L.buys = { { at = wall - 3 * day, id = 14001, key = 14001, name = "Belt A", qty = 1, cost = 30000, reason = "disenchant", left = 0, de = 1, deValue = 1 },
        { at = wall - 3 * day, id = 14002, key = 14002, name = "Belt B", qty = 1, cost = 70000, reason = "disenchant", left = 0, de = 1, deValue = 1 },
        { at = wall - 3 * day, id = 14005, key = 14005, name = "Belt D", qty = 1, cost = 20000, reason = "disenchant", left = 0, de = 1, deValue = 1 } }
    L.mats = { { at = wall - 3 * day, id = 14100, key = 14100, name = "Shard", qty = 1, left = 1, cost = 30000, from = "Belt A" },
        { at = wall - 3 * day, id = 14100, key = 14100, name = "Shard", qty = 1, left = 1, cost = 70000, from = "Belt B" } }
    L.sales = {}
    -- (0.2.124: the ledger keeps only the sniper's units: the third shard is one it bought itself)
    L.buys[#L.buys + 1] = { at = wall - 3 * day, id = 14100, key = 14100, name = "Shard", qty = 1, cost = 50000, reason = "market", left = 1 }
    G.sold(L, "Shard", 3, 150000, wall - day) -- 1 the sniper bought, 2 from disenchanting
    list, t = G.items(wall)
    a, b, sh = row(list, "Belt A"), row(list, "Belt B"), row(list, "Shard")
    check(a.matNet == 50000 and a.profit == 50000 - 30000 and b.matNet == 50000 and b.profit == 50000 - 70000,
        "each belt: its shard's sale less its own cost (net less spent)")
    check(sh.ownSold == 1 and sh.ownNet == 50000 and sh.profit == 0 and colSum(list) == t.profit and t.profit == 0 and not sh.folded,
        "the shard's row: the other sale only (not in the profit); the column still adds up")
    local cd = W.cells(row(list, "Belt D"))
    check(row(list, "Belt D").deMissing and cd.net:find("not recorded", 1, true) and cd.profit:find("-", 1, true)
        and table.concat(W.details(row(list, "Belt D")), " "):find("no materials were recorded", 1, true),
        "disenchanted with no materials recorded: said, not left blank")
    check(W.cells(sh).ah == "1" and W.cells(sh).net:find("5g 00s", 1, true), "the shard's row shows its own sale")
    L.buys[#L.buys + 1] = { at = wall - day, id = 14006, key = 14006, name = "Cloth", qty = 4, cost = 4, reason = "market", left = 4 }
    G.sold(L, "Cloth", 2, 4, wall - day)
    W.changed()
    local sk, sd = W.sortKey, W.sortDesc
    W.sortKey = nil
    W.sortBy("ah")
    check(W.list()[1].name == "Cloth", "sorting by AH: by what the column shows (the shard's own 1, not 3)")
    -- a vendor sale: in Vendor, not AH; the shard's disenchanted vendor sale stays off its row
    L.buys[#L.buys + 1] = { at = wall - day, id = 14100, key = 14100, name = "Shard", qty = 1, cost = 1, reason = "market", left = 1 }
    G.sold(L, "Cloth", 1, 1, wall - day, true)
    G.sold(L, "Shard", 1, 1, wall - day, true)
    W.changed()
    local cl, shv = row(W.list(), "Cloth"), row(W.list(), "Shard")
    check(cl.ownVendor == 1 and cl.ownAH == 2 and W.cells(cl).vendor == "1" and W.cells(cl).ah == "2",
        "a vendor sale counts in Vendor, not AH")
    check(shv.ownVendor == 1 and shv.ownAH == 1 and W.cells(shv).vendor == "1",
        "a material: AH and Vendor add up to its own sold")
    W.sortBy("vendor")
    check(W.list()[1].name == "Cloth" and W.list()[2].name == "Shard" and (W.list()[3].ownVendor or 0) == 0, "sorting by Vendor")
    L.sales[#L.sales] = nil
    L.sales[#L.sales] = nil
    -- disenchanted shards sold to a vendor: on the belts' rows, not in the shard's Vendor column
    local keep = { L.buys, L.mats, L.sales }
    L.mats = { { at = wall - 3 * day, id = 14100, key = 14100, name = "Shard", qty = 1, left = 1, cost = 30000, from = "Belt A" },
        { at = wall - 3 * day, id = 14100, key = 14100, name = "Shard", qty = 1, left = 1, cost = 70000, from = "Belt B" },
        { at = wall - 3 * day, id = 14100, key = 14100, name = "Shard", qty = 1, left = 1, cost = 10000, from = "Belt X" } }
    L.sales = {}
    G.sold(L, "Shard", 2, 2, wall - day, true)
    G.sold(L, "Cloth", 1, 1, wall - day, true)
    W.changed()
    shv = row(W.list(), "Shard")
    check(shv.vendor == 2 and shv.ownVendor == 0 and W.cells(shv).vendor:find("-", 1, true),
        "disenchanted shards sold to a vendor: on the belts' rows, not the shard's")
    W.sortBy("vendor") -- already sorted by Vendor: twice, back to largest first
    W.sortBy("vendor")
    check(W.list()[1].name == "Cloth", "sorting by Vendor: by what the column shows (Cloth 1 over the shard's 0)")
    G.sold(L, "Shard", 1, 1, wall - day, true) -- the third: from a belt not in the ledger, so it stays
    W.changed()
    shv = row(W.list(), "Shard")
    check(shv.vendor == 3 and shv.deVendor == 3 and shv.deUsed == 2 and shv.ownVendor == 1 and shv.ownAH == 0,
        "a disenchanted unit not moved stays in the shard's Vendor column")
    L.buys, L.mats, L.sales = keep[1], keep[2], keep[3]
    W.sortKey, W.sortDesc = sk, sd
    W.sort()
    table.remove(L.buys)
    table.remove(L.buys)
    table.remove(L.buys) -- (the shards it bought)
    L.sales[#L.sales] = nil
    L.sales, L.mats[1].left, L.mats[2].left = {}, 1, 1
    G.sold(L, "Shard", 2, 100000, wall - day)
    list = G.items(wall)
    sh = row(list, "Shard")
    check(sh.folded, "a material whose units all went to the belts' rows: folded away")
    local keep = {}
    for _, tab in ipairs(W.TABS) do keep[tab.key] = tab.keep end
    check(not keep.all(sh) and keep.de(sh) and keep.all(row(list, "Belt A")), "folded: not in All, still in Disenchanted")
    L.buys, L.mats, L.sales = saved[1], saved[2], saved[3]
    -- two belts' shards sold at once: the moved parts add up exactly, whatever the rounding
    L.mats[2].left, L.sales = 1, {}
    L.mats[1].left = 2
    G.sold(L, "Shard", 3 - 1 + 1, 100001, wall - day) -- 3 units, 1 copper over a round number
    list, t = G.items(wall)
    check(colSum(list) == t.profit and row(list, "Shard").profit == 0, "an odd net: still counted once, exactly")
    -- a sale from before 0.2.76 (no deN): all of it disenchanted when the sniper bought none of it
    L.sales = { { at = wall - day, name = "Shard", key = 14100, qty = 2, net = 130000, matched = 2, cost = 100000 } }
    L.mats[1].left, L.mats[2].left = 0, 1
    list, t = G.items(wall)
    check(row(list, "Belt A").profit == 30000 and t.matProfit == 30000 and colSum(list) == t.profit,
        "an older sale of materials: counted as disenchanting's")
    -- lost deposits on materials stay on the material's row, and in the total
    L.posts = { { at = wall - day, id = 14100, key = 14100, name = "Shard", qty = 1, unit = 70000, deposit = 500,
        state = "expired", endAt = wall - day } }
    list, t = G.items(wall)
    check(row(list, "Shard").profit == -500 and t.profit == 29500 and colSum(list) == t.profit and t.matProfit == 29500,
        "a lost deposit stays on the material's row, and counts against disenchanting")
    L.posts = {}
    -- three items' shards, one each, sold for 1 copper of profit in all: the moved parts add up
    L.buys = { L.buys[1], L.buys[2],
        { at = wall - 3 * day, id = 14003, key = 14003, name = "Belt C", qty = 1, cost = 1, reason = "disenchant",
            left = 0, de = 1, deValue = 1 } }
    L.buys[1].cost, L.buys[2].cost = 1, 1
    L.mats = {
        { at = wall - 3 * day, id = 14100, key = 14100, name = "Shard", qty = 1, left = 1, cost = 1, from = "Belt A" },
        { at = wall - 3 * day, id = 14100, key = 14100, name = "Shard", qty = 1, left = 1, cost = 1, from = "Belt B" },
        { at = wall - 3 * day, id = 14100, key = 14100, name = "Shard", qty = 1, left = 1, cost = 1, from = "Belt C" },
    }
    L.sales = {}
    G.sold(L, "Shard", 3, 4, wall - day)
    list, t = G.items(wall)
    check(row(list, "Shard").profit == 0 and colSum(list) == 1 and t.profit == 1,
        "a copper of profit over three items: moved whole, none left on the material's row")
    -- materials sold, but their sales are older than the ledger keeps: nothing to move
    L.sales = {}
    list, t = G.items(wall)
    check(row(list, "Belt A").profit == 0 and row(list, "Belt A").matSold == 0 and row(list, "Belt A").matNet == nil,
        "materials whose sales are gone: nothing moved")
    -- the sniper bought some of that material too: only the disenchanted part is disenchanting's
    L.mats = { { at = wall - 3 * day, id = 14100, key = 14100, name = "Shard", qty = 1, left = 1, cost = 1000, from = "Belt A" } }
    L.buys[#L.buys + 1] = { at = wall - 3 * day, id = 14100, key = 14100, name = "Shard", qty = 1, cost = 3000,
        reason = "market", left = 1 }
    G.sold(L, "Shard", 2, 10000, wall - day)
    list, t = G.items(wall)
    check(t.matProfit == 4000 and row(list, "Belt A").profit == 4000 and row(list, "Shard").profit == 2000,
        "a material also bought: its disenchanted part's profit to the item, the bought part's on its row")
    L.buys[#L.buys] = nil
    L.mats, L.sales = {}, {}

    -- sold, gold in the mail: counted at its price less the cut until the mail is read
    _G.ERR_AUCTION_SOLD_S = "A buyer has been found for your auction of %s."
    L.buys[#L.buys + 1] = { at = wall - day, id = 14200, key = 14200, name = "Helm", qty = 1, cost = 50000,
        reason = "market", left = 1 }
    local post = G.posted({ id = 14200, key = 14200, name = "Helm", qty = 1, unit = 100000, deposit = 1000, cost = 50000,
        auctionID = 77, commodity = false })
    check(post.commodity == false, "a post notes it isn't a commodity")
    local p0 = select(2, G.items(wall)).profit
    G.onSold("A buyer has been found for your auction of |cff1eff00|Hitem:14200::::::::|h[Helm]|h|r.")
    check(post.state == "sold" and post.waiting == true, "the sold message: the post sold, its gold waiting")
    list, t = G.items(wall)
    local helm = row(list, "Helm")
    check(t.waitN == 1 and t.waitNet == 95000 and t.profit == p0 + 45000 and helm.profit == 45000
        and W.cells(helm).ah:find("1", 1, true) and W.cells(helm).ah:find("ffd100", 1, true) and W.cells(helm).net:find("9g 50s"), "waiting gold counts in Profit: 95g less 50g cost")
    check(W.summary(t):find("sold, gold in the mail 1 (about 9g 50s)", 1, true), "the summary names it")
    G.onSold("A buyer has been found for your auction of Helm.")
    check(select(2, G.items(wall)).waitN == 1, "a second message with no live post: nothing more")
    -- the mail read: the sale replaces the estimate, not added to it
    G.sold(L, "Helm", 1, 95000, wall)
    list, t = G.items(wall)
    check(post.waiting == nil and post.state == "sold" and t.waitN == 0 and t.profit == p0 + 45000,
        "its mail read: the sale replaces the estimate (counted once)")
    -- the mail read first: the message after it doesn't count it again
    L.buys[#L.buys + 1] = { at = wall - day, id = 14200, key = 14200, name = "Helm", qty = 1, cost = 50000,
        reason = "market", left = 1 }
    local post2 = G.posted({ id = 14200, key = 14200, name = "Helm", qty = 1, unit = 100000, deposit = 1000,
        cost = 50000, auctionID = 78, commodity = false })
    local post3 = G.posted({ id = 14200, key = 14200, name = "Helm", qty = 1, unit = 100000, deposit = 1000,
        cost = 50000, auctionID = 79, commodity = false })
    G.sold(L, "Helm", 1, 95000, wall)
    G.onSold("A buyer has been found for your auction of Helm.")
    check(post2.state == "sold" and post3.state == "live" and not post3.waiting, "mail first, message after: counted once")
    -- a post the ledger has no cost for (not the sniper's): its gold counted, no profit
    local nc = G.posted({ id = 14400, key = 14400, name = "Cloak", qty = 1, unit = 20000, deposit = 0, auctionID = 81 })
    local before = select(2, G.items(wall)).profit
    fire("CHAT_MSG_SYSTEM", "A buyer has been found for your auction of Cloak.")
    t = select(2, G.items(wall))
    check(nc.waiting and nc.commodity == nil and t.profit == before and t.waitNet == 19000,
        "the sold message (an event): a single item with no cost: gold in the mail, no profit")
    -- a post from before 0.2.76 (commodity not known): only a single unit
    local old5 = G.posted({ id = 14500, key = 14500, name = "Herb", qty = 5, unit = 100, deposit = 0, auctionID = 82 })
    G.onSold("A buyer has been found for your auction of Herb.")
    check(old5.state == "live", "an older post of 5 (maybe a commodity): left to its mail")
    -- a commodity post can sell in parts: only its mail counts it
    local cpost = G.posted({ id = 14300, key = 14300, name = "Ore", qty = 20, unit = 100, deposit = 0, auctionID = 80,
        commodity = true })
    G.onSold("A buyer has been found for your auction of Ore.")
    check(cpost.state == "live" and not cpost.waiting, "a commodity post of 20: not marked sold by the message")
    -- saved: checked on load
    L.posts[#L.posts + 1] = { at = wall, name = "Bad", qty = 1, unit = 1, deposit = 0, state = "live", waiting = true }
    L.sales[#L.sales + 1] = { at = wall, name = "Bad", qty = 1, net = 1, matched = 1, deN = 2 }
    local n0, s0 = #L.posts, #L.sales
    ns.realm.ledger = G.clean(L, wall)
    L = ns.realm.ledger
    check(#L.posts == n0 - 1 and #L.sales == s0 - 1, "a waiting post that isn't sold, or more disenchanted than matched: dropped")

    -- vendor sales (0.2.81: from events, no hooks): the buyback list and the money, both in time
    local shelf = {} -- the merchant's buyback list: { name, link, price, qty }
    _G.GetNumBuybackItems = function() return #shelf end
    _G.GetBuybackItemInfo = function(i) local e = shelf[i] if e then return e.name, nil, e.price, e.qty end end
    _G.GetBuybackItemLink = function(i) return shelf[i] and shelf[i].link end
    local function helmLink(n) return "|cff1eff00|Hitem:14200::::::::|h[" .. (n or "Helm") .. "]|h|r" end
    local m0 = money
    L.buys[#L.buys + 1] = { at = wall - day, id = 14200, key = 14200, name = "Helm", qty = 1, cost = 50000,
        reason = "market", left = 1 }
    local helmLeft = function() local n = 0 for _, b in ipairs(L.buys) do if b.name == "Helm" then n = n + b.left end end return n end
    check(helmLeft() == 1, "a helm in stock")
    local sales0 = #L.sales
    fire("MERCHANT_SHOW")
    local function sell(e, moneyFirst, gain)
        if moneyFirst then money = money + (gain or e.price) fire("PLAYER_MONEY") end
        table.insert(shelf, e)
        if #shelf > 12 then table.remove(shelf, 1) end
        fire("MERCHANT_UPDATE")
        if not moneyFirst then money = money + (gain or e.price) fire("PLAYER_MONEY") end
    end
    sell({ name = "Helm", link = helmLink(), price = 30000, qty = 1 }, false, 29999)
    check(#L.sales == sales0 and helmLeft() == 1, "money that isn't its price: no sale")
    clock = clock + G.VENDOR_SECS + 1 -- those halves, unmatched, expire
    sell({ name = "Helm base", link = helmLink(), price = 30000, qty = 1 }, true) -- the link has the full name
    local vs = L.sales[#L.sales]
    check(#L.sales == sales0 + 1 and vs.vendor and vs.net == 30000 and vs.cost == 50000 and helmLeft() == 0,
        "sold to a vendor (money first, then the list): a sale at its price, against its cost")
    check(post3.state == "live", "a vendor sale doesn't end your post of that item")
    money = money - 30000 -- spent elsewhere (nothing came off the list): the sale stays
    fire("PLAYER_MONEY")
    clock = clock + G.VENDOR_SECS + 1
    check(#L.sales == sales0 + 1, "money spent, but not a buyback: the vendor sale stays")
    list, t = G.items(wall)
    check(t.vendorN == 1 and t.vendorNet == 30000 and row(list, "Helm").vendor == 1
        and W.summary(t):find("to vendors 1 (3g 00s)", 1, true), "vendor sales in the totals and summary")
    G.rebuild()
    check(G.outcomes(14200) == nil or G.outcomes(14200).sold == 2, "a vendor sale isn't an AH outcome")
    -- another Helm at another price bought back: not this sale
    table.insert(shelf, { name = "Helm", link = helmLink(), price = 20000, qty = 1 })
    fire("MERCHANT_UPDATE")
    clock = clock + G.VENDOR_SECS + 1
    fire("MERCHANT_UPDATE")
    table.remove(shelf, #shelf)
    fire("MERCHANT_UPDATE")
    money = money - 20000
    fire("PLAYER_MONEY")
    check(#L.sales == sales0 + 1 and helmLeft() == 0, "a buyback at another price: the vendor sale stays")
    -- off the list with no money going out: not a buyback
    local gone = table.remove(shelf, #shelf)
    fire("MERCHANT_UPDATE")
    clock = clock + G.VENDOR_SECS + 1
    fire("MERCHANT_UPDATE")
    check(#L.sales == sales0 + 1 and helmLeft() == 0, "off the list, no money out: the vendor sale stays")
    shelf[#shelf + 1] = gone
    fire("MERCHANT_UPDATE")
    clock = clock + G.VENDOR_SECS + 1
    fire("MERCHANT_UPDATE")
    -- bought back: off the list and the money down by its price: the sale goes, the stock returns
    table.remove(shelf, #shelf)
    fire("MERCHANT_UPDATE")
    money = money - 30000
    fire("PLAYER_MONEY")
    check(#L.sales == sales0 and helmLeft() == 1, "a buyback takes the vendor sale back")
    -- something the ledger doesn't hold: not counted
    sell({ name = "Rock", link = "|cffffffff|Hitem:14999::::::::|h[Rock]|h|r", price = 30000, qty = 1 })
    check(#L.sales == sales0 and helmLeft() == 1, "not in the ledger: no vendor sale")
    -- the list full: selling pushes the oldest off, with no money going out: no buyback
    for i = #shelf, 1, -1 do shelf[i] = nil end
    for i = 1, 12 do shelf[i] = { name = "Junk " .. i, price = 5, qty = 1 } end
    fire("MERCHANT_UPDATE")
    clock = clock + G.VENDOR_SECS + 1
    fire("MERCHANT_UPDATE")
    sell({ name = "Helm", link = helmLink(), price = 30000, qty = 1 })
    check(#shelf == 12 and #L.sales == sales0 + 1 and helmLeft() == 0, "a full list shifting: the sale counted")
    -- the money long after the list: not that sale
    L.buys[#L.buys].left = 1
    table.remove(L.sales)
    table.insert(shelf, { name = "Helm", link = helmLink(), price = 30000, qty = 1 })
    table.remove(shelf, 1)
    fire("MERCHANT_UPDATE")
    clock = clock + G.VENDOR_SECS + 1
    money = money + 30000
    fire("PLAYER_MONEY")
    check(#L.sales == sales0 and helmLeft() == 1, "money long after: not the sale")
    -- closed: the list isn't read
    fire("MERCHANT_CLOSED")
    fire("MERCHANT_UPDATE")
    shelf[#shelf + 1] = { name = "Helm", link = helmLink(), price = 30000, qty = 1 }
    fire("MERCHANT_UPDATE")
    money = money + 30000
    fire("PLAYER_MONEY")
    check(#L.sales == sales0, "no merchant open: no vendor sale")
    money = m0
    fire("PLAYER_MONEY")
    _G.GetNumBuybackItems, _G.GetBuybackItemInfo, _G.GetBuybackItemLink = nil, nil, nil
    -- no Blizzard function is hooked: a hook taints the code after it (the gamepad UI's errors)
    local hooks = 0
    for f in io.popen("ls *.lua"):lines() do
        local src = assert(io.open(f)):read("*a")
        for _ in src:gmatch("hooksecurefunc%(") do hooks = hooks + 1 end
    end
    check(hooks == 2, "only the AH's own query hooks remain (" .. hooks .. ")")
    _G.ERR_AUCTION_SOLD_S = nil
    ns.realm.ledger = led
    G.rebuild()
end

-- 0.2.77: items no merchant buys (the bags' hasNoValue): no vendor deals, and Post next offers them.
do
    local ID = 14600
    items[ID] = { name = "Blinding Powder", vendor = 2500 }
    ns.db.vendor[ID], ns.db.noSell[ID] = nil, nil
    check(ns.vendorPrice(ID) == 2500, "the item data's sell price")
    local P = ns.Pricing
    check(P.buyLimit(nil, 2500, ns.db.settings, nil) == 2499 and P.buyLimit(nil, 2500, ns.db.settings, nil, true) == nil,
        "noVendor: no vendor limit")
    -- one cheap listing seen once is a flip, not proof
    local h = { [today] = { p = { 800 }, s = { 0.1 } } }
    ns.realm.items[ID] = h
    ns.Data.clearCache(); ns.Value.clear()
    check(ns.Value.of(ID, today).noVendor == nil, "one scan under its vendor price: still a vendor flip")
    h[today].p, h[today].s = { 800, 900, 850, 800 }, { 0.1, 0.1, 0.1, 0.1 }
    ns.Data.clearCache(); ns.Value.clear()
    check(ns.Value.of(ID, today).noVendor == "listed under", "4 scans under its vendor price: no vendor deal")
    ns.realm.items[ID] = nil
    ns.Data.clearCache(); ns.Value.clear()
    -- the bags say it can't be sold
    local led = ns.realm.ledger
    ns.realm.ledger = { buys = { { at = wall, id = ID, key = ID, name = "Blinding Powder", qty = 20, cost = 10000,
        reason = "vendor", left = 20 } }, sales = {}, expired = {}, posts = {}, seen = {} }
    local slots = { [0] = { [1] = { itemID = ID, stackCount = 20, hasNoValue = true,
        hyperlink = "|cffffffff|Hitem:14600::::::::|h[Blinding Powder]|h|r" },
        [2] = { itemID = 14601, stackCount = 1, hasNoValue = true },
        [3] = { itemID = 14602, stackCount = 1, hasNoValue = false } } }
    items[14601] = { name = "Quest Rock", vendor = 0 }
    items[14602] = { name = "Linen Shirt", vendor = 100 }
    local realC = _G.C_Container
    _G.C_Container = { GetContainerNumSlots = function(b) return slots[b] and 16 or 0 end,
        GetContainerItemInfo = function(b, sl) return slots[b] and slots[b][sl] end }
    local inPost = function()
        for _, c in ipairs(ns.Sell.candidates()) do if c.id == ID then return c end end
    end
    check(inPost() == nil, "a vendor deal buy: not offered to post")
    ns.Value.of(ID, today) -- valued (and cached) before it is learned
    local said, add = {}, DEFAULT_CHAT_FRAME.AddMessage
    DEFAULT_CHAT_FRAME.AddMessage = function(_, m) if m:find("can't be sold", 1, true) then said[#said + 1] = m end end
    fire("BAG_UPDATE_DELAYED")
    check(ns.db.noSell[ID] and ns.sellPrice(ID) == 2500 and ns.vendorPrice(ID) == 0 and not ns.db.noSell[14601]
        and not ns.db.noSell[14602]
        and #said == 1 and said[1]:find("[Blinding Powder]", 1, true), "learned from the bags, said once")
    check(ns.Value.of(ID, today).noVendor == true, "no vendor deal for it from now on")
    local c = inPost()
    check(c and c.qty == 20, "Post next offers the ones bought as vendor deals")
    check(ns.Value.of(ID, today).vendor == 2500, "the deposit still from its item data's sell price")
    local dr = ns.db.settings.depositRate
    ns.db.settings.depositRate = 0 -- the floor's vendor part alone (the game gives the real deposit)
    local pc = ns.Sell.price(c, { kind = "commodity", rows = { { u = 1000, c = 50 } } })
    ns.db.settings.depositRate = dr
    check(pc.price == 900 and pc.floor < 1000, "priced under the 25s no merchant pays (floor " .. tostring(pc.floor) .. ")")
    ns.db.noSell[ID] = nil
    ns.db.vendor[ID] = 2500
    fire("BAG_UPDATE_DELAYED")
    DEFAULT_CHAT_FRAME.AddMessage = add
    check(ns.db.noSell[ID] == nil and #said == 1, "each item looked at once a session")
    ns.bagChecked[ID] = nil
    -- the item data read again doesn't bring its sell price back
    ns.db.noSell[ID] = true
    ns.db.vendor[ID] = nil
    check(ns.vendorPrice(ID) == 0 and ns.sellPrice(ID) == 2500, "noSell outlasts the item data's sell price")
    _G.C_Container = realC
    ns.realm.ledger = led
    ns.db.noSell[ID], ns.db.vendor[ID] = nil, nil
end

-- 0.2.78: the game's tooltip leaves the sell price out for items no merchant buys: no vendor deal.
do
    local V, P = ns.Value, ns.Pricing
    local POW, OK = 14700, 14701
    items[POW] = { name = "Powder", vendor = 2500 }
    items[OK] = { name = "Trinket", vendor = 2500 }
    local tips = { [POW] = { { leftText = "Powder" }, { leftText = "Reagent" } },
        [OK] = { { leftText = "Trinket" }, { type = 11, leftText = "" } } }
    local asked = 0
    local realEnum = _G.Enum
    _G.Enum = setmetatable({ TooltipDataLineType = { SellPrice = 11 } }, { __index = realEnum or {} })
    _G.C_TooltipInfo = { GetItemByID = function(id) asked = asked + 1 return tips[id] and { lines = tips[id] } end }
    ns.db.tipSellLine = nil
    for k in pairs(ns.tipSells) do ns.tipSells[k] = nil end
    -- no sell price line seen on any item yet: a tooltip without one proves nothing
    check(ns.gameSells(POW) == nil and ns.gameSells(POW) == nil, "no sell price line seen anywhere yet: not known")
    check(ns.gameSells(OK) == true and ns.db.tipSellLine == true, "a sell price line: merchants buy it (and lines are shown)")
    check(ns.gameSells(POW) == false, "then a tooltip without one: no merchant buys it")
    local n = asked
    check(ns.gameSells(POW) == false and ns.gameSells(OK) == true and asked == n, "asked once an item per session")
    check(ns.gameSells(99999) == nil, "an item not loaded: not known")
    tips[14702] = { { leftText = "Blinding Powder" } } -- a name alone: a whole tooltip, no sell price
    items[14702] = { name = "Blinding Powder", vendor = 125 }
    tips[14703] = { { leftText = "Ghost" }, { leftText = "x" } } -- tooltip data, but the item isn't loaded
    tips[14704] = {} -- no lines
    items[14704] = { name = "Empty", vendor = 100 }
    check(ns.gameSells(14702) == false and ns.gameSells(14703) == nil and ns.gameSells(14704) == nil,
        "a tooltip of its name alone: no sell price; an item not loaded, or no lines: not known")
    -- the deal check: no vendor deal for it, the trinket still one
    local s = ns.db.settings
    local function judged(id)
        local v = setmetatable({ id = id, vendor = 2500 }, { __index = function() return nil end })
        return select(2, V.judge(v, s))
    end
    check(judged(POW) == nil and judged(OK) == "vendor", "the tooltip's word: a vendor deal only for the trinket")
    check(V.of(POW, today).id == POW, "a valuation names its item")
    -- with a market value too: the resale still counts
    local v = setmetatable({ id = POW, vendor = 9000, market = 10000, rate = 100 }, { __index = function() return nil end })
    check(select(2, V.judge(v, s)) == "market", "no vendor value: its resale still judged")
    -- the leftText form (a client without the line type)
    _G.Enum = realEnum
    ns.tipSells[OK] = nil
    tips[OK][2] = { leftText = (SELL_PRICE or "Sell Price") .. ":" }
    _G.SELL_PRICE = _G.SELL_PRICE or "Sell Price"
    check(ns.gameSells(OK) == true, "a \"Sell Price\" text line counts too")
    ns.tipSells[POW] = nil
    check(ns.gameSells(POW) == false, "and without one, still none")
    local out, add = {}, DEFAULT_CHAT_FRAME.AddMessage
    DEFAULT_CHAT_FRAME.AddMessage = function(_, m) out[#out + 1] = m end
    SlashCmdList.FOREVERSNIPER("price " .. POW)
    ns.tipSells[OK] = nil
    _G.C_TooltipInfo = nil
    SlashCmdList.FOREVERSNIPER("price " .. OK)
    tips[14705] = nil
    items[14705] = { name = "Unknown Tip", vendor = 300 }
    _G.C_TooltipInfo = { GetItemByID = function(id) return id == 14705 and { lines = {} } or nil end }
    SlashCmdList.FOREVERSNIPER("price 14705")
    _G.C_TooltipInfo = nil
    DEFAULT_CHAT_FRAME.AddMessage = add
    local text = table.concat(out, "\n")
    check(text:find("game tooltip: 0 lines ; a sell price line seen on some item: yes", 1, true)
        and text:find("game tooltip: no C_TooltipInfo", 1, true), "not known: /snipe price says what the tooltip holds")
    check(text:find("vendor " .. ns.coins(2500) .. " (no merchant buys it)", 1, true) and text:find("vendor " .. ns.coins(2500) .. " (game tooltip: not known)", 1, true),
        "/snipe price says whether a merchant buys it")
    for k in pairs(ns.tipSells) do ns.tipSells[k] = nil end
    ns.db.tipSellLine = nil
end

-- 0.2.82: deposits follow Forever's post durations (2 h, 8 h, 24 h: 1/12, 1/3, 1 of the 24 h one)
do
    local s = ns.db.settings
    local d0, r0, rl0 = s.postDuration, s.depositRate, s.relists
    s.depositRate, s.relists = 0.6, 1
    s.postDuration = 3
    check(P.lostDeposit(100, s) == 60, "24 h: 60% of the sell price (12c for 20 Vision Dust)")
    s.postDuration = 2
    check(P.lostDeposit(100, s) == 20, "8 h: a third (4c for 20 Vision Dust)")
    s.postDuration = 1
    check(P.lostDeposit(1200, s) == 60, "2 h: a twelfth (1c for 20 Vision Dust)")
    s.postDuration = 2
    local AH = _G.C_AuctionHouse
    _G.C_AuctionHouse = nil -- the game can't say: the estimate
    ns.db.vendor[11137] = 1
    check(ns.Sell.deposit(nil, 11137, 20, true) == 4, "the fallback deposit at 8 h: 4c for 20 Vision Dust")
    s.postDuration = 3
    check(ns.Sell.deposit(nil, 11137, 20, true) == 12, "at 24 h: 12c")
    _G.C_AuctionHouse = AH
    ns.db.vendor[11137] = nil
    s.postDuration, s.depositRate, s.relists = d0, r0, rl0
end

-- 0.2.80: the client's no-vendor-value items (NoVendor.lua): vendor value 0 with no item load.
do
    local inToc = {}
    for _, f in ipairs(tocFiles) do inToc[f] = true end
    local missing = {}
    for f in io.popen("ls *.lua"):lines() do
        if not inToc[f] then missing[#missing + 1] = f end
    end
    check(#missing == 0 and inToc["NoVendor.lua"], "every addon file is in the toc: " .. table.concat(missing, ", "))
    local n = 0
    for id, v in pairs(ns.NO_VENDOR) do
        n = n + 1
        check(type(id) == "number" and id > 0 and id == math.floor(id) and v == true, "a no-vendor entry is an item id")
    end
    check(ns.NO_VENDOR[5530] and n >= 1, "Blinding Powder is in the list")
    items[5530] = { name = "Blinding Powder", vendor = 125 }
    ns.db.vendor[5530], ns.db.noSell[5530] = nil, nil
    check(ns.noVendor(5530) and ns.vendorPrice(5530) == 0 and ns.sellPrice(5530) == 125 and not ns.db.noSell[5530],
        "listed: no vendor value, its sell price kept for the deposit, nothing to learn")
    local v = ns.Value.of(5530, today)
    check(v.noVendor and select(2, ns.Value.judge(v, ns.db.settings)) == nil, "listed: no vendor deal")
    local said, add = {}, DEFAULT_CHAT_FRAME.AddMessage
    DEFAULT_CHAT_FRAME.AddMessage = function(_, m) said[#said + 1] = m end
    SlashCmdList.FOREVERSNIPER("price 5530")
    DEFAULT_CHAT_FRAME.AddMessage = add
    check(table.concat(said, "\n"):find("vendor " .. ns.coins(125) .. " (no merchant buys it)", 1, true), "/snipe price: listed, no merchant buys it")
    -- and the ones already bought as vendor deals go to Post next
    local led = ns.realm.ledger
    ns.realm.ledger = { buys = { { at = wall, id = 5530, key = 5530, name = "Blinding Powder", qty = 20, cost = 2000,
        reason = "vendor", left = 20 } }, sales = {}, expired = {}, posts = {}, seen = {} }
    local realC = _G.C_Container
    _G.C_Container = { GetContainerNumSlots = function(b) return b == 0 and 16 or 0 end,
        GetContainerItemInfo = function(b, sl) if b == 0 and sl == 1 then return { itemID = 5530, stackCount = 20,
            hyperlink = "|cffffffff|Hitem:5530::::::::|h[Blinding Powder]|h|r" } end end }
    local found
    for _, c in ipairs(ns.Sell.candidates()) do if c.id == 5530 then found = c end end
    _G.C_Container = realC
    ns.realm.ledger = led
    check(found and found.qty == 20, "listed: Post next offers the vendor-deal buys")
    ns.db.vendor[5530] = nil
end

-- 0.2.52: a resale is one listing, the cheapest copy, against the next listing: a bulk is no deal.
do
    local Dl, U = ns.Deals, ns.UI
    local st = ns.db.settings
    local ID = 13401
    items[ID] = { name = "Stacked Leggings", vendor = 100, gearLevel = 30, classID = 4, quality = 2 }
    local h = {}
    for d = today - 5, today - 1 do h[d] = { p = { 1000000 }, s = { 0.1 }, sold = 20, secs = 7200 } end
    ns.realm.items[ID] = h
    local m0, c0 = money, st.maxCopies
    local function look(rows, gold)
        money = gold or 10000000
        ns.Data.clearCache(); ns.Value.clear(); Dl.clear()
        searchResults[ID] = { item = rows }
        Dl.check(ID, true)
        tick(10)
        return Dl.get(ID)
    end
    local three = { { 200000, 1, 6001 }, { 200000, 1, 6002 }, { 200000, 1, 6003 }, { 900000, 1, 6004 } }
    check(not look(three), "3 copies at 20g, the next at 90g: a bulk, no deal")
    -- your example: 4g98, 4g99, 5g, then 8g98, 8g99, 9g
    check(not look({ { 49800, 1, 6101 }, { 49900, 1, 6102 }, { 50000, 1, 6103 }, { 89800, 1, 6104 },
        { 89900, 1, 6105 }, { 90000, 1, 6106 } }), "4g98 4g99 5g under 8g98: no deal")
    local d = look({ { 200000, 1, 6201 }, { 500000, 1, 6202 }, { 900000, 1, 6203 } })
    check(d and #d.auctions == 1 and d.auctions[1].auctionID == 6201 and d.market == 500000,
        "2g... 20g, 50g, 90g: the 20g copy alone, resold under 50g")
    check(U.setText(d) == nil, "one copy: no copies note")
    check(not look({ { 200000, 3, 6005 }, { 900000, 1, 6006 } }), "3 copies in one bucket: no deal")
    check(not look({ { 200000, 1, 6301 }, { 500000, 1, 6302 } }, 100000), "the copy over your gold: no deal")
    -- after buying the 20g copy, the 50g one is judged against 90g on its own
    d = look({ { 500000, 1, 6202 }, { 900000, 1, 6203 } })
    check(d and #d.auctions == 1 and d.market == 900000, "next: 50g alone against 90g")
    -- a raised minimum over its profit: the deal leaves and the item is checked again
    local old = st.minProfit
    st.minProfit = d.profit + 100
    Dl.minChanged(false)
    check(not Dl.get(ID), "the minimum raised over its profit: the deal leaves")
    local queued = false
    for _, q in ipairs(Dl.queueOrder()) do queued = queued or q == ID end
    check(queued, "and is queued to be checked again")
    -- disenchant/vendor copies don't relist: several can be bought, each a deal on its own
    items[ID].vendor = 600000
    ns.realm.items[ID] = nil
    d = look({ { 200000, 1, 6401 }, { 200000, 1, 6402 }, { 210000, 1, 6403 } })
    check(d and #d.auctions == 3 and d.reason == "vendor" and U.setText(d):find("each a deal on its own"),
        "vendor copies: all 3, each on its own")
    local vm = st.vendorMinProfit
    st.vendorMinProfit = 390000 + 100 -- over the 21g copy's 39g, under the three's 119g
    Dl.minChanged(false)
    check(not Dl.get(ID), "a minimum over one copy's profit: the deal leaves (each copy must clear it)")
    st.vendorMinProfit = vm
    d = look({ { 200000, 1, 6401 }, { 200000, 1, 6402 }, { 210000, 1, 6403 } }, 450000)
    check(d and #d.auctions == 2, "gold for 2 of the 3 vendor copies: 2")
    st.minProfit, money = old, m0
    Dl.clear()
    ns.realm.items[ID] = nil
end

-- 0.2.53: Post next and Cancel next.
do
    local S, G, W = ns.Sell, ns.Ledger, ns.LedgerWindow
    local AHs = C_AuctionHouse
    local PG, PB, PO = 13501, 13502, 13503
    items[PG] = { name = "Posting Gloves", vendor = 1000, gearLevel = 30, classID = 4, quality = 2 }
    items[PB] = { name = "Pricey Bracers", vendor = 1000, gearLevel = 30, classID = 4, quality = 2 }
    items[PO] = { name = "Post Ore", vendor = 5, classID = 7, quality = 1, stack = 20 }
    local function link(id) return ("|cff1eff00|Hitem:%d::::::::30|h[%s]|h|r"):format(id, items[id].name) end
    local h = {}
    for d = today - 5, today - 1 do h[d] = { p = { 1000000 }, s = { 0.1 }, sold = 20, secs = 7200 } end
    ns.realm.items[PG], ns.realm.items[PB] = h, h
    local led = ns.realm.ledger
    ns.realm.ledger = { buys = {}, sales = {}, expired = {}, seen = {}, posts = {} }
    G.bought(PG, PG, "Posting Gloves", 1, 200000, "market", wall - 3600)
    G.bought(PB, PB, "Pricey Bracers", 1, 500000, "market", wall - 1800)
    G.bought(PO, PO, "Post Ore", 20, 40000, "market", wall - 900)
    -- bags: slot 1 gloves, slot 2 bracers, slot 3 twenty ore
    local bag = { { id = PG, n = 1 }, { id = PB, n = 1 }, { id = PO, n = 20 } }
    _G.C_Container = { GetContainerNumSlots = function(b) return b == 0 and 16 or 0 end,
        GetContainerItemInfo = function(b, sl)
            local x = b == 0 and bag[sl]
            if x then return { itemID = x.id, hyperlink = link(x.id), stackCount = x.n } end
        end }
    local ownedList = {}
    AHs.PostItem, AHs.PostCommodity = protected("PostItem"), protected("PostCommodity")
    AHs.ConfirmPostItem, AHs.CancelAuction = protected("ConfirmPostItem"), protected("CancelAuction")
    AHs.ConfirmPostCommodity = protected("ConfirmPostCommodity")
    AHs.QueryOwnedAuctions = protected("QueryOwnedAuctions")
    AHs.CalculateItemDeposit = function() return 1500 end
    AHs.CalculateCommodityDeposit = function(_, _, q) return 5 * q end
    AHs.GetItemKeyFromItem = function(loc)
        local x = bag[loc.slotIndex]
        return { itemID = x.id, itemLevel = items[x.id].gearLevel or 0, itemSuffix = 0, battlePetSpeciesID = 0 }
    end
    AHs.GetNumOwnedAuctions = function() return #ownedList end
    AHs.GetOwnedAuctionInfo = function(i) return ownedList[i] end
    local function count(name)
        local n = 0
        for _, c in ipairs(calls) do if c.name == name then n = n + 1 end end
        return n
    end
    local function outsidePress()
        for _, c in ipairs(calls) do
            if (c.name == "PostItem" or c.name == "PostCommodity" or c.name == "CancelAuction" or c.name:find("ConfirmPost"))
                and not c.inPress then return true end
        end
    end
    local function key(f) inPress = true; f(); inPress = false end
    searchResults[PG] = { item = { { 500000, 1, 7001, link(PG) }, { 600000, 1, 7002, link(PG) } } }
    searchResults[PB] = { item = { { 300000, 1, 7101, link(PB) } } } -- under the bracers' 50g cost
    searchResults[PO] = { commodity = { { 9000, 50 } } }
    clock = clock + 60
    ns.AH.open = true
    S.onShow()
    tick(20)
    -- gloves: 1 silver under the cheapest other seller (50g): 49g 99s
    check(S.next and S.next.id == PG and S.next.price == 499900 and S.next.lowest == 500000,
        "post price: 1 silver under the cheapest (50g -> 49g 99s)")
    check(S.next.floor == math.ceil((200000 + 1500) / 0.95 / 100) * 100, "its floor: cost and deposit after the cut, in silver")
    -- 0.2.110: a dump under it: skipped, and the sell bar says so
    do
        local h = {}
        for d = today - 5, today - 1 do h[d] = { p = { 500000 }, s = { 0.1 }, sold = 20, secs = 7200 } end
        ns.realm.items[PG] = h
        ns.Data.clearCache()
        local rows = { { u = 100000, c = 1, link = link(PG) } }
        for i = 1, 10 do rows[#rows + 1] = { u = 500000, c = 1, link = link(PG) } end
        S.price(S.next, { kind = "item", rows = rows })
        S.refresh()
        check(S.next.price == 499900 and S.postText():find("skipped 1 at 10g 00s: dump", 1, true),
            "Post next: a dump skipped, the sell bar says so: " .. S.postText())
        ns.realm.items[PG] = nil
        ns.Data.clearCache()
        S.price(S.next, { kind = "item", rows = searchResults[PG].item and {
            { u = 500000, c = 1, link = link(PG) }, { u = 600000, c = 1, link = link(PG) } } })
        S.refresh()
    end
    -- 0.2.91: materials from disenchanting: their gear's cost is spent, so the floor is the deposit
    -- (and the vendor price) only
    local dn = { bag = 0, slot = 9, name = "DE Dust", id = PO, key = PO, qty = 5, loc = { bagID = 0, slotIndex = 9 },
        costPer = 48000, de = true }
    local dc = S.price(dn, { kind = "commodity", rows = { { u = 20000 } } })
    check(dc.price == 19900 and dc.floor == S.floor(0, ns.vendorPrice(PO) or 0, 5) and not dc.why,
        "a disenchanted material: posted 1 silver under the cheapest, its gear's cost not in the floor")
    dn.de, dn.slot = nil, 10
    dc = S.price(dn, { kind = "commodity", rows = { { u = 20000 } } })
    check(dc.price == nil and dc.why and dc.why:find("under your floor", 1, true), "a bought one at that cost: held")
    local L0 = ns.realm.ledger
    ns.realm.ledger = { buys = {}, sales = {}, expired = {}, posts = {},
        mats = { { at = wall, id = PO, key = PO, name = ns.Ledger.linkName(link(PO)), qty = 20, left = 20, cost = 1000, from = "Gear" } } }
    local cand = S.candidates()
    check(#cand == 1 and cand[1].de == true and cand[1].costPer == 50, "a material from disenchanting is marked as such")
    ns.realm.ledger.mats[1].from = nil
    check(S.candidates()[1].de == nil, "one without a source isn't")
    local rec = ns.Ledger.posted({ id = PO, name = "x", qty = 1, unit = 1, de = true })
    check(rec and rec.de == true, "the post remembers it")
    ns.realm.ledger = L0
    local o = { post = { id = PO, key = PO, qty = 5, unit = 30000, deposit = 25, cost = 240000, de = true },
        info = { timeLeftSeconds = 86400 } }
    S.judgeOwned(o, { rows = { { u = 20000 } } })
    check(o.price == 19900 and o.gain == math.floor(19900 * 5 * 0.95) - 50, "Cancel next: its cost isn't counted against a repost")
    o.post.de = nil
    S.judgeOwned(o, { rows = { { u = 20000 } } })
    check(o.gain == math.floor(19900 * 5 * 0.95) - 240000 - 50, "a bought one's is")
    W.show(true)
    check(S.postText():find("Posting Gloves at 49g 99s (lowest 50g 00s)", 1, true), "the sell bar shows the post")
    check(count("PostItem") == 0 and count("QueryOwnedAuctions") == 1, "nothing posted without a press; your auctions asked for")
    local p0 = count("PostItem")
    key(ns.PostNext)
    local post = callsNamed("PostItem")
    check(#post == p0 + 1 and post[#post].args[1].slotIndex == 1 and post[#post].args[2] == 1 and post[#post].args[3] == 1
        and post[#post].args[4] == nil and post[#post].args[5] == 499900, "a press posts it: 2 h (the default), buyout 49g 99s")
    key(ns.PostNext)
    check(count("PostItem") == p0 + 1 and ns.UI.statusText():find("waiting for the game's answer"), "one post at a time")
    key(ns.BuyNext)
    check(ns.UI.statusText():find("waiting for the game's answer to the last post"), "Buy waits for the post too")
    fire("AUCTION_HOUSE_AUCTION_CREATED", 8001)
    local pr = G.livePost(8001)
    check(pr and pr.unit == 499900 and pr.deposit == 1500 and pr.cost == 200000 and S.stats.posted == 1
        and ns.UI.statusText():find("posted Posting Gloves at 49g 99s"), "posted: in the ledger with its deposit")
    check(pr.commodity == false, "the post notes it sells whole (not a commodity)")
    -- the gloves leave the bags; next: the bracers are under their floor (held), the ore comes up
    bag[1] = nil
    fire("BAG_UPDATE_DELAYED")
    tick(40)
    check(S.next and S.next.id == PO and S.held == 1, "bracers held under their floor; the ore next")
    local hl = S.heldLines()
    check(#hl == 1 and hl[1]:find("under your floor", 1, true) and hl[1]:find(": the cheapest is ", 1, true)
        and hl[1]:find("checked again in 5m", 1, true), "Post next's tooltip: the held item, why, when it's checked again: " .. tostring(hl[1]))
    if ns.LedgerWindow.postButton then
        local lines, realTip = {}, _G.GameTooltip
        _G.GameTooltip = setmetatable({ AddLine = function(_, t) lines[#lines + 1] = t end },
            { __index = function() return function() end end })
        ns.LedgerWindow.postButton.scripts.OnEnter(ns.LedgerWindow.postButton)
        ns.LedgerWindow.postButton.scripts.OnLeave(ns.LedgerWindow.postButton)
        _G.GameTooltip = realTip
        check(#lines == 2 and lines[2] == ns.coinify(hl[1]), "the button's tooltip shows it, with coins")
    end
    check(S.next.commodity and S.next.price == 8900 and S.next.qty == 20, "the ore: a commodity, 89s each")
    -- a stale price: the press checks it again first (the ore taken as disenchanted: its post says so)
    local realCand = S.candidates
    S.candidates = function() local o = realCand(); for _, x in ipairs(o) do x.de = true end return o end
    clock = clock + S.FRESH + 1
    local c0 = count("PostCommodity")
    key(ns.PostNext)
    check(count("PostCommodity") == c0 and ns.UI.statusText():find("checking the price of Post Ore"), "stale: checked first")
    tick(10)
    key(ns.PostNext)
    local pc = callsNamed("PostCommodity")
    check(#pc == c0 + 1 and pc[#pc].args[3] == 20 and pc[#pc].args[4] == 8900, "then posted: 20 at 89s each")
    -- the game asks to confirm the price: the next press confirms it
    fire("AUCTION_HOUSE_POST_WARNING")
    check(ns.UI.statusText():find("confirm the price of Post Ore"), "the post warning asks for a press")
    key(ns.PostNext)
    local cf = callsNamed("ConfirmPostCommodity")
    check(#cf == 1 and cf[1].inPress and cf[1].args[3] == 20 and cf[1].args[4] == 8900, "the next press confirms the same post")
    fire("AUCTION_HOUSE_AUCTION_CREATED", 8002)
    check(G.livePost(8002) and G.livePost(8002).qty == 20, "the confirmed post is recorded")
    check(G.livePost(8002).de == true, "a disenchanted material's post is marked, for Cancel next")
    S.candidates = realCand
    bag[3] = nil
    fire("BAG_UPDATE_DELAYED")
    tick(5)
    key(ns.PostNext)
    check(ns.UI.statusText():find("nothing to post: 1 held under their floor"), "only the held one left: nothing to post")
    -- bags changed between the check and the press
    bag[3] = { id = PO, n = 20 }
    G.bought(PO, PO, "Post Ore", 20, 40000, "market", wall)
    tick(20)
    check(S.next and S.next.id == PO and S.next.slot == 3, "more ore bought: it comes up")
    bag[3] = { id = PG, n = 1 } -- the ore moved out; another pair of gloves in its place
    local i0 = count("PostItem")
    key(ns.PostNext)
    check(count("PostItem") == i0 and ns.UI.statusText():find("nothing to post"),
        "the press reads the bags again: the gloves' one buy is already posted, nothing to post")
    bag[3] = nil
    fire("BAG_UPDATE_DELAYED")
    -- 0.2.57: reagents in the reagent bag (bag 5, after bags 0-4) are offered too
    do
        local realC = _G.C_Container
        _G.C_Container = { GetContainerNumSlots = function(b) return (b == 0 or b == 5) and 16 or 0 end,
            GetContainerItemInfo = function(b, sl)
                local x = (b == 0 and bag[sl]) or (b == 5 and sl == 2 and { id = PO, n = 20 }) or nil
                if x then return { itemID = x.id, hyperlink = link(x.id), stackCount = x.n } end
            end }
        local function inReagentBag()
            for _, c in ipairs(S.candidates()) do
                if c.bag == 5 then return c end
            end
        end
        check(inReagentBag() == nil, "no reagent bag in this client: bags 0-4 only")
        _G.NUM_REAGENTBAG_SLOTS = 1
        local c = inReagentBag()
        check(c and c.id == PO and c.slot == 2 and c.qty == 20, "ore in the reagent bag is offered to post")
        _G.NUM_REAGENTBAG_SLOTS = nil
        _G.C_Container = realC
    end
    -- Cancel next: the gloves are undercut to 40g; a repost at 39g 99s still makes money
    ownedList = { { auctionID = 8001, itemKey = { itemID = PG, itemLevel = 30, itemSuffix = 0 }, status = 0,
        timeLeftSeconds = 80000, quantity = 1, buyoutAmount = 499900 } }
    fire("OWNED_AUCTIONS_UPDATED")
    searchResults[PG] = { item = { { 400000, 1, 7003, link(PG) }, { 499900, 1, 8001, link(PG), own = true } } }
    clock = clock + S.OWN_RECHECK + 1
    tick(20)
    local cx = S.cancel
    local gain = math.floor(399900 * 0.95) - 200000 - 2 * 1500
    check(cx and cx.auctionID == 8001 and cx.price == 399900 and cx.gain == gain, "undercut: a cancel offered, its gain after both deposits")
    check(S.cancelText():find("undercut to 40g 00s, repost 39g 99s", 1, true), "the sell bar shows the cancel")
    check(count("CancelAuction") == 0, "nothing cancelled without a press")
    clock = clock + S.FRESH + 1 -- a stale undercut check: the press checks again first
    key(ns.CancelNext)
    check(count("CancelAuction") == 0 and ns.UI.statusText():find("checking Posting Gloves again"), "stale cancel: checked first")
    tick(20)
    key(ns.CancelNext)
    check(#callsNamed("CancelAuction") == 1 and callsNamed("CancelAuction")[1].args[1] == 8001, "a press cancels it")
    fire("AUCTION_CANCELED", 8001)
    check(G.livePost(8001) == nil and S.stats.cancelled == 1 and ns.UI.statusText():find("comes back by mail"),
        "cancelled: the post ends; it comes back by mail")
    local list, t = G.items(wall)
    local gl
    for _, it in ipairs(list) do if it.name == "Posting Gloves" then gl = it end end
    check(gl and gl.lost == 1500 and gl.profit == -1500 and t.lost == 1500, "its deposit is lost in the ledger")
    -- a small undercut is not worth a cancel
    ownedList = { { auctionID = 8003, itemKey = { itemID = PG, itemLevel = 30, itemSuffix = 0 }, status = 0,
        timeLeftSeconds = 80000, quantity = 1 } }
    G.posted({ id = PG, key = PG, name = "Posting Gloves", qty = 1, unit = 215000, deposit = 1500, cost = 200000, auctionID = 8003 })
    fire("OWNED_AUCTIONS_UPDATED")
    searchResults[PG] = { item = { { 214000, 1, 7004, link(PG) } } }
    clock = clock + S.OWN_RECHECK + 1
    tick(20)
    check(S.cancel == nil and S.owned()[8003] and S.owned()[8003].lowest == 214000, "undercut by 10s: the repost doesn't pay, no cancel")
    -- under 30 minutes left: no cancel, even when a repost would pay
    G.posted({ id = PG, key = PG, name = "Posting Gloves", qty = 1, unit = 600000, deposit = 1500, cost = 200000, auctionID = 8004 })
    ownedList = { { auctionID = 8004, itemKey = { itemID = PG, itemLevel = 30, itemSuffix = 0 }, status = 0,
        timeLeftSeconds = 600, quantity = 1 } }
    searchResults[PG] = { item = { { 500000, 1, 7005, link(PG) } } }
    fire("OWNED_AUCTIONS_UPDATED")
    clock = clock + S.OWN_RECHECK + 1
    tick(20)
    check(S.cancel == nil and S.owned()[8004] and S.owned()[8004].lowest == 500000, "less than 30 minutes left: left to expire")
    ownedList[1].timeLeftSeconds = 7200
    fire("OWNED_AUCTIONS_UPDATED")
    clock = clock + S.OWN_RECHECK + 1
    tick(20)
    check(S.cancel and S.cancel.auctionID == 8004, "two hours left: the same undercut is a cancel")
    ownedList = {}
    fire("OWNED_AUCTIONS_UPDATED")
    check(S.cancel == nil, "no longer among your auctions: no cancel")
    -- nothing else listed: the market value; and a post waits for a purchase
    local PM = 13504
    items[PM] = { name = "Lonely Helm", vendor = 1000, gearLevel = 30, classID = 4, quality = 2 }
    ns.realm.items[PM] = h
    G.bought(PM, PM, "Lonely Helm", 1, 100000, "market", wall - 7200)
    bag[4] = { id = PM, n = 1 }
    searchResults[PM] = { item = {} }
    fire("BAG_UPDATE_DELAYED")
    tick(20)
    local mv = ns.Value.of(PM, today).market
    check(S.next and S.next.id == PM and S.next.price == math.floor(mv / 100) * 100 and S.next.lowest == nil
        and S.postText():find("(none listed: market)", 1, true), "nothing else listed: posted at the market value")
    local realBusy = ns.Buy.busy
    ns.Buy.busy = function() return true end
    local q0 = count("PostItem")
    key(ns.PostNext)
    ns.Buy.busy = realBusy
    check(count("PostItem") == q0 and ns.UI.statusText():find("waiting for the last purchase"), "a post waits for a purchase")
    bag[4] = nil
    ns.realm.items[PM] = nil
    -- an expiry mail ends the live post (deposit lost); a sale returns it
    _G.AUCTION_SOLD_MAIL_SUBJECT, _G.AUCTION_EXPIRED_MAIL_SUBJECT = "Auction successful: %s", "Auction expired: %s"
    local box = { { subject = "Auction expired: Posting Gloves", daysLeft = 29.9, items = { { name = "Posting Gloves", count = 1 } } } }
    _G.GetInboxNumItems = function() return #box, #box end
    _G.GetInboxHeaderInfo = function(i) return nil, nil, "Auction House", box[i].subject, 0, 0, box[i].daysLeft, #(box[i].items or {}) end
    _G.GetInboxInvoiceInfo = function() end
    _G.GetInboxItem = function(i, j) local it = box[i].items[j] if it then return it.name, 1, nil, it.count end end
    _G.GetInboxItemLink = function() return link(PG) end
    G.readInbox()
    local ended
    for _, p in ipairs(ns.realm.ledger.posts) do if p.auctionID == 8003 then ended = p end end
    check(ended and ended.state == "expired", "an expiry mail ends the post: its deposit is lost")
    _G.GetInboxNumItems, _G.GetInboxHeaderInfo, _G.GetInboxInvoiceInfo, _G.GetInboxItem, _G.GetInboxItemLink = nil, nil, nil, nil, nil
    -- 0.2.62: a cancel the game never confirmed is settled from your auctions list; the item
    -- back from the mailbox is offered again; the "cancelled" mail is not counted twice
    do
        for _, p in ipairs(ns.realm.ledger.posts) do G.endPost(p, "expired"); p.mailed = p.state == "cancelled" or nil end -- earlier cancels: their mails read
        local gk = { itemID = PG, itemLevel = 30, itemSuffix = 0 }
        local p10 = G.posted({ id = PG, key = PG, name = "Posting Gloves", qty = 1, unit = 600000, deposit = 1500,
            cost = 200000, auctionID = 8010 })
        ownedList = { { auctionID = 8010, itemKey = gk, status = 0, timeLeftSeconds = 80000, quantity = 1 } }
        fire("OWNED_AUCTIONS_UPDATED")
        bag[4] = { id = PG, n = 1 }
        local function offered()
            for _, c in ipairs(S.candidates()) do if c.id == PG then return c end end
        end
        check(offered() == nil, "on the AH: the gloves are not offered to post again")
        searchResults[PG] = { item = { { 450000, 1, 7010, link(PG) } } }
        clock = clock + S.OWN_RECHECK + 1
        tick(20)
        check(S.cancel and S.cancel.auctionID == 8010, "undercut: a cancel offered")
        local c0, k0 = S.stats.cancelled, #callsNamed("CancelAuction")
        key(ns.CancelNext)
        check(#callsNamed("CancelAuction") == k0 + 1 and S.busy(), "the press cancels; waiting for the game")
        -- no AUCTION_CANCELED: the next list of your auctions lacks it
        ownedList = { { auctionID = 8010, itemKey = gk, status = 0, timeLeftSeconds = 80000, quantity = 1 } }
        fire("OWNED_AUCTIONS_UPDATED")
        check(p10.state == "live" and S.busy(), "still in your auctions list: not cancelled yet")
        ownedList = {}
        fire("OWNED_AUCTIONS_UPDATED")
        check(p10.state == "cancelled" and S.stats.cancelled == c0 + 1 and not S.busy(),
            "gone from your auctions: the cancel went through; nothing waits on it")
        local c = offered()
        check(c and c.qty == 1 and c.bag == 0 and c.slot == 4, "back from the mailbox: Post next offers it again")
        fire("OWNED_AUCTIONS_UPDATED")
        check(S.stats.cancelled == c0 + 1, "settled once")
        -- a post still live in the ledger but off the AH (cancelled in the game's window) is offered too
        local p11 = G.posted({ id = PG, key = PG, name = "Posting Gloves", qty = 1, unit = 600000, deposit = 1500,
            cost = 200000, auctionID = 8011, at = wall - 300 })
        check(offered() ~= nil, "a live post not in your auctions list does not hide the gloves")
        S.onAH = nil
        check(offered() == nil, "your auctions not known yet: the live post counts")
        fire("OWNED_AUCTIONS_UPDATED")
        -- the mails: the one for 8010 matches its counted cancel; the one for 8011 ends it; a repost
        -- made after the mail is left live
        _G.AUCTION_REMOVED_MAIL_SUBJECT = "Auction cancelled: %s"
        local p12 = G.posted({ id = PG, key = PG, name = "Posting Gloves", qty = 1, unit = 550000, deposit = 1500,
            cost = 200000, auctionID = 8012, at = wall + 3600 })
        local box2 = { { subject = "Auction cancelled: Posting Gloves", daysLeft = 30 - 60 / 86400, items = { { name = "Posting Gloves", count = 1 } } } }
        _G.GetInboxNumItems = function() return #box2, #box2 end
        _G.GetInboxHeaderInfo = function(i) return nil, nil, "Auction House", box2[i].subject, 0, 0, box2[i].daysLeft, #(box2[i].items or {}) end
        _G.GetInboxInvoiceInfo = function() end
        _G.GetInboxItem = function(i, j) local it = box2[i].items[j] if it then return it.name, 1, nil, it.count end end
        _G.GetInboxItemLink = function() return link(PG) end
        G.readInbox()
        check(p10.mailed and p11.state == "live" and p12.state == "live", "the mail of a counted cancel ends no other post")
        G.readInbox()
        check(p11.state == "live", "the same mail read again: nothing more")
        local old = G.posted({ id = PG, key = PG, name = "Posting Gloves", qty = 1, unit = 600000, deposit = 1500,
            cost = 200000, auctionID = 8009, at = wall - 3 * 86400 })
        G.endPost(old, "cancelled", wall - 2 * 86400) -- its mail not read: too long ago to be this one
        box2[2] = { subject = "Auction cancelled: Posting Gloves", daysLeft = 30 - 30 / 86400, items = { { name = "Posting Gloves", count = 1 } } }
        G.readInbox()
        check(p11.state == "cancelled" and p11.mailed and p12.state == "live",
            "a cancel the addon never saw: its mail ends the oldest live post sent before it, not the later repost")
        check(not old.mailed, "a cancel counted days before is not this mail's")
        box2[3] = { subject = "Auction cancelled: Posting Gloves", daysLeft = 30 - 20 / 86400, items = { { name = "Posting Gloves", count = 1 } } }
        G.readInbox()
        check(p12.state == "live", "no live post sent before the mail: nothing ends")
        -- cancel 8012; its mail is read before the next list: counted once
        ownedList = { { auctionID = 8012, itemKey = gk, status = 0, timeLeftSeconds = 80000, quantity = 1 } }
        fire("OWNED_AUCTIONS_UPDATED")
        searchResults[PG] = { item = { { 400000, 1, 7012, link(PG) } } }
        clock = clock + S.OWN_RECHECK + 1
        tick(20)
        local c1 = S.stats.cancelled
        key(ns.CancelNext)
        check(S.busy() and #callsNamed("CancelAuction") == k0 + 2, "8012: cancel sent")
        G.endPost(p12, "cancelled") -- as its mail would
        ownedList = {}
        fire("OWNED_AUCTIONS_UPDATED")
        check(S.stats.cancelled == c1 and not S.busy(), "a cancel already ended by its mail is not counted again")
        _G.GetInboxNumItems, _G.GetInboxHeaderInfo, _G.GetInboxInvoiceInfo, _G.GetInboxItem, _G.GetInboxItemLink = nil, nil, nil, nil, nil
        _G.AUCTION_REMOVED_MAIL_SUBJECT = nil
        bag[4] = nil
        -- the pointer on the game's AH window: our searches wait, so the player's own post isn't throttled
        local p13 = G.posted({ id = PG, key = PG, name = "Posting Gloves", qty = 1, unit = 600000, deposit = 1500,
            cost = 200000, auctionID = 8013 })
        ownedList = { { auctionID = 8013, itemKey = gk, status = 0, timeLeftSeconds = 80000, quantity = 1 } }
        fire("OWNED_AUCTIONS_UPDATED")
        local over = true
        _G.AuctionHouseFrame = { IsShown = function() return true end, IsMouseOver = function() return over end }
        check(ns.AH.playerUsingAH(), "pointer on the AH window: the player is using it")
        local q0 = #callsNamed("SendSearchQuery")
        clock = clock + S.OWN_RECHECK + 1
        tick(20)
        check(#callsNamed("SendSearchQuery") == q0, "no searches of ours while the pointer is on the AH window")
        over = false
        check(not ns.AH.playerUsingAH(), "pointer off the window: not in use")
        tick(20)
        check(#callsNamed("SendSearchQuery") > q0, "pointer off the window: our searches go on")
        _G.AuctionHouseFrame = { IsShown = function() return false end, IsMouseOver = function() return true end }
        check(not ns.AH.playerUsingAH(), "a hidden window is not in use")
        _G.AuctionHouseFrame = { IsShown = function() return true end }
        check(not ns.AH.playerUsingAH(), "a window with no pointer test is not held for")
        _G.AuctionHouseFrame = nil
        G.endPost(p13, "expired")
        ownedList = {}
        fire("OWNED_AUCTIONS_UPDATED")
    end
    check(not outsidePress(), "every post and cancel came from a press")
    -- saved posts are checked on load
    ns.realm.ledger.posts[#ns.realm.ledger.posts + 1] = { at = wall, name = "Bad", qty = 1, unit = "x", deposit = 1, state = "live" }
    local np = #ns.realm.ledger.posts
    G.clean(ns.realm.ledger, wall)
    check(#ns.realm.ledger.posts == np - 1, "a bad saved post is dropped")
    -- cost of picking the next post: 80 bag slots, 50 unsold buys
    for i = 1, 50 do G.bought(20000 + i, 20000 + i, "Bulk " .. i, 1, 1000, "market", wall - i) end
    local t0 = os.clock()
    for _ = 1, 100 do S.pick() end
    print(("post next: %.2f ms per pick over 80 bag slots, 50 unsold buys (Lua 5.1)"):format((os.clock() - t0) * 10))
    W.show(false)
    S.onClose()
    ns.realm.ledger = led
    G.rebuild()
    _G.C_Container = nil
    AHs.PostItem, AHs.PostCommodity, AHs.ConfirmPostItem, AHs.CancelAuction, AHs.QueryOwnedAuctions = nil, nil, nil, nil, nil
    AHs.ConfirmPostCommodity = nil
    AHs.GetItemKeyFromItem, AHs.GetNumOwnedAuctions, AHs.GetOwnedAuctionInfo = nil, nil, nil
    AHs.CalculateItemDeposit, AHs.CalculateCommodityDeposit = nil, nil
    ns.realm.items[PG], ns.realm.items[PB] = nil, nil
end

-- 0.2.54: a gear deal is named with its suffix ("Ward Bracers of the Bear") everywhere, so its
-- "You won" message and mail match the purchase.
do
    local Dl, Bu = ns.Deals, ns.Buy
    local WB = 13601
    items[WB] = { name = "Ward Bracers", vendor = 100, gearLevel = 30, classID = 4, quality = 2 }
    local h = {}
    for d = today - 5, today - 1 do h[d] = { p = { 1000000 }, s = { 0.1 }, sold = 20, secs = 7200 } end
    ns.realm.items[WB .. ":of the Bear"] = h
    local bear = "|cff1eff00|Hitem:13601::::::::30|h[Ward Bracers of the Bear]|h|r"
    ns.Data.clearCache(); ns.Value.clear(); Dl.clear()
    searchResults[WB] = { item = { { 200000, 1, 9601, bear } } }
    clock = clock + 30
    Dl.check(WB, true)
    tick(10)
    local d = Dl.get(WB)
    check(d and d.name == "Ward Bracers of the Bear" and d.baseName == "Ward Bracers", "a gear deal is named with its suffix")
    local said
    local realPrint = ns.print
    ns.print = function(t) said = t end
    ns.UI.alert(d)
    ns.print = realPrint
    check(said and said:find("Deal: Ward Bracers of the Bear", 1, true), "the alert names the suffix")
    _G.ERR_AUCTION_WON_S = "You won an auction for %s"
    local b0 = Bu.stats.bought
    press()
    check(ns.UI.statusText():find("buying Ward Bracers of the Bear", 1, true), "the purchase names the suffix")
    fire("CHAT_MSG_SYSTEM", "You won an auction for Ward Bracers of the Bear")
    check(Bu.stats.bought == b0 + 1, "its \"You won\" message counts as the purchase")
    fire("AUCTION_HOUSE_PURCHASE_COMPLETED", 9601)
    check(Bu.stats.bought == b0 + 1, "counted once")
    -- two vendor copies of different versions: after the first is bought, the deal is named for the next
    local VB = 13602
    items[VB] = { name = "Ward Boots", vendor = 300000, gearLevel = 30, classID = 4, quality = 2 }
    searchResults[VB] = { item = { { 200000, 1, 9701, "|cff1eff00|Hitem:13602::::::::30|h[Ward Boots of the Bear]|h|r" },
        { 210000, 1, 9702, "|cff1eff00|Hitem:13602::::::::30|h[Ward Boots of the Owl]|h|r" } } }
    Dl.clear()
    Dl.check(VB, true)
    tick(10)
    d = Dl.get(VB)
    check(d and #d.auctions == 2 and d.name == "Ward Boots of the Bear", "vendor copies: named for the first")
    Dl.boughtAuction(VB, 9701)
    check(Dl.get(VB) and Dl.get(VB).name == "Ward Boots of the Owl", "one bought: named for the next copy")
    Dl.clear()
    ns.realm.items[WB .. ":of the Bear"] = nil
    -- 0.2.64: a vendor pays a listing's own price (its link: on Forever its bonus IDs can set another
    -- item level, so another price than the base item's 3g)
    local LA = 13603
    items[LA] = { name = "Scout Leg Armor", vendor = 300000, gearLevel = 30, classID = 4, quality = 2 }
    local laLink = "|cff1eff00|Hitem:13603::::::::22:::1:12736|h[Scout Leg Armor of the Eagle]|h|r"
    searchResults[LA] = { item = { { 200000, 1, 9711, laLink } } }
    linkVendor[laLink] = 5500 -- this one sells for 55s
    Dl.clear()
    Dl.check(LA, true)
    tick(10)
    check(Dl.get(LA) == nil, "base item 3g, this listing 55s to a vendor: 2g is no vendor deal")
    check(Dl.rowVendor({ link = laLink }, 300000) == 5500 and Dl.rowVendor({}, 300000) == 300000,
        "a row's vendor price: its link's, the base item's without a link")
    linkVendor[laLink .. "|unloaded"] = true
    check(Dl.rowVendor({ link = laLink }, 300000) == 0, "a link not loaded yet: no vendor value")
    Dl.clear()
    Dl.check(LA, true)
    tick(10)
    check(Dl.get(LA) == nil, "not loaded: no vendor deal on the base price")
    linkVendor[laLink .. "|unloaded"], linkVendor[laLink] = nil, 400000
    Dl.clear()
    Dl.check(LA, true)
    tick(10)
    d = Dl.get(LA)
    check(d and d.reason == "vendor" and d.worth == 400000, "this listing sells for 4g: a vendor deal at its own price")
    linkVendor[laLink] = nil
    Dl.clear()
end

-- 0.2.55: Bindings.xml declares its header once (more is a LUA_WARNING at login); each binding's
-- function exists and each binding has its name.
do
    local x = assert(io.open("Bindings.xml")):read("*a")
    local _, headers = x:gsub('header="', "")
    check(headers == 1, "Bindings.xml: the header is declared once")
    for fn in x:gmatch("ForeverSniper%.(%w+)%(%)") do
        check(type(ForeverSniper[fn]) == "function", "binding calls ForeverSniper." .. fn)
    end
    for name in x:gmatch('<Binding name="([^"]+)"') do
        check(_G["BINDING_NAME_" .. name] ~= nil, "binding " .. name .. " has its name")
    end
end

-- 0.2.56: false resale deals. (1) A resale is valued at what units were seen to sell for, when
-- that is well under the listings; (2) a cheapest listing seen unsold for sittingHours is no
-- resale deal; (3) the evidence is in the tooltip and /snipe price.
do
    local Dl, V, U = ns.Deals, ns.Value, ns.UI
    -- 14 days of sold prices, recent days weigh more
    local function hist(price, goneAt, goneN, days)
        local h = {}
        for d = today - 5, today - 1 do
            h[d] = { p = { price }, s = { 0.1 }, sold = 20, secs = 7200 }
            if goneAt and d >= today - (days or 5) then h[d].gp, h[d].gn = { goneAt }, { goneN } end
        end
        return h
    end
    local mv = P.marketValue(hist(500000, 200000, 2), today)
    check(mv.soldPrice == 200000 and mv.soldN == 10, "market value carries the sold price and units")
    local mixed = hist(500000, 200000, 2)
    mixed[today - 1].gp, mixed[today - 1].gn = { 300000 }, { 10 } -- 10 x 0.84 outweighs 2 x (0.71 + 0.59 + 0.5 + 0.42)
    mv = P.marketValue(mixed, today)
    check(mv.soldPrice == 300000 and mv.soldN == 18, "sold price: weighted by units and recency")
    check(P.marketValue(hist(500000), today).soldPrice == nil, "no units seen sold: no sold price")
    -- validation of saved sold prices
    local bad = hist(500000, 200000, 2)
    bad[today - 1].gp, bad[today - 1].gn = { 200000, -1 }, { 1, 1 }
    bad[today - 2].gn = { 1, 2 }
    local cleaned = P.cleanDays(bad, today)
    check(cleaned[today - 1].gp == nil and cleaned[today - 2].gp == nil and cleaned[today - 3].gp[1] == 200000,
        "bad saved sold prices dropped, good kept")
    -- valuation: listed at 50g, units seen selling at 20g -> a resale is worth 20g
    local GS = 13701
    items[GS] = { name = "Sitting Cloak", vendor = 100, gearLevel = 30, classID = 4, quality = 2 }
    local function value(h)
        ns.realm.items[GS] = h
        ns.Data.clearCache(); V.clear()
        return V.of(GS, today)
    end
    local v = value(hist(500000, 200000, 2))
    check(v.market == 200000 and v.soldLower and v.soldN == 10, "sold well under the listings: valued at the sold price")
    v = value(hist(500000, 200000, 2, 2))
    check(v.market ~= 200000 and not v.soldLower and v.soldN == 4, "under SOLD_MIN units seen sold: listings value kept")
    v = value(hist(500000, 450000, 2))
    check(v.market == 450000 and v.soldLower, "0.2.68: sold under the listings at all: valued at the sold price")
    -- (1) in a deal check: 30g is a deal on 50g listings, not on a 20g sold price
    searchResults[GS] = { item = { { 300000, 1, 9901 }, { 900000, 1, 9902 } } }
    local function recheck()
        local why
        Dl.clear()
        clock = clock + 30
        Dl.check(GS, true, nil, function(_, w) why = w end)
        tick(10)
        return Dl.get(GS), why
    end
    value(hist(500000))
    local d = recheck()
    check(d and d.reason == "market" and d.auctions[1].auctionID == 9901, "30g under 50g listings: a deal")
    check(d and d.listedSince == wall and ns.realm.seenAuctions[9901] == wall and ns.realm.seenAuctions[9902] == wall,
        "a check notes when each auction was first seen")
    value(hist(500000, 200000, 2))
    d = recheck()
    check(d == nil, "units seen selling at 20g: 30g is no deal")
    -- (2) the same 30g auction seen unsold for 13 h: no resale deal
    value(hist(500000))
    ns.realm.seenAuctions[9901] = wall - 13 * 3600
    local why
    local f0 = Dl.failWhy["cheapest listed unsold for hours"] or 0
    d, why = recheck()
    check(Dl.failWhy["cheapest listed unsold for hours"] == f0 + 1 and Dl.fails[1].class == "cheapest listed unsold for hours",
        "misses list: its own class")
    check(d == nil and tostring(why):find("cheapest listed 13 h unsold", 1, true), "listed 13 h unsold: no resale deal: " .. tostring(why))
    check(ns.realm.seenAuctions[9901] == wall - 13 * 3600, "first seen is kept across checks")
    -- 0.2.66: how long is "sitting" depends on sale speed: 3x the time between sales, 4-12 h
    local function speedHist(perDay)
        local h = hist(500000)
        for dd = today - 5, today - 1 do h[dd].sold, h[dd].secs = perDay, 86400 end
        return h
    end
    local function sitFor(hours)
        ns.realm.sitHold = {} -- each case on its own (a sitting listing holds its version: 0.2.68)
        ns.realm.seenAuctions[9901] = wall - hours * 3600
        return recheck() ~= nil
    end
    value(hist(500000)) -- 240 a day: 18 min between sales, so 4 h at least
    check(sitFor(3) and not sitFor(5), "a fast seller: unsold 5 h is sitting (4 h floor), 3 h is not")
    value(speedHist(12)) -- 2 h between sales: 6 h
    check(sitFor(5.5) and not sitFor(6.5), "12 a day: sitting after 6 h")
    value(speedHist(1.5)) -- 16 h between sales: 48 h, capped at sittingHours 12
    check(sitFor(11) and not sitFor(13), "1.5 a day: capped at sittingHours (12 h)")
    check(P.sitHours(nil, 12) == 12 and P.sitHours(240, 12) == 4 and P.sitHours(12, 12) == 6 and P.sitHours(1.5, 12) == 12
        and P.sitHours(240, 2) == 2 and P.sitHours(0, 12) == 12, "sitting hours: 3x between sales, 4 h to sittingHours")
    value(hist(500000))
    ns.realm.seenAuctions[9901] = wall - 13 * 3600
    -- a newer, dearer copy is capped by the sitting one: a relist must undercut 30g
    searchResults[GS] = { item = { { 300000, 1, 9901 }, { 320000, 1, 9903 }, { 900000, 1, 9902 } } }
    check(recheck() == nil, "a dearer copy under a sitting listing: no deal")
    -- vendoring it still is a deal
    items[GS].vendor = 450000 -- under its 50g market: merchants buy it
    ns.db.vendor[GS] = nil
    d = recheck()
    check(d and d.reason == "vendor" and d.auctions[1].auctionID == 9901, "a sitting listing still a vendor deal")
    -- 0.2.77: its AH price held under its vendor price for days: no merchant buys it, no vendor deal
    items[GS].vendor = 600000
    ns.db.vendor[GS] = nil
    check(recheck() == nil and ns.Value.of(GS, today).noVendor == "listed under",
        "AH value 50g under a 60g vendor price over many scans: no vendor deal")
    items[GS].vendor = 450000
    ns.db.vendor[GS] = nil
    items[GS].vendor = 100
    ns.db.vendor[GS] = nil
    -- old first-seen times are pruned on load
    local seen = ns.realm.seenAuctions
    seen[1] = wall - Dl.SEEN_KEEP - 1
    seen.x = wall
    seen[2] = "bad"
    ns.realm.snap[GS] = { at = wall, level = 1, levels = { 1, 2, 3 }, sellers = { "a", "b" }, totals = { 1 }, sitU = 5, sitC = "x", sitSince = wall }
    local raw = ns.db
    ns.Data.load(raw, today)
    seen = ns.realm.seenAuctions
    check(seen[1] == nil and seen.x == nil and seen[2] == nil and seen[9901] == wall - 13 * 3600,
        "saved first-seen times: old and bad dropped")
    local sn = ns.realm.snap[GS]
    check(sn and sn.levels == nil and sn.sellers == nil and sn.totals == nil and sn.sitU == nil and sn.sitSince == nil,
        "a bad saved listing or sitting time is dropped")
    ns.realm.snap[GS] = nil
    -- commodity: its cheapest level unchanged for 13 h
    local realC, realSnap = searchResults[COMMODITY], ns.realm.snap[COMMODITY]
    searchResults[COMMODITY] = { commodity = { { 8000, 20 }, { 20000, 40 } } }
    local function crecheck()
        local w
        Dl.clear()
        clock = clock + 30
        Dl.check(COMMODITY, true, nil, function(_, x) w = x end)
        tick(10)
        return Dl.get(COMMODITY), w
    end
    ns.realm.snap[COMMODITY] = { at = wall, level = 9600, units = 20, sitU = 8000, sitC = 20, sitSince = wall - 3600 }
    local cd = crecheck()
    check(cd and cd.listedSince == wall - 3600, "commodity: cheapest level 1 h: a deal, with its listed time")
    ns.realm.snap[COMMODITY].sitSince = wall - 13 * 3600
    cd, why = crecheck()
    check(cd == nil and tostring(why):find("cheapest listed 13 h unsold", 1, true), "commodity: cheapest level 13 h unsold: no deal")
    local realCI = ns.realm.items[COMMODITY]
    ns.realm.sitHold = {}
    ns.realm.items[COMMODITY] = nil
    ns.Data.clearCache(); V.clear()
    local realVendor = items[COMMODITY].vendor
    items[COMMODITY].vendor = 9000 -- a vendor flip at 80c: the check gets as far as the sitting level
    local vd = crecheck()
    check(vd and vd.reason == "vendor" and ns.realm.sitHold[COMMODITY] == nil,
        "commodity with no resale value, its cheapest level sitting: a vendor deal, nothing to hold")
    items[COMMODITY].vendor = realVendor
    ns.db.vendor[COMMODITY] = nil
    ns.realm.items[COMMODITY] = realCI
    ns.Data.clearCache(); V.clear()
    crecheck()
    local hc = ns.realm.sitHold[COMMODITY]
    check(hc and hc.u == 8000 and hc.at == wall, "0.2.68: the sitting level holds the item, at its price")
    ns.realm.snap[COMMODITY].sitU = 7000
    cd, why = crecheck()
    check(cd == nil and V.of(COMMODITY, today).why == "held", "commodity: a new cheapest level, but still held: " .. tostring(why))
    ns.realm.sitHold = {}
    check(crecheck() ~= nil, "commodity: the cheapest level changed since, no hold: a deal")
    searchResults[COMMODITY], ns.realm.snap[COMMODITY] = realC, realSnap
    -- (3) the evidence
    local ev = U.evidence({ rate = 2.5, soldPrice = 200000, soldN = 10, soldLower = true, listedSince = wall - 7200 })
    check(ev and ev:find("sells 2.5/day", 1, true) and ev:find("seen selling for about", 1, true)
        and ev:find("10 units", 1, true) and ev:find("valued at that", 1, true)
        and ev:find("its cheapest listing seen for", 1, true), "evidence line: " .. tostring(ev))
    check(U.evidence({}) == nil, "no evidence: no line")
    value(hist(500000, 200000, 2))
    ns.realm.snap[GS] = { at = wall, level = 1, units = 1, sitU = 300000, sitC = 1, sitSince = wall - 7200 }
    local out = {}
    local realPrint = ns.print
    ns.print = function(t) out[#out + 1] = t end
    SlashCmdList.FOREVERSNIPER("price " .. GS)
    ns.print = realPrint
    local txt = table.concat(out, "\n")
    check(txt:find("seen selling for about", 1, true) and txt:find("under the listings, so a resale is valued at it", 1, true)
        and txt:find("unchanged for", 1, true), "/snipe price shows the sold price and sitting time:\n" .. txt)
    ns.realm.sitHold = {}
    -- 0.2.63: bought by resellers more than by end buyers: no resale deal
    local function flipHist(sold, flips)
        local h = hist(500000)
        for dd = today - 5, today - 1 do h[dd].sold, h[dd].flips = 0, nil end
        h[today - 1].sold, h[today - 1].flips = sold, flips
        return h
    end
    v = value(flipHist(3, 3))
    check(v.market and not v.flipped and v.flips == 3, "as many flips as sales: still valued")
    v = value(flipHist(3, 4))
    check(v.market == nil and v.flipped and v.flips == 4, "more flips than sales: no resale value")
    v = value(flipHist(1, 1))
    check(v.market and not v.flipped, "1 flip against 1 sale: valued")
    v = value(flipHist(0, 1))
    check(not v.flipped, "a single flip (under FLIP_MIN): not held back for flips")
    v = value(flipHist(1, 2))
    check(v.flipped and v.market == nil, "2 flips against 1 sale: held back")
    ns.realm.snap[GS] = nil
    searchResults[GS] = { item = { { 300000, 1, 9904 }, { 900000, 1, 9905 } } }
    value(flipHist(3, 4))
    local fd = recheck()
    check(fd == nil and Dl.fails[1].class == "mostly bought by resellers", "a deal check: held back, its own miss class")
    value(flipHist(3, 1))
    ns.realm.snap[GS] = { at = wall, level = 1, flip = { to = 300000, from = 200000, n = 1, at = wall - 600 } }
    fd = recheck()
    check(fd and fd.flips == 1 and fd.flip and fd.flip.to == 300000, "a deal carries its flips and the last relist")
    ev = U.evidence(fd)
    check(ev and ev:find("likely another reseller's: one went at 20g 00s", 1, true)
        and ev:find("1 bought by resellers in 7 days", 1, true), "evidence: the relist and the flips: " .. tostring(ev))
    check(not U.evidence({ unit = 310000, flip = fd.flip }), "another price than the relist: not called a reseller's")
    check(not U.evidence({ unit = 300000, flip = { to = 300000, from = 1, n = 1, at = wall - 90000 } }),
        "a relist over a day old: not called a reseller's")
    out = {}
    ns.print = function(t) out[#out + 1] = t end
    value(flipHist(3, 4))
    SlashCmdList.FOREVERSNIPER("price " .. GS)
    ns.print = realPrint
    txt = table.concat(out, "\n")
    check(txt:find("4 units in 7 days, against 3 sold", 1, true) and txt:find("mostly resellers", 1, true)
        and txt:find("last flip 10m 00s ago: 1 gone from 20g 00s, a new seller listed at 30g 00s", 1, true),
        "/snipe price shows flips:\n" .. txt)
    -- saved flips are checked on load
    ns.realm.snap[GS].flip.to = "x"
    ns.realm.snap[GS .. ":5"] = { at = wall, level = 1, flip = { to = 5, from = 4, n = 1, at = wall } }
    ns.Data.load(ns.db, today)
    check(ns.realm.snap[GS].flip == nil and ns.realm.snap[GS .. ":5"] and ns.realm.snap[GS .. ":5"].flip.to == 5,
        "a bad saved flip dropped, a good one kept")
    -- 0.2.66: buying goes by the slower of the 7- and 2-day sale speeds; shown and priced by 7 days
    local dnow = ns.Data.today()
    local function stopHist(recentSold, recentSecs)
        local h = {}
        for dd = dnow - 5, dnow - 2 do h[dd] = { p = { 500000 }, s = { 0.1 }, sold = 10, secs = 21600 } end
        h[dnow - 1] = { p = { 500000 }, s = { 0.1 }, sold = recentSold, secs = recentSecs }
        return h
    end
    local mm = P.marketValue(stopHist(0, 21600), dnow)
    check(math.abs(mm.rate - 40 / 108000 * 86400) < 1e-9 and mm.rate2 == 0 and P.buyRate(mm) == 0,
        "stopped for a day: 7 days say 32/day, the last 2 say 0: buying goes by 0")
    mm = P.marketValue(stopHist(0, 3600), dnow)
    check(mm.rate2 == nil and P.buyRate(mm) == mm.rate, "under 6 h watched in 2 days: the 7-day speed")
    mm = P.marketValue(stopHist(60, 21600), dnow)
    check(mm.rate2 > mm.rate and P.buyRate(mm) == mm.rate, "faster lately: buying still goes by the 7 days")
    check(P.buyRate(nil) == nil and P.buyRate({ rate2 = 3 }) == nil, "no 7-day speed: none")
    local function valueNow(h)
        ns.realm.items[GS] = h
        ns.Data.clearCache(); V.clear()
        return V.of(GS, dnow)
    end
    v = valueNow(stopHist(0, 21600))
    check(v.market == nil and v.rate == 0 and math.abs(v.rate7 - 32) < 1e-9 and math.abs(v.rateFast - 32) < 1e-9,
        "stopped: no resale value; 32/day still shown")
    searchResults[GS] = { item = { { 300000, 1, 9906 }, { 900000, 1, 9907 } } }
    ns.realm.seenAuctions[9906] = nil
    check(recheck() == nil and Dl.fails[1].class == "slower in the last 2 days", "a deal check: held, its own miss class")
    v = valueNow(stopHist(3, 21600)) -- 3 in the last 6 h: 12/day lately, 34.4/day over 7 days
    local _, _, _, capB = V.judge(v, ns.db.settings)
    check(math.abs(v.rate - 12) < 1e-9 and capB == P.speedCap(12, ns.db.settings.sellDays), "the buy cap from the slower speed")
    local fd2 = recheck()
    check(fd2 and math.abs(fd2.rate - 12) < 1e-9 and math.abs(fd2.rate7 - 43 / 108000 * 86400) < 1e-9,
        "a deal: bought at 12/day, shown at 34.4")
    local ev2 = U.evidence(fd2)
    check(ev2:find("sells 34.4/day (12.0/day in the last 2 days: bought for that)", 1, true), "evidence names both: " .. ev2)
    check(not U.evidence({ rate = 32, rate7 = 32 }):find("last 2 days", 1, true), "the same speed: one figure")
    -- a commodity: sitting time from the faster speed (34.4/day: 4 h), the list shows the 7-day speed
    local realCH, realCS, realCR = ns.realm.items[COMMODITY], ns.realm.snap[COMMODITY], searchResults[COMMODITY]
    searchResults[COMMODITY] = { commodity = { { 8000, 20 }, { 20000, 40 } } }
    ns.realm.items[COMMODITY] = stopHist(3, 21600)
    ns.Data.clearCache(); V.clear()
    ns.realm.snap[COMMODITY] = { at = wall, level = 9600, units = 20, sitU = 8000, sitC = 20, sitSince = wall - 5 * 3600 }
    local cd5, why5 = crecheck()
    check(cd5 == nil and tostring(why5):find("cheapest listed 5 h unsold", 1, true), "commodity, 34/day: 5 h unsold is sitting: " .. tostring(why5))
    ns.realm.snap[COMMODITY].sitSince = wall - 3 * 3600
    ns.realm.sitHold = {} -- the 5 h one held it
    local cd3 = crecheck()
    check(cd3 and math.abs(cd3.rate - 12) < 1e-9 and math.abs(cd3.rate7 - 43 / 108000 * 86400) < 1e-9 and cd3.rateFast == cd3.rate7,
        "commodity, 3 h unsold: a deal, bought at 12/day, shown at 34.4")
    check(cd3 and U.cells(cd3).speed:find("34/d", 1, true) and not U.cells(cd3).speed:find("12/d", 1, true), "the Sells column shows the 7-day speed: " .. tostring(cd3 and U.cells(cd3).speed))
    ns.realm.items[COMMODITY], ns.realm.snap[COMMODITY], searchResults[COMMODITY] = realCH, realCS, realCR
    ns.realm.sitHold = {}
    ns.Data.clearCache(); V.clear()
    out = {}
    ns.print = function(t) out[#out + 1] = t end
    valueNow(stopHist(3, 21600))
    SlashCmdList.FOREVERSNIPER("price " .. GS)
    ns.print = realPrint
    check(table.concat(out, "\n"):find("last 2 days: 12.0/day: buying goes by this (the slower)", 1, true),
        "/snipe price: the 2-day speed and that buying uses it:\n" .. table.concat(out, "\n"))
    v = valueNow(stopHist(60, 21600)) -- faster lately: a listing may sit for less long
    check(v.rateFast == P.marketValue(stopHist(60, 21600), dnow).rate2, "sitting time from the faster speed")
    -- disenchant room goes by the slower speed too
    ns.realm.items[GS] = stopHist(0, 21600)
    ns.Data.clearCache(); V.clear()
    check(V.deRoom(GS, 1, dnow) == P.deRoom(0, ns.db.settings.deSellDays, 0, 1), "disenchant room from the slower speed")
    -- 0.2.66: one of your posts expired unsold: no resale until one sells or 3 results
    local led = ns.realm.ledger
    local function outcome(kind)
        local list = kind == "sold" and led.sales or led.expired
        list[#list + 1] = { at = wall, name = "Sitting Cloak", key = GS, qty = 1, net = 1, matched = 0 }
        ns.Ledger.rebuild()
    end
    local nS, nE = #led.sales, #led.expired
    v = value(hist(500000))
    check(v.market and not v.postExpired, "no posts yet: valued")
    outcome("expired")
    v = value(hist(500000))
    check(v.market == nil and v.postExpired, "the first post expired unsold: held at once")
    local pc = ns.Sell.price({ bag = 0, slot = 1, id = GS, key = GS, name = "Sitting Cloak", qty = 1, costPer = 1 },
        { kind = "item", rows = {} })
    check(v.relist == 500000 and pc.price == 500000, "0.2.68: Post next still prices it when nothing is listed (its relist value)")
    check(recheck() == nil and Dl.fails[1].class == "your post expired unsold", "a deal check: its own miss class")
    out = {}
    ns.print = function(t) out[#out + 1] = t end
    SlashCmdList.FOREVERSNIPER("price " .. GS)
    ns.print = realPrint
    check(table.concat(out, "\n"):find("your post expired unsold: none until one sells or 3 results", 1, true),
        "/snipe price says why")
    outcome("expired")
    check(value(hist(500000)).postExpired, "two expired: still held")
    outcome("expired")
    v = value(hist(500000))
    check(v.market and not v.postExpired and v.sellThrough == 0.2 and v.rate == v.rate7 and math.abs(v.rate - 48) < 1e-9,
        "3 results: sell-through takes over (240/day x 0.2)")
    for _ = 1, 3 do table.remove(led.expired) end
    outcome("expired")
    outcome("sold")
    v = value(hist(500000))
    check(v.market and not v.postExpired, "one sold: no longer held")
    while #led.sales > nS do table.remove(led.sales) end
    while #led.expired > nE do table.remove(led.expired) end
    ns.Ledger.rebuild()
    -- 0.2.68 (A): a resale needs SOLD_MIN units of its own version seen sold
    local s8 = ns.db.settings
    s8.resaleNeedsSales = 1
    ns.realm.sitHold = {}
    searchResults[GS] = { item = { { 300000, 1, 9921 }, { 900000, 1, 9922 } } }
    v = value(hist(500000, 450000, 2, 2)) -- 4 units seen sold
    check(v.market == nil and v.why == "sales" and v.relist == 500000 and v.soldN == 4,
        "4 units seen sold: no resale value; worth its listings as a post")
    check(V.whyText(v) == "4 of its own units seen sold in 14 days, under the 5 a resale needs", "why, in words: " .. tostring(V.whyText(v)))
    check(recheck() == nil and Dl.fails[1].class == "too few of its own sales seen", "a deal check: its own miss class")
    v = value(hist(500000, 450000, 1))
    check(v.market == 450000 and v.why == nil and v.soldN == 5, "5 seen sold: valued at the lower sold price")
    local d8 = recheck()
    check(d8 and d8.reason == "market" and d8.soldN == 5 and d8.rateFast == v.rateFast, "a deal, with the speed its sitting time uses")
    s8.resaleNeedsSales = 0
    v = value(hist(500000, 450000, 2, 2))
    check(v.market == 500000 and v.why == nil, "resaleNeedsSales 0: valued on its listings, as before")
    s8.resaleNeedsSales = 1
    -- (B) its cheapest listing sat: the version is held until a unit sells under that price
    value(hist(500000, 450000, 1))
    ns.realm.seenAuctions[9921] = wall - 5 * 3600 -- 240/day: 4 h is sitting
    local w8
    d8, w8 = recheck()
    local h8 = ns.realm.sitHold[GS]
    check(d8 == nil and tostring(w8):find("cheapest listed 5 h unsold", 1, true) and h8 and h8.u == 300000 and h8.at == wall,
        "a sitting listing: no deal, and its version held at its price")
    searchResults[GS] = { item = { { 280000, 1, 9923 }, { 900000, 1, 9922 } } } -- it went; a fresh cheaper one
    v = value(hist(500000, 450000, 1))
    check(v.market == nil and v.why == "held" and v.held == h8 and V.whyText(v):find("its listing at 30g 00s sat unsold", 1, true),
        "held: no resale value: " .. tostring(V.whyText(v)))
    check(recheck() == nil and Dl.fails[1].class == "held: its listing sat unsold", "a fresh listing of a held version: no deal, its class")
    out = {}
    ns.print = function(t) out[#out + 1] = t end
    SlashCmdList.FOREVERSNIPER("price " .. GS)
    ns.print = realPrint
    check(table.concat(out, "\n"):find("no market deals: its listing at 30g 00s sat unsold", 1, true), "/snipe price says why")
    v = value(hist(500000, 450000, 2, 2))
    check(v.why == "sales" and v.held == nil, "too few sales and held: says the first reason only")
    value(hist(500000, 450000, 1))
    Dl.hold(GS, 350000)
    check(ns.realm.sitHold[GS].u == 300000, "a dearer sitting listing doesn't loosen the hold")
    Dl.hold(GS, 250000)
    check(ns.realm.sitHold[GS].u == 250000, "a cheaper one tightens it")
    ns.realm.sitHold[GS].at = wall - P.HOLD_SECS - 1
    v = value(hist(500000, 450000, 1))
    check(v.market == 450000 and not v.held, "a hold older than HOLD_SECS: let go")
    Dl.hold(GS, 400000)
    check(ns.realm.sitHold[GS].u == 400000 and ns.realm.sitHold[GS].at == wall, "an expired hold is replaced")
    -- under the sales gate, a sitting listing of it says "too few sales", not "listed unsold"
    ns.realm.sitHold = {}
    value(hist(500000, 450000, 2, 2))
    searchResults[GS] = { item = { { 300000, 1, 9924 }, { 900000, 1, 9922 } } }
    ns.realm.seenAuctions[9924] = wall - 13 * 3600
    recheck()
    check(Dl.fails[1].class == "too few of its own sales seen" and ns.realm.sitHold[GS], "gated first; the version is still held")
    -- your own listing sitting holds nothing
    ns.realm.sitHold = {}
    value(hist(500000, 450000, 1))
    searchResults[GS] = { item = { { 300000, 1, 9925, own = true }, { 330000, 1, 9926 }, { 900000, 1, 9922 } } }
    ns.realm.seenAuctions[9925], ns.realm.seenAuctions[9926] = wall - 13 * 3600, nil
    recheck()
    check(ns.realm.sitHold[GS] == nil, "your own listing sitting: no hold")
    searchResults[GS] = { item = { { 280000, 1, 9923 }, { 900000, 1, 9922 } } }
    -- a version with no value to hold isn't held
    ns.realm.sitHold = {}
    ns.realm.items[GS] = nil
    ns.Data.clearCache(); V.clear()
    ns.realm.seenAuctions[9923] = wall - 13 * 3600
    recheck()
    check(ns.realm.sitHold[GS] == nil, "no history at all: nothing to hold")
    -- a commodity's sitting level holds it the same way (above); settling sales lifts a hold
    local S8 = ns.Scan
    local realm8 = { items = {}, sitHold = { k = { u = 300000, at = wall } } }
    local cnt = { expired = 0, relisted = 0, sold = 0, keys = {} }
    S8.settle(realm8, "k", { sold = 3, gp = 250000, low = 200000 }, 1, today, cnt)
    local e8 = realm8.items.k[today]
    check(e8.sold == 2 and e8.secs == 0 and e8.gp[1] == 250000 and e8.gn[1] == 2 and cnt.sold == 2 and cnt.relisted == 1
        and cnt.keys.k, "settled: units listed again taken off, the rest recorded at their price")
    check(realm8.sitHold.k, "a pair with a relist doesn't lift a hold (the cheap unit may be the relisted one)")
    local cnt2 = { expired = 0, relisted = 0, sold = 0, keys = {} }
    S8.settle(realm8, "k", { sold = 1, gp = 300000, low = 300000 }, 0, today, cnt2)
    check(realm8.sitHold.k and cnt2.sold == 1 and cnt2.keys.k == nil, "a sale at the held price doesn't lift it (no count changed)")
    S8.settle(realm8, "k", { sold = 1, gp = 290000, low = 290000 }, 0, today, cnt)
    check(realm8.sitHold.k == nil and realm8.items.k[today].sold == 4 and cnt.relisted == 1, "a sale under it lifts it")
    S8.settle(realm8, "k", { sold = 2, gp = 1, low = 1 }, 5, today, cnt)
    check(realm8.items.k[today].sold == 4 and cnt.relisted == 3 and cnt.sold == 3, "all listed again: nothing recorded")
    -- one look's sales: held pairs settle against relists only between close looks
    local r9 = { items = {}, sitHold = {} }
    local function snap9(at) return { at = at, level = 200, levels = { 100, 2, 1 }, sellers = { "x" }, totals = { 2 } } end
    local c9 = { expired = 0, relisted = 0, sold = 0, keys = {} }
    local sn9 = snap9(wall - 900)
    local fl9, pd9 = S8.salesLook(r9, "g", sn9, {}, wall, today, c9)
    check(fl9 == nil and pd9 and pd9.sold == 2 and pd9.by.x[1] == 2 and r9.items.g[today].secs == 900
        and (r9.items.g[today].sold or 0) == 0, "a pair's sales returned to hold; its watched time recorded now")
    local new9 = snap9(wall)
    S8.keepSales(r9, "g", new9, pd9, today, c9)
    check(new9.pend == pd9 and (r9.items.g[today].sold or 0) == 0, "held in the new snapshot")
    S8.salesLook(r9, "g", new9, { { u = 100, c = 4, o = "x" } }, wall + 900, today, c9)
    check(new9.pend == nil and (r9.items.g[today].sold or 0) == 0 and c9.relisted == 2, "x listed them again by the next look: no sale")
    new9.pend = { sold = 2, gp = 100, by = { x = { 2, 0 } } }
    S8.salesLook(r9, "g", new9, { { u = 100, c = 4, o = "x" } }, wall + 9000, today, c9)
    check(r9.items.g[today].sold == 2 and new9.pend == nil, "after a long gap a seller's new units aren't taken for a relist")
    S8.keepSales(r9, "g", nil, { sold = 1, gp = 100, by = { x = { 1, 0 } } }, today, c9)
    check(r9.items.g[today].sold == 3, "no new snapshot to hold it: counted now")
    local new9b = snap9(wall)
    S8.keepSales(r9, "g", new9b, { sold = 1, gp = 100 }, today, c9)
    check(r9.items.g[today].sold == 4 and new9b.pend == nil, "no seller to check: counted now")
    check(S8.salesLook(r9, "g", nil, {}, wall, today, c9) == nil, "no last look: nothing")
    local gone9 = snap9(wall - 600)
    gone9.short = { [1] = 1 }
    gone9.pend = { sold = 1, gp = 90, by = { x = { 1, 0 } } }
    local c9b = { expired = 0, relisted = 0, sold = 0, keys = {} }
    S8.goneLook(r9, "h", gone9, wall, today, c9b, true)
    local h9 = r9.items.h[today]
    check(h9.sold == 2 and h9.secs == 600 and gone9.pend == nil and c9b.expired == 1 and c9b.sold == 2 and c9b.keys.h,
        "a version gone: its held sale and one of its two units counted, the Short one not")
    gone9 = snap9(wall - 2400)
    gone9.medium = { [1] = 1 }
    S8.goneLook(r9, "j", gone9, wall, today, nil, true)
    check(r9.items.j[today].sold == 1, "a version gone 40 min after the last look: its Medium unit may have run out")
    gone9 = snap9(wall - 1200)
    gone9.medium = { [1] = 1 }
    S8.goneLook(r9, "k", gone9, wall, today, nil, true)
    check(r9.items.k[today].sold == 2, "20 min after: its Medium unit had time left, a sale")
    gone9 = snap9(wall - 600)
    S8.goneLook(r9, "i", gone9, wall, today, nil, false)
    check(r9.items.i == nil, "a partial scan: units missing from it aren't sales")
    -- 0.2.104: the sniper's own buys between two looks are no buyer's sales
    local L9 = ns.realm.ledger
    ns.realm.ledger = { buys = { { key = "o", id = 1, qty = 1, at = wall - 300 }, { key = "o", id = 1, qty = 5, at = wall - 5000 },
        { key = "o", id = 1, qty = 4, at = wall + 10 }, { key = "p", id = 2, qty = 3, at = wall - 100 } },
        mats = {}, sales = {}, expired = {}, posts = {} }
    local function snapO(at, n) return { at = at, level = 200, levels = { 100, n, 1 }, sellers = { "x" }, totals = { n } } end
    local _, pdO = S8.salesLook(r9, "o", snapO(wall - 900, 3), {}, wall, today, nil)
    check(pdO and pdO.sold == 2, "3 gone, 1 bought by the sniper in that time: 2 sold (earlier and later buys not counted)")
    _, pdO = S8.salesLook(r9, "o", snapO(wall - 900, 1), {}, wall, today, nil)
    check(pdO == nil, "all of them bought by the sniper: no sale")
    S8.goneLook(r9, "p", snapO(wall - 600, 5), wall, today, nil, true)
    check(r9.items.p[today].sold == 2, "a version gone from the house: its sniper buys aren't sales either")
    ns.realm.ledger = L9
    -- the time left the client reports
    local realRep = replicate
    replicate = { { 1, 1, 1, "x", tl = 1 }, { 1, 1, 1, "x", tl = 0 }, { 1, 1, 1, "x" } }
    S8.timeLeftSetup()
    check(S8.bandOf(0) == "m" and S8.bandOf(1) == "s" and S8.bandOf(2) == nil, "Short and Medium time left told apart, longer not kept")
    _G.Enum = { AuctionHouseTimeLeftBand = { Short = 1, Medium = 0 } }
    S8.timeLeftSetup()
    check(S8.bandOf(0) == "s" and S8.bandOf(1) == "m", "the client's own Short and Medium values")
    _G.Enum = nil
    local realTL = C_AuctionHouse.GetReplicateItemTimeLeft
    C_AuctionHouse.GetReplicateItemTimeLeft = nil
    S8.timeLeftSetup()
    check(S8.bandOf(1) == nil, "no time left from the client: no band")
    C_AuctionHouse.GetReplicateItemTimeLeft = realTL
    S8.timeLeftSetup()
    replicate = realRep
    -- (D) the evidence on the row
    check(U.seen({ reason = "market", soldN = 9, listedSince = wall - 3 * 3600, rateFast = 24 })
        == "|cffffd100" .. "9 sold \194\183 3h, ~3 due|r", "row: units sold, how long listed, sales due (amber once one was due)")
    check(U.seen({ reason = "market", soldN = 7, listedSince = wall - 1800, rateFast = 24 }) == "|cffaaaaaa7 sold \194\183 30m, ~0 due|r",
        "under an hour, none due yet: grey")
    check(U.seen({ reason = "market", soldN = 1, listedSince = wall - 5400, rateFast = 16 }) == "|cffffd1001 sold \194\183 2h, ~1 due|r",
        "1.5 h shows as 2h; exactly one due is amber")
    check(U.seen({ reason = "market", soldN = 2 }) == "|cffaaaaaa2 sold|r" and U.seen({ reason = "vendor", soldN = 9 }) == "",
        "no listed time: units only; not a resale: empty")
    check(U.seen({ reason = "market", soldN = 5, listedSince = wall - 7200, rate7 = 12 }):find("~1 due", 1, true),
        "the 7-day speed when the deal has no faster one")
    local ev8 = U.evidence({ reason = "market", listedSince = wall - 3 * 3600, rateFast = 24 })
    check(ev8:find("its cheapest listing seen for 3h 00m, ~3.0 sales expected in that time (3 make it sitting)", 1, true),
        "evidence: sales expected while listed: " .. ev8)
    check(not U.evidence({ reason = "vendor", listedSince = wall - 3600 }):find("expected", 1, true), "not for a vendor deal")
    -- /snipe gate: how many versions pass the sales gate
    local realItems = ns.realm.items
    ns.realm.items = { [GS] = hist(500000, 450000, 1), [GS .. ":of the Owl"] = hist(500000, 450000, 2, 2),
        [GS .. ":of the Bear"] = hist(500000, 450000, 1) }
    ns.realm.sitHold = { [GS .. ":of the Bear"] = { u = 1, at = wall } }
    ns.Data.clearCache(); V.clear()
    out = {}
    ns.print = function(t) out[#out + 1] = t end
    SlashCmdList.FOREVERSNIPER("gate")
    ns.print = realPrint
    check(out[1] and out[1]:find("resale values: 3 versions sell fast enough on their listings; 2 of them have 5+ of their own units seen sold (14 days), the only ones offered; 1 held after a listing sat", 1, true),
        "/snipe gate: " .. tostring(out[1]))
    ns.realm.items, ns.realm.sitHold = realItems, {}
    ns.Data.clearCache(); V.clear()
    s8.resaleNeedsSales = 0
    -- (C) units with Short time left, and the sellers whose units went
    local lv8, sl8, tt8, _, sh8 = P.snapLevels({ { u = 100, c = 2, o = "x", s = 2 }, { u = 100, c = 1, o = "x" },
        { u = 100, c = 1, o = "x", s = 1 }, { u = 120, c = 3, o = "y", s = 1 }, { u = 900, c = 1, o = "z", s = 1 } }, 200)
    check(table.concat(lv8, ",") == "100,4,1,120,3,2" and sh8[1] == 3 and sh8[4] == 1 and sh8[7] == nil and #sl8 == 2
        and tt8[1] == 4, "snapshot: Short units per entry (merged rows add up)")
    check(select(5, P.snapLevels({ { u = 1, c = 1, o = "x" } }, 5)) == nil, "no Short units: none kept")
    local snap8 = { levels = { 100, 3, 1, 120, 3, 2 }, sellers = { "x", "y" }, totals = { 3, 3 }, short = { [1] = 2 } }
    local sold, gp, gn, fl, _, _, ex, by, low = P.salesBetween(snap8, { { u = 120, c = 3, o = "y" } })
    check(sold == 1 and gp == 100 and gn == 1 and fl == 0 and ex == 2 and by.x[1] == 1 and by.x[2] == 0 and by.y == nil
        and low == 100, "x's 3 gone, 2 of them Short: 1 sold, 2 likely expired")
    snap8.short = nil
    sold, _, _, _, _, _, ex, by = P.salesBetween(snap8, { { u = 120, c = 1, o = "y" }, { u = 130, c = 1, o = "x" } })
    check(sold == 4 and ex == 0 and by.x[1] == 2 and by.x[2] == 1 and by.y[1] == 2 and by.y[2] == 1,
        "by seller: units gone and their total now")
    snap8.short = { [1] = 3, [4] = 3 }
    sold, gp, _, _, _, _, ex, by, low = P.salesBetween(snap8, {})
    check(sold == 0 and gp == nil and ex == 6 and by == nil and low == nil, "all gone with Short time: no sale")
    local snapU = { levels = { 100, 2, 1 }, sellers = { "" }, totals = { 2 } }
    sold, _, _, _, _, _, _, by = P.salesBetween(snapU, {})
    check(sold == 2 and by == nil, "sellers unknown: nothing to check for a relist")
    sold, _, _, _, _, _, ex = P.salesBetween({ levels = { 100, 3, 1 }, sellers = { "x" }, totals = { 3 }, short = { [1] = 3 } },
        { { u = 100, c = 2, o = "x" } })
    check(sold == 0 and ex == 1, "3 Short, 1 gone: 1 likely expired (no more than went)")
    sold, _, _, _, _, _, _, by = P.salesBetween({ levels = { 100, 1, 1, 110, 1, 1 }, sellers = { "x" }, totals = { 2 } }, {})
    check(sold == 2 and by.x[1] == 2 and by.x[2] == 0, "a seller's units gone from two levels add up")
    local snapF = { levels = { 100, 1, 1, 110, 1, 1 }, sellers = { "x" }, totals = { 2 } }
    sold, gp, _, fl, _, _, _, _, low = P.salesBetween(snapF, { { u = 300, c = 1, o = "z" } }, "\1x\1")
    check(sold == 1 and fl == 1 and gp == 110 and low == 110, "the cheapest unit gone was flipped: the cheapest sold is the next")
    local rows8 = { { o = "a", c = 4 }, { o = "a", c = 1 }, { o = "b", c = 1 }, { o = "c", c = 9 }, { c = 1 } }
    check(P.relisted({ a = { 2, 3 }, b = { 1, 0 } }, rows8) == 3, "listed again: up to the units gone, from each seller's rise")
    check(P.relisted({ a = { 1, 0 } }, rows8) == 1, "no more than the units that went")
    check(P.relisted({ a = { 2, 4 } }, rows8) == 1 and P.relisted({ a = { 1, 9 } }, rows8) == 0
        and P.relisted({ d = { 2, 0 } }, rows8) == 0 and P.relisted(nil, rows8) == 0, "no rise, no relist")
    -- saved: Short units, held sales and holds are checked on load
    local D8 = ns.Data
    check(D8.validShort(nil, nil) and D8.validShort({ [1] = 2 }, { 1, 3, 1 }) and not D8.validShort({ [2] = 1 }, { 1, 3, 1 })
        and not D8.validShort({ [1] = 4 }, { 1, 3, 1 }) and not D8.validShort({ [1] = 0 }, { 1, 3, 1 })
        and not D8.validShort({ [4] = 1 }, { 1, 3, 1 }) and not D8.validShort("x", {}), "Short units validated")
    check(D8.validPend(nil) and D8.validPend({ sold = 1, gp = 5, by = { a = { 1, 0 } } })
        and D8.validPend({ sold = 1, gp = 5, low = 4, by = {} }) and not D8.validPend({ sold = 0, gp = 5, by = {} })
        and not D8.validPend({ sold = 1, by = {} }) and not D8.validPend({ sold = 1, gp = 5 })
        and not D8.validPend({ sold = 1, gp = 5, low = "x", by = {} }) and not D8.validPend({ sold = 1, gp = 5, by = { a = { 1 } } })
        and not D8.validPend({ sold = 1, gp = 5, by = { [3] = { 1, 1 } } }), "held sales validated")
    ns.realm.snap[GS] = { at = wall, level = 1, levels = { 1, 2, 1 }, sellers = { "a" }, totals = { 2 }, short = { [1] = 5 },
        medium = { [1] = 3 }, pend = { sold = 1, gp = "x", by = {} } }
    ns.realm.snap[GS .. ":9"] = { at = wall, level = 1, levels = { 1, 2, 1 }, sellers = { "a" }, totals = { 2 }, short = { [1] = 2 },
        medium = { [1] = 2 }, pend = { sold = 1, gp = 3, by = { a = { 1, 1 } } } }
    ns.realm.sitHold = { [GS] = { u = 5, at = wall }, [GS .. ":9"] = { u = 5, at = wall - P.HOLD_SECS - 1 },
        [GS .. ":8"] = { u = "x", at = wall }, [-1] = { u = 1, at = wall }, [GS .. ":7"] = "x" }
    ns.db.scanLog = { { at = 1, by = "our", wait = 5, late = "x", read = true }, { at = "x", by = "our" }, "bad",
        { at = 2, by = "our", wait = -1 }, { at = 3, by = 4 }, { at = 4, by = "x", gap = "y" }, { at = 5, by = "x", lost = 1 },
        { at = 6, by = "unseen caller", unseen = true, read = 1 } }
    ns.Data.load(ns.db, today)
    local sl = ns.db.scanLog
    check(#sl == 2 and sl[1].wait == 5 and sl[1].late == nil and sl[1].read and sl[2].unseen and sl[2].read == nil,
        "saved scan calls: bad ones dropped, flags kept only when true")
    local g9 = ns.realm.snap[GS .. ":9"]
    check(ns.realm.snap[GS].short == nil and ns.realm.snap[GS].pend == nil and g9.short[1] == 2 and g9.pend.sold == 1
        and ns.realm.snap[GS].medium == nil and g9.medium[1] == 2,
        "bad saved Short units and held sales dropped, good kept")
    local hs = ns.realm.sitHold
    check(hs[GS] and hs[GS].u == 5 and hs[GS .. ":9"] == nil and hs[GS .. ":8"] == nil and hs[-1] == nil and hs[GS .. ":7"] == nil,
        "saved holds: bad and old ones dropped")
    ns.realm.sitHold = {}
    ns.realm.snap[GS .. ":9"] = nil
    ns.realm.snap[GS .. ":5"] = nil
    ns.realm.snap[GS], ns.realm.items[GS] = nil, nil
    ns.Data.clearCache(); V.clear(); Dl.clear()
end

-- 0.2.58: a post held under its floor says where its price came from: a listing or the market value.
do
    local S = ns.Sell
    local HS = 13801
    items[HS] = { name = "Held Sac", vendor = 100, classID = 7, quality = 1, stack = 20 }
    local h = {}
    for d = today - 5, today - 1 do h[d] = { p = { 50000 }, s = { 0.1 }, sold = 20, secs = 7200 } end
    ns.realm.items[HS] = h
    ns.Data.clearCache(); ns.Value.clear()
    local function n() return { bag = 0, slot = 1, id = HS, key = HS, name = "Held Sac", qty = 1, costPer = 100000 } end
    local c = S.price(n(), { kind = "commodity", rows = { { u = 60000, c = 5 } } })
    check(c.price == nil and c.why:find("^the cheapest is 6g 00s, under your floor"), "held under a listing: " .. tostring(c.why))
    c = S.price(n(), { kind = "commodity", rows = {} })
    check(c.price == nil and c.why:find("^nothing listed; market value 5g 00s, under your floor"),
        "held with nothing listed: names the market value: " .. tostring(c.why))
    ns.realm.items[HS] = nil
    ns.Data.clearCache(); ns.Value.clear()
end

-- 0.2.59: the game answers one AH request at a time. A press sent while a search is out can be
-- dropped ("not bought: still listed" after 2 s): a press now sends nothing then, searches wait
-- while a press is coming, and a dropped press is said at once.
do
    local Dl, Bu, A, U, S = ns.Deals, ns.Buy, ns.AH, ns.UI, ns.Sell
    local AHs = C_AuctionHouse
    local realReady = AHs.IsThrottledMessageSystemReady
    local ready = true
    AHs.IsThrottledMessageSystemReady = function() return ready end
    local PC, OT = 13901, 13902
    items[PC] = { name = "Paced Charm", vendor = 300000, classID = 15, quality = 1 }
    items[OT] = { name = "Other Charm", vendor = 300000, classID = 15, quality = 1 }
    searchResults[PC] = { item = { { 100000, 1, 9951 } } }
    searchResults[OT] = { item = { { 100000, 1, 9961 } } }
    Dl.clear()
    clock = clock + 30
    Dl.check(PC, true)
    tick(10)
    check(Dl.get(PC) ~= nil, "a deal to press")
    -- the AH busy with a search: the press sends nothing and holds searches for this deal
    ready = false
    local b0 = #callsNamed("PlaceBid")
    inPress = true; Bu.press(PC); inPress = false
    check(#callsNamed("PlaceBid") == b0 and U.statusText():find("answering a search", 1, true)
        and A.held and A.held.tag == PC, "AH busy: no purchase sent, searches held for the next press")
    check(not Bu.busy(), "nothing pending after a press that sent nothing")
    -- held: another deal's search waits; this deal's goes first even when queued behind it
    ready = true
    local function sentFor(id)
        local n = 0
        for _, c in ipairs(callsNamed("SendSearchQuery")) do
            if c.args[1] and c.args[1].itemID == id then n = n + 1 end
        end
        return n
    end
    local o0, p0 = sentFor(OT), sentFor(PC)
    Dl.check(OT, true)
    Dl.check(PC, false)
    tick(1)
    check(sentFor(PC) == p0 + 1 and sentFor(OT) == o0, "held: this deal's search goes first, another waits")
    tick(10)
    check(sentFor(OT) == o0, "held: the other still waits")
    clock = clock + Bu.PACE_HOLD
    tick(10)
    check(sentFor(OT) == o0 + 1 and A.held == nil, "the hold ends by itself: the other is sent")
    -- the AH free: the press buys at once
    clock = clock + 30
    Dl.check(PC, true)
    tick(10)
    inPress = true; Bu.press(PC); inPress = false
    check(#callsNamed("PlaceBid") == b0 + 1 and Bu.busy(), "AH free: the press buys")
    -- the game drops a message while no search of ours is out: that was the press, said at once
    fire("AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED")
    check(not Bu.busy() and U.statusText():find("dropped the press on Paced Charm", 1, true)
        and Bu.lastAnswer.what:find("dropped", 1, true), "a dropped press is said at once, not after 2 s")
    local bought0 = Bu.stats.bought
    fire("AUCTION_HOUSE_PURCHASE_COMPLETED", 9951)
    check(Bu.stats.bought == bought0 + 1 and U.statusText():find("after all", 1, true),
        "if it went through after all, it is counted")
    -- a drop while one of our searches is out is that search's: sent again, the press not touched
    tick(10)
    local realDropped, told = Bu.onDropped, 0
    Bu.onDropped = function() told = told + 1 end
    local answered
    A.request({ key = A.plainKey(OT), purpose = "test", cb = function(res) answered = res ~= nil end })
    A.step()
    check(A.busy(), "a search out")
    fire("AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED")
    check(told == 0 and not A.busy() and A.pending() == 1, "a drop with our search out: that search is sent again")
    tick(10)
    check(answered, "and answered")
    fire("AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED")
    check(told == 1, "no search out: the drop is a press's")
    Bu.onDropped = realDropped
    -- a commodity confirm is left to its own answer: a second press could buy twice
    local realC = searchResults[COMMODITY]
    searchResults[COMMODITY] = { commodity = { { 8000, 20 }, { 20000, 40 } } }
    ns.realm.snap[COMMODITY] = nil
    Dl.check(COMMODITY, true)
    tick(10)
    if Dl.get(COMMODITY) then
        ns.db.settings.onePress = 1
        inPress = true; Bu.press(COMMODITY); inPress = false
        fire("COMMODITY_PRICE_UPDATED", 8000, 160000)
        check(Bu.busy(), "commodity confirmed on its quote")
        fire("AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED")
        check(Bu.busy(), "a drop does not clear a commodity confirm")
        fire("COMMODITY_PURCHASE_SUCCEEDED")
        check(not Bu.busy(), "its own answer does")
    else
        check(false, "commodity deal for the drop test")
    end
    searchResults[COMMODITY] = realC
    -- the pointer on a Buy button holds other searches; leaving it ends the hold
    local rows = U.rows()
    Dl.check(PC, true)
    tick(10)
    U.fillRow(rows[1], Dl.get(PC) or { id = PC, name = "Paced Charm", kind = "item", unit = 1, profit = 1,
        checkedAt = clock, auctions = { { u = 1 } } })
    rows[1].buy.scripts.OnEnter(rows[1].buy)
    check(A.held and A.held.tag == PC and A.held.untilT - clock == U.HOVER_HOLD, "on a Buy button: searches held for its deal")
    rows[1].buy.scripts.OnLeave(rows[1].buy)
    tick(1, 0) -- the next frame: the rows move again
    check(A.held == nil, "off the button: searches go again")
    -- Post next and Cancel next: the same, for their own checks
    ready = false
    local realOpen = A.open
    A.open = true
    S.postPress()
    check(U.statusText():find("answering a search", 1, true) and A.held and A.held.tag == "sell",
        "Post next with the AH busy: nothing sent, the next press goes")
    ready = true
    A.release()
    A.open = realOpen
    AHs.IsThrottledMessageSystemReady = realReady
    Dl.clear()
end

-- 0.2.60: the list's order (disenchant, vendor, resale; resales with their own sales first), the
-- mouse wheel past 8 rows, and a version priced like its item's other versions.
do
    local Dl, U, V = ns.Deals, ns.UI, ns.Value
    local function deal(id, reason, profit, soldN) return { id = id, reason = reason, profit = profit, soldN = soldN } end
    local l = { deal(1, "market", 900000), deal(2, "market", 100000, P.SOLD_MIN), deal(3, "vendor", 50000),
        deal(4, "disenchant", 10000), deal(5, "market", 200000, P.SOLD_MIN - 1), deal(6, "vendor", 90000),
        { id = 7, reason = "test", test = true, profit = 0 } }
    table.sort(l, Dl.before)
    local order = {}
    for i, d in ipairs(l) do order[i] = d.id end
    check(table.concat(order, ",") == "7,4,6,3,2,1,5",
        "test, disenchant, vendor, then resale: with its own sales first, then by profit: " .. table.concat(order, ","))
    -- more deals than rows: the wheel scrolls, the title says which are shown
    if not U.isShown() then fire("AUCTION_HOUSE_SHOW") end
    local real = Dl.list
    local fake = {}
    for i = 1, 13 do
        fake[i] = { id = 14000 + i, kind = "item", name = "Fake " .. i, unit = 100, profit = 1000 * (14 - i),
            reason = "vendor", checkedAt = clock, auctions = { { u = 100 } } }
    end
    Dl.list = fake
    U.refresh()
    local rows = U.rows()
    check(rows[1].deal == fake[1] and U.offset() == 0, "the list starts at the top")
    U.scroll(-1)
    check(rows[1].deal == fake[2] and rows[8].deal == fake[9], "wheel down: one deal further")
    U.scroll(-10)
    check(U.offset() == 5 and rows[8].deal == fake[13], "no further than the last deal")
    check(U.listHead(13, 5):find("6-13 of 13", 1, true) and U.listHead(8, 0) == "Item", "the title says which are shown")
    U.scroll(10)
    check(U.offset() == 0 and rows[1].deal == fake[1], "wheel up: back to the top")
    Dl.list = real
    U.refresh()
    -- a version priced like its item's other versions
    local CB = 14101
    items[CB] = { name = "Cluster Belt", vendor = 100, gearLevel = 25, classID = 4, quality = 2 }
    local function lk(sfx) return "|cff1eff00|Hitem:14101::::::::25|h[Cluster Belt " .. sfx .. "]|h|r" end
    local function hist(price, gone, goneDays)
        local h = {}
        for d = today - 5, today - 1 do
            h[d] = { p = { price }, s = { 0.1 }, sold = 20, secs = 7200 }
            if gone and d >= today - (goneDays or 5) then h[d].gp, h[d].gn = { gone }, { 2 } end
        end
        return h
    end
    local bandit = CB .. ":of the Bandit"
    local others = { ["of the Boar"] = 165000, ["of the Eagle"] = 170000, ["of the Whale"] = 179000, ["of the Owl"] = 880000 }
    for sfx, u in pairs(others) do
        ns.realm.items[CB .. ":" .. sfx] = hist(u)
        ns.realm.snap[CB .. ":" .. sfx] = { at = wall, level = u, sitU = u, sitC = 1, sitSince = wall }
    end
    local function setup(gone, goneDays)
        ns.realm.items[bandit] = hist(790000, gone, goneDays)
        ns.Data.clearCache(); V.clear(); Dl.clear()
    end
    searchResults[CB] = { item = { { 165000, 1, 9991, lk("of the Bandit") }, { 790000, 1, 9992, lk("of the Bandit") } } }
    local function recheck()
        local why
        clock = clock + 30
        Dl.check(CB, true, nil, function(_, w) why = w end)
        tick(10)
        return Dl.get(CB), why
    end
    setup()
    check(#V.versions(CB) == 5, "the item's versions are known")
    local n, lo, hi = Dl.cluster(CB, bandit, 165000)
    check(n == 3 and lo == 165000 and hi == 179000, "3 other versions within 10% (the Owl is not)")
    local fails0 = Dl.failWhy["priced like its other versions"] or 0
    local d, why = recheck()
    check(d == nil and tostring(why):find("listed like 3 other versions", 1, true),
        "priced like 3 other versions, no sales of its own: no resale deal: " .. tostring(why))
    check(Dl.failWhy["priced like its other versions"] == fails0 + 1, "misses: its own class")
    setup(760000)
    d = recheck()
    check(d and d.reason == "market" and d.market == 760000 and d.cluster and d.cluster.n == 3,
        "its own sales at 76g: a deal, valued at what it sold for")
    local ev = U.evidence(d)
    check(ev and ev:find("3 other versions listed at", 1, true), "the tooltip says why: " .. tostring(ev))
    setup(150000)
    check(recheck() == nil, "its own sales under the listing: no deal")
    setup(760000, 2)
    check(recheck() == nil, "4 of its own seen sold (under SOLD_MIN): no deal yet")
    -- sold for more than it is listed for: valued at the listings, never above them
    local realRows = searchResults[CB]
    searchResults[CB] = { item = { { 165000, 1, 9991, lk("of the Bandit") } } }
    setup(900000)
    d = recheck()
    check(d and d.market == 790000, "sold above its listings: valued at the listings: " .. tostring(d and d.market))
    searchResults[CB] = realRows
    -- two others near it: no cluster, judged by its listings as before
    ns.realm.snap[CB .. ":of the Whale"].sitU = 250000
    setup()
    d = recheck()
    check(d and d.cluster == nil and d.market and d.market >= 750000, "only 2 others near it: judged as before")
    ns.realm.snap[CB .. ":of the Whale"].sitU = 179000
    -- /snipe price says it
    ns.realm.snap[bandit] = { at = wall, level = 1, sitU = 165000, sitC = 1, sitSince = wall }
    local out = {}
    local realPrint = ns.print
    ns.print = function(t) out[#out + 1] = t end
    SlashCmdList.FOREVERSNIPER("price " .. lk("of the Bandit"))
    ns.print = realPrint
    local txt = table.concat(out, "\n")
    check(txt:find("3 other versions' cheapest within 10%", 1, true) and txt:find("needs 5 of its own", 1, true),
        "/snipe price: the other versions near it:\n" .. txt)
    -- a saved snapshot of the new form survives a load
    ns.realm.snap[bandit] = { at = wall, level = 200, levels = { 100, 2, 1 }, sellers = { "a", "b" }, totals = { 5 } }
    ns.realm.snap[bandit .. "x"] = { at = wall, level = 200, levels = { 100, 2, 1 }, sellers = { 7 }, totals = { 5 } }
    ns.Data.load(ns.db, today)
    check(ns.realm.snap[bandit].levels == nil and ns.realm.snap[bandit .. "x"].sellers == nil,
        "a saved snapshot with totals short or a seller not a name: its listings dropped")
    ns.realm.snap[bandit .. "x"] = nil
    local valid = { at = wall, level = 200, levels = { 100, 2, 1, 150, 1, 2 }, sellers = { "a", "" }, totals = { 5, 1 } }
    ns.realm.snap[bandit] = valid
    ns.Data.load(ns.db, today)
    local kept = ns.realm.snap[bandit]
    check(kept and kept.levels and #kept.levels == 6 and kept.sellers[2] == "" and kept.totals[1] == 5, "a good saved snapshot is kept")
    for sfx in pairs(others) do
        ns.realm.items[CB .. ":" .. sfx], ns.realm.snap[CB .. ":" .. sfx] = nil, nil
    end
    ns.realm.items[bandit], ns.realm.snap[bandit] = nil, nil
    ns.Data.clearCache(); V.clear(); Dl.clear()
end

-- 0.2.65: taint logging is turned off at every login and /reload
do
    local cv, sets, said = { taintLog = "1" }, 0, {}
    local realPrint = ns.print
    ns.print = function(t) said[#said + 1] = t end
    _G.GetCVar = function(k) return cv[k] end
    _G.SetCVar = function(k, v) cv[k] = v; sets = sets + 1 end
    ns.taintLogOff()
    check(cv.taintLog == "0" and sets == 1 and said[1]:find("taint logging was on (level 1): turned off", 1, true),
        "on at login: turned off, said once")
    ns.taintLogOff()
    check(sets == 1 and #said == 1, "already off: left alone, nothing said")
    cv.taintLog = "2"
    _G.SetCVar = function() error("blocked") end
    ns.taintLogOff()
    check(cv.taintLog == "2" and #said == 1, "a refused change: no claim it was turned off")
    _G.GetCVar, _G.SetCVar = nil, nil
    _G.C_CVar = { GetCVar = function(k) return cv[k] end, SetCVar = function(k, v) cv[k] = v end }
    ns.taintLogOff()
    check(cv.taintLog == "0" and #said == 2, "C_CVar used where the client has it")
    _G.GetCVar, _G.SetCVar, _G.C_CVar = nil, nil, nil
    ns.taintLogOff()
    check(#said == 2, "no CVar functions: nothing")
    ns.print = realPrint
    local core = assert(io.open("Core.lua")):read("*a")
    check(core:find("handlers.PLAYER_LOGIN = function()\n    ns.taintLogOff()", 1, true),
        "login (and /reload, which logs in again) turns it off first")
end

-- 0.2.61: a blocked call of the game's own UI is named as taint (with how to find its cause),
-- once per function; only our own AH calls say buying by key press doesn't work.
do
    local said = {}
    local realPrint = ns.print
    ns.print = function(t) said[#said + 1] = t end
    fire("ADDON_ACTION_BLOCKED", "ForeverSniper", "SetPreferredGamepadInteractTarget()")
    fire("ADDON_ACTION_BLOCKED", "ForeverSniper", "SetPreferredGamepadInteractTarget()")
    fire("ADDON_ACTION_BLOCKED", "OtherAddon", "PlaceBid()")
    check(#said == 1 and said[1]:find("blocked its own SetPreferredGamepadInteractTarget()", 1, true)
        and said[1]:find("taintLog 1", 1, true) and not said[1]:find("Buying by key press", 1, true),
        "the game's own function: taint, said once, how to find it; another addon's block ignored")
    check(ns.blockedSeen["SetPreferredGamepadInteractTarget()"] == 2, "each block counted")
    fire("ADDON_ACTION_BLOCKED", "ForeverSniper", "C_AuctionHouse.PlaceBid()")
    check(#said == 2 and said[2]:find("Buying by key press does not work", 1, true), "our own purchase call: said as before")
    local st = {}
    ns.status(function(x) st[#st + 1] = x end)
    check(table.concat(st, "\n"):find("blamed on this addon): C_AuctionHouse.PlaceBid() x1, SetPreferredGamepadInteractTarget() x2", 1, true),
        "the report lists the blocked calls")
    ns.print = realPrint
end

-- 0.2.69: a sound for each type of deal, picked in a window the bell beside the X opens.
do
    local N = ns.Sounds
    local played = {}
    local realPlay = PlaySound
    _G.PlaySound = function(id, ch) played[#played + 1] = { id, ch } end
    ns.db.sounds = {}
    check(N.choice("disenchant") == "raid" and N.choice("vendor") == "raid" and N.choice("market") == "raid",
        "every type starts with the raid warning (the one sound before)")
    -- the alert plays its type's sound
    ns.db.sounds.vendor, ns.db.sounds.disenchant = "coin", "none"
    ns.db.settings.sound = 1
    local realNotice = _G.RaidNotice_AddMessage
    ns.UI.alert({ id = 1, name = "x", profit = 1, reason = "vendor" })
    check(#played == 1 and played[1][1] == 120 and played[1][2] == "Master", "a vendor deal: its sound (coins)")
    ns.UI.alert({ id = 1, name = "x", profit = 1, reason = "disenchant" })
    check(#played == 1, "None: no sound")
    ns.db.sounds.market = "ping"
    ns.UI.alert({ id = 1, name = "x", profit = 1, reason = "market" })
    ns.UI.alert({ id = 1, name = "x", profit = 1, reason = "test" })
    check(#played == 3 and played[2][1] == 3175 and played[3][1] == 3175, "resale, and a test deal: Resale's sound")
    ns.db.sounds.market = nil
    ns.db.settings.sound = 0
    ns.UI.alert({ id = 1, name = "x", profit = 1, reason = "vendor" })
    check(#played == 3, "sound 0: none at all")
    ns.db.settings.sound = 1
    _G.SOUNDKIT = { LOOT_WINDOW_COIN_SOUND = 777 }
    check(N.forDeal("vendor") == 777 and played[#played][1] == 777, "the client's own SOUNDKIT id when it has one")
    _G.SOUNDKIT = nil
    check(N.play("nope") == nil and N.play("ping") == 3175, "an unknown sound plays nothing")
    -- 0.2.100: more sounds; every one a client sound, each key and sound once, None last
    local keys, ids, good = {}, {}, true
    for i, e in ipairs(N.LIST) do
        if keys[e[1]] or (e[1] ~= "none" and (type(e[3]) ~= "string" or type(e[4]) ~= "number" or ids[e[4]])) then
            good = false
        end
        keys[e[1]] = true
        if e[4] then ids[e[4]] = true end
    end
    check(good and #N.LIST >= 23 and N.LIST[#N.LIST][1] == "none" and N.play("boss") == 12197 and N.play("bgready") == 8459,
        "more sounds: each once, each a client sound, None last")
    ns.db.sounds = { market = "friend", vendor = "bogus" }
    N.clean(ns.db)
    check(ns.db.sounds.market == "friend" and ns.db.sounds.vendor == nil, "a new sound is kept when saved; an unknown one dropped")
    ns.db.sounds = { vendor = "coin", disenchant = "none" }
    -- the bell, left of the X, opens and closes the window
    local bell = N.bell
    check(bell and bell.scripts.OnClick and N.bellTexture == N.BELL, "the bell button, with the bell icon")
    check(not N.isShown(), "the window starts closed")
    bell.scripts.OnClick(bell)
    local win, list, pickers = N.frames()
    check(N.isShown() and win and pickers.disenchant and pickers.vendor and pickers.market, "the bell opens it: three types")
    local function listed()
        local keys, heads = 0, {}
        for i = 1, list.n or 0 do
            local b = list.items[i]
            if rawget(b, "key") then keys = keys + 1 else heads[#heads + 1] = b.label end
        end
        return keys, table.concat(heads, ",")
    end
    pickers.market.scripts.OnClick(pickers.market)
    local nk, heads = listed()
    check(nk == #N.LIST and #N.LIST >= 10 and heads == "|cff9aa3adGame|r", "a choice of sounds, None included; no addons: Game only")
    list:Hide()
    -- a picker opens the list; the current one shows yellow; a pick saves, plays and closes it
    local function textOf(b) return rawget(b, "_text") end
    for _, b in pairs(pickers) do b.SetText = function(self, t) rawset(self, "_text", t) end end
    for _, b in ipairs(list.items) do b.text.SetText = function(self, t) rawset(self, "_text", t) end end
    N.refresh()
    check(textOf(pickers.vendor) == "Coins" and textOf(pickers.disenchant) == "None" and textOf(pickers.market) == "Raid warning",
        "each picker names its sound")
    pickers.market.scripts.OnClick(pickers.market)
    check(list:IsShown() and list.kind == "market", "a picker opens the list")
    local raidItem, alarmItem
    for _, b in ipairs(list.items) do
        if b.key == "raid" then raidItem = b end
        if b.key == "alarm" then alarmItem = b end
    end
    check(raidItem.label == "|cffffd100Raid warning|r" and alarmItem.label == "|cffffffffAlarm clock|r",
        "the current sound marked")
    local n0 = #played
    alarmItem.scripts.OnClick(alarmItem)
    check(ns.db.sounds.market == "alarm" and not list:IsShown() and #played == n0 + 1 and played[#played][1] == 12889
        and textOf(pickers.market) == "Alarm clock", "picked: saved, played once, list closed, picker updated")
    pickers.vendor.scripts.OnClick(pickers.vendor)
    pickers.vendor.scripts.OnClick(pickers.vendor)
    check(not list:IsShown(), "the same picker again closes the list")
    pickers.vendor.scripts.OnClick(pickers.vendor)
    pickers.market.scripts.OnClick(pickers.market)
    check(list:IsShown() and list.kind == "market", "another picker moves the list")
    -- 0.2.70: a play button beside each picker plays its type's sound, the choice unchanged
    local _, _, _, players = N.frames()
    local pv = players.vendor
    check(players.disenchant and players.market and pv and pv.normalTexture == N.PLAY and pv.pushedTexture == N.PLAY_DOWN,
        "a play button per type, with the play icon")
    list:Hide()
    local n1 = #played
    pv.scripts.OnClick(pv)
    check(#played == n1 + 1 and played[#played][1] == 120 and ns.db.sounds.vendor == "coin", "play: Vendor's sound (coins), still picked")
    players.market.scripts.OnClick(players.market)
    check(#played == n1 + 2 and played[#played][1] == 12889 and ns.db.sounds.market == "alarm", "play: Resale's own sound")
    players.disenchant.scripts.OnClick(players.disenchant)
    check(#played == n1 + 2, "play with None picked: silent")
    local tipText
    local realTip = _G.GameTooltip
    _G.GameTooltip = setmetatable({ SetText = function(_, t) tipText = t end, Hide = function() tipText = "hidden" end },
        { __index = function() return function() end end })
    pv.scripts.OnEnter(pv)
    check(tipText == "Play Vendor's sound", "play button tooltip: " .. tostring(tipText))
    pv.scripts.OnLeave(pv)
    check(tipText == "hidden", "and it goes")
    _G.GameTooltip = realTip
    N.set("market", "bogus")
    N.set("bogus", "coin")
    check(ns.db.sounds.market == "alarm" and ns.db.sounds.bogus == nil, "only known types and sounds are saved")
    -- closing: the bell again, the window's own hide (its X) closes the list, the AH closing
    bell.scripts.OnClick(bell)
    check(not N.isShown(), "the bell again closes it")
    win.scripts.OnHide(win)
    check(not list:IsShown(), "hidden: its list goes too")
    bell.scripts.OnClick(bell)
    fire("AUCTION_HOUSE_CLOSED")
    check(not N.isShown(), "the AH closing closes it")
    fire("AUCTION_HOUSE_SHOW")
    check(not N.isShown(), "it stays closed when the AH opens again")
    bell.scripts.OnClick(bell)
    local mainF
    for _, f in ipairs(frames) do
        if rawget(f, "hooks") and f.hooks.OnHide then mainF = f end
    end
    mainF.hooks.OnHide(mainF)
    check(not N.isShown(), "the sniper window closing (its X) closes it")
    local esc = false
    for _, name in ipairs(UISpecialFrames) do esc = esc or name == "ForeverSniperSounds" end
    check(esc, "Escape closes it")
    -- saved: its spot and the sounds survive a reload; bad entries dropped
    win.GetPoint = function() return "TOPLEFT", UIParent, "TOPLEFT", 40, -50 end
    win.scripts.OnDragStop(win)
    local sw = ns.db.windows.sounds
    check(sw and sw[1] == "TOPLEFT" and sw[3] == 40 and sw[4] == -50, "a drag saves its spot")
    local db = ns.Data.load({ version = 1, windows = { sounds = { "TOPLEFT", "TOPLEFT", 40, -50 } },
        sounds = { vendor = "coin", market = "alarm", disenchant = "nosuch", other = "coin" } }, 100)
    check(db.windows.sounds and db.windows.sounds[3] == 40 and db.sounds.vendor == "coin" and db.sounds.market == "alarm"
        and db.sounds.disenchant == nil and db.sounds.other == nil, "spot and sounds kept on load; unknown ones dropped")
    check(type(ns.Data.load({ version = 1, sounds = "x" }, 100).sounds) == "table", "a bad sounds table reset")
    -- a client without the bell icon: a speaker instead
    _G.GetFileIDFromPath = function(path) return path ~= N.BELL and 1 or nil end
    N.addBell(frameStub())
    check(N.bellTexture == N.BELL_FALLBACK, "no bell icon in the client: the speaker icon")
    _G.GetFileIDFromPath = function() return 1 end
    N.addBell(frameStub())
    check(N.bellTexture == N.BELL, "the bell icon when the client has it")
    _G.GetFileIDFromPath = nil
    _G.PlaySound, _G.RaidNotice_AddMessage = realPlay, realNotice
end

-- 0.2.70: a deal missed because the AH was answering a search when the player pressed. A new deal
-- holds other searches (dealHold), so the press it asks for finds the AH free; a press that still
-- finds it busy says about how long, and says when it is free.
do
    local Dl, Bu, A, U = ns.Deals, ns.Buy, ns.AH, ns.UI
    local AHs = C_AuctionHouse
    local realReady = AHs.IsThrottledMessageSystemReady
    local ready = true
    AHs.IsThrottledMessageSystemReady = function() return ready end
    local DH, OT2, OT3 = 13911, 13912, 13913
    items[DH] = { name = "Held Charm", vendor = 300000, classID = 15, quality = 1 }
    items[OT2] = { name = "Waiting Charm", vendor = 300000, classID = 15, quality = 1 }
    items[OT3] = { name = "Third Charm", vendor = 300000, classID = 15, quality = 1 }
    searchResults[DH] = { item = { { 100000, 1, 9971 } } }
    searchResults[OT2] = { item = { { 100000, 1, 9972 } } }
    searchResults[OT3] = { item = { { 100000, 1, 9973 } } }
    local function sentFor(id)
        local n = 0
        for _, c in ipairs(callsNamed("SendSearchQuery")) do
            if c.args[1] and c.args[1].itemID == id then n = n + 1 end
        end
        return n
    end
    local s = ns.db.settings
    s.dealHold = 8
    Dl.clear()
    clock = clock + 30
    Dl.check(DH, true)
    tick(5)
    check(Dl.get(DH) ~= nil and A.dealHeld[DH] and near(A.dealHeld[DH] - clock, 8, 0.6), "a new deal holds searches dealHold s")
    -- held: another check waits; the deal's own re-check, a Post next check and a press probe go
    local o0, d0 = sentFor(OT2), sentFor(DH)
    Dl.check(OT2, true)
    Dl.check(DH, false)
    tick(5)
    check(sentFor(DH) == d0 + 1 and sentFor(OT2) == o0, "deal held: its own re-check goes, another check waits")
    local sold, probed
    A.request({ key = A.plainKey(OT3), purpose = "post check", tag = "sell", cb = function(res) sold = res ~= nil end })
    tick(5)
    check(sold and sentFor(OT2) == o0, "a Post next check (the player's press) goes through a deal hold")
    A.request({ key = A.plainKey(OT3), purpose = "press probe", cb = function(res) probed = res ~= nil end })
    tick(5)
    check(probed and sentFor(OT2) == o0, "a press probe goes through a deal hold")
    -- leaving a Buy button (A.release) does not end it
    A.hold(DH, 10)
    A.release()
    tick(5)
    check(sentFor(OT2) == o0 and A.dealHeld[DH], "leaving a Buy button keeps the deal hold")
    -- it runs out by itself
    clock = clock + 8
    tick(5)
    check(sentFor(OT2) == o0 + 1 and A.dealHeld[DH] == nil and A.dealHeld[OT2],
        "the deal hold runs out: the other check goes (a deal too: held in turn)")
    -- a deal that is gone ends its hold at once
    Dl.clear()
    Dl.check(DH, true)
    tick(5)
    check(A.dealHeld[DH], "held again for a new deal")
    o0 = sentFor(OT2)
    Dl.done(DH)
    Dl.check(OT2, true)
    tick(5)
    check(sentFor(OT2) == o0 + 1 and A.dealHeld[DH] == nil, "the deal gone (bought): its hold ends at once")
    -- closing the AH ends every hold
    Dl.clear()
    Dl.check(DH, true)
    tick(5)
    local realOpen = A.open
    A.close()
    check(next(A.dealHeld) == nil, "AH closed: no deal hold left")
    A.open = realOpen
    -- dealHold 0: no hold
    s.dealHold = 0
    Dl.clear()
    Dl.check(DH, true)
    tick(5)
    check(Dl.get(DH) ~= nil and next(A.dealHeld) == nil, "dealHold 0: a new deal holds nothing")
    -- a press with a search out: nothing sent, about how long said, and said again when free
    clock = clock + 30
    Dl.check(DH, true)
    tick(5)
    check(A.eta() == nil, "no search out: no wait to tell")
    local answered
    A.request({ key = A.plainKey(OT3), purpose = "test", cb = function(res) answered = res ~= nil end })
    A.step()
    check(A.busy(), "a search out")
    local avg = A.stats.totalWait / A.stats.answered
    clock = clock + avg / 2
    check(near(A.eta(), avg / 2, 0.001), "the wait left: the average answer less the time out")
    clock = clock + avg
    check(A.eta() == 0, "never a negative wait")
    clock = clock - avg
    ready = false
    local b0 = #callsNamed("PlaceBid")
    inPress = true; Bu.press(DH); inPress = false
    check(#callsNamed("PlaceBid") == b0 and U.statusText():find(("answering a search (about %.1fs): press again when it says free")
        :format(avg / 2), 1, true), "AH busy: about how long it takes: " .. U.statusText())
    tick(1)
    check(A.onFree and not U.statusText():find("free:", 1, true), "not free while the throttle says no")
    ready = true
    tick(10)
    check(answered and U.statusText():find("the auction house is free: press now to buy Held Charm", 1, true)
        and A.onFree == nil, "free: the player is told to press now")
    inPress = true; Bu.press(DH); inPress = false
    check(#callsNamed("PlaceBid") == b0 + 1, "and that press buys")
    tick(30)
    -- told nothing when the deal went meanwhile
    Dl.clear()
    clock = clock + 30
    Dl.check(DH, true)
    tick(5)
    A.request({ key = A.plainKey(OT3), purpose = "test", cb = function() end })
    A.step()
    ready = false
    local realEta = A.eta
    A.eta = function() return nil end
    inPress = true; Bu.press(DH); inPress = false
    A.eta = realEta
    check(U.statusText():find("answering a search: press again", 1, true), "no search timing: no estimate said")
    Dl.done(DH)
    ns.UI.status("other news")
    ready = true
    local realPrint, errs = ns.print, 0
    ns.print = function(t) if tostring(t):find("^error") then errs = errs + 1 end end
    tick(1)
    ns.print = realPrint
    check(U.statusText() == "other news" and A.onFree == nil and errs == 0, "the deal gone meanwhile: nothing said")
    tick(10)
    AHs.IsThrottledMessageSystemReady = realReady
    s.dealHold = 0
    Dl.clear()
end

-- 0.2.72: the game's AH window lists the player's own browse results: a browse of ours would
-- replace them, and a click on one of their rows then errors in the game's code (itemKeyInfo nil).
do
    local A = ns.AH
    local realOpen, realFrame, realRunning = A.open, _G.AuctionHouseFrame, ns.running
    A.open, ns.running = true, false
    local over = false
    _G.AuctionHouseFrame = { IsShown = function() return true end, IsMouseOver = function() return over end }
    local function sent(name, str)
        local n = 0
        for _, c in ipairs(callsNamed(name)) do
            if name ~= "SendBrowseQuery" or c.args[1].searchString == str then n = n + 1 end
        end
        return n
    end
    tick(50) -- whatever was queued goes first
    A.playerBrowse = false
    -- a search of the player's own (not a browse) does not mark it
    C_AuctionHouse.SendSearchQuery(A.plainKey(13136), {}, true)
    check(not A.playerBrowse, "the player's item search: their browse list not marked")
    C_AuctionHouse.SendBrowseQuery({ searchString = "Lil Timmy" })
    check(A.playerBrowse and A.playerBrowsing(), "the player's own browse: their results on show")
    A.pauseUntil = 0 -- past the 10 s quiet, to see the browse hold alone
    local b0, k0, l0 = sent("SendBrowseQuery", "zz72"), #callsNamed("SendSearchQuery"), sent("SendBrowseQuery", "zz72 name")
    A.request({ all = true, purpose = "test", round = "t72", seen = 0, filters = {}, cb = function() end })
    A.request({ browse = "zz72 name", id = 13136, purpose = "name lookup", cb = function() end })
    A.request({ key = A.plainKey(COMMODITY), purpose = "test", cb = function() end })
    tick(10)
    check(#callsNamed("SendSearchQuery") == k0 + 1 and not A.busy(),
        "a deal check's key search still goes")
    check(A.pending() == 2 and sent("SendBrowseQuery", "zz72 name") == l0, "our browse and name lookup wait")
    -- the pointer on the window keeps their results: still held 55 s on
    over = true
    clock = clock + 50
    tick(1)
    over = false
    clock = clock + 5
    tick(5)
    check(A.pending() == 2 and A.playerBrowsing(), "used within the last 10 s: still held")
    -- 10 s without the player: ours go, and the window lists ours from then on
    clock = clock + A.BROWSE_KEEP
    tick(10)
    check(A.pending() == 0 and not A.playerBrowse and sent("SendBrowseQuery", "zz72 name") == l0 + 1,
        "10 s unused: our browses go; the window now lists ours")
    -- the AH closing clears it
    C_AuctionHouse.SendBrowseQuery({ searchString = "again" })
    check(A.playerBrowse, "marked again")
    A.close()
    check(not A.playerBrowse, "the AH closed: no player list on show")
    A.open, ns.running, _G.AuctionHouseFrame = realOpen, realRunning, realFrame
    A.pauseUntil = 0
end

-- 0.2.73: memory. Days two or more days old close into one flat list per item (a string in the
-- saved file); the market value is the same from either form. Browse pages read only added rows.
do
    local P, D, A = ns.Pricing, ns.Data, ns.AH
    local T = 20400
    math.randomseed(73)
    local function randDays()
        local days = {}
        for d = T - 16, T do
            if math.random() < 0.8 then
                local e = { p = {}, s = {} }
                for i = 1, math.random(0, 5) do
                    e.p[i] = math.random(100, 5000) * (math.random() < 0.2 and 1.5 or 1)
                    e.s[i] = math.random(0, 1000) / 997
                end
                if math.random() < 0.6 then
                    e.sold, e.secs = math.random(0, 9), math.random() < 0.1 and 0 or math.random(600, 30000)
                    e.flips = math.random() < 0.4 and math.random(1, 3) or nil
                end
                if math.random() < 0.5 then
                    e.gp, e.gn = {}, {}
                    for i = 1, math.random(1, 4) do
                        e.gp[i], e.gn[i] = math.random(100, 6000) + 0.5 * math.random(0, 1), math.random(1, 5)
                    end
                end
                if #e.p > 0 or e.secs or e.gp then
                    days[d] = e
                end
            end
        end
        return days
    end
    local function copy(t)
        if type(t) ~= "table" then return t end
        local o = {}
        for k, v in pairs(t) do o[k] = copy(v) end
        return o
    end
    local function same(a, b)
        if a == nil or b == nil then return a == b end
        for k, v in pairs(a) do if b[k] ~= v then return false, k end end
        for k, v in pairs(b) do if a[k] ~= v then return false, k end end
        return true
    end
    local allSame, tried, closedSome, why = true, 0, 0, nil
    for _ = 1, 300 do
        local days = randDays()
        local m0 = P.marketValue(days, T)
        local c1 = copy(days)
        D.compact(c1, T)
        for d in pairs(c1) do
            if d ~= "c" and T - d >= P.CLOSE_AGE then allSame, why = false, "an old day left whole" end
        end
        if c1.c then closedSome = closedSome + 1 end
        local m1 = P.marketValue(c1, T)
        local c2 = copy(c1)
        c2.c = c1.c and P.packClosed(c1.c)
        local m2 = P.marketValue(c2, T)
        local ok1, k1 = same(m0, m1)
        local ok2, k2 = same(m0, m2)
        if not (ok1 and ok2) then allSame, why = false, tostring(k1 or k2) end
        -- a packed list closed further as text: the same as closing the list
        local c3, c4 = copy(c1), copy(c1)
        c3.c = c1.c and P.packClosed(c1.c)
        c3[T + 1], c4[T + 1] = { p = { 77 }, s = { 0.5 } }, { p = { 77 }, s = { 0.5 } }
        D.compact(c3, T + 6)
        D.compact(c4, T + 6)
        if (c3.c == nil) ~= (c4.c == nil) or (c3.c and (type(c3.c) ~= "string" or P.packClosed(c4.c) ~= c3.c)) then
            allSame, why = false, "packed text"
        end
        if not same(P.marketValue(c3, T + 6), P.marketValue(c4, T + 6)) then allSame, why = false, "packed path" end
        -- days later: the closed records age like whole days
        local m3, m4 = P.marketValue(days, T + 5), P.marketValue(c1, T + 5)
        if not same(m3, m4) then allSame, why = false, "5 days on" end
        tried = tried + 1
    end
    check(allSame and closedSome > 200, ("closed days give the same market value (%d histories, %d with closed days): %s")
        :format(tried, closedSome, tostring(why)))
    -- the layout: today and yesterday whole; older closed in order; out of the window gone
    local days = { [T] = { p = { 10 }, s = { 0.5 } }, [T - 1] = { p = { 11 }, s = { 0.5 } },
        [T - 3] = { p = { 30, 10, 20 }, s = { 0.2, 0.4, 0.3 }, sold = 4, secs = 7200, flips = 1, gp = { 25 }, gn = { 2 } },
        [T - 2] = { p = {}, s = {}, sold = 1, secs = 0 }, [T - 14] = { p = { 99 }, s = { 1 } } }
    D.compact(days, T)
    local c = days.c
    check(days[T] and days[T - 1] and not days[T - 2] and not days[T - 3] and not days[T - 14],
        "today and yesterday whole; older closed; out of the window gone")
    check(c and #c == 8 + 10 and c[1] == T - 3 and c[2] == 20 and c[3] == 0.3 and c[4] == 3 and c[5] == 4 and c[6] == 7200
        and c[7] == 1 and c[8] == 1 and c[9] == 25 and c[10] == 2 and c[11] == T - 2 and c[14] == 0 and c[15] == 1
        and c[16] == 0 and c[17] == 0 and c[18] == 0, "closed records: oldest first, the fields the value reads")
    local m = P.marketValue(days, T)
    check(m.lastDay == T and m.lastMed == 10 and m.days == 3 and m.sold == 5 and m.watched == 7200 and m.flips == 1,
        "value from closed and whole days; a day with sales and no scans counts its sales only")
    -- the oldest record leaves the window: only it goes
    local kept = c
    D.compact(days, T + 11)
    check(days.c and days.c[1] == T - 2 and days.c[9] == T - 1 and days.c[17] == T and #days.c == 24 and not days[T]
        and days.c ~= kept,
        "the oldest record out of the window goes; the rest close in turn")
    D.compact(days, T + 40)
    check(next(days) == nil, "all out of the window: nothing left")
    -- packed: read only when needed; the string kept while the list is unchanged
    local d2 = { [T] = { p = { 5 }, s = { 1 } }, [T - 4] = { p = { 7 }, s = { 1 } } }
    D.compact(d2, T)
    local str = P.packClosed(d2.c)
    check(str == ("%d,7,1,1,0,-1,0,0"):format(T - 4), "packed: plain numbers: " .. str)
    local d3 = { [T] = { p = { 5 }, s = { 1 } }, c = str }
    D.compact(d3, T)
    check(d3.c == str, "nothing to close or drop: the string is not read")
    local list = P.closed(d3)
    check(type(list) == "table" and d3.c == list and P.packClosed(list) == str and P.packedOf[list] == str,
        "read on first use; unchanged, it packs back to the very same string")
    d3[T - 2] = { p = { 8 }, s = { 1 } }
    D.compact(d3, T)
    check(P.packedOf[d3.c] == nil and P.packClosed(d3.c) ~= str, "changed: packed anew")
    check(P.packClosed({ 1, 0.1 + 0.2 }) == "1,0.30000000000000004" and P.unpackClosed("x,1") == nil
        and P.unpackClosed("5,1,0.5,1,0,-1,0,1,10") == nil and P.unpackClosed("5,1,0.5,1,0,-1,0,1,10,2")[10] == 2
        and P.unpackClosed("5,1,2,1,0,-1,0,0") == nil, "exact numbers; malformed strings read as nothing")
    check(P.unpackClosed("5,1,0.5,1,0,-1,0,-4") == nil and P.unpackClosed("5,1,0.5,1,0,-1,0,0.5,10") == nil and P.unpackClosed("5,1,0.5,1,0,-1,0,1,-10,2") == nil and P.unpackClosed("5,1,0.5,1,0,-1,0,1,10,0") == nil
        and P.unpackClosed("5,1,0.5,1,0,-1,0,1,10,2,6") == nil and P.validClosed({ 5, 1, 0.5 }) == false,
        "a bad sold price, units, or a short record: malformed")
    local cached = P.unpackClosed("5,1,0.5,1,0,-1,0,0")
    P.packedOf[cached] = "kept"
    check(P.packClosed(cached) == "kept", "an unchanged list is not written anew (its string kept)")
    local bad = { c = "5,1,2", [T] = { p = { 1 }, s = { 1 } } }
    check(P.closed(bad) == nil and bad.c == nil and P.marketValue(bad, T).days == 1, "a malformed saved list is dropped")
    -- the saved file: packed at logout, read back the same at login
    ns.realm.items[777001] = { [T] = { p = { 50 }, s = { 0.5 } }, [T - 5] = { p = { 40 }, s = { 0.5 }, sold = 2, secs = 3600 } }
    D.compact(ns.realm.items[777001], T)
    local mBefore = P.marketValue(ns.realm.items[777001], T)
    fire("PLAYER_LOGOUT")
    check(type(ns.realm.items[777001].c) == "string", "logout: closed days saved as one string")
    ns.realm.items[777009] = { [T] = { p = { 1 }, s = { 1 } }, c = {} }
    fire("PLAYER_LOGOUT")
    check(ns.realm.items[777009].c == nil, "logout: an empty list is not saved")
    ns.realm.items[777009] = nil
    local raw = { version = 1, realms = { R = { items = { [777001] = ns.realm.items[777001], ["9:x"] = { c = { 1, 2 } } } } } }
    local db = D.load(raw, T)
    local back = db.realms.R.items[777001]
    check(back and type(back.c) == "string" and same(P.marketValue(back, T), mBefore) and db.realms.R.items["9:x"] == nil,
        "login: read back the same; a malformed list dropped")
    check(P.cleanDays({ c = {}, [T] = { p = { 1 }, s = { 1 } } }, T).c ~= nil
        and select(2, P.cleanDays({ c = 5, [T] = { p = { 1 }, s = { 1 } } }, T)) == 1, "cleanDays keeps a closed list, drops a bad one")
    -- days from before 0.2.73 close at login
    local raw2 = { version = 1, realms = { R = { items = { [777002] = { [T] = { p = { 9 }, s = { 1 } }, [T - 6] = { p = { 8 }, s = { 1 } } } } } } }
    local db2 = D.load(raw2, T)
    local it2 = db2.realms.R.items[777002]
    check(it2 and it2[T - 6] and it2.c == nil, "a login closes nothing (no extra work)")
    D.prune(db2.realms.R, T)
    check(it2[T] and not it2[T - 6] and type(it2.c) == "table" and it2.c[1] == T - 6, "the days before 0.2.73 close after a full scan")
    local it3 = { [T - 1] = { p = { 3 }, s = { 1 } }, c = ("%d,7,1,1,0,-1,0,0"):format(T - 20) .. "," .. ("%d,8,1,1,0,-1,0,1,9,2"):format(T - 14)
        .. "," .. ("%d,6,1,1,0,-1,0,0"):format(T - 5) }
    it3[T - 15] = { p = { 1 }, s = { 1 } } -- out of the window: goes, not closed
    D.record({ items = { x = it3 } }, "x", 4, 1, T + 1)
    check(it3.c == ("%d,6,1,1,0,-1,0,0,%d,3,1,1,0,-1,0,0"):format(T - 5, T - 1) and it3[T + 1] and not it3[T - 1],
        "a day's first price: a packed list trimmed and added to as text, never read: " .. tostring(it3.c))
    ns.realm.items[777001] = nil
    -- the material price's newest day, closed or whole
    local mc = P.marketValue({ c = { T - 3, 70, 0.5, 2, 0, -1, 0, 0 } }, T)
    check(mc.lastMed == 70 and mc.lastDay == T - 3, "the newest day's median from a closed record")
    -- /snipe price lists closed days too
    ns.realm.items[777003] = { [T] = { p = { 50 }, s = { 0.5 } }, [T - 20] = { p = { 33 }, s = { 0.5 } },
        c = { T - 4, 40, 0.5, 3, 2, 3600, 0, 0 } }
    local realToday = D.today
    D.today = function() return T end
    D.clearCache()
    local printed = {}
    local realPrint = ns.print
    ns.print = function(t) printed[#printed + 1] = t end
    SlashCmdList.FOREVERSNIPER("price 777003")
    ns.print = realPrint
    D.today = realToday
    local txt = table.concat(printed, "\n")
    check(txt:find(date("!%Y-%m-%d", (T - 4) * 86400) .. ": 40c, 3 scans; 2 gone in 1.0 h watched", 1, true)
        and txt:find(date("!%Y-%m-%d", T * 86400) .. ": 50c, 1 scans", 1, true)
        and not txt:find(date("!%Y-%m-%d", (T - 20) * 86400), 1, true), "/snipe price lists closed days, 14 at most: " .. txt)
    ns.realm.items[777003] = nil
    D.clearCache()
    -- /snipe mem
    printed = {}
    ns.print = function(t) printed[#printed + 1] = t end
    ns.realm.items[777004] = { c = "1,2,0.5,1,0,-1,0,0" }
    ns.realm.items[777005] = { [T] = { p = { 1 }, s = { 1 } }, c = { 1, 2, 0.5, 1, 0, -1, 0, 1, 5, 1, 2, 3, 0.5, 1, 0, -1, 0, 0 } }
    SlashCmdList.FOREVERSNIPER("mem")
    ns.print = realPrint
    txt = table.concat(printed, "\n")
    local closedN, packedN = txt:match("(%d+) closed days, (%d+) items' closed days not read yet")
    check(txt:find("after a full collect", 1, true) and tonumber(closedN or 0) >= 2 and tonumber(packedN or 0) >= 1
        and txt:find("browse pages read: %d+ from the game's added rows"), "/snipe mem: " .. txt)
    ns.realm.items[777004], ns.realm.items[777005] = nil, nil
end

-- 0.2.73: the census is built in gear rounds only, with a set only for an item listed under
-- more than one level or suffix
do
    local Br = ns.Browse
    check(Br.newCensus("goods") == nil and Br.newCensus("vendor") == nil and type(Br.newCensus("greenHigh")) == "table"
        and type(Br.newCensus("rare")) == "table", "a census for gear rounds only")
    Br.noteCensus({ kind = "goods" }, 1, { itemID = 1 }) -- no census: nothing (no error)
    local r = { kind = "greenHigh", census = {} }
    Br.noteCensus(r, 5, { itemID = 5, itemLevel = 40, itemSuffix = 0 })
    Br.noteCensus(r, 5, { itemID = 5, itemLevel = 40, itemSuffix = 0 })
    Br.noteCensus(r, 6, { itemID = 6, itemLevel = 40, itemSuffix = 7 })
    Br.noteCensus(r, 6, { itemID = 6, itemLevel = 41, itemSuffix = 8 })
    Br.noteCensus(r, 6, { itemID = 6, itemLevel = 42, itemSuffix = 8 })
    local a, b = r.census[5], r.census[6]
    check(a.rows == 2 and a.lv == 40 and a.levels == nil and a.suffixes == nil and a.green, "one level and suffix: no sets")
    check(b.rows == 3 and b.levels[40] and b.levels[41] and b.levels[42] and b.suffixes[7] and b.suffixes[8],
        "a second level or suffix: a set of all seen")
    local realBy = Br.censusBy
    Br.censusBy = { greenHigh = { rows = r.census, total = 5, pages = 1, secs = 1, at = 0 } }
    local cen = {}
    Br.censusReport(function(m) cen[#cen + 1] = m end)
    Br.censusBy = realBy
    local ctext = table.concat(cen, "\n")
    check(ctext:find("1 of 2 items listed with several random suffixes, 1 with several item levels", 1, true)
        and ctext:find("40/41/42", 1, true), "census report reads both forms: " .. ctext)
end

-- 0.2.73: a browse round's next page reads only the rows the game added (the whole list is copied
-- once, for the first page); a client without them copies it as before.
do
    local A = ns.AH
    local realOpen, realRunning = A.open, ns.running
    A.open, ns.running = true, false
    A.pauseUntil, A.playerBrowse = 0, false
    tick(50)
    local function round(id)
        local got = {}
        local function page(res)
            if not res then return end
            for _, r in ipairs(res.new) do got[#got + 1] = r.itemKey.itemID end
            got.total = res.total
            if not res.full then
                A.request({ more = true, purpose = "test", round = id, seen = res.total, cb = page }, true)
            end
        end
        A.request({ all = true, purpose = "test", round = id, seen = 0, filters = {}, cb = page })
        tick(40)
        return got
    end
    local realAll, realHonour = browseAll, honourFilters
    browseAll, honourFilters = {}, false
    for i = 1, 7 do browseAll[i] = { itemKey = { itemID = 773000 + i, itemLevel = 0, itemSuffix = 0 }, minPrice = 100 } end
    local r0, w0, a0 = browseReads, A.pageReads.whole, A.pageReads.added
    local got = round("r73")
    local n = #browseList()
    check(#got == n and n >= 5 and got.total == n, "every row read once, the count kept: " .. #got .. " of " .. n)
    check(browseReads == r0 + 1 and A.pageReads.whole == w0 + 1 and A.pageReads.added == a0 + math.ceil(n / 2) - 1,
        "the whole list copied once (first page); later pages from the added rows")
    local seenIds = {}
    for _, id in ipairs(got) do seenIds[id] = (seenIds[id] or 0) + 1 end
    local dup = false
    for _, k in pairs(seenIds) do if k > 1 then dup = true end end
    check(not dup, "no row read twice")
    addedArgs = false
    r0 = browseReads
    got = round("r73b")
    check(#got == n and browseReads == r0 + math.ceil(n / 2), "no added rows: each page copies the list, as before")
    addedArgs = true
    browseAll, honourFilters = realAll, realHonour
    A.open, ns.running = realOpen, realRunning
end

-- 0.2.74: the sell bar's texts are cut off when long: the whole text in a tooltip, from the button
-- or the text; Cancel next's text runs to the window's right edge
do
    local W, S = ns.LedgerWindow, ns.Sell
    local own, saved, realCancel = S.owned(), {}, S.cancel
    S.cancel = nil
    for k, v in pairs(own) do saved[k] = v; own[k] = nil end
    own.a = true
    check(S.cancelText():find("nothing to cancel (1 post watched)", 1, true), "shorter wording, one: " .. S.cancelText())
    own.b = true
    check(S.cancelText():find("nothing to cancel (2 posts watched)", 1, true), "and more: " .. S.cancelText())
    own.a, own.b = nil, nil
    for k, v in pairs(saved) do own[k] = v end
    S.cancel = realCancel
    if W and W.cancelHit then
        local said, shown = {}, nil
        local realTip = _G.GameTooltip
        _G.GameTooltip = setmetatable({ SetText = function(_, t) said[#said + 1] = t end,
            AddLine = function(_, t, _, _, _, wrap) said[#said + 1] = t; said.wrap = wrap end,
            Show = function() shown = true end, Hide = function() shown = false end },
            { __index = function() return function() end end })
        local long = "Thorium Bar: undercut to 1g 23s 45c, repost 1g 23s 44c gains 12s 34c and more words"
        W.cancelLabel.GetText = function() return long end
        W.cancelHit.scripts.OnEnter(W.cancelHit)
        check(said[1] == "Cancel next" and said[2] == long and said.wrap and shown, "the text's tooltip: the whole text, wrapped")
        W.cancelHit.scripts.OnLeave(W.cancelHit)
        check(shown == false, "and it goes")
        said = {}
        W.postLabel.GetText = function() return "a post" end
        W.postButton.scripts.OnEnter(W.postButton)
        check(said[1] == "Post next" and said[2] == "a post" and ns.AH.held and ns.AH.held.tag == "sell",
            "the button's tooltip too, and searches still held for the press")
        W.postButton.scripts.OnLeave(W.postButton)
        check(shown == false and ns.AH.held == nil, "off the button: tooltip gone, hold ended")
        _G.GameTooltip = realTip
    else
        check(false, "sell bar frames reachable")
    end
end

-- 0.2.83: the game's coin icons for amounts; the new windows' parts
do
    local G, S, C = ns.COIN.g, ns.COIN.s, ns.COIN.c
    check(ns.coins(120500) == "12" .. G .. " 05" .. S and ns.coins(340) == "3" .. S .. " 40" .. C and ns.coins(75) == "75" .. C
        and ns.coins(-50000) == "-5" .. G .. " 00" .. S, "amounts with the coin icons")
    check(ns.coinify("round 40/60 10000 items 161s, answer 20s, 3h 05m") == "round 40/60 10000 items 161s, answer 20s, 3h 05m",
        "seconds, minutes and counts stay as they are")
    check(ns.coinify("Rank 12cm, x12c, 1g 00sec") == "Rank 12cm, x12c, 1g 00sec", "only whole amounts: not inside words")
    check(ns.coinify("|cff40ff40+22g 00s|r (5 for 20s 00c)") == "|cff40ff40+22" .. G .. " 00" .. S .. "|r (5 for 20" .. S .. " 00" .. C .. ")",
        "amounts in colour codes and brackets")
    check(ns.coinify("|cffc080ff7g 94s|r |cffffd1003s 05c|r|cff00000075c|r") == "|cffc080ff7" .. G .. " 94" .. S .. "|r |cffffd1003"
        .. S .. " 05" .. C .. "|r|cff00000075" .. C .. "|r", "an amount right after a colour code")
    check(ns.itemIcon(nil) == nil, "no item: no icon")
    local realII = _G.GetItemInfoInstant
    _G.GetItemInfoInstant = function(id) return id, "Armor", "Mail", "", 135000 + id end
    check(ns.itemIcon(5) == 135005, "the icon from the item data the client holds")
    C_Item.GetItemIconByID = function(id) return id == 7 and 777 or nil end
    check(ns.itemIcon(7) == 777 and ns.itemIcon(5) == 135005, "the newer call first, the older when it has none")
    C_Item.GetItemIconByID, _G.GetItemInfoInstant = nil, realII
    local link = "|cff1eff00|Hitem:14200::::::::40|h[Helm 2c]|h|r"
    check(ns.coinify(link) == link:gsub("2c", "2" .. C), "an item link's codes untouched")
    check(ns.coinify(ns.coinify("1g 00s")) == ns.coinify("1g 00s") and ns.coinify(nil) == nil, "twice is the same; no text, no change")
    ns.print("bought for 4g 67s")
    check(lastChat:find("4" .. G .. " 67" .. S, 1, true), "chat messages show coins")
    check(ns.UI.thousands(263681) == "263,681" and ns.UI.thousands(999) == "999" and ns.UI.thousands(1000) == "1,000",
        "thousands separated")
    _G.GetBindingKey = function(b) return b == "FOREVERSNIPER_BUYNEXT" and "SHIFT-B" or nil end
    _G.GetBindingText = function(k) return k == "SHIFT-B" and "Shift-B" or k end
    check(ns.UI.buyKey() == "Shift-B", "the buy key, as the game names it")
    _G.GetBindingKey = function() return nil end
    check(ns.UI.buyKey() == "not bound", "no key bound: said")
    _G.GetBindingKey, _G.GetBindingText = nil, nil
    do -- 0.2.121: a ready scan's card says what its call waits for
        local Sc, A, B = ns.Scan, ns.AH, ns.Browse
        local run, open, pu, oa = ns.running, A.open, A.pauseUntil, A.openedAt
        local realSP, realRun, realBusy = B.startupPending, B.running, ns.Buy.busy
        ns.running = false
        check(Sc.readyWait() == "Start", "not started")
        ns.running, A.open = true, false
        check(Sc.readyWait() == "the AH to open", "AH closed")
        A.open, A.openedAt = true, clock - 1.5
        check(Sc.readyWait() == "the AH opening (4 s)", "just opened: the seconds left")
        A.openedAt, A.pauseUntil = clock - 100, clock + 7.2
        check(Sc.readyWait() == "your AH use (8 s)", "the player's own search: the seconds left")
        A.pauseUntil = 0
        local realUsing, realPruning = A.playerUsingAH, ns.Data.pruning
        A.playerUsingAH = function() return true end
        check(Sc.readyWait() == "your pointer on the AH window", "the pointer on the game's AH window")
        A.playerUsingAH, ns.Data.pruning = realUsing, function() return true end
        check(Sc.readyWait() == "the last scan's tidy-up", "the last scan's prune first")
        ns.Data.pruning = realPruning
        B.startupPending = function() return true end
        check(Sc.readyWait() == "the start-up rounds", "start-up rounds first")
        B.startupPending, B.running = realSP, function() return true end
        check(Sc.readyWait() == "this deal round", "between rounds")
        B.running, ns.Buy.busy = realRun, function() return true end
        check(Sc.readyWait() == "a purchase", "a purchase")
        ns.Buy.busy = realBusy
        A.request({ key = A.plainKey(1), cb = function() end })
        check(Sc.readyWait() == "1 searches to finish", "searches out first")
        A.close()
        A.open = true
        check(Sc.readyWait() == nil, "nothing in the way")
        local realLeft = Sc.cooldownLeft
        Sc.cooldownLeft = function() return 0 end
        A.open = false
        local t = ns.UI.tiles()[1]
        check(t.value == "ready" and t.sub == "|cffffd100waits: the AH to open|r", "the card: " .. t.sub)
        Sc.cooldownLeft = realLeft
        ns.running, A.open, A.pauseUntil, A.openedAt = run, open, pu, oa
    end
    do -- 0.2.116: a slow round's tile says what its next search waits for
        local A, B = ns.AH, ns.Browse
        local realRun, realProg, realOpen, realPause = B.running, B.progress, A.open, A.pauseUntil
        local secs = 3
        B.running, B.progress = function() return true end, function() return 0, secs, "rare" end
        A.open, A.pauseUntil = true, clock + 100
        check(A.roundWait() == nil, "nothing queued: nothing to wait for")
        A.request({ key = A.plainKey(1), cb = function() end })
        A.request({ all = true, round = 99, cb = function() end })
        check(A.roundWait() == "your search, post or cancel", "the player's own search pauses it")
        check(not ns.UI.tiles()[2].sub:find("waits", 1, true), "under 5 s: no reason shown")
        secs = 224
        local t = ns.UI.tiles()[2]
        local tf = ns.UI.tileFrames[2]
        check(tf.sub2 and tf.sub2.points[1][2] == tf.sub and tf.sub2.points[1][3] == "BOTTOMLEFT", "the reason's line hangs under the round's")
        check(ns.UI.TILES_H >= 82, "the cards are tall enough for 4 lines (label, value, 2 small lines)")
        check(t.sub == "rare \194\183 224 s" and t.sub2 == "|cffffd100waits: your search, post or cancel|r"
            and t.tip == "This round's next search waits for your search, post or cancel.", "the tile says why: " .. t.sub)
        A.pauseUntil = 0
        local realState = ns.Scan.state
        ns.Scan.state = "waiting"
        check(A.roundWait() == "the full scan's answer", "a full scan's answer awaited")
        ns.Scan.state = realState
        A.dealHeld.x = clock + 10
        local realGet = ns.Deals.get
        ns.Deals.get = function() return {} end
        check(A.roundWait() == "a Buy under the pointer", "a Buy under the pointer holds it")
        ns.Deals.get, A.dealHeld = realGet, {}
        A.playerBrowse, A.touchedAt = true, clock - 2.5
        check(A.roundWait() == "your browse results on show (8 s)", "the player's own browse results: the seconds left")
        clock = clock + 7.2
        check(A.roundWait() == "your browse results on show (1 s)", "counting down")
        clock = clock + 1
        check(A.roundWait() == "1 searches ahead", "10 s on: no longer held for them")
        A.playerBrowse, A.touchedAt = false, nil
        check(A.roundWait() == "1 searches ahead", "a deal check ahead of it")
        A.close()
        A.open = true
        A.request({ all = true, round = 99, cb = function() end })
        local realReady = C_AuctionHouse.IsThrottledMessageSystemReady
        C_AuctionHouse.IsThrottledMessageSystemReady = function() return false end
        check(A.roundWait() == "the game's throttle", "the game's own pacing")
        C_AuctionHouse.IsThrottledMessageSystemReady = realReady
        A.step()
        check(A.busy() and A.roundWait() == "the server's answer", "its search out: the server's answer")
        A.close()
        A.open = true
        A.request({ all = true, round = 99, cb = function() end })
        A.open = false
        check(A.roundWait() == "the AH to open", "the AH closed")
        A.close()
        B.running, B.progress, A.open, A.pauseUntil = realRun, realProg, realOpen, realPause
    end
    local Sc = ns.Scan
    local last, lr = Sc.last, ns.db.lastReplicate
    ns.db.lastReplicate = wall - Sc.COOLDOWN / 4
    Sc.last = { at = wall - 600, rows = 263681, items = 7097, candidates = 2, waitS = 20, source = "our" }
    local info, done = ns.UI.tiles()
    check(info[1].value == ("%d:%02d"):format(Sc.COOLDOWN * 0.75 / 60, Sc.COOLDOWN * 0.75 % 60) and math.abs(done - 0.25) < 0.01,
        "next full scan: the countdown and its bar")
    check(info[3].label:find("10 min ago", 1, true) and info[3].value:find("263,681", 1, true)
        and info[3].sub:find("7,097 items \194\183 2 to check \194\183 answer 20 s", 1, true), "last full scan's tile")
    Sc.last = { at = wall - 60, failed = "no answer" }
    info = ns.UI.tiles()
    check(info[3].value:find("failed", 1, true) and info[3].sub == "no answer", "a failed scan says so")
    -- 0.2.107: a long reason: its short form on the tile, the whole of it on hover
    Sc.last = { at = wall - 60, failed = "other searches were sent during the wait and no rows came in 2 minutes; more", short = "other searches got in its way" }
    info = ns.UI.tiles()
    check(info[3].sub == "other searches got in its way" and info[3].tip == "Why: " .. Sc.last.failed, "short on the tile, whole on hover")
    check(info[1].tip == nil, "a tile with nothing more: no tooltip")
    ns.UI.show(true)
    ns.UI.refresh()
    local tf = ns.UI.tileFrames[3]
    local lines, realTip = {}, _G.GameTooltip
    _G.GameTooltip = setmetatable({ AddLine = function(_, t) lines[#lines + 1] = t end },
        { __index = function() return function() end end })
    tf.scripts.OnEnter(tf)
    _G.GameTooltip = realTip
    check(#lines == 1 and lines[1] == "Why: " .. Sc.last.failed and rawget(ns.UI.tileFrames[1], "tip") == nil,
        "hovering the tile shows the whole reason; a tile with nothing more has none")
    -- saved: a bad short form dropped on load
    local sdb = ns.Data.load({ version = 1, lastScan = { at = wall, failed = "x", short = 5 } }, 100)
    check(sdb.lastScan and sdb.lastScan.failed == "x" and sdb.lastScan.short == nil, "a saved bad short form: dropped")
    Sc.last, ns.db.lastReplicate = last, lr
    -- the top deal is marked: what the key buys
    local list = ns.Deals.list
    ns.Deals.list = { { id = HI, kind = "item", name = "Top", unit = 1, profit = 1, reason = "market", checkedAt = clock, soldN = 1 },
        { id = HI, kind = "item", name = "Next", unit = 1, profit = 1, reason = "vendor", checkedAt = clock } }
    ns.UI.show(true)
    local rows = ns.UI.rows()
    check(rows[1].top.shown and rows[1].mark.shown and not rows[2].top.shown and rows[1].tag.shown and not rows[3].tag.shown,
        "the top deal marked, each deal's type as a tag, empty rows bare")
    for i = 3, 12 do ns.Deals.list[i] = { id = HI, kind = "item", name = "D" .. i, unit = 1, profit = 1, reason = "vendor", checkedAt = clock } end
    ns.UI.scroll(-2)
    check(ns.UI.offset() == 2 and not rows[1].top.shown, "scrolled down: the top deal is off the list, no row marked")
    ns.UI.scroll(10)
    ns.Deals.list = list
    ns.UI.refresh()
end

-- 0.2.88: the sniper's columns end before Buy; names known only from mail; colours once loaded;
-- a row with its own and its materials' sales
do
    local U, W, G = ns.UI, ns.LedgerWindow, ns.Ledger
    local rowW = 760 - 24
    local function fits(cols, right)
        for i, c in ipairs(cols) do
            local nx = cols[i + 1] and cols[i + 1].x or right
            if c.x + c.w > nx then
                return false, c.key
            end
        end
        return true
    end
    local ok, k = fits(U.COLS, rowW - U.BUY_RIGHT - U.BUY_W - 4)
    check(ok, "sniper columns: none runs into the next or under the Buy button (" .. tostring(k) .. ")")
    ok, k = fits(W.COLS, rowW)
    check(ok, "ledger columns: none runs into the next (" .. tostring(k) .. ")")
    check(U.COLS[#U.COLS].w >= 110, "Seen is wide enough for '20 sold \194\183 0m, ~0 due'")
    -- 0.2.123: the first tile's bar hangs under its third line (the text's real height), not
    -- at a fixed distance from the tile's bottom that a font's line height can reach
    local tr = U.tileFrames[1].track
    local underSub
    for _, pt in ipairs(tr.points or {}) do
        if pt[1] == "TOPLEFT" and pt[2] == U.tileFrames[1].sub and pt[3] == "BOTTOMLEFT" and pt[5] <= -2 then underSub = true end
    end
    check(underSub, "the scan tile's bar is anchored under its progress line")
    check(U.COLS[6].key == "speed" and U.COLS[6].w >= 58, "Sells is wide enough for a disenchant room such as '3838/3854' (it was cut to '304/3...')")
    check(U.COLS[6].x - (U.COLS[5].x + U.COLS[5].w) >= 6 and U.COLS[7].x - (U.COLS[6].x + U.COLS[6].w) >= 10,
        "clear gaps: Profit's coins never touch Sells, and Sells and Seen read as two titles")

    -- an item sold by mail, never bought here: its ID from its name, so its icon and colour show
    local realII, realGI, realQ, realReq = _G.GetItemInfoInstant, _G.GetItemInfo, C_Item.GetItemQualityByID, ns.requestLoad
    local known = { ["Slicer"] = 15100 }
    _G.GetItemInfoInstant = function(x) return known[x] or (type(x) == "number" and x or nil), "Weapon", "", "", 135000 end
    check(ns.itemIdByName("Slicer") == 15100 and ns.itemIdByName("Nope") == nil and ns.itemIdByName(nil) == nil,
        "an ID from a name the client knows; nil when it doesn't")
    _G.GetItemInfoInstant = function() return nil end
    _G.GetItemInfo = function(x) if x == "Crate" then return "Crate", "|cffffffff|Hitem:15200::::::::|h[Crate]|h|r" end end
    check(ns.itemIdByName("Crate") == 15200, "else from the cached item's link")
    _G.GetItemInfoInstant = function(x) return known[x] or (type(x) == "number" and x or nil), "Weapon", "", "", 135000 end
    local saved = ns.realm.ledger
    ns.realm.ledger = { buys = {}, mats = {}, sales = {}, expired = {}, posts = {} }
    local L = ns.realm.ledger
    L.buys[1] = { at = wall - 60, name = "Slicer", qty = 1, cost = 2000, left = 1, reason = "market" } -- (an old record: no ID)
    G.sold(L, "Slicer", 1, 2850, wall)
    local list = G.items(wall)
    check(list[1].id == 15100, "a mail sale's row gets its item's ID")
    -- quality: asked for when not loaded, the rows redrawn when it arrives
    local asked = {}
    ns.requestLoad = function(id) asked[#asked + 1] = id end
    C_Item.GetItemQualityByID = function() return nil end
    _G.GetItemInfo = function() return nil end
    W.loading = {}
    check(W.quality(15100) == nil and asked[1] == 15100 and W.loading[15100], "not loaded: asked for, and waited on")
    local redraws, realRefresh = 0, W.refresh
    W.refresh = function() redraws = redraws + 1 end
    W.onItemInfo(99999)
    check(redraws == 0, "another item arriving: no redraw")
    W.onItemInfo(15100)
    W.onItemInfo(15100)
    W.loading[15101] = true
    fire("ITEM_DATA_LOAD_RESULT", 15101, true)
    check(redraws == 2 and not W.loading[15101], "an item loaded (the newer event) redraws too")
    W.loading[15102] = true
    fire("GET_ITEM_INFO_RECEIVED", 15102, true)
    check(redraws == 3 and not W.loading[15102], "and the item info event")
    redraws = 1
    check(redraws == 1 and not W.loading[15100], "the item arrives: the rows redrawn once")
    W.refresh = realRefresh
    C_Item.GetItemQualityByID = function(id) return id == 15100 and 3 or nil end
    _G.ITEM_QUALITY_COLORS = _G.ITEM_QUALITY_COLORS or {}
    local q3 = ITEM_QUALITY_COLORS[3]
    ITEM_QUALITY_COLORS[3] = { hex = "|cff0070dd", r = 0, g = 0.44, b = 0.87 }
    check(W.quality(15100) == 3 and #asked == 1 and W.cells(list[1]).name:find("|cff0070dd[Slicer]", 1, true),
        "loaded: its colour, nothing asked")
    ITEM_QUALITY_COLORS[3] = q3
    check(W.NO_ICON:find("QuestionMark", 1, true), "an item the client doesn't know: a question mark, not a blank square")
    -- own sales and materials' sales on one row: one sum, so Sales net less Spent is its profit
    L.buys = { { at = wall - 86400, id = 15300, key = 15300, name = "Gloves", qty = 2, cost = 40000, reason = "disenchant", left = 0, de = 1, deValue = 1 } }
    L.mats = { { at = wall - 86400, id = 15400, key = 15400, name = "Dust", qty = 1, left = 1, cost = 20000, from = "Gloves" } }
    L.sales = {}
    L.buys[1].left = 1
    G.sold(L, "Gloves", 1, 30000, wall)
    G.sold(L, "Dust", 1, 25000, wall)
    list = G.items(wall)
    local gl
    for _, it in ipairs(list) do if it.name == "Gloves" then gl = it end end
    local cell = W.cells(gl).net
    check(gl.shownNet == 55000 and cell:find("5g 50s", 1, true) and not cell:find(W.DE_COLOR or "|cffc080ff", 1, true)
        and gl.profit == 55000 - 40000, "own and materials' sales: one sum on the row, its profit net less spent")
    L.sales = { L.sales[2] }
    L.buys[1].left = 1
    list = G.items(wall)
    for _, it in ipairs(list) do if it.name == "Gloves" then gl = it end end
    check(W.cells(gl).net:find("2g 50s", 1, true) and W.cells(gl).net:find("|c", 1, true), "only its materials': purple")
    -- sorting by Sales net: by the sum the column shows
    G.sold(L, "Gloves", 1, 30000, wall)
    L.buys[2] = { at = wall, id = 15800, key = 15800, name = "Hat", qty = 1, cost = 1, reason = "market", left = 1 }
    G.sold(L, "Hat", 1, 40000, wall)
    W.changed()
    local sk1, sd1 = W.sortKey, W.sortDesc
    W.sortKey = nil
    W.sortBy("net")
    check(W.list()[1].name == "Gloves" and W.list()[2].name == "Hat", "sorting by Sales net: Gloves' 5g 50s over Hat's 4g 00s")
    -- an item the client doesn't know: the question mark
    local shownIcon
    local realShown = W.isShown
    W.isShown = function() return true end
    local realIcon = ns.itemIcon
    ns.itemIcon = function() return nil end
    W.rows[1].icon.SetTexture = function(_, x) shownIcon = x end
    W.refresh()
    check(shownIcon == W.NO_ICON, "unknown item: the question mark in its row")
    ns.itemIcon, W.isShown = realIcon, realShown
    W.rows[1].icon.SetTexture = nil
    W.sortKey, W.sortDesc = sk1, sd1
    -- removing a material's row: only its own records; the disenchanted ones stay on the gear's row
    local function find(name)
        for _, it in ipairs(G.items(wall)) do if it.name == name then return it end end
    end
    ns.realm.ledger = { buys = { { at = wall - 86400, id = 15500, key = 15500, name = "Belt", qty = 1, cost = 30000, reason = "disenchant", left = 0, de = 1, deValue = 1 },
            { at = wall - 86400, id = 15600, key = 15600, name = "Shard", qty = 1, cost = 9000, reason = "market", left = 1 } },
        mats = { { at = wall - 86400, id = 15600, key = 15600, name = "Shard", qty = 2, left = 2, cost = 30000, from = "Belt" },
            { at = wall - 86400, id = 15600, key = 15600, name = "Shard", qty = 1, left = 1, cost = 5000, from = "Gone" } },
        sales = {}, expired = {}, posts = { { name = "Shard", state = "live", qty = 1, unit = 1, at = wall } } }
    L = ns.realm.ledger
    table.insert(L.buys, 1, { at = wall - 86400, id = 15800, key = 15800, name = "Other", qty = 1, cost = 5, reason = "market", left = 1 })
    G.sold(L, "Other", 1, 10, wall)
    table.remove(L.buys, 1) -- (sold: its sale stays)
    G.sold(L, "Shard", 2, 60000, wall) -- the bought one, then one from the belt
    G.sold(L, "Shard", 3, 90000, wall) -- the belt's other, the one from "Gone" (one from nowhere: not recorded)
    L.mats[#L.mats + 1] = { at = wall, id = 15600, key = 15600, name = "Shard", qty = 1, left = 1, cost = 1, from = "Belt" } -- unsold
    L.buys[#L.buys + 1] = { at = wall, id = 15700, key = 15700, name = "Plain", qty = 1, cost = 1, reason = "market", left = 1 }
    L.mats[#L.mats + 1] = { at = wall, id = 15600, key = 15600, name = "Shard", qty = 1, left = 1, cost = 1, from = "Plain" } -- not disenchanted gear
    local before = { find("Belt").profit, find("Belt").matNet }
    local s2, s3 = L.sales[2], L.sales[3]
    local n = G.remove("Shard")
    local belt, sh = find("Belt"), find("Shard")
    check(n == 6 and #L.buys == 2 and #L.mats == 2 and L.mats[1].from == "Belt" and L.mats[2].from == "Belt" and #L.posts == 0,
        "the shard's own buy, post and the material from an item not in the ledger go; the belt's stay")
    check(#L.sales == 3 and L.sales[2].qty == 1 and L.sales[2].net == 30000 and L.sales[3].qty == 1 and L.sales[3].net == 30000
        and L.sales[2].deN == 1 and L.sales[1].name == "Other", "each shard sale keeps only the belt's part")
    check(belt.profit == before[1] and belt.matNet == before[2] and sh.ownSold == 0 and sh.ownNet == 0,
        "the belt's row is unchanged; the shard's row has nothing of its own left")
    check(G.undoRemove() == "Shard" and L.sales[2] == s2 and L.sales[3] == s3 and #L.sales == 3 and #L.buys == 3
        and #L.mats == 4 and L.mats[2].from == "Gone" and L.mats[4].from == "Plain" and #L.posts == 1, "undo: every record back whole, where it was")
    -- the same with sales from before 0.2.76 (no deN): their disenchanted part still stays
    ns.realm.ledger = { buys = { { at = wall - 86400, id = 15500, key = 15500, name = "Belt", qty = 1, cost = 30000, reason = "disenchant", left = 0, de = 1, deValue = 1 } },
        mats = { { at = wall - 86400, id = 15600, key = 15600, name = "Shard", qty = 2, left = 0, cost = 30000, from = "Belt" },
            { at = wall - 86400, id = 15600, key = 15600, name = "Shard", qty = 1, left = 0, cost = 6000, from = "Gone" } },
        sales = { { at = wall, name = "Shard", key = 15600, qty = 4, net = 90000, matched = 3, cost = 36000 } },
        expired = {}, posts = {} }
    L = ns.realm.ledger
    local old = L.sales[1]
    local b0 = find("Belt")
    local p0, m0 = b0.profit, b0.matNet
    check(m0 == 45000 and p0 == 45000 - 30000, "an old sale: the belt's two shards on its row")
    G.remove("Shard")
    local b1 = find("Belt")
    check(#L.sales == 1 and L.sales[1].qty == 2 and L.sales[1].deN == 2 and L.sales[1].net == 45000 and L.sales[1].cost == 24000
        and b1.profit == p0 and b1.matNet == m0, "an old sale keeps the belt's two units; the belt's row is unchanged")
    check(G.undoRemove() == "Shard" and L.sales[1] == old, "undo: the old sale whole again")
    -- an old sale of an item the sniper also bought: none of it counted as disenchanted, so it goes
    L.buys[2] = { at = wall - 86400, id = 15600, key = 15600, name = "Shard", qty = 1, cost = 9000, reason = "market", left = 0 }
    G.remove("Shard")
    check(#L.sales == 0, "an old sale of a bought item: taken out whole, as the ledger counted it")
    G.undoRemove()
    ns.realm.ledger = saved
    _G.GetItemInfoInstant, _G.GetItemInfo, C_Item.GetItemQualityByID, ns.requestLoad = realII, realGI, realQ, realReq
    W.loading = {}
    W.changed()
end

-- 0.2.93: sold auctions in the Auctions tab count in the mail; no tooltip on Buy buttons
do
    local G, S = ns.Ledger, ns.Sell
    local saved = ns.realm.ledger
    ns.realm.ledger = { buys = { { at = wall - 3600, id = 16100, key = 16100, name = "Shard", qty = 4, cost = 8000, reason = "market", left = 4 } },
        mats = {}, sales = {}, expired = {}, posts = {} }
    local L = ns.realm.ledger
    local post = G.posted({ id = 16100, key = 16100, name = "Shard", qty = 4, unit = 30000, deposit = 40, cost = 8000,
        auctionID = 900, commodity = true })
    local function totals() return select(2, G.items(wall)) end
    local rec = G.ownedSold("901:2:1", 901, "Shard", 2, 30000, 16100)
    local t = totals()
    check(rec and rec ~= post and rec.qty == 2 and rec.cost == 4000 and rec.waiting and post.qty == 2 and post.cost == 4000
        and post.state == "live", "two of a post of four sold: split off it, the rest still live")
    check(t.waitN == 2 and t.waitNet == 57000 and t.waitProfit == 57000 - 4000, "in the mail: 2, about 5g 70s, profit against their cost")
    local shRow
    for _, it in ipairs(G.items(wall)) do if it.name == "Shard" then shRow = it end end
    check(shRow.left == 2 and shRow.stock == 4000 and t.left == 2 and t.stock == 4000,
        "sold, gold in the mail: no longer counted unsold (2 of 4 left, 4000 at cost)")
    check(G.ownedSold("901:2:1", 901, "Shard", 2, 30000, 16100) == nil and #L.posts == 2, "seen again (the list asked again): counted once")
    G.sold(L, "Shard", 1, 28500, wall)
    t = totals()
    check(rec.waiting and rec.waitQty == 1 and t.waitN == 1 and t.waitNet == 28500 and t.waitProfit == 28500 - 2000,
        "one sale's mail read: one left in the mail")
    G.sold(L, "Shard", 1, 28500, wall)
    check(not rec.waiting and rec.waitQty == nil and totals().waitN == 0, "the other's mail: none left in the mail")
    -- one mail for units of two sold records: both read
    local keepPosts = L.posts
    L.posts = {}
    local ra = G.ownedSold("905:1:1", 905, "Shard", 1, 30000, 16100)
    local rb = G.ownedSold("906:1:1", 906, "Shard", 1, 30000, 16100)
    G.sold(L, "Shard", 2, 57000, wall)
    check(ra and rb and ra ~= rb and not ra.waiting and not rb.waiting, "one mail for two sold records: both read")
    -- the saved-data check: a part still in the mail keeps; a broken one doesn't
    L.posts = { { at = wall, name = "Shard", qty = 2, unit = 1, deposit = 0, state = "sold", waiting = true, waitQty = 1 },
        { at = wall, name = "Shard", qty = 2, unit = 1, deposit = 0, state = "sold", waitQty = 1 } }
    local kept = G.clean(L, wall).posts
    check(#kept == 1 and kept[1].waitQty == 1, "saved data: a part in the mail keeps, a broken one is dropped")
    L.posts = keepPosts
    local whole = G.ownedSold("900:2:1", 900, "Shard", 2, 30000, 16100)
    check(whole == post and post.state == "sold" and post.waiting and post.soldAuctionID == 900 and totals().waitN == 2,
        "the rest sold: the post itself")
    check(G.ownedSold("950:1:1", 950, "Rock", 1, 100, 1) == nil, "an item the ledger doesn't hold: not counted")
    -- the game's sold message counted it first: not again
    local cp = G.posted({ id = 16100, key = 16100, name = "Shard", qty = 1, unit = 30000, deposit = 1, auctionID = 930 })
    cp.state, cp.waiting = "sold", true
    local np = #L.posts
    check(G.ownedSold("930:1:1", 930, "Shard", 1, 30000, 16100) == nil and #L.posts == np, "counted by the sold message: not again")
    -- a whole post, seen again: once (even when the game lists more units than the post had)
    local wp = G.posted({ id = 16100, key = 16100, name = "Shard", qty = 2, unit = 30000, deposit = 1, auctionID = 931 })
    check(G.ownedSold("931:3:1", 931, "Shard", 3, 30000, 16100) == wp and G.ownedSold("931:3:1", 931, "Shard", 3, 30000, 16100) == nil,
        "a whole post sold: counted once")
    table.remove(L.posts); table.remove(L.posts)
    check(G.clean(L, wall).posts and #G.clean(L, wall).posts == 2, "the records keep through the saved-data check")
    -- read from the game's list: a commodity's price is per unit, an item's is the auction's
    local realAH = _G.C_AuctionHouse
    local list = {}
    _G.C_AuctionHouse = setmetatable({ GetNumOwnedAuctions = function() return #list end,
        GetOwnedAuctionInfo = function(i) return list[i] end,
        GetItemKeyInfo = function(k) return { isCommodity = k.itemID == 16100 } end }, { __index = realAH })
    L.buys[2] = { at = wall - 3600, id = 16200, key = 16200, name = "Helm", qty = 1, cost = 50000, reason = "market", left = 1 }
    list = { { auctionID = 902, status = 1, quantity = 3, buyoutAmount = 93000, itemKey = { itemID = 16100 },
            itemLink = "|cffffffff|Hitem:16100::::::::|h[Shard]|h|r" },
        { auctionID = 903, status = 1, quantity = 1, buyoutAmount = 90000, itemKey = { itemID = 16200 },
            itemLink = "|cffffffff|Hitem:16200::::::::|h[Helm]|h|r" },
        { auctionID = 907, status = 1, quantity = 2, buyoutAmount = 100000, itemKey = { itemID = 16200 },
            itemLink = "|cffffffff|Hitem:16200::::::::|h[Helm]|h|r" },
        { auctionID = 904, status = 0, quantity = 1, buyoutAmount = 1, itemKey = { itemID = 16200 },
            itemLink = "|cffffffff|Hitem:16200::::::::|h[Helm]|h|r" } }
    S.onOwned()
    local sh, hm
    for _, p in ipairs(L.posts) do
        if p.soldAuctionID == 902 then sh = p elseif p.soldAuctionID == 903 then hm = p end
    end
    local h2
    for _, p in ipairs(L.posts) do if p.soldAuctionID == 907 then h2 = p end end
    check(sh and sh.qty == 3 and sh.unit == 31000 and hm and hm.qty == 1 and hm.unit == 90000 and h2 and h2.unit == 50000,
        "the Auctions tab's sold ones: a commodity at its unit price, an item at its price")
    local n = #L.posts
    S.onOwned()
    check(#L.posts == n, "and only once")
    -- one post sold in two parts: both listed under its auction ID, both counted
    list = { { auctionID = 910, status = 1, quantity = 6, buyoutAmount = 66000, itemKey = { itemID = 16100 },
            itemLink = "|cffffffff|Hitem:16100::::::::|h[Shard]|h|r" },
        { auctionID = 910, status = 1, quantity = 4, buyoutAmount = 44000, itemKey = { itemID = 16100 },
            itemLink = "|cffffffff|Hitem:16100::::::::|h[Shard]|h|r" },
        { auctionID = 910, status = 1, quantity = 4, buyoutAmount = 44000, itemKey = { itemID = 16100 },
            itemLink = "|cffffffff|Hitem:16100::::::::|h[Shard]|h|r" } }
    n = #L.posts
    S.onOwned()
    S.onOwned()
    local parts = {}
    for _, p in ipairs(L.posts) do if p.soldAuctionID == 910 then parts[#parts + 1] = p.qty .. "@" .. p.unit end end
    table.sort(parts)
    check(#L.posts == n + 3 and table.concat(parts, ",") == "4@11000,4@11000,6@11000",
        "a post sold in parts (one auction ID): each part counted once, 11s a unit: " .. table.concat(parts, ","))
    -- one counted by 0.2.93 (its whole price taken as the unit price) takes the right one
    L.posts[#L.posts + 1] = { at = wall, name = "Shard", qty = 4, unit = 44000, deposit = 0, state = "sold", waiting = true,
        soldAuctionID = 920 }
    local old = L.posts[#L.posts]
    list = { { auctionID = 920, status = 1, quantity = 4, buyoutAmount = 44000, itemKey = { itemID = 16100 },
        itemLink = "|cffffffff|Hitem:16100::::::::|h[Shard]|h|r" } }
    n = #L.posts
    S.onOwned()
    check(#L.posts == n and old.unit == 11000 and old.soldKey == "920:4:1", "a 0.2.93 record: 11s a unit, not 44s")
    _G.C_AuctionHouse = realAH
    ns.realm.ledger = saved
    -- the Buy button: holds searches, no tooltip over the screen
    local owners = 0
    local realTip = _G.GameTooltip
    _G.GameTooltip = setmetatable({ SetOwner = function() owners = owners + 1 end }, { __index = function() return function() end end })
    local r1 = ns.UI.rows()[1]
    local d0 = r1.deal
    r1.deal = { id = 16100, kind = "item", name = "Shard", unit = 1, profit = 1, reason = "market", checkedAt = clock }
    r1.buy.scripts.OnEnter(r1.buy)
    r1.deal = d0
    r1.buy.scripts.OnLeave(r1.buy)
    tick(1, 0)
    check(owners == 0, "no tooltip on the Buy button")
    _G.GameTooltip = realTip
end

-- 0.2.97: ForeverSniperAPI (version 1)
do
    local API, R = ForeverSniperAPI, ns.API.readings
    local ID = 17100
    local sn0 = ns.realm.snap[ID]
    check(API.version == 4 and API.Price(ID) == nil and API.Price("x") == nil and API.Price(-1) == nil
        and API.Price(1.5) == nil and API.Price(nil) == nil, "no reading, or a bad id: nil")
    ns.realm.snap[ID] = { at = wall - 600, level = 1, sitU = 5000, sitC = 7 }
    ns.realm.snap[ID .. ":1234"] = { at = wall, level = 1, sitU = 10, sitC = 1 }
    local p, at, units, src = API.Price(ID)
    check(p == 5000 and at == wall - 600 and units == 7 and src == "full scan", "the full scan's cheapest, its time and units")
    -- a goods round's commodity reading, newer: it wins; a non-commodity's browse price never counts
    items[ID] = items[ID] or { name = "API Cloth", vendor = 1, classID = 7, quality = 1 }
    ns.API.noteBrowse(ID, 4800, wall - 60)
    p, at, units, src = API.Price(ID)
    check(p == 4800 and at == wall - 60 and units == nil and src == "goods round", "a newer goods round wins (units unknown)")
    local REC = 17101
    items[REC] = { name = "API Recipe", vendor = 1, classID = 9, quality = 2 }
    ns.API.noteBrowse(REC, 100, wall)
    check(API.Price(REC) == nil, "a recipe's browse price (maybe a bid) is never returned")
    -- a deal check, newer: the plain version's cheapest and its units; a suffix version's rows skipped
    local u0 = API.Updated()
    ns.API.noteCheck(ID, { kind = "commodity", rows = { { u = 4500, c = 3 }, { u = 4500, c = 2 }, { u = 4600, c = 9 } } }, wall)
    p, at, units, src = API.Price(ID)
    check(p == 4500 and at == wall and units == 5 and src == "deal check" and API.Updated() == u0 + 1,
        "a newer deal check wins: its cheapest, the units at it; Updated up")
    ns.API.noteCheck(ID, { kind = "commodity", rows = { { u = 4500, c = 5 } } }, wall)
    check(API.Updated() == u0 + 1, "the same price again: Updated stays")
    ns.API.noteCheck(REC, { kind = "item", rows = { { u = 90, c = 1, itemKey = { itemID = REC, itemSuffix = 77 } },
        { u = 150, c = 1, itemKey = { itemID = REC, itemSuffix = 0 } } } }, wall)
    check(API.Price(REC) == 150, "a suffix version's price is never the item's")
    ns.API.noteBrowse(REC, 100, wall + 1)
    check(API.Price(REC) == 150, "known as sold whole (a deal check): its browse price still never counts")
    R[ID] = { price = 4000, at = wall + 999, source = "deal check" }
    check(select(2, API.Price(ID)) == wall, "seenAt never in the future")
    R[ID] = { price = 0 / 0, at = wall, source = "deal check" }
    check(API.Price(ID) == 5000, "a bad reading is skipped, never returned")
    ns.realm.snap[ID] = true
    check(API.Price(ID) == nil and API.Price(ID .. ":1234") == nil, "corrupt saved data: nil, no error; a version's key: nil")
    R[ID], R[REC] = nil, nil
    ns.realm.snap[ID], ns.realm.snap[ID .. ":1234"] = sn0, nil
    -- the price loop: SkillRoute is asked for a price from every source but this one
    local args
    local realSR = _G.SkillRouteAPI
    _G.SkillRouteAPI = { version = 1, AHPrice = function(id, opt) args = opt return nil end }
    local sv = ns.realm.items[ID]
    local h = {}
    local d0 = ns.Data.today()
    h[d0] = { p = { 30000, 30000, 30000, 30000, 30000, 30000, 30000, 30000 }, s = { 0.1, 0.1, 0.1, 0.1, 0.1, 0.1, 0.1, 0.1 } }
    ns.realm.items[ID] = h
    ns.Data.clearCache()
    ns.Value.matPrice(ID, d0)
    check(type(args) == "table" and args.noSniper == true, "matPrice asks SkillRoute with { noSniper = true }")
    ns.realm.items[ID] = sv
    ns.Data.clearCache()
    _G.SkillRouteAPI = realSR
end

-- 0.2.101: sounds other addons provide (EllesmereUI, LibSharedMedia)
do
    local N = ns.Sounds
    local played, files, stopped = {}, {}, {}
    local realPS, realPSF, realStop = _G.PlaySound, _G.PlaySoundFile, _G.StopSound
    local fileOK = true
    _G.PlaySound = function(id, ch) played[#played + 1] = id return true, "h" .. id end
    _G.PlaySoundFile = function(path, ch) files[#files + 1] = { path, ch } if fileOK then return true, "hf" end return false end
    _G.StopSound = function(h) stopped[#stopped + 1] = h end
    local function titles()
        local t = {}
        for _, g in ipairs(N.groups()) do t[#t + 1] = g[1] .. "=" .. #g[2] end
        return table.concat(t, ",")
    end
    local function has(key)
        for _, g in ipairs(N.groups()) do for _, k in ipairs(g[2]) do if k == key then return true end end end
        return false
    end
    local G = #N.LIST
    check(titles() == "Game=" .. G, "neither addon: the game's sounds only")
    -- EllesmereUI only (its function builds fresh tables; "none" has no path)
    local calls = 0
    _G.EllesmereUI = { BuildAlertSoundTables = function()
        calls = calls + 1
        return { airhorn = "Interface\\AddOns\\EllesmereUI\\media\\airhorn.ogg", kaching = "Interface\\AddOns\\EllesmereUI\\media\\kaching.ogg" },
            { none = "None", airhorn = "Air Horn", kaching = "Kaching" }, { "none", "airhorn", "kaching" }
    end }
    check(titles() == "Game=" .. G .. ",EllesmereUI=2" and has("eui:airhorn") and not has("eui:none"), "EllesmereUI only: its sounds but none")
    local E1 = _G.EllesmereUI
    _G.EllesmereUI = { BuildAlertSoundTables = function() return {}, { none = "None" }, { "none" } end }
    check(titles() == "Game=" .. G, "EllesmereUI with only none: no empty group")
    _G.EllesmereUI = E1
    -- both: LibSharedMedia's, less None and EllesmereUI's own paths
    local lsm = { sound = { None = "Interface\\Quiet.ogg", ["BugSack: Fatality"] = "Interface\\AddOns\\BugSack\\Media\\error.ogg",
        ["EUI Kaching"] = "Interface\\AddOns\\EllesmereUI\\media\\kaching.ogg" } }
    local lib = {
        List = function(self, kind) local t = {} for k in pairs(lsm[kind]) do t[#t + 1] = k end table.sort(t) return t end,
        Fetch = function(self, kind, name, noDefault) return lsm[kind][name] end,
    }
    _G.LibStub = setmetatable({}, { __call = function(_, name, silent) return name == "LibSharedMedia-3.0" and lib or nil end })
    check(titles() == "Game=" .. G .. ",EllesmereUI=2,Shared (LibSharedMedia)=1" and has("lsm:BugSack: Fatality")
        and not has("lsm:EUI Kaching") and not has("lsm:None"), "both: no path twice, no None")
    -- LibSharedMedia only
    local E = _G.EllesmereUI
    _G.EllesmereUI = nil
    check(titles() == "Game=" .. G .. ",Shared (LibSharedMedia)=2" and has("lsm:EUI Kaching"), "LibSharedMedia only: all its sounds")
    local full = lsm.sound
    lsm.sound = { None = "Interface\\Quiet.ogg" }
    check(titles() == "Game=" .. G, "LibSharedMedia with only None: no empty group")
    lsm.sound = full
    _G.EllesmereUI = { BuildAlertSoundTables = function() error("broken") end }
    check(titles() == "Game=" .. G .. ",Shared (LibSharedMedia)=2", "a failing EllesmereUI: skipped, no error")
    _G.EllesmereUI = E
    -- playing: a file with "Master", the one before stopped; the name from its addon
    check(N.play("eui:kaching") == "Interface\\AddOns\\EllesmereUI\\media\\kaching.ogg" and files[#files][2] == "Master",
        "an EllesmereUI sound plays its file on Master")
    N.play("lsm:BugSack: Fatality")
    check(stopped[#stopped] == "hf" and files[#files][1]:find("error.ogg", 1, true), "the sound before is stopped first")
    N.play("raid")
    check(played[#played] == 8959 and stopped[#stopped] == "hf", "a game sound stops it too")
    N.play("raid")
    check(stopped[#stopped] == "h8959", "and the game sound's handle is kept for the next")
    check(N.name("eui:airhorn") == "Air Horn" and N.name("lsm:BugSack: Fatality") == "BugSack: Fatality", "names from the addons")
    -- saved: an addon's sound kept at login (before it loads); unknown plain keys dropped
    local raw = { sounds = { market = "eui:airhorn", vendor = "lsm:BugSack: Fatality", disenchant = "bogus" } }
    N.clean(raw)
    check(raw.sounds.market == "eui:airhorn" and raw.sounds.vendor == "lsm:BugSack: Fatality" and raw.sounds.disenchant == nil,
        "clean keeps eui: and lsm: choices, drops an unknown game key")
    raw = { sounds = { market = "eui:" .. string.rep("x", 100), vendor = 5 } }
    N.clean(raw)
    check(raw.sounds.market == nil and raw.sounds.vendor == nil, "too long, or not a string: dropped")
    -- picking one in the list saves it; the list shows the groups' headers
    local S0 = ns.db.sounds
    ns.db.sounds = {}
    N.show(true)
    local win, list, pickers = N.frames()
    list:Hide()
    pickers.market.scripts.OnClick(pickers.market)
    local heads, eAir = {}, nil
    for i = 1, list.n do
        local b = list.items[i]
        if not rawget(b, "key") then heads[#heads + 1] = b.label end
        if rawget(b, "key") == "eui:airhorn" then eAir = b end
    end
    check(#heads == 3 and heads[2] == "|cff9aa3adEllesmereUI|r" and eAir, "three groups in the list, each with its header")
    check(list.cols == 3, "each group in its own column")
    eAir.scripts.OnClick(eAir)
    check(ns.db.sounds.market == "eui:airhorn" and files[#files][1]:find("airhorn", 1, true), "an addon sound picked: saved and played")
    list:Hide()
    for i = 1, 30 do lsm.sound["Many " .. i] = "Interface\\Many" .. i .. ".ogg" end
    pickers.market.scripts.OnClick(pickers.market)
    check(list.cols == 4, "a long group wraps into another column: " .. tostring(list.cols))
    for i = 1, 30 do lsm.sound["Many " .. i] = nil end
    list:Hide()
    -- the addon gone: "(not loaded)", and a deal plays the game default
    _G.EllesmereUI = nil
    check(N.name("eui:airhorn") == "airhorn (not loaded)", "its addon gone: (not loaded)")
    pickers.market.scripts.OnClick(pickers.market)
    local last = list.items[list.n]
    check(rawget(last, "key") == "eui:airhorn" and last.label == "|cffffd100airhorn (not loaded)|r", "and the list still shows the choice")
    list:Hide()
    local n0 = #played
    check(N.forDeal("market") == 8959 and #played == n0 + 1, "a deal with that sound: the raid warning, never silent")
    -- a file that won't play: the game default too
    _G.EllesmereUI = E
    fileOK = false
    check(N.forDeal("market") == 8959 and played[#played] == 8959, "a file that can't play: the raid warning")
    fileOK = true
    check(N.play("none") == nil and N.play("bogus") == nil, "None and an unknown game key: silent")
    ns.db.sounds = S0
    N.show(false)
    _G.EllesmereUI, _G.LibStub = nil, nil
    _G.PlaySound, _G.PlaySoundFile, _G.StopSound = realPS, realPSF, realStop
end

-- 0.2.102: Post next names unsold buys that aren't in the bags; sold units not read yet aren't postable
do
    local S, L0 = ns.Sell, ns.realm.ledger
    local realC = _G.C_Container
    local VS, BELT, SAC = 17201, 17202, 17203
    items[VS] = { name = "Venom Sac", vendor = 10, classID = 7, quality = 1 }
    items[BELT] = { name = "Raider Belt", vendor = 10, classID = 4, quality = 2 }
    items[SAC] = { name = "Wine", vendor = 10, classID = 0, quality = 1 }
    local function link(id, name) return "|cffffffff|Hitem:" .. id .. "::::::::|h[" .. name .. "]|h|r" end
    local bag = { { itemID = VS, hyperlink = link(VS, "Venom Sac"), stackCount = 1 },
        { itemID = SAC, hyperlink = link(SAC, "Wine"), stackCount = 15 } }
    _G.C_Container = { GetContainerNumSlots = function(b) return b == 0 and #bag or 0 end,
        GetContainerItemInfo = function(b, sl) return b == 0 and bag[sl] or nil end }
    ns.realm.ledger = { mats = {}, sales = {}, expired = {}, buys = {
        { at = wall, id = VS, key = VS, name = "Venom Sac", qty = 3, cost = 300, reason = "market", left = 3 },
        { at = wall, id = BELT, key = BELT, name = "Raider Belt", qty = 1, cost = 450, reason = "market", left = 1 },
        { at = wall, id = SAC, key = SAC, name = "Wine", qty = 15, cost = 1500, reason = "market", left = 15 } },
        posts = { { name = "Wine", qty = 15, state = "sold", waiting = true, waitQty = 14, unit = 1100, cost = 1500 } } }
    local c = S.candidates()
    local got = {}
    for _, n in ipairs(c) do got[n.name] = n.qty end
    check(got["Venom Sac"] == 1 and got["Wine"] == 1 and got["Raider Belt"] == nil,
        "the bags' units only; 14 sold Wine whose mail isn't read aren't posted again (the bag has 15)")
    local away = {}
    for _, a in ipairs(S.away) do away[#away + 1] = a.qty .. " " .. a.name end
    check(table.concat(away, ",") == "1 Raider Belt,2 Venom Sac", "not in the bags: " .. table.concat(away, ","))
    S.held = 0
    S.next = nil
    check(S.postText() == "|cff888888nothing to post (3 not in your bags)|r", "the bar says how many aren't in the bags")
    S.held = 1
    check(S.nothingWhy() == "1 held under their floor \194\183 3 not in your bags", "held, and away")
    S.heldList = {}
    local hl = S.heldLines()
    check(#hl == 2 and hl[2]:find("^2 x Venom Sac: not in your bags; expired ones come back by mail") and hl[1]:find("^Raider Belt: not"),
        "the tooltip names them and where to look")
    bag[3] = { itemID = BELT, hyperlink = link(BELT, "Raider Belt"), stackCount = 1 }
    S.candidates()
    check(#S.away == 1 and S.away[1].name == "Venom Sac", "taken from the mailbox: no longer away")
    local posts = ns.realm.ledger.posts
    posts[#posts + 1] = { name = "Raider Belt", qty = 2, state = "live" } -- more live than left (bought elsewhere too)
    S.candidates()
    check(#S.away == 1 and S.away[1].name == "Venom Sac", "more on the AH than left: none counted away")
    -- 0.2.135: listed by hand (not by Post next): on the AH, not "not in your bags"
    local realAH = _G.C_AuctionHouse
    local owned = { { auctionID = 77001, status = 0, quantity = 2, itemKey = { itemID = VS } },
        { auctionID = 77002, status = 0, quantity = 5, itemKey = { itemID = 99999 } } }
    _G.C_AuctionHouse = setmetatable({ GetNumOwnedAuctions = function() return #owned end,
        GetOwnedAuctionInfo = function(i) return owned[i] end }, { __index = realAH })
    S.onOwned()
    S.candidates()
    check(#S.away == 0 and S.byHand[VS] == 2, "2 Venom Sacs listed by hand: on the AH, none away")
    owned[1].quantity = 1
    S.onOwned()
    S.candidates()
    check(#S.away == 1 and S.away[1].qty == 1, "1 listed by hand: 1 still away")
    owned[1].status = 1 -- sold: no longer on the AH
    S.onOwned()
    S.candidates()
    check(#S.away == 1 and S.away[1].qty == 2 and S.byHand[VS] == nil, "sold, off the AH: away again")
    -- one Post next made (a live post in the ledger) is counted by the ledger, not again here
    owned[1].status, owned[1].quantity = 0, 2
    local pn = { at = wall, name = "Venom Sac", id = VS, key = VS, qty = 2, unit = 100, cost = 200, state = "live", auctionID = 77001 }
    posts[#posts + 1] = pn
    S.onOwned()
    S.candidates()
    check(#S.away == 0 and S.byHand[VS] == nil, "posted by Post next: counted once, none away")
    table.remove(posts)
    S.onOwned()
    S.onAH = nil -- the AH closed: not known
    S.candidates()
    check(#S.away == 1 and S.away[1].qty == 2, "the list not known: not counted")
    _G.C_AuctionHouse = realAH
    S.onAH, S.byHand = nil, nil
    S.held, S.heldList, S.away = 0, {}, {}
    ns.realm.ledger, _G.C_Container = L0, realC
end

-- 0.2.103: ForeverSniperAPI v2: one random-suffix version's own price (PriceLink), IsVersioned
do
    local API, R = ForeverSniperAPI, ns.API.readings
    local GV, CL = 17110, 17111
    items[GV] = { name = "Test Bracers", vendor = 100, classID = 4, quality = 2 }
    items[CL] = { name = "API Cloth 2", vendor = 1, classID = 7, quality = 1 }
    local function L(name, sfx) return "|cff1eff00|Hitem:" .. GV .. ":0:0:0:0:0:" .. (sfx or 0) .. ":0:40|h[" .. name .. "]|h|r" end
    local bear, eagle, wolf = L("Test Bracers of the Bear"), L("Test Bracers of the Eagle"), L("Test Bracers of the Wolf")
    check(API.version == 4 and API.PriceLink(bear) == nil and API.IsVersioned(GV) == false and API.PriceLink(5) == nil
        and API.PriceLink("junk") == nil, "no readings yet: nil; not known as versioned")
    -- the full scan's reading of one version
    ns.realm.snap[GV .. ":of the Bear"] = { at = wall - 600, level = 1, sitU = 5000, sitC = 2 }
    ns.realm.items[GV .. ":of the Bear"] = {} -- a full scan keeps the version's history with it
    ns.Value.clear()
    local p, at, units, src, key, nv = API.PriceLink(bear)
    check(p == 5000 and at == wall - 600 and units == 2 and src == "full scan" and key == GV .. ":of the Bear" and nv == 1,
        "a version's own full scan price, its key, 1 version")
    -- a deal check: each version's cheapest from its own rows; a row without a link only as the plain item
    local u0 = API.Updated()
    ns.realm.items[GV .. ":of the Monkey"] = {} -- history, no reading now: not counted
    ns.Value.clear()
    ns.API.noteCheck(GV, { kind = "item", rows = { { u = 9500, c = 1, link = eagle }, { u = 7000, c = 1, link = L("Test Bracers") },
        { u = 4800, c = 1, link = bear }, { u = 9000, c = 1, link = eagle },
        { u = 3000, c = 1, itemKey = { itemID = GV, itemSuffix = 55 } } } }, wall)
    p, _, units, src, key, nv = API.PriceLink(bear)
    check(p == 4800 and src == "deal check" and key == GV .. ":of the Bear" and nv == 2, "the newer deal check: Bear's own row")
    p, _, _, _, key = API.PriceLink(eagle)
    check(p == 9000 and key == GV .. ":of the Eagle", "Eagle: its own price, not Bear's")
    check(API.PriceLink(wolf) == nil, "a version with no reading: nil, never another version's price")
    check(API.Price(GV) == 7000 and API.PriceLink(L("Test Bracers")) == 7000, "the plain version: its own row, under the id")
    R[GV] = nil
    check(API.Updated() > u0, "Updated goes up when versions' prices change")
    local u1 = API.Updated()
    ns.API.noteCheck(GV, { kind = "item", rows = { { u = 4800, c = 1, link = bear } } }, wall)
    check(API.Updated() == u1, "the same price again: Updated stays")
    check(API.IsVersioned(GV) == true and API.IsVersioned(CL) == false and API.IsVersioned("x") == false, "IsVersioned")
    -- a suffix number the AH has named resolves to the name's key
    ns.db.suffixNames[GV .. ":1017"] = GV .. ":of the Eagle"
    p, _, _, _, key = API.PriceLink(L("Test Bracers of the Eagle", 1017))
    check(p == 9000 and key == GV .. ":of the Eagle", "a link with a suffix number: the same version")
    ns.db.suffixNames[GV .. ":1017"] = nil
    -- a browse row of gear (maybe a bid) never becomes a version's price
    ns.API.noteBrowse(GV, 100, wall + 5)
    check(API.PriceLink(bear) == 4800 and API.Price(GV) == nil, "a gear browse price is never used")
    -- a plain item: the same as Price
    ns.realm.snap[CL] = { at = wall - 60, level = 1, sitU = 333, sitC = 4 }
    local a1 = { API.Price(CL) }
    local b1 = { API.PriceLink("|cffffffff|Hitem:" .. CL .. "::::::::40|h[API Cloth 2]|h|r") }
    check(a1[1] == 333 and b1[1] == a1[1] and b1[2] == a1[2] and b1[3] == a1[3] and b1[4] == a1[4] and b1[5] == CL and b1[6] == nil,
        "a plain item's PriceLink is its Price")
    check(API.PriceLink(L("Test Bracers")) == nil, "the plain version of versioned gear, no reading: nil")
    local G2 = 17112
    items[G2] = { name = "Staff of Jordan", vendor = 100, classID = 2, quality = 2 }
    ns.API.noteCheck(G2, { kind = "item", rows = { { u = 777, c = 1, link = "|cff1eff00|Hitem:" .. G2 .. "::::::::40|h[Staff of Jordan]|h|r" } } }, wall)
    local realC2 = C_Item.IsItemDataCachedByID
    C_Item.IsItemDataCachedByID = function() return false end
    ns.Value.baseNames[G2] = nil
    check(API.PriceLink("|cff1eff00|Hitem:" .. G2 .. "::::::::40|h[Staff of Jordan]|h|r") == 777,
        "name not loaded, an item with no versions: its own name's \"of\" isn't a version")
    C_Item.IsItemDataCachedByID = realC2
    R[G2] = nil
    local G3 = 17113
    items[G3] = { name = "Check Gloves", vendor = 100, classID = 4, quality = 2 }
    ns.API.noteCheck(G3, { kind = "item", rows = { { u = 500, c = 1, link = "|cff1eff00|Hitem:" .. G3 .. "::::::::40|h[Check Gloves of the Owl]|h|r" } } }, wall)
    check(API.IsVersioned(G3) == true and not ns.Value.hasVersions(G3), "versioned from a deal check alone")
    R[G3 .. ":of the Owl"], ns.API.versionsOf[G3] = nil, nil
    -- the name not loaded: nothing loaded to read the key; the "of ..." part for a versioned item
    local realCached, realGII, gets = C_Item.IsItemDataCachedByID, _G.GetItemInfo, 0
    C_Item.IsItemDataCachedByID = function() return false end
    _G.GetItemInfo = function(...) gets = gets + 1 return realGII(...) end
    ns.Value.baseNames[GV] = nil
    ns.Value.clear()
    p, _, _, _, key = API.PriceLink(bear)
    check(p == 4800 and key == GV .. ":of the Bear" and gets == 0, "name not loaded: the same key, nothing loaded")
    C_Item.IsItemDataCachedByID, _G.GetItemInfo = realCached, realGII
    -- never an error
    ns.realm.snap[GV .. ":of the Bear"] = true
    R[GV .. ":of the Bear"] = nil
    check(API.PriceLink(bear) == nil, "corrupt saved data: nil, no error")
    ns.realm.snap[GV .. ":of the Bear"], ns.realm.snap[CL] = nil, nil
    ns.realm.items[GV .. ":of the Bear"], ns.realm.items[GV .. ":of the Monkey"] = nil, nil
    R[GV .. ":of the Eagle"], R[GV] = nil, nil
    ns.API.versionsOf[GV] = nil
    ns.Value.clear()
end

-- 0.2.105: what a merchant really paid wins over the item data (Lich's Index Finger: 50s, data 2g 50s)
do
    local FI, GR = 17130, 17131
    items[FI] = { name = "Finger", vendor = 25000, classID = 7, quality = 2 }
    items[GR] = { name = "Paid Gloves", vendor = 1000, classID = 4, quality = 2 }
    local L0, m0 = ns.realm.ledger, money
    local flink = "|cff1eff00|Hitem:" .. FI .. "::::::::|h[Finger]|h|r"
    ns.realm.ledger = { buys = { { at = wall, id = FI, key = FI, name = "Finger", qty = 28, cost = 513300, reason = "vendor", left = 28 } },
        mats = {}, sales = {}, expired = {}, posts = {} }
    ns.db.vendorPaid[FI], ns.db.vendor[FI] = nil, nil
    check(ns.vendorPrice(FI) == 25000, "before: the item data's 2g 50s")
    local shelf = {}
    _G.GetNumBuybackItems = function() return #shelf end
    _G.GetBuybackItemInfo = function(i) local e = shelf[i] if e then return e.name, nil, e.price, e.qty end end
    _G.GetBuybackItemLink = function(i) return shelf[i] and shelf[i].link end
    local said
    local realPrint = ns.print
    ns.print = function(t) said = t end
    fire("MERCHANT_SHOW")
    shelf[1] = { name = "Finger", link = flink, price = 100000, qty = 20 }
    fire("MERCHANT_UPDATE")
    money = money + 100000
    fire("PLAYER_MONEY")
    check(ns.db.vendorPaid[FI] == 5000 and said and said:find("paid 50s 00c each, not the 2g 50s", 1, true),
        "a stack of 20 sold for 10g: 50s each learned, and said: " .. tostring(said))
    check(ns.vendorPrice(FI) == 5000 and ns.sellPrice(FI) == 5000 and ns.Value.of(FI, ns.Data.today()).vendor == 5000,
        "the vendor price is 50s from now on")
    check(ns.Deals.rowVendor({ link = flink }, 25000) == 5000, "and a listing's own link says 50s too")
    said = nil
    ns.notePaid(FI, 5000)
    check(said == nil, "the same price again (every login): said once only")
    -- a deal check: no vendor deal at 1g 83s any more
    local function dealOf()
        searchResults[FI] = { item = { { 18300, 1, 9130 } } }
        ns.Deals.clear()
        ns.Deals.check(FI, true)
        tick(10)
        return ns.Deals.get(FI)
    end
    check(dealOf() == nil, "a listing at 1g 83s: no vendor deal at the real 50s")
    ns.db.vendorPaid[FI] = nil
    ns.Value.clear()
    local dl = dealOf()
    check(dl and dl.reason == "vendor", "(at the data's 2g 50s it was one)")
    ns.Deals.clear()
    searchResults[FI] = nil
    ns.db.vendorPaid[FI] = 5000
    -- the data's price paid: nothing kept
    said = nil
    ns.notePaid(FI, 25000)
    check(ns.db.vendorPaid[FI] == nil and said == nil and ns.vendorPrice(FI) == 25000, "paid as the data says: nothing kept")
    -- the item data not loaded: the saved data price compares
    items[FI].unloaded = true
    ns.db.vendor[FI] = 25000
    said = nil
    ns.notePaid(FI, 5000)
    check(ns.db.vendorPaid[FI] == 5000 and said, "item data not loaded: compared with the saved data price")
    items[FI].unloaded = nil
    ns.db.vendorPaid[FI] = nil
    -- gear: its links carry their own price
    ns.notePaid(GR, 1)
    check(ns.db.vendorPaid[GR] == nil, "gear is never learned")
    check(ns.notePaid(nil, 5) == nil and ns.notePaid(FI, 0.5) == nil and ns.db.vendorPaid[FI] == nil, "bad values: nothing")
    -- vendor sales already in the ledger (before 0.2.105): learned at login
    ns.realm.ledger.sales = { { at = wall, name = "Finger", qty = 28, net = 140000, matched = 28, vendor = true },
        { at = wall, name = "Finger", qty = 3, net = 1000, matched = 3, vendor = true }, -- 333.3c each: not a price
        { at = wall, name = "Finger", qty = 2, net = 30000, matched = 2 } } -- an AH sale: not a vendor price
    ns.Ledger.learnPaid()
    check(ns.db.vendorPaid[FI] == 5000, "learned from the ledger's vendor sales: 14g for 28")
    -- saved: checked on load
    ns.db.vendorPaid.x, ns.db.vendorPaid[GR] = 5, -1
    ns.cleanPaid(ns.db)
    check(ns.db.vendorPaid.x == nil and ns.db.vendorPaid[GR] == nil and ns.db.vendorPaid[FI] == 5000, "saved values checked on load")
    fire("MERCHANT_CLOSED")
    ns.print = realPrint
    _G.GetNumBuybackItems, _G.GetBuybackItemInfo, _G.GetBuybackItemLink = nil, nil, nil
    ns.db.vendorPaid[FI] = nil
    ns.Value.clear()
    ns.realm.ledger, money = L0, m0
    fire("PLAYER_MONEY")
end

-- 0.2.108: type first, then the time shown (the Seen column: freshest first), then profit
do
    local L = ns.Deals
    local function d(id, reason, mins, profit, soldN)
        return { id = id, reason = reason, listedSince = mins and (wall - mins * 60) or nil, profit = profit, soldN = soldN or 10 }
    end
    local list = { d(1, "market", 6, 93600, 16), d(2, "market", 0, 23700), d(3, "market", 12, 13200, 9),
        d(4, "market", 9, 10500), d(5, "market", 2, 6167, 8), d(6, "vendor", nil, 500), d(7, "disenchant", 30, 100),
        d(8, "vendor", 1, 50), d(9, "market", 2, 9000) }
    table.sort(list, L.before)
    local ids = {}
    for _, x in ipairs(list) do ids[#ids + 1] = x.id end
    check(table.concat(ids, ",") == "7,8,6,2,9,5,1,4,3",
        "disenchant, vendor (time known first), then resale by time shown, ties by profit; the gloves (12m) last: " .. table.concat(ids, ","))
end

-- 0.2.109: rows under the cursor keep their deals; a click buys only the deal it showed
do
    local U, Dl = ns.UI, ns.Deals
    if not U.isShown() then U.show(true) end
    local real, realPress = Dl.list, ns.Buy.press
    local pressed = {}
    ns.Buy.press = function(id) pressed[#pressed + 1] = id end
    local function dl(id) return { id = id, kind = "item", name = "R" .. id, unit = 100, profit = 1000, reason = "vendor",
        checkedAt = clock, auctions = { { u = 100 } } } end
    local d0, d1, d2, d3 = dl(15000), dl(15001), dl(15002), dl(15003)
    Dl.list = { d1, d2, d3 }
    U.refresh()
    local rows = U.rows()
    rows[2].frame.scripts.OnEnter(rows[2].frame)
    check(U.heldRows() == 2, "over row 2: rows 1-2 held")
    Dl.list = { d0, d1, d2, d3 } -- a new deal sorts on top
    U.refresh()
    check(rows[1].deal == d1 and rows[2].deal == d2 and rows[3].deal == d0 and rows[4].deal == d3,
        "a new deal above the hovered row goes in below it; the rows read stay put")
    check(rows[1].top.shown == false and rows[3].top.shown, "the top mark follows what the key buys")
    Dl.list = { d0, d2, d3 } -- d1 is bought by someone else
    U.refresh()
    check(rows[1].deal == d1 and rows[1].gone and rows[1].buy.enabled == false and rows[2].deal == d2 and not rows[2].gone
        and rows[2].buy.enabled, "a deal that goes stays in place, greyed, its Buy off")
    -- from the row onto its Buy (one frame: leave then enter): still held
    rows[2].frame.scripts.OnLeave(rows[2].frame)
    rows[2].buy.scripts.OnEnter(rows[2].buy)
    Dl.list = { dl(15004), d0, d2, d3 }
    tick(1, 0)
    U.refresh()
    check(U.heldRows() == 2 and rows[2].deal == d2, "moving onto the row's Buy keeps the rows held")
    rows[2].buy.scripts.OnClick(rows[2].buy)
    check(#pressed == 1 and pressed[1] == d2.id, "a click buys the deal the row showed")
    rows[2].deal = d3 -- the row changed since the cursor came in
    rows[2].buy.scripts.OnClick(rows[2].buy)
    check(#pressed == 1 and U.statusText():find("changed under the cursor", 1, true), "a changed row: nothing bought")
    rows[2].deal = d2
    -- 0.2.112: bought with a next copy left: the row keeps the copy you bought, not the next one
    local two = dl(15005)
    two.auctions = { { u = 100, auctionID = 1 }, { u = 900, auctionID = 2 } }
    Dl.list = { d0, two, d3 }
    U.refresh()
    rows[2].frame.scripts.OnLeave(rows[2].frame)
    rows[2].buy.scripts.OnEnter(rows[2].buy)
    tick(1, 0)
    U.refresh()
    check(rows[2].deal == d2 or rows[2].deal == two, "held rows")
    rows[2].buy.scripts.OnLeave(rows[2].buy)
    tick(1, 0)
    U.refresh()
    rows[2].buy.scripts.OnEnter(rows[2].buy)
    check(rows[2].deal == two, "over the two-copy deal")
    U.markBought(two.id)
    table.remove(two.auctions, 1) -- the deal list takes the bought copy out; the next shows at 9s
    two.unit = 900
    U.refresh()
    check(rows[2].gone == "bought" and rows[2].deal.auctions[1].u == 100 and rows[2].deal.unit ~= 900
        and rows[2].buy.enabled == false, "the bought copy stays shown; no click on the next one")
    check(rows[1].gone ~= "bought", "only the bought deal's row is marked")
    rows[2].buy.scripts.OnLeave(rows[2].buy) -- off the button onto its own row (one frame)
    rows[2].frame.scripts.OnEnter(rows[2].frame)
    tick(1, 0)
    U.refresh()
    check(rows[2].gone == "bought" and rows[2].deal.auctions[1].u == 100, "onto its own row: still the bought copy")
    rows[2].frame.scripts.OnLeave(rows[2].frame)
    rows[2].buy.scripts.OnEnter(rows[2].buy)
    tick(1, 0)
    rows[2].buy.scripts.OnLeave(rows[2].buy)
    tick(1, 0)
    check(rows[2].deal == two and rows[2].gone == nil and rows[2].buy.enabled, "off the button: the next copy shows")
    U.markBought(two.id)
    check(rows[2].gone == nil, "a buy with nothing held: no mark")
    -- 0.2.113: the hold follows where the cursor is, not the order of enter and leave events
    rows[2].buy.scripts.OnEnter(rows[2].buy) -- the game may say "entered Buy" before "left the row"
    rows[2].frame.scripts.OnEnter(rows[2].frame)
    rows[2].frame.scripts.OnLeave(rows[2].frame)
    U.markBought(two.id)
    tick(1, 0)
    check(U.heldRows() == 2 and rows[2].gone == "bought", "Buy entered before the row was left: still held, still bought")
    rows[2].buy.scripts.OnLeave(rows[2].buy) -- a leave said while the cursor is still on the button
    rows[2].buy.over = true
    tick(1, 0)
    check(U.heldRows() == 2 and rows[2].gone == "bought", "a leave with the cursor still on Buy: still held")
    rows[2].buy.over = false -- off it, with no event at all (a disabled button may send none)
    tick(1, 0)
    check(U.heldRows() == 0 and rows[2].gone == nil, "the cursor gone with no event: the hold ends by itself")
    rows[2].buy.scripts.OnEnter(rows[2].buy)
    -- off the rows: the list moves again
    rows[2].buy.scripts.OnLeave(rows[2].buy)
    tick(1, 0)
    check(U.heldRows() == 0 and rows[1].deal == Dl.list[1] and not rows[1].gone, "off the rows: the list in its order again")
    -- over an empty row: nothing held (new deals keep showing)
    Dl.list = { d0 }
    U.refresh()
    rows[3].frame.scripts.OnEnter(rows[3].frame)
    check(U.heldRows() == 0, "over an empty row: nothing held")
    rows[3].frame.scripts.OnLeave(rows[3].frame)
    tick(1, 0)
    -- scrolled down: the deals scrolled past stay above, a new one shows below the held rows
    local many = {}
    for i = 1, 10 do many[i] = dl(15100 + i) end
    Dl.list = many
    U.refresh()
    U.scroll(-1)
    rows[2].frame.scripts.OnEnter(rows[2].frame)
    local nw = dl(15199)
    Dl.list = { nw }
    for i = 1, 10 do Dl.list[i + 1] = many[i] end
    U.refresh()
    check(rows[1].deal == many[2] and rows[2].deal == many[3] and rows[3].deal == nw and rows[4].deal == many[4],
        "scrolled: the held rows stay, the new deal below them, the one scrolled past still above")
    rows[2].frame.scripts.OnLeave(rows[2].frame) -- down onto the next row
    rows[3].frame.scripts.OnEnter(rows[3].frame)
    tick(1, 0)
    U.refresh()
    check(U.heldRows() == 3 and rows[3].deal == nw and rows[4].deal == many[4], "onto the next row: the same rows, now 3 held")
    rows[3].frame.scripts.OnLeave(rows[3].frame)
    rows[2].frame.scripts.OnEnter(rows[2].frame)
    tick(1, 0)
    U.scroll(-1) -- the wheel moves the rows on purpose
    check(U.heldRows() == 2 and rows[1].deal == Dl.list[3], "the wheel: rows move, the row under the cursor held anew")
    -- cost: a refresh with rows held, 200 deals
    local big = {}
    for i = 1, 200 do big[i] = dl(16000 + i) end
    Dl.list = big
    local t0 = os.clock()
    for _ = 1, 100 do U.refresh() end
    local held = (os.clock() - t0) * 10
    rows[2].frame.scripts.OnLeave(rows[2].frame)
    tick(1, 0)
    t0 = os.clock()
    for _ = 1, 100 do U.refresh() end
    print(("rows held: %.2f ms a refresh with 200 deals (%.2f ms not held) (Lua 5.1)"):format(held, (os.clock() - t0) * 10))
    U.scroll(20)
    ns.Buy.press, Dl.list = realPress, real
    U.refresh()
end

-- 0.2.109: the ignore list: never a candidate, never a deal; un-ignore brings it back
do
    local Dl, U = ns.Deals, ns.UI
    local IG, PL = 14201, 14202
    items[IG] = { name = "Wolf Staff", vendor = 100, gearLevel = 25, classID = 2, quality = 2 }
    items[PL] = { name = "Plain Herb", vendor = 500000, classID = 7, quality = 1 }
    local function lk(sfx) return "|cff1eff00|Hitem:14201::::::::25|h[Wolf Staff " .. sfx .. "]|h|r" end
    local function queued(id)
        for _, w in ipairs(Dl.queueOrder()) do if w == id then return true end end
        return false
    end
    Dl.clear()
    local realPrint = ns.print
    local out = {}
    ns.print = function(t) out[#out + 1] = t end
    -- what a right-click ignores: gear by its name with the ending, anything else by id
    local key, name = ns.ignoreKeyOf({ id = IG, name = "Wolf Staff of the Wolf" })
    check(key == IG .. ":of the Wolf" and name == "Wolf Staff of the Wolf", "gear: its name key: " .. tostring(key))
    check(ns.ignoreKeyOf({ id = PL, name = "Plain Herb", baseName = "Plain Herb" }) == PL, "others: the item id")
    -- the menu
    local realCur, realScale = _G.GetCursorPosition, UIParent.GetEffectiveScale
    _G.GetCursorPosition = function() return 100, 100 end
    UIParent.GetEffectiveScale = function() return 1 end
    local row = { deal = { id = IG, name = "Wolf Staff of the Wolf" } }
    local m = U.ignoreMenu(row)
    _G.GetCursorPosition, UIParent.GetEffectiveScale = realCur, realScale
    check(m.key == key, "right-click: the menu offers that key")
    Dl.candidate(IG, IG .. ":of the Eagle", 500, 100, "scan")
    m.scripts.OnClick(m)
    check(ns.db.ignored[key] == "Wolf Staff of the Wolf" and ns.ignored(IG, key) and not ns.ignored(IG, IG .. ":of the Eagle")
        and not ns.ignored(IG), "one version ignored, not the others")
    check(queued(IG), "the item's other versions are still checked")
    Dl.clear()
    ns.ignore(IG .. ":of the Owl", "Wolf Staff of the Owl")
    check(not queued(IG), "ignoring a version of an item with nothing going: no search")
    ns.unignore("Wolf Staff of the Owl")
    ns.db.suffixNames[IG .. ":77"] = key
    check(ns.ignored(IG, IG .. ":77"), "a version under its number: read through its name")
    Dl.clear()
    Dl.candidate(IG, key, 500, 100, "scan")
    check(not queued(IG), "an ignored version is never a candidate")
    -- a check: rows of an ignored version are as if not listed
    searchResults[IG] = { item = { { 500, 1, 9971, lk("of the Wolf") }, { 600, 1, 9972, lk("of the Wolf") } } }
    local why
    Dl.check(IG, true, nil, function(_, w) why = w end)
    tick(10)
    check(Dl.get(IG) == nil and why == "not listed", "a check sees nothing of an ignored version: " .. tostring(why))
    searchResults[IG] = { item = { { 500, 1, 9971, lk("of the Wolf") }, { 600, 1, 9972, lk("of the Eagle") } } }
    why = nil
    clock = clock + 30
    Dl.check(IG, true, nil, function(_, w) why = w end)
    tick(10)
    check(why ~= "not listed", "its other version is still judged: " .. tostring(why))
    -- a deal ignored: it leaves the list at once
    searchResults[PL] = { item = { { 5000, 1, 9973 } } }
    Dl.check(PL, true)
    tick(10)
    local had = Dl.get(PL)
    ns.ignore(PL, "Plain Herb")
    local inList = false
    for _, x in ipairs(Dl.list) do inList = inList or x.id == PL end
    check(had and Dl.get(PL) == nil and not inList, "an ignored deal leaves the list at once")
    -- a whole item: ignored while its check is out
    ns.unignore(tostring(PL))
    why = nil
    clock = clock + 30
    Dl.check(PL, true, nil, function(_, w) why = w end)
    ns.ignore(PL, "Plain Herb")
    tick(10)
    check(Dl.get(PL) == nil and why == "not listed", "ignored while checked: no deal: " .. tostring(why))
    Dl.candidate(PL, nil, 5, 100, "goods")
    check(not queued(PL), "an ignored item is never a candidate")
    ns.unignore(tostring(PL))
    Dl.candidate(PL, nil, 5, 100, "goods")
    ns.ignore(PL, "Plain Herb")
    check(not queued(PL), "ignored while waiting for its check: taken out of the queue")
    -- /snipe ignored, unignore
    out = {}
    SlashCmdList.FOREVERSNIPER("ignored")
    check(out[1] and out[1]:find("2 ignored: Plain Herb, Wolf Staff of the Wolf", 1, true), "/snipe ignored: " .. tostring(out[1]))
    out = {}
    SlashCmdList.FOREVERSNIPER("unignore wolf staff of the wolf")
    check(ns.db.ignored[key] == nil and not ns.ignored(IG, key) and out[1]:find("no longer ignored", 1, true),
        "/snipe unignore by the name shown")
    ns.ignore(key, "Wolf Staff of the Wolf")
    SlashCmdList.FOREVERSNIPER("unignore " .. IG)
    check(ns.db.ignored[key] == nil and ns.ignoredVer[IG] == nil, "/snipe unignore <id>: all its versions")
    SlashCmdList.FOREVERSNIPER("unignore all")
    check(next(ns.db.ignored) == nil, "/snipe unignore all")
    Dl.candidate(PL, nil, 5, 100, "goods")
    check(queued(PL), "un-ignored: a candidate again")
    -- saved: bad entries dropped
    ns.db.ignored = { [PL] = "Plain Herb", [IG .. ":of the Wolf"] = "Wolf Staff of the Wolf", x = "y", [-1] = "z",
        [IG .. ":"] = "w", [5] = 7 }
    ns.cleanIgnored(ns.db)
    local n = 0
    for _ in pairs(ns.db.ignored) do n = n + 1 end
    check(n == 2 and ns.ignoredVer[IG], "saved ignore list: bad entries dropped")
    ns.db.ignored = {}
    ns.cleanIgnored(ns.db)
    ns.print = realPrint
    searchResults[IG], searchResults[PL] = nil, nil
    Dl.clear()
    U.refresh()
end

-- 0.2.110: Post next and Cancel next don't chase a dump
do
    local S = ns.Sell
    local DS = 13802
    items[DS] = { name = "Dump Dust", vendor = 100, classID = 7, quality = 1, stack = 20 }
    local h = {}
    for d = today - 5, today - 1 do h[d] = { p = { 100000 }, s = { 0.1 }, sold = 20, secs = 7200 } end
    ns.realm.items[DS] = h
    ns.Data.clearCache(); ns.Value.clear()
    local function n() return { bag = 0, slot = 1, id = DS, key = DS, name = "Dump Dust", qty = 1, costPer = 1000 } end
    -- 2 units at 40% of the 10g value, 30 at it: the 2 are a dump
    local c = S.price(n(), { kind = "commodity", rows = { { u = 40000, c = 2 }, { u = 100000, c = 30 } } })
    check(c.price == 99900 and c.lowest == 100000 and c.dump and c.dump.n == 2 and c.dump.lo == 40000,
        "a dump skipped: 1s under the 30 at value: " .. tostring(c.price))
    check(S.dumpText(c.dump):find("skipped 2 at 4g 00s: dump", 1, true), "the sell bar says what was skipped")
    -- 30 units at 60%: a real move, undercut
    c = S.price(n(), { kind = "commodity", rows = { { u = 60000, c = 30 }, { u = 100000, c = 30 } } })
    check(c.price == 59900 and c.dump == nil, "a large share under value: the price moved, undercut: " .. tostring(c.price))
    -- your own under the line: still matched (as with no dump)
    c = S.price(n(), { kind = "commodity", rows = { { u = 40000, c = 1, own = true }, { u = 100000, c = 30 } } })
    check(c.price == 40000 and c.own and c.dump == nil, "your own listing under the line is no dump: matched")
    c = S.price(n(), { kind = "commodity", rows = { { u = 30000, c = 1 }, { u = 45000, c = 1, own = true }, { u = 100000, c = 30 } } })
    check(c.price == 45000 and c.own and c.dump.n == 1, "a dump, then your own under the line: yours matched")
    -- your own after the dump: matched
    c = S.price(n(), { kind = "commodity", rows = { { u = 40000, c = 1 }, { u = 95000, c = 5, own = true }, { u = 100000, c = 30 } } })
    check(c.price == 95000 and c.own and c.dump.n == 1, "a dump under your own listing: yours is still the cheapest")
    -- off: matched as before
    local real = ns.db.settings.dumpPct
    ns.db.settings.dumpPct = 0
    c = S.price(n(), { kind = "commodity", rows = { { u = 40000, c = 2 }, { u = 100000, c = 30 } } })
    check(c.price == 39900 and c.dump == nil, "dumpPct 0: the cheapest undercut")
    ns.db.settings.dumpPct = real
    -- Cancel next: no cancel to chase a dump
    local o = { post = { id = DS, key = DS, qty = 1, unit = 99900, deposit = 25, cost = 1000 }, info = { timeLeftSeconds = 7000 } }
    S.judgeOwned(o, { rows = { { u = 40000, c = 2 }, { u = 99900, c = 1, own = true }, { u = 100000, c = 30 } } })
    check(o.price == nil and o.lowest == 100000 and o.dump.n == 2, "Cancel next: a dump under your auction is no undercut")
    S.judgeOwned(o, { rows = { { u = 60000, c = 30 }, { u = 99900, c = 1, own = true }, { u = 100000, c = 30 } } })
    check(o.price == 59900 and o.dump == nil, "a real move under it: offered")
    ns.realm.items[DS] = nil
    ns.Data.clearCache(); ns.Value.clear()
end

-- 0.2.110: open days saved as one string per item, unpacked on first use
do
    local D, P = ns.Data, ns.Pricing
    local function same(a, b)
        if type(a) ~= "table" or type(b) ~= "table" then return a == b end
        for k, v in pairs(a) do if not same(v, b[k]) then return false end end
        for k in pairs(b) do if a[k] == nil then return false end end
        return true
    end
    local function copy(t)
        if type(t) ~= "table" then return t end
        local o = {}
        for k, v in pairs(t) do o[k] = copy(v) end
        return o
    end
    local K1, K2 = 17001, "17002:of the Owl"
    local items = ns.realm.items
    items[K1] = { [today - 1] = { p = { 1000, 1200, 999 }, s = { 0.1234, 0.5, 1 }, sold = 4, secs = 7200, flips = 2,
        gp = { 1100, 950 }, gn = { 3, 1 } }, [today] = { p = { 1050 }, s = { 0.25 } } }
    items[K2] = { [today] = { p = {}, s = {}, sold = 0, secs = 3600 } }
    D.compact(items[K1], today)
    local want1, want2 = copy(items[K1]), copy(items[K2])
    D.clearCache()
    local m0 = D.market(ns.realm, K1, today)
    D.pack(ns.db)
    check(type(items[K1].o) == "string" and items[K1][today] == nil and items[K1][today - 1] == nil
        and type(items[K2].o) == "string", "logout: open days packed, one string per item")
    local s1, s2 = items[K1].o, items[K2].o
    -- an item untouched for a session: saved back as the same string, never read
    D.load(ns.db, today)
    D.pack(ns.db)
    check(items[K1].o == s1 and items[K2].o == s2, "untouched: the same strings after a load and a save")
    check(D.compact(items[K1], today) == nil and items[K1].o == s1, "a compact with no day to close leaves it packed")
    -- read: exactly what was saved; the value the same from either form
    D.clearCache()
    local m1 = D.market(ns.realm, K1, today)
    check(items[K1].o == nil and same(items[K1], want1), "unpacked on first use: the same records")
    check(m0 and m1 and m1.value == m0.value and m1.days == m0.days and m1.scans == m0.scans and m1.rate == m0.rate,
        "the value from a packed day equals the unpacked one")
    P.openDays(items[K2], today)
    check(same(items[K2], want2), "a day with sales watched and no prices: round-trips")
    -- read but unchanged: saved as read; a change packs only that day again
    D.pack(ns.db)
    check(items[K1].o == s1, "read, unchanged: saved as it was read")
    local yChunk = s1:match("^[^;]+")
    D.record(ns.realm, K1, 1234.4, 0.33333333, today)
    check(items[K1][today].p[2] == 1234 and items[K1][today].s[2] == 0.3333, "a scan's price in whole copper, share to 4 decimals")
    D.pack(ns.db)
    check(items[K1].o ~= s1 and items[K1].o:match("^[^;]+") == yChunk, "one day changed: the other's text kept")
    P.openDays(items[K1], today)
    check(items[K1][today].p[2] == 1234 and items[K1][today].s[2] == 0.3333, "the new scan read back exactly")
    -- a new day: the packed item opens, yesterday closes as before
    D.pack(ns.db)
    D.record(ns.realm, K1, 2000, 0.5, today + 1)
    check(items[K1].o == nil and items[K1][today - 1] == nil and items[K1][today] and items[K1].c,
        "a day later: opened, the day before yesterday closed")
    -- a bad value in a day: dropped, and the day is saved again from what was kept, not as read
    items[K2] = { o = today .. ",2,-1,-1,0,0,1000,-5,0.5,0.5" }
    P.openDays(items[K2], today)
    D.pack(ns.db)
    check(items[K2].o == today .. ",1,-1,-1,0,0,1000,0.5", "a bad price dropped from the saved text: " .. tostring(items[K2].o))
    -- a packed item's old day closes on a prune (the oldest chunk need not come first)
    items[K2] = { o = today .. ",1,-1,-1,0,0,1000,0.5;" .. (today - 2) .. ",1,-1,-1,0,0,900,0.5" }
    check(P.openFirst(items[K2]) == today - 2, "the oldest packed day, wherever its chunk is")
    D.prune(ns.realm, today)
    check(items[K2].c and items[K2][today] and items[K2][today - 2] == nil, "a packed day due to close: closed on the prune")
    -- the prune runs over frames: within its budget, then the rest
    local own = { items = {} }
    for i = 1, 200 do own.items[i] = { [today - 3] = { p = { 5 }, s = { 0.5 } } } end
    D.pruneStart(own, today)
    local function left()
        local n = 0
        for i = 1, 200 do if own.items[i][today - 3] then n = n + 1 end end
        return n
    end
    check(D.pruneStep(0) == true and left() == 200 - 64, "a step stops at its budget (64 items between clock reads): " .. left())
    ns.Scan.step()
    check(left() == 0 and D.pruneStep(0) == false, "the scan's next step finishes it")
    -- malformed text: that day dropped, the rest kept
    items[K2] = { o = "x,1;" .. s2 .. ";" .. today .. ",2,-1,-1,0,0,5" }
    P.openDays(items[K2], today)
    check(same(items[K2], want2), "malformed days dropped, good ones kept")
    items[K2] = { o = s2 }
    local dbAll = { version = 1, realms = { ["Test-x"] = { salesRev = 2, items = { [K2] = { o = s2 }, [17003] = { o = 5 } } } } }
    local ld = D.load(dbAll, today)
    check(ld.realms["Test-x"].items[K2].o == s2 and ld.realms["Test-x"].items[17003] == nil, "saved: a string kept, a bad one dropped")
    -- the cost: 5000 items, two open days of 6 scans and 2 sales pairs each (the measured file: ~13 numbers a day)
    local big = {}
    for i = 1, 5000 do
        local dd = {}
        for d = today - 1, today do
            dd[d] = { p = {}, s = {}, sold = 3, secs = 7200, gp = { 900 + i, 950 }, gn = { 1, 2 } }
            for k = 1, 6 do dd[d].p[k], dd[d].s[k] = 1000 + i * k, k / 8 end
        end
        big[i] = dd
    end
    local t0 = os.clock()
    for i = 1, 5000 do items[20000 + i] = big[i] end
    D.pack(ns.db)
    local tPack = os.clock() - t0
    t0 = os.clock()
    for i = 1, 5000 do P.openDays(items[20000 + i], today) end
    local tOpen = os.clock() - t0
    t0 = os.clock()
    D.pack(ns.db)
    local tRepack = os.clock() - t0
    -- a new day's prune (items no scan saw today): their old days close, packed or not
    local function prune(packedForm)
        for i = 1, 5000 do
            local dd = {}
            for d = today - 2, today - 1 do
                dd[d] = { p = {}, s = {}, sold = 3, secs = 7200, gp = { 900 + i, 950 }, gn = { 1, 2 } }
                for k = 1, 6 do dd[d].p[k], dd[d].s[k] = 1000 + i * k, k / 8 end
            end
            items[20000 + i] = dd
        end
        if packedForm then D.pack(ns.db) end
        local t = os.clock()
        D.prune(ns.realm, today)
        return (os.clock() - t) * 2000
    end
    local pr0, pr1 = prune(false), prune(true)
    print(("open days: per 10,000 items %.0f ms to pack, %.0f ms to unpack, %.0f ms to save again unchanged; a new day's prune %.0f ms (%.0f ms from tables) (Lua 5.1)")
        :format(tPack * 2000, tOpen * 2000, tRepack * 2000, pr1, pr0))
    for i = 1, 5000 do items[20000 + i] = nil end
    items[K1], items[K2] = nil, nil
    D.clearCache()
end

-- 0.2.111: ForeverSniperAPI.Market (version 3): the 14-day market value, as /snipe price shows it
do
    local API, V, D, P = ForeverSniperAPI, ns.Value, ns.Data, ns.Pricing
    local today = D.today() -- (the tests' clock is past the midnight the file started on)
    local MK, MG = 17101, 17102
    items[MK] = { name = "Market Moss", vendor = 100, classID = 7, quality = 1, stack = 20 }
    items[MG] = { name = "Market Belt", vendor = 100, gearLevel = 25, classID = 4, quality = 2 }
    local function hist(n, price)
        local h = {}
        for d = today - n + 1, today do
            h[d] = { p = { price, price + 200 }, s = { 0.1, 0.1 }, sold = 30, secs = 7200, gp = { price }, gn = { 3 } }
        end
        return h
    end
    ns.realm.items[MK] = hist(14, 50000)
    ns.realm.snap[MK] = { at = wall - 60, level = 1, sitU = 50000, sitC = 1, sitSince = wall - 60 }
    D.clearCache(); V.clear()
    local value, days, rate, trusted, seen, resale = API.Market(MK)
    local m = D.market(ns.realm, MK, today)
    local out = {}
    local realPrint = ns.print
    ns.print = function(t) out[#out + 1] = t end
    SlashCmdList.FOREVERSNIPER("price " .. MK)
    ns.print = realPrint
    check(value == m.value and table.concat(out, "\n"):find("14-day value " .. ns.money(value), 1, true),
        "Market: the value /snipe price shows: " .. tostring(value))
    check(days == m.days and days >= 13 and rate == V.of(MK, today).rate7 and trusted == (V.of(MK, today).market ~= nil) and trusted == true
        and resale == V.of(MK, today).market, "days, sale speed, trusted as a resale would be, and the resale value")
    check(seen == wall - 60, "last seen: the last full scan that listed it")
    ns.realm.snap[MK] = nil
    check(select(5, API.Market(MK)) == today * 86400, "no listing in the last scan: the start of its newest day")
    -- the 7-day speed (as shown), not the slower 2-day one buying uses
    for d = today - 1, today do ns.realm.items[MK][d].sold, ns.realm.items[MK][d].secs = 3, 14400 end
    D.clearCache(); V.clear()
    local r7 = select(3, API.Market(MK))
    check(r7 == V.of(MK, today).rate7 and r7 > V.of(MK, today).rate, "sale speed: the 7-day one")
    -- valued, but too slow for a resale: not trusted
    for d in pairs(ns.realm.items[MK]) do if type(d) == "number" then ns.realm.items[MK][d].sold = 0 end end
    D.clearCache(); V.clear()
    local vs, _, _, ts, _, rs = API.Market(MK)
    check(vs and V.of(MK, today).relist and ts == false and rs == nil, "valued but not sold enough: not trusted, no resale value")
    -- an error inside: nil, never the error
    local realRealm = ns.realm
    ns.realm = nil
    local e1, e2 = API.Market(MK)
    ns.realm = realRealm
    check(e1 == nil and e2 == nil, "an error inside: nil")
    -- 2 days of history: a value, not trusted
    ns.realm.items[MK] = hist(2, 50000)
    D.clearCache(); V.clear()
    local v2, d2, _, t2 = API.Market(MK)
    check(v2 and d2 == 2 and t2 == false, "2 days of history: a value, not trusted")
    -- a version: its own history only
    local function lk(sfx) return "|cff1eff00|Hitem:17102::::::::25|h[Market Belt " .. sfx .. "]|h|r" end
    ns.realm.items[MG] = hist(14, 90000)
    ns.realm.items[MG .. ":of the Owl"] = hist(14, 70000)
    D.clearCache(); V.clear()
    local owl, plain = D.market(ns.realm, MG .. ":of the Owl", today).value, D.market(ns.realm, MG, today).value
    check(owl ~= plain and API.Market(lk("of the Owl")) == owl and select(5, API.Market(lk("of the Owl"))) ~= nil,
        "a version's link: its own value")
    check(API.Market(lk("of the Bear")) == nil, "a version with no data of its own: nil, not the item's")
    check(API.Market(MG) == plain, "the plain id: the item's own")
    -- garbage: nil, never an error
    check(API.Market(nil) == nil and API.Market("x") == nil and API.Market({}) == nil and API.Market(-1) == nil
        and API.Market(0 / 0) == nil and API.Market(17999) == nil and API.Market("item:abc") == nil, "garbage: nil")
    -- cost: a tooltip's call
    local t0 = os.clock()
    for _ = 1, 1000 do API.Market(MK) end
    print(("ForeverSniperAPI.Market: %.1f us a call (Lua 5.1)"):format((os.clock() - t0) * 1000))
    ns.realm.items[MK], ns.realm.items[MG], ns.realm.items[MG .. ":of the Owl"] = nil, nil, nil
    D.clearCache(); V.clear()
end

-- 0.2.114: while a full scan needs the AH open (its answer awaited, its list read), both windows
-- are marked in red
do
    local U, W, Sc = ns.UI, ns.LedgerWindow, ns.Scan
    U.show(true)
    W.show(true)
    local real = Sc.state
    local function shown() return U.frame().alarm.shown, W.frame().alarm.shown end
    for _, st in ipairs({ "idle", "waiting", "reading", "evaluating" }) do
        Sc.state = st
        U.step() -- (each frame, from Core)
        local a, b = shown()
        local want = st == "waiting" or st == "reading"
        check(a == want and b == want, ("scan %s: red %s"):format(st, want and "on" or "off"))
    end
    Sc.state = "reading"
    tick(1, 0) -- through the game's per-frame driver
    check(U.frame().alarm.shown and W.frame().alarm.shown, "turned on by the per-frame step")
    Sc.state = real
    tick(1, 0)
    check(not U.frame().alarm.shown and not W.frame().alarm.shown, "and off again")
end

do -- 0.2.124: an item with a row of unknown version this look: its versions' units missing may be
    -- unread, not sold (whole batches were counted as sales, then listed "again" next scan)
    local function dayOf(key)
        local t = ns.realm.items[key]
        return t and t[ns.Data.today()] or {}
    end
    local function scan()
        ns.Scan.seenMark = nil -- (the test's list changes without a call)
        wall = wall + 30
        C_AuctionHouse.ReplicateItems()
        replicate[#replicate + 1] = { 6001, 1, 300, "z" } -- the answer: a list unlike the last
        clock = clock + 6
        local n = 0
        repeat tick(1, 0.016); n = n + 1 until ns.Scan.state == "idle" or n > 5000
    end
    replicate[#replicate + 1] = { SFX, 1, 900000, "d2", sfxLink(5) }
    replicate[#replicate + 1] = { SFX, 1, 900000, "d3", sfxLink(5) }
    replicate[#replicate + 1] = { SFX, 1, 700000, "h", sfxLink(9) }
    replicate[#replicate + 1] = { SFX, 1, 50, "g2", sfxLink(8), lazy = "never" }
    scan() -- a fresh look
    for i = #replicate, 1, -1 do
        local t = replicate[i][4]
        if replicate[i][1] == SFX and (t == "d3" or t == "h") then table.remove(replicate, i) end
    end
    local snap9, sold5, sold9 = ns.realm.snap[SFX .. ":9"], dayOf(SFX .. ":5").sold or 0, dayOf(SFX .. ":9").sold or 0
    check(snap9 ~= nil and ns.realm.snap[SFX .. ":5"] ~= nil, "setup: the versions were looked at")
    scan()
    check(ns.realm.snap[SFX .. ":9"] == snap9 and (dayOf(SFX .. ":9").sold or 0) == sold9,
        "a version missing while its item had unread rows: no sale, its last look kept")
    check((dayOf(SFX .. ":5").sold or 0) == sold5, "a version with a unit missing then: no sale either")
    for i = #replicate, 1, -1 do
        if replicate[i][1] == SFX then table.remove(replicate, i) end -- none left: every row read
    end
    scan()
    check(ns.realm.snap[SFX .. ":5"] == nil and (dayOf(SFX .. ":5").sold or 0) == sold5 + 2 -- (its two units left)
        and (dayOf(SFX .. ":9").sold or 0) == sold9 + 1, "every row read: the versions gone count as sold")
end

do -- 0.2.124: gear versions' sales taken out once at load, their prices kept
    local P, D = ns.Pricing, ns.Data
    local day = 20000
    local function mk()
        return { c = { day - 5, 5000, 0.5, 3, 7, 3600, 1, 1, 4800, 7 },
            [day] = { p = { 5100, 5200 }, s = { 0.5, 0.5 }, sold = 9, secs = 7200, gp = { 5000 }, gn = { 9 }, flips = 2 } }
    end
    local before = P.marketValue(mk(), day)
    local raw = { version = 1, realms = { ["R-x"] = { items = { ["900:of the Owl"] = mk(), [900] = mk() } } } }
    local ld = D.load(raw, day)
    local r = ld.realms["R-x"]
    local mv, plain = P.marketValue(r.items["900:of the Owl"], day), P.marketValue(r.items[900], day)
    check(mv.value == before.value and mv.days == before.days and mv.sold == 0 and mv.watched == 0 and mv.soldN == 0
        and mv.flips == 0 and r.salesRev == 2, "load: a version's sales out, its prices kept")
    check(plain.sold == before.sold and plain.soldN == before.soldN, "a plain item's sales kept")
    r.items["900:of the Owl"][day].sold, r.items["900:of the Owl"][day].secs = 3, 3600
    local ld2 = D.load(ld, day)
    check(ld2.realms["R-x"].items["900:of the Owl"][day].sold == 3, "only once")
    check(ld2.realms["R-x"].handDEs.ironfeather and ld2.realms["R-x"].handDEs.amysblanket
        and ld2.realms["R-x"].handDEs.ironfeather2 and ld2.realms["R-x"].handDE == nil, "the one-time repairs looked once each (marked done)")
end

do -- 0.2.124: the ledger is for snipes: older sales lose the units from elsewhere
    local G = ns.Ledger
    local now = 1700000000
    local l = G.clean({ buys = {}, mats = {}, expired = {}, posts = {}, sales = {
        { at = now, name = "Looted", qty = 2, net = 500, matched = 0 },
        { at = now, name = "Half", qty = 4, net = 1000, matched = 1, cost = 200 },
        { at = now, name = "Whole", qty = 2, net = 600, matched = 2, cost = 400 } } }, now)
    check(#l.sales == 2 and l.sales[1].name == "Half" and l.sales[1].qty == 1 and l.sales[1].net == 250
        and l.sales[2].qty == 2 and l.sales[2].net == 600, "saved sales: a looted item's out, a part sale scaled to the sniper's units")
end

do -- 0.2.125: a disenchant buy must pay for itself in the likeliest outcome (setting deLikely)
    local P, V = ns.Pricing, ns.Value
    local loot = { { 1, 0.75, 2, 3 }, { 2, 0.25, 1, 1 } } -- dust 2-3 (75%), an essence (25%)
    local function price(m) return m == 1 and 1000 or m == 2 and 40000 or nil end
    check(P.deValue(loot, price) == 11875 and P.deLikely(loot, price) == 2500,
        "likeliest outcome: 2.5 dust (2500), though the average is 11875")
    check(P.deLikely({ { 2, 0.5, 1, 1 }, { 1, 0.5, 1, 1 } }, price) == 1000, "equally likely: the one worth least")
    check(P.deLikely(loot, function(m) return m == 2 and 40000 or nil end) == nil, "its material unpriced: unknown")
    local s = {}
    for k, v in pairs(ns.db.settings) do s[k] = v end
    s.dePct, s.deLikely = 0.85, 1
    local v = { vendor = 0, de = 11875, deLikely = 2500, day = today }
    local lim, reason, worth = V.judge(v, s)
    check(lim == 2499 and reason == "disenchant" and worth == 11875, "on: pays at most the likely outcome less 1, valued at the average")
    v.vendor = 3000
    lim, reason = V.judge(v, s)
    check(reason == "vendor" and lim == 2999, "a vendor price above that cap wins")
    local realSells = ns.gameSells
    ns.gameSells = function() return false end -- no merchant buys it: judged again without the vendor
    v.id = 10231
    lim, reason = V.judge(v, s)
    check(reason == "disenchant" and lim == 2499, "judged again without the vendor price: still capped")
    ns.gameSells, v.id = realSells, nil
    v.vendor, v.deLikely = 0, nil
    check(V.judge(v, s) == nil, "likely outcome unknown: no disenchant deal")
    s.deLikely = 0
    lim, reason = V.judge(v, s)
    check(lim == math.floor(11875 * 0.85) and reason == "disenchant", "off: the average value as before")
    check(ns.Data.SETTINGS.deLikely[1] == 1, "on by default")
end

do -- 0.2.125: "Snipe: Resale" on the tooltip of what the sniper bought and you still hold
    local T, G = ns.Tooltip, ns.Ledger
    local saved = ns.realm.ledger
    ns.realm.ledger = { buys = {}, mats = {}, sales = {}, expired = {}, posts = {} }
    T.changed()
    G.bought(9788, "9788:of Power", "Raider's Belt of Power", 1, 450, "market", wall - 60)
    G.bought(2589, 2589, "Linen Cloth", 5, 100, "vendor", wall - 60)
    G.bought(10231, "10231:of the Tiger", "Engraved Cape of the Tiger", 1, 9000, "disenchant", wall - 60)
    local lines = {}
    local function tip(name)
        lines = {}
        return { GetItem = function() return name end, AddLine = function(_, t) lines[#lines + 1] = t end,
            GetPrimaryTooltipInfo = function() return { getterName = "GetBagItem" } end }
    end
    _G.C_AddOns = _G.C_AddOns or {}
    local realLoaded = C_AddOns.IsAddOnLoaded
    C_AddOns.IsAddOnLoaded = function(a) return a == "SkillRoute" end
    T.add(tip("Raider's Belt of Power"))
    check(#lines == 3 and lines[1] == " " and lines[2] == "|cff9aa3adSnipe:|r " .. T.color("market") .. "Resale|r" and lines[3] == " ",
        "a resale buy still held: a blank line after the game's, Snipe: in grey, the tag in its row colour, a blank line before SkillRoute's")
    check(T.color("market") == "|cff9cc7ff" and T.color("disenchant") == "|cffc9a8ff", "the deal rows' tag colours")
    T.add(tip("Linen Cloth"))
    check(lines[2]:find("Vendor", 1, true), "a vendor flip")
    T.add(tip("Engraved Cape of the Tiger"))
    check(lines[2]:find("Disenchant", 1, true), "a disenchant buy")
    T.add(tip("Raider's Belt of the Bear"))
    check(#lines == 0, "another suffix of the same item: no line")
    C_AddOns.IsAddOnLoaded = function() return false end
    T.add(tip("Linen Cloth"))
    check(#lines == 2 and lines[1] == " ", "without SkillRoute: no blank line after")
    local L = ns.realm.ledger
    G.sold(L, "Linen Cloth", 5, 400, wall)
    G.changed()
    T.add(tip("Linen Cloth"))
    check(#lines == 0, "all sold: the line goes")
    G.bought(9788, "9788:of Power", "Raider's Belt of Power", 1, 450, "vendor", wall - 30)
    T.add(tip("Raider's Belt of Power"))
    check(lines[2]:find("Vendor", 1, true), "bought again under another tag: the latest buy's")
    -- registered with the game's tooltip post-call when it has one (no function hooks)
    local got
    _G.TooltipDataProcessor = { AddTooltipPostCall = function(kind, fn) got = { kind, fn } end }
    local realEnum = _G.Enum
    _G.Enum = setmetatable({ TooltipDataType = { Item = 0 } }, { __index = realEnum })
    check(T.register() == "post-call" and got[1] == 0, "registered as an item tooltip post-call")
    got[2](tip("Raider's Belt of Power"))
    check(lines[2] and lines[2]:find("Vendor", 1, true), "the post-call adds the line")
    _G.TooltipDataProcessor, _G.Enum = nil, realEnum
    C_AddOns.IsAddOnLoaded = realLoaded
    ns.realm.ledger = saved
    T.changed()
end

do -- 0.2.125: the Commands window lists every /snipe command, described on hover
    local C = ns.Commands
    local core = assert(io.open("Core.lua")):read("*a")
    local listed = {}
    for _, c in ipairs(C.LIST) do
        listed[c[1]:match("^/snipe (%S+)") or ""] = true
        check(type(c[2]) == "string" and #c[2] > 10, "described: " .. c[1])
    end
    local missing = {}
    for cmd in core:gmatch('cmd == "(%w+)"') do
        if not listed[cmd] then missing[#missing + 1] = cmd end
    end
    check(#missing == 0 and listed[""], "every command the slash handler takes is listed: " .. table.concat(missing, ", "))
    local out = {}
    local realPrint = ns.print
    ns.print = function(m) out[#out + 1] = m end
    SlashCmdList.FOREVERSNIPER("nonsense")
    ns.print = realPrint
    check(out[1] == C.usage() and out[1]:find("ledger chat", 1, true) and out[1]:find("reset yes", 1, true),
        "the usage line comes from the same list")
    local U = ns.UI
    U.frame()
    local pts = U.commandsButton.points or {}
    check(pts[1] and pts[1][1] == "RIGHT" and pts[1][3] == "LEFT",
        "a Commands button left of Report")
    U.commandsButton.scripts.OnClick()
    check(C.isShown() and #C.rows() == #C.LIST, "it opens the window, a row per command")
    local row = C.rows()[9]
    local tipText = {}
    local realTip = GameTooltip
    _G.GameTooltip = { SetOwner = function() end, SetText = function(_, t) tipText[#tipText + 1] = t end,
        AddLine = function(_, t) tipText[#tipText + 1] = t end, Show = function() end, Hide = function() end }
    row.scripts.OnEnter(row)
    check(tipText[1] == "/snipe price <item>" and tipText[2] == C.LIST[9][2], "hover: the command and what it does")
    _G.GameTooltip = realTip
    local opened
    local realOpen = _G.ChatFrame_OpenChat
    _G.ChatFrame_OpenChat = function(t) opened = t end
    row.scripts.OnClick(row)
    check(opened == "/snipe price ", "click: into the chat box, the item for you to add (nothing runs)")
    C.toChat("/snipe census [levels]")
    check(opened == "/snipe census", "optional parts left out")
    _G.ChatFrame_OpenChat = realOpen
    U.commandsButton.scripts.OnClick()
    check(not C.isShown(), "the button closes it again")
end

do -- 0.2.125: resale confidence, and what past resales teach it
    local P, G, U, Dl = ns.Pricing, ns.Ledger, ns.UI, ns.Deals
    check(near(P.confidence(2, 86400, 1, 3), 0.9688, 0.001), "2/day over a day watched: one sale in 3 days, ~97%")
    check(near(P.confidence(0.1, 7 * 86400, 2, 3), 0.1136, 0.001), "slow: two in 3 days, ~11%")
    check(P.confidence(2, 86400, 4, 3) < P.confidence(2, 86400, 1, 3), "more units ahead: lower")
    check(P.confidence(2, 3600, 1, 3) < P.confidence(2, 7 * 86400, 1, 3), "the same speed over a short watch: less sure")
    check(P.confidence(500, 7 * 86400, 1, 3) == P.CONF_MAX, "never shown as certain")
    check(P.confidence(2, nil, 1, 3) == nil and P.confidence(2, 0, 1, 3) == nil, "no watched time: unknown")
    -- a fast seller: no underflow (p^r is 0 in doubles), and the units ahead still count
    check(P.confidence(58834, 7 * 86400, 20, 3) == P.CONF_MAX and P.confidence(58834, 7 * 86400, 1e6, 3) == 0
        and P.confidence(58834, 7 * 86400, 177000, 3) > 0.05 and P.confidence(58834, 7 * 86400, 177000, 3) < 0.5,
        "58,834/day: 20 units sure, a million not, 177,000 about the mean")
    check(near(P.confidence(300, 2 * 86400, 900, 3), 0.505, 0.01), "near the mean: about even")
    check(near(P.lgamma(5), math.log(24), 1e-12) and near(P.lgamma(0.5), 0.5 * math.log(math.pi), 1e-12), "log gamma")
    check(P.confBand(0.1) == 1 and P.confBand(0.4) == 2 and P.confBand(0.9) == 4 and P.confBand(0.99) == 5, "bands")
    check(P.confLearned(0.9, nil) == 0.9 and near(P.confLearned(0.9, { n = 20, hits = 10, pred = 18 }), 0.9 - 0.4 * 20 / 30, 1e-9),
        "learned: moved toward the band's hit rate, by its weight against the model's")
    check(P.confLearned(0.9, { n = 1000, hits = 0, pred = 900 }) == 0.01, "kept within 1-99%")
    -- a deal carries its confidence: its version's units listed at or under it go first
    local saved, calib = ns.realm.ledger, ns.realm.calib
    ns.realm.ledger, ns.realm.calib = { buys = {}, mats = {}, sales = {}, expired = {}, posts = {} }, nil
    local mf = ns.db.settings.minProfit
    ns.db.settings.minProfit = 10000
    local val = { market = 90000, vendor = 0, rate = 2, rate7 = 2, watched = 86400, soldN = 9, m = { sold = 2 } }
    local cd = Dl.evaluate(14010, "item", { { u = 52054, c = 1, auctionID = 1 }, { u = 90000, c = 2, auctionID = 4 } },
        val, ns.db.settings, 1e9)
    check(cd and cd.ahead == 2 and near(cd.conf, P.confidence(2, 86400, 3, ns.db.settings.sellDays), 1e-9)
        and cd.confModel == cd.conf and cd.sold == 2, "gear: the 2 copies at its price sell first: 3 to sell")
    local cc = Dl.evaluate(COMMODITY, "commodity", { { u = 8000, c = 20 }, { u = 19000, c = 5 }, { u = 25000, c = 9 } },
        { market = 20000, vendor = 0, rate = 100, watched = 86400, m = { sold = 100 } }, ns.db.settings, 1e9)
    check(cc and cc.qty == 20 and cc.ahead == 5 and near(cc.confModel, P.confidence(100, 86400, 25, ns.db.settings.sellDays), 1e-9),
        "commodity: its own 20 and the 5 under its price")
    check(U.seen(cd):find(U.confText(cd.conf), 1, true) == 1 and U.seen(cd):find("9 sold", 1, true), "the Seen column leads with it")
    check(U.confLine(cd):find("3 units to sell", 1, true) == nil and U.confLine(cd):find("1 unit to sell, 2 listed at or under it ahead", 1, true),
        "the tooltip says what it rests on: " .. U.confLine(cd))
    check(not U.confLine(cd):find("the model said", 1, true), "nothing learned yet: no note of it")
    -- minConfidence: a resale under it is no deal
    ns.db.settings.minConfidence = 99
    local none, why = Dl.evaluate(14010, "item", { { u = 52054, c = 1, auctionID = 1 }, { u = 90000, c = 2, auctionID = 4 } },
        val, ns.db.settings, 1e9)
    check(none == nil and why == "confidence below minimum", "minConfidence 99: refused")
    none, why = Dl.evaluate(COMMODITY, "commodity", { { u = 8000, c = 2 }, { u = 50000, c = 5 } },
        { market = 60000, vendor = 0, rate = 1, watched = 86400 }, ns.db.settings, 1e9)
    check(none == nil and why == "confidence below minimum", "and a commodity")
    ns.db.settings.minConfidence = 0
    -- the evidence a resale buy keeps, and its outcome
    local ev = ns.Buy.evidence(cd.auctions[1])
    check(ev and ev.conf == cd.confModel and ev.market == 90000 and ev.ahead == 2 and ev.days == ns.db.settings.sellDays
        and ev.watched == 86400 and ev.soldN == 9 and G.validEvidence(ev), "a resale's evidence")
    check(ns.Buy.evidence({ reason = "vendor", confModel = 0.5, market = 1 }) == nil, "none for other buys")
    G.bought(14010, 14010, "Test Gear", 1, 52054, "market", wall - 3600, ev)
    G.bought(14010, 14010, "Test Gear", 1, 52054, "market", wall - 3600, { conf = 0.9, market = 90000, days = 3 })
    G.bought(14011, 14011, "Cheap Sold", 1, 50000, "market", wall - 3600, { conf = 0.3, market = 90000, days = 3 })
    G.bought(14012, 14012, "Never Sold", 1, 50000, "market", wall - 5 * 86400, { conf = 0.75, market = 90000, days = 3 })
    G.bought(14013, 14013, "Bad Ev", 1, 50000, "market", wall, { conf = 2, market = 90000, days = 3 })
    local L = ns.realm.ledger
    check(L.buys[5].ev == nil, "bad evidence is not kept")
    local hitNet = math.floor(0.9 * 90000 * 0.95)
    G.sold(L, "Test Gear", 1, hitNet, wall) -- at 90% of the market after the cut: a hit
    G.sold(L, "Test Gear", 1, hitNet - 1, wall) -- a copper under: a miss
    G.sold(L, "Cheap Sold", 1, 90000, wall, true) -- to a vendor: a miss
    check(L.buys[1].ev.out == 1 and L.buys[2].ev.out == 0 and L.buys[3].ev.out == 0, "outcomes from the sales")
    check(L.buys[4].ev.out == nil, "still unsold, window not checked yet")
    G.settleEvidence(wall)
    check(L.buys[4].ev.out == 0, "its window (3 days + 1) ran out: a miss")
    local cb = ns.realm.calib
    local want = {} -- band -> { n, hits, pred }
    for _, o in ipairs({ { ev.conf, 1 }, { 0.9, 0 }, { 0.3, 0 }, { 0.75, 0 } }) do
        local w = want[P.confBand(o[1])] or { 0, 0, 0 }
        want[P.confBand(o[1])] = w
        w[1], w[2], w[3] = w[1] + 1, w[2] + o[2], w[3] + o[1]
    end
    local same = true
    for i = 1, #P.CONF_BANDS + 1 do
        local w, r = want[i], cb[i]
        if (w == nil) ~= (r == nil) or (w and not (r.n == w[1] and r.hits == w[2] and near(r.pred, w[3], 1e-9))) then same = false end
    end
    local b4 = P.confBand(0.9)
    check(same, "each outcome added once to its band")
    G.sold(L, "Test Gear", 1, hitNet, wall)
    G.settleEvidence(wall + 99 * 86400)
    check(cb[b4].n == want[b4][1], "never twice")
    -- learned: the deal's shown confidence moves with its band's record
    cb[P.confBand(cd.confModel)] = { n = 30, hits = 6, pred = 30 * cd.confModel }
    local cd2 = Dl.evaluate(14010, "item", { { u = 52054, c = 1, auctionID = 1 }, { u = 90000, c = 2, auctionID = 4 } },
        val, ns.db.settings, 1e9)
    check(cd2.confModel == cd.confModel and near(cd2.conf, P.confLearned(cd.confModel, cb[P.confBand(cd.confModel)]), 1e-9)
        and cd2.conf < cd.confModel - 0.3, "a band whose resales mostly failed: shown lower")
    check(U.confLine(cd2):find("the model said", 1, true), "and the tooltip says so")
    local lines = {}
    G.confReport(function(l) lines[#lines + 1] = l end)
    local all = table.concat(lines, "\n")
    check(all:find("30 resales, 6 sold at ~market in time (20%", 1, true) and all:find("0-40%: 1 resales", 1, true),
        "/snipe report: each band's record: " .. all)
    -- saved data: evidence and the record checked
    local raw = { version = 1, realms = { x = { items = {}, calib = { [1] = { n = 2, hits = 1, pred = 0.5 }, [2] = { n = 1, hits = 3, pred = 0.5 },
        [9] = { n = 1, hits = 0, pred = 0 } } } } }
    local db = ns.Data.load(raw, today)
    check(db.realms.x.calib[1] and db.realms.x.calib[2] == nil and db.realms.x.calib[9] == nil, "saved record checked")
    local cl = G.clean({ buys = { { at = wall, name = "A", qty = 1, cost = 1, left = 1, ev = { conf = 0.5, market = 1, days = 3, out = 1 } },
        { at = wall, name = "B", qty = 1, cost = 1, left = 1, ev = { conf = "x" } } } }, wall)
    check(#cl.buys == 2 and cl.buys[1].ev.out == 1 and cl.buys[2].ev == nil, "saved evidence checked; a bad one dropped, its buy kept")
    ns.db.settings.minProfit = mf
    ns.realm.ledger, ns.realm.calib = saved, calib
end

do -- 0.2.128: the Snipe line only on items in your bags; after an unsold post, what to do now
    local T, G = ns.Tooltip, ns.Ledger
    local saved = ns.realm.ledger
    ns.realm.ledger = { buys = {}, mats = {}, sales = {}, expired = {}, posts = {} }
    local L = ns.realm.ledger
    T.changed()
    G.bought(9788, 9788, "Ironfeather Leggings", 2, 14000, "disenchant", wall - 3600)
    local lines = {}
    local function tip(name, getter, owner)
        lines = {}
        return { GetItem = function() return name end,
            AddLine = function(_, t, _, _, _, wrap) lines[#lines + 1] = t; lines.wrap = wrap end,
            GetPrimaryTooltipInfo = getter ~= false and function() return getter and { getterName = getter } or {} end or nil,
            GetOwner = function() return owner end }
    end
    _G.C_AddOns = _G.C_AddOns or {}
    local realLoaded = C_AddOns.IsAddOnLoaded
    C_AddOns.IsAddOnLoaded = function() return false end
    T.add(tip("Ironfeather Leggings", "GetBagItem"))
    check(lines[2] and lines[2]:find("Disenchant", 1, true), "in your bags: the buy's tag")
    for _, g in ipairs({ "GetHyperlink", "GetItemByID", "GetInboxItem", "GetAuctionItem" }) do
        T.add(tip("Ironfeather Leggings", g))
        check(#lines == 0, "not from the bags (" .. g .. "): no line")
    end
    -- no tooltip data: the owner says (a bag slot button, or a ContainerFrame's child)
    T.add(tip("Ironfeather Leggings", false, { GetBagID = function() return 0 end }))
    check(#lines == 2, "owner with a bag id: a bag slot")
    T.add(tip("Ironfeather Leggings", false, { GetParent = function() return { GetName = function() return "ContainerFrame3" end } end }))
    check(#lines == 2, "owner in a ContainerFrame: a bag slot")
    T.add(tip("Ironfeather Leggings", nil, { GetParent = function() return { GetName = function() return "AuctionFrame" end } end }))
    check(#lines == 0, "data without a getter, owner elsewhere: no line")
    T.add(tip("Ironfeather Leggings", false, nil))
    check(#lines == 0, "no data, no owner: no line")
    -- posted: the units on the AH are not in the bags
    local p1 = G.posted({ id = 9788, key = 9788, name = "Ironfeather Leggings", qty = 1, unit = 80000, at = wall - 1800 })
    T.add(tip("Ironfeather Leggings", "GetBagItem"))
    check(#lines == 2, "one of two posted: the other still held")
    local p2 = G.posted({ id = 9788, key = 9788, name = "Ironfeather Leggings", qty = 1, unit = 80000, at = wall - 1800 })
    T.add(tip("Ironfeather Leggings", "GetBagItem"))
    check(#lines == 0, "both posted: a copy in your bags from elsewhere gets no line")
    -- one comes back unsold: advice from the numbers now
    G.endPost(p2, "expired", wall - 60)
    L.expired[#L.expired + 1] = { at = wall - 60, name = "Ironfeather Leggings", key = 9788, qty = 1 }
    G.changed()
    local V, D, Dl = ns.Value, ns.DE, ns.Deals
    local realOf, realKnown, realConf, realVP, realSP = V.of, D.known, Dl.confidence, ns.vendorPrice, ns.sellPrice
    local realSnap, realGear = ns.realm.snap, V.isGear
    local val, chance, vendor, known = { relist = 72000, rate = 2, watched = 86400 * 7, de = 90000 }, 0.8, 33600, true
    local asked = 0
    V.of = function() asked = asked + 1 return val end
    V.isGear = function() return true end
    D.known = function() return known end
    Dl.confidence = function(rate, watched, need) return chance, chance end
    ns.vendorPrice = function() return vendor end
    ns.sellPrice = function() return 33600 end
    ns.realm.snap = { [9788] = { sitU = 70000 } }
    local s = ns.db.settings
    local lost = ns.Pricing.lostDeposit(33600, s)
    local st = T.state("Ironfeather Leggings")
    check(st and st.units == 1 and st.expired == 1, "one held, back unsold once")
    -- an expiry from before this buy (an older, sold-out buy of it) is not this one's
    table.insert(L.buys, 1, { at = wall - 90000, id = 9788, key = 9788, name = "Ironfeather Leggings", qty = 1, left = 0,
        cost = 9000, reason = "market" })
    table.insert(L.expired, 1, { at = wall - 80000, name = "Ironfeather Leggings", key = 9788, qty = 1 })
    T.changed()
    check(T.state("Ironfeather Leggings").expired == 1, "an expiry before the units held were bought: not counted")
    table.remove(L.buys, 1)
    table.remove(L.expired, 1)
    -- sold, its mail not read yet: not in the bags
    p1.state, p1.waiting = "sold", true
    T.changed()
    check(T.state("Ironfeather Leggings").units == 1, "a sale waiting on its mail: still off the bags")
    p1.state, p1.waiting = "live", nil
    T.changed()
    st = T.state("Ironfeather Leggings")
    -- relist at 69g 99s 00c..: 0.8 x net + 0.2 x 9g (disenchant) - lost
    local price = 69900
    local ah = math.floor(chance * math.floor(price * 0.95) + (1 - chance) * 90000 - lost)
    local tag, why = T.advise(st)
    check(tag == (ah >= 90000 and "market" or "disenchant"), "relist against disenchanting: " .. tostring(tag) .. " " .. ah)
    val.de = 30000
    tag, why = T.advise(st)
    check(tag == "market" and why:find("relist at 6g 99s", 1, true) and why:find("80% to sell", 1, true)
        and why:find("cheapest 7g 00s", 1, true), "a relist beats a vendor's 3g 36s: Resale, at Post next's price: " .. why)
    chance = 0.01
    tag, why = T.advise(st)
    check(tag == "vendor" and why:find("a vendor pays 3g 36s", 1, true) and why:find("1% to sell", 1, true),
        "a relist that rarely sells: Vendor: " .. why)
    val.de = 50000
    tag, why = T.advise(st)
    check(tag == "disenchant" and why:find("disenchanting gives about 5g 00s", 1, true), "disenchanting pays more: Disenchant")
    known = false
    tag = T.advise(st)
    check(tag == "vendor", "you can't disenchant: not offered")
    known = true
    -- the AH is low now: a relist at the usual price would win
    chance, val.de = 0.8, nil
    ns.realm.snap[9788].sitU = 30000
    val.relist = 72000
    tag, why = T.advise(st)
    local lowAh = math.floor(0.8 * math.floor(29900 * 0.95) + 0.2 * 33600 - lost)
    check(lowAh < 33600 and tag == "hold" and why:find("cheapest 3g 00s, usually 7g 20s", 1, true), "the AH is low: Hold: " .. why)
    -- Hold needs both: the AH low now (cheapest under 90% of usual) and a relist at usual winning
    local function w(p) return math.floor(0.8 * math.floor(p * 0.95) + 0.2 * 33600 - lost) end
    local usual = 33600
    while w(usual) < 33600 do usual = usual + 100 end
    ns.realm.snap[9788].sitU = usual - 1000 -- relist at usual - 11s: over 90% of usual, loses to the vendor
    val.relist = usual
    tag = T.advise(st)
    check(w(usual - 1100) < 33600 and usual - 1100 > usual * 0.9 and tag == "vendor",
        "not low enough to wait for (over 90% of usual): the best other way")
    ns.realm.snap[9788].sitU = 20000
    val.relist = usual - 200
    tag = T.advise(st)
    check(w(usual - 200) < 33600 and tag == "vendor", "low, but even its usual price loses to the vendor: no Hold")
    -- nothing known
    ns.realm.snap = {}
    val = { de = nil }
    tag, why = T.advise(st)
    check(tag == "vendor" and why:find("no AH price known", 1, true), "no AH price: the vendor")
    vendor = 0
    tag = T.advise(st)
    check(tag == "hold", "nothing pays at all: hold")
    -- none listed: its usual price, nothing undercut
    val = { relist = 50000, rate = 1, watched = 86400 }
    tag, why = T.advise(st)
    check(tag == "market" and why:find("relist at 5g 00s (none listed)", 1, true), "none listed: the usual price")
    -- the line: advice tag, then why on a wrapped line; kept until a scan or a ledger change
    vendor = 0
    asked = 0
    T.add(tip("Ironfeather Leggings", "GetBagItem"))
    check(lines[2] == "|cff9aa3adSnipe:|r " .. T.color("market") .. "Resale|r" and lines[3]:find("^|cff9aa3adunsold once: relist")
        and lines.wrap == true and asked == 1, "advice on the tooltip, its reason wrapped beneath")
    T.add(tip("Ironfeather Leggings", "GetBagItem"))
    check(asked == 1, "the next hover reuses it")
    ns.realm.scans = (ns.realm.scans or 0) + 1
    T.add(tip("Ironfeather Leggings", "GetBagItem"))
    check(asked == 2, "a new scan: worked out again")
    check(T.color("hold") == "|cff8cd99e", "Hold's own colour")
    -- vendored or disenchanted (Disenchant next takes it off its buy): the line goes
    L.buys[1].left = 1
    G.changed()
    T.add(tip("Ironfeather Leggings", "GetBagItem"))
    check(#lines == 0, "the held unit gone (vendor, disenchant): no line")
    V.of, D.known, Dl.confidence, ns.vendorPrice, ns.sellPrice = realOf, realKnown, realConf, realVP, realSP
    ns.realm.snap, V.isGear = realSnap, realGear
    C_AddOns.IsAddOnLoaded = realLoaded
    ns.realm.ledger = saved
    T.changed()
end

do -- 0.2.129: expiry mails of items the sniper never bought are not the ledger's
    local G = ns.Ledger
    local saved = ns.realm.ledger
    ns.realm.ledger = { buys = {}, mats = {}, sales = {}, expired = {}, posts = {}, seen = {} }
    local L = ns.realm.ledger
    G.bought(9788, 9788, "Murkwater Gauntlets", 1, 9500, "market", wall - 3600)
    _G.AUCTION_EXPIRED_MAIL_SUBJECT = "Auction expired: %s"
    local box = {
        { subject = "Auction expired: Waylaid Crate: Expert Parts", daysLeft = 29.9, items = { { name = "Waylaid Crate: Expert Parts", count = 1 } } },
        { subject = "Auction expired: Lesser Nether Essence (3)", daysLeft = 29.9, items = { { name = "Lesser Nether Essence", count = 3 } } },
        { subject = "Auction expired: Murkwater Gauntlets", daysLeft = 29.9, items = { { name = "Murkwater Gauntlets", count = 1 } } },
    }
    _G.GetInboxNumItems = function() return #box, #box end
    _G.GetInboxHeaderInfo = function(i) return nil, nil, "Auction House", box[i].subject, 0, 0, box[i].daysLeft, #box[i].items end
    _G.GetInboxInvoiceInfo = function() end
    _G.GetInboxItem = function(i, j) local it = box[i].items[j] if it then return it.name, 1, nil, it.count end end
    G.readInbox()
    check(#L.expired == 1 and L.expired[1].name == "Murkwater Gauntlets" and L.expired[1].key == 9788,
        "only the sniper's item's expiry is recorded, not your own posts of a crate or an essence")
    local names = {}
    for _, it in ipairs((G.items(wall))) do names[it.name] = true end
    check(names["Murkwater Gauntlets"] and not names["Waylaid Crate: Expert Parts"] and not names["Lesser Nether Essence"],
        "no empty ledger rows for them")
    -- ones saved before: dropped when the ledger loads
    L.expired[#L.expired + 1] = { at = wall - 60, name = "Waylaid Crate: Expert Parts", qty = 1 }
    G.deMat({ from = "Murkwater Gauntlets", cost = 100, recs = {} }, 10998, "Lesser Astral Essence", 1, wall - 50)
    L.expired[#L.expired + 1] = { at = wall - 40, name = "Lesser Astral Essence", key = 10998, qty = 1 }
    G.clean(L, wall)
    check(#L.expired == 2 and L.expired[1].name == "Murkwater Gauntlets" and L.expired[2].name == "Lesser Astral Essence",
        "saved expiries of items never bought go; a disenchanted material's stays")
    _G.GetInboxNumItems, _G.GetInboxHeaderInfo, _G.GetInboxInvoiceInfo, _G.GetInboxItem, _G.AUCTION_EXPIRED_MAIL_SUBJECT = nil, nil, nil, nil, nil
    ns.realm.ledger = saved
    G.rebuild()
    G.changed()
end

do -- 0.2.129: DE risk (deWorstLoss): a disenchant buy's low roll may lose at most this much
    local P, V, U, Dl = ns.Pricing, ns.Value, ns.UI, ns.Deals
    local row = P.deLikelyRow({ { 1, 0.75, 2, 3 }, { 2, 0.25, 1, 1 } }, function(m) return m == 1 and 1000 or 40000 end)
    check(row.mat == 1 and row.lo == 2 and row.hi == 3 and row.per == 1000 and row.chance == 0.75 and row.v == 2500,
        "the likeliest outcome: its material, fewest, most and price")
    local tie = P.deLikelyRow({ { 2, 0.5, 1, 1 }, { 1, 0.5, 1, 1 } }, function(m) return m == 1 and 1000 or 40000 end)
    check(tie.mat == 1, "equally likely: the one worth less (as deLikely)")
    local s = {}
    for k, v in pairs(ns.db.settings) do s[k] = v end
    check(ns.Data.SETTINGS.deWorstLoss[1] == 50000, "5g by default")
    -- Warbear Helm: 1-2 Nexus Crystal (always), 67g 92s 50c each after the cut
    s.dePct, s.deLikely, s.deWorstLoss = 0.85, 1, 50000
    local v = { vendor = 0, de = 1018875, deLikely = 1018875, deLow = 679250, day = today }
    local lim, reason = V.judge(v, s)
    check(lim == 679250 + 50000 and reason == "disenchant", "capped at the low roll plus 5g: 72g 92s 50c")
    s.deWorstLoss = 150000
    lim = V.judge(v, s)
    check(lim == 829250, "15g: an 81g 99s helm can be bought (its low roll loses 14g 06s)")
    s.deWorstLoss = 0
    check(V.judge(v, s) == 679250, "0: every roll must pay")
    s.deWorstLoss, s.deLikely = 50000, 0
    check(V.judge(v, s) == 729250, "with deLikely off the low roll still caps it")
    v.deLow = nil
    check(V.judge(v, s) == math.floor(1018875 * 0.85), "low roll unknown: no cap from it")
    s.deLikely = 1
    v.deLow, v.deLikely = 2000, 2500 -- greens: a 2-3 dust roll; the likely cap stays the tighter
    v.de = 11875
    check(V.judge(v, s) == 2499, "a green: its dust roll is within 5g, the likely outcome still caps it")
    -- from SkillRoute's loot: V.of carries the low roll; /snipe price and the deal's hover show the rolls
    local HELM, CRY = 19950, 20725
    local savedC, savedH = ns.realm.items[CRY], ns.realm.items[HELM]
    local day = ns.Data.today()
    local hh = {}
    for d = day - 4, day do hh[d] = { p = { 715000 }, s = { 0.1 } } end
    ns.realm.items[CRY], ns.realm.items[HELM] = hh, nil
    local realSR, realName = _G.SkillRouteAPI, C_Item and C_Item.GetItemNameByID
    _G.SkillRouteAPI = { version = 1, DisenchantOf = function(id) return id == HELM and 9 or nil end,
        NeverDisenchant = function() return false end,
        DisenchantLoot = function(k) return k == 9 and { { CRY, 1, 1, 2 } } or nil end, AHPrice = function() return nil end }
    _G.C_Item = _G.C_Item or {}
    C_Item.GetItemNameByID = function(id) return id == CRY and "Nexus Crystal" or nil end
    ns.Data.clearCache(); V.clear()
    local vv = V.of(HELM, day)
    local per = math.floor(715000 * 0.95)
    check(vv.deLow == per and V.deRoll(HELM).hi == 2, "V.of: the low roll is one crystal after the cut")
    local lines = U.rollLines(HELM, 819900)
    local text = table.concat(lines, "\n")
    check(lines[1]:find("likeliest result %(100%%%): 1%-2 x Nexus Crystal") and text:find("1 x: 67g 92s (-14g 06s)", 1, true)
        and text:find("2 x: 135g 85s (+53g 86s)", 1, true) and text:find("low roll loses 14g 06s: over DE risk 5g 00s", 1, true),
        "the rolls, what each makes or loses, and the cap:\n" .. text)
    ns.db.settings.deWorstLoss, ns.db.settings.dePct = 150000, 0.85
    check(table.concat(U.rollLines(HELM, 819900), "\n"):find("within DE risk 15g 00s", 1, true), "within the cap: allowed")
    check(table.concat(U.rollLines(HELM), "\n"):find("a buy may pay up to 82g 92s", 1, true), "no price: what a buy may pay")
    local said = {}
    local realPrint = ns.print
    ns.print = function(m) said[#said + 1] = m end
    SlashCmdList.FOREVERSNIPER("price " .. HELM)
    ns.print = realPrint
    check(table.concat(said, "\n"):find("1 x: 67g 92s", 1, true), "/snipe price shows the rolls")
    -- the slider: 50s steps, at once: a deal over the new cap leaves; raised, held-back items come back
    local shownRisk = {}
    U.riskSlider.SetValue = function(_, v) shownRisk.v = v end
    U.riskSlider.SetMinMaxValues = function(_, lo, hi) shownRisk.hi = hi end
    ns.db.settings.deWorstLoss = 300000
    U.syncSettings()
    check(shownRisk.v == 300000 and shownRisk.hi == 300000, "the DE risk slider shows the setting (its range grows past 20g)")
    ns.db.settings.deWorstLoss = 50000
    U.syncSettings()
    check(shownRisk.v == 50000 and shownRisk.hi == U.RISK_TOP, "and back to 0-20g")
    local held = 0
    local realForget = ns.Browse.forgetAll
    ns.Browse.forgetAll = function() held = held + 1 end
    Dl.clear()
    items[HELM] = { name = "Warbear Helm", vendor = 25199, gearLevel = 56, classID = 4, quality = 4 }
    ns.db.settings.deWorstLoss = 150000
    searchResults[HELM] = { item = { { 819900, 1, 9950 } } }
    Dl.check(HELM, true)
    tick(10)
    local d = Dl.get(HELM)
    check(d and d.reason == "disenchant" and d.unit == 819900, "at 15g the helm at 81g 99s is a disenchant deal")
    local tipLines = {}
    local realTip = _G.GameTooltip
    _G.GameTooltip = setmetatable({ AddLine = function(_, t) tipLines[#tipLines + 1] = t end, SetText = function() end },
        { __index = function() return function() end end })
    local r1 = U.rows()[1]
    U.fillRow(r1, d)
    r1.frame.scripts.OnEnter(r1.frame)
    r1.frame.scripts.OnLeave(r1.frame)
    _G.GameTooltip = realTip
    check(table.concat(tipLines, "\n"):find("low roll loses", 1, true), "the deal's hover shows its rolls")
    local cands = {}
    local realCand = Dl.candidate
    Dl.candidate = function(id) cands[#cands + 1] = id end
    U.riskSlider.scripts.OnValueChanged(U.riskSlider, 201300)
    check(ns.db.settings.deWorstLoss == 200000 and Dl.get(HELM) and held == 1, "raised to 20g: the helm stays, held items looked at again")
    U.riskSlider.scripts.OnValueChanged(U.riskSlider, 52000)
    check(ns.db.settings.deWorstLoss == 50000 and not Dl.get(HELM) and cands[1] == HELM and held == 1,
        "lowered to 5g: the helm leaves at once, checked again")
    Dl.candidate, ns.Browse.forgetAll = realCand, realForget
    ns.db.settings.deWorstLoss = 50000
    _G.SkillRouteAPI, C_Item.GetItemNameByID = realSR, realName
    ns.realm.items[CRY], ns.realm.items[HELM] = savedC, savedH
    ns.Data.clearCache(); V.clear(); Dl.clear()
end

do -- 0.2.129: a Disenchant you cast yourself on an item the sniper bought is recorded too
    local E, G = ns.DE, ns.Ledger
    local led = ns.realm.ledger
    ns.realm.ledger = G.clean(nil, wall)
    local L = ns.realm.ledger
    G.bought(252486, 252486, "Ironfeather Leggings", 2, 1439994, "disenchant", wall - 60)
    local bags = { [0] = {}, {}, {}, {}, {} }
    local realC, realIPS = _G.C_Container, _G.IsPlayerSpell
    _G.IsPlayerSpell = function(id) return id == 13262 end
    _G.NUM_BAG_SLOTS = 4
    _G.C_Container = { GetContainerNumSlots = function(b) return bags[b] and 16 or 0 end,
        GetContainerItemInfo = function(b, sl) return bags[b] and bags[b][sl] end }
    local link = "|cffa335ee|Hitem:252486::::::::|h[Ironfeather Leggings]|h|r"
    bags[0][2] = { itemID = 9999, hyperlink = "|Hitem:9999|h[Rock]|h", isLocked = true } -- on the cursor: not ours
    bags[1][4] = { itemID = 252486, hyperlink = link, isLocked = true }
    E.armed = nil
    fire("UNIT_SPELLCAST_START", "player", "c1", 13262)
    check(E.hand and E.hand.next.buy == L.buys[1] and E.hand.next.bag == 1 and E.hand.next.slot == 4,
        "the cast's item: the locked one the sniper bought")
    fire("UNIT_SPELLCAST_SUCCEEDED", "player", "c1", 13262)
    check(L.buys[1].left == 1 and L.buys[1].de == 1 and E.batch and E.batch.from == "Ironfeather Leggings"
        and ns.UI.statusText():find("cast by hand", 1, true) and not E.hand, "recorded as a press's disenchant")
    -- its loot goes in at the item's cost
    _G.LOOT_ITEM_SELF, _G.LOOT_ITEM_SELF_MULTIPLE = "You receive loot: %s.", "You receive loot: %sx%d."
    E.batch.mats = { [20725] = true }
    fire("CHAT_MSG_LOOT", "You receive loot: |cffa335ee|Hitem:20725::::::::|h[Nexus Crystal]|h|r.")
    check(L.mats[1] and L.mats[1].name == "Nexus Crystal" and L.mats[1].cost == 719997, "its crystal at the leggings' cost")
    -- sold before the cast finished: nothing recorded
    fire("UNIT_SPELLCAST_START", "player", "c1b", 13262)
    L.buys[1].left = 0
    fire("UNIT_SPELLCAST_SUCCEEDED", "player", "c1b", 13262)
    check(L.buys[1].left == 0 and L.buys[1].de == 1, "gone before the cast ended: nothing more recorded")
    fire("UNIT_SPELLCAST_START", "player", "c1c", 13262)
    check(E.hand == nil, "a buy with nothing left: not the cast's item")
    L.buys[1].left = 1
    bags[1][4].hyperlink = "|cffa335ee|Hitem:252486::::::::|h[Ironfeather Leggings of the Owl]|h|r"
    fire("UNIT_SPELLCAST_START", "player", "c1d", 13262)
    check(E.hand == nil, "another version (name) of the item: not the sniper's")
    bags[1][4].hyperlink = link
    -- a failed hand cast counts no failure; another item's, or a stale start, is not recorded
    fire("UNIT_SPELLCAST_START", "player", "c2", 13262)
    fire("UNIT_SPELLCAST_FAILED", "player", "c2", 13262)
    check(L.buys[1].left == 1 and not L.buys[1].deFails, "your own failed cast: nothing counted")
    bags[1][4].isLocked = false
    fire("UNIT_SPELLCAST_START", "player", "c3", 13262)
    check(E.hand == nil, "nothing of the sniper's locked: not tracked")
    bags[1][4].isLocked = true
    fire("UNIT_SPELLCAST_START", "player", "c4", 13262)
    clock = clock + E.HAND_SECS + 1
    fire("UNIT_SPELLCAST_SUCCEEDED", "player", "c4", 13262)
    check(L.buys[1].left == 1, "a success long after its start: not that cast")
    -- the button's own cast is left to the button
    E.hand = nil
    E.armed = { at = GetTime(), next = { name = "Ironfeather Leggings", id = 252486, de = 5, buy = L.buys[1] } }
    fire("UNIT_SPELLCAST_START", "player", "c5", 13262)
    check(E.hand == nil, "a press's cast: not taken as a hand cast")
    E.armed = nil
    -- 0.2.138: no locked item at the start (the game locks it later): the bags say which went
    local realMats, realGear = ns.Value.deMats, ns.Value.isGear
    ns.Value.deMats = function() return { [20725] = true } end
    ns.Value.isGear = function(id) return id == 252486 end
    table.insert(L.buys, 1, { at = wall - 120, id = 252486, key = 252486, name = "Ironfeather Leggings", qty = 1, left = 0,
        cost = 700000, reason = "disenchant" }) -- an older one, gone: never the one taken
    bags[1][4].isLocked = false
    local nMats, de0 = #L.mats, L.buys[2].de
    fire("UNIT_SPELLCAST_START", "player", "c6", 13262)
    check(E.hand == nil and E.snap and E.snap.counts[252486] == 1, "nothing locked: the sniper's items counted")
    fire("UNIT_SPELLCAST_SUCCEEDED", "player", "c6", 13262)
    check(E.pending and L.buys[2].left == 1, "succeeded: waits for the bags")
    fire("CHAT_MSG_LOOT", "You receive loot: |cffa335ee|Hitem:20725::::::::|h[Nexus Crystal]|h|r.")
    check(#L.mats == nMats and #E.pending.loot == 1, "its loot first: kept until the bags say")
    bags[1][4] = nil
    fire("BAG_UPDATE_DELAYED")
    check(not E.pending and L.buys[2].left == 0 and L.buys[2].de == de0 + 1 and #L.mats == nMats + 1
        and L.mats[#L.mats].name == "Nexus Crystal" and L.mats[#L.mats].cost == 719997
        and ns.UI.statusText():find("cast by hand", 1, true), "the leggings went: disenchanted, its crystal in at their cost")
    -- nothing of the sniper's went: nothing recorded, and it gives up
    L.buys[2].left = 1
    bags[1][4] = { itemID = 252486, hyperlink = link }
    fire("UNIT_SPELLCAST_START", "player", "c7", 13262)
    fire("UNIT_SPELLCAST_SUCCEEDED", "player", "c7", 13262)
    fire("BAG_UPDATE_DELAYED")
    check(E.pending and L.buys[2].left == 1, "still in the bags: not this one (yet)")
    clock = clock + E.HAND_SECS + 1
    bags[1][4] = nil
    fire("BAG_UPDATE_DELAYED")
    check(not E.pending and L.buys[2].left == 1, "gone only after HAND_SECS: not taken as the cast's")
    bags[1][4] = { itemID = 252486, hyperlink = link, isLocked = true }
    -- a failed hand cast with nothing locked: nothing waits
    bags[1][4].isLocked = false
    fire("UNIT_SPELLCAST_START", "player", "c8", 13262)
    fire("UNIT_SPELLCAST_FAILED", "player", "c8", 13262)
    check(not E.pending and not E.snap, "failed: nothing waits")
    -- a start long before the success: not that cast
    fire("UNIT_SPELLCAST_START", "player", "c9", 13262)
    clock = clock + E.HAND_SECS + 1
    fire("UNIT_SPELLCAST_SUCCEEDED", "player", "c9", 13262)
    check(not E.pending, "a stale start: nothing waits")
    -- the bags changed before the loot, its bag event not yet: the loot settles it
    fire("UNIT_SPELLCAST_START", "player", "c10", 13262)
    fire("UNIT_SPELLCAST_SUCCEEDED", "player", "c10", 13262)
    bags[1][4] = nil
    fire("CHAT_MSG_LOOT", "You receive loot: |cffa335ee|Hitem:20725::::::::|h[Nexus Crystal]|h|r.")
    check(not E.pending and L.buys[2].left == 0 and L.buys[1].left == 0 and L.buys[1].de == nil,
        "settled at the loot: the unsold one taken, the older gone one left alone")
    -- a non-gear buy that leaves the bags meanwhile (eaten, posted) is never the disenchanted one
    L.buys[#L.buys + 1] = { at = wall, id = 19225, key = 19225, name = "Deep Fried Candybar", qty = 1, left = 1, cost = 5000,
        reason = "market" }
    bags[2][1] = { itemID = 19225, hyperlink = "|cffffffff|Hitem:19225::::::::|h[Deep Fried Candybar]|h|r" }
    fire("UNIT_SPELLCAST_START", "player", "c12", 13262)
    fire("UNIT_SPELLCAST_SUCCEEDED", "player", "c12", 13262)
    bags[2][1] = nil
    fire("BAG_UPDATE_DELAYED")
    check(L.buys[#L.buys].left == 1 and not L.buys[#L.buys].de, "a candybar gone meanwhile: not taken as disenchanted")
    table.remove(L.buys)
    E.pending = nil
    -- nothing of the sniper's unsold: nothing counted
    fire("UNIT_SPELLCAST_START", "player", "c11", 13262)
    check(not E.snap, "nothing unsold to disenchant: no count")
    table.remove(L.buys, 1)
    L.buys[1].left = 1
    bags[1][4] = { itemID = 252486, hyperlink = link, isLocked = true }
    ns.Value.deMats, ns.Value.isGear = realMats, realGear
    -- Post next says why Disenchant next didn't take a buy made to disenchant
    local realOf, realWorth, realGear = ns.Value.of, E.worth, ns.Value.isGear
    local val = { de = nil, vendor = 33639 }
    ns.Value.of = function() return val end
    ns.Value.isGear = function() return true end
    check(E.whyNot(L.buys[1]):find("disenchant value isn't known", 1, true), "value unknown: said so")
    val.de = 30000
    check(E.whyNot(L.buys[1]):find("a vendor pays 3g 36s", 1, true), "a vendor pays as much")
    val.de, val.market = 1000000, 729896
    E.worth = function() return nil, 691719 end
    check(E.whyNot(L.buys[1]):find("a resale (69g 17s) is worth more than disenchanting (100g 00s)", 1, true), "resale wins")
    E.worth = function() return 1000000 end
    check(E.whyNot(L.buys[1]) == nil, "Disenchant next takes it: no reason")
    L.buys[1].deFails = 2
    check(E.whyNot(L.buys[1]):find("failed 2 times", 1, true), "failed twice")
    L.buys[1].deFails = nil
    _G.IsPlayerSpell = function() return false end
    check(E.whyNot(L.buys[1]) == "you don't know Disenchant", "spell not known")
    _G.IsPlayerSpell = function(id) return id == 13262 end
    -- the held reason carries it
    E.worth = function() return nil, 691719 end
    local cand = ns.Sell.candidates()
    check(cand[1] and cand[1].buy == L.buys[1] and cand[1].deWhy and cand[1].deWhy:find("a resale", 1, true),
        "Post next's candidate carries why Disenchant next didn't take it")
    local n = { bag = 1, slot = 4, id = 252486, key = 252486, name = "Ironfeather Leggings", qty = 1, costPer = 719997,
        deWhy = E.whyNot(L.buys[1]) }
    local c = ns.Sell.price(n, { kind = "item", rows = { { u = 720000, c = 1, link = link } } })
    check(c.why and c.why:find("under your floor", 1, true) and c.why:find("bought to disenchant, not offered for it: a resale", 1, true),
        "held under its floor: and why Disenchant next didn't take it: " .. tostring(c.why))
    ns.Value.isGear = function() return false end
    check(E.whyNot(L.buys[1]) == "it isn't gear", "not gear")
    ns.Value.of, E.worth, ns.Value.isGear = realOf, realWorth, realGear
    _G.C_Container, _G.IsPlayerSpell = realC, realIPS
    ns.realm.ledger = led
    G.rebuild()
end

do -- 0.2.129, once: the Ironfeather Leggings disenchanted by hand, and its crystal's sale
    local G = ns.Ledger
    local h = G.HAND_DES[1]
    local function book(left, seen)
        return { buys = { { at = h.buyAt, id = h.buyId, key = h.buyId, name = "Ironfeather Leggings", qty = 1, left = left,
            cost = 719997, reason = "disenchant" } }, mats = {}, sales = { { at = h.buyAt + 100000, name = "Later", qty = 1,
            net = 1, matched = 1, cost = 1 } }, expired = {}, posts = {}, seen = seen }
    end
    local l = book(1, { ["s|Nexus Crystal|712500|1"] = { h.buyAt + 39600 } })
    check(G.repairHandDE(l, h) == "Ironfeather Leggings", "repaired")
    local b, m, sale = l.buys[1], l.mats[1], l.sales[1]
    check(b.left == 0 and b.de == 1 and m.name == "Nexus Crystal" and m.from == "Ironfeather Leggings" and m.cost == 719997
        and m.left == 0, "the leggings disenchanted into one crystal at their cost")
    check(sale.name == "Nexus Crystal" and sale.net == 676875 and sale.cost == 719997 and sale.deN == 1
        and sale.at == h.buyAt + 39600 and l.sales[2].name == "Later", "the crystal's sale at its net, in time order")
    check(not G.repairHandDE(l, h), "only once (no longer unsold)")
    check(not G.repairHandDE(book(1, {}), h), "no sale mail: nothing made up")
    check(not G.repairHandDE(book(0, { ["s|Nexus Crystal|712500|1"] = { h.buyAt + 39600 } }), h), "already sold: left alone")
    local cleaned = G.clean(l, h.buyAt + 86400)
    check(#cleaned.sales == 2 and #cleaned.mats == 1 and cleaned.buys[1].de == 1, "the repaired records pass the ledger's checks")
    local saved = ns.realm.ledger
    ns.realm.ledger = cleaned
    local row
    for _, it in ipairs((G.items(h.buyAt + 86400))) do if it.name == "Ironfeather Leggings" then row = it end end
    check(row and row.de == 1 and row.left == 0, "its row: disenchanted, nothing unsold")
    ns.realm.ledger = saved
end

do -- 0.2.133, once: Amy's Blanket disenchanted by hand (before 0.2.130), its shard's sale; on load after 0.2.130's flag
    local G, D = ns.Ledger, ns.Data
    local h = G.HAND_DES[2]
    local saleAt = h.buyAt + 18500
    local function realm(handDE)
        return { items = {}, handDE = handDE, ledger = { buys = { { at = h.buyAt, id = h.buyId, key = h.buyId,
            name = "Amy's Blanket", qty = 1, left = 1, cost = 5000, reason = "disenchant", mailed = true } },
            mats = {}, sales = {}, expired = {}, posts = {},
            seen = { ["s|Large Glimmering Shard|13000|1"] = { saleAt } } } }
    end
    local ld = D.load({ version = 1, realms = { ["R-a"] = realm(true) } }, math.floor(saleAt / 86400))
    local r = ld.realms["R-a"]
    local b, m, sale = r.ledger.buys[1], r.ledger.mats[1], r.ledger.sales[1]
    check(b.left == 0 and b.de == 1 and b.deValue == 12350 and m and m.name == "Large Glimmering Shard" and m.id == 11084
        and m.cost == 5000 and m.from == "Amy's Blanket" and sale and sale.net == 12350 and sale.at == saleAt
        and sale.cost == 5000 and sale.deN == 1, "Amy's Blanket repaired on load though 0.2.130's repair already ran")
    check(r.handDEs.amysblanket and r.handDEs.ironfeather and r.handDE == nil, "both marked done")
    -- 0.2.140: the Dec 10 leggings, their crystal still unsold
    local h3 = G.HAND_DES[3]
    local l3 = { buys = { { at = h3.buyAt, id = h3.buyId, key = h3.buyId, name = "Ironfeather Leggings", qty = 1, left = 1,
        cost = 539996, reason = "disenchant" } }, mats = {}, sales = {}, expired = {}, posts = {}, seen = {} }
    check(G.repairHandDE(l3, h3) == "Ironfeather Leggings" and l3.buys[1].left == 0 and l3.buys[1].de == 1
        and l3.mats[1].name == "Nexus Crystal" and l3.mats[1].left == 1 and l3.mats[1].cost == 539996 and #l3.sales == 0,
        "disenchanted; its crystal in unsold at the leggings' cost, no sale made up")
    check(not G.repairHandDE(l3, h3), "only once")
    check(#G.clean(l3, h3.buyAt + 86400).mats == 1, "passes the ledger's checks")
    -- 0.2.141: the ledger (and its window) reads it: a disenchant without a known value
    local savedL = ns.realm.ledger
    ns.realm.ledger = l3
    G.rebuild()
    local okItems, rows = pcall(G.items, h3.buyAt + 86400)
    local okWin = pcall(function() ns.LedgerWindow.show(true); ns.LedgerWindow.refresh() end)
    local row
    for _, it in ipairs(okItems and rows or {}) do if it.name == "Ironfeather Leggings" then row = it end end
    check(okItems and okWin and row and row.de == 1 and row.left == 0, "the ledger and its window read the repaired leggings")
    ns.LedgerWindow.show(false)
    ns.realm.ledger = savedL
    G.rebuild()
    local again = realm(nil)
    again.handDEs = { ironfeather = true, amysblanket = true }
    local r2 = D.load({ version = 1, realms = { ["R-b"] = again } }, math.floor(saleAt / 86400)).realms["R-b"]
    check(r2.ledger.buys[1].left == 1 and #r2.ledger.sales == 0, "marked done: never again")
end

do -- 0.2.137: after an unsold post, Disenchant next and Post next follow the Snipe tooltip's advice
    local T, G, E, V = ns.Tooltip, ns.Ledger, ns.DE, ns.Value
    local saved = ns.realm.ledger
    ns.realm.ledger = { buys = {}, mats = {}, sales = {}, expired = {}, posts = {} }
    T.changed()
    local VB = 19271
    G.bought(VB, VB, "Volcanic Breastplate", 1, 15000, "disenchant", wall - 7200)
    local realOf, realAdvise, realKnown, realGear = V.of, T.advise, E.known, V.isGear
    E.known, V.isGear = function() return true end, function() return true end
    V.of = function(id) return { id = id, de = 15000, vendor = 9501, market = nil, relist = 98900, why = "expired" } end
    local said
    T.advise = function() return said, "why", 92600 end
    said = "market"
    check(E.worth(VB, VB, 15000, "Volcanic Breastplate") == 15000, "no unsold post yet: the buy-time rule (no trusted resale: disenchant)")
    ns.realm.ledger.expired[1] = { at = wall - 60, name = "Volcanic Breastplate", qty = 1 }
    T.changed()
    local de, ah, tag = E.worth(VB, VB, 15000, "Volcanic Breastplate")
    check(de == nil and ah == 92600 and tag == "market", "came back unsold, the tooltip says relist: not disenchanted")
    check(E.whyNot(ns.realm.ledger.buys[1]):find("a resale (9g 26s) is worth more", 1, true),
        "Post next says why: " .. tostring(E.whyNot(ns.realm.ledger.buys[1])))
    said = "disenchant"; T.changed()
    check(E.worth(VB, VB, 15000, "Volcanic Breastplate") == 15000, "the tooltip says disenchant: Disenchant next takes it")
    said = "hold"; T.changed()
    check(E.worth(VB, VB, 15000, "Volcanic Breastplate") == nil and E.whyNot(ns.realm.ledger.buys[1]):find("hold", 1, true),
        "the tooltip says hold: not disenchanted")
    check(E.worth(VB, VB, 15000) == 15000, "no name given (older callers): the buy-time rule")
    -- the buttons: with it in the bags, Disenchant next and Post next go by the advice
    local realC, realIPS = _G.C_Container, _G.IsPlayerSpell
    items[VB] = { name = "Volcanic Breastplate", vendor = 9501, classID = 4, quality = 2 }
    _G.C_Container = { GetContainerNumSlots = function(b) return b == 0 and 1 or 0 end,
        GetContainerItemInfo = function(b, sl) if b == 0 and sl == 1 then
            return { itemID = VB, hyperlink = "|cff1eff00|Hitem:" .. VB .. "::::::::|h[Volcanic Breastplate]|h|r", stackCount = 1 } end end }
    _G.IsPlayerSpell = function() return true end
    said = "market"; T.changed()
    local cands = ns.Sell.candidates()
    check(E.pick() == nil and #cands == 1 and cands[1].name == "Volcanic Breastplate",
        "advice relist: Disenchant next skips it, Post next offers it")
    said = "disenchant"; T.changed()
    check(E.pick() and E.pick().name == "Volcanic Breastplate" and #ns.Sell.candidates() == 0,
        "advice disenchant: Disenchant next takes it, Post next leaves it")
    _G.C_Container, _G.IsPlayerSpell = realC, realIPS
    V.of, T.advise, E.known, V.isGear = realOf, realAdvise, realKnown, realGear
    ns.realm.ledger = saved
    T.changed()
end

do -- 0.2.131: ForeverMarketData (Umbral), made-up numbers only
    local M, V, D = ns.Umbral, ns.Value, ns.Data
    local IT, MATU, GU = 990001, 990002, 990003
    local function fresh(extra)
        local d = { version = 1, source = "Umbral Market", credit = "x", faction = "Horde", snapshot = wall - 3600,
            fields = "minp,mkt,med,qty,auctions,soldPerDay,saleRate,avgSale,mkt3d,mkt14d,mkt30dMedian,daysListed",
            variantFields = "minp,mkt,med,qty,auctions",
            items = { [IT] = "900,1000,950,4,2,1.5,0.25,,,8000,9000,6",
                [MATU] = "100,120,110,50,9,30,0.5,,,15000,16000,12",
                [GU] = "1,2,3,1,1,0.4,0.1,,,50000,60000,20" },
            variants = { [GU] = { ["of the Eagle"] = "70000,80000,75000,2,1" } } }
        for k, v in pairs(extra or {}) do d[k] = v end
        M.reset()
        _G.ForeverMarketData = d
        V.clear(); D.clearCache()
        return d
    end
    _G.ForeverMarketData = nil
    M.reset()
    check(not M.ok() and M.item(IT) == nil and M.seed(IT) == nil and #M.lines(IT) == 0, "no Umbral data: nothing")
    local d = fresh()
    local r = M.item(IT)
    check(r and r.mkt14d == 8000 and r.mkt30dMedian == 9000 and r.daysListed == 6 and r.avgSale == nil
        and r.soldPerDay == 1.5, "a line parses by the field list; an empty field has no value")
    d.items[IT] = "1,1,1,1,1,1,1,,,1,1,1"
    check(M.item(IT).mkt14d == 8000, "each line is read once and kept")
    check(M.variant(GU, "of the Eagle").mkt == 80000 and M.variant(GU, "of the Owl") == nil and M.variant(IT, "of x") == nil,
        "a version's own line, by its name")
    fresh({ version = 2 })
    check(M.item(IT) == nil, "another format version: not read")
    fresh({ faction = "Alliance" })
    check(M.item(IT) == nil, "another faction's prices: not used")
    _G.lastChat = nil
    fresh({ snapshot = wall - 4 * 86400 })
    check(M.item(IT) == nil and tostring(_G.lastChat):find("market data is old", 1, true), "over 3 days old: not used, said")
    _G.lastChat = nil
    M.ok()
    check(_G.lastChat == nil, "said once")
    fresh({ items = { [IT] = "x,-5,1e99,,," } })
    check(M.item(IT) == nil, "no usable number: no record")

    -- seeds
    fresh()
    check(M.seed(IT) == 8000, "seed: the 14-day value")
    ForeverMarketData.items[IT] = "1,1,1,1,1,1,1,,,9500,9000,6"
    M.reset(); _G.ForeverMarketData = ForeverMarketData
    check(M.seed(IT) == 9000, "seed: lowered to the 30-day median")
    ForeverMarketData.items[IT] = "1,1,1,1,1,1,1,,,9500,9000,4"
    M.reset(); _G.ForeverMarketData = ForeverMarketData
    check(M.seed(IT) == nil, "seed: under 5 days listed, none")
    fresh()
    check(M.seed(GU .. ":of the Eagle") == 75000 and M.seed(GU .. ":of the Owl") == nil,
        "a version seeds from its own line only (lower of market and median), never the item's")
    ns.db.suffixNames[GU .. ":777"] = GU .. ":of the Eagle"
    check(M.seed(GU .. ":777") == 75000 and M.seed(GU .. ":778") == nil, "a numbered suffix through the AH's names")
    ns.db.suffixNames[GU .. ":777"] = nil

    -- warm-up resale: our own value capped at Umbral's, never raised; the sale gates stay ours
    local sh = { 0.1, 0.1, 0.1 }
    ns.realm.items[IT] = { [today] = { p = { 10000, 10000, 10000 }, s = sh } }
    fresh()
    local rv = V.resale(IT, today)
    check(rv.seed == 8000 and rv.relist == 8000 and rv.why ~= "building market data" and rv.market == nil,
        "warming up: valued at Umbral's lower value; no own sale speed, still no resale: " .. tostring(rv.why))
    ForeverMarketData.items[IT] = "1,1,1,1,1,1,1,,,20000,20000,6"
    M.reset(); _G.ForeverMarketData = ForeverMarketData; V.clear(); D.clearCache()
    check(V.resale(IT, today).relist == 10000, "Umbral's higher value never raises ours")
    ns.realm.items[IT][today].s = { 0.9, 0.9, 0.9 }
    D.clearCache(); V.clear()
    check(V.resale(IT, today).why == "building market data" and V.resale(IT, today).seed == nil,
        "one seller's market: no seed")
    _G.ForeverMarketData = nil; M.reset(); D.clearCache(); V.clear()
    ns.realm.items[IT][today].s = sh
    check(V.resale(IT, today).why == "building market data", "without Umbral: building market data")
    ns.realm.items[IT] = nil

    -- materials: Umbral's value when ours has none, the lower when both
    fresh()
    check(V.matPrice(MATU, today) == math.floor(15000 * 0.95), "a material without own data: Umbral's 14-day value")
    ns.realm.items[MATU] = { [today] = { p = { 9000, 9000, 9000, 9000, 9000, 9000, 9000, 9000 }, s = { 0.1, 0.1, 0.1, 0.1, 0.1, 0.1, 0.1, 0.1 } } }
    D.clearCache(); V.clear()
    check(V.matPrice(MATU, today) == math.floor(9000 * 0.95), "our lower early price wins")
    ns.realm.items[MATU] = nil

    -- the flag and the hint
    D.clearCache(); V.clear()
    check(M.flag(GU, 17999) == 60000 and M.flag(GU, 18000) == nil and M.flag(IT, 100) == nil
        and M.flag(GU .. ":of the Eagle", 1) == nil, "flag: under 30% of the 30-day median, 10+ days, items only")
    local ls = table.concat(M.lines(GU, 100), "\n")
    check(ls:find("not counted as sales", 1, true) and ls:find("market data: ", 1, true) and ls:find("under 30%", 1, true)
        and not ls:find("Umbral", 1, true), "lines: the hint labelled, the flag; no credit outside the Commands window")
    local st = {}
    local okS = pcall(function()
        local saveP = ns.print
        ns.print = function(m) st[#st + 1] = tostring(m) end
        SlashCmdList.FOREVERSNIPER("status")
        SlashCmdList.FOREVERSNIPER("price " .. GU)
        ns.print = saveP
    end)
    local all = table.concat(st, "\n")
    check(okS and all:find("market data: snapshot", 1, true) and all:find("region hint", 1, true)
        and not all:find("Umbral", 1, true), "status and price: the market data shown, no credit")
    -- the credit: only in the Commands window, only while the data is loaded
    local Cm = ns.Commands
    Cm.show(true)
    check(Cm.creditShown(), "Commands window: the credit while ForeverMarketData is loaded")
    Cm.show(false)
    local saved = _G.ForeverMarketData
    _G.ForeverMarketData = nil
    Cm.show(true)
    check(not Cm.creditShown(), "Commands window: no credit without it")
    Cm.show(false)
    _G.ForeverMarketData = saved
    check(#M.lines(GU, 1000000) == 2, "no flag at a normal price")

    -- the API: own history first, else Umbral's untrusted value
    local API = ForeverSniperAPI
    local v, days, rate, trusted, seen, resale, source = API.Market(MATU)
    check(API.version == 4 and v == 15000 and days == 12 and rate == 30 and trusted == false and seen == wall - 3600
        and resale == nil and source == "umbral", "Market: no own history, Umbral's value (source umbral)")
    check(API.Market(990099) == nil, "Market: neither, nil")

    -- 0.2.134: the speed and price checks on a trusted resale (only ever lower)
    do
        local IT2 = 990010
        local function dd(extra)
            local e = { p = { 10000, 10000 }, s = { 0.1, 0.1 } }
            for k, x in pairs(extra or {}) do e[k] = x end
            return e
        end
        ns.realm.items[IT2] = { [today - 2] = dd({ sold = 40, secs = 86400 }), [today - 1] = dd({ sold = 40, secs = 86400 }),
            [today] = dd({ sold = 40, secs = 86400 }) }
        local S0 = ns.db.settings
        local needSales = S0.resaleNeedsSales
        S0.resaleNeedsSales = 0
        _G.ForeverMarketData = nil; M.reset(); V.clear(); D.clearCache()
        local own = V.resale(IT2, today)
        check(own.market == 10000 and own.rate and own.rate > 15 and not own.speedCut and not own.priceCut,
            "own data alone: our value and speed: " .. tostring(own.why))
        local R0 = own.rate
        local function line(per, days, m14)
            local d = fresh()
            d.items[IT2] = ("1,1,1,1,1,%s,0.5,,,%s,%s,%d"):format(per, m14, m14, days)
            D.clearCache(); V.clear()
            return V.resale(IT2, today)
        end
        local r = line(3, 6, 8000)
        check(r.rate == 3 and r.speedCut == R0 and r.rate7 == own.rate7, "speed check: over 5x the region's, buying goes by the region's")
        check(r.market == 8000 and r.priceCut == 10000 and r.relist == 10000,
            "price check: valued at the 14-day value; a post (relist) keeps ours")
        local ls = table.concat(ns.UI.checkLines(V.of(IT2, today)), "\n")
        check(ls:find("speed check", 1, true) and ls:find("price check", 1, true) and not ls:find("Umbral", 1, true),
            "the hover says what the checks changed, no credit")
        r = line(R0 / 5, 6, 20000)
        check(r.rate == R0 and not r.speedCut and r.market == 10000 and not r.priceCut,
            "at 5x or under, and a higher 14-day value: nothing changed (never raised)")
        r = line(0, 6, 8000)
        check(r.rate == R0 and not r.speedCut, "region speed 0: no check (no reading)")
        r = line(3, 4, 8000)
        check(r.rate == R0 and r.market == 10000, "under 5 days listed: no checks")
        S0.speedCheck, S0.priceCheck = 0, 0
        r = line(3, 6, 8000)
        check(r.rate == R0 and r.market == 10000, "speedCheck 0 and priceCheck 0: off")
        S0.speedCheck, S0.priceCheck = 5, 1
        r = line(1, 6, 8000)
        check(r.rate == 1 and r.why == nil, "cut to the region's speed, still over minSales")
        r = line(0.5, 6, 8000)
        check(r.rate == 0.5 and r.why == "slow" and r.market == nil, "cut under minSales: no resale")
        S0.resaleNeedsSales = needSales
        ns.realm.items[IT2] = nil
        D.clearCache(); V.clear()
    end

    -- cost of a lookup: one parse per item, then a table read
    local d2 = fresh()
    for i = 1, 2000 do d2.items[1000000 + i] = "900,1000,950,4,2,1.5,0.25,,,8000,9000,6" end
    local t0 = os.clock()
    for i = 1, 2000 do M.seed(1000000 + i) end
    local t1 = os.clock()
    for _ = 1, 5 do for i = 1, 2000 do M.seed(1000000 + i) end end
    local t2 = os.clock()
    print(("  Umbral: first lookup %.1f us, cached %.2f us"):format((t1 - t0) / 2000 * 1e6, (t2 - t1) / 10000 * 1e6))
    _G.ForeverMarketData = nil; M.reset(); V.clear(); D.clearCache()
end

print(("%d passed, %d failed"):format(passed, failures))
os.exit(failures == 0 and 0 or 1)
