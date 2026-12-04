-- Browse rounds between full scans: the whole item list (one row per item key with its
-- lowest price), page by page, again and again. A row's price may be a bid, so a cheap row
-- only makes a candidate: Deals checks its real auctions before offering it.
-- auxForever measured about 8.5 s per round for about 7,700 items on Forever.
local _, ns = ...
local A, V, D = ns.AH, ns.Value, ns.Data
local B = {}
ns.Browse = B

B.GAP = 2 -- seconds between rounds
B.RECHECK = 3600 -- an item checked at the same lowest price is not checked again for an hour
-- (a cheap browse row that isn't a deal is usually a bid: it stays one until its price changes)

local round -- the round in progress: { id, seen, started, items, found }
local nextRound = 0
local nextId = 0
local recent = {} -- item id -> { price, at } of the last candidate made from a round
B.last = nil -- { secs, items, found, at } of the last full round

local function gt()
    return GetTime()
end

function B.running()
    return round ~= nil
end

-- Items seen and seconds so far in the round in progress, or nil.
function B.progress()
    if round then
        return round.items, gt() - round.started
    end
end

-- Rounds wait for: Start, the open AH, no full scan awaited, no purchase or quote, no other
-- search queued, no candidate waiting, and a fresh top deal (keeping it fresh comes first).
local function canStart()
    if not (ns.running and A.open) or gt() < nextRound or ns.Scan.state ~= "idle" or ns.Buy.busy() then
        return false
    end
    if A.pending() > 0 or ns.Deals.waiting() > 0 then
        return false
    end
    local top = ns.Deals.top()
    return not top or ns.Deals.age(top) <= ns.db.settings.recheckAge * 0.6
end

local function stop(why, full)
    if round and full then
        B.last = { secs = gt() - round.started, items = round.items, found = round.found, at = time(),
            pages = round.pages, ids = round.nIds, queueWait = round.queueWait, answerWait = round.answerWait }
        B.rounds = (B.rounds or 0) + 1
    elseif round then
        -- A round that ended early: why, and how far it got (shown in the window and /snipe status).
        B.lastStop = { why = why or "?", items = round.items, secs = gt() - round.started, at = time() }
        B.stopped = (B.stopped or 0) + 1
    end
    round = nil
    nextRound = gt() + B.GAP
end

local function onPage(res, why, req)
    if not round then
        return
    end
    -- Where the round's time goes: waiting to send each page, and waiting for its answer.
    if req and req.sentAt then
        round.pages = round.pages + 1
        round.queueWait = round.queueWait + (req.sentAt - req.queuedAt)
        round.answerWait = round.answerWait + (req.answeredAt - req.sentAt)
    end
    if not res then
        return stop(why)
    end
    local day = D.today()
    local s = ns.db.settings
    for _, r in ipairs(res.new) do
        local key = r.itemKey
        local id = key and key.itemID
        local price = r.minPrice
        if id and price and price > 0 then
            round.items = round.items + 1
            if not round.ids[id] then
                round.ids[id] = true
                round.nIds = round.nIds + 1
            end
            if (key.itemLevel or 0) > 0 then
                ns.Deals.learnKey(id, key)
            end
            local limit, _, worth = V.limit(V.of(id, day))
            if limit and price <= limit and worth - price >= s.minProfit / math.max(1, s.maxUnits) then
                local last = recent[id]
                if not last or last.price ~= price or time() - last.at > B.RECHECK then
                    recent[id] = { price = price, at = time() }
                    round.found = round.found + 1
                    ns.Deals.candidate(id)
                end
            end
        end
    end
    round.seen = res.total
    if res.full then
        return stop(nil, true)
    end
    A.request({ more = true, round = round.id, seen = round.seen, cb = onPage }, true)
end

function B.step()
    if round or not canStart() then
        return
    end
    nextId = nextId + 1
    round = { id = nextId, seen = 0, started = gt(), items = 0, found = 0, pages = 0, ids = {}, nIds = 0,
        queueWait = 0, answerWait = 0 }
    A.request({ all = true, round = round.id, seen = 0, cb = onPage })
end

function B.onClose()
    round = nil
end

return B
