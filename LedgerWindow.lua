-- The ledger window: docked under the sniper window (it moves, shows and hides with it). A summary,
-- then one row per item: bought, then where those units went (sold on the AH, sold to a vendor,
-- disenchanted, still unsold), spent, sales net, profit and sell-through. Click a column title to sort (again: the other way); the mouse wheel scrolls.
-- Click a row to search the AH for it, shift-click to link it, hover for its tooltip and details.
-- It is built from the saved ledger only when the ledger changes (a buy, the mailbox, a disenchant).
local _, ns = ...
local W = {}
ns.LedgerWindow = W

local K = ns.Skin
W.ROWS, W.ROW_H = 10, 22
W.WIDTH = 760
W.BAR_TEXT_H = 26 -- the sell bar's texts: two small lines
W.HOVER_HOLD = 10 -- seconds other searches wait while the pointer is on Post next or Cancel next
W.TILES_TOP, W.TILES_H = -(32 + 1), 58
local COLS = {
    { key = "name", title = "Item", x = 30, w = 176, j = "LEFT" },
    { key = "bought", title = "Bought", x = 210, w = 48, j = "RIGHT" },
    { key = "ah", title = "AH", x = 262, w = 38, j = "RIGHT", tag = "market" }, -- room for the sort arrow
    { key = "vendor", title = "Vendor", x = 304, w = 48, j = "RIGHT", tag = "vendor" },
    { key = "de", title = "DE'd", x = 356, w = 38, j = "RIGHT", tag = "de" },
    { key = "left", title = "Unsold", x = 398, w = 42, j = "RIGHT" },
    { key = "spent", title = "Spent", x = 444, w = 62, j = "RIGHT" },
    { key = "net", title = "Sales net", x = 510, w = 70, j = "RIGHT" },
    { key = "profit", title = "Profit", x = 584, w = 72, j = "RIGHT" },
    { key = "rate", title = "Sells", x = 660, w = 40, j = "RIGHT" },
}
W.COLS = COLS
W.NO_ICON = "Interface\\Icons\\INV_Misc_QuestionMark" -- an item the client doesn't know yet
W.loading = {} -- items whose quality the game is loading: the rows redraw when one arrives

-- An item's quality (its name's colour): nil while the game hasn't loaded the item, which is then
-- asked for (once in 10 minutes, ns.requestLoad) and redrawn when it arrives (W.onItemInfo).
function W.quality(id)
    if not id then
        return nil
    end
    local q = C_Item and C_Item.GetItemQualityByID and C_Item.GetItemQualityByID(id)
    if q == nil then
        q = select(3, (C_Item and C_Item.GetItemInfo or GetItemInfo)(id))
    end
    if q == nil then
        W.loading[id] = true
        ns.requestLoad(id)
    end
    return q
end

function W.onItemInfo(id)
    if W.loading[id] then
        W.loading[id] = nil
        W.refresh() -- ten rows: redrawn from the list already built, the ledger isn't read again
    end
end
W.sortKey, W.sortDesc = "profit", true
W.offset = 0
-- The tabs: which items the table shows (counts in their titles), and the search box's text.
W.TABS = {
    { key = "all", title = "All", keep = function(it) return not it.folded end },
    { key = "unsold", title = "Unsold", keep = function(it) return it.left > 0 end },
    { key = "sold", title = "Sold", keep = function(it) return it.sold > 0 or it.waitN > 0 end },
    { key = "de", title = "Disenchanted", keep = function(it) return it.de > 0 or it.deGot > 0 end },
    { key = "vendor", title = "Vendor", keep = function(it) return it.vendor > 0 end },
}
W.tab, W.find = "all", ""
local frame, footText, rows, heads, postText, cancelText, bar, barUp, barDown, tiles, deText, tabButtons, findBox
local list, totals = {}, nil
local shown = {} -- the rows the tab and search leave
local dirty = true

W.DE_COLOR = "|cffc080ff" -- disenchanting: the items, their materials, the cost carried between
local function de(text)
    return W.DE_COLOR .. text .. "|r"
end

local function signed(c)
    if c > 0 then
        return "|cff40ff40+" .. ns.money(c) .. "|r"
    elseif c < 0 then
        return "|cffff5050-" .. ns.money(-c) .. "|r"
    end
    return ns.money(0)
end
W.signed = signed

-- What a column sorts by: what its cells show (a material's own sales, not those moved to the
-- disenchanted items' rows).
W.SORT_FIELD = { ah = "ownAH", vendor = "ownVendor", net = "shownNet" }
function W.sort()
    local k, desc = W.SORT_FIELD[W.sortKey] or W.sortKey, W.sortDesc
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
-- The items the tab and the search box leave.
function W.filter()
    local keep
    for _, t in ipairs(W.TABS) do
        if t.key == W.tab then
            keep = t.keep
        end
    end
    local find = W.find ~= "" and W.find:lower() or nil
    shown = {}
    for _, it in ipairs(list) do
        if (not keep or keep(it)) and (not find or it.name:lower():find(find, 1, true)) then
            shown[#shown + 1] = it
        end
    end
    return shown
end

-- How many items each tab holds.
function W.tabCounts()
    local n = {}
    for _, t in ipairs(W.TABS) do
        local c = 0
        for _, it in ipairs(list) do
            if not t.keep or t.keep(it) then
                c = c + 1
            end
        end
        n[t.key] = c
    end
    return n
end

local function load()
    if dirty then
        list, totals = ns.Ledger.items()
        W.sort()
        W.filter()
        W.counts = W.tabCounts()
        dirty = false
    end
end

function W.list()
    load()
    return list, totals
end

function W.shown()
    load()
    return shown
end

-- The six tiles: { label, value, sub } (values with the AH's coin icons), and each one's tooltip.
function W.tiles(t)
    local mail = t.waitN > 0
    return {
        { label = "Profit", value = signed(t.profit), sub = "7 days: " .. signed(t.week),
            tip = "Sales net (and gold in the mail, less the AH cut) against what the items cost; lost deposits count against it." },
        { label = "Spent", value = ns.money(t.spent), sub = ("on %d items"):format(t.units) },
        { label = "Sold", value = ns.money(t.net), sub = ("%d sold, net%s"):format(t.sales,
            t.otherN > 0 and (" \194\183 %d other"):format(t.otherN) or ""),
            tip = t.otherN > 0 and ("other sales (not bought by the sniper, not in the profit): %d for %s"):format(t.otherN,
                ns.money(t.otherNet)) or nil },
        { label = "Unsold", value = ns.money(t.stock), sub = ("%d items, at cost"):format(t.left) },
        { label = "To vendors", value = t.vendorN > 0 and ns.money(t.vendorNet) or "-",
            sub = t.vendorN > 0 and ("%d sold"):format(t.vendorN) or "none" },
        { label = "In the mail", value = mail and (K.HEX.amber .. "about " .. ns.money(t.waitNet) .. "|r") or "-",
            sub = mail and ("%d sold, not collected"):format(t.waitN) or "open mailbox to update", -- short: fits the tile
            tip = "Sold, the gold waiting in your mailbox: its price less the AH cut, until you open the mailbox." },
    }
end

-- The disenchanting strip ("" when nothing was disenchanted).
function W.deLine(t)
    if t.deN == 0 then
        return ""
    end
    return ("%d items for %s: %d materials \194\183 %d sold for %s net \194\183 %d unsold (%s at cost)    profit %s")
        :format(t.deN, ns.money(t.deCost), t.matGot, t.matSold, ns.money(t.matNet), t.matLeft, ns.money(t.matStock),
            signed(t.matProfit))
end

function W.summary(t)
    local l1 = ("Profit %s  (7 days %s)   spent %s on %d   sold %d for %s net"):format(signed(t.profit),
        signed(t.week), ns.money(t.spent), t.units, t.sales, ns.money(t.net))
    local parts = { ("Unsold %d (%s at cost)"):format(t.left, ns.money(t.stock)) }
    if t.vendorN > 0 then
        parts[#parts + 1] = ("to vendors %d (%s)"):format(t.vendorN, ns.money(t.vendorNet))
    end
    if t.waitN > 0 then
        parts[#parts + 1] = ("|cffffd100sold, gold in the mail %d (about %s)|r"):format(t.waitN, ns.money(t.waitNet))
    end
    if t.otherN > 0 then
        parts[#parts + 1] = ("other sales %d (%s)"):format(t.otherN, ns.money(t.otherNet))
    end
    parts[#parts + 1] = "|cff888888open the mailbox to update|r"
    local text = l1 .. "\n" .. table.concat(parts, "   ")
    if t.deN > 0 then
        -- the disenchanting line: the items' cost, what their materials did
        text = text .. "\n" .. ("%sDisenchanted %d for %s:|r %d materials, %d sold for %s net, profit %s; %d unsold (%s at cost)")
            :format(W.DE_COLOR, t.deN, ns.money(t.deCost), t.matGot, t.matSold, ns.money(t.matNet), signed(t.matProfit),
                t.matLeft, ns.money(t.matStock))
    end
    return text
end

-- One item's cells. Each amount shows in one place: a disenchanted item's row holds what its
-- materials did (purple: Sales net and Profit from them); a material's row holds only its own
-- (units bought, other sales, units still held).
function W.cells(it)
    local q = W.quality(it.id)
    local c = q and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[q]
    local hex = c and c.hex or "|cffffffff"
    local dim = "|cff666666-|r"
    -- Sales net: its own sales (white; amber while gold is in the mail) and its materials' (purple),
    -- as one sum when it has both (the tooltip splits it), so Sales net less Spent is its profit
    local own, mats = it.ownNet + it.waitNet, (it.matSold or 0) > 0 and it.matNet or 0
    local netText = dim
    if own > 0 or it.waitNet > 0 then
        netText = ns.money(own + mats)
        netText = it.waitNet > 0 and "|cffffd100" .. netText .. "|r" or netText
    elseif mats > 0 then
        netText = de(ns.money(mats))
    elseif it.deMissing then
        netText = "|cff9aa3adnot recorded|r"
    end
    local mine = it.matched - (it.deUsed or 0) > 0 or it.waitN > 0 or (it.matSold or 0) > 0 or it.lost > 0
        or (it.deGot > 0 and it.profit ~= 0)
    return {
        name = hex .. "[" .. it.name .. "]|r",
        bought = it.bought > 0 and tostring(it.bought) or dim,
        ah = it.ownAH > 0 and (it.waitN > 0 and "|cffffd100" .. it.ownAH .. "|r" or tostring(it.ownAH)) or dim,
        vendor = it.ownVendor > 0 and tostring(it.ownVendor) or dim,
        de = it.de > 0 and de(tostring(it.de)) or dim,
        left = it.left > 0 and tostring(it.left) or dim,
        spent = it.spent > 0 and ns.money(it.spent) or dim,
        net = netText,
        profit = mine and signed(it.profit) or dim,
        rate = it.rate and ("%.0f%%"):format(it.rate * 100) or dim,
    }
end

-- One item's tooltip lines: where its numbers come from.
function W.details(it)
    local out = {}
    local function add(fmt, ...)
        out[#out + 1] = fmt:format(...)
    end
    add("bought %d for %s; sold %d for %s net; expired %d", it.bought, ns.money(it.spent), it.sold, ns.money(it.net),
        it.expired)
    if it.vendor > 0 then
        add("of those, %d sold to a vendor for %s", it.vendor, ns.money(it.vendorNet))
    end
    if it.waitN > 0 then
        add("|cffffd100sold %d more, gold in the mail: about %s (price less the AH cut)|r", it.waitN, ns.money(it.waitNet))
    end
    if it.deMissing then
        add("|cff9aa3addisenchanted %d, but no materials were recorded (disenchanted before 0.2.63, or the"
            .. " loot wasn't seen): their sales show on the material's row, as other sales|r", it.de)
    elseif it.de > 0 then
        add(de("disenchanted %d (worth about %s in materials then)"), it.de, ns.money(it.deValue))
        if it.mats then
            local m = {}
            for _, x in ipairs(it.mats) do
                m[#m + 1] = ("%s x%d (%d sold)"):format(x.name, x.qty, x.sold)
            end
            add(de("its materials: %s"), table.concat(m, ", "))
            if it.matSold > 0 then
                add(de("they sold for about %s net: profit %s, counted on this row"), ns.money(it.matNet),
                    signed(it.matProfit))
            end
        end
    end
    if it.deGot > 0 then
        local f = {}
        for name, n in pairs(it.froms or {}) do
            f[#f + 1] = ("%s x%d"):format(name, n)
        end
        table.sort(f)
        add(de("%d from disenchanting %s; they carry those items' cost, %s"), it.deGot, table.concat(f, ", "),
            ns.money(it.deCost))
        if (it.deUsed or 0) > 0 then
            add(de("%d of those sold for %s net: shown on the disenchanted items' rows, with their profit (%s)"),
                it.deUsed, ns.money(it.netMoved or 0), signed(it.matDone or 0))
        end
        if it.sold - (it.deUsed or 0) > 0 then
            add("this row: the other %d sold (bought by the sniper, or other sales)", it.sold - (it.deUsed or 0))
        end
    end
    if it.lost > 0 then
        add("deposits lost (expired or cancelled): %s", ns.money(it.lost))
    end
    if it.matched > 0 or it.waitN > 0 or (it.matSold or 0) > 0 then
        add("profit: %s", signed(it.profit))
    end
    if it.left > 0 then
        add("unsold: %d, %s at cost", it.left, ns.money(it.stock))
    end
    return out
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
    for _, line in ipairs(W.details(it)) do
        GameTooltip:AddLine(ns.coinify(line), 1, 1, 1, true)
    end
    GameTooltip:AddLine("click: search the AH; shift-click: link in chat", 0.6, 0.6, 0.6)
    GameTooltip:AddLine("shift-right-click: remove from the ledger (/snipe ledger undo puts it back)", 0.6, 0.6, 0.6)
    GameTooltip:Show()
end

local function makeRow(i, above)
    local row = {}
    local f = CreateFrame("Button", nil, frame)
    row.frame = f
    f:SetSize(W.WIDTH - 24, W.ROW_H)
    f:SetPoint("TOPLEFT", above, "BOTTOMLEFT", 0, i == 1 and -2 or 0)
    if i % 2 == 0 then
        K.fill(f, K.C.rowAlt):SetAllPoints()
    end
    local hl = f:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    hl:SetColorTexture(K.C.hover[1], K.C.hover[2], K.C.hover[3], K.C.hover[4])
    K.edge(f, "BOTTOM", { 0.122, 0.137, 0.161, 1 })
    row.iconBorder = K.fill(f, K.C.line, "BORDER")
    row.iconBorder:SetSize(18, 18)
    row.iconBorder:SetPoint("LEFT", 6, 0)
    row.icon = f:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(16, 16)
    row.icon:SetPoint("CENTER", row.iconBorder, "CENTER")
    row.icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
    row.cells = {}
    for _, c in ipairs(COLS) do
        local t = K.text(f, 13, nil, c.j)
        t:SetPoint("LEFT", c.x, 0)
        t:SetWidth(c.w)
        t:SetWordWrap(false) -- a long name is cut short with "...", never a second line
        row.cells[c.key] = t
    end
    f:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    f:SetScript("OnClick", function(_, button)
        local it = row.item
        if not it then
            return
        end
        if button == "RightButton" then
            if IsShiftKeyDown and IsShiftKeyDown() then
                W.remove(it)
            end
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
    f:EnableMouseWheel(true)
    f:SetScript("OnMouseWheel", function(_, delta)
        W.scroll(-delta * 3)
    end)
    return row
end

local function fill(row, it, note)
    row.item = it
    if not it then
        row.icon:SetTexture(nil)
        row.iconBorder:Hide()
        for k, t in pairs(row.cells) do
            t:SetText(k == "name" and note or "")
        end
        return
    end
    row.icon:SetTexture(ns.itemIcon(it.id) or W.NO_ICON)
    local q = W.quality(it.id)
    local qc = q and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[q]
    row.iconBorder:SetColorTexture(qc and qc.r or 0.3, qc and qc.g or 0.33, qc and qc.b or 0.37, 1)
    row.iconBorder:Show()
    local cells = W.cells(it)
    for k, t in pairs(row.cells) do
        t:SetText(ns.coinify(cells[k]))
    end
end

local function make()
    local main = ns.UI.frame()
    frame = CreateFrame("Frame", "ForeverSniperLedger", main)
    frame:SetSize(W.WIDTH, -W.TILES_TOP + W.TILES_H + 26 + 32 + 22 + W.ROWS * W.ROW_H + 26 + 50)
    frame:SetPoint("TOP", main, "BOTTOM", 0, -4) -- docked: moves, shows and hides with the sniper window
    frame:EnableMouse(true)
    K.panel(frame)
    frame.alarm = K.alarm(frame, ns.UI.ALARM_TEXT)
    K.titleBar(frame, "Ledger", function() -- closed by hand: stays closed next time
        W.show(false)
    end)
    local _, t = K.tiles(frame, 6, W.TILES_H, W.TILES_TOP, W.WIDTH)
    tiles = t
    for _, tile in ipairs(tiles) do
        tile:EnableMouse(true)
        tile:SetScript("OnEnter", function(self)
            if GameTooltip and self.tip then
                GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
                GameTooltip:SetText(self.tipTitle or "", 1, 1, 1)
                GameTooltip:AddLine(ns.coinify(self.tip), nil, nil, nil, true)
                GameTooltip:Show()
            end
        end)
        tile:SetScript("OnLeave", function()
            if GameTooltip then
                GameTooltip:Hide()
            end
        end)
    end
    -- the disenchanting strip
    local strip = CreateFrame("Frame", nil, frame)
    strip:SetPoint("TOPLEFT", 1, W.TILES_TOP - W.TILES_H)
    strip:SetPoint("TOPRIGHT", -1, W.TILES_TOP - W.TILES_H)
    strip:SetHeight(26)
    K.fill(strip, { 0.090, 0.078, 0.122, 1 }):SetAllPoints()
    K.edge(strip, "BOTTOM")
    local deTag = K.tag(strip)
    deTag:SetPoint("LEFT", 12, 0)
    K.setTag(deTag, "Disenchanted", K.TAGS.de[2], K.TAGS.de[3])
    deText = K.text(strip, 12, { 0.81, 0.77, 0.90 })
    deText:SetPoint("LEFT", deTag, "RIGHT", 8, 0)
    deText:SetPoint("RIGHT", -12, 0)
    W.strip = strip
    -- the tabs and the search box
    local tabsTop = W.TILES_TOP - W.TILES_H - 26 - 4
    tabButtons = {}
    local prev
    for _, tab in ipairs(W.TABS) do
        local b = CreateFrame("Button", nil, frame)
        b:SetHeight(26)
        b.text = K.text(b, 13, K.C.muted, "CENTER")
        b.text:SetPoint("CENTER", 0, 1)
        b.line = K.fill(b, K.C.gold, "ARTWORK")
        b.line:SetPoint("BOTTOMLEFT")
        b.line:SetPoint("BOTTOMRIGHT")
        b.line:SetHeight(2)
        local hl = b:CreateTexture(nil, "HIGHLIGHT")
        hl:SetAllPoints()
        hl:SetColorTexture(1, 1, 1, 0.04)
        if prev then
            b:SetPoint("LEFT", prev, "RIGHT", 2, 0)
        else
            b:SetPoint("TOPLEFT", 12, tabsTop)
        end
        b:SetScript("OnClick", function()
            W.setTab(tab.key)
        end)
        tabButtons[tab.key] = b
        prev = b
    end
    findBox = CreateFrame("EditBox", "ForeverSniperLedgerFind", frame)
    findBox:SetSize(170, 22)
    findBox:SetPoint("TOPRIGHT", -12, tabsTop - 2)
    findBox:SetAutoFocus(false)
    findBox:SetFont(K.FONT, 12, "")
    findBox:SetTextColor(K.C.text[1], K.C.text[2], K.C.text[3])
    findBox:SetTextInsets(8, 8, 0, 0)
    K.fill(findBox, { 0.106, 0.118, 0.137, 1 }):SetAllPoints()
    for _, side in ipairs({ "TOP", "BOTTOM", "LEFT", "RIGHT" }) do
        K.edge(findBox, side, { 0.208, 0.231, 0.267, 1 })
    end
    local hint = K.text(findBox, 12, K.C.muted)
    hint:SetPoint("LEFT", 8, 0)
    hint:SetText("Find item")
    findBox:SetScript("OnTextChanged", function(self)
        local text = self:GetText() or ""
        hint:SetShown(text == "")
        W.setFind(text)
    end)
    findBox:SetScript("OnEscapePressed", function(self)
        self:SetText("")
        self:ClearFocus()
    end)
    findBox:SetScript("OnEnterPressed", function(self)
        self:ClearFocus()
    end)
    -- the column titles (click: sort), then a rule
    local head = CreateFrame("Frame", nil, frame)
    head:SetSize(W.WIDTH - 24, 22)
    head:SetPoint("TOPLEFT", 12, tabsTop - 32)
    K.edge(head, "TOP")
    K.edge(head, "BOTTOM")
    heads = {}
    W.heads = heads
    for _, c in ipairs(COLS) do
        local b = CreateFrame("Button", nil, head)
        b:SetSize(c.w, 20)
        b:SetPoint("LEFT", c.x, 0)
        local t = K.label(b, c.title, c.j)
        if c.tag then
            -- a coloured tag, like the rows' deal types; the sort arrow to its left
            local tag, colour = K.tag(b), K.TAGS[c.tag]
            tag:SetPoint("RIGHT", 0, 0)
            K.setTag(tag, c.title, colour[2], colour[3])
            b.tag = tag
            t:SetPoint("RIGHT", tag, "LEFT", -2, 0)
        else
            t:SetAllPoints()
        end
        b.label = t
        b:SetScript("OnClick", function()
            W.sortBy(c.key)
        end)
        heads[c.key] = b
    end
    rows = {}
    for i = 1, W.ROWS do
        rows[i] = makeRow(i, i == 1 and head or rows[i - 1].frame)
    end
    W.rows = rows
    -- the scroll bar, at the rows' right edge (the columns end before it): a knob to drag, the
    -- track to click; shown only when there are more items than rows
    bar = CreateFrame("Slider", nil, frame)
    W.bar = bar
    bar:SetOrientation("VERTICAL")
    bar:SetWidth(6)
    bar:SetPoint("TOPRIGHT", rows[1].frame, "TOPRIGHT", -2, -2)
    bar:SetPoint("BOTTOMRIGHT", rows[W.ROWS].frame, "BOTTOMRIGHT", -2, 2)
    bar:SetFrameLevel(rows[1].frame:GetFrameLevel() + 2)
    K.fill(bar, { 0.106, 0.118, 0.137, 1 }):SetAllPoints()
    local knob = bar:CreateTexture(nil, "OVERLAY")
    knob:SetColorTexture(0.40, 0.43, 0.47, 1)
    knob:SetSize(6, 28)
    bar:SetThumbTexture(knob)
    bar:SetValueStep(1)
    if bar.SetObeyStepOnDrag then
        bar:SetObeyStepOnDrag(true)
    end
    -- (refresh setting the value fires this too: the same offset, so scrollTo does nothing)
    bar:SetScript("OnValueChanged", function(_, value)
        W.scrollTo(math.floor(value + 0.5))
    end)
    bar:EnableMouseWheel(true)
    bar:SetScript("OnMouseWheel", function(_, delta)
        W.scroll(-delta * 3)
    end)
    -- under the table: which items show, and the page buttons
    footText = K.text(frame, 12, K.C.muted)
    footText:SetPoint("TOPLEFT", rows[W.ROWS].frame, "BOTTOMLEFT", 0, -7)
    footText:SetWidth(W.WIDTH - 120)
    local function page(label, by)
        local b = K.button(frame, label, "secondary", 24, 20, function()
            W.scroll(by * W.ROWS)
        end)
        b.skinText:SetFont(K.FONT, 15, "")
        return b
    end
    barDown = page("\226\128\186", 1)
    barDown:SetPoint("TOPRIGHT", rows[W.ROWS].frame, "BOTTOMRIGHT", 0, -4)
    barUp = page("\226\128\185", -1)
    barUp:SetPoint("RIGHT", barDown, "LEFT", -4, 0)
    W.barUp, W.barDown = barUp, barDown
    -- the sell bar: Post next and Cancel next (key bindings too), each showing what a press does
    local bottom = CreateFrame("Frame", nil, frame)
    bottom:SetPoint("BOTTOMLEFT", 1, 1)
    bottom:SetPoint("BOTTOMRIGHT", -1, 1)
    bottom:SetHeight(46)
    K.fill(bottom, K.C.bar):SetAllPoints()
    K.edge(bottom, "TOP")
    local function sellButton(label, kind, x, w, tw, fn, more)
        local b = K.button(bottom, label, kind, w, 28, fn)
        b:SetPoint("LEFT", x, 0)
        -- the pointer on the button: a press is coming, other searches wait (AH.hold)
        local t = K.text(bottom, 12, K.C.muted)
        t:SetPoint("LEFT", b, "RIGHT", 8, 0)
        t:SetWidth(tw)
        t:SetHeight(W.BAR_TEXT_H)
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
                for _, line in ipairs(more and more() or {}) do
                    GameTooltip:AddLine(ns.coinify(line), 0.75, 0.75, 0.75, true)
                end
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
        local hit = CreateFrame("Frame", nil, bottom)
        hit:SetAllPoints(t)
        hit:EnableMouse(true)
        hit:SetScript("OnEnter", tip)
        hit:SetScript("OnLeave", untip)
        return b, t, hit
    end
    -- 0.2.75: the bar split in two halves (Cancel next from the middle), each text as wide as its half leaves
    local mid = W.WIDTH / 2
    W.postButton, postText, W.postHit = sellButton("Post next", "primary", 11, 92, mid - 92 - 11 - 8 - 12, function()
        ns.Sell.postPress() -- a click is a hardware event, like the key binding
    end, function()
        return ns.Sell.heldLines() -- each held item: why, and when it is checked again
    end)
    W.cancelButton, cancelText, W.cancelHit = sellButton("Cancel next", "secondary", mid, 100,
        W.WIDTH - mid - 100 - 8 - 12, function()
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

-- Shift-right-click on a row: the item comes out of the ledger (undo: /snipe ledger undo).
function W.remove(it)
    local n = ns.Ledger.remove(it.name)
    if n > 0 then
        if GameTooltip then
            GameTooltip:Hide()
        end
        ns.print(("removed %s from the ledger (%d records); /snipe ledger undo puts it back"):format(it.name, n))
    end
    return n
end

function W.setTab(key)
    if W.tab ~= key then
        W.tab, W.offset = key, 0
        load()
        W.filter()
        W.refresh()
    end
end

function W.setFind(text)
    text = text or ""
    if W.find ~= text then
        W.find, W.offset = text, 0
        load()
        W.filter()
        W.refresh()
    end
end

function W.sortBy(key)
    if W.sortKey == key then
        W.sortDesc = not W.sortDesc
    else
        W.sortKey, W.sortDesc = key, key ~= "name" -- names A-Z first, numbers largest first
    end
    W.sort()
    W.filter()
    W.offset = 0
    W.refresh()
end

function W.scrollTo(offset)
    offset = math.max(0, math.min(offset, #shown - W.ROWS))
    if offset ~= W.offset then
        W.offset = offset
        W.refresh()
    end
end

function W.scroll(by)
    W.scrollTo(W.offset + by)
end

function W.frame()
    return frame
end

-- The red full-scan warning (UI.step, every frame).
function W.setAlarm(on)
    if frame and frame.alarm:IsShown() ~= on then
        frame.alarm:SetShown(on)
    end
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
    W.offset = math.max(0, math.min(W.offset, #shown - W.ROWS))
    for i, info in ipairs(W.tiles(totals)) do
        local tile = tiles[i]
        tile.label:SetText(info.label:upper())
        tile.value:SetText(ns.coinify(info.value))
        tile.sub:SetText(ns.coinify(info.sub))
        tile.tip, tile.tipTitle = info.tip, info.label
    end
    local deLine = W.deLine(totals)
    deText:SetText(deLine ~= "" and ns.coinify(deLine) or "|cff9aa3adno bought gear disenchanted yet|r")
    local counts = W.counts
    for _, tab in ipairs(W.TABS) do
        local b = tabButtons[tab.key]
        local on = tab.key == W.tab
        b.text:SetText(("%s %s%d|r"):format(tab.title, K.HEX.muted, counts[tab.key]))
        local c = on and K.C.text or K.C.muted
        b.text:SetTextColor(c[1], c[2], c[3])
        b.line:SetShown(on)
        local tw = b.text:GetStringWidth()
        b:SetWidth((type(tw) == "number" and tw or 60) + 20)
    end
    for _, c in ipairs(COLS) do
        local mark = c.key == W.sortKey and (W.sortDesc and " \226\150\188" or " \226\150\178") or ""
        heads[c.key].label:SetText(c.tag and mark or c.title:upper() .. mark)
    end
    local empty = #list == 0
        and "|cff9aa3adnothing yet: buys show here as you make them, sales and expiries when you open the mailbox|r"
        or "|cff9aa3adno items match|r"
    for i = 1, W.ROWS do
        fill(rows[i], shown[W.offset + i], i == 1 and #shown == 0 and empty or nil)
    end
    if ns.Sell then
        postText:SetText(ns.coinify(ns.Sell.postText()))
        cancelText:SetText(ns.coinify(ns.Sell.cancelText()))
    end
    local most = math.max(0, #shown - W.ROWS)
    bar:SetShown(most > 0)
    barUp:SetShown(most > 0)
    barDown:SetShown(most > 0)
    if most > 0 then
        bar:SetMinMaxValues(0, most)
        bar:SetValue(W.offset)
        barUp:SetEnabled(W.offset > 0)
        barDown:SetEnabled(W.offset < most)
    end
    footText:SetText(#shown > W.ROWS and ("Items %d-%d of %d (wheel, bar or arrows) \194\183 last %d days"):format(W.offset + 1,
        math.min(W.offset + W.ROWS, #shown), #shown, ns.Ledger.KEEP_DAYS)
        or ("%d items \194\183 last %d days"):format(#shown, ns.Ledger.KEEP_DAYS))
end

return W
