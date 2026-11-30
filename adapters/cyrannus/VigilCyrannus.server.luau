--[[
	VigilCyrannus (server): starts Vigil, the anti-cheat (ServerScriptService > Security > Vigil), with what
	Cyrannus needs. An example of an adapter: everything game-specific lives here, Vigil itself is untouched.

	movement   the gun kit's run is 20 studs a second (AdvancedOTS LocomotionConfig RunSpeed); the dodge (24 for
	           0.4 s) and the dive (32 for 0.34 s) fit inside the burst
	trusted    senior staff and the owner (Admin > Staff > Core.levelOf at SENIOR or above): logged, never
	           acted on. Read once when they join (Core can wait on Roblox), so Vigil never waits for it.
	exempt     down (Caido) or cuffed (Algemado): others move them; the server's own moves (teleports, transit,
	           sleep, the menu) are seen by Vigil itself
	removals   kicks only, at the start (the owner, 30 November 2026): the third kick in a day is not a ban
	           (ban.repeat_.enabled = false; kicks are still counted). Firing a decoy remote still bans.
	staff      alerts, kicks and bans go to #anticheat-logs on the Archive server (Admin > GameLogs channel
	           "anticheat") and alerts, as a toast, to every moderator in the server. A kick Studio didn't
	           make is written too, marked as such (GameLogs prints in Studio, so nothing reaches Discord)
	combat     who killed someone: GameLogs.lastHit (the gun kit's culprit), else the creator tag; the longest
	           gun (the sniper) reaches 1900 studs
	pulse      the client's WalkSpeed tops out at the run (20) and the cover and crouch speeds below it
	query      staff tools reach the running Vigil through Security > VigilQuery (a BindableFunction, server
	           only): ("status", player), ("relevel", player), ("exempt", player, detector, seconds),
	           ("authorize", player, seconds), ("unban", userId)
]]

local Players = game:GetService("Players")
local ServerScriptService = game:GetService("ServerScriptService")

local Vigil = require(script.Parent:WaitForChild("Vigil"))
local Enforcer = require(script.Parent.Vigil:WaitForChild("Enforcer")) -- for its plain reasons ("passing through walls")
local Admin = ServerScriptService:WaitForChild("Admin")
local GameLogs = require(Admin:WaitForChild("GameLogs"))
local Staff = Admin:WaitForChild("Staff")
local Core = require(Staff:WaitForChild("Core"))
local StaffConfig = require(Staff:WaitForChild("Config"))
local Kit = require(ServerScriptService:WaitForChild("Gameplay"):WaitForChild("CityKit"))

-- staff levels, read once a player joins (Core.levelOf can wait on Roblox's group service)
local levels = {} -- [Player] = level
local function readLevel(player: Player)
	local ok, level = pcall(Core.levelOf, player)
	if ok and type(level) == "number" and player.Parent then
		levels[player] = level
	end
end
Players.PlayerAdded:Connect(function(player)
	task.spawn(readLevel, player)
end)
for _, player in ipairs(Players:GetPlayers()) do
	task.spawn(readLevel, player)
end
Players.PlayerRemoving:Connect(function(player)
	levels[player] = nil
end)

local function staffInServer(): { Player }
	local list = {}
	for _, player in ipairs(Players:GetPlayers()) do
		if (levels[player] or 0) >= StaffConfig.MODERATOR then
			table.insert(list, player)
		end
	end
	return list
end

local function stance(character: Model, name: string): boolean
	local saude = character:FindFirstChild("Saude")
	local stances = saude and saude:FindFirstChild("Stances")
	local value = stances and stances:FindFirstChild(name)
	return value ~= nil and value:IsA("BoolValue") and value.Value
end

local function line(player, text)
	GameLogs.add("anticheat", ("%s %s"):format(GameLogs.who(player), text))
end

Vigil.start({
	ban = {
		repeat_ = { enabled = false }, -- kicks only at the start; decoys still ban
	},
	trusted = function(player)
		return (levels[player] or 0) >= StaffConfig.SENIOR
	end,
	movement = {
		walkSpeed = 20,
		exempt = function(_player, character)
			if stance(character, "Caido") then
				return "down"
			end
			if stance(character, "Algemado") then
				return "cuffed"
			end
			return nil
		end,
	},
	combat = {
		maxRange = 2000,
		killerOf = function(humanoid)
			local hit = GameLogs.lastHit(humanoid)
			if hit and hit.by and os.clock() - hit.at < 10 then
				return hit.by
			end
			return nil
		end,
	},
	pulse = {
		maxWalkSpeed = 26,
	},
	hooks = {
		alert = function(player, summary)
			line(player, "to watch: " .. (summary:match(": (.*)$") or summary))
			for _, member in ipairs(staffInServer()) do
				Kit.tell(member, ("Anti-cheat: %s is doing what fair play can't (%s)."):format(player.DisplayName, summary:match(": (.*)$") or summary), "info")
			end
		end,
		action = function(player, action, info)
			info = info or {}
			local done = info.enforced ~= false
			if action == "kick" then
				line(player, ("%s for %s: %s"):format(done and "kicked" or "would have been kicked (Studio)", Enforcer.label(info.detector or "?"), tostring(info.summary)))
			elseif action == "ban" then
				local seconds = info.seconds or 0
				local length = seconds < 0 and "for good" or ("for %d h"):format(seconds // 3600)
				line(player, ("%s %s: %s"):format(done and "banned" or "would have been banned (Studio)", length, tostring(info.private)))
			end
		end,
	},
})

-- staff tools (and tests) reach the running Vigil here; ServerScriptService never reaches a client
local query = script.Parent:FindFirstChild("VigilQuery") or Instance.new("BindableFunction")
query.Name = "VigilQuery"
query.OnInvoke = function(action, ...)
	local args = { ... }
	if action == "status" then
		return Vigil.status(args[1])
	elseif action == "relevel" then
		readLevel(args[1])
		return levels[args[1]]
	elseif action == "exempt" then
		Vigil.exempt(args[1], args[2], args[3])
		return true
	elseif action == "authorize" then
		Vigil.authorize(args[1], args[2])
		return true
	elseif action == "unban" then
		Vigil.unban(args[1])
		return true
	end
	return nil
end
query.Parent = script.Parent
