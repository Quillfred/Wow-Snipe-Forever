-- The only file that sends auction house searches. One request at a time, paced by the
-- server's throttle, paused while the player uses the auction house themselves.
-- Purchases are sent from Buy.lua, and only from a key press or click.
local _, ns = ...
local A = {}
ns.AH = A

A.TIMEOUT = 15 -- seconds to wait for a search's answer
A.STUCK = 10 -- the throttle can report "not ready" for good after a dropped message
A.PLAYER_PAUSE = 10 -- seconds of quiet after the player's own search or post
A.BROWSE_KEEP = 10 -- (0.2.118: was 30, before 0.2.117 60) seconds the player's own browse results are left on show after they last used the window
A.open = false
A.pauseUntil = 0
A.ours = false

local AH
local queue, current = {}, nil
local notReadySince

A.stats = { sent = 0, answered = 0, timeouts = 0, totalWait = 0 }
-- What the requests were for (req.purpose: browse, deal check, re-check, name lookup, test ...):
-- per purpose, requests sent, seconds queued (waiting to be sent: the game's throttle, a search
-- ahead) and seconds waiting for answers, and timeouts. req.stat, when given, adds up the same
-- for one deal check.
A.uses = {}
A.PURPOSES = { "browse", "deal check", "re-check", "press probe", "post check", "own check", "name lookup", "filter test", "test", "other" }
-- Seconds while running at the open AH: nothing sent or queued (idle), waiting for a full scan's
-- answer (scanWait: everything holds), and with a request out or queued (busy).
A.time = { idle = 0, scanWait = 0, busy = 0 }
local function use(purpose)
    local u = A.uses[purpose]
    if not u then
        u = { n = 0, queue = 0, answer = 0, timeouts = 0 }
        A.uses[purpose] = u
    end
    return u
end

-- Every counter as one flat table (for per-cycle differences).
function A.counters()
    local c = { idle = A.time.idle, scanWait = A.time.scanWait, busy = A.time.busy }
    for p, u in pairs(A.uses) do
        for k, v in pairs(u) do
            c[p .. "|" .. k] = v
        end
    end
    return c
end
A.suffixes = { learned = 0 } -- browse suffix numbers named from deal checks this session

local function now()
    return GetTime()
end

-- The game answers one AH request at a time: a purchase, post or cancel sent while a search is
-- still out can be held or dropped, and the press goes unanswered. So a press sends nothing unless
-- the AH is ready, and searches are held (A.hold) while a press is coming: the pointer on a Buy,
-- Post or Cancel button, or just after a press found the AH busy. Only requests of the held tag
-- (that deal's own re-check, Post next's price check) and press probes are sent meanwhile.
A.held = nil -- { tag, untilT }
function A.hold(tag, secs)
    A.held = { tag = tag, untilT = now() + secs }
end

function A.release()
    A.held = nil
end

-- 0.2.70: a new deal holds searches too (settings.dealHold seconds), so the press the alert asks
-- for finds the AH free instead of answering the next search. Kept apart from A.held: leaving a
-- Buy button does not end it. Meanwhile only the held deals' own checks, Post and Cancel next's
-- checks ("sell": a press of the player's) and press probes go. A deal that is gone (bought, no
-- longer a deal) ends its hold.
A.dealHeld = {} -- [deal id] = untilT
function A.holdDeal(tag, secs)
    if secs and secs > 0 then
        A.dealHeld[tag] = now() + secs
    end
end

-- Whether the queue's request may go while searches are held (h: a press's hold, if any).
local function mayGo(req, h)
    if req.purpose == "press probe" then
        return true
    end
    if h then
        return req.tag == h.tag
    end
    return req.tag ~= nil and (req.tag == "sell" or A.dealHeld[req.tag] ~= nil)
end

-- Drop deal holds that ran out or whose deal is gone; true while one is left.
local function dealHolding()
    local t, any = now(), false
    for tag, untilT in pairs(A.dealHeld) do
        if t >= untilT or not ns.Deals.get(tag) then
            A.dealHeld[tag] = nil
        else
            any = true
        end
    end
    return any
end

-- About how long the search out still takes (its kind's average answer so far); nil: none out.
function A.eta()
    if not current then
        return nil
    end
    local st = A.stats
    local avg = st.answered > 0 and st.totalWait / st.answered or 0.5
    return math.max(0, avg - (now() - current.sentAt))
end

-- A press found the AH busy: fn() runs once the AH is free (A.step), so the player hears of it.
A.onFree = nil

-- The pointer on the game's own AH window: the player is about to search, post or buy there.
-- The game answers one request at a time, so ours wait (else theirs gets "You're doing that too
-- fast"). Only read from the window, never changed (no taint).
function A.playerUsingAH()
    local F = AuctionHouseFrame or AuctionFrame
    return F ~= nil and F.IsShown ~= nil and F:IsShown() and F.IsMouseOver ~= nil and F:IsMouseOver() and true or false
end

-- 0.2.71: the player is using the game's AH window: the pointer on it, or their own search, post
-- or cancel in the last PLAYER_PAUSE seconds. The game's window then reads its item-key cache when a
-- row is clicked (and errors if the info is missing), so our cache-heavy work waits: the browse
-- rounds' item-key lookups (Browse, Value) and the full scan's reading (Scan).
function A.playerActive()
    return now() < A.pauseUntil or A.playerUsingAH()
end

-- 0.2.72: the game's AH window lists the player's own browse results while they use it. A browse
-- of ours (a round, its next page, a name lookup) would replace that list under them, and a click
-- on a row of theirs then errors in the game's own code (itemKeyInfo nil: their results are gone).
-- So browses of ours wait while the player's results are on show and the player used the window
-- (pointer on it, or their own search, post or cancel) in the last BROWSE_KEEP seconds. Key
-- searches (deal checks) do not touch that list and go on.
A.playerBrowse = false
A.touchedAt = nil
local function isBrowse(req)
    return req.all or req.more or req.browse
end

function A.playerBrowsing()
    return A.playerBrowse and A.touchedAt ~= nil and now() - A.touchedAt < A.BROWSE_KEEP
end

function A.ready()
    if not AH or not AH.IsThrottledMessageSystemReady or AH.IsThrottledMessageSystemReady() then
        return true
    end
    notReadySince = notReadySince or now()
    return now() - notReadySince > A.STUCK
end

-- Call a C_AuctionHouse function as ours (the hooks below ignore our own calls).
function A.call(name, ...)
    A.ours = true
    local ok, err = pcall(AH[name], ...)
    A.ours = false
    return ok, err
end

function A.plainKey(id)
    return { itemID = id, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 }
end

local function priceSort()
    local order = Enum and Enum.AuctionHouseSortOrder and Enum.AuctionHouseSortOrder.Price or 0
    return { { sortOrder = order, reverseSort = false } }
end

-- The first addon other than this one in a call stack (debugstack's text), or nil: who called.
function A.callerAddon(stack)
    for name in tostring(stack or ""):gmatch("AddOns[/\\]([^/\\]+)[/\\]") do
        if name ~= "ForeverSniper" then
            return name
        end
    end
end

function A.init()
    AH = C_AuctionHouse
    if not AH then
        return false
    end
    A.pausedBy = {} -- function name -> times another caller (the player, the game's UI, an addon) paused us
    for _, fn in ipairs({ "SendBrowseQuery", "SendSearchQuery", "SendSellSearchQuery", "RequestMoreBrowseResults",
        "PostItem", "PostCommodity", "CancelAuction" }) do
        if AH[fn] then
            hooksecurefunc(AH, fn, function()
                if not A.ours then
                    A.pauseUntil = now() + A.PLAYER_PAUSE
                    A.touchedAt = now()
                    if fn == "SendBrowseQuery" or fn == "RequestMoreBrowseResults" then
                        A.playerBrowse = true -- the game's window now lists the player's results
                    end
                    A.browseOwner = nil -- someone else's browse replaced a browse round's results
                    A.pausedBy[fn] = (A.pausedBy[fn] or 0) + 1
                end
            end)
        end
    end
    if AH.ReplicateItems then
        -- Another addon's full scan starts the same server cooldown.
        hooksecurefunc(AH, "ReplicateItems", function()
            if not A.ours then
                ns.Scan.onForeignReplicate(A.callerAddon(debugstack and debugstack(2, 12, 0)))
            end
        end)
    end
    return true
end

-- Ask for a search; cb(result) gets nil on failure, or
-- { kind = "commodity" | "item", rows = { { u, c, own, auctionID, link } } } (cheapest first).
-- A browse ({ browse = name }) answers { keys = { itemKey, ... } }.
-- A browse round's query ({ all = true, filters, classes }) answers { new, total, full }.
function A.request(req, front)
    req.queuedAt = now()
    if front then
        table.insert(queue, 1, req)
    else
        queue[#queue + 1] = req
    end
end

function A.busy()
    return current ~= nil
end

function A.pending()
    return #queue + (current and 1 or 0)
end

local function finish(result, why)
    local req = current
    current = nil
    if not req then
        return
    end
    if result then
        A.stats.answered = A.stats.answered + 1
        A.stats.totalWait = A.stats.totalWait + (now() - req.sentAt)
    end
    local u = use(req.purpose or "other")
    u.answer = u.answer + (now() - req.sentAt)
    if why == "no answer" then
        u.timeouts = u.timeouts + 1
    end
    if req.stat then
        req.stat.answer = req.stat.answer + (now() - req.sentAt)
        req.stat.timeouts = req.stat.timeouts + (why == "no answer" and 1 or 0)
    end
    req.answeredAt = now()
    req.cb(result, why, req)
end

-- The AH window opened: when, for the full scan's start delay (Scan.OPEN_DELAY).
function A.opened()
    A.open, A.openedAt = true, now()
end

function A.close()
    A.open = false
    A.dealHeld, A.onFree = {}, nil
    A.playerBrowse = false -- the window's list goes with it
    local q = queue
    queue = {}
    if current then
        finish(nil, "auction house closed")
    end
    for _, req in ipairs(q) do
        req.cb(nil, "auction house closed")
    end
end

-- The game's own pacing: send only when it says ready. The time it held the next request is
-- kept on that request (req.throttled) so rounds can show how much of their wait is the game's.
local function throttleOk()
    if not AH.IsThrottledMessageSystemReady or AH.IsThrottledMessageSystemReady() then
        if notReadySince and queue[1] then
            queue[1].throttled = (queue[1].throttled or 0) + (now() - notReadySince)
        end
        notReadySince = nil
        return true
    end
    notReadySince = notReadySince or now()
    return now() - notReadySince > A.STUCK
end

-- 0.2.116: what keeps a browse round's next request from going, in a few words (the round tile),
-- or nil when nothing does. Mirrors the checks in A.step, in its order.
function A.roundWait()
    local at
    for i, req in ipairs(queue) do
        if isBrowse(req) then
            at = i
            break
        end
    end
    if not at then
        return current and isBrowse(current) and "the server's answer" or nil
    end
    if not A.open then
        return "the AH to open"
    elseif ns.Scan.blocking() then
        return "the full scan's answer"
    elseif A.playerUsingAH() then
        return "your pointer on the AH window"
    elseif now() < A.pauseUntil then
        return "your search, post or cancel"
    elseif ns.Buy.busy() then
        return "a purchase"
    elseif (A.held and now() < A.held.untilT) or (next(A.dealHeld) and dealHolding()) then
        return "a Buy under the pointer"
    elseif A.playerBrowsing() then -- the seconds left count down (0.2.117)
        return ("your browse results on show (%d s)"):format(math.ceil(A.BROWSE_KEEP - (now() - A.touchedAt)))
    elseif current then
        return at > 1 and ("%d searches ahead"):format(at) or "a search out"
    elseif at > 1 then
        return ("%d searches ahead"):format(at - 1)
    elseif AH.IsThrottledMessageSystemReady and not AH.IsThrottledMessageSystemReady() then
        return "the game's throttle"
    end
end

-- Called every frame by Core.
local lastStep
function A.step()
    local t = now()
    if lastStep and ns.running and A.open then
        local dt = t - lastStep
        if ns.Scan.state == "waiting" then
            A.time.scanWait = A.time.scanWait + dt
        elseif current or #queue > 0 then
            A.time.busy = A.time.busy + dt
        else
            A.time.idle = A.time.idle + dt
        end
    end
    lastStep = t
    if A.open and A.playerUsingAH() then
        A.touchedAt = t
    end
    if current then
        if now() - current.sentAt > A.TIMEOUT then
            A.stats.timeouts = A.stats.timeouts + 1
            finish(nil, "no answer")
        end
        return
    end
    if A.onFree and A.ready() then
        local fn = A.onFree
        A.onFree = nil
        fn()
    end
    if not A.open or #queue == 0 or now() < A.pauseUntil or ns.Scan.blocking() or A.playerUsingAH()
        or (ns.Buy.busy() and queue[1].purpose ~= "press probe") then -- a probe asks about that purchase
        return
    end
    local h = A.held
    if h and now() >= h.untilT then
        A.held, h = nil, nil
    end
    local holding = h or (next(A.dealHeld) and dealHolding())
    local noBrowse = A.playerBrowse and A.playerBrowsing()
    local function ok(req)
        return (not holding or mayGo(req, h)) and not (noBrowse and isBrowse(req))
    end
    if (holding or noBrowse) and not ok(queue[1]) then
        -- a press is coming: only the held tag's request goes (moved to the front); the player's
        -- browse results on show: no browse of ours; else nothing
        local found
        for i = 2, #queue do
            if ok(queue[i]) then
                found = i
                break
            end
        end
        if not found then
            return
        end
        table.insert(queue, 1, table.remove(queue, found))
    end
    if not throttleOk() then
        return
    end
    local req = table.remove(queue, 1)
    local ok
    if req.more then
        -- The next page of a browse round, only if nothing browsed since its last page.
        if A.browseOwner ~= req.round then
            req.cb(nil, "round interrupted")
            return
        end
        ok = A.call("RequestMoreBrowseResults")
    elseif req.browse or req.all then
        ok = A.call("SendBrowseQuery", {
            searchString = req.browse or "",
            sorts = priceSort(),
            filters = req.filters or {},
            itemClassFilters = req.classes or {},
            minLevel = req.minLevel, -- required level range (nil: any)
            maxLevel = req.maxLevel,
        })
        A.browseOwner = req.all and req.round or nil
        A.playerBrowse = false -- the window now lists ours: the player's results are gone anyway
    else
        ok = A.call("SendSearchQuery", req.key, priceSort(), true)
    end
    if not ok then
        req.cb(nil, "search refused")
        return
    end
    req.sentAt = now()
    current = req
    A.stats.sent = A.stats.sent + 1
    local u = use(req.purpose or "other")
    u.n, u.queue = u.n + 1, u.queue + (req.sentAt - req.queuedAt)
    if req.stat then
        req.stat.searches = req.stat.searches + 1
        req.stat.queue = req.stat.queue + (req.sentAt - req.queuedAt)
        req.stat.firstSent = req.stat.firstSent or req.sentAt -- the check's wait before its first search
    end
end

-- Events ---------------------------------------------------------------------------------------
local function own(r)
    return r.containsOwnerItem or r.containsAccountItem
end

function A.onCommodityResults(id)
    -- not ours unless a key search is out (a browse page may be: the answer is then a late one,
    -- or another addon's)
    if not current or not current.key or current.key.itemID ~= id then
        return
    end
    local rows = {}
    for i = 1, (AH.GetNumCommoditySearchResults(id) or 0) do
        local r = AH.GetCommoditySearchResultInfo(id, i)
        if r and r.unitPrice and r.unitPrice > 0 then
            rows[#rows + 1] = { u = r.unitPrice, c = r.quantity or 0, own = own(r), auctionID = r.auctionID }
        end
    end
    table.sort(rows, function(a, b)
        return a.u < b.u
    end)
    finish({ kind = "commodity", rows = rows })
end

function A.onItemResults(key)
    -- Matched by item id only: the answer's key can carry a level or suffix our key did not.
    -- The rows are read with the answer's own key.
    if not current or not current.key or type(key) ~= "table" or key.itemID ~= current.key.itemID then
        return
    end
    local rows = {}
    local learned = false
    local bids, minBid = 0, nil -- bid-only auctions: not buyable, but a browse minPrice may be one
    for i = 1, (AH.GetNumItemSearchResults(key) or 0) do
        local r = AH.GetItemSearchResultInfo(key, i)
        if not learned and r and r.itemLink then
            -- The key's suffix number gets the name in its links, for browse rounds.
            local num = key.itemID .. ":" .. tostring(key.itemSuffix)
            local known = ns.db.suffixNames[num]
            learned = ns.Value.learnSuffix(key, r.itemLink)
            if learned and not known then
                A.suffixes.learned = A.suffixes.learned + 1
            end
            learned = true
        end
        if r and (r.buyoutAmount or 0) > 0 and r.auctionID and ns.Deals.refused(r.auctionID) then
            bids = bids + 1 -- the game wouldn't sell it at its buyout: not buyable (Deals.refuse)
        elseif r and (r.buyoutAmount or 0) > 0 and r.auctionID then
            rows[#rows + 1] = { u = r.buyoutAmount, c = r.quantity or 1, own = own(r), auctionID = r.auctionID,
                link = r.itemLink }
        elseif r and (r.bidAmount or r.minBid or 0) > 0 then
            bids = bids + 1
            local b = r.bidAmount or r.minBid
            minBid = (not minBid or b < minBid) and b or minBid
        end
    end
    table.sort(rows, function(a, b)
        return a.u < b.u
    end)
    finish({ kind = "item", rows = rows, bids = bids, minBid = minBid })
end

-- How browse pages were read (/snipe mem): from the game's added rows alone, or by copying the
-- whole list (the first page, or an answer without its added rows).
A.pageReads = { added = 0, whole = 0 }

-- added: AUCTION_HOUSE_BROWSE_RESULTS_ADDED's own rows (0.2.73). GetBrowseResults builds a new
-- table for every row of the whole list on each call, so a round's later pages read only the rows
-- the game added; the whole list is copied only for the first page, or when an answer has none.
function A.onBrowseResults(added)
    if current and (current.all or current.more) then
        -- A browse round's page: the rows after the ones it has already seen.
        local seen, new, total = current.seen or 0, nil, nil
        if type(added) == "table" then -- (a first page's added rows would be all of them)
            new, total = added, seen + #added
            A.pageReads.added = A.pageReads.added + 1
        else
            local all = AH.GetBrowseResults() or {}
            new, total = {}, #all
            for i = seen + 1, #all do
                new[#new + 1] = all[i]
            end
            A.pageReads.whole = A.pageReads.whole + 1
        end
        local full = not AH.HasFullBrowseResults or AH.HasFullBrowseResults()
        return finish({ new = new, total = total, full = full and true or false })
    end
    if not current or not current.browse then
        return
    end
    local keys = {}
    for _, r in ipairs(AH.GetBrowseResults() or {}) do
        if r.itemKey and r.itemKey.itemID == current.id then
            keys[#keys + 1] = r.itemKey
        end
    end
    finish({ keys = keys })
end

-- The server dropped our message: send it again later (twice at most).
function A.onDropped()
    local req = current
    if not req then
        -- no search of ours was out: the message dropped was a press's
        ns.Buy.onDropped()
        return
    end
    current = nil
    req.retries = (req.retries or 0) + 1
    if req.retries <= 2 then
        A.request(req, true)
    else
        req.cb(nil, "server dropped the search")
    end
end

return A
