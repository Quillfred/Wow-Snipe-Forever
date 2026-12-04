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

S.state = "idle" -- idle | waiting | reading | evaluating
S.last = nil -- timings of the last scan, for /snipe status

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

function S.onForeignReplicate()
    ns.db.lastReplicate = time()
    if S.state == "idle" and ns.realm and S.available then
        job = { baseMark = mark(), calledAt = gt(), lastN = -1, changedAt = gt(), source = "another addon's", others = othersActivity() }
        S.state = "waiting"
    elseif job then
        job.calledAt = gt() -- a new call while we wait: its answer is the one to read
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
    ns.db.lastReplicate = time()
    job = { baseMark = m, calledAt = gt(), lastN = -1, changedAt = gt(), source = "our", others = othersActivity() }
    local ok, err = ns.AH.call("ReplicateItems")
    if not ok then
        job = nil
        ns.print("full scan refused: " .. tostring(err))
        return
    end
    S.state = "waiting"
    ns.print("full scan called; waiting for the server's answer (can take minutes)")
end

local function giveUp(why, watch)
    if watch then
        S.watch = { baseMark = job.baseMark, calledAt = job.calledAt, source = job.source }
    end
    job = nil
    S.state = "idle"
    S.last = { failed = why, at = time() }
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
            .. "sniping meanwhile, and the answer is still read if it comes", true)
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
        job.items, job.readMs, job.frames, job.idSeen, job.nItems = {}, 0, 0, {}, 0
        job.links = { gear = 0, none = 0, number = 0, name = 0, samples = {} }
        S.state = "reading"
    end
end

local function getLinkOk()
    return AH.GetReplicateItemLink ~= nil
end

local function readStep()
    local t0 = debugprofilestop()
    local items, n, i = job.items, job.n, job.i
    local get, getLink = AH.GetReplicateItemInfo, AH.GetReplicateItemLink
    local isGear, priceKey, suffixOf = V.isGear, V.priceKey, P.suffixOf
    while i < n do
        local rname, _, count, _, _, _, _, _, _, buyout, _, _, _, owner, _, _, id = get(i)
        if id and (buyout or 0) > 0 and (count or 0) > 0 then
            -- Gear is priced per random suffix: its link says which (only gear links are read).
            local key = id
            if getLink and isGear(id) then
                local link = getLink(i)
                local sfx = suffixOf(link)
                key = priceKey(id, sfx, link, rname)
                -- What the links carry (/snipe status): gear rows, links with a suffix number,
                -- with only a suffix name, and a few raw links.
                local d = job.links
                d.gear = d.gear + 1
                if not link then
                    d.none = d.none + 1
                elseif sfx ~= 0 then
                    d.number = d.number + 1
                elseif key ~= id then
                    d.name = d.name + 1
                end
                if link and #d.samples < 3 and (key ~= id or d.gear % 5000 == 1) then
                    d.samples[#d.samples + 1] = link
                end
            end
            local it = items[key]
            if not it then
                it = { u = {}, c = {}, o = {}, id = id }
                items[key] = it
                if key ~= id then
                    job.versions = (job.versions or 0) + 1
                end
                if not job.idSeen[id] then -- distinct items, for the summary
                    job.idSeen[id] = true
                    job.nItems = job.nItems + 1
                end
            end
            local k = #it.u + 1
            it.u[k], it.c[k], it.o[k] = math.floor(buyout / count), count, owner or false
        end
        i = i + 1
        if i % 256 == 0 and debugprofilestop() - t0 > S.BUDGET_MS then
            break
        end
    end
    job.i = i
    job.readMs = job.readMs + (debugprofilestop() - t0)
    job.frames = job.frames + 1
    if i >= n then
        job.ids, job.k, job.seen, job.at = {}, 0, {}, time()
        for key in pairs(items) do -- price keys: item ids, or "id:suffix" for gear versions
            job.ids[#job.ids + 1] = key
            job.seen[key] = true
        end
        job.cands, job.evalMs, job.day = {}, 0, D.today()
        S.state = "evaluating"
    end
end

-- Rows of one item, cheapest first, in the shape Pricing.scanPrice takes.
local function sortedRows(it)
    local rows = {}
    for k = 1, #it.u do
        rows[k] = { u = it.u[k], c = it.c[k], o = it.o[k] or nil }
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
        job.items[key] = nil
        local price, _, share = P.scanPrice(rows)
        -- Judge against history only, never this scan's own listings.
        local limit, reason, worth = V.limit(V.of(id, day, key))
        local cheapest = rows[1].u
        -- Sale speed: the cheap units of the last look that are gone now.
        local snap = realm.snap[key]
        if snap and job.at > snap.at and job.at - snap.at <= P.SNAP_MAX then
            D.recordSales(realm, key, P.soldBetween(snap.units, P.unitsAtOrBelow(rows, snap.level)), job.at - snap.at, day)
        end
        if price then
            local level = math.floor(price * P.CHEAP_LEVEL)
            realm.snap[key] = { at = job.at, level = level, units = P.unitsAtOrBelow(rows, level) }
        end
        if limit and cheapest <= limit and worth - cheapest >= P.minProfit(reason, s) / math.max(1, s.maxUnits) then
            job.cands[#job.cands + 1] = { id = id, est = worth - cheapest }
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
        for id, snap in pairs(realm.snap) do
            if not job.seen[id] then
                if whole and job.at > snap.at and job.at - snap.at <= P.SNAP_MAX then
                    D.recordSales(realm, id, snap.units, job.at - snap.at, day)
                end
                realm.snap[id] = nil
            end
        end
        D.prune(realm, day)
        V.clear()
        realm.scans = (realm.scans or 0) + 1
        realm.firstDay = realm.firstDay or day
        if not peak or job.n > peak.total or time() - peak.at > 86400 then
            realm.peak = { total = job.n, at = time() }
        end
        table.sort(job.cands, function(a, b)
            return a.est > b.est
        end)
        local n = math.min(#job.cands, S.MAX_CANDIDATES)
        for c = 1, n do
            ns.Deals.candidate(job.cands[c].id)
        end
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
            suffixes = getLinkOk(),
        }
        ns.db.lastScan = S.last
        ns.print(string.format("full scan (" .. job.source .. "): %d auctions, %d items, %d to check (answer %.0fs, read %.0fms, evaluate %.0fms)",
            job.n, job.nItems, n, S.last.waitS, job.readMs, job.evalMs))
        job = nil
        S.state = "idle"
        ns.UI.refresh()
    end
end

function S.step()
    if S.state == "waiting" then
        waitStep()
    elseif S.state == "reading" then
        readStep()
    elseif S.state == "evaluating" then
        evalStep()
    elseif ns.running and ns.AH.open and S.available and S.cooldownLeft() == 0
        and ns.AH.pending() == 0 and not ns.Buy.busy() and gt() >= ns.AH.pauseUntil then
        start() -- only into a quiet AH: nobody else's search in the last 10 s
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
                    source = w.source .. ", late", late = true }
                S.state = "waiting"
            end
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
