--[[
	Vigil > Detectors > Pulse

	A tripwire on the client. Every Config.pulse.every seconds the server sends each player a fresh random
	challenge; Vigil's client script (Pulse > Client, which Vigil puts in ReplicatedStorage itself, so there is
	nothing to install) answers it with a few values a careless cheat changes on its own client: the Humanoid's
	WalkSpeed, JumpPower, JumpHeight and HipHeight, and the gravity.

	- pulse.missed: no answer to Config.pulse.missedBeforeFlag challenges in a row (the script was deleted or
	  stopped). Weighs little and is capped: a frozen or very slow client misses too.
	- pulse.values: a value beyond what the game allows (the server Humanoid's own values, with room, are allowed
	  if higher than the configured ones), or an answer that isn't numbers at all.

	A determined cheater answers the pulse correctly; it is there for the careless ones, and the server-side
	checks don't depend on it.
]]

local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Util = require(script.Parent.Parent.Util)

local Pulse = {}
Pulse.__index = Pulse

function Pulse.new(vigil)
	local self = setmetatable({}, Pulse)
	self.vigil = vigil
	self.config = vigil.config.pulse
	self.state = {} -- [Player] = { nonce, previous, sentAt, missed, joinedAt, answers }
	return self
end

function Pulse:start()
	local config = self.config
	if not config.enabled then
		return
	end
	local vigil = self.vigil
	local remote = ReplicatedStorage:FindFirstChild(config.remote)
	if remote and not remote:IsA("RemoteEvent") then
		vigil:log(("ReplicatedStorage.%s isn't a RemoteEvent: the pulse is off"):format(config.remote))
		return
	end
	if not remote then
		remote = Instance.new("RemoteEvent")
		remote.Name = config.remote
		remote.Parent = ReplicatedStorage
	end
	self.remote = remote
	-- the client half: a Script that runs on clients (RunContext Client), so it runs from ReplicatedStorage
	local template = script:FindFirstChild("Client")
	if template and not remote:FindFirstChild("Client") then
		local copy = template:Clone()
		copy:SetAttribute("Remote", config.remote)
		copy.Parent = remote
	end
	table.insert(vigil.connections, remote.OnServerEvent:Connect(function(player, nonce, report)
		if vigil.running then
			self:answer(player, nonce, report)
		end
	end))
	table.insert(vigil.connections, Players.PlayerRemoving:Connect(function(player)
		self.state[player] = nil
	end))
	task.spawn(function()
		while vigil.running do
			task.wait(config.every)
			if not vigil.running then
				break
			end
			for _, player in ipairs(Players:GetPlayers()) do
				local ok, err = pcall(self.challenge, self, player)
				if not ok then
					vigil:log("pulse failed for " .. Util.who(player) .. ": " .. tostring(err))
				end
			end
		end
	end)
end

function Pulse:stateOf(player: Player)
	local s = self.state[player]
	if not s then
		s = { missed = 0, joinedAt = os.clock(), answers = 0 }
		self.state[player] = s
	end
	return s
end

function Pulse:challenge(player: Player)
	local config = self.config
	local s = self:stateOf(player)
	local now = os.clock()
	-- the last one went unanswered (counted once the client has had time to load)
	if s.nonce and now - s.joinedAt > config.every * 2 then
		s.missed += 1
		if s.missed >= config.missedBeforeFlag then
			self.vigil:flag(player, "pulse.missed", config.severity.missed, { missed = s.missed, answered = s.answers })
		end
	end
	s.previous = s.nonce
	s.nonce = HttpService:GenerateGUID(false)
	s.sentAt = now
	self.remote:FireClient(player, s.nonce)
end

local function number(x: any): boolean
	return Util.finite(x)
end

function Pulse:answer(player: Player, nonce: any, report: any)
	local config = self.config
	local s = self:stateOf(player)
	if type(nonce) ~= "string" or (nonce ~= s.nonce and nonce ~= s.previous) then
		return -- late, repeated or made up: the next challenge counts
	end
	if nonce == s.nonce then
		s.nonce = nil
	else
		s.previous = nil
	end
	s.missed = 0
	s.answers += 1
	if type(report) ~= "table" then
		self.vigil:flag(player, "pulse.values", config.severity.values, { why = "an answer that isn't a report" })
		return
	end
	if not number(report.gravity) then
		self.vigil:flag(player, "pulse.values", config.severity.values, { why = "no gravity" })
		return
	end
	local over = {}
	local g = report.gravity
	local lo, hi = config.gravity[1], config.gravity[2]
	if g < lo or g > hi or math.abs(g - Workspace.Gravity) > Workspace.Gravity * 0.2 then
		table.insert(over, ("gravity %s"):format(Util.round(g)))
	end
	if report.walkSpeed ~= nil then
		for _, key in ipairs({ "walkSpeed", "jumpPower", "jumpHeight", "hipHeight" }) do
			if not number(report[key]) then
				self.vigil:flag(player, "pulse.values", config.severity.values, { why = "a report that isn't numbers" })
				return
			end
		end
		local character = player.Character
		local h = character and character:FindFirstChildOfClass("Humanoid")
		local walk = math.max(config.maxWalkSpeed, (h and h.WalkSpeed or 0) * 1.25 + 2)
		local power = math.max(config.maxJumpPower, (h and h.JumpPower or 0) * 1.25 + 2)
		local height = math.max(config.maxJumpHeight, (h and h.JumpHeight or 0) * 1.25 + 1)
		local hip = math.max(config.maxHipHeight, (h and h.HipHeight or 0) + 1)
		if report.walkSpeed > walk then
			table.insert(over, ("WalkSpeed %s (at most %s)"):format(Util.round(report.walkSpeed), Util.round(walk)))
		end
		if report.jumpPower > power then
			table.insert(over, ("JumpPower %s (at most %s)"):format(Util.round(report.jumpPower), Util.round(power)))
		end
		if report.jumpHeight > height then
			table.insert(over, ("JumpHeight %s (at most %s)"):format(Util.round(report.jumpHeight), Util.round(height)))
		end
		if report.hipHeight > hip then
			table.insert(over, ("HipHeight %s (at most %s)"):format(Util.round(report.hipHeight), Util.round(hip)))
		end
	end
	if #over > 0 then
		self.vigil:flag(player, "pulse.values", config.severity.values, { values = table.concat(over, ", ") })
	end
end

return Pulse
