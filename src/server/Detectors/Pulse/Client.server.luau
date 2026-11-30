--[[
	Vigil > Pulse > Client

	Runs on every client (a Script with RunContext Client: Vigil copies it next to its remote in
	ReplicatedStorage when it starts). It answers the server's challenge with a few values the server can't see:
	the Humanoid's WalkSpeed, JumpPower, JumpHeight and HipHeight, and the gravity, as this client has them.
]]

local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")

local remote = script.Parent
if not remote:IsA("RemoteEvent") then
	return -- the template inside Vigil, not the copy that runs
end

local player = Players.LocalPlayer

remote.OnClientEvent:Connect(function(nonce)
	if type(nonce) ~= "string" then
		return
	end
	local report = { gravity = Workspace.Gravity }
	local character = player.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	if humanoid then
		report.walkSpeed = humanoid.WalkSpeed
		report.jumpPower = humanoid.JumpPower
		report.jumpHeight = humanoid.JumpHeight
		report.hipHeight = humanoid.HipHeight
	end
	remote:FireServer(nonce, report)
end)
