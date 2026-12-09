-- The item tooltip's "Snipe: Resale" line: what the sniper bought an item you still hold for
-- (Resale, Vendor or Disenchant, from the ledger's buys not yet sold). It goes above SkillRoute's
-- lines, with a blank line between, when SkillRoute is loaded: this file registers its tooltip
-- call as it loads, and ForeverSniper loads before SkillRoute. No Blizzard function is hooked:
-- TooltipDataProcessor's own post-call, or the tooltip's script (HookScript) on older clients.
local _, ns = ...
local T = {}
ns.Tooltip = T

T.TAGS = { market = "Resale", vendor = "Vendor", disenchant = "Disenchant" }
T.LABEL = "|cff9aa3ad" -- "Snipe:" in grey (Skin's muted); the tag in its deal-row colour (Skin.TAGS)

-- The tag's text colour as the sniper window's deal rows show it.
function T.color(reason)
    local t = ns.Skin and ns.Skin.TAGS[reason]
    local c = t and t[2] or { 1, 1, 1 }
    return ("|cff%02x%02x%02x"):format(c[1] * 255 + 0.5, c[2] * 255 + 0.5, c[3] * 255 + 0.5)
end

local index -- [item name, suffix included] = reason of the latest buy still held; nil: rebuild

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
    for _, b in ipairs(l.buys or {}) do -- oldest first: the latest buy of a name wins
        if b.left > 0 and T.TAGS[b.reason] then
            index[b.name] = b.reason
        end
    end
    return index
end

-- The reason the latest buy of an item name still held was made under (nil: none).
function T.tag(name)
    local ix = index or build()
    return ix and name and ix[name] or nil
end

local function skillRoute()
    local f = C_AddOns and C_AddOns.IsAddOnLoaded or IsAddOnLoaded
    return f and f("SkillRoute") and true or false
end

-- Adds the line to a tooltip showing an item (once per showing).
function T.add(tt)
    if not (tt and tt.GetItem and tt.AddLine) then
        return
    end
    local name = tt:GetItem()
    local reason = T.tag(name)
    if not reason then
        return
    end
    tt:AddLine(" ") -- apart from the game's lines (Sell Price)
    tt:AddLine(T.LABEL .. "Snipe:|r " .. T.color(reason) .. T.TAGS[reason] .. "|r")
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
