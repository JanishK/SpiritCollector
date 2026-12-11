--!strict
--[[
	Validate
	Checks for values that arrive from the network. Anything a client sends can be
	any type (or NaN, or infinity), so every RemoteEvent handler validates its
	arguments with these before using them.
]]

local Validate = {}

-- True for real numbers only: rejects NaN, +inf and -inf.
function Validate.isFiniteNumber(value: unknown): boolean
	if type(value) ~= "number" then
		return false
	end
	local n = value :: number
	return n == n and n ~= math.huge and n ~= -math.huge
end

-- True for whole numbers, optionally within [min, max].
function Validate.isInteger(value: unknown, min: number?, max: number?): boolean
	if not Validate.isFiniteNumber(value) then
		return false
	end
	local n = value :: number
	if n % 1 ~= 0 then
		return false
	end
	if min ~= nil and n < min then
		return false
	end
	if max ~= nil and n > max then
		return false
	end
	return true
end

-- True for valid UTF-8 strings no longer than maxLength bytes.
function Validate.isString(value: unknown, maxLength: number?): boolean
	if type(value) ~= "string" then
		return false
	end
	local s = value :: string
	if maxLength ~= nil and #s > maxLength then
		return false
	end
	return utf8.len(s) ~= nil
end

-- True when value is a key of the given lookup table (for example a config table of ids).
function Validate.isKeyOf(value: unknown, lookup: { [any]: any }): boolean
	if value == nil then
		return false
	end
	-- Only strings and numbers are accepted as ids, so a table or Instance can never match.
	local valueType = type(value)
	if valueType ~= "string" and valueType ~= "number" then
		return false
	end
	return lookup[value :: any] ~= nil
end

return Validate
