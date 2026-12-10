-- Post next and Cancel next: each press is one post or one cancel (its key binding, or its button
-- in the ledger window). Nothing is posted or cancelled without a press.
--
-- Post next: the sniper's unsold resale buys in your bags (oldest buy first; not those Disenchant
-- next takes, nor vendor buys, nor soulbound ones). Its price: 1 silver under the cheapest other
-- credible seller of that version (a dump is skipped: S.credible; matched when the cheapest is
-- your own), else the market value with
-- nobody else listing. Never under its floor: what it cost (or its vendor price, if more) plus the
-- deposit, after the AH cut. Under the floor it is held, and the next item comes up. Materials from
-- disenchanting: their gear's cost is spent whatever the roll gave, so their floor is the deposit
-- and the vendor price only (the roll's gain or loss shows on the gear's ledger row).
--
-- Cancel next: your auctions posted by Post next, checked for undercuts every few minutes. A cancel
-- is offered when the repost (1 silver under the new cheapest) still clears cancelMinProfit after
-- the deposit lost and the new deposit, with more than 30 minutes left. Cancelled items come back
-- by mail; Post next offers them again from your bags.
--
-- A press uses a price checked in the last FRESH seconds; else it checks it and says to press again.
-- The item about to go is kept fresh in the background while the AH is open.
local _, ns = ...
local P, V = ns.Pricing, ns.Value
local S = {}
ns.Sell = S

S.FRESH = 30 -- seconds a price check is trusted for a press
S.KEEP_FRESH = 25 -- the next post or cancel is checked again after this long (AH open, queue idle)
S.HOLD = 300 -- seconds an item under its floor is passed over before its price is checked again
S.OWN_RECHECK = 300 -- seconds between undercut checks of one of your auctions
S.MIN_LEFT = 1800 -- an auction with less time left than this isn't cancelled (it comes back soon)
S.PENDING_WAIT = 10 -- seconds to wait for the game's answer to a post or cancel
S.PACE_HOLD = 3 -- seconds searches wait after a press found the AH busy, so the next press goes

S.next = nil -- the next post: { bag, slot, id, key, name, buy, qty, commodity, price, floor, ... }
S.cancel = nil -- the next cancel: { auctionID, post, name, unit, price, gain, ... }
S.stats = { posted = 0, cancelled = 0, held = 0, checks = 0, ms = 0 }
local pending -- { kind = "post" | "cancel", at, ... }
local checked = {} -- "bag:slot:name" -> { at, price, floor, lowest, own, why }
local owned = {} -- auctionID -> { info, post, checkedAt, lowest, ... }
-- auctionID -> post: cancels sent and not yet known to have gone through. The game's answer can
-- come late or not at all; the next list of your auctions settles them (S.onOwned).
local cancelSent = {}
S.onAH = nil -- auctionID -> true: every active auction of yours in the last list (nil: not known)
local dirty = true

local function gt()
    return GetTime()
end

local function say(text)
    ns.UI.status(text)
    if ns.LedgerWindow then
        ns.LedgerWindow.refresh()
    end
end

local function silverDown(c)
    return math.floor(c / 100) * 100
end

local function silverUp(c)
    return math.ceil(c / 100) * 100
end

function S.busy()
    if pending and gt() - pending.at > S.PENDING_WAIT then
        local p = pending
        pending = nil
        say(("no answer to the %s of %s; check your auctions"):format(p.kind, p.name))
        S.queryOwned()
    end
    return pending ~= nil
end

-- Bags ------------------------------------------------------------------------------------------
local function slotInfo(bag, slot)
    if C_Container and C_Container.GetContainerItemInfo then
        local info = C_Container.GetContainerItemInfo(bag, slot)
        if info then
            return info.itemID, info.hyperlink, info.stackCount or 1, info.isBound
        end
        return nil
    end
    if GetContainerItemInfo then
        local _, count, _, _, _, _, link, _, _, id = GetContainerItemInfo(bag, slot)
        return id, link, count or 1, nil
    end
end

local function numSlots(bag)
    if C_Container and C_Container.GetContainerNumSlots then
        return C_Container.GetContainerNumSlots(bag)
    end
    return GetContainerNumSlots and GetContainerNumSlots(bag) or 0
end

local function location(bag, slot)
    if ItemLocation and ItemLocation.CreateFromBagAndSlot then
        return ItemLocation:CreateFromBagAndSlot(bag, slot)
    end
    return { bagID = bag, slotIndex = slot }
end

local function isCommodity(loc, id)
    local AH = C_AuctionHouse
    if AH and AH.GetItemCommodityStatus and Enum and Enum.ItemCommodityStatus then
        local st = AH.GetItemCommodityStatus(loc)
        if st == Enum.ItemCommodityStatus.Commodity then
            return true
        elseif st == Enum.ItemCommodityStatus.Item then
            return false
        end
    end
    return not V.single(id)
end

function S.duration()
    return ns.db.settings.postDuration
end

-- What posting qty of it costs, from the game when it can say, else depositRate of its vendor price.
function S.deposit(loc, id, qty, commodity)
    local AH, d = C_AuctionHouse, S.duration()
    local ok, v
    if AH and commodity and AH.CalculateCommodityDeposit then
        ok, v = pcall(AH.CalculateCommodityDeposit, id, d, qty)
    elseif AH and not commodity and AH.CalculateItemDeposit then
        ok, v = pcall(AH.CalculateItemDeposit, loc, d, qty)
    end
    if ok and P.finite(v) and v >= 0 then
        return v
    end
    local vendor = ns.db.vendor[id] or 0
    return math.floor(vendor * ns.db.settings.depositRate * (P.DEPOSIT_SHARE[d] or 1) * qty + 0.5)
end

-- The lowest price that loses nothing: cost (or the vendor price, if more) and the deposit, after
-- the AH cut; per unit, rounded up to silver.
function S.floor(costPer, vendor, depositPer)
    return silverUp((math.max(costPer, vendor or 0) + depositPer) / (1 - P.AH_CUT))
end

-- The sniper's unsold resale buys (and disenchanted materials) in the bags, oldest first.
function S.candidates()
    local l = ns.realm and ns.realm.ledger
    local out = {}
    if not l then
        return out
    end
    S.away = {} -- unsold buys not in the bags (an expiry's mail not taken yet, the bank): Post next's tooltip
    local left = {} -- name -> { buy, ... } with units left to post
    local units = {}
    for _, b in ipairs(l.buys) do
        if b.left > 0 and b.id and (b.reason ~= "vendor" or ns.noVendor(b.id)) and not (ns.DE.known() and V.isGear(b.id) and ns.DE.worth(b.id, b.key, b.cost / b.qty, b.name)) then
            left[b.name] = left[b.name] or {}
            table.insert(left[b.name], b)
            units[b.name] = (units[b.name] or 0) + b.left
        end
    end
    for _, b in ipairs(l.mats or {}) do -- materials from Disenchant next, at their share of the cost
        if b.left > 0 then
            left[b.name] = left[b.name] or {}
            table.insert(left[b.name], b)
            units[b.name] = (units[b.name] or 0) + b.left
        end
    end
    if not next(left) then
        return out
    end
    -- units already on the AH (live posts) are not in the bags to post again; a post the last list
    -- of your auctions no longer has is off the AH, whatever the ledger knows yet. Sold units whose
    -- mail isn't read yet are still on their buy (the mail takes them off): not in the bags either.
    local onAH = S.onAH
    for _, p in ipairs(l.posts or {}) do
        if units[p.name] then
            if p.state == "live" and not (onAH and p.auctionID and not onAH[p.auctionID]) then
                units[p.name] = units[p.name] - p.qty
            elseif p.state == "sold" and p.waiting then
                units[p.name] = units[p.name] - (p.waitQty or p.qty)
            end
        end
    end
    -- your own listings Post next didn't make (S.onOwned): an item the ledger holds, listed by hand,
    -- holds those units first
    for id, n in pairs(onAH and S.byHand or {}) do
        for name, buys in pairs(left) do
            if buys[1].id == id and units[name] then
                units[name] = units[name] - n -- (one item id, one name)
            end
        end
    end
    -- bags 0-4 and the reagent bag (5) after them, where the game puts crafting reagents
    for bag = 0, (NUM_BAG_SLOTS or 4) + (NUM_REAGENTBAG_SLOTS or 0) do
        for slot = 1, numSlots(bag) or 0 do
            local id, link, count, bound = slotInfo(bag, slot)
            local name = id and ns.Ledger.linkName(link)
            local buys = name and left[name]
            if buys and buys[1].id == id and (units[name] or 0) > 0 and not bound then
                local loc = location(bag, slot)
                if not (C_Item and C_Item.IsBound and C_Item.IsBound(loc)) then
                    local qty = math.min(count or 1, units[name])
                    units[name] = units[name] - qty
                    local b = buys[1]
                    out[#out + 1] = { bag = bag, slot = slot, id = id, link = link, name = name, buy = b, key = b.key,
                        qty = qty, loc = loc, at = b.at, costPer = b.cost / b.qty, de = b.from ~= nil or nil,
                        deWhy = b.reason == "disenchant" and ns.DE.whyNot(b) or nil }
                end
            end
        end
    end
    for name, n in pairs(units) do
        if n > 0 then
            S.away[#S.away + 1] = { name = name, qty = n }
        end
    end
    table.sort(S.away, function(a, b)
        return a.name < b.name
    end)
    table.sort(out, function(a, b)
        return a.at < b.at
    end)
    return out
end

-- Why there's nothing to post: "1 held under their floor · 2 not in your bags" ("" for none).
function S.nothingWhy()
    local parts, away = {}, 0
    for _, a in ipairs(S.away or {}) do
        away = away + a.qty
    end
    if (S.held or 0) > 0 then
        parts[#parts + 1] = ("%d held under their floor"):format(S.held)
    end
    if away > 0 then
        parts[#parts + 1] = ("%d not in your bags"):format(away)
    end
    return table.concat(parts, " \194\183 ")
end

local function checkKey(n)
    return n.bag .. ":" .. n.slot .. ":" .. n.name
end

-- The search key of an item in the bags (its exact version), else the plain key.
local function searchKey(n)
    local AH = C_AuctionHouse
    if AH and AH.GetItemKeyFromItem then
        local ok, key = pcall(AH.GetItemKeyFromItem, n.loc)
        if ok and type(key) == "table" and key.itemID then
            return key
        end
    end
    return ns.AH.plainKey(n.id)
end

-- The cheapest credible listing of this version in a search's rows (gear: by its link's suffix),
-- your own included unless noOwn (0.2.110). A dump: other sellers' units under dumpPct of the
-- 14-day value while they are under dumpShare of the units listed; flippers buy those within
-- minutes, so they are skipped (a large share: the price really moved, and they count).
-- Returns the row and, when dumps were skipped, { n = units, lo = the cheapest one }.
function S.credible(rows, id, key, noOwn)
    local mine = {}
    for _, r in ipairs(rows) do
        if (key == id or V.priceKey(id, P.suffixOf(r.link), r.link) == key) and not (noOwn and r.own) then
            mine[#mine + 1] = r
        end
    end
    local s = ns.db.settings
    local m = #mine > 1 and ns.Data.market(ns.realm, key, ns.Data.today())
    if not m then
        return mine[1]
    end
    local line = m.value * s.dumpPct / 100
    local cheap, all = 0, 0
    for _, r in ipairs(mine) do
        all = all + (r.c or 1)
        if r.u < line and not r.own then
            cheap = cheap + (r.c or 1)
        end
    end
    if cheap == 0 or cheap * 100 >= all * s.dumpShare then
        return mine[1]
    end
    for _, r in ipairs(mine) do
        if r.u >= line or r.own then
            return r, { n = cheap, lo = mine[1].u }
        end
    end
end

-- Price one candidate from a search's answer (S.check's callback; tests call it too).
function S.price(n, res)
    local c = checked[checkKey(n)] or {}
    checked[checkKey(n)] = c
    c.at = gt()
    n.commodity = res.kind == "commodity"
    c.commodity = n.commodity
    local deposit = S.deposit(n.loc, n.id, n.qty, n.commodity)
    local depositPer = deposit / n.qty
    local vendor = ns.vendorPrice(n.id) or 0 -- what a merchant pays (0: none buys it)
    c.floor = S.floor(n.de and 0 or n.costPer, vendor, depositPer)
    c.deposit = deposit
    local r, dump = S.credible(res.rows, n.id, n.key)
    c.dump = dump
    local price, why
    if r and r.own then
        price, c.lowest, c.own = r.u, r.u, true -- your own is the cheapest: matched, not undercut
    elseif r then
        price, c.lowest, c.own = silverDown(r.u - 1), r.u, false
    else
        local v = V.of(n.id, ns.Data.today(), n.key ~= n.id and n.key or nil)
        if v.relist then -- its value as a post, whatever holds keep it from being bought (Value.of)
            price, c.lowest = silverDown(v.relist), nil
        else
            why = "nothing listed and no market value"
        end
    end
    if price and price < c.floor then
        why = ("%s %s, under your floor %s"):format(c.lowest and "the cheapest is" or "nothing listed; market value",
            ns.money(c.lowest or price), ns.money(c.floor))
        price = nil
    end
    if why and n.deWhy then
        why = why .. "; bought to disenchant, not offered for it: " .. n.deWhy
    end
    c.price, c.why = price, why
    if why then
        S.stats.held = S.stats.held + 1
    end
    return c
end

function S.check(n, cb)
    local t0 = gt()
    S.stats.checks = S.stats.checks + 1
    n.checking = true
    ns.AH.request({ key = searchKey(n), purpose = "post check", tag = "sell", cb = function(res, why)
        n.checking = false
        if res then
            S.price(n, res)
        else
            local c = checked[checkKey(n)] or {}
            checked[checkKey(n)] = c
            c.at, c.price, c.why = gt(), nil, "no answer to the price check (" .. tostring(why) .. ")"
        end
        S.stats.ms = (gt() - t0) * 1000
        dirty = true
        S.refresh()
        if cb then
            cb()
        end
    end }, true)
end

-- The next post: the first candidate with a price (held ones are passed over for HOLD seconds).
function S.pick()
    local list = S.candidates()
    S.next, S.held, S.waiting = nil, 0, 0
    S.heldList = {} -- the held items and why: Post next's tooltip
    local now = gt()
    for _, n in ipairs(list) do
        local c = checked[checkKey(n)]
        if c and c.why and now - c.at < S.HOLD then
            S.held = S.held + 1
            S.heldList[#S.heldList + 1] = { name = n.name, qty = n.qty, why = c.why, untilT = c.at + S.HOLD }
        elseif c and c.price then
            n.price, n.floor, n.lowest, n.own, n.deposit, n.checkedAt = c.price, c.floor, c.lowest, c.own, c.deposit, c.at
            n.dump = c.dump
            n.commodity = c.commodity
            S.next = n
            break
        else
            S.next = n -- not priced yet: the background check (or a press) prices it
            break
        end
    end
    S.count = #list
    return S.next
end

-- Owned auctions -------------------------------------------------------------------------------
function S.queryOwned()
    local AH = C_AuctionHouse
    if ns.AH.open and AH and AH.QueryOwnedAuctions then
        ns.AH.call("QueryOwnedAuctions", {})
    end
end

-- A sold entry in the list, its gold still on the way: the ledger counts it in the mail. Its
-- price is the whole entry's (the game's "Incoming Amount", before the AH cut). n: which entry of
-- that auction and size it is in the list.
function S.soldInList(a, n)
    local id = a.itemKey and a.itemKey.itemID
    local name = ns.Ledger.linkName(a.itemLink)
    if not name and id then
        name = (C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(id))
            or select(1, (C_Item and C_Item.GetItemInfo or GetItemInfo)(id))
    end
    local qty = a.quantity or 1
    local price = a.buyoutAmount or a.bidAmount
    if not (name and P.finite(price) and qty > 0) then
        return nil
    end
    local unit = math.floor(price / qty + 0.5)
    return ns.Ledger.ownedSold(("%s:%d:%d"):format(a.auctionID, qty, n or 1), a.auctionID, name, qty, unit, id)
end

-- OWNED_AUCTIONS_UPDATED: your active auctions that Post next posted.
function S.onOwned()
    local AH = C_AuctionHouse
    if not (AH and AH.GetNumOwnedAuctions and AH.GetOwnedAuctionInfo) then
        return
    end
    local seen, onAH, same, byHand = {}, {}, {}, {}
    for i = 1, AH.GetNumOwnedAuctions() or 0 do
        local a = AH.GetOwnedAuctionInfo(i)
        local active = a and (a.status == nil or a.status == 0
            or (Enum and Enum.AuctionStatus and a.status == Enum.AuctionStatus.Active))
        if a and not active and a.auctionID and a.status == ((Enum and Enum.AuctionStatus and Enum.AuctionStatus.Sold) or 1) then
            local k = a.auctionID .. ":" .. (a.quantity or 1)
            same[k] = (same[k] or 0) + 1
            S.soldInList(a, same[k])
        end
        if active and a.auctionID then
            onAH[a.auctionID] = true
        end
        local post = a and active and a.auctionID and ns.Ledger.livePost(a.auctionID)
        if active and a.auctionID and not post then
            -- listed outside Post next (the AH's Sell tab, another addon): its units are on the AH
            local iid = a.itemKey and a.itemKey.itemID
            if iid then
                byHand[iid] = (byHand[iid] or 0) + (a.quantity or 1)
            end
        end
        if post then
            seen[a.auctionID] = true
            local o = owned[a.auctionID] or {}
            o.info, o.post = a, post
            owned[a.auctionID] = o
        end
    end
    for id in pairs(owned) do
        if not seen[id] then
            owned[id] = nil -- sold, expired or cancelled: the mail tells the ledger which
        end
    end
    S.onAH, S.byHand = onAH, byHand
    -- a cancel we sent, its auction gone: it went through, even if the game never said so
    for id, post in pairs(cancelSent) do
        if not onAH[id] then
            cancelSent[id] = nil
            if pending and pending.kind == "cancel" and pending.auctionID == id then
                pending = nil -- answered by the list: nothing waits on it
            end
            if post.state == "live" then
                ns.Ledger.endPost(post, "cancelled")
                S.stats.cancelled = S.stats.cancelled + 1
            end
        end
    end
    dirty = true
    S.refresh()
end

-- Judge one of your auctions against a search's answer: is a cancel and repost worth it?
function S.judgeOwned(o, res)
    local p, a = o.post, o.info
    o.checkedAt = gt()
    local r, dump = S.credible(res.rows, p.id, p.key or p.id, true)
    o.lowest, o.gain, o.price, o.dump = r and r.u, nil, nil, dump
    local left = a.timeLeftSeconds
    if not r or r.u >= p.unit or (left and left < S.MIN_LEFT) then
        return o
    end
    local price = silverDown(r.u - 1)
    local qty = p.qty
    local cost = p.de and 0 or (p.cost or 0) -- disenchanted materials: their cost is spent either way
    -- the repost: its net, less the deposit this auction loses and the new one
    local gain = math.floor(price * qty * (1 - P.AH_CUT)) - cost - 2 * p.deposit
    o.price, o.gain = price, gain
    return o
end

function S.checkOwned(o, cb)
    local a = o.info
    o.checking = true
    S.stats.checks = S.stats.checks + 1
    ns.AH.request({ key = a.itemKey or ns.AH.plainKey(o.post.id), purpose = "own check", tag = "sell", cb = function(res)
        o.checking = false
        if res then
            S.judgeOwned(o, res)
        else
            o.checkedAt = gt()
        end
        dirty = true
        S.refresh()
        if cb then
            cb()
        end
    end })
end

function S.pickCancel()
    local best
    local min = ns.db.settings.cancelMinProfit
    for id, o in pairs(owned) do
        if o.gain and o.gain >= min and (not best or o.gain > best.gain) then
            best = { auctionID = id, o = o, post = o.post, name = o.post.name, unit = o.post.unit, price = o.price,
                gain = o.gain, lowest = o.lowest, checkedAt = o.checkedAt }
        end
    end
    S.cancel = best
    return best
end

-- Background (Core's OnUpdate): price the next post and check your auctions, one search at a time,
-- only while the AH is open and nothing is pending.
function S.step()
    if not ns.AH.open or S.busy() or ns.Buy.busy() then
        return
    end
    if dirty then
        S.refresh()
    end
    local now = gt()
    local n = S.next
    if n and not n.checking and (not n.checkedAt or now - n.checkedAt > S.KEEP_FRESH)
        and not (checked[checkKey(n)] and now - checked[checkKey(n)].at <= S.KEEP_FRESH) then
        S.check(n)
        return
    end
    local c = S.cancel
    if c and not c.o.checking and now - (c.o.checkedAt or 0) > S.KEEP_FRESH then
        S.checkOwned(c.o) -- the cancel on offer stays fresh for one press
        return
    end
    if ns.AH.pending() > 0 then
        return -- undercut checks of your other auctions wait for a quiet queue
    end
    for _, o in pairs(owned) do
        if not o.checking and now - (o.checkedAt or 0) > S.OWN_RECHECK then
            S.checkOwned(o)
            return
        end
    end
end

function S.refresh()
    dirty = false
    if not ns.realm then
        return
    end
    S.pick()
    S.pickCancel()
    if ns.LedgerWindow then
        ns.LedgerWindow.refresh()
    end
end

function S.changed()
    dirty = true
end

-- Presses ---------------------------------------------------------------------------------------
local function ready()
    if not ns.AH.open then
        return say("open the auction house first")
    end
    if S.busy() then
        return say("waiting for the game's answer to the last " .. pending.kind)
    end
    if ns.Buy.busy() then
        return say("waiting for the last purchase to finish")
    end
    if not ns.AH.ready() then
        -- a search is out: sent now, the post or cancel could be dropped; searches wait for the next press
        ns.AH.hold("sell", S.PACE_HOLD)
        return say("the auction house is answering a search: press again in a moment")
    end
    return true
end

local function send(name, ...)
    local ok, err = ns.AH.call(name, ...)
    if not ok then
        say("the game refused " .. name .. ": " .. tostring(err))
    end
    return ok
end

function S.postPress()
    if not ready() then
        return
    end
    if pending == nil and S.warned then
        -- the game asked to confirm the last post's price: this press confirms it
        local w = S.warned
        S.warned = nil
        local fn = w.commodity and "ConfirmPostCommodity" or "ConfirmPostItem"
        if send(fn, unpack(w.args, 1, 5)) then
            pending = w.pending
            pending.at = gt()
            say(("confirming the post of %s at %s"):format(w.pending.name, ns.money(w.pending.unit)))
        end
        return
    end
    S.refresh()
    local n = S.next
    if not n then
        local why = S.nothingWhy()
        return say(why ~= "" and ("nothing to post: " .. why) or "nothing to post: no unsold sniper buys in your bags")
    end
    if not n.price or not n.checkedAt or gt() - n.checkedAt > S.FRESH then
        if not n.checking then
            S.check(n)
        end
        return say("checking the price of " .. n.name .. "; press again")
    end
    local d = S.duration()
    local args
    if n.commodity then
        args = { n.loc, d, n.qty, n.price }
    else
        args = { n.loc, d, n.qty, nil, n.price * n.qty }
    end
    local fn = n.commodity and "PostCommodity" or "PostItem"
    if send(fn, unpack(args, 1, 5)) then
        pending = { kind = "post", at = gt(), name = n.name, id = n.id, key = n.key, qty = n.qty, unit = n.price,
            deposit = n.deposit, cost = math.floor(n.costPer * n.qty + 0.5), commodity = n.commodity, de = n.de,
            args = args }
        checked[checkKey(n)] = nil
        say(("posting %s%s at %s each (deposit %s)%s"):format(n.qty > 1 and (n.qty .. " x ") or "", n.name,
            ns.money(n.price), ns.money(n.deposit or 0), S.dumpText(n.dump)))
    end
end

function S.cancelPress()
    if not ready() then
        return
    end
    S.refresh()
    local c = S.cancel
    if not c then
        return say("nothing to cancel: none of your auctions is undercut by enough to repost")
    end
    if gt() - (c.checkedAt or 0) > S.FRESH then
        if not c.o.checking then
            S.checkOwned(c.o)
        end
        return say("checking " .. c.name .. " again; press once more")
    end
    if send("CancelAuction", c.auctionID) then
        pending = { kind = "cancel", at = gt(), name = c.name, auctionID = c.auctionID, post = c.post }
        cancelSent[c.auctionID] = c.post
        say(("cancelling %s (undercut to %s; repost gains %s)"):format(c.name, ns.money(c.lowest), ns.money(c.gain)))
    end
end

-- Events ----------------------------------------------------------------------------------------
-- AUCTION_HOUSE_AUCTION_CREATED: the post went up.
function S.onCreated(auctionID)
    local p = pending
    if not (p and p.kind == "post") then
        return
    end
    pending = nil
    ns.Ledger.posted({ id = p.id, key = p.key, name = p.name, qty = p.qty, unit = p.unit, deposit = p.deposit,
        cost = p.cost, auctionID = auctionID, commodity = p.commodity, de = p.de })
    S.stats.posted = S.stats.posted + 1
    dirty = true
    say(("posted %s at %s (deposit %s)"):format(p.name, ns.money(p.unit), ns.money(p.deposit or 0)))
    S.queryOwned()
end

-- AUCTION_HOUSE_POST_WARNING: the game wants the price confirmed; the next press does.
function S.onPostWarning()
    local p = pending
    if not (p and p.kind == "post") then
        return
    end
    pending = nil
    S.warned = { commodity = p.commodity, args = p.args, pending = p }
    say(("the game asks to confirm the price of %s (%s): press Post next again"):format(p.name, ns.money(p.unit)))
end

-- AUCTION_CANCELED
function S.onCanceled(auctionID)
    local p = pending
    if not (p and p.kind == "cancel") or (auctionID and auctionID ~= p.auctionID) then
        return
    end
    pending = nil
    cancelSent[p.auctionID] = nil
    ns.Ledger.endPost(p.post, "cancelled")
    owned[p.auctionID] = nil
    S.stats.cancelled = S.stats.cancelled + 1
    dirty = true
    say(("cancelled %s: it comes back by mail; Post next offers it again from your bags"):format(p.name))
    S.queryOwned()
end

-- AUCTION_HOUSE_SHOW_ERROR (Buy.lua gets it too; only one of them has a pending action)
function S.onError(err)
    local p = pending
    if not p then
        return
    end
    pending = nil
    local name = tostring(err)
    for k, v in pairs(Enum and Enum.AuctionHouseError or {}) do
        if v == err then
            name = k
        end
    end
    dirty = true
    say(("%s of %s failed (%s)"):format(p.kind, p.name, name))
end

function S.onShow()
    dirty = true
    S.queryOwned()
end

function S.onClose()
    pending, S.warned = nil, nil
    owned = {}
    S.onAH, S.byHand = nil, nil -- known again from the next list (cancelSent stays: settled then)
    dirty = true
end

function S.onBags()
    dirty = true
end

-- Post next's tooltip: each held item, why, and when its price is checked again.
function S.heldLines()
    local out, now = {}, gt()
    for _, h in ipairs(S.heldList or {}) do
        out[#out + 1] = ("%s%s: %s; checked again in %dm"):format(h.qty > 1 and (h.qty .. " x ") or "", h.name, h.why,
            math.max(1, math.ceil((h.untilT - now) / 60)))
    end
    for _, a in ipairs(S.away or {}) do
        out[#out + 1] = ("%s%s: not in your bags; expired ones come back by mail: take them from the mailbox"):format(
            a.qty > 1 and (a.qty .. " x ") or "", a.name)
    end
    return out
end

-- " (skipped 2 at 1g: dump)" when dumps were skipped.
function S.dumpText(dump)
    return dump and (" |cff888888(skipped %d at %s: dump)|r"):format(dump.n, ns.money(dump.lo)) or ""
end

-- Text for the ledger window's sell bar.
function S.postText()
    local n = S.next
    if not n then
        local why = S.nothingWhy()
        return why ~= "" and ("|cff888888nothing to post (%s)|r"):format(why) or "|cff888888nothing to post|r"
    end
    if not n.price then
        return ("%s: |cff888888checking the price|r"):format(n.name)
    end
    return ("%s%s at %s%s%s%s"):format(n.qty > 1 and (n.qty .. " x ") or "", n.name, ns.money(n.price),
        n.lowest and (n.own and " (your own is cheapest)" or (" (lowest %s)"):format(ns.money(n.lowest)))
            or " (none listed: market)", S.dumpText(n.dump),
        n.deWhy and (" |cff888888(bought to disenchant: %s)|r"):format(n.deWhy) or "")
end

function S.cancelText()
    local c = S.cancel
    if not c then
        local n = 0
        for _ in pairs(owned) do
            n = n + 1
        end
        return ("|cff888888nothing to cancel (%d post%s watched)|r"):format(n, n == 1 and "" or "s")
    end
    return ("%s: undercut to %s, repost %s gains %s%s"):format(c.name, ns.money(c.lowest), ns.money(c.price),
        ns.money(c.gain), S.dumpText(c.dump))
end

function S.owned()
    return owned
end

return S
