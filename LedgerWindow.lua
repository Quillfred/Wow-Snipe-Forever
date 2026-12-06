-- The ledger window: docked under the sniper window (it moves, shows and hides with it). A summary,
-- then one row per item: bought, sold, expired, still unsold, spent, sales net, profit and
-- sell-through. Click a column title to sort (again: the other way); the mouse wheel scrolls.
-- Click a row to search the AH for it, shift-click to link it, hover for its tooltip and details.
-- It is built from the saved ledger only when the ledger changes (a buy, the mailbox, a disenchant).
local _, ns = ...
local W = {}
ns.LedgerWindow = W

W.ROWS, W.ROW_H = 10, 18
W.WIDTH = 720
W.BAR_TEXT_H = 26 -- the sell bar's texts: two small lines
W.HOVER_HOLD = 10 -- seconds other searches wait while the pointer is on Post next or Cancel next
local COLS = {
    { key = "name", title = "Item", x = 24, w = 150, j = "LEFT" },
    { key = "bought", title = "Bought", x = 178, w = 38, j = "RIGHT" },
    { key = "sold", title = "Sold", x = 218, w = 34, j = "RIGHT" },
    { key = "expired", title = "Exp.", x = 254, w = 34, j = "RIGHT" },
    { key = "left", title = "Unsold", x = 290, w = 42, j = "RIGHT" },
    { key = "spent", title = "Spent", x = 336, w = 64, j = "RIGHT" },
    { key = "net", title = "Sales net", x = 404, w = 64, j = "RIGHT" },
    { key = "profit", title = "Profit", x = 472, w = 64, j = "RIGHT" },
    { key = "rate", title = "Sells", x = 540, w = 34, j = "RIGHT" },
}
W.COLS = COLS
W.sortKey, W.sortDesc = "profit", true
W.offset = 0
local frame, sumText, footText, rows, heads, postText, cancelText
local list, totals = {}, nil
local dirty = true

local function signed(c)
    if c > 0 then
        return "|cff40ff40+" .. ns.money(c) .. "|r"
    elseif c < 0 then
        return "|cffff5050-" .. ns.money(-c) .. "|r"
    end
    return ns.money(0)
end
W.signed = signed

function W.sort()
    local k, desc = W.sortKey, W.sortDesc
    table.sort(list, function(a, b)
        local x, y = a[k], b[k]
        if k == "rate" then
            x, y = x or -1, y or -1
        end
        if x == y then
            return a.name < b.name
        end
        if desc then
            return x > y
        end
        return x < y
    end)
end

-- Read the ledger again (only after it changed).
local function load()
    if dirty then
        list, totals = ns.Ledger.items()
        W.sort()
        dirty = false
    end
end

function W.list()
    load()
    return list, totals
end

function W.summary(t)
    local l1 = ("Profit %s  (7 days %s)   spent %s on %d   sold %d for %s net"):format(signed(t.profit),
        signed(t.week), ns.money(t.spent), t.units, t.sales, ns.money(t.net))
    local parts = { ("Unsold %d (%s at cost)"):format(t.left, ns.money(t.stock)) }
    if t.deN > 0 then
        parts[#parts + 1] = ("disenchanted %d (about %s, cost %s)"):format(t.deN, ns.money(t.deValue), ns.money(t.deCost))
    end
    if t.otherN > 0 then
        parts[#parts + 1] = ("other sales %d (%s)"):format(t.otherN, ns.money(t.otherNet))
    end
    parts[#parts + 1] = "|cff888888open the mailbox to update|r"
    return l1 .. "\n" .. table.concat(parts, "   ")
end

-- One item's cells.
function W.cells(it)
    local q = it.id and select(3, (C_Item and C_Item.GetItemInfo or GetItemInfo)(it.id))
    local c = q and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[q]
    local hex = c and c.hex or "|cffffffff"
    local dim = "|cff666666-|r"
    return {
        name = hex .. "[" .. it.name .. "]|r",
        bought = it.bought > 0 and tostring(it.bought) or dim,
        sold = it.sold > 0 and tostring(it.sold) or dim,
        expired = it.expired > 0 and tostring(it.expired) or dim,
        left = it.left > 0 and tostring(it.left) or (it.de > 0 and ("|cffc080ffDE %d|r"):format(it.de)) or dim,
        spent = it.spent > 0 and ns.money(it.spent) or dim,
        net = it.net > 0 and ns.money(it.net) or dim,
        profit = it.matched > 0 and signed(it.profit) or dim,
        rate = it.rate and ("%.0f%%"):format(it.rate * 100) or dim,
    }
end

local function linkOf(it)
    local link = it.id and select(2, (C_Item and C_Item.GetItemInfo or GetItemInfo)(it.id))
    return link or ("[" .. it.name .. "]")
end

local function hover(row)
    local it = row.item
    if not (it and GameTooltip) then
        return
    end
    GameTooltip:SetOwner(row.frame, "ANCHOR_RIGHT")
    if it.id and GameTooltip.SetItemByID then
        GameTooltip:SetItemByID(it.id)
    else
        GameTooltip:SetText(it.name)
    end
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine(("bought %d for %s; sold %d for %s net; expired %d"):format(it.bought, ns.money(it.spent),
        it.sold, ns.money(it.net), it.expired), 1, 1, 1)
    if it.matched > 0 then
        GameTooltip:AddLine(("profit on %d sniper buys sold: %s"):format(it.matched, signed(it.profit)), 1, 1, 1)
    end
    if it.left > 0 then
        GameTooltip:AddLine(("unsold: %d, %s at cost"):format(it.left, ns.money(it.stock)), 1, 1, 1)
    end
    if it.de > 0 then
        GameTooltip:AddLine(("disenchanted: %d"):format(it.de), 1, 1, 1)
    end
    GameTooltip:AddLine("click: search the AH; shift-click: link in chat", 0.6, 0.6, 0.6)
    GameTooltip:Show()
end

local function makeRow(i, above)
    local row = {}
    local f = CreateFrame("Button", nil, frame)
    row.frame = f
    f:SetSize(W.WIDTH - 24, W.ROW_H)
    f:SetPoint("TOPLEFT", above, "BOTTOMLEFT", 0, i == 1 and -3 or 0)
    local bg = f:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(1, 1, 1, i % 2 == 0 and 0.035 or 0)
    local hl = f:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    hl:SetColorTexture(1, 0.82, 0, 0.08)
    row.icon = f:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(16, 16)
    row.icon:SetPoint("LEFT", 2, 0)
    row.cells = {}
    for _, c in ipairs(COLS) do
        local t = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        t:SetPoint("LEFT", c.x, 0)
        t:SetWidth(c.w)
        t:SetJustifyH(c.j)
        if t.SetWordWrap then
            t:SetWordWrap(false)
        end
        row.cells[c.key] = t
    end
    f:RegisterForClicks("LeftButtonUp")
    f:SetScript("OnClick", function()
        local it = row.item
        if not it then
            return
        end
        if IsModifiedClick and IsModifiedClick() and HandleModifiedItemClick then
            HandleModifiedItemClick(linkOf(it))
        else
            ns.UI.searchAH({ id = it.id, name = it.name })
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
    return row
end

local function fill(row, it, note)
    row.item = it
    if not it then
        row.icon:SetTexture(nil)
        for k, t in pairs(row.cells) do
            t:SetText(k == "name" and note or "")
        end
        return
    end
    row.icon:SetTexture(it.id and GetItemIcon and GetItemIcon(it.id) or nil)
    local cells = W.cells(it)
    for k, t in pairs(row.cells) do
        t:SetText(cells[k])
    end
end

local function make()
    local main = ns.UI.frame()
    frame = CreateFrame("Frame", "ForeverSniperLedger", main, "BasicFrameTemplateWithInset")
    frame:SetSize(W.WIDTH, 120 + W.ROWS * W.ROW_H) -- summary, the table, its footer, the sell bar
    frame:SetPoint("TOP", main, "BOTTOM", 0, -2) -- docked: moves, shows and hides with the sniper window
    frame:EnableMouse(true)
    local title = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    title:SetPoint("TOP", 0, -5)
    title:SetText("Ledger")
    local close = frame.CloseButton
    if type(close) == "table" and close.SetScript then
        close:SetScript("OnClick", function() -- closed by hand: stays closed next time
            W.show(false)
        end)
    end
    sumText = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    sumText:SetPoint("TOPLEFT", 12, -30)
    sumText:SetWidth(W.WIDTH - 24)
    sumText:SetJustifyH("LEFT")
    local head = CreateFrame("Frame", nil, frame)
    head:SetSize(W.WIDTH - 24, 14)
    head:SetPoint("TOPLEFT", sumText, "BOTTOMLEFT", 0, -6)
    heads = {}
    for _, c in ipairs(COLS) do
        local b = CreateFrame("Button", nil, head)
        b:SetSize(c.w, 14)
        b:SetPoint("LEFT", c.x, 0)
        local t = b:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        t:SetAllPoints()
        t:SetJustifyH(c.j)
        b.label = t
        b:SetScript("OnClick", function()
            W.sortBy(c.key)
        end)
        heads[c.key] = b
    end
    local rule = head:CreateTexture(nil, "ARTWORK")
    rule:SetColorTexture(1, 0.82, 0, 0.25)
    rule:SetPoint("TOPLEFT", head, "BOTTOMLEFT", 0, -1)
    rule:SetPoint("TOPRIGHT", head, "BOTTOMRIGHT", 0, -1)
    rule:SetHeight(1)
    rows = {}
    for i = 1, W.ROWS do
        rows[i] = makeRow(i, i == 1 and head or rows[i - 1].frame)
    end
    footText = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    footText:SetPoint("BOTTOMLEFT", 12, 38)
    footText:SetWidth(W.WIDTH - 24)
    footText:SetJustifyH("LEFT")
    -- the sell bar: Post next and Cancel next (key bindings too), each showing what a press does
    local function bar(label, x, w, tw, fn)
        local b = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
        b:SetSize(w, 22)
        b:SetPoint("BOTTOMLEFT", x, 9)
        b:SetText(label)
        b:SetScript("OnClick", fn)
        -- the pointer on the button: a press is coming, other searches wait (AH.hold)
        local t = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        t:SetPoint("LEFT", b, "RIGHT", 6, 0)
        t:SetWidth(tw)
        t:SetHeight(W.BAR_TEXT_H)
        t:SetJustifyH("LEFT")
        -- 0.2.75: two lines when long (the bar's height holds two small lines), then cut off
        if t.SetJustifyV then
            t:SetJustifyV("MIDDLE")
        end
        if t.SetWordWrap then
            t:SetWordWrap(true)
        end
        if t.SetMaxLines then
            t:SetMaxLines(2)
        end
        -- 0.2.74: the whole text in a tooltip (a long one is cut off on the bar), from the button
        -- or the text itself
        local function tip(owner)
            if GameTooltip then
                GameTooltip:SetOwner(owner, "ANCHOR_TOP")
                GameTooltip:SetText(label, 1, 1, 1)
                GameTooltip:AddLine(t:GetText() or "", nil, nil, nil, true)
                GameTooltip:Show()
            end
        end
        local function untip()
            if GameTooltip then
                GameTooltip:Hide()
            end
        end
        b:SetScript("OnEnter", function(self)
            ns.AH.hold("sell", W.HOVER_HOLD)
            tip(self)
        end)
        b:SetScript("OnLeave", function()
            ns.AH.release()
            untip()
        end)
        local hit = CreateFrame("Frame", nil, frame)
        hit:SetAllPoints(t)
        hit:EnableMouse(true)
        hit:SetScript("OnEnter", tip)
        hit:SetScript("OnLeave", untip)
        return b, t, hit
    end
    -- 0.2.75: the bar split in two halves (Cancel next from the middle), each text as wide as its
    -- half leaves: about 255 px each instead of 196 for Post next's
    local mid = W.WIDTH / 2
    W.postButton, postText, W.postHit = bar("Post next", 10, 80, mid - 96 - 8, function()
        ns.Sell.postPress() -- a click is a hardware event, like the key binding
    end)
    W.cancelButton, cancelText, W.cancelHit = bar("Cancel next", mid, 90, W.WIDTH - (mid + 96) - 12, function()
        ns.Sell.cancelPress()
    end)
    W.postLabel, W.cancelLabel = postText, cancelText
    -- Disenchant next covers Post next while there is something to disenchant (DE.place)
    local function place()
        ns.DE.place()
    end
    frame:SetScript("OnShow", place)
    frame:SetScript("OnHide", place)
    if main.HookScript then
        main:HookScript("OnDragStop", place)
    end
    frame:EnableMouseWheel(true)
    frame:SetScript("OnMouseWheel", function(_, delta)
        W.scroll(-delta * 3)
    end)
end

function W.sortBy(key)
    if W.sortKey == key then
        W.sortDesc = not W.sortDesc
    else
        W.sortKey, W.sortDesc = key, key ~= "name" -- names A-Z first, numbers largest first
    end
    W.sort()
    W.offset = 0
    W.refresh()
end

function W.scroll(by)
    W.offset = math.max(0, math.min(W.offset + by, #list - W.ROWS))
    W.refresh()
end

function W.isShown()
    return frame ~= nil and frame:IsShown()
end

function W.show(on)
    if on and not frame then
        make()
    end
    if frame then
        frame:SetShown(on)
    end
    ns.db.ledgerOpen = on and true or nil
    W.refresh()
end

function W.toggle()
    W.show(not W.isShown())
end

function W.changed()
    dirty = true
    W.refresh()
end

function W.refresh()
    if not W.isShown() then
        return
    end
    load()
    W.offset = math.max(0, math.min(W.offset, #list - W.ROWS))
    sumText:SetText(W.summary(totals))
    for _, c in ipairs(COLS) do
        local mark = c.key == W.sortKey and (W.sortDesc and " v" or " ^") or ""
        heads[c.key].label:SetText(c.title .. mark)
    end
    for i = 1, W.ROWS do
        fill(rows[i], list[W.offset + i], i == 1 and #list == 0
            and "|cff888888nothing yet: buys show here as you make them, sales and expiries when you open the mailbox|r" or nil)
    end
    if ns.Sell then
        postText:SetText(ns.Sell.postText())
        cancelText:SetText(ns.Sell.cancelText())
    end
    footText:SetText(#list > W.ROWS and ("items %d-%d of %d (mouse wheel scrolls); last %d days"):format(W.offset + 1,
        math.min(W.offset + W.ROWS, #list), #list, ns.Ledger.KEEP_DAYS)
        or ("%d items; last %d days"):format(#list, ns.Ledger.KEEP_DAYS))
end

return W
