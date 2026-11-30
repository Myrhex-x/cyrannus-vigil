--[[
	Vigil > Util

	Small pieces every part of Vigil shares: finite-number checks (NaN and infinity get past every comparison),
	token buckets, ring buffers, a deep merge for configuration, and the way a player is written in logs.
]]

local Util = {}

local HUGE = math.huge

-- true for a real number: not NaN (the only value not equal to itself) and not +/- infinity
function Util.finite(x: any): boolean
	return type(x) == "number" and x == x and x ~= HUGE and x ~= -HUGE
end

function Util.finiteVector(v: any): boolean
	return typeof(v) == "Vector3" and Util.finite(v.X) and Util.finite(v.Y) and Util.finite(v.Z)
end

function Util.finiteCFrame(cf: any): boolean
	if typeof(cf) ~= "CFrame" then
		return false
	end
	for _, c in ipairs({ cf:GetComponents() }) do
		if not Util.finite(c) then
			return false
		end
	end
	return true
end

-- the horizontal part of a vector (the ground plane: x and z)
function Util.flat(v: Vector3): Vector3
	return Vector3.new(v.X, 0, v.Z)
end

function Util.clamp(x: number, lo: number, hi: number): number
	if x < lo then
		return lo
	elseif x > hi then
		return hi
	end
	return x
end

function Util.round(x: number, places: number?): number
	local m = 10 ^ (places or 1)
	return math.floor(x * m + 0.5) / m
end

-- a token bucket: refills `rate` tokens a second, holds at most `burst`
export type Bucket = { rate: number, burst: number, tokens: number, at: number }

function Util.bucket(rate: number, burst: number, now: number?): Bucket
	return { rate = rate, burst = burst, tokens = burst, at = now or os.clock() }
end

-- takes n tokens if there are that many; returns whether it could
function Util.take(b: Bucket, n: number?, now: number?): boolean
	now = now or os.clock()
	local cost = n or 1
	b.tokens = math.min(b.burst, b.tokens + (now - b.at) * b.rate)
	b.at = now
	if b.tokens >= cost then
		b.tokens -= cost
		return true
	end
	return false
end

-- a fixed-size ring of the latest records, newest first when listed
export type Ring = { size: number, items: { any }, head: number, count: number }

function Util.ring(size: number): Ring
	return { size = size, items = {}, head = 0, count = 0 }
end

function Util.push(r: Ring, item: any)
	r.head = r.head % r.size + 1
	r.items[r.head] = item
	r.count = math.min(r.size, r.count + 1)
end

function Util.list(r: Ring): { any }
	local out = {}
	for i = 0, r.count - 1 do
		local k = (r.head - i - 1) % r.size + 1
		table.insert(out, r.items[k])
	end
	return out
end

-- merges `from` into `into`: dictionaries are merged key by key, anything else (arrays, values, functions) replaces
function Util.deepMerge(into: { [any]: any }, from: { [any]: any }): { [any]: any }
	for k, v in pairs(from) do
		local here = into[k]
		if type(v) == "table" and type(here) == "table" and next(v) ~= nil and #v == 0 and #here == 0 then
			Util.deepMerge(here, v)
		else
			into[k] = v
		end
	end
	return into
end

function Util.copy(t: any): any
	if type(t) ~= "table" then
		return t
	end
	local out = {}
	for k, v in pairs(t) do
		out[k] = Util.copy(v)
	end
	return out
end

-- a Player (or, in tests, something that says it is one)
function Util.isPlayer(x: any): boolean
	if typeof(x) == "Instance" then
		return x:IsA("Player")
	end
	return type(x) == "table" and type(x.IsA) == "function" and x:IsA("Player") == true
end

function Util.who(player: Player): string
	return ("@%s (%d)"):format(player.Name, player.UserId)
end

-- the one-way latency of a player in seconds, as Roblox measures it, kept within reason
function Util.ping(player: Player): number
	local ok, ping = pcall(player.GetNetworkPing, player)
	if not ok or not Util.finite(ping) then
		return 0.15
	end
	return Util.clamp(ping, 0, 1)
end

-- the point of a part (its box), or of a model's bounding box, nearest to a position
function Util.closestPoint(target: Instance, point: Vector3): Vector3?
	local cf, size
	if target:IsA("BasePart") then
		cf, size = target.CFrame, target.Size
	elseif target:IsA("Model") then
		local ok, c, s = pcall(target.GetBoundingBox, target)
		if not ok then
			return nil
		end
		cf, size = c, s
	elseif target:IsA("Attachment") then
		return target.WorldPosition
	else
		return nil
	end
	local p = cf:PointToObjectSpace(point)
	local h = size / 2
	return cf:PointToWorldSpace(Vector3.new(Util.clamp(p.X, -h.X, h.X), Util.clamp(p.Y, -h.Y, h.Y), Util.clamp(p.Z, -h.Z, h.Z)))
end

-- true at most once every `seconds` for a key (for log lines that could otherwise come ten times a second)
function Util.throttle(seconds: number)
	local last = setmetatable({}, { __mode = "k" })
	return function(owner: any, key: string): boolean
		local now = os.clock()
		local byOwner = last[owner]
		if not byOwner then
			byOwner = {}
			last[owner] = byOwner
		end
		if byOwner[key] and now - byOwner[key] < seconds then
			return false
		end
		byOwner[key] = now
		return true
	end
end

-- a short, safe description of a value a client sent (for logs: never the whole of a huge string or table)
function Util.describe(value: any, depth: number?): string
	local t = typeof(value)
	if t == "string" then
		local s = value:sub(1, 40):gsub("%c", "?")
		return ("%q%s"):format(s, #value > 40 and ("...(%d)"):format(#value) or "")
	elseif t == "number" then
		if value ~= value then
			return "NaN"
		end
		return tostring(value)
	elseif t == "table" then
		if (depth or 0) >= 1 then
			return "{...}"
		end
		local n = 0
		for _ in pairs(value) do
			n += 1
			if n > 1000 then
				break
			end
		end
		return ("{%d entries}"):format(n)
	elseif t == "Instance" then
		local ok, name = pcall(function()
			return value:GetFullName()
		end)
		return ok and name or "Instance"
	elseif t == "Vector3" then
		return ("(%s, %s, %s)"):format(Util.describe(value.X, 1), Util.describe(value.Y, 1), Util.describe(value.Z, 1))
	end
	return t
end

return Util
