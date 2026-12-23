-- SuspicionsPack — AutoEquip (WoW: Forever only, see the .toc gate)
--
-- Puts on the Argent Dawn Commission as you enter Scholomance or Stratholme, in
-- the trinket slot picked in the options, and puts back the trinket it took the
-- place of as you leave.
--
-- Once per entry: a commission taken off by hand inside stays off. Gear cannot
-- change in combat or while dead, so a swap that has to wait listens for the end
-- of it; with nothing waiting, only the zone is listened to.

local SP = SuspicionsPack

local AE = SP:NewSPModule("AutoEquip", "autoEquip")
SP.AutoEquip = AE

local COMMISSION = 12846   -- Argent Dawn Commission, a trinket
-- Instance map IDs from Map, build 1.60.1.71346 (the same in frFR).
local COMMISSION_MAPS = {
    [289] = true,   -- Scholomance
    [329] = true,   -- Stratholme
}
AE.COMMISSION, AE.COMMISSION_MAPS = COMMISSION, COMMISSION_MAPS

local TRINKET_1, TRINKET_2 = 13, 14

-- While a swap waits: the end of a fight, of death, and the swap itself landing.
local WAIT_EVENTS = { "PLAYER_REGEN_ENABLED", "PLAYER_ALIVE", "PLAYER_UNGHOST", "PLAYER_EQUIPMENT_CHANGED" }

local _issecretvalue = issecretvalue or function() return false end

-- ============================================================
-- What the client says
-- ============================================================

-- true in one of the commission's instances, false elsewhere, nil when it will not say.
local function InCommissionPlace()
    local _, _, _, _, _, _, _, mapID = GetInstanceInfo()
    if _issecretvalue(mapID) or type(mapID) ~= "number" then return nil end
    return COMMISSION_MAPS[mapID] == true
end

-- The item in an inventory slot: an ID, false for an empty slot, nil when unreadable.
local function Worn(slot)
    local id = GetInventoryItemID("player", slot)
    if _issecretvalue(id) then return nil end
    return id or false
end

local function InBags(item)
    for bag = 0, NUM_TOTAL_EQUIPPED_BAG_SLOTS do
        for slot = 1, C_Container.GetContainerNumSlots(bag) do
            local id = C_Container.GetContainerItemID(bag, slot)
            if not _issecretvalue(id) and id == item then return true end
        end
    end
    return false
end

local function CanChangeGear()
    if InCombatLockdown() then return false end
    local dead = UnitIsDeadOrGhost("player")
    if _issecretvalue(dead) then return false end
    return not dead
end

-- The trinket the commission replaced, per character so it outlives a logout
-- inside: { slot = 13 or 14, item = itemID or nil for an empty slot }.
local function Record()
    local c = SP.GetCharDB()
    if type(c.autoEquip) ~= "table" then return nil end
    local rec = c.autoEquip.swapped
    if rec == nil then return nil end
    -- Saved across sessions: never pass a damaged record to the inventory API.
    if type(rec) == "table" and (rec.slot == TRINKET_1 or rec.slot == TRINKET_2) then
        local item = rec.item
        if item == nil or (type(item) == "number" and item > 0 and item % 1 == 0 and item ~= COMMISSION) then
            return rec
        end
    end
    c.autoEquip.swapped = nil
    return nil
end
local function SetRecord(rec)
    local c = SP.GetCharDB()
    if type(c.autoEquip) ~= "table" then c.autoEquip = {} end
    c.autoEquip.swapped = rec
end
AE.Record = Record

-- ============================================================
-- The swap
-- ============================================================

function AE:SetPending(what)
    self.pending = what
    for _, event in ipairs(WAIT_EVENTS) do
        if what then self:RegisterEvent(event, "OnZone") else self:UnregisterEvent(event) end
    end
end

function AE:Wear()
    local one, two = Worn(TRINKET_1), Worn(TRINKET_2)
    if one == nil or two == nil then return end
    if one == COMMISSION or two == COMMISSION or not InBags(COMMISSION) then
        self:SetPending(nil)
        return
    end
    if not CanChangeGear() then return end
    local slot, old = TRINKET_1, one
    if self:GetDB().slot == TRINKET_2 then slot, old = TRINKET_2, two end
    SetRecord({ slot = slot, item = old or nil })
    C_Item.EquipItemByName(COMMISSION, slot)
end

function AE:Restore()
    local rec = Record()
    if not rec or not self:GetDB().restore then
        SetRecord(nil)
        self:SetPending(nil)
        return
    end
    local now = Worn(rec.slot)
    if now == nil then return end
    -- Back in place, or changed by hand since: nothing left to do.
    if now ~= COMMISSION or not rec.item or not InBags(rec.item) then
        SetRecord(nil)
        self:SetPending(nil)
        return
    end
    if not CanChangeGear() then return end
    C_Item.EquipItemByName(rec.item, rec.slot)
end

-- Only a change of place starts a swap: inside, the commission goes on once.
-- Recheck the map on every retry: combat or death can end before the zone event.
function AE:OnZone()
    local inside = InCommissionPlace()
    if inside == nil then return end
    if inside ~= self.inside then
        self.inside = inside
        if inside then
            self:SetPending("wear")
        else
            self:SetPending(Record() and "restore" or nil)
        end
    end
    if self.pending == "wear" then self:Wear()
    elseif self.pending == "restore" then self:Restore() end
end

-- ============================================================
-- Activate / Deactivate (Refresh, OnEnable, OnDisable come from SP.ModuleMixin)
-- ============================================================

-- Refresh runs this again on every option change: the place and a waiting swap carry
-- over, so a commission taken off inside stays off. Deactivate forgets both.
function AE:Activate()
    self:RegisterEvent("PLAYER_ENTERING_WORLD", "OnZone")
    self:RegisterEvent("ZONE_CHANGED_NEW_AREA", "OnZone")
    self:OnZone()
end

function AE:Deactivate()
    self:UnregisterAllEvents()
    self.inside, self.pending = nil, nil
end
