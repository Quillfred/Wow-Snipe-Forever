-- What an item is worth to us now: trusted market value (only for items that sell often
-- enough), sale speed, vendor price and disenchant value. Used by the full scan, the browse
-- rounds and the deal checks, so all three judge an item the same way.
local _, ns = ...
local P, D = ns.Pricing, ns.Data
local V = {}
ns.Value = V

local deCache = {} -- item id -> disenchant value or false; cleared after each full scan
local deMainCache = {} -- item id -> { material, units per item } of its most valuable material
local deLikelyCache = {} -- item id -> what its likeliest disenchant outcome gives (false: unpriced)
local deRowCache = {} -- item id -> its likeliest outcome (P.deLikelyRow; false: none)
local deMatsCache = {} -- item id -> { [material id] = true }: what disenchanting it can give

local versionIndex -- item id -> its version price keys ("id:of the X"), built once per full scan
local cheapest = {} -- item id -> the valuation of its cheapest trusted version, or false

function V.clear()
    deCache, deMainCache, deMatsCache, versionIndex, cheapest = {}, {}, {}, nil, {}
    deLikelyCache, deRowCache = {}, {}
end

-- SkillRoute's read-only interface (SkillRouteAPI, version 1), when it is loaded.
local function api()
    local A = SkillRouteAPI
    return type(A) == "table" and A.version == 1 and A or nil
end
V.api = api

-- What one material sells for to us, after the 5% cut: our trusted market value; before that
-- (fewer than minDays of data), a cautious early price from our own recent scans or Umbral's
-- warm-up value (the lower), lowered to SkillRoute's fresh AH price when that is cheaper. Neither:
-- no price (no deal). Either way
-- no more than its cheapest listing in the last full scan (0.2.94).
local function matPrice(id, day)
    local s = ns.db.settings
    local m = D.market(ns.realm, id, day)
    local v = (P.marketProblem(m, day, s) == nil) and m.value or nil
    if v then
        -- a falling material: its newest day's median, not the 14-day value that lags behind
        local latest = m.lastMed
        if latest and latest < v then
            v = latest
        end
    end
    if not v then
        -- early: our own recent scans, or Umbral's warm-up value, the lower of the two
        v = P.earlyPrice(m, day, s)
        local seed = ns.Umbral.seed(id)
        if seed and not (v and v <= seed) then
            v = seed
        end
        local A = v and api()
        local ok, sr = false, nil
        if A then
            ok, sr = pcall(A.AHPrice, id, { noSniper = true }) -- not our own reading back (ForeverSniperAPI)
        end
        if ok and P.finite(sr) and sr > 0 and sr < v then
            v = sr
        end
    end
    -- never above its cheapest listing in the last full scan: what a post of it must undercut
    local sn = v and ns.realm.snap and ns.realm.snap[id]
    if sn and P.finite(sn.sitU) and sn.sitU > 0 and sn.sitU < v then
        v = sn.sitU
    end
    return v and math.floor(v * (1 - P.AH_CUT)) or nil
end

V.matPrice = matPrice

-- SkillRoute's loot list, only if every entry is { item id, chance 0-1, min, max } with
-- 1 <= min <= max <= 20 and chances summing to at most 1.
function V.validLoot(loot)
    if type(loot) ~= "table" or #loot == 0 then
        return nil
    end
    local sum = 0
    for _, r in ipairs(loot) do
        if type(r) ~= "table" then
            return nil
        end
        local item, chance, lo, hi = r[1], r[2], r[3], r[4]
        if not (P.finite(item) and item > 0 and P.finite(chance) and chance > 0 and chance <= 1
            and P.finite(lo) and P.finite(hi) and lo >= 1 and lo <= hi and hi <= 20) then
            return nil
        end
        sum = sum + chance
    end
    return sum <= 1.001 and loot or nil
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
    local okKey, key = pcall(A.DisenchantOf, id)
    if not okKey or key == nil then
        -- nil also means "not loaded yet": only remembered for items the game says it knows
        local okNever, never = pcall(A.NeverDisenchant, id)
        if not okKey or (okNever and never) then
            deCache[id] = false
        end
        return nil
    end
    local okLoot, loot = pcall(A.DisenchantLoot, key)
    loot = okLoot and V.validLoot(loot) or nil
    if not loot then
        deCache[id] = false -- an answer we can't trust: no disenchant value, never a guess
        return nil
    end
    local function price(mat)
        return matPrice(mat, day)
    end
    local v = P.deValue(loot, price)
    deCache[id] = v or false
    local mats = {}
    for _, r in ipairs(loot) do
        mats[r[1]] = true
    end
    deMatsCache[id] = mats
    if v then
        local mat, per = P.deMain(loot, price)
        deMainCache[id] = mat and { mat, per } or nil
        deLikelyCache[id] = P.deLikely(loot, price) or false
        deRowCache[id] = P.deLikelyRow(loot, price) or false
    end
    return v
end

-- What an item's likeliest disenchant outcome gives (nil: unknown or unpriced; V.de first).
function V.deLikely(id)
    return deLikelyCache[id] or nil
end

-- The materials disenchanting an item can give ({ [id] = true }), or nil when not known.
-- The likeliest disenchant outcome of an item (P.deLikelyRow; nil: unknown; V.de first).
function V.deRoll(id)
    return deRowCache[id] or nil
end

function V.deMats(id)
    if deMatsCache[id] == nil then
        V.de(id, ns.Data.today())
    end
    return deMatsCache[id]
end

-- Whether disenchanting an item gives only one material (every outcome the same item, e.g. a
-- shard 100%): then a profitable disenchant goes before a resale (Deals, Disenchant next).
function V.deSingle(id)
    local mats = V.deMats(id)
    if not mats then
        return false
    end
    local n = 0
    for _ in pairs(mats) do
        n = n + 1
    end
    return n == 1
end

-- The material most of an item's disenchant value comes from, and its units per item.
function V.deMain(id)
    local c = deMainCache[id]
    if c then
        return c[1], c[2]
    end
end

V.DE_KEEP = 30 * 86400 -- disenchant purchases are kept this long at most (deSellDays is at most 30)

-- Units of a material that recent disenchant purchases will yield (within deSellDays).
local function deRecent(mat)
    local list = ns.realm.deBuys[mat]
    local since, n = time() - ns.db.settings.deSellDays * 86400, 0
    for _, b in ipairs(list or {}) do
        if b[1] >= since then
            n = n + b[2]
        end
    end
    return n
end

-- How many more items to buy for disenchanting into `mat`: the material's sales in deSellDays,
-- less what recent disenchant purchases yield. Returns room, full room; nil without a sale speed.
function V.deRoom(mat, per, day)
    local m = D.market(ns.realm, mat, day)
    return P.deRoom(P.buyRate(m), ns.db.settings.deSellDays, deRecent(mat), per)
end

-- A purchase for disenchanting: n items of `per` units of `mat` each.
function V.noteDE(mat, per, n)
    if not (mat and P.finite(per)) then
        return
    end
    local list = ns.realm.deBuys[mat] or {}
    ns.realm.deBuys[mat] = list
    local now = time()
    while list[1] and list[1][1] < now - V.DE_KEEP do
        table.remove(list, 1)
    end
    list[#list + 1] = { now, per * (n or 1) }
end

local gearCache = {}
-- Weapons and armour (instant: no item load).
-- Items sold one per auction (not commodities): gear, an item a deal check found listed as items,
-- or one whose stack is 1 (recipes, librams, patterns). The check holds each such auction to the
-- full minimum profit, so candidates are judged on one copy too. Unknown: judged as a commodity.
local kindOf = {} -- item id -> "item" | "commodity", as the AH answered a deal check
function V.noteKind(id, kind)
    if kind == "item" or kind == "commodity" then
        kindOf[id] = kind
    end
end

function V.single(id)
    if V.isGear(id) or kindOf[id] == "item" then
        return true
    end
    if kindOf[id] == "commodity" then
        return false
    end
    return V.maxStack(id) == 1
end

-- The item's stack size, nil while unknown.
function V.maxStack(id)
    local maxStack = C_Item and C_Item.GetItemMaxStackByID and C_Item.GetItemMaxStackByID(id)
    if not maxStack then
        maxStack = select(8, (C_Item and C_Item.GetItemInfo or GetItemInfo)(id))
    end
    return maxStack
end

-- The minimum profit for a deal of this item: the deal type's minimum (minProfit for resale, the
-- window's slider), for every item and quality. Gear is held to it per copy, and a gear deal of
-- several copies only counts when all of them are bought (Deals.evaluate).
function V.minProfit(reason, s)
    return P.minProfit(reason, s)
end

function V.isGear(id)
    local g = gearCache[id]
    if g == nil then
        local get = C_Item and C_Item.GetItemInfoInstant or GetItemInfoInstant
        local c = get and select(6, get(id))
        g = c == 2 or c == 4
        gearCache[id] = g
    end
    return g
end

local baseNames = {}
local function baseName(id)
    local n = baseNames[id]
    if n == nil then
        local get = C_Item and C_Item.GetItemInfo or GetItemInfo
        n = get(id)
        if n then
            baseNames[id] = n
        end
    end
    return n
end
V.baseName, V.baseNames = baseName, baseNames

-- Where an item's price history is kept: gear with a random suffix per item and suffix (an
-- "of the Eagle" sells for more than an "of the Monkey"), everything else per item id.
-- The suffix is its number when known (browse keys, links that carry it), else the end of the
-- link's name after the item's own name ("of the Eagle").
-- versioned: the name is known to be one random-suffix version's (a browse key with a suffix,
-- or an item listed in several versions). Then, when the item's own name isn't loaded, the
-- suffix is taken as the name's last "of ..." part (every random suffix starts "of").
function V.priceKey(id, suffix, link, name, versioned)
    if not V.isGear(id) then
        return id
    end
    if suffix and suffix ~= 0 then
        return id .. ":" .. suffix
    end
    -- no number: the name in the link, else the name the full scan gave ("... of the Eagle")
    for _, full in ipairs({ link and P.linkName(link) or false, name or false }) do
        local base = full and baseName(id)
        if base and #full > #base and full:sub(1, #base) == base then
            local tail = full:sub(#base + 1):match("^%s*(.-)%s*$")
            if tail:match("^%a") then
                return id .. ":" .. tail
            end
        elseif full and not base and versioned then
            local tail = full:match("^.*%s(of%s.-)%s*$")
            if tail then
                return id .. ":" .. tail
            end
        end
    end
    return id
end

-- A deal check's search answered for a browse key: its rows' links name the key's suffix.
-- Returns true when the key's suffix is now known.
function V.learnSuffix(key, link)
    local sfx = key and key.itemSuffix
    if not sfx or sfx == 0 or not link then
        return false
    end
    local name = V.priceKey(key.itemID, 0, link, nil, true)
    if name == key.itemID then
        return false
    end
    ns.db.suffixNames[key.itemID .. ":" .. sfx] = name
    return true
end

-- The price key of a browse row's item key: its suffix number mapped to the suffix name the
-- scans price by (learned from deal checks, else the AH's name for the key). nil: a version
-- not known yet (only its vendor and disenchant value count then).
V.KEY_RETRY = 600
V.lookups = { key = 0, keyMiss = 0, info = 0, keyLate = 0 } -- server-bound lookups made by browse rounds
local keyAsked = {} -- "id:number" -> when the AH was last asked for that key's name
local keyPending = {} -- item id -> { "id:number" -> item key } asked and not answered yet

function V.browseKey(key)
    local id, sfx = key.itemID, key.itemSuffix
    if not sfx or sfx == 0 or not V.isGear(id) then
        return id
    end
    local num = id .. ":" .. sfx
    local name = ns.db.suffixNames[num]
    if name then
        return name
    end
    -- Ask the AH for the key's name at most once every 10 minutes per key (each unanswered ask
    -- is a server request; a round can hold tens of thousands of unnamed rows).
    local now = GetTime()
    if ns.db.settings.keyNames ~= 1 or (keyAsked[num] and now - keyAsked[num] < V.KEY_RETRY)
        or ns.AH.playerActive() then -- the game's AH window in use: asked a later round (0.2.71)
        return nil
    end
    keyAsked[num] = now
    V.lookups.key = V.lookups.key + 1
    local AH = C_AuctionHouse
    local info = AH and AH.GetItemKeyInfo and AH.GetItemKeyInfo(key)
    name = info and info.itemName and V.priceKey(id, 0, nil, info.itemName, true)
    if name and name ~= id then
        ns.db.suffixNames[num] = name
        return name
    end
    V.lookups.keyMiss = V.lookups.keyMiss + 1
    -- The AH answers later (ITEM_KEY_ITEM_INFO_RECEIVED): the name is read then, from its cache.
    local p = keyPending[id]
    if not p then
        p = {}
        keyPending[id] = p
    end
    p[num] = { itemID = id, itemSuffix = sfx, itemLevel = key.itemLevel, battlePetSpeciesID = key.battlePetSpeciesID }
end

-- ITEM_KEY_ITEM_INFO_RECEIVED: the AH's answer to a key name asked for above, now in its cache
-- (reading it there sends no request).
function V.onKeyInfo(id)
    local p = keyPending[id]
    if not p then
        return
    end
    keyPending[id] = nil
    local AH = C_AuctionHouse
    for num, key in pairs(p) do
        local info = AH and AH.GetItemKeyInfo and AH.GetItemKeyInfo(key)
        local name = info and info.itemName and V.priceKey(id, 0, nil, info.itemName, true)
        if name and name ~= id then
            ns.db.suffixNames[num] = name
            V.lookups.keyLate = V.lookups.keyLate + 1
        end
    end
end

-- For a browse row whose suffix has no name yet: the item's version with the lowest trusted
-- market value. A row cheap enough against it is cheap for any suffix; the deal check then
-- judges the real auction by its own suffix. nil when no version has a trusted value.
local function buildIndex()
    if not versionIndex then
        versionIndex = {}
        for key in pairs(ns.realm.items) do
            if type(key) == "string" then
                local item = tonumber(key:match("^(%d+):"))
                if item then
                    local list = versionIndex[item]
                    if not list then
                        list = {}
                        versionIndex[item] = list
                    end
                    list[#list + 1] = key
                end
            end
        end
    end
end

-- Was this item ever priced per random suffix (saved history)?
function V.hasVersions(id)
    buildIndex()
    return versionIndex[id] ~= nil
end

-- The price keys of an item's versions (random suffixes) with saved history.
local NONE = {}
function V.versions(id)
    buildIndex()
    return versionIndex[id] or NONE
end

function V.cheapestVersion(id, day)
    local c = cheapest[id]
    if c ~= nil then
        return c or nil
    end
    buildIndex()
    local best
    for _, key in ipairs(versionIndex[id] or {}) do
        local v = V.of(id, day, key)
        if v.market and (not best or v.market < best.market) then
            best = v
        end
    end
    cheapest[id] = best or false
    return best
end

-- { market = trusted fast-selling market value or nil, m = raw market data, rate, vendor, de }
-- pk: the price key of one version (V.priceKey); the item id when omitted. Disenchant value is
-- per item id: an item's versions share one item level (census: no item listed under several).
-- The resale part of V.of (0.2.111: also ForeverSniperAPI.Market): the market data, sale speeds,
-- and whether a resale is trusted (market) or why not; no disenchant or vendor reads.
function V.resale(id, day, pk)
    local s = ns.db.settings
    local m = D.market(ns.realm, pk or id, day)
    -- sale speed, scaled by how much of this version we posted sold rather than expired (Ledger):
    -- `rate` (buying) is the slower of the 7- and 2-day speeds, `rate7` (shown) the 7-day one,
    -- `rateFast` (how long a listing may sit) the faster one
    local rate7 = m and m.rate
    local rate, rateFast = P.buyRate(m), rate7 and math.max(rate7, m.rate2 or rate7)
    local st = rate7 and ns.Ledger.sellThrough(pk or id)
    if st then
        rate, rate7, rateFast = rate * st, rate7 * st, rateFast * st
    end
    -- speed check (speedCheck): we count units gone between scans, which takes in cancels and
    -- relists; over speedCheck times the region's sale speed (market data), buying goes by the region's
    local speedCut
    local per = rate and s.speedCheck > 0 and ns.Umbral.speed(pk or id)
    if per and rate > s.speedCheck * per then
        speedCut, rate = rate, per
    end
    -- one of your own posts of it expired unsold and none sold yet: no resale until it sells or
    -- MIN_OUTCOMES results say how well it sells (sellThrough)
    local o = ns.Ledger.outcomes(pk or id)
    local postExpired = o and o.expired > 0 and o.sold == 0 and o.sold + o.expired < ns.Ledger.MIN_OUTCOMES or nil
    local market, soldLower, why, relist, priceCut
    -- bought and relisted by other resellers more than end buyers bought it: the sales were mostly
    -- resellers' (flips), so its sale speed and price are not what a relist would meet
    local flipped = m and (m.flips or 0) >= P.FLIP_MIN and m.flips > (m.sold or 0)
    local soldN = m and m.soldN or 0
    local held = ns.realm.sitHold and ns.realm.sitHold[pk or id]
    if held and time() - held.at > P.HOLD_SECS then
        held = nil
    end
    why = P.marketProblem(m, day, s)
    -- warming up (under minDays of our own data, otherwise sound): Umbral's value seeds it, never
    -- above our own reading; the sale gates below still go by our own scans
    local seed
    if why == "building market data" and day - m.lastDay <= s.staleDays and m.share <= s.maxSellerShare then
        seed = ns.Umbral.seed(pk or id)
        if seed then
            why = nil
        end
    end
    if not why then
        -- what it is worth: the listings' value, or what units were seen selling for when lower
        relist = seed and math.min(m.value, seed) or m.value
        if m.soldPrice and soldN >= P.SOLD_MIN and m.soldPrice < relist then
            relist, soldLower = m.soldPrice, true
        end
        -- why there is no resale value (a code; V.whyText words it)
        if postExpired then
            why = "expired"
        elseif flipped then
            why = "flipped"
        elseif not (rate and rate >= s.minSales) then
            why = "slow"
        elseif s.resaleNeedsSales == 1 and soldN < P.SOLD_MIN then
            why = "sales"
        elseif held then
            why = "held"
        else
            market = relist
            -- price check (priceCheck): never valued above the market data's 14-day value
            local cap = s.priceCheck == 1 and ns.Umbral.seed(pk or id)
            if cap and cap < market then
                priceCut, market = market, cap
            end
        end
    end
    return { m = m, market = market, why = why, relist = relist, held = held, rate = rate, rate7 = rate7,
        rateFast = rateFast, sellThrough = st, postExpired = postExpired, soldN = soldN, soldLower = soldLower,
        flipped = flipped, seed = seed, speedCut = speedCut, priceCut = priceCut }
end

function V.of(id, day, pk)
    local r = V.resale(id, day, pk)
    local m, market, why, relist, held = r.m, r.market, r.why, r.relist, r.held
    local rate, rate7, rateFast, st, postExpired = r.rate, r.rate7, r.rateFast, r.sellThrough, r.postExpired
    local soldN, soldLower, flipped, seed = r.soldN, r.soldLower, r.flipped, r.seed
    local speedCut, priceCut = r.speedCut, r.priceCut
    -- the cheapest price level of the last full scan, and since when it has sat unbought
    local snap = ns.realm.snap and ns.realm.snap[pk or id]
    local de = V.de(id, day)
    local deMat, dePer
    if de then
        deMat, dePer = V.deMain(id)
    end
    local deLikely = de and V.deLikely(id)
    local row = de and V.deRoll(id)
    local deLow = row and row.per and math.floor(row.lo * row.per) or nil
    local poor = ns.isPoor(id)
    -- No vendor deal when no merchant buys it (noSell, from the bags), or when its AH price stays
    -- under its vendor price (the days' median, over NOSELL_SCANS scans or more): sellers would
    -- vendor it if they could. A real flip is one cheap listing, gone within a scan or two.
    local vendor = ns.sellPrice(id) or 0 -- (the deposit's basis even when no merchant buys it)
    local noVendor = ns.noVendor(id)
        or (vendor > 0 and m and m.scans >= P.NOSELL_SCANS and m.value < vendor and "listed under") or nil
    -- market: what a resale is worth (nil: no resale deals, `why`); relist: what a post of it is
    -- worth when nothing is listed (Post next; the buying holds don't apply to selling what you have)
    return { id = id, market = market, why = why, relist = relist, held = why == "held" and held or nil,
        m = m, rate = rate, rate7 = rate7, rateFast = rateFast, postExpired = postExpired, watched = m and m.watched,
        sellThrough = st, vendor = vendor, noVendor = noVendor, de = de,
        deMat = deMat, dePer = dePer, deLikely = deLikely, deLow = deLow, deSingle = de and V.deSingle(id) or nil, day = day, poor = poor, soldPrice = m and m.soldPrice, soldN = soldN,
        soldLower = soldLower, sitU = snap and snap.sitU, sitSince = snap and snap.sitSince,
        flips = m and m.flips or 0, flipped = flipped or nil, flip = snap and snap.flip, seed = seed,
        speedCut = speedCut, priceCut = priceCut }
end

-- Why a valuation has no resale value, in words (nil when it has one). v.why holds a code, or
-- P.marketProblem's own words.
function V.whyText(v)
    local w = v.why
    local s = ns.db.settings
    if w == "expired" then
        return ("your post expired unsold: none until one sells or %d results"):format(ns.Ledger.MIN_OUTCOMES)
    elseif w == "flipped" then
        return "mostly bought by resellers"
    elseif w == "slow" then
        return v.rate and ("sells under " .. s.minSales .. "/day") or "sale speed unknown"
    elseif w == "sales" then
        return ("%d of its own units seen sold in 14 days, under the %d a resale needs"):format(v.soldN, P.SOLD_MIN)
    elseif w == "held" then
        return ("its listing at %s sat unsold (%s ago): none until one sells under that"):format(ns.money(v.held.u),
            ns.ago(time() - v.held.at))
    end
    return w
end

-- The buy limit for an item from its valuation: limit, reason, worth.
-- The buy limit for one valuation: limit, reason, worth, the most to buy, and for disenchanting
-- the room left and the full room. A resale buys at most what sells in sellDays; a disenchant buy
-- at most what its main material's sales take in deSellDays, less recent disenchant buys
-- (no cap while the material's sale speed is unknown); vendor deals have no cap. A value whose
-- cap is used up gives way to the next best one.
function V.judge(v, s)
    local market, de, noVendor = v.market, v.de, v.noVendor
    if v.poor then
        market, de = nil, nil -- a grey is a vendor flip or nothing
    end
    -- deLikely on: a disenchant buy pays for itself in the likeliest outcome alone (an item that
    -- mostly gives dust is not bought on the odd essence); unknown likely outcome: no disenchant
    local deCap = s.deLikely == 1 and (v.deLikely and v.deLikely - 1 or 0) or nil
    -- 0.2.129: the likeliest outcome's low roll (its fewest) may lose at most deWorstLoss: a 1-2
    -- crystal item is not bought where one crystal loses more than that
    if v.deLow then
        local w = v.deLow + s.deWorstLoss
        deCap = deCap and math.min(deCap, w) or w
    end
    while true do
        local limit, reason, worth = P.buyLimit(market, v.vendor, s, de, noVendor, deCap)
        -- a vendor deal only for what a merchant buys: the game's tooltip says (ns.gameSells),
        -- asked only here, once an item per session
        if reason == "vendor" and v.id and ns.gameSells(v.id) == false then
            noVendor = true
            limit, reason, worth = P.buyLimit(market, v.vendor, s, de, true, deCap)
        end
        if reason == "market" then
            local cap = P.speedCap(v.rate, s.sellDays)
            if cap >= 1 then
                return limit, reason, worth, cap
            end
            market = nil
        elseif reason == "disenchant" then
            local room, full
            if v.deMat then
                room, full = V.deRoom(v.deMat, v.dePer, v.day)
            end
            if not room then
                return limit, reason, worth, math.huge
            end
            if room >= 1 then
                return limit, reason, worth, room, room, full
            end
            de = nil
        else
            return limit, reason, worth, math.huge
        end
    end
end

-- The limit the deal check will use (V.judge): browse rounds, full scans and /snipe price agree
-- with it, so a candidate is not checked for a value the check would refuse (a market value with
-- too little sale speed, a disenchant value with its room used up).
function V.limit(v)
    return V.judge(v, ns.db.settings)
end

-- Can a listing at `price` (the cheapest seen) be a deal at all? The most a check could make of
-- it: gear one copy; a commodity as many units as maxUnits, its cap, the spend cap, your gold and
-- the quantity listed (listed: nil when not known) allow, all at that price. Never stricter than
-- the check: every bound is one the check applies too.
-- A full scan's item (rows sorted cheapest first): mayPay for its cheapest listing, and for a
-- commodity the profit its listings actually give under the limit, as the check counts it.
function V.scanMay(id, rows, limit, reason, worth, cap)
    if not rows[1] or not V.mayPay(id, rows[1].u, limit, reason, worth, cap) then
        return false
    end
    if V.single(id) then
        return true
    end
    local s = ns.db.settings
    local money = GetMoney and GetMoney() or math.huge
    local qty, total = P.pickCommodity(rows, limit, math.min(s.maxUnits, cap or s.maxUnits), s.maxSpend, money)
    return qty > 0 and P.profit(worth, qty, total) >= V.minProfit(reason, s, id)
end

-- A browse commodity candidate the last full scan already shows can't reach the minimum profit:
-- too few units under the limit then, and nothing changed since: its price is not below the scan's
-- cheapest and its listed total is exactly the scan's (sales and new listings would change it),
-- the scan under DEPTH_AGE old. Anything else is checked as usual: a fresh cheap listing is the
-- deal we want.
V.DEPTH_AGE = 1200
V.depthSkips = 0 -- checks saved: each item at each price counted once
V.depthSeen = {} -- [id] = the price last skipped
function V.depthTooThin(id, price, listed, limit, reason, worth, cap)
    local d = ns.Scan.depth and ns.Scan.depth[id]
    local s = ns.db.settings
    local units = math.min(s.maxUnits, cap or s.maxUnits)
    if not d or not listed or time() - d.at > V.DEPTH_AGE or price < d.cheapest or listed ~= d.total
        or units > d.cap then
        return false
    end
    local qty, total = P.pickCommodity(d.rows, limit, units, s.maxSpend, GetMoney and GetMoney() or math.huge)
    if qty > 0 and P.profit(worth, qty, total) >= V.minProfit(reason, s, id) then
        return false
    end
    if V.depthSeen[id] ~= price then
        V.depthSeen[id] = price
        V.depthSkips = V.depthSkips + 1
    end
    return true
end

function V.mayPay(id, price, limit, reason, worth, cap, listed)
    local s = ns.db.settings
    local money = GetMoney and GetMoney() or math.huge
    if not limit or price > limit or price > s.maxSpend or price > money then
        return false
    end
    local units = 1
    if not V.single(id) then
        units = math.min(s.maxUnits, cap or s.maxUnits, math.floor(math.min(s.maxSpend, money) / price),
            listed or math.huge)
    end
    return units >= 1 and (worth - price) * units >= V.minProfit(reason, s, id)
end

-- The buy limit for a full scan's cheapest listing (rows sorted cheapest first): a resale is
-- worth at most the first unit left after what a deal would buy, as in the deal check. One
-- step with the looser pick, so it never drops an item the deal check would take.
function V.limitAt(v, rows, id)
    local s = ns.db.settings
    local limit, reason, worth, cap = V.limit(v)
    if reason == "market" and limit then
        local most = V.single(id) and s.maxCopies or math.max(s.maxUnits, s.maxCopies)
        local qty = P.pickCommodity(rows, limit, most, s.maxSpend, math.huge)
        local nextU = qty > 0 and P.nextUnit(rows, qty)
        if nextU and nextU < v.market then
            limit, reason, worth, cap = V.limit(setmetatable({ market = nextU }, { __index = v }))
        end
    end
    return limit, reason, worth, cap
end

return V
