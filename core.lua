-- Core logic: native EJ indexing, cache matching, tooltip loading, and events
local _, NS = ...
local Data = NS.Data
local Ui = NS.Ui
local Core = NS.Core

-- Tooltip loader state (sequential queue to avoid dropping parallel punch-list lookups)
local loadQueue = {}
local activeContainerId = nil
local activeDiffKey = nil
local activeNeedsPrime = false
local activeTriedRaidFallback = false
local activeDataInstanceID = nil
local activeRetries = 0
local activeTimer = nil
local queueGeneration = 0
local specRefreshTimer = nil

local TOOLTIP_MAX_RETRIES = 3
local TOOLTIP_TIMEOUT = 1.2
local QUEUE_STEP_DELAY = 0.05

function Core.Trace(fmt, ...)
    if not Data.traceEnabled then
        return
    end
    local ok, msg = pcall(string.format, fmt, ...)
    if ok then
        print("|cff66ccff[BRB]|r " .. msg)
    end
end

local function CancelActiveTimer()
    if activeTimer then
        activeTimer:Cancel()
        activeTimer = nil
    end
end

local function ClearActiveState()
    CancelActiveTimer()
    activeContainerId = nil
    activeDiffKey = nil
    activeNeedsPrime = false
    activeTriedRaidFallback = false
    activeDataInstanceID = nil
    activeRetries = 0
end

local function PickValidDifficulty(candidates)
    for _, difficultyID in ipairs(candidates) do
        if EJ_IsValidInstanceDifficulty and EJ_IsValidInstanceDifficulty(difficultyID) then
            return difficultyID
        end
    end
    return candidates[1]
end

local function InsertEJItemByName(name, entry, lootNamesSet)
    if not name or name == "" then
        return
    end
    lootNamesSet[name] = true

    local bucket = Data.ejIndex.itemsByName[name]
    if not bucket then
        bucket = {}
        Data.ejIndex.itemsByName[name] = bucket
    end
    table.insert(bucket, entry)
end

local function RecordLootItem(itemInfo, instanceID, encounterID, isRaid, lootNamesSet, uncachedItems)
    if not itemInfo or not itemInfo.itemID then
        return
    end

    local resolvedEncounterID = encounterID or itemInfo.encounterID
    if itemInfo.name and itemInfo.name ~= "" then
        InsertEJItemByName(itemInfo.name, {
            itemID = itemInfo.itemID,
            name = itemInfo.name,
            icon = itemInfo.icon,
            link = itemInfo.link,
            slot = itemInfo.slot,
            armorType = itemInfo.armorType,
            encounterID = resolvedEncounterID,
            instanceID = instanceID,
            isRaid = isRaid,
        }, lootNamesSet)
    else
        table.insert(uncachedItems, {
            itemID = itemInfo.itemID,
            instanceID = instanceID,
            encounterID = resolvedEncounterID,
            isRaid = isRaid,
            slot = itemInfo.slot,
            armorType = itemInfo.armorType,
            lootNamesSet = lootNamesSet,
        })
    end
end

local function GetLootInfoSafe(index)
    if C_EncounterJournal and C_EncounterJournal.GetLootInfoByIndex then
        return C_EncounterJournal.GetLootInfoByIndex(index)
    end
    return nil
end

-- Build a native index of current-season raid bosses, M+ dungeons, and their loot tables.
function Core.BuildSeasonIndex()
    -- Save current Encounter Journal state so we don't disrupt the player's UI
    local prevTier = EJ_GetCurrentTier and EJ_GetCurrentTier() or nil
    local prevDiff = EJ_GetDifficulty and EJ_GetDifficulty() or nil
    local prevClassID, prevSpecID
    if EJ_GetLootFilter then
        prevClassID, prevSpecID = EJ_GetLootFilter()
    end
    local prevSlotFilter = C_EncounterJournal and C_EncounterJournal.GetSlotFilter and C_EncounterJournal.GetSlotFilter() or nil
    local prevInstanceID = EncounterJournal and EncounterJournal.instanceID or nil
    local prevEncounterID = EncounterJournal and EncounterJournal.encounterID or nil

    local newIndex = {
        raids = {},
        dungeons = {},
        itemsByName = {},
        built = false,
    }
    Data.ejIndex = newIndex
    local uncachedItems = {}

    local ok, err = pcall(function()
        if EJ_SetLootFilter then
            EJ_SetLootFilter(0, 0)
        end
        if C_EncounterJournal and C_EncounterJournal.ResetSlotFilter then
            C_EncounterJournal.ResetSlotFilter()
        end

        -- 1. Index current-season raids & bosses
        local currentTier = prevTier
        if (not currentTier or currentTier == 0) and EJ_GetNumTiers then
            currentTier = EJ_GetNumTiers()
        end
        if currentTier and currentTier > 0 and EJ_SelectTier then
            EJ_SelectTier(currentTier)
        end

        if EJ_GetInstanceByIndex then
            local raidIdx = 1
            while true do
                local instanceID, instanceName = EJ_GetInstanceByIndex(raidIdx, true)
                if not instanceID then
                    break
                end

                EJ_SelectInstance(instanceID)
                local diff = PickValidDifficulty({ 16, 15, 14 })
                if diff and EJ_SetDifficulty then
                    EJ_SetDifficulty(diff)
                end

                local bossIdx = 1
                while true do
                    local encounterName, _, encounterID = EJ_GetEncounterInfoByIndex(bossIdx, instanceID)
                    if not encounterID then
                        break
                    end

                    EJ_SelectEncounter(encounterID)
                    local lootNames = {}
                    local numLoot = EJ_GetNumLoot and EJ_GetNumLoot() or 0
                    for i = 1, numLoot do
                        local itemInfo = GetLootInfoSafe(i)
                        RecordLootItem(itemInfo, instanceID, encounterID, true, lootNames, uncachedItems)
                    end

                    table.insert(newIndex.raids, {
                        instanceID = instanceID,
                        instanceName = instanceName or ("Raid #" .. instanceID),
                        encounterID = encounterID,
                        encounterName = encounterName or ("Boss #" .. encounterID),
                        lootNames = lootNames,
                    })

                    bossIdx = bossIdx + 1
                end

                raidIdx = raidIdx + 1
            end
        end

        -- 2. Index current-season Mythic+ dungeons
        if C_ChallengeMode and C_ChallengeMode.GetMapTable then
            local challengeMapIDs = C_ChallengeMode.GetMapTable() or {}
            for _, challengeMapID in ipairs(challengeMapIDs) do
                local mapName, _, _, _, _, mapID = C_ChallengeMode.GetMapUIInfo(challengeMapID)
                local journalInstanceID = mapID and C_EncounterJournal and C_EncounterJournal.GetInstanceForGameMap
                    and C_EncounterJournal.GetInstanceForGameMap(mapID) or nil

                if journalInstanceID then
                    EJ_SelectInstance(journalInstanceID)
                    local diff = PickValidDifficulty({ 23, 2 })
                    if diff and EJ_SetDifficulty then
                        EJ_SetDifficulty(diff)
                    end

                    local lootNames = {}
                    local numLoot = EJ_GetNumLoot and EJ_GetNumLoot() or 0
                    for i = 1, numLoot do
                        local itemInfo = GetLootInfoSafe(i)
                        RecordLootItem(itemInfo, journalInstanceID, nil, false, lootNames, uncachedItems)
                    end

                    table.insert(newIndex.dungeons, {
                        instanceID = journalInstanceID,
                        instanceName = mapName or ("Dungeon #" .. journalInstanceID),
                        challengeMapID = challengeMapID,
                        lootNames = lootNames,
                    })
                end
            end
        end

        newIndex.built = true
    end)

    -- Always restore Encounter Journal state even if an error occurred
    if prevTier and prevTier > 0 and EJ_SelectTier then
        EJ_SelectTier(prevTier)
    end
    if prevClassID ~= nil and prevSpecID ~= nil and EJ_SetLootFilter then
        EJ_SetLootFilter(prevClassID, prevSpecID)
    end
    if prevSlotFilter ~= nil and C_EncounterJournal and C_EncounterJournal.SetSlotFilter then
        C_EncounterJournal.SetSlotFilter(prevSlotFilter)
    end
    if prevDiff and prevDiff > 0 and EJ_SetDifficulty then
        EJ_SetDifficulty(prevDiff)
    end
    if prevInstanceID and EJ_SelectInstance then
        EJ_SelectInstance(prevInstanceID)
        if prevEncounterID and EJ_SelectEncounter then
            EJ_SelectEncounter(prevEncounterID)
        end
    end

    if not ok and geterrorhandler then
        geterrorhandler()(err)
    end

    -- Asynchronously load uncached EJ loot items so names/icons/links populate itemsByName
    if #uncachedItems > 0 then
        local indexRef = newIndex
        local continuable = ContinuableContainer:Create()
        local itemObjects = {}
        local addedIDs = {}

        for _, entry in ipairs(uncachedItems) do
            local item = itemObjects[entry.itemID]
            if not item then
                item = Item:CreateFromItemID(entry.itemID)
                itemObjects[entry.itemID] = item
                if not addedIDs[entry.itemID] then
                    addedIDs[entry.itemID] = true
                    continuable:AddContinuable(item)
                end
            end
        end

        continuable:ContinueOnLoad(function()
            if Data.ejIndex ~= indexRef then
                return
            end
            for _, entry in ipairs(uncachedItems) do
                local item = itemObjects[entry.itemID]
                local name = item and item:GetItemName()
                if name and name ~= "" then
                    InsertEJItemByName(name, {
                        itemID = entry.itemID,
                        name = name,
                        icon = item:GetItemIcon(),
                        link = item:GetItemLink(),
                        slot = entry.slot,
                        armorType = entry.armorType,
                        encounterID = entry.encounterID,
                        instanceID = entry.instanceID,
                        isRaid = entry.isRaid,
                    }, entry.lootNamesSet)
                end
            end
            Core.ReResolveLoadedContainers()
            if Ui.OnCacheListUpdated then
                Ui.OnCacheListUpdated()
            end
        end)
    end
end

local function FindRaidByIDs(instanceID, encounterID)
    for _, raid in ipairs(Data.ejIndex.raids) do
        if encounterID and raid.encounterID == encounterID then
            return raid
        end
    end
    if instanceID and not encounterID then
        for _, raid in ipairs(Data.ejIndex.raids) do
            if raid.instanceID == instanceID then
                return raid
            end
        end
    end
    return nil
end

local function FindDungeonByInstanceID(instanceID)
    if not instanceID then
        return nil
    end
    for _, dungeon in ipairs(Data.ejIndex.dungeons) do
        if dungeon.instanceID == instanceID then
            return dungeon
        end
    end
    return nil
end

local function ApplyRaidMeta(meta, raid)
    meta.isRaid = true
    meta.instanceID = raid.instanceID
    meta.encounterID = raid.encounterID
    meta.challengeMapID = nil
    meta.displayName = raid.encounterName
    meta.groupName = raid.instanceName
end

local function ApplyDungeonMeta(meta, dungeon)
    meta.isRaid = false
    meta.instanceID = dungeon.instanceID
    meta.encounterID = nil
    meta.challengeMapID = dungeon.challengeMapID
    meta.displayName = dungeon.instanceName
    meta.groupName = "Mythic+ Dungeons"
end

-- Automatically match a bonus roll cache to its raid boss or dungeon
function Core.ResolveContainerMetadata(containerId, cacheName, parsedItemNames)
    local meta = Data.EnsureContainerEntry(containerId)
    if cacheName and cacheName ~= "" then
        meta.cacheName = cacheName
    end

    -- Priority 1: Known instanceID/encounterID (e.g. from SavedVariables auto-discovery)
    if meta.encounterID then
        local raid = FindRaidByIDs(meta.instanceID, meta.encounterID)
        if raid then
            ApplyRaidMeta(meta, raid)
            return meta
        end
    end
    if meta.instanceID then
        local dungeon = FindDungeonByInstanceID(meta.instanceID)
        if dungeon then
            ApplyDungeonMeta(meta, dungeon)
            return meta
        end
    end

    -- Priority 2: Loot-table matching against parsed tooltip item names
    if parsedItemNames and #parsedItemNames > 0 then
        local bestRaid, bestRaidScore = nil, 0
        for _, raid in ipairs(Data.ejIndex.raids) do
            local score = 0
            for _, itemName in ipairs(parsedItemNames) do
                if raid.lootNames[itemName] then
                    score = score + 1
                end
            end
            if score > bestRaidScore then
                bestRaidScore = score
                bestRaid = raid
            end
        end

        local bestDungeon, bestDungeonScore = nil, 0
        for _, dungeon in ipairs(Data.ejIndex.dungeons) do
            local score = 0
            for _, itemName in ipairs(parsedItemNames) do
                if dungeon.lootNames[itemName] then
                    score = score + 1
                end
            end
            if score > bestDungeonScore then
                bestDungeonScore = score
                bestDungeon = dungeon
            end
        end

        -- Prefer raid boss on ties
        if bestRaidScore > 0 and bestRaidScore >= bestDungeonScore then
            ApplyRaidMeta(meta, bestRaid)
            return meta
        elseif bestDungeonScore > 0 then
            ApplyDungeonMeta(meta, bestDungeon)
            return meta
        end
    end

    -- Priority 3: Case-insensitive name substring matching
    if meta.cacheName and meta.cacheName ~= "" then
        local lowerCache = meta.cacheName:lower()
        local suffix = lowerCache:match(":%s*(.+)$")

        for _, raid in ipairs(Data.ejIndex.raids) do
            if raid.encounterName and raid.encounterName ~= "" then
                local lowerTarget = raid.encounterName:lower()
                if lowerCache:find(lowerTarget, 1, true)
                    or (suffix and suffix ~= "" and lowerTarget:find(suffix, 1, true))
                then
                    ApplyRaidMeta(meta, raid)
                    return meta
                end
            end
        end

        for _, dungeon in ipairs(Data.ejIndex.dungeons) do
            if dungeon.instanceName and dungeon.instanceName ~= "" then
                local lowerTarget = dungeon.instanceName:lower()
                if lowerCache:find(lowerTarget, 1, true)
                    or (suffix and suffix ~= "" and lowerTarget:find(suffix, 1, true))
                then
                    ApplyDungeonMeta(meta, dungeon)
                    return meta
                end
            end
        end
    end

    -- Priority 4: Fallback
    meta.displayName = meta.cacheName or ("Cache #" .. containerId)
    meta.groupName = "Other"
    if meta.isRaid == nil then
        meta.isRaid = nil
    end
    return meta
end

local function ResolveLootEntry(itemName, meta)
    local bucket = Data.ejIndex.itemsByName[itemName]
    if bucket and #bucket > 0 then
        -- Prefer exact instance + encounter match
        if meta.instanceID then
            for _, candidate in ipairs(bucket) do
                if candidate.instanceID == meta.instanceID then
                    if not meta.encounterID or candidate.encounterID == meta.encounterID then
                        return candidate
                    end
                end
            end
            -- Next prefer same instance
            for _, candidate in ipairs(bucket) do
                if candidate.instanceID == meta.instanceID then
                    return candidate
                end
            end
        end
        return bucket[1]
    end
    return nil
end

local function CleanTooltipItemLine(rawText)
    if not rawText then
        return nil
    end

    -- Strip color escape sequences
    local text = rawText:gsub("^|c%x%x%x%x%x%x%x%x", ""):gsub("|r$", "")
    -- Trim leading/trailing whitespace
    text = text:match("^%s*(.-)%s*$")
    if not text or text == "" then
        return nil
    end

    -- Strip leading UTF-8 bullet (• = \226\128\162), dash, or asterisk
    local stripped = text:match("^\226\128\162%s*(.+)$")
        or text:match("^[%-%*]%s*(.+)$")
        or text

    -- Strip any color codes that were inside after the bullet
    stripped = stripped:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
    stripped = stripped:match("^%s*(.-)%s*$")

    if not stripped or stripped == "" then
        return nil
    end
    return stripped
end

local function ParseTooltip(info)
    if not info or not info.lines or #info.lines == 0 then
        return false, false, nil, {}
    end

    local retrievingText = RETRIEVING_ITEM_INFO
    local punchHeader = PUNCH_LIST_ITEM_CACHE_TOOLTIP
    local blankType = Enum and Enum.TooltipDataLineType and Enum.TooltipDataLineType.Blank
    local sellPriceType = Enum and Enum.TooltipDataLineType and Enum.TooltipDataLineType.SellPrice
    local separatorType = Enum and Enum.TooltipDataLineType and Enum.TooltipDataLineType.Separator

    local cacheName = info.lines[1] and info.lines[1].leftText or nil
    if cacheName then
        cacheName = cacheName:gsub("^|c%x%x%x%x%x%x%x%x", ""):gsub("|r$", "")
        cacheName = cacheName:match("^%s*(.-)%s*$")
    end

    local headerFound = false
    local itemNames = {}

    for _, line in ipairs(info.lines) do
        local text = line.leftText
        if retrievingText and text == retrievingText then
            return false, false, nil, {}
        end

        if not headerFound then
            if punchHeader and text == punchHeader then
                headerFound = true
            end
        else
            if (blankType and line.type == blankType)
                or (sellPriceType and line.type == sellPriceType)
                or (separatorType and line.type == separatorType)
                or not text
                or text == ""
            then
                break
            end

            local itemName = CleanTooltipItemLine(text)
            if itemName then
                table.insert(itemNames, itemName)
            end
        end
    end

    return true, headerFound, cacheName, itemNames
end

local function BuildResolvedItems(itemNames, meta)
    local resolvedItems = {}
    for _, itemName in ipairs(itemNames) do
        local ejItem = ResolveLootEntry(itemName, meta)
        if ejItem then
            table.insert(resolvedItems, {
                id = ejItem.itemID,
                name = ejItem.name or itemName,
                icon = ejItem.icon,
                link = ejItem.link,
                slot = ejItem.slot,
                armorType = ejItem.armorType,
            })
        else
            table.insert(resolvedItems, {
                id = nil,
                name = itemName,
                icon = nil,
                link = nil,
                slot = nil,
                armorType = nil,
            })
        end
    end
    return resolvedItems
end

local function GetQueryContexts(meta, diffKey, forceRaidFallback)
    if meta.isRaid == true or forceRaidFallback then
        local diffInfo = Data.GetDifficultyInfo(diffKey or Data.selectedDifficulty)
        return diffInfo.itemContext, diffInfo.treasureContextLevel, true
    end
    -- Note: Mythic+ dungeon caches default to the +10 max reward pool; loot below +10 is not detected separately.
    local treasureLevel = (meta.treasureContextLevel and meta.treasureContextLevel > 0) and meta.treasureContextLevel or nil
    return meta.itemContext, treasureLevel, false
end

local function EnqueueOrPrioritize(containerId, diffKey, needsPrime, toFront)
    for i, entry in ipairs(loadQueue) do
        if entry.containerId == containerId and entry.diffKey == diffKey then
            entry.needsPrime = entry.needsPrime or needsPrime
            if toFront and i > 1 then
                table.remove(loadQueue, i)
                table.insert(loadQueue, 1, entry)
            end
            return
        end
    end
    local entry = {
        containerId = containerId,
        diffKey = diffKey,
        needsPrime = needsPrime and true or false,
    }
    if toFront then
        table.insert(loadQueue, 1, entry)
    else
        table.insert(loadQueue, entry)
    end
end

local function FinalizeContainer(containerId, diffKey, cacheName, itemNames, usedRaidContext)
    local meta = Core.ResolveContainerMetadata(containerId, cacheName, itemNames)

    -- If a base (non-raid-context) query just discovered that this cache is actually a raid boss,
    -- discard the base-context item pool and re-query with the active raid difficulty context.
    if meta.isRaid == true and not usedRaidContext then
        meta.itemsByDifficulty["default"] = nil
        local activeDiff = Data.selectedDifficulty
        local activeState = Data.GetContainerDiffState(meta, activeDiff)
        activeState.status = "pending"
        activeState.items = {}
        activeState.rawItemNames = {}
        meta.status = "pending"
        meta.items = {}
        meta.rawItemNames = nil

        EnqueueOrPrioritize(containerId, activeDiff, true, true)
        Core.Trace("RequeueRaid id=%s diff=%s (promoted from base query)",
            tostring(containerId), tostring(activeDiff))

        if Ui.OnContainerDataUpdated then
            Ui.OnContainerDataUpdated(containerId)
        end
        return
    end

    local targetKey
    if meta.isRaid == true then
        targetKey = (diffKey and diffKey ~= "default") and diffKey or Data.selectedDifficulty
    else
        targetKey = "default"
    end
    local state = Data.GetContainerDiffState(meta, targetKey)
    local resolvedItems = BuildResolvedItems(itemNames, meta)

    state.rawItemNames = itemNames
    state.items = resolvedItems
    state.status = "loaded"

    -- Mirror active difficulty state onto top-level fields for convenience/debugging
    if targetKey == "default" or targetKey == Data.selectedDifficulty then
        meta.rawItemNames = itemNames
        meta.items = resolvedItems
        meta.status = "loaded"
    end

    Core.Trace("Finalize id=%s diff=%s targetKey=%s isRaid=%s items=%d",
        tostring(containerId), tostring(diffKey), tostring(targetKey), tostring(meta.isRaid), #resolvedItems)

    if Ui.OnContainerDataUpdated then
        Ui.OnContainerDataUpdated(containerId)
    end
end

function Core.ReResolveLoadedContainers()
    for containerId, meta in pairs(Data.containers) do
        if type(meta.itemsByDifficulty) == "table" then
            local wasRaid = (meta.isRaid == true)

            -- Use any loaded raw item names to refine boss/dungeon matching first
            local sampleNames = nil
            for _, state in pairs(meta.itemsByDifficulty) do
                if state.status == "loaded" and state.rawItemNames and #state.rawItemNames > 0 then
                    sampleNames = state.rawItemNames
                    break
                end
            end
            if sampleNames then
                Core.ResolveContainerMetadata(containerId, meta.cacheName, sampleNames)
            elseif meta.cacheName then
                Core.ResolveContainerMetadata(containerId, meta.cacheName, nil)
            end

            -- If EJ loading just promoted this cache from base/other to a raid boss,
            -- drop the base-context bucket and re-query with the true raid difficulty context.
            if not wasRaid and meta.isRaid == true then
                meta.itemsByDifficulty["default"] = nil
                local activeKey = Data.selectedDifficulty
                local activeState = Data.GetContainerDiffState(meta, activeKey)
                if activeState.status ~= "loaded" then
                    meta.status = "pending"
                    meta.items = {}
                    meta.rawItemNames = nil
                    Core.QueryContainerTooltip(containerId, activeKey, true)
                end
            end

            for key, state in pairs(meta.itemsByDifficulty) do
                if state.status == "loaded" then
                    state.items = BuildResolvedItems(state.rawItemNames or {}, meta)
                    if key == "default" or key == Data.selectedDifficulty then
                        meta.items = state.items
                        meta.rawItemNames = state.rawItemNames
                        meta.status = "loaded"
                    end
                end
            end
        end
    end
end

local ProcessNextInQueue

local function ScheduleNextInQueue(gen)
    C_Timer.After(QUEUE_STEP_DELAY, function()
        if queueGeneration == gen then
            ProcessNextInQueue()
        end
    end)
end

local function QueryActiveContainer()
    if not activeContainerId then
        return
    end

    local containerId = activeContainerId
    local diffKey = activeDiffKey
    local gen = queueGeneration
    local meta = Data.EnsureContainerEntry(containerId)
    local itemContext, treasureLevel, usedRaidContext = GetQueryContexts(meta, diffKey, activeTriedRaidFallback)

    -- Cache-bust stale spec/difficulty-cached variants by priming with the base context
    -- on a separate frame (equivalent to the SetItemRef workaround without displaying ItemRefTooltip).
    if itemContext ~= nil and activeNeedsPrime then
        activeNeedsPrime = false
        Core.Trace("Query id=%s diff=%s ctx=%s/%s prime=true",
            tostring(containerId), tostring(diffKey), tostring(itemContext), tostring(treasureLevel))
        C_TooltipInfo.GetItemByID(containerId)
        CancelActiveTimer()
        activeTimer = C_Timer.NewTimer(QUEUE_STEP_DELAY, function()
            activeTimer = nil
            if queueGeneration == gen and activeContainerId == containerId then
                QueryActiveContainer()
            end
        end)
        return
    end

    local info = C_TooltipInfo.GetItemByID(containerId, nil, itemContext, treasureLevel)
    local isReady, headerFound, cacheName, itemNames = ParseTooltip(info)

    Core.Trace("Query id=%s diff=%s ctx=%s/%s prime=false ready=%s hdr=%s n=%d retries=%d",
        tostring(containerId), tostring(diffKey), tostring(itemContext), tostring(treasureLevel),
        tostring(isReady), tostring(headerFound), #(itemNames or {}), activeRetries)

    if isReady and headerFound then
        ClearActiveState()
        FinalizeContainer(containerId, diffKey, cacheName, itemNames, usedRaidContext)
        ScheduleNextInQueue(gen)
        return
    end

    if activeRetries < TOOLTIP_MAX_RETRIES or not isReady then
        activeRetries = activeRetries + 1
        activeDataInstanceID = info and info.dataInstanceID or nil

        CancelActiveTimer()
        activeTimer = C_Timer.NewTimer(TOOLTIP_TIMEOUT, function()
            activeTimer = nil
            if queueGeneration ~= gen or activeContainerId ~= containerId then
                return
            end
            -- One final read before finalizing
            local finalInfo = C_TooltipInfo.GetItemByID(containerId, nil, itemContext, treasureLevel)
            local finalReady, finalHeader, finalName, finalItems = ParseTooltip(finalInfo)

            Core.Trace("QueryTimeout id=%s diff=%s ctx=%s/%s ready=%s hdr=%s n=%d retries=%d",
                tostring(containerId), tostring(diffKey), tostring(itemContext), tostring(treasureLevel),
                tostring(finalReady), tostring(finalHeader), #(finalItems or {}), activeRetries)

            -- If an unmatched ("Other") cache returned no punch-list header, try one pass
            -- with the active raid difficulty context in case it's an unmatched raid boss.
            if not finalHeader and meta.isRaid == nil and not activeTriedRaidFallback then
                activeTriedRaidFallback = true
                activeRetries = 0
                activeDataInstanceID = nil
                activeNeedsPrime = true
                QueryActiveContainer()
                return
            end

            ClearActiveState()
            FinalizeContainer(containerId, diffKey, finalName or cacheName, finalItems or {}, usedRaidContext)
            ScheduleNextInQueue(gen)
        end)
        return
    end

    if not headerFound and meta.isRaid == nil and not activeTriedRaidFallback then
        activeTriedRaidFallback = true
        activeRetries = 0
        activeDataInstanceID = nil
        activeNeedsPrime = true
        QueryActiveContainer()
        return
    end

    ClearActiveState()
    FinalizeContainer(containerId, diffKey, cacheName, itemNames, usedRaidContext)
    ScheduleNextInQueue(gen)
end

ProcessNextInQueue = function()
    if activeContainerId or #loadQueue == 0 then
        return
    end

    local entry = table.remove(loadQueue, 1)
    activeContainerId = entry.containerId
    activeDiffKey = entry.diffKey
    activeNeedsPrime = entry.needsPrime
    activeTriedRaidFallback = false
    activeDataInstanceID = nil
    activeRetries = 0
    CancelActiveTimer()
    QueryActiveContainer()
end

function Core.PrioritizeContainer(containerId)
    if not containerId then
        return
    end
    local meta = Data.containers[containerId]
    if not meta then
        return
    end
    local state = Data.GetContainerDiffState(meta, Data.selectedDifficulty)
    if state.status ~= "pending" or activeContainerId == containerId then
        return
    end

    local targetDiff = (meta.isRaid == true) and Data.selectedDifficulty or "default"
    for i, entry in ipairs(loadQueue) do
        if entry.containerId == containerId and (entry.diffKey == targetDiff or entry.diffKey == Data.selectedDifficulty) then
            if i > 1 then
                table.remove(loadQueue, i)
                table.insert(loadQueue, 1, entry)
            end
            break
        end
    end
end

function Core.QueryContainerTooltip(containerId, diffKey, needsPrime)
    if not containerId then
        return
    end
    local meta = Data.EnsureContainerEntry(containerId)
    local resolvedDiff = diffKey or ((meta.isRaid == true) and Data.selectedDifficulty or "default")
    if activeContainerId == containerId and activeDiffKey == resolvedDiff then
        QueryActiveContainer()
        return
    end
    EnqueueOrPrioritize(containerId, resolvedDiff, needsPrime, true)
    ProcessNextInQueue()
end

function Core.RefreshRaidDifficultyTooltips(diffKey)
    local diffInfo = Data.GetDifficultyInfo(diffKey)
    local key = diffInfo.key

    queueGeneration = queueGeneration + 1
    ClearActiveState()
    table.wipe(loadQueue)

    local cacheIDs = Data.GetAllCacheIDs()
    for _, containerId in ipairs(cacheIDs) do
        local meta = Data.EnsureContainerEntry(containerId)
        if meta.isRaid == true then
            local state = Data.GetContainerDiffState(meta, key)
            if state.status ~= "loaded" then
                table.insert(loadQueue, {
                    containerId = containerId,
                    diffKey = key,
                    needsPrime = true,
                })
            end
        elseif meta.isRaid == nil then
            local state = Data.GetContainerDiffState(meta, "default")
            if state.status ~= "loaded" then
                table.insert(loadQueue, {
                    containerId = containerId,
                    diffKey = key,
                    needsPrime = true,
                })
            end
        end
    end

    if Data.selectedContainer then
        Core.PrioritizeContainer(Data.selectedContainer)
    end

    Core.Trace("RefreshRaidDiff key=%s queued=%d first=%s",
        tostring(key), #loadQueue, tostring(loadQueue[1] and loadQueue[1].containerId))

    if Ui.OnCacheListUpdated then
        Ui.OnCacheListUpdated()
    end

    local gen = queueGeneration
    C_Timer.After(0, function()
        if queueGeneration == gen then
            ProcessNextInQueue()
        end
    end)
end

function Core.SetRaidDifficulty(diffKey)
    local diffInfo = Data.GetDifficultyInfo(diffKey)
    Data.InitSavedVariables()
    Data.selectedDifficulty = diffInfo.key
    BonusRollBrowserDB.raidDifficulty = diffInfo.key

    if Ui.UpdateDifficultyButtons then
        Ui.UpdateDifficultyButtons()
    end

    Core.RefreshRaidDifficultyTooltips(diffInfo.key)
end

function Core.RefreshAllTooltips(isSpecChange)
    queueGeneration = queueGeneration + 1
    ClearActiveState()
    table.wipe(loadQueue)

    local activeDiff = Data.selectedDifficulty or "heroic"
    local cacheIDs = Data.GetAllCacheIDs()
    for _, containerId in ipairs(cacheIDs) do
        local meta = Data.EnsureContainerEntry(containerId)
        -- Clear all cached difficulty buckets so spec changes / bonus rolls / manual refreshes stay accurate
        meta.itemsByDifficulty = {}
        meta.status = "pending"
        meta.items = {}
        meta.rawItemNames = nil

        local diffKey = (meta.isRaid == true) and activeDiff or "default"
        Data.GetContainerDiffState(meta, diffKey).status = "pending"
        table.insert(loadQueue, {
            containerId = containerId,
            diffKey = diffKey,
            needsPrime = isSpecChange and true or (meta.isRaid == true),
        })
    end

    if Data.selectedContainer then
        Core.PrioritizeContainer(Data.selectedContainer)
    end

    if Ui.OnCacheListUpdated then
        Ui.OnCacheListUpdated()
    end

    local gen = queueGeneration
    C_Timer.After(0, function()
        if queueGeneration == gen then
            ProcessNextInQueue()
        end
    end)
end

function Core.PreloadAllCaches()
    local cacheIDs = Data.GetAllCacheIDs()
    if #cacheIDs == 0 then
        return
    end

    local continuable = ContinuableContainer:Create()
    for _, containerId in ipairs(cacheIDs) do
        Data.EnsureContainerEntry(containerId)
        continuable:AddContinuable(Item:CreateFromItemID(containerId))
    end

    continuable:ContinueOnLoad(function()
        -- Pre-match caches by item name so raid bosses query with the active raid difficulty right away
        for _, containerId in ipairs(cacheIDs) do
            local itemName = C_Item and C_Item.GetItemInfo and C_Item.GetItemInfo(containerId) or nil
            if itemName and itemName ~= "" then
                Core.ResolveContainerMetadata(containerId, itemName, nil)
            end
        end
        Core.RefreshAllTooltips(false)
    end)
end

local function ScheduleSpecRefresh()
    if specRefreshTimer then
        specRefreshTimer:Cancel()
    end
    specRefreshTimer = C_Timer.NewTimer(0.2, function()
        specRefreshTimer = nil
        Core.RefreshAllTooltips(true)
        if Ui.UpdateLootSpecDisplay then
            Ui.UpdateLootSpecDisplay()
        end
    end)
end

function Core.SetupEventHandlers()
    if Core.EventFrame then
        return
    end

    local frame = CreateFrame("Frame")
    frame:RegisterEvent("TOOLTIP_DATA_UPDATE")
    frame:RegisterEvent("PLAYER_LOOT_SPEC_UPDATED")
    frame:RegisterEvent("PLAYER_SPECIALIZATION_CHANGED")
    frame:RegisterEvent("BONUS_ROLL_RESULT")
    frame:RegisterEvent("SPELL_CONFIRMATION_PROMPT")

    frame:SetScript("OnEvent", function(_, event, ...)
        if event == "TOOLTIP_DATA_UPDATE" then
            local dataInstanceID = ...
            if activeContainerId and (not dataInstanceID or not activeDataInstanceID or dataInstanceID == activeDataInstanceID) then
                QueryActiveContainer()
            end

        elseif event == "PLAYER_LOOT_SPEC_UPDATED" then
            ScheduleSpecRefresh()

        elseif event == "PLAYER_SPECIALIZATION_CHANGED" then
            if Ui.UpdateLootSpecDisplay then
                Ui.UpdateLootSpecDisplay()
            end
            if GetLootSpecialization and GetLootSpecialization() == 0 then
                ScheduleSpecRefresh()
            end

        elseif event == "BONUS_ROLL_RESULT" then
            C_Timer.After(0.5, function()
                Core.RefreshAllTooltips()
            end)

        elseif event == "SPELL_CONFIRMATION_PROMPT" then
            local spellID, confirmType, _, _, _, _, _, displayItemID, itemContext, treasureContextLevel = ...
            local bonusRollType = Enum and Enum.ConfirmationPromptUIType and Enum.ConfirmationPromptUIType.BonusRoll
            if confirmType == bonusRollType and displayItemID and displayItemID > 0 then
                local instanceID, encounterID
                if GetJournalInfoForSpellConfirmation then
                    instanceID, encounterID = GetJournalInfoForSpellConfirmation(spellID)
                end

                Data.InitSavedVariables()
                local saved = BonusRollBrowserDB.discovered[displayItemID] or {}
                saved.instanceID = instanceID or saved.instanceID
                saved.encounterID = encounterID or saved.encounterID
                saved.itemContext = itemContext or saved.itemContext
                saved.treasureContextLevel = treasureContextLevel or saved.treasureContextLevel
                BonusRollBrowserDB.discovered[displayItemID] = saved

                local meta = Data.EnsureContainerEntry(displayItemID)
                meta.instanceID = saved.instanceID
                meta.encounterID = saved.encounterID
                meta.itemContext = saved.itemContext
                meta.treasureContextLevel = saved.treasureContextLevel
                meta.status = "pending"

                local item = Item:CreateFromItemID(displayItemID)
                item:ContinueOnItemLoad(function()
                    Core.QueryContainerTooltip(displayItemID)
                end)
            end
        end
    end)

    Core.EventFrame = frame
end

function Core.GetDebugStats()
    local total, raids, dungeons, other, pending, loadedWithItems, ejItemCount = 0, 0, 0, 0, 0, 0, 0
    for _, meta in pairs(Data.containers) do
        total = total + 1
        local state = Data.GetContainerDiffState(meta, Data.selectedDifficulty)
        if state.status == "pending" then
            pending = pending + 1
        else
            if state.items and #state.items > 0 then
                loadedWithItems = loadedWithItems + 1
            end
            if meta.isRaid == true then
                raids = raids + 1
            elseif meta.isRaid == false then
                dungeons = dungeons + 1
            else
                other = other + 1
            end
        end
    end
    for _ in pairs(Data.ejIndex.itemsByName or {}) do
        ejItemCount = ejItemCount + 1
    end
    return total, raids, dungeons, other, pending, loadedWithItems, ejItemCount
end
