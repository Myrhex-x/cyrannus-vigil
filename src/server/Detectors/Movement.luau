--[[
	Vigil > Detectors > Movement

	Clients move their own characters (they own their physics), so a cheat can move a character anywhere at any
	speed. The server only sees where the character ends up. This checks that, ten times a second a player:

	- speed and teleports: a leaky bucket of horizontal distance. It fills at the fastest walking pace (plus a
	  tolerance) and holds a little more than a second's worth plus a burst (a dash, a dive); every move takes
	  from it. When a client's updates stop while it was moving (a lag spike), the time lost is given back as
	  catch-up at walking pace, so a laggy player isn't punished for arriving late; standing still earns nothing.
	- climbing: the same for upward distance (a jump's launch, a climb, stairs).
	- flying: off the ground for longer than any jump, without falling.
	- high jumps: higher than the Humanoid can jump (from its JumpPower or JumpHeight, as high as a body really
	  goes), plus a tolerance. A body can push off something on the way up between two checks (a crate, a
	  trench's edge, a step it ran up), so before a jump counts it is measured again from the highest surface its
	  feet passed over on the way.
	- walls: each move is cast both ways from the last spot that wasn't inside anything. It went through a wall
	  when it entered one face and came out of the opposite one deep enough (cutting a corner meets two faces at
	  an angle, so it never counts), or when it ended inside something solid. Doors and gates (by name, tag or
	  attribute), loose parts and characters are looked through.

	Rays and physics don't always agree on a shape: a mesh's shape for rays can be fuller than its shape for
	collisions (open shells, insets, decimated hulls), so a body can stand on a ledge a ray from its centre
	doesn't find, or step into a bay a ray calls solid. So nothing is judged on rays alone: a body with no
	ground under it by rays is asked about by the physics shapes just under its feet, and a wall found by rays
	must also be solid to the physics shapes inside it before it counts.
	- spinning and flinging: spin, or sideways or upward speed, far beyond anything a character does (falling is
	  never counted).
	- broken numbers: NaN or infinite positions and velocities (used to fling other players).
	- the body: a live character whose Humanoid or root vanished, or whose head is far from its root (cheats
	  that take their body apart to move it freely).

	What the game does itself never counts. The server's own moves of a character (a door's teleport, an admin
	command, a respawn: anything that sets the root's CFrame on the server) fire the root's CFrame signal on the
	server, which a client's moves never do, so Vigil sees them as the game's and starts again from there. An
	anchored root (the game holding a player still), seats, spawns and the game's exemption hook
	(Config.movement.exempt) pause the checks; ragdoll and platform-stand states loosen them for a while (a
	client can claim those states, so only for a while).

	On a violation the player is put back where they last stood legitimately (a setback) and the flag goes to the
	ledger. The setback waits for the client to take it: positions it sent before the setback reached it are
	expected and ignored. A player still holding a key walks on from the spot as soon as it arrives, so the spot
	counts as taken while the client is within a fair walk of it (for the time it has had since the setback could
	reach it); only a client still outside that after the round trip and setbackWait is refusing. The checks then
	go on from where the client is: that walk was fair and doesn't count, and only a bad connection's unevenness
	is kept in reserve. For setbackHold seconds after that, the spot stays where a new violation puts the player
	back, so a cheat that carries on goes back there each time, not to where it had got to. (Until 1.2.0 the checks
	went on from the spot with nothing in reserve, so the few studs a player walked while the setback was on its
	way read as one impossible step, which set them back again: a player on a slow connection was put back over and
	over until the score removed them.)
]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Util = require(script.Parent.Parent.Util)

local Movement = {}
Movement.__index = Movement

local DOWN_OFFSETS = {
	Vector3.zero,
	Vector3.new(0.9, 0, 0),
	Vector3.new(-0.9, 0, 0),
	Vector3.new(0, 0, 0.9),
	Vector3.new(0, 0, -0.9),
}

-- under a body in the air: its middle and the edges of its footprint
local PATH_OFFSETS = {
	Vector3.zero,
	Vector3.new(1.2, 0, 0),
	Vector3.new(-1.2, 0, 0),
	Vector3.new(0, 0, 1.2),
	Vector3.new(0, 0, -1.2),
}
local MAX_PATH = 60 -- positions kept for one time in the air (six seconds of checks)

-- the words of a name, lower case: "BlastDoor" is blast + door, "door_frame2" door + frame, "Outdoors" outdoors
local function words(name: string): { [string]: boolean }
	local spaced = name:gsub("(%l)(%u)", "%1 %2"):gsub("(%u)(%u%l)", "%1 %2")
	local set = {}
	for w in spaced:lower():gmatch("%a+") do
		set[w] = true
	end
	return set
end
Movement.words = words

function Movement.new(vigil)
	local self = setmetatable({}, Movement)
	self.vigil = vigil
	self.config = vigil.config.movement
	self.trackers = {} -- [Player] = tracker
	self.characters = {} -- every player's character, for raycasts to leave out
	self.passableCache = setmetatable({}, { __mode = "k" })
	self.cacheAt = os.clock()
	self.looseStates = {}
	for _, name in ipairs(self.config.looseStates or {}) do
		local ok, state = pcall(function()
			return (Enum.HumanoidStateType :: any)[name]
		end)
		if ok and state then
			self.looseStates[state] = true
		end
	end
	self.passNames = {}
	for _, n in ipairs((self.config.passable or {}).names or {}) do
		self.passNames[n:lower()] = true
	end
	self.errorLog = Util.throttle(10)
	return self
end

function Movement:start()
	local vigil = self.vigil
	for _, player in ipairs(Players:GetPlayers()) do
		self:watch(player)
	end
	table.insert(vigil.connections, Players.PlayerAdded:Connect(function(player)
		self:watch(player)
	end))
	table.insert(vigil.connections, Players.PlayerRemoving:Connect(function(player)
		self:detach(player)
		self.trackers[player] = nil
	end))
	table.insert(vigil.connections, RunService.Heartbeat:Connect(function()
		self:tick()
	end))
end

function Movement:watch(player: Player)
	self.vigil:own(player, player.CharacterAdded:Connect(function(character)
		self:attach(player, character)
	end))
	if player.Character then
		self:attach(player, player.Character)
	end
end

function Movement:detach(player: Player)
	local t = self.trackers[player]
	if t then
		for _, c in ipairs(t.conns) do
			c:Disconnect()
		end
		t.conns = {}
	end
	self.characters[player] = nil
end

function Movement:attach(player: Player, character: Model)
	self:detach(player)
	local now = os.clock()
	local t = {
		player = player,
		character = character,
		humanoid = nil,
		root = nil,
		conns = {},
		grace = now + self.config.graceSpawn,
		next = now + math.random() / self.config.rate,
		budgetH = 0,
		budgetV = self.config.climbReserve,
		history = Util.ring(12),
		spins = 0,
		alive = false,
		serverMoves = 0,
		serverMovesAt = now,
	}
	self.trackers[player] = t
	self.characters[player] = character
end

-- the root's CFrame signal fires on the server only when the server sets it: the game moved this character
function Movement:bindRoot(t, root: BasePart)
	if t.root == root then
		return
	end
	t.root = root
	table.insert(t.conns, root:GetPropertyChangedSignal("CFrame"):Connect(function()
		local now = os.clock()
		local own = t.ownMove
		if own and now - own.at < 1 and (root.Position - own.position).Magnitude < 0.5 then
			return -- Vigil's own setback (the signal may come late, after the setback returned)
		end
		local ping = Util.ping(t.player)
		t.grace = math.max(t.grace, now + self.config.graceServerMove + 2 * ping)
		t.awaiting = nil
		t.last = nil
		-- a game that moves a character from the server all the time leaves nothing to judge: say so, once in a while
		if now - t.serverMovesAt > 10 then
			if t.serverMoves > 50 and self.errorLog(t.player, "serverMoves") then
				self.vigil:log(("the game's server moved %s %d times in %d seconds: their movement can't be judged meanwhile"):format(Util.who(t.player), t.serverMoves, math.floor(now - t.serverMovesAt)))
			end
			t.serverMoves = 0
			t.serverMovesAt = now
		end
		t.serverMoves += 1
	end))
end

function Movement:tick()
	local now = os.clock()
	if now - self.cacheAt > 20 then
		table.clear(self.passableCache) -- names, tags and attributes can change
		self.cacheAt = now
	end
	local interval = 1 / self.config.rate
	for player, t in pairs(self.trackers) do
		if now >= t.next then
			t.next = now + interval
			local ok, err = pcall(self.step, self, t, now)
			if not ok and self.errorLog(player, "step") then
				self.vigil:log("movement check failed for " .. Util.who(player) .. ": " .. tostring(err))
			end
		end
	end
end

-- how high the Humanoid's own jump lifts its root. A body goes higher than JumpPower^2 / (2 * gravity) says
-- (Config.movement.jumpPowerScale)
function Movement:jumpHeight(humanoid: Humanoid): number
	if self.config.jumpHeight then
		return self.config.jumpHeight
	end
	if humanoid.UseJumpPower then
		return humanoid.JumpPower ^ 2 / (2 * Workspace.Gravity) * (self.config.jumpPowerScale or 1)
	end
	return humanoid.JumpHeight
end

-- the highest surface a body in the air could have pushed off: for each stretch between two checks, rays straight
-- down through the levels its feet passed, under its middle and the edges of its footprint (nil: nothing)
function Movement:pathSupport(t, path: { Vector3 }, standing: number): number?
	local params = self:groundParams(t)
	local best = nil
	for i = 1, #path - 1 do
		local a, b = path[i], path[i + 1]
		local top = math.max(a.Y, b.Y) - standing + 0.5
		local bottom = math.min(a.Y, b.Y) - standing - 0.5
		for _, share in ipairs({ 0, 0.5, 1 }) do
			local p = a:Lerp(b, share)
			for _, offset in ipairs(PATH_OFFSETS) do
				local r = Workspace:Raycast(Vector3.new(p.X + offset.X, top, p.Z + offset.Z), Vector3.new(0, bottom - top, 0), params)
				if r and (best == nil or r.Position.Y > best) then
					best = r.Position.Y
				end
			end
		end
	end
	return best
end

-- from the root's centre down to the feet
function Movement:standing(t): number
	local humanoid, root = t.humanoid, t.root
	local legs = humanoid.RigType == Enum.HumanoidRigType.R6 and 2 or 0
	return humanoid.HipHeight + root.Size.Y / 2 + legs
end

function Movement:groundParams(t)
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = { t.character }
	params.RespectCanCollide = true
	params.IgnoreWater = true
	if t.root then
		params.CollisionGroup = t.root.CollisionGroup
	end
	return params
end

function Movement:wallParams(t)
	local list = {}
	for _, c in pairs(self.characters) do
		table.insert(list, c)
	end
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = list
	params.RespectCanCollide = true
	params.IgnoreWater = true
	if t.root then
		params.CollisionGroup = t.root.CollisionGroup
	end
	return params
end

-- the ground under a position: { hit, part, y, position }
function Movement:probe(t, pos: Vector3)
	local standing = self:standing(t)
	local reach = standing + 2.5
	local params = self:groundParams(t)
	for _, offset in ipairs(DOWN_OFFSETS) do
		local r = Workspace:Raycast(pos + offset, Vector3.new(0, -reach, 0), params)
		if r then
			return { hit = true, part = r.Instance, y = r.Position.Y, position = r.Position }
		end
	end
	-- rays can miss what a body stands on (a ledge inside a mesh's ray shape): ask the physics shapes under the feet
	local feet = pos - Vector3.new(0, standing, 0)
	local part = self:overlap(t, CFrame.new(feet - Vector3.new(0, 0.5, 0)), Vector3.new(2, 1.6, 2), false, true)
	if part then
		return { hit = true, part = part, y = feet.Y, position = feet }
	end
	return { hit = false }
end

function Movement:inWater(pos: Vector3): boolean
	local ok, yes = pcall(function()
		local region = Region3.new(pos - Vector3.new(3, 3, 3), pos + Vector3.new(3, 3, 3)):ExpandToGrid(4)
		local materials, occupancies = Workspace.Terrain:ReadVoxels(region, 4)
		local size = materials.Size
		for x = 1, size.X do
			for y = 1, size.Y do
				for z = 1, size.Z do
					if materials[x][y][z] == Enum.Material.Water and occupancies[x][y][z] > 0.05 then
						return true
					end
				end
			end
		end
		return false
	end)
	return ok and yes
end

-- climbing needs something to climb: a truss, a ladder, a wall with holds (anything solid close by)
function Movement:nearClimbable(t, pos: Vector3): boolean
	local params = OverlapParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = { t.character }
	params.RespectCanCollide = true
	if t.root then
		params.CollisionGroup = t.root.CollisionGroup
	end
	params.MaxParts = 1
	return #Workspace:GetPartBoundsInRadius(pos, 3.5, params) > 0
end

-- the physics shapes in a box: the first collidable part that overlaps it (characters left out; with
-- `solid`, passable parts too). `own` leaves out only this player's character (other bodies count as ground).
function Movement:overlap(t, cframe: CFrame, size: Vector3, solid: boolean, own: boolean?): BasePart?
	local probe = self.probePart
	if not probe then
		probe = Instance.new("Part")
		probe.Anchored = true
		probe.CanCollide = false
		probe.CanTouch = false
		self.probePart = probe
	end
	probe.Size = size
	probe.CFrame = cframe
	local params = OverlapParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	if own then
		params.FilterDescendantsInstances = { t.character }
	else
		local list = {}
		for _, c in pairs(self.characters) do
			table.insert(list, c)
		end
		params.FilterDescendantsInstances = list
	end
	params.RespectCanCollide = true
	if t.root then
		params.CollisionGroup = t.root.CollisionGroup
	end
	params.MaxParts = 16
	for _, part in ipairs(Workspace:GetPartsInPart(probe, params)) do
		if not solid or not self:passable(part) then
			return part
		end
	end
	return nil
end

-- is there physics-solid matter along a stretch a ray called solid (just past where it went in, the middle,
-- just before where it came out)?
function Movement:solidAlong(t, a: Vector3, b: Vector3): boolean
	local d = b - a
	local len = d.Magnitude
	if len < 0.05 then
		return self:overlap(t, CFrame.new(a), Vector3.new(0.4, 0.4, 0.4), true) ~= nil
	end
	local unit = d / len
	local inset = math.min(0.3, len / 3)
	for _, p in ipairs({ a + unit * inset, a + d / 2, b - unit * inset }) do
		if self:overlap(t, CFrame.new(p), Vector3.new(0.4, 0.4, 0.4), true) then
			return true
		end
	end
	return false
end

-- may a move pass through this part (doors and gates, things that move, other characters)?
function Movement:passable(part: BasePart): boolean
	if not part:IsGrounded() then
		return true -- loose: it moves, and anything can push it
	end
	local cached = self.passableCache[part]
	if cached ~= nil then
		return cached
	end
	local spec = self.config.passable or {}
	local yes = false
	local node: Instance? = part
	local depth = 0
	while node and node ~= Workspace and depth < 8 do
		if spec.tag and CollectionService:HasTag(node, spec.tag) then
			yes = true
		elseif spec.attribute and node:GetAttribute(spec.attribute) then
			yes = true
		elseif node:IsA("Model") and node:FindFirstChildOfClass("Humanoid") then
			yes = true
		elseif depth <= 2 then
			for w in pairs(words(node.Name)) do
				if self.passNames[w] or (w:sub(-1) == "s" and self.passNames[w:sub(1, -2)]) then
					yes = true
					break
				end
			end
		end
		if yes then
			break
		end
		node = node.Parent
		depth += 1
	end
	self.passableCache[part] = yes
	return yes
end

-- the first thing along a ray that isn't passable (doors and the like are looked through)
function Movement:firstSolid(origin: Vector3, direction: Vector3, params: RaycastParams): RaycastResult?
	local length = direction.Magnitude
	if length < 1e-3 then
		return nil
	end
	local unit = direction / length
	local from = origin
	local left = length
	for _ = 1, 6 do
		local hit = Workspace:Raycast(from, unit * left, params)
		if not hit then
			return nil
		end
		if not self:passable(hit.Instance) then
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

-- the move from the last clear spot to here: through a wall, or into one? (a violation, or nil)
function Movement:wallCheck(t, now: number, pos: Vector3, loose: boolean)
	local config = self.config
	local from = t.clear or t.last.pos
	local dir = pos - from
	local len = dir.Magnitude
	local needed = config.noclipDepth * (loose and 2 or 1)
	if len < 0.3 then
		if t.insideSince and now - t.insideSince >= config.insideTime then
			return { "noclip", config.severity.noclip, { inside = true, seconds = Util.round(now - t.insideSince) } }
		end
		return nil
	end
	local params = self:wallParams(t)
	local forward = self:firstSolid(from, dir, params)
	if not forward then
		t.clear = pos
		t.insideSince = nil
		return nil
	end
	local entry = (forward.Position - from).Magnitude
	local back = self:firstSolid(pos, -dir, params)
	if back then
		-- came out of something: through it if the faces are opposite (a wall), not if they meet (a corner),
		-- and if the physics shapes are solid where the rays said
		t.insideSince = nil
		local exit = (pos - back.Position).Magnitude
		local depth = len - entry - exit
		if depth >= needed and forward.Normal:Dot(back.Normal) < -0.5 and self:solidAlong(t, forward.Position, back.Position) then
			return { "noclip", config.severity.noclip, {
				depth = Util.round(depth), studs = Util.round(len), wall = forward.Instance:GetFullName(),
			} }
		end
		t.clear = pos
		return nil
	end
	-- never came out: the root is inside something, if the physics shapes agree
	if not self:overlap(t, CFrame.new(pos), Vector3.new(0.6, 0.6, 0.6), true) then
		t.clear = pos
		t.insideSince = nil
		return nil
	end
	t.insideSince = t.insideSince or now
	local depth = len - entry
	if depth >= needed or now - t.insideSince >= config.insideTime then
		return { "noclip", config.severity.noclip, {
			inside = true, depth = Util.round(depth), wall = forward.Instance:GetFullName(),
		} }
	end
	return nil
end

-- starts the checks over from where the player is now (spawns, the game's own moves, seats, exemptions)
function Movement:reset(t, now: number)
	local root = t.root
	t.last = { pos = root.Position, t = now, vel = root.AssemblyLinearVelocity }
	t.clear = root.Position
	t.insideSince = nil
	t.budgetH = math.huge -- filled to its cap at the next check
	t.budgetV = self.config.climbReserve
	t.air = nil
	t.stallSince = nil
	t.spins = 0
	t.holdAnchorUntil = nil
	t.anchor = root.CFrame
	local ground = self:probe(t, root.Position)
	if ground.hit then
		t.groundAnchor = root.CFrame
		t.groundY = ground.y
	else
		t.groundY = root.Position.Y - self:standing(t)
	end
end

-- after a setback the client took: carry on from where it is now. What it walked since it took the setback was a
-- fair walk (that is what taking it means) and doesn't count; what it does next does, with only `reserve` for a
-- bad connection's uneven updates, so a cheat that carries on is caught again at once, and put back on the same
-- spot (Config.movement.setbackHold). Walls are judged from the spot it was put back on. (Until 1.2.0 the checks
-- went on from the spot with nothing in reserve, and the few studs a player walked while the setback was on its
-- way set them back again, over and over.)
function Movement:resume(t, now: number, pos: Vector3, spot: Vector3, reserve: number)
	local root = t.root
	t.last = { pos = pos, t = now, vel = root.AssemblyLinearVelocity }
	t.clear = spot
	t.insideSince = nil
	t.budgetH = reserve
	t.holdAnchorUntil = now + (self.config.setbackHold or 0) -- a new violation meanwhile goes back to the spot
	t.air = nil
	t.stallSince = nil
	t.spins = 0
	local ground = self:probe(t, pos)
	t.groundY = if ground.hit then ground.y else pos.Y - self:standing(t)
end

function Movement:verticalSpeed(t, now: number, y: number): number
	-- from the sample about half a second ago
	local best
	for _, h in ipairs(Util.list(t.history)) do
		best = h
		if now - h.t >= 0.45 then
			break
		end
	end
	if not best or now - best.t < 0.05 then
		return 0
	end
	return (y - best.y) / (now - best.t)
end

function Movement:step(t, now: number)
	local config = self.config
	local player, character = t.player, t.character
	if not config.enabled or not character.Parent or not character:IsDescendantOf(Workspace) then
		t.last = nil
		return
	end
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	local root = humanoid and humanoid.RootPart or character:FindFirstChild("HumanoidRootPart")
	if not humanoid or not root or not root:IsA("BasePart") then
		-- it was alive with both and the rest of the body is still here: a client took them away (to dodge damage
		-- and these checks). Not when the body went with them: the world destroys whatever falls past
		-- FallenPartsDestroyHeight, and a game whose Humanoids don't need their neck leaves the Humanoid alive.
		local missing = humanoid and "root" or "Humanoid"
		local head = character:FindFirstChild("Head")
		local intact = if missing == "root" then head ~= nil and head:IsA("BasePart") else root ~= nil
		local fell = t.lastY ~= nil and t.lastY < Workspace.FallenPartsDestroyHeight + 200
		if config.integrity and t.alive and intact and not fell and (not t.integrityAt or now - t.integrityAt >= 5) then
			t.integrityAt = now
			self.vigil:flag(player, "integrity", config.severity.integrity, { missing = missing })
		end
		t.last = nil
		return
	end
	if humanoid.Health <= 0 then
		t.alive = false
		t.last = nil
		return
	end
	t.alive = true
	t.humanoid = humanoid
	t.lastY = root.Position.Y
	self:bindRoot(t, root)

	local vigil = self.vigil
	if vigil.ledger:isExempt(player, "movement") then
		self:reset(t, now)
		return
	end
	if config.exempt then
		local ok, reason = pcall(config.exempt, player, character, humanoid)
		if ok and reason then
			self:reset(t, now)
			return
		end
	end
	if humanoid.SeatPart then
		t.seatedUntil = now + config.graceSeat
		self:reset(t, now)
		return
	end
	local assembly = root.AssemblyRootPart
	if assembly and assembly ~= root and not assembly:IsDescendantOf(character) then
		-- welded to something else by the server (carried, dragged, strapped in): that thing moves it
		t.seatedUntil = now + config.graceSeat
		self:reset(t, now)
		return
	end
	if root.Anchored or now < t.grace or now < (t.seatedUntil or 0) then
		self:reset(t, now)
		return
	end

	local pos = root.Position
	local vel = root.AssemblyLinearVelocity
	local spin = root.AssemblyAngularVelocity
	if not (Util.finiteVector(pos) and Util.finiteVector(vel) and Util.finiteVector(spin)) then
		self:violate(t, now, { { "nan", config.severity.nan, { what = "position or velocity" } } }, true)
		return
	end

	-- after a setback: wait for the client to take it (what it sent before it got it is still arriving). A player
	-- still holding a key walks on as soon as it arrives: the spot is taken while the client is within a fair walk
	-- of it, for the longest it can have had since the setback reached it
	if t.awaiting then
		local a = t.awaiting
		local ping = Util.ping(player)
		local free = math.max(0, now - a.at - ping)
		local rate = math.max(config.walkSpeed, humanoid.WalkSpeed) * (1 + config.tolerance)
		local away = pos - a.position
		local taken = Util.flat(away).Magnitude <= 5 + rate * free
			and away.Y <= 5 + config.climbReserve + config.climbRate * free
			and -away.Y <= 5 + Workspace.Gravity * free * free / 2
		if now >= a.earliest and taken then
			a.seen += 1
			if a.seen >= 2 then
				t.awaiting = nil
				self:resume(t, now, pos, a.position, config.burst / 4 + rate * ping * config.pingShare)
			end
		else
			a.seen = 0
			if now > a.deadline then
				self:violate(t, now, { { "refused", config.severity.refused, { tries = a.tries } } }, true)
			end
		end
		return
	end

	if not t.last then
		self:reset(t, now)
		return
	end

	local state = humanoid:GetState()
	local looseNow = self.looseStates[state] == true or humanoid.PlatformStand
	if looseNow then
		t.looseSince = t.looseSince or now
	else
		t.looseSince = nil
	end
	local loose = looseNow and now - t.looseSince <= config.looseMax
	local factor = loose and config.looseFactor or 1
	local dt = math.max(now - t.last.t, 1 / 120)
	local hitch = math.max(0, dt - 0.25) -- the server itself stalled: what could be covered meanwhile
	local d = pos - t.last.pos
	local ground = self:probe(t, pos)

	-- standing on something that moves: its movement isn't the player's
	local carried = Vector3.zero
	if ground.hit and ground.part then
		local ok, v = pcall(ground.part.GetVelocityAtPosition, ground.part, ground.position)
		if ok and Util.finiteVector(v) and v.Magnitude < config.speedLimit then
			carried = v
		end
	end
	local move = d - carried * dt
	local dh = Util.flat(move).Magnitude
	local dy = move.Y

	local violations = {}
	local ping = Util.ping(player)

	-- speed and teleports
	local base = math.max(config.walkSpeed, humanoid.WalkSpeed)
	local rate = base * (1 + config.tolerance) * factor
	local cap = rate + config.burst * factor + rate * ping * config.pingShare + rate * hitch
	local climbCap = (config.climbReserve + config.climbRate * hitch) * factor
	if dh < 0.05 then
		if not t.stallSince and Util.flat(t.last.vel).Magnitude >= config.stallSpeed then
			t.stallSince = t.last.t
		end
	elseif t.stallSince then
		-- updates resumed after a stall: the time lost may be made up
		local lost = math.min(config.maxStall, now - t.stallSince)
		cap += lost * base
		t.budgetH = math.min(t.budgetH, cap) + lost * base
		climbCap += lost * config.stallClimb
		t.budgetV += lost * config.stallClimb
		t.stallSince = nil
	end
	t.budgetH = math.min(cap, t.budgetH + rate * dt)
	if dh > t.budgetH + 0.01 then
		local over = dh - t.budgetH
		local teleport = over > config.teleportStuds
		table.insert(violations, {
			teleport and "teleport" or "speed",
			teleport and config.severity.teleport or math.min(30, config.severity.speed + over / 5),
			{ studs = Util.round(dh), over = Util.round(over), seconds = Util.round(dt, 2), ping = Util.round(ping, 2) },
		})
		t.budgetH = 0
	else
		t.budgetH -= dh
	end

	-- rising
	t.budgetV = math.min(climbCap, t.budgetV + config.climbRate * factor * dt)
	if dy > 0 then
		if dy > t.budgetV + 0.01 then
			local over = dy - t.budgetV
			local teleport = over > config.teleportStuds
			table.insert(violations, {
				teleport and "teleport" or "climb",
				teleport and config.severity.teleport or config.severity.climb,
				{ studs = Util.round(dy), over = Util.round(over) },
			})
			t.budgetV = 0
		else
			t.budgetV -= dy
		end
	end

	-- in the air
	local standing = self:standing(t)
	local swimming = state == Enum.HumanoidStateType.Swimming and self:inWater(pos)
	local climbing = state == Enum.HumanoidStateType.Climbing and self:nearClimbable(t, pos)
	if ground.hit or swimming or climbing then
		t.air = nil
		t.groundY = ground.hit and ground.y or (pos.Y - standing)
	else
		if not t.air then
			-- (the path starts at the last check on the ground: the take-off is between it and this one)
			t.air = { since = now, from = t.groundY or (pos.Y - standing), apex = pos.Y, path = { t.last.pos } }
		end
		local air = t.air
		if #air.path < MAX_PATH then
			table.insert(air.path, pos)
		end
		air.apex = math.max(air.apex, pos.Y)
		local rise = air.apex - standing - air.from
		local allowed = (self:jumpHeight(humanoid) + config.jumpTolerance) * factor
		if not air.flaggedJump and rise > allowed then
			-- pushed off something on the way up (a crate, a trench's edge) between two checks: measured from there
			local support = self:pathSupport(t, air.path, standing)
			if support and support > air.from then
				air.from = support
				rise = air.apex - standing - support
			end
			if rise > allowed then
				air.flaggedJump = true
				table.insert(violations, { "highJump", config.severity.highJump, { rise = Util.round(rise), allowed = Util.round(allowed) } })
			end
		end
		local vy = self:verticalSpeed(t, now, pos.Y)
		if now - air.since > config.airTime * (loose and 2 or 1) and vy > config.fallingSpeed then
			if not air.flyFlagged or now - air.flyFlagged > 1 then
				air.flyFlagged = now
				table.insert(violations, { "fly", config.severity.fly, { seconds = Util.round(now - air.since), vy = Util.round(vy) } })
			end
		end
	end

	-- through walls
	if config.noclip then
		local v = self:wallCheck(t, now, pos, loose)
		if v then
			table.insert(violations, v)
		end
	end

	-- spinning, flinging
	if not loose then
		if spin.Magnitude > config.spin then
			t.spins += 1
			if t.spins >= config.spinChecks then
				table.insert(violations, { "spin", config.severity.spin, { radians = Util.round(spin.Magnitude) } })
			end
		else
			t.spins = 0
		end
	end
	local limit = config.speedLimit * (loose and 2 or 1)
	if Util.flat(vel).Magnitude > limit or vel.Y > limit then
		table.insert(violations, { "fling", config.severity.fling, { velocity = Util.round(vel.Magnitude) } })
	end

	-- the body in one piece
	if config.bodyReach and not loose then
		local head = character:FindFirstChild("Head")
		if head and head:IsA("BasePart") and (head.Position - pos).Magnitude > config.bodyReach then
			table.insert(violations, { "detached", config.severity.detached, { studs = Util.round((head.Position - pos).Magnitude) } })
		end
	end

	if #violations > 0 then
		self:violate(t, now, violations, false)
		return
	end
	if not t.insideSince and now >= (t.holdAnchorUntil or 0) then
		t.anchor = root.CFrame
		if ground.hit then
			t.groundAnchor = root.CFrame
		end
	end
	t.last = { pos = pos, t = now, vel = vel }
	Util.push(t.history, { t = now, y = pos.Y })
end

-- flags each violation, and puts the player back (unless the game trusts them, or nothing moved them)
function Movement:violate(t, now: number, violations, broken: boolean)
	local vigil = self.vigil
	local airborne, moved = false, false
	for _, v in ipairs(violations) do
		vigil:flag(t.player, v[1], v[2], v[3])
		if v[1] == "fly" or v[1] == "highJump" or v[1] == "climb" then
			airborne = true
		end
		if v[1] ~= "detached" then
			moved = true
		end
	end
	if not moved or not vigil.config.enforce.setback or vigil.enforcer:trusted(t.player) or not t.player.Parent then
		if t.root then
			t.last = { pos = t.root.Position, t = now, vel = t.root.AssemblyLinearVelocity }
			t.clear = t.root.Position
			t.insideSince = nil
			t.air = nil
			t.budgetH = math.max(t.budgetH, 0)
		end
		return
	end
	local target = (airborne or broken) and (t.groundAnchor or t.anchor) or (t.anchor or t.groundAnchor)
	self:setback(t, target, now)
end

function Movement:setback(t, target: CFrame?, now: number)
	if not target or not t.root then
		return
	end
	local ping = Util.ping(t.player)
	t.ownMove = { at = os.clock(), position = target.Position }
	pcall(function()
		t.root.CFrame = target -- the root carries everything welded to it (the anchors are the root's own CFrames)
		t.root.AssemblyLinearVelocity = Vector3.zero
		t.root.AssemblyAngularVelocity = Vector3.zero
	end)
	local tries = (t.awaiting and t.awaiting.tries or 0) + 1
	t.awaiting = {
		position = target.Position,
		at = now,
		earliest = now + 2 * ping + 0.1,
		deadline = now + self.config.setbackWait + 2 * ping + 0.1,
		tries = tries,
		seen = 0,
	}
	t.last = { pos = target.Position, t = now, vel = Vector3.zero }
	t.clear = target.Position
	t.insideSince = nil
	t.budgetH = 0
	t.budgetV = self.config.climbReserve
	t.air = nil
	t.stallSince = nil
	t.spins = 0
	self.vigil:emit("action", t.player, "setback", { to = target.Position, tries = tries })
end

-- for the game: a grace period in which this player's movement isn't judged (e.g. a client-driven cutscene)
function Movement:authorize(player: Player, seconds: number)
	local t = self.trackers[player]
	if t then
		t.grace = math.max(t.grace, os.clock() + seconds)
		t.awaiting = nil
		t.last = nil
	end
end

-- where a player's checks stand (for staff tools and tests)
function Movement:state(player: Player)
	local t = self.trackers[player]
	if not t then
		return nil
	end
	return {
		budget = t.budgetH,
		climb = t.budgetV,
		airborne = t.air ~= nil,
		awaiting = t.awaiting ~= nil,
		graceLeft = math.max(0, t.grace - os.clock()),
		inside = t.insideSince ~= nil,
	}
end

return Movement
