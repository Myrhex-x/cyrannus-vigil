-- Tests for Vigil's remote, prompt and combat watchers, with stand-in players and parts on a test floor.
-- Covers malformed and oversized remote calls, floods, decoy folders, prompts (reach, hold, disabled, the
-- client-shown kind), clicks, and hits (range, walls, windows, forged positions, rate).
return function(t)
	local Helpers = require(script.Parent.Parent.Helpers)
	local expect = t.expect
	local ReplicatedStorage = game:GetService("ReplicatedStorage")

	---------------------------------------------------------------------------------------------- remotes

	local function remotes(overrides)
		local vigil = Helpers.fakeVigil(overrides)
		local Remotes = Helpers.require("Remotes")
		local r = Remotes.new(vigil)
		local remote = Instance.new("RemoteEvent")
		remote.Name = "TestRemote"
		local limit = vigil.config.remotes.perRemote
		return vigil, r, remote, limit
	end

	-- A NaN number in a call is flagged as nonfinite.
	t.test("remote: NaN arguments are flagged", function()
		local vigil, r, remote, limit = remotes()
		r:observe(Helpers.fakePlayer() :: any, remote, "TestRemote", limit, 1, 0 / 0)
		expect.equal(vigil:count("nonfinite"), 1)
	end)

	-- More arguments than anyone sends is malformed.
	t.test("remote: too many arguments", function()
		local vigil, r, remote, limit = remotes()
		local args = table.create(40, 1)
		r:observe(Helpers.fakePlayer() :: any, remote, "TestRemote", limit, table.unpack(args))
		expect.equal(vigil:count("malformed"), 1)
	end)

	-- A string bigger than the limit is oversize.
	t.test("remote: oversize strings", function()
		local vigil, r, remote, limit = remotes({ remotes = { maxString = 100 } })
		r:observe(Helpers.fakePlayer() :: any, remote, "TestRemote", limit, string.rep("x", 101))
		expect.equal(vigil:count("oversize"), 1)
	end)

	-- A table nested deeper than the limit is oversize.
	t.test("remote: deep tables", function()
		local vigil, r, remote, limit = remotes({ remotes = { maxDepth = 3 } })
		r:observe(Helpers.fakePlayer() :: any, remote, "TestRemote", limit, { { { { {} } } } })
		expect.equal(vigil:count("oversize"), 1)
	end)

	-- Ordinary calls are never flagged.
	t.test("remote: ordinary calls pass", function()
		local vigil, r, remote, limit = remotes()
		local player = Helpers.fakePlayer()
		for _ = 1, 50 do
			r:observe(player :: any, remote, "TestRemote", limit, "hello", 3, Vector3.new(1, 2, 3), { a = 1 })
		end
		expect.equal(#vigil.flags, 0)
	end)

	-- Many bad calls in one moment make one flag, not one each.
	t.test("remote: bad calls are added up", function()
		local vigil, r, remote, limit = remotes()
		local player = Helpers.fakePlayer()
		for _ = 1, 200 do
			r:observe(player :: any, remote, "TestRemote", limit, 0 / 0)
		end
		expect.equal(vigil:count("nonfinite"), 1)
	end)

	-- Staying over a remote's limit is a flood.
	t.test("remote: floods", function()
		local vigil, r, remote = remotes({ remotes = { floodSeconds = 0 } })
		local player = Helpers.fakePlayer()
		local limit = { rate = 5, burst = 5 }
		for _ = 1, 20 do
			r:observe(player :: any, remote, "TestRemote", limit)
		end
		expect.truthy(vigil:count("flood") >= 1)
	end)

	-- A folder the game made itself under the decoy name is left alone.
	t.test("decoys never take the game's own folder", function()
		local vigil, r = remotes({ honeypots = { folder = "VigilTestRealRemotes" } })
		local folder = Instance.new("Folder")
		folder.Name = "VigilTestRealRemotes"
		local real = Instance.new("RemoteEvent")
		real.Name = "Kick"
		real.Parent = folder
		folder.Parent = ReplicatedStorage
		r:plantDecoys()
		local ok = r.decoys[real] == nil and #folder:GetChildren() == 1
		folder:Destroy()
		expect.truthy(ok)
		expect.truthy(#vigil.logs >= 1)
	end)

	-- Decoys are planted in a folder Vigil marks as its own.
	t.test("decoys are planted and marked", function()
		local _, r = remotes({ honeypots = { folder = "VigilTestDecoys" } })
		r:plantDecoys()
		local folder = ReplicatedStorage:FindFirstChild("VigilTestDecoys")
		local ok = folder ~= nil and folder:GetAttribute("VigilDecoys") == true and folder:FindFirstChild("GiveCurrency") ~= nil
		if folder then
			folder:Destroy()
		end
		expect.truthy(ok)
	end)

	---------------------------------------------------------------------------------------------- prompts

	local function prompts(overrides)
		local vigil = Helpers.fakeVigil(overrides)
		local Prompts = Helpers.require("Prompts")
		local box = Helpers.sandbox()
		local model = Helpers.rig(box, box.origin)
		local player = Helpers.fakePlayer(model)
		local p = Prompts.new(vigil)
		local part = box.wall("Station", CFrame.new(box.origin + Vector3.new(0, 3, 0)), Vector3.new(2, 2, 2))
		local prompt = Instance.new("ProximityPrompt")
		prompt.MaxActivationDistance = 10
		prompt.RequiresLineOfSight = false
		prompt.HoldDuration = 0
		prompt.Parent = part
		p:track(prompt)
		return vigil, p, player, prompt, part, box
	end

	-- A trigger within reach of an enabled prompt passes.
	t.test("prompt: in reach passes", function()
		local vigil, p, player, prompt, part, box = prompts()
		part.CFrame = CFrame.new(box.origin + Vector3.new(6, 3, 0))
		local ok = p:judge(player :: any, prompt)
		box.cleanup()
		expect.truthy(ok)
		expect.equal(#vigil.flags, 0)
	end)

	-- A trigger from far beyond reach is refused and flagged.
	t.test("prompt: out of reach is refused", function()
		local vigil, p, player, prompt, part, box = prompts()
		part.CFrame = CFrame.new(box.origin + Vector3.new(60, 3, 0))
		local ok = p:judge(player :: any, prompt)
		box.cleanup()
		expect.falsy(ok)
		expect.equal(vigil:count("prompt.reach"), 1)
	end)

	-- A hold prompt triggered without the hold is refused.
	t.test("prompt: no hold is refused", function()
		local vigil, p, player, prompt, part, box = prompts()
		part.CFrame = CFrame.new(box.origin + Vector3.new(4, 3, 0))
		prompt.HoldDuration = 2
		local ok = p:judge(player :: any, prompt)
		box.cleanup()
		expect.falsy(ok)
		expect.equal(vigil:count("prompt.instant"), 1)
	end)

	-- A hold that lasted the HoldDuration passes.
	t.test("prompt: a full hold passes", function()
		local vigil, p, player, prompt, part, box = prompts()
		part.CFrame = CFrame.new(box.origin + Vector3.new(4, 3, 0))
		prompt.HoldDuration = 2
		p.holds[player] = setmetatable({ [prompt] = os.clock() - 2.05 }, { __mode = "k" })
		local ok = p:judge(player :: any, prompt)
		box.cleanup()
		expect.truthy(ok)
		expect.equal(#vigil.flags, 0)
	end)

	-- A prompt the server enabled and then disabled can't be triggered.
	t.test("prompt: a disabled prompt is refused", function()
		local vigil, p, player, prompt, part, box = prompts()
		part.CFrame = CFrame.new(box.origin + Vector3.new(4, 3, 0))
		prompt.Enabled = false
		local ok = p:judge(player :: any, prompt)
		box.cleanup()
		expect.falsy(ok)
		expect.equal(vigil:count("prompt.disabled"), 1)
	end)

	-- A prompt the server never enables (the game shows it from some clients) is not "disabled".
	t.test("prompt: a client-shown prompt passes", function()
		local vigil = Helpers.fakeVigil()
		local p = Helpers.require("Prompts").new(vigil)
		local box = Helpers.sandbox()
		local model = Helpers.rig(box, box.origin)
		local player = Helpers.fakePlayer(model)
		local part = box.wall("Desk", CFrame.new(box.origin + Vector3.new(4, 3, 0)), Vector3.new(2, 2, 2))
		local prompt = Instance.new("ProximityPrompt")
		prompt.Enabled = false
		prompt.HoldDuration = 0
		prompt.RequiresLineOfSight = false
		prompt.Parent = part
		p:track(prompt)
		local ok = p:judge(player :: any, prompt)
		box.cleanup()
		expect.truthy(ok)
		expect.equal(vigil:count("prompt.disabled"), 0)
	end)

	-- A trusted player's bad trigger is flagged but not refused.
	t.test("prompt: trusted players aren't refused", function()
		local vigil, p, player, prompt, part, box = prompts()
		vigil.enforcer.trusted = function()
			return true
		end
		part.CFrame = CFrame.new(box.origin + Vector3.new(60, 3, 0))
		local ok = p:judge(player :: any, prompt)
		box.cleanup()
		expect.truthy(ok)
		expect.equal(vigil:count("prompt.reach"), 1)
	end)

	-- A click from beyond a ClickDetector's reach is refused.
	t.test("click: out of reach is refused", function()
		local vigil = Helpers.fakeVigil()
		local p = Helpers.require("Prompts").new(vigil)
		local box = Helpers.sandbox()
		local model = Helpers.rig(box, box.origin)
		local player = Helpers.fakePlayer(model)
		local part = box.wall("Lamp", CFrame.new(box.origin + Vector3.new(80, 3, 0)), Vector3.new(1, 1, 1))
		local cd = Instance.new("ClickDetector")
		cd.MaxActivationDistance = 32
		cd.Parent = part
		local ok = p:judgeClick(player :: any, cd)
		box.cleanup()
		expect.falsy(ok)
		expect.equal(vigil:count("click.reach"), 1)
	end)

	---------------------------------------------------------------------------------------------- combat

	local function combat(overrides)
		local vigil = Helpers.fakeVigil(overrides)
		local c = Helpers.require("Combat").new(vigil)
		local box = Helpers.sandbox()
		local shooter = Helpers.rig(box, box.origin)
		local target, targetRoot, targetHumanoid = Helpers.rig(box, box.origin + Vector3.new(40, 0, 0))
		local player = Helpers.fakePlayer(shooter)
		return vigil, c, player, targetHumanoid, targetRoot, box
	end

	-- A clean hit across open ground isn't flagged.
	t.test("hit: a clean hit passes", function()
		local vigil, c, player, humanoid, root, box = combat()
		c:observeHit(player :: any, humanoid, "Rifle", root.Position)
		box.cleanup()
		expect.equal(#vigil.flags, 0)
	end)

	-- A hit through a thick wall is a wallbang.
	t.test("hit: through a wall", function()
		local vigil, c, player, humanoid, root, box = combat()
		box.wall("Wall", CFrame.new(box.origin + Vector3.new(20, 5, 0)), Vector3.new(3, 12, 30))
		c:observeHit(player :: any, humanoid, "Rifle", root.Position)
		box.cleanup()
		expect.equal(vigil:count("combat.wallbang"), 1)
	end)

	-- Glass doesn't count as a wall.
	t.test("hit: through glass passes", function()
		local vigil, c, player, humanoid, root, box = combat()
		box.wall("Window", CFrame.new(box.origin + Vector3.new(20, 5, 0)), Vector3.new(3, 12, 30), { Material = Enum.Material.Glass })
		c:observeHit(player :: any, humanoid, "Rifle", root.Position)
		box.cleanup()
		expect.equal(vigil:count("combat.wallbang"), 0)
	end)

	-- A melee weapon's reach is its own range.
	t.test("hit: beyond a weapon's range", function()
		local vigil, c, player, humanoid, root, box = combat()
		c:observeHit(player :: any, humanoid, "Knife", root.Position, { maxRange = 8 })
		box.cleanup()
		expect.equal(vigil:count("combat.range"), 1)
	end)

	-- A hit placed far from where the victim stands is forged.
	t.test("hit: a forged position", function()
		local vigil, c, player, humanoid, root, box = combat()
		c:observeHit(player :: any, humanoid, "Rifle", root.Position + Vector3.new(0, 0, 60))
		box.cleanup()
		expect.equal(vigil:count("combat.ghost"), 1)
	end)

	-- Far more hits a second than any weapon fires is flagged.
	t.test("hit: too many a second", function()
		local vigil, c, player, humanoid, root, box = combat({ combat = { maxHitsPerSecond = 5 } })
		for _ = 1, 20 do
			c:observeHit(player :: any, humanoid, "Rifle", root.Position)
		end
		box.cleanup()
		expect.truthy(vigil:count("combat.hitRate") >= 1)
	end)
end
