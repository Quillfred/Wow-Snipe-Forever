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
local refusedAuctions = {} -- auction ids the game refused to sell at their buyout (0.2.139): skipped this session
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
    local gone = {}
    for _, a in ipairs(old.auctions or {}) do
        if listed[a.auctionID] then
            return false -- still there: no longer a deal for another reason
        end
        if not ownAuctions[a.auctionID] then
            gone[#gone + 1] = a
        end
    end
    return #gone > 0, gone
end

-- gone (gear): the deal's auctions someone else took; its profit is theirs, not the deal's first.
-- ", 2 copies" / ", 1 copy, after you bought 1" for a missed note.
function L.copiesText(m)
    local t = ""
    if m.copies and (m.copies > 1 or m.bought) then
        t = (", %d %s"):format(m.copies, m.copies == 1 and "copy" or "copies")
    end
    if m.bought then
        t = t .. (", after you bought %d"):format(m.bought)
    end
    if m.atPress then
        t = t .. ", gone when you pressed"
    end
    return t
end

local function noteMissed(old, gone, atPress)
    local now = time()
    local profit = old.profit
    if gone then
        profit = 0
        for _, a in ipairs(gone) do
            profit = profit + (a.worth or 0) - a.u
        end
    end
    local m = { id = old.id, name = old.name or ("item " .. old.id), profit = profit, reason = old.reason,
        firstAt = old.firstAt or now, seenAt = old.seenAt or now, goneAt = now,
        copies = gone and #gone or nil, bought = old.bought, atPress = atPress }
    table.insert(L.missed, 1, m)
    L.missed[L.MISSED_KEEP + 1] = nil
    L.missedCount = L.missedCount + 1
    ns.print(("|cffff8040missed:|r %s (+%s %s%s): listed %s, still there %s, gone by %s"):format(m.name,
        ns.money(m.profit or 0), m.reason or "?", L.copiesText(m), date("%H:%M:%S", m.firstAt),
        date("%H:%M:%S", m.seenAt), date("%H:%M:%S", m.goneAt)))
    return m
end

-- A full-scan candidate checked lately that showed no deal at that cheapest price is not
-- checked again for that price (the next scans list the same auction until it sells).
L.NOTHING_KEEP = 3600
local nothing = {} -- [id|price key] = { price, at }
local hintPrice = {}
L.skipped = 0

-- The waiting candidates, in the order they are checked: priority first (from a Rare+ or
-- greenHigh round, or an expected profit of at least PRIORITY_PROFIT x minProfit), then by
-- expected profit. A full-scan candidate still waiting after SCAN_MAX_AGE is dropped: by then
-- the next rounds have seen its listing again if it is still there.
L.PRIORITY_KINDS = { rare = true, greenHigh = true }
L.PRIORITY_PROFIT = 2
L.SCAN_MAX_AGE = 180
L.dropped = 0
local meta = {} -- [id] = { price, est, src, at }

local function priority(m)
    return m ~= nil and (L.PRIORITY_KINDS[m.src] or (m.est or 0) >= L.PRIORITY_PROFIT * ns.db.settings.minProfit)
end
L.priority = priority

local function before(a, b)
    local ma, mb = meta[a], meta[b]
    -- full-scan candidates wait until no browse candidate is waiting (their listings are older)
    local sa, sb = (ma and ma.src or ""):sub(1, 4) == "scan", (mb and mb.src or ""):sub(1, 4) == "scan"
    if sa ~= sb then
        return sb
    end
    local pa, pb = priority(ma), priority(mb)
    if pa ~= pb then
        return pa
    end
    return ((ma and ma.est) or 0) > ((mb and mb.est) or 0)
end

local function dropStale()
    for i = #waiting, 1, -1 do
        local m = meta[waiting[i]]
        if m and (m.src or ""):sub(1, 4) == "scan" and gt() - m.at > L.SCAN_MAX_AGE then
            queued[waiting[i]] = nil
            meta[waiting[i]], hints[waiting[i]], hintPrice[waiting[i]] = nil, nil, nil
            table.remove(waiting, i)
            L.dropped = L.dropped + 1
        end
    end
end

-- id: the item; hint: the key it was seen under (a browse row's key table, or a full scan's
-- price key); price: the cheapest buyout seen; est: the expected profit; src: the round kind
-- or "scan".
local function priceKeyOf(id, k)
    if type(k) == "table" then
        local sfx = k.itemSuffix or 0
        return sfx == 0 and id or ns.db.suffixNames[id .. ":" .. sfx]
    end
    return k
end

L.found = {} -- [source] = candidates taken (sources end " grey" for Poor items)

function L.candidate(id, hint, price, est, src)
    if ns.ignored(id, priceKeyOf(id, hint)) then
        return -- the player ignores it (0.2.109)
    end
    local qOf = C_Item and C_Item.GetItemQualityByID
    if src and qOf and qOf(id) == 0 then
        src = src .. " grey"
    end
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
    if src then
        L.found[src] = (L.found[src] or 0) + 1
    end
    local old = meta[id]
    meta[id] = { price = price, est = math.max(est or 0, (queued[id] and old and old.est) or 0), src = src,
        at = gt() }
    if checking[id] then
        return
    end
    if queued[id] then
        for i, w in ipairs(waiting) do
            if w == id then
                table.remove(waiting, i)
                break
            end
        end
    end
    queued[id] = true
    local at = #waiting + 1
    for i, w in ipairs(waiting) do
        if before(id, w) then
            at = i
            break
        end
    end
    table.insert(waiting, at, id)
end

function L.waiting()
    return #waiting
end

-- The waiting ids in check order (a copy).
function L.queueOrder()
    local out = {}
    for i, id in ipairs(waiting) do
        out[i] = id
    end
    return out
end

function L.checkingAny()
    return next(checking) ~= nil
end

-- Between a browse round's pages: the next waiting candidate (best profit first) whose check is
-- a plain search, never a name browse (that would replace the round's results). nil if none.
function L.checkQuick(priorityOnly)
    dropStale()
    for i, id in ipairs(waiting) do
        if priorityOnly and not priority(meta[id]) then
            return nil -- sorted: no priority candidate after this one
        end
        if keys[id] or type(hints[id]) == "table" or not L.isGear(id) then
            table.remove(waiting, i)
            queued[id] = nil
            L.check(id, true)
            return id
        end
    end
end

-- The list's order: a test first; then disenchant, vendor, resale; within each, the listing seen
-- the shortest time first (0.2.108: the Seen column's time; none known last); then resales with
-- sales of their own seen (SOLD_MIN units: proof they sell, not only listings); then profit.
L.TYPE_ORDER = { test = 0, disenchant = 1, vendor = 2, market = 3 }
function L.proven(d)
    return d.reason == "market" and (d.soldN or 0) >= P.SOLD_MIN
end

function L.before(a, b)
    if a.test ~= b.test then
        return a.test == true
    end
    local ra, rb = L.TYPE_ORDER[a.reason] or 4, L.TYPE_ORDER[b.reason] or 4
    if ra ~= rb then
        return ra < rb
    end
    local sa, sb = a.listedSince or -math.huge, b.listedSince or -math.huge
    if sa ~= sb then
        return sa > sb -- listed most recently (shown the shortest time) first
    end
    local pa, pb = L.proven(a), L.proven(b)
    if pa ~= pb then
        return pa
    end
    if a.profit ~= b.profit then
        return a.profit > b.profit
    end
    return a.id < b.id
end

local function sortList()
    table.sort(L.list, L.before)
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

local function judge(v, s)
    return ns.Value.judge(v, s)
end

-- When each gear auction a deal check saw was first seen (saved per realm, kept SEEN_KEEP).
L.SEEN_KEEP = 3 * 86400
L.SEEN_ROWS = 20 -- the cheapest rows of a check are noted
function L.noteSeen(rows)
    local seen = ns.realm and ns.realm.seenAuctions
    if not seen then
        return
    end
    local now = time()
    for i = 1, math.min(#rows, L.SEEN_ROWS) do
        local id = rows[i].auctionID
        if id and not seen[id] then
            seen[id] = now
        end
    end
end

function L.listedSince(auctionID)
    local seen = ns.realm and ns.realm.seenAuctions
    return seen and auctionID and seen[auctionID] or nil
end

-- A version listed at about the same price as CLUSTER_MIN or more of its item's other versions
-- (their cheapest listings at the last full scan, within CLUSTER_GAP) is priced like the item as a
-- whole, not like its suffix. Its higher listings are no proof it sells for more: it stays a resale
-- deal only on its own sales (SOLD_MIN units seen sold), valued at what they sold for.
L.CLUSTER_GAP = 0.10
L.CLUSTER_MIN = 3
function L.cluster(id, key, price)
    local snap = ns.realm and ns.realm.snap
    local n, lo, hi = 0, nil, nil
    if not snap or key == id then
        return n
    end
    for _, k in ipairs(ns.Value.versions(id)) do
        local sn = k ~= key and snap[k]
        local u = sn and sn.sitU
        if u and math.abs(u - price) <= price * L.CLUSTER_GAP then
            n = n + 1
            lo = (lo and lo < u) and lo or u
            hi = (hi and hi > u) and hi or u
        end
    end
    return n, lo, hi
end

-- Listed unsold for 3 times the expected time between its sales (4 h to sittingHours): nobody
-- buys it at that price, so it is no resale deal. v: its valuation (Value.of).
local function sitting(since, s, v)
    return since and time() - since >= P.sitHours(v and v.rateFast, s.sittingHours) * 3600
end
L.sitting = sitting

-- A version whose cheapest listing sat unsold is held from resale (Value.of) until a unit is seen
-- selling under that price (Scan.settle) or P.HOLD_SECS pass: buyers weren't taking it there.
-- Only versions with a resale value to hold (v.relist).
function L.hold(key, u)
    local h = ns.realm.sitHold
    local cur = h[key]
    if not cur or u < cur.u or time() - cur.at > P.HOLD_SECS then
        h[key] = { u = u, at = time() }
    end
end

-- What a vendor pays for one listing: its own link's sell price. On Forever a link's bonus IDs
-- (random suffix, item level) can make it another price than the base item's, so the base
-- price is used only for a row without a link; a link whose item isn't loaded yet is worth 0
-- to a vendor until it is (no vendor deal on a guess).
function L.rowVendor(r, base)
    if type(r.link) ~= "string" then
        return base
    end
    local paid = ns.db.vendorPaid[tonumber(r.link:match("item:(%d+)"))] -- what a merchant really paid
    if paid then
        return paid
    end
    local get = C_Item and C_Item.GetItemInfo or GetItemInfo
    local name, _, _, _, _, _, _, _, _, _, sell = get(r.link)
    return name and sell or 0
end

-- A resale's confidence of selling `need` units at its price within sellDays: the model's, and as
-- learned from past resales (Ledger.confLearned). nil when its speed or watched time is unknown.
function L.confidence(rate, watched, need, s)
    local c = P.confidence(rate, watched, need, s.sellDays)
    if not c then
        return nil
    end
    return ns.Ledger.confLearned(c), c
end

-- minConfidence (percent; 0: off): a resale under it is no deal; unknown confidence passes (a
-- resale already needs its sale speed).
function L.belowConfidence(conf, s)
    return (s.minConfidence or 0) > 0 and conf ~= nil and conf * 100 < s.minConfidence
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
        -- the cheapest price level unchanged (same price, same units) since sittingHours ago
        local first
        for _, r in ipairs(rows) do
            if not r.own then
                first = r
                break
            end
        end
        local since = first and val.sitU == first.u and val.sitSince or nil
        if val.relist and sitting(since, s, val) then
            L.hold(id, first.u)
            if reason == "market" then
                return nil, ("cheapest listed %.0f h unsold"):format((time() - since) / 3600)
            end
        end
        local profit = P.profit(worth, qty, total)
        if profit < ns.Value.minProfit(reason, s, id) then
            return nil, "profit below minimum"
        end
        local conf, confModel, ahead
        if reason == "market" then
            -- units listed at or under the relist price besides ours: sold before ours are
            local under = 0
            for _, r in ipairs(rows) do
                if r.u <= v.market then
                    under = under + (r.c or 1)
                end
            end
            ahead = math.max(0, under - qty)
            conf, confModel = L.confidence(val.rate, val.watched, qty + ahead, s)
            if L.belowConfidence(conf, s) then
                return nil, "confidence below minimum"
            end
        end
        return { id = id, kind = kind, qty = qty, total = total, unit = math.floor(total / qty), worth = worth,
            conf = conf, confModel = confModel, ahead = ahead, watched = val.watched, sold = val.m and val.m.sold,
            profit = profit, reason = reason, market = v.market, rate = val.rate, rate7 = val.rate7, rateFast = val.rateFast,
            deMat = reason == "disenchant" and val.deMat or nil, dePer = val.dePer, room = room, full = full,
            soldPrice = val.soldPrice, soldN = val.soldN, soldLower = val.soldLower, listedSince = since,
            flips = val.flips, flip = val.flip }
    end
    -- Gear: one row is a bucket of identical auctions; PlaceBid buys one of them per press.
    -- A resale is one listing: the cheapest copy of its version, against the next listing of that
    -- version (another copy in its bucket, or the next row). A bulk of cheap copies is then no
    -- deal: relisting one would have to undercut the rest. Disenchant and vendor copies don't
    -- depend on each other (no relisting), so several can be bought, each a deal on its own.
    -- Each row is judged by its own version (valOf: its random suffix), else by val.
    -- A resale is worth at most the cheapest listing of its version left after ours (ceiling):
    -- that is what a relist has to undercut. Tightening one version can free a cheaper row of it,
    -- so the pick runs again until it settles.
    local ceiling = {} -- price key -> the lowest market value its next listing allows
    -- a row's quantity: copies of a one-per-auction item at that price (a press buys one, the rest
    -- stay listed), or for a stackable item one auction's stack (bought whole)
    local buckets = (ns.Value.maxStack(id) or 1) <= 1
    local valOfRow, keyOf = {}, {}
    for _, r in ipairs(rows) do
        local v, key = val, id
        if valOf then
            v, key = valOf(r)
        end
        local vendor = L.rowVendor(r, v.vendor)
        if vendor ~= v.vendor then
            v = setmetatable({ vendor = vendor }, { __index = v })
        end
        valOfRow[r], keyOf[r] = v, key
    end
    local auctions, valued, sat, shared, lowConf
    -- each version's cheapest listing (not ours): unsold for hours, the version is held (L.hold)
    local firstOf = {}
    for _, r in ipairs(rows) do
        if not r.own and not firstOf[keyOf[r]] then
            firstOf[keyOf[r]] = r
        end
    end
    for key, r in pairs(firstOf) do
        local v = valOfRow[r]
        local since = v.relist and L.listedSince(r.auctionID)
        if since and sitting(since, s, v) then
            L.hold(key, r.u)
            if v.market then
                sat = sat or since
            end
        end
    end
    local clusterOf = {} -- row -> { n, lo, hi } or false (worked out once per check)
    for _ = 1, 8 do
        auctions, valued = {}, false
        local perKey, spend, resold = {}, 0, {}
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
            local since = L.listedSince(r.auctionID)
            if reason == "market" and not r.own and sitting(since, s, v) then
                -- unsold for hours: no resale (left unpicked, it is the price a relist must undercut);
                -- disenchanting or vendoring it still can be
                sat = sat or since
                limit, reason, worth, cap, deRoom, deFull = judge(setmetatable({ market = false }, { __index = v }), s)
            end
            local cl
            if reason == "market" and not r.own then
                cl = clusterOf[r]
                if cl == nil then
                    local n, lo, hi = L.cluster(id, key, r.u)
                    cl = n >= L.CLUSTER_MIN and { n = n, lo = lo, hi = hi } or false
                    clusterOf[r] = cl
                end
                if cl then
                    -- priced like its other versions: only its own sales say it is worth more
                    shared = shared or cl
                    local sp = (v.soldN or 0) >= P.SOLD_MIN and v.soldPrice or nil
                    v = setmetatable({ market = sp and math.min(v.market, sp) or false, soldLower = sp and true }, { __index = v })
                    limit, reason, worth, cap, deRoom, deFull = judge(v, s)
                end
            end
            if reason == "market" and v.deSingle then
                -- one material only: disenchanting goes first when it profits at this price
                local l2, r2, w2, c2, dr2, df2 = judge(setmetatable({ market = false }, { __index = v }), s)
                if r2 == "disenchant" and r.u <= l2 and w2 - r.u >= ns.Value.minProfit(r2, s, id) then
                    limit, reason, worth, cap, deRoom, deFull, cl = l2, r2, w2, c2, dr2, df2, nil
                end
            end
            if limit and r.u <= limit and not r.own and r.u <= s.maxSpend and spend + r.u <= money
                and worth - r.u >= ns.Value.minProfit(reason, s, id)
                and (perKey[key] or 0) + (copiesBought[id] or 0) < cap
                and not (reason == "market" and resold[key]) then
                perKey[key], spend = (perKey[key] or 0) + 1, spend + r.u
                if reason == "market" then
                    resold[key] = true -- one resale copy per version
                end
                auctions[#auctions + 1] = { auctionID = r.auctionID, u = r.u, c = r.c, worth = worth, reason = reason,
                    market = v.market, rate = v.rate, rate7 = v.rate7, rateFast = v.rateFast, deMat = reason == "disenchant" and v.deMat or nil,
                    dePer = v.dePer, room = deRoom, full = deFull, key = key, itemKey = r.itemKey, row = r,
                    link = r.link, soldPrice = v.soldPrice, soldN = v.soldN, soldLower = v.soldLower, since = since,
                    cluster = reason == "market" and cl or nil, flips = v.flips, flip = v.flip, watched = v.watched,
                    sold = v.m and v.m.sold, sfx = key ~= id or nil }
            end
        end
        local picked, tightened = {}, false
        for _, a in ipairs(auctions) do
            picked[a.row] = true
        end
        for _, a in ipairs(auctions) do
            if a.reason == "market" then
                for _, r in ipairs(rows) do -- cheapest first
                    -- a bucket we buy one copy of still lists the rest at its price
                    if (not picked[r] or (buckets and (r.c or 1) > 1)) and not r.own and keyOf[r] == a.key then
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
    -- a resale's confidence: its version's units listed at or under its price besides ours sell first
    for i = #auctions, 1, -1 do
        local a = auctions[i]
        if a.reason == "market" then
            local under = 0
            for _, r in ipairs(rows) do
                if keyOf[r] == a.key and r.u <= a.market then
                    under = under + (r.c or 1)
                end
            end
            a.ahead = math.max(0, under - 1)
            a.conf, a.confModel = L.confidence(a.rate, a.watched, 1 + a.ahead, s)
            if L.belowConfidence(a.conf, s) then
                table.remove(auctions, i)
                lowConf = true
            end
        end
    end
    for _, a in ipairs(auctions) do
        a.row, a.key = nil, nil
    end
    if not valued then
        return nil, "no value"
    end
    if #auctions == 0 then
        if sat then
            return nil, ("cheapest listed %.0f h unsold"):format((time() - sat) / 3600)
        end
        if lowConf then
            return nil, "confidence below minimum"
        end
        if shared then
            return nil, ("listed like %d other versions (%s-%s), too few sales of its own"):format(shared.n,
                ns.money(shared.lo), ns.money(shared.hi))
        end
        return nil, "no listing under the limit"
    end
    -- The next press buys the first (cheapest) auction; the profit is the whole set's.
    local d = { id = id, kind = kind, auctions = auctions }
    L.setTotals(d)
    return d
end

-- A deal's name as the game names its next copy: gear with its random suffix ("Bracers of the
-- Bear", from the auction's link), as the window, chat, the "You won" message and the mail name it.
function L.nameOf(d)
    local a = d.auctions and d.auctions[1]
    d.name = (a and P.linkName(a.link)) or d.baseName or d.name
    return d.name
end

-- A gear deal's shown values: the next copy's price and resale, and all its copies' profit and
-- cost (each = the least profit of one copy, for a minimum raised later).
function L.setTotals(d)
    local a = d.auctions[1]
    d.unit, d.worth, d.reason = a.u, a.worth, a.reason
    d.market, d.rate, d.rate7, d.rateFast, d.room, d.full = a.market, a.rate, a.rate7, a.rateFast, a.room, a.full
    L.nameOf(d)
    d.soldPrice, d.soldN, d.soldLower, d.listedSince = a.soldPrice, a.soldN, a.soldLower, a.since
    d.cluster, d.flips, d.flip = a.cluster, a.flips, a.flip
    d.conf, d.confModel, d.ahead, d.watched, d.sold, d.sfx = a.conf, a.confModel, a.ahead, a.watched, a.sold, a.sfx
    local profit, cost, each = 0, 0, nil
    for _, x in ipairs(d.auctions) do
        profit, cost = profit + x.worth - x.u, cost + x.u
        each = math.min(each or math.huge, x.worth - x.u)
    end
    d.profit, d.cost, d.each = profit, cost, each
end

local function itemInfo(id)
    local name, _, quality, _, _, _, _, _, _, icon, vendor = (C_Item and C_Item.GetItemInfo or GetItemInfo)(id)
    if not name then
        return nil
    end
    ns.db.vendor[id] = vendor or 0
    if quality == 0 then
        ns.db.poor[id] = true
    end
    return { name = name, icon = icon, vendor = ns.db.vendorPaid[id] or vendor or 0 }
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
    local failed, bids, minBid = nil, 0, nil
    for _, key in ipairs(keyList) do
        A.request({ key = key, purpose = purpose, stat = stat, tag = id, cb = function(res, why)
            if res then
                kind = res.kind
                bids = bids + (res.bids or 0)
                if res.minBid and (not minBid or res.minBid < minBid) then
                    minBid = res.minBid
                end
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
                local res = kind and { kind = kind, rows = merged, bids = bids, minBid = minBid } or nil
                if res and not failed then
                    ns.API.noteCheck(id, res) -- ForeverSniperAPI
                end
                cb(res, failed)
            end
        end }, front)
    end
end

-- Why candidate checks found no deal (/snipe report): the cheapest buyout found against the
-- price the browse row or full scan showed, classed, the last FAILS_KEEP kept; per class counts;
-- checks and deals per source (round kind, scan, re-check).
L.FAILS_KEEP = 20
L.fails, L.failWhy, L.bySrc = {}, {}, {}
L.unitDeals = { deals = 0, several = 0 } -- new commodity deals; those under the minimum per unit

local function keyLabel(id, k)
    if type(k) == "table" then
        local sfx = k.itemSuffix or 0
        local pk = priceKeyOf(id, k) or (id .. ":#" .. sfx)
        return tostring(pk) .. ((k.itemLevel or 0) > 0 and (" ilvl " .. k.itemLevel) or "")
    end
    return k ~= nil and tostring(k) or nil
end

local function diagnose(id, res, why, val, valOf, seen, hint)
    local s = ns.db.settings
    local r
    for _, x in ipairs(res.rows) do
        if not x.own then
            r = x
            break
        end
    end
    if not r then
        return "only own listings", {}
    end
    local v, key = val, id
    if valOf then
        v, key = valOf(r)
    end
    local lim, reason, worth = ns.Value.judge(v, s)
    local lim0 = v.poor and P.buyLimit(nil, v.vendor, s, nil, v.noVendor)
        or P.buyLimit(v.market, v.vendor, s, v.de, v.noVendor)
    local d = { cheapest = r.u, qty = r.c, limit = lim, worth = worth, reason = reason, rowKey = key,
        minBid = res.minBid }
    local pk = priceKeyOf(id, hint)
    local cls
    if seen and r.u > seen then
        if res.minBid and res.minBid <= seen then
            cls = "seen price was a bid"
        elseif (r.c or 1) > 1 and r.u / r.c <= seen then
            cls = "seen price per item, listing a stack"
        else
            cls = "cheapest buyout above the seen price (sold or bid)"
        end
    elseif pk and key and pk ~= key then
        cls = "listed as another version than seen"
    elseif why == "profit below minimum" then
        cls = "profit under the minimum"
    elseif why and why:find("^cheapest listed") then
        cls = "cheapest listed unsold for hours"
    elseif why and why:find("^listed like") then
        cls = "priced like its other versions"
    elseif v.postExpired then
        cls = "your post expired unsold"
    elseif v.why == "held" then
        cls = "held: its listing sat unsold"
    elseif v.why == "sales" then
        cls = "too few of its own sales seen"
    elseif v.flipped then
        cls = "mostly bought by resellers"
    elseif v.rate and v.rate7 and v.rate < s.minSales and v.rate7 >= s.minSales then
        cls = "slower in the last 2 days"
    elseif not lim then
        cls = "no value at check"
    elseif r.u > lim then
        cls = (lim0 and r.u <= lim0) and "sale speed or disenchant room cap" or "over the limit at check"
    elseif r.u > s.maxSpend or r.u > GetMoney() then
        cls = "spend cap or money"
    elseif worth - r.u < ns.Value.minProfit(reason, s, id) then
        cls = "profit under the minimum"
    else
        cls = "next listing caps the resale"
    end
    return cls, d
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
    local hint, hp, m0 = hints[id], hintPrice[id], meta[id]
    hints[id], hintPrice[id], meta[id] = nil, nil, nil
    local old0 = byId[id]
    local purpose = test and "test" or (old0 and "re-check" or "deal check")
    local stat = { searches = 0, queue = 0, answer = 0, timeouts = 0, started = started }
    local src = (purpose == "deal check" and m0 and m0.src) or purpose
    local nKeys = 0
    local function finishWith(res, why)
        checking[id] = nil
        L.lastCheckMs = (gt() - started) * 1000
        -- What one check cost (/snipe report): searches, time queued, time waiting for answers.
        L.lastCheck = { ms = L.lastCheckMs, name = info.name, purpose = purpose, keys = nKeys, stat = stat,
            why = why, src = src, firstWait = stat.firstSent and (stat.firstSent - started) or nil }
        if not L.slowCheck or L.lastCheckMs > L.slowCheck.ms then
            L.slowCheck = L.lastCheck
        end
        local old = byId[id]
        local deal, moneyOnly
        if res and (ns.db.ignored[id] or ns.ignoredVer[id] and L.isGear(id)) then
            -- ignored by the player (0.2.109; also while this check was out): as if not listed
            local keep = {}
            for _, r in ipairs(res.rows) do
                if not ns.ignored(id, ns.Value.priceKey(id, P.suffixOf(r.link), r.link)) then
                    keep[#keep + 1] = r
                end
            end
            res = setmetatable({ rows = keep }, { __index = res })
        end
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
            if #res.rows > 0 then
                ns.Value.noteKind(id, res.kind) -- one per auction, or a commodity (Value.single)
            end
            if res.kind == "item" then
                L.noteSeen(res.rows)
            end
            deal, why = L.evaluate(id, res.kind, res.rows, val, ns.db.settings, GetMoney(), test or (old and old.test),
                valOf)
            if not deal and purpose == "deal check" then
                local cls, d = diagnose(id, res, why, val, valOf, m0 and m0.price, hint)
                d.class, d.name, d.src, d.seen, d.est, d.at = cls, info.name, src, m0 and m0.price, m0 and m0.est, time()
                d.seenKey = keyLabel(id, hint)
                table.insert(L.fails, 1, d)
                L.fails[L.FAILS_KEEP + 1] = nil
                L.failWhy[cls] = (L.failWhy[cls] or 0) + 1
                -- Gold changes: a check that failed only on money or the spend cap is not remembered.
                if cls == "spend cap or money" then
                    moneyOnly = true
                    ns.Browse.forget(id, GetMoney())
                end
            end
        end
        if purpose == "deal check" and res and #res.rows == 0 then
            local cls = res.minBid and "only bids listed" or "not listed now"
            table.insert(L.fails, 1, { class = cls, name = info.name, src = src, seen = m0 and m0.price,
                est = m0 and m0.est, minBid = res.minBid, seenKey = keyLabel(id, hint), at = time() })
            L.fails[L.FAILS_KEEP + 1] = nil
            L.failWhy[cls] = (L.failWhy[cls] or 0) + 1
        end
        if not test then
            local b = L.bySrc[src]
            if not b then
                b = { checks = 0, deals = 0, ms = 0 }
                L.bySrc[src] = b
            end
            b.checks, b.ms = b.checks + 1, b.ms + L.lastCheckMs
            if deal then
                b.deals = b.deals + 1
            end
        end
        if hp and not test and type(hint) ~= "table" then
            if deal then
                nothing[id .. "|" .. hint] = nil
            elseif res and not moneyOnly then -- answered, and nothing worth buying at that price
                nothing[id .. "|" .. hint] = { price = hp, at = gt() }
            end
        end
        if deal then
            deal.icon, deal.checkedAt = info.icon, gt()
            deal.baseName = info.name
            L.nameOf(deal)
            deal.src = (old and old.src) or src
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
            deal.bought = old and old.bought
            if not old and deal.kind == "commodity" and not deal.test then
                -- Did it need several units to reach the minimum? (would a per-unit rule lose it)
                local u = L.unitDeals
                u.deals = u.deals + 1
                if deal.worth - deal.unit < ns.Value.minProfit(deal.reason, ns.db.settings, deal.id) then
                    u.several = u.several + 1
                end
            end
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
                ns.AH.holdDeal(id, ns.db.settings.dealHold) -- the press the alert asks for finds the AH free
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
            local gone, list = listingsGone(old, res)
            if gone then
                noteMissed(old, list)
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
        A.request({ browse = info.name, id = id, purpose = "name lookup", stat = stat, tag = id, cb = function(res, why)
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

function L.get(id)
    return byId[id]
end

function L.top()
    return L.list[1]
end

-- The top deal's re-check: every 3 s for its first 30 s on top (cheap items go in 0-6 s, so a gone
-- deal leaves the window before the press), then backing off while the same deal stays on top
-- unbought (player away, over the spend cap): { seconds on top up to, re-check every }.
L.TOP_STEPS = { { 30, 3 }, { 60, 6 }, { 120, 12 }, { math.huge, 30 } }
L.TOP_RECHECK = L.TOP_STEPS[1][2]
L.topChecks = 0 -- top-deal re-checks sent (per cycle in /snipe report)
local topId, topSince

-- Seconds between the top deal's re-checks now, and how long it has been on top.
function L.topInterval()
    local top = L.list[1]
    if not top then
        topId = nil
        return L.TOP_RECHECK, 0
    end
    if top.id ~= topId then
        topId, topSince = top.id, gt()
    end
    local on = gt() - topSince
    for _, st in ipairs(L.TOP_STEPS) do
        if on < st[1] then
            return st[2], on
        end
    end
end

function L.topDue()
    local top = L.list[1]
    if top and not checking[top.id] and gt() - top.checkedAt > L.topInterval() then
        return top
    end
end

-- Re-check the top deal (between browse pages, or when nothing else is out).
function L.checkTop(top)
    L.topChecks = L.topChecks + 1
    L.check(top.id, true)
end

function L.age(d)
    return gt() - d.checkedAt
end

-- A gear press the game didn't answer: one search of its auction's key. cb(true) when the auction
-- is still listed, cb(false) when it is gone, cb(nil, why) with no answer.
function L.probe(id, itemKey, auctionID, cb)
    if not itemKey then
        return cb(nil, "no item key")
    end
    local stat = { searches = 0, queue = 0, answer = 0, timeouts = 0, started = gt() }
    searchAll(id, { itemKey }, function(res, why)
        if not res then
            return cb(nil, why or "no answer")
        end
        for _, r in ipairs(res.rows) do
            if r.auctionID == auctionID then
                return cb(true)
            end
        end
        cb(false)
    end, true, "press probe", stat)
end

-- The deal's auctions were just seen listed (a probe): fresh again.
function L.touch(id)
    local d = byId[id]
    if d then
        d.checkedAt = gt()
        ns.UI.refresh()
    end
end

-- After a gear purchase: the deal is searched again before the next press (the bucket's
-- auction id may have changed), which the background refresh does at once.
-- A gear auction we bought: it leaves the deal at once. The next copy (if any) shows and is
-- bought by the next press; with none left the deal goes and the item is checked again (more may
-- be listed than the deal held).
-- Take one auction out of a gear deal: the next copy shows, or with none left the deal goes and
-- the item is checked again. Returns the auction taken out.
local function takeOut(d, auctionID)
    local out
    for i, a in ipairs(d.auctions or {}) do
        if a.auctionID == auctionID then
            out = table.remove(d.auctions, i)
            break
        end
    end
    local a = d.auctions and d.auctions[1]
    if d.test or not a then
        remove(d.id)
        if not d.test then
            L.candidate(d.id)
        end
    else
        L.setTotals(d)
        sortList()
    end
    return out
end

function L.boughtAuction(id, auctionID)
    copiesBought[id] = (copiesBought[id] or 0) + 1
    local d = byId[id]
    if d then
        d.bought = (d.bought or 0) + 1
        takeOut(d, auctionID)
    end
    ns.UI.refresh()
end

-- The game refused a purchase at the auction's buyout ("You must meet the min bid"): that auction
-- is left out of every deal this session (it would refuse again); the deal's next copy shows.
function L.refuse(id, auctionID)
    ownAuctions[auctionID] = nil
    refusedAuctions[auctionID] = true
    local d = byId[id]
    if d then
        takeOut(d, auctionID)
    end
    ns.UI.refresh()
end

function L.refused(auctionID)
    return auctionID ~= nil and refusedAuctions[auctionID] == true
end

-- A press found its auction already gone (the game's "item not found"): someone bought it (or it
-- was cancelled) since the last check. Noted as missed, and the next copy shows. Returns the
-- missed note, or nil when it wasn't this deal's auction.
function L.goneAtPress(id, auctionID)
    ownAuctions[auctionID] = nil
    local d = byId[id]
    if not d then
        return nil
    end
    local a = takeOut(d, auctionID)
    if not a or d.test then
        ns.UI.refresh()
        return nil
    end
    local m = noteMissed(d, { a }, true)
    ns.UI.refresh()
    return m
end

-- The ignore list changed for this item: its deal and queued check go; one that had either is
-- checked again unless the whole item is ignored (a version's deal may hold other versions).
function L.ignoreChanged(id)
    local had = byId[id] or queued[id]
    remove(id)
    if queued[id] then
        queued[id] = nil
        for i, w in ipairs(waiting) do
            if w == id then
                table.remove(waiting, i)
                break
            end
        end
    end
    if had then
        L.candidate(id) -- no search for an item that had nothing going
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

-- A minimum profit changed (window slider, /snipe set): deals now under it go; lowered, the
-- "nothing at that price" memory goes too, so items it held back are checked again.
function L.minChanged(lowered)
    local s = ns.db.settings
    for i = #L.list, 1, -1 do
        local d = L.list[i]
        if not d.test and (d.each or d.profit) < ns.Value.minProfit(d.reason, s, d.id) then
            -- a copy under the new minimum changes the set (and its resale price): checked again
            remove(d.id)
            if d.kind ~= "commodity" then
                L.candidate(d.id)
            end
        end
    end
    if lowered then
        nothing = {}
    end
    ns.UI.refresh()
end

-- deWorstLoss or deLikely changed (the DE risk slider): disenchant deals now over their limit go
-- at once (checked again, as another deal type may take them); raised, held-back items are
-- looked at again.
function L.capChanged(raised)
    local day = ns.Data.today()
    for i = #L.list, 1, -1 do
        local d = L.list[i]
        if not d.test and d.reason == "disenchant" then
            local limit, reason = ns.Value.limit(ns.Value.of(d.id, day))
            local hi = d.unit or 0
            for _, a in ipairs(d.auctions or {}) do
                hi = math.max(hi, a.u or 0)
            end
            if reason ~= "disenchant" or not limit or hi > limit then
                remove(d.id)
                if d.kind ~= "commodity" then
                    L.candidate(d.id)
                end
            end
        end
    end
    if raised then
        nothing = {}
        ns.Browse.forgetAll()
    end
    ns.UI.refresh()
end

function L.clear()
    L.list, byId, waiting, queued, hints, hintPrice, meta = {}, {}, {}, {}, {}, {}, {}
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
        L.checkTop(top)
        return
    end
    -- Drop deals no one re-checked for 10 minutes.
    for i = #L.list, 1, -1 do
        if L.age(L.list[i]) > 600 then
            remove(L.list[i].id)
        end
    end
    dropStale()
    if waiting[1] and ns.Browse.takeCheckSlot() then
        local id = table.remove(waiting, 1)
        queued[id] = nil
        L.check(id)
    end
end

return L
