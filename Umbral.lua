-- ForeverMarketData (Umbral Market's export, its own addon, optional): read-only, region and house
-- prices from TSM, used only where our own data has nothing yet:
--   * a warm-up value while our own history is too short (minDays), never above our own reading;
--   * a material's early price before our own is trusted, never above our own;
--   * sale speed as a labelled region hint (never counted as sales for a resale);
--   * a flag (not a block) on a deal far under its 30-day median.
-- Each item's line is read the first time it is asked for and kept (nothing parsed at login).
-- The data is ignored once its snapshot is over MAX_AGE old (said once).
local _, ns = ...
local M = {}
ns.Umbral = M

-- The credit, shown only in the Commands window and only while the data is loaded; no tooltip or
-- other window names its source beyond "market data".
M.CREDIT = "Market data by Umbral Market (umbralmarket.com/forever)"
M.MAX_AGE = 3 * 86400
M.SEED_DAYS = 5 -- days listed before its 14-day and 30-day values seed a warm-up
M.FLAG_DAYS = 10 -- days listed before a deal under FLAG_SHARE of its 30-day median is flagged
M.FLAG_SHARE = 0.3
M.MAX_PRICE = 1e10

local src, cols, vcols, items, variants, warned
local function finite(x)
    return type(x) == "number" and x == x and x > -math.huge and x < math.huge
end

-- "a,b,,c" -> { "a", "b", "", "c" } (empty: no value)
local function split(s)
    local t = {}
    for f in (s .. ","):gmatch("([^,]*),") do
        t[#t + 1] = f
    end
    return t
end

local function header(s)
    return type(s) == "string" and split(s) or nil
end

-- One csv line into { field = number }; a field that isn't a finite number >= 0 is left out.
local function parse(line, names)
    if type(line) ~= "string" or not names then
        return nil
    end
    local r, any = {}, false
    for i, f in ipairs(split(line)) do
        local n, k = tonumber(f), names[i]
        if k and finite(n) and n >= 0 and n < M.MAX_PRICE then
            r[k], any = n, true
        end
    end
    return any and r or nil
end

-- The data table when it is usable: version 1, a snapshot time, our faction (when it says one).
local function data()
    local d = rawget(_G, "ForeverMarketData")
    if type(d) ~= "table" or d.version ~= 1 or type(d.items) ~= "table" or not finite(d.snapshot) then
        return nil
    end
    if d ~= src then
        src, cols, vcols = d, header(d.fields), header(d.variantFields)
        items, variants = {}, {}
    end
    return d
end

-- Whether the data is there and fresh enough to use; the first time it is too old, says so once.
function M.ok()
    local d = data()
    if not d then
        return false
    end
    local f = type(d.faction) == "string" and d.faction
    local mine = UnitFactionGroup and UnitFactionGroup("player")
    if (f == "Alliance" or f == "Horde") and mine and mine ~= f then
        return false
    end
    if time() - d.snapshot > M.MAX_AGE then
        if not warned then
            warned = true
            ns.print(("market data is old: its snapshot is %s old, so it is not used"):format(
                ns.ago(time() - d.snapshot)))
        end
        return false
    end
    return true
end

-- Whether ForeverMarketData is loaded (a usable table, fresh or not): the Commands window's credit.
function M.loaded()
    return data() ~= nil
end

function M.snapshot()
    local d = data()
    return d and d.snapshot or nil
end

-- One item's record ({ minp, mkt, med, qty, auctions, soldPerDay, saleRate, avgSale, mkt3d, mkt14d,
-- mkt30dMedian, daysListed }, only the fields it has), or nil.
function M.item(id)
    if type(id) ~= "number" or not M.ok() then
        return nil
    end
    local r = items[id]
    if r == nil then
        r = parse(src.items[id], cols) or false
        items[id] = r
    end
    return r or nil
end

-- One random-suffix version's record ({ minp, mkt, med, qty, auctions }) by its name ("of the
-- Eagle"), or nil.
function M.variant(id, name)
    if type(id) ~= "number" or type(name) ~= "string" or not M.ok() or type(src.variants) ~= "table" then
        return nil
    end
    local byId = variants[id]
    if byId == nil then
        byId = type(src.variants[id]) == "table" and {} or false
        variants[id] = byId
    end
    if not byId then
        return nil
    end
    local r = byId[name]
    if r == nil then
        r = parse(src.variants[id][name], vcols) or false
        byId[name] = r
    end
    return r or nil
end

-- A price key (an item id, or a version's "id:of the Eagle"; a numbered suffix through the names
-- the AH gave) as item id and suffix (nil: the item itself; a number left unnamed finds no line).
function M.split(key)
    if type(key) == "number" then
        return key, nil
    end
    if type(key) ~= "string" then
        return nil
    end
    key = ns.db and ns.db.suffixNames and ns.db.suffixNames[key] or key
    local id, sfx = key:match("^(%d+):(.+)$")
    if not id then
        return nil
    end
    return tonumber(id), sfx
end

-- A warm-up value for a price key: the item's 14-day value (lowered to its 30-day median), or a
-- version's own market value (lowered to its median), once the item has been listed SEED_DAYS days.
-- nil when there is none.
function M.seed(key)
    local id, sfx = M.split(key)
    local base = id and M.item(id)
    if not base or (base.daysListed or 0) < M.SEED_DAYS then
        return nil
    end
    local a, b
    if sfx == nil then
        a, b = base.mkt14d, base.mkt30dMedian
    else
        local r = M.variant(id, sfx)
        a, b = r and r.mkt, r and r.med
    end
    a = a or b
    if b and b < a then
        a = b
    end
    return a and a > 0 and math.floor(a) or nil
end

-- The sale-speed hint (the item's, region-wide from TSM): soldPerDay, saleRate (0-1); nil when none.
function M.saleHint(key)
    local id = M.split(key)
    local r = id and M.item(id)
    if not r or not (r.soldPerDay or r.saleRate) then
        return nil
    end
    return r.soldPerDay, r.saleRate
end

-- The region's sale speed for the speed check: soldPerDay of an item listed SEED_DAYS days or more,
-- when above 0 (0 or none: no check). A version gets its item's (all versions).
function M.speed(key)
    local id = M.split(key)
    local r = id and M.item(id)
    local per = r and (r.daysListed or 0) >= M.SEED_DAYS and r.soldPerDay
    return per and per > 0 and per or nil
end

-- Whether a price is far under the item's 30-day median (not for versions: that median pools them).
-- The median, or nil.
function M.flag(key, unit)
    if not finite(unit) then
        return nil
    end
    local r = M.item(key) -- (a version's string key: nil)
    local med = r and r.mkt30dMedian
    if med and med > 0 and (r.daysListed or 0) >= M.FLAG_DAYS and unit < M.FLAG_SHARE * med then
        return med
    end
    return nil
end

-- Lines for /snipe price and a deal's hover: the warm-up value, the sale hint and the flag.
function M.lines(key, unit)
    local out = {}
    local id, sfx = M.split(key)
    local base = id and M.item(id)
    if not base then
        return out
    end
    local r = sfx and M.variant(id, sfx) or (sfx == nil and base) or nil -- (src: set by M.item)
    if r and r.mkt then
        out[#out + 1] = ("market data: %s%s, %s old"):format(ns.money(math.floor(r.mkt)),
            sfx and " (this version)" or (base.mkt14d and (", 14-day " .. ns.money(math.floor(base.mkt14d))) or ""),
            ns.ago(time() - src.snapshot))
    end
    local per, rate = M.saleHint(key)
    if per or rate then
        out[#out + 1] = ("region hint, not counted as sales: %s%s%s%s"):format(
            per and ("%.1f sold/day"):format(per) or "", per and rate and ", " or "",
            rate and ("sale rate %d%%"):format(math.floor(rate * 100 + 0.5)) or "",
            sfx ~= nil and " (all versions)" or "")
    end
    local med = unit and M.flag(key, unit)
    if med then
        out[#out + 1] = ("|cffff6060under %d%% of its 30-day median %s: check it before buying|r"):format(
            M.FLAG_SHARE * 100, ns.money(math.floor(med)))
    end
    return out
end

-- Forgets parsed lines (tests).
function M.reset()
    src, warned = nil, nil
end
