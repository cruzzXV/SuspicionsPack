-- SuspicionsPack — BiS Route (WoW: Forever only, see the .toc gate)
--
-- Import a BiS list from wowsims.com/forever by its link, and get a route in game: which
-- dungeon, in what order, and how each piece is had (boss, quest, vendor, crafting). The route
-- is Route.lua's; this file is the game's side of it:
--   * the lists, per character, one of them active; the route of the active one, built at
--     import, at a change of list and at login, then only ticked as pieces come in;
--   * the window, in Plumber's panel like the options;
--   * a reminder on entering a dungeon of the route, the piece's line in item tooltips, a banner
--     and a sound when a piece drops (loot window or group roll); the same, calmer, for an item
--     that beats what you wear while that slot's BiS is not yours;
--   * vendor prices, read off every merchant window opened, for the whole account.
--
-- Names come from the client in its language (items, zones, wings, quests, professions,
-- factions); bosses and vendors keep wowsims' English names unless the creature cache has them.

local SP = SuspicionsPack

local BR = SP:NewSPModule("BisRoute", "bisRoute")
SP.BisRoute = BR

local Route  = SP.BisRoute_Route
local Import = SP.BisImport

local _issecretvalue = issecretvalue or function() return false end
local floor, max, min = math.floor, math.max, math.min

-- ============================================================
-- The game's numbers
-- ============================================================
-- A list slot (wowsims' ItemSlot order) → the inventory slot, and its name in the client.
local INV_SLOT = { 1, 2, 3, 15, 5, 9, 10, 6, 7, 8, 11, 12, 13, 14, 16, 17, 18 }
local SLOT_GLOBAL = { "HEADSLOT", "NECKSLOT", "SHOULDERSLOT", "BACKSLOT", "CHESTSLOT", "WRISTSLOT",
    "HANDSSLOT", "WAISTSLOT", "LEGSSLOT", "FEETSLOT", "FINGER0SLOT", "FINGER1SLOT", "TRINKET0SLOT",
    "TRINKET1SLOT", "MAINHANDSLOT", "SECONDARYHANDSLOT", "RANGEDSLOT" }
local SLOT_ENGLISH = { "Head", "Neck", "Shoulders", "Back", "Chest", "Wrist", "Hands", "Waist", "Legs",
    "Feet", "Finger", "Finger", "Trinket", "Trinket", "Main Hand", "Off Hand", "Ranged" }

-- wowsims' professions → the game's skill lines.
local SKILL_LINE = { [1] = 171, [2] = 164, [3] = 333, [4] = 202, [5] = 182, [6] = 773, [8] = 165,
                     [9] = 186, [10] = 393, [11] = 197 }

-- Proficiencies, as the spells the game teaches them with. wowsims' ArmorType, WeaponType
-- (one hand, two hands) and RangedWeaponType.
local ARMOR_SPELL = { [1] = 9078, [2] = 9077, [3] = 8737, [4] = 750 }
local WEAPON_SPELL = {
    [1] = { 196, 197 },   -- axes
    [2] = { 1180 },       -- daggers
    [3] = { 15590 },      -- fist weapons
    [4] = { 198, 199 },   -- maces
    [6] = { 200, 200 },   -- polearms
    [7] = { 9116 },       -- shields
    [8] = { 227, 227 },   -- staves
    [9] = { 201, 202 },   -- swords
}
local RANGED_SPELL = { [1] = 264, [2] = 5011, [3] = 266, [4] = 2567, [5] = 5009 }
local RELIC_TYPES = { [6] = true, [7] = true, [8] = true, [9] = true }

local FACTION = { Alliance = 1, Horde = 2 }

local WOWHEAD = "https://www.wowhead.com/forever/item=%d"

-- ============================================================
-- Look
-- ============================================================
local Skin = SP.Skin
local FT   = Skin.FOREVER_TEXT
local GREEN = { 0.45, 0.85, 0.45, 1 }
local GREY  = { 0.45, 0.42, 0.38, 1 }

local function Font(fs, size)
    SP.SetFontSafe(fs, STANDARD_TEXT_FONT, size, "")
    fs:SetShadowColor(0, 0, 0, 0.9)
    fs:SetShadowOffset(1, -1)
end
local function Tint(fs, c) fs:SetTextColor(c[1], c[2], c[3], c[4] or 1) end
local function Text(parent, size, color, layer)
    local fs = parent:CreateFontString(nil, layer or "OVERLAY")
    Font(fs, size)
    Tint(fs, color or FT.cream)
    fs:SetJustifyH("LEFT")
    fs:SetWordWrap(false)
    return fs
end

-- ============================================================
-- State
-- ============================================================
local active = false
local route           -- the active list's route, or nil
local routeFor        -- the list table it was built for
local settled = false -- the bags have been read once since login: the route was rebuilt then
local win             -- the window, built at its first opening
local Render          -- defined with the window
local pendingRender = false

local function CharData()
    local c = SP.GetCharDB()
    if type(c.bisRoute) ~= "table" then c.bisRoute = { lists = {}, active = 0 } end
    c.bisRoute.lists = c.bisRoute.lists or {}
    return c.bisRoute
end

local function Prices()
    local g = SP.GetGlobalDB()
    if type(g.bisRoutePrices) ~= "table" then g.bisRoutePrices = {} end
    return g.bisRoutePrices
end

local function ActiveList()
    local d = CharData()
    return d.lists[d.active]
end

-- ============================================================
-- The character
-- ============================================================
local function PlayerFaction() return FACTION[UnitFactionGroup("player") or ""] or 0 end
local function PlayerClass() return select(3, UnitClass("player")) end

local function Owned(itemID)
    if not itemID then return false end
    return C_Item.GetItemCount(itemID, true) > 0 or C_Item.IsEquippedItem(itemID)
end

local function Wallet(currency)
    local info = C_CurrencyInfo.GetCurrencyInfo(currency)
    if _issecretvalue(info) or not info then return 0 end
    return info.quantity or 0
end

local function Money() return GetMoney() or 0 end

local function Worn(slot)
    local id = GetInventoryItemID("player", INV_SLOT[slot])
    if _issecretvalue(id) then return nil end
    return id
end

local function Knows(spell)
    return C_SpellBook.IsSpellKnown(spell) and true or false
end

-- Whether this character can wear `gear` (wowsims' enums), as the game teaches proficiencies.
-- Every class knows cloth: when even that reads false, the check says nothing, so it allows.
local function CanWear(gear)
    if not Knows(9078) then return true end
    if gear.type == 13 then
        local spells = WEAPON_SPELL[gear.weapon]
        if not spells then return true end
        return Knows(spells[gear.hand == 4 and 2 or 1])
    elseif gear.type == 14 then
        if RELIC_TYPES[gear.ranged] then return true end   -- the class list says
        local spell = RANGED_SPELL[gear.ranged]
        return not spell or Knows(spell)
    end
    local spell = ARMOR_SPELL[gear.armor]
    return not spell or Knows(spell)
end

local function ItemLevel(itemID)
    local ok, level = pcall(C_Item.GetDetailedItemLevelInfo, itemID)
    if ok and type(level) == "number" then return level end
    return 0
end

local function Context()
    return {
        faction = PlayerFaction(), class = PlayerClass(), owned = Owned, wallet = Wallet,
        money = Money, prices = Prices(), worn = Worn, canWear = CanWear, itemLevel = ItemLevel,
    }
end

-- ============================================================
-- Names, in the client's language when it has them
-- ============================================================
local function Later() -- an answer came in: the window draws again, once
    if pendingRender then return end
    pendingRender = true
    C_Timer.After(0.2, function()
        pendingRender = false
        if win and win:IsShown() then Render() end
    end)
end

local asked = {}
local function ItemName(id)
    local name = C_Item.GetItemNameByID(id)
    if name then return name end
    if not asked[id] then asked[id] = true; C_Item.RequestLoadItemDataByID(id) end
    return RETRIEVING_ITEM_INFO or "..."
end

local function ItemColor(id)
    local q = C_Item.GetItemQualityByID(id)
    local c = q and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[q]
    if c then return { c.r, c.g, c.b, 1 } end
    return FT.cream
end

local function SlotName(slot, itemID)
    if slot == 17 and itemID then
        local gear = Route.Gear(itemID)
        if gear and RELIC_TYPES[gear.ranged] and RELICSLOT then return RELICSLOT end
    end
    return _G[SLOT_GLOBAL[slot]] or SLOT_ENGLISH[slot]
end

local function ZoneName(zone)
    if zone and zone > 0 then
        local name = C_Map.GetAreaInfo(zone)
        if name and name ~= "" then return name end
        return SP.BisRouteData.zones[zone] or ("Zone " .. zone)
    end
    return ""
end

local function WingName(lfg)
    local ok, info = pcall(C_LFGInfo.GetDungeonInfo, lfg)
    if ok and type(info) == "table" and info.name and info.name ~= "" then return info.name end
    return SP.BisRouteData.wingNames[lfg] or ""
end

-- The creature cache, by a unit link of the NPC: works only for what the client has seen. Asked
-- once per NPC; wowsims' English name otherwise. In an instance the name comes back secret: the
-- English one there, and asked again after the next zone change.
local npcNames, npcSecret = {}, {}
local function NpcName(npc)
    local name = npcNames[npc]
    if name == nil and not npcSecret[npc] then
        name = false
        if C_TooltipInfo and C_TooltipInfo.GetHyperlink then
            local ok, data = pcall(C_TooltipInfo.GetHyperlink, ("unit:Creature-0-0-0-0-%d-0000000000"):format(npc))
            local line = ok and type(data) == "table" and data.lines and data.lines[1]
            local text = line and line.leftText
            if _issecretvalue(text) then
                npcSecret[npc], name = true, nil
            elseif type(text) == "string" and text ~= "" then
                name = text
            end
        end
        npcNames[npc] = name
    end
    return name or Route.NpcName(npc) or ("NPC " .. npc)
end
BR.NpcName = NpcName   -- the setup tour's scene names its bosses as the window does

local askedQuest = {}
local function QuestName(quest)
    local title = C_QuestLog.GetTitleForQuestID(quest)
    if title and title ~= "" then return title end
    if not askedQuest[quest] then askedQuest[quest] = true; C_QuestLog.RequestLoadQuestByID(quest) end
    return Route.QuestName(quest) or ("Quest " .. quest)
end

local function ProfessionName(profession)
    local line = SKILL_LINE[profession]
    local name = line and C_TradeSkillUI.GetTradeSkillDisplayName(line)
    if name and name ~= "" then return name end
    return "Crafting"
end

local function RepName(faction)
    local data = C_Reputation.GetFactionDataByID(faction)
    if type(data) == "table" and data.name and data.name ~= "" then return data.name end
    return SP.BisRouteData.reps[faction] or ("Faction " .. faction)
end

local function ClassName(classID)
    local name = classID and GetClassInfo(classID)
    return name or "?"
end

local function CurrencyInfo(currency)
    local info = C_CurrencyInfo.GetCurrencyInfo(currency)
    if _issecretvalue(info) or type(info) ~= "table" then info = {} end
    local cap = info.maxQuantity
    if not cap or cap <= 0 then cap = (SP.BisRouteData.currencies[currency] or {}).cap or 0 end
    return { name = info.name or ("Currency " .. currency), icon = info.iconFileID or 134400, cap = cap }
end

local function CoinIcon(currency, size)
    return ("|T%s:%d:%d:0:0|t"):format(CurrencyInfo(currency).icon, size or 12, size or 12)
end

-- What a list is, in a line: "Shaman · Enhancement".
local function ListLabel(list)
    local spec = list.spec and SP.BisRouteData.specs[list.spec]
    local class = ClassName(list.class or (spec and spec.class))
    if spec and spec.name ~= "" then return class .. " · " .. spec.name end
    return class
end

-- ============================================================
-- What a stop and a piece say
-- ============================================================
local function StopTitle(stop)
    local kind = stop.kind
    if kind == "dungeon" or kind == "raid" then
        if stop.wing and stop.wing > 0 then return WingName(stop.wing) end
        return ZoneName(stop.zone)
    elseif kind == "vendor" or kind == "vendorLater" then
        return ZoneName(stop.zone)
    elseif kind == "craft" then
        return "Crafting"
    elseif kind == "classquest" then
        return "Class quest"
    elseif kind == "quest" then
        return stop.zone and stop.zone > 0 and ZoneName(stop.zone) or "Quests"
    elseif kind == "rep" then
        local _, s = next(stop.pieces)
        return s and s[1] and RepName(s[1].faction) or "Reputation"
    elseif kind == "pvp" then
        return "PvP"
    end
    return "World drops"
end

local function FirstVendor(stop)
    for _, sources in pairs(stop.pieces) do
        for _, s in ipairs(sources) do
            if s.kind == "vendor" and s.npc > 0 then return NpcName(s.npc) end
        end
    end
    return "a vendor"
end

local function StopSub(stop)
    local kind = stop.kind
    if kind == "dungeon" then return "Dungeon · level " .. Route.Level(stop) end
    if kind == "raid" then return "Raid · level " .. Route.Level(stop) end
    if kind == "vendor" then
        local text = "Vendor · " .. FirstVendor(stop)
        for currency, n in pairs(stop.spend or {}) do
            if currency ~= "gold" then
                text = text .. (" · %d of your %d %s"):format(n, Wallet(currency), CoinIcon(currency))
            end
        end
        return text
    end
    if kind == "vendorLater" then return "Vendor · " .. FirstVendor(stop) .. " · once the dungeons above have paid" end
    if kind == "craft" then return "A crafter, or the auction house when it binds on equip" end
    if kind == "classquest" then return ClassName(stop.class) end
    if kind == "quest" then return "Quests" end
    if kind == "rep" then return "Reputation" end
    if kind == "pvp" then return "Honor rewards" end
    return "Anywhere: the auction house may have it"
end

local function Price(itemID) return Route.Price(itemID, { prices = Prices() }) end

-- What a "once the dungeons above have paid" step still waits for in `currency`, as it stands
-- now: the cost of its pieces not yet yours, and the wallet less what the vendor step before it
-- still has to spend. Both move as you buy, while the route itself does not.
local function LaterNeed(stop, currency)
    local function Cost(ids)
        local n = 0
        for _, id in ipairs(ids) do
            local p = Price(id)
            if p and p.c == currency and not Owned(id) then n = n + (p.n or 0) end
        end
        return n
    end
    local reserved = 0
    local first = stop.key:gsub(":later$", "")
    for _, other in ipairs(route or {}) do
        if other.key == first then reserved = reserved + Cost(other.got) end
    end
    return Cost(stop.got), max(0, Wallet(currency) - reserved)
end

local function PriceText(price)
    local parts = {}
    if price.n and price.c then parts[#parts + 1] = price.n .. " " .. CoinIcon(price.c) end
    if price.g and price.g > 0 then parts[#parts + 1] = GetCoinTextureString and GetCoinTextureString(price.g) or (floor(price.g / 10000) .. "g") end
    return table.concat(parts, " + ")
end

local function BindsOnEquip(itemID)
    local bind = select(14, C_Item.GetItemInfo(itemID))
    return bind == 2
end

-- Short, for the row.
local function SourceShort(stop, itemID)
    local sources = stop.pieces[itemID] or {}
    local kind = stop.kind
    if kind == "dungeon" or kind == "raid" or kind == "world" then
        for _, s in ipairs(sources) do
            if s.kind == "quest" then return "Quest: " .. QuestName(s.quest) end
        end
        if #sources > 1 then return #sources .. " bosses" end
        local s = sources[1]
        if not s then return "" end
        if s.npc and s.npc > 0 then return NpcName(s.npc) end
        return s.name or "Trash"
    elseif kind == "vendor" or kind == "vendorLater" then
        local price = Price(itemID)
        if price then return PriceText(price) end
        return "price not read yet"
    elseif kind == "craft" then
        local s = sources[1]
        local text = s and ProfessionName(s.profession) or "Crafting"
        if BindsOnEquip(itemID) then text = text .. " · auction house" end
        return text
    elseif kind == "classquest" or kind == "quest" then
        local s = sources[1]
        return s and ("Quest: " .. QuestName(s.quest)) or ""
    elseif kind == "rep" then
        local s = sources[1]
        return s and (_G["FACTION_STANDING_LABEL" .. s.standing] or "") or ""
    end
    return ""
end

-- Long, for the tooltip.
local function SourceLong(stop, itemID)
    local sources = stop.pieces[itemID] or {}
    local kind = stop.kind
    if kind == "dungeon" or kind == "raid" then
        for _, s in ipairs(sources) do
            if s.kind == "quest" then return "Quest reward: " .. QuestName(s.quest) end
        end
        local names = {}
        for _, s in ipairs(sources) do
            names[#names + 1] = (s.npc and s.npc > 0) and NpcName(s.npc) or (s.name or "Trash")
        end
        return "Dropped by " .. table.concat(names, ", ")
    elseif kind == "vendor" or kind == "vendorLater" then
        local text = "Sold by " .. FirstVendor(stop) .. ", " .. ZoneName(stop.zone)
        local price = Price(itemID)
        if price and price.c then
            local cur = CurrencyInfo(price.c)
            text = text .. (" for %d %s. You have %d (cap %d)."):format(price.n, cur.name, Wallet(price.c), cur.cap)
        elseif price then
            text = text .. " for " .. PriceText(price) .. "."
        else
            text = text .. ". Open the vendor once: its prices are read off its window."
        end
        return text
    elseif kind == "craft" then
        local s = sources[1]
        local text = s and ProfessionName(s.profession) or "Crafting"
        if BindsOnEquip(itemID) then text = text .. ". Binds on equip: the auction house sells it too." end
        return text
    elseif kind == "classquest" then
        local s = sources[1]
        return "Class quest (" .. ClassName(stop.class) .. "): " .. (s and QuestName(s.quest) or "")
    elseif kind == "quest" then
        local s = sources[1]
        return "Quest reward: " .. (s and QuestName(s.quest) or "")
    elseif kind == "rep" then
        local s = sources[1]
        return s and (RepName(s.faction) .. ", " .. (_G["FACTION_STANDING_LABEL" .. s.standing] or "")) or ""
    elseif kind == "pvp" then
        return "A PvP reward"
    end
    local names = {}
    for _, s in ipairs(sources) do
        names[#names + 1] = (s.npc and s.npc > 0) and NpcName(s.npc) or (s.name or "World drop")
    end
    return "World drop: " .. table.concat(names, ", ")
end

-- The slot a piece fills in the active list.
local function SlotOf(list, itemID)
    for slot = 1, 17 do
        local spec = list.items[slot]
        if spec and spec.id == itemID then return slot end
    end
end

-- ============================================================
-- The route
-- ============================================================
function BR:Rebuild()
    local list = ActiveList()
    if list then
        route = Route.Build(list, Context())
        routeFor = list
    else
        route, routeFor = nil, nil
    end
    if win and win:IsShown() then Render() end
    BR.UpdateReminder()
end

-- ============================================================
-- The window
-- ============================================================
local W, H = 800, 580
local PAD, HEAD, FOOT, RAIL = 20, 52, 36, 214
local ROW_H, CARD_GAP = 22, 10

local rail, main, body, scroll, toastText
local slotRows = {}
local cards, rows, bars = {}, {}, {}
local cardsY = {}       -- [step] = its card's offset in the scroll body
local dialog            -- the import dialog
local emptyBox          -- what shows with no list

local function ShowToast(text)
    if not toastText then return end
    toastText:SetText(text)
    toastText:Show()
    local shown = text
    C_Timer.After(3, function() if toastText:GetText() == shown then toastText:Hide() end end)
end

local function CheckTexture(parent, size)
    local t = parent:CreateTexture(nil, "OVERLAY")
    t:SetTexture("Interface\\RaidFrame\\ReadyCheck-Ready")
    t:SetSize(size, size)
    return t
end

local function Diamond(parent, size)
    local t = Skin.PlumberRect(parent:CreateTexture(nil, "ARTWORK"), Skin.PLUMBER.SHEET, 416, 456, 80, 120)
    t:SetSize(size, size)
    return t
end

-- ---- rows ----
-- Forever has no Encounter Journal; Exehn's Dungeon Journal addon (folder ForeverDungeonJournal) stands in.
-- Its OpenItemSource, the one its own item clicks and keybinding call, shows its window and opens the
-- boss, quest or recipe that gives the item. Only called, nothing of it is copied.
local function Journal()
    local dj = ForeverDungeonJournal_NS
    if type(dj) == "table" and type(dj.OpenItemSource) == "function" and type(dj.GetItemSource) == "function" then
        return dj
    end
end

local function JournalHas(itemID)
    local dj = Journal()
    if not dj then return false end
    local ok, source = pcall(dj.GetItemSource, itemID)
    return ok and source ~= nil
end

local function RowEnter(row)
    if not row.itemID then return end
    GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
    GameTooltip:SetItemByID(row.itemID)
    if row.stop then
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine(SourceLong(row.stop, row.itemID), FT.gold[1], FT.gold[2], FT.gold[3], true)
        local also = row.stop.also and row.stop.also[row.itemID]
        if also and #also > 0 then
            local names = {}
            for _, key in ipairs(also) do
                for _, other in ipairs(route or {}) do
                    if other.key == key then names[#names + 1] = StopTitle(other) end
                end
                if key == "world" then names[#names + 1] = "World drop" end
            end
            if #names > 0 then
                GameTooltip:AddLine("Also: " .. table.concat(names, ", "), FT.readable[1], FT.readable[2], FT.readable[3], true)
            end
        end
    end
    GameTooltip:AddLine(" ")
    if JournalHas(row.itemID) then
        GameTooltip:AddLine("Click: open in Dungeon Journal", GREY[1], GREY[2], GREY[3])
    end
    GameTooltip:AddLine("Shift-click: link in chat · Ctrl-click: Wowhead link to copy", GREY[1], GREY[2], GREY[3])
    GameTooltip:Show()
end

local function RowLeave() GameTooltip:Hide() end

local COPY_DIALOG = "SP_BISROUTE_COPY"
local function CopyLink(text)
    if not StaticPopupDialogs[COPY_DIALOG] then
        StaticPopupDialogs[COPY_DIALOG] = {
            text = "Ctrl+C  —  Wowhead",
            button1 = CLOSE,
            hasEditBox = true,
            EditBoxWidth = 300,
            OnShow = function(dialogFrame, data)
                local box = dialogFrame.EditBox or dialogFrame.editBox
                box:SetMaxLetters(0)
                box:SetText(data or "")
                box:HighlightText()
                box:SetScript("OnEscapePressed", function() dialogFrame:Hide() end)
                box:SetScript("OnEnterPressed", function() dialogFrame:Hide() end)
            end,
            timeout = 0, whileDead = true, hideOnEscape = true, preferredIndex = 3,
        }
    end
    StaticPopup_Show(COPY_DIALOG, nil, nil, text)
end

local function RowClick(row)
    local id = row.itemID
    if not id then return end
    if IsShiftKeyDown() then
        local _, link = C_Item.GetItemInfo(id)
        if link then
            local insert = (ChatFrameUtil and ChatFrameUtil.InsertLink) or ChatEdit_InsertLink
            if insert then insert(link) end
        end
    elseif IsControlKeyDown() then
        CopyLink(WOWHEAD:format(id))
    elseif JournalHas(id) then
        pcall(Journal().OpenItemSource, id)
    end
end

local function NewRow(parent)
    local row = CreateFrame("Button", nil, parent)
    row:SetHeight(ROW_H)
    row.hl = row:CreateTexture(nil, "BACKGROUND")
    row.hl:SetAllPoints()
    row.hl:SetColorTexture(1, 0.82, 0, 0.08)
    row.hl:Hide()
    row.icon = row:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(18, 18)
    row.icon:SetPoint("LEFT", row, "LEFT", 4, 0)
    row.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    row.name = Text(row, 12)
    row.name:SetPoint("LEFT", row.icon, "RIGHT", 6, 0)
    row.name:SetWidth(200)
    row.slot = Text(row, 11, FT.readable)
    row.slot:SetPoint("LEFT", row, "LEFT", 236, 0)
    row.slot:SetWidth(80)
    row.src = Text(row, 11, FT.cream)
    row.src:SetPoint("LEFT", row, "LEFT", 320, 0)
    row.src:SetPoint("RIGHT", row, "RIGHT", -26, 0)
    row.mark = CheckTexture(row, 14)
    row.mark:SetPoint("RIGHT", row, "RIGHT", -6, 0)
    row.todo = Diamond(row, 14)
    row.todo:SetPoint("RIGHT", row, "RIGHT", -6, 0)
    row:SetScript("OnEnter", function(self) self.hl:Show(); RowEnter(self) end)
    row:SetScript("OnLeave", function(self) self.hl:Hide(); RowLeave() end)
    row:SetScript("OnClick", RowClick)
    return row
end

local function NewCard(parent)
    local card = CreateFrame("Frame", nil, parent)
    card.bg = card:CreateTexture(nil, "BACKGROUND")
    card.bg:SetAllPoints()
    card.edge = card:CreateTexture(nil, "BORDER")
    card.edge:SetPoint("TOPLEFT")
    card.edge:SetPoint("BOTTOMLEFT")
    card.edge:SetWidth(2)
    card.edge:SetColorTexture(FT.gold[1], FT.gold[2], FT.gold[3], 0.9)
    card.num = Diamond(card, 26)
    card.num:SetPoint("TOPLEFT", card, "TOPLEFT", 6, -6)
    card.numText = Text(card, 11, FT.gold)
    card.numText:SetPoint("CENTER", card.num, "CENTER", 0, 0)
    card.title = Text(card, 13, FT.cream)
    card.title:SetPoint("TOPLEFT", card, "TOPLEFT", 40, -7)
    card.sub = Text(card, 11, FT.readable)
    card.sub:SetPoint("TOPLEFT", card.title, "BOTTOMLEFT", 0, -3)
    card.sub:SetPoint("RIGHT", card, "RIGHT", -110, 0)
    card.count = Text(card, 11, FT.readable)
    card.count:SetPoint("TOPRIGHT", card, "TOPRIGHT", -8, -9)
    card.count:SetJustifyH("RIGHT")
    card.next = Text(card, 10, FT.gold)
    card.next:SetPoint("RIGHT", card.count, "LEFT", -8, 0)
    card.next:SetText("NEXT")
    card.trip = Text(card, 10, FT.heading)
    card.trip:SetPoint("BOTTOMLEFT", card, "TOPLEFT", 40, 1)
    card.trip:SetText("same trip")
    return card
end

local function NewBar(parent)
    local bar = CreateFrame("Frame", nil, parent)
    bar:SetHeight(18)
    bar.coin = bar:CreateTexture(nil, "ARTWORK")
    bar.coin:SetSize(16, 16)
    bar.coin:SetPoint("LEFT", bar, "LEFT", 40, 0)
    bar.track = bar:CreateTexture(nil, "BACKGROUND")
    bar.track:SetPoint("LEFT", bar.coin, "RIGHT", 6, 0)
    bar.track:SetSize(180, 12)
    bar.track:SetColorTexture(0, 0, 0, 0.5)
    bar.fill = bar:CreateTexture(nil, "ARTWORK")
    bar.fill:SetPoint("LEFT", bar.track, "LEFT", 0, 0)
    bar.fill:SetHeight(12)
    bar.fill:SetColorTexture(FT.gold[1] * 0.8, FT.gold[2] * 0.7, 0.1, 0.9)
    bar.text = Text(bar, 10, FT.cream)
    bar.text:SetPoint("CENTER", bar.track, "CENTER", 0, 0)
    bar.left = Text(bar, 11, FT.readable)
    bar.left:SetPoint("LEFT", bar.track, "RIGHT", 8, 0)
    bar.note = Text(bar, 10, FT.heading)
    bar.note:SetPoint("LEFT", bar.left, "RIGHT", 8, 0)
    return bar
end

local function Pooled(pool, index, make)
    local f = pool[index]
    if not f then f = make(); pool[index] = f end
    f:Show()
    return f
end

-- ---- the rail ----
local function RenderRail(list, stepOf, nextStep)
    local have, total = 0, 0
    for slot = 1, 17 do
        local r = slotRows[slot]
        local spec = list and list.items[slot]
        r.slotIndex = slot
        if spec then
            total = total + 1
            r.itemID = spec.id
            r.icon:SetTexture(C_Item.GetItemIconByID(spec.id) or 134400)
            r.icon:SetDesaturated(false)
            r.label:SetText(SlotName(slot, spec.id))
            Tint(r.label, FT.cream)
            local owned = Owned(spec.id)
            r.check:SetShown(owned)
            if owned then
                have = have + 1
                r.badge:SetText("")
            else
                local step = stepOf[spec.id]
                r.badge:SetText(step and tostring(step) or "?")
                Tint(r.badge, step == nextStep and FT.gold or FT.readable)
            end
        else
            r.itemID = nil
            r.icon:SetTexture(134400)
            r.icon:SetDesaturated(true)
            r.label:SetText(SlotName(slot))
            Tint(r.label, GREY)
            r.check:Hide()
            r.badge:SetText("—")
            Tint(r.badge, GREY)
        end
    end
    rail.count:SetText(total > 0 and (have .. " / " .. total) or "")
    local width = rail.track:GetWidth()
    rail.fill:SetWidth(max(0.001, total > 0 and width * have / total or 0.001))
    rail.fill:SetShown(have > 0)
end

-- ---- the steps ----
local function RenderSteps(list)
    for _, c in ipairs(cards) do c:Hide() end
    for _, r in ipairs(rows) do r:Hide(); r.itemID = nil; r.stop = nil end
    for _, b in ipairs(bars) do b:Hide() end
    wipe(cardsY)

    local width = body:GetWidth()
    local y, nCard, nRow, nBar = 4, 0, 0, 0
    local nextStep = Route.Next(route, Owned)

    local function PlaceRow(card, cy, itemID, stop, slot, got)
        nRow = nRow + 1
        local row = Pooled(rows, nRow, function() return NewRow(body) end)
        row:SetParent(card)
        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", card, "TOPLEFT", 30, -cy)
        row:SetPoint("RIGHT", card, "RIGHT", -6, 0)
        row.itemID, row.stop = itemID, stop
        row.icon:SetTexture(C_Item.GetItemIconByID(itemID) or 134400)
        row.name:SetText(ItemName(itemID))
        Tint(row.name, ItemColor(itemID))
        row.slot:SetText(SlotName(slot, itemID))
        row.src:SetText(stop and SourceShort(stop, itemID) or "")
        row.mark:SetShown(got)
        row.todo:SetShown(not got)
        row:SetAlpha(got and 0.55 or 1)
        return cy + ROW_H
    end

    for step, stop in ipairs(route) do
        nCard = nCard + 1
        local card = Pooled(cards, nCard, function() return NewCard(body) end)
        if stop.trip then y = y + 12 end
        card:ClearAllPoints()
        card:SetPoint("TOPLEFT", body, "TOPLEFT", 0, -y)
        card:SetWidth(width)
        cardsY[step] = y

        local missing = 0
        for _, id in ipairs(stop.got) do if not Owned(id) then missing = missing + 1 end end
        local isNext = step == nextStep
        card.numText:SetText(step)
        card.title:SetText(StopTitle(stop))
        card.sub:SetText(StopSub(stop))
        card.count:SetText(missing == 0 and "Done" or (missing == 1 and "1 piece" or (missing .. " pieces")))
        card.next:SetShown(isNext)
        card.edge:SetShown(isNext)
        card.trip:SetShown(stop.trip and true or false)
        card.bg:SetColorTexture(0, 0, 0, isNext and 0.42 or 0.26)
        card:SetAlpha(missing == 0 and 0.6 or 1)

        local cy = 44
        -- A bar under the card's title: a currency's progress, or (`asNote`) only a line of text.
        local function PlaceBar(asNote)
            nBar = nBar + 1
            local bar = Pooled(bars, nBar, function() return NewBar(body) end)
            bar:SetParent(card)
            bar:ClearAllPoints()
            bar:SetPoint("TOPLEFT", card, "TOPLEFT", 0, -cy)
            bar:SetPoint("RIGHT", card, "RIGHT", 0, 0)
            bar.coin:SetShown(not asNote)
            bar.track:SetShown(not asNote)
            bar.fill:SetShown(not asNote)
            bar.text:SetShown(not asNote)
            bar.left:SetShown(not asNote)
            bar.note:ClearAllPoints()
            if asNote then
                bar.note:SetPoint("LEFT", bar, "LEFT", 40, 0)
            else
                bar.note:SetPoint("LEFT", bar.left, "RIGHT", 8, 0)
            end
            return bar
        end
        if stop.kind == "vendorLater" and missing > 0 then
            for currency in pairs(stop.need or {}) do
                if currency ~= "gold" then
                    local need, have = LaterNeed(stop, currency)
                    if need > 0 then
                        local bar = PlaceBar(false)
                        local cur = CurrencyInfo(currency)
                        bar.coin:SetTexture(cur.icon)
                        bar.fill:SetWidth(max(0.001, 180 * min(1, have / need)))
                        bar.text:SetText(("%d / %d"):format(min(have, need), need))
                        bar.left:SetText(need > have and ((need - have) .. " to earn") or "enough")
                        bar.note:SetText(need > cur.cap and cur.cap > 0 and ("over the cap of " .. cur.cap .. ": buy in two goes") or "")
                        cy = cy + 22
                    end
                end
            end
        end
        if stop.unpriced and next(stop.unpriced) then
            local bar = PlaceBar(true)
            bar.note:SetText("Open this vendor once: its prices are read off its window, then the route counts them.")
            cy = cy + 20
        end
        for _, id in ipairs(stop.got) do
            cy = PlaceRow(card, cy, id, stop, SlotOf(list, id) or 1, Owned(id))
        end
        card:SetHeight(cy + 6)
        y = y + cy + 6 + CARD_GAP
    end

    if route.nowhere and #route.nowhere > 0 then
        nCard = nCard + 1
        local card = Pooled(cards, nCard, function() return NewCard(body) end)
        card:ClearAllPoints()
        card:SetPoint("TOPLEFT", body, "TOPLEFT", 0, -y)
        card:SetWidth(width)
        card.numText:SetText("?")
        card.title:SetText("No source for this character")
        card.sub:SetText("The other faction's, or not in wowsims' data")
        card.count:SetText(#route.nowhere .. (#route.nowhere == 1 and " piece" or " pieces"))
        card.next:Hide(); card.edge:Hide(); card.trip:Hide()
        card.bg:SetColorTexture(0, 0, 0, 0.26)
        card:SetAlpha(1)
        local cy = 44
        for _, id in ipairs(route.nowhere) do cy = PlaceRow(card, cy, id, nil, SlotOf(list, id) or 1, Owned(id)) end
        card:SetHeight(cy + 6)
        y = y + cy + 6 + CARD_GAP
    end
    body:SetHeight(max(1, y))
end

function Render()
    if not win then return end
    local list = ActiveList()
    if list ~= routeFor then BR:Rebuild(); return end
    win.pick.text:SetText(list and list.name or "No list")
    local stepOf, nextStep = {}, nil
    if route then
        for i, stop in ipairs(route) do for _, id in ipairs(stop.got) do stepOf[id] = i end end
        nextStep = Route.Next(route, Owned)
    end
    RenderRail(list, stepOf, nextStep)
    if not list then
        main.eyebrow:SetText("")
        main.title:SetText("No list yet")
        main.lead:SetText("Import a list from wowsims.com/forever or Wowhead's gear planner: set up your gear there, copy the page link, and paste it here.")
        scroll:Hide()
        emptyBox:Show()
        return
    end
    emptyBox:Hide()
    scroll:Show()
    main.eyebrow:SetText(ListLabel(list))
    local left, stopsLeft = 0, 0
    for _, stop in ipairs(route) do
        local any = false
        for _, id in ipairs(stop.got) do if not Owned(id) then left = left + 1; any = true end end
        if any then stopsLeft = stopsLeft + 1 end
    end
    if nextStep then
        main.title:SetText("Next: " .. StopTitle(route[nextStep]))
        local lead = ("%d %s to get, %d %s left"):format(left, left == 1 and "piece" or "pieces",
            stopsLeft, stopsLeft == 1 and "stop" or "stops")
        for _, stop in ipairs(route) do
            if stop.kind == "vendorLater" then
                for currency in pairs(stop.need or {}) do
                    if currency ~= "gold" then
                        local need, have = LaterNeed(stop, currency)
                        if need > have then lead = lead .. (", %d %s to earn"):format(need - have, CoinIcon(currency)) end
                    end
                end
            end
        end
        main.lead:SetText(lead)
    elseif route.nowhere and #route.nowhere > 0 then
        main.title:SetText("Nothing left on the route")
        main.lead:SetText("The pieces left have no source this character can use.")
    else
        main.title:SetText("Every piece is yours")
        main.lead:SetText("Import another list, or keep this one for its tooltip lines.")
    end
    RenderSteps(list)
end

-- ---- the list menu ----
local function DeleteActive()
    local d = CharData()
    if not d.lists[d.active] then return end
    table.remove(d.lists, d.active)
    d.active = #d.lists > 0 and 1 or 0
    BR:Rebuild()
end

local DELETE_DIALOG = "SP_BISROUTE_DELETE"
local function AskDelete()
    local list = ActiveList()
    if not list then return end
    if not StaticPopupDialogs[DELETE_DIALOG] then
        StaticPopupDialogs[DELETE_DIALOG] = {
            text = "Delete the list \"%s\"?",
            button1 = YES, button2 = NO,
            OnAccept = function() DeleteActive() end,
            timeout = 0, whileDead = true, hideOnEscape = true, preferredIndex = 3,
        }
    end
    StaticPopup_Show(DELETE_DIALOG, list.name)
end

local function OpenListMenu(owner)
    MenuUtil.CreateContextMenu(owner, function(_, root)
        local d = CharData()
        for i, list in ipairs(d.lists) do
            root:CreateRadio(list.name .. "  |cff8d8577" .. ListLabel(list) .. "|r",
                function() return d.active == i end,
                function() d.active = i; BR:Rebuild() end)
        end
        if #d.lists > 0 then root:CreateDivider() end
        root:CreateButton("Import a list...", function() BR.OpenImport() end)
        if d.lists[d.active] then root:CreateButton("Delete this list", AskDelete) end
    end)
end

-- ---- import ----
local function BuildDialog()
    local shade = CreateFrame("Frame", nil, win)
    shade:SetAllPoints(win)
    shade:SetFrameLevel(win:GetFrameLevel() + 40)
    shade:EnableMouse(true)
    local dark = shade:CreateTexture(nil, "BACKGROUND")
    dark:SetAllPoints()
    dark:SetColorTexture(0, 0, 0, 0.55)
    shade:Hide()

    local box = CreateFrame("Frame", nil, shade)
    box:SetSize(480, 262)
    box:SetPoint("CENTER", win, "CENTER", 0, 20)
    Skin.PlumberBox(box)
    local fill = box:CreateTexture(nil, "BACKGROUND", nil, -1)
    fill:SetPoint("TOPLEFT", 6, -6)
    fill:SetPoint("BOTTOMRIGHT", -6, 6)
    fill:SetColorTexture(0.08, 0.06, 0.05, 0.96)

    local title = Text(box, 14, FT.gold)
    title:SetPoint("TOPLEFT", box, "TOPLEFT", 20, -18)
    title:SetText("Import a list")
    local help = Text(box, 11, FT.readable)
    help:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -8)
    help:SetPoint("RIGHT", box, "RIGHT", -20, 0)
    help:SetWordWrap(true)
    help:SetText("On wowsims.com/forever or Wowhead's gear planner, set up your gear, then copy the page link (the address bar) and paste it here.")

    local l1 = Text(box, 11, FT.heading)
    l1:SetPoint("TOPLEFT", help, "BOTTOMLEFT", 0, -14)
    l1:SetText("Link")
    local link = CreateFrame("EditBox", nil, box, "InputBoxTemplate")
    link:SetSize(432, 22)
    link:SetPoint("TOPLEFT", l1, "BOTTOMLEFT", 6, -4)
    link:SetAutoFocus(false)
    link:SetMaxLetters(0)

    local result = Text(box, 11, FT.readable)
    result:SetPoint("TOPLEFT", link, "BOTTOMLEFT", -6, -6)
    result:SetPoint("RIGHT", box, "RIGHT", -20, 0)
    result:SetWordWrap(true)

    -- A Wowhead link names no spec: its class's specs as buttons, its talents' one already picked.
    local specRow = CreateFrame("Frame", nil, box)
    specRow:SetSize(440, 22)
    specRow:SetPoint("TOPLEFT", result, "BOTTOMLEFT", 0, -10)
    local specLabel = Text(specRow, 11, FT.heading)
    specLabel:SetPoint("LEFT", specRow, "LEFT", 0, 0)
    specLabel:SetText("Spec")
    specRow.buttons = {}
    for i = 1, 4 do
        local b = CreateFrame("Button", nil, specRow, "UIPanelButtonTemplate")
        b:SetSize(96, 22)
        b:SetPoint("LEFT", specRow, "LEFT", 40 + (i - 1) * 100, 0)
        specRow.buttons[i] = b
    end
    specRow:Hide()

    local l2 = Text(box, 11, FT.heading)
    l2:SetText("List name")
    local function Layout()
        l2:ClearAllPoints()
        l2:SetPoint("TOPLEFT", specRow:IsShown() and specRow or result, "BOTTOMLEFT", 0, -12)
        box:SetHeight(specRow:IsShown() and 296 or 262)
    end
    Layout()
    local name = CreateFrame("EditBox", nil, box, "InputBoxTemplate")
    name:SetSize(260, 22)
    name:SetPoint("TOPLEFT", l2, "BOTTOMLEFT", 6, -4)
    name:SetAutoFocus(false)
    name:SetMaxLetters(40)

    local ok = CreateFrame("Button", nil, box, "UIPanelButtonTemplate")
    ok:SetSize(96, 22)
    ok:SetPoint("BOTTOMRIGHT", box, "BOTTOMRIGHT", -18, 16)
    ok:SetText("Import")
    local cancel = CreateFrame("Button", nil, box, "UIPanelButtonTemplate")
    cancel:SetSize(96, 22)
    cancel:SetPoint("RIGHT", ok, "LEFT", -8, 0)
    cancel:SetText(CANCEL or "Cancel")

    local decoded, pickSpec
    -- The decoded list as the dialog shows it; Import waits for a spec while one is to pick.
    local function Paint()
        local list = decoded
        local pieces = 0
        for slot = 1, 17 do if list.items[slot] then pieces = pieces + 1 end end
        local text = ("%s · %d pieces"):format(ListLabel(list), pieces)
        if list.class and list.class ~= PlayerClass() then
            text = text .. " · made for a " .. ClassName(list.class) .. ", not your class"
        end
        if list.weights then text = text .. " · its own EP weights" end
        local waiting = pickSpec and not list.spec
        if waiting then text = text .. " · pick its spec" end
        result:SetText(text)
        Tint(result, waiting and FT.gold or GREEN)
        for _, b in ipairs(specRow.buttons) do
            if b.spec and b.spec == list.spec then b:LockHighlight() else b:UnlockHighlight() end
        end
        if name:GetText() == "" or name.auto then
            local spec = list.spec and SP.BisRouteData.specs[list.spec]
            name:SetText((spec and spec.name ~= "" and spec.name) or ClassName(list.class))
            name.auto = true
        end
        if waiting then ok:Disable() else ok:Enable() end
    end
    local function Check()
        local list, why, detail = Import.Decode(link:GetText())
        decoded = list
        local specs = list and list.source == "wowhead" and Import.SpecsOf(list.class) or {}
        pickSpec = #specs > 1
        specRow:SetShown(pickSpec)
        for i, b in ipairs(specRow.buttons) do
            local spec = pickSpec and specs[i]
            b.spec = spec or nil
            b:SetShown(spec and true or false)
            if spec then b:SetText(SP.BisRouteData.specs[spec].name) end
        end
        Layout()
        if not list then
            local text = link:GetText():gsub("%s", "") == "" and "" or Import.Message(why, detail)
            result:SetText(text)
            Tint(result, { 0.9, 0.35, 0.3, 1 })
            ok:Disable()
            return
        end
        Paint()
    end
    for _, b in ipairs(specRow.buttons) do
        b:SetScript("OnClick", function(self)
            if decoded and self.spec then
                decoded.spec = self.spec
                Paint()
            end
        end)
    end
    local function Close() shade:Hide(); link:ClearFocus(); name:ClearFocus() end
    local function Do()
        if not decoded or (pickSpec and not decoded.spec) then return end
        local d = CharData()
        local label = name:GetText():gsub("^%s+", ""):gsub("%s+$", "")
        if label == "" then label = ListLabel(decoded) end
        decoded.name = label
        decoded.link = link:GetText():gsub("%s", "")
        decoded.added = time()
        d.lists[#d.lists + 1] = decoded
        d.active = #d.lists
        Close()
        BR:Rebuild()
        local pieces = 0
        for slot = 1, 17 do if decoded.items[slot] then pieces = pieces + 1 end end
        ShowToast(("List imported: %d pieces, %d stops."):format(pieces, route and #route or 0))
    end
    link:SetScript("OnTextChanged", Check)
    link:SetScript("OnEscapePressed", Close)
    link:SetScript("OnEnterPressed", Do)
    name:SetScript("OnTextChanged", function(_, user) if user then name.auto = false end end)
    name:SetScript("OnEscapePressed", Close)
    name:SetScript("OnEnterPressed", Do)
    ok:SetScript("OnClick", Do)
    cancel:SetScript("OnClick", Close)

    shade.Open = function()
        link:SetText("")
        name:SetText("")
        name.auto = true
        result:SetText("")
        decoded, pickSpec = nil, false
        specRow:Hide()
        Layout()
        ok:Disable()
        shade:Show()
        link:SetFocus()
    end
    return shade
end

-- ---- building it ----
local function BuildWindow()
    win = CreateFrame("Frame", "SP_BisRouteWindow", UIParent)
    win:SetSize(W, H)
    win:SetPoint("CENTER", UIParent, "CENTER", 0, 30)
    win:SetFrameStrata("HIGH")
    win:SetToplevel(true)
    win:EnableMouse(true)
    win:SetMovable(true)
    win:SetClampedToScreen(true)
    win:RegisterForDrag("LeftButton")
    win:SetScript("OnDragStart", function(s) s:StartMoving() end)
    win:SetScript("OnDragStop", function(s) s:StopMovingOrSizing() end)
    win:Hide()
    tinsert(UISpecialFrames, "SP_BisRouteWindow")   -- Escape closes it
    Skin.PlumberFrame(win, 0, function() win:Hide() end)

    -- header
    local eye = Skin.DEMON_EYE
    local logo = win:CreateTexture(nil, "ARTWORK")
    logo:SetSize(eye.w, eye.h)
    logo:SetPoint("LEFT", win, "TOPLEFT", PAD, -HEAD / 2)
    logo:SetTexture(eye.file)
    logo:SetTexCoord(unpack(eye.uv))
    logo:SetVertexColor(eye.shade, eye.shade, eye.shade, 1)
    local title = Text(win, 14, FT.gold)
    title:SetPoint("LEFT", logo, "RIGHT", 10, 0)
    title:SetText("BiS Route")

    local pick = CreateFrame("Button", nil, win)
    pick:SetSize(230, 24)
    pick:SetPoint("LEFT", title, "RIGHT", 24, 0)
    Skin.PlumberBox(pick)
    pick.text = Text(pick, 12, FT.cream)
    pick.text:SetPoint("LEFT", pick, "LEFT", 10, 0)
    pick.text:SetPoint("RIGHT", pick, "RIGHT", -22, 0)
    local arrow = Text(pick, 10, FT.gold)
    arrow:SetPoint("RIGHT", pick, "RIGHT", -8, 0)
    arrow:SetText("v")
    pick:SetScript("OnClick", OpenListMenu)
    win.pick = pick

    local importBtn = CreateFrame("Button", nil, win, "UIPanelButtonTemplate")
    importBtn:SetSize(86, 22)
    importBtn:SetPoint("LEFT", pick, "RIGHT", 8, 0)
    importBtn:SetText("Import")
    importBtn:SetScript("OnClick", function() BR.OpenImport() end)

    local rule = Skin.PlumberDivider(win)
    rule:SetHeight(24)
    rule:SetPoint("TOPLEFT", win, "TOPLEFT", PAD - 8, -(HEAD - 14))
    rule:SetPoint("TOPRIGHT", win, "TOPRIGHT", -(PAD - 8), -(HEAD - 14))

    -- the rail
    rail = CreateFrame("Frame", nil, win)
    rail:SetPoint("TOPLEFT", win, "TOPLEFT", PAD, -(HEAD + 8))
    rail:SetPoint("BOTTOMLEFT", win, "BOTTOMLEFT", PAD, FOOT)
    rail:SetWidth(RAIL)
    local gear = Text(rail, 12, FT.heading)
    gear:SetPoint("TOPLEFT", rail, "TOPLEFT", 0, -2)
    gear:SetText("Gear")
    rail.count = Text(rail, 11, FT.readable)
    rail.count:SetPoint("TOPRIGHT", rail, "TOPRIGHT", -4, -3)
    rail.track = rail:CreateTexture(nil, "BACKGROUND")
    rail.track:SetPoint("TOPLEFT", rail, "TOPLEFT", 0, -20)
    rail.track:SetPoint("TOPRIGHT", rail, "TOPRIGHT", -4, -20)
    rail.track:SetHeight(4)
    rail.track:SetColorTexture(0, 0, 0, 0.5)
    rail.fill = rail:CreateTexture(nil, "ARTWORK")
    rail.fill:SetPoint("TOPLEFT", rail.track, "TOPLEFT")
    rail.fill:SetHeight(4)
    rail.fill:SetColorTexture(FT.gold[1], FT.gold[2], FT.gold[3], 0.9)
    for slot = 1, 17 do
        local r = CreateFrame("Button", nil, rail)
        r:SetHeight(23)
        r:SetPoint("TOPLEFT", rail, "TOPLEFT", 0, -30 - (slot - 1) * 23)
        r:SetPoint("RIGHT", rail, "RIGHT", -4, 0)
        r.icon = r:CreateTexture(nil, "ARTWORK")
        r.icon:SetSize(19, 19)
        r.icon:SetPoint("LEFT", r, "LEFT", 0, 0)
        r.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        r.label = Text(r, 12, FT.cream)
        r.label:SetPoint("LEFT", r.icon, "RIGHT", 7, 0)
        r.badge = Text(r, 11, FT.readable)
        r.badge:SetPoint("RIGHT", r, "RIGHT", -2, 0)
        r.badge:SetJustifyH("RIGHT")
        r.check = CheckTexture(r, 14)
        r.check:SetPoint("RIGHT", r, "RIGHT", -2, 0)
        local hl = r:CreateTexture(nil, "BACKGROUND")
        hl:SetAllPoints()
        hl:SetColorTexture(1, 0.82, 0, 0.08)
        hl:Hide()
        r:SetScript("OnEnter", function(self)
            hl:Show()
            if self.itemID then
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                GameTooltip:SetItemByID(self.itemID)
                GameTooltip:Show()
            end
        end)
        r:SetScript("OnLeave", function() hl:Hide(); GameTooltip:Hide() end)
        -- Click: the step of that piece comes into view.
        r:SetScript("OnClick", function(self)
            if not (self.itemID and route) then return end
            local step = Route.StepOf(route, self.itemID)
            if step and cardsY[step] then
                scroll:SetVerticalScroll(min(cardsY[step], scroll:GetVerticalScrollRange() or 0))
            end
        end)
        slotRows[slot] = r
    end

    -- the main column
    main = CreateFrame("Frame", nil, win)
    main:SetPoint("TOPLEFT", rail, "TOPRIGHT", 18, 0)
    main:SetPoint("BOTTOMRIGHT", win, "BOTTOMRIGHT", -PAD, FOOT)
    main.eyebrow = Text(main, 11, FT.heading)
    main.eyebrow:SetPoint("TOPLEFT", main, "TOPLEFT", 0, -2)
    main.title = Text(main, 16, FT.gold)
    main.title:SetPoint("TOPLEFT", main.eyebrow, "BOTTOMLEFT", 0, -4)
    main.lead = Text(main, 12, FT.readable)
    main.lead:SetPoint("TOPLEFT", main.title, "BOTTOMLEFT", 0, -5)
    main.lead:SetPoint("RIGHT", main, "RIGHT", 0, 0)
    main.lead:SetWordWrap(true)

    local barRoom = 6 + 8 + 6
    scroll = CreateFrame("ScrollFrame", nil, main)
    scroll:SetPoint("TOPLEFT", main, "TOPLEFT", 0, -64)
    scroll:SetPoint("BOTTOMRIGHT", main, "BOTTOMRIGHT", -barRoom, 0)
    body = CreateFrame("Frame", nil, scroll)
    body:SetWidth(W - PAD * 2 - RAIL - 18 - barRoom)
    body:SetHeight(1)
    scroll:SetScrollChild(body)
    scroll:EnableMouseWheel(true)
    local bar = CreateFrame("EventFrame", nil, main, "MinimalScrollBar")
    bar:SetPoint("TOPRIGHT", main, "TOPRIGHT", 0, -64)
    bar:SetPoint("BOTTOMRIGHT", main, "BOTTOMRIGHT", 0, 0)
    ScrollUtil.InitScrollFrameWithScrollBar(scroll, bar)
    scroll:SetPanExtent(44)
    bar:Hide()
    scroll:HookScript("OnScrollRangeChanged", SP.Perf.Wrap("BisRoute", "OnScrollRangeChanged",
        function(_, _, range) bar:SetShown((range or 0) > 0) end))

    emptyBox = CreateFrame("Frame", nil, main)
    emptyBox:SetPoint("TOPLEFT", main, "TOPLEFT", 0, -80)
    emptyBox:SetSize(200, 30)
    local emptyBtn = CreateFrame("Button", nil, emptyBox, "UIPanelButtonTemplate")
    emptyBtn:SetSize(140, 24)
    emptyBtn:SetPoint("TOPLEFT")
    emptyBtn:SetText("Import a list")
    emptyBtn:SetScript("OnClick", function() BR.OpenImport() end)

    -- footer
    local foot = Skin.PlumberDivider(win)
    foot:SetHeight(24)
    foot:SetPoint("BOTTOMLEFT", win, "BOTTOMLEFT", PAD - 8, FOOT - 10)
    foot:SetPoint("BOTTOMRIGHT", win, "BOTTOMRIGHT", -(PAD - 8), FOOT - 10)
    local note = Text(win, 10, FT.heading)
    note:SetPoint("BOTTOMLEFT", win, "BOTTOMLEFT", PAD, 14)
    note:SetText("The order is set when a list is imported or made active, and at login: it does not move while you play.")
    toastText = Text(win, 11, GREEN)
    toastText:SetPoint("BOTTOMRIGHT", win, "BOTTOMRIGHT", -PAD - 10, 14)
    toastText:SetJustifyH("RIGHT")
    toastText:Hide()

    win:SetScript("OnShow", function() Render() end)
    dialog = BuildDialog()
end

function BR.OpenImport()
    if not win then BuildWindow() end
    if not win:IsShown() then win:Show() end
    dialog.Open()
end

function BR.Toggle()
    if not active then
        print("SuspicionsPack: BiS Route is off. Turn it on in /spack, Items.")
        return
    end
    if not win then BuildWindow() end
    win:SetShown(not win:IsShown())
end

-- ============================================================
-- Entering a dungeon of the route
-- ============================================================
local reminder
local REMIND_ROWS = 8

local function BuildReminder()
    reminder = CreateFrame("Frame", "SP_BisRouteReminder", UIParent)
    reminder:SetSize(270, 60)
    reminder:SetPoint("TOPRIGHT", UIParent, "TOPRIGHT", -24, -250)
    reminder:SetFrameStrata("MEDIUM")
    reminder:SetClampedToScreen(true)
    reminder:EnableMouse(true)
    reminder:SetMovable(true)
    reminder:RegisterForDrag("LeftButton")
    reminder:SetScript("OnDragStart", function(s) s:StartMoving() end)
    reminder:SetScript("OnDragStop", function(s) s:StopMovingOrSizing() end)
    Skin.PlumberBox(reminder)
    local fill = reminder:CreateTexture(nil, "BACKGROUND", nil, -1)
    fill:SetPoint("TOPLEFT", 4, -4)
    fill:SetPoint("BOTTOMRIGHT", -4, 4)
    fill:SetColorTexture(0.08, 0.06, 0.05, 0.92)
    reminder.title = Text(reminder, 12, FT.gold)
    reminder.title:SetPoint("TOPLEFT", reminder, "TOPLEFT", 12, -10)
    reminder.title:SetPoint("RIGHT", reminder, "RIGHT", -28, 0)
    -- The copper X of the window's frame; closed, it stays closed in this instance.
    local close = CreateFrame("Button", nil, reminder)
    close:SetSize(20, 20)
    close:SetPoint("TOPRIGHT", reminder, "TOPRIGHT", -5, -5)
    local glyph = Skin.PlumberRect(close:CreateTexture(nil, "OVERLAY"), Skin.PLUMBER.FRAME, 646, 694, 48, 96)
    glyph:SetAllPoints()
    local lit = Skin.PlumberRect(close:CreateTexture(nil, "HIGHLIGHT"), Skin.PLUMBER.FRAME, 646, 694, 48, 96)
    lit:SetAllPoints()
    lit:SetBlendMode("ADD")
    lit:SetAlpha(0.5)
    close:SetScript("OnClick", function() reminder:Hide(); reminder.dismissed = reminder.mapID end)
    reminder.rows = {}
    for i = 1, REMIND_ROWS do
        local r = CreateFrame("Button", nil, reminder)
        r:SetHeight(30)
        r:SetPoint("TOPLEFT", reminder, "TOPLEFT", 10, -30 - (i - 1) * 31)
        r:SetPoint("RIGHT", reminder, "RIGHT", -10, 0)
        r.icon = r:CreateTexture(nil, "ARTWORK")
        r.icon:SetSize(24, 24)
        r.icon:SetPoint("LEFT")
        r.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        r.name = Text(r, 12)
        r.name:SetPoint("TOPLEFT", r.icon, "TOPRIGHT", 7, 0)
        r.name:SetPoint("RIGHT", r, "RIGHT", 0, 0)
        r.boss = Text(r, 10, FT.readable)
        r.boss:SetPoint("BOTTOMLEFT", r.icon, "BOTTOMRIGHT", 7, 0)
        r.boss:SetPoint("RIGHT", r, "RIGHT", 0, 0)
        r:SetScript("OnEnter", function(self)
            if not self.itemID then return end
            GameTooltip:SetOwner(self, "ANCHOR_LEFT")
            GameTooltip:SetItemByID(self.itemID)
            GameTooltip:Show()
        end)
        r:SetScript("OnLeave", function() GameTooltip:Hide() end)
        reminder.rows[i] = r
    end
    reminder:Hide()
end

function BR.UpdateReminder()
    if not active then if reminder then reminder:Hide() end return end
    local db = BR:GetDB()
    local name, kind, _, _, _, _, _, mapID = GetInstanceInfo()
    local inside = (kind == "party" or kind == "raid") and not _issecretvalue(mapID)
    if not (db.remind and route and inside) then
        if reminder then reminder:Hide(); reminder.dismissed = nil end
        return
    end
    local steps = Route.StepsIn(route, mapID)
    if #steps == 0 then
        -- The map the data has may be another: the instance's name says too.
        for i, stop in ipairs(route) do
            if (stop.kind == "dungeon" or stop.kind == "raid") and ZoneName(stop.zone) == name then
                steps[#steps + 1] = i
            end
        end
    end
    local pieces = {}
    for _, step in ipairs(steps) do
        local stop = route[step]
        for _, id in ipairs(stop.got) do
            if not Owned(id) then pieces[#pieces + 1] = { id = id, stop = stop, step = step } end
        end
    end
    if #pieces == 0 then
        if reminder then reminder:Hide() end
        return
    end
    if not reminder then BuildReminder() end
    if reminder.dismissed == mapID then return end
    reminder.mapID = mapID
    local numbers = {}
    for _, step in ipairs(steps) do numbers[#numbers + 1] = step end
    reminder.title:SetText(("BiS Route · step %s · %d %s"):format(table.concat(numbers, ", "), #pieces,
        #pieces == 1 and "piece" or "pieces"))
    for i, r in ipairs(reminder.rows) do
        local p = pieces[i]
        if p then
            r.itemID = p.id
            r.icon:SetTexture(C_Item.GetItemIconByID(p.id) or 134400)
            r.name:SetText(ItemName(p.id))
            Tint(r.name, ItemColor(p.id))
            r.boss:SetText(SourceShort(p.stop, p.id))
            r:Show()
        else
            r.itemID = nil
            r:Hide()
        end
    end
    reminder:SetHeight(38 + min(#pieces, REMIND_ROWS) * 31)
    reminder:Show()
end

-- ============================================================
-- When it drops
-- ============================================================
local banner
local recent = {}   -- [itemID] = when it was announced: the loot window fires twice

local function BuildBanner()
    banner = CreateFrame("Button", "SP_BisRouteBanner", UIParent)
    banner:SetSize(340, 64)
    banner:SetPoint("TOP", UIParent, "TOP", 0, -150)
    banner:SetFrameStrata("HIGH")
    Skin.PlumberBox(banner)
    local fill = banner:CreateTexture(nil, "BACKGROUND", nil, -1)
    fill:SetPoint("TOPLEFT", 4, -4)
    fill:SetPoint("BOTTOMRIGHT", -4, 4)
    fill:SetColorTexture(0.08, 0.06, 0.05, 0.94)
    banner.icon = banner:CreateTexture(nil, "ARTWORK")
    banner.icon:SetSize(40, 40)
    banner.icon:SetPoint("LEFT", banner, "LEFT", 12, 0)
    banner.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    banner.head = Text(banner, 11, FT.gold)
    banner.head:SetPoint("TOPLEFT", banner.icon, "TOPRIGHT", 10, 1)
    banner.name = Text(banner, 13)
    banner.name:SetPoint("LEFT", banner.icon, "RIGHT", 10, 0)
    banner.name:SetPoint("RIGHT", banner, "RIGHT", -12, 0)
    banner.sub = Text(banner, 10, FT.readable)
    banner.sub:SetPoint("BOTTOMLEFT", banner.icon, "BOTTOMRIGHT", 10, -1)
    banner.sub:SetPoint("RIGHT", banner, "RIGHT", -12, 0)
    banner:SetScript("OnClick", function(self) self:Hide() end)
    banner:SetScript("OnEnter", function(self)
        if not self.itemID then return end
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        GameTooltip:SetItemByID(self.itemID)
        GameTooltip:Show()
    end)
    banner:SetScript("OnLeave", function() GameTooltip:Hide() end)
    banner:Hide()
end

local shownAt = 0
-- The banner, filled: an icon, a small head, a name, a line under it. Gone after `hold` seconds.
local function Present(icon, head, headColor, name, nameColor, sub, sound, hold)
    if not banner then BuildBanner() end
    banner.icon:SetTexture(icon)
    banner.head:SetText(head)
    Tint(banner.head, headColor)
    banner.name:SetText(name)
    Tint(banner.name, nameColor)
    banner.sub:SetText(sub)
    banner:Show()
    local at = GetTime()
    shownAt = at
    C_Timer.After(hold, function() if shownAt == at and banner then banner:Hide() end end)
    if sound then PlaySound(sound, "Master") end
end

local function ShowBanner(itemID, head, headColor, sub, sound)
    Present(C_Item.GetItemIconByID(itemID) or 134400, head, headColor, ItemName(itemID), ItemColor(itemID), sub,
        BR:GetDB().alertSound and sound, 10)
    banner.itemID, banner.realsAt = itemID, nil
end

-- What a dropped item is to the active list: "bis", "alt" with the alternative, or nil.
local function Judge(itemID)
    local list = ActiveList()
    if not (list and itemID) then return nil end
    local slot = SlotOf(list, itemID)
    if slot then return "bis", slot end
    if BR:GetDB().alternatives then
        local alt = Route.Alternative(list, itemID, Context())
        if alt then return "alt", alt end
    end
end

-- Several items at once: a piece of the list wins over an alternative.
local function Announce(itemIDs)
    local db = BR:GetDB()
    if not db.alert then return end
    local now = GetTime()
    local bestKind, bestID, bestInfo
    for _, id in ipairs(itemIDs) do
        if not (recent[id] and now - recent[id] < 30) and not Owned(id) then
            local kind, info = Judge(id)
            if kind == "bis" and bestKind ~= "bis" then
                bestKind, bestID, bestInfo = kind, id, info
            elseif kind == "alt" and not bestKind then
                bestKind, bestID, bestInfo = kind, id, info
            end
        end
    end
    if not bestKind then return end
    recent[bestID] = now
    local list = ActiveList()
    if bestKind == "bis" then
        ShowBanner(bestID, "BiS in the loot", FT.gold, SlotName(bestInfo, bestID) .. " · " .. ListLabel(list),
            SOUNDKIT and SOUNDKIT.RAID_WARNING)
    else
        local alt = bestInfo
        ShowBanner(bestID, "Good alternative", GREEN,
            ("%s · %d EP, +%d over what you wear · until %s"):format(SlotName(alt.slot, bestID),
                Route.Round(alt.ep), Route.Round(alt.ep - alt.worn), ItemName(alt.bis)),
            SOUNDKIT and SOUNDKIT.TELL_MESSAGE)
    end
end

local function ItemIDOf(link)
    if not link or _issecretvalue(link) then return nil end
    local id = C_Item.GetItemInfoInstant(link)
    return id
end

function BR:OnLootReady()
    local ids = {}
    for slot = 1, GetNumLootItems() do
        local id = ItemIDOf(GetLootSlotLink(slot))
        if id then ids[#ids + 1] = id end
    end
    Announce(ids)
end

function BR:OnLootRoll(_, rollID)
    if not GetLootRollItemLink or not rollID or _issecretvalue(rollID) then return end
    local id = ItemIDOf(GetLootRollItemLink(rollID))
    if id then Announce({ id }) end
end

-- ============================================================
-- Reals on bosses
-- ============================================================
-- A boss killed where it drops a real, the first time today: a banner to go loot it, gone once a real
-- comes in. Once a day per boss and per character, none at the cap. ENCOUNTER_END and BOSS_KILL both
-- tell a kill: the first one heard counts.
local REAL = 3469

local function NextDailyReset()
    local dt = C_DateAndTime
    local left = dt and dt.GetSecondsUntilDailyReset and dt.GetSecondsUntilDailyReset()
    if (_issecretvalue(left) or left == nil) and GetQuestResetTime then left = GetQuestResetTime() end
    if _issecretvalue(left) or left == nil or left <= 0 then left = 86400 end
    return time() + left
end

function BR:OnBossKill(event, encounterID, encounterName, _, _, success)
    SP:Debug("bisroute", event, encounterID, encounterName, success)
    if _issecretvalue(encounterID) or type(encounterID) ~= "number" then return end
    if event == "ENCOUNTER_END" and (_issecretvalue(success) or (success ~= 1 and success ~= true)) then return end
    local db = BR:GetDB()
    local mapID = select(8, GetInstanceInfo())
    if not db.reals or _issecretvalue(mapID) or not Route.DropsReals(mapID) then return end
    local d = CharData()
    if type(d.reals) ~= "table" then d.reals = {} end
    local now = time()
    for id, resetAt in pairs(d.reals) do
        if resetAt <= now then d.reals[id] = nil end
    end
    if d.reals[encounterID] then return end
    d.reals[encounterID] = NextDailyReset()
    local cur, have = CurrencyInfo(REAL), Wallet(REAL)
    if cur.cap > 0 and have >= cur.cap then return end
    local boss = not _issecretvalue(encounterName) and type(encounterName) == "string" and encounterName or ""
    Present(cur.icon, "Loot the boss", FT.gold, boss, FT.cream, ("%s · %d / %d"):format(cur.name, have, cur.cap),
        db.realsSound and SOUNDKIT and SOUNDKIT.TELL_MESSAGE, 60)
    banner.itemID, banner.realsAt = nil, have
end

-- ============================================================
-- The item tooltip
-- ============================================================
local function OnItemTooltip(tooltip, data)
    if not active or (tooltip ~= GameTooltip and tooltip ~= ItemRefTooltip) then return end
    local db = BR:GetDB()
    if not (db and db.tooltip) then return end
    local itemID = data and data.id
    if not itemID or _issecretvalue(itemID) then return end
    local list = ActiveList()
    if not list then return end
    local label = list.spec and SP.BisRouteData.specs[list.spec]
    label = (label and label.name ~= "" and label.name) or ClassName(list.class)
    local slot = SlotOf(list, itemID)
    if slot then
        if Owned(itemID) then
            tooltip:AddLine(("BiS · %s · yours"):format(label), FT.gold[1], FT.gold[2], FT.gold[3])
        else
            local step, stop = Route.StepOf(route or {}, itemID)
            if step then
                tooltip:AddLine(("BiS · %s · step %d"):format(label, step), FT.gold[1], FT.gold[2], FT.gold[3])
                tooltip:AddLine(StopTitle(stop) .. ", " .. SourceShort(stop, itemID), FT.cream[1], FT.cream[2], FT.cream[3], true)
            else
                tooltip:AddLine(("BiS · %s"):format(label), FT.gold[1], FT.gold[2], FT.gold[3])
            end
        end
        return
    end
    if db.alternatives then
        local alt = Route.Alternative(list, itemID, Context())
        if alt then
            tooltip:AddLine(("Alternative · %s · %d EP"):format(SlotName(alt.slot, itemID), Route.Round(alt.ep)),
                GREEN[1], GREEN[2], GREEN[3])
            local bis = ("+%d over what you wear · BiS %s"):format(Route.Round(alt.ep - alt.worn), ItemName(alt.bis))
            if alt.bisEP then bis = bis .. (": %d EP"):format(Route.Round(alt.bisEP)) end
            tooltip:AddLine(bis, FT.readable[1], FT.readable[2], FT.readable[3], true)
        end
    end
end

local tooltipHooked = false
local function HookTooltip()
    if tooltipHooked or not TooltipDataProcessor then return end
    tooltipHooked = true
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, SP.Perf.Wrap("BisRoute", "tooltip", OnItemTooltip))
end

-- ============================================================
-- Vendor prices, read off the merchant window
-- ============================================================
local function SamePrice(a, b)
    return a ~= nil and b ~= nil and a.c == b.c and a.n == b.n and a.g == b.g
end

function BR:OnMerchant()
    local count = GetMerchantNumItems and GetMerchantNumItems() or 0
    if count == 0 then return end
    local prices = Prices()
    local list = ActiveList()
    local changed = false
    for index = 1, count do
        local itemID = GetMerchantItemID(index)
        -- Only what the data sells: the table stays small.
        if itemID and not _issecretvalue(itemID) and Route.Find(SP.BisRouteData.items, itemID) then
            local info = C_MerchantFrame.GetItemInfo(index)
            local entry = {}
            if type(info) == "table" then
                local stack = (info.stackCount and info.stackCount > 0) and info.stackCount or 1
                if info.price and info.price > 0 then entry.g = floor(info.price / stack) end
                if info.hasExtendedCost then
                    for cost = 1, GetMerchantItemCostInfo(index) or 0 do
                        local _, value, link = GetMerchantItemCostItem(index, cost)
                        local currency = type(link) == "string" and tonumber(link:match("currency:(%d+)"))
                        if currency and value then entry.c, entry.n = currency, value end
                    end
                end
            end
            if (entry.g or entry.n) and not SamePrice(prices[itemID], entry) then
                -- What the route counted until now: read before, else shipped with the data.
                local known = Price(itemID)
                prices[itemID] = entry
                if list and SlotOf(list, itemID) and not SamePrice(known, entry) then changed = true end
            end
        end
    end
    -- A price the route did not count: the vendor step can split, so it is worked out again
    -- here, where the player stands at that vendor.
    if changed then BR:Rebuild() end
end

-- ============================================================
-- Keeping it true
-- ============================================================
function BR:OnBags()
    if not settled then
        settled = true
        BR:Rebuild()   -- still "at login": the bags were not read before
        return
    end
    if win and win:IsShown() then Render() end
    if reminder and reminder:IsShown() then BR.UpdateReminder() end
end

function BR:OnWallet()
    if banner and banner:IsShown() and banner.realsAt and Wallet(REAL) > banner.realsAt then banner:Hide() end
    if win and win:IsShown() then Render() end
end

function BR:OnZone()
    wipe(npcSecret)
    BR.UpdateReminder()
end

function BR:OnDataLoaded()
    Later()
end

function BR:Activate()
    active = true
    self:RegisterEvent("BAG_UPDATE_DELAYED", "OnBags")
    self:RegisterEvent("PLAYER_EQUIPMENT_CHANGED", "OnBags")
    self:RegisterEvent("CURRENCY_DISPLAY_UPDATE", "OnWallet")
    self:RegisterEvent("PLAYER_MONEY", "OnWallet")
    self:RegisterEvent("PLAYER_ENTERING_WORLD", "OnZone")
    self:RegisterEvent("ZONE_CHANGED_NEW_AREA", "OnZone")
    self:RegisterEvent("LOOT_READY", "OnLootReady")
    self:RegisterEvent("START_LOOT_ROLL", "OnLootRoll")
    self:RegisterEvent("ENCOUNTER_END", "OnBossKill")
    self:RegisterEvent("BOSS_KILL", "OnBossKill")
    self:RegisterEvent("MERCHANT_SHOW", "OnMerchant")
    self:RegisterEvent("MERCHANT_UPDATE", "OnMerchant")
    self:RegisterEvent("ITEM_DATA_LOAD_RESULT", "OnDataLoaded")
    self:RegisterEvent("QUEST_DATA_LOAD_RESULT", "OnDataLoaded")
    HookTooltip()
    -- Runs again on every settings change: the route only when it has none yet.
    if not route or routeFor ~= ActiveList() then BR:Rebuild() else BR.UpdateReminder() end
end

function BR:Deactivate()
    active = false
    if win then win:Hide() end
    if reminder then reminder:Hide() end
    if banner then banner:Hide() end
end

-- /spack bis status: what the module sees.
function BR.PrintStatus()
    local d = CharData()
    print(("SuspicionsPack: BiS Route: on %s, %d lists, active %s"):format(tostring(active), #d.lists,
        tostring(d.active)))
    local list = ActiveList()
    if list then
        print(("  %s (%s), %d steps"):format(list.name or "?", ListLabel(list), route and #route or 0))
    end
    local name, kind, _, _, _, _, _, mapID = GetInstanceInfo()
    print(("  here: %s, %s, map %s"):format(tostring(name), tostring(kind), tostring(mapID)))
    local killed = 0
    for _, resetAt in pairs(type(d.reals) == "table" and d.reals or {}) do
        if resetAt > time() then killed = killed + 1 end
    end
    print(("  reals: %d / %d, %d bosses killed for one today, %s"):format(Wallet(REAL), CurrencyInfo(REAL).cap,
        killed, not _issecretvalue(mapID) and Route.DropsReals(mapID) and "bosses here drop one" or "none here"))
    local learned, shipped = 0, 0
    for _ in pairs(Prices()) do learned = learned + 1 end
    for _ in pairs(SP.BisRouteData.prices) do shipped = shipped + 1 end
    print(("  vendor prices: %d read in game, %d shipped"):format(learned, shipped))
    -- Baron Rivendare: the client's name when its creature cache answers, else wowsims' English.
    local npc = 10440
    local name = NpcName(npc)
    print(("  a boss's name: %s (%s)"):format(name, npcNames[npc] and "from the client" or "from wowsims"))
end
