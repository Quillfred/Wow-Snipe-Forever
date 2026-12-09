-- Pricing maths. Pure functions only: no game API, so tests/run.lua can check every rule.
-- All prices are copper per unit unless a name says "total".
local _, ns = ...
local P = {}
ns.Pricing = P

P.AH_CUT = 0.05
P.HISTORY_DAYS = 14
P.HALF_LIFE = 4 -- days: a day's weight halves every 4 days in the market value
P.LOW_PART = 0.15 -- a scan's price comes from at least the cheapest 15% of units...
P.HIGH_PART = 0.30 -- ...and at most 30%, while the next price is under 1.2x the one before
P.JUMP = 1.2
P.OUTLIER_SD = 1.5
P.MAX_PRICE = 1e11 -- 10 million gold: any larger number in saved data is corrupt
P.SALES_DAYS = 7 -- sale speed from the last 7 days
P.RECENT_DAYS = 2 -- ...and from the last 2: buying goes by the slower of the two
P.SALES_MIN_SECS = 6 * 3600 -- ...once at least 6 hours of scan pairs were watched (an hour made 2 sales of a slow item look like 50 a day)
P.SNAP_MAX = 7200 -- two scans further apart than 2 h are not compared (expiries would count as sales)
P.CHEAP_LEVEL = 1.2 -- the "cheap level" watched for sales: up to 1.2x the scan price
P.FLIP_MIN = 2 -- units seen flipped (7 days) before "mostly flips" can hold a resale back
P.NOSELL_SCANS = 4 -- scans of an item's AH price under its vendor price: no merchant buys it
P.SOLD_MIN = 5 -- units seen sold (14 days) before their price is trusted
P.HOLD_SECS = 14 * 86400 -- a version held after a listing sat (Deals) is let go after this, as its sales age out
P.SNAP_ROWS = 6 -- price levels kept per item for the next scan's sold prices (saved: kept small)

local floor, ceil, abs, sqrt = math.floor, math.ceil, math.abs, math.sqrt

local function finite(x)
    return type(x) == "number" and x == x and x > -math.huge and x < math.huge
end
P.finite = finite

-- Median of a list of numbers (nil for an empty list). Does not change the list.
function P.median(list)
    local n = #list
    if n == 0 then
        return nil
    end
    local t = {}
    for i = 1, n do
        t[i] = list[i]
    end
    table.sort(t)
    if n % 2 == 1 then
        return t[(n + 1) / 2]
    end
    return (t[n / 2] + t[n / 2 + 1]) / 2
end

-- Weighted median: the smallest value at which the cumulative weight reaches half the total.
function P.weightedMedian(values, weights)
    local n = #values
    if n == 0 then
        return nil
    end
    local idx, total = {}, 0
    for i = 1, n do
        idx[i] = i
        total = total + weights[i]
    end
    table.sort(idx, function(a, b)
        return values[a] < values[b]
    end)
    local acc = 0
    for _, i in ipairs(idx) do
        acc = acc + weights[i]
        if acc >= total / 2 then
            return values[i]
        end
    end
    return values[idx[n]]
end

-- One scan's price for one item, from its listings sorted cheapest first:
-- rows = { { u = unit price, c = units, o = owner or nil }, ... }.
-- Takes the cheapest 15% of units, extends up to 30% while prices rise less than 20% a step,
-- drops points more than 1.5 standard deviations from the mean, and averages the rest.
-- Returns price, units listed, the largest share of the counted units held by one seller.
function P.scanPrice(rows)
    local total = 0
    for i = 1, #rows do
        total = total + rows[i].c
    end
    if total <= 0 then
        return nil, 0, 0
    end
    local lo = math.max(1, ceil(total * P.LOW_PART))
    local hi = math.max(lo, floor(total * P.HIGH_PART))
    local vals, wts, taken = {}, {}, 0
    for i = 1, #rows do
        local r = rows[i]
        if taken >= lo then
            local prev = vals[#vals]
            if taken >= hi or r.u > prev * P.JUMP then
                break
            end
        end
        local w = math.min(r.c, hi - taken)
        if w <= 0 then
            break
        end
        vals[#vals + 1], wts[#wts + 1] = r.u, w
        taken = taken + w
    end
    -- Weighted mean and standard deviation of the part taken.
    local sw, sv = 0, 0
    for i = 1, #vals do
        sw, sv = sw + wts[i], sv + vals[i] * wts[i]
    end
    local mean = sv / sw
    local var = 0
    for i = 1, #vals do
        var = var + wts[i] * (vals[i] - mean) ^ 2
    end
    local sd = sqrt(var / sw)
    local kw, kv = 0, 0
    for i = 1, #vals do
        if sd == 0 or abs(vals[i] - mean) <= P.OUTLIER_SD * sd then
            kw, kv = kw + wts[i], kv + vals[i] * wts[i]
        end
    end
    local price = floor(kv / kw + 0.5)
    -- Seller share among the units taken (unknown owners count as separate sellers).
    local byOwner, best, counted = {}, 0, 0
    taken = 0
    for i = 1, #rows do
        if taken >= sw then
            break
        end
        local r = rows[i]
        local w = math.min(r.c, sw - taken)
        taken = taken + w
        counted = counted + w
        if r.o then
            byOwner[r.o] = (byOwner[r.o] or 0) + w
            if byOwner[r.o] > best then
                best = byOwner[r.o]
            end
        elseif w > best then
            best = w
        end
    end
    return price, total, best / counted
end

-- Market value from saved history: days = { [dayNumber] = { p = {scan prices}, s = {shares} } }.
-- Returns a table { value, days, scans, lastDay, share } or nil without data in the last 14 days.
-- value: recency-weighted median of each day's median scan price.
-- The random suffix in an item link: item:ID:enchant:gem1:gem2:gem3:gem4:suffixID:..., the 6th
-- field after the item id (may be negative); 0 when there is none.
function P.suffixOf(link)
    if type(link) ~= "string" then
        return 0
    end
    return tonumber(link:match("item:%-?%d*:%-?%d*:%-?%d*:%-?%d*:%-?%d*:%-?%d*:(%-?%d+)")) or 0
end

-- The bonus IDs in an item link, joined with ".", or nil. After the item id: enchant, 4 gems,
-- suffix, unique id, link level, spec, upgrade type, difficulty, then the count of bonus IDs
-- and the IDs (Forever puts a random suffix there: "...:1:12736").
function P.bonusOf(link)
    local s = type(link) == "string" and link:match("item:([%-%d:]*)")
    if not s then
        return nil
    end
    local f, i = {}, 0
    for v in (s .. ":"):gmatch("([^:]*):") do
        i = i + 1
        f[i] = v
    end
    local n = tonumber(f[13])
    if not n or n < 1 or n > 16 then
        return nil
    end
    local out = {}
    for j = 1, n do
        local b = tonumber(f[13 + j])
        if not b then
            return nil
        end
        out[j] = b
    end
    return table.concat(out, ".")
end

-- The name shown in an item link ("Bandit Cloak of the Eagle"), or nil.
function P.linkName(link)
    return type(link) == "string" and link:match("|h%[(.-)%]|h") or nil
end

-- A saved price key: an item id, "id:suffix" (a random suffix's number) or "id:of the X" (its
-- name, when the link carries no number) for one random-suffix version of gear.
function P.validKey(k)
    if type(k) == "number" then
        return k > 0 and k == math.floor(k)
    end
    return type(k) == "string" and (k:match("^%d+:%-?%d+$") ~= nil or k:match("^%d+:%a.*$") ~= nil)
end

-- The least profit a deal must make, per deal type: vendor flips and disenchant deals are
-- small and certain or near-certain; market resale carries the risk of not selling.
function P.minProfit(reason, s)
    if reason == "vendor" then
        return s.vendorMinProfit
    elseif reason == "disenchant" then
        return s.deMinProfit
    end
    return s.minProfit
end

-- The q-quantile (0-1) of a list, nearest rank; nil for an empty list.
function P.quantile(list, q)
    if #list == 0 then
        return nil
    end
    local t = {}
    for i, x in ipairs(list) do
        t[i] = x
    end
    table.sort(t)
    return t[math.max(1, math.ceil(#t * q))]
end

-- A material's price before the market is trusted (minDays): the lower quartile of the last
-- two days' scans, once there are minScans of them, the newest is fresh and no one seller
-- makes the price. nil otherwise.
function P.earlyPrice(m, today, s)
    if not m or not m.low or m.recentScans < s.deMinScans or today - m.lastDay > s.staleDays
        or (m.share or 0) > s.maxSellerShare then
        return nil
    end
    return m.low
end

-- Closed days (0.2.73). A day CLOSE_AGE or more days old keeps only what the market value reads
-- from it, as one flat record in the item's closed list (days.c) instead of a table per day with
-- 4 lists: day, median scan price, median seller share, scans, units sold, seconds watched (-1:
-- none), flips, k, then k pairs (sold price, units). Today and yesterday stay whole: their scan
-- prices make the early price. Saved as one string per item (Core: PLAYER_LOGOUT), unpacked when
-- first used. The market value is the same from either form.
P.CLOSE_AGE = 2
P.CLOSED_HEAD = 8

function P.closeDay(c, d, e)
    local n, k = #c, e.gp and #e.gp or 0
    c[n + 1], c[n + 2], c[n + 3], c[n + 4] = d, P.median(e.p) or 0, P.median(e.s) or 0, #e.p
    c[n + 5], c[n + 6], c[n + 7], c[n + 8] = e.sold or 0, e.secs or -1, e.flips or 0, k
    for i = 1, k do
        c[n + 7 + 2 * i], c[n + 8 + 2 * i] = e.gp[i], e.gn[i]
    end
end

-- Whether a closed list is well formed (saved data).
function P.validClosed(c)
    local i, n = 1, #c
    while i <= n do
        local d, med, sh, sc, sd, secs, fl, k = c[i], c[i + 1], c[i + 2], c[i + 3], c[i + 4], c[i + 5], c[i + 6], c[i + 7]
        if not (finite(d) and d == floor(d) and finite(med) and med >= 0 and med < P.MAX_PRICE and finite(sh)
            and sh >= 0 and sh <= 1 and finite(sc) and sc >= 0 and sc == floor(sc) and finite(sd) and sd >= 0
            and sd < 1e9 and finite(secs) and (secs == -1 or (secs >= 0 and secs < 1e8)) and finite(fl) and fl >= 0
            and finite(k) and k >= 0 and k == floor(k)) then -- (a short list: a field reads nil)
            return false
        end
        for j = 1, k do
            local gp, gn = c[i + 6 + 2 * j], c[i + 7 + 2 * j]
            if not (finite(gp) and gp > 0 and gp < P.MAX_PRICE and finite(gn) and gn > 0) then
                return false
            end
        end
        i = i + 8 + 2 * k
    end
    return true
end

local fmt = string.format
local function numText(x)
    if x == floor(x) and abs(x) < 1e15 then
        return fmt("%d", x)
    end
    return fmt("%.17g", x) -- exact: a share read back is the same number
end

-- The saved string of a closed list, and back (nil: malformed).
P.packedOf = setmetatable({}, { __mode = "k" }) -- [list] = the string it was read from, while unchanged
function P.packClosed(c)
    local str = P.packedOf[c]
    if str then
        return str
    end
    local t = {}
    for i = 1, #c do
        t[i] = numText(c[i])
    end
    return table.concat(t, ",")
end

function P.unpackClosed(str)
    local c, n = {}, 0
    for x in str:gmatch("[^,]+") do
        n = n + 1
        c[n] = tonumber(x)
        if not c[n] then
            return nil
        end
    end
    if not P.validClosed(c) then
        return nil
    end
    P.packedOf[c] = str
    return c
end

-- An item's closed list (unpacked on first use); nil when it has none.
function P.closed(days)
    local c = days.c
    if type(c) == "string" then
        c = P.unpackClosed(c)
        days.c = c -- malformed: dropped
    end
    return c
end

-- Open days (0.2.110): today's and yesterday's whole records, saved as one string per item
-- (days.o), a ";"-separated chunk per day, oldest first:
--   day, n, sold (-1: none), secs (-1: none), flips, k, then n scan prices, n seller shares,
--   k sold prices, k unit counts.
-- Unpacked into the item's day tables the first time a scan or a lookup touches the item
-- (P.openDays); an item not touched in a session is saved back as the same string. A day read and
-- not changed since keeps its chunk (openChunk), so saving packs only the days that changed.
-- Prices are whole copper and shares 4 decimals (Data.record), so the text is exact.
P.openChunk = setmetatable({}, { __mode = "k" }) -- [day table] = its saved chunk, while unchanged

local concat = table.concat
function P.packOpenDay(d, e)
    local str = P.openChunk[e]
    if str then
        return str
    end
    local n, k = #e.p, e.gp and #e.gp or 0
    local t = { d, n, e.sold or -1, e.secs or -1, e.flips or 0, k }
    if n > 0 then
        t[7], t[8] = concat(e.p, ","), concat(e.s, ",")
    end
    if k > 0 then
        local i = #t
        t[i + 1], t[i + 2] = concat(e.gp, ","), concat(e.gn, ",")
    end
    return concat(t, ",")
end

-- One chunk back to { day, record } (nil: malformed; the record is checked by P.cleanDays).
local function unpackOpenDay(str)
    local v, n = {}, 0
    for x in str:gmatch("[^,]+") do
        n = n + 1
        v[n] = tonumber(x)
        if not v[n] then
            return nil
        end
    end
    local d, np, k = v[1], v[2], v[6]
    if not (d and np and k and np >= 0 and k >= 0 and n == 6 + 2 * np + 2 * k) then
        return nil
    end
    local e = { p = {}, s = {}, sold = v[3] ~= -1 and v[3] or nil, secs = v[4] ~= -1 and v[4] or nil,
        flips = v[5] ~= 0 and v[5] or nil }
    for i = 1, np do
        e.p[i], e.s[i] = v[6 + i], v[6 + np + i]
    end
    if k > 0 then
        e.gp, e.gn = {}, {}
        for i = 1, k do
            e.gp[i], e.gn[i] = v[6 + 2 * np + i], v[6 + 2 * np + k + i]
        end
    end
    return d, e
end

-- An item's open days into its day tables (checked as saved data is); malformed ones dropped.
function P.openDays(days, today)
    local o = days.o
    if type(o) ~= "string" then
        return
    end
    days.o = nil
    local raw, chunk = {}, {}
    for str in o:gmatch("[^;]+") do
        local d, e = unpackOpenDay(str)
        if d then
            raw[d], chunk[d] = e, str
        end
    end
    local clean, bad = P.cleanDays(raw, today)
    for d, e in pairs(clean or {}) do
        days[d] = e
        if bad == 0 then
            P.openChunk[e] = chunk[d] -- read as written: saved again as is unless it changes
        end
    end
end

-- The first (oldest) open day, packed or not (nil: none): each chunk's day is read, not the chunk.
function P.openFirst(days)
    local o, first = days.o, nil
    if type(o) == "string" then
        for x in o:gmatch("%f[^;%z]([^,;]+)") do
            local d = tonumber(x)
            if d and (not first or d < first) then
                first = d
            end
        end
        return first
    end
    for d in pairs(days) do
        if type(d) == "number" and (not first or d < first) then
            first = d
        end
    end
    return first
end

-- One day's record as text (to add to a packed list without reading it).
function P.packDay(d, e)
    local c = {}
    P.closeDay(c, d, e)
    for i = 1, #c do
        c[i] = numText(c[i])
    end
    return table.concat(c, ",")
end

-- A packed list without its records older than the window, read record by record from the
-- front (records are oldest first); "" when none is left.
function P.trimPacked(str, today)
    local pos = 1
    while pos <= #str do
        local d = tonumber(str:match("^[^,]+", pos))
        if not d or today - d < P.HISTORY_DAYS then
            break
        end
        -- the record's k (8th number) gives its length: 8 + 2k numbers
        local e8 = pos
        for _ = 1, 7 do
            e8 = str:find(",", e8, true)
            if not e8 then
                return ""
            end
            e8 = e8 + 1
        end
        local k = tonumber(str:match("^[^,]+", e8))
        if not k then
            return ""
        end
        local nextPos = e8
        for _ = 1, 1 + 2 * k do
            nextPos = str:find(",", nextPos, true)
            if not nextPos then
                return ""
            end
            nextPos = nextPos + 1
        end
        pos = nextPos
    end
    return str:sub(pos)
end

-- The first (oldest) day of a closed list, packed or not.
function P.closedFirst(c)
    if type(c) == "string" then
        return tonumber(c:match("^[^,]+"))
    end
    return c and c[1]
end

-- An item's sales (units gone, watched time, flips, sold prices) taken out of every day it holds,
-- its scan prices kept.
function P.dropSales(days, today)
    P.openDays(days, today)
    for d, e in pairs(days) do
        if type(d) == "number" then
            e.sold, e.secs, e.flips, e.gp, e.gn = nil, nil, nil, nil, nil
            P.openChunk[e] = nil
        end
    end
    local c = P.closed(days)
    if type(c) ~= "table" then
        return
    end
    local out, i = {}, 1
    while i <= #c do
        local k = c[i + 7]
        local o = #out
        out[o + 1], out[o + 2], out[o + 3], out[o + 4] = c[i], c[i + 1], c[i + 2], c[i + 3]
        out[o + 5], out[o + 6], out[o + 7], out[o + 8] = 0, -1, 0, 0 -- sold, secs (none), flips, prices
        i = i + 8 + 2 * k
    end
    days.c = out
end

function P.marketValue(days, today)
    local vals, wts, shares = {}, {}, {}
    local nDays, nScans, last, lastMed = 0, 0, nil, nil
    local recent = {} -- every scan price of today and yesterday, for the early (cautious) value
    local sold, secs, flips = 0, 0, 0
    local sold2, secs2 = 0, 0 -- the last two days (today and yesterday)
    local gp, gw, gn = {}, {}, 0 -- prices units sold for, weights (units x day weight), units
    -- one day, whole or closed: what the value reads from it
    local function addDay(d, med, sh, n, dSold, dSecs, dFlips)
        local age = today - d
        if age < 0 then
            return nil
        end
        if age < P.SALES_DAYS and dSecs then
            sold, secs, flips = sold + dSold, secs + dSecs, flips + dFlips
            if age < P.RECENT_DAYS then
                sold2, secs2 = sold2 + dSold, secs2 + dSecs
            end
        end
        if age >= P.HISTORY_DAYS then
            return nil
        end
        local w = 0.5 ^ (age / P.HALF_LIFE)
        if n > 0 then
            vals[#vals + 1], wts[#wts + 1], shares[#shares + 1] = med, w, sh
            nDays, nScans = nDays + 1, nScans + n
            if not last or d > last then
                last, lastMed = d, med
            end
        end
        return w
    end
    local c = P.closed(days)
    local i, nc = 1, c and #c or 0
    while i <= nc do
        local k, dSecs = c[i + 7], c[i + 5]
        local w = addDay(c[i], c[i + 1], c[i + 2], c[i + 3], c[i + 4], dSecs >= 0 and dSecs or nil, c[i + 6])
        if w then
            for j = 1, k do
                local units = c[i + 7 + 2 * j]
                gp[#gp + 1], gw[#gw + 1], gn = c[i + 6 + 2 * j], units * w, gn + units
            end
        end
        i = i + 8 + 2 * k
    end
    P.openDays(days, today)
    for d, e in pairs(days) do
        if type(d) == "number" then
            local n = #e.p
            local w = addDay(d, n > 0 and P.median(e.p) or 0, n > 0 and (P.median(e.s) or 0) or 0, n, e.sold,
                e.secs, e.flips or 0)
            if w and e.gp then
                for j, price in ipairs(e.gp) do
                    gp[#gp + 1], gw[#gw + 1], gn = price, e.gn[j] * w, gn + e.gn[j]
                end
            end
            if w and n > 0 and today - d <= 1 then
                for _, x in ipairs(e.p) do
                    recent[#recent + 1] = x
                end
            end
        end
    end
    if nDays == 0 then
        return nil
    end
    return {
        value = floor(P.weightedMedian(vals, wts) + 0.5),
        days = nDays,
        scans = nScans,
        lastDay = last,
        lastMed = lastMed, -- the newest day's median scan price
        share = P.weightedMedian(shares, wts),
        -- before minDays: the lower quartile of the last two days' scan prices, and how many
        low = P.quantile(recent, 0.25),
        recentScans = #recent,
        -- units sold per day, from the cheap units that disappeared between close scans
        rate = secs >= P.SALES_MIN_SECS and sold / secs * 86400 or nil,
        -- the same over the last two days (nil under SALES_MIN_SECS watched): a stop shows here first
        rate2 = secs2 >= P.SALES_MIN_SECS and sold2 / secs2 * 86400 or nil,
        sold = sold, watched = secs, -- units gone and seconds of scan pairs watched (last 7 days)
        flips = flips, -- units another reseller bought and relisted (not in sold; last 7 days)
        -- what the units seen sold went for (14 days, recent days weigh more), and how many
        soldPrice = gn > 0 and floor(P.weightedMedian(gp, gw) + 0.5) or nil,
        soldN = gn,
    }
end

-- Why a market value can't be trusted, or nil when it can.
function P.marketProblem(m, today, s)
    if not m then
        return "no data"
    end
    if m.days < s.minDays then
        return "building market data"
    end
    if today - m.lastDay > s.staleDays then
        return "stale data"
    end
    if m.share > s.maxSellerShare then
        return "one seller makes the market"
    end
    return nil
end

-- Forever's post durations (postDuration 1, 2, 3) and their deposits against the 24 h one
-- (measured in game: Vision Dust x20 at 1c: 1c, 4c, 12c).
P.DURATION_HOURS = { 2, 8, 24 }
P.DEPOSIT_SHARE = { 1 / 12, 1 / 3, 1 }

-- Deposit lost per unit when a relist expires unsold, at the duration Post next posts for.
function P.lostDeposit(vendor, s)
    local share = P.DEPOSIT_SHARE[s.postDuration] or 1
    return floor((vendor or 0) * s.depositRate * share * s.relists + 0.5)
end

-- The highest unit price worth buying at, and why. market may be nil (or untrusted: pass nil);
-- vendor may be 0; de: what disenchanting one is worth (nil for none).
-- Returns limit, reason, worth (what one unit is worth to us), or nil.
-- noVendor: no merchant buys it (or it seems so): vendor still sets the deposit, but no vendor deal.
-- deCap: the most a disenchant buy may pay (the likely outcome's value less 1; nil: no cap).
function P.buyLimit(market, vendor, s, de, noVendor, deCap)
    local best, reason, worth
    local function offer(lim, why, w)
        if lim > 0 and (not best or lim > best) then
            best, reason, worth = lim, why, w
        end
    end
    if market then
        local value = floor(market * (1 - P.AH_CUT)) - P.lostDeposit(vendor, s)
        offer(math.min(floor(market * s.maxPct), value - 1), "market", value)
    end
    if vendor and vendor > 1 and not noVendor then
        offer(vendor - 1, "vendor", vendor)
    end
    if de and de > 1 then
        offer(math.min(floor(de * s.dePct), de - 1, deCap or math.huge), "disenchant", de)
    end
    return best, reason, worth
end

-- What disenchanting one item is worth: loot = { { item, chance 0-1, min, max } },
-- price(item) = what one material sells for to us (after the AH cut), or nil when unknown.
-- nil when outcomes worth more than 10% of the chance are unpriced.
function P.deValue(loot, price)
    if not loot then
        return nil
    end
    local value, known, total = 0, 0, 0
    for _, r in ipairs(loot) do
        total = total + r[2]
        local p = price(r[1])
        if p then
            value = value + r[2] * (r[3] + r[4]) / 2 * p
            known = known + r[2]
        end
    end
    if total <= 0 or known / total < 0.9 then
        return nil
    end
    return floor(value)
end

-- What the likeliest outcome of a disenchant gives (its material at its average count; of equally
-- likely outcomes the one worth least). nil when its material is unpriced.
function P.deLikely(loot, price)
    local b = P.deLikelyRow(loot, price)
    return b and b.v and floor(b.v) or nil
end

-- The likeliest outcome itself: { mat, chance, lo, hi (how many of it), per (one's price, nil:
-- unpriced), v (its average value) }; on a tie of chances the one worth less. Its low roll, lo x
-- per, is what deWorstLoss is measured from (0.2.129).
function P.deLikelyRow(loot, price)
    local best
    for _, r in ipairs(loot or {}) do
        local p = price(r[1])
        local v = p and (r[3] + r[4]) / 2 * p
        if not best or r[2] > best.chance or (r[2] == best.chance and (v or -1) < (best.v or -1)) then
            best = { mat = r[1], chance = r[2], lo = r[3], hi = r[4], per = p, v = v }
        end
    end
    return best
end

-- The material that carries most of a disenchant's value, and how many of it one item yields on
-- average (every outcome of it added up). nil when no material is priced.
function P.deMain(loot, price)
    local per, order = {}, {}
    for _, r in ipairs(loot or {}) do
        if not per[r[1]] then
            order[#order + 1] = r[1]
        end
        per[r[1]] = (per[r[1]] or 0) + r[2] * (r[3] + r[4]) / 2
    end
    local best, bestV
    for _, mat in ipairs(order) do
        local p = price(mat)
        if p and per[mat] > 0 and (not bestV or per[mat] * p > bestV) then
            best, bestV = mat, per[mat] * p
        end
    end
    return best, best and per[best]
end

-- Items still worth disenchanting: what the AH takes of the material in `days` days, less what
-- recent disenchant purchases will yield, in items of `per` each. nil (no cap) without a sale speed.
function P.deRoom(rate, days, recent, per)
    if not (finite(rate) and finite(per) and per > 0) then
        return nil
    end
    return floor((rate * days - (recent or 0)) / per), floor(rate * days / per)
end

-- The price of the first unit (not our own) left after buying `qty` units from the cheapest, or nil.
function P.nextUnit(rows, qty)
    local skip = qty
    for _, r in ipairs(rows) do
        if not r.own then
            if r.c > skip then
                return r.u
            end
            skip = skip - r.c
        end
    end
    return nil
end

-- Sales between two full scans, by seller. A scan keeps its cheap listings (up to `level`) as
-- { price, units, seller } entries, and each of those sellers' total units of the item at any
-- price. At the next scan a seller's cheap units count as sold only as far as their total fell:
-- a cancel and repost (any price) by the same seller nets out, so a reposting seller no longer
-- looks like sales. Buyers take the cheapest, so the units gone are priced cheapest first.
-- Not sales either (0.2.68): units whose time left was Short at the last look (they likely
-- expired), and units their seller lists again by the next look (a repost a scan later: the
-- scan holds a pair's sales one look for that, P.relisted). A cancel without a repost still
-- looks like a sale: hence SNAP_MAX.

-- A scan's cheap listings for the next scan: levels { u1, c1, s1, ... } (flat, at most SNAP_ROWS
-- entries: saved), sellers { name, ... } (s indexes it; "" when unknown), totals { units, ... }.
-- A row's `s` is its units with Short time left: short { [entry's first index] = units } (nil: none);
-- `m` the same for Medium (30 min to 2 h): medium.
function P.snapLevels(rows, level)
    local levels, sellers, idx, short, medium = {}, {}, {}, nil, nil
    for i = 1, #rows do
        local r = rows[i]
        local n = #levels
        if r.u > level then
            break
        end
        local o = r.o or ""
        local si = idx[o]
        if n > 0 and levels[n - 2] == r.u and levels[n] == si then
            levels[n - 1] = levels[n - 1] + r.c
            if r.s then
                short = short or {}
                short[n - 2] = (short[n - 2] or 0) + r.s
            end
            if r.m then
                medium = medium or {}
                medium[n - 2] = (medium[n - 2] or 0) + r.m
            end
        elseif n < 3 * P.SNAP_ROWS then
            if not si then
                sellers[#sellers + 1] = o
                si = #sellers
                idx[o] = si
            end
            levels[n + 1], levels[n + 2], levels[n + 3] = r.u, r.c, si
            if r.s then
                short = short or {}
                short[n + 1] = r.s
            end
            if r.m then
                medium = medium or {}
                medium[n + 1] = r.m
            end
        else
            break
        end
    end
    local totals, all, named = {}, {}, {}
    for s = 1, #sellers do
        totals[s] = 0
    end
    for i = 1, #rows do
        local o = rows[i].o or ""
        local si = idx[o]
        if si then
            totals[si] = totals[si] + rows[i].c
        end
        if o ~= "" and not named[o] then
            named[o] = true
            all[#all + 1] = o
        end
    end
    -- every seller of it now, for the next look's flips: "\1name\1name\1" (nil: none known)
    return levels, sellers, totals, #all > 0 and ("\1" .. table.concat(all, "\1") .. "\1") or nil, short, medium
end

-- Units sold since the snapshot (snapLevels' fields on snap), and their median price (by units)
-- and count when any sold, then units flipped, the lowest relist price and the cheapest unit gone,
-- units gone that had Short time left (likely expired: not sold), the named sellers whose units
-- went { [name] = { units, their total now } } (for P.relisted), and the cheapest unit sold.
-- nil when the snapshot has no seller data (an older save).
-- gap: seconds since the snapshot. Units gone that had Short time left then may have expired, and
-- so may Medium ones (30 min to 2 h) when the looks are over 30 minutes apart (0.2.115): only
-- units with more time left than the gap count as likely bought. Longer bands outlast SNAP_MAX.
P.MEDIUM_MIN = 1800
function P.salesBetween(snap, rows, before, gap)
    local lv, sellers, totals = snap.levels, snap.sellers, snap.totals
    if type(lv) ~= "table" or type(sellers) ~= "table" or type(totals) ~= "table" then
        return nil
    end
    local idx = {}
    for s, o in ipairs(sellers) do
        idx[o] = s
    end
    local at, total = {}, {} -- per seller: units now at each price, and in all
    for i = 1, #rows do
        local s = idx[rows[i].o or ""]
        if s then
            total[s] = (total[s] or 0) + rows[i].c
            local t = at[s]
            if not t then
                t = {}
                at[s] = t
            end
            t[rows[i].u] = (t[rows[i].u] or 0) + rows[i].c
        end
    end
    local fell = {} -- per seller: how far their total fell (reposts net out)
    for s = 1, #sellers do
        fell[s] = math.max(0, (totals[s] or 0) - (total[s] or 0))
    end
    local gone, n, short, expired, bySeller = {}, 0, snap.short, 0, {}
    local medium = gap and gap > P.MEDIUM_MIN and snap.medium or nil
    for i = 1, #lv - 2, 3 do -- cheapest first
        local u, c, s = lv[i], lv[i + 1], lv[i + 2]
        local t = at[s]
        local still = math.min(t and t[u] or 0, c)
        if still > 0 then
            t[u] = t[u] - still -- each unit still listed answers one entry only
        end
        local g = math.min(c - still, fell[s] or 0)
        if g > 0 then
            fell[s] = fell[s] - g
            local x = short and short[i]
            if x then -- the ones gone are taken to be those about to expire
                x = math.min(g, x)
                expired, g = expired + x, g - x
            end
            x = medium and medium[i]
            if x then -- then those that could have run out since
                x = math.min(g, x)
                expired, g = expired + x, g - x
            end
        end
        if g > 0 then
            gone[#gone + 1] = { u, g }
            n = n + g
            bySeller[s] = (bySeller[s] or 0) + g
        end
    end
    if n == 0 then
        return 0, nil, nil, 0, nil, nil, expired
    end
    local by
    for s, g in pairs(bySeller) do
        local name = sellers[s]
        if name ~= "" then
            by = by or {}
            by[name] = { g, total[s] or 0 }
        end
    end
    -- Flips: another reseller bought the cheap units and listed them again higher. Units listed
    -- now, above the cheapest unit gone, by sellers who had none of it at the last look (`before`:
    -- that look's sellers, "\1name\1name\1"), took the cheapest units gone: no end buyer's sale.
    -- Without `before` (the first look after a reload) every unit gone counts as sold.
    local flips, flipTo = 0, nil
    if type(before) == "string" then
        local low, fresh, listed = gone[1][1], {}, 0
        for i = 1, #rows do
            local r = rows[i]
            local o = r.o
            if o and o ~= "" and r.u > low then
                local f = fresh[o]
                if f == nil then
                    f = not before:find("\1" .. o .. "\1", 1, true)
                    fresh[o] = f
                end
                if f then
                    listed = listed + r.c
                    flipTo = flipTo or r.u -- rows come cheapest first
                end
            end
        end
        flips = math.min(n, listed)
        local k = flips
        for _, g in ipairs(gone) do
            local t = math.min(k, g[2])
            g[2], k = g[2] - t, k - t
        end
    end
    local sold = n - flips
    if sold == 0 then
        return 0, nil, nil, flips, flipTo, gone[1][1], expired
    end
    local half, acc, low = sold / 2, 0, nil
    for _, g in ipairs(gone) do
        if g[2] > 0 then
            low = low or g[1]
        end
        acc = acc + g[2]
        if acc >= half then
            return sold, g[1], sold, flips, flipTo, gone[1][1], expired, by, low
        end
    end
end

-- Units of a held pair's sales (salesBetween's `by`) that their sellers listed again by this look:
-- a seller's total rose since, up to the units that went. A seller restocking counts too, so this
-- errs toward fewer sales.
function P.relisted(by, rows)
    if not by then
        return 0
    end
    local now = {}
    for i = 1, #rows do
        local o = rows[i].o
        if o and by[o] then
            now[o] = (now[o] or 0) + rows[i].c
        end
    end
    local n = 0
    for name, b in pairs(by) do
        n = n + math.min(b[1], math.max(0, (now[name] or 0) - b[2]))
    end
    return n
end


-- The flip a snapshot keeps: this look's, else the last one while under a day old.
function P.keepFlip(new, old, at)
    return new or (old and at - old.at < 86400 and old) or nil
end

-- The sale speed buying goes by: the slower of the 7-day and 2-day speeds (a stop shows in the
-- 2-day one first; a quiet day only skips a deal). The 7-day one when the 2-day isn't known.
-- log Gamma(x), x > 0 (Lanczos, g = 7): about 15 digits.
local LANCZOS = { 0.99999999999980993, 676.5203681218851, -1259.1392167224028, 771.32342877765313,
    -176.61502916214059, 12.507343278686905, -0.13857109526572012, 9.9843695780195716e-6,
    1.5056327351493116e-7 }
function P.lgamma(x)
    if x < 0.5 then
        return math.log(math.pi / math.abs(math.sin(math.pi * x))) - P.lgamma(1 - x)
    end
    x = x - 1
    local a, t = LANCZOS[1], x + 7.5
    for i = 1, 8 do
        a = a + LANCZOS[i + 1] / (x + i)
    end
    return 0.5 * math.log(2 * math.pi) + (x + 0.5) * math.log(t) - t + math.log(a)
end

-- Resale confidence: the chance that `need` units sell within `days` days (ours, and every unit
-- listed at or under our price ahead of them), from the sale speed seen over `watched` seconds of
-- scan pairs. The speed is uncertain after a short watch: a Gamma(sold + 0.5, W) belief about it,
-- so the units sold in `days` follow a negative binomial, r = rate x W + 0.5, p = W / (W + days).
-- nil without watched time.
P.CONF_MAX = 0.99 -- never shown as certain
function P.confidence(rate, watched, need, days)
    if not (finite(rate) and rate >= 0 and finite(watched) and watched > 0 and finite(days) and days > 0) then
        return nil
    end
    local W = watched / 86400
    local r, p = rate * W + 0.5, W / (W + days)
    need = math.max(1, floor(need or 1))
    -- P(N < need) = sum over n < need of C(n + r - 1, n) p^r (1 - p)^n, in logs (a fast seller's
    -- p^r underflows), over the part of n that carries weight: from 12 sd under the mean
    local mean = r * (1 - p) / p
    local sd = math.sqrt(r * (1 - p)) / p
    if need > mean + 12 * sd + 2 then
        return 0
    end
    local lo = math.max(0, floor(mean - 12 * sd)) -- (need at or under it: no term, below 0)
    local lq = math.log(1 - p)
    local lt = P.lgamma(lo + r) - P.lgamma(lo + 1) - P.lgamma(r) + r * math.log(p) + lo * lq
    local below = 0
    for n = lo, need - 1 do
        below = below + math.exp(lt)
        lt = lt + math.log((n + r) / (n + 1)) + lq
    end
    return math.max(0, math.min(P.CONF_MAX, 1 - below))
end

-- The learned correction (0.2.125): confidence bands, and how a band's record of past resales
-- (n, hits: sold at about the market price in time, pred: their predictions summed) moves a new
-- prediction: toward the band's hit rate, more as it holds more resales (CONF_PRIOR: the
-- model's weight, in resales).
P.CONF_BANDS = { 0.4, 0.7, 0.85, 0.95 } -- upper edges; the last band runs to 1
P.CONF_PRIOR = 10
function P.confBand(c)
    for i, hi in ipairs(P.CONF_BANDS) do
        if c < hi then
            return i
        end
    end
    return #P.CONF_BANDS + 1
end
function P.confLearned(c, rec)
    if not c or not rec or not (finite(rec.n) and rec.n > 0) then
        return c
    end
    local shift = rec.hits / rec.n - rec.pred / rec.n -- how far the band's outcomes ran from its predictions
    return math.max(0.01, math.min(P.CONF_MAX, c + shift * rec.n / (rec.n + P.CONF_PRIOR)))
end

function P.buyRate(m)
    local r = m and m.rate
    if r and m.rate2 and m.rate2 < r then
        return m.rate2
    end
    return r
end

-- How long a cheapest listing may sit unsold before its item is no resale deal: 3 times the
-- expected time between sales (24 h / sales a day), within SIT_MIN h and sittingHours.
-- `rate` is the faster of the two speeds (the shorter wait: when they disagree, no buy).
P.SIT_GAPS, P.SIT_MIN = 3, 4
function P.sitHours(rate, maxHours)
    local lo = math.min(P.SIT_MIN, maxHours)
    if not rate then -- no speed; a speed of 0 gives 24 / 0 = inf, so maxHours too
        return maxHours
    end
    return math.max(lo, math.min(maxHours, P.SIT_GAPS * 24 / rate))
end

-- How many to buy at most: what sells in `sellDays` days.
function P.speedCap(rate, sellDays)
    return rate and floor(rate * sellDays) or 0
end

-- Profit of buying `qty` units for `total` copper when one unit is worth `worth`.
function P.profit(worth, qty, total)
    return worth * qty - total
end

-- Commodity: how many units to buy from listings sorted cheapest first
-- (rows = { { u, c, own } }), within the limit, unit cap, spend cap and money.
-- Returns qty, total.
function P.pickCommodity(rows, limit, maxUnits, maxSpend, money)
    local qty, total = 0, 0
    for i = 1, #rows do
        local r = rows[i]
        if r.u > limit then
            break
        end
        if not r.own then
            local room = maxUnits - qty
            local afford = floor((math.min(maxSpend, money) - total) / r.u)
            local n = math.min(r.c, room, afford)
            if n <= 0 then
                break
            end
            qty, total = qty + n, total + n * r.u
        end
    end
    return qty, total
end

-- A commodity quote may be confirmed only when it is close to the listings we saw and the
-- purchase still clears the minimum profit at the quoted price.
function P.quoteOk(seenTotal, quotedTotal, worth, qty, s, reason)
    if not (finite(quotedTotal) and quotedTotal > 0) then
        return false, "no quote"
    end
    if quotedTotal > seenTotal * (1 + s.quoteTolerance) then
        return false, "price rose"
    end
    if P.profit(worth, qty, quotedTotal) < P.minProfit(reason, s) then
        return false, "profit too low at quoted price"
    end
    return true
end

-- Saved-data check: keeps only well-formed numbers. Returns the cleaned days table and the
-- number of entries dropped.
function P.cleanDays(days, today)
    if type(days) ~= "table" then
        return nil, 1
    end
    local out, dropped, any = {}, 0, false
    -- closed days: a packed string is checked when first read (P.closed); a list now
    local c, o = days.c, days.o
    days.c, days.o = nil, nil
    if type(c) == "string" or (type(c) == "table" and P.validClosed(c)) then
        out.c, any = c, true
    elseif c ~= nil then
        dropped = dropped + 1
    end
    -- open days, packed: checked when first read (P.openDays)
    if type(o) == "string" and o ~= "" then
        out.o, any = o, true
    elseif o ~= nil then
        dropped = dropped + 1
    end
    for d, e in pairs(days) do
        local ok = type(d) == "number" and d == floor(d) and today - d >= 0
            and type(e) == "table" and type(e.p) == "table" and type(e.s) == "table"
        if ok and today - d >= P.HISTORY_DAYS then
            -- too old: pruned, not corrupt
        elseif ok then
            local p, s = {}, {}
            for i = 1, #e.p do
                local v, sh = e.p[i], e.s[i]
                if finite(v) and v > 0 and v < P.MAX_PRICE and finite(sh) and sh >= 0 and sh <= 1 then
                    p[#p + 1], s[#s + 1] = v, sh
                else
                    dropped = dropped + 1
                end
            end
            local sold = finite(e.sold) and e.sold >= 0 and e.sold < 1e9 and e.sold or nil
            local secs = finite(e.secs) and e.secs > 0 and e.secs < 1e8 and e.secs or nil
            local flips = finite(e.flips) and e.flips > 0 and e.flips < 1e9 and e.flips or nil
            if (e.sold ~= nil and not sold) or (e.secs ~= nil and not secs) or (e.flips ~= nil and not flips) then
                dropped = dropped + 1
            end
            local gp, gn
            if e.gp ~= nil then
                local ok2 = type(e.gp) == "table" and type(e.gn) == "table" and #e.gp == #e.gn
                for i = 1, ok2 and #e.gp or 0 do
                    if not (finite(e.gp[i]) and e.gp[i] > 0 and e.gp[i] < P.MAX_PRICE and finite(e.gn[i]) and e.gn[i] > 0) then
                        ok2 = false
                    end
                end
                if ok2 and #e.gp > 0 then
                    gp, gn = e.gp, e.gn
                elseif not ok2 then
                    dropped = dropped + 1
                end
            end
            if #p > 0 or (sold and secs) or gp then
                out[d], any = { p = p, s = s, sold = secs and sold or nil, secs = sold and secs or nil, gp = gp, gn = gn,
                    flips = sold and secs and flips or nil }, true
            end
        else
            dropped = dropped + 1
        end
    end
    return any and out or nil, dropped
end

return P
