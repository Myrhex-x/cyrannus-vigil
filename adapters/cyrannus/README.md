# The Cyrannus adapter

How Vigil is fitted to Cyrannus: an example of what a game adds around it. Vigil itself is untouched; everything
game-specific is in one start-up script, [`VigilCyrannus.server.luau`](VigilCyrannus.server.luau), which sits next
to Vigil in `ServerScriptService.Security`.

## The start-up script

- **Movement:** the gun kit's run is 20 studs a second, so `movement.walkSpeed = 20`. The dodge (24 studs a
  second for 0.4 s) and the dive (up to 32 for 0.34 s, with a hop) fit inside the default burst.
- **Exempt:** a player who is down or cuffed is moved by others (dragged, escorted), so the movement checks pause
  for them. The game's own moves (teleports, transit, sleep, the menu's deploy, staff commands) need nothing:
  Vigil recognises server-side moves by itself.
- **Trusted:** senior staff and the owner. Their level is read once when they join (reading it can wait on
  Roblox's group service), so Vigil never waits for it.
- **Removals:** kicks only at the start (the owner's choice, 30 November 2026): `ban.repeat_.enabled = false`, so
  a third kick in a day is still a kick. Firing a decoy remote still bans for good.
- **Staff:** alerts, kicks and bans go to `#anticheat-logs` on the Archive server, a channel of their own (the
  game's log channel `anticheat`, forwarded by the website like every game log), and alerts reach every
  moderator in the server as a toast. In Studio the would-be kicks are written too, marked as not done (Studio
  prints game logs instead of sending them).
- **Combat:** who killed someone comes from the game's hit log (the gun kit's culprit), with the creator tag as a
  fallback. The longest gun reaches 1,900 studs, so `combat.maxRange = 2000`.
- **Query:** staff tools reach the running Vigil through a server-only BindableFunction,
  `Security.VigilQuery`: `("status", player)`, `("relevel", player)`, `("exempt", player, detector, seconds)`,
  `("authorize", player, seconds)`, `("unban", userId)`.

## One line in the game's handlers

Vigil checks every prompt trigger and flags what's wrong, whoever handles it. To refuse a bad trigger, a handler
asks first:

```lua
if not Vigil.promptOk(player, prompt) then
	return
end
```

In Cyrannus that line is at the top of the prompt handlers of the city kit (every tagged prompt: shops, stores,
work, loot), the economy, the work stations, passports, NPC conversations, gestures, jobs, the blast doors, the
checkpoint doors and desks, waking a sleeper, the border gate, and the armour and helmet givers.

Hits reach Vigil from the game's hit log, which every weapon already reports to:

```lua
Vigil.observeHit(by, humanoid, tool and tool.Name or what, hitpos)
```

## What the playtests found, and what changed because of them

- **Meshes:** the citadel's wall panels and the quarters' locker banks are meshes whose shape for rays is fuller
  than their shape for collisions. A player standing on a wall's skirting was "flying" (no floor under the ray),
  and one stepping into a locker bay was "inside a wall". Vigil now confirms every ground and wall verdict
  against the physics shapes.
- **Setbacks:** a speed cheat that was set back again and again still averaged 28 studs a second against the fair
  20. From 1.0.0 the player resumed from the setback spot with nothing in reserve; the same cheat managed 16
  (1.2.0 changed how a player resumes: see the trench kick below).
- **Floods:** a remote flooded at 2,400 calls a second was missed, because a call let through by the bucket
  restarted the flood timer. The timer now only resets after a second without refusals.
- **Server state:** the server does see a character's Humanoid state (Running, Climbing, Swimming) once the
  player has deployed; in the menu it's None on both sides.
- **The trench kick (1.2.0):** on a live server a player running and jumping round a bunker in the trenches was
  kicked for "moving too fast" (speed x13, highJump x4). A running jump off a crate or out of a trench rose 9.2
  studs against the 8.9 allowed, and resuming from the setback spot with nothing in reserve turned the studs
  walked while the setback was on its way into one impossible step, so each setback caused the next. Jumps are
  now measured at their real height and from the highest surface the feet passed over; after a setback the checks
  go on from where the player is, with a little kept in reserve for lag, and for a second after it a new
  violation sends a cheat back to the same spot (WalkSpeed 60 made 90 studs in 5 s against a fair 100).
