-- Deals: candidates from the full scan are checked with a real search (one request; gear may
-- need a browse by name first to learn its item keys). Only checked deals enter the queue.
-- The deal at the top is kept fresh so a Buy next press can buy at once.
local _, ns = ...
local P, D, A = ns.Pricing, ns.Data, ns.AH
local L = {}
ns.Deals = L

L.list = {} -- checked deals, best first
L.notDeals = {} -- reason -> checks that found no deal this session
-- Deals that were in the list and whose listings were gone when re-checked (bought by someone,
-- cancelled or expired: the AH doesn't say which), newest first, at most L.MISSED_KEEP.
L.MISSED_KEEP = 20
L.missed = {}
L.missedCount = 0
local ownAuctions = {} -- auction ids we sent a purchase for: gone because we bought them
local byId = {}
local waiting, queued = {}, {} -- candidate ids to check, and a set of them
local checking = {} -- ids with a check in flight
local keys = {} -- learned item keys per gear item id (this session)
-- Where a candidate was seen: the browse row's item key, or the full scan's price key ("id:of
-- the X"). Its check searches just that key (or that version's keys), not every version.
local hints = {}
local copiesBought = {} -- gear copies bought per item id this session

local function gt()
    return GetTime()
end

-- A gear purchase was sent for this auction: its disappearance is ours, not a miss.
function L.ownBuy(auctionID)
    if auctionID then
        ownAuctions[auctionID] = true
    end
end

-- Were the old deal's listings taken away (not just repriced or out of reach)? Gear: none of
-- its auctions is still listed, apart from ones we bought. Commodities: its quantity now costs
-- more than it did (fewer units at those prices).
local function listingsGone(old, res)
    if not res or old.test then
        return false
    end
    if old.kind == "commodity" then
        local qty, total = 0, 0
        for _, r in ipairs(res.rows) do
            if not r.own then
                local n = math.min(r.c, old.qty - qty)
                qty, total = qty + n, total + n * r.u
                if qty >= old.qty then
                    break
                end
            end
        end
        return qty < old.qty or total > old.total
    end
    local listed = {}
    for _, r in ipairs(res.rows) do
        if r.auctionID then
            listed[r.auctionID] = true
        end
    end
    local gone = false
    for _, a in ipairs(old.auctions or {}) do
        if listed[a.auctionID] then
            return false -- still there: no longer a deal for another reason
        end
        if not ownAuctions[a.auctionID] then
            gone = true
        end
    end
    return gone
end

local function noteMissed(old)
    local now = time()
    local m = { id = old.id, name = old.name or ("item " .. old.id), profit = old.profit, reason = old.reason,
        firstAt = old.firstAt or now, seenAt = old.seenAt or now, goneAt = now }
    table.insert(L.missed, 1, m)
    L.missed[L.MISSED_KEEP + 1] = nil
    L.missedCount = L.missedCount + 1
    ns.print(("|cffff8040missed:|r %s (+%s %s): listed %s, still there %s, gone by %s"):format(m.name,
        ns.money(m.profit or 0), m.reason or "?", date("%H:%M:%S", m.firstAt), date("%H:%M:%S", m.seenAt),
        date("%H:%M:%S", m.goneAt)))
end

-- A full-scan candidate checked lately that showed no deal at that cheapest price is not
-- checked again for that price (the next scans list the same auction until it sells).
L.NOTHING_KEEP = 3600
local nothing = {} -- [id|price key] = { price, at }
local hintPrice = {}
L.skipped = 0

function L.candidate(id, hint, price)
    if price and hint and type(hint) ~= "table" then
        local n = nothing[id .. "|" .. hint]
        if n and n.price == price and gt() - n.at < L.NOTHING_KEEP then
            L.skipped = L.skipped + 1
            return
        end
        hintPrice[id] = price
    end
    if hint then
        hints[id] = hint
    end
    if not queued[id] and not checking[id] then
        queued[id] = true
        waiting[#waiting + 1] = id
    end
end

function L.waiting()
    return #waiting
end

function L.checkingAny()
    return next(checking) ~= nil
end

-- Between a browse round's pages: the next waiting candidate (best profit first) whose check is
-- a plain search, never a name browse (that would replace the round's results). nil if none.
function L.checkQuick()
    for i, id in ipairs(waiting) do
        if keys[id] or type(hints[id]) == "table" or not L.isGear(id) then
            table.remove(waiting, i)
            queued[id] = nil
            L.check(id, true)
            return id
        end
    end
end

local function sortList()
    table.sort(L.list, function(a, b)
        if a.test ~= b.test then
            return a.test == true
        end
        return a.profit > b.profit
    end)
end

local function remove(id)
    local d = byId[id]
    if not d then
        return
    end
    byId[id] = nil
    for i, x in ipairs(L.list) do
        if x == d then
            table.remove(L.list, i)
            break
        end
    end
end
L.remove = remove

-- The buy limit for one valuation: limit, reason, worth, the most to buy, and for disenchanting
-- the room left and the full room. A resale buys at most what sells in sellDays; a disenchant buy
-- at most what its main material's sales take in deSellDays, less recent disenchant buys
-- (no cap while the material's sale speed is unknown); vendor deals have no cap. A value whose
-- cap is used up gives way to the next best one.
local function judge(v, s)
    local market, de = v.market, v.de
    while true do
        local limit, reason, worth = P.buyLimit(market, v.vendor, s, de)
        if reason == "market" then
            local cap = P.speedCap(v.rate, s.sellDays)
            if cap >= 1 then
                return limit, reason, worth, cap
            end
            market = nil
        elseif reason == "disenchant" then
            local room, full
            if v.deMat then
                room, full = ns.Value.deRoom(v.deMat, v.dePer, v.day)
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

-- Turn search rows into a deal, or nil. val = { market, vendor, de, rate } (Value.of).
-- valOf(row) -> val, price key: a gear row's own valuation (its random suffix), when given.
function L.evaluate(id, kind, rows, val, s, money, test, valOf)
    if test then
        local r
        for _, x in ipairs(rows) do
            if not x.own then
                r = x
                break
            end
        end
        if not r or r.u > s.testCap or r.u > money then
            return nil, r and "cheapest is above the test cap" or "nothing to buy"
        end
        if kind == "commodity" then
            return { id = id, kind = kind, qty = 1, total = r.u, unit = r.u, worth = 0, profit = 0, reason = "test", test = true }
        end
        return { id = id, kind = kind, auctions = { { auctionID = r.auctionID, u = r.u } }, unit = r.u, worth = 0,
            profit = 0, reason = "test", test = true }
    end
    if kind == "commodity" then
        -- A resale is worth at most the first unit left after ours (what a relist must undercut):
        -- tighten and pick again until it settles.
        local v = val
        local limit, reason, worth, cap, room, full, qty, total
        for _ = 1, 8 do
            limit, reason, worth, cap, room, full = judge(v, s)
            if not limit then
                return nil, "no value"
            end
            qty, total = P.pickCommodity(rows, limit, math.min(s.maxUnits, cap), s.maxSpend, money)
            local nextU = reason == "market" and P.nextUnit(rows, qty)
            if not (nextU and nextU < v.market) then
                break
            end
            v = setmetatable({ market = nextU }, { __index = val })
        end
        if qty == 0 then
            return nil, "no listing under the limit"
        end
        local profit = P.profit(worth, qty, total)
        if profit < P.minProfit(reason, s) then
            return nil, "profit below minimum"
        end
        return { id = id, kind = kind, qty = qty, total = total, unit = math.floor(total / qty), worth = worth,
            profit = profit, reason = reason, market = v.market, rate = val.rate,
            deMat = reason == "disenchant" and val.deMat or nil, dePer = val.dePer, room = room, full = full }
    end
    -- Gear: one row is a bucket of identical auctions; PlaceBid buys one of them per press.
    -- Each row is judged by its own version (valOf: its random suffix), else by val.
    -- A resale is worth at most the cheapest listing of its version left after ours (ceiling):
    -- that is what a relist has to undercut. Tightening one version can free a cheaper row of it,
    -- so the pick runs again until it settles.
    local ceiling = {} -- price key -> the lowest market value its next listing allows
    local valOfRow, keyOf = {}, {}
    for _, r in ipairs(rows) do
        local v, key = val, id
        if valOf then
            v, key = valOf(r)
        end
        valOfRow[r], keyOf[r] = v, key
    end
    local auctions, valued
    for _ = 1, 8 do
        auctions, valued = {}, false
        local perKey = {}
        local copiesLeft = s.maxCopies - (copiesBought[id] or 0)
        for _, r in ipairs(rows) do
            if #auctions >= copiesLeft then
                break
            end
            local v, key = valOfRow[r], keyOf[r]
            if ceiling[key] and v.market and ceiling[key] < v.market then
                v = setmetatable({ market = ceiling[key] }, { __index = v })
            end
            local limit, reason, worth, cap, deRoom, deFull = judge(v, s)
            valued = valued or limit ~= nil
            if limit and r.u <= limit and not r.own and r.u <= s.maxSpend and r.u <= money
                and worth - r.u >= P.minProfit(reason, s)
                and (perKey[key] or 0) + (copiesBought[id] or 0) < cap then
                perKey[key] = (perKey[key] or 0) + 1
                auctions[#auctions + 1] = { auctionID = r.auctionID, u = r.u, c = r.c, worth = worth, reason = reason,
                    market = v.market, rate = v.rate, deMat = reason == "disenchant" and v.deMat or nil,
                    dePer = v.dePer, room = deRoom, full = deFull, key = key, itemKey = r.itemKey, row = r }
            end
        end
        local picked, tightened = {}, false
        for _, a in ipairs(auctions) do
            picked[a.row] = true
        end
        for _, a in ipairs(auctions) do
            if a.reason == "market" then
                for _, r in ipairs(rows) do -- cheapest first
                    if not picked[r] and not r.own and keyOf[r] == a.key then
                        if r.u < a.market then
                            ceiling[a.key] = r.u
                            tightened = true
                        end
                        break
                    end
                end
            end
        end
        if not tightened then
            break
        end
    end
    for _, a in ipairs(auctions) do
        a.row, a.key = nil, nil
    end
    if not valued then
        return nil, "no value"
    end
    if #auctions == 0 then
        return nil, "no listing under the limit"
    end
    -- Shown for the next press (one auction).
    local a = auctions[1]
    return { id = id, kind = kind, auctions = auctions, unit = a.u, worth = a.worth, profit = a.worth - a.u,
        reason = a.reason, market = a.market, rate = a.rate, room = a.room, full = a.full }
end

local function itemInfo(id)
    local name, _, _, _, _, _, _, _, _, icon, vendor = (C_Item and C_Item.GetItemInfo or GetItemInfo)(id)
    if not name then
        return nil
    end
    ns.db.vendor[id] = vendor or 0
    return { name = name, icon = icon, vendor = vendor or 0 }
end

-- Weapons (class 2) and armour (class 4).
function L.isGear(id)
    local get = C_Item and C_Item.GetItemInfoInstant or GetItemInfoInstant
    if not get then
        return false
    end
    local _, _, _, _, _, classID = get(id)
    return classID == 2 or classID == 4
end

-- Search every key of the item (gear can have several), merging the rows.
local function searchAll(id, keyList, cb, front, purpose, stat)
    local merged, kind, left = {}, nil, #keyList
    local failed
    for _, key in ipairs(keyList) do
        A.request({ key = key, purpose = purpose, stat = stat, cb = function(res, why)
            if res then
                kind = res.kind
                for _, r in ipairs(res.rows) do
                    r.itemKey = key -- a deal remembers the keys its auctions are under
                    merged[#merged + 1] = r
                end
            else
                failed = why
            end
            left = left - 1
            if left == 0 then
                table.sort(merged, function(a, b)
                    return a.u < b.u
                end)
                cb(kind and { kind = kind, rows = merged } or nil, failed)
            end
        end }, front)
    end
end

-- Check one item now. front: ahead of other searches (a Buy next press asked for it).
function L.check(id, front, test, done)
    if checking[id] then
        return
    end
    local info = itemInfo(id)
    if not info then
        -- The game is loading the item; it comes back through GET_ITEM_INFO_RECEIVED.
        L.retry = L.retry or {}
        L.retry[id] = { front = front, test = test, done = done }
        return
    end
    checking[id] = true
    local started = gt()
    local hint, hp = hints[id], hintPrice[id]
    hints[id], hintPrice[id] = nil, nil
    local old0 = byId[id]
    local purpose = test and "test" or (old0 and "re-check" or "deal check")
    local stat = { searches = 0, queue = 0, answer = 0, timeouts = 0 }
    local nKeys = 0
    local function finishWith(res, why)
        checking[id] = nil
        L.lastCheckMs = (gt() - started) * 1000
        -- What one check cost (/snipe report): searches, time queued, time waiting for answers.
        L.lastCheck = { ms = L.lastCheckMs, name = info.name, purpose = purpose, keys = nKeys, stat = stat,
            why = why }
        if not L.slowCheck or L.lastCheckMs > L.slowCheck.ms then
            L.slowCheck = L.lastCheck
        end
        local old = byId[id]
        local deal
        if res and #res.rows == 0 then
            why = "not listed" -- answered: nothing of it is on the AH now
        elseif res then
            local day = D.today()
            local val = ns.Value.of(id, day)
            val.vendor = info.vendor
            local valOf
            if res.kind == "item" and L.isGear(id) then
                local byKey = {}
                valOf = function(r) -- each gear auction by its own random suffix (from its link)
                    local key = ns.Value.priceKey(id, P.suffixOf(r.link), r.link)
                    if key == id then
                        return val, id
                    end
                    local v = byKey[key]
                    if not v then
                        v = ns.Value.of(id, day, key)
                        v.vendor = info.vendor
                        byKey[key] = v
                    end
                    return v, key
                end
            end
            deal, why = L.evaluate(id, res.kind, res.rows, val, ns.db.settings, GetMoney(), test or (old and old.test),
                valOf)
        end
        if hp and not test and type(hint) ~= "table" then
            if deal then
                nothing[id .. "|" .. hint] = nil
            elseif res then -- answered, and nothing worth buying at that price
                nothing[id .. "|" .. hint] = { price = hp, at = gt() }
            end
        end
        if deal then
            deal.name, deal.icon, deal.checkedAt = info.name, info.icon, gt()
            if deal.auctions then
                -- the keys its auctions are under: a re-check searches only these
                local seen, list = {}, {}
                for _, a in ipairs(deal.auctions) do
                    if a.itemKey and not seen[a.itemKey] then
                        seen[a.itemKey] = true
                        list[#list + 1] = a.itemKey
                    end
                end
                deal.keys = #list > 0 and list or nil
            end
            deal.firstAt, deal.seenAt = old and old.firstAt or time(), time()
            if old then
                for i, x in ipairs(L.list) do
                    if x == old then
                        L.list[i] = deal
                    end
                end
            else
                L.list[#L.list + 1] = deal
            end
            byId[id] = deal
            sortList()
            if not old then
                ns.UI.alert(deal)
            end
        elseif old and not res then
            -- The search failed (timeout, closed): keep the deal, unchecked, for 3 tries.
            old.failures = (old.failures or 0) + 1
            if old.failures >= 3 then
                remove(id)
            end
        elseif old then
            remove(id) -- the search answered and it is no longer a deal
            if listingsGone(old, res) then
                noteMissed(old)
            end
        end
        if not deal then
            -- Why checked items were not deals (/snipe status), to tune the candidate rules.
            local k = why or "?"
            L.notDeals[k] = (L.notDeals[k] or 0) + 1
        end
        if done then
            done(deal, why)
        end
        ns.UI.refresh()
    end
    -- The keys to search: a listed deal's own keys; the key a browse row showed; a full-scan
    -- version's keys (plus keys whose suffix isn't named yet); otherwise all.
    local function narrow(list)
        if type(hint) == "string" and hint ~= id then
            local out = {}
            for _, k in ipairs(list) do
                local pk = ns.Value.browseKey(k)
                if pk == nil or pk == hint then
                    out[#out + 1] = k
                end
            end
            if #out > 0 then
                return out
            end
        end
        return list
    end
    local function search(list, f)
        nKeys = nKeys + #list
        searchAll(id, list, f or finishWith, front, purpose, stat)
    end
    local function viaBrowse()
        A.request({ browse = info.name, id = id, purpose = "name lookup", stat = stat, cb = function(res, why)
            if not res then
                return finishWith(nil, why or "no answer")
            end
            if #res.keys == 0 then
                return finishWith({ kind = "item", rows = {} }) -- answered: not listed at all
            end
            keys[id] = res.keys
            search(narrow(res.keys))
        end }, front)
    end
    if not test and old0 and old0.keys then
        search(old0.keys)
    elseif type(hint) == "table" then
        search({ hint })
    elseif keys[id] then
        search(narrow(keys[id]))
    elseif L.isGear(id) then
        viaBrowse() -- gear is listed under keys with its item level: learn them by name first
    else
        search({ A.plainKey(id) }, function(res, why)
            if res and #res.rows > 0 then
                finishWith(res, why)
            elseif not res or res.kind == "item" then
                viaBrowse() -- unanswered or empty: the plain key may be wrong; learn the keys by name
            else
                finishWith(res, why)
            end
        end)
    end
end

-- A browse round saw this gear item key: later checks search it directly.
function L.learnKey(id, key)
    local list = keys[id]
    if not list then
        keys[id] = { key }
        return
    end
    for _, k in ipairs(list) do
        if (k.itemLevel or 0) == (key.itemLevel or 0) and (k.itemSuffix or 0) == (key.itemSuffix or 0) then
            return
        end
    end
    list[#list + 1] = key
end

function L.onItemInfo(id)
    local r = L.retry and L.retry[id]
    if r then
        L.retry[id] = nil
        L.check(id, r.front, r.test, r.done)
    end
end

function L.top()
    return L.list[1]
end

-- The top deal when its re-check is due (it must still be fresh when Buy next is pressed).
function L.topDue()
    local top = L.list[1]
    if top and not checking[top.id] and gt() - top.checkedAt > ns.db.settings.recheckAge * 0.6 then
        return top
    end
end

function L.age(d)
    return gt() - d.checkedAt
end

-- After a gear purchase: the deal is searched again before the next press (the bucket's
-- auction id may have changed), which the background refresh does at once.
function L.boughtAuction(id)
    copiesBought[id] = (copiesBought[id] or 0) + 1
    local d = byId[id]
    if d then
        if d.test then
            remove(id)
        else
            d.checkedAt = -1e9
        end
    end
    ns.UI.refresh()
end

function L.done(id)
    local d = byId[id]
    remove(id)
    if d and not d.test then
        L.candidate(id) -- more may be left under the limit
    end
    ns.UI.refresh()
end

function L.clear()
    L.list, byId, waiting, queued, hints, hintPrice = {}, {}, {}, {}, {}, {}
end

-- Called every frame: keep the top deal fresh first, then check new candidates.
function L.step()
    if not A.open or A.pending() > 0 or ns.Buy.busy() then
        return
    end
    local top = L.list[1]
    if not ns.running and not (top and top.test) then
        return -- stopped: no background searches (a Buy next press still re-checks)
    end
    if L.topDue() then
        L.check(top.id)
        return
    end
    -- Drop deals no one re-checked for 10 minutes.
    for i = #L.list, 1, -1 do
        if L.age(L.list[i]) > 600 then
            remove(L.list[i].id)
        end
    end
    if waiting[1] and ns.Browse.takeCheckSlot() then
        local id = table.remove(waiting, 1)
        queued[id] = nil
        L.check(id)
    end
end

return L
