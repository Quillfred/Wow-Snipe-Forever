-- The Commands window (the button left of Report): every /snipe command, a short description on
-- hover, a click puts it in the chat box to edit or send (nothing runs by itself). The list is also
-- the /snipe usage line (Core.lua), so the two can't drift apart.
local _, ns = ...
local C = {}
ns.Commands = C

C.LIST = {
    { "/snipe", "Show or hide the sniper window." },
    { "/snipe start", "Start sniping: deal rounds and full scans while the AH is open." },
    { "/snipe stop", "Stop sniping." },
    { "/snipe status", "What the sniper is doing: full scans, rounds, deals checked and why they weren't deals." },
    { "/snipe report", "One window with the status, the ledger and the census, to screenshot or copy (Ctrl+A, Ctrl+C)." },
    { "/snipe ledger", "Show or hide the ledger: what the sniper bought, sold, disenchanted and still holds." },
    { "/snipe ledger chat", "Print the ledger's totals in chat." },
    { "/snipe ledger undo", "Put back the item last taken out of the ledger this session." },
    { "/snipe price <item>", "How the sniper values an item: market, sale speed, disenchant and vendor value, buy limit." },
    { "/snipe test <item>", "Check one item now and ready a test buy of one (at most the testCap setting)." },
    { "/snipe ignored", "List the items the sniper ignores (right-click a deal to ignore it)." },
    { "/snipe unignore <item> | all", "Stop ignoring an item, or every item." },
    { "/snipe census [levels]", "Count the AH's listings by type; levels: by level band." },
    { "/snipe gate", "How the resale rules sort this realm's versions: priced, past the sales gate, held." },
    { "/snipe mem", "Memory: this addon's share and what its saved data holds." },
    { "/snipe filtertest", "Send two test browse searches to check the AH's filters." },
    { "/snipe set [name value]", "List every setting, or change one (e.g. /snipe set minProfit 50000). "
        .. "deWorstLoss: the most a disenchant buy may lose on its low roll, in copper (the DE risk slider). "
        .. "speedCheck / priceCheck: the market data's checks on resales (0: off)." },
    { "/snipe reset yes", "Wipe this realm's price history." },
}

-- The usage line: "/snipe [start | stop | ...]".
function C.usage()
    local t = {}
    for i = 2, #C.LIST do
        t[#t + 1] = C.LIST[i][1]:gsub("^/snipe ", "")
    end
    return "/snipe [" .. table.concat(t, " | ") .. "]"
end

C.ROW_H = 22
C.CREDIT_H = 30
local win, rows, credit = nil, {}, nil

-- The market data's credit at the foot of the window: shown only while ForeverMarketData is loaded.
local function showCredit()
    local on = ns.Umbral.loaded()
    credit:SetShown(on)
    win:SetHeight(ns.Skin.TITLE_H + 14 + #C.LIST * C.ROW_H + (on and C.CREDIT_H or 0))
end

-- A click: the command into the chat box (its <item> part for you to fill in).
function C.toChat(cmd)
    local text = cmd:gsub(" <.*$", " "):gsub(" %[.*$", ""):gsub(" |.*$", "")
    if ChatFrame_OpenChat then
        ChatFrame_OpenChat(text)
        return true
    end
    return false
end

local function make()
    local K = ns.Skin
    win = CreateFrame("Frame", "ForeverSniperCommands", UIParent)
    win:SetSize(300, K.TITLE_H + 14 + #C.LIST * C.ROW_H)
    win:SetFrameStrata("DIALOG")
    ns.UI.place(win, "commands", "CENTER", "CENTER", 0, 80)
    win:SetMovable(true)
    win:EnableMouse(true)
    win:RegisterForDrag("LeftButton")
    win:SetScript("OnDragStart", win.StartMoving)
    ns.UI.remember(win, "commands")
    win:SetClampedToScreen(true)
    tinsert(UISpecialFrames, "ForeverSniperCommands")
    K.panel(win)
    K.titleBar(win, "Commands")
    for i, c in ipairs(C.LIST) do
        local b = CreateFrame("Button", nil, win)
        b:SetHeight(C.ROW_H)
        b:SetPoint("TOPLEFT", 8, -(K.TITLE_H + 6) - (i - 1) * C.ROW_H)
        b:SetPoint("RIGHT", win, "RIGHT", -8, 0)
        local hl = b:CreateTexture(nil, "HIGHLIGHT")
        hl:SetColorTexture(1, 1, 1, 0.08)
        hl:SetAllPoints()
        local t = K.text(b, 13, K.C.text, "LEFT")
        t:SetPoint("LEFT", 8, 0)
        t:SetText(c[1])
        b.text, b.cmd, b.desc = t, c[1], c[2]
        b:SetScript("OnEnter", function(self)
            if GameTooltip then
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                GameTooltip:SetText(self.cmd, 1, 1, 1)
                GameTooltip:AddLine(self.desc, nil, nil, nil, true)
                GameTooltip:AddLine("Click: put it in the chat box", 0.6, 0.6, 0.6)
                GameTooltip:Show()
            end
        end)
        b:SetScript("OnLeave", function()
            if GameTooltip then
                GameTooltip:Hide()
            end
        end)
        b:SetScript("OnClick", function(self)
            C.toChat(self.cmd)
        end)
        rows[i] = b
    end
    credit = K.text(win, 11, K.C.muted, "LEFT")
    credit:SetPoint("BOTTOMLEFT", 16, 10)
    credit:SetPoint("RIGHT", win, "RIGHT", -16, 0)
    credit:SetText(ns.Umbral.CREDIT)
    win:Hide()
end

function C.rows()
    return rows
end

function C.creditShown()
    return credit ~= nil and credit:IsShown() or false
end

function C.isShown()
    return win ~= nil and win:IsShown() or false
end

function C.show(on)
    if on and not win then
        make()
    end
    if win then
        if on then
            showCredit()
        end
        win:SetShown(on and true or false)
    end
end

function C.toggle()
    C.show(not C.isShown())
end
