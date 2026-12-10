-- SuspicionsPack — BiS Route: marks in the game's own windows (WoW: Forever only, see the .toc gate)
--
-- The active list, seen where its pieces show up outside the window:
--   * a merchant's tile: a piece not yet yours framed in gold, with a check when you can pay it
--     now, else what you lack (the item's tooltip says it in words);
--   * a quest's reward choices: the BiS one checked, else the best alternative with its EP gain;
--     on DialogueUI's buttons when it stands in for the quest window, on Blizzard's otherwise;
--   * the character sheet: on each slot, a check when the list's piece is worn, a diamond when it
--     is not yet, a green arrow when the bags hold something better for that slot (the piece
--     itself, or an item that beats what is worn there).
-- EllesmereUI: its own merchant tiles and list get the same marks through its item callbacks; on
-- the character sheet it writes on each slot's inner side, so the marks sit on the outer corner.
-- The merchant's icon keeps its corners for others too: EllesmereUI's item level top left,
-- Plumber's price under the name; ours is the bottom right, a stack count's place, empty on gear.
--
-- Taint: on Blizzard's and other addons' frames only widget calls and hooksecurefunc. A mark is
-- a frame of ours parented to their button; what we know of a button is in our weak-keyed
-- tables, never a field written on it.

local SP = SuspicionsPack
local BR = SP.BisRoute
if not BR then return end

local hooksecurefunc = SP.Perf.HookFunc("BisRoute")
local Route = SP.BisRoute_Route
local FT = SP.Skin.FOREVER_TEXT
local _issecretvalue = issecretvalue or function() return false end
local floor, max = math.floor, math.max

local Marks = {}
BR.Marks = Marks

local GREEN = { 0.45, 0.85, 0.45, 1 }
local RED   = { 1, 0.42, 0.35, 1 }

local on = false

-- What BisRoute.lua shares: the list and the character as its window sees them.
local function Shared() return BR.Shared end

-- A kind of mark shows while the module is on and its setting is not off.
local function Wanted(key)
    if not on then return false end
    local db = BR:GetDB()
    return db ~= nil and db[key] ~= false
end

local function IDOfLink(link)
    if not link or _issecretvalue(link) then return nil end
    return (C_Item.GetItemInfoInstant(link))
end

-- ============================================================
-- What to mark (no frames here: the tests read these)
-- ============================================================

-- A merchant's item at `index`: nil when it is not a piece of the active list still to get, else
-- { ok = true } when you can pay it now, or what you lack: { currency, short },
-- { item = token itemID, short } or { gold = copper }. The first that falls short is told.
function Marks.MerchantState(index, itemID)
    local sh = Shared()
    local list = sh.ActiveList()
    if not (list and itemID) or not sh.SlotOf(list, itemID) or sh.Owned(itemID) then return nil end
    for cost = 1, GetMerchantItemCostInfo(index) or 0 do
        local _, value, link = GetMerchantItemCostItem(index, cost)
        if type(link) == "string" and not _issecretvalue(link) and value then
            local currency = tonumber(link:match("currency:(%d+)"))
            local token = not currency and tonumber(link:match("item:(%d+)"))
            local have = currency and sh.Wallet(currency) or token and C_Item.GetItemCount(token) or nil
            if have and have < value then
                return { currency = currency, item = token, short = value - have }
            end
        end
    end
    local info = C_MerchantFrame.GetItemInfo(index)
    local price = type(info) == "table" and info.price or 0
    if price > 0 and sh.Money() < price then return { gold = price - sh.Money() } end
    return { ok = true }
end

-- A quest's reward choices, { { key, id } } in their order: what each gets, by key:
-- { kind = "bis" } for a piece of the list not yet yours; with none, the one alternative that
-- gains the most, { kind = "alt", gain = EP over what is worn }.
function Marks.RewardMarks(choices)
    local sh = Shared()
    local list = sh.ActiveList()
    local out = {}
    if not list then return out end
    local anyBis = false
    for _, c in ipairs(choices) do
        if c.id and sh.SlotOf(list, c.id) and not sh.Owned(c.id) then
            out[c.key] = { kind = "bis" }
            anyBis = true
        end
    end
    if anyBis or not BR:GetDB().alternatives then return out end
    local ctx = sh.Context()
    local bestKey, bestGain
    for _, c in ipairs(choices) do
        local alt = c.id and Route.Alternative(list, c.id, ctx)
        if alt and (not bestGain or alt.ep - alt.worn > bestGain) then
            bestKey, bestGain = c.key, alt.ep - alt.worn
        end
    end
    if bestKey then out[bestKey] = { kind = "alt", gain = max(1, Route.Round(bestGain)) } end
    return out
end

-- Inventory slot → the list's slot (BisRoute.lua's INV_SLOT the other way round).
local LIST_SLOT
local function ListSlot(inv)
    if not LIST_SLOT then
        LIST_SLOT = {}
        for slot, invSlot in ipairs(Shared().INV_SLOT) do LIST_SLOT[invSlot] = slot end
    end
    return LIST_SLOT[inv]
end

local function WornAt(inv)
    local id = GetInventoryItemID("player", inv)
    if _issecretvalue(id) then return nil end
    return id
end

-- The count counts what is worn too.
local function InBags(itemID) return C_Item.GetItemCount(itemID, false) > 0 and not C_Item.IsEquippedItem(itemID) end

-- What beats the worn piece, from the bags, slot by slot: [inventory slot] = { id, gain }.
-- Read while the character sheet is open, at its opening and as the bags change.
local better = {}

function Marks.ScanBags()
    wipe(better)
    local sh = Shared()
    local list = sh.ActiveList()
    if not list then return end
    local ctx = sh.Context()
    local weights = Route.Weights(list)
    for bag = 0, NUM_BAG_SLOTS or 4 do
        for i = 1, C_Container.GetContainerNumSlots(bag) or 0 do
            local id = C_Container.GetContainerItemID(bag, i)
            if id and not _issecretvalue(id) then
                local _, _, _, equipLoc = C_Item.GetItemInfoInstant(id)
                local alt = equipLoc and equipLoc ~= "" and Route.Alternative(list, id, ctx)
                if alt then
                    local inv = sh.INV_SLOT[alt.slot]
                    if (alt.slot == 11 or alt.slot == 12) and weights then
                        -- It would replace the weaker of the two rings worn.
                        local a, b = WornAt(11), WornAt(12)
                        local epA = a and Route.EP(a, weights, 11) or 0
                        local epB = b and Route.EP(b, weights, 12) or 0
                        inv = epB < epA and 12 or 11
                    end
                    local gain = alt.ep - alt.worn
                    if not better[inv] or gain > better[inv].gain then better[inv] = { id = id, gain = gain } end
                end
            end
        end
    end
end

-- A character sheet slot: nil (nothing to say), or "worn", "missing", "better" and, for "better",
-- the item in the bags and its gain (nil for the list's own piece).
function Marks.SheetState(inv)
    local sh = Shared()
    local list = sh.ActiveList()
    local slot = ListSlot(inv)
    if not (list and slot and list.items[slot]) then return nil end
    local worn = WornAt(inv)
    -- Rings and trinkets: either of the list's two may sit in either slot.
    local pair = (slot == 11 or slot == 12) and { 11, 12 } or (slot == 13 or slot == 14) and { 13, 14 } or { slot }
    local piece = list.items[slot].id
    if #pair == 2 then
        local wornIDs = { [WornAt(sh.INV_SLOT[pair[1]]) or 0] = true, [WornAt(sh.INV_SLOT[pair[2]]) or 0] = true }
        for _, s in ipairs(pair) do
            local p = list.items[s]
            if p and p.id == worn then return "worn" end
        end
        -- This slot stands for the pair's piece not worn in either: its own first.
        if wornIDs[piece] then
            for _, s in ipairs(pair) do
                local p = list.items[s]
                if p and not wornIDs[p.id] then piece = p.id end
            end
        end
    elseif worn == piece then
        return "worn"
    end
    if InBags(piece) then return "better", piece end
    local b = better[inv]
    if b then return "better", b.id, b.gain end
    return "missing"
end

-- ============================================================
-- The mark: one frame of ours per button of theirs
-- ============================================================
local marks = setmetatable({}, { __mode = "k" })   -- [their button] = our mark

local function Mark(host, anchor)
    local m = marks[host]
    if m then return m end
    local sh = Shared()
    m = CreateFrame("Frame", nil, host)
    m:SetFrameLevel(host:GetFrameLevel() + 6)
    m:SetAllPoints(anchor or host)
    -- The gold frame, just outside the icon.
    m.edges = {}
    for i = 1, 4 do
        local t = m:CreateTexture(nil, "OVERLAY")
        t:SetColorTexture(FT.gold[1], FT.gold[2], FT.gold[3], 1)
        m.edges[i] = t
    end
    m.edges[1]:SetPoint("TOPLEFT", -2, 2);     m.edges[1]:SetPoint("TOPRIGHT", 2, 2);       m.edges[1]:SetHeight(2)
    m.edges[2]:SetPoint("BOTTOMLEFT", -2, -2); m.edges[2]:SetPoint("BOTTOMRIGHT", 2, -2);   m.edges[2]:SetHeight(2)
    m.edges[3]:SetPoint("TOPLEFT", -2, 2);     m.edges[3]:SetPoint("BOTTOMLEFT", -2, -2);   m.edges[3]:SetWidth(2)
    m.edges[4]:SetPoint("TOPRIGHT", 2, 2);     m.edges[4]:SetPoint("BOTTOMRIGHT", 2, -2);   m.edges[4]:SetWidth(2)
    m.check = sh.CheckTexture(m, 16)
    m.diamond = sh.Diamond(m, 12)
    -- The game's own upgrade arrow: Forever's bags and equipment flyout show it.
    m.arrow = m:CreateTexture(nil, "OVERLAY")
    m.arrow:SetAtlas("bags-greenarrow")
    m.arrow:SetSize(16, 16)
    m.badge = m:CreateTexture(nil, "ARTWORK")
    m.badge:SetColorTexture(0.06, 0.04, 0.03, 0.88)
    m.text = m:CreateFontString(nil, "OVERLAY")
    sh.Font(m.text, 11)
    marks[host] = m
    return m
end

local function Hide(host)
    local m = marks[host]
    if m then m:Hide() end
end

-- kind: "check", "diamond", "arrow" or "text" (text, its colour); at `corner` of the icon.
local function Put(m, framed, kind, corner, x, y, text, color)
    for _, t in ipairs(m.edges) do t:SetShown(framed) end
    m.check:Hide(); m.diamond:Hide(); m.arrow:Hide(); m.badge:Hide(); m.text:Hide()
    local part = kind == "check" and m.check or kind == "diamond" and m.diamond or kind == "arrow" and m.arrow or m.text
    part:ClearAllPoints()
    part:SetPoint(corner, m, corner, x, y)
    part:Show()
    if kind == "text" then
        m.text:SetText(text)
        m.text:SetTextColor(color[1], color[2], color[3], 1)
        m.badge:ClearAllPoints()
        m.badge:SetPoint("TOPLEFT", m.text, "TOPLEFT", -2, 1)
        m.badge:SetPoint("BOTTOMRIGHT", m.text, "BOTTOMRIGHT", 2, -1)
        m.badge:Show()
    end
    m:Show()
end

-- ============================================================
-- Merchant
-- ============================================================
local merchantState = setmetatable({}, { __mode = "k" })   -- [their item button] = state, for the tooltip

local function Short(state)
    local sh = Shared()
    if state.currency then return ("-%d %s"):format(state.short, sh.CoinIcon(state.currency, 11)) end
    if state.item then
        return ("-%d |T%s:11:11:0:0|t"):format(state.short, C_Item.GetItemIconByID(state.item) or 134400)
    end
    local gold = floor(state.gold / 10000)
    return gold > 0 and ("-%dg"):format(gold) or ("-%ds"):format(max(1, floor(state.gold / 100)))
end

local function DrawMerchant(button, index, isBuyback, icon)
    local state
    if index and not isBuyback and Wanted("marksMerchant") then
        local id = GetMerchantItemID(index)
        if id and not _issecretvalue(id) then state = Marks.MerchantState(index, id) end
    end
    merchantState[button] = state
    if not state then return Hide(button) end
    local m = Mark(button, icon)
    if state.ok then
        Put(m, true, "check", "BOTTOMRIGHT", 4, -4)
    else
        Put(m, true, "text", "BOTTOMRIGHT", 3, -2, Short(state), RED)
    end
end

-- Blizzard's ten tiles (also EllesmereUI's skin of them).
local function OnMerchantInfo()
    local per = MERCHANT_ITEMS_PER_PAGE or 10
    local count = GetMerchantNumItems and GetMerchantNumItems() or 0
    local page = MerchantFrame and MerchantFrame.page or 1
    for i = 1, per do
        local button = _G["MerchantItem" .. i .. "ItemButton"]
        if button then
            local index = (page - 1) * per + i
            DrawMerchant(button, index <= count and index or nil, false)
        end
    end
end

local function OnBuybackInfo()
    for i = 1, MERCHANT_ITEMS_PER_PAGE or 10 do
        local button = _G["MerchantItem" .. i .. "ItemButton"]
        if button then DrawMerchant(button, nil, true) end
    end
end

-- EllesmereUI's own tiles and list (an expanded, searched, sorted or listed vendor).
local function OnEllesmereItem(button, index, _, icon, isBuyback)
    DrawMerchant(button, index, isBuyback, icon)
end

local function RefreshMerchant()
    if not (MerchantFrame and MerchantFrame:IsShown()) then return end
    if MerchantFrame.selectedTab == 2 then OnBuybackInfo() else OnMerchantInfo() end
    if EllesmereUI and EllesmereUI.RefreshMerchantItems then EllesmereUI.RefreshMerchantItems() end
end

-- ============================================================
-- Quest rewards
-- ============================================================
local REWARD_FRAMES = { "QuestInfoRewardsFrame", "MapQuestInfoRewardsFrame" }

local function DrawReward(button, icon, mark)
    if not mark then return Hide(button) end
    local m = Mark(button, icon)
    if mark.kind == "bis" then
        Put(m, false, "check", "TOPRIGHT", 5, 5)
    else
        Put(m, false, "text", "TOPRIGHT", 6, 4, ("+%d"):format(mark.gain), GREEN)
    end
end

-- Blizzard's quest window and the quest log's details (the map's).
local function OnQuestInfo()
    for _, name in ipairs(REWARD_FRAMES) do
        local frame = _G[name]
        for _, button in ipairs(frame and frame.RewardButtons or {}) do Hide(button) end
    end
    if not Wanted("marksQuests") then return end
    local frame = QuestInfoFrame and QuestInfoFrame.rewardsFrame
    if not (frame and frame.RewardButtons) then return end
    local questLog = QuestInfoFrame.questLog
    local choices = {}
    for _, button in ipairs(frame.RewardButtons) do
        if button:IsShown() and button.type == "choice" and button.objectType == "item" then
            local link = questLog and GetQuestLogItemLink("choice", button:GetID())
                or not questLog and GetQuestItemLink("choice", button:GetID())
            choices[#choices + 1] = { key = button, id = IDOfLink(link) }
        end
    end
    local got = Marks.RewardMarks(choices)
    for _, c in ipairs(choices) do DrawReward(c.key, c.key.Icon, got[c.key]) end
end

-- DialogueUI's quest window: its pooled item buttons.
local function OnDialogueRewards(frame)
    local pool = frame and frame.itemButtonPool
    if not (pool and pool.ProcessActiveObjects) then return end
    local wanted = Wanted("marksQuests")
    local choices = {}
    pool:ProcessActiveObjects(function(button)
        if wanted and button.type == "choice" and button.objectType == "item" then
            local id = button.itemID
            if not id or _issecretvalue(id) then id = button.index and IDOfLink(GetQuestItemLink("choice", button.index)) end
            choices[#choices + 1] = { key = button, id = id }
        else
            Hide(button)
        end
    end)
    local got = Marks.RewardMarks(choices)
    for _, c in ipairs(choices) do DrawReward(c.key, c.key.Icon, got[c.key]) end
end

-- ============================================================
-- Character sheet
-- ============================================================
-- Slot buttons by side: the mark goes on the outer corner.
local SHEET = {
    CharacterHeadSlot = "TOPLEFT", CharacterNeckSlot = "TOPLEFT", CharacterShoulderSlot = "TOPLEFT",
    CharacterBackSlot = "TOPLEFT", CharacterChestSlot = "TOPLEFT", CharacterWristSlot = "TOPLEFT",
    CharacterHandsSlot = "TOPRIGHT", CharacterWaistSlot = "TOPRIGHT", CharacterLegsSlot = "TOPRIGHT",
    CharacterFeetSlot = "TOPRIGHT", CharacterFinger0Slot = "TOPRIGHT", CharacterFinger1Slot = "TOPRIGHT",
    CharacterTrinket0Slot = "TOPRIGHT", CharacterTrinket1Slot = "TOPRIGHT",
    CharacterMainHandSlot = "TOPRIGHT", CharacterSecondaryHandSlot = "TOPRIGHT", CharacterRangedSlot = "TOPRIGHT",
}
local sheetState = setmetatable({}, { __mode = "k" })   -- [their slot button] = { id, gain }, for the tooltip

local function DrawSlot(button)
    local corner = SHEET[button:GetName() or ""]
    if not corner then return end
    local state, id, gain
    if Wanted("marksSheet") then state, id, gain = Marks.SheetState(button:GetID()) end
    sheetState[button] = state == "better" and { id = id, gain = gain } or nil
    if not state then return Hide(button) end
    local x = corner == "TOPLEFT" and -4 or 4
    Put(Mark(button), false, state == "worn" and "check" or state == "missing" and "diamond" or "arrow", corner, x, 4)
end

local function RefreshSheet()
    if not (CharacterFrame and CharacterFrame:IsShown()) then return end
    if Wanted("marksSheet") then Marks.ScanBags() end
    for name in pairs(SHEET) do
        local button = _G[name]
        if button then DrawSlot(button) end
    end
end

-- ============================================================
-- Tooltips: what a mark means, in words
-- ============================================================
local function OnTooltip(tooltip)
    if not on or tooltip ~= GameTooltip then return end
    local owner = tooltip:GetOwner()
    if not owner then return end
    local sh = Shared()
    local state = merchantState[owner]
    if state and not state.ok then
        local what
        if state.currency then what = ("%d more %s"):format(state.short, sh.CurrencyInfo(state.currency).name)
        elseif state.item then what = ("%d more %s"):format(state.short, sh.ItemName(state.item))
        else what = GetCoinTextureString and GetCoinTextureString(state.gold) .. " more" or (floor(state.gold / 10000) .. "g more") end
        tooltip:AddLine("You need " .. what, RED[1], RED[2], RED[3], true)
        return
    end
    local b = sheetState[owner]
    if b then
        local line = b.gain and ("In your bags: %s, +%d EP"):format(sh.ItemName(b.id), max(1, Route.Round(b.gain)))
            or ("In your bags: %s (BiS)"):format(sh.ItemName(b.id))
        tooltip:AddLine(line, GREEN[1], GREEN[2], GREEN[3], true)
    end
end

-- DialogueUI's own item tooltip gets the list's lines, as the game's does.
local function OnDialogueTooltip(tooltip, itemID)
    if not on or not itemID or _issecretvalue(itemID) then return false end
    local db = BR:GetDB()
    if not (db and db.tooltip) then return false end
    return Shared().ItemLines(tooltip, itemID)
end

-- ============================================================
-- On and off
-- ============================================================
local events

local function OnEvent()
    RefreshMerchant()
    RefreshSheet()
end

local hooked = false
local function Hook()
    if hooked then return end
    hooked = true
    if MerchantFrame_UpdateMerchantInfo then hooksecurefunc("MerchantFrame_UpdateMerchantInfo", OnMerchantInfo) end
    if MerchantFrame_UpdateBuybackInfo then hooksecurefunc("MerchantFrame_UpdateBuybackInfo", OnBuybackInfo) end
    if EllesmereUI and EllesmereUI.RegisterMerchantItemCallback then
        EllesmereUI.RegisterMerchantItemCallback("SuspicionsPack_BisRoute", SP.Perf.Wrap("BisRoute", "EllesmereMerchant", OnEllesmereItem))
    end
    if QuestInfo_Display then hooksecurefunc("QuestInfo_Display", OnQuestInfo) end
    if DUIQuestFrame and DUIQuestFrame.FormatRewards then hooksecurefunc(DUIQuestFrame, "FormatRewards", OnDialogueRewards) end
    if DialogueUIAPI and DialogueUIAPI.AddItemTooltipProcessorExternal then
        DialogueUIAPI.AddItemTooltipProcessorExternal(SP.Perf.Wrap("BisRoute", "DialogueTooltip", OnDialogueTooltip))
    end
    if PaperDollItemSlotButton_Update then hooksecurefunc("PaperDollItemSlotButton_Update", DrawSlot) end
    if CharacterFrame then CharacterFrame:HookScript("OnShow", SP.Perf.Wrap("BisRoute", "CharacterFrame.OnShow", RefreshSheet)) end
    if TooltipDataProcessor then
        TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, SP.Perf.Wrap("BisRoute", "marks tooltip", OnTooltip))
    end
end

-- Everything shown again: the list, a piece or a setting changed.
function Marks.Refresh()
    RefreshMerchant()
    RefreshSheet()
    local frame = QuestInfoFrame and QuestInfoFrame.rewardsFrame
    if frame and frame:IsVisible() then OnQuestInfo() end
    if DUIQuestFrame and DUIQuestFrame:IsShown() then OnDialogueRewards(DUIQuestFrame) end
end

function Marks.Activate()
    on = true
    Hook()
    if not events then
        events = CreateFrame("Frame")
        events:SetScript("OnEvent", SP.Perf.WrapEvent("BisRoute", OnEvent))
    end
    events:RegisterEvent("BAG_UPDATE_DELAYED")
    events:RegisterEvent("PLAYER_EQUIPMENT_CHANGED")
    events:RegisterEvent("CURRENCY_DISPLAY_UPDATE")
    events:RegisterEvent("PLAYER_MONEY")
    Marks.Refresh()
end

function Marks.Deactivate()
    on = false
    if events then events:UnregisterAllEvents() end
    for _, m in pairs(marks) do m:Hide() end
    wipe(better)
end
