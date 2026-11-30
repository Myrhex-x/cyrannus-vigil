--[[
	Vigil > Ledger

	What Vigil knows about each player in this server: their score (the sum of their flags' severities, fading over
	time), their latest flags, how many points each detector added this minute (so a noisy check can't pile up
	alone), and the windows in which a detector leaves them alone (Vigil.exempt).
]]

local Util = require(script.Parent.Util)

local Ledger = {}
Ledger.__index = Ledger

export type Flag = {
	detector: string,
	severity: number,
	added: number, -- points actually added (after the detector's cap)
	at: number, -- os.clock()
	time: number, -- os.time()
	info: { [string]: any }?,
	score: number, -- the score after it
}

function Ledger.new(config)
	local self = setmetatable({}, Ledger)
	self.config = config
	self.records = {} :: { [Player]: any }
	return self
end

function Ledger:get(player: Player)
	local r = self.records[player]
	if not r then
		r = {
			player = player,
			score = 0,
			at = os.clock(),
			peak = 0,
			flags = Util.ring(60),
			minute = {}, -- [detector] = { window, points }
			counts = {}, -- [detector] = flags this session
			exempt = {}, -- [detector or "*"] = os.clock() it ends
			alertedAt = -math.huge,
			acted = false, -- kicked or banned: nothing more to do
		}
		self.records[player] = r
	end
	return r
end

function Ledger:forget(player: Player)
	self.records[player] = nil
end

-- the score now, after its decay
function Ledger:score(player: Player): number
	local r = self:get(player)
	local now = os.clock()
	r.score = math.max(0, r.score - (now - r.at) * self.config.score.decayPerSecond)
	r.at = now
	return r.score
end

function Ledger:exempt(player: Player, detector: string?, seconds: number)
	local r = self:get(player)
	local key = detector or "*"
	r.exempt[key] = math.max(r.exempt[key] or 0, os.clock() + seconds)
end

function Ledger:isExempt(player: Player, detector: string): boolean
	local r = self.records[player]
	if not r then
		return false
	end
	local now = os.clock()
	local family = detector:match("^(%a+)")
	return (r.exempt["*"] or 0) > now or (r.exempt[detector] or 0) > now or (family and (r.exempt[family] or 0) > now) or false
end

-- adds a flag: returns the flag record (with the points added and the new score)
function Ledger:add(player: Player, detector: string, severity: number, info: { [string]: any }?): Flag
	local r = self:get(player)
	local score = self:score(player)
	local added = math.max(0, severity)
	local cap = self.config.caps[detector]
	if cap then
		local window = math.floor(os.clock() / 60)
		local m = r.minute[detector]
		if not m or m.window ~= window then
			m = { window = window, points = 0 }
			r.minute[detector] = m
		end
		added = math.clamp(cap - m.points, 0, added)
		m.points += added
	end
	r.score = score + added
	r.peak = math.max(r.peak, r.score)
	r.counts[detector] = (r.counts[detector] or 0) + 1
	local flag: Flag = {
		detector = detector,
		severity = severity,
		added = added,
		at = os.clock(),
		time = os.time(),
		info = info,
		score = r.score,
	}
	Util.push(r.flags, flag)
	return flag
end

-- a short account of a player's flags: "speed x4, noclip x1 (score 52)"
function Ledger:summary(player: Player): string
	local r = self.records[player]
	if not r then
		return "nothing"
	end
	local parts = {}
	for detector, n in pairs(r.counts) do
		table.insert(parts, { detector, n })
	end
	table.sort(parts, function(a, b)
		return a[2] > b[2]
	end)
	local text = {}
	for i = 1, math.min(#parts, 6) do
		table.insert(text, ("%s x%d"):format(parts[i][1], parts[i][2]))
	end
	return ("%s (score %d)"):format(#text > 0 and table.concat(text, ", ") or "nothing", math.floor(self:score(player) + 0.5))
end

return Ledger
