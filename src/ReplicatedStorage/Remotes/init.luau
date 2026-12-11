--!strict
--[[
	Remotes
	The single list of every RemoteEvent and RemoteFunction in the game.

	The server creates the remotes as children of this module when it first asks
	for them; the client waits for them. Always get remotes through this module
	so a typo in a name fails immediately instead of silently creating a new remote.

	Direction notes:
	  Server -> Client: DataUpdated
	  Client -> Server: GetData (RemoteFunction, client invokes server only)

	Never invoke a RemoteFunction from the server to a client: a client can
	yield forever and hang the server thread.
]]

local RunService = game:GetService("RunService")

local IS_SERVER = RunService:IsServer()
local CLIENT_WAIT_TIMEOUT = 15

local EVENTS = table.freeze({
	DataUpdated = true, -- (key: string, value: any) a top-level data key changed
})

local FUNCTIONS = table.freeze({
	GetData = true, -- () -> PlayerData? full snapshot of the player's data
})

local Remotes = {}

local function getOrCreate(name: string, className: string): Instance
	local existing = script:FindFirstChild(name)
	if existing then
		assert(existing.ClassName == className, `Remote {name} exists but is a {existing.ClassName}`)
		return existing
	end

	if IS_SERVER then
		local remote = Instance.new(className)
		remote.Name = name
		remote.Parent = script
		return remote
	end

	local remote = script:WaitForChild(name, CLIENT_WAIT_TIMEOUT)
	if not remote then
		error(`Remote {name} was not created by the server within {CLIENT_WAIT_TIMEOUT}s`)
	end
	return remote
end

function Remotes.GetEvent(name: string): RemoteEvent
	assert(EVENTS[name], `Unknown RemoteEvent "{name}". Add it to Remotes/init.luau first.`)
	return getOrCreate(name, "RemoteEvent") :: RemoteEvent
end

function Remotes.GetFunction(name: string): RemoteFunction
	assert(FUNCTIONS[name], `Unknown RemoteFunction "{name}". Add it to Remotes/init.luau first.`)
	return getOrCreate(name, "RemoteFunction") :: RemoteFunction
end

-- Server only: create every remote up front so clients never wait on a lazy one.
function Remotes.CreateAll()
	assert(IS_SERVER, "Remotes.CreateAll can only run on the server")
	for name in EVENTS do
		getOrCreate(name, "RemoteEvent")
	end
	for name in FUNCTIONS do
		getOrCreate(name, "RemoteFunction")
	end
end

return Remotes
