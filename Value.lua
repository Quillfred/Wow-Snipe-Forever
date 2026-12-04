-- What an item is worth to us now: trusted market value (only for items that sell often
-- enough), sale speed, vendor price and disenchant value. Used by the full scan, the browse
-- rounds and the deal checks, so all three judge an item the same way.
local _, ns = ...
local P, D = ns.Pricing, ns.Data
local V = {}
ns.Value = V

local deCache = {} -- item id -> disenchant value or false; cleared after each full scan

function V.clear()
    deCache = {}
end

-- SkillRoute's read-only interface (SkillRouteAPI, version 1), when it is loaded.
local function api()
    local A = SkillRouteAPI
    return type(A) == "table" and A.version == 1 and A or nil
end
V.api = api

-- What one material sells for to us: our trusted market value, else SkillRoute's fresh AH
-- price, after the 5% cut.
local function matPrice(id, day)
    local m = D.market(ns.realm, id, day)
    local v = (P.marketProblem(m, day, ns.db.settings) == nil) and m.value or nil
    if not v then
        local A = api()
        v = A and A.AHPrice(id)
    end
    return v and math.floor(v * (1 - P.AH_CUT)) or nil
end

-- Disenchant value of one item, or nil.
function V.de(id, day)
    if ns.db.settings.disenchant ~= 1 then
        return nil
    end
    local c = deCache[id]
    if c ~= nil then
        return c or nil
    end
    local A = api()
    if not A then
        return nil
    end
    local key = A.DisenchantOf(id)
    if not key then
        -- nil also means "not loaded yet": only remembered for items the game says it knows
        if A.NeverDisenchant(id) then
            deCache[id] = false
        end
        return nil
    end
    local v = P.deValue(A.DisenchantLoot(key), function(mat)
        return matPrice(mat, day)
    end)
    deCache[id] = v or false
    return v
end

-- { market = trusted fast-selling market value or nil, m = raw market data, rate, vendor, de }
function V.of(id, day)
    local s = ns.db.settings
    local m = D.market(ns.realm, id, day)
    local market
    if P.marketProblem(m, day, s) == nil and m.rate and m.rate >= s.minSales then
        market = m.value
    end
    return { market = market, m = m, rate = m and m.rate, vendor = ns.vendorPrice(id) or 0, de = V.de(id, day) }
end

-- The buy limit for an item from its valuation: limit, reason, worth.
function V.limit(v)
    return P.buyLimit(v.market, v.vendor, ns.db.settings, v.de)
end

return V
