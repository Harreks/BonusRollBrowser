-- Initialize addon namespace tables
local addonName, NS = ...

NS.AddonName = addonName
NS.Data = {}
NS.Core = {}
NS.Ui = {}
NS.Version = C_AddOns.GetAddOnMetadata(addonName, "Version")
NS.IconTexture = 7658128
