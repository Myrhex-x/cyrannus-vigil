--[[
	Vigil > Detectors > Remotes

	Remotes are how a cheat talks to the server, so every RemoteEvent (and UnreliableRemoteEvent) the game has is
	watched, without changing how the game handles it:

	- floods: a token bucket per player per remote and one per player for all remotes together; staying over the
	  limit for Config.remotes.floodSeconds is a flood (scripts that spam remotes to lag a server or farm something)
	- malformed calls: too many arguments, strings and tables far bigger than any game sends, NaN and infinite
	  numbers (they slip past every comparison a handler makes)
	- decoys (Config.honeypots): remotes with the names cheats look for, that no game code fires. Firing one is
	  proof; Vigil bans for it. Vigil only ever plants them in a folder it made itself.

	And for new or rewritten handlers, Vigil.guard(remote, spec, handler) puts a rate limit and a check of every
	argument (Vigil > Schema) in front of the handler, which then only ever sees what it expects (Vigil's main
	module has it; its bad calls are reported through Remotes:report like any other).

	Repeated offences on one remote are added up and flagged at most once a second, so a flood of bad calls
	costs the server one flag a second, not one a call. Vigil listens to a remote a moment after it appears
	(Config.remotes.watchDelay), so the game's own handler is the first to connect: a RemoteEvent holds the
	calls that arrive before anything listens and gives them to the first listener.
	RemoteFunctions can't be watched without taking over their handler: use Vigil.guard for those.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Util = require(script.Parent.Parent.Util)

local Remotes = {}
Remotes.__index = Remotes

local DECOY_MARK = "VigilDecoys"

-- remotes behind Vigil.guard (which does their checking): never watched a second time
Remotes.guarded = setmetatable({}, { __mode = "k" })

function Remotes.new(vigil)
	local self = setmetatable({}, Remotes)
	self.vigil = vigil
	self.config = vigil.config.remotes
	self.watched = setmetatable({}, { __mode = "k" })
	self.decoys = setmetatable({}, { __mode = "k" })
	self.state = {} -- [Player] = { all = bucket, per = { [remote] = bucket }, over = { [remote] = {...} }, reports = {} }
	self.counts = { watched = 0 }
	return self
end

-- a remote's name as the config's limits know it: its path below its service ("ACS_Engine.Eventos.HeadRot")
local function keyOf(remote: Instance): string
	local parts = {}
	local node: Instance? = remote
	while node and node.Parent and node.Parent ~= game do
		table.insert(parts, 1, node.Name)
		node = node.Parent
	end
	return table.concat(parts, ".")
end
Remotes.keyOf = keyOf

function Remotes:start()
	local vigil = self.vigil
	self:plantDecoys()
	table.insert(vigil.connections, Players.PlayerRemoving:Connect(function(player)
		self.state[player] = nil
	end))
	if not self.config.enabled then
		return
	end
	local delay = self.config.watchDelay or 2
	for _, rootName in ipairs(self.config.roots) do
		local ok, root = pcall(game.GetService, game, rootName)
		if ok and root then
			task.delay(delay, function()
				if not vigil.running then
					return
				end
				for _, d in ipairs(root:GetDescendants()) do
					self:watch(d)
				end
			end)
			table.insert(vigil.connections, root.DescendantAdded:Connect(function(d)
				if d:IsA("RemoteEvent") or d:IsA("UnreliableRemoteEvent") then
					task.delay(delay, function()
						if vigil.running and d.Parent then
							self:watch(d)
						end
					end)
				end
			end))
		end
	end
end

function Remotes:watch(remote: Instance)
	if self.watched[remote] or self.decoys[remote] or Remotes.guarded[remote] then
		return
	end
	if not (remote:IsA("RemoteEvent") or remote:IsA("UnreliableRemoteEvent")) then
		return
	end
	self.watched[remote] = true
	self.counts.watched += 1
	local key = keyOf(remote)
	local limit = self.config.limits[key] or self.config.limits[remote.Name] or self.config.perRemote
	;(remote :: any).OnServerEvent:Connect(function(player, ...)
		if self.vigil.running then
			self:observe(player, remote, key, limit, ...)
		end
	end)
end

function Remotes:stateOf(player: Player)
	local s = self.state[player]
	if not s then
		local all = self.config.perPlayer
		s = { all = Util.bucket(all.rate, all.burst), per = {}, over = {}, reports = {} }
		self.state[player] = s
	end
	return s
end

-- a bad call: flagged at once, then added up and flagged at most once a second per remote and kind
function Remotes:report(player: Player, detector: string, severity: number, info, key: string)
	local s = self:stateOf(player)
	local id = detector .. "|" .. key
	local r = s.reports[id]
	local now = os.clock()
	if not r then
		r = { at = -math.huge, pending = 0 }
		s.reports[id] = r
	end
	r.pending += 1
	if now - r.at >= 1 then
		local n = r.pending
		r.at = now
		r.pending = 0
		info.calls = n
		self.vigil:flag(player, detector, severity * math.min(n, 3), info)
	end
end

local function scanTable(t, limits, depth: number, budget): string?
	if depth > limits.maxDepth then
		return "nested too deep"
	end
	for k, v in pairs(t) do
		budget.n += 1
		if budget.n > limits.maxTableEntries then
			return "too many entries"
		end
		if type(k) == "string" and #k > limits.maxString then
			return "a key too long"
		end
		local tv = type(v)
		if tv == "string" then
			budget.bytes += #v
			if #v > limits.maxString or budget.bytes > limits.maxString * 4 then
				return "strings too long"
			end
		elseif tv == "table" then
			local why = scanTable(v, limits, depth + 1, budget)
			if why then
				return why
			end
		end
	end
	return nil
end

function Remotes:observe(player: Player, remote: Instance, key: string, limit, ...)
	if not Util.isPlayer(player) then
		return
	end
	local config = self.config
	local severity = config.severity
	local now = os.clock()
	local s = self:stateOf(player)

	local bucket = s.per[remote]
	if not bucket then
		bucket = Util.bucket(limit.rate, limit.burst, now)
		s.per[remote] = bucket
	end
	local okOne = Util.take(bucket, 1, now)
	local okAll = Util.take(s.all, 1, now)
	if okOne and okAll then
		-- under the limit again: the flood is over once no call has been refused for a second (a bucket at its
		-- limit lets a call through now and then, which mustn't restart the count)
		local over = s.over[remote]
		if over and now - over.lastRefused > 1 then
			s.over[remote] = nil
		end
	else
		local over = s.over[remote]
		if not over then
			over = { since = now, count = 0, flaggedAt = 0, lastRefused = now }
			s.over[remote] = over
		end
		over.count += 1
		over.lastRefused = now
		if now - over.since >= config.floodSeconds and now - over.flaggedAt >= 1 then
			local rate = okOne and config.perPlayer.rate or limit.rate
			local weight = math.clamp(over.count / math.max(1, rate * (now - over.since)), 1, 4)
			over.flaggedAt = now
			self.vigil:flag(player, "flood", severity.flood * weight, { remote = key, calls = over.count, seconds = Util.round(now - over.since) })
		end
	end

	local n = select("#", ...)
	if n > config.maxArgs then
		self:report(player, "malformed", severity.malformed, { remote = key, arguments = n }, key)
		return
	end
	for i = 1, n do
		local v = select(i, ...)
		local t = typeof(v)
		if t == "number" then
			if not Util.finite(v) then
				self:report(player, "nonfinite", severity.nonfinite, { remote = key, argument = i, value = Util.describe(v) }, key)
			end
		elseif t == "string" then
			if #v > config.maxString then
				self:report(player, "oversize", severity.oversize, { remote = key, argument = i, bytes = #v }, key)
			end
		elseif t == "Vector3" then
			if not Util.finiteVector(v) then
				self:report(player, "nonfinite", severity.nonfinite, { remote = key, argument = i, value = Util.describe(v) }, key)
			end
		elseif t == "CFrame" then
			if not Util.finiteCFrame(v) then
				self:report(player, "nonfinite", severity.nonfinite, { remote = key, argument = i }, key)
			end
		elseif t == "table" then
			local why = scanTable(v, config, 1, { n = 0, bytes = 0 })
			if why then
				self:report(player, "oversize", severity.oversize, { remote = key, argument = i, why = why }, key)
			end
		end
	end
end

-- the decoys: in ReplicatedStorage[Config.honeypots.folder], a folder Vigil makes and marks. A folder of that
-- name the game made itself is never touched (its remotes are real): the decoys are left out, with a warning.
function Remotes:plantDecoys()
	local spec = self.vigil.config.honeypots
	if not spec.enabled then
		return
	end
	local folder = ReplicatedStorage:FindFirstChild(spec.folder)
	if folder and not folder:GetAttribute(DECOY_MARK) then
		self.vigil:log(("ReplicatedStorage.%s is the game's own: no decoys planted (name another folder in Config.honeypots.folder)"):format(spec.folder))
		return
	end
	if not folder then
		folder = Instance.new("Folder")
		folder.Name = spec.folder
		folder:SetAttribute(DECOY_MARK, true)
		folder.Parent = ReplicatedStorage
	end
	self.decoyFolder = folder
	local function caught(player: Player, name: string, ...)
		if not self.vigil.running then
			return
		end
		local args = {}
		for i = 1, math.min(select("#", ...), 4) do
			table.insert(args, Util.describe((select(i, ...))))
		end
		self.vigil:flag(player, "honeypot", 1000, { remote = spec.folder .. "." .. name, args = table.concat(args, ", ") })
	end
	for _, name in ipairs(spec.events or {}) do
		local remote = folder:FindFirstChild(name)
		if not remote then
			remote = Instance.new("RemoteEvent")
			remote.Name = name
			remote.Parent = folder
		end
		if remote:IsA("RemoteEvent") and not self.decoys[remote] then
			self.decoys[remote] = true
			table.insert(self.vigil.connections, remote.OnServerEvent:Connect(function(player, ...)
				caught(player, name, ...)
			end))
		end
	end
	for _, name in ipairs(spec.functions or {}) do
		local remote = folder:FindFirstChild(name)
		if not remote then
			remote = Instance.new("RemoteFunction")
			remote.Name = name
			remote.Parent = folder
		end
		if remote:IsA("RemoteFunction") and not self.decoys[remote] then
			self.decoys[remote] = true
			remote.OnServerInvoke = function(player, ...)
				caught(player, name, ...)
				return nil
			end
		end
	end
end

return Remotes
