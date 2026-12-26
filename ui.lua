-- Modernized UI using 12.x Blizzard templates
local _, NS = ...
local Data = NS.Data
local Core = NS.Core
local Ui = NS.Ui

local FALLBACK_ICON = "Interface\\Icons\\INV_Misc_QuestionMark"
local ROW_HEIGHT = 40

local function FormatEntryText(meta)
    local name = meta.displayName or meta.cacheName or ("Cache #" .. tostring(meta.id))
    local state = Data.GetContainerDiffState(meta, Data.selectedDifficulty)
    if not state or state.status == "pending" then
        return name .. " |cff888888(...)|r"
    end
    local count = state.items and #state.items or 0
    if count == 0 then
        return name .. " |cff00ff00(0)|r"
    end
    return name .. " |cffffd100(" .. count .. ")|r"
end

local function SaveWindowPosition(frame)
    Data.InitSavedVariables()
    local point, _, relativePoint, x, y = frame:GetPoint(1)
    if point and relativePoint then
        BonusRollBrowserDB.position = {
            point = point,
            relativePoint = relativePoint,
            x = x,
            y = y,
        }
    end
end

local function RestoreWindowPosition(frame)
    local pos = BonusRollBrowserDB and BonusRollBrowserDB.position
    frame:ClearAllPoints()
    if pos and pos.point and pos.relativePoint then
        frame:SetPoint(pos.point, UIParent, pos.relativePoint, pos.x or 0, pos.y or 0)
    else
        frame:SetPoint("CENTER")
    end
end

local function GetActiveLootSpecInfo()
    local lootSpecID = GetLootSpecialization and GetLootSpecialization() or 0
    local isCurrent = (lootSpecID == 0)
    local specID = lootSpecID

    if isCurrent and C_SpecializationInfo and C_SpecializationInfo.GetSpecialization then
        local currentIndex = C_SpecializationInfo.GetSpecialization()
        if currentIndex and C_SpecializationInfo.GetSpecializationInfo then
            specID = C_SpecializationInfo.GetSpecializationInfo(currentIndex)
        end
    end

    if specID and specID > 0 and GetSpecializationInfoByID then
        local _, name, _, icon = GetSpecializationInfoByID(specID)
        return name, icon, isCurrent
    end

    return "Unknown", FALLBACK_ICON, isCurrent
end

function Ui.UpdateLootSpecDisplay()
    if not Ui.UiWindow or not Ui.UiWindow.specText then
        return
    end
    local name, icon, isCurrent = GetActiveLootSpecInfo()
    Ui.UiWindow.specIcon:SetTexture(icon or FALLBACK_ICON)
    if isCurrent then
        Ui.UiWindow.specText:SetText("Loot Spec: " .. (name or "Unknown") .. " |cff888888(Current)|r")
    else
        Ui.UiWindow.specText:SetText("Loot Spec: " .. (name or "Unknown"))
    end
end

local function BuildGroupedContainers()
    local raidGroups = {}
    local raidGroupOrder = {}
    local dungeons = {}
    local other = {}

    for _, meta in pairs(Data.containers) do
        if meta.isRaid == true then
            local groupName = meta.groupName or "Raids"
            if not raidGroups[groupName] then
                raidGroups[groupName] = {}
                table.insert(raidGroupOrder, groupName)
            end
            table.insert(raidGroups[groupName], meta)
        elseif meta.isRaid == false then
            table.insert(dungeons, meta)
        else
            table.insert(other, meta)
        end
    end

    local function SortByName(a, b)
        local na = a.displayName or a.cacheName or tostring(a.id)
        local nb = b.displayName or b.cacheName or tostring(b.id)
        return na < nb
    end

    table.sort(raidGroupOrder)
    for _, groupName in ipairs(raidGroupOrder) do
        table.sort(raidGroups[groupName], SortByName)
    end
    table.sort(dungeons, SortByName)
    table.sort(other, SortByName)

    return raidGroupOrder, raidGroups, dungeons, other
end

local function SetupSourceDropdown(dropdown)
    local function IsSelected(containerId)
        return Data.selectedContainer == containerId
    end

    local function SetSelected(containerId)
        Data.selectedContainer = containerId
        if Core.PrioritizeContainer then
            Core.PrioritizeContainer(containerId)
        end
        Ui.RefreshSelectedDisplay()
    end

    dropdown:SetDefaultText("Select Boss or Dungeon")
    dropdown:SetupMenu(function(_, rootDescription)
        rootDescription:SetTag("MENU_BONUS_ROLL_BROWSER_SOURCE")

        local raidGroupOrder, raidGroups, dungeons, other = BuildGroupedContainers()
        local hasAny = false

        for _, groupName in ipairs(raidGroupOrder) do
            hasAny = true
            rootDescription:CreateTitle(groupName)
            for _, meta in ipairs(raidGroups[groupName]) do
                rootDescription:CreateRadio(FormatEntryText(meta), IsSelected, SetSelected, meta.id)
            end
        end

        if #dungeons > 0 then
            if hasAny then
                rootDescription:CreateDivider()
            end
            hasAny = true
            rootDescription:CreateTitle("Mythic+ Dungeons")
            for _, meta in ipairs(dungeons) do
                rootDescription:CreateRadio(FormatEntryText(meta), IsSelected, SetSelected, meta.id)
            end
        end

        if #other > 0 then
            if hasAny then
                rootDescription:CreateDivider()
            end
            hasAny = true
            rootDescription:CreateTitle("Other")
            for _, meta in ipairs(other) do
                rootDescription:CreateRadio(FormatEntryText(meta), IsSelected, SetSelected, meta.id)
            end
        end

        if not hasAny then
            local emptyDesc = rootDescription:CreateTitle("No caches configured")
            if emptyDesc then
                emptyDesc:SetEnabled(false)
            end
        end
    end)
end

local function InitItemRow(button, elementData)
    if not button.initialized then
        button.initialized = true
        button:SetHeight(ROW_HEIGHT)
        button:RegisterForClicks("LeftButtonUp")

        button.bg = button:CreateTexture(nil, "BACKGROUND")
        button.bg:SetAllPoints()
        button.bg:SetColorTexture(0.10, 0.10, 0.12, 0.55)

        local highlight = button:CreateTexture(nil, "HIGHLIGHT")
        highlight:SetAllPoints()
        highlight:SetTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight")
        highlight:SetBlendMode("ADD")
        highlight:SetAlpha(0.35)

        button.iconBorder = button:CreateTexture(nil, "BORDER")
        button.iconBorder:SetSize(34, 34)
        button.iconBorder:SetPoint("LEFT", button, "LEFT", 5, 0)
        button.iconBorder:SetColorTexture(0.35, 0.35, 0.35, 1)

        button.icon = button:CreateTexture(nil, "ARTWORK")
        button.icon:SetSize(32, 32)
        button.icon:SetPoint("CENTER", button.iconBorder, "CENTER", 0, 0)
        button.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

        button.nameText = button:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        button.nameText:SetPoint("TOPLEFT", button.iconBorder, "TOPRIGHT", 8, -2)
        button.nameText:SetPoint("RIGHT", button, "RIGHT", -8, 0)
        button.nameText:SetJustifyH("LEFT")
        button.nameText:SetWordWrap(false)

        button.subText = button:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        button.subText:SetPoint("BOTTOMLEFT", button.iconBorder, "BOTTOMRIGHT", 8, 3)
        button.subText:SetPoint("RIGHT", button, "RIGHT", -8, 0)
        button.subText:SetJustifyH("LEFT")
        button.subText:SetWordWrap(false)

        button:SetScript("OnEnter", function(self)
            local data = self.elementData
            if not data then
                return
            end
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            if data.link then
                GameTooltip:SetHyperlink(data.link)
            elseif data.id then
                GameTooltip:SetItemByID(data.id)
            else
                GameTooltip:SetText(data.name or "Unknown Item", 1, 1, 1)
            end
            GameTooltip:Show()
        end)

        button:SetScript("OnLeave", function()
            GameTooltip:Hide()
        end)

        button:SetScript("OnClick", function(self)
            local data = self.elementData
            if not data then
                return
            end
            local link = data.link
            if not link and data.id and C_Item and C_Item.GetItemInfo then
                link = select(2, C_Item.GetItemInfo(data.id))
                data.link = link
            end
            if not link then
                return
            end
            if IsModifiedClick("CHATLINK") and ChatEdit_InsertLink then
                ChatEdit_InsertLink(link)
            elseif IsModifiedClick("DRESSUP") and DressUpItemLink then
                DressUpItemLink(link)
            end
        end)
    end

    button.elementData = elementData

    -- Subtle alternating row shading
    local index = button:GetElementDataIndex()
    if index and (index % 2 == 0) then
        button.bg:SetColorTexture(0.14, 0.14, 0.17, 0.55)
    else
        button.bg:SetColorTexture(0.08, 0.08, 0.10, 0.45)
    end

    button.icon:SetTexture(elementData.icon or FALLBACK_ICON)
    button.iconBorder:SetColorTexture(0.35, 0.35, 0.35, 1)
    button.nameText:SetText(elementData.name or "Unknown Item")
    button.nameText:SetTextColor(1, 0.82, 0, 1)

    local subParts = {}
    if elementData.slot and elementData.slot ~= "" then
        table.insert(subParts, elementData.slot)
    end
    if elementData.armorType and elementData.armorType ~= "" then
        table.insert(subParts, elementData.armorType)
    end
    button.subText:SetText(#subParts > 0 and table.concat(subParts, "  •  ") or "")

    -- Load full item metadata asynchronously for exact quality color, link, and icon
    if elementData.id then
        local item = Item:CreateFromItemID(elementData.id)
        item:ContinueOnItemLoad(function()
            if button.elementData ~= elementData then
                return
            end
            local itemName = item:GetItemName()
            local itemIcon = item:GetItemIcon()
            local itemLink = item:GetItemLink()
            local qualityColor = item:GetItemQualityColor()

            if itemLink then
                elementData.link = itemLink
            end
            if itemIcon then
                elementData.icon = itemIcon
                button.icon:SetTexture(itemIcon)
            end
            if itemName then
                button.nameText:SetText(itemName)
            end
            if qualityColor then
                local r, g, b
                if qualityColor.color and qualityColor.color.GetRGB then
                    r, g, b = qualityColor.color:GetRGB()
                elseif qualityColor.GetRGB then
                    r, g, b = qualityColor:GetRGB()
                else
                    r, g, b = qualityColor.r, qualityColor.g, qualityColor.b
                end
                if r and g and b then
                    button.nameText:SetTextColor(r, g, b, 1)
                    button.iconBorder:SetColorTexture(r, g, b, 0.85)
                end
            end
        end)
    end
end

function Ui.UpdateDifficultyButtons()
    if not Ui.UiWindow or not Ui.UiWindow.difficultyButtons then
        return
    end
    local activeKey = Data.selectedDifficulty or "heroic"
    for key, btn in pairs(Ui.UiWindow.difficultyButtons) do
        if key == activeKey then
            btn:LockHighlight()
            local fs = btn:GetFontString()
            if fs then
                fs:SetTextColor(1, 0.82, 0, 1)
            end
        else
            btn:UnlockHighlight()
            local fs = btn:GetFontString()
            if fs then
                fs:SetTextColor(0.85, 0.85, 0.85, 1)
            end
        end
    end
end

local function ApplyScrollBoxBottomOffset(showNote)
    local frame = Ui.UiWindow
    if not frame or not frame.scrollBox or not frame.scrollBar then
        return
    end
    local bottomOffset = showNote and 24 or 6
    local barBottomOffset = showNote and 26 or 8

    frame.scrollBar:ClearAllPoints()
    frame.scrollBar:SetPoint("TOPRIGHT", frame.Inset, "TOPRIGHT", -6, -8)
    frame.scrollBar:SetPoint("BOTTOMRIGHT", frame.Inset, "BOTTOMRIGHT", -6, barBottomOffset)

    if frame.scrollBoxAnchorsWithBar then
        frame.scrollBoxAnchorsWithBar[2] = CreateAnchor("BOTTOMRIGHT", frame.Inset, "BOTTOMRIGHT", -22, bottomOffset)
    end
    if frame.scrollBoxAnchorsWithoutBar then
        frame.scrollBoxAnchorsWithoutBar[2] = CreateAnchor("BOTTOMRIGHT", frame.Inset, "BOTTOMRIGHT", -6, bottomOffset)
    end

    local rightOffset = frame.scrollBar:IsShown() and -22 or -6
    frame.scrollBox:ClearAllPoints()
    frame.scrollBox:SetPoint("TOPLEFT", frame.Inset, "TOPLEFT", 6, -6)
    frame.scrollBox:SetPoint("BOTTOMRIGHT", frame.Inset, "BOTTOMRIGHT", rightOffset, bottomOffset)

    if frame.mythicNoteText then
        if showNote then
            frame.mythicNoteText:Show()
        else
            frame.mythicNoteText:Hide()
        end
    end
end

function Ui.UpdateDifficultyBarVisibility()
    local frame = Ui.UiWindow
    if not frame or not frame.difficultyButtons or not frame.Inset then
        return
    end
    local meta = Data.selectedContainer and Data.containers[Data.selectedContainer] or nil
    local showBar = (meta ~= nil and meta.isRaid ~= false)

    for _, btn in pairs(frame.difficultyButtons) do
        if showBar then
            btn:Show()
        else
            btn:Hide()
        end
    end

    frame.Inset:ClearAllPoints()
    frame.Inset:SetPoint("TOPLEFT", frame, "TOPLEFT", 8, showBar and -112 or -86)
    frame.Inset:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -8, 8)
end

function Ui.RefreshSelectedDisplay()
    if not Ui.UiWindow then
        return
    end

    Ui.UpdateDifficultyBarVisibility()

    local scrollBox = Ui.UiWindow.scrollBox
    local statusText = Ui.UiWindow.statusText
    local containerId = Data.selectedContainer

    if not containerId or not Data.containers[containerId] then
        Core.Trace("Display id=nil diff=%s status=none items=0", tostring(Data.selectedDifficulty))
        ApplyScrollBoxBottomOffset(false)
        scrollBox:SetDataProvider(CreateDataProvider({}))
        statusText:SetText("Select a boss or dungeon above\nto view remaining bonus roll loot.")
        statusText:Show()
        return
    end

    local meta = Data.containers[containerId]
    local showMythicNote = (meta.isRaid == false)
    ApplyScrollBoxBottomOffset(showMythicNote)

    local state = Data.GetContainerDiffState(meta, Data.selectedDifficulty)
    local itemCount = (state and state.items) and #state.items or 0
    Core.Trace("Display id=%s diff=%s status=%s items=%d",
        tostring(containerId), tostring(Data.selectedDifficulty), tostring(state and state.status), itemCount)

    if not state or state.status == "pending" then
        scrollBox:SetDataProvider(CreateDataProvider({}))
        if meta.isRaid == true then
            local diffInfo = Data.GetDifficultyInfo(Data.selectedDifficulty)
            statusText:SetText("Loading " .. diffInfo.label .. " bonus roll items...")
        else
            statusText:SetText("Loading bonus roll items...")
        end
        statusText:Show()
        return
    end

    local items = state.items or {}
    if #items == 0 then
        scrollBox:SetDataProvider(CreateDataProvider({}))
        if meta.isRaid == true then
            local diffInfo = Data.GetDifficultyInfo(Data.selectedDifficulty)
            statusText:SetText("All items collected for " .. diffInfo.label .. "\n(or none eligible for your loot spec).")
        else
            statusText:SetText("All items collected for this source\n(or none eligible for your loot spec).")
        end
        statusText:Show()
        return
    end

    statusText:Hide()
    scrollBox:SetDataProvider(CreateDataProvider(items))
end

local function RefreshSourceDropdown()
    local dropdown = Ui.UiWindow and Ui.UiWindow.sourceDropdown
    if dropdown and dropdown.GenerateMenu and (not dropdown.IsMenuOpen or not dropdown:IsMenuOpen()) then
        dropdown:GenerateMenu()
    end
end

function Ui.OnContainerDataUpdated(containerId)
    if not Ui.UiWindow then
        return
    end
    RefreshSourceDropdown()
    if containerId == Data.selectedContainer then
        Ui.RefreshSelectedDisplay()
    end
end

function Ui.OnCacheListUpdated()
    if not Ui.UiWindow then
        return
    end
    RefreshSourceDropdown()
    Ui.RefreshSelectedDisplay()
end

function Ui.CreateUiWindow()
    if Ui.UiWindow then
        return
    end

    local mainFrame = CreateFrame("Frame", "BonusRollBrowserWindow", UIParent, "ButtonFrameTemplate")
    mainFrame:SetSize(380, 504)
    mainFrame:SetMovable(true)
    mainFrame:SetClampedToScreen(true)
    mainFrame:EnableMouse(true)
    mainFrame:RegisterForDrag("LeftButton")
    mainFrame:SetScript("OnDragStart", mainFrame.StartMoving)
    mainFrame:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        SaveWindowPosition(self)
    end)

    mainFrame:SetTitle("Bonus Roll Browser v" .. NS.Version)
    mainFrame:SetPortraitToAsset(NS.IconTexture)
    ButtonFrameTemplate_HideButtonBar(mainFrame)
    RestoreWindowPosition(mainFrame)

    -- Register for Escape-to-close
    if UISpecialFrames then
        local found = false
        for _, name in ipairs(UISpecialFrames) do
            if name == "BonusRollBrowserWindow" then
                found = true
                break
            end
        end
        if not found then
            table.insert(UISpecialFrames, "BonusRollBrowserWindow")
        end
    end

    -- Loot spec indicator (top row next to portrait)
    local specIcon = mainFrame:CreateTexture(nil, "ARTWORK")
    specIcon:SetSize(18, 18)
    specIcon:SetPoint("TOPLEFT", mainFrame, "TOPLEFT", 64, -30)
    specIcon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    mainFrame.specIcon = specIcon

    local specText = mainFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    specText:SetPoint("LEFT", specIcon, "RIGHT", 6, 0)
    specText:SetPoint("RIGHT", mainFrame, "RIGHT", -16, 0)
    specText:SetJustifyH("LEFT")
    mainFrame.specText = specText

    -- Dropdown & Refresh controls (second row)
    local sourceDropdown = CreateFrame("DropdownButton", nil, mainFrame, "WowStyle1DropdownTemplate")
    sourceDropdown:SetPoint("TOPLEFT", mainFrame, "TOPLEFT", 14, -56)
    sourceDropdown:SetWidth(278)
    SetupSourceDropdown(sourceDropdown)
    mainFrame.sourceDropdown = sourceDropdown

    local refreshButton = CreateFrame("Button", nil, mainFrame, "UIPanelButtonTemplate")
    refreshButton:SetSize(66, 22)
    refreshButton:SetPoint("LEFT", sourceDropdown, "RIGHT", 8, 0)
    refreshButton:SetText("Refresh")
    refreshButton:SetScript("OnClick", function()
        Core.RefreshAllTooltips()
    end)
    mainFrame.refreshButton = refreshButton

    -- Raid difficulty selector buttons (third row)
    local difficultyButtons = {}
    local btnWidth = 84
    local btnSpacing = 6
    local prevBtn = nil
    for _, diff in ipairs(Data.RAID_DIFFICULTIES) do
        local btn = CreateFrame("Button", nil, mainFrame, "UIPanelButtonTemplate")
        btn:SetSize(btnWidth, 22)
        if prevBtn then
            btn:SetPoint("LEFT", prevBtn, "RIGHT", btnSpacing, 0)
        else
            btn:SetPoint("TOPLEFT", mainFrame, "TOPLEFT", 14, -84)
        end
        btn:SetText(diff.shortLabel)
        btn:SetScript("OnClick", function()
            local selMeta = Data.selectedContainer and Data.containers[Data.selectedContainer] or nil
            Core.Trace("Click %s (prevDiff=%s, selected=%s, isRaid=%s)",
                tostring(diff.key), tostring(Data.selectedDifficulty), tostring(Data.selectedContainer), tostring(selMeta and selMeta.isRaid))
            Core.SetRaidDifficulty(diff.key)
        end)
        difficultyButtons[diff.key] = btn
        prevBtn = btn
    end
    mainFrame.difficultyButtons = difficultyButtons

    -- Reposition Inset below the three header rows
    mainFrame.Inset:ClearAllPoints()
    mainFrame.Inset:SetPoint("TOPLEFT", mainFrame, "TOPLEFT", 8, -112)
    mainFrame.Inset:SetPoint("BOTTOMRIGHT", mainFrame, "BOTTOMRIGHT", -8, 8)

    -- Scrollable item list inside Inset
    local scrollBox = CreateFrame("Frame", nil, mainFrame.Inset, "WowScrollBoxList")
    scrollBox:SetPoint("TOPLEFT", mainFrame.Inset, "TOPLEFT", 6, -6)
    scrollBox:SetPoint("BOTTOMRIGHT", mainFrame.Inset, "BOTTOMRIGHT", -22, 6)

    local scrollBar = CreateFrame("EventFrame", nil, mainFrame.Inset, "MinimalScrollBar")
    scrollBar:SetPoint("TOPRIGHT", mainFrame.Inset, "TOPRIGHT", -6, -8)
    scrollBar:SetPoint("BOTTOMRIGHT", mainFrame.Inset, "BOTTOMRIGHT", -6, 8)

    local view = CreateScrollBoxListLinearView(4, 4, 4, 4, 4)
    view:SetElementExtent(ROW_HEIGHT)
    view:SetElementInitializer("Button", InitItemRow)

    ScrollUtil.InitScrollBoxListWithScrollBar(scrollBox, scrollBar, view)
    local scrollBoxAnchorsWithBar = {
        CreateAnchor("TOPLEFT", mainFrame.Inset, "TOPLEFT", 6, -6),
        CreateAnchor("BOTTOMRIGHT", mainFrame.Inset, "BOTTOMRIGHT", -22, 6),
    }
    local scrollBoxAnchorsWithoutBar = {
        CreateAnchor("TOPLEFT", mainFrame.Inset, "TOPLEFT", 6, -6),
        CreateAnchor("BOTTOMRIGHT", mainFrame.Inset, "BOTTOMRIGHT", -6, 6),
    }
    ScrollUtil.AddManagedScrollBarVisibilityBehavior(scrollBox, scrollBar, scrollBoxAnchorsWithBar, scrollBoxAnchorsWithoutBar)

    mainFrame.scrollBox = scrollBox
    mainFrame.scrollBar = scrollBar
    mainFrame.scrollBoxAnchorsWithBar = scrollBoxAnchorsWithBar
    mainFrame.scrollBoxAnchorsWithoutBar = scrollBoxAnchorsWithoutBar

    -- Mythic+ +10 reward note banner (shown only when a dungeon is selected)
    local mythicNoteText = mainFrame.Inset:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    mythicNoteText:SetPoint("BOTTOMLEFT", mainFrame.Inset, "BOTTOMLEFT", 8, 6)
    mythicNoteText:SetPoint("BOTTOMRIGHT", mainFrame.Inset, "BOTTOMRIGHT", -8, 6)
    mythicNoteText:SetJustifyH("CENTER")
    mythicNoteText:SetText("|cff999999Note: Mythic+ caches reflect +10 max reward loot (below +10 not tracked).|r")
    mythicNoteText:Hide()
    mainFrame.mythicNoteText = mythicNoteText

    -- Empty / loading state text
    local statusText = mainFrame.Inset:CreateFontString(nil, "OVERLAY", "GameFontDisable")
    statusText:SetPoint("CENTER", mainFrame.Inset, "CENTER", 0, 0)
    statusText:SetWidth(320)
    statusText:SetJustifyH("CENTER")
    mainFrame.statusText = statusText

    mainFrame:Hide()
    Ui.UiWindow = mainFrame

    Ui.UpdateLootSpecDisplay()
    Ui.UpdateDifficultyButtons()
    Ui.UpdateDifficultyBarVisibility()
    Ui.RefreshSelectedDisplay()
end

function Ui.RegisterSlashCommand()
    SLASH_BONUSROLLBROWSER1 = "/brbr"
    SlashCmdList.BONUSROLLBROWSER = function(msg)
        local cmd = (msg or ""):match("^%s*(.-)%s*$"):lower()
        if cmd == "refresh" then
            Core.RefreshAllTooltips()
            print("|cff33ff99Bonus Roll Browser:|r Refreshing all bonus roll caches...")
        elseif cmd == "trace" then
            Data.traceEnabled = not Data.traceEnabled
            print("|cff33ff99Bonus Roll Browser:|r Trace logging " .. (Data.traceEnabled and "|cff00ff00enabled|r" or "|cffff5555disabled|r"))
        elseif cmd == "debug" then
            local total, raids, dungeons, other, pending, loadedWithItems, ejItemCount = Core.GetDebugStats()
            print(string.format(
                "|cff33ff99Bonus Roll Browser:|r Diff=%s, Total=%d, Raids=%d, Dungeons=%d, Other=%d, Pending=%d, LoadedWithItems=%d (EJ Raids=%d, EJ Dungeons=%d, EJ Items=%d)",
                tostring(Data.selectedDifficulty),
                total, raids, dungeons, other, pending, loadedWithItems,
                #(Data.ejIndex.raids or {}),
                #(Data.ejIndex.dungeons or {}),
                ejItemCount
            ))
        else
            if Ui.UiWindow then
                if Ui.UiWindow:IsShown() then
                    Ui.UiWindow:Hide()
                else
                    Ui.UpdateLootSpecDisplay()
                    Ui.RefreshSelectedDisplay()
                    Ui.UiWindow:Show()
                end
            end
        end
    end
end
