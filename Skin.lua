-- The windows' look: flat dark panels with thin borders, one gold accent, the game's Arial Narrow
-- for text and Friz Quadrata for titles. Only colour textures and the game's own fonts: no art files.
local _, ns = ...
local K = {}
ns.Skin = K

K.FONT = "Fonts\\ARIALN.TTF"
K.TITLE_FONT = "Fonts\\FRIZQT__.TTF"
K.C = {
    bg = { 0.071, 0.078, 0.094, 0.97 }, -- the window
    bar = { 0.098, 0.110, 0.129, 1 }, -- title and bottom bars
    tile = { 0.082, 0.090, 0.106, 1 }, -- status tiles
    line = { 0.180, 0.200, 0.231, 1 }, -- borders and rules
    rowAlt = { 1, 1, 1, 0.025 }, -- every other row
    hover = { 0.851, 0.643, 0.255, 0.10 },
    text = { 0.90, 0.91, 0.92 },
    muted = { 0.60, 0.64, 0.68 },
    gold = { 0.851, 0.643, 0.255 },
    green = { 0.44, 0.86, 0.59 },
    red = { 1.00, 0.48, 0.42 },
    amber = { 1.00, 0.82, 0.30 },
}
K.HEX = { muted = "|cff9aa3ad", green = "|cff6fdc96", red = "|cffff7a6b", amber = "|cffffd14d", gold = "|cffd9a441",
    text = "|cffe6e8eb" }
-- Tags: text colour, background
K.TAGS = {
    market = { "Resale", { 0.61, 0.78, 1.00 }, { 0.086, 0.149, 0.231 } },
    vendor = { "Vendor", { 0.94, 0.78, 0.45 }, { 0.180, 0.149, 0.082 } },
    disenchant = { "Disenchant", { 0.79, 0.66, 1.00 }, { 0.149, 0.114, 0.227 } },
    test = { "Test", { 0.70, 0.70, 0.70 }, { 0.150, 0.150, 0.150 } },
    de = { "", { 0.79, 0.66, 1.00 }, { 0.149, 0.114, 0.227 } },
}

function K.fill(f, c, layer, sub)
    local t = f:CreateTexture(nil, layer or "BACKGROUND", nil, sub)
    t:SetColorTexture(c[1], c[2], c[3], c[4] or 1)
    return t
end

-- A 1-pixel line along one edge of f ("TOP", "BOTTOM", "LEFT", "RIGHT").
function K.edge(f, side, c)
    local t = K.fill(f, c or K.C.line, "BORDER")
    if side == "TOP" or side == "BOTTOM" then
        t:SetPoint(side .. "LEFT")
        t:SetPoint(side .. "RIGHT")
        t:SetHeight(1)
    else
        t:SetPoint("TOP" .. side)
        t:SetPoint("BOTTOM" .. side)
        t:SetWidth(1)
    end
    return t
end

-- The window: its background and border.
function K.panel(f)
    K.fill(f, K.C.bg):SetAllPoints()
    for _, side in ipairs({ "TOP", "BOTTOM", "LEFT", "RIGHT" }) do
        K.edge(f, side)
    end
end

function K.text(parent, size, color, justify, font, layer)
    local t = parent:CreateFontString(nil, layer or "OVERLAY", "GameFontHighlightSmall")
    t:SetFont(font or K.FONT, size or 13, "")
    local c = color or K.C.text
    t:SetTextColor(c[1], c[2], c[3])
    t:SetJustifyH(justify or "LEFT")
    if t.SetWordWrap then
        t:SetWordWrap(false)
    end
    return t
end

-- A red warning over a window (0.2.114: a full scan the AH must stay open for): a thick red
-- border, a faint red tint and a red banner above the window. Hidden until shown; it takes no clicks.
K.ALARM_EDGE = 3
function K.alarm(f, text)
    local a = CreateFrame("Frame", nil, f)
    a:SetAllPoints()
    a:SetFrameLevel(f:GetFrameLevel() + 30) -- over the window's own parts
    local red = { 1, 0.15, 0.12, 1 }
    K.fill(a, { 1, 0, 0, 0.06 }, "BACKGROUND"):SetAllPoints()
    for _, side in ipairs({ "TOP", "BOTTOM", "LEFT", "RIGHT" }) do
        local t = K.fill(a, red, "OVERLAY")
        if side == "TOP" or side == "BOTTOM" then
            t:SetPoint(side .. "LEFT")
            t:SetPoint(side .. "RIGHT")
            t:SetHeight(K.ALARM_EDGE)
        else
            t:SetPoint("TOP" .. side)
            t:SetPoint("BOTTOM" .. side)
            t:SetWidth(K.ALARM_EDGE)
        end
    end
    local banner = K.fill(a, red, "OVERLAY")
    banner:SetPoint("BOTTOMLEFT", a, "TOPLEFT", 0, 0)
    banner:SetPoint("BOTTOMRIGHT", a, "TOPRIGHT", 0, 0)
    banner:SetHeight(22)
    a.text = K.text(a, 13, { 1, 1, 1 }, "CENTER", nil, "OVERLAY")
    a.text:SetDrawLayer("OVERLAY", 7)
    a.text:SetPoint("CENTER", banner, "CENTER")
    a.text:SetText(text)
    a:Hide()
    return a
end

-- A small grey upper-case label (column titles, tile titles).
function K.label(parent, text, justify)
    local t = K.text(parent, 10, K.C.muted, justify)
    t:SetText(text and text:upper() or "")
    return t
end

local KINDS = {
    primary = { bg = K.C.gold, border = { 0.851, 0.643, 0.255, 1 }, text = { 0.07, 0.08, 0.09 } },
    secondary = { bg = { 0.137, 0.153, 0.180, 1 }, border = { 0.208, 0.231, 0.267, 1 }, text = K.C.text },
    danger = { bg = { 0.165, 0.106, 0.102, 1 }, border = { 0.353, 0.180, 0.161, 1 }, text = { 1, 0.71, 0.66 } },
    ghost = { bg = { 0, 0, 0, 0 }, border = { 0, 0, 0, 0 }, text = K.C.muted },
}

-- Restyle a button (its kind: primary, secondary, danger, ghost); kept on the button.
function K.setKind(b, kind)
    local k = KINDS[kind] or KINDS.secondary
    b.kind = kind
    b.skinBg:SetColorTexture(k.bg[1], k.bg[2], k.bg[3], k.bg[4] or 1)
    for _, e in ipairs(b.skinEdges) do
        e:SetColorTexture(k.border[1], k.border[2], k.border[3], k.border[4] or 1)
    end
    b.skinText:SetTextColor(k.text[1], k.text[2], k.text[3])
end

-- A flat button. template: e.g. "SecureActionButtonTemplate" (no art of its own).
function K.button(parent, label, kind, w, h, onClick, name, template)
    local b = CreateFrame("Button", name, parent, template)
    b:SetSize(w, h or 26)
    b.skinBg = K.fill(b, KINDS.secondary.bg)
    b.skinBg:SetAllPoints()
    b.skinEdges = {}
    for _, side in ipairs({ "TOP", "BOTTOM", "LEFT", "RIGHT" }) do
        b.skinEdges[#b.skinEdges + 1] = K.edge(b, side)
    end
    local hl = b:CreateTexture(nil, "HIGHLIGHT")
    hl:SetColorTexture(1, 1, 1, 0.08)
    hl:SetAllPoints()
    b.skinText = K.text(b, 13, nil, "CENTER", K.FONT)
    b.skinText:SetPoint("LEFT", 6, 0)
    b.skinText:SetPoint("RIGHT", -6, 0)
    b:SetFontString(b.skinText)
    b:SetText(label or "")
    K.setKind(b, kind)
    b:SetScript("OnDisable", function(self)
        self:SetAlpha(0.45)
    end)
    b:SetScript("OnEnable", function(self)
        self:SetAlpha(1)
    end)
    if onClick then
        b:SetScript("OnClick", onClick)
    end
    return b
end

-- The title bar: the window's name, a close button at the right (f.CloseButton, as the game's
-- templates name it, so the bell sits left of it). Returns the bar and the title.
K.TITLE_H = 32
function K.titleBar(f, title, onClose)
    local bar = CreateFrame("Frame", nil, f)
    bar:SetPoint("TOPLEFT", 1, -1)
    bar:SetPoint("TOPRIGHT", -1, -1)
    bar:SetHeight(K.TITLE_H)
    K.fill(bar, K.C.bar):SetAllPoints()
    K.edge(bar, "BOTTOM")
    local mark = K.fill(bar, K.C.gold, "ARTWORK")
    mark:SetSize(3, 14)
    mark:SetPoint("LEFT", 12, 0)
    local t = K.text(bar, 13, K.C.text, "LEFT", K.TITLE_FONT)
    t:SetPoint("LEFT", 22, 0)
    t:SetText(title)
    local close = K.button(bar, "\195\151", "ghost", 26, 24, onClose or function()
        f:Hide()
    end)
    close.skinText:SetFont(K.FONT, 18, "")
    close:SetPoint("RIGHT", -4, 0)
    f.CloseButton = close
    return bar, t
end

-- A tag: a small coloured box with a word in it (a deal's type, "DE'd 2").
function K.tag(parent)
    local f = CreateFrame("Frame", nil, parent)
    f:SetHeight(16)
    f.bg = K.fill(f, KINDS.secondary.bg)
    f.bg:SetAllPoints()
    f.text = K.text(f, 11, nil, "CENTER")
    f.text:SetPoint("CENTER", 0, 0)
    return f
end

function K.setTag(tag, text, fg, bg)
    if not text or text == "" then
        tag:Hide()
        return
    end
    tag.text:SetText(text)
    tag.text:SetTextColor(fg[1], fg[2], fg[3])
    tag.bg:SetColorTexture(bg[1], bg[2], bg[3], 1)
    local sw = tag.text:GetStringWidth()
    tag:SetWidth(math.floor((type(sw) == "number" and sw or 30) + 12.5))
    tag:Show()
end

-- A status tile: a label, a large value and a line under it.
function K.tile(parent)
    local f = CreateFrame("Frame", nil, parent)
    K.fill(f, K.C.tile):SetAllPoints()
    f.label = K.label(f, "")
    f.label:SetPoint("TOPLEFT", 10, -8)
    f.label:SetPoint("RIGHT", -8, 0)
    f.value = K.text(f, 17, K.C.text)
    f.value:SetPoint("TOPLEFT", f.label, "BOTTOMLEFT", 0, -4)
    f.value:SetPoint("RIGHT", -8, 0)
    f.sub = K.text(f, 11, K.C.muted)
    f.sub:SetPoint("TOPLEFT", f.value, "BOTTOMLEFT", 0, -3)
    f.sub:SetPoint("RIGHT", -8, 0)
    f.sub2 = K.text(f, 11, K.C.muted) -- a second line (a deal round's wait reason)
    f.sub2:SetPoint("TOPLEFT", f.sub, "BOTTOMLEFT", 0, -2)
    f.sub2:SetPoint("RIGHT", -8, 0)
    return f
end

-- Tiles side by side across a strip, 1 px apart (the strip's line colour shows between them).
function K.tiles(parent, n, height, top, width)
    local strip = CreateFrame("Frame", nil, parent)
    strip:SetPoint("TOPLEFT", 1, top)
    strip:SetPoint("TOPRIGHT", -1, top)
    strip:SetHeight(height)
    K.fill(strip, K.C.line):SetAllPoints()
    local tiles = {}
    local w = math.floor((width - 2 - (n - 1)) / n)
    for i = 1, n do
        local t = K.tile(strip)
        t:SetPoint("TOPLEFT", (i - 1) * (w + 1), 0)
        t:SetSize(w, height - 1)
        tiles[i] = t
    end
    return strip, tiles
end

return K
