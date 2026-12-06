-- Buy next: every purchase starts with the player's key press or click.
-- Gear: one press buys one auction (PlaceBid at the checked buyout).
-- Commodities: one press asks for a quote. With onePress (default) the quote is confirmed when it
-- arrives, if it is still a deal; otherwise (or when the game wants a key press for it) the next
-- press confirms it.
local _, ns = ...
local P = ns.Pricing
local B = {}
ns.Buy = B

B.PENDING_WAIT = 10 -- seconds a sent purchase blocks the next one while its answer is awaited
B.QUOTE_LIFE = 30 -- seconds a commodity quote may be confirmed after it arrived

local AH
local pending -- purchase sent, answer awaited: { kind, id, auctionID, qty, total, at }
local quote -- commodity quote: { id, qty, seenTotal, worth, test, at, unit, total }
B.stats = { bought = 0, spent = 0, lastMs = nil }

local function gt()
    return GetTime()
end

function B.init()
    AH = C_AuctionHouse
end

local function say(text)
    ns.UI.status(text)
end

local function cancelQuote(why)
    if quote then
        ns.AH.call("CancelCommoditiesPurchase")
        quote = nil
    end
    if why then
        say(why)
    end
end
B.cancelQuote = cancelQuote

function B.busy()
    if pending and gt() - pending.at > B.PENDING_WAIT then
        ns.print("no answer to the last purchase; check your bags and mail")
        B.lastAnswer = { at = time(), what = "no answer in " .. B.PENDING_WAIT .. "s" }
        local id = pending.id
        pending = nil
        ns.Deals.check(id, true) -- the window shows what is still listed
    end
    if quote and gt() - quote.at > B.QUOTE_LIFE + 5 then
        cancelQuote("quote expired; press again for a new one")
    end
    return pending ~= nil or quote ~= nil
end

-- Whether a quote may be confirmed. The test uses its cap instead of a profit.
local function quoteCheck(q, s)
    if q.test then
        if q.total > s.testCap then
            return false, "above the test cap"
        end
        if q.total > q.seenTotal * (1 + s.quoteTolerance) then
            return false, "price rose"
        end
        return true
    end
    return P.quoteOk(q.seenTotal, q.total, q.worth, q.qty, s, q.reason)
end

local function send(name, ...)
    local ok, err = ns.AH.call(name, ...)
    if not ok then
        say("the game refused " .. name .. ": " .. tostring(err))
    end
    return ok
end

-- Confirm a quote that passed its checks (in a press, or when it arrives with onePress).
local function confirm(q, name)
    quote = nil
    if send("ConfirmCommoditiesPurchase", q.id, q.qty) then
        pending = { kind = "commodity", id = q.id, qty = q.qty, total = q.total, at = gt(), reason = q.reason,
            deMat = q.deMat, dePer = q.dePer, quote = q, auto = q.auto }
        say(("buying %d x %s for %s"):format(q.qty, name, ns.money(q.total)))
    elseif q.auto then
        B.needPress(q)
    end
end

-- The quote's checks: deal still on top, price, profit, gold. Cancels and drops it when it fails.
local function settle(q, s)
    local d = ns.Deals.top()
    if gt() - q.at > B.QUOTE_LIFE + 5 or not d or d.id ~= q.id then
        cancelQuote("quote dropped; press again")
        return nil
    end
    local ok, why = quoteCheck(q, s)
    if not ok or q.total > GetMoney() then
        cancelQuote("not bought: " .. (ok and "not enough gold" or why))
        ns.Deals.done(q.id)
        return nil
    end
    return d
end

-- The game wanted a key press for the confirm: keep the quote for the next press, and press
-- twice from now on.
function B.needPress(q)
    q.auto = false
    quote, pending = q, nil
    ns.db.settings.onePress = 0
    say("the game wants a key press to confirm: press again to buy. One-press is now off (/snipe set onePress 1 to try again)")
end

function B.press()
    if not ns.AH.open then
        return say("open the auction house first")
    end
    if pending and gt() - pending.at <= B.PENDING_WAIT then
        return say("waiting for the last purchase to finish")
    end
    pending = nil
    local s = ns.db.settings
    if quote then
        local q = quote
        local d = ns.Deals.top()
        if gt() - q.at > B.QUOTE_LIFE + 5 or not d or d.id ~= q.id then
            return cancelQuote("quote dropped; press again")
        end
        if not q.total then
            return say("waiting for the price quote")
        end
        if settle(q, s) then
            confirm(q, d.name)
        end
        return
    end
    local d = ns.Deals.top()
    if not d then
        return say("no deals yet")
    end
    if ns.Deals.age(d) > s.recheckAge then
        ns.Deals.check(d.id, true)
        return say("checking " .. d.name .. " again; press once more")
    end
    if d.kind == "commodity" then
        if d.total > GetMoney() then
            return say("not enough gold for " .. d.name)
        end
        if send("StartCommoditiesPurchase", d.id, d.qty) then
            quote = { id = d.id, qty = d.qty, seenTotal = d.total, worth = d.worth, test = d.test, at = gt(),
                reason = d.reason, deMat = d.deMat, dePer = d.dePer, auto = s.onePress == 1 }
            say(("price quote asked for %d x %s; %s"):format(d.qty, d.name,
                quote.auto and "buying when it arrives, if still a deal" or "press again to confirm"))
        end
        return
    end
    local a = d.auctions[1]
    if a.u > GetMoney() then
        return say("not enough gold for " .. d.name)
    end
    if send("PlaceBid", a.auctionID, a.u) then
        ns.Deals.ownBuy(a.auctionID)
        pending = { kind = "item", id = d.id, auctionID = a.auctionID, total = a.u, at = gt(), reason = a.reason,
            deMat = a.deMat, dePer = a.dePer, link = a.link }
        say("buying " .. d.name .. " for " .. ns.money(a.u))
    end
end

-- Events -----------------------------------------------------------------------------------
function B.onQuote(unit, total)
    if quote and not quote.total then
        quote.unit, quote.total, quote.at = unit, total, gt()
        if quote.auto then
            local q = quote
            local d = settle(q, ns.db.settings)
            if d then
                confirm(q, d.name)
            end
            return
        end
        local ok, why = quoteCheck(quote, ns.db.settings)
        say(("quote: %s for %d (seen %s); %s"):format(ns.money(total), quote.qty, ns.money(quote.seenTotal),
            ok and "press again to buy" or ("will not buy: " .. why)))
    end
end

function B.onQuoteFailed()
    if quote then
        local id = quote.id
        quote = nil
        say("no quote: the listings are gone")
        ns.Deals.done(id)
    end
end

local function bought()
    local p = pending
    pending = nil
    B.stats.bought = B.stats.bought + 1
    local d = ns.Deals.get(p.id)
    local src = d and d.src or "?"
    B.stats.bySrc = B.stats.bySrc or {}
    B.stats.bySrc[src] = (B.stats.bySrc[src] or 0) + 1
    B.stats.spent = B.stats.spent + p.total
    B.stats.lastMs = (gt() - p.at) * 1000
    ns.print(("bought for %s (server answered in %.0f ms)"):format(ns.money(p.total), B.stats.lastMs))
    if p.reason == "disenchant" then
        ns.Value.noteDE(p.deMat, p.dePer, p.qty or 1)
    end
    -- the ledger: gear under its own version and name (with its suffix), as the mail will name it
    local key, name = p.id, d and d.name
    if p.link then
        key = ns.Value.priceKey(p.id, ns.Pricing.suffixOf(p.link), p.link)
        name = ns.Ledger.linkName(p.link) or name
    end
    name = name or (C_Item and C_Item.GetItemInfo or GetItemInfo)(p.id)
    ns.Ledger.bought(p.id, key, name, p.qty or 1, p.total, p.reason)
    return p
end

function B.onCommodityBought()
    if pending and pending.kind == "commodity" then
        ns.Deals.done(bought().id)
    end
end

function B.onCommodityFailed()
    if pending and pending.kind == "commodity" then
        local id = pending.id
        pending = nil
        say("purchase failed")
        ns.Deals.done(id)
    end
end

-- UI_ERROR_MESSAGE while a gear purchase is out: the game's "item not found" (the auction is gone)
-- is the same answer as the AH's error event.
function B.onUIError(msg)
    if not (pending and pending.kind == "item" and type(msg) == "string") then
        return
    end
    for _, g in ipairs({ "ERR_ITEM_NOT_FOUND", "ERR_AUCTION_ITEM_NOT_FOUND", "ERR_AUCTION_NOT_FOUND" }) do
        if _G[g] and msg == _G[g] then
            return B.onError(nil, msg)
        end
    end
    B.lastAnswer = { at = time(), what = "game message while buying: " .. msg, ms = (gt() - pending.at) * 1000 }
end

function B.onItemBought(auctionID)
    if pending and pending.kind == "item" and (auctionID == nil or auctionID == pending.auctionID) then
        B.lastAnswer = { at = time(), what = "bought", ms = (gt() - pending.at) * 1000 }
        local p = bought()
        ns.Deals.boughtAuction(p.id, p.auctionID)
    end
end

-- The game's name for an auction house error code (Enum.AuctionHouseError), else the code.
local function errName(err)
    local E = Enum and Enum.AuctionHouseError
    if E then
        for k, v in pairs(E) do
            if v == err then
                return k
            end
        end
    end
    return tostring(err)
end
B.errName = errName

-- What the game answered the last press with (/snipe report): bought, an error, or nothing.
B.lastAnswer = nil

function B.onError(err, text)
    if pending then
        local p = pending
        pending = nil
        local name = text or errName(err)
        B.lastAnswer = { at = time(), what = "error " .. name, ms = (gt() - p.at) * 1000 }
        if p.kind == "item" and (name:find("NotFound", 1, true) or text) then
            -- Bought by someone else (or cancelled) since the last check: missed, next copy shows.
            local d = ns.Deals.get(p.id)
            local dname = d and d.name or ("item " .. p.id)
            ns.Deals.goneAtPress(p.id, p.auctionID)
            local left = ns.Deals.get(p.id)
            say(("not bought: %s was already gone when you pressed (sold or cancelled)%s"):format(dname,
                left and ("; %d more %s: press again"):format(#left.auctions, #left.auctions == 1 and "copy" or "copies") or ""))
            return
        end
        say("purchase failed (" .. name .. ")")
        ns.Deals.done(p.id)
    end
end

-- The game blocked one of our calls (ADDON_ACTION_BLOCKED / FORBIDDEN). Returns true when it
-- was a one-press confirm, now waiting for a key press instead.
function B.onBlocked(fn)
    if pending and pending.auto and tostring(fn):find("ConfirmCommoditiesPurchase", 1, true) then
        B.needPress(pending.quote)
        return true
    end
    return false
end

function B.onClose()
    quote, pending = nil, nil
end

return B
