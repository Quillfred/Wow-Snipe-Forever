-- A movable window: status, the deals with a Buy button each, Start/Stop, the min-profit slider and Report.
-- It never touches Blizzard's auction house frames (their buy buttons stay untainted).
local _, ns = ...
local U = {}
ns.UI = U

local ROWS = 8
local ROW_H = 22
local WIDTH = 720 -- the window (as wide as the ledger window under it); rows are WIDTH - 24 wide
-- Deal columns: x offset in the row, width, justify (the icon sits at 2).
local COLS = {
    { key = "name", title = "Item", x = 24, w = 206, j = "LEFT" },
    { key = "type", title = "Type", x = 234, w = 52, j = "LEFT" },
    { key = "price", title = "Price", x = 288, w = 66, j = "RIGHT" },
    { key = "market", title = "Market", x = 358, w = 66, j = "RIGHT" },
    { key = "profit", title = "Profit", x = 428, w = 62, j = "RIGHT" },
    { key = "speed", title = "Sells", x = 494, w = 34, j = "RIGHT" },
    { key = "seen", title = "Seen", x = 536, w = 110, j = "LEFT" }, -- a resale's evidence (U.seen); Buy at the right
}
local frame, statusText, scanText, rows, startBtn, minSlider, minLabel, missedText, headName
local offset = 0 -- deals scrolled past (mouse wheel over the list)
U.MIN_STEP = 5000 -- the slider moves in 50s steps
U.MIN_TOP = 200000 -- up to 20g (higher with /snipe set)
U.HOVER_HOLD = 10 -- seconds other searches wait while the pointer is on a Buy button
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
    frame = CreateFrame("Frame", "ForeverSniperFrame", UIParent, "BasicFrameTemplateWithInset")
    frame:SetSize(WIDTH, 96 + ROWS * ROW_H + 96) -- a four-line header, the deals, the bottom bar
    U.place(frame, "main", "CENTER", "CENTER", 300, 100)
    frame:SetMovable(true)
    frame:EnableMouse(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", frame.StartMoving)
    U.remember(frame, "main")
    frame:SetClampedToScreen(true)
    local title = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    title:SetPoint("TOP", 0, -5)
    title:SetText("Forever Sniper")
    tinsert(UISpecialFrames, "ForeverSniperFrame")
    ns.Sounds.addBell(frame) -- left of the X: the deal sounds window
    frame:HookScript("OnHide", function() -- closed with the sniper window (its X, the AH closing)
        ns.Sounds.show(false)
    end)

    scanText = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    scanText:SetPoint("TOPLEFT", 12, -30)
    scanText:SetWidth(WIDTH - 24)
    scanText:SetJustifyH("LEFT")

    -- column titles, then a thin rule
    local head = CreateFrame("Frame", nil, frame)
    head:SetSize(WIDTH - 24, 14)
    head:SetPoint("TOPLEFT", scanText, "BOTTOMLEFT", 0, -8) -- below the header, however many lines it takes
    for _, c in ipairs(COLS) do
        local t = head:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        t:SetPoint("LEFT", c.x, 0)
        t:SetWidth(c.w)
        t:SetJustifyH(c.j)
        t:SetText(c.title)
        if c.key == "name" then
            headName = t
        end
    end
    local rule = head:CreateTexture(nil, "ARTWORK")
    rule:SetColorTexture(1, 0.82, 0, 0.25)
    rule:SetPoint("TOPLEFT", head, "BOTTOMLEFT", 0, -1)
    rule:SetPoint("TOPRIGHT", head, "BOTTOMRIGHT", 0, -1)
    rule:SetHeight(1)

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
    missedText = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    missedText:SetPoint("BOTTOMLEFT", 12, 54)
    missedText:SetWidth(WIDTH - 24)
    missedText:SetJustifyH("LEFT")

    statusText = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    statusText:SetPoint("BOTTOMLEFT", 12, 38)
    statusText:SetWidth(WIDTH - 24)
    statusText:SetJustifyH("LEFT")

    startBtn = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    startBtn:SetSize(90, 22)
    startBtn:SetPoint("BOTTOMLEFT", 10, 10)
    startBtn:SetScript("OnClick", function()
        ns.setRunning(not ns.running)
    end)

    -- Minimum profit for a resale (minProfit), between Start and Report.
    minLabel = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    minLabel:SetPoint("BOTTOMLEFT", 108, 16)
    minLabel:SetWidth(96)
    minLabel:SetJustifyH("LEFT")
    minSlider = CreateFrame("Slider", "ForeverSniperMinProfit", frame)
    minSlider:SetOrientation("HORIZONTAL")
    minSlider:SetSize(200, 16)
    minSlider:SetPoint("BOTTOMLEFT", 206, 14)
    local track = minSlider:CreateTexture(nil, "BACKGROUND")
    track:SetColorTexture(0.25, 0.25, 0.25, 0.9)
    track:SetPoint("LEFT", 0, 0)
    track:SetPoint("RIGHT", 0, 0)
    track:SetHeight(4)
    minSlider:SetThumbTexture("Interface\\Buttons\\UI-SliderBar-Button-Horizontal")
    minSlider:SetValueStep(U.MIN_STEP)
    if minSlider.SetObeyStepOnDrag then
        minSlider:SetObeyStepOnDrag(true)
    end
    minSlider:EnableMouseWheel(true)
    minSlider:SetScript("OnMouseWheel", function(self, delta)
        self:SetValue(self:GetValue() + delta * U.MIN_STEP)
    end)
    minSlider:SetScript("OnEnter", function(self)
        if GameTooltip and self.tooltip then
            GameTooltip:SetOwner(self, "ANCHOR_TOP")
            GameTooltip:SetText(self.tooltip, 1, 1, 1, 1, true)
            GameTooltip:Show()
        end
    end)
    minSlider:SetScript("OnLeave", function()
        if GameTooltip then
            GameTooltip:Hide()
        end
    end)
    minSlider:SetScript("OnValueChanged", function(_, value)
        U.setMinProfit(value)
    end)
    U.syncSettings()

    -- each deal has its own Buy button; the key binding still buys the top deal
    local report = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    report:SetSize(90, 22)
    report:SetPoint("BOTTOMRIGHT", -10, 10)
    report:SetText("Report")
    report:SetScript("OnClick", function()
        SlashCmdList.FOREVERSNIPER("report")
    end)
    -- the ledger window, docked under this one
    local ledger = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    ledger:SetSize(80, 22)
    ledger:SetPoint("RIGHT", report, "LEFT", -4, 0)
    ledger:SetText("Ledger")
    ledger:SetScript("OnClick", function()
        ns.LedgerWindow.toggle()
    end)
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

-- Show the current minimum profit on the slider and its label.
function U.syncSettings()
    if not minSlider then
        return
    end
    local v = ns.db.settings.minProfit
    syncing = true
    minSlider:SetMinMaxValues(0, math.max(U.MIN_TOP, v))
    minSlider:SetValue(v)
    syncing = false
    minLabel:SetText("min profit " .. ns.money(v))
    minSlider.tooltip = "Minimum resale profit, for every item. Gear and other one-per-press items: the cheapest copy alone, against the next listing"
end

function U.show(on)
    if not frame then
        make()
    end
    frame:SetShown(on)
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
        statusText:SetText(lastStatus)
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
function U.seen(d)
    if d.reason ~= "market" then
        return ""
    end
    local t = ("%d sold"):format(d.soldN or 0)
    local h, due = U.listedFor(d)
    if h then
        t = t .. (" \194\183 %s, ~%.0f due"):format(span(h), due)
    end
    return (h and due >= 1 and "|cffffd100" or "|cffaaaaaa") .. t .. "|r"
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
            GameTooltip:AddLine(set, 1, 0.82, 0, true)
        end
        local ev = d.reason == "market" and U.evidence(d)
        if ev then
            GameTooltip:AddLine(ev, 0.8, 0.8, 0.8, true)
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
    f:SetPoint("TOPLEFT", above, "BOTTOMLEFT", 0, i == 1 and -3 or 0)
    local bg = f:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(1, 1, 1, i % 2 == 0 and 0.035 or 0)
    local hl = f:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    hl:SetColorTexture(1, 0.82, 0, 0.08)
    row.icon = f:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(18, 18)
    row.icon:SetPoint("LEFT", 2, 0)
    row.cells = {}
    for _, c in ipairs(COLS) do
        local t = f:CreateFontString(nil, "OVERLAY", c.key == "name" and "GameFontHighlightSmall" or "GameFontHighlightSmall")
        t:SetPoint("LEFT", c.x, 0)
        t:SetWidth(c.w)
        t:SetJustifyH(c.j)
        if t.SetWordWrap then
            t:SetWordWrap(false)
        end
        row.cells[c.key] = t
    end
    -- the row: click searches the AH, shift-click links it in chat
    f:RegisterForClicks("LeftButtonUp")
    f:SetScript("OnClick", function()
        local d = row.deal
        if not d then
            return
        end
        if IsModifiedClick and IsModifiedClick() and HandleModifiedItemClick then
            HandleModifiedItemClick(U.linkOf(d))
        else
            U.searchAH(d)
        end
    end)
    f:SetScript("OnEnter", function()
        hover(row)
    end)
    f:SetScript("OnLeave", function()
        if GameTooltip then
            GameTooltip:Hide()
        end
    end)
    row.buy = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    row.buy:SetSize(44, 18)
    row.buy:SetPoint("RIGHT", -2, 0)
    row.buy:SetText("Buy")
    row.buy:SetScript("OnClick", function()
        if row.deal then
            ns.Buy.press(row.deal.id) -- a click is a hardware event, like the key binding
        end
    end)
    row.buy:SetScript("OnEnter", function()
        if row.deal then
            ns.AH.hold(row.deal.id, U.HOVER_HOLD) -- a click is coming: only this deal's re-check is sent
        end
        hover(row)
    end)
    row.buy:SetScript("OnLeave", function()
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

-- Show one deal in a row (nil: an empty row, or `note` across it).
function U.fillRow(row, d, note)
    row.deal = d
    if not d then
        row.icon:SetTexture(nil)
        for k, t in pairs(row.cells) do
            t:SetText(k == "name" and note or "")
        end
        row.buy:Hide()
        return
    end
    local cells, stale = U.cells(d)
    row.icon:SetTexture(d.icon or (GetItemIcon and GetItemIcon(d.id)))
    for k, t in pairs(row.cells) do
        t:SetText(cells[k])
    end
    row.frame:SetAlpha(stale and 0.6 or 1) -- not checked lately: dimmed (a click on Buy checks it first)
    row.buy:Show()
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
            or (GetTime() < ns.AH.pauseUntil and "full scan ready, waiting for a quiet AH" or "full scan ready")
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
        parts[#parts + 1] = "|cffffcc00building market data (vendor and disenchant deals only)|r"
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
    U.refresh()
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
    scanText:SetText(U.scanLine() .. "\n" .. U.lastScanLine())
    local list = ns.Deals.list
    offset = math.max(0, math.min(offset, #list - ROWS))
    for i = 1, ROWS do
        U.fillRow(rows[i], list[offset + i], i == 1 and #list == 0 and "|cff888888no deals right now|r" or nil)
    end
    headName:SetText(U.listHead(#list, offset))
    -- The last missed deal, under the list.
    local m = ns.Deals.missed[1]
    missedText:SetText(m and ("|cffff8040missed %d|r, last: %s +%s%s, gone by %s (up %s+)"):format(
        ns.Deals.missedCount, m.name, ns.money(m.profit or 0), ns.Deals.copiesText(m), date("%H:%M:%S", m.goneAt),
        ns.ago(m.seenAt - m.firstAt)) or "")
    statusText:SetText(lastStatus)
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
        reportFrame = CreateFrame("Frame", "ForeverSniperReport", UIParent, "BasicFrameTemplateWithInset")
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
        local title = reportFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        title:SetPoint("TOP", 0, -5)
        title:SetText("Forever Sniper report  (Ctrl+A, Ctrl+C to copy)")
        local scroll = CreateFrame("ScrollFrame", nil, reportFrame, "UIPanelScrollFrameTemplate")
        scroll:SetPoint("TOPLEFT", 10, -28)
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
        RaidNotice_AddMessage(RaidWarningFrame, text, ChatTypeInfo["RAID_WARNING"])
    end
    ns.print(text)
end

return U
