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
B.PROBE_AFTER = 2 -- seconds without an answer before a gear press's auction is searched for
B.PACE_HOLD = 3 -- seconds searches wait after a press found the AH busy, so the next press goes
B.WIN_MSG = 10 -- seconds an answered purchase's own "You won" message may follow it
B.LATE_KEEP = 3600 -- seconds an unanswered purchase can still be confirmed (chat message, mail)

local AH
local pending -- purchase sent, answer awaited: { kind, id, auctionID, qty, total, at }
local quote -- commodity quote: { id, qty, seenTotal, worth, test, at, unit, total }
local late = {} -- purchases the game never answered: confirmed later by its message or the mail
local wins = {} -- answered purchases whose "You won" message may still come: { name, at }

-- An auction is bought once: a press on it replaces an older unanswered press on it.
local function dropLate(auctionID)
    for i = #late, 1, -1 do
        if auctionID and late[i].auctionID == auctionID then
            table.remove(late, i)
        end
    end
end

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
    if pending and pending.kind == "item" and not pending.probing and gt() - pending.at > B.PROBE_AFTER then
        B.probe(pending)
    end
    if pending and gt() - pending.at > B.PENDING_WAIT then
        ns.print("no answer to the last purchase; check your bags and mail")
        B.lastAnswer = { at = time(), what = "no answer in " .. B.PENDING_WAIT .. "s" }
        local id = pending.id
        late[#late + 1] = pending
        pending = nil
        ns.Deals.check(id, true) -- the window shows what is still listed
    end
    while late[1] and gt() - late[1].at > B.LATE_KEEP do
        table.remove(late, 1)
    end
    while wins[1] and gt() - wins[1].at > B.WIN_MSG do
        table.remove(wins, 1)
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

-- The AH is answering a search: a purchase sent now could be held or dropped (no answer). Nothing
-- is sent; searches wait a moment (AH.hold) so the next press finds the AH free.
-- The player is told how long it should take, and told again the moment the AH is free (0.2.70).
local function paced(id)
    if ns.AH.ready() then
        return true
    end
    ns.AH.hold(id, B.PACE_HOLD)
    local eta = ns.AH.eta()
    say("the auction house is answering a search" .. (eta and (" (about %.1fs)"):format(eta) or "")
        .. ": press again when it says free")
    ns.AH.onFree = function()
        local d = ns.Deals.get(id)
        if d then
            say("the auction house is free: press now to buy " .. d.name)
        end
    end
    return false
end

-- Confirm a quote that passed its checks (in a press, or when it arrives with onePress).
local function confirm(q, name)
    quote = nil
    if send("ConfirmCommoditiesPurchase", q.id, q.qty) then
        pending = { kind = "commodity", id = q.id, qty = q.qty, total = q.total, at = gt(), reason = q.reason,
            deMat = q.deMat, dePer = q.dePer, quote = q, auto = q.auto, name = name, wall = time(), ev = q.ev }
        say(("buying %d x %s for %s"):format(q.qty, name, ns.money(q.total)))
    elseif q.auto then
        B.needPress(q)
    end
end

-- The quote's checks: deal still on top, price, profit, gold. Cancels and drops it when it fails.
local function settle(q, s)
    local d = ns.Deals.get(q.id)
    if gt() - q.at > B.QUOTE_LIFE + 5 or not d then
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

-- id: the deal to buy (its Buy button in the window); none: the top deal (the key binding).
function B.press(id)
    if not ns.AH.open then
        return say("open the auction house first")
    end
    if ns.Sell.busy() then
        return say("waiting for the game's answer to the last post or cancel")
    end
    if pending and gt() - pending.at <= B.PENDING_WAIT then
        return say("waiting for the last purchase to finish")
    end
    pending = nil
    local s = ns.db.settings
    if quote and id and id ~= quote.id then
        cancelQuote() -- another deal's Buy: that quote goes, this one starts
    end
    if quote then
        local q = quote
        local d = ns.Deals.get(q.id)
        if gt() - q.at > B.QUOTE_LIFE + 5 or not d then
            return cancelQuote("quote dropped; press again")
        end
        if not q.total then
            return say("waiting for the price quote")
        end
        if paced(q.id) and settle(q, s) then
            confirm(q, d.name)
        end
        return
    end
    local d = id and ns.Deals.get(id) or (not id and ns.Deals.top())
    if not d then
        return say(id and "that deal is gone" or "no deals yet")
    end
    if ns.Deals.age(d) > s.recheckAge then
        ns.Deals.check(d.id, true)
        ns.AH.hold(d.id, B.PACE_HOLD) -- its re-check goes first, then nothing until the next press
        return say("checking " .. d.name .. " again; press once more")
    end
    if d.kind == "commodity" then
        if d.total > GetMoney() then
            return say("not enough gold for " .. d.name)
        end
        if not paced(d.id) then
            return
        end
        if send("StartCommoditiesPurchase", d.id, d.qty) then
            quote = { id = d.id, qty = d.qty, seenTotal = d.total, worth = d.worth, test = d.test, at = gt(),
                reason = d.reason, deMat = d.deMat, dePer = d.dePer, auto = s.onePress == 1, ev = B.evidence(d) }
            say(("price quote asked for %d x %s; %s"):format(d.qty, d.name,
                quote.auto and "buying when it arrives, if still a deal" or "press again to confirm"))
        end
        return
    end
    local a = d.auctions[1]
    if a.u > GetMoney() then
        return say("not enough gold for " .. d.name)
    end
    if not paced(d.id) then
        return
    end
    if send("PlaceBid", a.auctionID, a.u) then
        dropLate(a.auctionID)
        ns.Deals.ownBuy(a.auctionID)
        pending = { kind = "item", id = d.id, auctionID = a.auctionID, total = a.u, at = gt(), reason = a.reason,
            deMat = a.deMat, dePer = a.dePer, link = a.link, itemKey = a.itemKey, name = d.name, wall = time(),
            ev = B.evidence(a) }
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

-- A resale's evidence for the ledger (Ledger.validEvidence): x is the auction bought, or the
-- commodity deal. nil for other buys, or without a confidence.
function B.evidence(x)
    if not x or x.reason ~= "market" or not x.confModel then
        return nil
    end
    local since = x.since or x.listedSince
    return { conf = x.confModel, market = x.market, days = ns.db.settings.sellDays, sold = x.sold,
        watched = x.watched, rate = x.rate, rate7 = x.rate7, soldN = x.soldN, ahead = x.ahead, sfx = x.sfx,
        sit = since and math.max(0, (time() - since) / 3600) or nil }
end

local function bought(p)
    if p == pending then
        pending = nil
    end
    wins[#wins + 1] = { name = p.name, at = gt() }
    ns.UI.markBought(p.id) -- under the cursor: the row stays, marked bought, until the cursor leaves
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
    ns.Ledger.bought(p.id, key, name, p.qty or 1, p.total, p.reason, nil, p.ev)
    return p
end

function B.onCommodityBought()
    if pending and pending.kind == "commodity" then
        ns.Deals.done(bought(pending).id)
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

-- The game's "You must meet the min bid" (its own string, else those words): the purchase at the
-- buyout was refused.
function B.isMinBid(msg)
    local g = _G.ERR_AUCTION_MIN_BID
    if g and msg == g then
        return true
    end
    local m = msg:lower()
    return m:find("min bid", 1, true) ~= nil or m:find("minimum bid", 1, true) ~= nil
end

-- UI_ERROR_MESSAGE while a gear purchase is out: the game's "item not found" (the auction is gone)
-- is the same answer as the AH's error event; "min bid" is a refusal (0.2.139): the wait ends
-- and that auction is skipped.
function B.onUIError(msg)
    if not (pending and pending.kind == "item" and type(msg) == "string") then
        return
    end
    if B.isMinBid(msg) then
        local p = pending
        pending = nil
        B.lastAnswer = { at = time(), what = "refused: " .. msg, ms = (gt() - p.at) * 1000 }
        ns.Deals.refuse(p.id, p.auctionID)
        local left = ns.Deals.get(p.id)
        say(("not bought: the AH wouldn't sell %s at its buyout (%s): that auction is skipped%s"):format(
            p.name or ("item " .. p.id), msg, left and "; another copy is listed: press again" or ""))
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
        local p = bought(pending)
        ns.Deals.boughtAuction(p.id, p.auctionID)
        return
    end
    for i, p in ipairs(late) do
        if auctionID ~= nil and p.auctionID == auctionID then
            return B.confirmLate(i, "the game answered late")
        end
    end
end

-- A purchase the game didn't answer in time turned out bought: counted now.
function B.confirmLate(i, how)
    local p = table.remove(late, i)
    B.lastAnswer = { at = time(), what = "bought (" .. how .. ")", ms = (gt() - p.at) * 1000 }
    bought(p)
    if p.kind == "item" then
        ns.Deals.boughtAuction(p.id, p.auctionID)
    else
        ns.Deals.done(p.id)
    end
    say(("bought %s after all (%s)"):format(p.name or ("item " .. p.id), how))
end

-- The game dropped a message while no search of ours was out: a gear press just sent, unanswered,
-- was it. Said at once (no 2 s wait for the probe); kept as late in case it went through after all.
-- (A commodity confirm is left to its own answer: pressing again there could buy twice.)
function B.onDropped()
    local p = pending
    if p and p.kind == "item" and not p.probing and gt() - p.at <= B.PROBE_AFTER then
        pending = nil
        late[#late + 1] = p
        B.lastAnswer = { at = time(), what = "dropped by the game (AH busy)", ms = (gt() - p.at) * 1000 }
        ns.Deals.touch(p.id)
        say(("not bought: the game dropped the press on %s (the AH was busy): press again"):format(p.name or ("item " .. p.id)))
    end
end

-- Two seconds without an answer to a gear press: is its auction still listed? Buying the same
-- auction twice is impossible, so a press again on a listed one can't buy twice.
function B.probe(p)
    p.probing = true
    ns.Deals.probe(p.id, p.itemKey, p.auctionID, function(listed, why)
        if pending ~= p then
            return -- answered meanwhile
        end
        pending = nil
        late[#late + 1] = p -- the game may still say it was bought (message, mail)
        local name = p.name or ("item " .. p.id)
        B.lastAnswer = { at = time(), ms = (gt() - p.at) * 1000, what = ("no answer in %ds; its auction %s"):format(
            B.PROBE_AFTER, listed and "still listed" or listed == false and "gone" or ("not checked (" .. tostring(why) .. ")")) }
        if listed then
            ns.Deals.touch(p.id)
            say(("not bought: %s is still listed (the game didn't answer the press): press again"):format(name))
        elseif listed == false then
            ns.Deals.goneAtPress(p.id, p.auctionID)
            local left = ns.Deals.get(p.id)
            say(("not bought: %s is gone, someone was faster%s"):format(name,
                left and ("; %d more %s: press again"):format(#left.auctions, #left.auctions == 1 and "copy" or "copies") or ""))
        else
            ns.Deals.check(p.id, true)
            say(("no answer to the press on %s, nor to its search: check your bags and mail"):format(name))
        end
    end)
end

-- CHAT_MSG_SYSTEM: "You won an auction for X" (ERR_AUCTION_WON_S) is a purchase answer too.
function B.onSystemMessage(msg)
    local pat = type(msg) == "string" and ns.Ledger.subjectPattern(ERR_AUCTION_WON_S)
    local name = pat and msg:match(pat)
    if not name then
        return
    end
    name = ns.Ledger.linkName(name) or name
    if pending and pending.name == name then
        B.lastAnswer = { at = time(), what = "bought (won message)", ms = (gt() - pending.at) * 1000 }
        local p = bought(pending)
        table.remove(wins) -- this message was its own
        if p.kind == "item" then
            ns.Deals.boughtAuction(p.id, p.auctionID)
        else
            ns.Deals.done(p.id)
        end
        return
    end
    -- an answered purchase's own message is not proof of an older unanswered one
    for i, w in ipairs(wins) do
        if w.name == name and gt() - w.at <= B.WIN_MSG then
            table.remove(wins, i)
            return
        end
    end
    for i, p in ipairs(late) do
        if p.name == name then
            return B.confirmLate(i, "won message")
        end
    end
end

-- An "Auction won" invoice no recorded purchase accounts for (Ledger): an unanswered purchase of
-- that item at that price, sent within 5 minutes, was bought.
function B.onWonMail(name, bid, sent)
    for i, p in ipairs(late) do
        if p.name == name and p.total == bid and math.abs(sent - p.wall) <= 300 then
            B.confirmLate(i, "mail")
            return true
        end
    end
    return false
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
    if pending then
        late[#late + 1] = pending
    end
    quote, pending = nil, nil
end

return B
