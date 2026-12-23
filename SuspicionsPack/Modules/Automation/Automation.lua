-- Suspicion's Pack — Automation Module
-- Auto-accepts various dialogs and popups
local SP = SuspicionsPack
-- Every hook in this file gets a row in /spack perf (Core\Perf.lua).
local hooksecurefunc = SP.Perf.HookFunc("Automation")

local inviteSerial, activation = 0, 0

local Automation = SP:NewSPModule("Automation", "automation")
SP.Automation = Automation

-- WoW: Forever (game type "camelot"). The constant is nil on retail, hence the
-- two-step test: `WOW_PROJECT_ID == nil` would just be false and pass silently.
-- Two features have nothing to act on there and are skipped, toggles hidden:
--   * decor vendor prompts -- no housing, C_Item.IsDecorItem never says yes;
--   * flight form switching -- no flying in the 2004 world.
local IS_FOREVER = (WOW_PROJECT_CAMELOT ~= nil) and (WOW_PROJECT_ID == WOW_PROJECT_CAMELOT)
Automation.IS_FOREVER = IS_FOREVER   -- read by the options page

-- ============================================================
-- Local hook guards — module-level so they survive reloads
-- Each frame tracked individually: if one frame doesn't exist yet when
-- Refresh() first runs, subsequent calls can still hook it once it appears.
-- Using a single shared flag would permanently skip hooks if the frame
-- wasn't available on the very first call.
-- ============================================================
local deleteHooked      = false
local lfdHooked         = false   -- LFDRoleCheckPopup
local lfgHooked         = false   -- LFGInvitePopup
local talkingHeadHooked = false   -- TalkingHeadFrame
local decorVendorHooked = false   -- StaticPopup_Show (decor item purchase)
local bagsBarHooked     = false   -- BagsBar / MainMenuBarBackpackButton

-- ============================================================
-- Hook: Auto Fill Delete
-- Uses hooksecurefunc (additive, safe)
-- ============================================================
local function SetupAutoFillDelete()
    if deleteHooked then return end
    if not (StaticPopupDialogs and StaticPopupDialogs["DELETE_GOOD_ITEM"]) then return end
    deleteHooked = true
    hooksecurefunc(StaticPopupDialogs["DELETE_GOOD_ITEM"], "OnShow", function(self)
        -- hooksecurefunc cannot be undone, so the body has to re-read the
        -- settings every time. Without this, turning the module (or just this
        -- option) off kept filling the box in until the next /reload.
        local db = SP.GetDB().automation
        if not (db and db.enabled and db.autoFillDelete) then return end
        local eb = self.EditBox or self.editBox
        if eb then eb:SetText(_G["DELETE"] or "DELETE") end
    end)
end

-- ============================================================
-- Hook: Auto Role Check
-- Uses CompleteLFGRoleCheck(true) — the official WoW API to accept a role
-- check programmatically (same call used by AutoQue and similar addons).
--
-- To prevent the popup from being visible at all:
--   • LFG_ROLE_CHECK_SHOW event fires BEFORE the popup renders → call
--     CompleteLFGRoleCheck(true) immediately there (no defer needed).
--   • OnShow hooks run as the frame appears → SetAlpha(0) to make it
--     invisible instantly, accept on next frame, restore alpha after.
-- ============================================================
local function TryClickRoleCheckAccept()
    -- Official API — most reliable, no button-hunting needed.
    if CompleteLFGRoleCheck then
        pcall(CompleteLFGRoleCheck, true)
        return
    end
    -- Fallback: click the LFD accept button by its global name.
    local btn = _G["LFDRoleCheckPopupAcceptButton"]
    if btn and btn:IsShown() and btn:IsEnabled() then btn:Click(); return end
    -- Fallback: LFGInvitePopup (M+, raids, other activity types).
    local btn2 = _G["LFGInvitePopupAcceptButton"]
    if btn2 and btn2:IsShown() and btn2:IsEnabled() then btn2:Click() end
end

-- HookScript cannot be undone, so the hook body has to re-read the setting
-- every time. Without this, turning auto role check off (or turning the whole
-- module off) kept auto-accepting until the next /reload.
local function RoleCheckWanted()
    local db = SP.GetDB().automation
    return db and db.enabled and db.autoRoleCheck
end

local function HideAndAccept(frame)
    local current = activation
    if frame then frame:SetAlpha(0) end
    C_Timer.After(0, function()
        if current == activation and RoleCheckWanted() then TryClickRoleCheckAccept() end
        if frame then frame:SetAlpha(1) end
    end)
end

local function SetupAutoRoleCheck()
    if LFDRoleCheckPopup and not lfdHooked then
        lfdHooked = true
        LFDRoleCheckPopup:HookScript("OnShow", SP.Perf.Wrap("Automation", "LFDRoleCheckPopup OnShow", function()
            if RoleCheckWanted() then HideAndAccept(LFDRoleCheckPopup) end
        end))
    end

    if LFGInvitePopup and not lfgHooked then
        lfgHooked = true
        LFGInvitePopup:HookScript("OnShow", SP.Perf.Wrap("Automation", "LFGInvitePopup OnShow", function()
            if RoleCheckWanted() then HideAndAccept(LFGInvitePopup) end
        end))
    end
end

-- ============================================================
-- Hook: Hide Talking Head
-- TalkingHeadFrame is lazy-loaded, so we hook TalkingHead_LoadUI
-- as a fallback if the frame isn't available yet.
-- ============================================================
local function SetupHideTalkingHead()
    if talkingHeadHooked then return end
    talkingHeadHooked = true

    local function HideHead(frame)
        local db = SP.GetDB().automation
        if db and db.enabled and db.hideTalkingHead and frame then frame:Hide() end
    end

    if _G.TalkingHeadFrame then
        hooksecurefunc(_G.TalkingHeadFrame, "PlayCurrent", HideHead)
    elseif type(_G.TalkingHead_LoadUI) == "function" then
        -- Guarded: hooksecurefunc on a missing global throws, and this runs
        -- inside Refresh -- so it would abort every setup step after it.
        -- Blizzard has been moving the TalkingHead loader around.
        hooksecurefunc("TalkingHead_LoadUI", function()
            if _G.TalkingHeadFrame then
                hooksecurefunc(_G.TalkingHeadFrame, "PlayCurrent", HideHead)
            end
        end)
    end
end

-- ============================================================
-- Hook: Auto Accept Decor Vendor Prompt
-- Hooks StaticPopup_Show once and auto-clicks confirm whenever the
-- item being purchased is a decoration (C_Item.IsDecorItem).
-- ============================================================
local DECOR_POPUPS = {
    CONFIRM_PURCHASE_TOKEN_ITEM       = true,
    CONFIRM_HIGH_COST_ITEM            = true,
    CONFIRM_PURCHASE_NONREFUNDABLE_ITEM = true,
}

local function SetupAutoDecorVendor()
    if decorVendorHooked then return end
    if not (C_Item and C_Item.IsDecorItem) then return end
    decorVendorHooked = true

    hooksecurefunc("StaticPopup_Show", function(which)
        local db = SP.GetDB().automation
        if not (db and db.enabled and db.autoDecorVendor) then return end
        if not DECOR_POPUPS[which] then return end

        local popupFrame = StaticPopup_FindVisible(which)
        if not popupFrame then return end

        -- Extract item link: prefer the structured field, fall back to text parse
        local itemLink = popupFrame.ItemFrame and popupFrame.ItemFrame.link
        if not itemLink then
            local textFrame = popupFrame.Text
            local text = textFrame and textFrame.GetText and textFrame:GetText()
            if text then
                itemLink = text:match("|c.+|h|r")
            end
        end
        if not itemLink then return end

        if C_Item.IsDecorItem(itemLink) then
            -- Click synchronously — StaticPopup_Show has fully returned by the time
            -- hooksecurefunc fires, so the frame is set up but not yet rendered to screen.
            -- A deferred C_Timer.After(0) would let the frame paint once (visible flash);
            -- clicking here avoids that entirely.
            local btn = (popupFrame.GetButton1 and popupFrame:GetButton1())
                     or popupFrame.button1
            if btn and btn:IsShown() and btn:IsEnabled() then
                btn:Click()
            end
        end
    end)
end

-- ============================================================
-- Druid: Auto Switch to Flight Form
-- Watches MOUNT_JOURNAL_USABILITY_CHANGED, PLAYER_REGEN_ENABLED,
-- and PLAYER_ENTERING_WORLD.  When the player is in ground Travel
-- Form (form 3) in a flyable area, CancelShapeshiftForm() is
-- called so they can immediately take off.  A 5-second cooldown
-- prevents rapid re-evaluation loops.
-- ============================================================
local flightFormLastCancel = 0
local flightFormTimer      = nil

local function EvaluateFlightForm()
    -- Re-reads db.enabled because OnFlightFormRegenEnabled defers through
    -- C_Timer.After, which cannot be cancelled: the module can be switched off
    -- inside that window.
    local db = SP.GetDB().automation
    if not (db and db.enabled and db.autoSwitchFlight) then return end

    local _, cls = UnitClass("player")
    if cls ~= "DRUID" then return end

    local now = GetTime()

    -- 5-second cooldown between cancels: if we just cancelled, schedule a
    -- retry for when the cooldown expires rather than bailing immediately.
    if flightFormLastCancel + 5 > now then
        if flightFormTimer then flightFormTimer:Cancel() end
        local delay = flightFormLastCancel + 5 - now
        flightFormTimer = C_Timer.NewTimer(delay, function()
            flightFormTimer = nil
            EvaluateFlightForm()
        end)
        return
    end

    if  not UnitAffectingCombat("player")
    and not (C_ChallengeMode and C_ChallengeMode.IsChallengeModeActive
             and C_ChallengeMode.IsChallengeModeActive())
    and not IsInInstance()
    and IsFlyableArea()
    and (GetShapeshiftFormID() == 3)   -- 3 = ground Travel Form
    and not IsFlying()
    and not IsSubmerged()
    then
        flightFormLastCancel = now
        CancelShapeshiftForm()
    end
end

function Automation:OnFlightFormEvent()
    EvaluateFlightForm()
end

function Automation:OnFlightFormRegenEnabled()
    -- Small delay so combat state fully settles first
    C_Timer.After(0.2, EvaluateFlightForm)
end

-- ============================================================
-- Event: Auto Sell Junk + Auto Repair (both on MERCHANT_SHOW)
-- ============================================================
function Automation:OnMerchantShow()
    local db = SP.GetDB().automation
    if not (db and db.enabled) then return end

    -- Sell all grey quality items
    if db.autoSellJunk then
        for bagID = 0, 4 do
            for slot = 1, C_Container.GetContainerNumSlots(bagID) do
                local link = C_Container.GetContainerItemLink(bagID, slot)
                if link then
                    local _, _, quality, _, _, _, _, _, _, _, sellPrice = C_Item.GetItemInfo(link)
                    if quality == 0 and sellPrice and sellPrice > 0 then
                        C_Container.UseContainerItem(bagID, slot)
                    end
                end
            end
        end
    end

    -- Repair all gear
    if db.autoRepair and CanMerchantRepair and CanMerchantRepair() then
        local repairCost, canRepair = GetRepairAllCost()
        if repairCost and canRepair and repairCost > 0 then
            -- Try guild bank first if the player opted in
            if db.useGuildFunds and CanGuildBankRepair and CanGuildBankRepair() then
                local guildFunds = GetGuildBankWithdrawMoney and GetGuildBankWithdrawMoney()
                if guildFunds and guildFunds >= repairCost then
                    RepairAllItems(true)
                    return
                end
            end
            -- Fall back to personal gold
            if GetMoney() >= repairCost then
                RepairAllItems(false)
            end
        end
    end
end

-- ============================================================
-- Event: Auto Role Check (manual group role check via /rolecheck)
-- ============================================================
function Automation:OnRoleCheckShow()
    if not RoleCheckWanted() then return end
    -- LFG_ROLE_CHECK_SHOW fires before the popup renders, so calling
    -- immediately here may prevent it from ever appearing on screen.
    TryClickRoleCheckAccept()
    -- Defer + hide as fallback in case the immediate call was too early.
    HideAndAccept(LFDRoleCheckPopup)
end

-- ============================================================
-- Hide Bags Bar
-- Hides BagsBar / BagBar / MainMenuBarBackpackButton and the
-- expand toggle. Hooks Show + SetParent to prevent Blizzard from
-- re-showing the bar. Combat-lockdown safe (defers until regen).
-- ============================================================
local BagsBar = {}   -- namespace for the feature

local function GetBagsBarFrame()
    return _G.BagsBar
        or _G.BagBar
        or (_G.MainMenuBarBackpackButton and _G.MainMenuBarBackpackButton:GetParent())
        or nil
end

local function GetExpandToggleFrame()
    return _G.BagsBarExpandToggle or _G.BagBarExpandToggle
end

-- Read by the four un-removable hooks in EnsureHooks, so it has to answer for
-- the master toggle too: with db.enabled off the bar must come back, and the
-- Show/SetParent hooks must stop forcing it hidden again.
function BagsBar:IsEnabled()
    local db = SP.GetDB().automation
    return db and db.enabled and db.hideBagsBar
end

-- Save the actual frames once per hide cycle. Blizzard or another addon
-- may already have hidden or faded either frame before the user opted in.
local originals = {}
local function HideBagFrame(frame)
    if not frame then return end
    if not originals[frame] then
        originals[frame] = { parent = frame:GetParent(), alpha = frame:GetAlpha(), shown = frame:IsShown() }
    end
    frame:SetParent(UIParent)
    frame:Hide()
    frame:SetAlpha(0)
end

function BagsBar:ApplyHidden()
    if InCombatLockdown() then
        self.pending = true
        self:RegisterCombatWatcher()
        return
    end
    local bar = GetBagsBarFrame()
    if not bar then self:ScheduleRetry(); return end
    if self.applying then return end
    self.applying = true
    HideBagFrame(bar)
    HideBagFrame(GetExpandToggleFrame())
    self.applying = nil
end

function BagsBar:Restore()
    if not next(originals) then return end
    if InCombatLockdown() then
        self.pending = true
        self:RegisterCombatWatcher()
        return
    end
    if self.applying then return end
    self.applying = true
    for frame, before in pairs(originals) do
        frame:SetParent(before.parent)
        frame:SetAlpha(before.alpha)
        frame:SetShown(before.shown)
        originals[frame] = nil
    end
    self.applying = nil
end

function BagsBar:RegisterCombatWatcher()
    if self.combatFrame then
        self.combatFrame:RegisterEvent("PLAYER_REGEN_ENABLED")
        return
    end
    self.combatFrame = CreateFrame("Frame")
    self.combatFrame:RegisterEvent("PLAYER_REGEN_ENABLED")
    self.combatFrame:SetScript("OnEvent", SP.Perf.WrapEvent("Automation", function()
        BagsBar.combatFrame:UnregisterEvent("PLAYER_REGEN_ENABLED")
        if BagsBar.pending then
            BagsBar.pending = nil
            BagsBar:Update()
        end
    end))
end

function BagsBar:ScheduleRetry()
    if self.retryTimer then return end
    self.retryTimer = C_Timer.NewTimer(1, function()
        BagsBar.retryTimer = nil
        BagsBar:Update()
    end)
end

function BagsBar:EnsureHooks()
    if bagsBarHooked then return end
    local bar = GetBagsBarFrame()
    if not bar then self:ScheduleRetry(); return end
    bagsBarHooked = true
    hooksecurefunc(bar, "Show", function()
        if BagsBar:IsEnabled() then BagsBar:ApplyHidden() end
    end)
    hooksecurefunc(bar, "SetParent", function()
        if BagsBar:IsEnabled() then BagsBar:ApplyHidden() end
    end)
    local toggle = GetExpandToggleFrame()
    if toggle then
        hooksecurefunc(toggle, "Show", function()
            if BagsBar:IsEnabled() then BagsBar:ApplyHidden() end
        end)
        hooksecurefunc(toggle, "SetParent", function()
            if BagsBar:IsEnabled() then BagsBar:ApplyHidden() end
        end)
    end
end

function BagsBar:Update()
    if InCombatLockdown() then
        self.pending = true
        self:RegisterCombatWatcher()
        return
    end
    -- Only install the hooks when the feature is actually wanted. EnsureHooks
    -- calls ScheduleRetry when the bar frame does not exist, and Restore()
    -- returns early in that same case -- so calling it while switched off spun
    -- a 1 Hz retry timer for the rest of the session with nothing to do.
    if self:IsEnabled() and not bagsBarHooked then self:EnsureHooks() end
    if self:IsEnabled() then
        self:ApplyHidden()
    else
        self:Restore()
    end
end

-- ============================================================
-- Activate / Deactivate
--
-- Refresh (dispatch on db.enabled), OnEnable (deferred to PLAYER_LOGIN) and
-- OnDisable (UnregisterAllEvents + Deactivate) all come from SP.ModuleMixin --
-- see Core/Module.lua. The GUI's SP.Automation:Refresh() lands on the mixin's.
--
-- The master toggle used to be a lie: the old Refresh never read it, so seven
-- of the nine features kept running after the user switched Automation off.
-- Everything here is gated behind it, and the nine hooksecurefunc/HookScript
-- hooks -- which genuinely cannot be removed -- each re-read it as well.
-- ============================================================
function Automation:Activate()
    inviteSerial = inviteSerial + 1
    local db = SP.GetDB().automation
    if not (db and db.enabled) then return end

    -- Hooks are one-time setup (hooksecurefunc cannot be reversed)
    if db.autoFillDelete then
        SetupAutoFillDelete()
    end

    if db.autoRoleCheck then
        SetupAutoRoleCheck()
        self:RegisterEvent("LFG_ROLE_CHECK_SHOW", "OnRoleCheckShow")
    else
        self:UnregisterEvent("LFG_ROLE_CHECK_SHOW")
    end

    if db.hideTalkingHead then
        SetupHideTalkingHead()
    end

    BagsBar:Update()

    if db.autoDecorVendor and not IS_FOREVER then
        SetupAutoDecorVendor()
    end

    -- Events can be toggled on/off freely
    if db.autoGuildInvite or db.autoFriendInvite then
        self:RegisterEvent("PARTY_INVITE_REQUEST", "OnPartyInvite")
    else
        self:UnregisterEvent("PARTY_INVITE_REQUEST")
    end

    if db.skipCinematics then
        self:RegisterEvent("CINEMATIC_START", "OnCinematicStart")
        self:RegisterEvent("PLAY_MOVIE",      "OnPlayMovie")
    else
        self:UnregisterEvent("CINEMATIC_START")
        self:UnregisterEvent("PLAY_MOVIE")
    end

    if db.autoSellJunk or db.autoRepair then
        self:RegisterEvent("MERCHANT_SHOW", "OnMerchantShow")
    else
        self:UnregisterEvent("MERCHANT_SHOW")
    end

    -- Druid: auto switch to flight form
    if db.autoSwitchFlight and not IS_FOREVER then
        self:RegisterEvent("MOUNT_JOURNAL_USABILITY_CHANGED", "OnFlightFormEvent")
        self:RegisterEvent("PLAYER_REGEN_ENABLED",            "OnFlightFormRegenEnabled")
        self:RegisterEvent("PLAYER_ENTERING_WORLD",           "OnFlightFormEvent")
        EvaluateFlightForm()
    else
        self:UnregisterEvent("MOUNT_JOURNAL_USABILITY_CHANGED")
        self:UnregisterEvent("PLAYER_REGEN_ENABLED")
        self:UnregisterEvent("PLAYER_ENTERING_WORLD")
        if flightFormTimer then flightFormTimer:Cancel(); flightFormTimer = nil end
    end
end

function Automation:Deactivate()
    inviteSerial, activation = inviteSerial + 1, activation + 1
    self:UnregisterAllEvents()

    -- EvaluateFlightForm reschedules itself while its 5 s cooldown is running.
    if flightFormTimer then flightFormTimer:Cancel(); flightFormTimer = nil end

    -- Restore first: when it has to defer past combat lockdown it arms
    -- BagsBar.combatFrame, which is exactly how the bar comes back afterwards,
    -- so that watcher is deliberately left registered.
    BagsBar:Restore()

    -- BagsBar:Update() -> EnsureHooks() arms a 1 Hz retry while the bags bar
    -- frame does not exist yet; without this the module keeps a timer running
    -- for the rest of the session after being switched off.
    if BagsBar.retryTimer then
        BagsBar.retryTimer:Cancel()
        BagsBar.retryTimer = nil
    end
end

-- ============================================================
-- Event: Auto-accept party invite from guildmate or friend
-- PARTY_INVITE_REQUEST fires when someone invites you to a group.
-- The inviter name may include a realm.
-- ============================================================
local function HideInvitePopups()
    StaticPopup_Hide("PARTY_INVITE")
    StaticPopup_Hide("PARTY_INVITE_BY_BATTLETAG_FRIEND")
    StaticPopup_Hide("PARTY_INVITE_BY_REAL_ID_FRIEND")
end

function Automation:OnPartyInvite(event, inviterName)
    -- AcceptGroup acts on the current request, even if a different player
    -- replaced the invitation we checked earlier in this frame.
    inviteSerial = inviteSerial + 1
    local request = inviteSerial
    local db = SP.GetDB().automation
    if not (db and db.enabled) then return end
    local inviter = SP.PlayerNameKey(inviterName)
    if not inviter then return end

    local function DoAccept(permission)
        C_Timer.After(0, function()
            local current = SP.GetDB().automation
            if request == inviteSerial and current and current.enabled and current[permission]
                and not InCombatLockdown() then
                AcceptGroup()
                HideInvitePopups()
            end
        end)
    end

    if db.autoGuildInvite and IsInGuild() then
        for i = 1, GetNumGuildMembers() do
            if SP.PlayerNameKey(GetGuildRosterInfo(i)) == inviter then
                DoAccept("autoGuildInvite")
                return
            end
        end
    end

    if db.autoFriendInvite then
        local numFriends = C_FriendList.GetNumFriends()
        for i = 1, numFriends do
            local info = C_FriendList.GetFriendInfoByIndex(i)
            if info and SP.PlayerNameKey(info.name) == inviter then
                DoAccept("autoFriendInvite")
                return
            end
        end
    end
end

-- ============================================================
-- Event: Skip Cinematics
-- ============================================================
local function SkipLater(skip)
    local db = SP.GetDB().automation
    if db and db.enabled and db.skipCinematics then
        local current = activation
        C_Timer.After(1.0, function()
            local live = SP.GetDB().automation
            if current == activation and live and live.enabled and live.skipCinematics then skip() end
        end)
    end
end

function Automation:OnCinematicStart(event)
    SkipLater(function()
        if CinematicFrame_CancelCinematic then CinematicFrame_CancelCinematic() end
    end)
end

function Automation:OnPlayMovie(event)
    SkipLater(function() pcall(GameMovieFinished) end)
end
