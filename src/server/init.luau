--[[
	Vigil: a server-authoritative anti-cheat for Roblox.

	Nothing a client says is taken on trust. Vigil watches what the server itself can see (where characters go,
	what remotes are sent, which prompts and clicks are used, who gets hit and killed, who owns loose parts),
	scores what can't happen in fair play, puts players back when they move where they couldn't, tells staff, and
	removes or bans only on a high score or a certainty. A short client tripwire adds a little.

		local Vigil = require(path.to.Vigil)
		Vigil.start({
			movement = { walkSpeed = 20 },                  -- your game's sprint speed
			trusted = function(player) return isStaff(player) end,
			hooks = { alert = function(player, summary) tellStaff(summary) end },
		})

	Put one line at the top of handlers that matter:
		if not Vigil.promptOk(player, prompt) then return end         -- ProximityPrompt.Triggered
		if not Vigil.clickOk(player, detector) then return end        -- ClickDetector.MouseClick
		Vigil.observeHit(attacker, humanoid, weaponName, hitPosition)  -- where a weapon's hit is accepted
	And for remotes whose arguments matter:
		Vigil.guard(remote, { args = { "string<=32", "int[1,99]" }, rate = 5 }, function(player, name, amount) ... end)
	When the game moves a player in a way a client does (a launch pad, a client cutscene):
		Vigil.authorize(player, seconds)    or    Vigil.exempt(player, "movement", seconds)

	Everything else is in Config (each value with its reason) and in the README.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Config = require(script.Config)
local Util = require(script.Util)
local Ledger = require(script.Ledger)
local Enforcer = require(script.Enforcer)
local Schema = require(script.Schema)

local Movement = require(script.Detectors.Movement)
local Remotes = require(script.Detectors.Remotes)
local Prompts = require(script.Detectors.Prompts)
local Combat = require(script.Detectors.Combat)
local Props = require(script.Detectors.Props)
local Pulse = require(script.Detectors.Pulse)

local Vigil = {}
Vigil.__index = Vigil
Vigil.VERSION = "1.0.0"
Vigil.Schema = Schema
Vigil.Config = Config -- the defaults (read only: pass changes to start)

local current = nil -- the running instance

local function describeInfo(info: any): string
	if type(info) ~= "table" then
		return ""
	end
	local keys = {}
	for k in pairs(info) do
		table.insert(keys, tostring(k))
	end
	table.sort(keys)
	local parts = {}
	for _, k in ipairs(keys) do
		local v = info[k]
		local s
		if type(v) == "number" then
			s = tostring(Util.round(v, 2))
		elseif type(v) == "string" then
			s = #v > 90 and (v:sub(1, 87) .. "...") or v
		elseif typeof(v) == "Vector3" then
			s = ("(%d, %d, %d)"):format(math.floor(v.X), math.floor(v.Y), math.floor(v.Z))
		else
			s = tostring(v)
		end
		table.insert(parts, k .. "=" .. s)
	end
	return #parts > 0 and (" {" .. table.concat(parts, ", ") .. "}") or ""
end

local function new(options)
	assert(RunService:IsServer(), "Vigil runs on the server")
	local config = Util.deepMerge(Util.copy(Config), options or {})
	local self = setmetatable({}, Vigil)
	self.config = config
	self.running = false
	self.connections = {}
	self.owned = {} -- [Player] = { RBXScriptConnection }
	self.listeners = {} -- [kind] = { fn }
	self.logThrottle = Util.throttle(config.logEvery or 5)
	self.ledger = Ledger.new(config)
	self.enforcer = Enforcer.new(self)
	self.movement = Movement.new(self)
	self.remotes = Remotes.new(self)
	self.prompts = Prompts.new(self)
	self.combat = Combat.new(self)
	self.props = Props.new(self)
	self.pulse = Pulse.new(self)
	return self
end

-- what Vigil tells the game: the hook in the config, then anyone listening through Vigil.on
function Vigil:emit(kind: string, ...)
	local hook = self.config.hooks and self.config.hooks[kind]
	if hook then
		local ok, err = pcall(hook, ...)
		if not ok then
			if kind == "log" then
				print((...))
			end
			print("[Vigil] the " .. kind .. " hook failed: " .. tostring(err))
		end
	elseif kind == "log" then
		print((...))
	end
	for _, fn in ipairs(self.listeners[kind] or {}) do
		task.spawn(pcall, fn, ...)
	end
end

function Vigil:log(text: string)
	self:emit("log", "[Vigil] " .. text)
end

-- a connection that belongs to a player: dropped when they leave
function Vigil:own(player: Player, connection: RBXScriptConnection)
	local list = self.owned[player]
	if not list then
		list = {}
		self.owned[player] = list
	end
	table.insert(list, connection)
end

-- a check failed: into the ledger, the log (at most every logEvery seconds a player a detector), the flag hook
-- and the enforcer
function Vigil:flag(player: Player, detector: string, severity: number, info: { [string]: any }?)
	if not self.running or typeof(player) ~= "Instance" or not player:IsA("Player") or not player.Parent then
		return nil
	end
	if type(detector) ~= "string" or self.ledger:isExempt(player, detector) then
		return nil
	end
	if not Util.finite(severity) then
		severity = 0
	end
	local flag = self.ledger:add(player, detector, severity, info)
	if self.logThrottle(player, detector) then
		self:log(("flag %s %s +%s (score %d)%s"):format(Util.who(player), detector, tostring(Util.round(flag.added)), math.floor(flag.score + 0.5), describeInfo(info)))
	end
	self:emit("flag", player, flag)
	self.enforcer:onFlag(player, flag)
	return flag
end

-- place settings no script can make up for
function Vigil:audit()
	local function read(fn)
		local ok, value = pcall(fn)
		return ok, value
	end
	local ok, banning = read(function()
		return Players.BanningEnabled
	end)
	if ok and banning == false then
		self:log("audit: Roblox's ban API is off for this place (Players.BanningEnabled): bans fall back to Vigil's own data store")
	end
	local okSound, respect = read(function()
		return game:GetService("SoundService").RespectFilteringEnabled
	end)
	if okSound and respect == false then
		self:log("audit: SoundService.RespectFilteringEnabled is off: any client can play sounds every player hears")
	end
	local okReject, reject = read(function()
		return (workspace :: any).RejectCharacterDeletions
	end)
	if okReject and reject == Enum.RejectCharacterDeletions.Disabled then
		self:log("audit: Workspace.RejectCharacterDeletions is off: clients can delete parts of their own character for everyone")
	end
	if RunService:IsStudio() and not self.config.enforceInStudio then
		self:log("in Studio: flags, logs and setbacks only; nobody is kicked or banned")
	end
end

function Vigil:startInstance()
	if self.running then
		return self
	end
	self.running = true
	if not self.config.enabled then
		self:log("off (Config.enabled is false)")
		self.running = false
		return self
	end
	if self.config.audit then
		self:audit()
	end
	local function joined(player: Player)
		task.spawn(function()
			local ok, err = pcall(self.enforcer.checkJoin, self.enforcer, player)
			if not ok then
				self:log("couldn't read the record of " .. Util.who(player) .. ": " .. tostring(err))
			end
		end)
	end
	table.insert(self.connections, Players.PlayerAdded:Connect(joined))
	for _, player in ipairs(Players:GetPlayers()) do
		joined(player)
	end
	table.insert(self.connections, Players.PlayerRemoving:Connect(function(player)
		task.defer(function()
			self.ledger:forget(player)
			self.enforcer:forget(player)
			for _, c in ipairs(self.owned[player] or {}) do
				c:Disconnect()
			end
			self.owned[player] = nil
		end)
	end))
	local config = self.config
	if config.movement.enabled then
		self.movement:start()
	end
	self.remotes:start() -- decoys have their own switch (honeypots.enabled), watching remotes.enabled
	if config.prompts.enabled then
		self.prompts:start()
	end
	if config.combat.enabled then
		self.combat:start()
	end
	if config.props.enabled then
		self.props:start()
	end
	if config.pulse.enabled then
		self.pulse:start()
	end
	self:log(("Vigil %s watching"):format(Vigil.VERSION))
	return self
end

function Vigil:stopInstance()
	self.running = false
	for _, c in ipairs(self.connections) do
		c:Disconnect()
	end
	self.connections = {}
	for _, list in pairs(self.owned) do
		for _, c in ipairs(list) do
			c:Disconnect()
		end
	end
	self.owned = {}
	for _, t in pairs(self.movement.trackers) do
		for _, c in ipairs(t.conns) do
			c:Disconnect()
		end
	end
	self.movement.trackers = {}
end

---------------------------------------------------------------------------------------------------------------
-- The API (module functions: they act on the running Vigil, and do nothing harmful when there is none)
---------------------------------------------------------------------------------------------------------------

-- starts Vigil with the game's settings over the defaults; once per server
function Vigil.start(options: { [string]: any }?)
	if current and current.running then
		current:log("already running: Vigil.start was called again (the second call's settings are ignored)")
		return current
	end
	current = new(options)
	return current:startInstance()
end

function Vigil.stop()
	if current then
		current:stopInstance()
		current = nil
	end
end

function Vigil.isRunning(): boolean
	return current ~= nil and current.running
end

-- the running instance (its ledger, detectors and config), for tools and tests
function Vigil.get()
	return current
end

-- the game's own checks can flag too (an economy that sees an impossible sale, say)
function Vigil.report(player: Player, detector: string, severity: number, info: { [string]: any }?)
	return current and current:flag(player, detector, severity, info)
end

-- true unless the trigger fails a hard check (disabled, out of reach, not held): put first in Triggered handlers
function Vigil.promptOk(player: Player, prompt: ProximityPrompt): boolean
	if not current or not current.running or not current.config.prompts.enabled then
		return true
	end
	local ok = current.prompts:judge(player, prompt)
	return ok
end

-- true unless the click came from beyond the detector's reach
function Vigil.clickOk(player: Player, detector: ClickDetector): boolean
	if not current or not current.running or not current.config.prompts.enabled then
		return true
	end
	local ok = current.prompts:judgeClick(player, detector)
	return ok
end

-- a hit the game's weapon code accepted: options = { maxRange = studs } for a melee weapon's reach
function Vigil.observeHit(attacker: Player, humanoid: Humanoid?, weapon: string?, hitPosition: Vector3?, options: { [string]: any }?)
	if current and current.running then
		current.combat:observeHit(attacker, humanoid, weapon, hitPosition, options)
	end
end

-- no flags from this detector ("speed"), family ("movement", "prompt", "combat") or all ("*" or nil) for a while
function Vigil.exempt(player: Player, detector: string?, seconds: number)
	if current then
		current.ledger:exempt(player, detector, seconds)
	end
end

-- the game is about to move this player the way a client would: their movement isn't judged for a while
function Vigil.authorize(player: Player, seconds: number?)
	if current then
		current.movement:authorize(player, seconds or 2)
	end
end

-- moves a player from the server (Vigil starts its checks again from there)
function Vigil.teleport(player: Player, cframe: CFrame)
	local character = player.Character
	local root = character and (character:FindFirstChild("HumanoidRootPart") :: BasePart?)
	if root then
		root.CFrame = cframe
		root.AssemblyLinearVelocity = Vector3.zero
	elseif character then
		character:PivotTo(cframe)
	end
end

-- where a player stands: score, peak, a summary, the latest flags (newest first), the movement checks
function Vigil.status(player: Player)
	if not current then
		return nil
	end
	local ledger = current.ledger
	local record = ledger:get(player)
	return {
		score = ledger:score(player),
		peak = record.peak,
		summary = ledger:summary(player),
		flags = Util.list(record.flags),
		movement = current.movement:state(player),
	}
end

-- lifts a ban (Vigil's own record and Roblox's)
function Vigil.unban(userId: number)
	if current then
		current.enforcer:unban(userId)
	end
end

-- listens to what Vigil tells the game ("log", "alert", "flag", "action"), beside the config's hooks
function Vigil.on(kind: string, fn: (...any) -> ())
	assert(current, "Vigil.on: start Vigil first")
	current.listeners[kind] = current.listeners[kind] or {}
	table.insert(current.listeners[kind], fn)
end

-- a remote handler behind a rate limit and a check of every argument (see Vigil > Schema). Works before
-- Vigil starts (the checks begin once it runs). spec: { args = { "string<=64", "int[1,10]" }, rate = 5, burst = 10 }
function Vigil.guard(remote: Instance, spec: { [string]: any }, handler: (Player, ...any) -> ...any)
	assert(typeof(remote) == "Instance" and (remote:IsA("RemoteEvent") or remote:IsA("UnreliableRemoteEvent") or remote:IsA("RemoteFunction")), "Vigil.guard: not a remote")
	assert(type(handler) == "function", "Vigil.guard: no handler")
	local specs = spec.args or {}
	for _, s in ipairs(specs) do
		Schema.compile(s) -- a typo in a spec fails here, at the start, not on the first call
	end
	local rate = spec.rate or 10
	local burst = spec.burst or rate * 2
	local key = Remotes.keyOf(remote)
	local buckets = setmetatable({}, { __mode = "k" })
	Remotes.guarded[remote] = true
	local function allowed(player: Player, ...): boolean
		local vigil = current
		if not vigil or not vigil.running then
			return true
		end
		local b = buckets[player]
		if not b then
			b = Util.bucket(rate, burst)
			buckets[player] = b
		end
		if not Util.take(b) then
			vigil.remotes:report(player, "flood", 1, { remote = key, guard = true }, key)
			return false
		end
		local ok, why = Schema.check(specs, ...)
		if not ok then
			vigil.remotes:report(player, "malformed", vigil.config.remotes.severity.guard, { remote = key, why = why }, key)
			return false
		end
		return true
	end
	if remote:IsA("RemoteFunction") then
		(remote :: RemoteFunction).OnServerInvoke = function(player, ...)
			if not allowed(player, ...) then
				return nil
			end
			return handler(player, ...)
		end
		return nil
	end
	return (remote :: any).OnServerEvent:Connect(function(player, ...)
		if allowed(player, ...) then
			handler(player, ...)
		end
	end)
end

return Vigil
