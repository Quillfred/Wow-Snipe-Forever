-- Full scan (C_AuctionHouse.ReplicateItems): the whole auction house once per 15 minutes.
-- Seen in game on Forever (ForeverFlip's notes): a call sooner than 15 minutes after the last is
-- not answered and restarts the wait; the answer can take minutes, arrives in parts, and does not
-- always fire REPLICATE_ITEM_LIST_UPDATE; searches sent while it is awaited can stop it coming.
local _, ns = ...
local P, D, V = ns.Pricing, ns.Data, ns.Value
local S = {}
ns.Scan = S

S.COOLDOWN = 920 -- 15 min 20 s, counted from every call, answered or not
S.ANSWER_WAIT = 600 -- give up on an answer after 10 minutes
S.SETTLE = 5 -- the list must stop growing for this long
S.SHORT = 60 -- ...or this long when it looks like a part (a whole number of 1024-row blocks)
S.BUDGET_MS = 8 -- per frame, for reading and evaluating
S.MAX_CANDIDATES = 60
-- No rows this long after the call, with other callers' searches sent meanwhile: the answer is
-- probably lost (ForeverFlip saw searches during the wait keep it away). Searching resumes, and
-- the answer is still read if it arrives before the next call.
S.SPOILED_WAIT = 120
-- 0.2.116: no rows at all this long after the call: the answer is taken as lost (on this realm
-- answers come in 7-23 s; one waited 309 s with nothing, rounds paused all along). Rounds resume
-- and the answer is still read if it comes. The limit follows the realm: 4x the median of the
-- last 5 answers' waits, never under 90 s.
S.SILENT_MIN = 90
S.SILENT_X = 4
S.LOG_MAX = 20 -- full scan calls kept for /snipe status
S.OPEN_DELAY = 5 -- 0.2.120: seconds after the AH window opens before our full scan call may go
S.UNSEEN_POLL = 2 -- seconds between looks at the list for an answer to a call nobody saw

S.state = "idle" -- idle | waiting | reading | evaluating
S.last = nil -- timings of the last scan, for /snipe status
S.sellers = {} -- [price key] = the last look's sellers (P.snapLevels), for flips; not saved
S.depth = {} -- [commodity id] = { rows, total, cheapest, cap, at }: the last scan's listings

local AH
local job -- the scan in progress

local function gt()
    return GetTime()
end

local function mark()
    local n = AH.GetNumReplicateItems() or 0
    if n <= 0 then
        return "0", 0
    end
    local parts = { n }
    for _, i in ipairs({ 0, math.floor(n / 2), n - 1 }) do
        local _, _, count, _, _, _, _, _, _, buyout, _, _, _, _, _, _, id = AH.GetReplicateItemInfo(i)
        parts[#parts + 1] = tostring(id) .. "x" .. tostring(count) .. "@" .. tostring(buyout)
    end
    return table.concat(parts, ":"), n
end

function S.init()
    AH = C_AuctionHouse
    S.last = ns.db.lastScan
    S.available = AH and AH.ReplicateItems and AH.GetNumReplicateItems and AH.GetReplicateItemInfo and true
end

-- Searches wait while the answer is awaited or read.
function S.blocking()
    return S.state == "waiting"
end

-- Seconds until our call may go after the AH window opened (0 once OPEN_DELAY has passed).
function S.openDelayLeft()
    local at = ns.AH.openedAt
    return at and math.max(0, at + S.OPEN_DELAY - gt()) or 0
end

function S.cooldownLeft()
    return math.max(0, ns.db.lastReplicate + S.COOLDOWN - time())
end

-- Another addon (SkillRoute, ForeverFlip...) called ReplicateItems: the cooldown starts, and its
-- answer fills the same list we read, so it is waited for and read like our own.
-- How many AH calls other callers (the player, the game's UI, other addons) have made.
local function othersActivity()
    local n = 0
    for _, c in pairs(ns.AH.pausedBy or {}) do
        n = n + c
    end
    return n
end

-- One full scan call into the log (before lastReplicate moves): by whom, how long after the last
-- call known. Its answer's wait, or why none came, is filled in later.
local function logCall(by)
    local log, prev, now = ns.db.scanLog, ns.db.lastReplicate, time()
    local e = { at = now, by = by, gap = prev > 0 and now - prev or nil }
    log[#log + 1] = e
    if #log > S.LOG_MAX then
        table.remove(log, 1)
    end
    return e
end

-- Seconds without a row before an answer is taken as lost (S.SILENT_MIN).
function S.silentWait()
    local log, w = ns.db.scanLog, {}
    for i = #log, 1, -1 do
        if log[i].wait then
            w[#w + 1] = log[i].wait
            if #w == 5 then
                break
            end
        end
    end
    if #w == 0 then
        return S.SILENT_MIN
    end
    table.sort(w)
    local med = #w % 2 == 1 and w[(#w + 1) / 2] or (w[#w / 2] + w[#w / 2 + 1]) / 2
    return math.max(S.SILENT_MIN, S.SILENT_X * med)
end

-- by: the calling addon's folder name when the hook could tell it (AH.lua), else nil.
function S.onForeignReplicate(by)
    local e = logCall(by or "another addon")
    ns.db.lastReplicate = time()
    if S.state == "idle" and ns.realm and S.available then
        job = { baseMark = mark(), calledAt = gt(), lastN = -1, changedAt = gt(), source = by and (by .. "'s") or "another addon's",
            others = othersActivity(), entry = e }
        S.state = "waiting"
        S.seenMark = nil
        ns.startupMark("scan called", "by another addon")
    elseif job then
        job.calledAt = gt() -- a new call while we wait: its answer is the one to read
        if job.entry and S.state == "waiting" then
            job.entry.lost = "another call replaced it"
        end
        job.entry = e
    end
end

-- 0.2.121: where the scan is, for the Next full scan card. waiting: seconds since the call, rows
-- so far, and when a silent answer is taken as lost (nil once rows come or for a late answer);
-- reading: rows read of all, or the pass over gear rows still loading and seconds to it;
-- evaluating: items done of all. nil while idle.
function S.progress()
    if not job then
        return nil
    end
    local t = gt()
    if S.state == "waiting" then
        local rows = math.max(0, job.lastN or 0)
        return { state = "waiting", secs = t - job.calledAt, rows = rows, source = job.source or "our",
            lostAt = rows == 0 and not job.late and S.silentWait() or nil }
    elseif S.state == "reading" then
        return { state = "reading", done = job.i or 0, total = job.n or 0, secs = t - (job.answeredAt or t),
            pass = job.pass > 0 and job.pass or nil, passIn = job.retryAt and math.max(0, job.retryAt - t) or nil,
            paused = ns.AH.playerActive() }
    elseif S.state == "evaluating" then
        return { state = "evaluating", done = job.k or 0, total = job.ids and #job.ids or 0 }
    end
end

-- What keeps our call from going once the cooldown is over, in a few words (seconds left where
-- known), or nil when nothing does. Mirrors the start check in S.step.
function S.readyWait()
    local A, B = ns.AH, ns.Browse
    if not S.available then
        return nil
    elseif not ns.running then
        return "Start"
    elseif not A.open then
        return "the AH to open"
    elseif D.pruning() then
        return "the last scan's tidy-up"
    elseif S.openDelayLeft() > 0 then
        return ("the AH opening (%d s)"):format(math.ceil(S.openDelayLeft()))
    elseif gt() < A.pauseUntil then
        return ("your AH use (%d s)"):format(math.ceil(A.pauseUntil - gt()))
    elseif A.playerUsingAH() then
        return "your pointer on the AH window"
    elseif B.startupPending() then
        return "the start-up rounds"
    elseif B.running() then
        return "this deal round"
    elseif ns.Buy.busy() then
        return "a purchase"
    elseif A.pending() > 0 then
        return ("%d searches to finish"):format(A.pending())
    end
end

-- For the window while waiting: whose call, seconds since it, rows of the new answer so far.
function S.waitInfo()
    if not job then
        return { source = "?", secs = 0, rows = 0 }
    end
    return { source = job.source or "our", secs = math.floor(gt() - job.calledAt), rows = math.max(0, job.lastN or 0) }
end

function S.onReplicateEvent()
    if job and S.state == "waiting" then
        job.event = true
    end
end

local function start()
    S.watch = nil
    local m = mark()
    local e = logCall("our")
    ns.db.lastReplicate = time()
    job = { baseMark = m, calledAt = gt(), lastN = -1, changedAt = gt(), source = "our", others = othersActivity(), entry = e }
    local ok, err = ns.AH.call("ReplicateItems")
    if not ok then
        job = nil
        e.lost = "refused"
        ns.print("full scan refused: " .. tostring(err))
        return
    end
    S.state = "waiting"
    S.seenMark = nil
    S.calls = (S.calls or 0) + 1
    ns.startupMark("scan called")
    ns.print("full scan called; waiting for the server's answer (can take minutes)")
end

-- why: the whole reason (chat, the tile's tooltip); short: the tile's line (it holds ~45 letters).
local function giveUp(why, watch, short)
    if job.entry then
        job.entry.lost = short or why
    end
    if watch then
        S.watch = { baseMark = job.baseMark, calledAt = job.calledAt, source = job.source, entry = job.entry }
    end
    job = nil
    S.state = "idle"
    S.last = { failed = why, short = short, at = time() }
    ns.db.lastScan = S.last
    ns.print("full scan: " .. why .. "; next try in " .. math.ceil(S.cooldownLeft() / 60) .. " min")
end

local function waitStep()
    local t = gt()
    if t - job.calledAt > S.ANSWER_WAIT then
        return giveUp("no answer in 10 minutes")
    end
    if t - (job.polled or 0) < 0.5 then
        return
    end
    job.polled = t
    if not job.late and job.lastN <= 0 and t - job.calledAt > S.SPOILED_WAIT
        and othersActivity() > (job.others or 0) then
        return giveUp("other searches were sent during the wait and no rows came in 2 minutes; "
            .. "sniping meanwhile, and the answer is still read if it comes", true, "other searches got in its way")
    end
    local silent = not job.late and job.lastN <= 0 and S.silentWait()
    if silent and t - job.calledAt > silent then
        return giveUp(("no rows in %.0fs, where answers here come sooner: likely lost; "):format(t - job.calledAt)
            .. "sniping meanwhile, and the answer is still read if it comes", true, "answer lost? sniping meanwhile")
    end
    local m, n = mark()
    if m == job.baseMark or n == 0 then
        return
    end
    if n ~= job.lastN then
        job.lastN, job.changedAt = n, t
        return
    end
    local quiet = t - job.changedAt
    local block = n % 1024 == 0
    local peak = ns.realm.peak
    local partial = block and peak and n < peak.total * 0.5
    local need = (job.event and not block) and 1 or (partial and S.SHORT or S.SETTLE)
    if quiet >= need then
        job.n, job.answeredAt, job.i = n, t, 0
        S.seenMark = m -- the list now holds this answer: a change from it is a new one (unseen calls)
        local e = job.entry
        if e then -- an unseen call's time isn't known: no wait for it
            e.read, e.wait, e.late, e.lost = true, not e.unseen and t - job.calledAt or nil, job.late or nil, nil
        end
        job.items, job.readMs, job.frames, job.idSeen, job.nItems = {}, 0, 0, {}, 0
        job.links = { gear = 0, none = 0, number = 0, name = 0, dropped = 0, samples = {} }
        job.bonusOf = {} -- version key -> { bonus IDs -> rows }: does one suffix name hide several bonus IDs?
        job.retry, job.unread, job.asked, job.hasVersions, job.pass, job.ri = {}, {}, {}, {}, 0, 0
        job.unsure = {} -- items with rows of unknown version: their versions' units gone are no sales
        job.answerSample = S.sample(n) -- browse rounds run while it is read: the list must not change under us
        S.timeLeftSetup()
        S.state = "reading"
        ns.startupMark("answer", n .. " rows")
    end
end

local function countKeys(t)
    local n = 0
    for _ in pairs(t) do
        n = n + 1
    end
    return n
end

-- Record a pair's sales once its sellers were checked for relists: `relisted` units are no sale.
-- A sale under a version's sitting hold (Deals) lifts it, when nothing of the pair was relisted.
-- counts: this scan's gear tallies (Scan job), or nil.
function S.settle(realm, key, p, relisted, day, counts)
    relisted = math.min(p.sold, relisted)
    local sold = p.sold - relisted
    if counts then
        counts.sold, counts.relisted = counts.sold + sold, counts.relisted + relisted
        if relisted > 0 then
            counts.keys[key] = true
        end
    end
    if sold <= 0 then
        return
    end
    D.recordSales(realm, key, sold, 0, day)
    D.recordGone(realm, key, p.gp, sold, day)
    local h = realm.sitHold and realm.sitHold[key]
    if h and relisted == 0 and p.low and p.low < h.u then
        realm.sitHold[key] = nil
    end
end

-- Units gone with Short time left: tallied for gear versions (/snipe status).
local function countExpired(counts, key, expired)
    if counts and expired > 0 then
        counts.expired = counts.expired + expired
        counts.keys[key] = true
    end
end

-- Units the sniper itself bought of a version between two looks (0.2.104): gone from the house,
-- but no buyer's sale. The ledger's buys, indexed by price key once per look (and new buys).
local ownIdx, ownIdxAt, ownIdxOf, ownIdxN
function S.ownBought(key, t0, t1)
    local l = ns.realm and ns.realm.ledger
    local buys = l and l.buys or {}
    if ownIdxAt ~= t1 or ownIdxOf ~= buys or ownIdxN ~= #buys then -- rebuilt for a new look or new buys
        ownIdx, ownIdxAt, ownIdxOf, ownIdxN = {}, t1, buys, #buys
        for _, b in ipairs(buys) do
            local k = b.key or b.id
            if k and P.finite(b.at) and P.finite(b.qty) and b.at <= t1 and t1 - b.at <= P.SNAP_MAX then
                local list = ownIdx[k] or {}
                ownIdx[k] = list
                list[#list + 1] = b
            end
        end
    end
    local n = 0
    for _, b in ipairs(ownIdx[key] or {}) do
        if b.at > t0 then
            n = n + b.qty
        end
    end
    return n
end

-- Sales between two looks, less the sniper's own buys in that time.
local function lessOwn(key, sold, t0, t1)
    return sold and sold > 0 and math.max(0, sold - S.ownBought(key, t0, t1)) or sold
end

-- The item id of a price key (an id, or "id:of the X").
function S.idOfKey(key)
    return type(key) == "number" and key or tonumber(tostring(key):match("^(%d+)"))
end

-- One version's sales at this look. The last pair's sales, held one look, are settled first: units
-- their sellers listed again since were no sale (only between close looks). Then this pair's
-- watched time is recorded now and its sales returned to hold. Returns the flip seen and the sales
-- to hold (nil: none). counts: the gear tally, or nil.
function S.salesLook(realm, key, snap, rows, at, day, counts, before)
    if not snap then
        return nil, nil
    end
    local pair = at > snap.at and at - snap.at <= P.SNAP_MAX
    if snap.pend then
        S.settle(realm, key, snap.pend, pair and P.relisted(snap.pend.by, rows) or 0, day, counts)
        snap.pend = nil
    end
    if not pair then
        return nil, nil
    end
    local sold, gp, _, flips, flipTo, flipFrom, expired, by, low = P.salesBetween(snap, rows, before, at - snap.at)
    if not sold then
        return nil, nil
    end
    sold = lessOwn(key, sold, snap.at, at)
    D.recordSales(realm, key, 0, at - snap.at, day, flips) -- watched time now; sales once settled
    countExpired(counts, key, expired)
    return flips > 0 and { to = flipTo, from = flipFrom, n = flips, at = at } or nil,
        sold > 0 and { sold = sold, gp = gp, low = low, by = by } or nil
end

-- A pair's sales wait for the next look in the new snapshot when a named seller can be checked
-- for a relist; otherwise (no snapshot, or no seller known) they count now. (A held pair without
-- sellers would also fail the saved-data check.)
function S.keepSales(realm, key, newSnap, pend, day, counts)
    if not pend then
        return
    end
    if newSnap and pend.by then
        newSnap.pend = pend
    else
        S.settle(realm, key, pend, 0, day, counts)
    end
end

-- A version gone from the house since the last look: its held sales count (none was listed again),
-- and its listings then went (sold, unless Short; whole: the scan isn't partial).
function S.goneLook(realm, key, snap, at, day, counts, whole)
    if snap.pend then
        S.settle(realm, key, snap.pend, 0, day, counts)
        snap.pend = nil
    end
    if whole and at > snap.at and at - snap.at <= P.SNAP_MAX then
        local sold, gp, _, _, _, _, expired, _, low = P.salesBetween(snap, {}, nil, at - snap.at) -- none listed now: every seller's total fell
        sold = lessOwn(key, sold, snap.at, at)
        if sold then
            D.recordSales(realm, key, 0, at - snap.at, day)
            if sold > 0 then
                S.settle(realm, key, { sold = sold, gp = gp, low = low }, 0, day, counts)
            end
            countExpired(counts, key, expired)
        end
    end
end

local function getLinkOk()
    return AH.GetReplicateItemLink ~= nil
end

S.RETRY_WAIT = 3 -- seconds for the game to load items whose gear rows came without a link
S.RETRY_PASSES = 2

-- One auction into its price key's rows.
-- band: the row's time left (S.bandOf): Short (under 30 min) or Medium (30 min to 2 h) are kept,
-- as such units gone by the next look may have expired (P.salesBetween)
local function addRow(key, id, buyout, count, owner, band)
    local items = job.items
    local it = items[key]
    if not it then
        it = { u = {}, c = {}, o = {}, id = id }
        items[key] = it
        if key ~= id then
            job.versions = (job.versions or 0) + 1
            job.hasVersions[id] = true
        end
        if not job.idSeen[id] then -- distinct items, for the summary
            job.idSeen[id] = true
            job.nItems = job.nItems + 1
        end
    end
    local k = #it.u + 1
    it.u[k], it.c[k], it.o[k] = math.floor(buyout / count), count, owner or false
    if band == "s" then
        it.s = it.s or {}
        it.s[k] = true
    elseif band == "m" then
        it.m = it.m or {}
        it.m[k] = true
    end
end

-- Time left of row i: "s" Short, "m" Medium (Enum.AuctionHouseTimeLeftBand), nil longer or not
-- told. The function and the bands are looked up once per answer read, not per row.
local tlFn, tlShort, tlMedium
function S.timeLeftSetup()
    local band = Enum and Enum.AuctionHouseTimeLeftBand
    tlFn, tlShort, tlMedium = AH.GetReplicateItemTimeLeft, band and band.Short or 0, band and band.Medium or 1
end
local function bandOf(i)
    local b = tlFn and tlFn(i)
    return b == tlShort and "s" or b == tlMedium and "m" or nil
end
S.bandOf = bandOf

-- The bonus IDs a version's link carries, counted per price key (/snipe status).
local function noteBonus(key, link)
    local bonus = link and P.bonusOf(link)
    if bonus then
        job.links.bonus = (job.links.bonus or 0) + 1
        local b = job.bonusOf[key]
        if not b then
            b = {}
            job.bonusOf[key] = b
        end
        b[bonus] = (b[bonus] or 0) + 1
    end
end

-- Read row i. Gear is priced per random suffix, named in its link ("... of the Eagle": Forever
-- links carry no suffix number) or in the scan's own name. A gear row without a link (item not
-- loaded yet) is kept for a later pass, or on the last pass returned unread (true).
local function readRow(i, last)
    local get, getLink = AH.GetReplicateItemInfo, AH.GetReplicateItemLink
    local rname, _, count, quality, _, _, _, _, _, buyout, _, _, _, owner, _, _, id = get(i)
    if not (id and (buyout or 0) > 0 and (count or 0) > 0) then
        return
    end
    if quality == 0 and not ns.db.poor[id] then
        ns.db.poor[id] = true -- the scan's own quality: greys are vendor flips only (ns.isPoor)
    end
    local key = id
    if getLink and V.isGear(id) then
        local link = getLink(i)
        local d = job.links
        if not link and not last then
            job.retry[#job.retry + 1] = i
            if not job.asked[id] then
                job.asked[id] = true
                ns.requestLoad(id)
            end
            return
        end
        local sfx = P.suffixOf(link)
        key = V.priceKey(id, sfx, link, rname)
        -- What the links carry (/snipe status): gear rows, with a suffix number, with only a
        -- suffix name, without a link even after the retries, and a few raw links.
        d.gear = d.gear + 1
        if not link then
            d.none = d.none + 1
            if key == id then
                return true -- unknown version: decided once every row is read
            end
        elseif key == id and not V.baseName(id) then
            -- a link, but the item's own name isn't loaded to split its suffix off: decided
            -- once every row is read, like a row without a link
            d.noBase = (d.noBase or 0) + 1
            return true
        elseif sfx ~= 0 then
            d.number = d.number + 1
        elseif key ~= id then
            d.name = d.name + 1
        end
        noteBonus(key, link)
        if link and #d.samples < 3 and (key ~= id or d.gear % 5000 == 1) then
            d.samples[#d.samples + 1] = link
        end
    end
    addRow(key, id, buyout, count, owner, bandOf(i))
end

-- Browse rounds run while the answer is read. If the list changes under the reader (a browse
-- replaced it), nothing half-read is recorded: the scan is dropped, and from then on rounds
-- pause while an answer is read (saved, so this is learned once).
-- (A list that grew since the answer was taken is not spoiled: answers arrive in parts, and the
-- first job.n rows stay where they were.)
function S.sample(n)
    local parts = {}
    for _, i in ipairs({ 0, math.floor(n / 2), n - 1 }) do
        local _, _, count, _, _, _, _, _, _, buyout, _, _, _, _, _, _, id = AH.GetReplicateItemInfo(i)
        parts[#parts + 1] = tostring(id) .. "x" .. tostring(count) .. "@" .. tostring(buyout)
    end
    return table.concat(parts, ":")
end

local function spoiled()
    return (AH.GetNumReplicateItems() or 0) < job.n or S.sample(job.n) ~= job.answerSample
end

local function readStep()
    if (AH.GetNumReplicateItems() or 0) < job.n then -- cheap check every step; the full one at the end
        ns.db.noBrowseWhileReading = true
        return giveUp("the answer changed while it was read; rounds now pause while an answer is read", nil,
            "the answer changed while read")
    end
    local t0 = debugprofilestop()
    if job.retryAt then
        -- Later passes over the gear rows that came without a link.
        if gt() < job.retryAt then
            return
        end
        if job.ri == 0 then
            job.retryList, job.retry = job.retry, {} -- rows still without a link go into a new list
        end
        local list, last = job.retryList, job.pass >= S.RETRY_PASSES
        while job.ri < #list do
            job.ri = job.ri + 1
            if readRow(list[job.ri], last) then
                job.unread[#job.unread + 1] = list[job.ri]
            end
            if job.ri % 256 == 0 and debugprofilestop() - t0 > S.BUDGET_MS then
                job.readMs = job.readMs + (debugprofilestop() - t0)
                return
            end
        end
        job.retryAt, job.ri = nil, 0
        job.retry = last and {} or job.retry
    else
        local n, i = job.n, job.i
        while i < n do
            if readRow(i, false) then
                job.unread[#job.unread + 1] = i
            end
            i = i + 1
            if i % 256 == 0 and debugprofilestop() - t0 > S.BUDGET_MS then
                break
            end
        end
        job.i = i
        if i < n then
            job.readMs = job.readMs + (debugprofilestop() - t0)
            job.frames = job.frames + 1
            return
        end
    end
    job.readMs = job.readMs + (debugprofilestop() - t0)
    job.frames = job.frames + 1
    if #job.retry > 0 and job.pass < S.RETRY_PASSES then
        job.pass = job.pass + 1
        job.retryAt, job.ri = gt() + S.RETRY_WAIT, 0
        return
    end
    if spoiled() then
        ns.db.noBrowseWhileReading = true
        return giveUp("the answer changed while it was read; rounds now pause while an answer is read", nil,
            "the answer changed while read")
    end
    -- Rows still without a link: an item listed in several versions (this scan, or ever priced
    -- per suffix before) can't be priced from them (they would mix suffixes); an item with no
    -- versions is priced per item as usual.
    -- An item whose own name isn't loaded: its scan name's last "of ..." part names the version,
    -- used only when that version is already known (this scan's links, or saved history).
    local get, getLink = AH.GetReplicateItemInfo, AH.GetReplicateItemLink
    local saved = ns.realm.items
    for _, i in ipairs(job.unread) do
        local rname, _, count, _, _, _, _, _, _, buyout, _, _, _, owner, _, _, id = get(i)
        if job.hasVersions[id] or V.hasVersions(id) then
            local link = getLink and getLink(i)
            local key = V.priceKey(id, 0, link, rname, true)
            if key and key ~= id and (job.items[key] or saved[key]) then
                job.links.byName = (job.links.byName or 0) + 1
                noteBonus(key, link)
                addRow(key, id, buyout, count, owner, bandOf(i))
            else
                job.links.dropped = job.links.dropped + 1
                job.unsure[id] = true
            end
        else
            addRow(id, id, buyout, count, owner, bandOf(i))
        end
    end
    local items = job.items
    job.ids, job.k, job.seen, job.at, job.depth = {}, 0, {}, time(), {}
    for key in pairs(items) do -- price keys: item ids, or "id:of the X" for gear versions
        job.ids[#job.ids + 1] = key
        job.seen[key] = true
    end
    job.cands, job.evalMs, job.day = {}, 0, D.today()
    -- gear versions this scan: units gone not counted as sold (Short time left; listed again), and
    -- the versions whose count that changed (/snipe status)
    job.counts = { expired = 0, relisted = 0, sold = 0, keys = {} }
    S.state = "evaluating"
    ns.startupMark("read done")
end

-- Rows of one item, cheapest first, in the shape Pricing.scanPrice takes.
local function sortedRows(it)
    local rows = {}
    local short, medium = it.s, it.m
    for k = 1, #it.u do
        rows[k] = { u = it.u[k], c = it.c[k], o = it.o[k] or nil, s = short and short[k] and it.c[k] or nil,
            m = medium and medium[k] and it.c[k] or nil }
    end
    table.sort(rows, function(a, b)
        return a.u < b.u
    end)
    return rows
end
S.sortedRows = sortedRows

local function evalStep()
    local t0 = debugprofilestop()
    local s, realm, day = ns.db.settings, ns.realm, job.day
    local ids = job.ids
    while job.k < #ids do
        job.k = job.k + 1
        local key = ids[job.k] -- the price key: snapshots and history are kept per key
        local id = job.items[key].id
        local rows = sortedRows(job.items[key])
        if key == id and not V.isGear(id) then
            -- A commodity's depth (cheapest rows up to maxUnits units, and all its units) for
            -- browse candidates until the next scan (V.depthTooThin).
            local keep, cum, all = {}, 0, 0
            for _, r in ipairs(rows) do
                all = all + r.c
                if cum < s.maxUnits then
                    keep[#keep + 1] = { u = r.u, c = r.c }
                    cum = cum + r.c
                end
            end
            job.depth[id] = { rows = keep, total = all, cheapest = rows[1].u, cap = s.maxUnits, at = job.at }
        end
        job.items[key] = nil
        local price, _, share = P.scanPrice(rows)
        -- Judge against history only, never this scan's own listings.
        local cheapest = rows[1].u
        local limit, reason, worth, cap = V.limitAt(V.of(id, day, key), rows, id)
        -- Sale speed: the cheap units of the last look that are gone now, by seller (a repost
        -- is no sale), and what they sold for (resale is valued at it when under the listings)
        local snap = realm.snap[key]
        local counts = (key ~= id or V.isGear(id)) and job.counts or nil -- gear versions' tally
        -- An item with rows left unread (no version known): its versions' units missing now may only
        -- be unread, so no sales are counted this look (they came back as new listings before, and
        -- whole batches counted as sold). Held sales wait for the next look.
        local flip, pend
        if job.unsure[id] then
            pend = snap and snap.pend
            if snap then
                snap.pend = nil
            end
        else
            flip, pend = S.salesLook(realm, key, snap, rows, job.at, day, counts, S.sellers[key])
        end
        local newSnap
        if price then
            local level = math.floor(price * P.CHEAP_LEVEL)
            -- the cheapest price level: since when it has sat with the same units (nobody buying)
            local cu, cc = rows[1].u, 0
            for i = 1, #rows do
                if rows[i].u ~= cu then
                    break
                end
                cc = cc + rows[i].c
            end
            local since = snap and snap.sitU == cu and snap.sitC == cc and snap.sitSince or job.at
            local levels, sellers, totals, all, short, medium = P.snapLevels(rows, level)
            -- the last flip seen (kept a day): the deal list says when a listing is another reseller's
            flip = P.keepFlip(flip, snap and snap.flip, job.at)
            newSnap = { at = job.at, level = level, levels = levels, sellers = sellers, totals = totals,
                short = short, medium = medium, sitU = cu, sitC = cc, sitSince = since, flip = flip }
            realm.snap[key] = newSnap
            S.sellers[key] = all -- memory only: the first look after a reload counts no flips
        end
        S.keepSales(realm, key, newSnap, pend, day, counts)
        if not ns.ignored(id, key) and V.scanMay(id, rows, limit, reason, worth, cap) then
            job.cands[#job.cands + 1] = { id = id, key = key, price = cheapest, est = worth - cheapest }
        end
        if price then
            D.record(realm, key, price, share, day)
        end
        if job.k % 32 == 0 and debugprofilestop() - t0 > S.BUDGET_MS then
            break
        end
    end
    job.evalMs = job.evalMs + (debugprofilestop() - t0)
    if job.k >= #ids then
        -- Items gone from the house since the last look sold out (unless this list looks partial).
        local peak = realm.peak
        local whole = not peak or job.n >= peak.total * 0.8
        -- (A version of an item with unread rows may only be unread: its last look is kept.)
        for key, snap in pairs(realm.snap) do
            if not job.seen[key] and not job.unsure[S.idOfKey(key)] then
                S.goneLook(realm, key, snap, job.at, day, (type(key) == "string" or V.isGear(key)) and job.counts or nil, whole)
                realm.snap[key] = nil
                S.sellers[key] = nil
            end
        end
        D.pruneStart(realm, day) -- over the next frames (S.step)
        V.clear()
        realm.scans = (realm.scans or 0) + 1
        ns.API.bump() -- ForeverSniperAPI: a new full scan
        realm.firstDay = realm.firstDay or day
        -- Time covered by close scan pairs, per day: sale speed needs P.SALES_MIN_SECS of it (window).
        local prev = realm.lastScanAt
        if prev and job.at > prev and job.at - prev <= P.SNAP_MAX then
            realm.watch[day] = (realm.watch[day] or 0) + (job.at - prev)
        end
        realm.lastScanAt = job.at
        for d in pairs(realm.watch) do
            if day - d >= P.SALES_DAYS then
                realm.watch[d] = nil
            end
        end
        if not peak or job.n > peak.total or time() - peak.at > 86400 then
            realm.peak = { total = job.n, at = time() }
        end
        S.depth = job.depth -- this scan's commodity depths replace the last one's
        table.sort(job.cands, function(a, b)
            return a.est > b.est
        end)
        local n = math.min(#job.cands, S.MAX_CANDIDATES)
        for c = 1, n do
            local cd = job.cands[c]
            ns.Deals.candidate(cd.id, cd.key, cd.price, cd.est, "scan")
        end
        -- Versions whose suffix name came with more than one set of bonus IDs (/snipe status).
        local multi, keys, ex = 0, 0, {}
        for key, b in pairs(job.bonusOf) do
            local n, list = 0, {}
            for bonus, rows in pairs(b) do
                n = n + 1
                list[#list + 1] = bonus .. " x" .. rows
            end
            keys = keys + 1
            if n > 1 then
                multi = multi + 1
                if #ex < 3 then
                    table.sort(list)
                    ex[#ex + 1] = tostring(key) .. ": " .. table.concat(list, ", ")
                end
            end
        end
        job.links.bonusKeys, job.links.bonusMulti, job.links.bonusEx = keys, multi, ex
        job.bonusOf = nil
        S.last = {
            at = time(),
            rows = job.n,
            items = job.nItems,
            candidates = #job.cands,
            waitS = job.answeredAt - job.calledAt,
            readMs = job.readMs,
            evalMs = job.evalMs,
            totalS = gt() - job.calledAt,
            source = job.source,
            versions = job.versions or 0, -- gear priced per random suffix
            links = job.links,
            counts = { expired = job.counts.expired, relisted = job.counts.relisted, sold = job.counts.sold,
                keys = countKeys(job.counts.keys), timeLeft = AH.GetReplicateItemTimeLeft ~= nil },
            suffixes = getLinkOk(),
        }
        ns.db.lastScan = S.last
        ns.startupMark("evaluated", n .. " to check")
        ns.print(string.format("full scan (" .. job.source .. "): %d auctions, %d items, %d to check (answer %.0fs, read %.0fms, evaluate %.0fms)",
            job.n, job.nItems, n, S.last.waitS, job.readMs, job.evalMs))
        job = nil
        S.state = "idle"
        ns.UI.refresh()
    end
end

function S.step()
    if D.pruneStep(S.BUDGET_MS) then
        return -- the last scan's prune first (a new scan waits a few frames)
    end
    if S.state == "waiting" then
        waitStep()
    elseif S.state == "reading" then
        if not ns.AH.playerActive() then -- reading loads item data; the game's AH window in use waits (0.2.71)
            readStep()
        end
    elseif S.state == "evaluating" then
        evalStep()
    elseif ns.running and ns.AH.open and S.available and S.cooldownLeft() == 0 and S.openDelayLeft() == 0
        and ns.AH.pending() == 0 and not ns.Buy.busy() and not ns.AH.playerActive()
        and not ns.Browse.running() and not ns.Browse.startupPending() then
        -- only into a quiet AH (nobody else's search in the last 10 s), between browse rounds,
        -- and after Start's first Rare+ and greenHigh rounds
        start()
    elseif S.watch then
        -- A late answer to a call we stopped waiting for: read it like any other.
        local w = S.watch
        if gt() - w.calledAt > S.ANSWER_WAIT then
            S.watch = nil
        elseif gt() - (w.polled or 0) >= 2 then
            w.polled = gt()
            local m, n = mark()
            if m ~= w.baseMark and n > 0 then
                S.watch = nil
                job = { baseMark = w.baseMark, calledAt = w.calledAt, lastN = -1, changedAt = gt(),
                    source = w.source .. ", late", late = true, entry = w.entry }
                S.state = "waiting"
            end
        end
    elseif ns.AH.open and S.available and ns.realm and gt() - (S.seenAt or 0) >= S.UNSEEN_POLL then
        -- 0.2.116: the list changed with no call seen (an addon calling a copy of ReplicateItems it
        -- kept from before the hook): that call started the server's cooldown, and its answer is read.
        S.seenAt = gt()
        local m, n = mark()
        if S.seenMark == nil then
            S.seenMark = m
        elseif m ~= S.seenMark and n > 0 then
            local e = logCall("unseen caller")
            e.unseen = true
            ns.db.lastReplicate = time()
            job = { baseMark = S.seenMark, calledAt = gt(), lastN = -1, changedAt = gt(), source = "an unseen caller's",
                late = true, entry = e }
            S.state = "waiting"
            S.seenMark = nil
        end
    end
end

-- Whether the list stays readable after the window closes is not known: a scan being read is
-- dropped rather than recorded half-read.
function S.onClose()
    if S.state == "reading" then
        giveUp("auction house closed while reading")
    end
end

return S
