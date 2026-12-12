-- SuspicionsPack — DrinkReminder (WoW: Forever only, see the .toc gate)
--
-- In a rest area (an inn, a city), on a class ticked in the options, shows BUY
-- DRINKS while you carry fewer drinks of your level than the threshold. It goes
-- once you have bought enough, leave the rest area or enter combat.
--
-- Outside a rest area it listens for entering one and for combat: the bags are
-- listened to while resting only.

local SP = SuspicionsPack

local DR = SP:NewSPModule("DrinkReminder", "drinkReminder")
SP.DrinkReminder = DR

-- The water innkeepers and vendors sell, one per level bracket: Refreshing
-- Spring Water, Ice Cold Milk, Melon Juice, Sweet Nectar, Moonberry Juice,
-- Morning Glory Dew. A drink counts when it restores at least as much as the
-- best of these you can drink, so last bracket's water asks for the new one.
local VENDOR_WATER = { 159, 1179, 1205, 1708, 1645, 8766 }
DR.VENDOR_WATER = VENDOR_WATER

local _issecretvalue = issecretvalue or function() return false end

-- A number, or nil for one that cannot be inspected.
local function Plain(v)
    if _issecretvalue(v) or type(v) ~= "number" then return nil end
    return v
end

-- ============================================================
-- What the player is, where, and what they carry
-- ============================================================

local function ClassWanted(db)
    local _, token = UnitClass("player")
    if _issecretvalue(token) or token == nil then return false end
    return db.classes ~= nil and db.classes[token] == true
end

-- An inn or a city: where innkeepers and vendors sell water.
local function Resting()
    local rest = IsResting()
    if _issecretvalue(rest) then return false end
    return rest == true
end

-- How many drinks of your level you carry, or nil when the client will not say,
-- then the vendor's water mana they are measured against. `seen`, when given, gets
-- every drink stack in the bags: seen[itemID] = { n = count, counts = true/false }.
function DR.CountDrinks(seen)
    local data    = SP.ConsumableData
    local level   = Plain(UnitLevel("player"))
    local maxMana = Plain(UnitPowerMax("player", 0))
    if not data or not level or not maxMana then return nil end

    local vendor = 0
    for _, id in ipairs(VENDOR_WATER) do
        local e = data[id]
        if e and e.level <= level and e.mana > vendor then vendor = e.mana end
    end

    local count = 0
    for bag = 0, NUM_TOTAL_EQUIPPED_BAG_SLOTS do
        for slot = 1, C_Container.GetContainerNumSlots(bag) do
            local id = C_Container.GetContainerItemID(bag, slot)
            -- Guard before the truthiness test: `id and` already branches on the value.
            local e = not _issecretvalue(id) and id and data[id]
            if e and (e.kind == "drink" or e.kind == "both") then
                local counts = e.level <= level
                    and (e.mana or 0) + maxMana * (e.manaPct or 0) / 100 >= vendor
                if counts or seen then
                    local info = C_Container.GetContainerItemInfo(bag, slot)
                    if _issecretvalue(info) or info == nil then return nil end
                    local n = Plain(info.stackCount)
                    if not n then return nil end
                    if counts then count = count + n end
                    if seen then seen[id] = { n = (seen[id] and seen[id].n or 0) + n, counts = counts } end
                end
            end
        end
    end
    return count, vendor
end

-- ============================================================
-- The warning
-- ============================================================

function DR:CreateWarningFrame()
    if self.frame then return end
    local db = self:GetDB()
    if not db then return end

    local f, txt = SP.CreateAlertFrame("SP_DrinkReminder", db, {
        defaultY     = -140,
        defaultSize  = 20,
        defaultColor = { 0.4, 0.75, 1, 1 },
        text         = db.warningText or "BUY DRINKS",
        pulse        = { from = 1, to = 0.25, duration = 0.6 },
    })
    self.frame = f
    self.text  = txt
end

function DR:ApplySettings()
    if not self.frame then return end
    local db = self:GetDB()
    if not db then return end

    local outline = (db.fontOutline ~= "NONE" and db.fontOutline) or ""
    SP.SetFontSafe(self.text, SP.ResolveFont(db.fontFace or "Expressway"), db.fontSize or 20, outline)
    self.text:SetText(db.warningText or "BUY DRINKS")

    local r, g, b = SP.GetColorFromSource(db.colorSource or "custom", db.color or { 0.4, 0.75, 1 })
    self.text:SetTextColor(r, g, b, 1)

    SP.ApplyAnchor(self.frame, db, 0, -140, "HIGH")
    self.frame:SetSize(math.max(self.text:GetStringWidth() + 20, 120),
                       math.max(self.text:GetStringHeight() + 10, 26))
end

function DR:Update()
    if self.isPreview or not self.frame then return end
    local show = false
    if self.resting and not self.fighting then
        local n = DR.CountDrinks()
        show = n ~= nil and n < (self:GetDB().threshold or 20)
    end
    self.frame:SetShown(show)
end

-- Bags and level matter only while resting: elsewhere the bags are never read.
local REST_EVENTS = { "BAG_UPDATE_DELAYED", "PLAYER_LEVEL_CHANGED" }

function DR:OnRest()
    self.resting = Resting()
    for _, event in ipairs(REST_EVENTS) do
        if self.resting then
            self:RegisterEvent(event, "Update")
        else
            self:UnregisterEvent(event)
        end
    end
    self:Update()
end

-- PLAYER_REGEN_DISABLED fires before InCombatLockdown turns true: keep our own flag.
-- Listened to everywhere: a fight that starts in town and ends outside it would
-- otherwise leave the flag up, and the text hidden, until a /reload.
function DR:OnCombat(event)
    self.fighting = event == "PLAYER_REGEN_DISABLED"
    self:Update()
end

-- ============================================================
-- Preview (the options window shows it while open)
-- ============================================================

function DR:ShowPreview()
    self:CreateWarningFrame()
    if not self.frame then return end
    self.isPreview = true
    self:ApplySettings()
    self.frame:Show()
end

function DR:HidePreview()
    self.isPreview = false
    if not self.frame then return end
    if not self:IsOn() then self.frame:Hide(); return end
    self:Update()
end

-- ============================================================
-- /spack drinks status: what the reminder sees at the moment you ask
-- ============================================================

local function Said(v)
    if _issecretvalue(v) then return "secret" end
    return tostring(v)
end

function DR.PrintStatus()
    local db = DR:GetDB()
    local _, token = UnitClass("player")
    print(("SuspicionsPack: drink reminder: on %s, class %s ticked %s"):format(
        tostring(DR:IsOn()), Said(token), tostring(ClassWanted(db))))
    print(("  resting %s (the module: %s), in combat %s, options open %s"):format(
        Said(IsResting()), tostring(DR.resting), tostring(DR.fighting), tostring(DR.isPreview)))
    local seen = {}
    local count, vendor = DR.CountDrinks(seen)
    print(("  level %s, max mana %s, the vendor's water gives %s"):format(
        Said(UnitLevel("player")), Said(UnitPowerMax("player", 0)), tostring(vendor)))
    if count == nil then
        print("  drinks: the client will not say")
    else
        print(("  %d drinks counted, reminder below %d, text shown %s"):format(count, db.threshold or 20,
            tostring(DR.frame ~= nil and DR.frame:IsShown())))
    end
    local ids = {}
    for itemID in pairs(seen) do ids[#ids + 1] = itemID end
    table.sort(ids)
    for _, itemID in ipairs(ids) do
        print(("  %s (%d) x%d: %s"):format(tostring(C_Item.GetItemNameByID(itemID)), itemID, seen[itemID].n,
            seen[itemID].counts and "counted" or "not counted, below the vendor's water or your level"))
    end
end

-- ============================================================
-- Activate / Deactivate (Refresh, OnEnable, OnDisable come from SP.ModuleMixin)
-- ============================================================

function DR:Activate()
    self:CreateWarningFrame()
    self:ApplySettings()
    -- Refresh runs this again on every option change: start from nothing.
    self:UnregisterAllEvents()
    self.resting  = false
    self.fighting = InCombatLockdown() and true or false
    if ClassWanted(self:GetDB()) then
        self:RegisterEvent("PLAYER_ENTERING_WORLD", "OnRest")
        self:RegisterEvent("PLAYER_UPDATE_RESTING", "OnRest")
        self:RegisterEvent("PLAYER_REGEN_DISABLED", "OnCombat")
        self:RegisterEvent("PLAYER_REGEN_ENABLED", "OnCombat")
        self:OnRest()
    else
        self:Update()
    end
end

function DR:Deactivate()
    self:UnregisterAllEvents()
    self.resting   = false
    self.isPreview = false
    if self.frame then self.frame:Hide() end
end
