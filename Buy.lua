-- Buy next: every purchase step runs inside the player's key press or click.
-- Gear: one press buys one auction (PlaceBid at the checked buyout).
-- Commodities: one press asks for a quote, the next confirms it if it is still a deal.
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
        pending = nil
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
    return P.quoteOk(q.seenTotal, q.total, q.worth, q.qty, s)
end

local function send(name, ...)
    local ok, err = ns.AH.call(name, ...)
    if not ok then
        say("the game refused " .. name .. ": " .. tostring(err))
    end
    return ok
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
        local ok, why = quoteCheck(q, s)
        if not ok or q.total > GetMoney() then
            cancelQuote("not bought: " .. (ok and "not enough gold" or why))
            ns.Deals.done(q.id)
            return
        end
        quote = nil
        if send("ConfirmCommoditiesPurchase", q.id, q.qty) then
            pending = { kind = "commodity", id = q.id, qty = q.qty, total = q.total, at = gt() }
            say(("buying %d x %s for %s"):format(q.qty, d.name, ns.money(q.total)))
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
            quote = { id = d.id, qty = d.qty, seenTotal = d.total, worth = d.worth, test = d.test, at = gt() }
            say(("price quote asked for %d x %s; press again to confirm"):format(d.qty, d.name))
        end
        return
    end
    local a = d.auctions[1]
    if a.u > GetMoney() then
        return say("not enough gold for " .. d.name)
    end
    if send("PlaceBid", a.auctionID, a.u) then
        ns.Deals.ownBuy(a.auctionID)
        pending = { kind = "item", id = d.id, auctionID = a.auctionID, total = a.u, at = gt() }
        say("buying " .. d.name .. " for " .. ns.money(a.u))
    end
end

-- Events -----------------------------------------------------------------------------------
function B.onQuote(unit, total)
    if quote and not quote.total then
        quote.unit, quote.total, quote.at = unit, total, gt()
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
    B.stats.spent = B.stats.spent + p.total
    B.stats.lastMs = (gt() - p.at) * 1000
    ns.print(("bought for %s (server answered in %.0f ms)"):format(ns.money(p.total), B.stats.lastMs))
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

function B.onItemBought(auctionID)
    if pending and pending.kind == "item" and (auctionID == nil or auctionID == pending.auctionID) then
        ns.Deals.boughtAuction(bought().id)
    end
end

function B.onError(err)
    if pending then
        local id = pending.id
        pending = nil
        say("purchase failed (" .. tostring(err) .. ")")
        ns.Deals.done(id)
    end
end

function B.onClose()
    quote, pending = nil, nil
end

return B
