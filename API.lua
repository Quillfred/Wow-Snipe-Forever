-- ForeverSniperAPI (version 1): a read-only price interface for other addons (SkillRoute). The
-- cheapest buyout per unit at the newest of three readings of the current realm and faction:
-- the last full scan (saved), a goods round (commodities only: a browse row's minPrice can be a
-- bid for items sold one per auction) and a deal check (plain versions only). Readings from goods
-- rounds and deal checks are kept for the session. Price never errors, loads nothing and asks the
-- server nothing; it exposes nothing else of the saved data.
local _, ns = ...
local A = {}
ns.API = A

local readings = {} -- item id -> { price, at, units, source } (goods rounds and deal checks)
local updated = 0
A.readings = readings

-- A browse row of a goods round: kept for commodities (trade goods, not known to sell whole).
A.commodity = {} -- item id -> true / false, from deal checks (the AH's own answer)
function A.noteBrowse(id, price, at)
    if type(id) ~= "number" or not (price and price > 0) then
        return
    end
    local c = A.commodity[id]
    if c == nil then
        local get = C_Item and C_Item.GetItemInfoInstant or GetItemInfoInstant
        c = get and select(6, get(id)) == 7 or false -- trade goods
    end
    if c then
        readings[id] = { price = price, at = at or time(), units = nil, source = "goods round" }
    end
end

-- A deal check's rows: the cheapest buyout of each version, with the units at it. Gear rows are
-- keyed by their own link (V.priceKey: one random-suffix version each); a row without a link
-- counts as the plain item only when its itemKey has no suffix.
A.versionsOf = {} -- item id -> { version key = true } read by deal checks this session
function A.noteCheck(id, res, at)
    if type(id) ~= "number" or not (res and res.rows) then
        return
    end
    A.commodity[id] = res.kind == "commodity"
    local gear = res.kind ~= "commodity" and ns.Value.isGear(id)
    local best = {} -- key -> { price, units }
    for _, r in ipairs(res.rows) do
        if r.u and r.u > 0 then
            local k
            if gear and r.link then
                k = ns.Value.priceKey(id, ns.Pricing.suffixOf(r.link), r.link)
            elseif not (r.itemKey and (r.itemKey.itemSuffix or 0) ~= 0) then
                k = id
            end
            local b = k and best[k]
            if k and not b then
                best[k] = { r.u, r.c or 0 }
            elseif b and r.u < b[1] then
                b[1], b[2] = r.u, r.c or 0
            elseif b and r.u == b[1] then
                b[2] = b[2] + (r.c or 0)
            end
        end
    end
    local changed = false
    for k, b in pairs(best) do
        local old = readings[k]
        readings[k] = { price = b[1], at = at or time(), units = b[2] > 0 and b[2] or nil, source = "deal check" }
        changed = changed or not old or old.price ~= b[1]
        if k ~= id then
            local v = A.versionsOf[id] or {}
            A.versionsOf[id], v[k] = v, true
        end
    end
    if changed then
        updated = updated + 1
    end
end

-- After a full scan, and after a goods round.
function A.bump()
    updated = updated + 1
end

local function finite(x)
    return type(x) == "number" and x == x and x > -math.huge and x < math.huge
end

-- The newest reading of one key (an item id, or a version's "id:suffix"): the full scan's or this
-- session's. price, seenAt, units, source; nil when none.
local function read(key)
    local best, bestAt, bestUnits, bestSource
    local sn = ns.realm and ns.realm.snap and ns.realm.snap[key]
    if sn and finite(sn.sitU) and sn.sitU > 0 and finite(sn.at) then
        best, bestAt, bestSource = sn.sitU, sn.at, "full scan"
        bestUnits = finite(sn.sitC) and sn.sitC > 0 and sn.sitC or nil
    end
    local r = readings[key]
    if r and finite(r.price) and r.price > 0 and finite(r.at) and (not bestAt or r.at > bestAt) then
        best, bestAt, bestUnits, bestSource = r.price, r.at, r.units, r.source
    end
    if not best then
        return nil
    end
    return math.floor(best), math.min(math.floor(bestAt), time()), bestUnits, bestSource
end

local function price(id)
    if type(id) ~= "number" then -- a string would find a suffix version's "id:suffix" row
        return nil
    end
    return read(id) -- plain ids only: versions are "id:suffix"
end

-- A link's price key, loading nothing: V.priceKey, unless the item's name isn't loaded (it would
-- ask for it); then, for an item known to come in versions, the name's last "of ..." part.
local function linkKey(id, link)
    local V = ns.Value
    local sfx = ns.Pricing.suffixOf(link)
    local cached = C_Item and C_Item.IsItemDataCachedByID
    if sfx == 0 and cached and not cached(id) and not V.baseNames[id] then
        local name = V.hasVersions(id) and ns.Pricing.linkName(link)
        local tail = name and name:match("^.*%s(of%s.-)%s*$")
        return tail and (id .. ":" .. tail) or id
    end
    local key = V.priceKey(id, sfx, link)
    return ns.db.suffixNames[key] or key -- a suffix number the AH has named: the name's key
end

-- How many versions of an item have a reading.
local function versionCount(id)
    local n, seen = 0, {}
    local function count(k)
        if not seen[k] and read(k) then
            seen[k], n = true, n + 1
        end
    end
    for _, k in ipairs(ns.Value.versions(id)) do
        count(k)
    end
    for k in pairs(A.versionsOf[id] or {}) do
        count(k)
    end
    return n
end

local function priceLink(link) -- (not a string: an error, caught by PriceLink)
    local id = tonumber(link:match("item:(%d+)"))
    if not id then
        return nil
    end
    local key = linkKey(id, link)
    if key == id then
        local p, at, units, source = read(id)
        if p then
            return p, at, units, source, id
        end
        return nil
    end
    local p, at, units, source = read(key) -- this version's own reading only
    if p then
        return p, at, units, source, key, versionCount(id)
    end
    return nil
end

-- ForeverSniperAPI.Market (version 3): the 14-day market value of an item or one version (a link),
-- as /snipe price shows it; a version only from its own history. Loads nothing.
local function market(x)
    local key, id
    if type(x) == "number" then
        key, id = x, x
    elseif type(x) == "string" then
        id = tonumber(x:match("item:(%d+)"))
        key = id and linkKey(id, x)
    end
    if not key then
        return nil
    end
    local P = ns.Pricing
    local r = ns.Value.resale(id, ns.Data.today(), key ~= id and key or nil)
    local m = r.m
    if not m then
        -- no history of our own: Umbral's warm-up value (a version only from its own line), untrusted
        local U = ns.Umbral
        local seed = U.seed(key)
        if not seed then
            return nil
        end
        local per = U.saleHint(key)
        local _, sfx = U.split(key)
        local base = U.item(id)
        return seed, base and base.daysListed and math.floor(base.daysListed) or 0, sfx == nil and per or nil, false,
            math.min(U.snapshot(), time()), nil, "umbral"
    end
    -- newest reading: the last full scan that listed it, else the start of its newest day of data
    local snap = ns.realm.snap[key]
    local seen = snap and snap.at or m.lastDay * 86400
    local rate = r.rate7
    return math.floor(m.value), m.days, P.finite(rate) and rate or nil, r.market ~= nil, math.min(seen, time()),
        r.market and math.floor(r.market) or nil, r.seed and "own+umbral" or "own"
end

local function isVersioned(id)
    return type(id) == "number" and ns.Value.isGear(id)
        and (ns.Value.hasVersions(id) or next(A.versionsOf[id] or {}) ~= nil) or false
end

_G.ForeverSniperAPI = {
    version = 4, -- 2 (0.2.103): PriceLink and IsVersioned; 3 (0.2.111): Market; 4 (0.2.131): Market's
    -- source. Earlier calls unchanged
    -- price, seenAt, units, source; or nil when there is no reading
    Price = function(itemID)
        local ok, p, at, units, source = pcall(price, itemID)
        if ok and p then
            return p, at, units, source
        end
        return nil
    end,
    -- one random-suffix version's own price (gear), else as Price: price, seenAt, units, source,
    -- key, and for a version how many versions have a reading; nil when this version has none
    PriceLink = function(link)
        local ok, p, at, units, source, key, versions = pcall(priceLink, link)
        if ok and p then
            return p, at, units, source, key, versions
        end
        return nil
    end,
    -- true when the item comes in random-suffix versions (its pooled price means little)
    IsVersioned = function(itemID)
        local ok, v = pcall(isVersioned, itemID)
        return ok and v or false
    end,
    -- the 14-day market value (an item id, or a link for one version's own): value, days,
    -- soldPerDay (nil: unknown), trusted (ForeverSniper would resell on it), lastSeen, and when
    -- trusted the value a resale is judged at (lower when units were seen selling for less), and
    -- source (version 4): "own", "own+umbral" (warming up, capped at Umbral's value) or "umbral"
    -- (no history of ours: Umbral's value, days listed, its region sale speed, never trusted);
    -- nil without either
    Market = function(itemIDOrLink)
        local ok, value, days, rate, trusted, seen, resale, source = pcall(market, itemIDOrLink)
        if ok and value then
            return value, days, rate, trusted, seen, resale, source
        end
        return nil
    end,
    -- goes up after each full scan (the day's market values change) and goods round, and when a
    -- deal check changes a price
    Updated = function()
        return updated
    end,
}
