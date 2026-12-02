# Vigil

A server-authoritative anti-cheat for Roblox. Built for Cyrannus, a Roblox roleplay game, and written so any game can use it.

Vigil takes nothing a client says on trust. It watches what the server itself can see: where characters go, what remotes are sent, which prompts and clicks are used, who gets hit and killed, and who owns loose parts. What can't happen in fair play is scored. A player who moves where they couldn't is put back at once; staff hear about a player whose score climbs; a high score is a kick; certainties and repeat offenders are banned through Roblox's ban API.

- No client trust: every check runs on the server. A small client tripwire adds a little, and nothing depends on it.
- No false bans from guesses: a single heuristic can't ban anyone. Bans come only from decoy remotes no game code fires, and from repeated kicks.
- Fair play stays clean: lag, dodges, dives, ladders, falls, ledges, doors and the game's own teleports are all allowed for, and tested (see [Tested](#tested)).
- Cheap: one movement check costs about 0.014 ms; fifty players at ten checks a second use under 1% of one core.

## What it catches

| Area | Detector | What it means |
| --- | --- | --- |
| Movement | `speed`, `teleport` | Covering more ground than walking pace allows. A leaky bucket of distance, with room for a dash or dive, a ping's worth of movement, and catch-up after a lag spike. |
| | `climb`, `highJump`, `fly` | Rising faster than a jump or a climb, jumping higher than the Humanoid can, or staying off the ground without falling. |
| | `noclip` | A move through a wall (rays enter one face and leave by the opposite one) or into one (ending inside something solid). Corners, doors and gates never count, and every verdict is confirmed against the physics shapes, not just rays. |
| | `spin`, `fling`, `nan` | Spin or speed far beyond any character (flings), and broken positions. |
| | `integrity`, `detached` | A live character that lost its Humanoid or root, or whose head is far from its root (body-splitting cheats). |
| | `refused` | A client that won't take a setback. |
| Remotes | `flood` | Staying over a remote's rate (or all remotes' rate) for seconds: spam that lags servers or farms things. |
| | `malformed`, `oversize`, `nonfinite` | Too many arguments, huge strings or tables, NaN or infinite numbers. |
| | `honeypot` | Firing a decoy remote (`ReplicatedStorage.AdminRemotes.GiveCurrency` and friends). No game code fires them: a permanent ban. |
| Prompts | `prompt.disabled`, `prompt.reach`, `prompt.instant` | Triggering a prompt the server disabled, from out of reach, or without holding it. Refused when the handler asks `Vigil.promptOk`. |
| | `prompt.los`, `prompt.spam`, `click.reach` | No line of sight, the same prompt too fast, a ClickDetector clicked from beyond its reach. |
| Combat | `combat.range`, `combat.wallbang`, `combat.ghost` | Hits from too far, through thick walls (windows aside), or placed far from where the victim stands. |
| | `combat.hitRate`, `combat.killRate`, `combat.tools` | More hits a second than any weapon fires, too many kills in thirty seconds, more than one tool held. |
| Props | (no flag) | Loose parts stay owned by the server, so no client can grab a prop and throw it. Seats, vehicles and anything marked `VigilClientOwned` are left alone. |
| Client | `pulse.missed`, `pulse.values` | The client tripwire stopped answering, or reports a WalkSpeed, jump or gravity the game never sets. |

## How it decides

1. A failed check is a **flag** with a severity. A player's **score** is the sum of their flags, fading at 0.5 a second, so a one-off mistake is gone in seconds and cheating isn't.
2. Noisy, low-certainty checks are **capped** per minute (line of sight, wall shots, the client tripwire...), so they can't remove anyone on their own.
3. Movement flags also **set the player back** to the last place they stood legitimately, whatever the score. A player who keeps walking once the setback reaches them isn't flagged for that walk, however slow their connection; a cheat that carries on is caught again within the second and put back on the same spot, so a speed cheat ends up slower than fair play.
4. At a score of 40, **staff are told** (your `alert` hook, at most once a minute a player).
5. At 100, the player is **kicked**. The third kick within a day is a **ban** (1 day, then 3, 7, 30), unless you start with kicks only (`ban.repeat_.enabled = false`): kicks are still counted, so the ladder counts them once you turn it on.
6. Firing a **decoy remote** is a permanent ban at once.
7. **Trusted** players (your staff) are logged, never set back, kicked or banned.
8. In **Studio** nothing is kicked or banned unless `enforceInStudio` is on: flags, logs and setbacks only.

Bans go through `Players:BanAsync` (alt accounts included unless you say otherwise). If the ban API is off for your place, Vigil keeps the ban in its own data store and turns the player away on join.

## Install

Vigil is a ModuleScript (with its modules as children) that lives on the server.

**With Rojo:** add this repository's `src/server` to your project under ServerScriptService, for example:

```json
"ServerScriptService": {
  "Vigil": { "$path": "path/to/vigil/src/server" }
}
```

or build a model file with `rojo build default.project.json -o Vigil.rbxm` and insert it into ServerScriptService.

**By hand:** create a ModuleScript `Vigil` in ServerScriptService with `src/server/init.luau` as its source, and its children from the other files (`Config`, `Util`, `Schema`, `Ledger`, `Enforcer`, a folder `Detectors` with `Movement`, `Remotes`, `Prompts`, `Combat`, `Props`, and a ModuleScript `Pulse` whose child `Client` is a **Script with RunContext set to Client**). Vigil copies that client script next to its remote in ReplicatedStorage when it starts, so there is nothing to put in StarterPlayer.

## Quick start

One server Script:

```lua
local Vigil = require(game:GetService("ServerScriptService").Vigil)

Vigil.start({
	movement = { walkSpeed = 20 }, -- your sprint speed, if faster than 16
	trusted = function(player)
		return player:GetRankInGroup(YOUR_GROUP) >= 250 -- must not yield: cache it on join
	end,
	hooks = {
		alert = function(player, summary)
			-- tell your staff (a webhook, a staff chat, a toast)
		end,
	},
})
```

Then one line where it matters:

```lua
-- at the top of every ProximityPrompt.Triggered handler that gives something
prompt.Triggered:Connect(function(player)
	if not Vigil.promptOk(player, prompt) then
		return
	end
	-- ...
end)

-- ClickDetectors
if not Vigil.clickOk(player, detector) then return end

-- where your weapon code accepts a hit
Vigil.observeHit(attacker, humanoid, weaponName, hitPosition)              -- guns
Vigil.observeHit(attacker, humanoid, "Knife", hitPosition, { maxRange = 8 }) -- melee

-- a remote whose arguments matter: rate limited and type checked before your handler sees it
Vigil.guard(remote, { args = { "string<=32", "int[1,99]" }, rate = 5 }, function(player, item, amount)
	-- item is a string of at most 32 bytes, amount a whole number from 1 to 99
end)
```

When your game moves a player the way a client would (a launch pad, a client-driven cutscene), say so:

```lua
Vigil.authorize(player, 3)                -- movement isn't judged for 3 seconds
Vigil.exempt(player, "movement", 10)      -- or any detector, family ("prompt", "combat") or "*"
```

Moves your server makes itself (setting a root's CFrame, `PivotTo`, respawns) are recognised automatically: the root's CFrame signal fires on the server only for server-side moves, so Vigil starts its checks again from there.

## Configuration

Everything is in [`src/server/Config.luau`](src/server/Config.luau), each value with its reason. Pass only what you change to `Vigil.start`; dictionaries merge key by key, arrays and values replace.

The settings most games touch:

| Setting | Default | Change it when |
| --- | --- | --- |
| `movement.walkSpeed` | 16 | Players sprint faster (Vigil also uses the server Humanoid's WalkSpeed if higher). |
| `movement.burst` | 14 | A dash or dive covers more than 14 extra studs at once. |
| `movement.jumpTolerance` | 3.5 | Players get higher than their own jump plus 3.5 studs without anything to push off (a launch pad: or call `Vigil.authorize` there). |
| `movement.exempt` | nil | Some states move players for them: `function(player, character, humanoid) return reason or nil end` (downed, cuffed, carried). |
| `movement.passable` | Door, Gate | Other things players walk through (by name word, the `VigilPassable` tag or attribute). |
| `combat.maxRange` | 1500 | Your longest weapon reaches further. |
| `remotes.limits` | {} | A remote should be rarer than 400 calls a second: `{ ["Shop.Buy"] = { rate = 5, burst = 10 } }`. |
| `honeypots.folder` | AdminRemotes | Your game already has a folder with that name (Vigil never touches a folder it didn't make). |
| `pulse.maxWalkSpeed` | 26 | Your client sets WalkSpeed higher than that. |
| `trusted` | nil | Your staff should never be acted on. |
| `ban.repeat_.enabled` | true | You want kicks only while you watch how it does on your game (decoy remotes still ban). |
| `enforceInStudio` | false | You want to see kicks happen in Studio. |

### Hooks

```lua
hooks = {
	log = function(text) end,                      -- every log line (default: print)
	alert = function(player, summary, flag) end,   -- score reached alertStaff
	flag = function(player, flag) end,             -- every flag: { detector, severity, added, score, info }
	action = function(player, action, info) end,   -- "setback", "kick" or "ban"; info.enforced is false
	                                               -- for a kick or ban not carried out (Studio, or switched off)
}
```

`Vigil.on(kind, fn)` adds more listeners after start.

## API

| Function | |
| --- | --- |
| `Vigil.start(options)` | Starts Vigil once per server, with your settings over the defaults. |
| `Vigil.stop()` / `Vigil.isRunning()` / `Vigil.get()` | Stops it; is it running; the running instance (ledger, detectors). |
| `Vigil.promptOk(player, prompt)` | False when a trigger fails a hard check. Call first in Triggered handlers. |
| `Vigil.clickOk(player, detector)` | False when a click came from beyond reach. |
| `Vigil.observeHit(attacker, humanoid, weapon, hitPosition, options?)` | Reports a hit your weapon code accepted. |
| `Vigil.guard(remote, spec, handler)` | Connects a handler behind a rate limit and argument checks (works before start, and for RemoteFunctions). |
| `Vigil.authorize(player, seconds)` | A grace period for movement. |
| `Vigil.exempt(player, detector?, seconds)` | No flags from a detector, family or everything for a while. |
| `Vigil.teleport(player, cframe)` | Moves a player from the server. |
| `Vigil.report(player, detector, severity, info?)` | Your own checks can flag too. |
| `Vigil.status(player)` | Score, peak, summary, latest flags, movement state. For staff tools. |
| `Vigil.unban(userId)` | Lifts Vigil's ban and Roblox's. |
| `Vigil.Schema` | The argument checker `guard` uses (`Schema.check(specs, ...)`). |

Argument specs for `guard`: `"any"`, `"nil"`, `"boolean"`, `"number"`, `"number[0,100]"`, `"int"`, `"int[1,50]"`, `"string"`, `"string<=64"`, `"Vector3"`, `"Vector2"`, `"CFrame"`, `"Color3"`, `"EnumItem"`, `"UDim2"`, `"Instance"`, `"Instance:Tool"`, `"table"`, `"table<=20"`; add `?` for optional and `|` for either. Numbers are always real (no NaN, no infinity), strings valid text.

## Tuning for your game

1. Install, start it with your sprint speed, and play in Studio as a normal player. Studio only logs and sets back.
2. Watch the output for `[Vigil] flag` lines during fair play. Each says the detector and why (`studs`, `over`, `depth`, `wall`...).
3. A fair-play flag means your game does something Vigil doesn't know about: raise `walkSpeed` or `burst`, add a `passable` name, call `Vigil.authorize` where your game launches players, or return a reason from `movement.exempt`.
4. Then try cheating yourself from a client script (move the root by CFrame, set WalkSpeed, add a BodyVelocity, fire a decoy) and watch it get caught.

## Tested

Vigil was built against Cyrannus (a roleplay game with a gun kit, dodges, dives, cover, ladders, sleeping, transit and a menu) and tested there in Studio playtests, as an ordinary untrusted player:

**Fair play, no flags:** sprinting at the game's run speed, jumping, five dodges in a row into walls and benches, three dives, sitting by holding a prompt, climbing a 34-stud ladder, a 274-stud fall at 319 studs a second, falling into the void (the world destroys the body; a game whose Humanoids don't need their neck keeps them alive, and that isn't a broken character), standing on a wall's ledge, being moved by the server, and all of that again on a simulated bad 3G connection (371 ms ping, jitter and loss).

**Cheats, caught:**

| Cheat | Result |
| --- | --- |
| Teleport 120 studs up / 300 studs sideways | Flagged and set back within a quarter of a second |
| Speed hack (WalkSpeed 60) | Flagged every 0.8 s and put back on the same spot each time; covered 90 studs in 5 s against a fair sprinter's 100 |
| Fly (BodyVelocity) | Flagged and put back on the ground after 1.5 s |
| Noclip through a 9-stud wall | Flagged ten times in 4 s, never got through, kick score reached |
| Super jump | Flagged and set back |
| Spin fling (300 rad/s) | Flagged, kick score reached |
| Remote flood (2,400 calls a second) | Flagged after 2 s at the highest weight |
| 40 arguments, a 200 KB string, NaN | Flagged |
| Firing a decoy admin remote | Permanent ban (logged only in Studio) |
| Prompt triggered with its hold set to 0 | Refused and flagged |
| WalkSpeed 100 on the client | Reported by the tripwire within one challenge |
| Teleport on a 3G connection | Flagged once, set back, settled cleanly |

**1.2.0, from a real kick:** a player in the Cyrannus trenches was removed for "moving too fast" (speed x13, highJump x4) while running and jumping round a bunker, a barrel and crates. A running jump off a crate or out of a trench rose 9.2 studs against the 8.9 allowed (a plain jump with JumpPower 50 already rises 7.5, not the 6.4 the formula says), and each setback started a loop: the studs a player walked while the setback was on its way read as one impossible step. Replayed after the fix: 24 seconds of running and jumping through that trench (about 70 jumps), no flags; one illegal hop, then walking on at 4G (120 ms) or running on at 3G (390 ms), one flag for the hop and none after; a super jump and WalkSpeed 40 and 60 still caught.

The unit tests (86 cases) cover the scoring, the enforcement ladder, every movement check on a test rig (walls, corners, doors, lag catch-up, setbacks taken and refused, walking on after a setback on a slow connection, a speed cheat carrying on after one, jumps off a crate and out of a trench, super jumps), remotes, prompts, clicks and hits.

### Running the tests

The tests are ModuleScripts that return `function(t)`, using `t.test(name, fn)` and `t.expect`. With Rojo, `rojo serve test.project.json` puts Vigil in ServerScriptService and the tests in ServerStorage.UnitTest. Start a playtest, then run this in the server's command bar:

```lua
require(game.ServerStorage.UnitTest.RunUnitTest)()
```

Each case prints `[PASS]` or `[FAIL]`, then a `[SUMMARY]`. The tests build their own rig on a floor far from your map and remove it after; no real bans are made (the ban API is stubbed).

## Limits

Server-side checks see what reaches the server. Being honest about what that leaves:

- **Aim and vision.** Aimbots that aim like a good player, and wallhacks that only draw things on the cheater's own screen, look like fair play to a server. Vigil catches hits that are impossible (through walls, too far, too fast, at someone who wasn't there), not hits that are merely too good.
- **Thin walls.** A wall thinner than `noclipDepth` (0.9 studs) can be walked through without a flag.
- **Seats and vehicles.** A seated player isn't judged; vehicles are your game's to validate.
- **The client tripwire** can be answered correctly by a determined cheater. It weighs little for that reason.
- **RemoteFunctions** can't be watched without taking over their handler: use `Vigil.guard` for those.
- **Lag switches** (holding back updates, then catching up) gain no more ground than walking would have covered, but they aren't flagged on their own.
- **Physics fidelity.** Rays and physics can disagree about a mesh's shape; Vigil confirms every wall and ground verdict against the physics shapes, but a mesh whose collision shape has holes the art doesn't will let players (and cheaters) through those holes.

## Repository

```
src/server/                 Vigil (the ModuleScript and its children)
  init.luau                 the API
  Config.luau               every setting, with its reason
  Ledger.luau               scores, flags, caps, exemptions
  Enforcer.luau             alerts, kicks, the ban ladder, records
  Schema.luau               argument specs for guard
  Util.luau                 shared helpers
  Detectors/                Movement, Remotes, Prompts, Combat, Props, Pulse (+ its client script)
adapters/cyrannus/          the Cyrannus start-up script: an example of fitting Vigil to a game
tests/                      the unit tests, their helpers and a runner
```

## Licence

MIT. See [LICENSE](LICENSE).
