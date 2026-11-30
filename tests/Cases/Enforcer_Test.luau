-- Tests for Vigil > Enforcer: what a score or a decoy leads to.
-- Covers trusted players, decoy bans, kicks at the threshold, the repeat-kick ban ladder, staff alerts,
-- Studio's log-only mode and turning away banned players on join. No real bans: the ban API is stubbed.
return function(t)
	local Helpers = require(script.Parent.Parent.Helpers)
	local expect = t.expect

	-- a vigil with the real ledger and enforcer, enforcing in Studio, records in memory, the ban API stubbed
	local function setup(overrides)
		local base = { enforceInStudio = true, ban = { dataStore = false } }
		for k, v in pairs(overrides or {}) do
			base[k] = v
		end
		local vigil = Helpers.fakeVigil(base, { ledger = true, enforcer = true })
		local bans = {}
		vigil.enforcer.banAsync = function(args)
			table.insert(bans, args)
		end
		vigil.enforcer.unbanAsync = function() end
		return vigil, bans
	end

	-- A trusted player is never kicked, whatever the score.
	t.test("trusted players are never acted on", function()
		local vigil = setup({ trusted = function()
			return true
		end })
		local player = Helpers.fakePlayer()
		vigil:flag(player, "teleport", 500)
		expect.equal(#player.kicks, 0)
	end)

	-- Firing a decoy bans for good and removes the player at once.
	t.test("a decoy earns a permanent ban", function()
		local vigil, bans = setup()
		local player = Helpers.fakePlayer()
		vigil:flag(player, "honeypot", 1000, { remote = "AdminRemotes.GiveCurrency" })
		expect.equal(#player.kicks, 1)
		task.wait() -- the ban call runs in its own thread
		expect.equal(#bans, 1)
		expect.equal(bans[1].Duration, -1)
		expect.equal(bans[1].UserIds[1], player.UserId)
	end)

	-- Below the kick score nothing happens; reaching it removes the player.
	t.test("a kick at the kick score, not before", function()
		local vigil = setup()
		local player = Helpers.fakePlayer()
		vigil:flag(player, "speed", 60)
		expect.equal(#player.kicks, 0)
		vigil:flag(player, "speed", 45)
		expect.equal(#player.kicks, 1)
		expect.truthy(player.kicks[1]:find("moving too fast", 1, true))
	end)

	-- Once acted on, further flags change nothing.
	t.test("no second action after a kick", function()
		local vigil = setup()
		local player = Helpers.fakePlayer()
		vigil:flag(player, "teleport", 150)
		player.Parent = game:GetService("Players") -- as if still here
		vigil:flag(player, "teleport", 150)
		expect.equal(#player.kicks, 1)
	end)

	-- The third kick inside the window is a one-day ban instead.
	t.test("the third kick in a day is a ban", function()
		local vigil, bans = setup()
		local player = Helpers.fakePlayer()
		vigil.enforcer.joined[player.UserId] = { kicks = { os.time() - 3600, os.time() - 60 } }
		vigil:flag(player, "noclip", 150)
		task.wait()
		expect.equal(#bans, 1)
		expect.equal(bans[1].Duration, 86400)
	end)

	-- With the ban ladder off (a game starting out), a third kick is still only a kick.
	t.test("kicks only when the ladder is off", function()
		local vigil, bans = setup({ ban = { dataStore = false, repeat_ = { enabled = false } } })
		local player = Helpers.fakePlayer()
		vigil.enforcer.joined[player.UserId] = { kicks = { os.time() - 3600, os.time() - 60 } }
		vigil:flag(player, "noclip", 150)
		task.wait()
		expect.equal(#bans, 0)
		expect.equal(#player.kicks, 1)
	end)

	-- With the ladder off, a decoy still bans.
	t.test("decoys still ban when the ladder is off", function()
		local vigil, bans = setup({ ban = { dataStore = false, repeat_ = { enabled = false } } })
		local player = Helpers.fakePlayer()
		vigil:flag(player, "honeypot", 1000, { remote = "AdminRemotes.Ban" })
		task.wait()
		expect.equal(#bans, 1)
	end)

	-- A kick that isn't carried out (Studio) still tells the game, marked as not done.
	t.test("Studio tells the game of a kick it didn't make", function()
		local vigil = setup({ enforceInStudio = false })
		local player = Helpers.fakePlayer()
		vigil:flag(player, "teleport", 150)
		local told
		for _, e in ipairs(vigil.emits) do
			if e.kind == "action" and e.args[2] == "kick" then
				told = e.args[3]
			end
		end
		expect.truthy(told)
		expect.equal(told.enforced, false)
	end)

	-- Old kicks outside the window don't count towards a ban.
	t.test("old kicks don't count", function()
		local vigil, bans = setup()
		local player = Helpers.fakePlayer()
		vigil.enforcer.joined[player.UserId] = { kicks = { os.time() - 200000, os.time() - 100000 } }
		vigil:flag(player, "noclip", 150)
		task.wait()
		expect.equal(#bans, 0)
		expect.equal(#player.kicks, 1)
	end)

	-- After earlier bans, the next one is longer.
	t.test("bans grow longer", function()
		local vigil, bans = setup()
		local player = Helpers.fakePlayer()
		vigil.enforcer.joined[player.UserId] = { kicks = { os.time() - 10, os.time() - 5 }, bans = 1 }
		vigil:flag(player, "fly", 150)
		task.wait()
		expect.equal(bans[1].Duration, 3 * 86400)
	end)

	-- Staff hear of a player once at the alert score, not on every flag after.
	t.test("one staff alert a minute", function()
		local vigil = setup()
		local player = Helpers.fakePlayer()
		vigil:flag(player, "speed", 45)
		vigil:flag(player, "speed", 5)
		local alerts = 0
		for _, e in ipairs(vigil.emits) do
			if e.kind == "alert" then
				alerts += 1
			end
		end
		expect.equal(alerts, 1)
	end)

	-- In Studio without enforceInStudio: logged, not kicked, and the score starts again.
	t.test("Studio only logs", function()
		local vigil = setup({ enforceInStudio = false })
		local player = Helpers.fakePlayer()
		vigil:flag(player, "teleport", 150)
		expect.equal(#player.kicks, 0)
		expect.near(vigil.ledger:score(player), 0, 0.5)
	end)

	-- A player whose record holds a running ban is turned away when they join.
	t.test("a banned player is turned away on join", function()
		local vigil = setup()
		local player = Helpers.fakePlayer()
		vigil.enforcer.memory[player.UserId] = { ban = { till = os.time() + 3600, reason = "flying" } }
		vigil.enforcer:checkJoin(player)
		expect.equal(#player.kicks, 1)
	end)

	-- A ban that has run out doesn't turn anyone away.
	t.test("an expired ban lets them in", function()
		local vigil = setup()
		local player = Helpers.fakePlayer()
		vigil.enforcer.memory[player.UserId] = { ban = { till = os.time() - 1, reason = "flying" } }
		vigil.enforcer:checkJoin(player)
		expect.equal(#player.kicks, 0)
	end)

	-- Detector names read as plain reasons.
	t.test("labels", function()
		local Enforcer = Helpers.require("Enforcer")
		expect.equal(Enforcer.label("noclip"), "passing through walls")
		expect.equal(Enforcer.label("prompt.reach"), "interacting from too far or too fast")
		expect.equal(Enforcer.label("unknown.thing"), "unknown.thing")
	end)
end
