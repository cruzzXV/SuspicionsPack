-- SuspicionsPack — BiS Route (WoW: Forever only, see the .toc gate)
--
-- Import a BiS list from wowsims.com/forever by its link, and see in game where each piece is had
-- (boss, quest, vendor, crafting), grouped by place. The places are Route.lua's; this file is the
-- game's side of it:
--   * the lists, per character, one of them active; the places of the active one, worked out at
--     import, at a change of list or of a piece, and at login, then only ticked as pieces come in;
--   * the window, in Plumber's panel like the options; a click on a piece changes it;
--   * in a dungeon, a tracker of the bosses that drop a piece, ticked as they die, with a banner
--     at each kill; the piece's line in item tooltips; a banner and a sound when a piece drops
--     (loot window or group roll); the same, calmer, for an item that beats what you wear while
--     that slot's BiS is not yours;
--   * vendor prices, read off every merchant window opened, for the whole account;
--   * the gear worn and the list, as text to paste in wowsims' Batch tab (its top gear), and a
--     list updated from the link of the result picked there.
--
-- Names come from the client in its language (items, zones, wings, quests, professions,
-- factions); bosses and vendors keep wowsims' English names unless the creature cache has them.

local SP = SuspicionsPack
-- Every hook in this file gets a row in /spack perf (Core\Perf.lua).
local hooksecurefunc = SP.Perf.HookFunc("BisRoute")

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
local generation = 0   -- invalidates delayed work on shutdown, even if switched straight back on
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
    elseif kind == "vendor" then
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
    if kind == "vendor" then return "Vendor · " .. FirstVendor(stop) end
    if kind == "craft" then return "Crafter or auction house" end
    if kind == "classquest" then return ClassName(stop.class) end
    if kind == "quest" then return "Quests" end
    if kind == "rep" then return "Reputation" end
    if kind == "pvp" then return "Honor rewards" end
    return "Anywhere, or the auction house"
end

local function Price(itemID) return Route.Price(itemID, { prices = Prices() }) end

-- What a vendor's pieces not yet yours still cost in `currency`, and the wallet, as they stand
-- now: both move as you buy and earn, while the places themselves do not.
local function VendorNeed(stop, currency)
    local need = 0
    for _, id in ipairs(stop.got) do
        local p = Price(id)
        if p and p.c == currency and not Owned(id) then need = need + (p.n or 0) end
    end
    return need, Wallet(currency)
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

-- ---- the auction house (Auctionator's, when it is there) ----
local AH = { CALLER = "SuspicionsPack" }   -- CALLER: the caller ID Auctionator's API asks for

function AH.API()
    return Auctionator and Auctionator.API and Auctionator.API.v1
end

-- What Auctionator last saw a piece that binds on equip sell for, in copper; nil without it.
function AH.Price(itemID)
    local api = AH.API()
    if not (api and api.GetAuctionPriceByItemID and BindsOnEquip(itemID)) then return nil end
    local okCall, price = pcall(api.GetAuctionPriceByItemID, AH.CALLER, itemID)
    if okCall and type(price) == "number" and not _issecretvalue(price) and price > 0 then return price end
end

function AH.Gold(copper)
    local g = floor(copper / 10000)
    if g >= 1 then return g .. "g" end
    return max(1, floor(copper / 100)) .. "s"
end

-- The auction house open: Auctionator searches the piece by its name ("searched"), else its name
-- goes in the game's search box for you to press Enter ("typed"); nil when neither could.
function AH.Search(itemID)
    local name = C_Item.GetItemNameByID(itemID)
    if not name then return nil end
    local api = AH.API()
    if api and api.MultiSearchExact and pcall(api.MultiSearchExact, AH.CALLER, { name }) then return "searched" end
    local bar = AuctionHouseFrame and AuctionHouseFrame.SearchBar
    local box = bar and bar.SearchBox
    if not box then return nil end
    box:SetText(name)
    box:SetFocus()
    return "typed"
end

function AH.Open() return AuctionHouseFrame ~= nil and AuctionHouseFrame:IsShown() end

-- ---- drop chances: Icy Veins' Forever database, per kill, before group rolls ----
-- Short: a whole number from 10, a tenth below.
local Chance = {}
function Chance.Short(p)
    if p >= 10 then return floor(p + 0.5) .. "%" end
    local text = ("%.1f"):format(p):gsub("%.0$", "")
    return (text == "0" and "<0.1" or text) .. "%"
end
-- As Icy Veins gives it.
function Chance.Exact(p) return ("%.3g%%"):format(p) end

-- An item's chances at this stop's bosses, per kill, and the chance a run gives it (each of them
-- killed once); nil when the data has none for its sources here.
function Chance.At(stop, itemID)
    if not stop then return nil end
    local pcts = {}
    for _, s in ipairs(stop.pieces[itemID] or {}) do
        local pct = s.npc and s.npc > 0 and Route.Chance(itemID, s.npc)
        if pct then pcts[#pcts + 1] = pct end
    end
    if #pcts == 0 then return nil end
    return pcts, Route.RunChance(pcts)
end

-- The tooltip's line: "15.7% per kill", or at several bosses, "0.4 to 2.7% per kill".
function Chance.Line(stop, itemID)
    local pcts = Chance.At(stop, itemID)
    if not pcts then return nil end
    if #pcts == 1 then return Chance.Exact(pcts[1]) .. " per kill" end
    local lo, hi = math.huge, 0
    for _, p in ipairs(pcts) do lo, hi = min(lo, p), max(hi, p) end
    return ("%.3g to %s per kill"):format(lo, Chance.Exact(hi))
end

-- Short, for the row.
local function SourceShort(stop, itemID)
    local sources = stop.pieces[itemID] or {}
    local kind = stop.kind
    if kind == "dungeon" or kind == "raid" or kind == "world" then
        for _, s in ipairs(sources) do
            if s.kind == "quest" then return "Quest: " .. QuestName(s.quest) end
        end
        local pcts, run = Chance.At(stop, itemID)
        if #sources > 1 then return #sources .. " bosses" .. (run and (" · " .. Chance.Short(run) .. " a run") or "") end
        local s = sources[1]
        if not s then return "" end
        if s.npc and s.npc > 0 then return NpcName(s.npc) .. (pcts and (" · " .. Chance.Short(pcts[1])) or "") end
        return s.name or "Trash"
    elseif kind == "vendor" then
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
    elseif kind == "vendor" then
        local text = "Sold by " .. FirstVendor(stop) .. ", " .. ZoneName(stop.zone)
        local price = Price(itemID)
        if price and price.c then
            local cur = CurrencyInfo(price.c)
            text = text .. (" · %d %s"):format(price.n, cur.name)
        elseif price then
            text = text .. " · " .. PriceText(price)
        else
            text = text .. " · price not read yet"
        end
        return text
    elseif kind == "craft" then
        local s = sources[1]
        local text = s and ProfessionName(s.profession) or "Crafting"
        if BindsOnEquip(itemID) then text = text .. " · binds on equip" end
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

-- An item's name in its quality's colour, as one string.
local function ColoredName(id)
    local c = ItemColor(id)
    return ("|cff%02x%02x%02x%s|r"):format(floor(c[1] * 255 + 0.5), floor(c[2] * 255 + 0.5), floor(c[3] * 255 + 0.5),
        ItemName(id))
end

-- ============================================================
-- The route
-- ============================================================
-- The bosses' names, asked of the creature cache while out of an instance: inside, it answers in
-- secret, and the tracker would show wowsims' English names.
local function LearnBossNames(list)
    local _, kind = GetInstanceInfo()
    if _issecretvalue(kind) or kind == "party" or kind == "raid" then return end
    for slot = 1, 17 do
        local spec = list.items[slot]
        if spec and spec.id and not Owned(spec.id) then
            for _, s in ipairs(Route.Sources(spec.id)) do
                if s.kind == "drop" and s.npc > 0 and s.difficulty > 0 then NpcName(s.npc) end
            end
        end
    end
end

function BR:Rebuild()
    local list = ActiveList()
    if list then
        route = Route.Build(list, Context())
        routeFor = list
        LearnBossNames(list)
        if BR.CheckComplete then BR.CheckComplete(true) end
    else
        route, routeFor = nil, nil
    end
    if win and win:IsShown() then Render() end
    BR.UpdateReminder()
    if active and BR.Marks then BR.Marks.Refresh() end
end

-- ============================================================
-- The raids you are saved to
-- ============================================================
local AskLockouts, Lockout
do
-- Read from the game's lockouts: [instance map] = { reset = when it ends (time()), done, total }.
local saved = {}

function BR:OnLockouts()
    wipe(saved)
    for i = 1, GetNumSavedInstances and GetNumSavedInstances() or 0 do
        local _, _, reset, _, locked, _, _, isRaid, _, _, total, done, _, map = GetSavedInstanceInfo(i)
        if not (_issecretvalue(reset) or _issecretvalue(locked) or _issecretvalue(isRaid) or _issecretvalue(total)
                or _issecretvalue(done) or _issecretvalue(map))
            and locked and isRaid and type(map) == "number" and type(reset) == "number" and reset > 0 then
            saved[map] = { reset = time() + reset, done = done or 0, total = total or 0 }
        end
    end
    if win and win:IsShown() then Render() end
end

function AskLockouts()
    if RequestRaidInfo then RequestRaidInfo() end
end

-- "saved until Thursday 09:00 · 3/10 bosses", for a raid's card; nil when you are not saved.
function Lockout(stop)
    local inst = SP.BisRouteData.instances[stop.zone]
    local s = inst and saved[inst.map]
    if not s or s.reset <= time() then return nil end
    return ("saved until %s · %d/%d bosses"):format(date("%A %H:%M", s.reset), s.done, s.total)
end
end

-- ============================================================
-- The window
-- ============================================================
local W, H = 880, 580
local PAD, HEAD, FOOT, RAIL = 20, 52, 36, 300
-- The gear column on Plumber's side panel, as the settings window's: its bronze edge just past the
-- column; the rest 20 past it, as the settings pages.
local SIDE_W = PAD + RAIL + 4
local MAIN_X = SIDE_W + 20
local ROW_H, CARD_GAP = 24, 10

-- The gear column, laid out as the game's character sheet: [list slot] = { x, y, side } on the doll,
-- side "l", "r" or "w" (the weapons, under the model). The shirt's and the tabard's places stay empty.
-- RING: the quality ring's art, drawn larger than its slot: its circle is 4/5 of the art (as the game's
-- CircularGiantItemButtonTemplate, a 68 ring round a 54 button). EMPTY: its colour on an empty slot.
local DOLL = { BAR = RAIL - 16, INSET = 5, SIZE = 38, STEP = 42, TOP = 64, MODEL_H = 338, RING = 48, EMPTY = { 0.42, 0.34, 0.22 } }
for i, slot in ipairs({ 1, 2, 3, 4, 5, false, false, 6 }) do
    if slot then DOLL[slot] = { 6, (i - 1) * DOLL.STEP, "l" } end
end
for slot = 7, 14 do DOLL[slot] = { RAIL - 6 - DOLL.SIZE, (slot - 7) * DOLL.STEP, "r" } end
for i, slot in ipairs({ 15, 16, 17 }) do DOLL[slot] = { RAIL / 2 - DOLL.SIZE / 2 + (i - 2) * 46, DOLL.MODEL_H + 8, "w" } end
-- The game's names for the slots: their empty art.
DOLL.FRAME = { "HeadSlot", "NeckSlot", "ShoulderSlot", "BackSlot", "ChestSlot", "WristSlot", "HandsSlot",
    "WaistSlot", "LegsSlot", "FeetSlot", "Finger0Slot", "Finger1Slot", "Trinket0Slot", "Trinket1Slot",
    "MainHandSlot", "SecondaryHandSlot", "RangedSlot" }
local dollView = "bis"   -- the model: the list ("bis") or what you wear ("now")

-- ---- the header: the list's spec and class ----
-- Forever has no specializations: a spell each wowsims spec is known by stands in for its icon.
local ListIcon, ClassColor
do
local SPEC_SPELL = { [12] = 8921, [13] = 768, [14] = 5185, [21] = 635, [22] = 465, [23] = 7294, [24] = 589,
    [30] = 403, [31] = 17364, [32] = 331, [37] = 2457, [38] = 71, [53] = 5487, [55] = 2060 }

local function ClassFile(list)
    local spec = list.spec and SP.BisRouteData.specs[list.spec]
    local _, file = GetClassInfo(list.class or (spec and spec.class) or 0)
    return file
end

function ListIcon(list, tex)
    local spell = list.spec and SPEC_SPELL[list.spec]
    local icon = spell and C_Spell and C_Spell.GetSpellTexture and C_Spell.GetSpellTexture(spell)
    if icon then
        tex:SetTexture(icon)
        tex:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        return
    end
    local file = ClassFile(list)
    local coords = file and CLASS_ICON_TCOORDS and CLASS_ICON_TCOORDS[file]
    if coords then
        tex:SetTexture("Interface\\TargetingFrame\\UI-Classes-Circles")
        tex:SetTexCoord(unpack(coords))
    else
        tex:SetTexture(134400)
        tex:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    end
end

function ClassColor(list)
    local file = ClassFile(list)
    local c = file and RAID_CLASS_COLORS and RAID_CLASS_COLORS[file]
    return c and { c.r, c.g, c.b, 1 } or FT.cream
end
end

local function Num(n) return BreakUpLargeNumbers and BreakUpLargeNumbers(n) or tostring(n) end

local rail, main, body, scroll, toastText
local slotRows = {}
local gains             -- Route.Gains of the active list, as last drawn
local cards, rows, bars = {}, {}, {}
local dialog            -- the import dialog
local pickDialog        -- another item for a slot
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

-- The line a piece changed by hand adds to its tooltip: what the list had.
local function ChangedLine(slot)
    local list = ActiveList()
    local was = list and list.imported and list.imported[slot]
    if was == nil then return end
    local text = "Changed by you · imported: " .. (was and was.id and ItemName(was.id) or "nothing")
    GameTooltip:AddLine(text, FT.readable[1], FT.readable[2], FT.readable[3], true)
end

-- What a slot's piece gains over what is worn there, from the last render's gains.
local function GainLine(slot)
    local g = gains and slot and gains[slot]
    local list = ActiveList()
    local piece = list and list.items[slot]
    if not (g and piece) or C_Item.IsEquippedItem(piece.id) then return end
    if g.unranked then
        GameTooltip:AddLine("Not ranked by the stat weights", GREY[1], GREY[2], GREY[3])
    elseif Route.Round(g.gain) > 0 then
        GameTooltip:AddLine(("+%d EP"):format(Route.Round(g.gain)), GREEN[1], GREEN[2], GREEN[3])
    end
end

local function AHLine(itemID)
    local price = itemID and AH.Price(itemID)
    if not price then return end
    local text = GetCoinTextureString and GetCoinTextureString(price) or AH.Gold(price)
    GameTooltip:AddLine("Auction house: " .. text, FT.cream[1], FT.cream[2], FT.cream[3])
end

local function RowEnter(row)
    if not row.itemID then return end
    GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
    GameTooltip:SetItemByID(row.itemID)
    if row.slotIndex then ChangedLine(row.slotIndex) end
    GainLine(row.slotIndex)
    AHLine(row.itemID)
    if row.stop then
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine(SourceLong(row.stop, row.itemID), FT.gold[1], FT.gold[2], FT.gold[3], true)
        local chance = Chance.Line(row.stop, row.itemID)
        if chance then GameTooltip:AddLine(chance, FT.readable[1], FT.readable[2], FT.readable[3], true) end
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
    GameTooltip:Show()
end

local function RowLeave() GameTooltip:Hide() end

-- A text to copy, and where it goes (`label`, in the dialog's title).
local COPY_DIALOG = "SP_BISROUTE_COPY"
local function CopyText(text, label)
    if not StaticPopupDialogs[COPY_DIALOG] then
        StaticPopupDialogs[COPY_DIALOG] = {
            text = "Ctrl+C  —  %s",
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
    StaticPopup_Show(COPY_DIALOG, label, nil, text)
end

-- ---- a piece changed by hand ----
-- `list.imported[slot]` keeps what the list had there before its first change (false: nothing), so
-- it can come back; choosing it again forgets the change. The places are worked out again.
local function SetPiece(list, slot, id)
    local old = list.items[slot]
    if (old and old.id or nil) == id then return end
    list.imported = list.imported or {}
    if list.imported[slot] == nil then list.imported[slot] = old or false end
    local was = list.imported[slot]
    if (was and was.id or nil) == id then
        list.items[slot] = was   -- the piece imported, enchant and all
        list.imported[slot] = nil
    elseif id then
        list.items[slot] = { id = id }
    else
        list.items[slot] = false
    end
    if not next(list.imported) then list.imported = nil end
    BR:Rebuild()
end

-- Where an item is had, one line per place, as the window says it.
local function WhereLines(id)
    local byKey, places, lines = {}, {}, {}
    for _, s in ipairs(Route.StopsOf(id, Context())) do
        local stop = byKey[s.key]
        if not stop then
            stop = { key = s.key, kind = s.kind, zone = s.zone, wing = s.wing, class = s.class, pieces = { [id] = {} } }
            byKey[s.key] = stop
            places[#places + 1] = stop
        end
        local here = stop.pieces[id]
        here[#here + 1] = s.source
    end
    for i, stop in ipairs(places) do lines[i] = StopTitle(stop) .. ": " .. SourceShort(stop, id) end
    return lines
end

-- A menu entry for an item: its tooltip, and where it is had, on hover.
local function ItemHover(entry, id)
    if not (entry and entry.SetOnEnter) then return end
    entry:SetOnEnter(function(frame)
        GameTooltip:SetOwner(frame, "ANCHOR_RIGHT")
        GameTooltip:SetItemByID(id)
        local lines = WhereLines(id)
        if #lines > 0 then GameTooltip:AddLine(" ") end
        for _, line in ipairs(lines) do GameTooltip:AddLine(line, FT.gold[1], FT.gold[2], FT.gold[3], true) end
        GameTooltip:Show()
    end)
    entry:SetOnLeave(function() GameTooltip:Hide() end)
end

-- The piece menu waits for its items' names: it is built once, so opened before the client has
-- them it would read "Retrieving item information" all down. Opened when the last one comes in,
-- or after MENU_WAIT seconds with what there is.
local MENU_WAIT = 1
local menuAsk   -- { owner, slot, list, picks, why, ids } while its names load

local function Unnamed(ids)
    local out = {}
    for _, id in ipairs(ids) do
        if not C_Item.GetItemNameByID(id) then out[#out + 1] = id end
    end
    return out
end

-- A click on a piece, or on an empty slot: the pieces that rank best there with the list's
-- weights, another item of your choice, what was imported, and the piece's own links.
local function ShowPieceMenu(ask)
    local owner, slot, list, picks, why = ask.owner, ask.slot, ask.list, ask.picks, ask.why
    if ActiveList() ~= list or not owner:IsVisible() then return end
    local spec = list.items[slot]
    local current = spec and spec.id or nil
    local weights = Route.Weights(list)
    MenuUtil.CreateContextMenu(owner, function(_, root)
        local title = SlotName(slot, current)
        if current then
            title = title .. ": " .. ItemName(current)
            local ep = weights and Route.EP(current, weights, slot)
            if ep then title = title .. (" · %d EP"):format(Route.Round(ep)) end
        end
        root:CreateTitle(title)
        if picks and #picks > 0 then
            for _, p in ipairs(picks) do
                local entry = root:CreateButton(("%s  |cff8d8577%d EP|r"):format(ColoredName(p.id), Route.Round(p.ep)),
                    function() SetPiece(list, slot, p.id) end)
                ItemHover(entry, p.id)
            end
        else
            local note = root:CreateButton((why == "trinket" and "Trinkets are not ranked by wowsims")
                or (why == "weights" and "No stat weights for this spec") or "Nothing else ranks here",
                function() end)
            if note and note.SetEnabled then note:SetEnabled(false) end
        end
        root:CreateDivider()
        root:CreateButton("Another item...", function() BR.AskItem(slot) end)
        local was = list.imported and list.imported[slot]
        if was ~= nil then
            local back = root:CreateButton(was and was.id and ("Back to the imported piece: " .. ColoredName(was.id))
                or "Back to the imported list: no piece here", function() SetPiece(list, slot, was and was.id or nil) end)
            if was and was.id then ItemHover(back, was.id) end
        end
        if current then
            root:CreateButton("Remove from the list", function() SetPiece(list, slot, nil) end)
            root:CreateDivider()
            if AH.Open() and BindsOnEquip(current) then
                root:CreateButton("Search the auction house", function() AH.Search(current) end)
            end
            if JournalHas(current) then
                root:CreateButton("Open in Dungeon Journal", function() pcall(Journal().OpenItemSource, current) end)
            end
            root:CreateButton("Copy the Wowhead link", function() CopyText(WOWHEAD:format(current), "Wowhead") end)
        end
    end)
end

local function OpenPieceMenu(owner, slot)
    local list = ActiveList()
    if not (list and slot) then return end
    local picks, why = Route.Candidates(list, slot, Context(), 8)
    local ask = { owner = owner, slot = slot, list = list, picks = picks, why = why, ids = {} }
    local spec, was = list.items[slot], list.imported and list.imported[slot]
    if spec and spec.id then ask.ids[#ask.ids + 1] = spec.id end
    if was and was.id then ask.ids[#ask.ids + 1] = was.id end
    for _, p in ipairs(picks or {}) do ask.ids[#ask.ids + 1] = p.id end
    local missing = Unnamed(ask.ids)
    if #missing == 0 then
        menuAsk = nil
        return ShowPieceMenu(ask)
    end
    for _, id in ipairs(missing) do C_Item.RequestLoadItemDataByID(id) end
    menuAsk = ask
    C_Timer.After(MENU_WAIT, function()
        if menuAsk == ask then
            menuAsk = nil
            ShowPieceMenu(ask)
        end
    end)
end

-- An item came in: the menu waiting for it opens once it has all its names.
local function PieceMenuNamed()
    local ask = menuAsk
    if ask and #Unnamed(ask.ids) == 0 then
        menuAsk = nil
        ShowPieceMenu(ask)
    end
end

local function RowClick(row)
    local id = row.itemID
    if IsShiftKeyDown() then
        local link = id and select(2, C_Item.GetItemInfo(id))
        if link then
            local insert = (ChatFrameUtil and ChatFrameUtil.InsertLink) or ChatEdit_InsertLink
            if insert then insert(link) end
        end
    elseif IsControlKeyDown() then
        if id then CopyText(WOWHEAD:format(id), "Wowhead") end
    else
        OpenPieceMenu(row, row.slotIndex)
    end
end

local function NewRow(parent)
    local row = CreateFrame("Button", nil, parent)
    row:SetHeight(ROW_H)
    row.hl = row:CreateTexture(nil, "BACKGROUND")
    row.hl:SetAllPoints()
    row.hl:SetColorTexture(1, 0.82, 0, 0.08)
    row.hl:Hide()
    -- Flashed once when its slot is clicked in the rail.
    row.flash = row:CreateTexture(nil, "BACKGROUND", nil, 1)
    row.flash:SetAllPoints()
    row.flash:SetColorTexture(1, 0.82, 0, 0.3)
    row.flash:SetAlpha(0)
    row.pulse = row.flash:CreateAnimationGroup()
    local rise = row.pulse:CreateAnimation("Alpha")
    rise:SetFromAlpha(0)
    rise:SetToAlpha(1)
    rise:SetDuration(0.2)
    rise:SetOrder(1)
    local fade = row.pulse:CreateAnimation("Alpha")
    fade:SetFromAlpha(1)
    fade:SetToAlpha(0)
    fade:SetDuration(0.7)
    fade:SetOrder(2)
    -- The settings' hairline above it, from its icon on, when something comes before it in its place.
    row.sep = row:CreateTexture(nil, "BORDER")
    row.sep:SetHeight(1)
    row.sep:SetPoint("TOPLEFT", row, "TOPLEFT", 4, 0)
    row.sep:SetPoint("TOPRIGHT")
    row.sep:SetColorTexture(0.36, 0.30, 0.03, 0.5)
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

-- A place, as the settings' sections are on Forever: no box; its name over Plumber's bronze line, which
-- starts at a small diamond, how many pieces at the line's end, what the place is under it.
local function NewCard(parent)
    local card = CreateFrame("Frame", nil, parent)
    card.title = Text(card, 12, FT.heading)
    Skin.PlumberHeader(card, card.title, 4, -24, card, -12)
    card.count = Text(card, 11, FT.readable)
    card.count:SetPoint("BOTTOMRIGHT", card, "TOPRIGHT", -12, -17)
    card.count:SetJustifyH("RIGHT")
    card.sub = Text(card, 11, FT.readable)
    card.sub:SetPoint("TOPLEFT", card, "TOPLEFT", 12, -38)
    card.sub:SetPoint("RIGHT", card, "RIGHT", -12, 0)
    return card
end

local function NewBar(parent)
    local bar = CreateFrame("Frame", nil, parent)
    bar:SetHeight(18)
    bar.coin = bar:CreateTexture(nil, "ARTWORK")
    bar.coin:SetSize(16, 16)
    bar.coin:SetPoint("LEFT", bar, "LEFT", 12, 0)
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
function DOLL.EmptyArt(slot)
    local tex = GetInventorySlotInfo and select(2, GetInventorySlotInfo(DOLL.FRAME[slot]))
    return tex or 134400
end

-- The model wears the list (its enchants and random bonuses too), or what you wear. Dressed again
-- only when that changes.
function DOLL.Dress(list)
    local model = rail and rail.model
    if not (model and model:IsVisible()) then return end
    local parts = { dollView }
    if dollView == "bis" and list then
        for slot = 1, 17 do
            local p = list.items[slot]
            if p then parts[#parts + 1] = ("%d:%d:%d"):format(p.id, p.enchant or 0, p.suffix or 0) end
        end
    end
    local key = table.concat(parts, ",")
    if model.dressed == key then return end
    model.dressed = key
    model:SetUnit("player")
    if dollView ~= "bis" or not list then return end
    model:Undress()
    for slot = 1, 17 do
        local p = list.items[slot]
        if p then
            -- A link, not a number: a number alone is read as an appearance.
            local link = ("item:%d:%d:0:0:0:0:%d"):format(p.id, p.enchant or 0, p.suffix or 0)
            model:TryOn(link, slot == 15 and "MAINHANDSLOT" or slot == 16 and "SECONDARYHANDSLOT" or nil)
        end
    end
end

do
-- The player's class's dressing-room art, else the race's as Forever's own character sheet shows it
-- (its first quarter, cut as the sheet cuts it): file, coords, size in pixels.
local function Art()
    local _, class = UnitClass("player")
    local info = class and C_Texture and C_Texture.GetAtlasInfo
        and C_Texture.GetAtlasInfo("dressingroom-background-" .. class:lower())
    if info and info.file then
        return info.file, info.leftTexCoord, info.rightTexCoord, info.topTexCoord, info.bottomTexCoord, info.width, info.height
    end
    local _, race = UnitRace("player")
    if race then
        return "Interface\\DressUpFrame\\DressUpBackground-" .. race .. "1", 0.171875, 1, 0.0392, 1,
            256 * (1 - 0.171875), 256 * (1 - 0.0392)
    end
end

-- `tex` covered by that art: its middle, at `tex`'s shape. Plumber's leather without one.
function DOLL.Ground(tex)
    local file, l, r, t, b, aw, ah = Art()
    if not file then
        tex:SetTexture(Skin.PLUMBER.BG)
        tex:SetTexCoord(0, 1, 0, 1)
        return
    end
    local w, h = tex:GetSize()
    if aw / ah > w / h then
        local cut = (r - l) * (1 - (w / h) / (aw / ah)) / 2
        l, r = l + cut, r - cut
    else
        local cut = (b - t) * (1 - (aw / ah) / (w / h)) / 2
        t, b = t + cut, b - cut
    end
    tex:SetTexture(file)
    tex:SetTexCoord(l, r, t, b)
    tex:Show()
end
end

function DOLL.ShowView()
    for view, b in pairs(rail.views) do
        local on = view == dollView
        b.bg:SetShown(on)
        b.cap:SetShown(on)
        Tint(b.text, on and FT.gold or GREY)
    end
end

local function RenderRail(list)
    gains = list and Route.Gains(list, Context()) or nil
    local have, total = 0, 0
    for slot = 1, 17 do
        local r = slotRows[slot]
        local spec = list and list.items[slot]
        r.slotIndex = slot
        if spec then
            total = total + 1
            r.itemID = spec.id
            local owned = Owned(spec.id)
            if owned then have = have + 1 end
            r.icon:SetTexture(C_Item.GetItemIconByID(spec.id) or 134400)
            r.icon:SetDesaturated(false)
            local dim = owned and 1 or 0.8
            r.icon:SetVertexColor(dim, dim, dim)
            local c = ItemColor(spec.id)
            r.border:SetVertexColor(c[1], c[2], c[3], 1)
            r.check:SetShown(owned)
            r.todo:SetShown(not owned)
            -- What it gains over what is worn; "?" when the weights cannot tell; nothing once worn.
            local g = gains and gains[slot]
            local text, color = "", GREEN
            if g and not C_Item.IsEquippedItem(spec.id) then
                if g.unranked then
                    text, color = "?", GREY
                elseif Route.Round(g.gain) > 0 then
                    text, color = "+" .. Route.Round(g.gain), gains.top[slot] and FT.gold or GREEN
                end
            end
            r.gain:SetText(text)
            Tint(r.gain, color)
        else
            r.itemID = nil
            r.icon:SetTexture(DOLL.EmptyArt(slot))
            r.icon:SetDesaturated(true)
            r.icon:SetVertexColor(1, 1, 1)
            r.border:SetVertexColor(DOLL.EMPTY[1], DOLL.EMPTY[2], DOLL.EMPTY[3], 1)
            r.check:Hide()
            r.todo:Hide()
            r.gain:SetText("")
        end
    end
    rail.count:SetText(total > 0 and (have .. " / " .. total) or "")
    local span = DOLL.BAR - 2 * DOLL.INSET
    local done = total > 0 and span * have / total or 0
    rail.fill:SetWidth(max(0.001, done))
    rail.fill:SetShown(have > 0)
    rail.gloss:SetShown(have > 0)
    rail.knob:ClearAllPoints()
    rail.knob:SetPoint("CENTER", rail.track, "LEFT", DOLL.INSET + done, 0)
    rail.knob:SetShown(total > 0)

    -- The list's EP against what you wear, over the slots both can be ranked.
    rail.up:SetText("")
    if not list then
        rail.ep:SetText("")
    elseif not gains then
        rail.ep:SetText("No stat weights for this spec")
    else
        local worn, bis = Route.Round(gains.wornSum), Route.Round(gains.bisSum)
        rail.ep:SetText(("%s EP · BiS %s"):format(Num(worn), Num(bis)))
        if worn > 0 and bis > worn then rail.up:SetText(("+%d%%"):format(floor((bis - worn) / worn * 100 + 0.5))) end
    end
    DOLL.Dress(list)
end

-- The currencies a vendor's pieces cost, in order (gold aside: the money is not a bar).
local function Currencies(cost)
    local out = {}
    for currency in pairs(cost or {}) do
        if currency ~= "gold" then out[#out + 1] = currency end
    end
    table.sort(out)
    return out
end

-- ---- the places ----
local function RenderPlaces(list)
    for _, c in ipairs(cards) do c:Hide() end
    for _, r in ipairs(rows) do r:Hide(); r.itemID = nil; r.stop = nil; r.slotIndex = nil end
    for _, b in ipairs(bars) do b:Hide() end

    local width = body:GetWidth()
    local y, nCard, nRow, nBar = 4, 0, 0, 0

    local function PlaceRow(card, cy, itemID, stop, slot, got)
        nRow = nRow + 1
        local row = Pooled(rows, nRow, function() return NewRow(body) end)
        row:SetParent(card)
        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", card, "TOPLEFT", 8, -cy)
        row:SetPoint("RIGHT", card, "RIGHT", -12, 0)
        row.sep:SetShown(cy > card.top)
        row.itemID, row.stop, row.slotIndex = itemID, stop, slot
        row.bodyY = y + cy
        row.icon:SetTexture(C_Item.GetItemIconByID(itemID) or 134400)
        row.name:SetText(ItemName(itemID))
        Tint(row.name, ItemColor(itemID))
        row.slot:SetText(SlotName(slot, itemID))
        local ah = AH.Price(itemID)
        row.src:SetText((stop and SourceShort(stop, itemID) or "") .. (ah and ((stop and " · " or "") .. "AH " .. AH.Gold(ah)) or ""))
        row.mark:SetShown(got)
        row.todo:SetShown(not got)
        row:SetAlpha(got and 0.55 or 1)
        return cy + ROW_H
    end

    local function PlaceCard(title, sub, missing)
        nCard = nCard + 1
        local card = Pooled(cards, nCard, function() return NewCard(body) end)
        card:ClearAllPoints()
        card:SetPoint("TOPLEFT", body, "TOPLEFT", 0, -y)
        card:SetWidth(width)
        card.title:SetText(title)
        card.sub:SetText(sub)
        card.count:SetText(missing == 0 and "Done" or (missing == 1 and "1 piece" or (missing .. " pieces")))
        card:SetAlpha(missing == 0 and 0.6 or 1)
        card.top = sub ~= "" and 54 or 36   -- where its content starts
        return card
    end

    -- A bar under a card's title: a currency's progress, or (`asNote`) only a line of text.
    local function PlaceBar(card, cy, asNote)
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
            bar.note:SetPoint("LEFT", bar, "LEFT", 12, 0)
        else
            bar.note:SetPoint("LEFT", bar.left, "RIGHT", 8, 0)
        end
        return bar
    end

    for _, stop in ipairs(route) do
        local missing, runs = 0, {}
        for _, id in ipairs(stop.got) do
            if not Owned(id) then
                missing = missing + 1
                local _, run = Chance.At(stop, id)
                if run then runs[#runs + 1] = run end
            end
        end
        local sub = StopSub(stop)
        if #runs > 0 then sub = sub .. (" · %s a run"):format(Chance.Short(Route.RunChance(runs))) end
        local lock = stop.kind == "raid" and Lockout(stop)
        if lock then sub = sub .. " · " .. lock end
        local card = PlaceCard(StopTitle(stop), sub, missing)
        if lock and missing > 0 then card:SetAlpha(0.6) end
        local cy = card.top
        if stop.kind == "vendor" and missing > 0 then
            -- What its pieces not yet yours cost, against the wallet: it moves as you earn and buy.
            for _, currency in ipairs(Currencies(stop.cost)) do
                local need, have = VendorNeed(stop, currency)
                if need > 0 then
                    local bar = PlaceBar(card, cy, false)
                    local cur = CurrencyInfo(currency)
                    bar.coin:SetTexture(cur.icon)
                    bar.fill:SetWidth(max(0.001, 180 * min(1, have / need)))
                    bar.text:SetText(("%d / %d"):format(min(have, need), need))
                    bar.left:SetText(need > have and ((need - have) .. " to earn") or "enough")
                    bar.note:SetText(need > cur.cap and cur.cap > 0 and ("over the cap of " .. cur.cap .. ": buy in two goes") or "")
                    cy = cy + 22
                end
            end
            local unpriced = false
            for id in pairs(stop.unpriced or {}) do if not Owned(id) then unpriced = true end end
            if unpriced then
                local bar = PlaceBar(card, cy, true)
                bar.note:SetText("Prices not read yet: open this vendor once")
                cy = cy + 20
            end
        end
        for _, id in ipairs(stop.got) do
            cy = PlaceRow(card, cy, id, stop, SlotOf(list, id) or 1, Owned(id))
        end
        card:SetHeight(cy + 6)
        y = y + cy + 6 + CARD_GAP
    end

    if route.nowhere and #route.nowhere > 0 then
        local card = PlaceCard("No source for this character", "",
            #route.nowhere)
        local cy = card.top
        for _, id in ipairs(route.nowhere) do cy = PlaceRow(card, cy, id, nil, SlotOf(list, id) or 1, Owned(id)) end
        card:SetHeight(cy + 6)
        y = y + cy + 6 + CARD_GAP
    end
    body:SetHeight(max(1, y))
end

-- A slot clicked in the rail: its piece's row comes into view among the places and flashes once.
local function ShowRowOf(itemID)
    for _, row in ipairs(rows) do
        if row:IsShown() and row.itemID == itemID and row.bodyY then
            local range = scroll:GetVerticalScrollRange() or 0
            scroll:SetVerticalScroll(max(0, min(range, row.bodyY - 40)))
            row.pulse:Stop()
            row.pulse:Play()
            return row
        end
    end
end

function Render()
    if not win then return end
    local list = ActiveList()
    if list ~= routeFor then BR:Rebuild(); return end
    win.pick.text:SetText(list and list.name or "No list")
    Tint(win.pick.text, list and ClassColor(list) or FT.cream)
    win.pick.icon:SetShown(list ~= nil)
    if list then ListIcon(list, win.pick.icon) end
    RenderRail(list)
    if not list then
        main.eyebrow:SetText("")
        main.title:SetText("No list yet")
        main.lead:SetText("Import a wowsims.com/forever or Wowhead gear planner link.")
        scroll:Hide()
        emptyBox:Show()
        return
    end
    emptyBox:Hide()
    scroll:Show()
    main.eyebrow:SetText(ListLabel(list))
    local left, placesLeft, need = 0, 0, {}
    for _, stop in ipairs(route) do
        local any = false
        for _, id in ipairs(stop.got) do if not Owned(id) then left = left + 1; any = true end end
        if any then placesLeft = placesLeft + 1 end
        if any and stop.kind == "vendor" then
            for _, currency in ipairs(Currencies(stop.cost)) do
                need[currency] = (need[currency] or 0) + VendorNeed(stop, currency)
            end
        end
    end
    if left > 0 then
        main.title:SetText(("%d %s to get"):format(left, left == 1 and "piece" or "pieces"))
        local lead = ("In %d %s"):format(placesLeft, placesLeft == 1 and "place" or "places")
        for _, currency in ipairs(Currencies(need)) do
            local short = need[currency] - Wallet(currency)
            if short > 0 then lead = lead .. (", %d %s to earn"):format(short, CoinIcon(currency)) end
        end
        main.lead:SetText(lead .. ".")
    elseif route.nowhere and #route.nowhere > 0 then
        main.title:SetText("Nothing left to get here")
        main.lead:SetText("")
    else
        main.title:SetText("List complete")
        main.lead:SetText(list.completedAt and ("Since %d %s"):format(tonumber(date("%d", list.completedAt)), date("%B", list.completedAt)) or "")
    end
    RenderPlaces(list)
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

-- ---- wowsims' Batch tab: its top gear ----
-- First the gear worn (Import > JSON), since the page the list was made on wears the list; then the
-- list's pieces not worn (Batch > Import From Bags). Import.lua writes both.
local function CopyGear()
    local specs = {}
    for slot = 1, 17 do
        local link = GetInventoryItemLink("player", INV_SLOT[slot])
        if _issecretvalue(link) then
            ShowToast("Your gear can't be read right now.")
            return
        end
        specs[slot] = link and Import.ItemSpecOfLink(link) or false
    end
    CopyText(Import.GearJSON(specs), "wowsims: Import > JSON")
end

local function CopyBatch()
    local list = ActiveList()
    if not list then return end
    local worn = {}
    for slot = 1, 17 do worn[slot] = Worn(slot) end
    local text, pieces = Import.BatchJSON(list, worn)
    if not text then
        ShowToast("You wear every piece of this list.")
        return
    end
    CopyText(text, "wowsims Batch: Import From Bags")
    ShowToast(("%d %s to paste in the Batch tab."):format(pieces, pieces == 1 and "piece" or "pieces"))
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
        if d.lists[d.active] then
            root:CreateButton("Update from a link...", function() BR.OpenImport(true) end)
            root:CreateButton("Copy my gear for wowsims", CopyGear)
            root:CreateButton("Copy the list for wowsims Batch", CopyBatch)
            root:CreateButton("Delete this list", AskDelete)
        end
    end)
end

-- What a new link changes in a list: how many pieces, and their slots' names. The two rings, and
-- the two trinkets, are compared as pairs: swapped, they change nothing.
local function Changes(old, new)
    local n, names, seen = 0, {}, {}
    local function Id(list, slot)
        local spec = list.items[slot]
        return spec and spec.id or 0
    end
    local function Note(slot)
        n = n + 1
        local name = SlotName(slot)
        if not seen[name] then seen[name] = true; names[#names + 1] = name end
    end
    for slot = 1, 17 do
        if slot == 11 or slot == 13 then
            local was = { [Id(old, slot)] = 1 }
            local other = Id(old, slot + 1)
            was[other] = (was[other] or 0) + 1
            for s = slot, slot + 1 do
                local id = Id(new, s)
                if (was[id] or 0) > 0 then was[id] = was[id] - 1 else Note(s) end
            end
        elseif slot ~= 12 and slot ~= 14 then
            if Id(old, slot) ~= Id(new, slot) then Note(slot) end
        end
    end
    return n, names
end

-- ---- import ----
local IMPORT_HELP = "wowsims.com/forever: Export > Link. Wowhead gear planner: the page's address."
local UPDATE_HELP = "wowsims Batch: Equip on a result, then Export > Link. Or a Wowhead gear planner link. Pieces changed by hand are replaced."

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
    title:SetPoint("RIGHT", box, "RIGHT", -20, 0)
    local help = Text(box, 11, FT.readable)
    help:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -8)
    help:SetPoint("RIGHT", box, "RIGHT", -20, 0)
    help:SetWordWrap(true)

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
        box:SetHeight(specRow:IsShown() and 310 or 276)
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
    local updating   -- the list a link updates; nil for a new one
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
        if updating then
            local n, names = Changes(updating, list)
            if n == 0 then
                text = text .. " · the same pieces"
            else
                text = text .. (" · %d %s: %s"):format(n, n == 1 and "changes" or "change", table.concat(names, ", "))
            end
        end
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
        local target = updating
        if target and d.lists[d.active] ~= target then target = nil end   -- deleted meanwhile
        if target then
            -- Everything the link says, its pieces first; the changes made by hand go.
            local n = Changes(target, decoded)
            target.items, target.class, target.race, target.spec = decoded.items, decoded.class, decoded.race, decoded.spec
            target.weights, target.source = decoded.weights, decoded.source
            target.link = link:GetText():gsub("%s", "")
            target.name = label
            target.imported = nil
            target.updated = time()
            Close()
            BR:Rebuild()
            ShowToast(n == 0 and "List updated: the same pieces."
                or ("List updated: %d %s changed."):format(n, n == 1 and "piece" or "pieces"))
            return
        end
        decoded.name = label
        decoded.link = link:GetText():gsub("%s", "")
        decoded.added = time()
        d.lists[#d.lists + 1] = decoded
        d.active = #d.lists
        Close()
        BR:Rebuild()
        local pieces = 0
        for slot = 1, 17 do if decoded.items[slot] then pieces = pieces + 1 end end
        ShowToast(("List imported: %d pieces, %d places."):format(pieces, route and #route or 0))
    end
    link:SetScript("OnTextChanged", Check)
    link:SetScript("OnEscapePressed", Close)
    link:SetScript("OnEnterPressed", Do)
    name:SetScript("OnTextChanged", function(_, user) if user then name.auto = false end end)
    name:SetScript("OnEscapePressed", Close)
    name:SetScript("OnEnterPressed", Do)
    ok:SetScript("OnClick", Do)
    cancel:SetScript("OnClick", Close)

    -- `list`: the list to update, or nil to import a new one.
    shade.Open = function(list)
        updating = list
        title:SetText(list and ("Update \"%s\""):format(list.name or "") or "Import a list")
        help:SetText(list and UPDATE_HELP or IMPORT_HELP)
        ok:SetText(list and "Update" or "Import")
        link:SetText("")
        name:SetText(list and list.name or "")
        name.auto = not list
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

-- ---- another item for a slot ----
-- An item link (shift-click an item in the bags, the chat or a journal while the box has the focus),
-- a Wowhead item address, or an ID.
local function ItemOfText(text)
    if type(text) ~= "string" then return nil end
    local id = text:match("|Hitem:(%d+)") or text:match("item[=:](%d+)") or text:match("^%s*(%d+)%s*$")
    return id and tonumber(id)
end
BR.ItemOfText = ItemOfText

local function BuildPickDialog()
    local shade = CreateFrame("Frame", nil, win)
    shade:SetAllPoints(win)
    shade:SetFrameLevel(win:GetFrameLevel() + 40)
    shade:EnableMouse(true)
    local dark = shade:CreateTexture(nil, "BACKGROUND")
    dark:SetAllPoints()
    dark:SetColorTexture(0, 0, 0, 0.55)
    shade:Hide()

    local box = CreateFrame("Frame", nil, shade)
    box:SetSize(440, 176)
    box:SetPoint("CENTER", win, "CENTER", 0, 20)
    Skin.PlumberBox(box)
    local fill = box:CreateTexture(nil, "BACKGROUND", nil, -1)
    fill:SetPoint("TOPLEFT", 6, -6)
    fill:SetPoint("BOTTOMRIGHT", -6, 6)
    fill:SetColorTexture(0.08, 0.06, 0.05, 0.96)

    local title = Text(box, 14, FT.gold)
    title:SetPoint("TOPLEFT", box, "TOPLEFT", 20, -18)
    title:SetPoint("RIGHT", box, "RIGHT", -20, 0)
    local help = Text(box, 11, FT.readable)
    help:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -8)
    help:SetPoint("RIGHT", box, "RIGHT", -20, 0)
    help:SetWordWrap(true)
    help:SetText("Shift-click an item, or type its ID or Wowhead link.")

    local edit = CreateFrame("EditBox", nil, box, "InputBoxTemplate")
    edit:SetSize(392, 22)
    edit:SetPoint("TOPLEFT", help, "BOTTOMLEFT", 6, -10)
    edit:SetAutoFocus(false)
    edit:SetMaxLetters(0)

    local result = Text(box, 11, FT.readable)
    result:SetPoint("TOPLEFT", edit, "BOTTOMLEFT", -6, -6)
    result:SetPoint("RIGHT", box, "RIGHT", -20, 0)
    result:SetWordWrap(true)

    local ok = CreateFrame("Button", nil, box, "UIPanelButtonTemplate")
    ok:SetSize(96, 22)
    ok:SetPoint("BOTTOMRIGHT", box, "BOTTOMRIGHT", -18, 16)
    ok:SetText("Choose")
    local cancel = CreateFrame("Button", nil, box, "UIPanelButtonTemplate")
    cancel:SetSize(96, 22)
    cancel:SetPoint("RIGHT", ok, "LEFT", -8, 0)
    cancel:SetText(CANCEL or "Cancel")

    local RED = { 0.9, 0.35, 0.3, 1 }
    local slot, chosen
    -- What the box holds: an item that goes in the slot, or why not.
    local function Check()
        chosen = nil
        ok:Disable()
        local text = edit:GetText()
        local id = ItemOfText(text)
        if not id then
            result:SetText(text:match("%S") and "Not an item." or "")
            Tint(result, RED)
            return
        end
        local _, _, _, equipLoc = C_Item.GetItemInfoInstant(id)
        if not equipLoc then
            result:SetText("No item has the ID " .. id .. ".")
            Tint(result, RED)
        elseif not Route.SlotFits(slot, equipLoc) then
            result:SetText(("%s does not go in %s."):format(ItemName(id), SlotName(slot)))
            Tint(result, RED)
        else
            chosen = id
            local line = ColoredName(id)
            if #Route.StopsOf(id, Context()) == 0 then
                line = line .. " · no source for this character"
            end
            result:SetText(line)
            Tint(result, FT.readable)
            ok:Enable()
        end
    end
    local function Close() shade:Hide(); edit:ClearFocus() end
    local function Do()
        local list = ActiveList()
        if not (chosen and list) then return end
        Close()
        SetPiece(list, slot, chosen)
    end
    edit:SetScript("OnTextChanged", Check)
    edit:SetScript("OnEscapePressed", Close)
    edit:SetScript("OnEnterPressed", Do)
    ok:SetScript("OnClick", Do)
    cancel:SetScript("OnClick", Close)

    -- A shift-clicked item goes to the chat's box when it is open; to this one when it has the focus.
    local function OnInsert(a, b)
        if not (shade:IsShown() and edit:HasFocus()) then return end
        local text = a
        if _issecretvalue(text) then return end
        if type(text) ~= "string" then
            text = b
            if _issecretvalue(text) or type(text) ~= "string" then return end
        end
        if ItemOfText(text) then edit:SetText(text) end
    end
    if ChatFrameUtil and ChatFrameUtil.InsertLink then hooksecurefunc(ChatFrameUtil, "InsertLink", OnInsert) end
    if ChatEdit_InsertLink then hooksecurefunc("ChatEdit_InsertLink", OnInsert) end

    shade.Check = Check
    shade.Open = function(s)
        slot = s
        local list = ActiveList()
        local current = list and list.items[s] and list.items[s].id
        title:SetText("Another item for " .. SlotName(s, current))
        edit:SetText("")
        result:SetText("")
        ok:Disable()
        shade:Show()
        edit:SetFocus()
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
    -- The list on Plumber's leather, laid as the settings window lays it (from 8 short of its side panel),
    -- so it reads the same; the gear column on the class's art.
    Skin.PlumberFrame(win, SIDE_W - 8, function() win:Hide() end)
    win.groundLeft = win:CreateTexture(nil, "BACKGROUND", nil, 1)
    win.groundLeft:SetPoint("TOPLEFT")
    win.groundLeft:SetSize(SIDE_W, H)
    local shade = win:CreateTexture(nil, "BACKGROUND", nil, 2)   -- the header's text over the art
    shade:SetPoint("TOPLEFT")
    shade:SetSize(SIDE_W, HEAD + 8 + DOLL.TOP)
    shade:SetColorTexture(1, 1, 1, 1)
    shade:SetGradient("VERTICAL", CreateColor(0, 0, 0, 0), CreateColor(0, 0, 0, 0.7))
    Skin.PlumberEdge(win, SIDE_W)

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
    pick:SetPoint("LEFT", win, "TOPLEFT", MAIN_X, -HEAD / 2)
    Skin.PlumberBox(pick)
    pick.icon = pick:CreateTexture(nil, "ARTWORK")
    pick.icon:SetSize(16, 16)
    pick.icon:SetPoint("LEFT", pick, "LEFT", 6, 0)
    pick.text = Text(pick, 12, FT.cream)
    pick.text:SetPoint("LEFT", pick.icon, "RIGHT", 6, 0)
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
    rule:SetPoint("TOPLEFT", win, "TOPLEFT", MAIN_X - 8, -(HEAD - 14))
    rule:SetPoint("TOPRIGHT", win, "TOPRIGHT", -(PAD - 8), -(HEAD - 14))

    -- the rail: the gear as the character sheet lays it out, the model in the middle
    rail = CreateFrame("Frame", nil, win)
    rail:SetPoint("TOPLEFT", win, "TOPLEFT", PAD, -(HEAD + 8))
    rail:SetPoint("BOTTOMLEFT", win, "BOTTOMLEFT", PAD, FOOT)
    rail:SetWidth(RAIL)
    local gear = Text(rail, 12, FT.heading)
    gear:SetPoint("TOPLEFT", rail, "TOPLEFT", 8, -6)
    gear:SetText("Gear")
    rail.count = Text(rail, 11, FT.readable)
    rail.count:SetPoint("TOPRIGHT", rail, "TOPRIGHT", -8, -7)
    -- The bar, as the settings' sliders: the game's minimal slider groove (17 high, its dark 9 rows from
    -- the 5th, bronze-rimmed, rounded ends), gold in the groove, the slider's bronze diamond where it ends.
    rail.track = CreateFrame("Frame", nil, rail)
    rail.track:SetPoint("TOPLEFT", rail, "TOPLEFT", 8, -19)
    rail.track:SetSize(DOLL.BAR, 17)
    local left = rail.track:CreateTexture(nil, "BACKGROUND")
    left:SetAtlas("Minimal_SliderBar_Left", true)
    left:SetPoint("LEFT")
    local right = rail.track:CreateTexture(nil, "BACKGROUND")
    right:SetAtlas("Minimal_SliderBar_Right", true)
    right:SetPoint("RIGHT")
    local middle = rail.track:CreateTexture(nil, "BACKGROUND")
    middle:SetAtlas("_Minimal_SliderBar_Middle", true)
    middle:SetPoint("TOPLEFT", left, "TOPRIGHT")
    middle:SetPoint("TOPRIGHT", right, "TOPLEFT")
    rail.fill = rail.track:CreateTexture(nil, "ARTWORK")
    rail.fill:SetPoint("TOPLEFT", rail.track, "TOPLEFT", DOLL.INSET, -5)
    rail.fill:SetHeight(7)
    rail.fill:SetColorTexture(1, 1, 1, 1)
    rail.fill:SetGradient("VERTICAL", CreateColor(0.62, 0.40, 0.06, 1), CreateColor(1, 0.84, 0.30, 1))
    rail.gloss = rail.track:CreateTexture(nil, "ARTWORK", nil, 1)
    rail.gloss:SetPoint("TOPLEFT", rail.fill, "TOPLEFT")
    rail.gloss:SetPoint("TOPRIGHT", rail.fill, "TOPRIGHT")
    rail.gloss:SetHeight(2)
    rail.gloss:SetColorTexture(1, 1, 1, 1)
    rail.gloss:SetGradient("VERTICAL", CreateColor(1, 1, 1, 0), CreateColor(1, 1, 1, 0.35))
    rail.knob = rail.track:CreateTexture(nil, "OVERLAY")
    rail.knob:SetAtlas("Minimal_SliderBar_Button", true)
    rail.ep = Text(rail, 11, FT.cream)
    rail.ep:SetPoint("TOPLEFT", rail, "TOPLEFT", 8, -40)
    rail.up = Text(rail, 11, FT.gold)
    rail.up:SetPoint("TOPRIGHT", rail, "TOPRIGHT", -8, -40)
    rail.up:SetJustifyH("RIGHT")

    local doll = CreateFrame("Frame", nil, rail)
    doll:SetPoint("TOPLEFT", rail, "TOPLEFT", 0, -DOLL.TOP)
    doll:SetSize(RAIL, DOLL.MODEL_H + 8 + DOLL.SIZE + 16)
    local model = CreateFrame("DressUpModel", nil, doll)
    model:SetPoint("TOPLEFT", doll, "TOPLEFT", 0, 0)
    model:SetSize(RAIL, DOLL.MODEL_H)
    if model.SetKeepModelOnHide then model:SetKeepModelOnHide(true) end
    model:EnableMouse(true)
    -- Dragged, it turns: OnUpdate only while the button is down.
    local function Turn(self)
        local x = GetCursorPosition()
        self:SetFacing((self:GetFacing() or 0) + (x - (self.turnFrom or x)) * 0.02)
        self.turnFrom = x
    end
    model:SetScript("OnMouseDown", function(self, button)
        if button ~= "LeftButton" then return end
        self.turnFrom = GetCursorPosition()
        self:SetScript("OnUpdate", SP.Perf.Wrap("BisRoute", "model turn", Turn))
    end)
    model:SetScript("OnMouseUp", function(self)
        self.turnFrom = nil
        self:SetScript("OnUpdate", nil)
    end)
    rail.model = model
    rail.views = {}
    local switch = CreateFrame("Frame", nil, model)
    switch:SetSize(100, 20)
    switch:SetPoint("BOTTOM", model, "BOTTOM", 0, 12)
    Skin.PlumberBox(switch)
    rail.switch = switch
    for i, v in ipairs({ { "bis", "BiS" }, { "now", "Now" } }) do
        -- Each half fills the box up to its 1 px rim; they meet in the middle.
        local outer, inner, x = "LEFT", "RIGHT", 1
        if i == 2 then outer, inner, x = "RIGHT", "LEFT", -1 end
        local b = CreateFrame("Button", nil, switch)
        b:SetSize(49, 18)
        b:SetPoint(outer, switch, outer, x, 0)
        -- The chosen half, lit from above; its outer corners stepped in a pixel, as the rim's are cut.
        b.bg = b:CreateTexture(nil, "ARTWORK")
        b.bg:SetPoint("TOP" .. outer, b, "TOP" .. outer, x, 0)
        b.bg:SetPoint("BOTTOM" .. inner, b, "BOTTOM" .. inner)
        b.cap = b:CreateTexture(nil, "ARTWORK")
        b.cap:SetPoint("TOP" .. outer, b, "TOP" .. outer, 0, -1)
        b.cap:SetPoint("BOTTOM" .. outer, b, "BOTTOM" .. outer, 0, 1)
        b.cap:SetWidth(1)
        for _, tex in ipairs({ b.bg, b.cap }) do
            tex:SetColorTexture(1, 1, 1, 1)
            tex:SetGradient("VERTICAL", CreateColor(0.20, 0.13, 0.04, 1), CreateColor(0.44, 0.30, 0.09, 1))
        end
        if i == 2 then   -- the line between the halves, their whole height
            local line = b:CreateTexture(nil, "OVERLAY")
            line:SetPoint("TOPLEFT")
            line:SetPoint("BOTTOMLEFT")
            line:SetWidth(1)
            line:SetColorTexture(0.42, 0.33, 0.21, 1)
        end
        local light = b:CreateTexture(nil, "HIGHLIGHT")
        light:SetAllPoints()
        light:SetColorTexture(1, 0.85, 0.5, 0.1)
        b.text = Text(b, 11)
        b.text:SetPoint("CENTER")
        b.text:SetText(v[2])
        b.view = v[1]
        b:SetScript("OnClick", function(self)
            dollView = self.view
            DOLL.ShowView()
            DOLL.Dress(ActiveList())
        end)
        rail.views[v[1]] = b
    end
    DOLL.ShowView()

    for slot = 1, 17 do
        local at = DOLL[slot]
        local r = CreateFrame("Button", nil, doll)
        r:SetSize(DOLL.SIZE, DOLL.SIZE)
        r:SetPoint("TOPLEFT", doll, "TOPLEFT", at[1], -at[2])
        r:SetFrameLevel(model:GetFrameLevel() + 2)
        r.side = at[3]
        -- Round, as the game's own round item buttons: the icon, its ground and the hover light cut by
        -- the portrait mask, inside the quality ring.
        local round = r:CreateMaskTexture()
        round:SetTexture("Interface\\CharacterFrame\\TempPortraitAlphaMask", "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
        round:SetPoint("TOPLEFT", r, "TOPLEFT", 1, -1)
        round:SetPoint("BOTTOMRIGHT", r, "BOTTOMRIGHT", -1, 1)
        local bg = r:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints()
        bg:SetColorTexture(0.04, 0.035, 0.03, 1)
        bg:AddMaskTexture(round)
        r.icon = r:CreateTexture(nil, "ARTWORK")
        r.icon:SetAllPoints()
        r.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        r.icon:AddMaskTexture(round)
        r.border = r:CreateTexture(nil, "OVERLAY")
        r.border:SetAtlas("auctionhouse-itemicon-border-white")
        r.border:SetSize(DOLL.RING, DOLL.RING)
        r.border:SetPoint("CENTER")
        local light = r:CreateTexture(nil, "HIGHLIGHT")
        light:SetAllPoints()
        light:SetTexture("Interface\\Buttons\\ButtonHilight-Square")
        light:SetBlendMode("ADD")
        light:AddMaskTexture(round)
        r.check = CheckTexture(r, 15)
        r.check:SetDrawLayer("OVERLAY", 2)
        r.check:SetPoint("CENTER", r, "TOPRIGHT", -3, -3)
        r.todo = Diamond(r, 12)
        r.todo:SetDrawLayer("OVERLAY", 2)
        r.todo:SetPoint("CENTER", r, "TOPRIGHT", -3, -3)
        r.gain = Text(r, 11, GREEN, "OVERLAY")
        if r.side == "l" then
            r.gain:SetPoint("LEFT", r, "RIGHT", 6, 0)
        elseif r.side == "r" then
            r.gain:SetPoint("RIGHT", r, "LEFT", -6, 0)
            r.gain:SetJustifyH("RIGHT")
        else
            r.gain:SetPoint("TOP", r, "BOTTOM", 0, -2)
            r.gain:SetJustifyH("CENTER")
        end
        r:SetScript("OnEnter", function(self)
            if not ActiveList() then return end
            GameTooltip:SetOwner(self, self.side == "r" and "ANCHOR_LEFT" or "ANCHOR_RIGHT")
            if self.itemID then
                GameTooltip:SetItemByID(self.itemID)
                ChangedLine(self.slotIndex)
                GainLine(self.slotIndex)
                AHLine(self.itemID)
                local stop = route and Route.StopOf(route, self.itemID)
                if stop then
                    GameTooltip:AddLine(" ")
                    GameTooltip:AddLine(StopTitle(stop) .. ": " .. SourceShort(stop, self.itemID),
                        FT.gold[1], FT.gold[2], FT.gold[3], true)
                    local chance = Chance.Line(stop, self.itemID)
                    if chance then GameTooltip:AddLine(chance, FT.readable[1], FT.readable[2], FT.readable[3], true) end
                end
            else
                GameTooltip:AddLine(SlotName(self.slotIndex), FT.cream[1], FT.cream[2], FT.cream[3])
                ChangedLine(self.slotIndex)
            end
            GameTooltip:Show()
        end)
        r:SetScript("OnLeave", function() GameTooltip:Hide() end)
        r:SetScript("OnClick", function(self)
            RowClick(self)
            if self.itemID and not IsShiftKeyDown() and not IsControlKeyDown() then ShowRowOf(self.itemID) end
        end)
        slotRows[slot] = r
    end

    -- the main column
    main = CreateFrame("Frame", nil, win)
    main:SetPoint("TOPLEFT", win, "TOPLEFT", MAIN_X, -(HEAD + 8))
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
    foot:SetPoint("BOTTOMLEFT", win, "BOTTOMLEFT", MAIN_X - 8, FOOT - 10)
    foot:SetPoint("BOTTOMRIGHT", win, "BOTTOMRIGHT", -(PAD - 8), FOOT - 10)
    local note = Text(win, 10, FT.heading)
    note:SetPoint("BOTTOMLEFT", win, "BOTTOMLEFT", MAIN_X, 14)
    note:SetText("Click a piece to change it. Shift-click: link in chat. Ctrl-click: Wowhead link.")
    toastText = Text(win, 11, GREEN)
    toastText:SetPoint("BOTTOMRIGHT", win, "BOTTOMRIGHT", -PAD - 10, 14)
    toastText:SetJustifyH("RIGHT")
    toastText:Hide()

    win:SetScript("OnShow", function()
        rail.model.dressed = nil
        DOLL.Ground(win.groundLeft)
        AskLockouts()
        Render()
    end)
    dialog = BuildDialog()
    pickDialog = BuildPickDialog()
end

-- `update`: the link updates the active list instead of making a new one.
function BR.OpenImport(update)
    if not win then BuildWindow() end
    if not win:IsShown() then win:Show() end
    pickDialog:Hide()
    dialog.Open(update and ActiveList() or nil)
end

-- "Another item...": a piece of your choice for `slot`.
function BR.AskItem(slot)
    if not win then BuildWindow() end
    if not win:IsShown() then win:Show() end
    dialog:Hide()
    pickDialog.Open(slot)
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
-- In a dungeon: its bosses
-- ============================================================
-- The bosses that drop a piece still to get, in the instance's order, ticked as they die. Its
-- place on the screen is kept in the profile; its X closes it for this instance.
local reminder
local REMIND_ROWS = 10
local RUN_HOURS = 4   -- a run's kills are forgotten past this long away from it

-- The instance you are in, as the data knows it: { name, map, zones }; nil outside one.
local function Here()
    local name, kind, _, _, _, _, _, mapID = GetInstanceInfo()
    if _issecretvalue(kind) or _issecretvalue(mapID) or _issecretvalue(name) then return nil end
    if (kind ~= "party" and kind ~= "raid") or type(mapID) ~= "number" then return nil end
    local zones = Route.ZonesOfMap(mapID)
    if #zones == 0 then
        -- The map the data has may be another: the instance's name says too.
        for zone in pairs(SP.BisRouteData.instances) do
            if ZoneName(zone) == name then zones[#zones + 1] = zone end
        end
        table.sort(zones)
    end
    return { name = name or "", map = mapID, zones = zones }
end

-- The kills of this run, when they are this instance's.
local function KilledHere(here)
    local run = CharData().run
    if type(run) == "table" and run.map == here.map and type(run.killed) == "table" then return run.killed end
    return {}
end

local function RowTitle(row)
    if row.kind == "boss" then return NpcName(row.npc) end
    if row.kind == "quest" then return "Quest: " .. QuestName(row.quest) end
    return row.name or "Trash"
end

local function SaveTrackerPos(frame)
    local point, _, rel, x, y = frame:GetPoint(1)
    if point then BR:GetDB().trackerPos = { point, rel or point, x or 0, y or 0 } end
end

local function BuildReminder()
    reminder = CreateFrame("Frame", "SP_BisRouteReminder", UIParent)
    reminder:SetSize(280, 60)
    local pos = BR:GetDB().trackerPos
    if type(pos) == "table" and type(pos[1]) == "string" then
        reminder:SetPoint(pos[1], UIParent, pos[2] or pos[1], pos[3] or 0, pos[4] or 0)
    else
        reminder:SetPoint("TOPRIGHT", UIParent, "TOPRIGHT", -24, -250)
    end
    reminder:SetFrameStrata("MEDIUM")
    reminder:SetClampedToScreen(true)
    reminder:EnableMouse(true)
    reminder:SetMovable(true)
    reminder:RegisterForDrag("LeftButton")
    reminder:SetScript("OnDragStart", function(s) s:StartMoving() end)
    reminder:SetScript("OnDragStop", function(s)
        s:StopMovingOrSizing()
        -- Kept in the profile, not in the game's layout cache: the place is the profile's.
        if s.SetUserPlaced then s:SetUserPlaced(false) end
        SaveTrackerPos(s)
    end)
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
        r.check = CheckTexture(r, 14)
        r.check:SetPoint("RIGHT", r, "RIGHT", -2, 0)
        r.name = Text(r, 12)
        r.name:SetPoint("TOPLEFT", r.icon, "TOPRIGHT", 7, 0)
        r.name:SetPoint("RIGHT", r, "RIGHT", -20, 0)
        r.sub = Text(r, 10, FT.readable)
        r.sub:SetPoint("BOTTOMLEFT", r.icon, "BOTTOMRIGHT", 7, 0)
        r.sub:SetPoint("RIGHT", r, "RIGHT", -20, 0)
        r:SetScript("OnEnter", function(self)
            local row = self.row
            if not row then return end
            local list = ActiveList()
            GameTooltip:SetOwner(self, "ANCHOR_LEFT")
            GameTooltip:AddLine(RowTitle(row), FT.gold[1], FT.gold[2], FT.gold[3])
            for _, id in ipairs(row.pieces) do
                local c = ItemColor(id)
                local pct = row.kind == "boss" and Route.Chance(id, row.npc)
                local right = (list and SlotName(SlotOf(list, id) or 1, id) or "") .. (pct and (" · " .. Chance.Exact(pct)) or "")
                GameTooltip:AddDoubleLine(ItemName(id), right, c[1], c[2], c[3], FT.readable[1], FT.readable[2], FT.readable[3])
            end
            if row.kind == "boss" and not row.order then
                GameTooltip:AddLine("Not ticked automatically", GREY[1], GREY[2], GREY[3])
            elseif row.kind == "trash" then
                GameTooltip:AddLine("Trash drop", GREY[1], GREY[2], GREY[3])
            elseif row.dead then
                GameTooltip:AddLine("Killed", GREEN[1], GREEN[2], GREEN[3])
            end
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
    local here = Here()
    local list = ActiveList()
    if not (db.remind and list and here) then
        if reminder then reminder:Hide(); reminder.dismissed = nil end
        return
    end
    local rows = Route.BossesIn(list, here.zones, Context())
    if #rows == 0 then
        if reminder then reminder:Hide() end
        return
    end
    if not reminder then BuildReminder() end
    if reminder.dismissed == here.map then return end
    reminder.mapID = here.map
    local killed = KilledHere(here)
    local left, nextRow = 0, nil
    for _, row in ipairs(rows) do
        row.dead = row.kind == "boss" and killed[row.npc] and true or false
        if row.kind == "boss" and not row.dead then
            left = left + 1
            nextRow = nextRow or row
        end
    end
    if left > 0 then
        reminder.title:SetText(("%s · %d %s to kill"):format(here.name, left, left == 1 and "boss" or "bosses"))
    else
        reminder.title:SetText(here.name .. " · done here")
    end
    for i, r in ipairs(reminder.rows) do
        local row = rows[i]
        r.row = row
        if row then
            r.icon:SetTexture(C_Item.GetItemIconByID(row.pieces[1]) or 134400)
            r.name:SetText(RowTitle(row))
            Tint(r.name, row == nextRow and FT.gold or FT.cream)
            local names = {}
            for k, id in ipairs(row.pieces) do
                local pct = row.kind == "boss" and Route.Chance(id, row.npc)
                names[k] = ColoredName(id) .. (pct and (" |cff8d8577" .. Chance.Short(pct) .. "|r") or "")
            end
            r.sub:SetText(table.concat(names, ", "))
            r.check:SetShown(row.dead)
            r:SetAlpha(row.dead and 0.5 or 1)
            r:Show()
        else
            r:Hide()
        end
    end
    reminder:SetHeight(38 + min(#rows, REMIND_ROWS) * 31)
    reminder:Show()
end

-- ============================================================
-- When it drops
-- ============================================================
local banner
local recent = {}   -- [itemID] = when it was announced: the loot window fires twice

-- It slides in and fades out; a BiS piece and a finished list get the loot toast's glow and its
-- sweep of light. Driven by OnUpdate only while something moves.
local BANNER_Y, SLIDE, FADE, SWEEP = -150, 0.25, 0.4, 0.8
local function Animate(self, elapsed)
    local t = self.t + elapsed
    self.t = t
    local alpha = min(1, t / SLIDE)
    self:SetPoint("TOP", UIParent, "TOP", 0, BANNER_Y + 12 * (1 - alpha))
    local moving = t < SLIDE
    if self.shining then
        local at = (t - 0.1) / SWEEP
        if at >= 0 and at <= 1 then
            self.shine:SetAlpha(math.sin(at * math.pi))
            self.shine:SetPoint("CENTER", self, "LEFT", at * self:GetWidth(), 0)
        else
            self.shine:SetAlpha(0)
        end
        self.glow:SetAlpha(t < 0.3 and t / 0.3 or max(0, 1 - (t - 0.3) / 1.2))
        moving = moving or t < 1.5
    end
    if self.outAt then
        local gone = (t - self.outAt) / FADE
        if gone >= 1 then self:Hide(); return end
        alpha = min(alpha, 1 - gone)
        moving = true
    end
    self:SetAlpha(alpha)
    if not moving then self:SetScript("OnUpdate", nil) end
end

local function BuildBanner()
    banner = CreateFrame("Button", "SP_BisRouteBanner", UIParent)
    banner:SetSize(340, 64)
    banner:SetPoint("TOP", UIParent, "TOP", 0, BANNER_Y)
    banner:SetFrameStrata("HIGH")
    banner.glow = banner:CreateTexture(nil, "BACKGROUND", nil, -2)
    banner.glow:SetAtlas("loottoast-glow")
    banner.glow:SetBlendMode("ADD")
    banner.glow:SetPoint("TOPLEFT", banner, "TOPLEFT", -24, 16)
    banner.glow:SetPoint("BOTTOMRIGHT", banner, "BOTTOMRIGHT", 24, -16)
    banner.glow:SetAlpha(0)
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
    banner.shine = banner:CreateTexture(nil, "OVERLAY")
    banner.shine:SetTexture("Interface\\LootFrame\\LootToast")
    banner.shine:SetTexCoord(0.5635, 0.7305, 0.5742, 0.8672)
    banner.shine:SetBlendMode("ADD")
    banner.shine:SetSize(90, 56)
    banner.shine:SetAlpha(0)
    banner.t = 0
    banner:SetScript("OnHide", function(self) self:SetScript("OnUpdate", nil) end)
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

-- The banner, filled: an icon, a small head, a name, a line under it. It fades out after `hold`
-- seconds; `shine`: the loot toast's glow and sweep.
local function Present(icon, head, headColor, name, nameColor, sub, sound, hold, shine)
    if not banner then BuildBanner() end
    banner.icon:SetTexture(icon)
    banner.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    banner.head:SetText(head)
    Tint(banner.head, headColor)
    banner.name:SetText(name)
    Tint(banner.name, nameColor)
    banner.sub:SetText(sub)
    banner.t, banner.outAt, banner.shining = 0, nil, shine and true or false
    banner.glow:SetAlpha(0)
    banner.shine:SetAlpha(0)
    banner:SetAlpha(0)
    banner:Show()
    banner:SetScript("OnUpdate", SP.Perf.Wrap("BisRoute", "banner OnUpdate", Animate))
    -- Two banners can be shown in the same frame and share the same GetTime().
    banner.shown = (banner.shown or 0) + 1
    local shown = banner.shown
    C_Timer.After(hold, function()
        if banner.shown == shown and banner:IsShown() then
            banner.outAt = banner.t
            banner:SetScript("OnUpdate", SP.Perf.Wrap("BisRoute", "banner OnUpdate", Animate))
        end
    end)
    if sound then PlaySound(sound, "Master") end
end

local function ShowBanner(itemID, head, headColor, sub, sound, shine)
    Present(C_Item.GetItemIconByID(itemID) or 134400, head, headColor, ItemName(itemID), ItemColor(itemID), sub,
        BR:GetDB().alertSound and sound, 10, shine)
    banner.itemID, banner.realsAt = itemID, nil
end

-- ---- a piece that did not drop ----
-- A boss killed notes its pieces; its loot window says whether one is in it. None: a small toast
-- under the banner's place, the piece's icon greying as a red cross lands on it. One is: the
-- banner has it already. The loot's source (GetLootSourceInfo) tells the boss's window from a
-- trash mob's; when the game does not say, the first window opened after the kill is the boss's.
local NoDrop = { Y = BANNER_Y - 72, WAIT = 300, IN = 0.2, STAMP = 0.15, SHAKE = 0.3, HOLD = 3 }

function NoDrop.Build()
    local f = CreateFrame("Button", "SP_BisRouteNoDrop", UIParent)
    f:SetSize(250, 40)
    f:SetPoint("TOP", UIParent, "TOP", 0, NoDrop.Y)
    f:SetFrameStrata("HIGH")
    Skin.PlumberBox(f)
    local fill = f:CreateTexture(nil, "BACKGROUND", nil, -1)
    fill:SetPoint("TOPLEFT", 4, -4)
    fill:SetPoint("BOTTOMRIGHT", -4, 4)
    fill:SetColorTexture(0.08, 0.06, 0.05, 0.94)
    f.icon = f:CreateTexture(nil, "ARTWORK")
    f.icon:SetSize(26, 26)
    f.icon:SetPoint("LEFT", f, "LEFT", 10, 0)
    f.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    f.cross = f:CreateTexture(nil, "OVERLAY")
    f.cross:SetAtlas("common-icon-redx")
    f.cross:SetPoint("CENTER", f.icon, "CENTER")
    f.head = Text(f, 10, GREY)
    f.head:SetPoint("TOPLEFT", f, "TOPLEFT", 44, -7)
    f.head:SetText("Not dropped")
    f.name = Text(f, 12)
    f.name:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 44, 7)
    f.name:SetPoint("RIGHT", f, "RIGHT", -10, 0)
    f:SetScript("OnHide", function(self) self:SetScript("OnUpdate", nil) end)
    f:SetScript("OnClick", function(self) self:Hide() end)
    f:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        GameTooltip:SetItemByID(self.itemID)
        GameTooltip:Show()
    end)
    f:SetScript("OnLeave", function() GameTooltip:Hide() end)
    f:Hide()
    NoDrop.frame = f
    return f
end

function NoDrop.Run(f)
    f:SetScript("OnUpdate", SP.Perf.Wrap("BisRoute", "no drop OnUpdate", NoDrop.Animate))
end

-- In, sliding down; the cross stamped on (large to its size) and the icon greying under it; a
-- shake, the "no"; still until HOLD, then out. OnUpdate only while something moves.
function NoDrop.Animate(self, elapsed)
    local t = self.t + elapsed
    self.t = t
    local landed = NoDrop.IN + NoDrop.STAMP
    if t >= NoDrop.HOLD + FADE then self:Hide(); return end
    local alpha = min(1, t / NoDrop.IN)
    if t > NoDrop.HOLD then alpha = 1 - (t - NoDrop.HOLD) / FADE end
    self:SetAlpha(alpha)
    self:SetPoint("TOP", UIParent, "TOP", 0, NoDrop.Y + 8 * (1 - min(1, t / NoDrop.IN)))
    local s = max(0, min(1, (t - NoDrop.IN) / NoDrop.STAMP))
    local size = 22 + 18 * (1 - s)
    self.cross:SetSize(size, size)
    self.cross:SetAlpha(s)
    self.icon:SetDesaturated(s > 0)
    self.icon:SetVertexColor(1 - 0.4 * s, 1 - 0.4 * s, 1 - 0.4 * s)
    local k = (t - landed) / NoDrop.SHAKE
    local dx = (k > 0 and k < 1) and 3 * math.sin(k * math.pi * 6) * (1 - k) or 0
    self.icon:SetPoint("LEFT", self, "LEFT", 10 + dx, 0)
    if t >= landed + NoDrop.SHAKE and t < NoDrop.HOLD then
        self:SetScript("OnUpdate", nil)
        local shown = self.shown
        C_Timer.After(NoDrop.HOLD - t, function()
            if self.shown == shown and self:IsShown() then
                self.t = NoDrop.HOLD
                NoDrop.Run(self)
            end
        end)
    end
end

function NoDrop.Show(pieces)
    local f = NoDrop.frame or NoDrop.Build()
    local names = {}
    for i, id in ipairs(pieces) do names[i] = ColoredName(id) end
    f.itemID = pieces[1]
    f.icon:SetTexture(C_Item.GetItemIconByID(pieces[1]) or 134400)
    f.name:SetText(table.concat(names, ", "))
    f.shown = (f.shown or 0) + 1
    f.t = 0
    f:SetAlpha(0)
    f:Show()
    NoDrop.Animate(f, 0)
    NoDrop.Run(f)
end

-- A kill: `npcs` the bosses dead (a set), `pieces` what they drop for the list. Any kill forgets
-- the one before: a window opened after it is no longer the other boss's.
function NoDrop.Expect(npcs, pieces)
    NoDrop.wait = #pieces > 0 and { npcs = npcs, pieces = pieces, at = GetTime() } or nil
end

-- The open loot's sources, as a set of NPC IDs; nil when the game does not say.
function NoDrop.Sources()
    if not GetLootSourceInfo then return nil end
    local out, any = {}, false
    for slot = 1, GetNumLootItems() do
        local info = { GetLootSourceInfo(slot) }
        for i = 1, #info, 2 do
            local guid = info[i]
            if not _issecretvalue(guid) and type(guid) == "string" then
                SP:Debug("bisroute", "loot source", slot, guid)
                local npc = guid:match("^%a+%-[^%-]*%-[^%-]*%-[^%-]*%-[^%-]*%-(%d+)")
                if npc then out[tonumber(npc)] = true; any = true end
            end
        end
    end
    return any and out or nil
end

-- A loot window opened, `ids` what it holds (`unread`: a slot it could not read).
function NoDrop.Check(ids, unread)
    local wait = NoDrop.wait
    if not wait then return end
    if GetTime() - wait.at > NoDrop.WAIT then NoDrop.wait = nil; return end
    local sources = NoDrop.Sources()
    if sources then
        local boss = false
        for npc in pairs(sources) do boss = boss or wait.npcs[npc] == true end
        if not boss then return end
    end
    NoDrop.wait = nil
    if unread then return end
    local here = {}
    for _, id in ipairs(ids) do here[id] = true end
    for _, id in ipairs(wait.pieces) do
        if here[id] then return end
    end
    NoDrop.Show(wait.pieces)
end

-- A roll for one of its pieces: it dropped.
function NoDrop.Rolled(id)
    local wait = NoDrop.wait
    if not wait then return end
    for _, piece in ipairs(wait.pieces) do
        if piece == id then NoDrop.wait = nil; return end
    end
end

-- ---- the list complete ----
-- Seen as it happens: the pieces missing go from some to none while you play, never at login nor
-- when the list itself changes (those only set where it stands).
local missingBefore = setmetatable({}, { __mode = "k" })   -- [list] = pieces it missed at the last look

local function Missing(list)
    local n, total = 0, 0
    for slot = 1, 17 do
        local p = list.items[slot]
        if p then
            total = total + 1
            if not Owned(p.id) then n = n + 1 end
        end
    end
    return n, total
end

local function ShowComplete(list)
    local _, total = Missing(list)
    Present(134400, "List complete", FT.gold, list.name or "List", ClassColor(list),
        ("%d / %d"):format(total, total),
        BR:GetDB().alertSound and SOUNDKIT and (SOUNDKIT.UI_EPICLOOT_TOAST or SOUNDKIT.RAID_WARNING), 10, true)
    ListIcon(list, banner.icon)
    banner.itemID, banner.realsAt = nil, nil
end

-- `quiet`: only where the list stands now, no banner.
local function CheckComplete(quiet)
    local list = ActiveList()
    if not list then return end
    local now = Missing(list)
    local before = missingBefore[list]
    missingBefore[list] = now
    if now > 0 then list.completedAt = nil; return end
    if not quiet and before and before > 0 then
        list.completedAt = time()
        if BR:GetDB().alert then ShowComplete(list) end
    end
end

BR.CheckComplete = CheckComplete

-- /spack bis banner: the banners one after the other, the no-drop toast last, to see them without waiting for a drop.
function BR.ShowBanners()
    local list = active and ActiveList()
    if not list then
        print("SuspicionsPack: BiS Route needs to be on, with a list.")
        return
    end
    local slot, id
    for s = 1, 17 do
        if list.items[s] then slot, id = s, list.items[s].id; break end
    end
    if not id then return end
    local preview = generation
    ShowBanner(id, "BiS in the loot", FT.gold, SlotName(slot, id) .. " · " .. ListLabel(list), nil, true)
    C_Timer.After(4, function()
        if generation == preview then ShowBanner(id, "Good alternative", GREEN, SlotName(slot, id)) end
    end)
    C_Timer.After(8, function() if generation == preview then ShowComplete(list) end end)
    C_Timer.After(12, function() if generation == preview then NoDrop.Show({ id }) end end)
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
            SOUNDKIT and SOUNDKIT.RAID_WARNING, true)
    else
        local alt = bestInfo
        ShowBanner(bestID, "Good alternative", GREEN,
            ("%s · +%d EP"):format(SlotName(alt.slot, bestID), Route.Round(alt.ep - alt.worn)),
            SOUNDKIT and SOUNDKIT.TELL_MESSAGE)
    end
end

local function ItemIDOf(link)
    if not link or _issecretvalue(link) then return nil end
    local id = C_Item.GetItemInfoInstant(link)
    return id
end

function BR:OnLootReady()
    local ids, unread = {}, false
    for slot = 1, GetNumLootItems() do
        local link = GetLootSlotLink(slot)
        local id = ItemIDOf(link)
        if id then ids[#ids + 1] = id elseif _issecretvalue(link) then unread = true end
    end
    Announce(ids)
    NoDrop.Check(ids, unread)
end

function BR:OnLootRoll(_, rollID)
    if not GetLootRollItemLink or not rollID or _issecretvalue(rollID) then return end
    local id = ItemIDOf(GetLootRollItemLink(rollID))
    if id then
        Announce({ id })
        NoDrop.Rolled(id)
    end
end

-- ============================================================
-- A boss dies
-- ============================================================
-- Its bosses ticked in the tracker, for this run (char.bisRoute.run = { map, name, killed = { [npc]
-- = true }, seen }); the pieces it drops for the list noted, for its loot window to say whether one
-- came (NoDrop). The day's real due: the reals banner, gone once a real comes in, once a day per
-- boss and per character, none at the cap.
-- ENCOUNTER_END and BOSS_KILL both tell a kill; BOSS_KILL is heard a second later, so that
-- ENCOUNTER_END, which names the bosses engaged, comes first. The first heard counts.
local REAL = 3469

local function NextDailyReset()
    local dt = C_DateAndTime
    local left = dt and dt.GetSecondsUntilDailyReset and dt.GetSecondsUntilDailyReset()
    if (_issecretvalue(left) or left == nil) and GetQuestResetTime then left = GetQuestResetTime() end
    if _issecretvalue(left) or left == nil or left <= 0 then left = 86400 end
    return time() + left
end

-- Whether this kill gives the day's reals: the boss gives some, its first kill today, the wallet
-- under the cap. Counted as given when it says yes, or when only the cap stops it.
local function RealDue(encounterID, mapID)
    if not BR:GetDB().reals or Route.RealsOf(encounterID, mapID) == 0 then return false end
    local d = CharData()
    if type(d.reals) ~= "table" then d.reals = {} end
    local now = time()
    for id, resetAt in pairs(d.reals) do
        if resetAt <= now then d.reals[id] = nil end
    end
    if d.reals[encounterID] then return false end
    d.reals[encounterID] = NextDailyReset()
    local cap = CurrencyInfo(REAL).cap
    return not (cap > 0 and Wallet(REAL) >= cap)
end

-- The NPCs an encounter's death kills: the data's for it. When it has several (Ring of Law brings
-- one of seven), the game's list of the bosses engaged says which, when it can be read. None in
-- the data: the creatures the game names.
local function KilledNpcs(encounterID, units)
    local mapped = Route.NpcsOfEncounter(encounterID)
    if #mapped == 1 then return mapped end
    local engaged, any = {}, false
    if not _issecretvalue(units) and type(units) == "table" then
        for _, unit in ipairs(units) do
            if not _issecretvalue(unit) and type(unit) == "table" then
                local id = unit.creatureID
                if not _issecretvalue(id) and type(id) == "number" then engaged[id] = true; any = true end
            end
        end
    end
    if not any then return mapped end
    local out = {}
    for _, npc in ipairs(mapped) do
        if engaged[npc] then out[#out + 1] = npc end
    end
    if #out > 0 then return out end
    if #mapped > 0 then return mapped end
    for id in pairs(engaged) do out[#out + 1] = id end
    table.sort(out)
    return out
end

local heardAt = {}   -- [encounterID] = GetTime() of its kill

local function Killed(encounterID, encounterName, units, originMap)
    local now = GetTime()
    if heardAt[encounterID] and now - heardAt[encounterID] < 10 then return end
    local here = Here()
    if not here or (originMap and originMap ~= here.map) then return end
    heardAt[encounterID] = now
    local npcs = KilledNpcs(encounterID, units)

    -- The run: another instance's, or one left too long ago, is over.
    local d = CharData()
    local run = d.run
    if type(run) ~= "table" or run.map ~= here.map or type(run.killed) ~= "table" then
        run = { map = here.map, name = here.name, killed = {} }
        d.run = run
    end
    run.seen = time()
    for _, npc in ipairs(npcs) do run.killed[npc] = true end

    -- What they drop for the list.
    local loot, dead = {}, {}
    for _, npc in ipairs(npcs) do dead[npc] = true end
    local list = ActiveList()
    if list then
        for _, row in ipairs(Route.BossesIn(list, here.zones, Context())) do
            if row.kind == "boss" and dead[row.npc] then
                for _, id in ipairs(row.pieces) do loot[#loot + 1] = id end
            end
        end
    end

    local db = BR:GetDB()
    local due = RealDue(encounterID, here.map)
    local name = not _issecretvalue(encounterName) and type(encounterName) == "string" and encounterName or ""
    NoDrop.Expect(dead, db.alert and loot or {})
    if due then
        local cur, have = CurrencyInfo(REAL), Wallet(REAL)
        Present(cur.icon, "Loot the boss", FT.gold, name, FT.cream, ("%s · %d / %d"):format(cur.name, have, cur.cap),
            db.realsSound and SOUNDKIT and SOUNDKIT.TELL_MESSAGE, 60)
        banner.itemID, banner.realsAt = nil, have
    end
    BR.UpdateReminder()
end

function BR:OnBossKill(event, encounterID, encounterName, _, _, success, units)
    SP:Debug("bisroute", event, encounterID, encounterName, success)
    if _issecretvalue(encounterID) or type(encounterID) ~= "number" then return end
    if event == "ENCOUNTER_END" then
        if _issecretvalue(success) or (success ~= 1 and success ~= true) then return end
        Killed(encounterID, encounterName, units)
    else
        local originMap = select(8, GetInstanceInfo())
        if _issecretvalue(originMap) or type(originMap) ~= "number" then return end
        local pending = generation
        C_Timer.After(1, function()
            if generation == pending then Killed(encounterID, encounterName, nil, originMap) end
        end)
    end
end

-- "%s has been reset.", in the client's language, as a pattern that catches the instance's name;
-- false when the client's text has no plain %s.
local resetPattern
local function ResetPattern()
    if resetPattern == nil then
        local text = INSTANCE_RESET_SUCCESS
        resetPattern = false
        if type(text) == "string" and text:find("%s", 1, true) then
            local escaped = text:gsub("[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%0")
            resetPattern = "^" .. escaped:gsub("%%%%s", "(.+)", 1) .. "$"
        end
    end
    return resetPattern
end

-- The game says an instance was reset: its run's kills go.
function BR:OnSystemMessage(_, text)
    if _issecretvalue(text) or type(text) ~= "string" then return end
    local pattern = ResetPattern()
    local name = pattern and text:match(pattern)
    if not name then return end
    local d = CharData()
    if type(d.run) == "table" and (not d.run.name or d.run.name == name) then
        d.run = nil
        BR.UpdateReminder()
    end
end

-- ============================================================
-- The item tooltip
-- ============================================================
-- The list's lines for an item, in any tooltip with AddLine (DialogueUI's too, from Marks.lua):
-- true when it added some.
local function ItemLines(tooltip, itemID)
    local list = ActiveList()
    if not list then return false end
    local label = list.spec and SP.BisRouteData.specs[list.spec]
    label = (label and label.name ~= "" and label.name) or ClassName(list.class)
    local slot = SlotOf(list, itemID)
    if slot then
        if Owned(itemID) then
            tooltip:AddLine(("BiS · %s · yours"):format(label), FT.gold[1], FT.gold[2], FT.gold[3])
        else
            tooltip:AddLine(("BiS · %s"):format(label), FT.gold[1], FT.gold[2], FT.gold[3])
            local stop = route and Route.StopOf(route, itemID)
            if stop then
                tooltip:AddLine(StopTitle(stop) .. ", " .. SourceShort(stop, itemID), FT.cream[1], FT.cream[2], FT.cream[3], true)
                local chance = Chance.Line(stop, itemID)
                if chance then tooltip:AddLine(chance, FT.readable[1], FT.readable[2], FT.readable[3], true) end
            end
        end
        return true
    end
    if BR:GetDB().alternatives then
        local alt = Route.Alternative(list, itemID, Context())
        if alt then
            tooltip:AddLine(("Alternative · %s · %d EP"):format(SlotName(alt.slot, itemID), Route.Round(alt.ep)),
                GREEN[1], GREEN[2], GREEN[3])
            tooltip:AddLine(("+%d EP · BiS: %s"):format(Route.Round(alt.ep - alt.worn), ItemName(alt.bis)),
                FT.readable[1], FT.readable[2], FT.readable[3], true)
            return true
        end
    end
    return false
end

local function OnItemTooltip(tooltip, data)
    if not active or (tooltip ~= GameTooltip and tooltip ~= ItemRefTooltip) then return end
    local db = BR:GetDB()
    if not (db and db.tooltip) then return end
    local itemID = data and data.id
    if not itemID or _issecretvalue(itemID) then return end
    ItemLines(tooltip, itemID)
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
    -- A price the route did not count: the vendor's place is worked out again (its pieces'
    -- order, what they cost), here, where the player stands at that vendor.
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
    CheckComplete()
    if win and win:IsShown() then Render() end
    if reminder and reminder:IsShown() then BR.UpdateReminder() end
end

function BR:OnWallet()
    if banner and banner:IsShown() and banner.realsAt and Wallet(REAL) > banner.realsAt then banner:Hide() end
    if win and win:IsShown() then Render() end
end

function BR:OnZone()
    wipe(npcSecret)
    AskLockouts()
    local here = Here()
    local d = CharData()
    if here and type(d.run) == "table" then
        -- Another instance, or this one left too long ago: the run's kills go.
        if d.run.map ~= here.map or time() - (d.run.seen or 0) > RUN_HOURS * 3600 then
            d.run = nil
        else
            d.run.seen = time()
        end
    end
    local list = ActiveList()
    if not here and list then LearnBossNames(list) end
    BR.UpdateReminder()
end

function BR:OnDataLoaded()
    Later()
    PieceMenuNamed()
    if pickDialog and pickDialog:IsShown() then pickDialog.Check() end
end

-- What Marks.lua reads: the list and the character as this window sees them, and its look.
BR.Shared = {
    ActiveList = ActiveList, SlotOf = SlotOf, Owned = Owned, Context = Context, Wallet = Wallet,
    Money = Money, CurrencyInfo = CurrencyInfo, CoinIcon = CoinIcon, ItemName = ItemName,
    ItemLines = ItemLines, CheckTexture = CheckTexture, Diamond = Diamond, Font = Font, INV_SLOT = INV_SLOT,
}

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
    self:RegisterEvent("CHAT_MSG_SYSTEM", "OnSystemMessage")
    self:RegisterEvent("MERCHANT_SHOW", "OnMerchant")
    self:RegisterEvent("MERCHANT_UPDATE", "OnMerchant")
    self:RegisterEvent("ITEM_DATA_LOAD_RESULT", "OnDataLoaded")
    self:RegisterEvent("UPDATE_INSTANCE_INFO", "OnLockouts")
    self:RegisterEvent("QUEST_DATA_LOAD_RESULT", "OnDataLoaded")
    HookTooltip()
    if BR.Marks then BR.Marks.Activate() end
    -- Runs again on every settings change: the route only when it has none yet.
    if not route or routeFor ~= ActiveList() then BR:Rebuild() else BR.UpdateReminder() end
end

function BR:Deactivate()
    active = false
    generation = generation + 1
    NoDrop.wait = nil
    if NoDrop.frame then NoDrop.frame:Hide() end
    if BR.Marks then BR.Marks.Deactivate() end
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
        print(("  %s (%s), %d places"):format(list.name or "?", ListLabel(list), route and #route or 0))
    end
    local name, kind, _, _, _, _, _, mapID = GetInstanceInfo()
    print(("  here: %s, %s, map %s"):format(tostring(name), tostring(kind), tostring(mapID)))
    local run = d.run
    if type(run) == "table" then
        local dead = 0
        for _ in pairs(type(run.killed) == "table" and run.killed or {}) do dead = dead + 1 end
        print(("  this run: %s (map %s), %d bosses killed"):format(tostring(run.name), tostring(run.map), dead))
    end
    local killed = 0
    for _, resetAt in pairs(type(d.reals) == "table" and d.reals or {}) do
        if resetAt > time() then killed = killed + 1 end
    end
    print(("  reals: %d / %d, %d bosses killed for one today, %s"):format(Wallet(REAL), CurrencyInfo(REAL).cap,
        killed, not _issecretvalue(mapID) and Route.DropsReals(mapID) and "some bosses here give them" or "none here"))
    local learned, shipped = 0, 0
    for _ in pairs(Prices()) do learned = learned + 1 end
    for _ in pairs(SP.BisRouteData.prices) do shipped = shipped + 1 end
    print(("  vendor prices: %d read in game, %d shipped"):format(learned, shipped))
    -- Baron Rivendare: the client's name when its creature cache answers, else wowsims' English.
    local npc = 10440
    local name = NpcName(npc)
    print(("  a boss's name: %s (%s)"):format(name, npcNames[npc] and "from the client" or "from wowsims"))
end
