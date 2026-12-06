-- A small movable window: status, the deal queue, Start/Stop and Buy next.
-- It never touches Blizzard's auction house frames (their buy buttons stay untainted).
local _, ns = ...
local U = {}
ns.UI = U

local ROWS = 8
local frame, statusText, scanText, rows, startBtn, minSlider, minLabel
U.MIN_STEP = 5000 -- the slider moves in 50s steps
U.MIN_TOP = 200000 -- up to 20g (higher with /snipe set)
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
    frame:SetSize(460, 78 + ROWS * 18 + 56) -- room for a four-line header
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

    scanText = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    scanText:SetPoint("TOPLEFT", 12, -30)
    scanText:SetWidth(436)
    scanText:SetJustifyH("LEFT")

    rows = {}
    for i = 1, ROWS do
        local r = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        if i == 1 then
            r:SetPoint("TOPLEFT", scanText, "BOTTOMLEFT", 0, -6) -- below the header, however many lines it takes
        else
            r:SetPoint("TOPLEFT", rows[i - 1], "TOPLEFT", 0, -18)
        end
        r:SetWidth(436)
        r:SetJustifyH("LEFT")
        rows[i] = r
    end

    statusText = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    statusText:SetPoint("BOTTOMLEFT", 12, 38)
    statusText:SetWidth(436)
    statusText:SetJustifyH("LEFT")

    startBtn = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    startBtn:SetSize(90, 22)
    startBtn:SetPoint("BOTTOMLEFT", 10, 10)
    startBtn:SetScript("OnClick", function()
        ns.setRunning(not ns.running)
    end)

    -- Minimum profit for a resale (minProfit), between Start and Buy next.
    minLabel = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    minLabel:SetPoint("BOTTOMLEFT", 108, 16)
    minLabel:SetWidth(96)
    minLabel:SetJustifyH("LEFT")
    minSlider = CreateFrame("Slider", "ForeverSniperMinProfit", frame)
    minSlider:SetOrientation("HORIZONTAL")
    minSlider:SetSize(120, 16)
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

    local buy = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    buy:SetSize(110, 22)
    buy:SetPoint("BOTTOMRIGHT", -10, 10)
    buy:SetText("Buy next")
    buy:SetScript("OnClick", function()
        ns.Buy.press() -- a click is a hardware event, like the key binding
    end)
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
    minSlider.tooltip = ("Minimum resale profit for everything except Uncommon weapons and armour (those: %s, /snipe set greenMinProfit)")
        :format(ns.money(ns.db.settings.greenMinProfit))
end

function U.show(on)
    if not frame then
        make()
    end
    frame:SetShown(on)
    U.refresh()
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

local function line(d)
    local market = d.market and ns.money(d.market) or "-"
    local what = d.kind == "commodity" and (d.qty .. " x ") or ""
    local fresh = ns.Deals.age(d) <= ns.db.settings.recheckAge and "" or " |cff888888(old)|r"
    local speed = d.rate and ("  %.1f/day"):format(d.rate) or ""
    if d.reason == "disenchant" and d.room then
        speed = ("  %d/%d"):format(d.room, d.full) -- items still worth disenchanting / the material's sales allow
    end
    return ("%s|cffffffff%s|r%s  %s  mkt %s  |cff40ff40+%s|r  %s%s%s"):format(what, d.name or ("item " .. d.id),
        U.copies(d), ns.money(d.unit), market, ns.money(d.profit), d.reason, speed, fresh)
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

function U.refresh()
    if not (frame and frame:IsShown()) then
        return
    end
    startBtn:SetText(ns.running and "Stop" or "Start")
    scanText:SetText(U.scanLine() .. "\n" .. U.lastScanLine())
    local list = ns.Deals.list
    for i = 1, ROWS do
        rows[i]:SetText(list[i] and line(list[i]) or "")
    end
    if #list == 0 then
        rows[1]:SetText("|cff888888no deals right now|r")
    end
    -- The last missed deal, on the bottom row while the list leaves it free.
    local m = ns.Deals.missed[1]
    if m and #list < ROWS then
        rows[ROWS]:SetText(("|cffff8040missed %d|r, last: %s +%s%s, gone by %s (up %s+)"):format(
            ns.Deals.missedCount, m.name, ns.money(m.profit or 0), ns.Deals.copiesText(m), date("%H:%M:%S", m.goneAt),
            ns.ago(m.seenAt - m.firstAt)))
    end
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
        PlaySound(SOUNDKIT and SOUNDKIT.RAID_WARNING or 8959, "Master")
    end
    local n = d.kind ~= "commodity" and d.auctions and #d.auctions or 1
    local text = "Deal: " .. (d.name or d.id) .. " +" .. ns.money(d.profit) .. (n > 1 and (" (%d copies)"):format(n) or "")
    if RaidNotice_AddMessage and RaidWarningFrame and ChatTypeInfo then
        RaidNotice_AddMessage(RaidWarningFrame, text, ChatTypeInfo["RAID_WARNING"])
    end
    ns.print(text)
end

return U
