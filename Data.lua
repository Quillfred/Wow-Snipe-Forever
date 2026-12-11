-- Saved data: settings, the full-scan cooldown and each realm's price history.
-- Checked on every login; anything malformed is dropped and rebuilt from new scans.
local _, ns = ...
local P = ns.Pricing
local D = {}
ns.Data = D

D.VERSION = 1
D.SCANS_PER_DAY = 32 -- scan prices kept per item per day

-- name = { default, min, max }
D.SETTINGS = {
    maxPct = { 0.70, 0.05, 0.95 }, -- buy at most at this share of market value
    minProfit = { 50000, 0, P.MAX_PRICE }, -- copper per market resale (5g; the window's slider)
    vendorMinProfit = { 1000, 0, P.MAX_PRICE }, -- copper per vendor flip (10s)
    maxSpend = { 5000000, 1, P.MAX_PRICE }, -- copper per purchase (500g)
    maxUnits = { 20, 1, 10000 }, -- commodity units per deal
    maxCopies = { 3, 1, 100 }, -- auctions of one gear item per deal
    postDuration = { 1, 1, 3 }, -- Post next: 1 = 2 h (the default since 0.2.106), 2 = 8 h, 3 = 24 h
    sittingHours = { 12, 1, 72 }, -- a cheapest listing seen unsold this long is no resale deal
    resaleNeedsSales = { 1, 0, 1 }, -- 1: a resale needs P.SOLD_MIN units of its own version seen sold (14 days)
    cancelMinProfit = { 2000, 0, P.MAX_PRICE }, -- Cancel next: a repost must still make this after both deposits (20s)
    dumpPct = { 70, 0, 100 }, -- Post/Cancel next: listings under this % of the 14-day value may be a dump (0: off)
    dumpShare = { 10, 0, 100 }, -- ...skipped while they hold under this % of the units listed (more: the price moved)
    minDays = { 3, 1, 14 }, -- days of data before market deals are offered
    staleDays = { 2, 0, 13 }, -- newest data must be at most this many days old
    maxSellerShare = { 0.8, 0.1, 1 }, -- skip when one seller holds more of the market
    depositRate = { 0.6, 0, 10 }, -- 24 h deposit as a share of the sell price (measured: 60%); 2 h and 8 h are 1/12 and 1/3 of it
    relists = { 1, 0, 10 }, -- expected failed relists per unit
    recheckAge = { 8, 1, 120 }, -- seconds a deal's auctions stay trusted
    dealHold = { 8, 0, 60 }, -- seconds other searches wait after a new deal is found, so a press finds the AH free (0: off)
    quoteTolerance = { 0.05, 0, 0.5 }, -- commodity quote may exceed what we saw by this much
    testCap = { 50000, 1, 10000000 }, -- the buy test never spends more (5g)
    dePct = { 0.85, 0.05, 0.99 }, -- buy for disenchanting at most at this share of its value
    disenchant = { 1, 0, 1 }, -- 1: value gear by its disenchant result (needs SkillRoute)
    deMinProfit = { 2000, 0, P.MAX_PRICE }, -- copper per disenchant deal (20s)
    deLikely = { 1, 0, 1 }, -- 1: a disenchant buy must pay for itself in the likeliest outcome alone
    deWorstLoss = { 50000, 0, P.MAX_PRICE }, -- copper a disenchant buy may lose on its low roll (5g; the DE risk slider)
    speedCheck = { 5, 0, 100 }, -- market data (ForeverMarketData): our sale speed over this many times the region's is cut to the region's (0: off)
    priceCheck = { 1, 0, 1 }, -- 1: a resale is valued at no more than the market data's 14-day value
    minConfidence = { 0, 0, 99 }, -- percent: a resale under this confidence is no deal (0: off)
    deSellDays = { 2, 0.5, 30 }, -- buy for disenchanting at most what the material's sales take in this many days
    onePress = { 1, 0, 1 }, -- 1: a commodity is confirmed when its quote arrives, if still a deal (0: press again)
    deMinScans = { 8, 1, 64 }, -- scans of a material (today and yesterday) before its early price is used
    minSales = { 1, 0, 1000 }, -- market deals only for items selling at least this many a day
    sellDays = { 3, 0.5, 30 }, -- buy at most what sells in this many days
    browseFilters = { 1, 0, 1 }, -- 1: browse rounds use the AH's quality and category filters
    vendorGreys = { 1, 0, 1 }, -- vendor rounds browse greys too (0: whites only; the full scan still reads greys)
    vendorEvery = { 5, 0, 100 }, -- every Nth goods round browses greys and whites for vendor flips (0: never)
    keyNames = { 1, 0, 1 }, -- 1: ask the AH for unnamed browse suffixes' names (0: only learn them from deal checks)
    greenLowFrom = { 21, 1, 40 }, -- greenLow rounds start at this required level (lower greens: full scan only)
    lowEvery = { 5, 0, 100 }, -- every Nth big gear round browses greens below the greenHigh level (0: never)
    midEvery = { 3, 0, 100 }, -- every Nth big gear round browses greens from 41 up to the greenHigh level (0: never)
    greenLevel = { 0, 0, 56 }, -- greenHigh rounds start at this required level (0: tuned to ~10 s rounds, never above 41)
    sound = { 1, 0, 1 },
}

local function today()
    return math.floor(GetServerTime() / 86400)
end
D.today = today

-- Check and repair the saved table. Returns the usable db and a short report.
function D.load(raw, day)
    local notes = {}
    if type(raw) ~= "table" or raw.version ~= D.VERSION then
        if raw ~= nil then
            notes[#notes + 1] = "saved data was from another version or unreadable: starting fresh"
        end
        raw = { version = D.VERSION }
    end
    -- settings
    local s = type(raw.settings) == "table" and raw.settings or {}
    for k, spec in pairs(D.SETTINGS) do
        local v = s[k]
        if not (P.finite(v) and v >= spec[2] and v <= spec[3]) then
            if v ~= nil then
                notes[#notes + 1] = "setting " .. k .. " was invalid: reset"
            end
            s[k] = spec[1]
        end
    end
    for k in pairs(s) do
        if not D.SETTINGS[k] then
            s[k] = nil
        end
    end
    raw.settings = s
    -- 0.1.6: the deposit default was 0.15 before it was measured (0.6); move the old default along.
    if (raw.settingsRev or 1) < 2 then
        if s.depositRate == 0.15 then
            s.depositRate = 0.6
            notes[#notes + 1] = "deposit rate updated to the measured 60% of vendor price"
        end
        raw.settingsRev = 2
    end
    -- 0.2.38: greenLow rounds start at 21 (greens 1-20 disenchant below deMinProfit; the full scan
    -- still reads them); move the old default along.
    if raw.settingsRev < 3 then
        if s.greenLowFrom == 1 then
            s.greenLowFrom = 21
            notes[#notes + 1] = "greenLow rounds now start at level 21 (greens 1-20 are left to the full scan)"
        end
        raw.settingsRev = 3
    end
    -- 0.2.106: Post next lists for 2 hours by default (was 8); move the old default along.
    if raw.settingsRev < 4 then
        if s.postDuration == 2 then
            s.postDuration = 1
            notes[#notes + 1] = "Post next now lists for 2 hours (/snipe set postDuration 2 for 8 hours)"
        end
        raw.settingsRev = 4
    end
    -- The last full scan's summary, shown in the window after a /reload.
    local l = raw.lastScan
    if type(l) ~= "table" or not P.finite(l.at) or not (type(l.failed) == "string"
        or (P.finite(l.rows) and P.finite(l.items) and P.finite(l.candidates) and P.finite(l.waitS))) then
        raw.lastScan = nil
    end
    if raw.lastScan and raw.lastScan.short ~= nil and type(raw.lastScan.short) ~= "string" then
        raw.lastScan.short = nil
    end
    -- 0.2.116: the last full scan calls: who called, how long after the last, the answer's wait or
    -- why none came (Scan.logCall)
    if type(raw.scanLog) ~= "table" then
        raw.scanLog = {}
    end
    for i = #raw.scanLog, 1, -1 do
        local e = raw.scanLog[i]
        if type(e) ~= "table" or not P.finite(e.at) or type(e.by) ~= "string"
            or (e.gap ~= nil and not P.finite(e.gap)) or (e.wait ~= nil and not (P.finite(e.wait) and e.wait >= 0))
            or (e.lost ~= nil and type(e.lost) ~= "string") then
            table.remove(raw.scanLog, i)
        else
            e.late, e.read, e.unseen = e.late == true or nil, e.read == true or nil, e.unseen == true or nil
        end
    end
    -- Browse keys number random suffixes differently from links: "id:number" -> "id:of the X",
    -- learned from deal checks (Value.learnSuffix).
    -- Window positions {point, relPoint, x, y} (UI.lua); a bad entry falls back to the default spot.
    local ANCHORS = { TOPLEFT = true, TOP = true, TOPRIGHT = true, LEFT = true, CENTER = true, RIGHT = true,
        BOTTOMLEFT = true, BOTTOM = true, BOTTOMRIGHT = true }
    if type(raw.windows) ~= "table" then
        raw.windows = {}
    end
    for k, w in pairs(raw.windows) do
        -- an old "de" spot (the floating Disenchant button before 0.2.67) is dropped
        if (k ~= "main" and k ~= "report" and k ~= "sounds" and k ~= "commands") or type(w) ~= "table" or not ANCHORS[w[1]]
            or not ANCHORS[w[2]] or not P.finite(w[3]) or not P.finite(w[4]) then
            raw.windows[k] = nil
        end
    end
    if raw.ledgerOpen ~= true then
        raw.ledgerOpen = nil -- the ledger window was open: open it with the sniper window
    end
    -- Window sizes {width, height} (the report window is resizable); a bad entry gets the default.
    ns.Sounds.clean(raw) -- 0.2.69: a sound per deal type
    if type(raw.sizes) ~= "table" then
        raw.sizes = {}
    end
    for k, sz in pairs(raw.sizes) do
        if k ~= "report" or type(sz) ~= "table" or not P.finite(sz[1]) or not P.finite(sz[2])
            or sz[1] < 400 or sz[2] < 200 or sz[1] > 10000 or sz[2] > 10000 then
            raw.sizes[k] = nil
        end
    end
    if type(raw.suffixNames) ~= "table" then
        raw.suffixNames = {}
    end
    for k, v in pairs(raw.suffixNames) do
        if type(k) ~= "string" or not k:match("^%d+:%-?%d+$") or type(v) ~= "string" or not v:match("^%d+:%a") then
            raw.suffixNames[k] = nil
        end
    end
    if raw.noBrowseWhileReading ~= true then
        raw.noBrowseWhileReading = nil -- learned when a browse spoiled a full scan being read (Scan.lua)
    end
    if not (P.finite(raw.lastReplicate) and raw.lastReplicate > 0) then
        raw.lastReplicate = 0
    end
    -- realms
    if type(raw.realms) ~= "table" then
        raw.realms = {}
    end
    local dropped, items = 0, 0
    for rk, r in pairs(raw.realms) do
        if type(rk) ~= "string" or type(r) ~= "table" or type(r.items) ~= "table" then
            raw.realms[rk] = nil
            dropped = dropped + 1
        else
            for id, days in pairs(r.items) do
                local clean, bad = nil, 1
                if P.validKey(id) then -- an item id, or "id:suffix" for a random-suffix version of gear
                    clean, bad = P.cleanDays(days, day)
                    -- (old whole days close at the item's first price of a day, or after a full
                    -- scan: D.record and D.prune, not here, so a login does no extra work)
                end
                dropped = dropped + bad
                r.items[id] = clean
                if clean then
                    items = items + 1
                end
            end
            -- 0.2.124: gear versions' sales before this counted units of an item whose rows came
            -- without links in one scan (missed, then back next scan): taken out once.
            if r.salesRev ~= 2 then
                for key, days in pairs(r.items) do
                    if type(key) == "string" then
                        P.dropSales(days, day)
                    end
                end
                r.salesRev = 2
                notes[#notes + 1] = "random-suffix sales history cleared (some were miscounted); it rebuilds over the next days"
            end
            -- 0.2.125: resale outcomes per confidence band (Ledger.settleEv): { n, hits, pred }
            if type(r.calib) ~= "table" then
                r.calib = nil
            else
                for i, rec in pairs(r.calib) do
                    if type(i) ~= "number" or i < 1 or i > #P.CONF_BANDS + 1 or i ~= math.floor(i) or type(rec) ~= "table"
                        or not (P.finite(rec.n) and rec.n >= 1 and P.finite(rec.hits) and rec.hits >= 0 and rec.hits <= rec.n
                        and P.finite(rec.pred) and rec.pred >= 0 and rec.pred <= rec.n) then
                        r.calib[i] = nil
                    end
                end
            end
            -- last look at each item's cheap listings, for sale speed and sold prices:
            -- { at, level, levels = { u, c, s, ... }, sellers = { name }, totals = { units }, sit* }
            if type(r.snap) ~= "table" then
                r.snap = {}
            end
            for id, sn in pairs(r.snap) do
                if not P.validKey(id) or type(sn) ~= "table" or not P.finite(sn.at) or not P.finite(sn.level) then
                    r.snap[id] = nil
                else
                    sn.units = nil -- before 0.2.60: cheap units of all sellers together
                    -- 0.2.60: listings by seller (a repost is no sale); a bad or older one is dropped
                    local lv, sl, tt = sn.levels, sn.sellers, sn.totals
                    local ok = type(lv) == "table" and type(sl) == "table" and type(tt) == "table"
                        and #lv % 3 == 0
                    for i = 1, ok and #lv or 0, 3 do
                        local u, c, si = lv[i], lv[i + 1], lv[i + 2]
                        if not (P.finite(u) and u >= 0 and P.finite(c) and c > 0 and P.finite(si) and sl[si]) then
                            ok = false
                        end
                    end
                    for i = 1, ok and #sl or 0 do
                        if type(sl[i]) ~= "string" or not P.finite(tt[i]) or tt[i] < 0 then
                            ok = false
                        end
                    end
                    if not ok then
                        sn.levels, sn.sellers, sn.totals = nil, nil, nil
                    end
                    if not (P.finite(sn.sitU) and P.finite(sn.sitC) and P.finite(sn.sitSince)) then
                        sn.sitU, sn.sitC, sn.sitSince = nil, nil, nil
                    end
                    local f = sn.flip
                    if f ~= nil and not (type(f) == "table" and P.finite(f.to) and P.finite(f.from) and P.finite(f.n)
                        and f.n > 0 and P.finite(f.at)) then
                        sn.flip = nil
                    end
                    -- 0.2.68: Short time left per entry, and a pair's sales held for the relist check
                    if not D.validShort(sn.short, sn.levels) then
                        sn.short = nil
                    end
                    if not D.validShort(sn.medium, sn.levels) then
                        sn.medium = nil
                    end
                    if not D.validPend(sn.pend) then
                        sn.pend = nil
                    end
                end
            end
            -- 0.2.56: when each gear auction a deal check saw was first seen (auctionID -> time)
            if type(r.seenAuctions) ~= "table" then
                r.seenAuctions = {}
            end
            for aid, at in pairs(r.seenAuctions) do
                if not P.finite(aid) or not P.finite(at) or time() - at > ns.Deals.SEEN_KEEP then
                    r.seenAuctions[aid] = nil
                end
            end
            -- 0.2.68: versions held from resale after a listing sat: key -> { u = its price, at }
            if type(r.sitHold) ~= "table" then
                r.sitHold = {}
            end
            for k, h in pairs(r.sitHold) do
                if not P.validKey(k) or type(h) ~= "table" or not P.finite(h.u) or not P.finite(h.at)
                    or time() - h.at > P.HOLD_SECS then
                    r.sitHold[k] = nil
                end
            end
            -- purchases for disenchanting, per material: { { time, units it will yield }, ... }
            if type(r.deBuys) ~= "table" then
                r.deBuys = {}
            end
            for mat, list in pairs(r.deBuys) do
                local ok = type(mat) == "number" and type(list) == "table"
                if ok then
                    for _, b in ipairs(list) do
                        if type(b) ~= "table" or not P.finite(b[1]) or not P.finite(b[2]) or b[2] < 0 then
                            ok = false
                        end
                    end
                end
                if not ok then
                    r.deBuys[mat] = nil
                end
            end
            -- seconds of close scan pairs watched, per day (sale speed needs P.SALES_MIN_SECS)
            if type(r.watch) ~= "table" then
                r.watch = {}
            end
            for d, secs in pairs(r.watch) do
                if not P.finite(d) or not P.finite(secs) or secs < 0 then
                    r.watch[d] = nil
                end
            end
            if not P.finite(r.lastScanAt) then
                r.lastScanAt = nil
            end
            -- 0.2.40: before `watch` was kept, the most any item was watched each day is the best guess.
            if not next(r.watch) then
                for _, days in pairs(r.items) do
                    for d, e in pairs(days) do
                        if P.finite(e.secs) and day - d < P.SALES_DAYS and e.secs > (r.watch[d] or 0) then
                            r.watch[d] = e.secs
                        end
                    end
                end
            end
            r.ledger = ns.Ledger.clean(r.ledger, time())
            -- once each: a disenchant cast by hand before those were recorded (Ledger.HAND_DES); 0.2.130's
            -- handDE flag marks the first done
            local done = type(r.handDEs) == "table" and r.handDEs or { ironfeather = r.handDE == true or nil }
            for _, h in ipairs(ns.Ledger.HAND_DES) do
                if not done[h.case] then
                    local name = ns.Ledger.repairHandDE(r.ledger, h)
                    if name then
                        notes[#notes + 1] = (h.bid and "%s: its disenchant by hand and its %s's sale added to the ledger"
                            or "%s: its disenchant by hand added to the ledger; its %s is ready for Post next")
                            :format(name, h.matName)
                    end
                    done[h.case] = true
                end
            end
            r.handDEs, r.handDE = done, nil
            if type(r.peak) ~= "table" or not P.finite(r.peak.total) or not P.finite(r.peak.at) then
                r.peak = nil
            end
        end
    end
    if dropped > 0 then
        notes[#notes + 1] = dropped .. " malformed saved price entries dropped"
    end
    return raw, notes, items
end

-- The realm's history table, made on first use.
function D.realm(db, key)
    local r = db.realms[key]
    if not r then
        r = { items = {}, snap = {}, deBuys = {}, watch = {}, seenAuctions = {}, sitHold = {}, ledger = ns.Ledger.clean(nil, time()) }
        db.realms[key] = r
    end
    return r
end

-- Seconds of close scan pairs watched over the sale-speed window (P.SALES_DAYS).
function D.watched(realm, day)
    local n = 0
    for d, secs in pairs(realm and realm.watch or {}) do
        if day - d >= 0 and day - d < P.SALES_DAYS then
            n = n + secs
        end
    end
    return n
end

local cache = {} -- market value per item id, cleared when the item gets new data or the day changes
local cacheDay

function D.market(realm, id, day)
    if cacheDay ~= day then
        cache, cacheDay = {}, day
    end
    local m = cache[id]
    if m == nil then
        local days = realm.items[id]
        m = days and P.marketValue(days, day) or false
        cache[id] = m
    end
    return m or nil
end

-- An item's record for one day, to change: its open days unpacked first (Pricing.openDays) and
-- the day's saved text dropped (it is packed again at logout). new: the day was just made.
local function dayOf(realm, id, day)
    local days = realm.items[id]
    if not days then
        days = {}
        realm.items[id] = days
    end
    P.openDays(days, day)
    local e = days[day]
    if not e then
        e = { p = {}, s = {} }
        days[day] = e
        return e, days, true
    end
    P.openChunk[e] = nil
    return e, days, false
end

-- Add one scan's price for an item: whole copper, the share to 4 decimals (finer means nothing,
-- and the saved text stays exact and short).
function D.record(realm, id, price, share, day)
    local e, days, new = dayOf(realm, id, day)
    if new then
        D.compact(days, day) -- a new day: older ones close, those out of the window go
    end
    price, share = math.floor(price + 0.5), math.floor(share * 1e4 + 0.5) / 1e4
    if #e.p < D.SCANS_PER_DAY then
        e.p[#e.p + 1], e.s[#e.s + 1] = price, share
    else
        local i = math.random(D.SCANS_PER_DAY)
        e.p[i], e.s[i] = price, share
    end
    cache[id] = nil
end

-- A snapshot's Short units per entry: { [entry's first index] = units }, within the entry's units.
function D.validShort(short, levels)
    if short == nil then
        return true
    end
    if type(short) ~= "table" or type(levels) ~= "table" then
        return false
    end
    for i, n in pairs(short) do
        if not (P.finite(i) and i % 3 == 1 and P.finite(n) and n > 0 and P.finite(levels[i + 1]) and n <= levels[i + 1]) then
            return false
        end
    end
    return true
end

-- A held pair's sales: { sold, gp, low, by = { [seller] = { units, total } } }.
function D.validPend(p)
    if p == nil then
        return true
    end
    if not (type(p) == "table" and P.finite(p.sold) and p.sold > 0 and P.finite(p.gp) and type(p.by) == "table"
        and (p.low == nil or P.finite(p.low))) then
        return false
    end
    for name, b in pairs(p.by) do
        if type(name) ~= "string" or type(b) ~= "table" or not P.finite(b[1]) or not P.finite(b[2]) then
            return false
        end
    end
    return true
end

-- Units sold between two scans `secs` apart (and units flipped, apart), on the day of the second.
function D.recordSales(realm, id, sold, secs, day, flips)
    local e = dayOf(realm, id, day)
    e.sold, e.secs = (e.sold or 0) + sold, (e.secs or 0) + secs
    if flips and flips > 0 then
        e.flips = (e.flips or 0) + flips
    end
    cache[id] = nil
end

-- What the units gone between two scans sold for (their median price) and how many, on the day
-- of the second; at most SCANS_PER_DAY pairs a day.
function D.recordGone(realm, id, price, n, day)
    local e = dayOf(realm, id, day)
    price = math.floor(price + 0.5)
    e.gp, e.gn = e.gp or {}, e.gn or {}
    if #e.gp < D.SCANS_PER_DAY then
        e.gp[#e.gp + 1], e.gn[#e.gn + 1] = price, n
    else
        local i = math.random(D.SCANS_PER_DAY)
        e.gp[i], e.gn[i] = price, n
    end
    cache[id] = nil
end

function D.clearCache()
    cache = {}
end

-- One item's days: those CLOSE_AGE or more days old become closed records (Pricing.closeDay),
-- oldest first; days and records out of the 14-day window go. A packed list is read only when it
-- changes (a day to close, or its oldest record out of the window).
function D.compact(days, today)
    -- packed open days are read only when the oldest is due to close
    local first = P.openFirst(days)
    if not first or today - first < P.CLOSE_AGE then
        first = nil
    elseif days.o then
        P.openDays(days, today)
    end
    local old
    for d in pairs(first and days or {}) do
        if type(d) == "number" and today - d >= P.CLOSE_AGE then
            old = old or {}
            old[#old + 1] = d
        end
    end
    local c = days.c
    local cFirst = P.closedFirst(c)
    local trim = cFirst and today - cFirst >= P.HISTORY_DAYS
    if not old and not trim then
        return
    end
    if old then
        table.sort(old)
    end
    if type(c) == "string" then
        -- packed (not read yet): trimmed and added to as text, so it is never read for this
        if trim then
            c = P.trimPacked(c, today)
        end
        local parts = { c ~= "" and c or nil }
        for _, d in ipairs(old or {}) do
            if today - d < P.HISTORY_DAYS then
                parts[#parts + 1] = P.packDay(d, days[d])
            end
            days[d] = nil
        end
        local str = table.concat(parts, ",")
        days.c = str ~= "" and str or nil
        return
    end
    if trim then
        -- records out of the window go (each is checked)
        local keep, i, n = {}, 1, #c
        while i <= n do
            local len = P.CLOSED_HEAD + 2 * c[i + 7]
            if today - c[i] < P.HISTORY_DAYS then
                for j = i, i + len - 1 do
                    keep[#keep + 1] = c[j]
                end
            end
            i = i + len
        end
        c = keep
    end
    for _, d in ipairs(old or {}) do
        c = c or {}
        if today - d < P.HISTORY_DAYS then
            P.closeDay(c, d, days[d])
        end
        days[d] = nil
    end
    if c then
        P.packedOf[c] = nil -- changed: packed again at logout
    end
    days.c = (c and #c > 0) and c or nil
end

-- Items whose newest data is older than the window (dropped after a scan finishes); old days close.
-- A job over frames (0.2.110): on a new day it reads the packed open days of every item the scan
-- didn't see, too much for one frame. The items' keys are taken at the start, so items added
-- meanwhile wait for the next prune.
local pruneJob
function D.pruneStart(realm, day)
    local keys = {}
    for id in pairs(realm.items) do
        keys[#keys + 1] = id
    end
    pruneJob = { realm = realm, day = day, keys = keys, i = 0 }
end

-- Prune for up to ms milliseconds; true while some is left.
function D.pruning()
    return pruneJob ~= nil
end

function D.pruneStep(ms)
    local j = pruneJob
    if not j then
        return false
    end
    local t0 = debugprofilestop()
    local items, keys = j.realm.items, j.keys
    while j.i < #keys do
        j.i = j.i + 1
        local id = keys[j.i]
        local days = items[id]
        if days then
            D.compact(days, j.day)
            if not next(days) then
                items[id] = nil
            end
        end
        if j.i % 64 == 0 and debugprofilestop() - t0 > ms then
            return true
        end
    end
    pruneJob = nil
    cache = {}
    return false
end

function D.prune(realm, day)
    D.pruneStart(realm, day)
    D.pruneStep(math.huge)
end

-- Closed lists and open days back to one string each per item, for the saved file
-- (PLAYER_LOGOUT). A list or day unchanged since it was read keeps the text it came from; an item
-- never read is not touched.
function D.pack(db)
    for _, r in pairs(db.realms or {}) do
        for _, days in pairs(r.items or {}) do
            if type(days.c) == "table" then
                days.c = #days.c > 0 and P.packClosed(days.c) or nil
            end
            local ds
            for d in pairs(days) do
                if type(d) == "number" then
                    ds = ds or {}
                    ds[#ds + 1] = d
                end
            end
            if ds then
                table.sort(ds) -- oldest first: the same days give the same text
                local parts = {}
                for i, d in ipairs(ds) do
                    parts[i] = P.packOpenDay(d, days[d])
                    days[d] = nil
                end
                days.o = table.concat(parts, ";")
            end
        end
    end
    cache = {}
end

return D
