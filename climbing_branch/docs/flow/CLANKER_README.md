# Parkourwind-Flow_Moveset_Framework
A modular framework to animate and improve Morrowind's traversal gameplay

## Changes
**No AnimRefresh dependency (v1.3e).** FLOW keeps its pose through a
first/third-person switch itself, from a `playBlended` handler (see
"Poses across a model rebuild" below).

**REQUIRES "Use additional animation sources"** (OpenMW launcher; in
`settings.cfg`, `[Game] use additional anim sources = true`). It is off by
default, and without it OpenMW never loads FLOW's `animations/<skeleton>/`
folders: every move still runs, with no animation at all. FLOW prints a hint
naming the setting the first time a clip is missing.


## Layout

Every FLOW-owned Lua file lives under `scripts/Flow/`. Only the paths the engine
dictates stay at the VFS root:

| at the root | why |
|---|---|
| `FLOW_AMF.omwscripts` | the content file |
| `animations/<skeleton>/` | OpenMW resolves animation sources by skeleton folder |
| `l10n/FLOW_AMF/` | the localisation root is fixed |
| `shaders/` | post-process shaders are looked up by root path |
| `scripts/SharedRay/` | a shared third-party path, so OpenMW merges every mod's copy into one script |

The namespace is not cosmetic. At the old root layout FLOW shipped `main.lua`,
`settings.lua`, `playerAnim.lua`, `core/` and `states/` at the VFS root, and any
other mod shipping a root `settings.lua` would occupy the same VFS path — the
same collision the SharedRay filename version guard exists for.

**`require` resolves against the VFS root, not relative to the requiring
script.** So moving the tree means rewriting every path, and `core/sensor` is
now `scripts/Flow/core/sensor`. Dots and slashes are interchangeable.
`tools/check_requires.py` resolves all of them against the shipped file list;
v0.78b moved the tree without that pass and left 13 paths dangling, which takes
`main.lua` offline before it registers a single handler.

`playerAnim.lua` and `settings.lua` are **modules**, not scripts, and are not
listed in the manifest. Registering a module there loads a second instance that
no `require` ever sees, and `settings.lua` registers its page at file scope, so
the second instance re-registers it.

## Action priority

The lowest available action always wins. Each rung is only reached when the one
below it has refused, so WallJump exists for the case where the top is out of
reach of everything else.

| | rung | gate |
|---|---|---|
| 1 | **Vault** | 18-58% of height, destination not blocked |
| 2 | **Mantle** | to 95%, destination not blocked |
| 3 | **LedgeHang** | hands can reach the lip (78-138% of height), lip above the catch floor, **and the camera not looking more than about 24° down** |
| 4 | **WallJump** (v0.87) | a Jump **press** against a wall, camera looking up, a lip above a hang's reach and within one more body height, once per jump |

Rungs 1-3 are tried while Jump is held, **or** for the whole of a jump the
player started (a press within 0.4 s of leaving the ground, or a wall jump) as
long as forward is held: see *LedgeHang reach*. WallJump is not in that list.
It is tried after it, on a press only, so a ledge any rung can take is always
taken first. The v0.82 WallJump (a brace and a third press, with sideways
boosts) stays parked in `states/experimental/`; v0.87's is a new state.

**The bands overlap on purpose.** The ladder resolves lowest-first, so an
overlap costs nothing and a gap costs a refused move. The reach numbers were
widened across the board in v0.81 - `BASE_REACH` 70→95, `MAX_REACH` 160→200,
`LOW_SCAN_REACH` 55→75, `MIN_VAULT_ANGLE` 78→70°, the wall-jump window
0.45→0.70s and its cooldown 2.0→1.2s, the ledge aim tolerance 16→34 units, the
ladder reach 70→95 and the roll's minimum air time 1.0→0.75s.

Skydive is **not** on this ladder. It is a pose, not a state (see below), so
everything above stays reachable while it runs.

Airborne offers `{ "Vault", "Mantle", "LedgeHang" }` to `StateManager.tryAny`
while it is reaching (above); the first whose `canEnter` accepts wins. Then, on
a Jump press, it offers WallJump. If all refuse Airborne carries on with its
own frame. From the ground Idle offers Vault then
Mantle the same way. Each gate in the table above lives in that state's
`canEnter`.

The camera gate reads the view direction at the screen centre
(`camera.viewportToWorldVector`), which is free of any pitch sign convention
and needs no ray. LedgeHang refuses only a look steeper than about 24° down
(`LEDGE_AIM_SLOPE`); WallJump needs a look about 8° up or more.


## LedgeHang reach

The detector runs **only while airborne**, from the player's current feet, so
anything measured purely as a band above the feet travels upward with the jump.
A window equal to the design band alone (110-130% of height, 30 units) left a
given lip inside it for about two frames, which is why LedgeHang stopped firing
at all.

The window is therefore anchored on the hands and deliberately wider than the
band: `HANDS_FRAC` 110%, `PROBE_BELOW` 32% and `PROBE_ABOVE` 28% give a 77-unit
span at a 128-unit actor, so a lip is caught while rising to it.

The aim test compares the **look direction**, not the height of whatever the
camera ray hit. The absolute form rejected any shot that landed on the wall
below the lip, which is most of them.

### Why it never caught in normal play (fixed in v0.87)

- **It needed Jump held.** The sensors and the ladder ran only while Jump was
  down. A normal tap is released about 0.1 s into the jump, so only a lip
  already in the band at the press was caught. In the engine, a tap at a wall
  hung lips of 130-170 units (actor 116) and nothing from 190 up.
  Now a jump the player **started** reaches for its whole flight while forward
  is held: a press within `JUMP_INTENT_WINDOW` (0.4 s) of leaving the ground,
  or a wall jump. A walk off an edge does not reach, and holding Jump still
  works as before. Setting: *Grab Ledges Without Holding Jump* (on).
- **The camera gate was too strict at a distance.** It allowed the look to
  drop only 34 units below the lip, which is about level at arm's length, so a
  ledge looked down at from a step away was refused. It is now a slope:
  refused only past about 24° down.
- **The wall probe passed over low lips.** It ran at hand height only, so a
  lip below the hands was never seen, and the lip test then used a fixed
  92-unit depth. It now tries hand, chest and waist height and tests the lip
  just past the wall it hit (`WALL_PROBE_FRACS` in `core/optional/sensor_ext.lua`).

The band itself is unchanged: 78-138% of height, chin to arm's length above the
head.

## Proud lips and the climb from a hang (v1.3)

A lip that stands proud of the floor behind it - a dock's rail or rope bar,
a post or piling top, a cleat, a trim board - is climbed **over**: Mantle
keeps the finish at the lip's height and the body drops onto the floor
behind, when that floor is above the start (from a hang: above the hanging
feet; from the ground: 40 or more) and no more than 160 below the finish.
Before, a hang on a dock rail refused every climb with "floor too low", and
there was no other way up.

On the way up, LedgeHang leaves a lip it could not climb from the hang spot
(`MantleState.climbableFrom`, the full destination check with no refusal
memory and nothing logged, cached per lip for 0.25 s): Vault and Mantle,
tried first every frame, get the rest of the jump to take the spot from
higher up. Falling, the lip is caught anyway.

Measured on the vanilla dock pieces (`flow_dock`, Ledge Hang on and off, a
standing jump with Jump held): of the hangs whose climb was refused, 5 of 5
before, 1 after - an `ex_hlaalu_canal_01` wall with only the ground 147 down
behind it, which is right.

## WallJump (v0.87)

A transition, not a climb: it gets the player from a wall up to a ledge that a
hang cannot reach, and the hang or the mantle does the rest.

**When.** In the air, against a wall (at waist or chest height, within a hand
of the body, facing into it), press Jump with the camera looking up. There must
be a lip above a hang's reach (above 138% of height) and no more than one body
height above that, with room on top and room above the head. A featureless
wall is refused, or repeated presses would climb it. Once per jump: re-armed by
the next confirmed landing.

**How.** The mechanic is Air Jump's (Double Jump, Nexus 57563): an invisible
pad is placed under the feet for a moment so the engine sees the player
standing, and the engine's own jump fires off it. Real physics and collision,
the player's own jump height; nothing moves the player along a scripted arc.
FLOW's pad is its own mesh, `meshes/flow/wall_pad.dae`: a 32 x 32 x 10 box
under a node named `Collision`, which OpenMW collides with and does not draw.
Air Jump has no licence file, so none of its files are used.

**Off the wall, not through it (v0.88).** The brace puts the hands on the
wall: in `pwwalljump1` they reach 28 units ahead of the body's centre in third
person and 39 in first person, and the first-person head moves 16 units
forward with them (measured from the `.kf` files over the real skeleton). The
body's collision box is about 29 units deep each way. So the press:

- holds the body with its **collision box 11 units off the wall**, moved
  straight out along the wall's normal, never further back than the room
  behind allows (rays at four heights). The facing is not changed: turning the
  body would turn a first-person view with it;
- **zeroes forward and side movement** for the whole state. The override kept
  whatever was held, so W walked the body into the wall while it stood on the
  pad;
- places the pad under that **held spot**, its top half a unit below the feet.
  Until v0.88 it went under wherever the body was when the event was sent; a
  body still falling passed the pad's top before it appeared and stood 6-8
  units inside it, and the engine pushed it out, sideways where the wall
  allowed (measured in OpenMW 0.52);
- uses a pad **smaller than the body's footprint** (it was 60 x 60), so it is
  always wholly under the feet: it never reaches into the wall or into the
  geometry around them, and the third-person camera cannot catch on it.

The wall contact is measured from the collision box too
(`Body.collisionHalfWidth`: the skeleton's Bounding Box, 29.3, scaled by the
race's weight). `getBoundingBox()` is the drawn model's box, about 20 x 7 for a
standing player: a body touching a wall at an angle touches it with a corner
of its box and was refused as "no wall at the body".

| time | what happens |
|---|---|
| 0 | the press: skill check, body held still, pad placed under the feet at that spot, `pwwalljump1` |
| 0.10 s | hold released, so the feet settle on the pad |
| about 0.15 s | the engine reports the feet down; Jump pressed for it (at 0.22 s at the latest) |
| 0.22-0.27 s (measured) | lift-off: pad removed, controls back, `pwboostup` over the rise |
| 0.45 s | the latest the controls are ever held (`BRACE_LIMIT`) |

The press waits for the engine to see the feet on the pad: a teleported actor
is never reported on the ground, so a fixed delay either pressed too early (no
jump) or held the controls too long.

A brief Acrobatics boost (+60) is applied for the kick and removed 0.3 s after
lift-off, so the second jump is a bit higher than a normal one. The whole
flight after a wall jump reaches for ledges with forward held.

**The riskiest and dearest move in the set** (fatigue 14, risk 1.6). A
stumbled wall jump still jumps, but without the boost and without reaching:
the kick slips and lands as a Stumble.

Every pad is removed at lift-off, and by the backend after 1 s whatever
happens; pads in a save are removed on load. Setting: *Wall Jump* in the
States group. `I.Flow.getWallJumpRefusal()` says why the last press was
refused.

## Animation assets

`Anim.verifyGroups` probes every configured clip at startup and logs the group
**and its named text keys**, because a group that exists while its start key
does not is unplayable and completely silent. Read that block in the log before
diagnosing an animation.

Every clip in the shipped `.kf` sets is keyed `start` / `stop`. An earlier pass
claimed otherwise and set Mantle, LedgeHang and left-Shimmy to `startxw` /
`startgf`; those are not keys, they were an artifact of reading the binary with
a regex that ran past each string's length prefix into the next string. Read
`.kf` strings length-prefixed, or just read the verifyGroups log.

`tools/check_anims.py` is the mechanical version of that probe: it reads the
text keys out of every shipped `.kf` length-prefixed, pulls the group names out
of `playerAnim.lua`, and reports any slot with no playable clip on some
skeleton. Each `variants` direction is its own slot, because up, down and idle
are different clips rather than alternatives.

**Skeletons do not fall back.** Third person loads `base_anim.nif`, or
`base_animkna.nif` for beasts, plus `base_anim_female.nif` for non-beast
females. First person always loads `base_anim.1st.nif` and adds
`base_animkna.1st.nif` or `base_anim_female.1st.nif`. A group is therefore
only playable for the players whose own set declares it, and an undefined group
is a silent no-op. `resolveGroup` filters a list of interchangeable clips by
`animation.hasGroup` for that reason, caching the answer and dropping the cache
when the playBlended handler sees the view change, since a POV switch changes
the answer.

Measured clip lengths, used to set state durations, animation speeds and blend
times. As of v0.79 every set agrees, which it did not before:

| clip | length |
|---|---|
| `pwwalljump1` (brace) | 0.333s |
| `pwvault1/2/3`, `pwmantle1/2/3` | 0.40s |
| `pwboostup`, `pwboostbkl/r`, `pwropeidle`, `skydivel/r` | 0.50s |
| `pwladderidle` | 0.833s |
| `pwropeup/dwn`, `skydivefwd`, `dbsfall`, `dbsdive` | 1.00s |
| `pwroll1`, `pwwallhangidle` | 1.067s |
| `pwfalling` | 1.50s (loops 0.033-1.467) |
| `pwrun1` | 1.50s |
| `pwladderdwn` | 2.50s |
| `pwladderup` | 2.867s |
| `skydive1` (windup) | 9.967s, `release` at 5.967 |
| `skydive` (idle) | 2.867s, loops 10.533-13.333 |

Shimmy is keyed `pwshimmyl1`/`pwshimmyr1` in the three third-person sets and
`pwshimmy1l`/`pwshimmy1r` in the three `.1st` sets. Both spellings are listed
as interchangeable so either POV resolves.

`pwwalljump2` was removed from every set and is no longer referenced.
`pwropeup2` is gone with the last `xClimbing1kna.kf`; nothing played it.

**`dbsdive` was re-cut in v0.82** from 1.967s with `loop start` / `loop stop` to
a flat 1.000s with start/stop only. That silently unplayed Dive's loop and land
passes, which named those keys - and is why `tools/check_anims.py` now verifies
the keys a slot names and not just that start and stop exist.

**One group, one file per folder.** Every `.kf` in `animations/<skeleton>/` is
added as an animation source, so a group defined in two files in the same folder
resolves by load order rather than by intent. Resolved in v0.81-82 by deleting
the `xclimbing1.kf` / `xClimbing1kna.kf` duplicates; no folder now declares a
group twice.

A state that ends before its clip cuts the animation, because leaving the state
cancels the group. Visible time is `min(state window, clip / speed)`:

| state | window | clip / speed |
|---|---|---|
| Vault | `0.45 + dist/500 + 0.06` ≈ 0.71s | 0.40 / 0.8 = 0.50s |
| Mantle | `max(0.58, rise/200) + 0.06` ≥ 0.64s | 0.40 / 0.7 = 0.57s |
| Roll | 1.07s | 1.067 / 1 = 1.07s |
| WallBoost | 0.52s | 0.50 / 1 = 0.50s |
| Stumble | 1.00s | 1.00 / 1 = 1.00s |
| Knockdown | 1.50s | 1.50 / 1 = 1.50s |

Skydive is not in this table: it is a pose with no state window, and it
resolves on its own clip keys.

Shimmy is the exception: it ends on travelled distance, not a clock, and hands
back to LedgeHang after each 30-unit step, so only as much of the 1.07s clip
plays as one step takes.

**Priority.** The engine plays its jump at `PRIORITY.Jump` (4) and locomotion at
`Movement` (5). Equal priority in all four bone groups means *neither* animation
is visible, so a default of `Jump` ties the engine mid-air and loses on the
ground. The default is `Weapon` (7); committed poses use `Block` (8).

**Blending.** `animations/*/xParkourwind1*.yaml` carries the blend rules. A
blend longer than about a third of the clip never fully asserts, and these clips
are short, so the wildcard base is 0.25s with shorter bottom-most overrides per
group. Bottom-most rule wins. The overrides are sized against clip length
*after* `speed`, which is why mantle's 0.4s clip gets 0.18s and vault's gets
0.13s.

## Fatigue and stumbles (v1.3)

`core/skill_check.lua` holds the only cost and risk numbers. Two parts:

**The drain is the skill.** Every move costs fatigue:

```
cost = base x skill factor x (1 + encumbrance/capacity) x Fatigue Cost
skill factor = 1.5 - (Acrobatics + 0.5 x (Agility - 50)) / 100, kept in 0.4..1.5
```

So Acrobatics 50 (Agility 50) pays the base, 100 pays half, 5 pays 1.45x; a
full pack doubles it.

**Low stamina only raises the stumble chance** by default. With the setting
*Low Stamina Denies Maneuvers* on (off by default), a move the player cannot
pay for is refused instead; *Fatigue Cost* 0 makes every move free either
way. The gate is in `StateManager.setState`, after the target's `canEnter`:
a move is refused for fatigue only when it had somewhere to go.

The deny sound (setting *Denied Move Sound*, off by default) is for one
thing: a climb up from a ledge hang that was refused (no room over the top,
or too tired with the gate on), once per press.

**A stumble is a critical failure, a roll.** A move that is paid for always
happens; then:

```
chance = (0.01 + 0.30 x (1 - fatigue/max)^2)   -- read after paying
         x move risk x Luck factor x (1 + encumbrance/capacity) x Stumble Chance
Luck factor = 1 - (Luck - 50)/100, kept in 0.5..1.5;  capped at 90%
```

Full bar 1%, half 8.5%, a quarter 18%, empty 31% (Mantle, Luck 50, unloaded);
never more than 90% however the settings and stats stack.
Acrobatics is not in the chance: it works through the drain.

| move | base fatigue | risk |
|---|---|---|
| LedgeHang, Roll, Ladder, Skydive | **exempt** | 0 |
| Shimmy | 2 | 0.4 |
| Vault | 5 | 0.6 |
| Mantle | 10 | 1.0 |
| WallBoost | 10 | 1.2 |
| WallJump | 14 | 1.6 |

The stumble plays out as before: `pwfalling` takes over while the player is
still in the air, and the landing is a `Stumble` from that move's set
(`Plan.BOTCH`). A stumbled wall jump still jumps, but without the boost and
without reaching.

Chance lives in the stumble roll and nowhere else: whether a move is offered
(`canEnter`) and whether it is affordable are deterministic, so the priority
ladder stays predictable. The roll goes through `SkillCheck.random`, which the
sims replace. The landing check for falls (below) is unchanged.

## Move sounds and camera tilt (v1.3)

`core/sfx.lua`: files in `sound/flow/`, several per move, picked at random
without repeating the last one, with a +-4% pitch spread. Played by
`StateManager.setState` on entry (Vault, Mantle, Roll, WallJump, WallBoost,
Stumble: `fall`; a skilled clean skydive landing rolls), plus `dismount` on
letting go of a ledge and `walljump` on the kick off a hang. Ledge hands
alternate `ledge_l*` / `ledge_r*`: one for a catch, one per shimmy step,
nothing on a step's hand-back. Non-positional (`openmw.ambient`). Settings:
*Move Sounds*, *Move Sound Volume*, *Denied Move Sound*.

`core/cam_tilt.lua`: first person only, setting *Camera Tilt*. The view dips
9 degrees (and leans 15 left) over a mantle, and tips 32 degrees down and back
up through a landing roll. A vault follows its clip (`camTilt` in playerAnim's
Vault entry, set when the clip is picked): `pwvault1` leans 10 degrees left
with a 2 degree dip, `pwvault2` goes over straight with a 4 degree dip,
`pwvault3` leans 10 degrees right with a 1 degree dip - the direction each
clip's body leans in its keyframes (head roll -60 / ~0 / +75). Extra pitch
and roll are written only while a tilt runs and set back to 0 after. Note
the engine's sign: a positive extra roll leans the view LEFT.

## Vault and Mantle need movement (v1.3)

`core/moving.lua`, setting *Vault and Mantle Need Movement* (on): a direction
held (any but straight back) and `types.Actor.getCurrentSpeed` above 0. The
speed alone is not enough: the engine's speed factor includes the jump's
upward part, so on the press frame a player standing still reads as moving.
Ledge catches, the climb up from a hang and the climb out of water are not
gated. WallJump takes forward held into the wall instead of the camera
pitched up (looking up still works).

## Air poses: Skydive and the botched fall

`core/air_pose.lua` owns two cosmetic poses. **They are not states.** Airborne
stays active and keeps resolving the priority ladder, so a skydive can still be
interrupted by a vault, a mantle or a ledge. Nothing in that file moves the
actor: no teleport, no lerp, no backend event, and a marker enforces that.

**Skydive.** Arms by itself after 1.2s airborne, while **falling** faster than
300 u/s, with 1200 units of air below, once per airborne period. Not grounded
is not falling: a Levitate spell, a hookshot hang, a rider placed every frame
are all airborne and still, and before v0.86 each of them skydived 1.2s in and
landed as a knockdown. Until the fall starts the arm stays open rather than
spent, so a levitation that ends over a drop still skydives. Jump controls stay native throughout and **a jump
press cancels it**. The only mechanical effect is +250 Acrobatics and +150 Jump,
through `Owned`, so a save taken mid-skydive is undone on load.

**Water also cancels it, and owes nothing** - no knockdown, and no stumble left
waiting for a botched manoeuvre. Swimming is never `isGrounded`, so without that
test the pose rode out the swim and knocked the player down on reaching the
shore. The test costs no ray: `cell.waterLevel` is a flat number and
`position.z` is the feet, so the compare fires at the surface, earlier than
`types.Actor.isSwimming` turns true, and both are checked. Note that
`AnyPhysical - Water` on a ray *excludes* water, which is the opposite of
detecting it - useful for a short ground probe that should not treat a surface
as footing, not for finding water.

`xSkyFall.kf` splits the move across **two groups** as of v0.82, which is what
makes the hand-over smooth: `skydive1` is the windup, and `skydive` is a
separate looping group with its own `loop start` / `loop stop`. Before the
split both halves were `skydive1` played with different keys, which needed a
forced replay of the group already playing.

The windup runs from `skydive1: start` to the author's own `skydive1: release`
key — 5.47 seconds of clip — played at whatever speed makes that take the
**Skydive Windup** setting, 3.0s by default. The key is read at runtime with
`animation.getTextKeyTime`, so moving it in the `.kf` retunes the mod without a
code change. After release the pose switches to `skydive`, and the movement keys
pick `skydivefwd`, `skydivel` or `skydiver` — pose only, no velocity of their
own.

**The botched fall.** `pwfalling`, looping, shown while a failed skill check is
outstanding and the player is still in the air.

## The landing you did not choose

### Stumble sets by state (v0.88)

A botched move lands in a set of clips fixed for **that move**, drawn at random
the way Vault and Mantle draw theirs, never the same opening clip twice
running. The sets are one table, `Plan.BOTCH` in `core/fall_plan.lua`:

| move | fail | severe | high skill |
|---|---|---|---|
| Vault | 1c, 1a, 1b (forward over the obstacle) | 1ds | 3es, 1a, 1b |
| Mantle | 1c, 1a, 1b, 2c (onto the top, or back on the heels) | 1ds, 2ds | 3es, 1c, 2c |
| WallBoost | 2c, 2a, 2b (kicked back off the wall) | 2ds | 3es, 2a, 2b |
| WallJump | 2c, 2a, 2b, 1c (the kick slips) | 2ds, 1ds | 3es, 2c |
| Shimmy | 2c, 2a, 2b (loses the ledge) | 2ds | 3es, 2c |

Every one is followed by `pwfall1up`. Edit the lists freely; a clip the
skeleton lacks is skipped, and a move with no set, or none of its set on this
skeleton, falls by the bearing as before. Falls with no move behind them (a
drop, the engine's knockdown, a skydive) still go by the travel bearing, and a
straight one now draws from all three sides of its file instead of always the
`c` clip.

Until v0.88 every botch went by the travel bearing at touchdown, which after a
vault, a mantle or a wall boost is nearly always "straight": six botched
mantles in a row played `pwfall1c` six times (OpenMW 0.52). With the sets:
1b, 1c, 1b, 2c, 1c, 1b; and for six vaults 1c, 1a, 1c, 1b, 1c, 1b.

The move is recorded by `SkillCheck.botch(move)`; Stumble reads it
(`SkillCheck.botchSource()`) before clearing the botch, and Airborne passes it
on for a botch that lands later (WallJump, Shimmy).

`states/stumble.lua` is one state with two presentations:

| kind | clip | length | priority | when |
|---|---|---|---|---|
| `stumble` | `dbsfall` | 1.00s | FLOW_MAJOR | a botched manoeuvre |
| `knockdown` | `pwfalling` | 1.50s | **Scripted** | landing a released skydive |

Both hold the movement override and zero the controls for the clip's length,
then return to Idle. A skydive landing is checked **ahead** of both the botch
and the roll: it is the end of the fall, not a manoeuvre to recover from.

**There is no Lua setter for an engine knockdown.** `types.Actor.canMove()` only
reads one, and nothing in `openmw.types` sets it. So this is a held-controls
equivalent, which has the advantage of not depending on the fall damage landing
hard enough — and the skydive's +250 Acrobatics means it often would not. The
`Scripted` priority is what puts the pose over whatever the engine is doing,
including its own knockdown if the fall does trigger one.

`Scripted` is used here as a **uniform** tuple, which `core/anim_priority.lua`
warns against everywhere else. It is safe in this one place: the tuples the
engine builds constantly are shield (`Block`), torch (`Torch`) and hit (`Hit`),
and it never plays at uniform `Scripted` — only mwscript `PlayGroup` and other
mods' scripted animations do.

## Ladder: root-motion climb (prototype, 2026-12-22)

`states/ladder.lua` has two climbs. **Root** (human, the `xrootCLIMB.kf` clips
present, Feel setting "Ladder: Root-Motion Climb" on; first or third person) is
the Rope Arrow / Hookshot mechanic; **tween** (beast races, otherwise) is the
old backend move. The beast `xrootCLIMBkna.kf` is not shipped: its stray
`pwladderdwn: loop stop / stop` keys broke the tween's own `pwladderdwn` on
beast races, and its travel is on the pelvis. `docs/flow/ladder-animations.yaml`
lists every group the ladder plays, with timings and keys.

- **Tilt.** The entry ray's hit normal gives the ladder's up-tangent
  (`t = up - n*n.z`); the actor is pitched to it (`-asin(t.z)`). Vanilla's
  three ladders are planar (`ladder_tilt_survey`: 90, 59.9, 44.8 deg; normal
  and two-hit readings agree). Re-read on the probes, only within 20 deg of the
  entry normal (a ray clipping a rung is not the face).
- **Snap.** The 28-unit gap is kept at the feet; on a leaning ladder the face is
  closer there than at the chest. Probe reach grows by the lean
  (`horizontal / vertical` of the tangent). The entry probe (setting on) is one
  ray from chest height down to knee height at full reach: it finds a vertical
  ladder as the chest ray did and a leaning one whose chest-height face is out
  of reach, at one ray a probe.
- **Speed.** Levitate (the suspend trait's 200) is brought to the magnitude whose
  flying speed is 110 (Npc::getMaxSpeed, GMSTs at run time); the clips play at
  110 / root speed. Root motion drives it with "player movement ignores
  animation" off, the controls with it on: 110 along the ladder either way.
- **Up** = movement +1 (`dbsladderup`). **Down** = movement -1, still facing up
  the ladder (`dbsladderdwn`): the engine keeps a back command's root only if
  the clip travels backward (-Y). A descent seen to rise (a forward-rooted
  clip) switches to `LadderUpper` (torso and arms) over the engine's WalkBack
  legs, logged once.
- **Top.** From the ladder object's box (rays pass between rungs): when the
  crown is within 25 of its top, a floor past the top edge (stepping out past
  the ladder's own rails) with headroom is stepped onto. None: hold. Above the
  box top + 20 for any reason: let go.
- **Bottom.** Feet within 10 of a floor going down. Below the box foot: let go.
- **Jump** lets go: free fall (Airborne). From a leaning ladder it first steps
  out by (height over the foot x lean + 45), so the fall clears the rungs.
  **Jump + left/right**: a short hop to that side, WallBoost's arc with
  `{apex = 40, speed = 130}` (a wall boost: apex 160, 448 u/s), about 60-80
  units out. Sneak lets go.
  After any let-go or step-off, 0.8 s with no re-grab (Ladder) and no grabs
  (Airborne `suppressGrabs`, Idle's jump-mantle).
- **Camera.** Never forced: the player's own first or third person, mouse look
  free, through `core/view_split.lua` (see "The look split" below), from the
  state's `frame()`. Leaving the climb, the body turns to the look. **First
  person:** each time movement starts the view turns along it over 0.3 s (up the
  ladder = the actor's own pitch, so the arms are in view; down = the mirror,
  at most 70 deg) and the climb starts after. Going down it eases into a peer:
  extra yaw 20 deg left, extra roll 10 deg (head tilted left), setting "Camera
  Tilt", first person only like `core/cam_tilt.lua`. Pitched straight up,
  `rotation:getYaw()` is gimbal-locked: the yaw is never read back, only held
  (yawChange 0 after the entry snap).
- **Cost.** Per frame: pitch, movement and the camera extras. Rays every 0.1 s.
- Engine scenario `flow_ladder.lua` (33 / 36 checks on the three ladders in
  third / first person, `FIRST = true`), sims `test_ladder_root.lua`.

## Climb: free climbing (2026-12-26 branch, merged 2026-12-27)

`states/climb.lua`, carried over from the standalone BOTW Climbing mod: the
climb key (G by default) at a wall, or Jump at one (in the air, or at the top
of a jump made with Forward held), takes hold; any steep surface, any
direction. Settings group "Climbing" (13) and the `stateClimb` switch.

- **Steering.** Levitate (the trait's magnitude is a function: enough fly
  speed for the climb speed after Speed, load and other Levitate), and every
  frame the body is turned exactly along the wanted velocity
  (`core/climb_drive.lua`, from `frame()`). A spring holds the collision box
  at its exact distance from the wall plane (`core/hull.lua`: the box does not
  turn, so the distance depends on the wall's normal).
- **Sensing** (`core/climb_sense.lua`, from `update()`): a five-ray fan of
  sphere casts on the wall (every update while moving; every 0.1 s hanging
  still), inner and outer corners (it climbs round them), overhead bumps
  (stands clear), the floor going down, the top going up (10 Hz). At the top:
  a short ledge hang, then FLOW's Mantle; where Mantle refuses, its own way
  over (also onto narrow ledges). `core/lip_find.lua` is the same look
  `I.Flow.findMantle` takes.
- **Ways off.** The climb key, Sneak, Jump (setting): Airborne, no grab for a
  moment. Down onto ground: Idle. No fatigue left: the grip goes, then a
  cooldown. Fatigue drains while moving, scaled like other moves.
- **Camera.** The player's own (first or third person), through the look split
  below. The climb clips (`botwclimb.kf` + `.yaml`) are in the `.1st` folders
  too, so the arms climb in first person. Leaving into the air or onto the
  ground, the body turns to the look (pitch clamped within 26 deg of level);
  into a Mantle or a hang it keeps facing its wall.
- **First Person: Body Tilt** (setting, experimental, off by default). The
  first-person arms turn with the body (pitch x 0.75), so on a vertical wall
  they point up out of a level view. At 30 or 45 deg the body points that far
  off the wall's inward normal, toward the motion along the wall, and moves
  forward at the speed whose share along the wall is the climb speed
  (`Drive.apply`'s `pitchCap`, `wallN`); the rest presses into the wall and the
  wall's collision turns it into the climb (SahJop's "always forward, tilt
  toward where you're going", 2026-12-26). Measured off the wall, not off
  level: tilted off level, the way down a wall leaning back 20 deg crawled at
  24 u/s (harness). Levitate is sized for climb speed / sin(cap). Not tried on
  trim, ledges sticking out or overhangs: the hull rests on the wall there.
- **Animation.** "Hybrid" (default): the clip on the upper body, the legs under
  the engine's levitation clip (Jump priority). "Full body" needs "player
  movement ignores animation"; a climb the clip stops is noticed and Hybrid
  latched for the session.
- **Saves.** A save on a wall keeps the wall's direction and the view mode; the
  load takes hold again (the engine's camera starts in first person on a load).
- **Cost** (harness, 2026-12-27, per update on a wall): see the merged-branch
  report. The bounds are cached per cell kind and scale; the fan's tables
  are built once.
- Sims `test_climb.lua`; engine scenario `flow_climb.lua` (harness).

## The look split (core/view_split.lua)

For a state that flies the body (Climb, the Ladder's root climb). A levitating
actor moves along its own facing, pitch included (movementsolver.cpp), so the
state owns the body's pitch and yaw; the player keeps the view.

- **Mouse.** Once a script writes `controls.pitchChange / yawChange`, its
  value replaces the mouse's turn, and the engine hands the mouse's turn back
  in those fields (actors.cpp `updateLuaControls`). `ViewSplit.read()` takes it
  into the look, BEFORE the state writes its own.
- **View.** `ViewSplit.show(bodyPitch, addYaw, addRoll)` sets the camera's extra
  pitch to the look minus the body's pitch for this frame (with the change
  just written) and the extra yaw to the look's offset from the body.
- **Where.** Both from the state's `frame()` (onFrame): the engine's frame is
  onFrame, mechanics and physics, the camera, then onUpdate, so these are the
  last word for this frame's view. omw camera.lua zeroes the extras in its
  onUpdate and CamTilt writes after it: the split ADDS its part, and takes its
  own part back out if nothing zeroed it since.
- **Modes.** Preview and Vanity turn the camera with the mouse and do not follow
  the body; Static is someone else's: there the split reads and shows nothing.
- **Arms.** The first-person arms turn by the body's pitch x 0.75
  (npcanimation.cpp), not the view: on a vertical wall they point up out of a
  level view. Look along the climb to see them.
- `ViewSplit.finish()` returns the look and its yaw offset for the state to turn
  the body to on the way out (one write, `StateManager.onNextFrame`).

## Slopes: lean, Slide, skid (2026-12-14)

`core/slope.lua` checks the grade 4 times a second from FLOW's own position
(no rays) and owns the Speed share (modifier for a boost, clamped damage for a
penalty, both through `Owned`).

| Ground | What plays | Speed |
|---|---|---|
| 5-12 deg down | `pwleandwn` on the torso (pose, Idle) | up to +7% |
| any uphill past 5 deg | `pwleanup` on the torso | down to -12% |
| 12 deg+ down, 2 checks in a row, moving forward | `Slide` state | +7% to +40% on the cubed curve |

**Lean.** `Anim.setPose("SlopeLean", "up"/"down", true)`, mask `Torso` (from
`Bip01 Spine1`, so the arms keep swinging), priority `AnimPriority.LEAN`
(Hit on the torso: under Weapon, so a drawn weapon or torch takes it back).
Only in Idle, and only if the pose slot is free or already the lean.

**Slide** (`states/slide.lua`, overrides movement). Severity =
((grade - 0.21) / 0.57)^3 + 0.04 per second on steep ground, capped at 1:

| Severity | Clip |
|---|---|
| 0 | `pwstagger1` |
| 0.25 | `pwstagger2` |
| 0.5 | `pwstagger3` |
| 0.8 | `pwskid1` |

- One step per check. Before each step up, a stumble roll
  (`SkillCheck.stumbleChance`, moves `SlideStagger2/3`, `SlideSkid`; no
  fatigue, off with Stumbles off). A failed roll plays `falling` looped over
  the whole body (the tumble) instead, and ends in a `Stumble` with the
  `Slide` botch set once the ground is flat (or after 8 s). A tumble that
  leaves the ground botches into Airborne.
- Staggers follow the keys: released, turned away (2 checks under ~10 deg) or
  Jump gives Idle at once.
- The skid carries on with no key (movement written as 1); Jump or Sneak ends
  it; 2 flat checks play `pwskidout` once (stands for 1.23 s), then Idle.
- The clips' playback is run speed / root speed (`Anim.SLIDE_ROOT`), set on
  each check with `animation.setSpeed`. With "player movement ignores
  animation" off (default) the root motion carries the player at that speed;
  on, the controls do. Measured 1.05-1.08 x run speed both ways.
- The stagger clips' root stalls ~0.3 s per cycle (authored), so a check
  without a reading keeps the last grade in the Slide, for up to 1.5 s.
- Beast races: no Slide (the kna export has its travel on the pelvis, so with
  root motion driving the player would stand still); lean and speed only.
- Settings (Feel): Slope Momentum, Steep Slopes: Stagger and Skid.

## Writing a state

`states/base_state.lua` is the contract. In short:

```lua
local Vault = BaseState.new("Vault", {
    overrides = "all",          -- nil | "movement" | "all"
    suspend = true,             -- Levitate against gravity
    teleports = true,           -- backend moves the actor
    anim = "oneshot",           -- nil | "oneshot" | "loop"
    sensors = { forward = true, ledge = true },   -- run while jump is held
})
function Vault:canEnter(payload, from) ... return plan or nil end
function Vault:enter(plan, from) end
function Vault:exit(to) end
function Vault:update(dt, sync, input) return "Idle", payload end
```

- **Refuse in `canEnter`, never in `enter`.** It runs before the current state
  exits, so a refusal changes nothing. Plan the move there (trajectory,
  destination probes) and hand the plan to `enter`, which only commits.
- **Pass data as a payload,** not through another state's module. `return
  "Shimmy", { lip, normal, dir }` reaches `Shimmy:canEnter(payload)`. A state
  never needs to `require` the states it routes to.
- **Offer several targets with `StateManager.tryAny(list)`**, lowest first, and
  `return` if it took one. That is how Airborne's ladder is built.
- **Sensors are opt-in.** `main.lua` runs `Sensor` / `SensorExt` only for the
  active state's `sensors` trait and only while jump is held (always in debug
  mode). Anything else reads a cleared result.

## Sharing the player with other mods

Mods that take hold of the player (a mount, a boat's helm, a caravan, a
grappling hook) leave the actor **not grounded for as long as they hold it**,
because they place it every frame and the engine skips a placed actor's physics
step. FLOW reads not grounded as a jump in progress, so unasked it ran the
airborne ladder on a rider: the mount's jump, which is the same key, grabbed a
ledge off the saddle; a caravan passenger LedgeHung on the howdah; a falling
mount played Skydive and landed as a knockdown; and the Jump that drops a
hookshot hang chained into a FLOW grab.

So FLOW publishes `I.Flow`, and a mod that holds the player stands it down:

```lua
if I.Flow then I.Flow.yield('MyMod') end    -- BEFORE writing the override flag
...                                          -- the hold
if I.Flow then I.Flow.resume('MyMod') end   -- after releasing it
```

| member | |
|---|---|
| `version` | `5` (v1 had the members above `thrown`) |
| `yield(owner)` | stand down to Idle now, and stay there until every owner resumes |
| `resume(owner)` | release this owner's yield; an owner that never yielded is a no-op |
| `isYielded()` | any owner holding |
| `getState()` | the active state's name |
| `slope()` / `setSlope(v)` / `resetSlope()` / `setStumbleRoll(fails)` | tests: slope state (`state`, `grade`, `severity`, `slide` mode, `lastRoll`); switch it; force the Slide's stumble rolls to fail |
| `findMantle(data)` / `mantle(data)` | v6, for a mod holding the player against a wall (Rope Arrow at a rope's top). `findMantle{ yaw }` (world yaw in radians; the facing if absent) looks without changing anything, also while yielded: `core/lip_find.lua` (the hang's lip probe, then the ground sensor, the same look Climb takes at the top of its wall), then Mantle's own destination check from where the player is; returns `{ ledge }` or nil and a reason. Only the Mantle setting gates it. `mantle(plan)` enters Mantle on that lip, vouched like a hang's (Mantle's entry checks still run); with no `ledge` it looks first. Refused while yielded: let go, `resume`, then `mantle`. Returns true, or false and a reason. |
| `thrown(data)` | v5: another mod has put the player on the ground hard (WhyWalk: thrown from a mount); FLOW plays the fall. `data = { bearing, impact, highSkill, source }`: `bearing` is the world yaw the body travels, in radians (`math.atan2(dx, dy)`), `impact` 0..1. Planned like a knocked-down landing, by direction: high skill and impact under 0.66 tumble, otherwise a fall and getting up; 0.66 and over is the severe fall. Returns true when FLOW took it, false while yielded. |

A script that cannot depend on the interface, a global one for example, sends
`player:sendEvent('Flow_Yield', { owner = 'MyMod', yield = true })` and the same
with `yield = false`. `Flow_Thrown` with the same table as `thrown` does the same as the
call (no answer comes back).

- **Yield before writing `overrideMovementControls`.** The flag is one value
  shared by every mod. Standing down releases FLOW's own hold on it, and that
  write has to land before the holder's, not after it.
- **Per owner.** Two holders, such as a caravan journey begun from the saddle,
  release in either order without releasing each other.
- **Not saved.** Every holder re-takes the player on load through its own
  restore path, and a stale yield would switch FLOW off for good.
- **A jump held across the hand-over is not a request.** When the last owner
  resumes, jump reads as released until the key is actually let go.
- While yielded FLOW keeps `EngineSync` current, so its first frame back reads
  the actor as it is.

WhyWalk (Core, Boats, Caravans) and Hookshot ship this integration. Hookshot
yields for the pull, swing, launch, landing and hang, but **not while
tethered**: there the player walks, jumps and vaults freely.
`tools/sim/test_interop.lua` emulates each of them as its source shows it
holding the player.

## Implementation notes

Constraints that span two files, where nothing else connects them. Everything
else lives in `RESEARCH.md`.

- **A probe never starts on the surface it came from** (`Geom.SURFACE_LIFT`,
  2 units). A ray that starts exactly on a collision surface hits that
  surface at distance 0: cast up from a block top it reports the block, normal
  (0,0,-1). The sim's boxes did not, so this passed every test. On real
  geometry in OpenMW 0.52 every headroom and lip-clearance probe found its own
  floor, and every vault, mantle and ledge grab was refused. `tools/sim/mock.lua`
  now hits a surface a ray starts on (`surfaceStartHits`), as the engine does.
- **SharedRay says where to look; a physics ray says what is there.**
  SharedRay is a rendering ray, so its normal is a visual triangle's. On a
  carved face (`ex_dae_wall_512_01`) it read (0.93, -0.36, 0.08) where the
  collision is (0, -1, 0), and a wall met head-on was refused as "Bad Angle".
  `core/sensor.lua` re-casts a level physics ray to the hit and uses that. A
  pixel with no collision behind it is not a wall.
- **The hang lets go of a ledge it has lost.** LedgeHang snaps once and holds
  the player with Levitate. After a teleport (a Recall scroll, a script) or
  with the lip gone, it held a floating player with every control overridden.
  It now checks every 0.25 s that the player is where the hang put them and
  that a lip is still under the hands, and falls back to Airborne if not.

- **`global/flow_amf_backend.lua` cannot raycast.** `openmw.nearby` is a
  local-script module and does not exist in the global context; requiring it
  there stops the whole backend loading. Ground detection for every move is
  therefore done player-side, by the state, watching `syncData.isGrounded`.
- **`Sensor.registerSharedRay()` must be called from `main.lua`'s `onActive`,**
  not at file scope. Only by then has every player script loaded, so
  `I.SharedRay` is whichever copy won the version race. At file scope it worked
  only by load-order luck. `Anim.registerRebuildRestore()` is called there too
  and registers once however often `onActive` runs.
- **A version guard does not guard interface shape.** Nine mods bundle a
  `SharedRay_v2`, all declaring version 2, so the first to load wins and FLOW's
  stands down. `core/sensor.lua` resolves the accessor rather than the
  interface, and derives distance from `hitPos`, which every copy provides.
  That distance is horizontal from the feet: SharedRay's own `distance` is
  from the camera, which in third person sits behind the reach entirely.
- **Overrides, Levitate and teleport suspension are traits, held by the FSM.**
  A state declares them in `BaseState.new(name, traits)`; `StateManager`
  applies the diff between the old and new state's traits, between `exit` and
  `enter`. It writes `overrideMovementControls` only when the held value
  changes: the flag is shared, and a per-frame release cancelled other mods'
  overrides (HookShot's rappel hang) while FLOW sat in Idle. A state must not
  call `I.Controls` or apply Levitate itself.
- **One wall jump per confirmed landing.** `EngineSync` counts a landing once
  the feet have been down for `GROUND_CONFIRM`, every frame and in any state.
  The count used to live in Airborne, which leaves on the first grounded
  frame, so it never reached the threshold and the move worked once per
  session. Clearing in `AirborneState:enter` instead gives an unlimited climb,
  because WallJump exits back into Airborne.
- **Engine-side changes go through `core/owned.lua`.** Levitate and the stat
  bonuses are permanent once applied and are written into a save. `Owned`
  tracks what FLOW holds, `onSave` stores it, `onLoad` undoes it.
- **Ground state is read every frame.** `EngineSync` used a fixed 10 units per
  frame as its teleport test and returned before reading `isOnGround`, so at
  30 fps a running jump never left Idle. The test is now a horizontal speed.
- **Switching FLOW off, or Disable Indoors, stands the active state down** to
  Idle first, so its exit releases overrides and Levitate.
- **`playerAnim.lua`'s `resolveGroup` falls back through pending variant, then
  last played, then any key.** Ladder's variants are up/down/idle with no
  "right", so a replay that sets no variant must not resolve to nil.
- **`reissue()` checks `animation.isPlaying` before replaying.** The handler that
  calls it sees every engine play, so it is called when nothing was lost;
  without the check a pose would restart on every walk/idle change.
- **`states/vault.lua`'s `apexPos` is a Bézier CONTROL point, not the arc's
  peak.** The backend evaluates `bezier(t, startPos, apexPos, landPos)`, whose
  peak at `t=0.5` is `0.25*start + 0.5*apex + 0.25*land`. `apexZ` solves that
  for the required peak, so the knob that sets vault arc height is
  `PEAK_SAFETY_CLEARANCE` (the curve peaks that far above the obstacle).
  `MIN_APEX_RISE` clamps the control point and never binds in the 25-50% band:
  the solved control point is already `1.5 * obstacle + 2 * clearance`.
- **Poses across a model rebuild (v1.3e, replaces AnimRefresh).** A view switch
  (and Rest, Travel, a race or werewolf change) rebuilds the player model in the
  engine's world update: `NpcAnimation::rebuild` -> `forceStateUpdate` ->
  `refreshCurrentAnims` -> `playBlendedAnimation`, which calls the
  `I.AnimationController` playBlended handlers synchronously, before the
  skeleton is posed for that frame. `playerAnim`'s handler replays FLOW's clip
  there, so the first frame drawn on the new model has the pose. AnimRefresh v6
  restored it from Lua's update, 2-4 frames later (measured: the blend into the
  pose that users saw on every Tab). The handler's rules:
  - **Replay only what was alive at the last tick and is gone now.**
    `Anim.tick()` runs at the end of every `onUpdate` (after the state update,
    at every exit of it) and records whether `currentGroup` plays and its
    completion. The handler then ignores ordinary engine plays (the clip still
    plays) and clips that ended or were cleared.
  - **Not on the camera mode.** `setMode` flips the mode a frame before the
    rebuild and the engine can play an animation in between (a movement start
    in the same frame). A mode test fires there, over the old model, and the
    rebuild then wipes the replay: measured 6 of 6 poses lost.
  - **A one-shot cut by the rebuild resumes at its completion**; one whose last
    frame falls in the rebuild's frame is over and is not replayed. That case is
    real: a view switch asked during a vault is QUEUED by the engine
    (`upperBodyReady` is false while FLOW holds Weapon priority) and lands in
    the frame the vault ends.
  - **Reentry guard, `pcall`, never returns `false`**: the engine's own play
    goes ahead, and an error in FLOW cannot break the engine's rebuild.
  - **A view change empties the `hasGroup` cache.**
  - `I.Flow.getRebuildRestores()` (interface v4) counts the replays, for tests.
  - The handler API is OpenMW 0.50+. Without it FLOW prints one warning and
    poses do not survive a view switch.
- **`core/h3lp_compat.lua` prints its live timer backend once at load.** h3lp is
  a soft dependency tested with `vfs.fileExists`, so which implementation is
  running is otherwise unanswerable from a log.

### Landing roll

- **Arms on a tap** with forward held, after 0.75s airborne, so hops and single
  steps down offer nothing.
- **Acrobatics is what protects.** The engine's fall damage reads Acrobatics:
  each point takes 1.5 units off the effective fall and 1% off the damage
  scale. The tap applies +50 through `Owned`; Roll keeps it on for the first
  0.25s on the ground, so the engine's landing frame sees it whichever side of
  Lua's update the damage lands, then drops it. Until v0.84 this was +70
  Agility, which fall damage ignores, plus a heal afterwards.
- **Uninterruptible** except by knockdown, paralysis or death - one
  `types.Actor.canMove()` call covers all three.
- **Always travels forward**, at run speed, and **jump does nothing** for the
  duration. Both come from the `overrides = "movement"` trait: the override
  suppresses jump and stops the engine writing `self.controls`, so the state
  drives movement itself.
