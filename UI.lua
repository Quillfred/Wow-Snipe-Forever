-- A movable window: status, the deals with a Buy button each, Start/Stop, the min-profit slider and Report.
-- It never touches Blizzard's auction house frames (their buy buttons stay untainted).
local _, ns = ...
local U = {}
ns.UI = U

local K = ns.Skin
local ROWS = 8
local ROW_H = 26
local WIDTH = 760 -- the window (as wide as the ledger window under it); rows are WIDTH - 24 wide
-- 0.2.122: 72 high (was 62), room for a bar under the first tile's third line
U.TILES_TOP, U.TILES_H = -(32 + 1), 82 -- under the title bar (0.2.127: 82, room for a 4th line)
U.BAR_GAP = 3 -- 0.2.123: the countdown bar hangs this far under the third line, wherever the font puts it
U.HEAD_TOP = U.TILES_TOP - U.TILES_H - 22 -- the column titles, under the notice line
-- Deal columns: x offset in the row, width, justify (the icon sits at 4).
local COLS = {
    -- 0.2.119: the money columns moved left so Profit, Sells and Seen have clear gaps between them
    { key = "name", title = "Item", x = 30, w = 174, j = "LEFT" },
    { key = "type", title = "Type", x = 210, w = 68, j = "LEFT" },
    { key = "price", title = "Price", x = 282, w = 70, j = "RIGHT" },
    { key = "market", title = "Market", x = 356, w = 70, j = "RIGHT" },
    { key = "profit", title = "Profit", x = 430, w = 70, j = "RIGHT" },
    { key = "speed", title = "Sells", x = 506, w = 58, j = "RIGHT" }, -- room for "3838/3854" (disenchant room)
    { key = "seen", title = "Seen", x = 574, w = 110, j = "LEFT" }, -- a resale's evidence (U.seen); Buy at the right
}
U.COLS = COLS
U.ROUND_SLOW = 5 -- seconds a round runs before its tile says what it waits for
U.BUY_W, U.BUY_RIGHT = 44, 4 -- the Buy button: its width and its gap to the row's right edge
local frame, statusText, rows, startBtn, minSlider, minLabel, riskSlider, riskLabel, missedText, headName, tiles, noticeText, keyText
local offset = 0 -- deals scrolled past (mouse wheel over the list)
-- While the cursor is over a deal row (0.2.109): that row and the rows above it keep their deals,
-- so what you read is what you click. { n = rows held, deals = {...}, past = ids scrolled past,
-- bought = { [row] = the deal as shown when you bought it } }.
local held, leaveGen = nil, 0
U.MIN_STEP = 2500 -- the Min profit slider moves in 25s steps (0.2.129)
U.MIN_TOP = 50000 -- up to 5g (higher with /snipe set)
U.RISK_STEP = 5000 -- the DE risk slider (deWorstLoss) moves in 50s steps
U.RISK_TOP = 200000 -- up to 20g (higher with /snipe set)
U.SLIDER_W = 150 -- each slider control: its title and value above, the bar under them
U.HOVER_HOLD = 10 -- seconds other searches wait while the pointer is on a Buy button
U.STRATA = "HIGH" -- under dialogs (DIALOG: the game's popups, Disenchant next) and tooltips
local lastStatus = ""

-- Window positions live in the saved data (ns.db.windows), so they survive a /reload.
function U.place(f, name, point, relPoint, x, y)
    local w = ns.db.windows[name]
    f:ClearAllPoints()
    if w then
        f:SetPoint(w[1], UIParent, w[2], w[3], w[4])
    else
        f:SetPoint(point, UIParent, relPoint, x, y)
    end
end

function U.remember(f, name)
    f:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        local point, _, relPoint, x, y = self:GetPoint(1)
        if point then
            ns.db.windows[name] = { point, relPoint, x, y }
        end
    end)
end

local function make()
    frame = CreateFrame("Frame", "ForeverSniperFrame", UIParent)
    frame:SetSize(WIDTH, -U.HEAD_TOP + 22 + ROWS * ROW_H + 40 + 34 + 46)
    U.place(frame, "main", "CENTER", "CENTER", 300, 100)
    frame:SetFrameStrata(U.STRATA) -- above action bars, unit frames and meters (the ledger docks to it)
    frame:SetToplevel(true)
    frame:SetMovable(true)
    frame:EnableMouse(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", frame.StartMoving)
    U.remember(frame, "main")
    frame:SetClampedToScreen(true)
    K.panel(frame)
    frame.alarm = K.alarm(frame, U.ALARM_TEXT)
    K.titleBar(frame, "Forever Sniper")
    tinsert(UISpecialFrames, "ForeverSniperFrame")
    ns.Sounds.addBell(frame) -- left of the X: the deal sounds window
    frame:HookScript("OnHide", function() -- closed with the sniper window (its X, the AH closing)
        ns.Sounds.show(false)
    end)

    -- the status tiles: the next full scan (with its countdown bar), the deal round, the last full scan
    local _, t = K.tiles(frame, 3, U.TILES_H, U.TILES_TOP, WIDTH)
    tiles = t
    U.tileFrames = t
    for _, tile in ipairs(tiles) do -- a tile with more to say than fits: hover it (U.tiles' tip)
        tile:EnableMouse(true)
        tile:SetScript("OnEnter", function(self)
            if GameTooltip and self.tip then
                GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
                GameTooltip:SetText(self.tipTitle or "", 1, 1, 1)
                GameTooltip:AddLine(self.tip, nil, nil, nil, true)
                GameTooltip:Show()
            end
        end)
        tile:SetScript("OnLeave", function()
            if GameTooltip then
                GameTooltip:Hide()
            end
        end)
    end
    local track = K.fill(tiles[1], { 0.149, 0.165, 0.192, 1 }, "ARTWORK")
    track:SetPoint("TOPLEFT", tiles[1].sub, "BOTTOMLEFT", 0, -U.BAR_GAP)
    track:SetPoint("RIGHT", tiles[1], "RIGHT", -10, 0)
    track:SetHeight(3)
    tiles[1].track = track
    tiles[1].fill = K.fill(tiles[1], K.C.gold, "OVERLAY")
    tiles[1].fill:SetPoint("LEFT", track, "LEFT")
    tiles[1].fill:SetHeight(3)
    noticeText = K.text(frame, 12, K.C.amber)
    noticeText:SetPoint("TOPLEFT", 12, U.TILES_TOP - U.TILES_H - 5)
    noticeText:SetWidth(WIDTH - 24)

    -- column titles, then a thin rule
    local head = CreateFrame("Frame", nil, frame)
    head:SetSize(WIDTH - 24, 20)
    head:SetPoint("TOPLEFT", 12, U.HEAD_TOP)
    for _, c in ipairs(COLS) do
        local h = K.label(head, c.title, c.j)
        h:SetPoint("LEFT", c.x, 0)
        h:SetWidth(c.key == "name" and 300 or c.w)
        if c.key == "name" then
            headName = h
        end
    end
    K.edge(head, "BOTTOM")

    rows = {}
    for i = 1, ROWS do
        rows[i] = U.makeRow(i, i == 1 and head or rows[i - 1].frame)
        rows[i].frame:EnableMouseWheel(true)
        rows[i].frame:SetScript("OnMouseWheel", function(_, delta)
            U.scroll(delta)
        end)
    end
    frame:EnableMouseWheel(true)
    frame:SetScript("OnMouseWheel", function(_, delta)
        U.scroll(delta)
    end)
    missedText = K.text(frame, 12, K.C.red)
    missedText:SetPoint("TOPLEFT", rows[ROWS].frame, "BOTTOMLEFT", 0, -8)
    missedText:SetWidth(WIDTH - 24)
    statusText = K.text(frame, 12, K.C.text)
    statusText:SetPoint("TOPLEFT", missedText, "BOTTOMLEFT", 0, -4)
    statusText:SetWidth(WIDTH - 24)

    -- the key reminder: what buys the top deal
    local hint = CreateFrame("Frame", nil, frame)
    hint:SetPoint("BOTTOMLEFT", 12, 46 + 6)
    hint:SetPoint("BOTTOMRIGHT", -12, 46 + 6)
    hint:SetHeight(26)
    K.fill(hint, { 0.106, 0.118, 0.137, 1 }):SetAllPoints()
    local chip = CreateFrame("Frame", nil, hint)
    chip:SetHeight(16)
    chip:SetPoint("LEFT", 8, 0)
    chip.bg = K.fill(chip, K.C.gold)
    chip.bg:SetAllPoints()
    keyText = K.text(chip, 11, { 0.07, 0.08, 0.09 }, "CENTER")
    keyText:SetPoint("CENTER")
    hint.chip = chip
    local say = K.text(hint, 12, { 0.73, 0.75, 0.78 })
    say:SetPoint("LEFT", chip, "RIGHT", 8, 0)
    say:SetText("buys the top deal (or a deal's Buy button). Every purchase starts with your key press.")
    U.hint = hint

    -- the bottom bar: Start/Stop, the minimum profit, Report and Ledger
    local bottom = CreateFrame("Frame", nil, frame)
    bottom:SetPoint("BOTTOMLEFT", 1, 1)
    bottom:SetPoint("BOTTOMRIGHT", -1, 1)
    bottom:SetHeight(46)
    K.fill(bottom, K.C.bar):SetAllPoints()
    K.edge(bottom, "TOP")
    startBtn = K.button(bottom, "Stop", "danger", 80, 28, function()
        ns.setRunning(not ns.running)
    end)
    startBtn:SetPoint("LEFT", 11, 0)

    -- Two sliders between Stop and Commands, each a title and its value over a bar: the minimum
    -- resale profit (minProfit), and how much a disenchant buy may lose on its low roll
    -- (deWorstLoss). A move takes effect at once.
    local function control(anchor, gap, title, step, onChange)
        local box = CreateFrame("Frame", nil, bottom)
        box:SetSize(U.SLIDER_W, 34)
        box:SetPoint("LEFT", anchor, "RIGHT", gap, 0)
        local t = K.text(box, 12, K.C.muted)
        t:SetPoint("TOPLEFT", 0, 0)
        t:SetText(title)
        local label = K.text(box, 12, K.C.text, "RIGHT")
        label:SetPoint("TOPRIGHT", 0, 0)
        local sl = CreateFrame("Slider", nil, box)
        sl:SetOrientation("HORIZONTAL")
        sl:SetSize(U.SLIDER_W, 14)
        sl:SetPoint("BOTTOMLEFT", 0, 0)
        local track = K.fill(sl, { 0.149, 0.165, 0.192, 1 })
        track:SetPoint("LEFT", 0, 0)
        track:SetPoint("RIGHT", 0, 0)
        track:SetHeight(4)
        local thumb = sl:CreateTexture(nil, "OVERLAY")
        thumb:SetColorTexture(K.C.gold[1], K.C.gold[2], K.C.gold[3], 1)
        thumb:SetSize(8, 14)
        sl:SetThumbTexture(thumb)
        sl:SetValueStep(step)
        if sl.SetObeyStepOnDrag then
            sl:SetObeyStepOnDrag(true)
        end
        sl:EnableMouseWheel(true)
        sl:SetScript("OnMouseWheel", function(self, delta)
            self:SetValue(self:GetValue() + delta * step)
        end)
        sl:SetScript("OnEnter", function(self)
            if GameTooltip and self.tooltip then
                GameTooltip:SetOwner(self, "ANCHOR_TOP")
                GameTooltip:SetText(self.tooltip, 1, 1, 1, 1, true)
                GameTooltip:Show()
            end
        end)
        sl:SetScript("OnLeave", function()
            if GameTooltip then
                GameTooltip:Hide()
            end
        end)
        sl:SetScript("OnValueChanged", function(_, value)
            onChange(value)
        end)
        return sl, label, box
    end
    local minBox, riskBox
    minSlider, minLabel, minBox = control(startBtn, 14, "Min profit", U.MIN_STEP, function(v)
        U.setMinProfit(v)
    end)
    riskSlider, riskLabel, riskBox = control(minBox, 16, "DE risk", U.RISK_STEP, function(v)
        U.setWorstLoss(v)
    end)
    U.minSlider, U.riskSlider = minSlider, riskSlider
    U.syncSettings()

    -- each deal has its own Buy button; the key binding still buys the top deal
    local ledger = K.button(bottom, "Ledger", "primary", 84, 28, function()
        ns.LedgerWindow.toggle() -- docked under this one
    end)
    ledger:SetPoint("RIGHT", -11, 0)
    local report = K.button(bottom, "Report", "secondary", 84, 28, function()
        SlashCmdList.FOREVERSNIPER("report")
    end)
    report:SetPoint("RIGHT", ledger, "LEFT", -8, 0)
    local commands = K.button(bottom, "Commands", "secondary", 96, 28, function()
        ns.Commands.toggle()
    end)
    commands:SetPoint("RIGHT", report, "LEFT", -8, 0)
    U.commandsButton = commands
end

function U.frame()
    if not frame then
        make()
    end
    return frame
end

-- The slider moved: round to a step and apply (the same as /snipe set minProfit).
local syncing = false
function U.setMinProfit(value)
    if syncing then
        return
    end
    local s = ns.db.settings
    local v = math.floor((value or 0) / U.MIN_STEP + 0.5) * U.MIN_STEP
    if v ~= s.minProfit then
        local old = s.minProfit
        s.minProfit = v
        ns.settingChanged("minProfit", old)
    end
end

-- The DE risk slider moved: round to a step and apply (the same as /snipe set deWorstLoss).
function U.setWorstLoss(value)
    if syncing then
        return
    end
    local s = ns.db.settings
    local v = math.floor((value or 0) / U.RISK_STEP + 0.5) * U.RISK_STEP
    if v ~= s.deWorstLoss then
        local old = s.deWorstLoss
        s.deWorstLoss = v
        ns.settingChanged("deWorstLoss", old)
    end
end

-- Show the current settings on the sliders and their labels.
function U.syncSettings()
    if not minSlider then
        return
    end
    local s = ns.db.settings
    local v = s.minProfit
    syncing = true
    minSlider:SetMinMaxValues(0, math.max(U.MIN_TOP, v))
    minSlider:SetValue(v)
    riskSlider:SetMinMaxValues(0, math.max(U.RISK_TOP, s.deWorstLoss))
    riskSlider:SetValue(s.deWorstLoss)
    syncing = false
    minLabel:SetText(ns.coins(v))
    riskLabel:SetText(ns.coins(s.deWorstLoss))
    riskSlider.tooltip = "Disenchant buys: the most gold the low roll may lose (the fewest of the likeliest material, "
        .. "say 1 Nexus Crystal of 1-2). 0: every roll must pay. Takes effect at once"
    minSlider.tooltip = "Minimum resale profit, for every item. Gear and other one-per-press items: the cheapest copy alone, against the next listing"
end

function U.show(on)
    if not frame then
        make()
    end
    frame:SetShown(on)
    if not on then
        held = nil
    end
    U.refresh()
    if on and ns.db.ledgerOpen and not ns.LedgerWindow.isShown() then
        ns.LedgerWindow.show(true) -- it was open last time
    end
end

function U.isShown()
    return frame and frame:IsShown() or false
end

function U.toggle()
    U.show(not (frame and frame:IsShown()))
end

function U.statusText()
    return lastStatus or ""
end

function U.status(text)
    lastStatus = text or ""
    if statusText then
        statusText:SetText(ns.coinify(lastStatus))
    end
    if not (frame and frame:IsShown()) and text then
        ns.print(text)
    end
end

-- " (3 copies)": a gear deal's auctions under the limit; a press buys the first.
function U.copies(d)
    local n = d.auctions and #d.auctions or 0
    return (d.kind ~= "commodity" and n > 1) and (" |cffffd100(%d copies)|r"):format(n) or ""
end

-- The item as the game links it (quality colour, brackets): the deal's own auction (its suffix),
-- else the item's link, else its name.
function U.linkOf(d)
    local a = d.auctions and d.auctions[1]
    if a and a.link then
        return a.link
    end
    local _, link
    if d.id then
        _, link = (C_Item and C_Item.GetItemInfo or GetItemInfo)(d.id)
    end
    return link or ("|cffffffff[" .. (d.name or ("item " .. d.id)) .. "]|r")
end

local TYPES = { market = "|cff66bbffResale|r", disenchant = "|cffc080ffDisench.|r", vendor = "|cffd8d8a0Vendor|r",
    test = "|cff888888Test|r" }

-- A short time: "45m", "3h".
local function span(h)
    return h < 1 and ("%dm"):format(math.floor(h * 60)) or ("%.0fh"):format(h)
end

-- How long a resale's listing has gone unbought, and the sales its version should have made
-- meanwhile (at the speed its sitting time goes by): hours, expected sales; nil when not known.
function U.listedFor(d)
    if not d.listedSince then
        return nil
    end
    local h = (time() - d.listedSince) / 3600
    return h, (d.rateFast or d.rate7 or d.rate or 0) * h / 24
end

-- A resale's evidence for its row: "9 sold · 3h, ~2 due" (units of its own version seen sold in
-- 14 days; how long its listing has sat; sales expected in that time). Amber once one was due.
-- With a confidence (0.2.125) it leads, coloured: "82% · 9 sold", or "82% · 3h, ~2 due" once
-- listed a while (the sold count is then in the tooltip).
function U.confColor(c)
    return c >= 0.7 and "|cff40ff40" or c >= 0.4 and "|cffffd100" or "|cffff6060"
end
function U.confText(c)
    return U.confColor(c) .. ("%d%%"):format(math.floor(c * 100 + 0.5)) .. "|r"
end
function U.seen(d)
    if d.reason ~= "market" then
        return ""
    end
    local h, due = U.listedFor(d)
    local t = ("%d sold"):format(d.soldN or 0)
    if h then
        t = d.conf and ("%s, ~%.0f due"):format(span(h), due) or (t .. (" \194\183 %s, ~%.0f due"):format(span(h), due))
    end
    t = (h and due >= 1 and "|cffffd100" or "|cffaaaaaa") .. t .. "|r"
    return d.conf and (U.confText(d.conf) .. "|cffaaaaaa \194\183 |r" .. t) or t
end

-- The confidence line of a resale's tooltip: what it is the chance of, what it rests on, and
-- how past resales moved it.
function U.confLine(d)
    if not d.conf then
        return nil
    end
    local s = ns.db.settings
    local need = d.kind == "commodity" and (d.qty or 1) or 1
    local t = ("%s confidence it resells at about %s within %s days: %d unit%s to sell, %d listed at or under it ahead"):format(
        U.confText(d.conf), ns.money(d.market or 0), s.sellDays, need, need == 1 and "" or "s", d.ahead or 0)
    t = t .. ("; %d sold in %.1f h watched (7 days)"):format(d.sold or 0, (d.watched or 0) / 3600)
    if d.confModel and math.abs(d.confModel - d.conf) >= 0.005 then
        t = t .. ("; the model said %d%%, past resales moved it"):format(math.floor(d.confModel * 100 + 0.5))
    end
    return t
end

-- One deal's cells: { name, type, price, market, profit, speed, seen }, and whether it is stale.
function U.cells(d)
    local qty = d.kind == "commodity" and ("%d\195\151 "):format(d.qty) or ""
    local copies = d.auctions and #d.auctions or 0
    local name = qty .. U.linkOf(d) .. ((d.kind ~= "commodity" and copies > 1) and (" |cffffd100\195\151%d|r"):format(copies) or "")
    local shown = d.rate7 or d.rate -- the 7-day speed (buying used the slower of 7 and 2 days)
    local speed = shown and ("%.0f/d"):format(shown) or ""
    if d.reason == "disenchant" and d.room then
        speed = ("%d/%d"):format(d.room, d.full) -- items still worth disenchanting / the material's sales allow
    end
    return {
        name = name,
        type = TYPES[d.reason] or d.reason or "",
        price = ns.money(d.unit),
        market = d.market and ns.money(d.market) or "|cff666666-|r",
        profit = "|cff40ff40+" .. ns.money(d.profit) .. "|r",
        speed = "|cffaaaaaa" .. speed .. "|r",
        seen = U.seen(d),
    }, ns.Deals.age(d) > ns.db.settings.recheckAge
end

-- The AH window searches for the item (Blizzard's search box, or the classic Browse tab);
-- otherwise its link goes to the chat box.
function U.searchAH(d)
    local name = d.id and (C_Item and C_Item.GetItemInfo or GetItemInfo)(d.id) or d.name
    if not name then
        return false
    end
    local ok = false
    local F = AuctionHouseFrame
    if F and F.SearchBar and F.IsShown and F:IsShown() then
        ok = pcall(function()
            if F.SetDisplayMode and AuctionHouseFrameDisplayMode and AuctionHouseFrameDisplayMode.Buy then
                F:SetDisplayMode(AuctionHouseFrameDisplayMode.Buy)
            end
            F.SearchBar.SearchBox:SetText(name)
            F.SearchBar:StartSearch()
        end)
    elseif BrowseName and AuctionFrameBrowse_Search then
        ok = pcall(function()
            BrowseName:SetText(name)
            AuctionFrameBrowse_Search()
        end)
    end
    if not ok and ChatEdit_InsertLink then
        ChatEdit_InsertLink(U.linkOf(d))
    end
    U.status(ok and ("searching the AH for " .. name) or ("couldn't reach the AH search box: " .. name .. " is in the chat box"))
    return ok
end

-- A gear deal of several copies (to disenchant or sell to a vendor, or different versions): each
-- is a deal on its own; one press buys one, cheapest first.
function U.setText(d)
    local n = d.kind ~= "commodity" and d.auctions and #d.auctions or 0
    if n < 2 then
        return nil
    end
    return ("%d copies, each a deal on its own (%s in all, +%s); a press buys one, cheapest first.")
        :format(n, ns.money(d.cost or 0), ns.money(d.profit))
end

-- The evidence behind a resale: sale speed, what units were seen to sell for, how long its
-- cheapest listing has been seen. nil when there is none.
function U.evidence(d)
    local parts = {}
    local r7 = d.rate7 or d.rate
    if r7 then
        parts[#parts + 1] = ("sells %.1f/day"):format(r7)
            .. ((d.rate and d.rate < r7 - 0.05) and (" (%.1f/day in the last 2 days: bought for that)"):format(d.rate) or "")
    end
    if d.soldPrice and (d.soldN or 0) > 0 then
        parts[#parts + 1] = ("seen selling for about %s (%d units, 14 days)%s"):format(ns.money(d.soldPrice), d.soldN,
            d.soldLower and ": valued at that, under the listings" or "")
    end
    if d.listedSince then
        local _, due = U.listedFor(d)
        parts[#parts + 1] = ("its cheapest listing seen for %s%s"):format(ns.ago(time() - d.listedSince),
            d.reason == "market" and (", ~%.1f sales expected in that time (%d make it sitting)"):format(due, ns.Pricing.SIT_GAPS)
                or "")
    end
    if d.cluster then
        parts[#parts + 1] = ("%d other versions listed at %s-%s: valued at its own sales"):format(d.cluster.n,
            ns.money(d.cluster.lo), ns.money(d.cluster.hi))
    end
    local f = d.flip
    if f and d.unit == f.to and time() - f.at < 86400 then
        -- a new seller listed at this price just after a cheaper one went: likely a reseller's relist
        parts[#parts + 1] = ("likely another reseller's: one went at %s and a new seller listed this %s ago"):format(
            ns.money(f.from), ns.ago(time() - f.at))
    end
    if (d.flips or 0) > 0 then
        parts[#parts + 1] = ("%d bought by resellers in 7 days (not counted as sales)"):format(d.flips)
    end
    return #parts > 0 and table.concat(parts, "; ") or nil
end

local function matName(id)
    local n = C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(id)
    if not n and GetItemInfo then
        n = GetItemInfo(id)
    end
    return n or ("item " .. id)
end

local function signed(c)
    return c >= 0 and ("+" .. ns.money(c)) or ns.money(c)
end

-- A disenchant's likeliest outcome, roll by roll (its fewest and its most), after the AH cut;
-- with price: what each roll makes or loses on it, and whether the low roll is within deWorstLoss.
function U.rollLines(id, price)
    local r = ns.Value.deRoll(id)
    if not (r and r.per) then
        return {}
    end
    local out = { ("likeliest result (%d%%): %s%s, %s each after the AH cut"):format(math.floor(r.chance * 100 + 0.5),
        r.lo == r.hi and tostring(r.lo) or (r.lo .. "-" .. r.hi), " x " .. matName(r.mat), ns.money(r.per)) }
    for _, n in ipairs(r.lo == r.hi and { r.lo } or { r.lo, r.hi }) do
        local v = math.floor(n * r.per)
        out[#out + 1] = ("  %d x: %s%s"):format(n, ns.money(v), price and (" (" .. signed(v - price) .. ")") or "")
    end
    local low = math.floor(r.lo * r.per)
    local cap = ns.db.settings.deWorstLoss
    if price and low < price then
        out[#out + 1] = ("low roll loses %s: %s DE risk %s"):format(ns.money(price - low),
            price - low <= cap and "within" or "over", ns.money(cap))
    elseif price then
        out[#out + 1] = "every roll pays"
    else
        out[#out + 1] = ("a buy may pay up to %s (its low roll + DE risk %s)"):format(ns.money(low + cap), ns.money(cap))
    end
    return out
end

-- What the market data's checks changed in a valuation (Value.resale: speedCheck, priceCheck).
function U.checkLines(v)
    local out = {}
    if v.speedCut then
        out[#out + 1] = ("speed check: we saw %.1f/day go, over %d x the region's %.1f/day sold, so buying goes by %.1f/day")
            :format(v.speedCut, ns.db.settings.speedCheck, v.rate, v.rate)
    end
    if v.priceCut then
        out[#out + 1] = ("price check: valued at the market data's 14-day %s, not our %s"):format(ns.money(v.market),
            ns.money(v.priceCut))
    end
    return out
end

-- Hovering a deal: its tooltip, and a re-check if it is getting old, so a click on Buy finds it fresh.
local function hover(row)
    local d = row.deal
    if not d then
        return
    end
    if ns.Deals.age(d) > ns.db.settings.recheckAge * 0.5 then
        ns.Deals.check(d.id, true)
    end
    if GameTooltip then
        GameTooltip:SetOwner(row.frame, "ANCHOR_RIGHT")
        local link = U.linkOf(d)
        if link:find("|H", 1, true) then
            GameTooltip:SetHyperlink(link:match("|H(.-)|h"))
        else
            GameTooltip:SetText(d.name or "?")
        end
        local set = U.setText(d)
        if set then
            GameTooltip:AddLine(ns.coinify(set), 1, 0.82, 0, true)
        end
        local cl = d.reason == "market" and U.confLine(d)
        if cl then
            GameTooltip:AddLine(ns.coinify(cl), 0.9, 0.9, 0.9, true)
        end
        if d.reason == "disenchant" then
            for _, line in ipairs(U.rollLines(d.id, d.unit)) do
                GameTooltip:AddLine(ns.coinify(line), 0.85, 0.85, 0.85, true)
            end
        end
        local ev = d.reason == "market" and U.evidence(d)
        if ev then
            GameTooltip:AddLine(ns.coinify(ev), 0.8, 0.8, 0.8, true)
        end
        local v = d.reason == "market" and ns.Value.of(d.id, ns.Data.today(), d.key ~= d.id and d.key or nil)
        if v and v.seed then
            GameTooltip:AddLine(ns.coinify(("valued at %s while warming up: our own data, capped at the market data's %s")
                :format(ns.money(v.market or v.relist), ns.money(v.seed))), 0.8, 0.8, 0.8, true)
        end
        for _, line in ipairs(v and U.checkLines(v) or {}) do
            GameTooltip:AddLine(ns.coinify(line), 1, 0.82, 0.4, true)
        end
        for _, line in ipairs(ns.Umbral.lines(d.key or d.id, d.unit)) do
            GameTooltip:AddLine(ns.coinify(line), 0.75, 0.75, 0.75, true)
        end
        GameTooltip:AddLine(("checked %s ago; click: search the AH; shift-click: link in chat"):format(
            ns.ago(ns.Deals.age(d))), 0.6, 0.6, 0.6)
        GameTooltip:Show()
    end
end

function U.makeRow(i, above)
    local row = {}
    local f = CreateFrame("Button", nil, frame)
    row.frame = f
    f:SetSize(WIDTH - 24, ROW_H)
    f:SetPoint("TOPLEFT", above, "BOTTOMLEFT", 0, i == 1 and -2 or 0)
    if i % 2 == 0 then
        K.fill(f, K.C.rowAlt):SetAllPoints()
    end
    row.top = K.fill(f, { 0.851, 0.643, 0.255, 0.07 }) -- the top deal: what the key buys
    row.top:SetAllPoints()
    row.mark = K.fill(f, K.C.gold, "ARTWORK")
    row.mark:SetPoint("TOPLEFT")
    row.mark:SetPoint("BOTTOMLEFT")
    row.mark:SetWidth(2)
    local hl = f:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    hl:SetColorTexture(K.C.hover[1], K.C.hover[2], K.C.hover[3], K.C.hover[4])
    K.edge(f, "BOTTOM", { 0.122, 0.137, 0.161, 1 })
    row.iconBorder = K.fill(f, K.C.line, "BORDER")
    row.iconBorder:SetSize(20, 20)
    row.iconBorder:SetPoint("LEFT", 6, 0)
    row.icon = f:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(18, 18)
    row.icon:SetPoint("CENTER", row.iconBorder, "CENTER")
    row.icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
    row.cells = {}
    for _, c in ipairs(COLS) do
        local t = K.text(f, c.key == "seen" and 11 or 13, nil, c.j)
        t:SetPoint("LEFT", c.x, 0)
        t:SetWidth(c.w)
        t:SetWordWrap(false) -- too long: cut short with "...", never spilling under the Buy button
        row.cells[c.key] = t
    end
    row.cells.type:Hide() -- the type shows as a tag
    row.tag = K.tag(f)
    row.tag:SetPoint("LEFT", COLS[2].x, 0)
    -- the row: click searches the AH, shift-click links it in chat
    f:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    f:SetScript("OnClick", function(_, button)
        local d = row.deal
        if not d then
            return
        end
        if button == "RightButton" then
            U.ignoreMenu(row)
        elseif IsModifiedClick and IsModifiedClick() and HandleModifiedItemClick then
            HandleModifiedItemClick(U.linkOf(d))
        else
            U.searchAH(d)
        end
    end)
    f:SetScript("OnEnter", function()
        U.holdRows(i)
        hover(row)
    end)
    f:SetScript("OnLeave", function()
        U.releaseRows()
        if GameTooltip then
            GameTooltip:Hide()
        end
    end)
    row.buy = K.button(f, "Buy", "secondary", U.BUY_W, 20, function()
        local d = row.deal -- (a gone row's Buy is disabled: no click comes)
        if not d then
            return
        end
        if d.id ~= row.entered then
            -- not the deal this row showed when the cursor came in: nothing bought
            return U.status("that row changed under the cursor: nothing bought, look and click again")
        end
        ns.Buy.press(d.id) -- a click is a hardware event, like the key binding
    end)
    row.buy.skinText:SetFont(K.FONT, 12, "")
    if row.buy.SetMotionScriptsWhileDisabled then
        row.buy:SetMotionScriptsWhileDisabled(true) -- a Buy turned off under the cursor still says when it is left
    end
    row.buy:SetPoint("RIGHT", -U.BUY_RIGHT, 0)
    row.buy:SetScript("OnEnter", function()
        U.holdRows(i)
        if row.deal then
            ns.AH.hold(row.deal.id, U.HOVER_HOLD) -- a click is coming: only this deal's re-check is sent
        end
        -- no tooltip here: it would cover the screen while you buy (the row's own has it)
    end)
    row.buy:SetScript("OnLeave", function()
        U.releaseRows()
        ns.AH.release()
        if GameTooltip then
            GameTooltip:Hide()
        end
    end)
    return row
end

function U.rows()
    return rows
end

-- The cursor came onto row i (or its Buy): rows 1..i keep the deals they show now. Over an
-- empty row nothing is held (new deals keep showing).
function U.holdRows(i)
    leaveGen = leaveGen + 1 -- a pending release (moving from the row onto its Buy) is called off
    local row = rows[i]
    if not row.deal then
        return
    end
    row.entered = row.deal.id
    local past = held and held.past
    if not past then
        past = {}
        local list = ns.Deals.list
        for k = 1, math.min(offset, #list) do
            past[list[k].id] = true
        end
    end
    local h = { n = i, deals = {}, past = past, bought = held and held.bought or {} }
    for k = 1, i do
        h.deals[k] = rows[k].deal
    end
    held = h
end

-- Is the cursor over one of the held rows (or its Buy)? Asked of the frames, not inferred from
-- enter and leave events (0.2.113): their order between a row and its Buy isn't fixed, and a
-- disabled button may send none.
function U.onHeldRows()
    for k = 1, held and held.n or 0 do
        local r = rows[k]
        if r.frame:IsMouseOver() or r.buy:IsMouseOver() then
            return true
        end
    end
    return false
end

-- A full scan the AH must stay open for: the server's answer awaited, or its list being read.
-- Leaving the AH then loses the scan, and the next may only be asked for 15 minutes later.
U.ALARM_TEXT = "FULL SCAN IN PROGRESS: STAY AT THE AUCTION HOUSE"
function U.scanAlarm()
    local st = ns.Scan.state
    return st == "waiting" or st == "reading"
end

-- Every frame (Core): the windows' red warning follows the scan; the hold ends once the cursor is
-- over none of the held rows.
function U.step()
    local on = U.scanAlarm()
    if frame and frame.alarm:IsShown() ~= on then
        frame.alarm:SetShown(on)
    end
    ns.LedgerWindow.setAlarm(on)
    if held and frame and frame:IsShown() and not U.onHeldRows() then
        held = nil
        U.refresh()
    end
end

-- The cursor left a row: the list moves again, unless it is still on a held row (the same row's
-- Buy, or another row) by the next frame.
function U.releaseRows()
    leaveGen = leaveGen + 1
    local gen = leaveGen
    local function release()
        if gen == leaveGen and held and not U.onHeldRows() then
            held = nil
            U.refresh()
        end
    end
    if C_Timer and C_Timer.After then
        C_Timer.After(0, release)
    else
        release()
    end
end

-- A buy went through (Buy.lua, before the deal list changes): a held row showing that deal keeps
-- it as it was, marked bought with its Buy off, until the cursor leaves the rows (0.2.112) - not
-- the next copy or another deal under a second click.
function U.markBought(id)
    if not held then
        return
    end
    for k = 1, held.n do
        local d = rows[k].deal
        if d and d.id == id and not held.bought[k] then
            local snap = {}
            for f, v in pairs(d) do
                snap[f] = v
            end
            snap.auctions = d.auctions and { unpack(d.auctions) } -- the deal's list changes as copies go
            held.bought[k] = snap
        end
    end
    U.refresh()
end

function U.heldRows()
    return held and held.n or 0
end

-- Right-click on a deal: a one-line menu under the cursor, "Ignore <name>" (gear: every roll of
-- that name). It goes when the cursor leaves it.
local menu
function U.ignoreMenu(row)
    local d = row.deal
    local key, name = ns.ignoreKeyOf(d)
    if not menu then
        menu = K.button(UIParent, "", "secondary", 260, 24)
        menu:SetFrameStrata("TOOLTIP")
        menu:SetScript("OnLeave", function(self)
            self:Hide()
        end)
        menu:SetScript("OnClick", function(self)
            self:Hide()
            ns.ignore(self.key, self.name)
        end)
    end
    menu.key, menu.name = key, name
    menu:SetText(("Ignore %s%s"):format(name, type(key) == "string" and " (every roll)" or ""))
    local x, y = GetCursorPosition()
    local sc = UIParent:GetEffectiveScale()
    menu:ClearAllPoints()
    menu:SetPoint("CENTER", UIParent, "BOTTOMLEFT", x / sc, y / sc)
    menu:Show()
    return menu
end

-- Show one deal in a row (nil: an empty row, or `note` across it).
-- gone: nil, "gone" (someone else's now) or "bought" (yours): held under the cursor, Buy off.
function U.fillRow(row, d, note, top, gone)
    row.deal, row.gone = d, gone
    row.top:SetShown(top and d and true or false)
    row.mark:SetShown(top and d and true or false)
    if not d then
        row.icon:SetTexture(nil)
        row.iconBorder:Hide()
        for k, t in pairs(row.cells) do
            t:SetText(k == "name" and note or "")
        end
        row.tag:Hide()
        row.buy:Hide()
        return
    end
    local cells, stale = U.cells(d)
    row.icon:SetTexture(d.icon or ns.itemIcon(d.id))
    local q = d.id and select(3, (C_Item and C_Item.GetItemInfo or GetItemInfo)(d.id))
    local qc = q and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[q]
    row.iconBorder:SetColorTexture(qc and qc.r or 0.3, qc and qc.g or 0.33, qc and qc.b or 0.37, 1)
    row.iconBorder:Show()
    for k, t in pairs(row.cells) do
        t:SetText(ns.coinify(cells[k]))
    end
    local tag = K.TAGS[d.reason]
    if tag then
        K.setTag(row.tag, tag[1], tag[2], tag[3])
    else
        K.setTag(row.tag, d.reason or "", K.C.muted, { 0.15, 0.15, 0.15 })
    end
    if gone == "bought" then
        K.setTag(row.tag, "Bought", K.C.green, { 0.071, 0.180, 0.110 })
    elseif gone then
        K.setTag(row.tag, "gone", K.C.muted, { 0.15, 0.15, 0.15 }) -- held under the cursor, no longer a deal
    end
    row.frame:SetAlpha(gone == "gone" and 0.35 or (gone or stale) and 0.6 or 1) -- not checked lately: dimmed (a click on Buy checks it first)
    row.buy:SetEnabled(not gone)
    row.buy:Show()
end

-- m:ss
local function clock(secs)
    secs = math.max(0, math.floor(secs))
    return ("%d:%02d"):format(secs / 60, secs % 60)
end

-- The status tiles: { label, value, sub } for the next full scan, the deal round and the last full
-- scan; the next scan's countdown as a share done (nil: no bar); and the notices under them.
function U.tiles()
    local S = ns.Scan
    local out, done = {}, nil
    -- the full scan
    local first = { label = "Next full scan", value = "", sub = "" }
    if not S.available then
        first.value, first.sub = K.HEX.red .. "not available|r", "no full scan API on this client"
    elseif S.state ~= "idle" then
        -- 0.2.121: the scan's progress, counting
        local p = S.progress()
        if p.state == "waiting" then
            first.value = "waiting " .. clock(p.secs)
            if p.rows > 0 then
                first.sub = ("%s rows coming in \194\183 read once they stop"):format(U.thousands(p.rows))
            elseif p.lostAt then
                first.sub = ("for the server \194\183 %s call \194\183 lost at %s"):format(p.source, clock(p.lostAt))
                done = math.min(1, p.secs / p.lostAt)
            else
                first.sub = ("for the server \194\183 %s call"):format(p.source)
            end
        elseif p.state == "reading" then
            first.value = ("reading %d%%"):format(p.total > 0 and math.floor(100 * p.done / p.total) or 0)
            done = p.total > 0 and p.done / p.total or 0
            if p.passIn then
                first.sub = ("gear links loading \194\183 pass %d in %d s"):format(p.pass, math.ceil(p.passIn))
            elseif p.pass then
                first.sub = ("gear links \194\183 pass %d"):format(p.pass)
            else
                first.sub = ("%s of %s rows \194\183 %s"):format(U.thousands(p.done), U.thousands(p.total), clock(p.secs))
            end
            if p.paused then
                first.sub = "|cffffd100waits: your AH use|r"
                first.tip = "Reading loads item data, which the game's AH window also uses: it waits while you use the window."
            end
        else
            first.value = ("evaluating %d%%"):format(p.total > 0 and math.floor(100 * p.done / p.total) or 0)
            first.sub = ("%s of %s items"):format(U.thousands(p.done), U.thousands(p.total))
            done = p.total > 0 and p.done / p.total or 0
        end
    else
        local left = S.cooldownLeft()
        if left > 0 then
            first.value = clock(left)
            done = 1 - left / S.COOLDOWN
        else
            first.value = "ready"
            local why = S.readyWait()
            first.sub = why and ("|cffffd100waits: %s|r"):format(why) or ""
            done = 1
        end
        if S.watch then
            first.sub = "watching for a late answer"
        end
    end
    out[1] = first
    -- the browse cycle: round x/n, then its kind (items so far while it runs, else how long it took)
    local round = { label = "Deal round", value = "-", sub = "" }
    local su = ns.Browse.startupRound()
    local x, n = ns.Browse.cycle()
    if su then
        round.value = ("start-up %d / 2"):format(su)
    elseif x then
        round.value = ("%d %s/ %d|r"):format(x, K.HEX.muted, n)
    end
    if ns.Browse.running() then
        local items, secs, k = ns.Browse.progress()
        round.sub = ("%s \194\183 %d items \194\183 %d s"):format(k, items, secs)
        local why = secs >= U.ROUND_SLOW and ns.AH.roundWait()
        if why then -- 0.2.116: a slow round says what it waits for
            round.sub = ("%s \194\183 %d s"):format(k, secs)
            round.sub2 = ("|cffffd100waits: %s|r"):format(why) -- its own line: too long to share one
            round.tip = "This round's next search waits for " .. why .. "."
        end
    elseif ns.Browse.last then
        round.sub = ("%s took %.0f s"):format(ns.Browse.last.kind, ns.Browse.last.secs)
    end
    out[2] = round
    -- the last full scan
    local l = ns.Scan.last
    local last = { label = "Last full scan", value = "-", sub = "none read yet this session" }
    if l then
        local ago = math.floor((time() - l.at) / 60)
        last.label = ("Last full scan \194\183 %d min ago"):format(ago)
        if l.failed then
            last.value, last.sub = K.HEX.red .. "failed|r", l.short or l.failed
            last.tip = "Why: " .. l.failed -- the whole reason (the tile shows its short form)
        else
            last.value = ("%s %sauctions|r"):format(U.thousands(l.rows), K.HEX.muted)
            last.sub = ("%s items \194\183 %d to check \194\183 answer %.0f s%s"):format(U.thousands(l.items), l.candidates,
                l.waitS, l.source and l.source ~= "our" and (" \194\183 " .. l.source) or "")
        end
    end
    out[3] = last
    -- notices: deals waiting for a check, what holds deals back, disenchant next
    local notes = {}
    local waiting = ns.Deals.waiting()
    if waiting > 0 then
        notes[#notes + 1] = K.HEX.text .. waiting .. " to check|r"
    end
    if ns.db.settings.disenchant == 1 and not ns.Value.api() then
        notes[#notes + 1] = K.HEX.red .. "disenchant deals need SkillRoute|r"
    end
    local de = ns.DE.text()
    if de then
        notes[#notes + 1] = "|cffc9a8ff" .. de .. "|r"
    end
    local need = ns.Pricing.SALES_MIN_SECS
    local watched = ns.Data.watched(ns.realm, ns.Data.today())
    if not ns.marketReady() then
        notes[#notes + 1] = K.HEX.amber .. (ns.Umbral.ok() and "building market data (resale only where market data seeds a value)"
            or "building market data (vendor and disenchant deals only)") .. "|r"
    elseif watched < need then
        notes[#notes + 1] = (K.HEX.amber .. "resale deals need %d h of watched scans (%.1f h so far): "
            .. "disenchant and vendor deals only for now|r"):format(need / 3600, watched / 3600)
    end
    return out, done, table.concat(notes, K.HEX.muted .. "  \194\183  |r")
end

-- 263681 -> "263,681"
function U.thousands(n)
    local s = tostring(math.floor(n or 0))
    local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
    return (out:gsub("^,", ""))
end

-- The key that buys the top deal, as the game names it ("not bound" if none).
function U.buyKey()
    local key = GetBindingKey and GetBindingKey("FOREVERSNIPER_BUYNEXT")
    if not key then
        return "not bound"
    end
    return GetBindingText and GetBindingText(key) or key
end

function U.scanLine()
    local S = ns.Scan
    -- line 1: the full scan; line 2: the browse cycle, the round, then the rest
    local first
    if not S.available then
        first = "|cffff4040no full scan API on this client|r"
    elseif S.state == "waiting" then
        local w = S.waitInfo()
        first = ("full scan: waiting for the server (%s call, %ds, %d rows arrived)"):format(w.source, w.secs, w.rows)
    elseif S.state == "reading" or S.state == "evaluating" then
        first = "full scan: " .. S.state
    else
        local left = S.cooldownLeft()
        first = left > 0 and ("next full scan in %d:%02d"):format(left / 60, left % 60)
            or (S.openDelayLeft() > 0 and ("full scan ready, starts in %d s (just after the AH opened)"):format(math.ceil(S.openDelayLeft()))
                or GetTime() < ns.AH.pauseUntil and "full scan ready, waiting for a quiet AH" or "full scan ready")
        if S.watch then
            first = first .. " (watching for a late answer)"
        end
    end
    local parts = {}
    local su = ns.Browse.startupRound()
    local x, n = ns.Browse.cycle()
    -- round x/n, then its kind: items so far while it runs, else how long the last one took
    -- (rounds done and stopped are in /snipe report)
    local round = su and ("start-up %d/2"):format(su) or x and ("round %d/%d"):format(x, n) or nil
    local kind
    if ns.Browse.running() then
        local items, secs, k = ns.Browse.progress()
        kind = ("%s %d items %ds"):format(k, items, secs)
    elseif ns.Browse.last then
        kind = ("%s took %.0fs"):format(ns.Browse.last.kind, ns.Browse.last.secs)
    end
    if round or kind then
        parts[1] = round and kind and (round .. " " .. kind) or round or kind
    end
    local waiting = ns.Deals.waiting()
    if waiting > 0 then
        parts[#parts + 1] = waiting .. " to check"
    end
    if ns.db.settings.disenchant == 1 and not ns.Value.api() then
        parts[#parts + 1] = "|cffff8040disenchant deals need SkillRoute|r"
    end
    local de = ns.DE.text()
    if de then
        parts[#parts + 1] = "|cff80c0ff" .. de .. "|r"
    end
    local need = ns.Pricing.SALES_MIN_SECS
    local watched = ns.Data.watched(ns.realm, ns.Data.today())
    if not ns.marketReady() then
        parts[#parts + 1] = "|cffffcc00" .. (ns.Umbral.ok() and "building market data (resale only where market data seeds a value)"
            or "building market data (vendor and disenchant deals only)") .. "|r"
    elseif watched < need then
        -- Resale deals need a sale speed, which needs this much time between close full scans.
        parts[#parts + 1] = ("|cffffcc00resale deals need %d h of watched scans (%.1f h so far): "
            .. "disenchant and vendor deals only for now|r"):format(need / 3600, watched / 3600)
    end
    return first .. "\n" .. table.concat(parts, " | ")
end

-- What the last full scan did, so its result shows without reading chat.
function U.lastScanLine()
    local l = ns.Scan.last
    if not l then
        return "|cff888888no full scan read yet this session|r"
    end
    local ago = math.floor((time() - l.at) / 60)
    if l.failed then
        return ("|cffff8040last full scan failed %d min ago: %s|r"):format(ago, l.failed)
    end
    return ("|cff40ff40last full scan (%s) %d min ago: %d auctions, %d items, %d to check|r  answer %.0fs"):format(
        l.source or "our", ago, l.rows, l.items, l.candidates, l.waitS)
end

-- The mouse wheel over the list: up (delta 1) shows earlier deals, down later ones.
function U.scroll(delta)
    offset = offset - delta
    local n = held and held.n
    held = nil -- the wheel moves the rows on purpose: the row under the cursor is held anew
    U.refresh()
    if n then
        U.holdRows(n)
    end
end

function U.offset()
    return offset
end

-- The Item column's title: with more deals than rows, which are shown and that the wheel shows the rest.
function U.listHead(n, at)
    return n > ROWS and ("Item  |cffffd100%d-%d of %d: scroll for more|r"):format(at + 1, at + ROWS, n) or "Item"
end

function U.refresh()
    if not (frame and frame:IsShown()) then
        return
    end
    startBtn:SetText(ns.running and "Stop" or "Start")
    K.setKind(startBtn, ns.running and "danger" or "primary")
    local info, done, notes = U.tiles()
    for i, t in ipairs(tiles) do
        t.label:SetText(info[i].label:upper())
        t.value:SetText(info[i].value)
        t.sub:SetText(info[i].sub)
        t.sub2:SetText(info[i].sub2 or "")
        t.tip, t.tipTitle = info[i].tip, info[i].label
    end
    local bar = tiles[1]
    bar.track:SetShown(done ~= nil)
    bar.fill:SetShown(done ~= nil and done > 0)
    if done and done > 0 then
        bar.fill:SetWidth(math.max(1, (WIDTH / 3 - 22) * math.min(1, done)))
    end
    noticeText:SetText(notes)
    keyText:SetText(U.buyKey())
    local kw = keyText:GetStringWidth()
    U.hint.chip:SetWidth((type(kw) == "number" and kw or 40) + 14)
    local list = ns.Deals.list
    if held then
        -- rows 1..n keep their deals (fresh data, or greyed "gone"); the rest fill in below
        local skip, byId = {}, {}
        for _, d in ipairs(list) do
            byId[d.id] = d
        end
        for k = 1, held.n do
            local old = held.deals[k]
            local cur = byId[old.id]
            skip[old.id] = true
            held.deals[k] = cur or old
            local b = held.bought[k]
            if b then
                U.fillRow(rows[k], b, nil, false, "bought")
            else
                U.fillRow(rows[k], cur or old, nil, cur ~= nil and cur == list[1], cur == nil and "gone" or nil)
            end
        end
        local k = held.n
        for _, d in ipairs(list) do
            if k >= ROWS then
                break
            end
            if not skip[d.id] and not held.past[d.id] then -- new deals too: below the held rows
                k = k + 1
                U.fillRow(rows[k], d, nil, d == list[1])
            end
        end
        for r = k + 1, ROWS do
            U.fillRow(rows[r], nil, nil)
        end
    else
        offset = math.max(0, math.min(offset, #list - ROWS))
        for i = 1, ROWS do
            U.fillRow(rows[i], list[offset + i], i == 1 and #list == 0 and "|cff9aa3adno deals right now|r" or nil,
                offset + i == 1)
        end
    end
    headName:SetText(U.listHead(#list, offset):upper())
    -- The last missed deal, under the list.
    local m = ns.Deals.missed[1]
    missedText:SetText(m and ns.coinify(("missed %d, last: %s +%s%s, gone by %s (up %s+)"):format(
        ns.Deals.missedCount, m.name, ns.money(m.profit or 0), ns.Deals.copiesText(m), date("%H:%M:%S", m.goneAt),
        ns.ago(m.seenAt - m.firstAt))) or "")
    statusText:SetText(ns.coinify(lastStatus))
end

-- The report window: all status lines in small, selectable text.
U.REPORT_MIN_W, U.REPORT_MIN_H = 400, 200
local reportFrame, reportBox
function U.reportShown()
    return reportFrame and reportFrame:IsShown()
end

function U.report(lines)
    -- Colour codes are dropped so copied text reads cleanly; "||" (an escaped bar) stays one bar.
    -- (an escaped bar "||" before an r or c is text, not a code)
    local text = table.concat(lines, "\n"):gsub("||", "\001"):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
        :gsub("\001", "||")
    U.reportText = text
    if not reportFrame then
        reportFrame = CreateFrame("Frame", "ForeverSniperReport", UIParent)
        local size = ns.db.sizes.report
        local width = size and size[1] or 760
        reportFrame:SetSize(width, size and size[2] or 600)
        U.place(reportFrame, "report", "CENTER", "CENTER", 0, 0)
        -- Resizable from the bottom-right corner; the size is kept like the position.
        reportFrame:SetResizable(true)
        if reportFrame.SetResizeBounds then
            reportFrame:SetResizeBounds(U.REPORT_MIN_W, U.REPORT_MIN_H)
        elseif reportFrame.SetMinResize then
            reportFrame:SetMinResize(U.REPORT_MIN_W, U.REPORT_MIN_H)
        end
        local grip = CreateFrame("Button", nil, reportFrame)
        grip:SetSize(16, 16)
        grip:SetPoint("BOTTOMRIGHT", -4, 4)
        grip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
        grip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
        grip:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
        grip:SetScript("OnMouseDown", function()
            reportFrame:StartSizing("BOTTOMRIGHT")
        end)
        grip:SetScript("OnMouseUp", function()
            reportFrame:StopMovingOrSizing()
            local point, _, relPoint, x, y = reportFrame:GetPoint(1)
            if point then
                ns.db.windows.report = { point, relPoint, x, y }
            end
            ns.db.sizes.report = { math.floor(reportFrame:GetWidth() + 0.5), math.floor(reportFrame:GetHeight() + 0.5) }
        end)
        reportFrame:SetFrameStrata("DIALOG")
        reportFrame:SetMovable(true)
        reportFrame:EnableMouse(true)
        reportFrame:RegisterForDrag("LeftButton")
        reportFrame:SetScript("OnDragStart", reportFrame.StartMoving)
        U.remember(reportFrame, "report")
        reportFrame:SetClampedToScreen(true)
        tinsert(UISpecialFrames, "ForeverSniperReport")
        K.panel(reportFrame)
        K.titleBar(reportFrame, "Forever Sniper report  (Ctrl+A, Ctrl+C to copy)")
        local scroll = CreateFrame("ScrollFrame", nil, reportFrame, "UIPanelScrollFrameTemplate")
        scroll:SetPoint("TOPLEFT", 10, -(K.TITLE_H + 8))
        scroll:SetPoint("BOTTOMRIGHT", -30, 22) -- room for the resize grip
        reportBox = CreateFrame("EditBox", nil, scroll)
        reportBox:SetMultiLine(true)
        reportBox:SetAutoFocus(false)
        reportBox:SetFontObject(GameFontHighlightSmall)
        reportBox:SetWidth(width - 45)
        reportFrame:SetScript("OnSizeChanged", function(_, w)
            reportBox:SetWidth(w - 45) -- the text wraps to the new width
        end)
        reportBox:SetScript("OnEscapePressed", function()
            reportFrame:Hide()
        end)
        scroll:SetScrollChild(reportBox)
    end
    reportBox:SetText(text)
    reportBox:SetCursorPosition(0)
    reportFrame:Show()
end

function U.alert(d)
    if ns.db.settings.sound == 1 then
        ns.Sounds.forDeal(d.reason) -- the sound picked for its type (bell button)
    end
    local n = d.kind ~= "commodity" and d.auctions and #d.auctions or 1
    local text = "Deal: " .. (d.name or d.id) .. " +" .. ns.money(d.profit) .. (n > 1 and (" (%d copies)"):format(n) or "")
    if RaidNotice_AddMessage and RaidWarningFrame and ChatTypeInfo then
        RaidNotice_AddMessage(RaidWarningFrame, ns.coinify(text), ChatTypeInfo["RAID_WARNING"])
    end
    ns.print(text)
end

return U
