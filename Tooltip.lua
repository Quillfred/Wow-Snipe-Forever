-- The item tooltip's "Snipe: Resale" line, on an item in your bags that the sniper bought on the AH
-- and you still hold: what it was bought for (Resale, Vendor or Disenchant). Not on AH listings,
-- the deal list, the mailbox or chat links: only the bags (and the bank). Posted, sold, vendored or
-- disenchanted, it leaves your bags and the line goes with it.
-- Once a post of it has come back unsold (an expiry mail), the line says what to do with it now,
-- from the current numbers (T.advise): relist it (Resale), sell it to a vendor, disenchant it, or
-- hold it while the AH's cheapest sits well under its usual price.
-- It goes above SkillRoute's lines, with a blank line between, when SkillRoute is loaded: this file
-- registers its tooltip call as it loads, and ForeverSniper loads before SkillRoute. No Blizzard
-- function is hooked: TooltipDataProcessor's own post-call, or the tooltip's script (HookScript)
-- on older clients.
local _, ns = ...
local T = {}
ns.Tooltip = T

T.TAGS = { market = "Resale", vendor = "Vendor", disenchant = "Disenchant", hold = "Hold" }
T.HOLD_RGB = { 0.55, 0.85, 0.62 } -- Hold's colour (no deal row has it)
T.LABEL = "|cff9aa3ad" -- "Snipe:" in grey (Skin's muted); the tag in its deal-row colour (Skin.TAGS)
T.NOTE = "|cff9aa3ad" -- the advice's reason line
T.HOLD_DROP = 0.9 -- the AH's cheapest at or under this share of its usual price: low now (Hold)
T.ADVICE_SECS = 60 -- advice is worked out again after this long (or a scan, or a ledger change)

-- The tag's text colour as the sniper window's deal rows show it.
function T.color(reason)
    local t = ns.Skin and ns.Skin.TAGS[reason]
    local c = reason == "hold" and T.HOLD_RGB or t and t[2] or { 1, 1, 1 }
    return ("|cff%02x%02x%02x"):format(c[1] * 255 + 0.5, c[2] * 255 + 0.5, c[3] * 255 + 0.5)
end

-- [item name, suffix included] = { reason (the latest buy's), id, key, units (bought units left
-- that are not on the AH), since (the oldest such buy), expired (posts of it back unsold since) }
local index -- nil: rebuild

-- The ledger changed: the index is rebuilt at the next tooltip.
function T.changed()
    index = nil
end

local function build()
    local l = ns.realm and ns.realm.ledger
    if not l then
        return nil -- not loaded yet: nothing cached
    end
    index = {}
    for _, b in ipairs(l.buys or {}) do -- oldest first: the latest buy of a name gives the tag
        if b.left > 0 and T.TAGS[b.reason] then
            local st = index[b.name]
            if not st then
                st = { units = 0, since = b.at, expired = 0 }
                index[b.name] = st
            end
            st.reason, st.id, st.key, st.units = b.reason, b.id, b.key, st.units + b.left
        end
    end
    -- units on the AH (live posts), or sold with the mail not read yet, are not in the bags
    -- (as Post next counts them: a post your last auction list no longer has is off the AH)
    local onAH = ns.Sell and ns.Sell.onAH
    for _, p in ipairs(l.posts or {}) do
        local st = index[p.name]
        if st then
            if p.state == "live" and not (onAH and p.auctionID and not onAH[p.auctionID]) then
                st.units = st.units - p.qty
            elseif p.state == "sold" and p.waiting then
                st.units = st.units - (p.waitQty or p.qty)
            end
        end
    end
    for _, e in ipairs(l.expired or {}) do -- an expiry mail of it since it was bought
        local st = index[e.name]
        if st and e.at >= st.since then
            st.expired = st.expired + 1
        end
    end
    return index
end

-- The held state of an item name (nil: the sniper holds none of it outside the AH).
function T.state(name)
    local ix = index or build()
    local st = ix and name and ix[name]
    return st and st.units > 0 and st or nil
end

-- The reason the latest buy of an item name still held was made under (nil: none).
function T.tag(name)
    local st = T.state(name)
    return st and st.reason or nil
end

local function silverDown(c)
    return math.floor(c / 100) * 100
end

-- What to do now with a held item whose post came back unsold: tag, reason line, and a relist's
-- worth per unit when known (Disenchant next and Post next go by the same, 0.2.137).
-- Each way, per unit: a vendor's price; disenchanting's expected value (you know Disenchant, gear);
-- a relist at Post next's price (1 silver under the cheapest at the last scan, else its usual price)
-- worth chance x its net + (1 - chance) x the best other way, less the deposits a relist expects to
-- lose. chance: the resale confidence of the units you hold selling in sellDays (the deal list's,
-- learned from your resales; the sale speed already counts your expiries). Relisting wins when it is
-- worth at least the best other way; else, when the cheapest is at or under HOLD_DROP of the usual
-- price and a relist at the usual price would win, hold it; else the best other way.
function T.advise(st)
    local P, V, s = ns.Pricing, ns.Value, ns.db.settings
    local id, key = st.id, st.key
    local v = V.of(id, ns.Data.today(), key ~= id and key or nil)
    local vendor = ns.vendorPrice(id) or 0
    local de = ns.DE.known() and V.isGear(id) and not v.poor and v.de or nil
    local alt, altTag = vendor, "vendor"
    if de and de > vendor then
        alt, altTag = de, "disenchant"
    end
    local usual = v.relist
    local snap = ns.realm.snap and ns.realm.snap[key]
    local low = snap and snap.sitU
    local price = low and (low > 100 and silverDown(low - 1) or low) or usual
    local chance = v.rate and ns.Deals.confidence(v.rate, v.watched, st.units, s)
    local lost = P.lostDeposit(ns.sellPrice(id) or 0, s)
    local function worth(p)
        return math.floor(chance * math.floor(p * (1 - P.AH_CUT)) + (1 - chance) * alt - lost)
    end
    local money = ns.money
    local altText = altTag == "vendor" and ("a vendor pays %s"):format(money(alt))
        or ("disenchanting gives about %s"):format(money(alt))
    if not (price and price > 0 and chance) then
        if alt > 0 then
            return altTag, ("no AH %s known: %s"):format(price and "sale speed" or "price", altText)
        end
        return "hold", "no AH price or sale speed known, and nothing else pays"
    end
    local ah = worth(price)
    local listed = low and ("cheapest %s"):format(money(low)) or "none listed"
    if ah >= alt then
        return "market", ("relist at %s (%s): %d%% to sell in %s d, worth ~%s%s"):format(money(price), listed,
            math.floor(chance * 100 + 0.5), tostring(s.sellDays), money(ah),
            alt > 0 and (" against %s"):format(money(alt)) or ""), ah
    end
    if usual and low and price <= usual * T.HOLD_DROP and worth(usual) >= alt then
        return "hold", ("the AH is low (%s, usually %s): wait for it to come back"):format(listed, money(usual)), ah
    end
    if alt > 0 then
        return altTag, ("%s; a relist at %s is worth ~%s (%d%% to sell)"):format(altText, money(price),
            money(math.max(0, ah)), math.floor(chance * 100 + 0.5)), ah
    end
    return "hold", ("a relist at %s loses its deposits more often than not, and nothing else pays"):format(money(price))
end

-- The advice for a held name, kept until a scan, a ledger change (a new index) or ADVICE_SECS.
function T.advice(st)
    local now, scans = time(), ns.realm.scans or 0
    local a = st.advice
    if not (a and a.scans == scans and now - a.at < T.ADVICE_SECS) then
        local tag, why, ah = T.advise(st)
        a = { tag = tag, why = why, ah = ah, scans = scans, at = now }
        st.advice = a
    end
    return a.tag, a.why, a.ah
end

-- The tooltip shows an item in your bags (or bank): the game's tooltip data says which call
-- filled it (GetBagItem); without it, its owner is a bag slot.
function T.inBags(tt)
    local info = tt.GetPrimaryTooltipInfo and tt:GetPrimaryTooltipInfo()
    if type(info) == "table" and info.getterName then
        return info.getterName == "GetBagItem"
    end
    local owner = tt.GetOwner and tt:GetOwner()
    if type(owner) ~= "table" then
        return false
    end
    if owner.GetBagID then
        return true
    end
    local parent = owner.GetParent and owner:GetParent()
    local pname = parent and parent.GetName and parent:GetName()
    return type(pname) == "string" and pname:match("^ContainerFrame%d") ~= nil
end

local function skillRoute()
    local f = C_AddOns and C_AddOns.IsAddOnLoaded or IsAddOnLoaded
    return f and f("SkillRoute") and true or false
end

-- Adds the lines to a tooltip showing an item (once per showing).
function T.add(tt)
    if not (tt and tt.GetItem and tt.AddLine) then
        return
    end
    local st = T.state((tt:GetItem()))
    if not st or not T.inBags(tt) then
        return
    end
    local reason, why = st.reason, nil
    if st.expired > 0 then
        reason, why = T.advice(st)
    end
    tt:AddLine(" ") -- apart from the game's lines (Sell Price)
    tt:AddLine(T.LABEL .. "Snipe:|r " .. T.color(reason) .. T.TAGS[reason] .. "|r")
    if why then
        tt:AddLine(("%sunsold %s: %s|r"):format(T.NOTE, st.expired == 1 and "once" or (st.expired .. " times"), why), nil, nil,
            nil, true)
    end
    if skillRoute() then
        tt:AddLine(" ")
    end
end

function T.register()
    local TDP = TooltipDataProcessor
    if TDP and TDP.AddTooltipPostCall and Enum and Enum.TooltipDataType and Enum.TooltipDataType.Item then
        TDP.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tt)
            T.add(tt)
        end)
        return "post-call"
    end
    local n = 0
    for _, tt in ipairs({ GameTooltip, ItemRefTooltip, ShoppingTooltip1, ShoppingTooltip2 }) do
        if tt and tt.HookScript and tt:HasScript("OnTooltipSetItem") then
            tt:HookScript("OnTooltipSetItem", T.add)
            n = n + 1
        end
    end
    return n > 0 and "scripts" or nil
end
T.how = T.register()
