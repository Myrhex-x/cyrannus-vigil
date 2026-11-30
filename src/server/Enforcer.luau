--[[
	Vigil > Enforcer

	What happens after a flag: staff are told at score.alertStaff, a player is removed at score.kick, a decoy
	remote earns a ban, and kicks that keep coming (Config.ban.repeat_) earn bans that grow longer. Bans go through
	Roblox's ban API (Players:BanAsync: alt accounts too, every server at once); if that is off or fails, Vigil
	keeps the ban in its own data store and turns the player away when they come back. Players the game trusts
	(Config.trusted) are only ever logged. In Studio nothing is kicked or banned unless Config.enforceInStudio.

	The player is removed first and the records are written after (a data store can take a while): the kick
	count that decides between a kick and a ban comes from the record read when they joined.
]]

local DataStoreService = game:GetService("DataStoreService")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Util = require(script.Parent.Util)

local Enforcer = {}
Enforcer.__index = Enforcer

local LABELS = {
	speed = "moving too fast",
	teleport = "teleporting",
	climb = "rising too fast",
	fly = "flying",
	highJump = "jumping too high",
	noclip = "passing through walls",
	spin = "spinning",
	fling = "flinging",
	nan = "a broken position",
	refused = "refusing corrections",
	integrity = "a broken character",
	detached = "a broken character",
	flood = "flooding the server",
	malformed = "malformed requests",
	oversize = "oversized requests",
	nonfinite = "malformed requests",
	honeypot = "using a cheat",
	prompt = "interacting from too far or too fast",
	click = "interacting from too far",
	combat = "impossible hits",
	pulse = "a modified client",
	client = "a modified client",
}

local function label(detector: string): string
	return LABELS[detector] or LABELS[detector:match("^(%a+)") or ""] or detector
end

function Enforcer.new(vigil)
	local self = setmetatable({}, Enforcer)
	self.vigil = vigil
	self.config = vigil.config
	self.memory = {} -- [userId] = record, when there is no data store
	self.joined = {} -- [userId] = the record as read when they joined
	self.store = nil
	-- Roblox's ban API, through these two so a test can put stubs in their place
	self.banAsync = function(args)
		return Players:BanAsync(args)
	end
	self.unbanAsync = function(args)
		return Players:UnbanAsync(args)
	end
	if self.config.ban.dataStore then
		local ok, store = pcall(DataStoreService.GetDataStore, DataStoreService, self.config.ban.dataStore)
		if ok then
			self.store = store
		end
	end
	return self
end

function Enforcer:enforcing(): boolean
	return not RunService:IsStudio() or self.config.enforceInStudio == true
end

function Enforcer:trusted(player: Player): boolean
	local fn = self.config.trusted
	if not fn then
		return false
	end
	local ok, yes = pcall(fn, player)
	return ok and yes == true
end

-- the player's record across servers: { kicks = { os.time(), ... }, bans = n, ban = { till, reason, at }? }
function Enforcer:readRecord(userId: number)
	if self.store then
		for attempt = 1, 3 do
			local ok, value = pcall(self.store.GetAsync, self.store, "u" .. userId)
			if ok then
				return type(value) == "table" and value or {}
			end
			if attempt < 3 then
				task.wait(1)
			end
		end
	end
	return self.memory[userId] or {}
end

function Enforcer:updateRecord(userId: number, fn: (any) -> any)
	if self.store then
		for attempt = 1, 3 do
			local ok = pcall(self.store.UpdateAsync, self.store, "u" .. userId, function(old)
				return fn(type(old) == "table" and old or {})
			end)
			if ok then
				return
			end
			if attempt < 3 then
				task.wait(1)
			end
		end
	end
	self.memory[userId] = fn(self.memory[userId] or {})
end

function Enforcer:log(text: string)
	self.vigil:log(text)
end

-- called by Vigil for every flag
function Enforcer:onFlag(player: Player, flag)
	local ledger = self.vigil.ledger
	local record = ledger:get(player)
	if record.acted or self:trusted(player) then
		return
	end
	local config = self.config
	if flag.detector == "honeypot" then
		self:ban(player, config.ban.honeypot, "honeypot", ("fired the decoy %s"):format(tostring(flag.info and flag.info.remote)))
		return
	end
	local score = flag.score
	if score >= config.score.alertStaff and os.clock() - record.alertedAt > 60 then
		record.alertedAt = os.clock()
		local summary = ("%s: %s"):format(Util.who(player), ledger:summary(player))
		self:log("alert " .. summary)
		self.vigil:emit("alert", player, summary, flag)
	end
	if score >= config.score.kick then
		self:kick(player, flag.detector)
	end
end

-- kicks within the window, counting the one about to happen, from what was read when they joined
local function kicksInWindow(record, now: number, window: number): number
	local n = 1
	for _, t in ipairs(record and record.kicks or {}) do
		if now - t <= window then
			n += 1
		end
	end
	return n
end

function Enforcer:kick(player: Player, detector: string)
	local ledger = self.vigil.ledger
	local record = ledger:get(player)
	local summary = ledger:summary(player)
	self:log(("kick %s for %s: %s"):format(Util.who(player), label(detector), summary))
	if not (self.config.enforce.kick and self:enforcing()) then
		self:log(("(not kicked: %s)"):format(self:enforcing() and "kicks are off" or "Studio"))
		self.vigil:emit("action", player, "kick", { detector = detector, summary = summary, enforced = false })
		record.score = 0
		return
	end
	record.acted = true
	local now = os.time()
	local window = self.config.ban.repeat_
	local known = self.joined[player.UserId] or {}
	local n = kicksInWindow(known, now, window.window)
	if self.config.enforce.ban and window.enabled ~= false and n >= window.count then
		local seconds = window.durations[math.min((known.bans or 0) + 1, #window.durations)]
		self:ban(player, seconds, detector, ("%d kicks in %d hours, the last for %s: %s"):format(n, window.window // 3600, label(detector), summary), now)
		return
	end
	self.vigil:emit("action", player, "kick", { detector = detector, summary = summary, enforced = true })
	player:Kick(("Removed by the anti-cheat: %s. If this was a mistake, just rejoin. Repeated removals lead to a ban."):format(label(detector)))
	task.spawn(function()
		self:updateRecord(player.UserId, function(r)
			r.kicks = r.kicks or {}
			table.insert(r.kicks, now)
			while #r.kicks > 20 do
				table.remove(r.kicks, 1)
			end
			return r
		end)
	end)
end

function Enforcer:ban(player: Player, seconds: number, detector: string, private: string, kickedAt: number?)
	local ledger = self.vigil.ledger
	local record = ledger:get(player)
	record.acted = true
	local summary = ledger:summary(player)
	self:log(("ban %s for %s (%s): %s; %s"):format(Util.who(player), seconds < 0 and "good" or ("%d h"):format(seconds // 3600), label(detector), private, summary))
	if not (self.config.enforce.ban and self:enforcing()) then
		self:log(("(not banned: %s)"):format(self:enforcing() and "bans are off" or "Studio"))
		self.vigil:emit("action", player, "ban", { detector = detector, seconds = seconds, private = private, enforced = false })
		record.acted = false
		record.score = 0
		return
	end
	self.vigil:emit("action", player, "ban", { detector = detector, seconds = seconds, private = private, enforced = true })
	local config = self.config.ban
	local userId = player.UserId
	if player.Parent then
		player:Kick(config.displayReason)
	end
	task.spawn(function()
		local ok, err = pcall(self.banAsync, {
			UserIds = { userId },
			ApplyToUniverse = true,
			Duration = seconds,
			DisplayReason = config.displayReason:sub(1, 400),
			PrivateReason = ("Vigil: %s; %s"):format(private, summary):sub(1, 1000),
			ExcludeAltAccounts = config.excludeAltAccounts,
			ApplyDeviceBlock = config.applyDeviceBlock,
		})
		if not ok then
			self:log("Roblox's ban API didn't take it (" .. tostring(err):sub(1, 120) .. "): Vigil's own record keeps them out")
		end
		self:updateRecord(userId, function(r)
			if kickedAt then
				r.kicks = r.kicks or {}
				table.insert(r.kicks, kickedAt)
			end
			r.bans = (r.bans or 0) + 1
			r.ban = { till = seconds < 0 and -1 or os.time() + seconds, reason = label(detector), at = os.time() }
			return r
		end)
	end)
end

-- on joining: the record is read (for the kick ladder), and a ban in it that hasn't run out turns them away
function Enforcer:checkJoin(player: Player)
	local record = self:readRecord(player.UserId)
	self.joined[player.UserId] = record
	if not self:enforcing() then
		return
	end
	local ban = record.ban
	if type(ban) == "table" and (ban.till == -1 or (tonumber(ban.till) or 0) > os.time()) then
		self:log(("turned away %s: banned (%s)"):format(Util.who(player), tostring(ban.reason)))
		self.vigil.ledger:get(player).acted = true
		player:Kick(self.config.ban.displayReason)
	end
end

function Enforcer:forget(player: Player)
	self.joined[player.UserId] = nil
end

-- staff tools: lift Vigil's own ban (Roblox's own is lifted with Players:UnbanAsync)
function Enforcer:unban(userId: number)
	self:updateRecord(userId, function(r)
		r.ban = nil
		r.kicks = {}
		return r
	end)
	pcall(self.unbanAsync, { UserIds = { userId }, ApplyToUniverse = true })
end

Enforcer.label = label

return Enforcer
