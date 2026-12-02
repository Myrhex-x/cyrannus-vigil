# Changelog

## 1.2.0 (2026-12-02)

Fixes a false kick reported from a live server: a player running and jumping round a bunker in a trench was removed
for "moving too fast" (speed x13, highJump x4).

- Setbacks no longer loop. A player still holding a key walks on from the spot as soon as the setback reaches them;
  that walk used to be judged from the spot with nothing in reserve, so the few studs covered while the setback was
  on its way read as one impossible step, which set them back again, over and over (each time a speed flag) until
  the score removed them. Now the spot counts as taken while the client is within a fair walk of it for the time it
  has had, the checks go on from where it is, and only a bad connection's unevenness is kept in reserve. Players
  running on at 3G (390 ms) are no longer refusing either.
- `movement.setbackHold` (1 s): after a setback, a new violation puts the player back on the same spot, so a speed
  cheat that carries on gains nothing (WalkSpeed 60 covered 90 studs in 5 s against a fair 100).
- High jumps: a JumpPower jump is measured as high as a body really goes (`movement.jumpPowerScale`, 1.18: JumpPower
  50 lifts an R15 root 7.5 studs, not 6.4), the tolerance is 3.5 studs (was 2.5), and before a jump counts it is
  measured again from the highest surface its feet passed over on the way up (a crate, a trench's edge, stepped on
  between two checks).
- After a setback, the ground the next jump is measured from is read again where the player is.
- 86 unit tests (7 new: walking and running on after a setback, a speed cheat carrying on and speeding up after one,
  a jump off a crate, a 10-stud jump, a super jump).

## 1.1.0 (2026-11-30)

- `ban.repeat_.enabled`: false keeps a game on kicks only while it starts out (the decoys still ban); kicks are
  still counted, so the ladder counts them once it is turned on.
- The `action` hook hears of kicks and bans that weren't carried out too (Studio, or switched off), with
  `info.enforced = false`, so a game can log what would have happened.
- A body the world destroyed (fallen past FallenPartsDestroyHeight) is no longer a broken character: `integrity`
  needs the rest of the body to still be there, and never follows a fall into the void. Found in a playtest: a game
  whose Humanoids don't need their neck keeps a body-less player alive, and Vigil flagged them every 5 seconds.
- The Cyrannus adapter: kicks only for now, and every alert, kick and ban written to its own log channel.
- 79 unit tests.

## 1.0.0 (2026-11-30)

The first release.

- Movement: speed and teleports (a leaky bucket with burst, ping share and lag catch-up), climbing, high jumps,
  flying, walls (through and into, corners and doors allowed, every verdict confirmed against the physics
  shapes), spin and flings, broken positions, character integrity, setbacks that wait for the client and
  resume with nothing in reserve.
- Remotes: floods per remote and per player, malformed calls, oversized strings and tables, NaN and infinite
  numbers, decoy remotes in a folder Vigil makes itself, and `Vigil.guard` for rate limits and argument specs.
- Prompts and clicks: disabled (when the server ever enabled the prompt), out of reach, not held, line of sight,
  spam; `Vigil.promptOk` and `Vigil.clickOk` refuse the hard failures.
- Combat: range, wall shots (windows allowed, confirmed against the physics shapes), hits far from the victim,
  hit rate, kill rate, tools held.
- Props: the server keeps ownership of loose parts (seats, vehicles and `VigilClientOwned` left alone).
- Client tripwire: a challenge every 12 seconds with WalkSpeed, jump, hip height and gravity.
- Enforcement: decaying scores, per-minute caps for noisy checks, staff alerts, kicks, a ban ladder for repeated
  kicks, permanent bans for decoys, Roblox's ban API with Vigil's own records as a fallback, trusted players,
  log-only Studio mode, a start-up audit of place settings.
- 74 unit tests, and the Cyrannus adapter as an example.
