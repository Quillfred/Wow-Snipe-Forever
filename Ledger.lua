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
        add(s.key, "sold", s.qty)
    end
    for _, x in ipairs(l.expired) do
        add(x.key, "expired", x.qty)
    end
end
G.rebuild = rebuild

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
function G.bought(id, key, name, qty, cost, reason, at)
    local l = book()
    if not (l and type(name) == "string" and P.finite(qty) and qty > 0 and P.finite(cost)) then
        return
    end
    l.buys[#l.buys + 1] = { at = at or time(), id = id, key = key or id, name = name, qty = qty, cost = cost,
        reason = reason or "?", left = qty }
    G.changed()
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
        auctionID = p.auctionID, state = "live" }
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

-- A sale from an invoice: its net against the oldest unsold purchases of that name.
local function sold(l, name, qty, net, at)
    local need, cost, matched = qty, 0, 0
    for _, b in ipairs(l.buys) do
        if need == 0 then
            break
        end
        if b.name == name and b.left > 0 then
            local n = math.min(need, b.left)
            b.left, need = b.left - n, need - n
            cost, matched = cost + b.cost / b.qty * n, matched + n
        end
    end
    for _, b in ipairs(l.mats or {}) do -- then materials from disenchanting
        if need == 0 then
            break
        end
        if b.name == name and b.left > 0 then
            local n = math.min(need, b.left)
            b.left, need = b.left - n, need - n
            cost, matched = cost + b.cost / b.qty * n, matched + n
        end
    end
    l.sales[#l.sales + 1] = { at = at, name = name, key = keyOf(l, name), qty = qty, net = net,
        matched = matched, cost = matched > 0 and math.floor(cost + 0.5) or nil }
    G.endPost(G.livePost(nil, name), "sold", at)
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

local function expired(l, name, qty, at)
    l.expired[#l.expired + 1] = { at = at, name = name, key = keyOf(l, name), qty = qty }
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
        deCost = 0, otherN = 0, otherNet = 0, sales = 0, lost = 0, live = 0, liveValue = 0 }
    if not l then
        return list, t
    end
    now = now or time()
    local function item(name)
        local it = by[name]
        if not it then
            it = { name = name, bought = 0, spent = 0, sold = 0, net = 0, profit = 0, matched = 0, expired = 0,
                left = 0, stock = 0, de = 0, last = 0, lost = 0, live = 0 }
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
            it.de = it.de + b.de
            t.deN, t.deValue = t.deN + b.de, t.deValue + b.deValue
            t.deCost = t.deCost + math.floor(b.cost / b.qty * b.de + 0.5)
        end
    end
    for _, b in ipairs(l.mats or {}) do -- disenchanted materials: stock, not spending
        local it = item(b.name)
        it.id = it.id or b.id
        it.last = math.max(it.last, b.at)
        local stock = math.floor(b.cost / b.qty * b.left + 0.5)
        it.left, it.stock = it.left + b.left, it.stock + stock
        t.left, t.stock = t.left + b.left, t.stock + stock
    end
    for _, s in ipairs(l.sales) do
        local it = item(s.name)
        it.last = math.max(it.last, s.at)
        it.sold, it.net = it.sold + s.qty, it.net + s.net
        t.net, t.sales = t.net + s.net, t.sales + 1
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
        elseif p.state == "live" then
            local it = item(p.name)
            it.live = it.live + p.qty
            t.live, t.liveValue = t.live + p.qty, t.liveValue + p.unit * p.qty
        end
    end
    for _, it in ipairs(list) do
        local n = it.sold + it.expired
        it.rate = n >= G.MIN_OUTCOMES and (it.sold + 1) / (n + 2) or nil
    end
    return list, t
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
        return P.finite(e.cost) and P.finite(e.left) and e.left >= 0 and e.left <= e.qty
            and opt(e.de) and opt(e.deValue) and opt(e.deFails)
    end)
    l.mats = list(l.mats, function(e)
        return P.finite(e.id) and P.finite(e.cost) and e.cost >= 0 and P.finite(e.left) and e.left >= 0
            and e.left <= e.qty
    end)
    l.sales = list(l.sales, function(e)
        return P.finite(e.net) and P.finite(e.matched) and (e.cost == nil or P.finite(e.cost))
    end)
    l.expired = list(l.expired, function()
        return true
    end)
    l.posts = list(l.posts, function(e)
        return P.finite(e.unit) and P.finite(e.deposit) and e.deposit >= 0 and opt(e.cost)
            and G.POST_STATES[e.state] and (e.endAt == nil or P.finite(e.endAt))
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
    -- disenchanted with Disenchant next: their disenchant value then, against their cost
    local deN, deValue, deCost = 0, 0, 0
    for _, b in ipairs(l.buys) do
        if b.de then
            deN, deValue = deN + b.de, deValue + b.deValue
            deCost = deCost + math.floor(b.cost / b.qty * b.de + 0.5)
        end
    end
    if deN > 0 then
        out(("  disenchanted: %d items worth about %s in materials, cost %s: profit about %s"):format(deN,
            money(deValue), money(deCost), money(deValue - deCost)))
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
