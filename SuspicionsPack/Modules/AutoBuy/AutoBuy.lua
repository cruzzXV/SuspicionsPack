-- SuspicionsPack — AutoBuy Module
-- Vendor flow : silent, instant, on MERCHANT_SHOW.
-- AH flow     : scan bags → show list panel with per-item Buy buttons.
local SP = SuspicionsPack

local AutoBuy = SP:NewSPModule("AutoBuy", "autoBuy")
SP.AutoBuy = AutoBuy

-- AutoBuy's settings are PER CHARACTER (item lists differ from alt to alt), so
-- they live in SP.GetCharDB(), not the shared profile. ModuleMixin:GetDB()
-- reads SP.GetDB()[dbKey] -- the profile -- which is the wrong table here, and
-- IsOn()/Refresh() would read an `enabled` flag that never gets written.
function AutoBuy:GetDB()
    return SP.GetCharDB().autoBuy
end

-- ============================================================
-- Preset items
-- ============================================================
AutoBuy.PresetItems = {
    -- ── Flasks ──────────────────────────────────────────────────────────
    { id = 241323, q2 = 241322, buy = 10, cat = "flask",        name = "Flask of the Magisters" },
    { id = 241325, q2 = 241324, buy = 10, cat = "flask",        name = "Flask of the Blood Knights" },
    { id = 241327, q2 = 241326, buy = 10, cat = "flask",        name = "Flask of the Shattered Sun" },
    { id = 241321, q2 = 241320, buy = 10, cat = "flask",        name = "Flask of Thalassian Resistance" },

    -- ── Health/Mana Potions ──────────────────────────────────────────────
    -- Palier courant en tête, la version précédente juste dessous : c'est le même
    -- soin, et la liste se lit mieux du plus récent au plus ancien.
    { id = 271884, q2 = 271883, buy = 20, cat = "healthpotion", name = "Concentrated Silvermoon Health Potion" },
    { id = 241305, q2 = 241304, buy = 20, cat = "healthpotion", name = "Silvermoon Health Potion" },
    { id = 241301, q2 = 241300, buy = 20, cat = "healthpotion", name = "Lightfused Mana Potion" },
    { id = 241299, q2 = 241298, buy = 10, cat = "healthpotion", name = "Amani Extract" },
    { id = 241287, q2 = 241286, buy = 10, cat = "healthpotion", name = "Light's Preservation" },

    -- ── Combat Potions ───────────────────────────────────────────────────
    { id = 241309, q2 = 241308, buy = 10, cat = "combatpotion", name = "Light's Potential" },
    { id = 241303, q2 = 241302, buy = 10, cat = "combatpotion", name = "Void-Shrouded Tincture" },
    { id = 241289, q2 = 241288, buy = 10, cat = "combatpotion", name = "Potion of Recklessness" },
    { id = 241293, q2 = 241292, buy = 10, cat = "combatpotion", name = "Draught of Rampant Abandon" },
    { id = 241295, q2 = 241294, buy = 10, cat = "combatpotion", name = "Potion of Devoured Dreams" },
    { id = 241297, q2 = 241296, buy = 10, cat = "combatpotion", name = "Potion of Zealotry" },
    { id = 241339, q2 = 241338, buy = 10, cat = "combatpotion", name = "Enlightenment Tonic" },

    -- ── Augment Runes ────────────────────────────────────────────────────
    { id = 259085,              buy = 20, cat = "rune",         name = "Void-Touched Augment Rune" },

    -- ── Weapon Oils ──────────────────────────────────────────────────────
    { id = 243733, q2 = 243734, buy = 10, cat = "oil",         name = "Thalassian Phoenix Oil" },
    { id = 243735, q2 = 243736, buy = 10, cat = "oil",         name = "Oil of Dawn" },
    { id = 243737, q2 = 243738, buy = 10, cat = "oil",         name = "Smuggler's Enchanted Edge" },

    -- ── Individual Food ──────────────────────────────────────────────────
    { id = 242274,              buy = 20, cat = "food",        name = "Champion's Bento" },
    { id = 242275,              buy = 20, cat = "food",        name = "Royal Roast" },

    -- ── Raid Feasts ──────────────────────────────────────────────────────
    { id = 255845,              buy = 5,  cat = "food",        name = "Silvermoon Parade" },
    { id = 255846,              buy = 5,  cat = "food",        name = "Harandar Celebration" },
    { id = 242272,              buy = 5,  cat = "food",        name = "Quel'dorei Medley" },
    { id = 242273,              buy = 5,  cat = "food",        name = "Blooming Feast" },
}

-- ============================================================
-- Constants
-- ============================================================
local BLANK    = SP.BLANK
local FONT     = "Interface\\AddOns\\SuspicionsPack\\Media\\Fonts\\Expressway.ttf"
local ROW_H  = 24
local SHOP_W = 340

-- ============================================================
-- Helpers
--
-- GetDB stays a file-local as well as a module method: BuildBuyList below is a
-- plain local function with no `self` to reach the module through.
-- ============================================================
local function GetDB()
    return SP.GetCharDB().autoBuy
end

local function GetReagentQualityIconMarkup(itemID)
    if not C_TradeSkillUI or not C_TradeSkillUI.GetItemReagentQualityInfo then return "" end
    local qualityInfo = C_TradeSkillUI.GetItemReagentQualityInfo(itemID)
    if not qualityInfo or not qualityInfo.iconSmall then return "" end
    return CreateAtlasMarkup(qualityInfo.iconSmall, 28, 28)
end

-- One snapshot per list or vendor visit. Take it only when the first
-- enabled preset actually needs a count. Confirmation uses a fresh one.
local function GetBagCount(id, counts)
    if counts.scanned then return counts[id] or 0 end
    for bag = 0, 4 do
        for slot = 1, C_Container.GetContainerNumSlots(bag) do
            local info = C_Container.GetContainerItemInfo(bag, slot)
            if info and info.itemID then
                counts[info.itemID] = (counts[info.itemID] or 0) + (info.stackCount or 1)
            end
        end
    end
    counts.scanned = true
    return counts[id] or 0
end

local function ResolveItemID(preset, entry)
    -- Fully explicit: use Q2 id only when quality is exactly 2
    if preset.q2 and entry and entry.quality == 2 then
        return preset.q2
    end
    return preset.id
end

-- Same bounds as the options page. Corrupt character data must never feed
-- an unbounded vendor loop or a fractional quantity to the auction house.
local function ValidQty(n)
    return type(n) == "number" and n >= 0 and n <= 9999 and n == math.floor(n)
end

local function Order(entry, preset, counts)
    if type(entry) ~= "table" or entry.enabled ~= true then return end
    local threshold, amount = entry.quantity, entry.buyQty
    if threshold == nil then threshold = preset.buy end
    if amount == nil then amount = preset.buy end
    if not ValidQty(threshold) or not ValidQty(amount) or threshold == 0 then return end
    local id = ResolveItemID(preset, entry)
    local have = GetBagCount(id, counts)
    if have >= threshold then return end
    if amount == 0 then amount = threshold - have end
    return id, amount, have, threshold
end

-- The modern merchant API returns a record. Retain the old tuple only on
-- clients without the namespaced API. Never spend an additional currency.
local function DoBuy(i, need)
    local batchSize, stock, purchasable, extra
    if C_MerchantFrame and C_MerchantFrame.GetItemInfo then
        local info = C_MerchantFrame.GetItemInfo(i)
        if not info then return end
        batchSize, stock = info.stackCount, info.numAvailable
        purchasable, extra = info.isPurchasable, info.hasExtendedCost
    elseif GetMerchantItemInfo then
        local _, _, _, batch, available, allowed, _, cost = GetMerchantItemInfo(i)
        batchSize, stock, purchasable, extra = batch, available, allowed, cost
    else
        return
    end
    if purchasable == false or extra then return end
    if stock and stock >= 0 then need = math.min(need, stock) end
    -- BuyMerchantItem takes individual items, capped by the merchant stack.
    local limit = GetMerchantItemMaxStack and GetMerchantItemMaxStack(i)
    if type(limit) ~= "number" or limit < 1 then
        limit = math.max(1, batchSize or 1)
    end
    while need > 0 do
        local amount = math.min(limit, need)
        BuyMerchantItem(i, amount)
        need = need - amount
    end
end

-- Refresh one row in place, both when building the list and at confirmation.
-- Other rows can have outstanding purchases that must not be reset.
local function UpdateOrder(preset, db, counts, row)
    if not db or not db.enabled or type(db.items) ~= "table" then return end
    local id, qty, have, threshold = Order(db.items[preset.id], preset, counts)
    if not id then return end
    row = row or { preset = preset }
    row.itemID, row.need, row.have, row.target = id, qty, have, threshold
    row.name = C_Item.GetItemInfo(id) or preset.name or ("Item " .. id)
    return row
end

local function Recheck(row, qty)
    local id = row.itemID
    if not UpdateOrder(row.preset, GetDB(), {}, row) then
        row.hidden = true
        return false
    end
    return row.itemID == id and row.need == qty
end

local function BuildBuyList()
    local db  = GetDB()
    local out, counts = {}, {}
    for _, preset in ipairs(AutoBuy.PresetItems) do
        local row = UpdateOrder(preset, db, counts)
        if row then out[#out + 1] = row end
    end
    return out
end

-- ============================================================
-- State
-- ============================================================
local items            = {}    -- current buy list (same shape as BuildBuyList output + .hidden)
local pendingShow
local Commodity = SP.Commodity
local RefreshList

local function Purchased(item, qty)
    item.have = item.have + qty
    item.purchased = true
    local list = items
    C_Timer.After(2, function()
        if list ~= items then return end
        item.hidden = true
        item.purchased = nil
        RefreshList()
    end)
end

-- ============================================================
-- MakeTextBtn
-- ============================================================
local function MakeTextBtn(parent, label, r, g, b, tooltip)
    local btn = CreateFrame("Button", nil, parent, "BackdropTemplate")
    btn:SetBackdrop({ bgFile = BLANK, edgeFile = BLANK, edgeSize = 1 })
    btn:SetBackdropColor(r * 0.12, g * 0.12, b * 0.12, 0.85)
    btn:SetBackdropBorderColor(r, g, b, 0.45)

    local fs = btn:CreateFontString(nil, "OVERLAY")
    fs:SetFont(FONT, 9, "")
    fs:SetText(label)
    fs:SetTextColor(r, g, b, 1)
    fs:SetAllPoints()
    fs:SetJustifyH("CENTER")
    btn._fs = fs
    btn._r, btn._g, btn._b = r, g, b

    btn:SetScript("OnEnter", function(self)
        if not self:IsEnabled() then return end
        self:SetBackdropBorderColor(r, g, b, 0.95)
        self:SetBackdropColor(r * 0.24, g * 0.24, b * 0.24, 0.95)
        fs:SetTextColor(1, 1, 1, 1)
        if tooltip then
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetText(tooltip)
            GameTooltip:Show()
        end
    end)
    btn:SetScript("OnLeave", function(self)
        local enabled = self:IsEnabled()
        self:SetBackdropBorderColor(r, g, b, enabled and 0.45 or 0.18)
        self:SetBackdropColor(r * 0.12, g * 0.12, b * 0.12, enabled and 0.85 or 0.35)
        fs:SetTextColor(r, g, b, enabled and 1 or 0.35)
        if tooltip then GameTooltip:Hide() end
    end)

    return btn
end

local function SetBtnEnabled(btn, enabled)
    local r, g, b = btn._r, btn._g, btn._b
    if enabled then
        btn:Enable()
        btn:SetBackdropBorderColor(r, g, b, 0.45)
        btn:SetBackdropColor(r * 0.12, g * 0.12, b * 0.12, 0.85)
        btn._fs:SetTextColor(r, g, b, 1)
    else
        btn:Disable()
        btn:SetBackdropBorderColor(r, g, b, 0.18)
        btn:SetBackdropColor(r * 0.12, g * 0.12, b * 0.12, 0.35)
        btn._fs:SetTextColor(r, g, b, 0.35)
    end
end

-- ============================================================
-- Row pool  (Buy button only)
-- ============================================================
local rowPool = {}

local function GetRow(idx, content)
    local row = rowPool[idx]
    if row then
        row:ClearAllPoints()
        row:SetParent(content)
        return row
    end

    local T = SP.Theme

    row = CreateFrame("Frame", nil, content)
    row:SetHeight(ROW_H)

    -- [Buy] button — declared first so everything else anchors to it
    local bBtn = MakeTextBtn(row, "Buy",
        T.success[1], T.success[2], T.success[3], "Buy from the Auction House")
    bBtn:SetSize(38, ROW_H - 6)
    bBtn:SetPoint("RIGHT", row, "RIGHT", -2, 0)
    row.buyBtn = bBtn

    -- Quality icon — fixed frame just left of Buy, independent of name length
    local qualIconFrame = CreateFrame("Frame", nil, row)
    qualIconFrame:SetSize(28, 28)
    qualIconFrame:SetPoint("RIGHT", bBtn, "LEFT", -6, 0)
    qualIconFrame:Hide()
    local qualIconTex = qualIconFrame:CreateTexture(nil, "ARTWORK")
    qualIconTex:SetAllPoints()
    row.qualIconFrame = qualIconFrame
    row.qualIconTex   = qualIconTex

    -- Quantity: N/M — right-aligned, just left of quality icon
    local qtyFS = row:CreateFontString(nil, "OVERLAY")
    qtyFS:SetFont(FONT, 10, "OUTLINE")
    qtyFS:SetPoint("RIGHT", qualIconFrame, "LEFT", -4, 0)
    qtyFS:SetWidth(52)
    qtyFS:SetJustifyH("RIGHT")
    qtyFS:SetTextColor(T.accent[1], T.accent[2], T.accent[3], 1)
    row.qtyFS = qtyFS

    -- Item icon — 20×20 on the LEFT
    local icon = row:CreateTexture(nil, "ARTWORK")
    icon:SetSize(ROW_H - 4, ROW_H - 4)   -- 20×20
    icon:SetPoint("LEFT", row, "LEFT", 3, 0)
    icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    row.icon = icon
    -- The row is pooled. A late reply for its previous item must never
    -- replace the texture of the item currently bound to this button.
    row:SetScript("OnEvent", SP.Perf.WrapEvent("AutoBuy", function(self, _, id)
        if id ~= self.itemID then return end
        self:UnregisterEvent("GET_ITEM_INFO_RECEIVED")
        local tex = select(10, C_Item.GetItemInfo(id))
        if tex then self.icon:SetTexture(tex) end
    end))
    row:SetScript("OnHide", function(self)
        self:UnregisterEvent("GET_ITEM_INFO_RECEIVED")
    end)

    -- Item name — stretches from item icon to just before qty, truncates naturally
    local nameFS = row:CreateFontString(nil, "OVERLAY")
    nameFS:SetFont(FONT, 10, "OUTLINE")
    nameFS:SetPoint("LEFT",  icon,  "RIGHT", 4,  0)
    nameFS:SetPoint("RIGHT", qtyFS, "LEFT",  -4, 0)
    nameFS:SetJustifyH("LEFT")
    nameFS:SetWordWrap(false)
    row.nameFS = nameFS

    -- Alternating row background
    local bg = row:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetTexture(BLANK)
    bg:SetVertexColor(1, 1, 1, 0)
    row.altBg = bg

    -- Separator line at row bottom
    local sep = row:CreateTexture(nil, "BACKGROUND", nil, -1)
    sep:SetHeight(1)
    sep:SetPoint("BOTTOMLEFT",  row, "BOTTOMLEFT",  0, 0)
    sep:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", 0, 0)
    sep:SetTexture(BLANK)
    sep:SetVertexColor(T.border[1], T.border[2], T.border[3], 0.4)

    -- Full item tooltip on hover
    row:EnableMouse(true)
    row:SetScript("OnEnter", function(self)
        if self.itemID then
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetItemByID(self.itemID)
            GameTooltip:Show()
        end
    end)
    row:SetScript("OnLeave", function() GameTooltip:Hide() end)

    rowPool[idx] = row
    return row
end

-- ============================================================
-- Main popup frame  (centered on AH)
-- ============================================================
local function MakeListFrame()
    if AutoBuy._listFrame then return AutoBuy._listFrame end

    local T = SP.Theme
    local CONTENT_W = SHOP_W - 12

    local f = CreateFrame("Frame", "SP_AutoBuyFrame", UIParent, "BackdropTemplate")
    f:SetWidth(SHOP_W)
    f:SetFrameStrata("DIALOG")   -- floats above the AH
    f:SetFrameLevel(100)
    f:SetClampedToScreen(true)
    f:Hide()
    -- Body: slightly transparent, header/footer are solid
    f:SetBackdrop({ bgFile = BLANK, edgeFile = BLANK, edgeSize = 1 })
    f:SetBackdropColor(T.bgDark[1], T.bgDark[2], T.bgDark[3], 0.80)
    f:SetBackdropBorderColor(T.border[1], T.border[2], T.border[3], 1)

    f:EnableMouse(true)
    f:EnableMouseWheel(true)
    f:SetMovable(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop",  f.StopMovingOrSizing)

    -- ── Title bar ─────────────────────────────────────────────
    local titleBar = CreateFrame("Frame", nil, f, "BackdropTemplate")
    titleBar:SetHeight(28)
    titleBar:SetPoint("TOPLEFT",  f, "TOPLEFT",  0, 0)
    titleBar:SetPoint("TOPRIGHT", f, "TOPRIGHT", 0, 0)
    titleBar:SetBackdrop({ bgFile = BLANK, edgeFile = BLANK, edgeSize = 1 })
    titleBar:SetBackdropColor(T.bgMedium[1], T.bgMedium[2], T.bgMedium[3], 1)
    titleBar:SetBackdropBorderColor(T.border[1], T.border[2], T.border[3], 1)

    local accentLine = titleBar:CreateTexture(nil, "OVERLAY")
    accentLine:SetHeight(2)
    accentLine:SetPoint("BOTTOMLEFT",  titleBar, "BOTTOMLEFT",  0, 0)
    accentLine:SetPoint("BOTTOMRIGHT", titleBar, "BOTTOMRIGHT", 0, 0)
    accentLine:SetTexture(BLANK)
    accentLine:SetVertexColor(T.accent[1], T.accent[2], T.accent[3], 0.85)

    -- SP Logo overflowing top-left
    local logo = CreateFrame("Frame", nil, f)
    logo:SetSize(44, 44)
    logo:SetPoint("TOPLEFT", f, "TOPLEFT", -11, 11)
    logo:SetFrameLevel(f:GetFrameLevel() + 2)
    local logoTex = logo:CreateTexture(nil, "ARTWORK")
    logoTex:SetAllPoints()
    logoTex:SetTexture("Interface\\AddOns\\SuspicionsPack\\Media\\Icons\\icon128x128.png")
    logoTex:SetVertexColor(T.accent[1], T.accent[2], T.accent[3], 0.9)

    local _accentHex = string.format("%02x%02x%02x",
        math.floor(T.accent[1] * 255),
        math.floor(T.accent[2] * 255),
        math.floor(T.accent[3] * 255))

    local titleFS = titleBar:CreateFontString(nil, "OVERLAY")
    titleFS:SetFont(FONT, 13, "OUTLINE")
    titleFS:SetPoint("LEFT", titleBar, "LEFT", 35, 0)
    titleFS:SetText("|cff".._accentHex.."Auto|r|cffffffffBuy|r")

    -- Close ×
    local closeFS_dim  = "|cff666666×|r"
    local closeFS_high = "|cffffffff×|r"
    local closeBtnMain = CreateFrame("Button", nil, titleBar)
    closeBtnMain:SetSize(22, 22)
    closeBtnMain:SetPoint("RIGHT", titleBar, "RIGHT", -5, 0)
    local closeTxtMain = closeBtnMain:CreateFontString(nil, "OVERLAY")
    closeTxtMain:SetFont(FONT, 15, "")
    closeTxtMain:SetText(closeFS_dim)
    closeTxtMain:SetAllPoints()
    closeBtnMain:SetScript("OnClick",  function() f:Hide() end)
    closeBtnMain:SetScript("OnEnter",  function() closeTxtMain:SetText(closeFS_high) end)
    closeBtnMain:SetScript("OnLeave",  function() closeTxtMain:SetText(closeFS_dim) end)

    -- ── Content area (no scroll — all rows visible) ───────────
    local content = CreateFrame("Frame", nil, f)
    content:SetPoint("TOPLEFT",  f, "TOPLEFT",  6, -32)
    content:SetPoint("TOPRIGHT", f, "TOPRIGHT", -6, -32)
    content:SetWidth(CONTENT_W)
    content:SetHeight(1)

    f.content = content

    -- ── Footer ────────────────────────────────────────────────
    local footer = CreateFrame("Frame", nil, f, "BackdropTemplate")
    footer:SetHeight(18)
    footer:SetPoint("BOTTOMLEFT",  f, "BOTTOMLEFT",  0, 0)
    footer:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", 0, 0)
    footer:SetBackdrop({ bgFile = BLANK, edgeFile = BLANK, edgeSize = 1 })
    footer:SetBackdropColor(T.bgMedium[1], T.bgMedium[2], T.bgMedium[3], 1)
    footer:SetBackdropBorderColor(T.border[1], T.border[2], T.border[3], 1)

    local footerLbl = footer:CreateFontString(nil, "OVERLAY")
    footerLbl:SetFont(FONT, 9, "")
    footerLbl:SetPoint("LEFT", footer, "LEFT", 8, 0)
    footerLbl:SetText("Suspicion's Pack  ·  AutoBuy")
    footerLbl:SetTextColor(T.textMuted[1], T.textMuted[2], T.textMuted[3], 0.6)

    AutoBuy._listFrame = f
    return f
end

-- ============================================================
-- Refresh rows inside the list frame
-- ============================================================
RefreshList = function()
    local f = AutoBuy._listFrame
    if not f or not f:IsShown() then return end

    local T      = SP.Theme
    local content = f.content
    local ahOpen  = AuctionHouseFrame and AuctionHouseFrame:IsShown()

    -- Resolve names
    for _, item in ipairs(items) do
        if not item.name then
            item.name = C_Item.GetItemInfo(item.itemID) or ("item:" .. item.itemID)
        end
    end

    -- Hide all pooled rows
    for _, r in ipairs(rowPool) do r:Hide() end

    local idx = 0
    local y   = 0

    for _, item in ipairs(items) do
        if not item.hidden then
            idx = idx + 1
            local row = GetRow(idx, content)
            row:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -y)
            row:SetWidth(content:GetWidth())
            row:Show()
            row.itemID = item.itemID

            -- Alternating row shading
            row.altBg:SetVertexColor(1, 1, 1, idx % 2 == 0 and 0.05 or 0)

            -- Icon (async load if not yet cached)
            local capturedID = item.itemID
            local _, _, quality, _, _, _, _, _, _, texture = C_Item.GetItemInfo(capturedID)
            if texture then
                row.icon:SetTexture(texture)
                row.icon:Show()
            else
                -- Show question-mark placeholder while we wait for data
                row.icon:SetTexture("Interface\\Icons\\INV_Misc_QuestionMark")
                row.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
                row.icon:Show()
                row:RegisterEvent("GET_ITEM_INFO_RECEIVED")
                C_Item.RequestLoadItemDataByID(capturedID)
            end

            -- Name with quality colour (icon lives in a separate fixed frame, not inline)
            local color   = quality and select(4, C_Item.GetItemQualityColor(quality)) or "ffffffff"
            local nameStr = ("|c%s%s|r"):format(color, item.name)
            row.nameFS:SetText(nameStr)

            -- Quality icon — drawn in dedicated frame to the left of Buy button
            local qualInfo = C_TradeSkillUI and C_TradeSkillUI.GetItemReagentQualityInfo
                and C_TradeSkillUI.GetItemReagentQualityInfo(capturedID)
            if qualInfo and qualInfo.iconSmall then
                row.qualIconTex:SetAtlas(qualInfo.iconSmall, false)
                row.qualIconFrame:Show()
            else
                row.qualIconFrame:Hide()
            end

            -- Qty: ready-check green checkmark after purchase, "N/M" otherwise
            -- NOTE: Expressway font has no unicode symbols — use |T texture notation instead
            if item.purchased then
                row.qtyFS:SetText("|TInterface\\RaidFrame\\ReadyCheck-Ready:14:14|t")
                row.qtyFS:SetTextColor(1, 1, 1, 1)
            else
                row.qtyFS:SetText(("%d|cff888888/|r%d"):format(item.have, item.target))
                row.qtyFS:SetTextColor(T.accent[1], T.accent[2], T.accent[3], 1)
            end

            -- Buy button
            local capturedItem = item
            SetBtnEnabled(row.buyBtn, ahOpen and not Commodity.Busy() and not item.purchased)
            row.buyBtn:SetScript("OnClick", function()
                local icon = GetReagentQualityIconMarkup(capturedItem.itemID)
                local label = capturedItem.name .. (icon ~= "" and " " .. icon or "")
                local c = SP.Theme.accent
                local title = ("|cff%02x%02x%02xAuto|r|cffffffffBuy|r"):format(
                    math.floor(c[1] * 255), math.floor(c[2] * 255), math.floor(c[3] * 255))
                Commodity.Start(AutoBuy, capturedItem, capturedItem.need, title, label)
            end)

            y = y + ROW_H
        end
    end

    -- Empty-state placeholder
    if idx == 0 then
        local row = GetRow(1, content)
        row:SetPoint("TOPLEFT", content, "TOPLEFT", 0, 0)
        row:SetWidth(content:GetWidth())
        row:Show()
        row.itemID = nil
        row.icon:Hide()
        row.qualIconFrame:Hide()
        row.altBg:SetVertexColor(1, 1, 1, 0)
        row.nameFS:SetText("|cff444444All items stocked — nothing to buy|r")
        row.qtyFS:SetText("")
        row.buyBtn:SetScript("OnClick", nil)
        SetBtnEnabled(row.buyBtn, false)
        y = ROW_H
    end

    content:SetHeight(math.max(y, 1))
end

-- ============================================================
-- Show or hide the popup, centered on the AH frame
-- ============================================================
Commodity.Register(AutoBuy, RefreshList, Purchased, Recheck)

local function ShowIfNeeded()
    if not AuctionHouseFrame or not AuctionHouseFrame:IsShown() then return end

    local visibleCount = 0
    for _, item in ipairs(items) do
        if not item.hidden then visibleCount = visibleCount + 1 end
    end

    if visibleCount > 0 then
        local f = MakeListFrame()
        f:ClearAllPoints()

        -- Dynamic height: header(28) + all rows + footer(18), no cap
        local HEADER_H = 28
        local FOOTER_H = 18
        local PAD_V    = 4
        local totalH   = HEADER_H + PAD_V + (visibleCount * ROW_H) + PAD_V + FOOTER_H
        f:SetHeight(totalH)

        -- Center on the AH frame
        f:SetPoint("CENTER", AuctionHouseFrame, "CENTER", 0, 0)
        f:Show()
        RefreshList()
    else
        if AutoBuy._listFrame then AutoBuy._listFrame:Hide() end
    end
end

-- ============================================================
-- Activate / Deactivate
--
-- Called by the GUI enable toggle and by ModuleMixin:Refresh(). Refresh,
-- OnEnable and OnDisable all come from ModuleMixin -- see Core/Module.lua.
-- MERCHANT_SHOW used to be registered unconditionally in OnEnable, so a
-- switched-off AutoBuy still woke up at every vendor.
-- ============================================================
function AutoBuy:Activate()
    if not self:IsOn() then return end

    self:RegisterEvent("MERCHANT_SHOW",        "OnMerchantShow")
    self:RegisterEvent("AUCTION_HOUSE_SHOW",   "OnAuctionHouseShow")
    self:RegisterEvent("AUCTION_HOUSE_CLOSED", "OnAuctionHouseClosed")
end

function AutoBuy:Deactivate()
    self:UnregisterEvent("MERCHANT_SHOW")
    self:UnregisterEvent("AUCTION_HOUSE_SHOW")
    self:UnregisterEvent("AUCTION_HOUSE_CLOSED")

    if pendingShow then pendingShow:Cancel(); pendingShow = nil end
    if AutoBuy._listFrame then AutoBuy._listFrame:Hide() end
    Commodity.Abort(AutoBuy, true)
    items = {}
end

-- ============================================================
-- Vendor (silent, instant)
-- ============================================================
function AutoBuy:OnMerchantShow()
    local db = GetDB()
    if not db or not db.enabled or type(db.items) ~= "table" then return end
    local counts, offers = {}, nil
    for _, item in ipairs(AutoBuy.PresetItems) do
        local id, qty = Order(db.items[item.id], item, counts)
        if id then
            if not offers then
                offers = {}
                for i = 1, GetMerchantNumItems() do
                    local sold = GetMerchantItemID(i)
                    if sold and not offers[sold] then offers[sold] = i end
                end
            end
            if offers[id] then DoBuy(offers[id], qty) end
        end
    end
end

-- ============================================================
-- AH entry point
-- ============================================================
function AutoBuy:OnAuctionHouseShow()
    local db = GetDB()
    if not db or not db.enabled then return end
    -- Small delay to let the AH initialise
    if pendingShow then pendingShow:Cancel() end
    pendingShow = C_Timer.NewTimer(0.5, function()
        pendingShow = nil
        local db2 = GetDB()
        if not db2 or not db2.enabled then return end
        if not AuctionHouseFrame or not AuctionHouseFrame:IsShown() then return end
        if AutoBuy._listFrame and AutoBuy._listFrame:IsShown() then return end
        items = BuildBuyList()
        ShowIfNeeded()
    end)
end

function AutoBuy:OnAuctionHouseClosed()
    if pendingShow then pendingShow:Cancel(); pendingShow = nil end
    if AutoBuy._listFrame then AutoBuy._listFrame:Hide() end
    Commodity.Abort(AutoBuy, false)
    items = {}
end

