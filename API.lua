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

-- A deal check's rows (cheapest first, each with its itemKey): the cheapest of the plain version.
function A.noteCheck(id, res, at)
    if type(id) ~= "number" or not (res and res.rows) then
        return
    end
    A.commodity[id] = res.kind == "commodity"
    local price, units
    for _, r in ipairs(res.rows) do
        local k = r.itemKey
        if r.u and r.u > 0 and not (k and (k.itemSuffix or 0) ~= 0) then
            if not price then
                price = r.u
            end
            if r.u > price then
                break
            end
            units = (units or 0) + (r.c or 0)
        end
    end
    if not price then
        return
    end
    local old = readings[id]
    readings[id] = { price = price, at = at or time(), units = units and units > 0 and units or nil, source = "deal check" }
    if not old or old.price ~= price then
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

local function price(id)
    if type(id) ~= "number" then -- a string would find a suffix version's "id:suffix" row
        return nil
    end
    local best, bestAt, bestUnits, bestSource
    local sn = ns.realm and ns.realm.snap and ns.realm.snap[id] -- plain ids only: versions are "id:suffix"
    if sn and finite(sn.sitU) and sn.sitU > 0 and finite(sn.at) then
        best, bestAt, bestSource = sn.sitU, sn.at, "full scan"
        bestUnits = finite(sn.sitC) and sn.sitC > 0 and sn.sitC or nil
    end
    local r = readings[id]
    if r and finite(r.price) and r.price > 0 and finite(r.at) and (not bestAt or r.at > bestAt) then
        best, bestAt, bestUnits, bestSource = r.price, r.at, r.units, r.source
    end
    if not best then
        return nil
    end
    return math.floor(best), math.min(math.floor(bestAt), time()), bestUnits, bestSource
end

_G.ForeverSniperAPI = {
    version = 1,
    -- price, seenAt, units, source; or nil when there is no reading
    Price = function(itemID)
        local ok, p, at, units, source = pcall(price, itemID)
        if ok and p then
            return p, at, units, source
        end
        return nil
    end,
    -- goes up after each full scan and goods round, and when a deal check changes a price
    Updated = function()
        return updated
    end,
}
