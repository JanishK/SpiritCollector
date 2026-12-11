--!strict
--[[
	DataController
	The client's read-only copy of its own player data. Other controllers (HUD,
	capsule UI, ...) read from here and listen to Changed. Nothing on the client
	ever writes data: changes only arrive from the server via DataUpdated.

	Ordering: remotes from the server arrive in the order they were sent, so any
	DataUpdated received before the GetData snapshot is older than the snapshot
	and is ignored.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Remotes = require(ReplicatedStorage.Remotes)
local Signal = require(ReplicatedStorage.Shared.Modules.Signal)
local Types = require(ReplicatedStorage.Shared.Modules.Types)

local FETCH_ATTEMPTS = 5
local FETCH_RETRY_DELAY = 3

local DataController = {}

-- Fires (key: string, value: any) whenever a top-level field changes.
DataController.Changed = Signal.new()
-- Fires (data: PlayerData) once, when the first snapshot arrives.
DataController.Loaded = Signal.new()

local data: { [string]: any }? = nil

function DataController:IsLoaded(): boolean
	return data ~= nil
end

function DataController:Get(key: string): any
	return if data then data[key] else nil
end

-- Calls callback(data) now if loaded, otherwise once the data arrives.
function DataController:OnLoaded(callback: (Types.PlayerData) -> ())
	if data then
		task.spawn(callback, data :: any)
	else
		self.Loaded:Once(callback)
	end
end

function DataController:Init()
	Remotes.GetEvent("DataUpdated").OnClientEvent:Connect(function(key: string, value: any)
		if not data then
			return
		end
		data[key] = value
		self.Changed:Fire(key, value)
	end)
end

function DataController:Start()
	local getData = Remotes.GetFunction("GetData")
	for attempt = 1, FETCH_ATTEMPTS do
		local ok, result = pcall(getData.InvokeServer, getData)
		if ok and type(result) == "table" then
			data = result
			if RunService:IsStudio() then
				print("[DataController] Data loaded:", result)
			end
			self.Loaded:Fire(result)
			return
		end
		warn(`[DataController] Fetching data failed (attempt {attempt}/{FETCH_ATTEMPTS})`)
		task.wait(FETCH_RETRY_DELAY)
	end
	warn("[DataController] Could not fetch player data from the server")
end

return DataController
