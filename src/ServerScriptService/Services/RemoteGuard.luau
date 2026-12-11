--!strict
--[[
	RemoteGuard
	Every client -> server remote is connected through this module, never directly.

	For each call it checks, in order:
	  1. the exact argument count (extra or missing arguments are rejected),
	  2. a per-player, per-remote rate limit (token bucket),
	  3. a validate function that checks every argument's type and range.
	Only then does it run the handler, inside xpcall so one bad call cannot
	break the connection for everyone else.

	Rejected calls are dropped silently for the client; the server logs a
	throttled warning so an exploiter cannot flood the output.
]]

local Players = game:GetService("Players")

export type GuardOptions = {
	argCount: number, -- exact number of arguments the client must send
	rate: number, -- max calls allowed ...
	per: number, -- ... per this many seconds
	validate: ((...any) -> boolean)?, -- return true when every argument is acceptable
}

type Bucket = { tokens: number, last: number }

local WARN_RATE = 5 -- max rejection warnings per player ...
local WARN_PER = 60 -- ... per this many seconds

local RemoteGuard = {}

local buckets: { [Player]: { [string]: Bucket } } = {}

local function takeToken(player: Player, key: string, rate: number, per: number): boolean
	local perPlayer = buckets[player]
	if not perPlayer then
		-- Never create state for a player who already left; it would never be cleaned up.
		if player.Parent ~= Players then
			return false
		end
		perPlayer = {}
		buckets[player] = perPlayer
	end

	local now = os.clock()
	local bucket = perPlayer[key]
	if not bucket then
		bucket = { tokens = rate, last = now }
		perPlayer[key] = bucket
	end

	bucket.tokens = math.min(rate, bucket.tokens + (now - bucket.last) * (rate / per))
	bucket.last = now
	if bucket.tokens < 1 then
		return false
	end
	bucket.tokens -= 1
	return true
end

local function reject(player: Player, remoteName: string, reason: string)
	if takeToken(player, "__warn", WARN_RATE, WARN_PER) then
		warn(`[RemoteGuard] Rejected {remoteName} from {player.Name} ({player.UserId}): {reason}`)
	end
end

local function passes(player: Player, remoteName: string, options: GuardOptions, ...: any): boolean
	if select("#", ...) ~= options.argCount then
		reject(player, remoteName, `expected {options.argCount} argument(s), got {select("#", ...)}`)
		return false
	end
	if not takeToken(player, remoteName, options.rate, options.per) then
		reject(player, remoteName, "rate limit")
		return false
	end
	local validate = options.validate
	if validate then
		local ok, valid = pcall(validate, ...)
		if not ok or valid ~= true then
			reject(player, remoteName, "invalid arguments")
			return false
		end
	end
	return true
end

-- Connect a guarded handler to a client -> server RemoteEvent.
function RemoteGuard.OnEvent(
	remote: RemoteEvent,
	options: GuardOptions,
	handler: (Player, ...any) -> ()
): RBXScriptConnection
	local remoteName = remote.Name
	return remote.OnServerEvent:Connect(function(player: Player, ...: any)
		if not passes(player, remoteName, options, ...) then
			return
		end
		local ok, err = xpcall(handler, debug.traceback, player, ...)
		if not ok then
			warn(`[RemoteGuard] {remoteName} handler errored for {player.Name}: {err}`)
		end
	end)
end

-- Set a guarded handler for a client -> server RemoteFunction. Returns nil to the client on rejection or error.
function RemoteGuard.OnInvoke(remote: RemoteFunction, options: GuardOptions, handler: (Player, ...any) -> any)
	local remoteName = remote.Name
	remote.OnServerInvoke = function(player: Player, ...: any): any
		if not passes(player, remoteName, options, ...) then
			return nil
		end
		local ok, result = xpcall(handler, debug.traceback, player, ...)
		if not ok then
			warn(`[RemoteGuard] {remoteName} handler errored for {player.Name}: {result}`)
			return nil
		end
		return result
	end
end

function RemoteGuard:Init()
	Players.PlayerRemoving:Connect(function(player)
		buckets[player] = nil
	end)
end

return RemoteGuard
