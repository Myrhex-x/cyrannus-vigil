--[[
	Test helpers for Vigil's unit tests (ServerStorage > UnitTest > Helpers in Studio).

	- vigilModule(): Vigil's ModuleScript, wherever it was installed under ServerScriptService
	- fakeVigil(overrides): the object every detector is built with, with a merged config and a recorder of
	  flags, emits and logs instead of the real ledger and enforcer (unless asked for)
	- fakePlayer(character?): a table that stands in for a Player (Name, UserId, Parent, Character, Kick)
	- sandbox(): a folder far from the map with a 200x200 floor whose top is at Y = 5000; cleanup() removes it
	- rig(sandbox, position): a minimal R15 character (root, head, Humanoid with HipHeight 2) standing at position
]]

local ServerScriptService = game:GetService("ServerScriptService")
local Workspace = game:GetService("Workspace")

local Helpers = {}

function Helpers.vigilModule(): ModuleScript
	local found = ServerScriptService:FindFirstChild("Vigil", true)
	assert(found and found:IsA("ModuleScript"), "Vigil isn't installed under ServerScriptService")
	return found
end

function Helpers.require(name: string)
	local root = Helpers.vigilModule()
	local node = root:FindFirstChild(name) or root.Detectors:FindFirstChild(name)
	assert(node, "no Vigil module " .. name)
	return require(node)
end

function Helpers.config(overrides)
	local Util = Helpers.require("Util")
	local Config = Helpers.require("Config")
	return Util.deepMerge(Util.copy(Config), overrides or {})
end

-- the object detectors are built with. flags/emits/logs record what they were given.
function Helpers.fakeVigil(overrides, options)
	options = options or {}
	local config = Helpers.config(overrides)
	local vigil = {
		config = config,
		running = true,
		connections = {},
		flags = {},
		emits = {},
		logs = {},
	}
	function vigil:flag(player, detector, severity, info)
		local flag = { player = player, detector = detector, severity = severity, info = info }
		table.insert(self.flags, flag)
		if self.ledger and self.realLedger then
			local f = self.ledger:add(player, detector, severity, info)
			if self.enforcer and self.realEnforcer then
				self.enforcer:onFlag(player, f)
			end
		end
		return flag
	end
	function vigil:emit(kind, ...)
		table.insert(self.emits, { kind = kind, args = { ... } })
	end
	function vigil:log(text)
		table.insert(self.logs, text)
	end
	function vigil:own(_player, connection)
		table.insert(self.connections, connection)
	end
	function vigil:count(detector)
		local n = 0
		for _, f in ipairs(self.flags) do
			if f.detector == detector then
				n += 1
			end
		end
		return n
	end
	if options.ledger then
		vigil.ledger = Helpers.require("Ledger").new(config)
		vigil.realLedger = true
	else
		vigil.ledger = {
			isExempt = function()
				return false
			end,
		}
	end
	if options.enforcer then
		vigil.enforcer = Helpers.require("Enforcer").new(vigil)
		vigil.realEnforcer = true
	else
		vigil.enforcer = {
			trusted = function()
				return false
			end,
		}
	end
	return vigil
end

local nextId = 900000000
function Helpers.fakePlayer(character: Model?)
	nextId += 1
	local player = {
		Name = "Tester" .. nextId,
		UserId = nextId,
		DisplayName = "Tester",
		Parent = game:GetService("Players"),
		Character = character,
		kicks = {},
	}
	function player:Kick(message)
		table.insert(self.kicks, message or "")
		self.Parent = nil
	end
	function player:IsA(class)
		return class == "Player" or class == "Instance"
	end
	return player
end

function Helpers.sandbox()
	local folder = Instance.new("Folder")
	folder.Name = "VigilTestSandbox"
	local floor = Instance.new("Part")
	floor.Name = "Floor"
	floor.Anchored = true
	floor.Size = Vector3.new(200, 1, 200)
	floor.CFrame = CFrame.new(5000, 4999.5, 5000)
	floor.Parent = folder
	folder.Parent = Workspace
	local box = { folder = folder, floor = floor, origin = Vector3.new(5000, 5000, 5000) }
	function box.wall(name: string, cframe: CFrame, size: Vector3, props)
		local p = Instance.new("Part")
		p.Name = name
		p.Anchored = true
		p.Size = size
		p.CFrame = cframe
		for k, v in pairs(props or {}) do
			(p :: any)[k] = v
		end
		p.Parent = folder
		return p
	end
	function box.cleanup()
		folder:Destroy()
	end
	return box
end

-- a minimal R15 body standing with its feet at `feet`
function Helpers.rig(box, feet: Vector3)
	local model = Instance.new("Model")
	model.Name = "TestRig"
	local root = Instance.new("Part")
	root.Name = "HumanoidRootPart"
	root.Size = Vector3.new(2, 2, 1)
	root.CFrame = CFrame.new(feet + Vector3.new(0, 3, 0))
	root.Parent = model
	local head = Instance.new("Part")
	head.Name = "Head"
	head.Size = Vector3.new(1, 1, 1)
	head.Massless = true
	head.CanCollide = false
	head.CFrame = root.CFrame * CFrame.new(0, 2.5, 0)
	head.Parent = model
	local weld = Instance.new("WeldConstraint")
	weld.Part0 = root
	weld.Part1 = head
	weld.Parent = root
	local humanoid = Instance.new("Humanoid")
	humanoid.RigType = Enum.HumanoidRigType.R15
	humanoid.HipHeight = 2
	humanoid.Parent = model
	model.PrimaryPart = root
	model.Parent = box.folder
	return model, root, humanoid
end

-- a Movement detector watching one rig, with its tracker ready to step (no CFrame listener: in a test every
-- CFrame set stands for where a client says it is)
function Helpers.movement(overrides, options)
	local Movement = Helpers.require("Movement")
	local vigil = Helpers.fakeVigil(overrides, options)
	local box = Helpers.sandbox()
	local model, root, humanoid = Helpers.rig(box, box.origin)
	local player = Helpers.fakePlayer(model)
	local movement = Movement.new(vigil)
	vigil.movement = movement
	movement:attach(player, model)
	local t = movement.trackers[player]
	t.root = root
	t.humanoid = humanoid
	t.grace = 0
	humanoid:ChangeState(Enum.HumanoidStateType.Running)
	local env = { vigil = vigil, box = box, model = model, root = root, humanoid = humanoid, player = player, movement = movement, t = t, now = os.clock() }
	-- puts the root at a position (as a client would) and runs one check `dt` seconds after the last
	function env.at(position: Vector3, dt: number?, velocity: Vector3?)
		root.CFrame = CFrame.new(position)
		root.AssemblyLinearVelocity = velocity or Vector3.zero
		env.now += dt or 0.1
		movement:step(t, env.now)
	end
	-- a walk from the root's position by `step` each check, `count` times
	function env.walk(step: Vector3, count: number, dt: number?)
		for _ = 1, count do
			env.at(root.Position + step, dt, step / (dt or 0.1))
		end
	end
	function env.cleanup()
		box.cleanup()
	end
	return env
end

return Helpers
