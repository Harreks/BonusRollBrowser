-- Addon entry point
local addonName, NS = ...
local Data = NS.Data
local Core = NS.Core
local Ui = NS.Ui

local initFrame = CreateFrame("Frame")
initFrame:RegisterEvent("ADDON_LOADED")
initFrame:RegisterEvent("PLAYER_ENTERING_WORLD")

initFrame:SetScript("OnEvent", function(self, event, arg1)
    if event == "ADDON_LOADED" then
        if arg1 == addonName then
            Data.InitSavedVariables()
            self:UnregisterEvent("ADDON_LOADED")
        end
    elseif event == "PLAYER_ENTERING_WORLD" then
        self:UnregisterEvent("PLAYER_ENTERING_WORLD")
        Data.InitSavedVariables()
        Core.SetupEventHandlers()
        Core.BuildSeasonIndex()
        Ui.CreateUiWindow()
        Ui.RegisterSlashCommand()
        Core.PreloadAllCaches()
        if DevTool and DevTool.AddData then
            DevTool:AddData(Data.containers, "BonusRollBrowser Containers")
        end
    end
end)
