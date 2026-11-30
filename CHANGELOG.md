# Changelog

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
