-- Deal sounds (0.2.69): a sound for each type of deal, picked in a small window that the bell
-- button beside the sniper window's X opens. Saved: the choices (ns.db.sounds) and the window's
-- spot (ns.db.windows.sounds). The window closes with its X, the bell, Escape, or the AH closing.
local _, ns = ...
local N = {}
ns.Sounds = N

-- { key (saved), name, SOUNDKIT entry, its sound kit id for a client without that entry }
N.LIST = {
    { "raid", "Raid warning", "RAID_WARNING", 8959 },
    { "ready", "Ready check", "READY_CHECK", 8960 },
    { "alarm", "Alarm clock", "ALARM_CLOCK_WARNING_3", 12889 },
    { "coin", "Coins", "LOOT_WINDOW_COIN_SOUND", 120 },
    { "quest", "Quest complete", "IG_QUEST_LIST_COMPLETE", 878 },
    { "levelup", "Level up", "LEVELUP", 888 },
    { "auction", "Auction house", "AUCTION_WINDOW_OPEN", 5274 },
    { "whisper", "Whisper", "TELL_MESSAGE", 3081 },
    { "invite", "Party invite", "IG_PLAYER_INVITE", 880 },
    { "ping", "Map ping", "MAP_PING", 3175 },
    -- 0.2.100: more, each one the Classic Era client's own UI plays
    { "boss", "Boss emote", "RAID_BOSS_EMOTE_WARNING", 12197 },
    { "bgready", "Battleground ready", "PVP_THROUGH_QUEUE", 8459 },
    { "queue", "Queue joined", "PVP_ENTER_QUEUE", 8458 },
    { "pvp", "PvP flag", "IG_PVP_UPDATE", 4574 },
    { "alarm1", "Alarm, short", "ALARM_CLOCK_WARNING_1", 18871 },
    { "alarm2", "Alarm, double", "ALARM_CLOCK_WARNING_2", 12867 },
    { "friend", "Friend online", "UI_BNET_TOAST", 18019 },
    { "gm", "GM message", "GM_CHAT_WARNING", 15273 },
    { "repair", "Repair", "ITEM_REPAIR", 7994 },
    { "money", "Coin pickup", "MONEY_FRAME_OPEN", 891 },
    { "scroll", "Quest scroll", "IG_WRITE_QUEST", 3093 },
    { "bag", "Bag open", "IG_BACKPACK_OPEN", 862 },
    { "none", "None" },
}
-- deal types, in the window's order: { deal reason, name }
N.TYPES = { { "disenchant", "Disenchant" }, { "vendor", "Vendor" }, { "market", "Resale" } }
N.DEFAULT = "raid" -- the one alert sound before 0.2.69
N.BELL = "Interface\\Icons\\INV_Misc_Bell_01"
N.BELL_FALLBACK = "Interface\\Common\\VoiceChat-Speaker" -- when the client has no bell icon
-- the play button beside each dropdown (0.2.70): the round play-arrow button every client has
N.PLAY = "Interface\\Buttons\\UI-SpellbookIcon-NextPage-Up"
N.PLAY_DOWN = "Interface\\Buttons\\UI-SpellbookIcon-NextPage-Down"

local byKey, isType = {}, {}
for _, e in ipairs(N.LIST) do
    byKey[e[1]] = e
end
for _, t in ipairs(N.TYPES) do
    isType[t[1]] = true
end

-- Saved choices: { [deal type] = sound key }; unknown types or sounds are dropped (Data.load).
function N.clean(raw)
    if type(raw.sounds) ~= "table" then
        raw.sounds = {}
    end
    for k, v in pairs(raw.sounds) do
        if not (isType[k] and byKey[v]) then
            raw.sounds[k] = nil
        end
    end
end

function N.choice(kind)
    return ns.db.sounds[kind] or N.DEFAULT
end

function N.name(key)
    local e = byKey[key]
    return e and e[2] or "?"
end

-- Play one sound of the list; returns the sound kit id played (nil for None).
function N.play(key)
    local e = byKey[key]
    local id = e and (SOUNDKIT and SOUNDKIT[e[3]] or e[4]) -- None has neither
    if id then
        PlaySound(id, "Master")
    end
    return id
end

-- A new deal's alert: its type's sound (a test deal, or any other, uses Resale's).
function N.forDeal(reason)
    return N.play(N.choice(isType[reason] and reason or "market"))
end

-- The window ---------------------------------------------------------------------------------
local win, list, pickers, players = nil, nil, {}, {}
N.ROW_H, N.ITEM_H = 28, 16

local function refresh()
    for kind, b in pairs(pickers) do
        b:SetText(N.name(N.choice(kind)))
    end
end
N.refresh = refresh

-- Pick a type's sound: saved, played once so you hear it, the list closed.
function N.set(kind, key)
    if not (isType[kind] and byKey[key]) then
        return
    end
    ns.db.sounds[kind] = key
    N.play(key)
    if list then
        list:Hide()
    end
    refresh()
end

local function makeList()
    list = CreateFrame("Frame", nil, win)
    list:SetFrameStrata("FULLSCREEN_DIALOG")
    list:SetClampedToScreen(true) -- a long list stays on screen
    list:SetSize(150, #N.LIST * N.ITEM_H + 8)
    list:EnableMouse(true)
    local bg = list:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(0.05, 0.05, 0.05, 0.95)
    list.items = {}
    for i, e in ipairs(N.LIST) do
        local b = CreateFrame("Button", nil, list)
        b:SetSize(142, N.ITEM_H)
        b:SetPoint("TOPLEFT", 4, -4 - (i - 1) * N.ITEM_H)
        local hl = b:CreateTexture(nil, "HIGHLIGHT")
        hl:SetAllPoints()
        hl:SetColorTexture(1, 0.82, 0, 0.15)
        local t = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        t:SetPoint("LEFT", 6, 0)
        t:SetJustifyH("LEFT")
        b.text, b.key = t, e[1]
        b:SetScript("OnClick", function()
            N.set(list.kind, e[1])
        end)
        list.items[i] = b
    end
    list:Hide()
end

-- Open the sound list under a type's picker (pressed again: closed).
function N.openList(kind, anchor)
    if list:IsShown() and list.kind == kind then
        list:Hide()
        return
    end
    list.kind = kind
    local cur = N.choice(kind)
    for _, b in ipairs(list.items) do
        b.text:SetText((b.key == cur and "|cffffd100" or "|cffffffff") .. N.name(b.key) .. "|r")
    end
    list:ClearAllPoints()
    list:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, 2)
    list:Show()
end

local function make()
    local K = ns.Skin
    win = CreateFrame("Frame", "ForeverSniperSounds", UIParent)
    win:SetSize(290, K.TITLE_H + 16 + #N.TYPES * N.ROW_H)
    win:SetFrameStrata("DIALOG")
    ns.UI.place(win, "sounds", "CENTER", "CENTER", 0, 120)
    win:SetMovable(true)
    win:EnableMouse(true)
    win:RegisterForDrag("LeftButton")
    win:SetScript("OnDragStart", win.StartMoving)
    ns.UI.remember(win, "sounds")
    win:SetClampedToScreen(true)
    tinsert(UISpecialFrames, "ForeverSniperSounds")
    K.panel(win)
    K.titleBar(win, "Deal sounds")
    win:SetScript("OnHide", function()
        if list then
            list:Hide()
        end
    end)
    makeList()
    for i, t in ipairs(N.TYPES) do
        local y = -(K.TITLE_H + 10) - (i - 1) * N.ROW_H
        local label = K.text(win, 13, K.C.text)
        label:SetPoint("TOPLEFT", 16, y - 4)
        label:SetText(t[2])
        local b = K.button(win, "", "secondary", 140, 22)
        b:SetPoint("TOPLEFT", 104, y)
        local arrow = b:CreateTexture(nil, "OVERLAY")
        arrow:SetSize(14, 14)
        arrow:SetPoint("RIGHT", -4, 0)
        arrow:SetTexture("Interface\\ChatFrame\\UI-ChatIcon-ScrollDown-Up")
        b:SetScript("OnClick", function()
            N.openList(t[1], b)
        end)
        pickers[t[1]] = b
        -- play: hear the type's sound without changing it
        local p = CreateFrame("Button", nil, win)
        p:SetSize(24, 24)
        p:SetPoint("LEFT", b, "RIGHT", 4, 0)
        p:SetNormalTexture(N.PLAY)
        p:SetPushedTexture(N.PLAY_DOWN)
        p:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
        p:SetScript("OnClick", function()
            N.play(N.choice(t[1]))
        end)
        p:SetScript("OnEnter", function(self)
            if GameTooltip then
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                GameTooltip:SetText("Play " .. t[2] .. "'s sound")
                GameTooltip:Show()
            end
        end)
        p:SetScript("OnLeave", function()
            if GameTooltip then
                GameTooltip:Hide()
            end
        end)
        players[t[1]] = p
    end
    refresh()
    win:Hide()
end

function N.isShown()
    return win ~= nil and win:IsShown() or false
end

function N.show(on)
    if on and not win then
        make()
    end
    if win then
        win:SetShown(on and true or false)
    end
end

function N.toggle()
    N.show(not N.isShown())
end

-- The bell left of a window's X (the sniper window's): opens and closes the sounds window.
function N.addBell(parent)
    local b = CreateFrame("Button", "ForeverSniperBell", parent)
    b:SetSize(18, 18)
    local close = parent.CloseButton
    if type(close) == "table" then
        b:SetPoint("RIGHT", close, "LEFT", -2, 0)
    else
        b:SetPoint("TOPRIGHT", -28, -3)
    end
    local bell = N.BELL
    if GetFileIDFromPath and not GetFileIDFromPath(bell) then
        bell = N.BELL_FALLBACK
    end
    b:SetNormalTexture(bell)
    b:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
    b:SetScript("OnClick", N.toggle)
    b:SetScript("OnEnter", function(self)
        if GameTooltip then
            GameTooltip:SetOwner(self, "ANCHOR_TOP")
            GameTooltip:SetText("Deal sounds")
            GameTooltip:AddLine("A sound for each type of deal found", 1, 1, 1)
            GameTooltip:Show()
        end
    end)
    b:SetScript("OnLeave", function()
        if GameTooltip then
            GameTooltip:Hide()
        end
    end)
    N.bell, N.bellTexture = b, bell
    return b
end

-- for tests
function N.frames()
    return win, list, pickers, players
end

return N
