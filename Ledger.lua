-- The ledger: what the sniper bought, and what came back in the mailbox (sales and expiries).
-- Profit is real: each sale's net (bid less the AH cut, from the mail's invoice) against what the
-- same item cost when the sniper bought it, oldest purchase first. Sold and expired units per
-- item version give a sell-through rate, which scales that version's sale speed (Value.of).
local _, ns = ...
local P = ns.Pricing
local G = {}
ns.Ledger = G

G.KEEP_DAYS = 60 -- records older than this are dropped
G.MAIL_DAYS = 30 -- an auction mail's lifetime: a mail's send time is its expiry less this
G.SAME_MAIL = 120 -- seconds: the same mail read again gives (nearly) the same send time
G.MIN_OUTCOMES = 3 -- sold plus expired units before a sell-through rate is used

local outcome = {} -- price key -> { sold, expired } units, rebuilt from the saved records

local function book()
    return ns.realm and ns.realm.ledger
end

-- Something in the ledger changed: the ledger window shows it, if it is open.
function G.changed()
    if ns.Tooltip then
        ns.Tooltip.changed() -- its "Snipe:" lines
    end
    if ns.Sell then
        ns.Sell.changed() -- what's left to post
    end
    if ns.LedgerWindow then
        ns.LedgerWindow.changed()
    end
end

-- The name inside a link's brackets ("Bracers of the Bear"), as the invoice names the item.
local function linkName(link)
    return type(link) == "string" and link:match("|h%[(.-)%]|h") or nil
end
G.linkName = linkName

local function rebuild()
    outcome = {}
    local l = book()
    if not l then
        return
    end
    local function add(key, field, n)
        if key ~= nil then
            local o = outcome[key]
            if not o then
                o = { sold = 0, expired = 0 }
                outcome[key] = o
            end
            o[field] = o[field] + n
        end
    end
    for _, s in ipairs(l.sales) do
        if not s.vendor then -- sold to a vendor: not an AH outcome
            add(s.key, "sold", s.qty)
        end
    end
    for _, x in ipairs(l.expired) do
        add(x.key, "expired", x.qty)
    end
end
G.rebuild = rebuild

-- Take an item out of the ledger (shift-right-click on its row): every record of that name.
-- The last one taken out can be put back this session (/snipe ledger undo), each record where it
-- was, so buys still match sales oldest first.
G.LISTS = { "buys", "mats", "sales", "expired", "posts" }
local removed -- { name, [list] = { { index, record } } }
-- The units of a sale that were disenchanted materials: its deN; a sale from before 0.2.76 has
-- none: all it matched, when the sniper bought none of that item and some was disenchanted.
local function deUnits(s, bought, deGot)
    return s.deN or (s.cost and bought == 0 and deGot > 0 and s.matched) or 0
end
G.deUnits = deUnits

function G.remove(name)
    local l = book()
    if not (l and name) then
        return 0
    end
    -- materials of that name disenchanted from items still in the ledger stay: they are those
    -- items' rows (their Sales net and Profit); so does the part of a sale that was those materials
    local gear = {}
    for _, b in ipairs(l.buys) do
        if (b.de or 0) > 0 and b.name ~= name then
            gear[b.name] = true
        end
    end
    local budget, bought, deGot = 0, 0, 0 -- budget: units of those materials sold; that many units of its sales stay
    for _, r in ipairs(l.mats or {}) do
        if r.name == name then
            deGot = deGot + r.qty
            if gear[r.from] then
                budget = budget + r.qty - r.left
            end
        end
    end
    for _, b in ipairs(l.buys) do
        if b.name == name then
            bought = bought + b.qty
        end
    end
    local out, n = { name = name, trimmed = {} }, 0
    for _, k in ipairs(G.LISTS) do
        local keep, gone = {}, {}
        for i, r in ipairs(l[k] or {}) do
            if r.name ~= name or (k == "mats" and gear[r.from]) then
                keep[#keep + 1] = r
            elseif k == "sales" and budget > 0 and deUnits(r, bought, deGot) > 0 then
                local dn = deUnits(r, bought, deGot)
                local m = math.min(dn, budget)
                budget = budget - m
                if m < r.qty then -- only its own part comes out
                    local c = math.floor((r.deCost or r.cost or 0) * m / dn + 0.5)
                    keep[#keep + 1] = { at = r.at, name = r.name, key = r.key, qty = m,
                        net = math.floor(r.net * m / r.qty + 0.5), matched = m, cost = c,
                        deN = m, deCost = c, vendor = r.vendor }
                    out.trimmed[#out.trimmed + 1] = { #keep, r }
                    n = n + 1
                else
                    keep[#keep + 1] = r
                end
            else
                gone[#gone + 1] = { i, r }
            end
        end
        if #gone > 0 then
            l[k] = keep
            n = n + #gone
        elseif #out.trimmed > 0 and k == "sales" then
            l[k] = keep
        end
        out[k] = gone
    end
    if n > 0 then
        removed = out
        rebuild()
        G.changed()
    end
    return n
end

-- Put the last item taken out back; its name, or nil.
function G.undoRemove()
    local l, r = book(), removed
    if not (l and r) then
        return nil
    end
    for _, e in ipairs(r.trimmed) do -- the trimmed sales whole again, before the others go back
        l.sales[e[1]] = e[2]
    end
    for _, k in ipairs(G.LISTS) do
        for _, e in ipairs(r[k]) do -- by index, lowest first: each lands where it was
            l[k] = l[k] or {}
            table.insert(l[k], math.min(e[1], #l[k] + 1), e[2])
        end
    end
    removed = nil
    rebuild()
    G.changed()
    return r.name
end

-- Sold / expired units of this version, smoothed ((sold + 1) / (all + 2)), once there are
-- MIN_OUTCOMES; nil before that.
function G.sellThrough(key)
    local o = outcome[key]
    if not o or o.sold + o.expired < G.MIN_OUTCOMES then
        return nil
    end
    return (o.sold + 1) / (o.sold + o.expired + 2), o.sold, o.expired
end

function G.outcomes(key)
    return outcome[key]
end

-- The version a mailed item name belongs to: the newest purchase under that name.
local function keyOf(l, name)
    for i = #l.buys, 1, -1 do
        if l.buys[i].name == name then
            return l.buys[i].key
        end
    end
    for i = #(l.mats or {}), 1, -1 do
        if l.mats[i].name == name then
            return l.mats[i].key
        end
    end
    return nil
end

-- A purchase (Buy.lua): qty units of one version for `cost` copper in all.
-- ev: a resale's evidence when bought (Buy.lua), kept to learn how far its confidence held.
function G.bought(id, key, name, qty, cost, reason, at, ev)
    local l = book()
    if not (l and type(name) == "string" and P.finite(qty) and qty > 0 and P.finite(cost)) then
        return
    end
    l.buys[#l.buys + 1] = { at = at or time(), id = id, key = key or id, name = name, qty = qty, cost = cost,
        reason = reason or "?", left = qty, ev = G.validEvidence(ev) and ev or nil }
    G.changed()
end

-- Resale evidence (0.2.125): what a resale was bought on, and how it turned out.
--   conf: the model's confidence (Pricing.confidence) of selling at the market price in `days`;
--   market: that price; days: sellDays then; sold / watched: units seen sold and seconds watched
--   (7 days); rate / rate7: sale speed used / shown; soldN: own units seen sold (14 days);
--   ahead: units listed at or under its price besides it; sfx: a random-suffix version;
--   sit: hours its version's cheapest listing had sat; out: 1 sold at about the market price in
--   time, 0 not (nil: not known yet).
-- A hit: a unit sold for at least CONF_HIT of the market price (after the AH cut) within `days`
-- plus CONF_SLACK (mail, posting). Each outcome is added once to its confidence band's record
-- (realm.calib), which outlives the ledger's KEEP_DAYS: the model's later predictions in that band
-- move toward what happened (Pricing.confLearned).
G.CONF_HIT = 0.9
G.CONF_SLACK = 86400
local EV_NUM = { "sold", "watched", "rate", "rate7", "soldN", "ahead", "sit" }
function G.validEvidence(ev)
    if type(ev) ~= "table" or not (P.finite(ev.conf) and ev.conf >= 0 and ev.conf <= 1 and P.finite(ev.market)
        and ev.market > 0 and P.finite(ev.days) and ev.days > 0) then
        return false
    end
    if not (ev.out == nil or ev.out == 0 or ev.out == 1) or not (ev.sfx == nil or ev.sfx == true) then
        return false
    end
    for _, k in ipairs(EV_NUM) do
        if ev[k] ~= nil and not (P.finite(ev[k]) and ev[k] >= 0) then
            return false
        end
    end
    return true
end

-- /snipe report: each confidence band's record of past resales, and how it moves the model.
function G.confReport(out)
    G.settleEvidence()
    local cb = ns.realm and ns.realm.calib
    local open = 0
    for _, b in ipairs(book() and book().buys or {}) do
        if b.ev and b.ev.out == nil then
            open = open + 1
        end
    end
    local lines, lo = {}, 0
    for i = 1, #P.CONF_BANDS + 1 do
        local hi = P.CONF_BANDS[i] or 1
        local rec = cb and cb[i]
        if rec and rec.n > 0 then
            local mid = rec.pred / rec.n
            lines[#lines + 1] = ("    %d-%d%%: %d resales, %d sold at ~market in time (%.0f%%, the model said %.0f%%): now shown as %.0f%%")
                :format(lo * 100, hi * 100, rec.n, rec.hits, 100 * rec.hits / rec.n, 100 * mid, 100 * P.confLearned(mid, rec))
        end
        lo = hi
    end
    out(("  resale confidence, learned from past resales (%d still within their window):"):format(open))
    if #lines == 0 then
        out("    nothing settled yet: shown as the model gives it")
    end
    for _, l in ipairs(lines) do
        out(l)
    end
end

-- The learned confidence for a model confidence c (nil stays nil).
function G.confLearned(c)
    local cb = ns.realm and ns.realm.calib
    return c and P.confLearned(c, cb and cb[P.confBand(c)]) or c
end

local function settleEv(b, hit)
    local ev = b.ev
    if not ev or ev.out ~= nil then
        return
    end
    ev.out = hit and 1 or 0
    local r = ns.realm
    if r then
        r.calib = r.calib or {}
        local i = P.confBand(ev.conf)
        local rec = r.calib[i] or { n = 0, hits = 0, pred = 0 }
        r.calib[i] = rec
        rec.n, rec.hits, rec.pred = rec.n + 1, rec.hits + (hit and 1 or 0), rec.pred + ev.conf
    end
end

local function horizon(b)
    return b.at + b.ev.days * 86400 + G.CONF_SLACK
end

-- Resales whose window ran out without a sale at about their price: misses.
function G.settleEvidence(now)
    local l = book()
    now = now or time()
    for _, b in ipairs(l and l.buys or {}) do
        if b.ev and now > horizon(b) then -- (settleEv skips one already settled)
            settleEv(b, false)
        end
    end
end

-- Materials from a disenchant (Disenchant next): stock of their own, not a purchase (nothing more
-- was spent), holding the disenchanted item's cost split over them by value, so Post next offers
-- them and their sales are matched to that cost. batch = { from, cost, recs } (one disenchant).
function G.deMat(batch, id, name, qty, at)
    local l = book()
    if not (l and type(name) == "string" and P.finite(qty) and qty > 0) then
        return nil
    end
    l.mats = l.mats or {}
    local rec
    for _, r in ipairs(batch.recs) do
        if r.id == id then
            rec = r
        end
    end
    if rec then
        rec.qty, rec.left = rec.qty + qty, rec.left + qty
    else
        rec = { at = at or time(), id = id, key = id, name = name, qty = qty, left = qty, cost = 0, from = batch.from }
        l.mats[#l.mats + 1] = rec
        batch.recs[#batch.recs + 1] = rec
    end
    -- the cost split by each material's value (by units when any value is unknown); the shares
    -- add up to the item's cost exactly
    local day, w, tw, known = ns.Data.today(), {}, 0, true
    for i, r in ipairs(batch.recs) do
        local v = ns.Value.matPrice(r.id, day)
        known = known and v ~= nil and v > 0
        w[i] = v or 0
    end
    for i, r in ipairs(batch.recs) do
        w[i] = (known and w[i] or 1) * r.qty
        tw = tw + w[i]
    end
    local left = batch.cost
    for i, r in ipairs(batch.recs) do
        r.cost = i == #batch.recs and left or math.floor(batch.cost * w[i] / tw + 0.5)
        left = left - r.cost
    end
    G.changed()
    return rec
end

-- An "Auction won" invoice: a recorded purchase's mail, or proof that an unanswered press bought.
function G.wonMail(l, name, bid, sent)
    for _, b in ipairs(l.buys) do
        if not b.mailed and b.name == name and b.cost == bid and math.abs(b.at - sent) <= 300 then
            b.mailed = true
            return
        end
    end
    if ns.Buy.onWonMail(name, bid, sent) then
        local b = l.buys[#l.buys]
        if b then
            b.mailed = true
        end
    end
end

-- Posts (Sell.lua): { at, id, key, name, qty, unit, deposit, cost, auctionID, state, endAt }.
-- state: live, sold, expired, cancelled. A sale returns the deposit; an expiry or a cancel loses it.
G.POST_STATES = { live = true, sold = true, expired = true, cancelled = true }

function G.posted(p)
    local l = book()
    if not (l and type(p.name) == "string" and P.finite(p.qty) and p.qty > 0 and P.finite(p.unit)) then
        return nil
    end
    local rec = { at = p.at or time(), id = p.id, key = p.key or p.id, name = p.name, qty = p.qty, unit = p.unit,
        deposit = P.finite(p.deposit) and p.deposit or 0, cost = P.finite(p.cost) and p.cost or nil,
        auctionID = p.auctionID, state = "live", de = p.de and true or nil }
    if type(p.commodity) == "boolean" then
        rec.commodity = p.commodity -- false kept: a post that sells whole
    end
    l.posts = l.posts or {}
    l.posts[#l.posts + 1] = rec
    G.changed()
    return rec
end

-- The live post of this auction, or else the oldest live one of that name.
function G.livePost(auctionID, name)
    local l = book()
    if not l then
        return nil
    end
    for _, p in ipairs(l.posts or {}) do
        if p.state == "live" and ((auctionID and p.auctionID == auctionID) or (not auctionID and p.name == name)) then
            return p
        end
    end
    return nil
end

function G.endPost(p, state, at)
    if p and p.state == "live" then
        p.state, p.endAt = state, at or time()
        G.changed()
    end
end

-- The live post of that name the game said sold before its mail was read (G.onSold).
local function waitingPost(l, name)
    for _, p in ipairs(l.posts or {}) do
        if p.waiting and p.name == name then
            return p
        end
    end
    return nil
end

-- A sale (an invoice, or a vendor sale): its net against the oldest unsold purchases of that
-- name. Returns the sale and the records it took units from ({ rec, n }: a buyback gives them back).
local function sold(l, name, qty, net, at, vendor)
    local need, cost, matched, parts = qty, 0, 0, {}
    for _, b in ipairs(l.buys) do
        if need == 0 then
            break
        end
        if b.name == name and b.left > 0 then
            local n = math.min(need, b.left)
            b.left, need = b.left - n, need - n
            cost, matched = cost + b.cost / b.qty * n, matched + n
            parts[#parts + 1] = { b, n }
            if b.ev and b.ev.out == nil then -- a resale's first sale settles how it went
                settleEv(b, not vendor and at <= horizon(b)
                    and net / qty >= math.floor(G.CONF_HIT * b.ev.market * (1 - P.AH_CUT)))
            end
        end
    end
    local deN, deCost = 0, 0
    for _, b in ipairs(l.mats or {}) do -- then materials from disenchanting
        if need == 0 then
            break
        end
        if b.name == name and b.left > 0 then
            local n = math.min(need, b.left)
            b.left, need = b.left - n, need - n
            deCost, deN = deCost + b.cost / b.qty * n, deN + n
            parts[#parts + 1] = { b, n }
        end
    end
    -- deN / deCost: the part of the sale that was disenchanted materials (the ledger's DE results)
    cost, matched = cost + deCost, matched + deN
    -- The ledger is for snipes: only the units the sniper bought (or disenchanted from them) are
    -- recorded, with their share of the net; units from elsewhere (looted, crafted) are left out.
    local s
    if matched > 0 then
        s = { at = at, name = name, key = keyOf(l, name), qty = matched,
            net = matched < qty and math.floor(net * matched / qty + 0.5) or net,
            matched = matched, cost = math.floor(cost + 0.5),
            deN = deN > 0 and deN or nil, deCost = deN > 0 and math.floor(deCost + 0.5) or nil,
            vendor = vendor and true or nil }
        l.sales[#l.sales + 1] = s
    end
    if not vendor then
        local w = waitingPost(l, name)
        if w then
            -- its mail, now read: the sale itself replaces the estimate, unit by unit (a commodity
            -- post can sell in parts, a mail each)
            local need = qty
            while w and need > 0 do
                local n = w.waitQty or w.qty
                if n > need then
                    w.waitQty, need = n - need, 0
                else
                    w.waiting, w.waitQty, need = nil, nil, need - n
                    w = waitingPost(l, name)
                end
            end
        else
            G.endPost(G.livePost(nil, name), "sold", at)
        end
    end
    return s, parts
end
G.sold = sold

-- "A buyer has been found for your auction of X" (ERR_AUCTION_SOLD_S): that post sold, and until
-- its mail is read its gold counts as its price less the AH cut (waiting). Only a post that sells
-- whole: gear, or a single unit (a commodity post can sell in parts; its mail counts it).
G.SOLD_GAP = 300 -- seconds: a sale its mail already counted is not counted again
function G.onSold(msg)
    local l = book()
    local pat = l and type(msg) == "string" and G.subjectPattern(ERR_AUCTION_SOLD_S)
    local name = pat and msg:match(pat)
    if not name then
        return
    end
    name = linkName(name) or name
    local now = time()
    for _, p in ipairs(l.posts or {}) do
        if p.name == name and p.state == "sold" and p.endAt and math.abs(now - p.endAt) <= G.SOLD_GAP then
            return -- its mail came first and counted it
        end
    end
    for _, p in ipairs(l.posts or {}) do
        if p.state == "live" and p.name == name then
            if p.commodity == false or p.qty == 1 then
                p.state, p.endAt, p.waiting = "sold", now, true
                G.changed()
            end
            return
        end
    end
end

-- A sold auction in your list of auctions (the Auctions tab: OWNED_AUCTIONS_UPDATED), its gold
-- not delivered yet: the game says how many units sold and for how much, so it counts in the mail
-- (and Profit) until its mail is read, also for posts of several units and sales while offline.
-- Only for an item the ledger holds; once per sold entry. A part of a post: split off it.
-- soldKey: the entry's auction, units and which of the same it is (a commodity post that sells
-- in parts lists each part under the post's auction ID).
function G.ownedSold(soldKey, auctionID, name, qty, unit, id)
    local l = book()
    if not (l and soldKey and auctionID and type(name) == "string" and P.finite(qty) and qty > 0 and P.finite(unit)
        and unit >= 0) then
        return nil
    end
    for _, p in ipairs(l.posts or {}) do
        if p.soldKey == soldKey or (not p.soldKey and p.soldAuctionID == auctionID and p.qty == qty) then
            -- counted already; one from 0.2.93 takes its key and its price per unit (0.2.93 took a
            -- commodity's price for the whole entry as its unit price)
            if p.waiting and (p.unit ~= unit or not p.soldKey) then
                p.soldKey, p.unit = soldKey, unit
                G.changed()
            end
            p.soldKey = soldKey
            return nil
        end
        if p.auctionID == auctionID and p.state ~= "live" and not p.soldAuctionID then
            return nil -- the game's sold message counted it
        end
    end
    local post = G.livePost(auctionID) or G.livePost(nil, name)
    if not (post or keyOf(l, name)) then
        return nil -- not the sniper's
    end
    local now = time()
    local rec
    if post and qty >= post.qty then
        rec = post
        rec.state, rec.endAt, rec.waiting, rec.soldAuctionID, rec.soldKey = "sold", now, true, auctionID, soldKey
    else
        local share = post and post.cost and math.floor(post.cost * qty / post.qty + 0.5) or nil
        if post then
            post.qty, post.cost = post.qty - qty, post.cost and post.cost - share
        end
        rec = { at = now, id = post and post.id or id, key = post and post.key or keyOf(l, name) or id, name = name,
            qty = qty, unit = unit, deposit = 0, cost = share, state = "sold", endAt = now, waiting = true,
            soldAuctionID = auctionID, soldKey = soldKey, commodity = post and post.commodity, de = post and post.de }
        l.posts = l.posts or {}
        l.posts[#l.posts + 1] = rec
    end
    G.changed()
    return rec
end

-- Vendor sales: an item the ledger holds, sold at a merchant. Read from events only (no hooks:
-- a hook on a Blizzard function taints the code that runs after it, and the gamepad UI then
-- calls a protected function from there and is blocked). A sale puts the item on the merchant's
-- buyback list (MERCHANT_UPDATE) and raises your money by exactly its price (PLAYER_MONEY); a
-- buyback takes it off and lowers your money by that price. Both halves within VENDOR_SECS, in
-- either order, or nothing is counted.
G.VENDOR_SECS = 5
local vendorSales = {} -- this session's vendor sales: { sale, parts } (a buyback undoes one)
local money, atMerchant, shelf = nil, false, nil
local pend = { money = {}, added = {}, removed = {} }
G.vendorSales = vendorSales

local function inStock(l, name)
    for _, list in ipairs({ l.buys, l.mats or {} }) do
        for _, b in ipairs(list) do
            if b.name == name and b.left > 0 then
                return true
            end
        end
    end
    return false
end

-- The merchant's buyback list: { name (from the link: suffix included), price (the stack), qty }.
local function readShelf()
    local out = {}
    for i = 1, GetNumBuybackItems and GetNumBuybackItems() or 0 do
        local name, _, price, qty = GetBuybackItemInfo(i)
        if type(name) == "string" and P.finite(price) and price > 0 then
            local link = GetBuybackItemLink and GetBuybackItemLink(i)
            out[#out + 1] = { name = linkName(link) or name, price = price,
                qty = P.finite(qty) and qty > 0 and qty or 1, id = type(link) == "string" and tonumber(link:match("item:(%d+)")) }
        end
    end
    return out
end

local function shelfKey(e)
    return e.name .. "|" .. e.price .. "|" .. e.qty
end

-- What went onto the list and what came off it (as multisets: the list shifts as it fills).
local function shelfDiff(old, new)
    local count = {}
    for _, e in ipairs(old) do
        count[shelfKey(e)] = (count[shelfKey(e)] or 0) + 1
    end
    local added, removed = {}, {}
    for _, e in ipairs(new) do
        local k = shelfKey(e)
        if (count[k] or 0) > 0 then
            count[k] = count[k] - 1
        else
            added[#added + 1] = e
        end
    end
    for _, e in ipairs(old) do
        local k = shelfKey(e)
        if (count[k] or 0) > 0 then
            count[k] = count[k] - 1
            removed[#removed + 1] = e
        end
    end
    return added, removed
end

-- The money change of the same amount (sign: +1 a sale, -1 a buyback), taken; or nil.
local function takeMoney(amount)
    for i, m in ipairs(pend.money) do
        if m.d == amount then
            table.remove(pend.money, i)
            return m
        end
    end
    return nil
end

function G.vendorSync()
    local l = book()
    if not (l and GetMoney) then
        return
    end
    local now, m = GetTime(), GetMoney()
    if money and m ~= money then
        pend.money[#pend.money + 1] = { d = m - money, t = now }
    end
    money = m
    if atMerchant then
        local cur = readShelf()
        if shelf then
            local added, removed = shelfDiff(shelf, cur)
            for _, e in ipairs(added) do
                e.t = now
                pend.added[#pend.added + 1] = e
            end
            for _, e in ipairs(removed) do
                e.t = now
                pend.removed[#pend.removed + 1] = e
            end
        end
        shelf = cur
    end
    for _, list in pairs(pend) do -- a half with no other half in time: not a sale
        for i = #list, 1, -1 do
            if now - list[i].t > G.VENDOR_SECS then
                table.remove(list, i)
            end
        end
    end
    local changed = false
    for i = #pend.added, 1, -1 do
        local e = pend.added[i]
        if takeMoney(e.price) then
            table.remove(pend.added, i)
            if e.id and e.price % e.qty == 0 then -- what the merchant really paid each (any item)
                ns.notePaid(e.id, e.price / e.qty)
            end
            if inStock(l, e.name) then
                local s, parts = sold(l, e.name, e.qty, e.price, time(), true)
                if s then
                    vendorSales[#vendorSales + 1] = { sale = s, parts = parts, price = e.price }
                    changed = true
                end
            end
        end
    end
    for i = #pend.removed, 1, -1 do
        local e = pend.removed[i]
        if takeMoney(-e.price) then
            table.remove(pend.removed, i)
            for j = #vendorSales, 1, -1 do -- the latest vendor sale of it comes back
                local v = vendorSales[j]
                if v.sale.name == e.name and v.price == e.price then
                    table.remove(vendorSales, j)
                    for k = #l.sales, 1, -1 do
                        if l.sales[k] == v.sale then
                            table.remove(l.sales, k)
                            break
                        end
                    end
                    for _, part in ipairs(v.parts) do
                        part[1].left = part[1].left + part[2]
                    end
                    changed = true
                    break
                end
            end
        end
    end
    if changed then
        G.changed()
    end
end

function G.onMerchant(open)
    if open then
        atMerchant, shelf = true, readShelf()
        money = GetMoney and GetMoney()
    else
        G.vendorSync()
        atMerchant, shelf = false, nil
    end
end

-- What merchants really paid, from the ledger's vendor sales (the newest of each item last).
function G.learnPaid()
    local l = book()
    if not l then
        return
    end
    local ids = {}
    for _, list in ipairs({ l.buys, l.mats or {} }) do
        for _, b in ipairs(list) do
            ids[b.name] = ids[b.name] or b.id
        end
    end
    for _, x in ipairs(l.sales) do
        local id = x.vendor and ids[x.name]
        if id then -- (the ledger's load check makes qty and net valid; notePaid takes whole coppers only)
            ns.notePaid(id, x.net / x.qty)
        end
    end
end

function G.vendorInit()
    money = GetMoney and GetMoney()
end

-- "Auction cancelled" mail: the oldest live post of that name posted before the mail was sent
-- ends cancelled (if a cancel answer was missed; a repost of the item since is left alone).
-- A "cancelled" mail. The cancel may already be counted (at the press, or when the
-- auction left your list): that post takes the mail. Else the oldest live post sent before it ends.
G.CANCEL_MAIL = 600 -- seconds between a counted cancel and its mail
local function cancelled(l, name, at)
    local live
    for _, p in ipairs(l.posts or {}) do
        if p.name == name and not p.mailed then
            if p.state == "cancelled" and p.endAt and math.abs(p.endAt - at) <= G.CANCEL_MAIL then
                p.mailed = true
                return
            end
            if not live and p.state == "live" and p.at <= at then
                live = p
            end
        end
    end
    if live then
        live.mailed = true
        G.endPost(live, "cancelled", at)
    end
end

-- An expiry mail: only for an item the sniper bought (or disenchanted from one); the ledger is
-- for snipes, so your own posts of anything else are left out (0.2.129).
local function expired(l, name, qty, at)
    local key = keyOf(l, name)
    if key == nil then
        return
    end
    l.expired[#l.expired + 1] = { at = at, name = name, key = key, qty = qty }
    G.endPost(G.livePost(nil, name), "expired", at)
end

-- "Auction expired: %s" as a pattern capturing the item name.
local function subjectPattern(fmt)
    if type(fmt) ~= "string" or not fmt:find("%%s") then
        return nil
    end
    local p = fmt:gsub("[%%%^%$%(%)%.%[%]%*%+%-%?]", "%%%0"):gsub("%%%%s", "(.+)")
    return "^" .. p .. "$"
end
G.subjectPattern = subjectPattern

-- This mail was counted before: one record per mail, matched by what it says and its send time
-- (each saved mail matches at most one mail per reading, so two equal sales are both counted).
local function seenBefore(l, sig, sent, used)
    local list = l.seen[sig]
    if list then
        for i, t in ipairs(list) do
            if not used[list] or not used[list][i] then
                if math.abs(t - sent) <= G.SAME_MAIL then
                    used[list] = used[list] or {}
                    used[list][i] = true
                    return true
                end
            end
        end
    else
        list = {}
        l.seen[sig] = list
    end
    list[#list + 1] = sent
    used[list] = used[list] or {}
    used[list][#list] = true
    return false
end

G.stats = { reads = 0, mails = 0, sales = 0, expiries = 0, noInvoice = 0, ms = 0 }

-- MAIL_INBOX_UPDATE: count the sales and expiries not counted yet.
function G.readInbox()
    local l = book()
    if not (l and GetInboxNumItems and GetInboxHeaderInfo) then
        return
    end
    local t0 = debugprofilestop and debugprofilestop() or 0
    local n = GetInboxNumItems()
    local now = time()
    local used, changed, noInvoice = {}, false, 0
    local expiredPat = subjectPattern(AUCTION_EXPIRED_MAIL_SUBJECT)
    local soldPat = subjectPattern(AUCTION_SOLD_MAIL_SUBJECT)
    local removedPat = subjectPattern(AUCTION_REMOVED_MAIL_SUBJECT)
    G.stats.reads, G.stats.mails = G.stats.reads + 1, n
    for i = 1, n do
        local _, _, _, subject, _, _, daysLeft, itemCount = GetInboxHeaderInfo(i)
        if P.finite(daysLeft) then
            local sent = math.floor(now + (daysLeft - G.MAIL_DAYS) * 86400)
            local kind, name, _, bid, _, _, consignment, _, _, _, count
            if GetInboxInvoiceInfo then
                kind, name, _, bid, _, _, consignment, _, _, _, count = GetInboxInvoiceInfo(i)
            end
            if kind == "seller" and type(name) == "string" and P.finite(bid) then
                count = P.finite(count) and count > 0 and count or 1
                local net = bid - (P.finite(consignment) and consignment or 0)
                if not seenBefore(l, "s|" .. name .. "|" .. bid .. "|" .. count, sent, used) then
                    sold(l, name, count, net, sent)
                    G.stats.sales, changed = G.stats.sales + 1, true
                end
            elseif kind == "buyer" and type(name) == "string" and P.finite(bid) then
                count = P.finite(count) and count > 0 and count or 1
                if not seenBefore(l, "b|" .. name .. "|" .. bid .. "|" .. count, sent, used) then
                    G.wonMail(l, name, bid, sent)
                end
            elseif kind == nil and type(subject) == "string" and soldPat and subject:match(soldPat) then
                noInvoice = noInvoice + 1 -- its invoice is not loaded yet: counted on a later reading
            elseif type(subject) == "string" and expiredPat and subject:match(expiredPat) then
                local subjName = subject:match(expiredPat)
                -- the item's own name (with its suffix) from the attachment, when it is still there
                local qty, iname = 0, nil
                for j = 1, (P.finite(itemCount) and itemCount > 0) and (ATTACHMENTS_MAX_RECEIVE or 16) or 0 do
                    local nm, _, _, c = GetInboxItem(i, j)
                    if nm then
                        qty = qty + (P.finite(c) and c or 1)
                        iname = iname or linkName(GetInboxItemLink and GetInboxItemLink(i, j)) or nm
                    end
                end
                local name = iname or subjName:gsub(" %(%d+%)$", "")
                if not seenBefore(l, "x|" .. subjName, sent, used) then
                    expired(l, name, qty > 0 and qty or tonumber(subjName:match("%((%d+)%)$")) or 1, sent)
                    G.stats.expiries, changed = G.stats.expiries + 1, true
                end
            elseif type(subject) == "string" and removedPat and subject:match(removedPat) then
                local subjName = subject:match(removedPat)
                local iname
                for j = 1, (P.finite(itemCount) and itemCount > 0) and (ATTACHMENTS_MAX_RECEIVE or 16) or 0 do
                    iname = iname or linkName(GetInboxItemLink and GetInboxItemLink(i, j)) or GetInboxItem(i, j)
                end
                if not seenBefore(l, "c|" .. subjName, sent, used) then
                    cancelled(l, iname or subjName:gsub(" %(%d+%)$", ""), sent)
                    changed = true
                end
            end
        end
    end
    G.stats.noInvoice = noInvoice
    G.settleEvidence() -- (sales settled theirs as read; this settles resales whose window ran out)
    if changed then
        rebuild()
        G.changed()
    end
    G.stats.ms = (debugprofilestop and debugprofilestop() or 0) - t0
end

-- The ledger window's table: one entry per item name (invoices name items, suffix included), and
-- the totals. Profit is the sold units bought by the sniper, against what they cost.
function G.items(now)
    local l = book()
    local list, by = {}, {}
    local t = { spent = 0, units = 0, net = 0, profit = 0, week = 0, left = 0, stock = 0, deN = 0, deValue = 0,
        deCost = 0, otherN = 0, otherNet = 0, sales = 0, lost = 0, live = 0, liveValue = 0,
        matGot = 0, matSold = 0, matNet = 0, matProfit = 0, matLeft = 0, matStock = 0,
        vendorN = 0, vendorNet = 0, waitN = 0, waitNet = 0, waitProfit = 0 }
    if not l then
        return list, t
    end
    now = now or time()
    local function item(name)
        local it = by[name]
        if not it then
            it = { name = name, bought = 0, spent = 0, sold = 0, net = 0, profit = 0, matched = 0, expired = 0,
                left = 0, stock = 0, de = 0, last = 0, lost = 0, live = 0,
                deGot = 0, deCost = 0, deSold = 0, deNet = 0, deProfit = 0, deValue = 0, vendor = 0, vendorNet = 0,
                waitN = 0, waitNet = 0 }
            by[name] = it
            list[#list + 1] = it
        end
        return it
    end
    for _, b in ipairs(l.buys) do
        local it = item(b.name)
        it.id = it.id or b.id
        it.last = math.max(it.last, b.at)
        it.bought, it.spent, it.left = it.bought + b.qty, it.spent + b.cost, it.left + b.left
        local stock = math.floor(b.cost / b.qty * b.left + 0.5)
        it.stock = it.stock + stock
        t.spent, t.units, t.left, t.stock = t.spent + b.cost, t.units + b.qty, t.left + b.left, t.stock + stock
        if b.de then
            it.de, it.deValue = it.de + b.de, it.deValue + (b.deValue or 0)
            t.deN, t.deValue = t.deN + b.de, t.deValue + (b.deValue or 0) -- (a repair may not know it)
            t.deCost = t.deCost + math.floor(b.cost / b.qty * b.de + 0.5)
        end
    end
    -- disenchanted materials: stock, not spending. deGot / deCost: how many came from disenchanting,
    -- and the disenchanted items' cost they carry; froms: which items they came from
    for _, b in ipairs(l.mats or {}) do
        local it = item(b.name)
        it.id = it.id or b.id
        it.last = math.max(it.last, b.at)
        local stock = math.floor(b.cost / b.qty * b.left + 0.5)
        it.left, it.stock = it.left + b.left, it.stock + stock
        it.deGot, it.deCost = it.deGot + b.qty, it.deCost + b.cost
        if type(b.from) == "string" then
            it.froms = it.froms or {}
            it.froms[b.from] = (it.froms[b.from] or 0) + b.qty
        end
        t.left, t.stock = t.left + b.left, t.stock + stock
        t.matGot, t.matLeft, t.matStock = t.matGot + b.qty, t.matLeft + b.left, t.matStock + stock
    end
    for _, s in ipairs(l.sales) do
        local it = item(s.name)
        it.last = math.max(it.last, s.at)
        it.sold, it.net = it.sold + s.qty, it.net + s.net
        t.net, t.sales = t.net + s.net, t.sales + 1
        if s.vendor then
            it.vendor, it.vendorNet = it.vendor + s.qty, it.vendorNet + s.net
            t.vendorN, t.vendorNet = t.vendorN + s.qty, t.vendorNet + s.net
        end
        local share = 0
        if s.cost then
            share = math.floor(s.net * s.matched / s.qty + 0.5)
            local p = share - s.cost
            it.profit, it.matched, t.profit = it.profit + p, it.matched + s.matched, t.profit + p
            if now - s.at <= 7 * 86400 then
                t.week = t.week + p
            end
        end
        if s.matched < s.qty then
            t.otherN, t.otherNet = t.otherN + s.qty - s.matched, t.otherNet + s.net - share
        end
        -- the disenchanted materials' part
        local dn = deUnits(s, it.bought, it.deGot)
        if dn > 0 then
            local dShare = math.floor(s.net * dn / s.qty + 0.5)
            it.deSold, it.deNet = it.deSold + dn, it.deNet + dShare
            if s.vendor then
                it.deVendor = (it.deVendor or 0) + dn
            end
            it.deProfit = it.deProfit + dShare - (s.deCost or s.cost)
        end
    end
    for _, x in ipairs(l.expired) do
        local it = item(x.name)
        it.last = math.max(it.last, x.at)
        it.expired = it.expired + x.qty
    end
    -- deposits lost (expired or cancelled posts) count against the profit; live posts are listed
    for _, p in ipairs(l.posts or {}) do
        if p.state == "expired" or p.state == "cancelled" then
            local it = item(p.name)
            it.lost, it.profit, t.lost, t.profit = it.lost + p.deposit, it.profit - p.deposit, t.lost + p.deposit,
                t.profit - p.deposit
            if now - (p.endAt or p.at) <= 7 * 86400 then
                t.week = t.week - p.deposit
            end
        elseif p.state == "sold" and p.waiting then
            -- sold, its mail not read yet: its price less the AH cut, against its cost
            local it = item(p.name)
            local n = p.waitQty or p.qty -- units whose mail is not read yet
            local est = math.floor(p.unit * n * (1 - P.AH_CUT) + 0.5)
            -- sold: no longer unsold (the mail takes them off the buys once read)
            local off = math.min(n, it.left)
            if off > 0 then
                local c = math.min(it.stock, p.cost and math.floor(p.cost * off / p.qty + 0.5)
                    or math.floor(it.stock / it.left * off + 0.5))
                it.left, it.stock, t.left, t.stock = it.left - off, it.stock - c, t.left - off, t.stock - c
            end
            it.waitN, it.waitNet = it.waitN + n, it.waitNet + est
            t.waitN, t.waitNet = t.waitN + n, t.waitNet + est
            if p.cost then
                local gain = est - math.floor(p.cost * n / p.qty + 0.5)
                it.profit, t.profit, t.waitProfit = it.profit + gain, t.profit + gain, t.waitProfit + gain
                if now - (p.endAt or p.at) <= 7 * 86400 then
                    t.week = t.week + gain
                end
            end
        elseif p.state == "live" then
            local it = item(p.name)
            it.live = it.live + p.qty
            t.live, t.liveValue = t.live + p.qty, t.liveValue + p.unit * p.qty
        end
    end
    for _, it in ipairs(list) do
        local n = it.sold + it.expired
        it.rate = n >= G.MIN_OUTCOMES and (it.sold + 1) / (n + 2) or nil
        if it.deGot > 0 then
            -- a material only ever disenchanted: its row's profit (lost deposits included) is all
            -- disenchanting's; else only its disenchanted part
            t.matSold, t.matNet = t.matSold + it.deSold, t.matNet + it.deNet
            t.matProfit = t.matProfit + (it.bought == 0 and it.profit or it.deProfit)
        end
    end
    -- Each disenchanted item's materials: what came of them, shown on its row only (one place for
    -- each amount). Their sales count at their material's average from disenchanting, against the
    -- cost those units carry from this item, so the row's Sales net less its Spent is its profit
    -- once its materials have sold. The amounts move off the material's row (the Profit column
    -- still adds up to the total). deUsed / netMoved / matDone: units, net and profit moved.
    for _, r in ipairs(l.mats or {}) do
        local g, m = by[r.from], by[r.name]
        if g and g.de > 0 then
            local n = math.min(r.qty - r.left, m.deSold - (m.deUsed or 0))
            g.mats = g.mats or {}
            g.mats[#g.mats + 1] = { name = r.name, qty = r.qty, sold = r.qty - r.left }
            g.matGot, g.matSold = (g.matGot or 0) + r.qty, (g.matSold or 0) + n
            g.matLeft = (g.matLeft or 0) + r.left
            if n > 0 then
                -- the last share of a material takes what's left of its net, so the moved parts add up exactly
                m.deUsed = (m.deUsed or 0) + n
                local last = m.deUsed == m.deSold
                local net = last and m.deNet - (m.netMoved or 0) or math.floor(m.deNet / m.deSold * n + 0.5)
                local gain = net - math.floor(r.cost / r.qty * n + 0.5)
                m.netMoved, m.matDone = (m.netMoved or 0) + net, (m.matDone or 0) + gain
                g.matNet, g.matProfit = (g.matNet or 0) + net, (g.matProfit or 0) + gain
                g.profit = g.profit + gain
                m.profit = m.profit - gain
            end
        end
    end
    -- What each row shows of its own: a material's units and net sold, less what moved to the
    -- disenchanted items' rows; folded: a material with nothing of its own left to show (only in
    -- the Disenchanted tab); deMissing: disenchanted with no materials recorded (before 0.2.63,
    -- or its loot wasn't seen). ownVendor / ownAH: its own units sold to vendors / on the AH (the
    -- moved units take their share of the disenchanted part's vendor sales).
    for _, it in ipairs(list) do
        it.ownSold, it.ownNet = it.sold - (it.deUsed or 0), it.net - (it.netMoved or 0)
        it.shownNet = it.ownNet + it.waitNet + (it.matNet or 0) -- the Sales net column
        it.id = it.id or ns.itemIdByName(it.name) -- sold, never bought here: known by name only
        local used, dv = it.deUsed or 0, it.deVendor or 0
        local movedV = used > 0 and math.floor(dv * used / it.deSold + 0.5) or 0
        it.ownVendor = it.vendor - movedV
        it.ownAH = it.ownSold - it.ownVendor + it.waitN
        it.deMissing = it.de > 0 and (it.matGot or 0) == 0 or nil
        it.folded = it.deGot > 0 and it.bought == 0 and it.ownSold == 0 and it.waitN == 0 and it.left == 0
            and it.live == 0 and it.expired == 0 and it.lost == 0 or nil
    end
    return list, t
end

-- 0.2.129, once: Ironfeather Leggings (bought 2026-12-09 06:17) was disenchanted by hand before
-- hand casts were recorded, into 1 Nexus Crystal, which sold for 71g 25s (its mail is in `seen`).
-- Both go into the ledger as a recorded disenchant would have put them. Only that exact buy.
-- Disenchants cast by hand before 0.2.130 recorded them, found in saved data (each its exact buy,
-- the material it gave and that material's sale mail), repaired once each (Data.load).
G.HAND_DES = {
    { case = "ironfeather", buyId = 252486, buyAt = 1796797078, mat = 20725, matName = "Nexus Crystal", bid = 712500 },
    { case = "amysblanket", buyId = 13005, buyAt = 1796837243, mat = 11084, matName = "Large Glimmering Shard", bid = 13000 },
    -- no bid: its material is still unsold (in the bags), so it goes in unsold for Post next
    { case = "ironfeather2", buyId = 252486, buyAt = 1797019348, mat = 20725, matName = "Nexus Crystal" },
}
local function insertByTime(list, rec)
    local i = #list + 1
    while i > 1 and list[i - 1].at > rec.at do
        i = i - 1
    end
    table.insert(list, i, rec)
end
function G.repairHandDE(l, h)
    local buy
    for _, b in ipairs(l.buys) do
        if b.id == h.buyId and b.at == h.buyAt and b.qty == 1 and b.left == 1 and not b.de then
            buy = b
        end
    end
    if buy and not h.bid then
        buy.left, buy.de = 0, 1
        insertByTime(l.mats, { at = buy.at, id = h.mat, key = h.mat, name = h.matName, qty = 1, left = 1,
            cost = buy.cost, from = buy.name })
        return buy.name
    end
    local sent = buy and l.seen and l.seen[("s|%s|%d|1"):format(h.matName, h.bid)]
    sent = sent and sent[#sent]
    if not (sent and sent >= buy.at) then
        return false
    end
    local net = h.bid - math.floor(h.bid * P.AH_CUT + 0.5)
    buy.left, buy.de, buy.deValue = 0, 1, net
    insertByTime(l.mats, { at = buy.at, id = h.mat, key = h.mat, name = h.matName, qty = 1, left = 0, cost = buy.cost,
        from = buy.name })
    insertByTime(l.sales, { at = sent, name = h.matName, key = h.mat, qty = 1, net = net, matched = 1, cost = buy.cost,
        deN = 1, deCost = buy.cost })
    return buy.name -- (Core rebuilds the outcomes after loading)
end

-- Drop records older than KEEP_DAYS; check every saved record (Data.load calls this per realm).
function G.clean(l, now)
    if type(l) ~= "table" then
        l = {}
    end
    local cut = now - G.KEEP_DAYS * 86400
    local function list(t, ok)
        local out = {}
        if type(t) == "table" then
            for _, e in ipairs(t) do
                if type(e) == "table" and P.finite(e.at) and e.at >= cut and type(e.name) == "string"
                    and P.finite(e.qty) and e.qty > 0 and ok(e) then
                    out[#out + 1] = e
                end
            end
        end
        return out
    end
    local function opt(x)
        return x == nil or (P.finite(x) and x >= 0)
    end
    l.buys = list(l.buys, function(e)
        if e.ev ~= nil and not G.validEvidence(e.ev) then
            e.ev = nil -- the buy stays; only its evidence was bad
        end
        return P.finite(e.cost) and P.finite(e.left) and e.left >= 0 and e.left <= e.qty
            and opt(e.de) and opt(e.deValue) and opt(e.deFails)
    end)
    l.mats = list(l.mats, function(e)
        return P.finite(e.id) and P.finite(e.cost) and e.cost >= 0 and P.finite(e.left) and e.left >= 0
            and e.left <= e.qty
    end)
    l.sales = list(l.sales, function(e)
        return P.finite(e.net) and P.finite(e.matched) and (e.cost == nil or P.finite(e.cost))
            and opt(e.deN) and (e.deN or 0) <= e.matched and opt(e.deCost)
            and (e.vendor == nil or e.vendor == true)
    end)
    -- 0.2.124: sales are snipes only: units from elsewhere out of older records (their net share too)
    for i = #l.sales, 1, -1 do
        local e = l.sales[i]
        if e.matched <= 0 or not e.cost then
            table.remove(l.sales, i)
        elseif e.matched < e.qty then
            e.net, e.qty = math.floor(e.net * e.matched / e.qty + 0.5), e.matched
        end
    end
    -- expiries of items the sniper never bought (your own posts; recorded before 0.2.129) go
    local ours = {}
    for _, e in ipairs(l.buys) do
        ours[e.name] = true
    end
    for _, e in ipairs(l.mats) do
        ours[e.name] = true
    end
    l.expired = list(l.expired, function(e)
        return ours[e.name] == true
    end)
    l.posts = list(l.posts, function(e)
        return P.finite(e.unit) and P.finite(e.deposit) and e.deposit >= 0 and opt(e.cost)
            and G.POST_STATES[e.state] and (e.endAt == nil or P.finite(e.endAt))
            and (e.waiting == nil or (e.waiting == true and e.state == "sold"))
            and (e.waitQty == nil or (P.finite(e.waitQty) and e.waitQty > 0 and e.waiting == true))
            and (e.commodity == nil or type(e.commodity) == "boolean")
    end)
    local seen = {}
    if type(l.seen) == "table" then
        for sig, times in pairs(l.seen) do
            if type(sig) == "string" and type(times) == "table" then
                local keep = {}
                for _, t in ipairs(times) do
                    if P.finite(t) and t >= now - (G.MAIL_DAYS + 1) * 86400 then
                        keep[#keep + 1] = t
                    end
                end
                if #keep > 0 then
                    seen[sig] = keep
                end
            end
        end
    end
    l.seen = seen
    return l
end

-- /snipe ledger and the report: totals, the last 7 days, items, unsold stock, sell-through.
function G.report(out)
    local l = book()
    if not l then
        return out("ledger: no realm loaded")
    end
    local money = ns.money
    local spent, units = 0, 0
    for _, b in ipairs(l.buys) do
        spent, units = spent + b.cost, units + b.qty
    end
    local net, profit, matchedNet, otherNet, otherN = 0, 0, 0, 0, 0
    local byItem, byDay = {}, {}
    local today = math.floor(time() / 86400)
    local function day(at)
        local d = byDay[math.floor(at / 86400)]
        if not d then
            d = { spent = 0, net = 0, profit = 0, bought = 0, sold = 0 }
            byDay[math.floor(at / 86400)] = d
        end
        return d
    end
    for _, b in ipairs(l.buys) do
        local d = day(b.at)
        d.spent, d.bought = d.spent + b.cost, d.bought + b.qty
    end
    for _, s in ipairs(l.sales) do
        net = net + s.net
        local d = day(s.at)
        d.net, d.sold = d.net + s.net, d.sold + s.qty
        if s.cost then
            -- the matched share of the sale's net, against those units' cost
            local share = math.floor(s.net * s.matched / s.qty + 0.5)
            local p = share - s.cost
            profit, matchedNet = profit + p, matchedNet + share
            d.profit = d.profit + p
            local it = byItem[s.name]
            if not it then
                it = { profit = 0, n = 0 }
                byItem[s.name] = it
            end
            it.profit, it.n = it.profit + p, it.n + s.matched
        end
        if s.matched < s.qty then
            otherNet = otherNet + s.net - (s.cost and math.floor(s.net * s.matched / s.qty + 0.5) or 0)
            otherN = otherN + s.qty - s.matched
        end
    end
    out(("ledger (last %d days, from mailbox invoices; open the mailbox to update):"):format(G.KEEP_DAYS))
    out(("  bought %d units for %s; sold %d sales for %s net (after the AH cut)"):format(units, money(spent),
        #l.sales, money(net)))
    out(("  profit on sold sniper buys: %s (%s net against their cost)"):format(
        (profit < 0 and "-" or "") .. money(math.abs(profit)), money(matchedNet)))
    if otherN > 0 then
        out(("  sales not bought by the sniper: %d units, %s net"):format(otherN, money(otherNet)))
    end
    G.confReport(out)
    out("  last 7 days (UTC): bought / spent, sold / net, profit")
    for d = today, today - 6, -1 do
        local e = byDay[d]
        if e then
            out(("    %s: %d / %s, %d / %s, %s%s"):format(date("!%m-%d", d * 86400), e.bought, money(e.spent), e.sold,
                money(e.net), e.profit < 0 and "-" or "", money(math.abs(e.profit))))
        end
    end
    local items = {}
    for name, it in pairs(byItem) do
        items[#items + 1] = { name = name, profit = it.profit, n = it.n }
    end
    table.sort(items, function(a, b)
        return a.profit > b.profit
    end)
    if #items > 0 then
        local list = {}
        for i = 1, math.min(5, #items) do
            if items[i].profit >= 0 then
                list[#list + 1] = ("%s x%d %s"):format(items[i].name, items[i].n, money(items[i].profit))
            end
        end
        if #list > 0 then
            out("  best items: " .. table.concat(list, ", "))
        end
        list = {}
        for i = #items, math.max(1, #items - 2), -1 do
            if items[i].profit < 0 then
                list[#list + 1] = ("%s x%d -%s"):format(items[i].name, items[i].n, money(-items[i].profit))
            end
        end
        if #list > 0 then
            out("  losses: " .. table.concat(list, ", "))
        end
    end
    -- the window's totals: Profit with vendor sales, gold in the mail, disenchanting, lost deposits
    local _, t = G.items()
    local function signed(c)
        return (c < 0 and "-" or "+") .. money(math.abs(c))
    end
    out(("  Profit (as the ledger window): %s, with lost deposits %s"):format(signed(t.profit), money(t.lost)))
    if t.vendorN > 0 then
        out(("  sold to vendors: %d for %s (in the sales above)"):format(t.vendorN, money(t.vendorNet)))
    end
    if t.waitN > 0 then
        out(("  sold, gold in the mail (not read yet): %d, about %s after the AH cut: profit about %s"):format(t.waitN,
            money(t.waitNet), signed(t.waitProfit)))
    end
    -- disenchanted with Disenchant next: their cost, what their materials did
    if t.deN > 0 then
        out(("  disenchanted: %d items for %s (worth about %s in materials then): %d materials, %d sold for %s net, profit %s; %d unsold (%s at cost)")
            :format(t.deN, money(t.deCost), money(t.deValue), t.matGot, t.matSold, money(t.matNet), signed(t.matProfit),
                t.matLeft, money(t.matStock)))
    end
    -- unsold stock by deal type (vendor and disenchant buys do not come back by mail)
    local stock, oldest = {}, nil
    for _, b in ipairs(l.buys) do
        if b.left > 0 then
            local s = stock[b.reason] or { units = 0, cost = 0 }
            stock[b.reason] = s
            s.units, s.cost = s.units + b.left, s.cost + math.floor(b.cost / b.qty * b.left + 0.5)
            if b.reason == "market" and (not oldest or b.at < oldest) then
                oldest = b.at
            end
        end
    end
    local parts = {}
    for _, r in ipairs({ "market", "disenchant", "vendor" }) do
        if stock[r] then
            parts[#parts + 1] = ("%s %d units, %s"):format(r == "market" and "resale" or r, stock[r].units,
                money(stock[r].cost))
        end
    end
    if #parts > 0 then
        out("  not sold by mail yet (at cost): " .. table.concat(parts, "; ")
            .. (oldest and (", oldest resale buy %.1f days ago"):format((time() - oldest) / 86400) or ""))
        out("    (vendor buys, and disenchant buys not yet disenchanted with Disenchant next, stay here)")
    end
    -- sell-through, the versions with the most outcomes
    local st = {}
    for key, o in pairs(outcome) do
        st[#st + 1] = { key = key, o = o }
    end
    table.sort(st, function(a, b)
        return a.o.sold + a.o.expired > b.o.sold + b.o.expired
    end)
    if #st > 0 then
        local list = {}
        for i = 1, math.min(5, #st) do
            local r = G.sellThrough(st[i].key)
            list[#list + 1] = ("%s %d sold / %d expired%s"):format(tostring(st[i].key), st[i].o.sold,
                st[i].o.expired, r and (" (%.0f%%)"):format(r * 100) or "")
        end
        out("  sell-through (scales sale speed from " .. G.MIN_OUTCOMES .. " units): " .. table.concat(list, ", "))
    end
    local posts = { live = 0, sold = 0, expired = 0, cancelled = 0 }
    local lost = 0
    for _, p in ipairs(l.posts or {}) do
        posts[p.state] = posts[p.state] + 1
        if p.state == "expired" or p.state == "cancelled" then
            lost = lost + p.deposit
        end
    end
    if #(l.posts or {}) > 0 then
        out(("  posts with Post next: %d live, %d sold, %d expired, %d cancelled; deposits lost %s"):format(posts.live,
            posts.sold, posts.expired, posts.cancelled, money(lost)))
    end
    local s = G.stats
    out(("  mail reads this session: %d (last %.1f ms, %d mails), new sales %d, new expiries %d%s"):format(s.reads,
        s.ms, s.mails, s.sales, s.expiries,
        s.noInvoice > 0 and (", sold mails without an invoice yet " .. s.noInvoice) or ""))
end

return G
