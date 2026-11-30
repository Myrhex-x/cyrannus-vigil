--[[
	Vigil > Detectors > Props

	Roblox hands the physics of loose (unanchored) parts to nearby clients, and a client that owns a part can move
	it anywhere at any speed: cheats grab props and throw them at people, or carry them through walls. This keeps
	the server as the owner of every loose part in the world that isn't attached to a character (characters, what
	they carry and what is welded to them stay with their players, as Roblox needs), taking new ones as they
	appear and sweeping every Config.props.every seconds for parts unanchored later.

	Left to Roblox: anything with a Seat or VehicleSeat in it (a driver must own the vehicle they drive), parts on
	automatic ownership only (a part the game gives a player itself, SetNetworkOwner(player), keeps that owner),
	and anything with the attribute VigilClientOwned on it or a model above it.
]]

local Workspace = game:GetService("Workspace")

local Props = {}
Props.__index = Props

function Props.new(vigil)
	local self = setmetatable({}, Props)
	self.vigil = vigil
	self.config = vigil.config.props
	self.count = 0
	self.skip = setmetatable({}, { __mode = "k" }) -- assembly roots left alone
	return self
end

local function inCharacter(root: BasePart): boolean
	local node: Instance? = root
	while node and node ~= Workspace do
		if node:IsA("Model") and node:FindFirstChildOfClass("Humanoid") then
			return true -- a player's character or an NPC: left to Roblox
		end
		node = node.Parent
	end
	return false
end

local function markedClient(part: BasePart): boolean
	local node: Instance? = part
	while node and node ~= Workspace do
		if node:GetAttribute("VigilClientOwned") then
			return true
		end
		node = node.Parent
	end
	return false
end

-- may Vigil take this assembly (by its root part)?
function Props:eligible(root: BasePart): boolean
	if self.skip[root] ~= nil then
		return not self.skip[root]
	end
	local leave = inCharacter(root) or markedClient(root)
	if not leave then
		for _, p in ipairs(root:GetConnectedParts(true)) do
			if p:IsA("Seat") or p:IsA("VehicleSeat") or inCharacter(p) or markedClient(p) then
				leave = true
				break
			end
		end
	end
	self.skip[root] = leave
	return not leave
end

function Props:claim(part: Instance)
	if not part:IsA("BasePart") or part.Anchored or not part:IsDescendantOf(Workspace) then
		return
	end
	local root = part:GetRootPart() or part
	if root.Anchored or not self:eligible(root) then
		return
	end
	local ok, can = pcall(root.CanSetNetworkOwnership, root)
	if not ok or not can then
		return
	end
	local okAuto, auto = pcall(root.GetNetworkOwnershipAuto, root)
	if okAuto and auto then
		if pcall(root.SetNetworkOwner, root, nil) then
			self.count += 1
		end
	end
end

function Props:sweep()
	local n = 0
	for _, d in ipairs(Workspace:GetDescendants()) do
		if d:IsA("BasePart") and not d.Anchored then
			self:claim(d)
			n += 1
			if n % 2000 == 0 then
				task.wait()
			end
		end
	end
end

function Props:start()
	if not self.config.enabled then
		return
	end
	table.insert(self.vigil.connections, Workspace.DescendantAdded:Connect(function(d)
		if d:IsA("BasePart") and not d.Anchored then
			task.delay(0.5, function() -- once it's put together (welds, seats)
				if self.vigil.running then
					self:claim(d)
				end
			end)
		end
	end))
	task.spawn(function()
		while self.vigil.running do
			self:sweep()
			task.wait(self.config.every)
		end
	end)
end

return Props
