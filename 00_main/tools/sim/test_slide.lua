-- Slope lean and the Slide state (2026-12-14): torso lean in Idle, staggers by
-- severity on steep descents, a stumble roll before each step up, the skid
-- (carried without input, ended by Jump or Sneak), skidout on the flat, and
-- the tumble that ends in a stumbled landing.
--   python3 tools/sim/run_lua.py tools/sim/test_slide.lua .
MOD_ROOT = arg[1] or "."
local here = (arg[0] or ""):match("^(.*)/[^/]*$") or "."
package.path = here .. "/?.lua;" .. package.path
local M = require("mock")
local v3 = M.v3
local types = require('openmw.types')
local Slope = require('scripts/Flow/core/slope')
local Slide = require('scripts/Flow/states/slide')
local Anim = require('scripts/Flow/playerAnim')
local SkillCheck = require('scripts/Flow/core/skill_check')

local pass, fail = 0, 0
local function check(name, cond, detail)
    if cond then pass = pass + 1; print("  ok   " .. name)
    else fail = fail + 1; print("  FAIL " .. name .. (detail and ("  -- " .. tostring(detail)) or "")) end
end

local spd = M.stats.speed
local grounded = true
types.Actor.isOnGround = function() return grounded end
local pos = v3(0, 0, 0)
local function at(p) pos = p; M.player.position = p; M.player.vz = 0 end
local seen = {}
local function played(g) return seen[g] == true end
local function step(grade, speed)
    speed = speed or types.Actor.getRunSpeed(M.player)
    local d = speed / 60
    at(v3(pos.x, pos.y + d, pos.z - d * grade))
    M.step(1 / 60)
    for _, g in ipairs(M.anim.played) do seen[g] = true end
end
local function run(sec, grade, speed)
    for _ = 1, math.floor(sec * 60 + 0.5) do step(grade, speed) end
end
local function reset()
    M.reset(v3(0, 0, 0), 0)
    Slope.override = nil
    Slope.reset()
    spd.modifier = 0; spd.damage = 0
    grounded = true
    at(v3(0, 0, 0))
    M.pressed = { MoveForward = true }
    seen = {}
    M.anim.played = {}
    SkillCheck.random = function() return 0.99 end   -- no stumbles unless a test asks
end
local function mode() local m, s = Slide.mode(); return M.state() == "Slide" and (m .. ":" .. s) or M.state() end

print("[1] leans in Idle (torso)")
reset()
run(2, 0.14)    -- ~8 deg down
local owner, variant = Anim.pose()
check("gentle downhill: pwleandwn held as a pose", owner == "SlopeLean" and variant == "down" and played("pwleandwn"),
    tostring(owner) .. ":" .. tostring(variant))
check("gentle downhill stays in Idle", M.state() == "Idle", M.state())
check("lean played on the torso only, looping", M.anim.opts.pwleandwn and M.anim.opts.pwleandwn.blendMask == 2
    and M.anim.opts.pwleandwn.loops == -1)
run(2, -0.3)    -- uphill
owner, variant = Anim.pose()
check("uphill: pwleanup", owner == "SlopeLean" and variant == "up", tostring(variant))
run(2, -0.5)    -- steep uphill: still the lean only
check("steep uphill: lean only, no Slide", M.state() == "Idle" and Anim.pose() == "SlopeLean", mode())
run(2, 0)
check("flat again: lean cleared", Anim.pose() == nil, tostring(Anim.pose()))

print("[2] steep descent: staggers by severity")
reset()
run(1.0, 0.36)   -- 20 deg: steep band, mild
check("20 deg down: Slide, stagger 1", mode() == "stagger:stagger1", mode())
check("stagger 1 clip played", played("pwstagger1"))
local opts = M.anim.opts.pwstagger1
check("stagger 1 timed to run speed (run / 357)", opts and math.abs(opts.speed - types.Actor.getRunSpeed(M.player) / 357) < 0.08,
    opts and opts.speed)
run(6, 0.36)
check("20 deg held 7 s: time escalates it to stagger 2", mode() == "stagger:stagger2", mode() .. " sev " .. Slope.severity)
check("re-timed on checks (setSpeed)", M.anim.speedSet and #M.anim.speedSet > 3)
run(6, 0.36)
check("20 deg held 13 s: stagger 3", mode() == "stagger:stagger3", mode() .. " sev " .. Slope.severity)
local boost = spd.modifier
check("speed builds on the steep curve (Speed boost)", boost >= 9, boost)

print("[3] very steep: up to the skid, which carries on")
reset()
run(4, 0.84)    -- 40 deg: x = 1, severity 1
check("40 deg: escalated to the skid", mode() == "skid:skid", mode())
check("each stage played on the way", played("pwstagger1") and played("pwstagger2") and played("pwstagger3") and played("pwskid1"))
check("a stumble roll before each step up (3 rolls)", Slide.lastRoll and Slide.lastRoll.move == "SlideSkid", Slide.lastRoll and Slide.lastRoll.move)
check("+40% speed at the top", spd.modifier == 52, spd.modifier)
M.pressed = {}
run(1, 0.84)
check("skid carries on with no key held", mode() == "skid:skid", mode())
check("the skid drives the run itself", M.player.controls.movement == 1, M.player.controls.movement)
run(1.0, 0)
check("flat ground: skidout", mode() == "skidout:skid" and played("pwskidout"), mode())
run(1.5, 0)
check("after skidout: Idle", M.state() == "Idle", M.state())

print("[4] the skid ends on Jump or Sneak")
reset(); run(4, 0.84)
M.pressed = { MoveForward = true, Jump = true }
step(0.84)
check("Jump ends the skid", M.state() ~= "Slide", mode())
reset(); run(4, 0.84)
M.pressed = { Sneak = true }
step(0.84)
check("Sneak ends the skid", M.state() ~= "Slide", mode())

print("[4b] stalls")
reset(); run(1.5, 0.5)
run(0.25, 0.5, 0)   -- the clip's root stalls for a moment: not flat ground
check("a short stall keeps the stagger", mode():find("^stagger") ~= nil, mode())
reset(); run(4, 0.84)
run(3, 0, 0)        -- a skid into a wall: no reading at all
check("a skid stuck against a wall ends (skidout or Idle)", M.state() ~= "Slide" or mode() == "skidout:skid", mode())

print("[5] staggers follow the keys")
reset(); run(1.5, 0.5)
check("stagger before letting go", mode():find("^stagger") ~= nil, mode())
M.pressed = {}
step(0.5)
check("let go: the stagger stops at once (Idle)", M.state() == "Idle", mode())
reset(); run(1.5, 0.5)
run(1.0, 0.1)
check("eased off to ~6 deg: back to Idle (lean)", M.state() == "Idle", mode())

print("[6] a failed roll: tumble, then a stumbled landing")
reset()
SkillCheck.random = function() return 0 end   -- every roll fails (any chance > 0)
local fat = types.Actor.stats.dynamic.fatigue(M.player)
fat.current = fat.base * 0.2                   -- tired: the chance is real
run(4, 0.84)
check("the step up stumbled: tumble (falling, looped)", mode() == "tumble:stagger1" and played("falling"), mode())
check("falling plays from its loop keys", M.anim.opts.falling and M.anim.opts.falling.startKey == "loop start")
check("no skid after a stumble", not played("pwskid1"))
M.pressed = {}
run(1, 0.84)
check("the tumble carries on down the slope", mode() == "tumble:stagger1", mode())
run(1.0, 0)
check("flat: a stumbled landing (Stumble)", M.state() == "Stumble", M.state())
local waited = 0
while M.state() == "Stumble" and waited < 12 do step(0); waited = waited + 1 / 60 end
check("then Idle", M.state() == "Idle", string.format("%s after %.1f s", M.state(), waited))
fat.current = fat.base

print("[7] in the air")
reset(); run(4, 0.84)
grounded = false
run(0.5, 0.84)
check("off the ground: Airborne", M.state() == "Airborne", M.state())
grounded = true

print("[8] switched off")
reset()
local Settings = require('scripts/Flow/settings')
local orig = Settings.slopeStagger
Settings.slopeStagger = function() return false end
run(4, 0.84)
check("Stagger and Skid off: no Slide, lean only", M.state() == "Idle" and Anim.pose() == "SlopeLean", mode())
Settings.slopeStagger = orig
reset()
Slope.override = false
run(3, 0.84)
check("Slope Momentum off: nothing", M.state() == "Idle" and Anim.pose() == nil and spd.modifier == 0, mode())

print("[9] beast races: lean only (the kna slide clips carry no root travel yet)")
reset()
local rec = types.NPC.record
types.NPC.races.records['argonian'] = { isBeast = true }
types.NPC.record = function() return { race = 'argonian', isMale = true } end
run(3, 0.84)
check("argonian on 40 deg: no Slide", M.state() == "Idle", mode())
check("still leans and gains speed", Anim.pose() == "SlopeLean" and spd.modifier > 0, spd.modifier)
types.NPC.record = rec

print(string.format("%d passed, %d failed", pass, fail))
if fail > 0 then os.exit(1) end
