-- Deal sounds (0.2.69; addon sounds 0.2.101): a sound for each type of deal, picked in a small window that the bell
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

-- Sounds other addons provide (0.2.101), read when needed, so addons that load later count:
-- EllesmereUI's alert sounds ("eui:<its key>") and LibSharedMedia's ("lsm:<name>"). Nothing of
-- theirs is copied or changed: EllesmereUI builds fresh tables on each call.
N.MAX_KEY = 100
local function addonKey(v)
    return type(v) == "string" and #v < N.MAX_KEY and (v:sub(1, 4) == "eui:" or v:sub(1, 4) == "lsm:")
end

local function eui() -- paths, names, order (key -> path, key -> name, keys in order); nil without it
    local E = _G.EllesmereUI
    local f = type(E) == "table" and E.BuildAlertSoundTables
    if type(f) ~= "function" then
        return nil
    end
    local ok, paths, names, order = pcall(f)
    if ok and type(paths) == "table" and type(names) == "table" and type(order) == "table" then
        return paths, names, order
    end
end

local function lsm() -- LibSharedMedia-3.0, or nil
    local LS = _G.LibStub
    if not LS then
        return nil
    end
    local ok, lib = pcall(LS, "LibSharedMedia-3.0", true)
    return ok and type(lib) == "table" and lib or nil
end

local function lsmPath(lib, name)
    local ok, path = pcall(lib.Fetch, lib, "sound", name, true) -- true: nil, not LSM's default, when missing
    return ok and (type(path) == "string" or type(path) == "number") and path or nil
end

-- key -> { name, id = sound kit } or { name, path = file } or nil (unknown, or its addon not loaded)
function N.resolve(key)
    local e = byKey[key]
    if e then
        return { name = e[2], id = e[3] and (SOUNDKIT and SOUNDKIT[e[3]] or e[4]) }
    end
    if not addonKey(key) then
        return nil
    end
    local k = key:sub(5)
    if key:sub(1, 4) == "eui:" then
        local paths, names = eui()
        local path = paths and paths[k] -- "none" has no path
        if type(path) == "string" or type(path) == "number" then
            return { name = type(names[k]) == "string" and names[k] or k, path = path }
        end
    else
        local lib = lsm()
        local path = lib and lsmPath(lib, k)
        if path then
            return { name = k, path = path }
        end
    end
    return nil
end

-- The picker's groups: { { title, { key, ... } }, ... }, built when the list opens.
N.GROUPS = { game = "Game", eui = "EllesmereUI", lsm = "Shared (LibSharedMedia)" }
function N.groups()
    local out, game = {}, {}
    for _, e in ipairs(N.LIST) do
        game[#game + 1] = e[1]
    end
    out[1] = { N.GROUPS.game, game }
    local seen = {} -- EllesmereUI's paths: not offered twice
    local paths, _, order = eui()
    if paths then
        local keys = {}
        for _, k in ipairs(order) do
            local path = paths[k] -- "none" has no path
            if path then
                seen[path] = true
                keys[#keys + 1] = "eui:" .. k
            end
        end
        if #keys > 0 then
            out[#out + 1] = { N.GROUPS.eui, keys }
        end
    end
    local lib = lsm()
    if lib then
        local ok, names = pcall(lib.List, lib, "sound")
        local keys = {}
        for _, name in ipairs(ok and type(names) == "table" and names or {}) do
            if type(name) == "string" and name ~= "None" and #name + 4 < N.MAX_KEY then
                local path = lsmPath(lib, name)
                if path and not seen[path] then
                    seen[path] = true
                    keys[#keys + 1] = "lsm:" .. name
                end
            end
        end
        if #keys > 0 then
            out[#out + 1] = { N.GROUPS.lsm, keys }
        end
    end
    return out
end

-- Saved choices: { [deal type] = sound key }. Unknown types or game sounds are dropped (Data.load);
-- an addon's sound is kept (its addon loads after this) and resolved when played.
function N.clean(raw)
    if type(raw.sounds) ~= "table" then
        raw.sounds = {}
    end
    for k, v in pairs(raw.sounds) do
        if not (isType[k] and (byKey[v] or addonKey(v))) then
            raw.sounds[k] = nil
        end
    end
end

function N.choice(kind)
    return ns.db.sounds[kind] or N.DEFAULT
end

function N.name(key)
    local e = N.resolve(key)
    if e then
        return e.name
    end
    return addonKey(key) and (key:sub(5) .. " (not loaded)") or "?"
end

-- Play one sound; returns the sound kit id or file played (nil for None). The one before is
-- stopped first, so a burst of deals doesn't stack long sounds. A file that can't play (its addon
-- gone) plays the default game sound instead: a deal never goes silent unless None is picked.
local handle
function N.play(key)
    if key == "none" then
        return nil
    end
    local e = N.resolve(key)
    if handle and StopSound then
        pcall(StopSound, handle)
        handle = nil
    end
    if e and e.path then
        local ok, will, h = pcall(PlaySoundFile, e.path, "Master")
        if ok and will then
            handle = h
            return e.path
        end
        e = nil
    end
    if not (e and e.id) then
        if not addonKey(key) then
            return nil -- an unknown game key: nothing
        end
        e = N.resolve(N.DEFAULT)
    end
    local ok, _, h = pcall(PlaySound, e.id, "Master")
    if ok then
        handle = h
    end
    return e.id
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
    if not (isType[kind] and (byKey[key] or N.resolve(key))) then
        return
    end
    ns.db.sounds[kind] = key
    N.play(key)
    if list then
        list:Hide()
    end
    refresh()
end

N.COL_ROWS, N.COL_W = 24, 160 -- rows per column; a group starts a new column, a long one wraps

local function makeList()
    list = CreateFrame("Frame", nil, win)
    list:SetFrameStrata("FULLSCREEN_DIALOG")
    list:SetClampedToScreen(true) -- a long list stays on screen
    list:EnableMouse(true)
    local bg = list:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(0.05, 0.05, 0.05, 0.95)
    list.items = {} -- the buttons, reused; each list opening fills them again
    list:Hide()
end

local function item(i)
    local b = list.items[i]
    if b then
        return b
    end
    b = CreateFrame("Button", nil, list)
    b:SetSize(N.COL_W - 8, N.ITEM_H)
    local hl = b:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    hl:SetColorTexture(1, 0.82, 0, 0.15)
    b.hl = hl
    local t = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    t:SetPoint("LEFT", 6, 0)
    t:SetPoint("RIGHT", -2, 0)
    t:SetJustifyH("LEFT")
    t:SetWordWrap(false)
    b.text = t
    b:SetScript("OnClick", function(self)
        if self.key then
            N.set(list.kind, self.key)
        end
    end)
    list.items[i] = b
    return b
end

local function fill(b, key, label)
    b.key, b.label = key, label
    b.text:SetText(label)
    b:EnableMouse(key ~= nil) -- a header isn't a choice
    b:Show()
end

-- Open the sound list under a type's picker (pressed again: closed). Built on each opening.
function N.openList(kind, anchor)
    if list:IsShown() and list.kind == kind then
        list:Hide()
        return
    end
    list.kind = kind
    local cur = N.choice(kind)
    local n, col, row, cols, tall = 0, 0, 0, 1, 0
    local function place(key, label)
        if row >= N.COL_ROWS then
            col, row = col + 1, 0
        end
        n = n + 1
        local b = item(n)
        b:ClearAllPoints()
        b:SetPoint("TOPLEFT", 4 + col * N.COL_W, -4 - row * N.ITEM_H)
        fill(b, key, label)
        row, cols = row + 1, math.max(cols, col + 1)
        tall = math.max(tall, row)
    end
    local groups = N.groups()
    local seenCur = false
    for g, grp in ipairs(groups) do
        if g > 1 then
            col, row = col + 1, 0
        end
        place(nil, "|cff9aa3ad" .. grp[1] .. "|r")
        for _, key in ipairs(grp[2]) do
            seenCur = seenCur or key == cur
            place(key, (key == cur and "|cffffd100" or "|cffffffff") .. N.name(key) .. "|r")
        end
    end
    if not seenCur then -- a saved addon sound whose addon isn't loaded now
        place(cur, "|cffffd100" .. N.name(cur) .. "|r")
    end
    for i = n + 1, #list.items do
        list.items[i].key = nil
        list.items[i]:Hide()
    end
    list.n, list.cols = n, cols
    list:SetSize(cols * N.COL_W, tall * N.ITEM_H + 8)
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
