-- Data definitions and SavedVariables helpers
local _, NS = ...
local Data = NS.Data

-- Current season (Season 2) bonus roll cache item IDs
Data.seasonCacheIDs = {
    279619,
    280131,
    278290,
    279625,
    278289,
    279621,
    279620,
    278283,
    279618,
    279624,
    278287,
    274708,
    279622,
    278284,
    279623,
    278288,
    278286,
    278285,
    286019,
}

-- Raid difficulty item contexts and treasure context levels for bonus roll caches.
-- Note: Mythic+ dungeon caches do not expose per-key-level contexts here and
-- default to the +10 max reward pool (loot below +10 is not detected separately).
Data.RAID_DIFFICULTIES = {
    { key = "lfr",    label = PLAYER_DIFFICULTY3 or "Raid Finder", shortLabel = "LFR",    itemContext = 94, treasureContextLevel = 4 },
    { key = "normal", label = PLAYER_DIFFICULTY1 or "Normal",      shortLabel = "Normal", itemContext = 93, treasureContextLevel = 3 },
    { key = "heroic", label = PLAYER_DIFFICULTY2 or "Heroic",      shortLabel = "Heroic", itemContext = 95, treasureContextLevel = 5 },
    { key = "mythic", label = PLAYER_DIFFICULTY6 or "Mythic",      shortLabel = "Mythic", itemContext = 96, treasureContextLevel = 6 },
}

-- Runtime state
Data.containers = {}
Data.ejIndex = {
    raids = {},
    dungeons = {},
    itemsByName = {},
    built = false,
}
Data.selectedContainer = nil
Data.selectedDifficulty = "heroic"
Data.traceEnabled = false
Data.dbInitialized = false

function Data.GetDifficultyInfo(diffKey)
    for _, diff in ipairs(Data.RAID_DIFFICULTIES) do
        if diff.key == diffKey then
            return diff
        end
    end
    return Data.RAID_DIFFICULTIES[3] -- default: heroic
end

function Data.InitSavedVariables()
    if type(BonusRollBrowserDB) ~= "table" then
        BonusRollBrowserDB = {}
    end
    if type(BonusRollBrowserDB.discovered) ~= "table" then
        BonusRollBrowserDB.discovered = {}
    end
    if BonusRollBrowserDB.position ~= nil and type(BonusRollBrowserDB.position) ~= "table" then
        BonusRollBrowserDB.position = nil
    end

    if not Data.dbInitialized then
        Data.dbInitialized = true
        local savedDiff = BonusRollBrowserDB.raidDifficulty
        if type(savedDiff) == "string" then
            local valid = false
            for _, diff in ipairs(Data.RAID_DIFFICULTIES) do
                if diff.key == savedDiff then
                    valid = true
                    break
                end
            end
            if valid then
                Data.selectedDifficulty = savedDiff
            else
                BonusRollBrowserDB.raidDifficulty = "heroic"
                Data.selectedDifficulty = "heroic"
            end
        else
            BonusRollBrowserDB.raidDifficulty = Data.selectedDifficulty or "heroic"
        end
    end
end

function Data.GetAllCacheIDs()
    local seen = {}
    local ids = {}

    for _, containerId in ipairs(Data.seasonCacheIDs) do
        if type(containerId) == "number" and not seen[containerId] then
            seen[containerId] = true
            table.insert(ids, containerId)
        end
    end

    if BonusRollBrowserDB and BonusRollBrowserDB.discovered then
        for containerId in pairs(BonusRollBrowserDB.discovered) do
            if type(containerId) == "number" and not seen[containerId] then
                seen[containerId] = true
                table.insert(ids, containerId)
            end
        end
    end

    table.sort(ids)
    return ids
end

function Data.EnsureContainerEntry(containerId)
    local entry = Data.containers[containerId]
    if not entry then
        entry = {
            id = containerId,
            cacheName = nil,
            displayName = nil,
            groupName = nil,
            isRaid = nil,
            instanceID = nil,
            encounterID = nil,
            challengeMapID = nil,
            itemContext = nil,
            treasureContextLevel = nil,
            itemsByDifficulty = {},
            status = "pending",
            items = {},
        }
        Data.containers[containerId] = entry
    elseif type(entry.itemsByDifficulty) ~= "table" then
        entry.itemsByDifficulty = {}
    end

    local saved = BonusRollBrowserDB and BonusRollBrowserDB.discovered and BonusRollBrowserDB.discovered[containerId]
    if saved then
        if entry.instanceID == nil and saved.instanceID ~= nil then
            entry.instanceID = saved.instanceID
        end
        if entry.encounterID == nil and saved.encounterID ~= nil then
            entry.encounterID = saved.encounterID
        end
        if entry.itemContext == nil and saved.itemContext ~= nil then
            entry.itemContext = saved.itemContext
        end
        if entry.treasureContextLevel == nil and saved.treasureContextLevel ~= nil then
            entry.treasureContextLevel = saved.treasureContextLevel
        end
        if entry.cacheName == nil and saved.cacheName ~= nil then
            entry.cacheName = saved.cacheName
        end
    end

    return entry
end

function Data.GetContainerDiffState(meta, diffKey)
    if not meta then
        return nil
    end
    if type(meta.itemsByDifficulty) ~= "table" then
        meta.itemsByDifficulty = {}
    end
    local key = (meta.isRaid == true) and (diffKey or Data.selectedDifficulty) or "default"
    local state = meta.itemsByDifficulty[key]
    if not state then
        state = {
            status = "pending",
            items = {},
            rawItemNames = {},
        }
        meta.itemsByDifficulty[key] = state
    end
    return state
end
