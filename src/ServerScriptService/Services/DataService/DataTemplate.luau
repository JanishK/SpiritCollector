--!strict
--[[
	DataTemplate
	Default save data for a brand-new player. Must match Types.PlayerData.

	When a later step adds a field here, existing players get it automatically:
	DataService fills in any field missing from their saved data on load.
	Never rename or remove a field without adding a migration in DataService.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Types = require(ReplicatedStorage.Shared.Modules.Types)

local DataTemplate: Types.PlayerData = {
	Energy = 0,
	Essence = 0,
}

return table.freeze(DataTemplate)
