--!strict
--[[
	DataService
	Loads, holds, replicates and saves every player's data. It is the only code
	that touches DataStoreService, and the only way other services change data.

	Safety measures:
	  - Session lock: a server marks the save as "in use" when it loads it, so a
	    second server cannot load the same data at the same time (this is what
	    stops item duplication when a player rejoins quickly). A lock that has not
	    been refreshed for LOCK_STALE_AFTER seconds belongs to a crashed server
	    and may be taken over.
	  - Every write is an UpdateAsync that refuses to overwrite data locked by
	    another server.
	  - If data cannot be loaded in a live server the player is kicked rather
	    than given fresh data, because saving fresh data would erase their progress.
	  - Autosave every AUTOSAVE_INTERVAL seconds, save on leave, save on shutdown.
	  - In Studio with API access turned off, the player gets temporary data that
	    is never saved, and a warning explains how to turn saving on.

	Other services change data only through Set, Update and Increment, which also
	send the new value to that player's client.
]]

local DataStoreService = game:GetService("DataStoreService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Remotes = require(ReplicatedStorage.Remotes)
local Signal = require(ReplicatedStorage.Shared.Modules.Signal)
local Types = require(ReplicatedStorage.Shared.Modules.Types)
local Validate = require(ReplicatedStorage.Shared.Modules.Validate)
local RemoteGuard = require(script.Parent.RemoteGuard)
local DataTemplate = require(script.DataTemplate)

local STORE_NAME = "PlayerData"
local KEY_PREFIX = "Player_"
local SCHEMA_VERSION = 1

local AUTOSAVE_INTERVAL = 120
local LOCK_STALE_AFTER = AUTOSAVE_INTERVAL * 3
local LOAD_ATTEMPTS = 12
local LOAD_RETRY_DELAY = 5
local SAVE_ATTEMPTS = 3
local SAVE_RETRY_DELAY = 3
local BUDGET_WAIT_LIMIT = 10
local SHUTDOWN_SAVE_LIMIT = 25
local DATA_WAIT_TIMEOUT = 30

local JOB_ID = if game.JobId ~= "" then game.JobId else "Studio"
local IS_STUDIO = RunService:IsStudio()

type Lock = { JobId: string, Time: number }
type Record = { Version: number, Data: { [string]: any }, Lock: Lock? }

type Profile = {
	Player: Player,
	Key: string,
	Data: Types.PlayerData,
	Temporary: boolean, -- never saved (Studio without API access)
	Released: boolean,
}

local DataService = {}

-- Fires (player: Player, data: PlayerData) once a player's data is ready.
DataService.ProfileLoaded = Signal.new()

local store: DataStore? = nil
local profiles: { [Player]: Profile } = {}
local releasing: { [number]: boolean } = {} -- UserIds whose final save is in progress on this server
local shuttingDown = false

---------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------

local function deepCopy<T>(value: T): T
	if type(value) ~= "table" then
		return value
	end
	local copy = {}
	for k, v in value :: any do
		copy[deepCopy(k)] = deepCopy(v)
	end
	return (copy :: any) :: T
end

-- Fill in fields that exist in the template but not in saved data, and replace
-- fields whose type no longer matches the template.
local function reconcile(data: { [string]: any }, template: { [string]: any })
	for key, default in template do
		local current = data[key]
		if current == nil then
			data[key] = deepCopy(default)
		elseif type(current) ~= type(default) then
			warn(`[DataService] Field {key} had type {type(current)}, expected {type(default)}; reset to default`)
			data[key] = deepCopy(default)
		elseif type(default) == "table" and next(default) ~= nil then
			reconcile(current, default)
		end
	end
end

-- Upgrade data saved by an older SCHEMA_VERSION. Add a step here whenever a
-- field is renamed or its meaning changes.
local function migrate(data: { [string]: any }, fromVersion: number): { [string]: any }
	local _ = fromVersion
	return data
end

local function waitForBudget(requestType: Enum.DataStoreRequestType)
	local deadline = os.clock() + BUDGET_WAIT_LIMIT
	while DataStoreService:GetRequestBudgetForRequestType(requestType) < 1 and os.clock() < deadline do
		task.wait(0.5)
	end
end

-- Errors that mean DataStores cannot work at all in this session (Studio only).
local function isAccessError(message: string): boolean
	return string.find(message, "StudioAccessToApisNotAllowed", 1, true) ~= nil
		or string.find(message, "publish this place", 1, true) ~= nil
		or string.find(message, "403", 1, true) ~= nil
end

local function replicate(player: Player, key: string, value: any)
	if player.Parent == Players then
		Remotes.GetEvent("DataUpdated"):FireClient(player, key, value)
	end
end

---------------------------------------------------------------------------
-- Loading
---------------------------------------------------------------------------

type LoadResult = "ok" | "locked" | "error"

local function tryLoad(player: Player, key: string): (LoadResult, any)
	local activeStore = store :: DataStore
	local result: LoadResult = "error"
	local loaded: Record? = nil

	local ok, err = pcall(function()
		activeStore:UpdateAsync(key, function(old: any)
			local record: Record
			if type(old) == "table" and type(old.Data) == "table" then
				record = old :: Record
			else
				if old ~= nil then
					warn(`[DataService] Unreadable save for {key}; starting from the template`)
				end
				record = { Version = SCHEMA_VERSION, Data = deepCopy(DataTemplate) :: any }
			end

			local lock = record.Lock
			if lock and lock.JobId ~= JOB_ID and os.time() - lock.Time < LOCK_STALE_AFTER then
				result = "locked"
				return nil -- cancel the write; another live server owns this data
			end

			record.Lock = { JobId = JOB_ID, Time = os.time() }
			result = "ok"
			loaded = record
			return record, { player.UserId }
		end)
	end)

	if not ok then
		return "error", tostring(err)
	end
	if result == "ok" then
		return "ok", loaded
	end
	return result, nil
end

local function makeProfile(player: Player, key: string, record: Record?, temporary: boolean): Profile
	local data: { [string]: any }
	if record then
		data = record.Data
		if record.Version < SCHEMA_VERSION then
			data = migrate(data, record.Version)
		end
	else
		data = deepCopy(DataTemplate) :: any
	end
	reconcile(data, DataTemplate :: any)

	return {
		Player = player,
		Key = key,
		Data = (data :: any) :: Types.PlayerData,
		Temporary = temporary,
		Released = false,
	}
end

local function loadProfile(player: Player): Profile?
	local key = KEY_PREFIX .. player.UserId

	if not store then
		if IS_STUDIO then
			return makeProfile(player, key, nil, true)
		end
		player:Kick("Data could not be loaded. Please rejoin in a moment.")
		return nil
	end

	local lastProblem = ""
	for attempt = 1, LOAD_ATTEMPTS do
		if player.Parent ~= Players then
			return nil
		end

		waitForBudget(Enum.DataStoreRequestType.UpdateAsync)
		local result, value = tryLoad(player, key)

		if result == "ok" then
			return makeProfile(player, key, value :: Record, false)
		elseif result == "locked" then
			lastProblem = "data is still in use by another server"
		else
			lastProblem = value :: string
			if IS_STUDIO and isAccessError(lastProblem) then
				warn(
					"[DataService] DataStores are not available in this Studio session, so data will NOT be saved. "
						.. "Turn on Game Settings > Security > Enable Studio Access to API Services (the place must be published)."
				)
				return makeProfile(player, key, nil, true)
			end
			warn(`[DataService] Load attempt {attempt}/{LOAD_ATTEMPTS} failed for {player.Name}: {lastProblem}`)
		end

		if attempt < LOAD_ATTEMPTS then
			task.wait(LOAD_RETRY_DELAY)
		end
	end

	warn(`[DataService] Giving up loading {player.Name}: {lastProblem}`)
	player:Kick(
		"Your data could not be loaded (it may still be saving from another server). Please rejoin in a minute."
	)
	return nil
end

---------------------------------------------------------------------------
-- Saving
---------------------------------------------------------------------------

-- Returns true when the data was written (or did not need writing).
local function saveProfile(profile: Profile, release: boolean): boolean
	if profile.Temporary or not store then
		return true
	end
	local activeStore = store :: DataStore
	local player = profile.Player
	local payload = deepCopy(profile.Data)

	for attempt = 1, SAVE_ATTEMPTS do
		waitForBudget(Enum.DataStoreRequestType.UpdateAsync)
		local lostLock = false

		local ok, err = pcall(function()
			activeStore:UpdateAsync(profile.Key, function(old: any)
				if type(old) == "table" and type(old.Lock) == "table" and old.Lock.JobId ~= JOB_ID then
					lostLock = true
					return nil -- another server took over this data; never overwrite it
				end
				local record: Record = {
					Version = SCHEMA_VERSION,
					Data = payload :: any,
					Lock = if release then nil else { JobId = JOB_ID, Time = os.time() },
				}
				return record, { player.UserId }
			end)
		end)

		if ok then
			if lostLock then
				warn(`[DataService] {player.Name}'s data is locked by another server; this server's copy was not saved`)
				if not release and player.Parent == Players then
					player:Kick("Your data was opened in another server. Please rejoin.")
				end
				return false
			end
			return true
		end

		warn(`[DataService] Save attempt {attempt}/{SAVE_ATTEMPTS} failed for {player.Name}: {err}`)
		if attempt < SAVE_ATTEMPTS then
			task.wait(SAVE_RETRY_DELAY)
		end
	end
	return false
end

-- Final save for a player who is leaving (or for every player on shutdown).
local function releaseProfile(player: Player)
	local profile = profiles[player]
	if not profile or profile.Released then
		return
	end
	profile.Released = true
	profiles[player] = nil

	local userId = player.UserId
	releasing[userId] = true
	saveProfile(profile, true)
	releasing[userId] = nil
end

---------------------------------------------------------------------------
-- Player lifecycle
---------------------------------------------------------------------------

local function onPlayerAdded(player: Player)
	-- If this player just left this same server, let that final save finish first,
	-- otherwise we could load data older than what is about to be written.
	local deadline = os.clock() + SHUTDOWN_SAVE_LIMIT
	while releasing[player.UserId] and os.clock() < deadline do
		task.wait(0.25)
	end

	local profile = loadProfile(player)
	if not profile then
		return
	end

	if player.Parent ~= Players or shuttingDown then
		-- Left while loading: give the lock back straight away.
		profile.Released = true
		saveProfile(profile, true)
		return
	end

	profiles[player] = profile
	player:SetAttribute("DataLoaded", true)
	DataService.ProfileLoaded:Fire(player, profile.Data)
end

local function autosaveLoop()
	while true do
		task.wait(AUTOSAVE_INTERVAL)
		local snapshot = {}
		for _, profile in profiles do
			table.insert(snapshot, profile)
		end
		-- Spread the saves across the interval instead of bursting them.
		local spacing = if #snapshot > 0 then math.min(2, AUTOSAVE_INTERVAL / (#snapshot * 2)) else 0
		for _, profile in snapshot do
			if not profile.Released then
				saveProfile(profile, false)
			end
			task.wait(spacing)
		end
	end
end

local function onClose()
	shuttingDown = true
	local pending = 0
	for player in profiles do
		pending += 1
		task.spawn(function()
			releaseProfile(player)
			pending -= 1
		end)
	end
	local deadline = os.clock() + SHUTDOWN_SAVE_LIMIT
	while (pending > 0 or next(releasing) ~= nil) and os.clock() < deadline do
		task.wait(0.1)
	end
end

---------------------------------------------------------------------------
-- Public API
---------------------------------------------------------------------------

-- The player's live data table, or nil if not loaded. Read only: change data
-- through Set, Update or Increment so the client is told about the change.
function DataService:GetData(player: Player): Types.PlayerData?
	local profile = profiles[player]
	return if profile then profile.Data else nil
end

function DataService:IsLoaded(player: Player): boolean
	return profiles[player] ~= nil
end

-- Yields until the player's data is loaded, they leave, or the timeout passes.
function DataService:WaitForData(player: Player, timeout: number?): Types.PlayerData?
	local deadline = os.clock() + (timeout or DATA_WAIT_TIMEOUT)
	while not profiles[player] and player.Parent == Players and os.clock() < deadline do
		task.wait(0.1)
	end
	return self:GetData(player)
end

-- Replace one top-level field. Returns false if the player has no loaded data.
function DataService:Set(player: Player, key: string, value: any): boolean
	local profile = profiles[player]
	if not profile then
		return false
	end
	local template = DataTemplate :: any
	assert(template[key] ~= nil, `Unknown data key "{key}"`)
	assert(type(value) == type(template[key]), `Data key "{key}" must be a {type(template[key])}`)
	if type(value) == "number" then
		assert(Validate.isFiniteNumber(value), `Data key "{key}" must be a finite number`)
	end

	local data = profile.Data :: any
	data[key] = value
	replicate(player, key, value)
	return true
end

-- Change a table field in place: transform receives the current value and
-- returns the new one. Use this for inventories and other nested data.
function DataService:Update(player: Player, key: string, transform: (any) -> any): boolean
	local profile = profiles[player]
	if not profile then
		return false
	end
	local data = profile.Data :: any
	return self:Set(player, key, transform(data[key]))
end

-- Add to a number field (amount may be negative). Returns the new value, or nil
-- if the player has no loaded data.
function DataService:Increment(player: Player, key: string, amount: number): number?
	assert(Validate.isFiniteNumber(amount), "Increment amount must be a finite number")
	local profile = profiles[player]
	if not profile then
		return nil
	end
	local data = profile.Data :: any
	local current = data[key]
	assert(type(current) == "number", `Data key "{key}" is not a number`)
	local newValue = current + amount
	self:Set(player, key, newValue)
	return newValue
end

---------------------------------------------------------------------------
-- Lifecycle
---------------------------------------------------------------------------

function DataService:Init()
	local ok, result = pcall(function()
		return DataStoreService:GetDataStore(STORE_NAME)
	end)
	if ok then
		store = result
	elseif IS_STUDIO then
		warn(`[DataService] DataStores unavailable in Studio ({result}); data will NOT be saved this session.`)
	else
		warn(`[DataService] Could not open DataStore: {result}`)
	end

	RemoteGuard.OnInvoke(Remotes.GetFunction("GetData"), {
		argCount = 0,
		rate = 3,
		per = 10,
	}, function(player: Player)
		return self:WaitForData(player)
	end)
end

function DataService:Start()
	Players.PlayerAdded:Connect(onPlayerAdded)
	Players.PlayerRemoving:Connect(releaseProfile)
	-- Players who joined before this script ran (common in Studio).
	for _, player in Players:GetPlayers() do
		task.spawn(onPlayerAdded, player)
	end

	game:BindToClose(onClose)
	task.spawn(autosaveLoop)
end

return DataService
