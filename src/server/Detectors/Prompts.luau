--[[
	Vigil > Detectors > Prompts

	Roblox checks one thing on the server when a ProximityPrompt is triggered: that the player was within reach.
	It doesn't check that the prompt was enabled (a client can trigger a disabled one), nor that it was held for its
	HoldDuration (a client can set it to 0 and trigger at once), nor line of sight. For ClickDetectors it checks
	nothing at all. Cheats use that to farm work stations, shops and loot from anywhere, instantly. This checks
	every trigger and click on the server:

	- the prompt was enabled (on the server), if the server   prompt.disabled   refused
	  ever enabled it (a prompt the server never enables is
	  one the game shows to some players from their clients)
	- the player was within reach (with room for lag),        prompt.reach      refused
	  measured to the nearest point of the prompt's part
	- it was held long enough (from the server's own record   prompt.instant    refused
	  of when the hold began)
	- line of sight, if the prompt requires it                prompt.los        flagged only
	- the same prompt again too soon                          prompt.spam       flagged only
	- a ClickDetector clicked from beyond its reach           click.reach       refused

	Every trigger and click is checked and flagged, whoever handles it. A handler that calls
	Vigil.promptOk(player, prompt) or Vigil.clickOk(player, detector) first also refuses what fails a hard check
	(Config.prompts.block): put that one line at the top of the game's handlers.
]]

local Players = game:GetService("Players")
local ProximityPromptService = game:GetService("ProximityPromptService")
local Workspace = game:GetService("Workspace")

local Util = require(script.Parent.Parent.Util)

local Prompts = {}
Prompts.__index = Prompts

function Prompts.new(vigil)
	local self = setmetatable({}, Prompts)
	self.vigil = vigil
	self.config = vigil.config.prompts
	self.holds = {} -- [Player] = { [prompt] = os.clock() the hold began }
	self.lastAt = {} -- [Player] = { [prompt] = os.clock() of the last trigger }
	self.verdicts = {} -- [Player] = { [prompt or detector] = { at, ok, reason } }
	self.clicks = setmetatable({}, { __mode = "k" })
	self.serverEnabled = setmetatable({}, { __mode = "k" }) -- prompts the server has had enabled
	return self
end

-- prompts the server enables itself: for those, a trigger while disabled is a client that shouldn't see one
function Prompts:track(prompt: Instance)
	if not prompt:IsA("ProximityPrompt") or self.serverEnabled[prompt] ~= nil then
		return
	end
	self.serverEnabled[prompt] = prompt.Enabled
	if not prompt.Enabled then
		local conn
		conn = prompt:GetPropertyChangedSignal("Enabled"):Connect(function()
			if prompt.Enabled then
				self.serverEnabled[prompt] = true
				conn:Disconnect()
			end
		end)
	end
end

local function bag(t, player: Player)
	local b = t[player]
	if not b then
		b = setmetatable({}, { __mode = "k" })
		t[player] = b
	end
	return b
end

function Prompts:start()
	local connections = self.vigil.connections
	for _, d in ipairs(Workspace:GetDescendants()) do
		if d:IsA("ProximityPrompt") then
			self:track(d)
		end
	end
	table.insert(connections, Workspace.DescendantAdded:Connect(function(d)
		if d:IsA("ProximityPrompt") then
			task.defer(function() -- once the script that made it has set it up
				if d.Parent then
					self:track(d)
				end
			end)
		end
	end))
	table.insert(connections, ProximityPromptService.PromptButtonHoldBegan:Connect(function(prompt, player)
		bag(self.holds, player)[prompt] = os.clock()
	end))
	table.insert(connections, ProximityPromptService.PromptButtonHoldEnded:Connect(function(prompt, player)
		-- let go before the end: the next trigger needs a new hold (the record stays until a trigger uses it,
		-- since the end of a completed hold can arrive just before its trigger)
		local holds = self.holds[player]
		local began = holds and holds[prompt]
		if began and os.clock() - began < prompt.HoldDuration * self.config.holdShare - self.config.holdSlack - 0.5 then
			holds[prompt] = nil
		end
	end))
	table.insert(connections, ProximityPromptService.PromptTriggered:Connect(function(prompt, player)
		self:judge(player, prompt)
	end))
	table.insert(connections, Players.PlayerRemoving:Connect(function(player)
		self.holds[player] = nil
		self.lastAt[player] = nil
		self.verdicts[player] = nil
	end))
	if self.config.clicks then
		local function watch(d: Instance)
			if d:IsA("ClickDetector") and not self.clicks[d] then
				self.clicks[d] = true
				d.MouseClick:Connect(function(player)
					if self.vigil.running then
						self:judgeClick(player, d)
					end
				end)
			end
		end
		for _, d in ipairs(Workspace:GetDescendants()) do
			watch(d)
		end
		table.insert(connections, Workspace.DescendantAdded:Connect(watch))
	end
end

local function holderOf(thing: Instance): Instance?
	local parent = thing.Parent
	if parent and (parent:IsA("BasePart") or parent:IsA("Attachment") or parent:IsA("Model")) then
		return parent
	end
	return nil
end

local function body(player: Player)
	local character = player.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	local root = humanoid and (humanoid.RootPart or character:FindFirstChild("HumanoidRootPart"))
	if not root or humanoid.Health <= 0 or not character:IsDescendantOf(Workspace) then
		return nil
	end
	return character, root
end

-- checks a trigger once (the game's handler and Vigil's own listener may both ask in the same moment)
function Prompts:judge(player: Player, prompt: ProximityPrompt): (boolean, string?)
	if not self.vigil.running or not self.config.enabled then
		return true
	end
	local now = os.clock()
	local verdicts = bag(self.verdicts, player)
	local cached = verdicts[prompt]
	if cached and now - cached.at < 0.25 then
		return cached.ok, cached.reason
	end
	local ok, reason = self:check(player, prompt, now)
	verdicts[prompt] = { at = now, ok = ok, reason = reason }
	return ok, reason
end

function Prompts:check(player: Player, prompt: ProximityPrompt, now: number): (boolean, string?)
	local vigil = self.vigil
	local config = self.config
	local severity = config.severity
	local character, root = body(player)
	if not character then
		return false, "no living character"
	end
	local name = prompt:GetFullName()
	local hard = nil

	if not prompt.Enabled and self.serverEnabled[prompt] then
		vigil:flag(player, "prompt.disabled", severity.disabled, { prompt = name })
		hard = "disabled"
	end

	local holder = holderOf(prompt)
	local ping = Util.ping(player)
	local nearest = holder and Util.closestPoint(holder, root.Position)
	if nearest then
		local distance = (root.Position - nearest).Magnitude
		local reach = prompt.MaxActivationDistance + config.extraReach + 20 * ping
		if distance > reach then
			vigil:flag(player, "prompt.reach", severity.reach, { prompt = name, distance = Util.round(distance), reach = Util.round(reach) })
			hard = hard or "out of reach"
		end
		if prompt.RequiresLineOfSight then
			local head = character:FindFirstChild("Head")
			local from = head and head:IsA("BasePart") and head.Position or root.Position
			local at = holder:IsA("Attachment") and holder.WorldPosition or (holder:IsA("BasePart") and holder.Position) or nearest
			local params = RaycastParams.new()
			params.FilterType = Enum.RaycastFilterType.Exclude
			local skip = { character }
			local model = prompt:FindFirstAncestorOfClass("Model")
			if model and model ~= Workspace then
				table.insert(skip, model)
			elseif holder:IsA("BasePart") then
				table.insert(skip, holder)
			end
			params.FilterDescendantsInstances = skip
			params.RespectCanCollide = true
			local hit = Workspace:Raycast(from, at - from, params)
			if hit and (hit.Position - at).Magnitude > 1.5 then
				vigil:flag(player, "prompt.los", severity.los, { prompt = name, blocker = hit.Instance:GetFullName() })
			end
		end
	end

	if prompt.HoldDuration > 0.05 then
		local holds = bag(self.holds, player)
		local began = holds[prompt]
		holds[prompt] = nil
		local held = began and (now - began) or 0
		local needed = prompt.HoldDuration * config.holdShare - config.holdSlack - ping
		if held < needed then
			vigil:flag(player, "prompt.instant", severity.instant, { prompt = name, held = Util.round(held, 2), needed = Util.round(prompt.HoldDuration, 2) })
			hard = hard or "not held"
		end
	end

	local lastAt = bag(self.lastAt, player)
	local last = lastAt[prompt]
	lastAt[prompt] = now
	if last and now - last < config.minInterval then
		vigil:flag(player, "prompt.spam", severity.spam, { prompt = name, seconds = Util.round(now - last, 2) })
	end

	if hard and config.block and not vigil.enforcer:trusted(player) then
		return false, hard
	end
	return true
end

-- a click on a ClickDetector: within its reach?
function Prompts:judgeClick(player: Player, detector: ClickDetector): (boolean, string?)
	if not self.vigil.running or not self.config.enabled then
		return true
	end
	local now = os.clock()
	local verdicts = bag(self.verdicts, player)
	local cached = verdicts[detector]
	if cached and now - cached.at < 0.25 then
		return cached.ok, cached.reason
	end
	local ok, reason = true, nil
	local character, root = body(player)
	if not character then
		ok, reason = false, "no living character"
	else
		local holder = holderOf(detector)
		local nearest = holder and Util.closestPoint(holder, root.Position)
		if nearest then
			local distance = (root.Position - nearest).Magnitude
			local reach = detector.MaxActivationDistance + self.config.extraReach + 20 * Util.ping(player)
			if distance > reach then
				self.vigil:flag(player, "click.reach", self.config.severity.click, {
					detector = detector:GetFullName(), distance = Util.round(distance), reach = Util.round(reach),
				})
				if self.config.block and not self.vigil.enforcer:trusted(player) then
					ok, reason = false, "out of reach"
				end
			end
		end
	end
	verdicts[detector] = { at = now, ok = ok, reason = reason }
	return ok, reason
end

return Prompts
