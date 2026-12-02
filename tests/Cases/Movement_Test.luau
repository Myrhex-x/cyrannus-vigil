-- Tests for Vigil > Detectors > Movement, on a test rig standing on a floor far from the map.
-- Each case moves the rig's root the way a client would report it and runs the check ten times a second.
-- Covers fair walking and sprinting, lag catch-up, speed, teleports, flying, walls (through, into, a corner,
-- a door), setbacks taken and refused, walking on after a setback (on a slow connection too) and a speed cheat
-- carrying on after one (caught again, and put back on the same spot), jumps off a crate and out of a trench,
-- super jumps, the game's own moves and exemptions.
return function(t)
	local Helpers = require(script.Parent.Parent.Helpers)
	local expect = t.expect

	local function run(overrides, fn)
		local env = Helpers.movement(overrides)
		local ok, err = pcall(fn, env)
		env.cleanup()
		if not ok then
			error(err, 0)
		end
	end

	local FEET = 3 -- the rig's root stands 3 studs above the floor

	-- Walking at 16 studs a second for three seconds is never flagged.
	t.test("walking is fair", function()
		run(nil, function(env)
			env.walk(Vector3.new(1.6, 0, 0), 30)
			expect.equal(#env.vigil.flags, 0)
		end)
	end)

	-- A sprint at the game's walkSpeed (20) is fair when the game says so.
	t.test("the game's sprint is fair", function()
		run({ movement = { walkSpeed = 20 } }, function(env)
			env.walk(Vector3.new(2, 0, 0), 40)
			expect.equal(#env.vigil.flags, 0)
		end)
	end)

	-- A dodge (24 studs a second for 0.4 s) inside a sprint fits the burst.
	t.test("a dodge fits the burst", function()
		run({ movement = { walkSpeed = 20 } }, function(env)
			env.walk(Vector3.new(2, 0, 0), 10)
			env.walk(Vector3.new(2.4, 0, 0), 4)
			env.walk(Vector3.new(2, 0, 0), 10)
			expect.equal(#env.vigil.flags, 0)
		end)
	end)

	-- Twice the walking speed is flagged as speed, and the player is put back.
	t.test("double speed is flagged and set back", function()
		run(nil, function(env)
			env.walk(Vector3.new(3.2, 0, 0), 30)
			expect.truthy(env.vigil:count("speed") >= 1)
			expect.truthy(env.t.awaiting ~= nil)
		end)
	end)

	-- A jump of 100 studs in one check is a teleport.
	t.test("a teleport", function()
		run(nil, function(env)
			env.walk(Vector3.new(1, 0, 0), 5)
			env.at(env.root.Position + Vector3.new(100, 0, 0))
			expect.equal(env.vigil:count("teleport"), 1)
		end)
	end)

	-- A frozen client (moving at walking speed, then no updates) catching up afterwards isn't flagged.
	t.test("lag catch-up is fair", function()
		run(nil, function(env)
			env.walk(Vector3.new(1.6, 0, 0), 10)
			local frozen = env.root.Position
			for _ = 1, 15 do
				env.at(frozen, 0.1, Vector3.new(16, 0, 0)) -- the server keeps the last velocity it heard
			end
			env.at(frozen + Vector3.new(24, 0, 0), 0.1, Vector3.new(16, 0, 0)) -- 1.5 s of walking, at once
			expect.equal(#env.vigil.flags, 0)
		end)
	end)

	-- Hovering above the ground without falling for two seconds is flying.
	t.test("hovering is flying", function()
		run(nil, function(env)
			local above = env.box.origin + Vector3.new(0, FEET + 6, 0)
			env.at(env.box.origin + Vector3.new(0, FEET, 0))
			for i = 1, 25 do
				env.at(above + Vector3.new(i * 0.2, 0, 0))
			end
			expect.truthy(env.vigil:count("fly") >= 1 or env.vigil:count("climb") >= 1)
		end)
	end)

	-- A fall is never flying.
	t.test("falling is not flying", function()
		run(nil, function(env)
			-- a hole in the world: start high above nothing and fall at gravity
			env.box.floor.Size = Vector3.new(4, 1, 4)
			local y = env.box.origin.Y + 400
			local x = env.box.origin.X + 60
			env.t.groundY = y - FEET
			env.at(Vector3.new(x, y, env.box.origin.Z))
			local vy = 0
			for _ = 1, 30 do
				vy -= 196.2 * 0.1
				y += vy * 0.1
				env.at(Vector3.new(x, y, env.box.origin.Z), 0.1, Vector3.new(0, vy, 0))
			end
			expect.equal(env.vigil:count("fly"), 0)
			expect.equal(env.vigil:count("fling"), 0)
		end)
	end)

	-- Stepping through a two-stud wall in one move is noclip.
	t.test("through a wall", function()
		run(nil, function(env)
			local o = env.box.origin
			env.box.wall("Wall", CFrame.new(o + Vector3.new(4, 5, 0)), Vector3.new(2, 10, 20))
			env.at(o + Vector3.new(2, FEET, 0))
			env.at(o + Vector3.new(6.5, FEET, 0))
			expect.equal(env.vigil:count("noclip"), 1)
		end)
	end)

	-- Walking slowly into a wall and staying inside it is noclip too.
	t.test("into a wall", function()
		run(nil, function(env)
			local o = env.box.origin
			env.box.wall("Wall", CFrame.new(o + Vector3.new(4, 5, 0)), Vector3.new(4, 10, 20))
			env.at(o + Vector3.new(1, FEET, 0))
			env.at(o + Vector3.new(2.8, FEET, 0))
			env.at(o + Vector3.new(3.6, FEET, 0))
			env.at(o + Vector3.new(4.2, FEET, 0))
			env.at(o + Vector3.new(4.4, FEET, 0))
			env.at(o + Vector3.new(4.4, FEET, 0))
			expect.truthy(env.vigil:count("noclip") >= 1)
		end)
	end)

	-- Cutting a corner of a wall (a laggy step past its edge) is not noclip.
	t.test("a corner is not a wall", function()
		run(nil, function(env)
			local o = env.box.origin
			-- a block whose corner points at (+x, +z): solid where x < 0 and z < 0 near the origin
			env.box.wall("Block", CFrame.new(o + Vector3.new(-5, 5, -5)), Vector3.new(10, 10, 10))
			env.at(o + Vector3.new(-2, FEET, 0.6))
			env.at(o + Vector3.new(0.6, FEET, -2))
			expect.equal(env.vigil:count("noclip"), 0)
		end)
	end)

	-- A door can be walked through (the server's copy may still be closed when a client's is open).
	t.test("doors are passable", function()
		run(nil, function(env)
			local o = env.box.origin
			env.box.wall("BlastDoor", CFrame.new(o + Vector3.new(4, 5, 0)), Vector3.new(2, 10, 20))
			env.at(o + Vector3.new(2, FEET, 0))
			env.at(o + Vector3.new(6.5, FEET, 0))
			expect.equal(env.vigil:count("noclip"), 0)
		end)
	end)

	-- "Outdoors" isn't a door: a wall under that name still counts.
	t.test("names are matched by word", function()
		run(nil, function(env)
			local o = env.box.origin
			env.box.wall("OutdoorWall", CFrame.new(o + Vector3.new(4, 5, 0)), Vector3.new(2, 10, 20))
			env.at(o + Vector3.new(2, FEET, 0))
			env.at(o + Vector3.new(6.5, FEET, 0))
			expect.equal(env.vigil:count("noclip"), 1)
		end)
	end)

	-- After a setback, positions the client sent before it got it are ignored; arriving at the spot resumes.
	t.test("a setback the client takes", function()
		run(nil, function(env)
			env.walk(Vector3.new(1, 0, 0), 5)
			env.at(env.root.Position + Vector3.new(100, 0, 0))
			local target = env.t.awaiting.position
			local flagsAfter = #env.vigil.flags
			env.at(target + Vector3.new(100, 0, 0)) -- stale: sent before the setback arrived
			for _ = 1, 6 do
				env.at(target)
			end
			expect.equal(env.t.awaiting, nil)
			expect.equal(#env.vigil.flags, flagsAfter)
		end)
	end)

	-- A client that never comes back to the setback spot is refusing.
	t.test("a setback refused", function()
		run(nil, function(env)
			env.walk(Vector3.new(1, 0, 0), 5)
			local away = env.root.Position + Vector3.new(100, 0, 0)
			env.at(away)
			for _ = 1, 15 do
				env.at(away)
			end
			expect.truthy(env.vigil:count("refused") >= 1)
		end)
	end)

	-- A player still holding a key walks on from the setback's spot as soon as it reaches them. That walk is fair:
	-- no speed, no refusal, no second setback. (Until 1.2.0 the studs walked while the setback was on its way read
	-- as one impossible step, which set the player back again, over and over.)
	t.test("walking on after a setback is fair", function()
		run({ movement = { walkSpeed = 20 } }, function(env)
			env.walk(Vector3.new(1, 0, 0), 10)
			env.at(env.root.Position + Vector3.new(60, 0, 0)) -- one illegal hop: flagged and set back
			local target = env.t.awaiting.position
			local flagsAfter = #env.vigil.flags
			-- the client walks on from the illegal spot until the setback reaches it...
			local stale = env.root.Position
			for _ = 1, 2 do
				stale += Vector3.new(1, 0, 0)
				env.at(stale, 0.1, Vector3.new(10, 0, 0))
			end
			-- ...then from the spot, at 10 studs a second
			local p = target + Vector3.new(0.5, 0, 0)
			for _ = 1, 30 do
				env.at(p, 0.1, Vector3.new(10, 0, 0))
				p += Vector3.new(1, 0, 0)
			end
			expect.equal(env.t.awaiting, nil)
			expect.equal(#env.vigil.flags, flagsAfter)
		end)
	end)

	-- The same at a run, on a slow connection (350 ms): the client is never within five studs of the spot by the
	-- time the server can tell it took it, and that is fair too.
	t.test("running on after a setback on a slow connection is fair", function()
		run({ movement = { walkSpeed = 20 } }, function(env)
			env.player.GetNetworkPing = function()
				return 0.35
			end
			env.walk(Vector3.new(2, 0, 0), 10)
			env.at(env.root.Position + Vector3.new(60, 0, 0))
			local target = env.t.awaiting.position
			local flagsAfter = #env.vigil.flags
			local stale = env.root.Position
			for _ = 1, 3 do
				stale += Vector3.new(2, 0, 0)
				env.at(stale, 0.1, Vector3.new(20, 0, 0))
			end
			local p = target + Vector3.new(1, 0, 0)
			for _ = 1, 40 do
				env.at(p, 0.1, Vector3.new(20, 0, 0))
				p += Vector3.new(2, 0, 0)
			end
			expect.equal(env.t.awaiting, nil)
			expect.equal(#env.vigil.flags, flagsAfter)
		end)
	end)

	-- A speed cheat that takes the setback and carries on (30 studs a second where a fair run is 20) is caught again
	-- within the second: the walk it is forgiven is a fair one, and nothing more is kept in reserve.
	t.test("a speed cheat that carries on after a setback is caught again", function()
		run({ movement = { walkSpeed = 20 } }, function(env)
			env.walk(Vector3.new(2, 0, 0), 10)
			env.at(env.root.Position + Vector3.new(60, 0, 0))
			local target = env.t.awaiting.position
			local before = #env.vigil.flags
			local p = target
			for _ = 1, 12 do
				p += Vector3.new(3, 0, 0)
				env.at(p, 0.1, Vector3.new(30, 0, 0))
			end
			expect.truthy(#env.vigil.flags > before)
		end)
	end)

	-- A cheat that takes the setback, walks on fairly until the checks go on, then speeds up, is put back on the same
	-- spot, not where it had got to (Config.movement.setbackHold).
	t.test("a cheat that speeds up after a setback goes back to the same spot", function()
		run({ movement = { walkSpeed = 20 } }, function(env)
			env.walk(Vector3.new(2, 0, 0), 10)
			env.at(env.root.Position + Vector3.new(60, 0, 0))
			local spot = env.t.awaiting.position
			local p = spot
			for _ = 1, 6 do
				p += Vector3.new(2, 0, 0)
				env.at(p, 0.1, Vector3.new(20, 0, 0))
			end
			expect.equal(env.t.awaiting, nil)
			for _ = 1, 6 do
				p += Vector3.new(4, 0, 0)
				env.at(p, 0.1, Vector3.new(40, 0, 0))
			end
			expect.truthy(env.t.awaiting ~= nil)
			expect.truthy((env.t.awaiting.position - spot).Magnitude < 1)
		end)
	end)

	-- A running jump that steps onto a crate between two checks and goes up off it is measured from the crate's
	-- top, not from the floor it left: 12 studs over the floor, 7.5 over the crate.
	t.test("a jump off a crate is fair", function()
		run({ movement = { walkSpeed = 20 } }, function(env)
			local o = env.box.origin
			env.box.wall("Crate", CFrame.new(o + Vector3.new(3, 2.25, 0)), Vector3.new(2, 4.5, 2))
			env.at(o + Vector3.new(-0.5, FEET, 0), 0.1, Vector3.new(20, 0, 0))
			env.at(o + Vector3.new(1.5, FEET, 0), 0.1, Vector3.new(20, 0, 0))
			-- the feet over the floor at each check: up the crate and off it, past its far side, and down
			local x = 1.5
			for _, feet in ipairs({ 7.5, 10, 11.5, 12, 11.5, 10, 7.5, 3.5, 0 }) do
				x += 2
				env.at(o + Vector3.new(x, FEET + feet, 0), 0.1, Vector3.new(20, 0, 0))
			end
			expect.equal(env.vigil:count("highJump"), 0)
		end)
	end)

	-- A running jump out of a trench, off its edge, rose 10 studs over the trench's floor in a playtest, and nothing
	-- under its path showed at a check. Within the tolerance (a plain jump with JumpPower 50 rises 7.5).
	t.test("a 10-stud jump is within the tolerance", function()
		run({ movement = { walkSpeed = 20 } }, function(env)
			local o = env.box.origin
			env.at(o + Vector3.new(0, FEET, 0), 0.1, Vector3.new(16, 0, 0))
			local x = 0
			for _, feet in ipairs({ 4.5, 7.5, 9.3, 10, 9.3, 7.5, 4.5, 0 }) do
				x += 1.6
				env.at(o + Vector3.new(x, FEET + feet, 0), 0.1, Vector3.new(16, 0, 0))
			end
			expect.equal(env.vigil:count("highJump"), 0)
		end)
	end)

	-- A jump four times the Humanoid's height is still caught.
	t.test("a super jump is caught", function()
		run(nil, function(env)
			local o = env.box.origin
			env.at(o + Vector3.new(0, FEET, 0))
			for _, feet in ipairs({ 8, 15, 21, 26, 29, 30, 29 }) do
				env.at(o + Vector3.new(0, FEET + feet, 0), 0.1, Vector3.new(0, 30, 0))
			end
			expect.truthy(env.vigil:count("highJump") >= 1)
		end)
	end)

	-- The game's own move (the server setting the root's CFrame) is never judged.
	t.test("the game's own moves are not judged", function()
		run(nil, function(env)
			env.t.root = nil
			env.walk(Vector3.new(1, 0, 0), 3) -- binds the CFrame listener; these first moves count as the game's
			local before = #env.vigil.flags
			env.root.CFrame = CFrame.new(env.root.Position + Vector3.new(300, 0, 0)) -- a server teleport
			env.now += 0.1
			env.movement:step(env.t, env.now)
			expect.equal(#env.vigil.flags, before)
			expect.truthy(env.t.grace > env.now)
		end)
	end)

	-- The game's exemption hook pauses the checks.
	t.test("the exemption hook pauses checks", function()
		run({ movement = { exempt = function()
			return "cutscene"
		end } }, function(env)
			env.walk(Vector3.new(10, 0, 0), 10)
			expect.equal(#env.vigil.flags, 0)
		end)
	end)

	-- A NaN position can't slip past: the engine turns it into a point far away, which is a teleport (or,
	-- should a NaN ever get through, a broken position).
	t.test("a NaN position is still caught", function()
		run(nil, function(env)
			env.walk(Vector3.new(1, 0, 0), 3)
			env.at(Vector3.new(0 / 0, 0, 0))
			expect.truthy(env.vigil:count("teleport") + env.vigil:count("nan") >= 1)
		end)
	end)

	-- A huge sideways velocity is a fling.
	t.test("a fling", function()
		run(nil, function(env)
			env.walk(Vector3.new(1, 0, 0), 3)
			env.at(env.root.Position, 0.1, Vector3.new(5000, 0, 0))
			expect.equal(env.vigil:count("fling"), 1)
		end)
	end)

	-- A root taken away from a live body that is still there is a broken character.
	t.test("a body without its root is flagged", function()
		run(nil, function(env)
			env.walk(Vector3.new(1, 0, 0), 3)
			env.root:Destroy() -- the head stays (its weld went with the root)
			env.now += 0.1
			env.movement:step(env.t, env.now)
			expect.equal(env.vigil:count("integrity"), 1)
		end)
	end)

	-- A body the world destroyed (fallen into the void) takes its root with it: not a cheat.
	t.test("a body gone into the void is not flagged", function()
		run(nil, function(env)
			env.walk(Vector3.new(1, 0, 0), 3)
			env.model.Head:Destroy()
			env.root:Destroy()
			for _ = 1, 20 do
				env.now += 0.1
				env.movement:step(env.t, env.now)
			end
			expect.equal(env.vigil:count("integrity"), 0)
		end)
	end)

	-- Words of a name, for the passable check.
	t.test("words split CamelCase, digits and underscores", function()
		local Movement = Helpers.require("Movement")
		local w = Movement.words("BlastDoor_frame2")
		expect.truthy(w.blast and w.door and w.frame)
		expect.falsy(Movement.words("Outdoors").door)
	end)
end
