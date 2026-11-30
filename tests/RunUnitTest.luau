--[[
	RunUnitTest: runs Vigil's unit tests (ServerStorage > UnitTest > Cases) in a Play session, on the server.

		require(game.ServerStorage.UnitTest.RunUnitTest)(filter?, timeout?)

	Each case module returns function(t), registering cases with t.test(name, fn) and asserting with t.expect.
	Results print one line a case ([PASS], [FAIL], [TIMEOUT]) and a [SUMMARY]; the totals are returned too.
]]

local ServerStorage = game:GetService("ServerStorage")

local function show(v: any): string
	if type(v) == "string" then
		return ("%q"):format(v)
	end
	return tostring(v)
end

local expect = {}

function expect.equal(actual, wanted)
	if actual ~= wanted then
		error(("expected %s, got %s"):format(show(wanted), show(actual)), 2)
	end
end

function expect.truthy(value)
	if not value then
		error(("expected something truthy, got %s"):format(show(value)), 2)
	end
end

function expect.falsy(value)
	if value then
		error(("expected something falsy, got %s"):format(show(value)), 2)
	end
end

function expect.near(actual, wanted, within)
	within = within or 1e-6
	if type(actual) ~= "number" or math.abs(actual - wanted) > within then
		error(("expected %s within %s of %s"):format(show(actual), show(within), show(wanted)), 2)
	end
end

function expect.throws(fn)
	local ok, err = pcall(fn)
	if ok then
		error("expected an error, but it returned", 2)
	end
	return err
end

local function same(a, b): boolean
	if a == b then
		return true
	end
	if type(a) ~= "table" or type(b) ~= "table" then
		return false
	end
	for k, v in pairs(a) do
		if not same(v, b[k]) then
			return false
		end
	end
	for k in pairs(b) do
		if a[k] == nil then
			return false
		end
	end
	return true
end

function expect.deepEqual(actual, wanted)
	if not same(actual, wanted) then
		error("the tables differ", 2)
	end
end

-- one case in its own thread, given `timeout` seconds if it yields
local function runCase(fn, timeout: number): (string, number, string?)
	local finished, ok, err = false, false, nil
	local started = os.clock()
	task.spawn(function()
		ok, err = pcall(fn)
		finished = true
	end)
	local waited = 0
	while not finished and waited < timeout do
		waited += task.wait()
	end
	local took = os.clock() - started
	if not finished then
		return "TIMEOUT", took, ("over %.1fs"):format(timeout)
	end
	return ok and "PASS" or "FAIL", took, (not ok) and tostring(err) or nil
end

return function(filter: string?, timeout: number?)
	local limit = timeout or 5
	local totals = { run = 0, passed = 0, failed = 0 }
	local began = os.clock()
	for _, module in ipairs(ServerStorage.UnitTest.Cases:GetDescendants()) do
		if module:IsA("ModuleScript") and (not filter or module.Name:find(filter, 1, true)) then
			local loaded, cases = pcall(require, module)
			if not loaded or type(cases) ~= "function" then
				totals.run += 1
				totals.failed += 1
				warn(("[FAIL] %s | doesn't return a function: %s"):format(module.Name, tostring(cases)))
			else
				local t = { expect = expect }
				function t.test(name: string, fn)
					totals.run += 1
					local status, took, message = runCase(fn, limit)
					if status == "PASS" then
						totals.passed += 1
						print(("[PASS] %s > %s (%.3fs)"):format(module.Name, name, took))
					else
						totals.failed += 1
						warn(("[%s] %s > %s (%.3fs) | %s"):format(status, module.Name, name, took, message or ""))
					end
				end
				local built, err = pcall(cases, t)
				if not built then
					totals.run += 1
					totals.failed += 1
					warn(("[FAIL] %s | while building its cases: %s"):format(module.Name, tostring(err)))
				end
			end
		end
	end
	print(("[SUMMARY] %d run, %d passed, %d failed, %.3fs"):format(totals.run, totals.passed, totals.failed, os.clock() - began))
	return totals
end
