-- AutoBuy and CraftShopper share one auction-house quote. The price event
-- carries unit price and total, not the item ID. Never listen to it twice.
local SP = SuspicionsPack
local Commodity = {}
SP.Commodity = Commodity

local BLANK = SP.BLANK
local FONT = "Interface\\AddOns\\SuspicionsPack\\Media\\Fonts\\Expressway.ttf"
local clients = {}
local active, panel
local TIMEOUT = 15

function Commodity.Register(owner, repaint, onSuccess, recheck)
    clients[owner] = { repaint = repaint, onSuccess = onSuccess, recheck = recheck }
end

function Commodity.Busy()
    return active ~= nil
end

local function Repaint()
    for _, client in pairs(clients) do client.repaint() end
end

local function HouseOpen()
    return AuctionHouseFrame and AuctionHouseFrame:IsShown()
end

-- Construct the dialog and its regions just once. A hidden WoW frame still
-- lives for the rest of the session. Reset the quote-specific parts in Start.
local function CreatePanel()
    local T = SP.Theme
    local popup = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
    popup:SetSize(300, 160)
    popup:SetPoint("TOP", UIParent, "TOP", 0, -200)
    popup:SetFrameStrata("TOOLTIP")
    popup:EnableMouse(true)
    popup:SetMovable(true)
    popup:RegisterForDrag("LeftButton")
    popup:SetScript("OnDragStart", popup.StartMoving)
    popup:SetScript("OnDragStop",  popup.StopMovingOrSizing)
    popup:SetBackdrop({ bgFile = BLANK, edgeFile = BLANK, edgeSize = 1 })
    popup:SetBackdropColor(T.bgDark[1], T.bgDark[2], T.bgDark[3], 0.97)
    popup:SetBackdropBorderColor(T.border[1], T.border[2], T.border[3], 1)

    -- Title bar
    local titleBar = CreateFrame("Frame", nil, popup, "BackdropTemplate")
    titleBar:SetHeight(28)
    titleBar:SetPoint("TOPLEFT",  popup, "TOPLEFT",  0, 0)
    titleBar:SetPoint("TOPRIGHT", popup, "TOPRIGHT", 0, 0)
    titleBar:SetBackdrop({ bgFile = BLANK, edgeFile = BLANK, edgeSize = 1 })
    titleBar:SetBackdropColor(T.bgMedium[1], T.bgMedium[2], T.bgMedium[3], 1)
    titleBar:SetBackdropBorderColor(T.border[1], T.border[2], T.border[3], 1)

    local accentLine = titleBar:CreateTexture(nil, "OVERLAY")
    accentLine:SetHeight(2)
    accentLine:SetPoint("BOTTOMLEFT",  titleBar, "BOTTOMLEFT",  0, 0)
    accentLine:SetPoint("BOTTOMRIGHT", titleBar, "BOTTOMRIGHT", 0, 0)
    accentLine:SetTexture(BLANK)
    accentLine:SetVertexColor(T.accent[1], T.accent[2], T.accent[3], 0.85)

    local titleFS = titleBar:CreateFontString(nil, "OVERLAY")
    SP.SetFontSafe(titleFS, FONT, 12, "")
    titleFS:SetPoint("LEFT", titleBar, "LEFT", 10, 0)
    titleFS:SetTextColor(1, 1, 1, 1)

    local closeFS_dim  = "|cff666666×|r"
    local closeFS_high = "|cffffffff×|r"
    local closeBtn = CreateFrame("Button", nil, titleBar)
    closeBtn:SetSize(22, 22)
    closeBtn:SetPoint("RIGHT", titleBar, "RIGHT", -5, 0)
    local closeTxt = closeBtn:CreateFontString(nil, "OVERLAY")
    SP.SetFontSafe(closeTxt, FONT, 15, "")
    closeTxt:SetText(closeFS_dim)
    closeTxt:SetAllPoints()

    -- Body
    local bodyText = popup:CreateFontString(nil, "OVERLAY")
    SP.SetFontSafe(bodyText, FONT, 11, "")
    bodyText:SetPoint("TOP", popup, "TOP", 0, -44)
    bodyText:SetJustifyH("CENTER")
    bodyText:SetTextColor(0.9, 0.9, 0.9, 1)
    bodyText:SetText("Fetching price from server…")

    local timerFS = popup:CreateFontString(nil, "OVERLAY")
    SP.SetFontSafe(timerFS, FONT, 10, "")
    timerFS:SetPoint("TOP", bodyText, "BOTTOM", 0, -8)
    timerFS:SetJustifyH("CENTER")
    timerFS:SetTextColor(0.45, 0.45, 0.45, 1)

    local spinner = CreateFrame("Frame", nil, popup, "LoadingSpinnerTemplate")
    spinner:SetPoint("TOP", popup, "TOP", 0, -30)
    spinner:SetSize(20, 20)
    spinner:Show()

    -- Buy Now (success green)
    local confirmBtn = CreateFrame("Button", nil, popup, "BackdropTemplate")
    confirmBtn:SetSize(130, 26)
    confirmBtn:SetPoint("BOTTOMLEFT", popup, "BOTTOMLEFT", 10, 12)
    confirmBtn:SetBackdrop({ bgFile = BLANK, edgeFile = BLANK, edgeSize = 1 })
    confirmBtn:SetBackdropColor(T.success[1] * 0.18, T.success[2] * 0.18, T.success[3] * 0.18, 0.9)
    confirmBtn:SetBackdropBorderColor(T.success[1], T.success[2], T.success[3], 0.55)
    local confirmFS = confirmBtn:CreateFontString(nil, "OVERLAY")
    SP.SetFontSafe(confirmFS, FONT, 11, "")
    confirmFS:SetTextColor(T.success[1], T.success[2], T.success[3], 0.35)
    confirmFS:SetText("Buy Now")
    confirmFS:SetAllPoints()
    confirmFS:SetJustifyH("CENTER")
    confirmBtn:SetScript("OnEnter", function(self)
        if not self:IsEnabled() then return end
        self:SetBackdropBorderColor(T.success[1], T.success[2], T.success[3], 1)
        self:SetBackdropColor(T.success[1] * 0.28, T.success[2] * 0.28, T.success[3] * 0.28, 0.9)
        confirmFS:SetTextColor(1, 1, 1, 1)
    end)
    confirmBtn:SetScript("OnLeave", function(self)
        self:SetBackdropBorderColor(T.success[1], T.success[2], T.success[3], 0.55)
        self:SetBackdropColor(T.success[1] * 0.18, T.success[2] * 0.18, T.success[3] * 0.18, 0.9)
        confirmFS:SetTextColor(T.success[1], T.success[2], T.success[3], 1)
    end)
    confirmBtn:Disable()

    -- Cancel
    local cancelBtn = CreateFrame("Button", nil, popup, "BackdropTemplate")
    cancelBtn:SetSize(130, 26)
    cancelBtn:SetPoint("BOTTOMRIGHT", popup, "BOTTOMRIGHT", -10, 12)
    cancelBtn:SetBackdrop({ bgFile = BLANK, edgeFile = BLANK, edgeSize = 1 })
    cancelBtn:SetBackdropColor(T.bgMedium[1], T.bgMedium[2], T.bgMedium[3], 0.9)
    cancelBtn:SetBackdropBorderColor(T.border[1], T.border[2], T.border[3], 0.7)
    local cancelFS = cancelBtn:CreateFontString(nil, "OVERLAY")
    SP.SetFontSafe(cancelFS, FONT, 11, "")
    cancelFS:SetTextColor(0.75, 0.75, 0.75, 1)
    cancelFS:SetText(CANCEL)
    cancelFS:SetAllPoints()
    cancelFS:SetJustifyH("CENTER")
    cancelBtn:SetScript("OnEnter", function(self)
        self:SetBackdropBorderColor(T.border[1]+0.1, T.border[2]+0.1, T.border[3]+0.1, 1)
        cancelFS:SetTextColor(1, 1, 1, 1)
    end)
    cancelBtn:SetScript("OnLeave", function(self)
        self:SetBackdropBorderColor(T.border[1], T.border[2], T.border[3], 0.7)
        cancelFS:SetTextColor(0.75, 0.75, 0.75, 1)
    end)

    closeBtn:SetScript("OnClick",  function() cancelBtn:Click() end)
    closeBtn:SetScript("OnEnter",  function() closeTxt:SetText(closeFS_high) end)
    closeBtn:SetScript("OnLeave",  function() closeTxt:SetText(closeFS_dim) end)

    return { frame = popup, title = titleFS, body = bodyText, timer = timerFS,
        spinner = spinner, confirm = confirmBtn, confirmText = confirmFS,
        cancel = cancelBtn, cancelText = cancelFS }
end

local function Finish(request, cancel, success)
    if active ~= request then return end
    active = nil
    request.clock:Cancel()
    panel.frame:UnregisterAllEvents()
    panel.frame:Hide()
    panel.confirm:SetScript("OnClick", nil)
    panel.cancel:SetScript("OnClick", nil)
    -- Once a confirmation has been sent it cannot be cancelled by our UI.
    if cancel and not request.sent and not request.failed and HouseOpen() then
        C_AuctionHouse.CancelCommoditiesPurchase()
    end
    if success and not request.detached then
        clients[request.owner].onSuccess(request.item, request.qty)
        local accent = SP.Theme.accent
        UIErrorsFrame:AddMessage(request.name .. " purchased ×" .. request.qty ..
            " for " .. GetMoneyString(request.total), accent[1], accent[2], accent[3], 1)
    end
    Repaint()
end

function Commodity.Abort(owner, cancel)
    if not active or active.owner ~= owner then return end
    -- Closing the AH, disabling a module or untracking the last recipe
    -- cannot recall a confirmed order. Drain its untagged result before
    -- accepting another order, without updating the abandoned list.
    if active.sent then
        active.detached = true
    else
        Finish(active, cancel)
    end
end

-- A bag update can change the recipe deficit while its dialog is open.
-- Leave a confirmation already sent alone until the server answers.
function Commodity.Reconcile(owner, items)
    if not active or active.owner ~= owner or active.sent then return end
    for _, row in ipairs(items) do
        if row.itemID == active.item.itemID and row.missing == active.qty and row.ahBuyable then return end
    end
    Finish(active, true)
end

-- The failure dialog still owns the clock and its Close button. Starting
-- another quote before closing it would let the old timeout cancel the new one.
local function Reject(request, message, failed)
    panel.frame:UnregisterAllEvents()
    request.failed = failed
    request.total = nil
    panel.spinner:Hide()
    panel.body:SetText(message)
    panel.timer:SetText("")
    panel.confirm:Disable()
    panel.confirm:Hide()
    panel.cancelText:SetText(CLOSE)
    panel.cancel:ClearAllPoints()
    panel.cancel:SetPoint("BOTTOM", panel.frame, "BOTTOM", 0, 12)
end

local function CheckFunds(request)
    local money = GetMoney()
    if money >= request.total then return true end
    Reject(request, "|cffff4444Not enough gold!\nShort by: " ..
           GetMoneyString(request.total - money) .. "|r")
    return false
end

local function OnEvent(frame, event, arg1, total)
    local request = active
    if not request then return end
    if event == "COMMODITY_PRICE_UPDATED" then
        frame:UnregisterEvent("COMMODITY_PRICE_UPDATED")
        if type(total) ~= "number" or total <= 0 or total ~= math.floor(total) or total == math.huge then
            Reject(request, "|cffff8800Not listed on AH|r")
            return
        end
        request.total = total
        if not CheckFunds(request) then return end
        panel.spinner:Hide()
        panel.body:SetText(("%s |cffffffff×%d|r\n%s"):format(
            request.label, request.qty, GetMoneyString(total)))
        panel.confirm:Enable()
        local c = SP.Theme.success
        panel.confirmText:SetTextColor(c[1], c[2], c[3], 1)
    elseif event == "COMMODITY_PURCHASE_SUCCEEDED" then
        if request.sent then Finish(request, false, true) end
    elseif event == "COMMODITY_PURCHASE_FAILED" or
           (event == "AUCTION_HOUSE_SHOW_ERROR" and
            (arg1 == Enum.AuctionHouseError.NotEnoughMoney or arg1 == Enum.AuctionHouseError.ItemNotFound)) then
        if request.sent then
            Finish(request)
        else
            Reject(request, "|cffff4444Purchase failed.|r", true)
        end
    end
end

function Commodity.Start(owner, item, qty, title, label)
    if active or not HouseOpen() or item.hidden or item.purchased then return end
    if type(qty) ~= "number" or qty <= 0 or qty ~= math.floor(qty) or qty == math.huge then return end

    if not panel then
        panel = CreatePanel()
        panel.frame:SetScript("OnEvent", SP.Perf.WrapEvent("Commodity", OnEvent))
    end
    local name = item.name or ("Item " .. item.itemID)
    local request = { owner = owner, item = item, qty = qty, name = name, label = label or name }
    active = request
    local frame = panel.frame
    panel.title:SetText(title .. " — Confirm")
    panel.body:SetText("Fetching price from server…")
    panel.spinner:Show()
    panel.confirm:Show()
    panel.confirm:Disable()
    local c = SP.Theme.success
    panel.confirmText:SetTextColor(c[1], c[2], c[3], 0.35)
    panel.cancelText:SetText(CANCEL)
    panel.cancel:ClearAllPoints()
    panel.cancel:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -10, 12)
    panel.cancel:SetScript("OnClick", function()
        if not request.sent then Finish(request, true) end
    end)
    panel.confirm:SetScript("OnClick", function()
        if active ~= request or request.sent or not request.total then return end
        if not HouseOpen() then Finish(request); return end
        -- Rechecking may itself close this quote when a pending scan runs.
        if not clients[owner].recheck(item, qty) then Finish(request, true); return end
        if active ~= request then return end
        if not CheckFunds(request) then return end
        request.sent = true
        frame:Hide()
        frame:RegisterEvent("COMMODITY_PURCHASE_SUCCEEDED")
        request.clock:Cancel()
        -- Results can be lost. Drop the subscription without claiming success
        -- or retrying a purchase whose outcome is unknown.
        request.clock = C_Timer.NewTimer(TIMEOUT, function() Finish(request) end)
        C_AuctionHouse.ConfirmCommoditiesPurchase(item.itemID, qty)
    end)

    local remaining = TIMEOUT
    panel.timer:SetText(("Timeout: %ds"):format(remaining))
    request.clock = C_Timer.NewTicker(1, function()
        if active ~= request or request.sent then return end
        remaining = remaining - 1
        if remaining <= 0 then Finish(request, true)
        else panel.timer:SetText(("Timeout: %ds"):format(remaining)) end
    end)
    frame:RegisterEvent("COMMODITY_PRICE_UPDATED")
    frame:RegisterEvent("COMMODITY_PURCHASE_FAILED")
    frame:RegisterEvent("AUCTION_HOUSE_SHOW_ERROR")
    frame:Show()
    Repaint()
    C_AuctionHouse.StartCommoditiesPurchase(item.itemID, qty)
end
