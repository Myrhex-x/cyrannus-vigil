-- Tests for Vigil's pure building blocks: Util, Schema and Ledger.
-- Covers number checks, buckets, rings, merging, nearest points, throttles, argument specs, scores and caps.
return function(t)
	local Helpers = require(script.Parent.Parent.Helpers)
	local Util = Helpers.require("Util")
	local Schema = Helpers.require("Schema")
	local Ledger = Helpers.require("Ledger")
	local expect = t.expect

	-- NaN and both infinities are not real numbers; ordinary numbers are.
	t.test("finite rejects NaN and infinities", function()
		expect.falsy(Util.finite(0 / 0))
		expect.falsy(Util.finite(math.huge))
		expect.falsy(Util.finite(-math.huge))
		expect.falsy(Util.finite("1"))
		expect.truthy(Util.finite(-12.5))
	end)

	-- A vector or CFrame with one broken component is broken.
	t.test("finite vectors and CFrames", function()
		expect.falsy(Util.finiteVector(Vector3.new(0, 0 / 0, 0)))
		expect.truthy(Util.finiteVector(Vector3.new(1, 2, 3)))
		expect.falsy(Util.finiteCFrame(CFrame.new(math.huge, 0, 0)))
		expect.truthy(Util.finiteCFrame(CFrame.new(1, 2, 3)))
	end)

	-- A bucket gives out its burst at once, then refuses until time refills it.
	t.test("bucket gives its burst then refills with time", function()
		local b = Util.bucket(2, 3, 0)
		expect.truthy(Util.take(b, 1, 0))
		expect.truthy(Util.take(b, 1, 0))
		expect.truthy(Util.take(b, 1, 0))
		expect.falsy(Util.take(b, 1, 0))
		expect.truthy(Util.take(b, 1, 0.5)) -- half a second at 2 a second is one token
		expect.falsy(Util.take(b, 1, 0.5))
	end)

	-- A bucket never holds more than its burst, however long it waits.
	t.test("bucket never overfills", function()
		local b = Util.bucket(10, 2, 0)
		expect.truthy(Util.take(b, 2, 100))
		expect.falsy(Util.take(b, 1, 100))
	end)

	-- A ring keeps the latest items, newest first.
	t.test("ring lists the latest items newest first", function()
		local r = Util.ring(3)
		for i = 1, 5 do
			Util.push(r, i)
		end
		expect.deepEqual(Util.list(r), { 5, 4, 3 })
	end)

	-- Dictionaries merge key by key; arrays and values replace; the source isn't changed.
	t.test("deepMerge merges dictionaries and replaces arrays", function()
		local base = { a = { x = 1, y = 2 }, list = { 1, 2, 3 }, v = 1 }
		local merged = Util.deepMerge(Util.copy(base), { a = { y = 5 }, list = { 9 }, v = 2 })
		expect.equal(merged.a.x, 1)
		expect.equal(merged.a.y, 5)
		expect.deepEqual(merged.list, { 9 })
		expect.equal(merged.v, 2)
		expect.equal(base.a.y, 2)
	end)

	-- The nearest point of a part's box is on its surface, or the point itself when inside.
	t.test("closestPoint clamps to the box", function()
		local p = Instance.new("Part")
		p.Size = Vector3.new(4, 2, 10)
		p.CFrame = CFrame.new(0, 0, 0)
		local outside = Util.closestPoint(p, Vector3.new(10, 0, 3)) :: Vector3
		expect.near(outside.X, 2, 1e-4)
		expect.near(outside.Z, 3, 1e-4)
		local inside = Util.closestPoint(p, Vector3.new(1, 0, 1)) :: Vector3
		expect.near((inside - Vector3.new(1, 0, 1)).Magnitude, 0, 1e-4)
		p:Destroy()
	end)

	-- A throttle lets a key through once, then holds it back within the window.
	t.test("throttle lets one through per window", function()
		local th = Util.throttle(60)
		local owner = {}
		expect.truthy(th(owner, "speed"))
		expect.falsy(th(owner, "speed"))
		expect.truthy(th(owner, "noclip"))
	end)

	-- Ranges include both ends and refuse what's outside, NaN and fractions for int.
	t.test("schema ranges", function()
		expect.truthy((Schema.check({ "int[1,10]" }, 1)))
		expect.truthy((Schema.check({ "int[1, 10]" }, 10)))
		expect.falsy((Schema.check({ "int[1,10]" }, 11)))
		expect.falsy((Schema.check({ "int[1,10]" }, 2.5)))
		expect.falsy((Schema.check({ "number" }, 0 / 0)))
	end)

	-- More arguments than specs is refused; a missing optional argument is fine.
	t.test("schema argument counts and optionals", function()
		expect.falsy((Schema.check({ "string" }, "a", "b")))
		expect.truthy((Schema.check({ "string", "int?" }, "a")))
		expect.falsy((Schema.check({ "string", "int" }, "a")))
	end)

	-- Strings are limited in bytes and must be valid text.
	t.test("schema strings", function()
		expect.falsy((Schema.check({ "string<=3" }, "abcd")))
		expect.truthy((Schema.check({ "string<=3" }, "abc")))
		expect.falsy((Schema.check({ "string" }, "\255\254")))
	end)

	-- Unions accept either type; instances can be required to be a class.
	t.test("schema unions and instance classes", function()
		expect.truthy((Schema.check({ "string|number" }, 5)))
		expect.falsy((Schema.check({ "string|number" }, true)))
		local part = Instance.new("Part")
		expect.truthy((Schema.check({ "Instance:BasePart" }, part)))
		expect.falsy((Schema.check({ "Instance:Tool" }, part)))
		part:Destroy()
	end)

	-- Tables are limited in entries and depth, and may not hide broken numbers.
	t.test("schema tables", function()
		expect.falsy((Schema.check({ "table<=2" }, { 1, 2, 3 })))
		expect.falsy((Schema.check({ "table" }, { a = { b = { c = { d = { e = 1 } } } } })))
		expect.falsy((Schema.check({ "table" }, { x = 0 / 0 })))
		expect.truthy((Schema.check({ "table" }, { x = 1, y = "two" })))
	end)

	-- A typo in a spec fails when it's compiled, not on the first call.
	t.test("schema typos fail at compile", function()
		expect.throws(function()
			Schema.compile("strng")
		end)
	end)

	-- A flag adds its severity to the score; the peak follows.
	t.test("ledger adds severity to the score", function()
		local ledger = Ledger.new(Helpers.config())
		local player = Helpers.fakePlayer()
		local f = ledger:add(player, "speed", 10, nil)
		expect.near(f.score, 10, 0.1)
		expect.near(ledger:get(player).peak, 10, 0.1)
	end)

	-- A capped detector adds no more than its cap in a minute.
	t.test("ledger caps a detector per minute", function()
		local ledger = Ledger.new(Helpers.config({ caps = { test = 12 } }))
		local player = Helpers.fakePlayer()
		expect.equal(ledger:add(player, "test", 10).added, 10)
		expect.equal(ledger:add(player, "test", 10).added, 2)
		expect.equal(ledger:add(player, "test", 10).added, 0)
	end)

	-- Negative severities add nothing.
	t.test("ledger ignores negative severity", function()
		local ledger = Ledger.new(Helpers.config())
		local player = Helpers.fakePlayer()
		expect.equal(ledger:add(player, "x", -5).added, 0)
	end)

	-- An exemption covers the detector, its family and "*".
	t.test("ledger exemptions by name, family and all", function()
		local ledger = Ledger.new(Helpers.config())
		local a, b, c = Helpers.fakePlayer(), Helpers.fakePlayer(), Helpers.fakePlayer()
		ledger:exempt(a, "prompt", 60)
		ledger:exempt(b, "speed", 60)
		ledger:exempt(c, nil, 60)
		expect.truthy(ledger:isExempt(a, "prompt.reach"))
		expect.falsy(ledger:isExempt(a, "speed"))
		expect.truthy(ledger:isExempt(b, "speed"))
		expect.falsy(ledger:isExempt(b, "fly"))
		expect.truthy(ledger:isExempt(c, "anything"))
	end)

	-- The summary names the most frequent detectors and the score.
	t.test("ledger summary", function()
		local ledger = Ledger.new(Helpers.config())
		local player = Helpers.fakePlayer()
		ledger:add(player, "speed", 1)
		ledger:add(player, "speed", 1)
		ledger:add(player, "noclip", 1)
		local s = ledger:summary(player)
		expect.truthy(s:find("speed x2", 1, true))
		expect.truthy(s:find("noclip x1", 1, true))
		expect.truthy(s:find("(score 3)", 1, true))
	end)
end
