-- Disenchant next: one press (its key binding, or its button) disenchants the next item in your
-- bags that the sniper bought and whose disenchant value beats reselling it. The button is a
-- secure macro button ("/cast Disenchant" then "/use bag slot"); its macro is only changed out of
-- combat, and picked again just before each press so it never points at a moved item.
-- A disenchant (UNIT_SPELLCAST_SUCCEEDED) takes the item out of the ledger's stock, with its
-- disenchant value at that moment. One you cast yourself counts the same (0.2.129): when the cast
-- starts, the item it is on is the locked one in your bags; if the sniper bought it, its
-- disenchant and materials are recorded as a press's would be.
local _, ns = ...
local P, V = ns.Pricing, ns.Value
local E = {}
ns.DE = E

E.SPELL = 13262 -- Disenchant
E.ARMED_SECS = 10 -- a cast this long after the press is that press's disenchant
E.MAX_FAILS = 2 -- an item whose disenchant failed this often is skipped (skill too low, can't be)
E.HAND_SECS = 10 -- a hand cast's success this long after its start is that cast's
E.LOOT_SECS = 60 -- materials looted this long after a disenchant are its (auto loot or by hand)
E.batch = nil -- the last disenchant's materials: { at, from, cost, mats, recs } (Ledger.deMat)

local button
E.next = nil -- { bag, slot, id, name, de, resale, buy }
E.armed = nil -- what the last press set out to disenchant: { ..., at }
E.hand = nil -- a Disenchant you cast yourself on an item the sniper bought: { next, at }
E.snap = nil -- a Disenchant you cast yourself, its item not known at the start: { at, counts }
E.pending = nil -- that cast succeeded: { at, counts, loot = { msg, ... } } until the bags say which item went
E.stats = { done = 0, value = 0, scans = 0, ms = 0, failed = 0 }
local dirty = true -- bags or the ledger changed: pick again

local function spellName()
    if C_Spell and C_Spell.GetSpellName then
        return C_Spell.GetSpellName(E.SPELL)
    end
    return GetSpellInfo and (GetSpellInfo(E.SPELL)) or nil
end

function E.known()
    if IsPlayerSpell then
        return IsPlayerSpell(E.SPELL)
    end
    return IsSpellKnown and IsSpellKnown(E.SPELL) or false
end

local function slotItem(bag, slot)
    if C_Container and C_Container.GetContainerItemInfo then
        local info = C_Container.GetContainerItemInfo(bag, slot)
        if info then
            return info.itemID, info.hyperlink
        end
        return nil
    end
    if GetContainerItemInfo then
        local _, _, _, _, _, _, link, _, _, id = GetContainerItemInfo(bag, slot)
        return id, link
    end
end

local function numSlots(bag)
    if C_Container and C_Container.GetContainerNumSlots then
        return C_Container.GetContainerNumSlots(bag)
    end
    return GetContainerNumSlots and GetContainerNumSlots(bag) or 0
end

-- What disenchanting one is worth against reselling it (after the cut and a lost relist deposit).
-- Returns de, resale (nil with no trusted market value), or nil when disenchanting doesn't win
-- (a vendor paying as much always wins: certain gold, no cast).
-- One material only (V.deSingle) and worth more than it cost: disenchanting wins over a resale.
function E.worth(id, key, cost, name)
    local day = ns.Data.today()
    local v = V.of(id, day, key ~= id and key or nil)
    if v.poor or not v.de or (v.vendor or 0) >= v.de then -- a vendor pays at least as much, for sure
        return nil
    end
    -- a post of it came back unsold: the Snipe tooltip's advice decides (a relist at today's price
    -- and its chance to sell, against disenchanting), so the button and the tooltip agree
    local st = name and ns.Tooltip.state(name)
    if st and st.expired > 0 and st.id == id then
        local tag, _, ah = ns.Tooltip.advice(st)
        if tag == "disenchant" then
            return v.de, ah
        end
        return nil, ah, tag
    end
    local resale
    if v.market then
        resale = math.floor(v.market * (1 - P.AH_CUT)) - P.lostDeposit(v.vendor, ns.db.settings)
    end
    if resale and resale > v.de and not (cost and v.de > cost and V.deSingle(id)) then
        return nil
    end
    return v.de, resale
end

-- Why Disenchant next doesn't take a buy (nil: it would): Post next says it for one bought to
-- disenchant (0.2.129).
function E.whyNot(b)
    if not E.known() then
        return "you don't know Disenchant"
    end
    if not (b.id and V.isGear(b.id)) then
        return "it isn't gear"
    end
    if (b.deFails or 0) >= E.MAX_FAILS then
        return ("disenchanting it failed %d times"):format(b.deFails)
    end
    local v = V.of(b.id, ns.Data.today(), b.key ~= b.id and b.key or nil)
    if v.poor then
        return "it's a grey"
    end
    if not v.de then
        return "its disenchant value isn't known right now (SkillRoute or material prices)"
    end
    if (v.vendor or 0) >= v.de then
        return ("a vendor pays %s, as much as disenchanting (%s)"):format(ns.money(v.vendor), ns.money(v.de))
    end
    local de, resale, tag = E.worth(b.id, b.key, b.cost / b.qty, b.name)
    if not de then
        if tag == "hold" then
            return "its post came back unsold and the AH is low now: hold (see its Snipe line)"
        end
        return ("a resale (%s) is worth more than disenchanting (%s)"):format(ns.money(resale or 0), ns.money(v.de))
    end
    return nil
end

-- The sniper's unsold gear buys still in the bags whose disenchant value wins; the best first.
function E.pick()
    local l = ns.realm and ns.realm.ledger
    E.next = nil
    if not l then
        return nil
    end
    local want = {} -- item id -> unsold buys
    for _, b in ipairs(l.buys) do
        if b.left > 0 and (b.deFails or 0) < E.MAX_FAILS and b.id and V.isGear(b.id) then
            local list = want[b.id]
            if not list then
                list = {}
                want[b.id] = list
            end
            list[#list + 1] = b
        end
    end
    if not next(want) then
        return nil
    end
    local t0 = debugprofilestop and debugprofilestop() or 0
    local best
    for bag = 0, (NUM_BAG_SLOTS or 4) do
        for slot = 1, numSlots(bag) or 0 do
            local id, link = slotItem(bag, slot)
            local list = id and want[id]
            if list then
                local name = ns.Ledger.linkName(link)
                for _, b in ipairs(list) do
                    if not name or b.name == name then
                        local de, resale = E.worth(id, b.key, b.cost / b.qty, b.name)
                        if de and (not best or de > best.de) then
                            best = { bag = bag, slot = slot, id = id, name = b.name, de = de, resale = resale, buy = b }
                        end
                        break
                    end
                end
            end
        end
    end
    E.stats.scans = E.stats.scans + 1
    E.stats.ms = (debugprofilestop and debugprofilestop() or 0) - t0
    E.next = best
    return best
end

function E.macro(n)
    local spell = spellName()
    if not (n and spell) then
        return ""
    end
    return ("/cast %s\n/use %d %d"):format(spell, n.bag, n.slot)
end

-- The button only shows in Post next's place: while the ledger window is open and something waits
-- to be disenchanted it covers Post next and its text (Disenchant, then Post next once it is done).
-- Otherwise it is hidden; its key binding still works (a hidden secure button still takes a
-- binding's click). Out of combat only (a secure button can't move, show or hide in combat).
E.DOCK_EXTRA = 202 -- covers Post next's text too, so the item's name fits
local docked = false
function E.place()
    if not button then
        return
    end
    if InCombatLockdown and InCombatLockdown() then
        dirty = true
        return
    end
    local pb = ns.LedgerWindow and ns.LedgerWindow.postButton
    local left = E.next and pb and pb.IsVisible and pb:IsVisible() and pb:GetLeft()
    if left then
        local k = pb:GetEffectiveScale() / button:GetEffectiveScale()
        button:ClearAllPoints()
        button:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", left * k, pb:GetBottom() * k)
        button:SetSize((pb:GetWidth() + E.DOCK_EXTRA) * k, pb:GetHeight() * k)
        button:Show()
        docked = true
    else
        button:Hide()
        docked = false
    end
end

function E.docked()
    return docked
end

-- Pick the next item and set the button's macro; out of combat only (else after combat).
function E.refresh()
    if not button then
        return
    end
    if InCombatLockdown and InCombatLockdown() then
        dirty = true
        return
    end
    dirty = false
    local n = E.known() and E.pick() or nil
    button:SetAttribute("type", "macro")
    button:SetAttribute("macrotext", E.macro(n))
    if n then
        button:SetText(("Disenchant: %s"):format(n.name))
    end
    E.place()
end

function E.text()
    local n = E.next
    if not n then
        return nil
    end
    return ("disenchant next: %s (%s vs resale %s)"):format(n.name, ns.money(n.de),
        n.resale and ns.money(n.resale) or "none")
end

function E.init()
    if button or not CreateFrame then
        return
    end
    button = ns.Skin.button(UIParent, "", "primary", 120, 28, nil, "ForeverSniperDEButton", "SecureActionButtonTemplate")
    ns.Skin.setKind(button, "primary")
    button:SetFrameStrata("DIALOG") -- above the windows, over Post next
    button:RegisterForClicks("AnyUp", "AnyDown")
    -- Just before the secure click: pick again (the bags may have changed) and remember the target.
    button:SetScript("PreClick", function()
        if not (InCombatLockdown and InCombatLockdown()) then
            E.refresh()
        end
        if E.next then
            E.armed = { at = GetTime(), next = E.next }
        end
    end)
    button:Hide()
    E.refresh()
end

-- Events (Core.lua) ---------------------------------------------------------------------------
function E.onBags()
    E.resolve()
    dirty = true
    E.refresh()
end

function E.onCombatEnd()
    if dirty then
        E.refresh()
    end
end

-- The locked items in the bags (one being disenchanted is locked while the cast runs).
local function locked()
    local out = {}
    for bag = 0, (NUM_BAG_SLOTS or 4) do
        for slot = 1, numSlots(bag) or 0 do
            local isLocked, id, link
            if C_Container and C_Container.GetContainerItemInfo then
                local info = C_Container.GetContainerItemInfo(bag, slot)
                if info then
                    isLocked, id, link = info.isLocked, info.itemID, info.hyperlink
                end
            elseif GetContainerItemInfo then
                local _, _, l, _, _, _, lk, _, _, i = GetContainerItemInfo(bag, slot)
                isLocked, id, link = l, i, lk
            end
            if isLocked and id then
                out[#out + 1] = { bag = bag, slot = slot, id = id, link = link }
            end
        end
    end
    return out
end

-- How many of each unsold gear buy's item the bags hold: id -> count (gear doesn't stack).
local function buyCounts(l)
    local want = {}
    for _, b in ipairs(l.buys) do
        if b.left > 0 and b.id and V.isGear(b.id) then
            want[b.id] = 0
        end
    end
    if not next(want) then
        return nil
    end
    for bag = 0, (NUM_BAG_SLOTS or 4) do
        for slot = 1, numSlots(bag) or 0 do
            local id = slotItem(bag, slot)
            if id and want[id] then
                want[id] = want[id] + 1
            end
        end
    end
    return want
end

-- UNIT_SPELLCAST_START: a Disenchant not started by the button; on an item the sniper bought?
-- Known when the item shows locked; otherwise the bags are counted now and again after it
-- succeeds (0.2.138): the sniper's item that went is the one disenchanted.
function E.onCastStart(unit, spellID)
    if unit ~= "player" or spellID ~= E.SPELL then
        return
    end
    local a = E.armed
    if a and GetTime() - a.at <= E.ARMED_SECS then
        return -- the button's own cast
    end
    E.hand, E.snap = nil, nil
    local l = ns.realm and ns.realm.ledger
    if not l then
        return
    end
    local counts = buyCounts(l)
    E.snap = counts and { at = GetTime(), counts = counts } or nil
    for _, it in ipairs(locked()) do
        local name = ns.Ledger.linkName(it.link)
        for _, b in ipairs(l.buys) do
            if b.left > 0 and b.id == it.id and (not name or b.name == name) then
                local v = V.of(b.id, ns.Data.today(), b.key ~= b.id and b.key or nil)
                E.hand = { at = GetTime(), next = { bag = it.bag, slot = it.slot, id = b.id, name = b.name,
                    de = v.de or 0, buy = b } }
                return
            end
        end
    end
end

function E.onCast(unit, spellID, ok)
    if unit ~= "player" or spellID ~= E.SPELL then
        return
    end
    local a, byHand = E.armed, false
    if not a or GetTime() - a.at > E.ARMED_SECS then
        a, byHand = E.hand, true
        local sn = E.snap
        E.snap = nil
        if not a or GetTime() - a.at > E.HAND_SECS then
            E.hand = nil
            if ok and sn and GetTime() - sn.at <= E.HAND_SECS then
                -- no locked item seen at the start: the bags will say which went
                E.pending = { at = GetTime(), counts = sn.counts, loot = {} }
                E.resolve()
            end
            return
        end
    end
    if byHand then
        E.hand = nil
    else
        E.armed = nil
    end
    local n, b = a.next, a.next.buy
    if ok and b.left <= 0 then
        return -- sold or disenchanted since
    end
    if ok then
        E.done(n, b, byHand)
    elseif byHand then
        return -- your own cast failed: nothing to skip next time
    else
        b.deFails = (b.deFails or 0) + 1
        E.stats.failed = E.stats.failed + 1
        if b.deFails >= E.MAX_FAILS then
            ns.print(("can't disenchant %s (failed %d times): skipped"):format(n.name, b.deFails))
        end
    end
    E.onBags()
end

-- One disenchant of a buy went through: off its stock, its materials (loot just after) into the
-- ledger at its cost.
function E.done(n, b, byHand)
    E.batch = { at = GetTime(), from = n.name, cost = math.floor(b.cost / b.qty + 0.5),
        mats = V.deMats(n.id) or {}, recs = {} }
    b.left = b.left - 1
    b.de, b.deValue = (b.de or 0) + 1, (b.deValue or 0) + n.de
    E.stats.done, E.stats.value = E.stats.done + 1, E.stats.value + n.de
    ns.Ledger.changed()
    ns.UI.status(("disenchanted %s (worth about %s)%s"):format(n.name, ns.money(n.de),
        byHand and ", cast by hand" or ""))
end

-- A hand cast that succeeded without a known item: once the bags hold one fewer of a sniper
-- buy's item, that buy was disenchanted; loot that came first is read then. Gives up after
-- HAND_SECS.
function E.resolve()
    local p = E.pending
    if not p then
        return
    end
    if GetTime() - p.at > E.HAND_SECS then
        E.pending = nil
        return
    end
    local l = ns.realm and ns.realm.ledger
    local now = l and buyCounts(l) or {}
    for id, before in pairs(p.counts) do
        if (now[id] or 0) < before then
            for _, b in ipairs(l.buys) do
                if b.id == id and b.left > 0 then
                    E.pending = nil
                    local v = V.of(id, ns.Data.today(), b.key ~= id and b.key or nil)
                    E.done({ id = id, name = b.name, de = v.de or 0 }, b, true)
                    for _, msg in ipairs(p.loot) do
                        E.onLoot(msg)
                    end
                    return
                end
            end
        end
    end
end

-- "You receive loot: %s." (the game's own text) as a pattern capturing the link (and count).
local patterns = {}
local function lootPattern(fmt)
    if type(fmt) ~= "string" then
        return nil
    end
    local p = patterns[fmt]
    if p == nil then
        p = fmt:gsub("%%%d?%$?s", "\1"):gsub("%%%d?%$?d", "\2")
        p = p:gsub("[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%0")
        p = "^" .. p:gsub("\1", "(.+)"):gsub("\2", "(%%d+)") .. "$"
        patterns[fmt] = p
    end
    return p
end
E.lootPattern = lootPattern

-- The item link and count in a loot message of your own, or nil.
function E.parseLoot(msg)
    if type(msg) ~= "string" then
        return nil
    end
    for _, f in ipairs({ LOOT_ITEM_SELF_MULTIPLE, LOOT_ITEM_PUSHED_SELF_MULTIPLE }) do
        local p = lootPattern(f)
        local link, n
        if p then
            link, n = msg:match(p)
        end
        if link then
            return link, tonumber(n)
        end
    end
    for _, f in ipairs({ LOOT_ITEM_SELF, LOOT_ITEM_PUSHED_SELF }) do
        local p = lootPattern(f)
        local link = p and msg:match(p)
        if link then
            return link, 1
        end
    end
end

-- CHAT_MSG_LOOT: a material of the last disenchant (one it can give, within LOOT_SECS).
function E.onLoot(msg)
    if E.pending then
        local q = E.pending.loot
        q[#q + 1] = msg -- read once the bags say which item it came from
        return E.resolve()
    end
    local b = E.batch
    if not b or GetTime() - b.at > E.LOOT_SECS then
        return
    end
    local link, n = E.parseLoot(msg)
    local id = link and tonumber(link:match("item:(%d+)"))
    local name = ns.Ledger.linkName(link)
    if id and name and n and n > 0 and b.mats[id] then
        ns.Ledger.deMat(b, id, name, n)
        ns.Sell.changed()
    end
end

return E
