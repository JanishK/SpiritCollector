--!strict
--[[
	Main (client)
	The only client LocalScript. Requires every controller in CONTROLLER_ORDER,
	calls Init on each (must not yield), then Start on each (may yield).
	Controllers handle UI, input and visual effects only; the server decides
	every gameplay outcome.
]]

local Controllers = script.Parent:WaitForChild("Controllers")

local CONTROLLER_ORDER = {
	"DataController",
}

local controllers: { [string]: any } = {}
for _, name in CONTROLLER_ORDER do
	local module = Controllers:WaitForChild(name, 10)
	assert(module and module:IsA("ModuleScript"), `Controller "{name}" not found in Controllers`)
	controllers[name] = require(module) :: any
end

for _, name in CONTROLLER_ORDER do
	local controller = controllers[name]
	if type(controller.Init) == "function" then
		local ok, err = xpcall(controller.Init, debug.traceback, controller)
		if not ok then
			warn(`[Main] {name}:Init failed:\n{err}`)
		end
	end
end

for _, name in CONTROLLER_ORDER do
	local controller = controllers[name]
	if type(controller.Start) == "function" then
		task.spawn(function()
			local ok, err = xpcall(controller.Start, debug.traceback, controller)
			if not ok then
				warn(`[Main] {name}:Start failed:\n{err}`)
			end
		end)
	end
end
