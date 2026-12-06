-- Disenchant next: one press (its key binding, or its button) disenchants the next item in your
-- bags that the sniper bought and whose disenchant value beats reselling it. The button is a
-- secure macro button ("/cast Disenchant" then "/use bag slot"); its macro is only changed out of
-- combat, and picked again just before each press so it never points at a moved item.
-- A disenchant (UNIT_SPELLCAST_SUCCEEDED) takes the item out of the ledger's stock, with its
-- disenchant value at that moment.
local _, ns = ...
local P, V = ns.Pricing, ns.Value
local E = {}
ns.DE = E

E.SPELL = 13262 -- Disenchant
E.ARMED_SECS = 10 -- a cast this long after the press is that press's disenchant
E.MAX_FAILS = 2 -- an item whose disenchant failed this often is skipped (skill too low, can't be)

local button
E.next = nil -- { bag, slot, id, name, de, resale, buy }
E.armed = nil -- what the last press set out to disenchant: { ..., at }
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
-- Returns de, resale (nil with no trusted market value), or nil when disenchanting doesn't win.
function E.worth(id, key)
    local day = ns.Data.today()
    local v = V.of(id, day, key ~= id and key or nil)
    if v.poor or not v.de then
        return nil
    end
    local resale
    if v.market then
        resale = math.floor(v.market * (1 - P.AH_CUT)) - P.lostDeposit(v.vendor, ns.db.settings)
    end
    if resale and resale > v.de then
        return nil
    end
    return v.de, resale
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
                        local de, resale = E.worth(id, b.key)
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
        button:Show()
    else
        button:Hide()
    end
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
    button = CreateFrame("Button", "ForeverSniperDEButton", UIParent, "SecureActionButtonTemplate,UIPanelButtonTemplate")
    button:SetSize(220, 24)
    ns.UI.place(button, "de", "CENTER", "CENTER", 300, -60)
    button:SetMovable(true)
    button:RegisterForDrag("LeftButton")
    button:SetScript("OnDragStart", function(self)
        if IsShiftKeyDown and IsShiftKeyDown() then
            self:StartMoving() -- shift-drag moves it
        end
    end)
    ns.UI.remember(button, "de")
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
    dirty = true
    E.refresh()
end

function E.onCombatEnd()
    if dirty then
        E.refresh()
    end
end

function E.onCast(unit, spellID, ok)
    if unit ~= "player" or spellID ~= E.SPELL then
        return
    end
    local a = E.armed
    if not a or GetTime() - a.at > E.ARMED_SECS then
        return -- a disenchant not started by this button
    end
    E.armed = nil
    local n, b = a.next, a.next.buy
    if ok then
        b.left = b.left - 1
        b.de, b.deValue = (b.de or 0) + 1, (b.deValue or 0) + n.de
        E.stats.done, E.stats.value = E.stats.done + 1, E.stats.value + n.de
        ns.Ledger.changed()
        ns.UI.status(("disenchanted %s (worth about %s)"):format(n.name, ns.money(n.de)))
    else
        b.deFails = (b.deFails or 0) + 1
        E.stats.failed = E.stats.failed + 1
        if b.deFails >= E.MAX_FAILS then
            ns.print(("can't disenchant %s (failed %d times): skipped"):format(n.name, b.deFails))
        end
    end
    E.onBags()
end

return E
