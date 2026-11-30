# Changelog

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
