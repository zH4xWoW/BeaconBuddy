-------------------------------------------------------------------------------
-- BeaconBuddy_UI.lua
-- Modern UI: compact wave rows, single-row footer buttons, drag-and-drop
-------------------------------------------------------------------------------

BeaconBuddyUI = BeaconBuddyUI or {}
BM_BeaconUI = BeaconBuddyUI -- Legacy alias for older macros/tests.
local UI    = BeaconBuddyUI
local addon = BeaconBuddy

local NUM_WAVES       = 5
local ANNOUNCE_PREFIX = "[BeaconBuddy]"
local ROW_HEIGHT    = 24
local FRAME_WIDTH   = 250
local TITLE_HEIGHT  = 30
local FOOTER_HEIGHT = 58   -- 24px buttons + 16px reset link + padding
local PADDING       = 8

local rows       = {}
local dragIndex  = nil
local dropTarget = nil   -- waveIndex of the row the cursor is currently over during a drag

-- Modern cool-toned palette used for title bars, separators, and highlights
local ACCENT_R, ACCENT_G, ACCENT_B = 0.12, 0.72, 0.86
local BG_R, BG_G, BG_B             = 0.018, 0.024, 0.030
local PANEL_R, PANEL_G, PANEL_B    = 0.035, 0.050, 0.060

local function ApplyModernBackdrop(frame, alpha)
    frame:SetBackdrop({
        bgFile   = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\Buttons\\WHITE8X8",
        tile     = false, edgeSize = 1,
        insets   = { left = 0, right = 0, top = 0, bottom = 0 },
    })
    frame:SetBackdropColor(BG_R, BG_G, BG_B, alpha or 0.94)
    frame:SetBackdropBorderColor(ACCENT_R, ACCENT_G, ACCENT_B, 0.75)
end

local function AddHeaderBar(frame, height)
    local header = frame:CreateTexture(nil, "BACKGROUND")
    header:SetPoint("TOPLEFT", frame, "TOPLEFT", 1, -1)
    header:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -1, -1)
    header:SetHeight(height - 2)
    header:SetColorTexture(PANEL_R, PANEL_G, PANEL_B, 0.96)
    return header
end

local function StyleButton(button, r, g, b)
    local textures = {}
    if button.GetNormalTexture then table.insert(textures, button:GetNormalTexture()) end
    if button.GetPushedTexture then table.insert(textures, button:GetPushedTexture()) end
    if button.GetHighlightTexture then table.insert(textures, button:GetHighlightTexture()) end
    if button.GetDisabledTexture then table.insert(textures, button:GetDisabledTexture()) end
    for _, tex in ipairs(textures) do
        if tex then tex:SetAlpha(0) end
    end

    button.bbBg = button:CreateTexture(nil, "BACKGROUND")
    button.bbBg:SetAllPoints()
    button.bbBg:SetColorTexture(r or PANEL_R, g or PANEL_G, b or PANEL_B, 0.92)

    button.bbHover = button:CreateTexture(nil, "HIGHLIGHT")
    button.bbHover:SetAllPoints()
    button.bbHover:SetColorTexture(1, 1, 1, 0.08)

    local fs = button:GetFontString()
    if fs then
        fs:SetFontObject(GameFontHighlightSmall)
        fs:SetTextColor(0.92, 0.98, 1.0)
    end
end

-------------------------------------------------------------------------------
-- Row colour
-------------------------------------------------------------------------------
local function SetRowHighlight(row, waveIndex)
    if addon.announced[waveIndex] then
        row.bg:SetColorTexture(0.06, 0.36, 0.18, 0.82)    -- completed
    elseif waveIndex == addon.nextManual then
        row.bg:SetColorTexture(0.10, 0.34, 0.42, 0.88)    -- up next
    else
        row.bg:SetColorTexture(0.045, 0.055, 0.065, 0.82) -- idle
    end
end

-------------------------------------------------------------------------------
-- Drag-and-drop
-------------------------------------------------------------------------------
local function SwapAssignments(a, b)
    addon.assignments[a], addon.assignments[b] = addon.assignments[b], addon.assignments[a]
end

-------------------------------------------------------------------------------
-- Row factory
-------------------------------------------------------------------------------
local function CreateRow(parent, waveIndex)
    local row = CreateFrame("Button", nil, parent)
    row:SetHeight(ROW_HEIGHT)
    row:SetWidth(FRAME_WIDTH - PADDING * 2)

    row.bg = row:CreateTexture(nil, "BACKGROUND")
    row.bg:SetAllPoints()
    row.bg:SetColorTexture(0.045, 0.055, 0.065, 0.82)

    -- Subtle hover highlight (non-drag)
    row.highlight = row:CreateTexture(nil, "HIGHLIGHT")
    row.highlight:SetAllPoints()
    row.highlight:SetColorTexture(0.75, 0.95, 1.0, 0.08)

    -- 1px bottom separator
    row.separator = row:CreateTexture(nil, "ARTWORK")
    row.separator:SetHeight(1)
    row.separator:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 4, 0)
    row.separator:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", -4, 0)
    row.separator:SetColorTexture(ACCENT_R, ACCENT_G, ACCENT_B, 0.18)

    -- "W13" label — clickable to edit wave number
    row.waveLabel = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    row.waveLabel:SetPoint("LEFT", row, "LEFT", 7, 0)
    row.waveLabel:SetWidth(34)
    row.waveLabel:SetJustifyH("LEFT")
    row.waveLabel:SetTextColor(0.62, 0.82, 0.88)

    -- Invisible click zone over the wave label to open the edit box
    row.waveLabelBtn = CreateFrame("Button", nil, row)
    row.waveLabelBtn:SetSize(40, ROW_HEIGHT)
    row.waveLabelBtn:SetPoint("LEFT", row, "LEFT", 0, 0)
    row.waveLabelBtn.waveIndex = waveIndex
    row.waveLabelBtn:SetScript("OnClick", function(self)
        if not addon.isAnnouncer then return end
        local editBox = UI.frame and UI.frame.waveEditBox
        if not editBox then return end
        -- Position over this row's wave label
        if editBox.activeRow then
            editBox.activeRow.waveLabel:Show()
        end
        editBox:ClearAllPoints()
        editBox:SetPoint("LEFT", row, "LEFT", 7, 0)
        editBox.activeIndex = self.waveIndex
        editBox.activeRow = row
        row.waveLabel:Hide()
        editBox:SetText(tostring(addon.beaconWaves[self.waveIndex] or ""))
        editBox:Show()
        editBox:SetFocus()
        editBox:HighlightText()
    end)
    row.waveLabelBtn:SetScript("OnEnter", function(self)
        if addon.isAnnouncer then
            row.waveLabel:SetTextColor(0.85, 1.0, 1.0)  -- bright hint: clickable
        end
    end)
    row.waveLabelBtn:SetScript("OnLeave", function(self)
        row.waveLabel:SetTextColor(0.62, 0.82, 0.88)
    end)

    -- Remind button (right edge of row)
    row.remindBtn = CreateFrame("Button", nil, row)
    row.remindBtn:SetSize(22, 18)
    row.remindBtn:SetPoint("RIGHT", row, "RIGHT", -5, 0)
    row.remindBtn.waveIndex = waveIndex
    row.remindBtn.lastRemindTime = 0

    -- Subtle background pill to distinguish from the row
    row.remindBtn.bg = row.remindBtn:CreateTexture(nil, "BACKGROUND")
    row.remindBtn.bg:SetAllPoints()
    row.remindBtn.bg:SetColorTexture(0.07, 0.18, 0.22, 0.90)

    -- Chat-bubble icon texture (WoW built-in guild note icon)
    row.remindBtn.icon = row.remindBtn:CreateTexture(nil, "ARTWORK")
    row.remindBtn.icon:SetSize(14, 14)
    row.remindBtn.icon:SetPoint("CENTER", row.remindBtn, "CENTER", 0, 0)
    row.remindBtn.icon:SetTexture("Interface\\Buttons\\UI-GuildButton-PublicNote-Up")
    row.remindBtn.icon:SetVertexColor(0.55, 0.95, 1.0)

    row.remindBtn:SetScript("OnClick", function(self)
        if not addon.isAnnouncer then return end
        local now = GetTime()
        if now - self.lastRemindTime < 5 then return end
        self.lastRemindTime = now
        addon:RemindPlayer(self.waveIndex)
        -- Cooldown visual: dim the icon, keep bg visible but muted
        self.icon:SetVertexColor(0.35, 0.42, 0.45)
        self.bg:SetColorTexture(0.07, 0.09, 0.10, 0.70)
        C_Timer.After(5, function()
            self.icon:SetVertexColor(0.55, 0.95, 1.0)
            self.bg:SetColorTexture(0.07, 0.18, 0.22, 0.90)
        end)
    end)

    row.remindBtn:SetScript("OnEnter", function(self)
        -- Brighten on hover
        self.icon:SetVertexColor(0.85, 1.0, 1.0)
        self.bg:SetColorTexture(0.10, 0.30, 0.36, 0.96)
        local player = addon.assignments[self.waveIndex]
        local wave = addon.beaconWaves[self.waveIndex]
        if player and wave then
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:AddLine("Remind " .. player .. " about wave " .. wave)
            GameTooltip:Show()
        end
    end)

    row.remindBtn:SetScript("OnLeave", function(self)
        -- Restore normal color (unless in cooldown — timer callback handles that)
        self.icon:SetVertexColor(0.55, 0.95, 1.0)
        self.bg:SetColorTexture(0.07, 0.18, 0.22, 0.90)
        GameTooltip:Hide()
    end)

    -- Player name
    row.nameLabel = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.nameLabel:SetPoint("LEFT", row.waveLabel, "RIGHT", 6, 0)
    row.nameLabel:SetPoint("RIGHT", row.remindBtn, "LEFT", -6, 0)
    row.nameLabel:SetJustifyH("LEFT")

    -- Drag-and-drop
    row:RegisterForDrag("LeftButton")

    row:SetScript("OnDragStart", function(self)
        if not addon.isAnnouncer then return end  -- non-announcers cannot reorder
        dragIndex = self.waveIndex
        dropTarget = nil
        self:SetAlpha(0.4)
    end)

    -- Swap happens here using the tracked dropTarget (set by OnEnter/OnLeave).
    -- OnMouseUp fires on the originating frame in WoW, NOT the frame under the
    -- cursor, so we cannot rely on it for cross-row swaps.
    row:SetScript("OnDragStop", function(self)
        self:SetAlpha(1.0)
        if dragIndex and dropTarget and dropTarget ~= dragIndex then
            SwapAssignments(dragIndex, dropTarget)
            addon.SaveState()
            if addon.isAnnouncer and addon.BroadcastSync then
                addon:BroadcastSync()
            end
            UI:Refresh()
        end
        dragIndex  = nil
        dropTarget = nil
    end)

    row:SetScript("OnEnter", function(self)
        if dragIndex and dragIndex ~= self.waveIndex then
            dropTarget = self.waveIndex
            self.bg:SetColorTexture(0.14, 0.42, 0.50, 0.88)
        end
    end)

    row:SetScript("OnLeave", function(self)
        if dropTarget == self.waveIndex then
            dropTarget = nil
        end
        SetRowHighlight(self, self.waveIndex)
    end)

    return row
end

-------------------------------------------------------------------------------
-- Main frame
-------------------------------------------------------------------------------
local function BuildMainFrame()
    local totalHeight = TITLE_HEIGHT + (NUM_WAVES * ROW_HEIGHT) + FOOTER_HEIGHT

    local f = CreateFrame("Frame", "BeaconBuddyMainFrame", UIParent, "BackdropTemplate")
    f:SetSize(FRAME_WIDTH, totalHeight)
    -- Restore saved position, or default to left edge 3/4 up
    local pos = BeaconBuddyDB and BeaconBuddyDB.position
    if pos then
        f:SetPoint(pos.point, UIParent, pos.relPoint, pos.x, pos.y)
    else
        f:SetPoint("LEFT", UIParent, "LEFT", 10, UIParent:GetHeight() * 0.25)
    end
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        -- Persist the new position
        if BeaconBuddyDB then
            local point, _, relPoint, x, y = self:GetPoint()
            BeaconBuddyDB.position = {
                point    = point,
                relPoint = relPoint,
                x        = x,
                y        = y,
            }
        end
    end)
    f:SetClampedToScreen(true)

    ApplyModernBackdrop(f, 0.94)
    AddHeaderBar(f, TITLE_HEIGHT)

    -- Compact title (also drag handle)
    local icon = f:CreateTexture(nil, "ARTWORK")
    icon:SetSize(18, 18)
    icon:SetPoint("TOPLEFT", f, "TOPLEFT", PADDING, -6)
    icon:SetTexture("Interface\\Icons\\INV_Misc_EngGizmos_20")
    icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

    local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    title:SetPoint("LEFT", icon, "RIGHT", 6, 0)
    title:SetText("|cff7df9ffBeacon|r|cffffffffBuddy|r")

    -- Title accent line
    local titleAccent = f:CreateTexture(nil, "ARTWORK")
    titleAccent:SetHeight(2)
    titleAccent:SetPoint("TOPLEFT",  f, "TOPLEFT",  PADDING, -(TITLE_HEIGHT))
    titleAccent:SetPoint("TOPRIGHT", f, "TOPRIGHT", -PADDING, -(TITLE_HEIGHT))
    titleAccent:SetColorTexture(ACCENT_R, ACCENT_G, ACCENT_B, 0.72)

    -- Close button (tiny X, top-right)
    local closeBtn = CreateFrame("Button", nil, f, "UIPanelCloseButton")
    closeBtn:SetSize(20, 20)
    closeBtn:SetPoint("TOPRIGHT", f, "TOPRIGHT", 1, 1)
    closeBtn:SetScript("OnClick", function() f:Hide() end)

    -- Sync status label (to the left of close button)
    local syncLabel = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    syncLabel:SetPoint("RIGHT", closeBtn, "LEFT", -2, 0)
    syncLabel:SetText("")
    UI.syncLabel = syncLabel

    -- Shared wave-number EditBox (one instance, moved to whichever row is being edited)
    local waveEditBox = CreateFrame("EditBox", nil, f)
    waveEditBox:SetSize(34, ROW_HEIGHT - 2)
    waveEditBox:SetFontObject(GameFontNormalSmall)
    waveEditBox:SetJustifyH("CENTER")
    waveEditBox:SetAutoFocus(false)
    waveEditBox:SetNumeric(true)
    waveEditBox:SetMaxLetters(2)
    waveEditBox:Hide()

    local waveEditBg = waveEditBox:CreateTexture(nil, "BACKGROUND")
    waveEditBg:SetAllPoints()
    waveEditBg:SetColorTexture(0.05, 0.16, 0.19, 0.96)

    waveEditBox.activeIndex = nil  -- which wave slot is being edited

    local function CloseWaveEdit(self)
        if self.activeRow then
            self.activeRow.waveLabel:Show()
            self.activeRow = nil
        end
        self.activeIndex = nil
        self:ClearFocus()
        self:Hide()
    end

    waveEditBox:SetScript("OnEnterPressed", function(self)
        local num = tonumber(self:GetText())
        if num and num >= 1 and num <= 18 and self.activeIndex then
            addon:SetWave(self.activeIndex, num)
        end
        CloseWaveEdit(self)
    end)

    waveEditBox:SetScript("OnEscapePressed", CloseWaveEdit)
    waveEditBox:SetScript("OnEditFocusLost", CloseWaveEdit)

    f.waveEditBox = waveEditBox

    -- Wave rows
    local rowTop = -(TITLE_HEIGHT)
    for i = 1, NUM_WAVES do
        local row = CreateRow(f, i)
        row:SetPoint("TOPLEFT", f, "TOPLEFT", PADDING, rowTop - (i - 1) * ROW_HEIGHT)
        row.waveIndex = i
        rows[i] = row
    end

    -- Footer separator
    local sep = f:CreateTexture(nil, "ARTWORK")
    sep:SetPoint("TOPLEFT",  f, "TOPLEFT",  PADDING, rowTop - NUM_WAVES * ROW_HEIGHT - 2)
    sep:SetPoint("TOPRIGHT", f, "TOPRIGHT", -PADDING, rowTop - NUM_WAVES * ROW_HEIGHT - 2)
    sep:SetHeight(1)
    sep:SetColorTexture(ACCENT_R, ACCENT_G, ACCENT_B, 0.22)

    -- Footer button row: [Reassign] [Announce All] [Next]
    local btnY = PADDING + 22   -- above reset link

    local btnW = math.floor((FRAME_WIDTH - PADDING * 2 - 8) / 3)

    local reassignBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    reassignBtn:SetSize(btnW, 22)
    reassignBtn:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", PADDING, btnY)
    reassignBtn:SetText("Reset")
    StyleButton(reassignBtn, 0.06, 0.12, 0.15)
    reassignBtn:SetScript("OnClick", function()
        if addon.isAnnouncer then
            addon:BuildAssignments()
        else
            addon:RequestSync()
        end
    end)
    f.reassignBtn = reassignBtn

    local announceBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    announceBtn:SetSize(btnW, 22)
    announceBtn:SetPoint("LEFT", reassignBtn, "RIGHT", 4, 0)
    announceBtn:SetText("Announce")
    StyleButton(announceBtn, 0.06, 0.14, 0.17)
    announceBtn:SetScript("OnClick", function() addon:AnnounceAllAssignments() end)
    f.announceBtn = announceBtn

    local nextBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    nextBtn:SetSize(btnW, 22)
    nextBtn:SetPoint("LEFT", announceBtn, "RIGHT", 4, 0)
    nextBtn:SetText("Next")
    StyleButton(nextBtn, 0.08, 0.24, 0.29)
    nextBtn:GetFontString():SetTextColor(0.85, 1.0, 1.0)
    nextBtn:SetScript("OnClick", function() addon:AnnounceNext() end)
    f.nextBtn = nextBtn

    -- Separator above Hard Reset link
    local resetSep = f:CreateTexture(nil, "ARTWORK")
    resetSep:SetHeight(1)
    resetSep:SetPoint("BOTTOMLEFT",  f, "BOTTOMLEFT",  PADDING, 23)
    resetSep:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -PADDING, 23)
    resetSep:SetColorTexture(ACCENT_R, ACCENT_G, ACCENT_B, 0.22)
    f.resetSep = resetSep

    -- Hard Reset link (small, bottom)
    local resetLink = CreateFrame("Button", nil, f)
    resetLink:SetSize(FRAME_WIDTH - PADDING * 2, 14)
    resetLink:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", PADDING, 4)
    local resetText = resetLink:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    resetText:SetAllPoints()
    resetText:SetText("|cffff7777Hard Reset|r")
    resetText:SetJustifyH("CENTER")
    resetLink:SetScript("OnClick", function()
        addon:HardReset()
        if f.nextBtn then f.nextBtn:Enable() end
    end)
    resetLink:SetScript("OnEnter", function() resetText:SetText("|cffff9999Hard Reset|r") end)
    resetLink:SetScript("OnLeave", function() resetText:SetText("|cffff7777Hard Reset|r") end)
    f.resetLink = resetLink

    -- Confirmation buttons: [Accept] [Edit] — shown during awaitingConfirmation
    local confirmBtnW = math.floor((FRAME_WIDTH - PADDING * 2 - 4) / 2)

    local acceptBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    acceptBtn:SetSize(confirmBtnW, 22)
    acceptBtn:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", PADDING, btnY)
    acceptBtn:SetText("Accept")
    StyleButton(acceptBtn, 0.05, 0.24, 0.16)
    acceptBtn:SetScript("OnClick", function() addon:AcceptAssignments() end)
    acceptBtn:Hide()
    f.acceptBtn = acceptBtn

    local editBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    editBtn:SetSize(confirmBtnW, 22)
    editBtn:SetPoint("LEFT", acceptBtn, "RIGHT", 4, 0)
    editBtn:SetText("Edit")
    StyleButton(editBtn, 0.08, 0.16, 0.22)
    editBtn:SetScript("OnClick", function() addon:EditAssignments() end)
    editBtn:Hide()
    f.editBtn = editBtn

    -- Confirmation prompt label — anchored above the Accept/Edit buttons
    local confirmLabel = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    confirmLabel:SetPoint("BOTTOM", f, "BOTTOM", 0, btnY + 22)
    confirmLabel:SetWidth(FRAME_WIDTH - PADDING * 2)
    confirmLabel:SetJustifyH("CENTER")
    confirmLabel:SetText("|cff7df9ffAccept assignments or edit first?|r")
    confirmLabel:Hide()
    f.confirmLabel = confirmLabel

    f:Hide()
    UI.frame = f
end

-------------------------------------------------------------------------------
-- Refresh
-------------------------------------------------------------------------------
function UI:Refresh()
    if not self.frame then return end

    for i, row in ipairs(rows) do
        local wave   = addon.beaconWaves[i]
        local player = addon.assignments[i] or "--"

        row.waveLabel:SetText("|cff7df9ffW|r|cffffffff" .. (wave or "?") .. "|r")

        if addon.announced[i] then
            row.nameLabel:SetText("|cff7dffb2" .. player .. "|r")
        elseif i == addon.nextManual then
            row.nameLabel:SetText("|cff7df9ff" .. player .. "|r")
        else
            row.nameLabel:SetText(player)
        end

        SetRowHighlight(row, i)

        -- Remind button: enabled for announcer with a valid assignment, not during confirmation
        if row.remindBtn then
            if addon.isAnnouncer and addon.assignments[i] and not addon.awaitingConfirmation then
                row.remindBtn:Enable()
                row.remindBtn:SetAlpha(1.0)
                row.remindBtn.icon:SetTexture("Interface\\Buttons\\UI-GuildButton-PublicNote-Up")
                row.remindBtn.icon:SetVertexColor(0.55, 0.95, 1.0)
                row.remindBtn.bg:SetColorTexture(0.07, 0.18, 0.22, 0.90)
            else
                row.remindBtn:Disable()
                row.remindBtn:SetAlpha(1.0)
                row.remindBtn.icon:SetTexture("Interface\\Buttons\\UI-GuildButton-PublicNote-Disabled")
                row.remindBtn.icon:SetVertexColor(0.35, 0.42, 0.45)
                row.remindBtn.bg:SetColorTexture(0.07, 0.09, 0.10, 0.70)
            end
        end
    end

    -- Toggle between confirmation buttons and normal buttons
    local confirming = addon.awaitingConfirmation and addon.isAnnouncer
    local normalHeight = TITLE_HEIGHT + (NUM_WAVES * ROW_HEIGHT) + FOOTER_HEIGHT
    if confirming then
        self.frame:SetHeight(normalHeight + 18)  -- extra space for confirm label
    else
        self.frame:SetHeight(normalHeight)
    end

    if self.frame.acceptBtn then
        if confirming then
            self.frame.acceptBtn:Show()
            self.frame.editBtn:Show()
            self.frame.confirmLabel:Show()
            self.frame.reassignBtn:Hide()
            self.frame.announceBtn:Hide()
            self.frame.nextBtn:Hide()
            self.frame.resetLink:Hide()
            if self.frame.resetSep then self.frame.resetSep:Hide() end
        else
            self.frame.acceptBtn:Hide()
            self.frame.editBtn:Hide()
            self.frame.confirmLabel:Hide()
            self.frame.reassignBtn:Show()
            self.frame.announceBtn:Show()
            self.frame.nextBtn:Show()
            self.frame.resetLink:Show()
            if self.frame.resetSep then self.frame.resetSep:Show() end
        end
    end

    -- Next button state
    if self.frame.nextBtn and not confirming then
        if not addon.isAnnouncer then
            self.frame.nextBtn:SetText("Next")
            self.frame.nextBtn:Disable()
        else
            local ni = addon.nextManual
            if ni <= 5 then
                self.frame.nextBtn:SetText("Next")
                self.frame.nextBtn:Enable()
            else
                self.frame.nextBtn:SetText("Done")
                self.frame.nextBtn:Disable()
            end
        end
    end

    -- Announce button state (disabled for non-announcers)
    if self.frame.announceBtn and not confirming then
        if addon.isAnnouncer then
            self.frame.announceBtn:Enable()
        else
            self.frame.announceBtn:Disable()
        end
    end

    -- Sync status label
    if UI.syncLabel then
        local userCount = 0
        for _ in pairs(addon.addonUsers) do userCount = userCount + 1 end

        if userCount <= 1 then
            UI.syncLabel:SetText("")  -- solo mode, no indicator
        elseif addon.isAnnouncer then
            UI.syncLabel:SetText("|cff7dffb2Lead|r")
        else
            UI.syncLabel:SetText("|cff7df9ffSync|r")
        end
    end
end

-------------------------------------------------------------------------------
-- Help: print available commands
-------------------------------------------------------------------------------
local function PrintHelp()
    print("|cff7df9ff--- BeaconBuddy Commands ---|r")
    print("  |cffffff00/bb|r or |cffffff00/beaconbuddy|r - Toggle the BeaconBuddy window")
    print("  |cffffff00/bb show|r                 - Show the BeaconBuddy window")
    print("  |cffffff00/bb hide|r                 - Hide the BeaconBuddy window")
    print("  |cffffff00/bb reset|r                - Hard reset all assignments and state")
    print("  |cffffff00/bb settings|r             - Open the settings panel")
    print("  |cffffff00/bb help|r                 - Show this help message")
    print("  |cff888888/bmb still works as a legacy alias.|r")
end

-------------------------------------------------------------------------------
-- Settings panel
-------------------------------------------------------------------------------
local settingsFrame = nil

local function ToggleSettings()
    if settingsFrame then
        if settingsFrame:IsShown() then
            settingsFrame:Hide()
        else
            settingsFrame:Show()
        end
        return
    end

    -- Build settings frame (once)
    settingsFrame = CreateFrame("Frame", "BeaconBuddySettingsFrame", UIParent, "BackdropTemplate")
    settingsFrame:SetSize(340, 200)
    settingsFrame:SetPoint("CENTER", UIParent, "CENTER", 0, 50)
    settingsFrame:SetMovable(true)
    settingsFrame:EnableMouse(true)
    settingsFrame:RegisterForDrag("LeftButton")
    settingsFrame:SetScript("OnDragStart", settingsFrame.StartMoving)
    settingsFrame:SetScript("OnDragStop", settingsFrame.StopMovingOrSizing)
    settingsFrame:SetClampedToScreen(true)

    ApplyModernBackdrop(settingsFrame, 0.96)
    AddHeaderBar(settingsFrame, TITLE_HEIGHT)

    local LEFT_PAD = 12
    local yOffset  = -8

    -- Title
    local titleIcon = settingsFrame:CreateTexture(nil, "ARTWORK")
    titleIcon:SetSize(18, 18)
    titleIcon:SetPoint("TOPLEFT", settingsFrame, "TOPLEFT", LEFT_PAD, -6)
    titleIcon:SetTexture("Interface\\Icons\\INV_Misc_EngGizmos_20")
    titleIcon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

    local title = settingsFrame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    title:SetPoint("LEFT", titleIcon, "RIGHT", 6, 0)
    local addonVersion = GetAddOnMetadata("BeaconBuddy", "Version") or "?"
    title:SetText("|cff7df9ffBeaconBuddy|r |cffffffffSettings|r |cff888888v" .. addonVersion .. "|r")
    yOffset = yOffset - 30

    -- Title accent line (matches main frame)
    local settingsAccent = settingsFrame:CreateTexture(nil, "ARTWORK")
    settingsAccent:SetHeight(2)
    settingsAccent:SetPoint("TOPLEFT",  settingsFrame, "TOPLEFT",  LEFT_PAD, yOffset + 6)
    settingsAccent:SetPoint("TOPRIGHT", settingsFrame, "TOPRIGHT", -LEFT_PAD, yOffset + 6)
    settingsAccent:SetColorTexture(ACCENT_R, ACCENT_G, ACCENT_B, 0.72)

    -- Close button
    local closeBtn = CreateFrame("Button", nil, settingsFrame, "UIPanelCloseButton")
    closeBtn:SetSize(20, 20)
    closeBtn:SetPoint("TOPRIGHT", settingsFrame, "TOPRIGHT", 1, 1)
    closeBtn:SetScript("OnClick", function() settingsFrame:Hide() end)

    -- Row 1: Checkbox — announce after 2nd boss
    local cbBoss = CreateFrame("CheckButton", "BeaconBuddySettingsBoss2CB", settingsFrame, "UICheckButtonTemplate")
    cbBoss:SetSize(22, 22)
    cbBoss:SetPoint("TOPLEFT", settingsFrame, "TOPLEFT", LEFT_PAD, yOffset)
    cbBoss:SetChecked(addon:GetSetting("announceAfterBoss2") or false)
    cbBoss:SetScript("OnClick", function(self)
        addon:SetSetting("announceAfterBoss2", self:GetChecked())
    end)

    local cbBossLabel = settingsFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    cbBossLabel:SetPoint("LEFT", cbBoss, "RIGHT", 6, 0)
    cbBossLabel:SetText("Announce assignments after 2nd boss dies")
    yOffset = yOffset - 26

    -- Row 2: Checkbox — per-wave auto-announce
    local cbWave = CreateFrame("CheckButton", "BeaconBuddySettingsWaveCB", settingsFrame, "UICheckButtonTemplate")
    cbWave:SetSize(22, 22)
    cbWave:SetPoint("TOPLEFT", settingsFrame, "TOPLEFT", LEFT_PAD, yOffset)
    cbWave:SetChecked(addon:GetSetting("waveAnnounceEnabled") ~= false)
    cbWave:SetScript("OnClick", function(self)
        addon:SetSetting("waveAnnounceEnabled", self:GetChecked())
    end)

    local cbWaveLabel = settingsFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    cbWaveLabel:SetPoint("LEFT", cbWave, "RIGHT", 6, 0)
    cbWaveLabel:SetText("Auto-announce per wave")
    yOffset = yOffset - 30

    -- Row 3: Slider — wave announce delay
    local sliderLabel = settingsFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    sliderLabel:SetPoint("TOPLEFT", settingsFrame, "TOPLEFT", LEFT_PAD + 4, yOffset)
    sliderLabel:SetText("Wave announce delay:")

    local curDelay = addon:GetSetting("waveAnnounceDelay") or 12
    local sliderValue = settingsFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    sliderValue:SetPoint("LEFT", sliderLabel, "RIGHT", 4, 0)
    sliderValue:SetText("|cffffffff" .. curDelay .. "s|r")
    yOffset = yOffset - 22

    local slider = CreateFrame("Slider", "BeaconBuddyDelaySlider", settingsFrame, "OptionsSliderTemplate")
    slider:SetSize(295, 14)
    slider:SetPoint("TOPLEFT", settingsFrame, "TOPLEFT", LEFT_PAD + 14, yOffset)

    -- Add a visible track background so the slider line doesn't blend into the frame
    local track = slider:CreateTexture(nil, "BACKGROUND")
    track:SetHeight(4)
    track:SetPoint("LEFT", slider, "LEFT", 0, 0)
    track:SetPoint("RIGHT", slider, "RIGHT", 0, 0)
    track:SetColorTexture(ACCENT_R, ACCENT_G, ACCENT_B, 0.35)
    slider:SetMinMaxValues(2, 30)
    slider:SetValueStep(1)
    slider:SetObeyStepOnDrag(true)
    slider:SetValue(curDelay)
    slider.Low:SetText("2s")
    slider.High:SetText("30s")

    slider:SetScript("OnValueChanged", function(self, value)
        value = math.floor(value + 0.5)
        addon:SetSetting("waveAnnounceDelay", value)
        sliderValue:SetText("|cffffffff" .. value .. "s|r")
    end)

    settingsFrame:Show()
end

-------------------------------------------------------------------------------
-- Slash commands: /bb, /beaconbuddy, and legacy /bmb
-- All commands work anywhere — no zone gate on UI interaction.
-------------------------------------------------------------------------------
SLASH_BEACONBUDDY1 = "/bb"
SLASH_BEACONBUDDY2 = "/beaconbuddy"
SLASH_BEACONBUDDY3 = "/bmb"
SlashCmdList["BEACONBUDDY"] = function(msg)
    local cmd = msg:lower():match("^%s*(.-)%s*$")
    if cmd == "help" then
        PrintHelp()
    elseif cmd == "reset" then
        addon:HardReset()
    elseif cmd == "show" then
        if UI.frame then
            UI.frame:Show()
        end
    elseif cmd == "hide" then
        if UI.frame then UI.frame:Hide() end
    elseif cmd == "settings" then
        ToggleSettings()
    elseif cmd == "" then
        -- No argument: show help
        PrintHelp()
    else
        -- Unknown command: show help
        print(ANNOUNCE_PREFIX .. " Unknown command: " .. cmd)
        PrintHelp()
    end
end

-------------------------------------------------------------------------------
-- Init
-------------------------------------------------------------------------------
local initFrame = CreateFrame("Frame")
initFrame:RegisterEvent("PLAYER_LOGIN")
initFrame:SetScript("OnEvent", function(self, event)
    if event == "PLAYER_LOGIN" then
        BuildMainFrame()
        self:UnregisterEvent("PLAYER_LOGIN")
    end
end)
