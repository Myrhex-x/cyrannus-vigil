--[[
	Vigil > Schema

	Checks what a client sent against a short description of what it may send, for remotes handled through
	Vigil.guard. One description per argument:

		"any"                   anything
		"nil"                   nothing
		"boolean"
		"number"                a real number (never NaN or infinite)
		"number[0,100]"         within a range (ends included; spaces allowed)
		"int", "int[1,50]"      a whole number
		"string", "string<=64"  valid UTF-8, at most so many bytes (default 4096)
		"Vector3", "Vector2", "CFrame"   with real numbers only
		"Color3", "EnumItem", "UDim2"
		"Instance"              any instance; "Instance:Tool" one that IsA Tool
		"table", "table<=20"    at most so many entries (default 256), nested at most 4 deep, nothing NaN or broken
		"?" at the end          may also be nil
		"a|b"                   either

	Schema.check(specs, ...) -> ok, reason
]]

local Util = require(script.Parent.Util)

local Schema = {}

local cache: { [string]: (any) -> (boolean, string?) } = {}

local SIMPLE = {
	boolean = "boolean",
	Color3 = "Color3",
	EnumItem = "EnumItem",
	UDim2 = "UDim2",
}

local function checkTable(t: any, maxEntries: number, depth: number, budget: { n: number }): (boolean, string?)
	if depth > 4 then
		return false, "nested too deep"
	end
	for k, v in pairs(t) do
		budget.n += 1
		if budget.n > maxEntries then
			return false, "too many entries"
		end
		if type(k) == "number" and not Util.finite(k) then
			return false, "a broken key"
		end
		if type(k) == "string" and (#k > 256 or utf8.len(k) == nil) then
			return false, "a broken key"
		end
		local tv = typeof(v)
		if tv == "number" and not Util.finite(v) then
			return false, "a number that isn't one"
		elseif tv == "string" and (#v > 4096 or utf8.len(v) == nil) then
			return false, "a broken string"
		elseif tv == "Vector3" and not Util.finiteVector(v) then
			return false, "a broken vector"
		elseif tv == "CFrame" and not Util.finiteCFrame(v) then
			return false, "a broken CFrame"
		elseif tv == "table" then
			local ok, why = checkTable(v, maxEntries, depth + 1, budget)
			if not ok then
				return false, why
			end
		end
	end
	return true
end

local function compileOne(spec: string): (any) -> (boolean, string?)
	-- "number[0,100]" -> base "number", bounds; "string<=64"; "Instance:Tool"; "table<=20"
	if spec == "any" then
		return function()
			return true
		end
	elseif spec == "nil" then
		return function(v)
			return v == nil, "not nil"
		end
	elseif SIMPLE[spec] then
		local want = SIMPLE[spec]
		return function(v)
			return typeof(v) == want, "not a " .. want
		end
	end
	local base, lo, hi = spec:match("^(%a+)%[%s*([%-%d%.]+)%s*,%s*([%-%d%.]+)%s*%]$")
	if not base then
		base = spec:match("^(%a+)$")
	end
	if base == "number" or base == "int" then
		local low, high = tonumber(lo), tonumber(hi)
		local whole = base == "int"
		return function(v)
			if type(v) ~= "number" or not Util.finite(v) then
				return false, "not a real number"
			end
			if whole and v % 1 ~= 0 then
				return false, "not a whole number"
			end
			if low and v < low or high and v > high then
				return false, "out of range"
			end
			return true
		end
	end
	local strMax = spec:match("^string<=(%d+)$")
	if spec == "string" or strMax then
		local max = tonumber(strMax) or 4096
		return function(v)
			if type(v) ~= "string" then
				return false, "not a string"
			end
			if #v > max then
				return false, "too long"
			end
			if utf8.len(v) == nil then
				return false, "not valid text"
			end
			return true
		end
	end
	if spec == "Vector3" then
		return function(v)
			return Util.finiteVector(v), "not a real Vector3"
		end
	elseif spec == "Vector2" then
		return function(v)
			return typeof(v) == "Vector2" and Util.finite(v.X) and Util.finite(v.Y), "not a real Vector2"
		end
	elseif spec == "CFrame" then
		return function(v)
			return Util.finiteCFrame(v), "not a real CFrame"
		end
	end
	local class = spec:match("^Instance:(%w+)$")
	if spec == "Instance" or class then
		return function(v)
			if typeof(v) ~= "Instance" then
				return false, "not an instance"
			end
			if class and not v:IsA(class) then
				return false, "not a " .. class
			end
			return true
		end
	end
	local tabMax = spec:match("^table<=(%d+)$")
	if spec == "table" or tabMax then
		local max = tonumber(tabMax) or 256
		return function(v)
			if type(v) ~= "table" then
				return false, "not a table"
			end
			return checkTable(v, max, 1, { n = 0 })
		end
	end
	error(("Vigil.Schema: no such type %q"):format(spec), 3)
end

-- a description (with "?" and "|") made into a check, once
function Schema.compile(spec: string): (any) -> (boolean, string?)
	local hit = cache[spec]
	if hit then
		return hit
	end
	local optional = spec:sub(-1) == "?"
	local body = optional and spec:sub(1, -2) or spec
	local parts = {}
	for piece in body:gmatch("[^|]+") do
		table.insert(parts, compileOne(piece))
	end
	local fn = function(v)
		if v == nil and optional then
			return true
		end
		local why
		for _, p in ipairs(parts) do
			local ok, reason = p(v)
			if ok then
				return true
			end
			why = reason
		end
		return false, why
	end
	cache[spec] = fn
	return fn
end

-- checks the arguments a client sent (after the player) against the descriptions; more arguments than
-- descriptions is a failure
function Schema.check(specs: { string }, ...: any): (boolean, string?)
	local n = select("#", ...)
	if n > #specs then
		return false, ("%d arguments, at most %d"):format(n, #specs)
	end
	for i, spec in ipairs(specs) do
		local ok, why = Schema.compile(spec)((select(i, ...)))
		if not ok then
			return false, ("argument %d: %s"):format(i, why or "wrong")
		end
	end
	return true
end

return Schema
