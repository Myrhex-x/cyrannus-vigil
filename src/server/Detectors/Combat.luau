--[[
	Vigil > Detectors > Combat

	Weapons are the game's; this watches what they report and what happens to people, for what no weapon can do:

	- hits from too far (Config.combat.maxRange, or a weapon's own range), or through solid walls thicker than a
	  weapon goes through (Config.combat.wallDepth): the game calls Vigil.observeHit(attacker, humanoid, weapon,
	  hitPosition, options?) from its hit handling (one line)
	- hits placed far from where the victim is (more than ghostReach plus how far they could have moved while
	  both players' lag lasted): a forged hit on someone who wasn't there
	- too many hits a second (aimbots and triggerbots, scripts firing a remote in a loop)
	- too many kills in thirty seconds (Config.combat.killerOf(humanoid) tells Vigil who killed someone)
	- more than Config.combat.maxTools tools held at once

	Glass and parts more than half transparent don't count as walls (windows), nor anything loose.
]]

local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")

local Util = require(script.Parent.Parent.Util)

local Combat = {}
Combat.__index = Combat

function Combat.new(vigil)
	local self = setmetatable({}, Combat)
	self.vigil = vigil
	self.config = vigil.config.combat
	self.hits = {} -- [Player] = bucket
	self.kills = {} -- [Player] = { os.clock(), ... }
	self.watchedHumanoids = setmetatable({}, { __mode = "k" })
	return self
end

function Combat:start()
	local vigil = self.vigil
	local function watchCharacter(player: Player, character: Model)
		vigil:own(player, character.ChildAdded:Connect(function(child)
			if child:IsA("Tool") then
				-- a moment later: switching tools can show both for an instant
				task.delay(0.5, function()
					if character.Parent and player.Character == character then
						self:checkTools(player, character)
					end
				end)
			end
		end))
	end
	local function watchPlayer(player: Player)
		vigil:own(player, player.CharacterAdded:Connect(function(character)
			watchCharacter(player, character)
		end))
		if player.Character then
			watchCharacter(player, player.Character)
		end
	end
	for _, player in ipairs(Players:GetPlayers()) do
		watchPlayer(player)
	end
	table.insert(vigil.connections, Players.PlayerAdded:Connect(watchPlayer))
	table.insert(vigil.connections, Players.PlayerRemoving:Connect(function(player)
		self.hits[player] = nil
		self.kills[player] = nil
	end))
	-- deaths of everything with a Humanoid in the world (players and NPCs alike can be killed)
	for _, d in ipairs(Workspace:GetDescendants()) do
		if d:IsA("Humanoid") then
			self:watchHumanoid(d)
		end
	end
	table.insert(vigil.connections, Workspace.DescendantAdded:Connect(function(d)
		if d:IsA("Humanoid") then
			self:watchHumanoid(d)
		end
	end))
end

function Combat:watchHumanoid(humanoid: Humanoid)
	if self.watchedHumanoids[humanoid] then
		return
	end
	self.watchedHumanoids[humanoid] = true
	humanoid.Died:Connect(function()
		self:died(humanoid)
	end)
end

function Combat:killerOf(humanoid: Humanoid): Player?
	local fn = self.config.killerOf
	if fn then
		local ok, who = pcall(fn, humanoid)
		if ok and typeof(who) == "Instance" and who:IsA("Player") then
			return who
		end
	end
	local tag = humanoid:FindFirstChild("creator")
	if tag and tag:IsA("ObjectValue") and typeof(tag.Value) == "Instance" and tag.Value:IsA("Player") then
		return tag.Value
	end
	return nil
end

function Combat:died(humanoid: Humanoid)
	if not self.config.enabled or not self.vigil.running then
		return
	end
	local killer = self:killerOf(humanoid)
	if not killer or not killer.Parent then
		return
	end
	local now = os.clock()
	local list = self.kills[killer] or {}
	self.kills[killer] = list
	table.insert(list, now)
	while list[1] and now - list[1] > 30 do
		table.remove(list, 1)
	end
	if #list > self.config.maxKillsPer30s then
		self.vigil:flag(killer, "combat.killRate", self.config.severity.killRate, { kills = #list, seconds = 30 })
	end
end

function Combat:checkTools(player: Player, character: Model)
	local n = 0
	for _, child in ipairs(character:GetChildren()) do
		if child:IsA("Tool") then
			n += 1
		end
	end
	if n > self.config.maxTools then
		self.vigil:flag(player, "combat.tools", self.config.severity.tools, { tools = n })
	end
end

local function isWall(part: BasePart): boolean
	return part:IsGrounded() and part.Material ~= Enum.Material.Glass and part.Transparency <= 0.5
end

-- the first wall along a ray (windows and loose things are looked through)
local function firstWall(origin: Vector3, direction: Vector3, params: RaycastParams): RaycastResult?
	local length = direction.Magnitude
	if length < 1e-3 then
		return nil
	end
	local unit = direction / length
	local from, left = origin, length
	for _ = 1, 6 do
		local hit = Workspace:Raycast(from, unit * left, params)
		if not hit then
			return nil
		end
		if isWall(hit.Instance) then
			return hit
		end
		left -= (hit.Position - from).Magnitude + 0.05
		from = hit.Position + unit * 0.05
		if left <= 0 then
			return nil
		end
	end
	return nil
end

-- is a point inside the physics shape of a wall (not just its shape for rays)?
local probe: Part? = nil
local function solidAt(point: Vector3, skip: { Instance }): boolean
	if not probe then
		local p = Instance.new("Part")
		p.Anchored = true
		p.CanCollide = false
		p.CanTouch = false
		p.Size = Vector3.new(0.4, 0.4, 0.4)
		probe = p
	end
	local box = probe :: Part
	box.CFrame = CFrame.new(point)
	local params = OverlapParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = skip
	params.RespectCanCollide = true
	params.MaxParts = 16
	for _, part in ipairs(Workspace:GetPartsInPart(box, params)) do
		if isWall(part) then
			return true
		end
	end
	return false
end

-- for the game: a hit its weapon code accepted. options: { maxRange = number? } (a melee weapon's reach)
function Combat:observeHit(attacker: Player, humanoid: Humanoid?, weapon: string?, hitPosition: Vector3?, options)
	local config = self.config
	if not config.enabled or not self.vigil.running or not Util.isPlayer(attacker) then
		return
	end
	local now = os.clock()
	local bucket = self.hits[attacker]
	if not bucket then
		bucket = Util.bucket(config.maxHitsPerSecond, config.maxHitsPerSecond * 1.5, now)
		self.hits[attacker] = bucket
	end
	if not Util.take(bucket, 1, now) then
		self.vigil:flag(attacker, "combat.hitRate", config.severity.hitRate, { weapon = weapon })
	end
	local character = attacker.Character
	local head = character and character:FindFirstChild("Head")
	if not head or not head:IsA("BasePart") or not Util.finiteVector(hitPosition) then
		return
	end
	local from = head.Position
	local hit = hitPosition :: Vector3
	local distance = (hit - from).Magnitude
	local maxRange = (type(options) == "table" and tonumber(options.maxRange)) or config.maxRange
	local ping = Util.ping(attacker)
	if distance > maxRange + 25 * ping then
		self.vigil:flag(attacker, "combat.range", config.severity.range, { weapon = weapon, studs = Util.round(distance), max = maxRange })
		return
	end
	-- a hit far from where the victim is (forged), allowing for the time both players' lag covers
	local victim = humanoid and humanoid.Parent
	local victimRoot = humanoid and humanoid.RootPart
	if victimRoot and humanoid.Health > 0 then
		local victimPlayer = Players:GetPlayerFromCharacter(victim)
		local lag = ping + (victimPlayer and Util.ping(victimPlayer) or 0) + 0.1
		local slack = config.ghostReach + math.max(16, humanoid.WalkSpeed) * 1.5 * lag
		local off = (hit - victimRoot.Position).Magnitude
		if off > slack then
			self.vigil:flag(attacker, "combat.ghost", config.severity.ghost, { weapon = weapon, studs = Util.round(off), allowed = Util.round(slack) })
		end
	end
	-- through walls: how much solid lies between the head and the hit (fixed geometry only, windows aside)
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	local skip = { character }
	if victim then
		table.insert(skip, victim)
	end
	params.FilterDescendantsInstances = skip
	params.RespectCanCollide = true
	local dir = hit - from
	local forward = firstWall(from, dir, params)
	if forward then
		local back = firstWall(hit, -dir, params)
		if back then
			local entry = (forward.Position - from).Magnitude
			local exit = (hit - back.Position).Magnitude
			local depth = distance - entry - exit
			local unit = dir.Unit
			if
				depth >= config.wallDepth
				and forward.Normal:Dot(back.Normal) < -0.5
				and (solidAt(forward.Position + unit * 0.3, skip) or solidAt((forward.Position + back.Position) / 2, skip))
			then
				self.vigil:flag(attacker, "combat.wallbang", config.severity.wallbang, {
					weapon = weapon, depth = Util.round(depth), wall = forward.Instance:GetFullName(),
				})
			end
		end
	end
end

return Combat
