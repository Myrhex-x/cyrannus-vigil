--[[
	Vigil > Config

	Every number Vigil judges by, with the reason for it. A game passes its own values to Vigil.start({...}); they
	are merged over these (dictionaries key by key, anything else replaced). Distances are studs, times seconds.

	How Vigil decides: each check that fails is a flag with a severity. A player's score is the sum of their flags'
	severities, fading at score.decayPerSecond. Movement flags also put the player back where they last stood
	legitimately (a setback), whatever the score. At score.alertStaff the game's staff hear of it; at score.kick the
	player is removed. Bans come only from certainties (a decoy remote no game code fires) and from repeated kicks.

	The defaults are set so that ordinary play on a default Roblox character never scores. A game whose players
	move faster than Roblox's defaults (sprinting, dashes, launch pads) says so here (movement.walkSpeed, burst)
	or tells Vigil when it moves them itself (Vigil.authorize, Vigil.exempt, movement.exempt). Run it in Studio
	first: there it logs and sets back, and never kicks or bans (enforceInStudio).
]]

local Config = {}

Config.enabled = true

-- In Studio: detect, set back and log; kicks and bans only if this is true
Config.enforceInStudio = false

-- players the game trusts (its staff): their flags are logged, never acted on (no setbacks, kicks or bans).
-- function(player): boolean
Config.trusted = nil

Config.score = {
	decayPerSecond = 0.5, -- 30 points fade a minute: a one-off mistake is gone in seconds, cheating isn't
	alertStaff = 40, -- the game's staff are told (Config.hooks.alert), at most once a minute a player
	kick = 100,
}

Config.enforce = {
	setback = true, -- movement checks put the player back where they last stood legitimately
	kick = true,
	ban = true,
}

Config.ban = {
	honeypot = -1, -- seconds; -1 is permanent. Nothing in the game fires a decoy: whoever does is running a cheat
	-- a player kicked `count` times within `window` seconds is banned, each time longer. enabled = false: kicks
	-- only (a game starting out; decoys still ban); the kicks are still counted, so turning it on later counts them
	repeat_ = { enabled = true, window = 86400, count = 3, durations = { 86400, 3 * 86400, 7 * 86400, 30 * 86400 } },
	excludeAltAccounts = false, -- false: Roblox bans the alt accounts it links to them too
	applyDeviceBlock = false,
	displayReason = "Removed by the anti-cheat. If you think this is a mistake, appeal through the game's community.",
	-- where Vigil keeps its own records (kicks, bans when Roblox's ban API is off); false: in memory only
	dataStore = "Vigil",
}

-- per-detector cap on the points one detector adds in a minute (noisy, low-certainty checks can't kick alone)
Config.caps = {
	nonfinite = 12,
	["pulse.missed"] = 20,
	["pulse.values"] = 30,
	["prompt.los"] = 15,
	["prompt.spam"] = 10,
	["combat.wallbang"] = 30,
	["combat.ghost"] = 20,
	["combat.killRate"] = 30,
}

-- log lines: at most one a player a detector in this many seconds (the flag hook still sees every flag)
Config.logEvery = 5

-- at start, warn about place settings that leave holes no script can close
Config.audit = true

Config.movement = {
	enabled = true,
	rate = 10, -- checks a second a player
	-- the fastest a player moves on foot for long (sprinting); the server Humanoid's WalkSpeed is used if higher
	walkSpeed = 16,
	tolerance = 0.18, -- above walkSpeed before it counts
	burst = 14, -- extra studs a dash, dive or knock may cover at once
	-- a stall: no position arrives while the player was moving at least this fast; when it ends, the time lost
	-- (up to maxStall) is allowed as catch-up at walking pace (and climbing at stallClimb)
	stallSpeed = 6,
	maxStall = 4,
	stallClimb = 15,
	pingShare = 0.5, -- of a ping's worth of movement added to what may be covered at once
	teleportStuds = 40, -- a move this far beyond what was allowed is a teleport, not speed
	-- highest jump: from the server Humanoid (JumpPower or JumpHeight) unless set; plus the tolerance
	jumpHeight = nil,
	-- a body's root rises higher than JumpPower^2 / (2 * gravity): with JumpPower 50 an R15 body's root rose 7.5
	-- studs in Studio where the formula says 6.4 (Roblox itself pairs JumpPower 50 with a JumpHeight of 7.2)
	jumpPowerScale = 1.18,
	-- studs over that before a jump counts. 2.5 until 1.2.0: a fair running jump out of a trench, off its edge,
	-- rose 10 studs, and jumps off crates and barrels 9.2 against the 8.9 allowed
	jumpTolerance = 3.5,
	climbRate = 60, -- upward studs a second (a jump leaves the ground near 50)
	climbReserve = 9, -- upward studs at once
	airTime = 1.4, -- seconds off the ground without falling before it is flying
	fallingSpeed = -12, -- going down faster than this (studs a second) is falling, not flying
	noclip = true,
	noclipDepth = 0.9, -- studs of solid a move must pass through to be through a wall
	insideTime = 0.35, -- seconds the root may stay inside something solid
	spin = 60, -- radians a second the root may turn at (flings spin far faster)
	spinChecks = 3, -- checks in a row over it
	speedLimit = 600, -- studs a second of sideways or upward velocity (flings move far faster; falling is free)
	bodyReach = 12, -- studs the head may be from the root (cheats that take the body apart to move it)
	integrity = true, -- a live character that loses its Humanoid or root is flagged
	-- grace: no movement checks for this long after a spawn, a move by the game's server, a seat
	graceSpawn = 2.5,
	graceServerMove = 1.5,
	graceSeat = 1.5,
	setbackWait = 0.6, -- after a setback: seconds (plus the round trip) for the client to take it before it's refusing
	-- after a setback the client took: seconds in which the spot it was put back on stays where a new violation puts
	-- it back (a cheat that carries on goes back there again, not to where it had got to; fair play never notices)
	setbackHold = 1,
	-- states in which the body is thrown about (ragdolls, explosions), and PlatformStand: the limits loosen for at
	-- most looseMax seconds (a client can claim these states itself)
	looseStates = { "Ragdoll", "Physics", "FallingDown" },
	looseFactor = 4,
	looseMax = 6,
	-- parts a move may pass through (doors and gates): a part counts if it, or a model just above it, has one of
	-- these words in its name ("BlastDoor", "Gate2", "door_frame"), or anything above it has the tag or attribute
	passable = { names = { "Door", "Gate" }, tag = "VigilPassable", attribute = "VigilPassable" },
	-- game hook: function(player, character, humanoid): string? -- a reason means: don't judge this player now
	exempt = nil,
	severity = {
		speed = 6, teleport = 22, climb = 10, fly = 12, highJump = 10, noclip = 18, spin = 25, fling = 25, nan = 40,
		refused = 15, integrity = 50, detached = 25,
	},
}

Config.remotes = {
	enabled = true,
	-- calls a second (and the most at once) a player may send to one remote, and to all remotes together. The
	-- defaults leave room for a remote fired every frame at a high frame rate; floods that hurt a server are far
	-- above them. Remotes a game knows to be rarer get their own limits below.
	perRemote = { rate = 400, burst = 800 },
	perPlayer = { rate = 1200, burst = 2400 },
	-- overrides by the remote's path below its service ("ACS_Engine.Eventos.HeadRot") or its name
	limits = {},
	maxArgs = 32,
	maxString = 100000,
	maxTableEntries = 20000,
	maxDepth = 12,
	floodSeconds = 2, -- over the limit for this long before it is a flood
	severity = { flood = 10, malformed = 8, oversize = 12, nonfinite = 2, guard = 6 },
	roots = { "ReplicatedStorage", "Workspace", "Players" },
	watchDelay = 2, -- seconds before Vigil listens to a remote, so the game's own handler is first to connect
}

-- decoys: remotes with the names cheats look for, that no game code fires
Config.honeypots = {
	enabled = true,
	folder = "AdminRemotes", -- in ReplicatedStorage; never one the game already has
	events = { "Kick", "Ban", "GiveCurrency", "SetRank", "Announce", "Teleport" },
	functions = { "RunCommand" },
}

Config.prompts = {
	enabled = true,
	block = true, -- Vigil.promptOk and Vigil.clickOk refuse what fails a hard check
	extraReach = 4, -- studs over MaxActivationDistance (measured to the nearest point of the prompt's part)
	holdShare = 0.75, -- of HoldDuration that must have passed
	holdSlack = 0.15,
	minInterval = 0.2, -- the same prompt by the same player, faster than this, is spam
	clicks = true, -- ClickDetectors too (Roblox checks nothing on the server for them)
	severity = { disabled = 20, instant = 15, reach = 15, los = 4, spam = 3, click = 15 },
}

Config.combat = {
	enabled = true,
	maxRange = 1500, -- studs from the attacker's head to a hit (a game's longest weapon, plus some)
	maxHitsPerSecond = 25,
	maxKillsPer30s = 8,
	wallDepth = 1.5, -- studs of solid between the head and a hit before it's through a wall
	-- a hit's position may be this far from the victim (plus how far they could move in both players' lag)
	ghostReach = 12,
	maxTools = 1, -- tools held at once
	-- game hook: function(humanoid): Player? -- who killed this humanoid
	killerOf = nil,
	severity = { range = 10, wallbang = 6, hitRate = 10, killRate = 15, tools = 8, ghost = 6 },
}

-- loose parts: the server keeps physics ownership of unanchored parts not attached to a character, so no client
-- can grab a prop and throw it at people. Seats and vehicles are left to Roblox, as is anything with the
-- attribute VigilClientOwned (on it or a model above it).
Config.props = {
	enabled = true,
	every = 30, -- seconds between sweeps (new parts are taken as they appear; this catches parts unanchored later)
}

-- the client tripwire (Vigil's LocalScript): it answers a challenge now and then and reports a few values a
-- cheat changes. Easy to fool for a determined cheater; it catches the careless ones, and weighs little.
Config.pulse = {
	enabled = true,
	every = 12,
	missedBeforeFlag = 3, -- challenges in a row without an answer
	remote = "VigilPulse", -- a RemoteEvent in ReplicatedStorage
	-- the most a legitimate client reports (the server Humanoid's own values, with room, are allowed if higher)
	maxWalkSpeed = 26,
	maxJumpPower = 60,
	maxJumpHeight = 9,
	gravity = { 150, 250 },
	maxHipHeight = 4,
	severity = { missed = 5, values = 15 },
}

-- what Vigil tells the game. Each is optional.
--   log(text)                              one line (the default prints it)
--   alert(player, summary, flag)           staff should know (score at alertStaff)
--   flag(player, flag)                     every flag
--   action(player, action, info)           a setback, kick or ban (info.enforced is false for a kick or ban that
--                                          wasn't carried out: in Studio, or with kicks or bans off)
Config.hooks = {}

return Config
