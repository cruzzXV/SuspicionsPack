-- SuspicionsPack Options — Home
--
-- The landing page: a hero banner, a few blocks of prose, and the profile
-- export/import engine.
--
-- The serializer, the deep merge and the modal dialog live at FILE SCOPE. The
-- old page rebuilt all three as closures inside the builder, so every visit to
-- Home allocated a fresh copy of the whole engine, and the dialog's colours
-- were captured at that moment and never updated.

local ADDON, ns = ...
local GUI = ns.GUI
local SP  = SuspicionsPack
local W   = GUI.W

local CLOSE_TEX = "Interface\\AddOns\\SuspicionsPack\\Media\\Icons\\cross.png"
local ERR       = "|cffff4444[SuspicionsPack]|r "

-- ============================================================
-- Serialization
--
-- AceSerializer-3.0 + LibDeflate: safe serialization plus compression, so the
-- string is short enough to paste into a chat window.
--
-- Resolved on use rather than at load: this addon is load-on-demand and the
-- libraries are embedded in the parent, so a file-scope LibStub call would be
-- fine today and a silent nil the day the load order changes.
-- ============================================================

local function Libs()
    if not LibStub then return nil, nil end
    return LibStub("AceSerializer-3.0", true), LibStub("LibDeflate", true)
end

-- Profiles contain settings, not character inventories or BiS lists. The
-- factory profile is about 5 KiB encoded. Bound the paste before decoding and
-- the serialized data before AceSerializer allocates the table tree.
local MAX_PASTE, MAX_SERIALIZED = 64 * 1024, 512 * 1024
local points = { CENTER=true, TOP=true, BOTTOM=true, LEFT=true, RIGHT=true,
    TOPLEFT=true, TOPRIGHT=true, BOTTOMLEFT=true, BOTTOMRIGHT=true }
local strata = { BACKGROUND=true, LOW=true, MEDIUM=true, HIGH=true,
    DIALOG=true, FULLSCREEN=true, FULLSCREEN_DIALOG=true, TOOLTIP=true }
local function PositiveID(n)
    return type(n) == "number" and n > 0 and n <= 2147483647 and n == math.floor(n)
end

-- Empty defaults are maps, not permission to insert arbitrary values. These
-- three arrays must be replaced as units: merging by index mixes two zones or
-- leaves old invite words and bars in use.
local function ListOf(t, itemType)
    local n = 0
    for i, v in pairs(t) do
        if not PositiveID(i) or type(v) ~= itemType then return false end
        n = n + 1
    end
    for i = 1, n do if t[i] == nil then return false end end
    return true
end

local function ValidValue(key, value)
    if type(value) == "number" then
        if not (value >= -2147483648 and value <= 2147483647) then return false end
        if key == "maxCols" or key == "fontSize" or key == "updateInterval" then return value > 0 end
        if key == "delay" then return value >= 0 end
    end
    if key == "anchorFrom" or key == "anchorTo" or key == "timerAnchorFrom" or key == "timerAnchorTo"
        or key == "timeSpiralIconAnchorFrom" or key == "timeSpiralIconAnchorTo" then return points[value] end
    if key == "frameStrata" or key == "timeSpiralIconFrameStrata" then return strata[value] end
    if key == "anchorFrame" or key == "timerAnchorFrame" or key == "timeSpiralIconAnchorFrame" then
        local target = rawget(_G, value)
        -- Absent frames fall back to UIParent and can be created later.
        return target == nil or (type(target) == "table" and type(target.GetPoint) == "function")
    end
    return true
end

local barTypes = {
    name="string", skin="string", openEdge="string", bgFade="string",
    width="number", height="number", scale="number", numSlots="number",
    bgOpacity="number", bgFadeStrength="number",
    hideInCombat="boolean", border="boolean", bgCustom="boolean",
}
local function ValidBar(b)
    for k, kind in pairs(barTypes) do
        if b[k] ~= nil and type(b[k]) ~= kind then return false end
    end
    if b.slots ~= nil and (type(b.slots) ~= "table" or not ListOf(b.slots, "string")) then return false end
    if b.bgColor ~= nil and (type(b.bgColor) ~= "table" or not ListOf(b.bgColor, "number")
        or #b.bgColor < 3) then return false end
    local p = b.point
    if p == nil then return true end
    return type(p) == "table" and (p.point == nil or points[p.point])
        and (p.relativePoint == nil or points[p.relativePoint])
        and (p.x == nil or type(p.x) == "number") and (p.y == nil or type(p.y) == "number")
end

local function ValidProfile(data, schema, defaults)
    if schema == defaults.autoInvite.keywords then
        return ListOf(data, "string")
    elseif schema == defaults.autoRelease.zones then
        if not ListOf(data, "table") then return false end
        for _, z in ipairs(data) do
            if (z.instanceID ~= nil and not PositiveID(z.instanceID))
                or (z.uiMapID ~= nil and not PositiveID(z.uiMapID))
                or (z.name ~= nil and type(z.name) ~= "string")
                or (z.subZone ~= nil and type(z.subZone) ~= "string")
                or (z.enabled ~= nil and type(z.enabled) ~= "boolean") then return false end
        end
    elseif schema == defaults.datatexts.bars then
        if not ListOf(data, "table") then return false end
        for _, b in ipairs(data) do if not ValidBar(b) then return false end end
    end

    for k, v in pairs(data) do
        if type(k) ~= "string" and not PositiveID(k) then return false end
        local sub
        if schema then sub = schema[k] end
        if sub ~= nil and type(sub) ~= type(v) then return false end
        if not ValidValue(k, v) then return false end
        if schema == defaults.spellEffectAlpha.specs then
            if not PositiveID(k) or type(v) ~= "number" or v < 0 or v > 100 then return false end
        elseif schema == defaults.movementAlert.spellOverrides then
            if not PositiveID(k) or type(v) ~= "table"
                or (v.enabled ~= nil and type(v.enabled) ~= "boolean")
                or (v.customText ~= nil and type(v.customText) ~= "string") then return false end
        elseif schema == defaults.movementAlert.disabledSpells then
            if not PositiveID(k) or type(v) ~= "boolean" then return false end
        elseif schema == defaults.datatexts.texts then
            if type(k) ~= "string" or type(v) ~= "table" then return false end
            local dt = rawget(SP, "Datatexts")
            local def = dt and dt.defs[k]
            if def then sub = def._defaults end
        elseif schema == defaults.drawer.buttonRules then
            if type(k) ~= "string" or type(v) ~= "string" then return false end
        elseif schema == defaults.cvars then
            if type(k) ~= "string" or type(v) ~= "boolean" then return false end
        end
        if type(v) == "table" and not ValidProfile(v, sub, defaults) then return false end
    end
    return true
end

local function SP_Export(data)
    local AceSer, LibDefl = Libs()
    if not AceSer or not LibDefl then return nil, "AceSerializer or LibDeflate not loaded" end
    local serialized = AceSer:Serialize(data)
    if #serialized > MAX_SERIALIZED then return nil, "Profile too large" end
    local compressed = LibDefl:CompressDeflate(serialized, { level = 9 })
    local encoded = LibDefl:EncodeForPrint(compressed)
    if #encoded > MAX_PASTE then return nil, "Profile too large" end
    return encoded, nil
end

local function SingleProfile(ok, data, ...)
    if ok and select("#", ...) == 0 then return data end
end

local function SP_Import(str)
    local AceSer, LibDefl = Libs()
    if not AceSer or not LibDefl then return nil, "AceSerializer or LibDeflate not loaded" end
    if type(str) ~= "string" then return nil, "Empty string" end
    if #str > MAX_PASTE then return nil, "Profile too large" end
    if str:match("^%s*$") then return nil, "Empty string" end
    local decoded = LibDefl:DecodeForPrint(str)
    if not decoded then return nil, "Decode failed \226\128\148 not a valid profile string" end
    local decompressed, trailing = LibDefl:DecompressDeflate(decoded)
    if not decompressed or trailing ~= 0 then return nil, "Invalid compressed profile" end
    if #decompressed > MAX_SERIALIZED then return nil, "Profile too large" end
    -- AceSerializer escapes literal carets in strings. Check table nesting
    -- before entering its recursive decoder, including ignored legacy fields.
    decompressed = decompressed:gsub("[%c ]", "") -- same normalization as AceSerializer
    local depth = 0
    for token in decompressed:gmatch("%^([Tt])") do
        depth = depth + (token == "T" and 1 or -1)
        if depth > 16 or depth < 0 then return nil, "Invalid profile structure" end
    end
    local result = SingleProfile(AceSer:Deserialize(decompressed))
    if type(result) ~= "table" or depth ~= 0 then
        return nil, "Invalid profile data"
    end
    local defaults = SP.DEFAULTS.profile
    if not ValidProfile(result, defaults, defaults) then return nil, "Invalid profile settings" end
    return result, nil
end

-- Merges an imported profile into the live one.
--
-- Two guards, both learned the hard way. The source is an arbitrary string a
-- stranger pasted, so:
--   * only keys the CURRENT defaults declare are copied. Without this, an
--     export taken before a section was deleted re-injects those dead keys
--     permanently -- exactly what the migration runner just cleaned up.
--   * `_migrations` is never copied, or importing an old profile would carry
--     its flags in and convince the runner that migrations already ran on data
--     that has not been migrated.
local function SP_DeepMerge(dest, src, schema)
    -- An EMPTY schema table means "unconstrained map", not "nothing allowed".
    -- Several profile defaults are declared as `{}` because they hold pure user
    -- data with unpredictable keys -- cvars, drawer.buttonRules,
    -- movementAlert.disabledSpells and movementAlert.spellOverrides. Treating
    -- those as an empty whitelist silently dropped every one of the user's
    -- entries on import.
    local unconstrained = (schema == nil) or (next(schema) == nil)

    for k, v in pairs(src) do
        if k ~= "_migrations" and k ~= "_dbVersion" then
            if unconstrained or schema[k] ~= nil then
                -- Explicit lookup, not `schema and schema[k] or nil`: that
                -- idiom collapses a legitimately `false` schema value to nil,
                -- which then reads as "unconstrained" and lets arbitrary keys
                -- through on the next pass.
                local sub
                if type(schema) == "table" then sub = schema[k] end

                if sub == SP.DEFAULTS.profile.autoInvite.keywords then
                    SP.AutoInvite.SetKeywords(dest, v)
                elseif sub == SP.DEFAULTS.profile.datatexts.bars or sub == SP.DEFAULTS.profile.autoRelease.zones then
                    dest[k] = v
                elseif type(v) == "table" then
                    if type(dest[k]) ~= "table" then dest[k] = {} end
                    SP_DeepMerge(dest[k], v, sub)
                elseif sub == nil or type(v) == type(sub) then
                    -- Refuse a type swap: without this, importing a table over
                    -- a boolean default turned that key into a table and every
                    -- later import bypassed the schema under it.
                    dest[k] = v
                end
            end
        end
    end
end

-- ============================================================
-- The export/import dialog
--
-- UIParent-parented so it can be bigger than the options window and dragged
-- clear of it. Built once, on first use, and kept on SP for the session.
--
-- Every colour goes through the paint registry. This frame is one of the two
-- singletons the old theme rebuild could never reach, so it used to stay in
-- whatever theme was active when it was first opened, forever.
-- ============================================================

local function GetProfileDialog()
    if SP._profileDialog then return SP._profileDialog end

    local SB_W = 4   -- scrollbar width; matches the main window's

    -- Forever: Plumber's panel, as the options window and the changelog popup
    -- there (Core\Skin.lua): its frame, leather and close button, the demon eye
    -- by the title, its dividers, its dark box round the text and the game's
    -- scroll bar. 20 in, clear of the frame's inward shadow.
    local FOREVER = GUI.FOREVER
    local Skin    = SP.Skin
    local PAD     = FOREVER and 20 or 14

    local dlg = CreateFrame("Frame", "SP_ProfileDialog", UIParent, "BackdropTemplate")
    dlg:SetSize(620, 480)
    dlg:SetPoint("CENTER", UIParent, "CENTER", 0, 20)
    -- In the options window's own strata and above it. At DIALOG it opened
    -- underneath the window it was opened from (Shell.lua puts the window at
    -- FULLSCREEN_DIALOG); GUI.OVER_WINDOW clears every level the window uses.
    dlg:SetFrameStrata("FULLSCREEN_DIALOG")
    dlg:SetFrameLevel(GUI.OVER_WINDOW)
    dlg:EnableMouse(true)
    dlg:SetMovable(true)
    dlg:RegisterForDrag("LeftButton")
    dlg:SetScript("OnDragStart", dlg.StartMoving)
    dlg:SetScript("OnDragStop",  dlg.StopMovingOrSizing)
    if FOREVER then
        Skin.PlumberFrame(dlg, 0, function() dlg:Hide() end)
    else
        GUI.Backdrop(dlg, "bgDark", 0.97, "border", 1)
    end
    dlg:Hide()

    -- ---- title bar ----
    local titleBar = CreateFrame("Frame", nil, dlg, "BackdropTemplate")
    titleBar:SetHeight(FOREVER and 52 or 34)
    titleBar:SetPoint("TOPLEFT",  dlg, "TOPLEFT",  0, 0)
    titleBar:SetPoint("TOPRIGHT", dlg, "TOPRIGHT", 0, 0)

    local titleFS = GUI.Text(titleBar, 13, "textPrimary")
    dlg._titleFS = titleFS

    if FOREVER then
        local eye = Skin.DEMON_EYE
        local logo = titleBar:CreateTexture(nil, "ARTWORK")
        logo:SetSize(eye.w, eye.h)
        logo:SetPoint("LEFT", titleBar, "LEFT", PAD, 0)
        logo:SetTexture(eye.file)
        logo:SetTexCoord(unpack(eye.uv))
        logo:SetVertexColor(eye.shade, eye.shade, eye.shade, 1)
        titleFS:SetPoint("LEFT", logo, "RIGHT", 10, 0)

        -- Plumber's divider along the band's bottom (its line is rows 12-16
        -- of its 24). The frame brings the close button.
        local divider = Skin.PlumberDivider(dlg)
        divider:SetHeight(24)
        divider:SetPoint("TOPLEFT",  titleBar, "BOTTOMLEFT",  PAD - 8, 14)
        divider:SetPoint("TOPRIGHT", titleBar, "BOTTOMRIGHT", -(PAD - 8), 14)
    else
        GUI.Backdrop(titleBar, "bgMedium", 1, "border", 1)

        local accentBar = GUI.Tex(titleBar, "OVERLAY", "accent", 0.9)
        accentBar:SetHeight(2)
        accentBar:SetPoint("BOTTOMLEFT",  titleBar, "BOTTOMLEFT",  0, 0)
        accentBar:SetPoint("BOTTOMRIGHT", titleBar, "BOTTOMRIGHT", 0, 0)

        titleFS:SetPoint("LEFT", titleBar, "LEFT", 14, 0)

        -- The same cross the window header uses, rather than a multiplication
        -- sign in a font that has no glyph for it.
        local closeBtn = CreateFrame("Button", nil, titleBar)
        closeBtn:SetSize(20, 20)
        closeBtn:SetPoint("RIGHT", titleBar, "RIGHT", -8, 0)
        local closeTex = closeBtn:CreateTexture(nil, "ARTWORK")
        closeTex:SetAllPoints()
        closeTex:SetTexture(CLOSE_TEX)
        closeTex:SetRotation(math.rad(45))
        GUI.Paint(closeTex, function(f, t) f:SetVertexColor(t.textMuted[1], t.textMuted[2], t.textMuted[3], 1) end)
        closeBtn:SetScript("OnEnter", function()
            local t = GUI.T
            closeTex:SetVertexColor(t.accent[1], t.accent[2], t.accent[3], 1)
        end)
        closeBtn:SetScript("OnLeave", function()
            local t = GUI.T
            closeTex:SetVertexColor(t.textMuted[1], t.textMuted[2], t.textMuted[3], 1)
        end)
        closeBtn:SetScript("OnClick", function() dlg:Hide() end)
    end

    local descFS = GUI.Text(dlg, 11, "textMuted")
    descFS:SetPoint("TOPLEFT",  titleBar, "BOTTOMLEFT", PAD, -10)
    descFS:SetPoint("TOPRIGHT", dlg,      "TOPRIGHT",  -PAD,   0)
    descFS:SetJustifyH("LEFT")
    dlg._descFS = descFS

    -- ---- the text area ----
    local boxBg = CreateFrame("Frame", nil, dlg, "BackdropTemplate")
    boxBg:SetPoint("TOPLEFT",     descFS, "BOTTOMLEFT",  -2, -10)
    boxBg:SetPoint("BOTTOMRIGHT", dlg,    "BOTTOMRIGHT", -PAD,  52)
    if FOREVER then
        Skin.PlumberBox(boxBg)
    else
        GUI.Backdrop(boxBg, "bgMedium", 1, "border", 1)
    end

    -- Forever: a plain scroll frame, the game's MinimalScrollBar beside it
    -- (8 wide, 6 in from the box's right, 6 clear of the text).
    local scrollFrame
    if FOREVER then
        scrollFrame = CreateFrame("ScrollFrame", nil, boxBg)
        scrollFrame:SetPoint("TOPLEFT",     boxBg, "TOPLEFT",      6,            -6)
        scrollFrame:SetPoint("BOTTOMRIGHT", boxBg, "BOTTOMRIGHT", -(6 + 8 + 6),  6)
    else
        scrollFrame = CreateFrame("ScrollFrame", nil, boxBg, "UIPanelScrollFrameTemplate")
        scrollFrame:SetPoint("TOPLEFT",     boxBg, "TOPLEFT",      6,          -6)
        scrollFrame:SetPoint("BOTTOMRIGHT", boxBg, "BOTTOMRIGHT", -(SB_W + 8),  6)
    end

    -- Blizzard's template ships its own chrome: a bordered track, two arrow
    -- buttons and a textured thumb. All of it is suppressed and replaced by the
    -- pack's hairline bar, and each piece gets an OnShow that re-hides it,
    -- because the template shows them again whenever the range changes.
    local sb = not FOREVER and scrollFrame.ScrollBar
    if sb then
        sb:ClearAllPoints()
        sb:SetPoint("TOPRIGHT",    boxBg, "TOPRIGHT",    -4, -6)
        sb:SetPoint("BOTTOMRIGHT", boxBg, "BOTTOMRIGHT", -4,  6)
        sb:SetWidth(SB_W)
        for _, k in ipairs({ "Background", "Top", "Middle", "Bottom",
                             "ScrollUpButton", "ScrollDownButton", "trackBG" }) do
            if sb[k] then
                sb[k]:Hide()
                sb[k]:SetScript("OnShow", function(s) s:Hide() end)
            end
        end
        for _, child in ipairs({ sb:GetChildren() }) do
            if child.IsObjectType and child:IsObjectType("Button") then
                child:Hide()
                child:SetScript("OnShow", function(s) s:Hide() end)
            end
        end
        local track = GUI.Tex(sb, "BACKGROUND", "bgDark")
        track:SetAllPoints()
        sb:SetThumbTexture(SP.BLANK)
        local thumb = sb:GetThumbTexture()
        if thumb then
            thumb:SetWidth(SB_W)
            GUI.Paint(thumb, function(f, t) f:SetColorTexture(t.accent[1], t.accent[2], t.accent[3], 0.75) end)
        end
        sb:SetAlpha(0)   -- hidden until the content overflows
    end
    for _, child in ipairs({ scrollFrame:GetChildren() }) do
        if child.IsObjectType and child:IsObjectType("Button") then
            child:Hide()
            child:SetScript("OnShow", function(s) s:Hide() end)
        end
    end

    local editBox = CreateFrame("EditBox", nil, scrollFrame)
    editBox:SetMultiLine(true)
    editBox:SetAutoFocus(false)
    editBox:SetMaxLetters(0)
    editBox:SetTextInsets(4, 4, 4, 4)
    editBox:EnableMouse(true)
    editBox:SetWidth(scrollFrame:GetWidth())
    GUI.ApplyFont(editBox, 10)
    GUI.Paint(editBox, function(f, t) f:SetTextColor(t.textPrimary[1], t.textPrimary[2], t.textPrimary[3], 1) end)
    scrollFrame:SetScrollChild(editBox)
    scrollFrame:SetScript("OnSizeChanged", function(sf) editBox:SetWidth(sf:GetWidth()) end)

    local function UpdateScrollbar()
        if not sb then return end
        sb:SetAlpha((editBox:GetHeight() > scrollFrame:GetHeight() + 2) and 1 or 0)
    end
    scrollFrame:HookScript("OnVerticalScroll", UpdateScrollbar)
    editBox:HookScript("OnSizeChanged",       UpdateScrollbar)

    scrollFrame:EnableMouseWheel(true)
    if FOREVER then
        -- The options page's scroll bar, wired the same way (ScrollUtil owns
        -- the wheel), shown only when the string runs past the box.
        local bar = CreateFrame("EventFrame", nil, boxBg, "MinimalScrollBar")
        bar:SetPoint("TOPRIGHT",    boxBg, "TOPRIGHT",    -6, -8)
        bar:SetPoint("BOTTOMRIGHT", boxBg, "BOTTOMRIGHT", -6,  8)
        ScrollUtil.InitScrollFrameWithScrollBar(scrollFrame, bar)
        scrollFrame:SetPanExtent(60)
        bar:Hide()
        scrollFrame:HookScript("OnScrollRangeChanged", function(_, _, range)
            bar:SetShown((range or 0) > 0)
        end)
    else
        scrollFrame:SetScript("OnMouseWheel", function(sf, delta)
            local maxScroll = sf:GetVerticalScrollRange()
            sf:SetVerticalScroll(math.max(0, math.min(sf:GetVerticalScroll() - delta * 60, maxScroll)))
            UpdateScrollbar()
        end)
    end

    editBox:SetScript("OnEscapePressed", function() dlg:Hide() end)
    dlg._editBox = editBox

    -- Forever: Plumber's divider over the footer, as on the changelog popup.
    if FOREVER then
        local divider = Skin.PlumberDivider(dlg)
        divider:SetHeight(24)
        divider:SetPoint("BOTTOMLEFT",  dlg, "BOTTOMLEFT",  PAD - 8, 36)
        divider:SetPoint("BOTTOMRIGHT", dlg, "BOTTOMRIGHT", -(PAD - 8), 36)
    end

    local hintFS = GUI.Text(dlg, 10, "textMuted")
    hintFS:SetPoint("BOTTOMLEFT", dlg, "BOTTOMLEFT", PAD, FOREVER and 18 or 16)
    dlg._hintFS = hintFS

    -- The action button changes what it does between Export and Import. Its
    -- spec table is kept, not its script: W.Button reads spec.onClick at click
    -- time, so swapping the field is enough and the button keeps its theming.
    -- Forever: the game's button, at the 22 it is drawn for.
    local actionSpec = {
        text = "Close", width = 120, height = FOREVER and 22 or 30,
        onClick = function() dlg:Hide() end,
    }
    local actionBtn = W.Button(dlg, actionSpec)
    actionBtn:SetPoint("BOTTOMRIGHT", dlg, "BOTTOMRIGHT", -PAD, FOREVER and 14 or 12)
    dlg._actionBtn  = actionBtn
    dlg._actionSpec = actionSpec

    SP._profileDialog = dlg
    return dlg
end

local function ShowExport()
    if not (SP.db and SP.db.profile) then
        print(ERR .. "Export failed: no profile loaded")
        return
    end
    local str, err = SP_Export(SP.db.profile)
    if not str then
        print(ERR .. "Export failed: " .. (err or "unknown error"))
        return
    end
    local dlg = GetProfileDialog()
    dlg._titleFS:SetText(GUI.AccentHex() .. "Suspicion's Pack|r \226\128\148 Export profile")
    dlg._descFS:SetText("Select all (Ctrl+A) then copy (Ctrl+C). Send this string to your guildmates.")
    dlg._hintFS:SetText("Compressed with LibDeflate  \194\183  " .. #str .. " characters")
    -- Left enabled so the text can be clicked, selected and copied.
    dlg._editBox:SetEnabled(true)
    dlg._editBox:SetText(str)
    dlg._editBox:HighlightText()
    dlg._actionBtn:SetText("Close")
    dlg._actionSpec.onClick = function() dlg:Hide() end
    dlg:Show()
    dlg._editBox:SetFocus()
end

local function ShowImport()
    local dlg = GetProfileDialog()
    dlg._titleFS:SetText(GUI.AccentHex() .. "Suspicion's Pack|r \226\128\148 Import profile")
    dlg._descFS:SetText("Paste the profile string below, then click Apply import.")
    dlg._hintFS:SetText("Deep merge: only overwrites keys present in the string.")
    dlg._editBox:SetEnabled(true)
    dlg._editBox:SetText("")
    dlg._actionBtn:SetText("Apply import")
    dlg._actionSpec.onClick = function()
        local data, err = SP_Import(dlg._editBox:GetText())
        if not data then
            print(ERR .. "Import failed: " .. (err or "unknown error"))
            return
        end
        if not (SP.db and SP.db.profile) then
            print(ERR .. "Import failed: no profile loaded")
            return
        end
        SP_DeepMerge(SP.db.profile, data, SP.DEFAULTS.profile)
        if SP.RefreshTheme then SP.RefreshTheme() end
        -- RefreshTheme only repaints. The import rewrote the profile under
        -- every visible control, so they have to re-read it too -- without this
        -- the window keeps showing the pre-import values until it is closed and
        -- reopened.
        if GUI.OnProfileChanged then GUI.OnProfileChanged(data) end
        dlg:Hide()
        print(GUI.AccentHex() .. "[SuspicionsPack]|r Profile imported. Type /reload for full effect.")
    end
    dlg:Show()
    dlg._editBox:SetFocus()
end

-- ============================================================
-- Page
-- ============================================================

-- The accent colour is baked into these strings, so they have to be rewritten
-- on every preset change: the page is built once and cached now, where the old
-- UI threw the whole window away and got fresh colours for free.
local function AccentNote(card, textFn)
    local row = card:Note(textFn())
    GUI.Paint(row.fs, function(f) f:SetText(textFn()) end)
    return row
end

GUI.RegisterPage{
    id       = "home",
    name     = "Home",
    category = "general",
    -- No dbKey: Home is documentation plus the profile tools, so there is
    -- nothing for the sidebar's on/off dot to report.
    keywords = "home welcome start profile export import share string backup",
    build = function(parent)
        local page = GUI.NewPage(parent)

        -- ---- hero banner ----
        local charName = UnitName("player") or "Adventurer"
        local _, classToken = UnitClass("player")
        local cc = RAID_CLASS_COLORS and classToken and RAID_CLASS_COLORS[classToken]
        local nameHex = cc and string.format("|cff%02x%02x%02x",
            math.floor(cc.r * 255 + 0.5), math.floor(cc.g * 255 + 0.5), math.floor(cc.b * 255 + 0.5))

        local hero   = page:Card()
        local banner = CreateFrame("Frame", nil, parent)

        local welcome = GUI.Text(banner, 11, "textMuted")
        welcome:SetPoint("TOPLEFT", banner, "TOPLEFT", 0, 0)
        welcome:SetText("Welcome to")

        local title = GUI.Text(banner, 22, "accent")
        title:SetPoint("TOPLEFT", welcome, "BOTTOMLEFT", 0, -2)
        title:SetText("Suspicion's Pack")

        local divider = GUI.Tex(banner, "ARTWORK", "border")
        divider:SetHeight(1)
        divider:SetPoint("TOPLEFT",  banner, "TOPLEFT",  0, -46)
        divider:SetPoint("TOPRIGHT", banner, "TOPRIGHT", 0, -46)

        local hello = GUI.Text(banner, 14, "textPrimary")
        hello:SetPoint("TOPLEFT", banner, "TOPLEFT", 0, -54)
        hello:SetText(nameHex
            and ("Hello, " .. nameHex .. charName .. "|r !")
            or  ("Hello, " .. charName .. " !"))

        local ver = GUI.Text(banner, 10, "textMuted")
        ver:SetPoint("TOPLEFT", hello, "BOTTOMLEFT", 0, -4)
        GUI.Paint(ver, function(f)
            f:SetText("v" .. (SP.VERSION or "1.0.0") .. "  \194\183  Author: "
                      .. GUI.AccentHex() .. "cruzz|r")
        end)

        hero:Custom(banner, 88)

        -- ---- getting started ----
        local c1 = page:Card("Getting started",
            "Suspicion's Pack is a lightweight quality-of-life addon. Each feature " ..
            "can be toggled on or off independently from the sidebar.")
        -- "\226\128\186" is a single right angle quote, used as the bullet.
        AccentNote(c1, function()
            local a = GUI.AccentHex()
            return a .. "\226\128\186|r  Use " .. a .. "/spack|r or " .. a ..
                   "/suspicion|r to open this window at any time."
        end)
        AccentNote(c1, function()
            return GUI.AccentHex() .. "\226\128\186|r  " ..
                   "Navigate the sidebar on the left to find each module's settings."
        end)
        c1:ButtonRow{ text = "Open setup", width = 150, onClick = GUI.ShowSetup,
                      desc = "The main features in one list, with a switch each." }

        page:Card("Support",
            "If any issue, or LUA error please dm me with the error and a good explanation.")

        page:Card("Notice",
            "This addon is a private guild project and is not intended to be published " ..
            "on any platform. Please do not share it with just anyone.")

        -- ---- profiles ----
        local c2 = page:Card("Profiles",
            "Export your current settings as a compact shareable string. Send it to a " ..
            "guildie so they can import your exact profile.")
        c2:ButtonRow{ text = "Export profile", width = 150, onClick = ShowExport }
        c2:ButtonRow{ text = "Import profile", width = 150, onClick = ShowImport }
        c2:Note("Captures all shared module settings. Strings are compressed, so they " ..
                "are safe to paste in Discord or chat.")

        -- The dialog is parented to UIParent, so hiding the page -- or closing
        -- the whole window -- does not hide it.
        parent:HookScript("OnHide", function()
            if SP._profileDialog then SP._profileDialog:Hide() end
        end)

        page:Finish()
    end,
}
