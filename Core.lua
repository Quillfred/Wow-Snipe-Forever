-- Events, the per-frame driver, slash commands and the key binding entry.
local addonName, ns = ...
ForeverSniper = ns -- Bindings.xml calls ForeverSniper.BuyNext()
BINDING_HEADER_FOREVERSNIPER = "Forever Sniper"
BINDING_NAME_FOREVERSNIPER_BUYNEXT = "Buy next deal"
_G["BINDING_NAME_CLICK ForeverSniperDEButton:LeftButton"] = "Disenchant next (bought gear)"
BINDING_NAME_FOREVERSNIPER_POSTNEXT = "Post next (sniper buys)"
BINDING_NAME_FOREVERSNIPER_CANCELNEXT = "Cancel next (undercut posts)"

ns.running = false

function ns.print(text)
    DEFAULT_CHAT_FRAME:AddMessage("|cff33ccffSniper:|r " .. ns.coinify(tostring(text)))
end

-- "3m 05s": plain text (the game's own time format carries codes only chat renders).
function ns.ago(secs)
    secs = math.max(0, math.floor(secs))
    if secs >= 3600 then
        return ("%dh %02dm"):format(secs / 3600, secs % 3600 / 60)
    end
    return ("%dm %02ds"):format(secs / 60, secs % 60)
end

-- The game's coin icons in place of g, s and c (windows, tooltips and chat; the report keeps
-- the letters, as its text is for copying).
ns.COIN = { g = "|TInterface\\MoneyFrame\\UI-GoldIcon:0:0:2:0|t", s = "|TInterface\\MoneyFrame\\UI-SilverIcon:0:0:2:0|t",
    c = "|TInterface\\MoneyFrame\\UI-CopperIcon:0:0:2:0|t" }

function ns.coins(c)
    return ns.coinify(ns.money(c))
end

-- Amounts written by ns.money ("12g 05s", "3s 40c", "75c") in a text, with coin icons. Only those
-- shapes: "161s" (seconds) or "20s answer" stay as they are.
local function gs(g, s)
    return g .. ns.COIN.g .. " " .. s .. ns.COIN.s
end
local function sc(s, c)
    return s .. ns.COIN.s .. " " .. c .. ns.COIN.c
end
local function cc(c)
    return c .. ns.COIN.c
end
-- A colour code's last hex digit touches the amount after it ("|cffc080ff7g 94s"): a mark
-- (\001) is put between them while the amounts are found, then taken out.
function ns.coinify(text)
    if type(text) ~= "string" then
        return text
    end
    return (text:gsub("(|c%x%x%x%x%x%x%x%x)", "%1\001"):gsub("%f[%w](%d+)g (%d%d)s%f[%W]", gs)
        :gsub("%f[%w](%d+)s (%d%d)c%f[%W]", sc):gsub("%f[%w](%d+)c%f[%W]", cc):gsub("\001", ""))
end

-- An item's icon: the item data the client always holds (GetItemIcon isn't on every client).
function ns.itemIcon(id)
    if not id then
        return nil
    end
    if C_Item and C_Item.GetItemIconByID then
        local icon = C_Item.GetItemIconByID(id)
        if icon then
            return icon
        end
    end
    if GetItemInfoInstant then
        return (select(5, GetItemInfoInstant(id)))
    end
    return GetItemIcon and GetItemIcon(id) or nil
end

-- An item's ID from its name (a sale read from the mail carries only the name): the item data
-- the client holds, else its cached info; nil when the client doesn't know the name yet.
function ns.itemIdByName(name)
    if type(name) ~= "string" then
        return nil
    end
    local instant = C_Item and C_Item.GetItemInfoInstant or GetItemInfoInstant
    local id = instant and instant(name)
    if id then
        return id
    end
    local info = C_Item and C_Item.GetItemInfo or GetItemInfo
    local link = info and select(2, info(name))
    return type(link) == "string" and tonumber(link:match("item:(%d+)")) or nil
end

function ns.money(c)
    c = math.floor(c or 0)
    local neg = c < 0 and "-" or ""
    c = math.abs(c)
    local g, s, k = math.floor(c / 10000), math.floor(c / 100) % 100, c % 100
    if g > 0 then
        return ("%s%dg %02ds"):format(neg, g, s)
    elseif s > 0 then
        return ("%s%ds %02dc"):format(neg, s, k)
    end
    return neg .. k .. "c"
end

-- What a merchant pays: 0 for an item no merchant buys (noSell), though its item data has a
-- sell price (ns.sellPrice: what the AH deposit is worked out from).
-- No merchant buys it: the client's flag (NoVendor.lua), or the bags said so (noSell).
function ns.noVendor(id)
    return ns.NO_VENDOR[id] or ns.db.noSell[id] or false
end

function ns.vendorPrice(id)
    if ns.noVendor(id) then
        return 0
    end
    return ns.sellPrice(id)
end

-- The item data's sell price, from the saved cache, else the game's item data (which may still be
-- loading). The same read notes Poor quality (ns.isPoor).
function ns.sellPrice(id)
    local paid = ns.db.vendorPaid[id] -- what a merchant really paid (0.2.105): the server's word
    if paid then
        return paid
    end
    local v = ns.db.vendor[id]
    if v then
        return v
    end
    local get = C_Item and C_Item.GetItemInfo or GetItemInfo
    local name, _, quality, _, _, _, _, _, _, _, sell = get(id)
    if name then
        ns.db.vendor[id] = sell or 0
        if quality == 0 then
            ns.db.poor[id] = true
        end
        return sell or 0
    end
end

-- Poor (grey) items are worth their vendor price only: no resale, no disenchant. Known from the
-- full scan's own rows, the item data, or the AH's quality cache; false while not known.
function ns.isPoor(id)
    if ns.db.poor[id] then
        return true
    end
    local q = C_Item and C_Item.GetItemQualityByID and C_Item.GetItemQualityByID(id)
    if q == nil and ns.db.vendor[id] == nil then
        ns.sellPrice(id) -- reads (and notes) the quality when the item is loaded
        return ns.db.poor[id] == true
    end
    if q == 0 then
        ns.db.poor[id] = true
        return true
    end
    return false
end

function ns.marketReady()
    local r = ns.realm
    return r and r.firstDay and ns.Data.today() - r.firstDay + 1 >= ns.db.settings.minDays
end

-- Start-up timeline (/snipe report): each step's first time after Start, in seconds.
ns.STARTUP_STEPS = { "Start", "round 1 started", "round 1 done", "round 2 done", "scan called", "answer",
    "read done", "evaluated", "checks done" }
function ns.startupMark(step, note)
    local t = ns.startup
    if t and not t.at[step] then
        t.at[step] = GetTime() - t.t
        t.note[step] = note
    end
end

function ns.setRunning(on)
    local was = ns.running
    ns.running = on
    if on and not was then
        ns.startup = { wall = time(), t = GetTime(), at = {}, note = {} }
        ns.startupMark("Start")
        ns.Browse.onStart()
    end
    if not on then
        ns.Buy.cancelQuote()
    end
    ns.UI.status(on and "running: scans start when the cooldown allows" or "stopped")
    ns.UI.refresh()
end

function ns.BuyNext()
    ns.Buy.press()
end

function ns.PostNext()
    ns.Sell.postPress()
end

function ns.CancelNext()
    ns.Sell.cancelPress()
end

-- What merchants really paid (0.2.105), saved: { [item id] = copper each }; bad entries dropped.
function ns.cleanPaid(db)
    if type(db.vendorPaid) ~= "table" then
        db.vendorPaid = {}
    end
    for id, v in pairs(db.vendorPaid) do
        if type(id) ~= "number" or not ns.Pricing.finite(v) or v < 0 or v % 1 ~= 0 then
            db.vendorPaid[id] = nil
        end
    end
end

-- The player's ignore list (0.2.109), saved per account: { [key] = name shown }. A key is an
-- item id (all of it) or a gear version's name key "id:of the X" (every roll of that name).
-- Ignored items are never candidates or deals, so they cost no searches.
ns.ignoredVer = {} -- [item id] = true: some of its versions are ignored

function ns.cleanIgnored(db)
    if type(db.ignored) ~= "table" then
        db.ignored = {}
    end
    ns.ignoredVer = {}
    for k, v in pairs(db.ignored) do
        local id = type(k) == "string" and tonumber(k:match("^(%d+):%a"))
        if type(v) ~= "string" or not (id or (type(k) == "number" and k > 0 and k % 1 == 0)) then
            db.ignored[k] = nil
        elseif id then
            ns.ignoredVer[id] = true
        end
    end
end

-- Is this item, or this version of it, ignored? key: a price key ("id:of the X", or "id:<num>",
-- read through its saved name), or nil for the item as a whole.
function ns.ignored(id, key)
    local I = ns.db.ignored
    if I[id] then
        return true
    end
    if type(key) == "string" and ns.ignoredVer[id] then
        return I[key] ~= nil or I[ns.db.suffixNames[key] or 0] ~= nil
    end
    return false
end

-- What ignoring a deal ignores: gear by its name with the ending (all rolls of that name),
-- anything else by item id. Returns the key and the name shown.
function ns.ignoreKeyOf(d)
    local name = d.name or d.baseName or ("item " .. d.id)
    if ns.Deals.isGear(d.id) then
        return ns.Value.priceKey(d.id, nil, nil, name), name
    end
    return d.id, d.baseName or name
end

function ns.ignore(key, name)
    ns.db.ignored[key] = name
    ns.cleanIgnored(ns.db)
    ns.Deals.ignoreChanged(type(key) == "number" and key or tonumber(key:match("^(%d+)")))
    ns.print(("ignored %s: no more checks or deals for it (/snipe unignore to undo)"):format(name))
end

local itemIdFrom -- defined with the slash commands

-- /snipe unignore <item>|all: by the name shown (a link: its name), else every key of the item.
-- Returns the names taken off.
function ns.unignore(arg)
    local I, out = ns.db.ignored, {}
    local want = (ns.Pricing.linkName(arg) or arg):lower()
    for k, v in pairs(I) do
        if want == "all" or v:lower() == want then
            out[#out + 1], I[k] = v, nil
        end
    end
    local id = #out == 0 and itemIdFrom(arg)
    if id then
        for k, v in pairs(I) do
            if k == id or (type(k) == "string" and tonumber(k:match("^(%d+)")) == id) then
                out[#out + 1], I[k] = v, nil
            end
        end
    end
    ns.cleanIgnored(ns.db)
    return out
end

-- Events -----------------------------------------------------------------------------------
local f = CreateFrame("Frame")
local handlers = {}

handlers.ADDON_LOADED = function(name)
    if name ~= addonName then
        return
    end
    local db, notes = ns.Data.load(ForeverSniperDB, ns.Data.today())
    ForeverSniperDB = db
    ns.db = db
    if type(db.vendor) ~= "table" then
        db.vendor = {}
    end
    for id, v in pairs(db.vendor) do
        if type(id) ~= "number" or not ns.Pricing.finite(v) or v < 0 then
            db.vendor[id] = nil
        end
    end
    ns.cleanPaid(db)
    ns.cleanIgnored(db)
    if type(db.noSell) ~= "table" then
        db.noSell = {}
    end
    for id, v in pairs(db.noSell) do
        if type(id) ~= "number" or v ~= true then
            db.noSell[id] = nil
        end
    end
    if db.tipSellLine ~= true then
        db.tipSellLine = nil
    end
    if type(db.poor) ~= "table" then
        db.poor = {}
    end
    for id, v in pairs(db.poor) do
        if type(id) ~= "number" or v ~= true then
            db.poor[id] = nil
        end
    end
    for _, n in ipairs(notes) do
        ns.print(n)
    end
end

-- Taint logging slows the game and fills Logs/taint.log: it is turned off at every login and
-- /reload. A /reload ends a session's log, so turning it on for one session is enough.
function ns.taintLogOff()
    local get = C_CVar and C_CVar.GetCVar or GetCVar
    local set = C_CVar and C_CVar.SetCVar or SetCVar
    if not (get and set) then
        return
    end
    local v = get("taintLog")
    if v ~= nil and v ~= "0" then
        if pcall(set, "taintLog", "0") then
            ns.print("taint logging was on (level " .. tostring(v) .. "): turned off. Logs/taint.log keeps the last session.")
        end
    end
end

handlers.PLAYER_LOGIN = function()
    ns.taintLogOff()
    local realm = (GetNormalizedRealmName and GetNormalizedRealmName()) or GetRealmName()
    local key = realm .. "-" .. (UnitFactionGroup("player") or "?")
    ns.realm = ns.Data.realm(ns.db, key)
    ns.Ledger.rebuild()
    ns.Browse.load()
    if not (ns.Pricing.finite(ns.realm.firstDay)) then
        ns.realm.firstDay = nil
    end
    ns.AH.init()
    ns.Scan.init()
    ns.Buy.init()
    ns.DE.init()
    ns.Ledger.vendorInit()
    ns.Ledger.learnPaid() -- vendor sales recorded before 0.2.105: what merchants really paid
    ns.Ledger.settleEvidence() -- resales whose window ran out while logged off
    if not ns.marketReady() then
        ns.print("building market data: market deals start after " .. ns.db.settings.minDays
            .. " days of scans; vendor deals work from the first scan, disenchant deals once materials have "
            .. ns.db.settings.deMinScans .. " scans")
    end
end

handlers.AUCTION_HOUSE_SHOW = function()
    ns.AH.opened()
    ns.UI.show(true)
    ns.Sell.onShow()
end

handlers.AUCTION_HOUSE_CLOSED = function()
    ns.AH.close()
    ns.Buy.onClose()
    ns.Sell.onClose()
    ns.Scan.onClose()
    ns.Browse.onClose()
    ns.UI.show(false) -- the window goes with the AH; it opens again with it
    ns.Sounds.show(false)
end

handlers.REPLICATE_ITEM_LIST_UPDATE = function()
    ns.Scan.onReplicateEvent()
end
handlers.COMMODITY_SEARCH_RESULTS_UPDATED = function(id)
    ns.AH.onCommodityResults(id)
end
handlers.ITEM_SEARCH_RESULTS_UPDATED = function(key)
    ns.AH.onItemResults(key)
end
-- Some answers may come as "added" only; the first one answers the search either way.
handlers.ITEM_SEARCH_RESULTS_ADDED = handlers.ITEM_SEARCH_RESULTS_UPDATED
handlers.COMMODITY_SEARCH_RESULTS_ADDED = handlers.COMMODITY_SEARCH_RESULTS_UPDATED
handlers.AUCTION_HOUSE_BROWSE_RESULTS_UPDATED = function()
    ns.AH.onBrowseResults()
end
handlers.AUCTION_HOUSE_BROWSE_RESULTS_ADDED = function(added)
    ns.AH.onBrowseResults(added) -- a round's next page: only the rows the game added
end
-- The saved file: closed days as one string per item (0.2.73).
handlers.PLAYER_LOGOUT = function()
    if ns.db then
        ns.Data.pack(ns.db)
    end
end
handlers.AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED = function()
    ns.AH.onDropped()
end
-- Item loads we asked for (census, scans, browse): how many the game answers, and how fast.
ns.loads = { asked = 0, answered = 0, failed = 0, pending = {}, done = {}, waitSum = 0 }
-- force: ask even if asked lately (/snipe filtertest, which the player runs on purpose).
function ns.requestLoad(id, force)
    local L = ns.loads
    local at = L.pending[id] or L.done[id]
    if at and not force and GetTime() - at < 600 then
        return -- asked within the last 10 minutes (each ask is a server request)
    end
    L.pending[id] = GetTime()
    L.asked = L.asked + 1
    if C_Item and C_Item.RequestLoadItemDataByID then
        C_Item.RequestLoadItemDataByID(id)
    else
        local get = C_Item and C_Item.GetItemInfo or GetItemInfo
        get(id) -- asking for an unloaded item's info loads it
    end
end
local function loaded(id, ok)
    local L = ns.loads
    local at = L.pending[id]
    if at then
        L.pending[id] = nil
        L.done[id] = GetTime()
        if ok then
            L.answered = L.answered + 1
            L.waitSum = L.waitSum + (GetTime() - at)
        else
            L.failed = L.failed + 1
        end
    end
end
-- Does a merchant buy it? Forever's own tooltip leaves the sell price out for items no merchant
-- buys, though their item data has one: true (a sell price line), false (none), nil (not known:
-- no tooltip data, the item not loaded, or no sell price line seen on any item yet, so this
-- client's tooltip data may not carry one at all: db.tipSellLine notes that it does).
local tipSells = {} -- item id -> true / false, this session
ns.tipSells = tipSells
function ns.gameSells(id)
    if tipSells[id] ~= nil then
        return tipSells[id]
    end
    local TI = C_TooltipInfo
    local data = TI and TI.GetItemByID and (C_Item and C_Item.GetItemInfo or GetItemInfo)(id) and TI.GetItemByID(id)
    -- (the item loaded, its tooltip is whole: a name alone is a whole tooltip, Blinding Powder's)
    if not (data and type(data.lines) == "table" and #data.lines > 0) then
        return nil -- not loaded yet: asked again next time
    end
    local lineType = Enum and Enum.TooltipDataLineType and Enum.TooltipDataLineType.SellPrice
    local sells = false
    for _, line in ipairs(data.lines) do
        if (lineType and line.type == lineType) or (type(line.leftText) == "string" and SELL_PRICE
            and line.leftText:find(SELL_PRICE, 1, true)) then
            sells = true
            break
        end
    end
    if sells then
        ns.db.tipSellLine = true
    elseif not ns.db.tipSellLine then
        return nil -- no sell price line seen anywhere yet: proves nothing
    end
    tipSells[id] = sells
    return sells
end

-- A merchant paid `unit` each for an item (0.2.105): Forever's server can pay another price than
-- the client's item data shows (Lich's Index Finger: 50s, the data says 2g 50s). Kept per item
-- (not gear: its links carry their own price) and used from then on wherever the vendor price is.
function ns.notePaid(id, unit)
    if type(id) ~= "number" or not ns.Pricing.finite(unit) or unit < 0 or unit % 1 ~= 0
        or ns.Value.isGear(id) then
        return
    end
    local old = ns.db.vendorPaid[id]
    local get = C_Item and C_Item.GetItemInfo or GetItemInfo
    local name, link, _, _, _, _, _, _, _, _, data = get(id)
    data = data or ns.db.vendor[id]
    if not data then
        return -- the item data isn't loaded: nothing to compare with yet
    end
    if unit == data then
        ns.db.vendorPaid[id] = nil -- as the data says
        return
    end
    if old == unit then
        return
    end
    ns.db.vendorPaid[id] = unit
    ns.print(("%s: a merchant paid %s each, not the %s its item data shows; vendor deals use %s from now on")
        :format(link or name or tostring(id), ns.money(unit), ns.money(data), ns.money(unit)))
    ns.Value.clear()
    if ns.Deals.get(id) then
        ns.Deals.done(id) -- a deal of it now is judged again at the real price
    end
end

-- Items with a sell price that no merchant buys (Blinding Powder): the bags say so
-- (hasNoValue), the item data doesn't. Noted once per item (noSell): its vendor price is 0 from
-- then on, so no vendor deal for it and Post next offers the ones bought as vendor deals.
local bagChecked = {} -- item id -> true: looked at this session
ns.bagChecked = bagChecked
function ns.noteNoSell()
    local C = C_Container
    if not (C and C.GetContainerNumSlots and C.GetContainerItemInfo) then
        return
    end
    for bag = 0, NUM_BAG_SLOTS or 4 do
        for slot = 1, C.GetContainerNumSlots(bag) or 0 do
            local info = C.GetContainerItemInfo(bag, slot)
            local id = info and info.itemID
            if id and not bagChecked[id] then
                bagChecked[id] = true
                if info.hasNoValue and (ns.vendorPrice(id) or 0) > 0 then
                    ns.db.noSell[id] = true
                    ns.print(("%s can't be sold to a vendor: no more vendor deals for it; Post next offers yours")
                        :format(info.hyperlink or tostring(id)))
                    ns.Sell.onBags()
                end
            end
        end
    end
end

handlers.BAG_UPDATE_DELAYED = function()
    ns.noteNoSell()
    ns.DE.onBags()
    ns.Sell.onBags()
end
handlers.AUCTION_HOUSE_AUCTION_CREATED = function(auctionID)
    ns.Sell.onCreated(auctionID)
end
handlers.AUCTION_HOUSE_POST_WARNING = function()
    ns.Sell.onPostWarning()
end
handlers.AUCTION_CANCELED = function(auctionID)
    ns.Sell.onCanceled(auctionID)
end
handlers.OWNED_AUCTIONS_UPDATED = function()
    ns.Sell.onOwned()
end

handlers.PLAYER_REGEN_ENABLED = function()
    ns.DE.onCombatEnd()
end

handlers.UNIT_SPELLCAST_START = function(unit, _, spellID)
    ns.DE.onCastStart(unit, spellID)
end
handlers.UNIT_SPELLCAST_SUCCEEDED = function(unit, _, spellID)
    ns.DE.onCast(unit, spellID, true)
end

handlers.UNIT_SPELLCAST_FAILED = function(unit, _, spellID)
    ns.DE.onCast(unit, spellID, false)
end

handlers.CHAT_MSG_LOOT = function(msg)
    ns.DE.onLoot(msg)
end

handlers.CHAT_MSG_SYSTEM = function(msg)
    ns.Buy.onSystemMessage(msg)
    ns.Ledger.onSold(msg)
end

handlers.PLAYER_MONEY = function()
    ns.Ledger.vendorSync()
end

handlers.MERCHANT_SHOW = function()
    ns.Ledger.onMerchant(true)
end

handlers.MERCHANT_UPDATE = function()
    ns.Ledger.vendorSync()
end

handlers.MERCHANT_CLOSED = function()
    ns.Ledger.onMerchant(false)
end

handlers.MAIL_INBOX_UPDATE = function()
    ns.Ledger.readInbox()
end

handlers.GET_ITEM_INFO_RECEIVED = function(id, ok)
    loaded(id, ok)
    if ok then
        ns.Deals.onItemInfo(id)
        ns.Browse.onItemLoaded(id)
        ns.LedgerWindow.onItemInfo(id)
    end
end
handlers.ITEM_DATA_LOAD_RESULT = function(id, ok)
    loaded(id, ok)
    if ok then
        ns.Browse.onItemLoaded(id)
        ns.LedgerWindow.onItemInfo(id)
    end
end
handlers.ITEM_KEY_ITEM_INFO_RECEIVED = function(id)
    ns.Value.onKeyInfo(id)
end
handlers.COMMODITY_PRICE_UPDATED = function(unit, total)
    ns.Buy.onQuote(unit, total)
end
handlers.COMMODITY_PRICE_UNAVAILABLE = function()
    ns.Buy.onQuoteFailed()
end
handlers.COMMODITY_PURCHASE_SUCCEEDED = function()
    ns.Buy.onCommodityBought()
end
handlers.COMMODITY_PURCHASE_FAILED = function()
    ns.Buy.onCommodityFailed()
end
handlers.AUCTION_HOUSE_PURCHASE_COMPLETED = function(auctionID)
    ns.Buy.onItemBought(auctionID)
end
handlers.AUCTION_HOUSE_SHOW_ERROR = function(err)
    ns.Buy.onError(err)
    ns.Sell.onError(err) -- only one of them has an action waiting
end
handlers.UI_ERROR_MESSAGE = function(a, b)
    ns.Buy.onUIError(type(b) == "string" and b or a) -- (errorType, message), or the message alone
end
-- The game blocked a protected call and blamed this addon. For an AH call of ours (a purchase,
-- post or cancel) that means the press didn't count as one. Any other function is the game's own
-- UI code, blocked because something this addon changed earlier "tainted" it: /reload clears
-- it, and the game's taint log names the cause. Said once per function a session.
ns.blockedSeen = {}
local OUR_CALLS = { PlaceBid = true, StartCommoditiesPurchase = true, ConfirmCommoditiesPurchase = true,
    PostItem = true, PostCommodity = true, ConfirmPostItem = true, ConfirmPostCommodity = true, CancelAuction = true }
local function blocked(addon, fn)
    if addon ~= addonName or ns.Buy.onBlocked(fn) then
        return
    end
    fn = tostring(fn)
    ns.blockedSeen[fn] = (ns.blockedSeen[fn] or 0) + 1
    if ns.blockedSeen[fn] > 1 then
        return
    end
    if OUR_CALLS[fn:match("([%w_]+)%(?%)?$") or fn] then
        ns.print("|cffff4040the game blocked " .. fn .. " from this addon.|r Buying by key press does not work on this client: tell the developer.")
    else
        ns.print("|cffff4040the game blocked its own " .. fn .. " and blamed this addon|r (taint from something the addon"
            .. " changed earlier). /reload clears it. To find the cause: /console taintLog 1, play until it happens"
            .. " again, /reload, and send the developer Logs/taint.log (the addon turns logging off at the reload).")
    end
end
handlers.ADDON_ACTION_BLOCKED = blocked
handlers.ADDON_ACTION_FORBIDDEN = blocked

for event in pairs(handlers) do
    pcall(f.RegisterEvent, f, event) -- an event this client lacks is skipped
end
f:SetScript("OnEvent", function(_, event, ...)
    local ok, err = pcall(handlers[event], ...)
    if not ok then
        ns.print("error in " .. event .. ": " .. tostring(err))
    end
end)

local uiTick = 0
f:SetScript("OnUpdate", function(_, elapsed)
    if not ns.realm then
        return
    end
    local ok, err = pcall(function()
        ns.Buy.busy() -- purchase timers (probe, timeout) run even while a search is out
        ns.UI.step()
        ns.Scan.step()
        ns.Deals.step()
        ns.Browse.step()
        ns.Sell.step()
        ns.AH.step()
        local su = ns.startup
        if su and su.at.evaluated and not su.at["checks done"] and ns.Deals.waiting() == 0
            and not ns.Deals.checkingAny() then
            ns.startupMark("checks done")
        end
    end)
    if not ok then
        ns.print("error: " .. tostring(err))
    end
    uiTick = uiTick + elapsed
    if uiTick > 1 then
        uiTick = 0
        ns.UI.refresh()
    end
end)

-- Slash commands ------------------------------------------------------------------------------
-- An item id from an id, a chat link (any link holding "item:<id>"), or an item name, with or
-- without [brackets] (names only work for items the game has loaded, e.g. seen this session).
function itemIdFrom(arg)
    arg = arg or ""
    local id = tonumber(arg) or tonumber(arg:match("item:(%d+)"))
    if id then
        return id
    end
    local name = arg:match("%[(.-)%]") or arg
    if name ~= "" then
        local get = C_Item and C_Item.GetItemInfo or GetItemInfo
        local _, link = get(name)
        return link and tonumber(link:match("item:(%d+)"))
    end
end

-- /snipe price: how one item (or one random-suffix version, from a shift-clicked link) is
-- valued: each day's median and scans, sale speed and the hours it rests on, and the buy limit.
local function priceReport(id, arg, out)
    local P, V, s = ns.Pricing, ns.Value, ns.db.settings
    local link = arg:match("|H(item:[^|]+)|h%[.-%]|h") and arg or nil
    local key = link and V.priceKey(id, P.suffixOf(link), link) or id
    local name = (C_Item and C_Item.GetItemInfo or GetItemInfo)(id) or ("item " .. id)
    local day = ns.Data.today()
    local days = ns.realm.items[key]
    if days then
        P.openDays(days, day)
    end
    local m = ns.Data.market(ns.realm, key, day)
    out(("%s%s:"):format(name, key ~= id and (" (" .. tostring(key):match(":(.*)") .. ")") or ""))
    if not m then
        out("  no price data in the last 14 days")
    else
        out(("  14-day value %s from %d days, %d scans (recent days weigh more: half every %d days)")
            :format(ns.money(m.value), m.days, m.scans, P.HALF_LIFE))
        -- each day in the window, newest first: { day, median, scans, sold, seconds watched }
        local list = {}
        for d, e in pairs(days) do
            if type(d) == "number" and day - d < P.HISTORY_DAYS then
                list[#list + 1] = { d, P.median(e.p), #e.p, e.sold, e.secs }
            end
        end
        local c = P.closed(days)
        local i = 1
        while c and i <= #c do
            if day - c[i] < P.HISTORY_DAYS then
                list[#list + 1] = { c[i], c[i + 3] > 0 and c[i + 1] or nil, c[i + 3], c[i + 4], c[i + 5] >= 0 and c[i + 5] or nil }
            end
            i = i + P.CLOSED_HEAD + 2 * c[i + 7]
        end
        table.sort(list, function(a, b) return a[1] > b[1] end)
        for _, e in ipairs(list) do
            local sales = e[5] and ("; %d gone in %.1f h watched"):format(e[4] or 0, e[5] / 3600) or ""
            out(("    %s: %s, %d scans%s"):format(date("!%Y-%m-%d", e[1] * 86400), e[2] and ns.money(e[2]) or "-",
                e[3], sales))
        end
        local h = (m.watched or 0) / 3600
        if m.rate then
            out(("  sells %.1f/day: %d gone in %.1f h of scan pairs (last 7 days)"):format(m.rate, m.sold, h))
            out(m.rate2 and ("  last 2 days: %.1f/day%s"):format(m.rate2, m.rate2 < m.rate
                and ": buying goes by this (the slower)" or "")
                or ("  last 2 days: under %d h watched, so buying goes by the 7 days"):format(P.SALES_MIN_SECS / 3600))
        else
            out(("  sale speed unknown: %.1f h of scan pairs watched, needs %d h (%d gone so far)")
                :format(h, P.SALES_MIN_SECS / 3600, m.sold or 0))
        end
        if m.soldPrice then
            out(("  seen selling for about %s (median of %d units gone between scans, 14 days)%s"):format(
                ns.money(m.soldPrice), m.soldN, m.soldN < P.SOLD_MIN and (": not used until %d units"):format(P.SOLD_MIN)
                    or m.soldPrice < m.value and ": under the listings, so a resale is valued at it"
                    or ""))
        else
            out("  sold price: no units seen sold yet")
        end
        if (m.flips or 0) > 0 then
            out(("  bought by resellers and listed again: %d units in 7 days, against %d sold to buyers%s"):format(
                m.flips, m.sold or 0, (m.flips >= P.FLIP_MIN and m.flips > (m.sold or 0))
                    and ": mostly resellers, so no resale deal" or ""))
        end
        local sn = ns.realm.snap and ns.realm.snap[key]
        if sn and sn.flip then
            out(("  last flip %s ago: %d gone from %s, a new seller listed at %s"):format(ns.ago(time() - sn.flip.at),
                sn.flip.n, ns.money(sn.flip.from), ns.money(sn.flip.to)))
        end
        if sn and sn.sitSince then
            local sitH = P.sitHours(V.of(id, day, key ~= id and key or nil).rateFast, s.sittingHours)
            out(("  cheapest listing %s, unchanged for %s (%.1f h or more: no resale deal; 3x its time between sales, 4-%d h)")
                :format(ns.money(sn.sitU), ns.ago(time() - sn.sitSince), sitH, s.sittingHours))
            local n, lo, hi = ns.Deals.cluster(id, key, sn.sitU)
            if n > 0 then
                out(("  %d other versions' cheapest within %d%% of it (%s-%s)%s"):format(n, ns.Deals.CLUSTER_GAP * 100,
                    ns.money(lo), ns.money(hi), n >= ns.Deals.CLUSTER_MIN
                        and (": priced like the item as a whole; a resale needs %d of its own seen sold"):format(P.SOLD_MIN)
                        or ""))
            end
        end
        local st, nSold, nExp = ns.Ledger.sellThrough(key)
        local rate = P.buyRate(m)
        rate = rate and st and rate * st or rate
        local o = ns.Ledger.outcomes(key)
        if st then
            out(("  your sell-through %.0f%% (%d sold, %d expired by mail): bought as %.1f/day"):format(st * 100,
                nSold, nExp, rate))
        else
            out(("  your sell-through: %d sold, %d expired by mail (used from %d)"):format(o and o.sold or 0,
                o and o.expired or 0, ns.Ledger.MIN_OUTCOMES))
        end
        local problem = V.whyText(V.of(id, day, key ~= id and key or nil))
        if problem then
            out("  no market deals: " .. problem)
        end
    end
    local v = V.of(id, day, key ~= id and key or nil)
    local gs = ns.gameSells(id)
    out(("  vendor %s%s, disenchant %s"):format(ns.money(v.vendor or 0), (ns.noVendor(id) or gs == false)
        and " (no merchant buys it)" or gs == nil and v.vendor and v.vendor > 0 and " (game tooltip: not known)" or "",
        v.de and ns.money(v.de) or "-"))
    for _, line in ipairs(v.de and ns.UI.rollLines(id) or {}) do
        out("  " .. line)
    end
    if gs == nil and v.vendor and v.vendor > 0 then
        -- why not known: what the tooltip data holds
        local TI = C_TooltipInfo
        local data = TI and TI.GetItemByID and TI.GetItemByID(id)
        local lines = data and type(data.lines) == "table" and data.lines
        local t = {}
        for i, line in ipairs(lines or {}) do
            if i > 8 then
                break
            end
            t[#t + 1] = ("%s:%s"):format(tostring(line.type), tostring(line.leftText):sub(1, 24))
        end
        out(("    game tooltip: %s; a sell price line seen on some item: %s"):format(
            not TI and "no C_TooltipInfo" or not lines and "no data" or (#lines .. " lines " .. table.concat(t, ", ")),
            ns.db.tipSellLine and "yes" or "not yet"))
    end
    local limit, reason, worth = V.limit(v)
    if limit then
        out(("  buys at %s or less (%s value %s); a resale is also capped at the next listing left"):format(
            ns.money(limit), reason, ns.money(worth)))
    else
        out("  no buy limit: nothing to value it by")
    end
    if v.seed then
        out(("  warming up: valued with the market data's %s (never above our own reading)"):format(ns.money(v.seed)))
    end
    for _, line in ipairs(ns.UI.checkLines(v)) do
        out("  " .. line)
    end
    for _, line in ipairs(ns.Umbral.lines(key)) do
        out("  " .. line)
    end
end

-- How the resale rules sort this realm's versions (0.2.68): those with a resale value from their
-- listings and speed, how many of those have SOLD_MIN units of their own seen sold (the sales gate),
-- and how many are held after a listing sat. Takes a few ms per thousand versions.
-- /snipe mem (0.2.73): memory before and after a full garbage collect, this addon's own share (the
-- game measures every addon for that, so only on this command), and what the saved data holds.
function ns.memReport(out)
    out = out or ns.print
    local before = collectgarbage("count")
    local t0 = debugprofilestop()
    collectgarbage("collect")
    local after, ms = collectgarbage("count"), debugprofilestop() - t0
    out(("memory: all addons' Lua %.1f MB, %.1f MB after a full collect (%.0f ms): %.1f MB was garbage")
        :format(before / 1024, after / 1024, ms, (before - after) / 1024))
    local mine = UpdateAddOnMemoryUsage and GetAddOnMemoryUsage
    if mine then
        UpdateAddOnMemoryUsage()
        out(("  Forever Sniper: %.1f MB"):format(GetAddOnMemoryUsage("ForeverSniper") / 1024))
    end
    -- the price history: what is unpacked (tables) and what is still saved text; the saved size
    -- is the text's, plus about 7 bytes a number for what logout packs again
    local items, open, closed, packed, openPacked, bytes = 0, 0, 0, 0, 0, 0
    for _, days in pairs(ns.realm.items) do
        items = items + 1
        local c, o = days.c, days.o
        if type(c) == "string" then
            packed, bytes = packed + 1, bytes + #c
        elseif c then
            local i = 1
            while i <= #c do
                closed = closed + 1
                i = i + ns.Pricing.CLOSED_HEAD + 2 * c[i + 7]
            end
            bytes = bytes + 7 * #c
        end
        if o then
            openPacked, bytes = openPacked + 1, bytes + #o
        end
        for d, e in pairs(days) do
            if type(d) == "number" then
                open = open + 1
                bytes = bytes + 7 * (6 + 2 * #e.p + (e.gp and 2 * #e.gp or 0))
            end
        end
    end
    local snaps, names = 0, 0
    for _ in pairs(ns.realm.snap or {}) do
        snaps = snaps + 1
    end
    for _ in pairs(ns.db.suffixNames) do
        names = names + 1
    end
    out(("  this realm: %d items and versions; %d open days unpacked (today, yesterday, and older ones no full scan has closed yet; about 5 tables each), %d items' open days still packed, %d closed days, %d items' closed days not read yet; saved history about %.1f MB")
        :format(items, open, openPacked, closed, packed, bytes / 1048576))
    out(("  %d last-scan snapshots, %d suffix names"):format(snaps, names))
    local pr = ns.AH.pageReads
    out(("  browse pages read: %d from the game's added rows, %d by copying the whole list"):format(pr.added, pr.whole))
end

function ns.gateReport(out)
    out = out or ns.print
    local V, P = ns.Value, ns.Pricing
    local day = ns.Data.today()
    local valued, pass, held, t0 = 0, 0, 0, debugprofilestop()
    for key in pairs(ns.realm.items) do
        local id = tonumber(key) or tonumber(tostring(key):match("^(%d+):"))
        local v = id and V.of(id, day, key ~= id and key or nil)
        if v and (v.market or v.why == "sales" or v.why == "held") then
            valued = valued + 1
            if v.soldN >= P.SOLD_MIN then
                pass = pass + 1
            end
            if v.why == "held" then
                held = held + 1
            end
        end
    end
    out(("resale values: %d versions sell fast enough on their listings; %d of them have %d+ of their own units seen sold (14 days)%s; %d held after a listing sat (%.0f ms)")
        :format(valued, pass, P.SOLD_MIN, ns.db.settings.resaleNeedsSales == 1 and ", the only ones offered" or
            " (resaleNeedsSales 0: all offered)", held, debugprofilestop() - t0))
end

-- out(line): where each line goes (chat by default; /snipe report collects them for its window).
local function status(out)
    out = out or ns.print
    local S, A, B = ns.Scan, ns.AH, ns.Buy
    out(ns.UI.scanLine())
    local su = ns.startup
    if su then
        local steps = {}
        for _, step in ipairs(ns.STARTUP_STEPS) do
            local t = su.at[step]
            if t then
                steps[#steps + 1] = ("%s +%s%s"):format(step, t < 60 and ("%.1fs"):format(t) or ns.ago(t),
                    su.note[step] and (" (" .. su.note[step] .. ")") or "")
            elseif step ~= "Start" then
                steps[#steps + 1] = step .. " -"
            end
        end
        out(("start-up (Start at %s): %s"):format(date("%H:%M:%S", su.wall), table.concat(steps, ", ")))
    end
    local l = S.last
    if l and l.failed then
        out("last full scan failed: " .. l.failed)
    elseif l then
        out(("last full scan (" .. (l.source or "our") .. ") %s ago: %d auctions, %d items; answer %.0fs, read %.0fms, evaluate %.0fms, total %.0fs")
            :format(ns.ago(time() - l.at), l.rows, l.items, l.waitS,
                l.readMs, l.evalMs, l.totalS))
    end
    local snapAt = ns.Umbral.snapshot()
    if snapAt then
        out(ns.Umbral.ok() and ("market data: snapshot %s old, used only where our own data is missing or warming up")
            :format(ns.ago(time() - snapAt))
            or ("market data: snapshot %s old, not used (over %d days, or another faction's)")
            :format(ns.ago(time() - snapAt), ns.Umbral.MAX_AGE / 86400))
    end
    -- 0.2.116: the last full scan calls, for telling a slow server from lost answers
    local log = ns.db.scanLog
    if #log > 0 then
        local lost, by = 0, {}
        for _, e in ipairs(log) do
            lost = lost + (e.read and 0 or 1)
            if e.by ~= "our" then
                by[e.by] = (by[e.by] or 0) + 1
            end
        end
        local others = {}
        for name, k in pairs(by) do
            others[#others + 1] = name .. " " .. k
        end
        table.sort(others)
        out(("full scan calls (last %d): %d without an answer; answer taken as lost after %.0fs without a row%s")
            :format(#log, lost, S.silentWait(), #others > 0 and ("; others' calls: " .. table.concat(others, ", ")) or ""))
        for i = math.max(1, #log - 4), #log do
            local e = log[i]
            out(("  %s %s%s: %s"):format(date("%H:%M", e.at), e.by,
                e.gap and (", " .. ns.ago(e.gap) .. " after the last call") or "",
                e.wait and (("answer in %.0fs%s"):format(e.wait, e.late and ", read late" or ""))
                or e.read and "read (when it was called isn't known)" or (e.lost or "waiting")))
        end
    end
    if l and not l.failed then
        out(l.suffixes and ("  gear with random suffixes: %d versions priced separately"):format(l.versions or 0)
            or "  |cffff8040this client has no GetReplicateItemLink: gear is priced per item, all suffixes pooled|r")
        local k = l.links
        if k then
            out(("  gear links: %d rows, %d with a suffix number, %d with a suffix name, %d still without a link, %d with a link but the item's own name not loaded; of these, %d priced by the suffix in their name, %d left out (their item has several versions)")
                :format(k.gear, k.number, k.name, k.none, k.noBase or 0, k.byName or 0, k.dropped or 0))
            if k.bonusKeys then
                out(("  bonus IDs: %d rows with them; %d price keys, %d of them with several bonus ID sets under one key%s")
                    :format(k.bonus or 0, k.bonusKeys, k.bonusMulti or 0,
                        type(k.bonusEx) == "table" and #k.bonusEx > 0 and (" (e.g. " .. table.concat(k.bonusEx, "; ") .. ")") or ""))
            end
            for _, x in ipairs(k.samples) do
                out("    " .. x:gsub("|", "||"))
            end
        end
        local c = l.counts
        if c then
            local gone = c.sold + c.expired + c.relisted
            out(("  gear sales counted: %d units of %d gone; not counted: %d with too little time left (likely expired)%s, %d listed again by their seller; %d versions' counts changed")
                :format(c.sold, gone, c.expired, c.timeLeft and "" or " (this client gives no time left)", c.relisted, c.keys))
        end
    end
    local B_ = ns.Browse
    local s_ = ns.db.settings
    local function every(n)
        return n == 0 and "never" or ("every %d%s big round"):format(n, n == 1 and "st" or n == 2 and "nd"
            or n == 3 and "rd" or "th")
    end
    out(("gear rounds: greens from level %d up in the fast rounds%s; %sbelow %d %s%s"):format(B_.level,
        s_.greenLevel > 0 and " (fixed by greenLevel)" or " (tuned to ~10 s, never above 41)",
        B_.level > B_.MID and ("%d-%d %s, "):format(B_.MID, B_.level - 1, every(s_.midEvery)) or "",
        math.min(B_.level, B_.MID), every(s_.lowEvery),
        B_.levelsIgnored and (", |cffff8040level filter ignored: " .. B_.levelsIgnored .. "|r") or ""))
    for _, kind in ipairs({ "rare", "greenHigh", "greenMid", "greenLow", "greens", "band", "goods", "vendor", "all" }) do
        local b = ns.Browse.lastBy[kind]
        if b then
            out(("last %s round: %d rows (%d items) in %.1fs, %d pages, %d to check"):format(
                kind, b.items, b.ids, b.secs, b.pages, b.found))
            out(("  where the time went: %.1fs waiting to send pages (%.1fs of it the game's throttle, %.2fs per page), %.1fs waiting for answers, %.1fs reading")
                :format(b.queueWait, b.throttleWait or 0, (b.throttleWait or 0) / math.max(1, b.pages), b.answerWait,
                    math.max(0, b.secs - b.queueWait - b.answerWait)))
            out(("  server lookups during it: %d key names asked (%d named later, when the AH answered), %d item loads")
                :format(b.keyLookups or 0, b.keyMisses or 0, b.loads or 0))
        end
    end
    if ns.Browse.rounds then
        out(("browse rounds done: %d%s"):format(ns.Browse.rounds, ns.db.settings.browseFilters ~= 1
            and " (filters off)" or ns.Browse.ignored and (" (filters ignored by the server: " .. ns.Browse.ignored .. ")")
            or ""))
    end
    local nd = {}
    for why, n in pairs(ns.Deals.notDeals) do
        nd[#nd + 1] = why .. " " .. n
    end
    if #nd > 0 then
        table.sort(nd)
        out("checked, not a deal: " .. table.concat(nd, ", "))
    end
    local D_ = ns.Deals
    out(("missed deals: %d this session (in the list, then gone when re-checked: bought by someone, cancelled or expired)")
        :format(D_.missedCount))
    for _, m in ipairs(D_.missed) do
        out(("  %s +%s %s%s: listed %s, still there %s, gone by %s (up %s to %s)"):format(m.name, ns.money(m.profit or 0),
            m.reason or "?", D_.copiesText(m), date("%H:%M:%S", m.firstAt), date("%H:%M:%S", m.seenAt), date("%H:%M:%S", m.goneAt),
            ns.ago(m.seenAt - m.firstAt), ns.ago(m.goneAt - m.firstAt)))
    end
    local pb = {}
    for fn, n in pairs(A.pausedBy or {}) do
        pb[#pb + 1] = fn .. " " .. n
    end
    if #pb > 0 then
        out("paused by other callers: " .. table.concat(pb, ", "))
    end
    local x = ns.Browse.lastStop
    if x then
        out(("browse rounds stopped early: %d; last after %d items, %.0fs: %s"):format(ns.Browse.stopped or 0,
            x.items, x.secs, x.why))
    end
    out("disenchant values: " .. (ns.db.settings.disenchant ~= 1 and "off"
        or (ns.Value.api() and "on (SkillRoute)" or "off: disenchant deals need SkillRoute 0.38.11 or later")))
    local named = 0
    for _ in pairs(ns.db.suffixNames) do
        named = named + 1
    end
    out(("browse suffixes: %d known by name (%d learned from deal checks this session); browse rows: %d versions priced, %d not known yet")
        :format(named, A.suffixes.learned, ns.Browse.suffixKnown or 0, ns.Browse.suffixUnknown or 0))
    local lk = ns.Value.lookups
    out(("  key names asked this session: %d; named at once %d, named later (answer event) %d, still unnamed %d")
        :format(lk.key, lk.key - lk.keyMiss, lk.keyLate, lk.keyMiss - lk.keyLate))
    local L = ns.loads
    local pend = 0
    for _ in pairs(L.pending) do
        pend = pend + 1
    end
    out(("item loads: %d asked (%s), %d answered (avg %.1fs), %d failed, %d still waiting"):format(L.asked,
        C_Item and C_Item.RequestLoadItemDataByID and "RequestLoadItemDataByID" or "via GetItemInfo",
        L.answered, L.answered > 0 and L.waitSum / L.answered or 0, L.failed, pend))
    local st = A.stats
    out(("searches: %d sent (browse pages included), %d answered (avg %.2fs), %d timed out")
        :format(st.sent, st.answered, st.answered > 0 and st.totalWait / st.answered or 0, st.timeouts))
    -- Per cycle: what the searches were for, and where the time went.
    local function cost(label, c)
        local s = c.sum
        local parts = {}
        for _, p in ipairs(A.PURPOSES) do
            local n = s[p .. "|n"] or 0
            if n > 0 then
                parts[#parts + 1] = ("%s %d (queued %.0fs, answers %.0fs%s)"):format(p, n, s[p .. "|queue"] or 0,
                    s[p .. "|answer"] or 0, (s[p .. "|timeouts"] or 0) > 0 and (", %d timed out"):format(s[p .. "|timeouts"]) or "")
            end
        end
        out(("%s: %d rounds in %s: %s"):format(label, c.rounds, ns.ago(c.secs),
            #parts > 0 and table.concat(parts, "; ") or "no searches"))
        out(("  time: busy %.0fs, idle (nothing to send) %.0fs, waiting on the full scan %.0fs; full scans called %d; key names asked %d; item loads %d; scan candidates skipped (nothing at that price lately) %d")
            :format(s.busy or 0, s.idle or 0, s.scanWait or 0, s.fullScans or 0, s.keyNames or 0, s.loads or 0, s.skipped or 0))
        out(("  top-deal re-checks this cycle: %d"):format(s.topChecks or 0))
    end
    local last, now = ns.Browse.cycleCost()
    if last then
        cost("last full cycle", last)
    end
    if now then
        cost("this cycle so far", now)
    end
    local top = ns.Deals.top()
    if top then
        local every, on = ns.Deals.topInterval()
        out(("top deal: %s, on top %s, re-checked every %ds"):format(top.name or "?", ns.ago(on), every))
    end
    local function check(label, c)
        if c then
            -- queued: summed over the check's searches (each waits for the ones before it)
            out(("%s: %.0f ms, %s of %s (%s), %d keys: %s before its first search, %d searches, queued %.1fs in all, answers %.1fs%s%s")
                :format(label, c.ms, c.purpose, c.name or "?", c.src or "?", c.keys,
                c.firstWait and ("%.1fs"):format(c.firstWait) or "-", c.stat.searches, c.stat.queue, c.stat.answer,
                c.stat.timeouts > 0 and (", %d timed out"):format(c.stat.timeouts) or "", c.why and (" (" .. c.why .. ")") or ""))
        end
    end
    check("last deal check", ns.Deals.lastCheck)
    check("slowest deal check", ns.Deals.slowCheck)
    local Dl = ns.Deals
    local src, seenSrc = {}, {}
    local boughtBy = B.stats.bySrc or {}
    for _, t in ipairs({ Dl.bySrc, Dl.found, boughtBy }) do
        for k in pairs(t) do
            if not seenSrc[k] then
                seenSrc[k] = true
                src[#src + 1] = { k = k, b = Dl.bySrc[k] or { checks = 0, deals = 0, ms = 0 } }
            end
        end
    end
    table.sort(src, function(a, b) return a.b.checks > b.b.checks end)
    for i, x in ipairs(src) do
        src[i] = ("%s: found %d, checked %d (avg %.1fs), deals %d, bought %d"):format(x.k, Dl.found[x.k] or 0,
            x.b.checks, x.b.checks > 0 and x.b.ms / x.b.checks / 1000 or 0, x.b.deals, boughtBy[x.k] or 0)
    end
    if #src > 0 then
        out(("by source (\"grey\": Poor items): %s; waiting %d; full-scan candidates dropped after %ds waiting: %d")
            :format(table.concat(src, ", "), Dl.waiting(), Dl.SCAN_MAX_AGE, Dl.dropped))
    end
    local ud = Dl.unitDeals
    if ud.deals > 0 then
        out(("commodity deals found: %d, of which %d reached the minimum profit only over several units")
            :format(ud.deals, ud.several))
    end
    out(("browse commodity candidates skipped because the last full scan had too few units under the limit (nothing new listed since): %d")
        :format(ns.Value.depthSkips))
    local why = {}
    for k, n in pairs(Dl.failWhy) do
        why[#why + 1] = { k = k, n = n }
    end
    table.sort(why, function(a, b) return a.n > b.n end)
    for i, x in ipairs(why) do
        why[i] = ("%s %d"):format(x.k, x.n)
    end
    if #why > 0 then
        out("candidate checks with no deal, why: " .. table.concat(why, ", "))
        for _, f in ipairs(Dl.fails) do
            out(("  %s %s (%s): seen %s%s, cheapest buyout %s%s%s, limit %s, worth %s%s: %s"):format(date("%H:%M:%S", f.at),
                f.name or "?", f.src or "?", f.seen and ns.money(f.seen) or "-", f.seenKey and (" as " .. f.seenKey) or "",
                f.cheapest and ns.money(f.cheapest) or "-", (f.qty or 1) > 1 and (" for " .. f.qty) or "",
                f.rowKey and f.rowKey ~= f.seenKey and (" as " .. tostring(f.rowKey)) or "",
                f.limit and ns.money(f.limit) or "-", f.worth and ns.money(f.worth) or "-",
                f.minBid and (", lowest bid " .. ns.money(f.minBid)) or "", f.class))
        end
    end
    local hs = ns.Browse.holdStats
    if hs.held > 0 then
        out(("browse rows held until their item loaded (vendor, goods, all rounds): %d held, %d judged, %d became candidates, %d expired or failed; %d holding now")
            :format(hs.held, hs.judged, hs.found, hs.expired, ns.Browse.holdCount))
    end
    local vr = ns.Browse.vendorRows
    if vr.rounds > 0 then
        local known = vr.grey + vr.white + vr.other
        out(("vendor rounds: %d, avg %.1fs and %.1f pages, %.0f rows; rows by quality: grey %d (%.0f%% of known), white %d, other %d, not known yet %d; vendorGreys %d")
            :format(vr.rounds, vr.secs / vr.rounds, vr.pages / vr.rounds, vr.rows / vr.rounds, vr.grey,
            known > 0 and 100 * vr.grey / known or 0, vr.white, vr.other, vr.unknown, ns.db.settings.vendorGreys))
    end
    local g = ns.Browse.lowGreens
    if g.rounds > 0 then
        out(("greenLow rounds: %d, avg %.1fs and %.1f pages; greens at levels 1-%d: %d of %d rows with a known level (%.0f%%) of %d rows; greenLowFrom %d")
            :format(g.rounds, g.secs / g.rounds, g.pages / g.rounds, ns.Browse.LOW_GREENS, g.low, g.known,
            g.known > 0 and 100 * g.low / g.known or 0, g.rows, ns.db.settings.greenLowFrom))
    end
    -- How often each kind of round starts (since Start).
    local seen = {}
    for _, k in ipairs(ns.Browse.KIND_ORDER) do
        local ks = ns.Browse.kindSeen[k]
        if ks then
            seen[#seen + 1] = ks.n > 1 and ("%s every %.0fs (%d)"):format(k, (ks.last - ks.first) / (ks.n - 1), ks.n)
                or ("%s once"):format(k)
        end
    end
    if #seen > 0 then
        out("rounds since Start: " .. table.concat(seen, ", "))
    end
    out(("bought %d for %s; last purchase answered in %s"):format(B.stats.bought, ns.money(B.stats.spent),
        B.stats.lastMs and ("%.0f ms"):format(B.stats.lastMs) or "-"))
    local la = B.lastAnswer
    if la then
        out(("last press answered at %s: %s%s"):format(date("%H:%M:%S", la.at), la.what,
            la.ms and (" (%.0f ms)"):format(la.ms) or ""))
    end
    local bl = {}
    for fn, n in pairs(ns.blockedSeen) do
        bl[#bl + 1] = ("%s x%d"):format(fn, n)
    end
    if #bl > 0 then
        table.sort(bl)
        out("blocked by the game this session (blamed on this addon): " .. table.concat(bl, ", "))
    end
end
ns.status = status

local function settings(name, value)
    local s, spec = ns.db.settings, ns.Data.SETTINGS
    if not name then
        local keys = {}
        for k in pairs(spec) do
            keys[#keys + 1] = k
        end
        table.sort(keys)
        for _, k in ipairs(keys) do
            ns.print(k .. " = " .. tostring(s[k]))
        end
        return
    end
    local v = tonumber(value)
    local sp = spec[name]
    if not sp then
        return ns.print("unknown setting " .. name)
    end
    if not v or v < sp[2] or v > sp[3] then
        return ns.print(("%s must be a number from %s to %s"):format(name, sp[2], sp[3]))
    end
    local old = s[name]
    s[name] = v
    ns.print(name .. " = " .. v)
    ns.settingChanged(name, old)
end

-- After a setting changed (here or in the window): a minimum profit takes effect at once.
function ns.settingChanged(name, old)
    local v = ns.db.settings[name]
    if name == "minProfit" or name == "vendorMinProfit" or name == "deMinProfit" then
        if old and v < old then
            ns.Browse.forgetAll()
        end
        ns.Deals.minChanged(old ~= nil and v < old)
    elseif name == "deWorstLoss" or name == "deLikely" then
        ns.Deals.capChanged(old == nil or v > old)
    end
    ns.UI.syncSettings()
end

SLASH_FOREVERSNIPER1 = "/snipe"
SlashCmdList.FOREVERSNIPER = function(msg)
    local cmd, rest = (msg or ""):match("^%s*(%S*)%s*(.-)%s*$")
    cmd = cmd:lower()
    if cmd == "" then
        ns.UI.toggle()
    elseif cmd == "start" then
        ns.setRunning(true)
    elseif cmd == "stop" then
        ns.setRunning(false)
    elseif cmd == "status" then
        status()
    elseif cmd == "gate" then
        ns.gateReport()
    elseif cmd == "mem" then
        ns.memReport()
    elseif cmd == "set" then
        local name, value = rest:match("^(%S*)%s*(%S*)$")
        settings(name ~= "" and name or nil, value)
    elseif cmd == "test" then
        local id = itemIdFrom(rest)
        if not id then
            if rest ~= "" then
                -- Show exactly what arrived (escape codes visible) so a new link format can be read.
                ns.print("test: no item found in: " .. rest:gsub("|", "||"))
            end
            return ns.print("usage: /snipe test <shift-clicked item, item name or id> (buys one, at most "
                .. ns.money(ns.db.settings.testCap) .. ")")
        end
        if not ns.AH.open then
            return ns.print("open the auction house first")
        end
        ns.UI.show(true)
        ns.Deals.check(id, true, true, function(deal, why)
            if deal then
                ns.UI.status("test ready: press Buy next (or its Buy) to buy one " .. deal.name .. " for " .. ns.money(deal.unit))
            else
                ns.UI.status("test: " .. tostring(why))
            end
        end)
    elseif cmd == "price" then
        local id = itemIdFrom(rest)
        if not id then
            return ns.print("usage: /snipe price <shift-clicked item, item name or id>")
        end
        priceReport(id, rest, ns.print)
    elseif cmd == "filtertest" then
        if not ns.AH.open then
            return ns.print("open the auction house first")
        end
        ns.print("filter test: sending two browse queries (Uncommon and above; weapons and armour)...")
        ns.Browse.filterTest(ns.print)
    elseif cmd == "report" then
        -- Everything /snipe status and /snipe census print, in one window (one screenshot, or
        -- Ctrl+A, Ctrl+C to copy it as text).
        -- The census counts again every 5 s (3 times at most) while items it asked the game for
        -- are still loading, so one window ends up complete.
        local tries = 0
        local function build()
            tries = tries + 1
            local lines = {}
            local function add(m)
                lines[#lines + 1] = tostring(m)
            end
            local meta = C_AddOns and C_AddOns.GetAddOnMetadata or GetAddOnMetadata
            local ok, ver = pcall(meta, "ForeverSniper", "Version")
            add("Forever Sniper " .. (ok and ver or "?") .. " report, " .. date("%Y-%m-%d %H:%M:%S"))
            status(add)
            add("")
            ns.Ledger.report(add)
            add("")
            local unknown = ns.Browse.censusReport(add)
            if ns.Browse.bands then
                ns.Browse.bandReport(add)
            end
            if unknown and unknown > 0 and tries <= 3 and C_Timer and C_Timer.After then
                add(("  (counting again in 5 s, %d of 3)"):format(tries))
                C_Timer.After(5, function()
                    if ns.UI.reportShown() then
                        build()
                    end
                end)
            end
            ns.UI.report(lines)
        end
        build()
    elseif cmd == "ledger" and rest == "undo" then
        local name = ns.Ledger.undoRemove()
        ns.print(name and ("put %s back in the ledger"):format(name) or "nothing taken out of the ledger this session")
    elseif cmd == "ledger" and rest == "chat" then
        ns.Ledger.report(ns.print)
    elseif cmd == "ledger" then
        ns.LedgerWindow.toggle() -- the text is also in /snipe report, and /snipe ledger chat prints it
    elseif cmd == "census" and rest == "levels" then
        ns.Browse.bandCensus(ns.print)
    elseif cmd == "census" then
        ns.Browse.censusReport(ns.print)
    elseif cmd == "ignored" then
        local names = {}
        for _, v in pairs(ns.db.ignored) do
            names[#names + 1] = v
        end
        table.sort(names)
        ns.print(#names == 0 and "nothing ignored (right-click a deal to ignore it)"
            or ("%d ignored: %s"):format(#names, table.concat(names, ", ")))
    elseif cmd == "unignore" then
        if rest == "" then
            return ns.print("usage: /snipe unignore <item, as /snipe ignored names it> | all")
        end
        local out = ns.unignore(rest)
        ns.print(#out == 0 and ("not ignored: " .. rest)
            or ("no longer ignored (checked again from the next round): " .. table.concat(out, ", ")))
    elseif cmd == "reset" then
        if rest ~= "yes" then
            return ns.print("/snipe reset yes  wipes this realm's price history")
        end
        ns.realm.items, ns.realm.firstDay, ns.realm.scans, ns.realm.peak = {}, nil, 0, nil
        ns.Data.clearCache()
        ns.Deals.clear()
        ns.print("price history wiped")
    else
        ns.print(ns.Commands.usage())
    end
end
