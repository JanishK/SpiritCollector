--!strict
--[[
	Main (server)
	The only server Script. Requires every service in SERVICE_ORDER, calls
	Init on each (set up state, connect remotes; must not yield), then Start on
	each (begin gameplay loops; may yield). Add new services to the list below.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Remotes = require(ReplicatedStorage.Remotes)

local Services = script.Parent:WaitForChild("Services")

-- Order matters: a service may only use services listed above it during Init.
local SERVICE_ORDER = {
	"RemoteGuard",
	"DataService",
}

-- Create every remote before any client can ask for one.
Remotes.CreateAll()

local services: { [string]: any } = {}
for _, name in SERVICE_ORDER do
	local module = Services:FindFirstChild(name)
	assert(module and module:IsA("ModuleScript"), `Service "{name}" not found in ServerScriptService.Services`)
	services[name] = require(module) :: any
end

for _, name in SERVICE_ORDER do
	local service = services[name]
	if type(service.Init) == "function" then
		local ok, err = xpcall(service.Init, debug.traceback, service)
		if not ok then
			error(`[Main] {name}:Init failed, server cannot start safely:\n{err}`)
		end
	end
end

for _, name in SERVICE_ORDER do
	local service = services[name]
	if type(service.Start) == "function" then
		task.spawn(function()
			local ok, err = xpcall(service.Start, debug.traceback, service)
			if not ok then
				warn(`[Main] {name}:Start failed:\n{err}`)
			end
		end)
	end
end

print(`[Main] Server started with {#SERVICE_ORDER} services`)
