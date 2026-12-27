-- Slope momentum prototype: grade from FLOW's own position samples, small
-- owned Speed steps per check, penalty in clamped damage.
--   python3 tools/sim/run_lua.py tools/sim/test_slope.lua .
MOD_ROOT = arg[1] or "."
local here = (arg[0] or ""):match("^(.*)/[^/]*$") or "."
package.path = here .. "/?.lua;" .. package.path
local M = require("mock")
local v3 = M.v3
local types = require('openmw.types')
local Slope = require('scripts/Flow/core/slope')
local Owned = require('scripts/Flow/core/owned')

local pass, fail = 0, 0
local function check(name, cond, detail)
    if cond then pass = pass + 1; print("  ok   " .. name)
    else fail = fail + 1; print("  FAIL " .. name .. (detail and ("  -- " .. tostring(detail)) or "")) end
end

local spd = M.stats.speed
local grounded = true
types.Actor.isOnGround = function() return grounded end
local pos = v3(0, 0, 0)
M.player.position = pos
local function at(p) pos = p; M.player.position = p end

-- run along +y at `speed` u/s for `sec`, dropping `grade` per unit (+ = downhill)
local function runFor(sec, grade, speed, sideways)
    speed = speed or 231
    local dt = 1 / 60
    for _ = 1, math.floor(sec / dt + 0.5) do
        local d = speed * dt
        local p = sideways and v3(pos.x + d, pos.y, pos.z) or v3(pos.x, pos.y + d, pos.z - d * grade)
        at(p)
        Slope.tick(dt, "Idle")
    end
end
local function reset()
    Slope.override = nil
    Slope.reset()
    spd.modifier = 0; spd.damage = 0
    at(v3(0, 0, 0)); grounded = true
    Slope.tick(1, "Idle")   -- prime the sample
end
local function state() return Slope.state() end

-- the check rate
reset()
local c0 = Slope.checks
runFor(1.0, 0)
check("4 checks a second at 60 fps", Slope.checks - c0 == 4, Slope.checks - c0)

-- flat
reset()
runFor(3, 0)
check("flat: nothing written", spd.modifier == 0 and spd.damage == 0, state())

-- 20 degrees down: tan 20 = 0.364
reset()
runFor(0.5, 0.364)
local early = spd.modifier
runFor(4, 0.364)
local plateau = spd.modifier
local want = math.floor(Slope.downTarget(0.364) * 130 + 0.5)   -- steep band, mild end: ~+7%
check("20 down: builds in small steps (<= 3% of 100+Speed per check)", early > 0 and early <= 2 * 4 + 1, early)
check("20 down: settles on the curve (" .. want .. " pts)", math.abs(plateau - want) <= 1, plateau)
check("20 down: no damage", spd.damage == 0)

-- 40 degrees down: capped at +25%
reset()
runFor(5, 0.84)
check("40 down: the top of the curve, +40% (52 pts)", spd.modifier == 52, spd.modifier)

-- back on the flat: all of it goes back, a step per check
runFor(3, 0)
check("flat again: boost back to 0", spd.modifier == 0 and spd.damage == 0, state())

-- 20 degrees up: penalty in damage, never in a negative modifier
reset()
runFor(4, -0.364)
check("20 up: penalty is damage", spd.damage > 0 and spd.modifier == 0, state())
check("20 up: -8.2% run speed (11 pts)", spd.damage == 11, spd.damage)
runFor(3, 0)
check("flat again: damage back to 0", spd.damage == 0 and spd.modifier == 0, state())

-- a Restore Attribute heals our penalty mid-climb: removal must not go negative
reset()
runFor(4, -0.364)
spd.damage = 0
runFor(3, 0)
check("restored mid-penalty: damage stays 0, not negative", spd.damage == 0, spd.damage)
check("...and Speed is back to base", spd.modified == 30, spd.modified)

-- Fortify Speed +20 from a spell: ours adds on top and leaves it alone
reset()
spd.modifier = 20
runFor(4, 0.364)
local both = spd.modifier
runFor(3, 0)
check("with Fortify Speed: boost on top", both > 20, both)
check("...and the spell's +20 survives", spd.modifier == 20, spd.modifier)
spd.modifier = 0

-- the switch goes off mid-boost: everything back at once
reset()
runFor(3, 0.364)
Slope.override = false
Slope.reset()
check("switched off: modifier back to 0 at once", spd.modifier == 0 and spd.damage == 0, state())
runFor(2, 0.364)
check("switched off: nothing written while off", spd.modifier == 0, spd.modifier)
Slope.override = nil

-- save mid-boost, load: Owned undoes it
reset()
runFor(3, 0.364)
local saved = Owned.save()
local snap = { modifier = spd.modifier, damage = spd.damage }
Owned.undo(saved)
check("load: the saved boost is undone", spd.modifier == 0 and snap.modifier > 0, snap.modifier)
Slope.reset()

-- airborne: hold what was built
reset()
runFor(3, 0.364)
local before = spd.modifier
grounded = false
runFor(1, 0.364)
check("airborne: holds the boost", spd.modifier == before, spd.modifier .. " vs " .. before)
grounded = true

-- a teleport between checks is not a slope
reset()
runFor(0.25, 0)
at(v3(pos.x, pos.y + 3000, pos.z - 2000))
runFor(0.25, 0)
check("teleport: ignored", spd.modifier == 0, spd.modifier)

-- strafing across a slope: no height change along the travel
reset()
runFor(3, 0.364, 231, true)
check("strafe across: nothing", spd.modifier == 0 and spd.damage == 0, state())

-- standing still on a slope: no reading
reset()
runFor(3, 0, 0)
check("standing: nothing", spd.modifier == 0)

-- off the ground for longer than the hold (sliding on a too-steep slab): back to 0
reset()
runFor(3, 0.364)
grounded = false
runFor(3, 0.364)
check("off the ground 3 s: boost handed back", spd.modifier == 0, spd.modifier)
grounded = true

-- sliding backward down a slope while facing up it: no boost
reset()
local dt = 1 / 60
for _ = 1, 180 do at(v3(pos.x, pos.y - 231 * dt, pos.z - 231 * dt * 0.84)); Slope.tick(dt, "Idle") end
check("sliding back while facing up the slope: no boost", spd.modifier == 0, spd.modifier)

-- not in Idle (a vault): hold, then decay back once idle on the flat
reset()
runFor(3, 0.364)
local held = spd.modifier
for _ = 1, 30 do at(v3(pos.x, pos.y + 4, pos.z - 2)); Slope.tick(1 / 60, "Vault") end
check("mid-move: holds", spd.modifier == held, spd.modifier)
local c1 = Slope.checks
local asked = 0
for _ = 1, 60 do Slope.tick(1 / 60, function() asked = asked + 1; return "Idle" end) end
check("the state is asked only when a check is due", asked == Slope.checks - c1 and asked == 4, asked)

print(string.format("%d passed, %d failed", pass, fail))
if fail > 0 then os.exit(1) end
