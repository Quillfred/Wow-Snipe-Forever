-- The only file that sends auction house searches. One request at a time, paced by the
-- server's throttle, paused while the player uses the auction house themselves.
-- Purchases are sent from Buy.lua, and only from a key press or click.
local _, ns = ...
local A = {}
ns.AH = A

A.TIMEOUT = 15 -- seconds to wait for a search's answer
A.STUCK = 10 -- the throttle can report "not ready" for good after a dropped message
A.PLAYER_PAUSE = 10 -- seconds of quiet after the player's own search or post
A.open = false
A.pauseUntil = 0
A.ours = false

local AH
local queue, current = {}, nil
local notReadySince
A.stats = { sent = 0, answered = 0, timeouts = 0, totalWait = 0 }
A.suffixCheck = { match = 0, differ = 0 } -- item search rows whose link suffix matches their key's

local function now()
    return GetTime()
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
                ns.Scan.onForeignReplicate()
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
    req.answeredAt = now()
    req.cb(result, why, req)
end

function A.close()
    A.open = false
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

-- Called every frame by Core.
function A.step()
    if current then
        if now() - current.sentAt > A.TIMEOUT then
            A.stats.timeouts = A.stats.timeouts + 1
            finish(nil, "no answer")
        end
        return
    end
    if not A.open or #queue == 0 or now() < A.pauseUntil or ns.Scan.blocking() or ns.Buy.busy() then
        return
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
end

-- Events ---------------------------------------------------------------------------------------
local function own(r)
    return r.containsOwnerItem or r.containsAccountItem
end

function A.onCommodityResults(id)
    if not current or current.browse or current.key.itemID ~= id then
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
    if not current or current.browse or type(key) ~= "table" or key.itemID ~= current.key.itemID then
        return
    end
    local rows = {}
    local sfx = A.suffixCheck
    for i = 1, (AH.GetNumItemSearchResults(key) or 0) do
        local r = AH.GetItemSearchResultInfo(key, i)
        if r and r.itemLink then
            -- Browse rounds price gear by its key's suffix, scans and checks by its link's:
            -- count whether the two agree (/snipe status).
            if ns.Pricing.suffixOf(r.itemLink) == (key.itemSuffix or 0) then
                sfx.match = sfx.match + 1
            else
                sfx.differ = sfx.differ + 1
                sfx.example = sfx.example or (key.itemID .. ": key " .. tostring(key.itemSuffix) .. ", link "
                    .. ns.Pricing.suffixOf(r.itemLink))
            end
        end
        if r and (r.buyoutAmount or 0) > 0 and r.auctionID then
            rows[#rows + 1] = { u = r.buyoutAmount, c = r.quantity or 1, own = own(r), auctionID = r.auctionID,
                link = r.itemLink }
        end
    end
    table.sort(rows, function(a, b)
        return a.u < b.u
    end)
    finish({ kind = "item", rows = rows })
end

function A.onBrowseResults()
    if current and (current.all or current.more) then
        -- A browse round's page: the rows after the ones it has already seen.
        local all = AH.GetBrowseResults() or {}
        local new = {}
        for i = (current.seen or 0) + 1, #all do
            new[#new + 1] = all[i]
        end
        local full = not AH.HasFullBrowseResults or AH.HasFullBrowseResults()
        return finish({ new = new, total = #all, full = full and true or false })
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
