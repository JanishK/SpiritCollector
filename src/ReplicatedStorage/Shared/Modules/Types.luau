--!strict
--[[
	Types
	Shared type definitions used by both server and client code.
	Fields are added here as each milestone step adds them to the save data.
]]

-- The saved data for one player. Must match DataService/DataTemplate.luau.
export type PlayerData = {
	Energy: number, -- Spirit Energy currently carried (limited by energy capacity)
	Essence: number, -- Spirit Essence earned by converting energy at the sanctuary
}

return {}
