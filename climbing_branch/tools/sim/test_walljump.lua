-- v0.87: ledges grabbed on a TAP of Jump, and the wall jump off a pad. v0.88: the stand-off.
--   python3 tools/sim/run_lua.py tools/sim/test_walljump.lua .
-- The mock's engine jump (mock.lua, physics) fires on a fresh press of
-- self.controls.jump while standing, which is all the wall jump relies on; the
-- pad is a solid box in the box world while it exists.
MOD_ROOT = arg[1] or "."
local here = (arg[0] or ""):match("^(.*)/[^/]*$") or "."
package.path = here .. "/?.lua;" .. package.path
local M = require("mock")
local v3 = M.v3

local pass, fail = 0, 0
local function check(name, cond, detail)
    if cond then pass = pass + 1; print("  ok   " .. name)
    else fail = fail + 1; print("  FAIL " .. name .. (detail and ("  -- " .. tostring(detail)) or "")) end
end
local function count(t, v) local n = 0; for _, x in ipairs(t) do if x == v then n = n + 1 end end; return n end
local WJ = M.SM.states and M.SM.states.WallJump or require('scripts/Flow/states/wall_jump')
-- The wall jump by itself: with "Jump Takes Hold of a Wall" on, a press the
-- wall jump refuses takes hold of the wall instead (test_climb.lua, [10]).
M.setSetting('jumpGrab', false)

-- Run until a state shows up (or the time is up); returns whether it did.
local function runUntil(name, seconds)
    for _ = 1, math.floor(seconds * 60) do
        M.step()
        if M.state() == name then return true end
    end
    return false
end

-- A tap: one frame of Jump down from the ground, then the engine's jump
-- (the mock's input does not jump by itself), then Jump up.
local function tapJump(vz)
    M.pressed.Jump = true
    M.step()
    M.player.vz = vz
    M.pressed.Jump = nil
end

local function cliff(top)
    M.box("cliff", -300, 60, 0, 300, 400, top)
end

-------------------------------------------------------------------------------
print("[1] a tap of Jump grabs a ledge, with forward held")
M.reset(v3(0, 0, 0), 0)
cliff(220)
M.pitch = 0.4
M.pressed.MoveForward = true
M.run(0.1)
tapJump(380)
check("tap + forward -> LedgeHang during the flight", runUntil("LedgeHang", 1.5), M.state())
M.pressed = {}

print("[2] a walk off an edge does not reach")
M.reset(v3(0, 0, 0), 0)
cliff(220)
M.pitch = 0.4
M.pressed.MoveForward = true
M.run(0.1)
M.run(0.6)                       -- no press for longer than the intent window
M.player.vz = 380
check("airborne without a press -> no grab", not runUntil("LedgeHang", 1.5), M.state())
M.pressed = {}

print("[3] the tap-grab can be switched off")
M.setSetting('grabOnTap', false)
M.reset(v3(0, 0, 0), 0)
cliff(220)
M.pitch = 0.4
M.pressed.MoveForward = true
M.run(0.1)
tapJump(380)
check("grabOnTap off: a tap does not grab", not runUntil("LedgeHang", 1.5), M.state())
M.setSetting('grabOnTap', nil)
M.pressed = {}

print("[4] the tap needs forward held")
M.reset(v3(0, 0, 0), 0)
cliff(220)
M.pitch = 0.4
M.run(0.1)
tapJump(380)
check("tap, no forward -> no grab", not runUntil("LedgeHang", 1.5), M.state())

print("[5] looking down at a ledge a body length away still grabs")
M.reset(v3(0, 0, 0), 0)
cliff(220)
M.pitch = -0.3                   -- about 17 degrees down: refused by v0.86's fixed drop
M.pressed.MoveForward = true
M.run(0.1)
tapJump(380)
check("pitched slightly down -> LedgeHang", runUntil("LedgeHang", 1.5), M.state())
M.pressed = {}
M.reset(v3(0, 0, 0), 0)
cliff(220)
M.pitch = -0.9                   -- looking at the floor
M.pressed.MoveForward = true
M.run(0.1)
tapJump(380)
check("looking at the floor -> no grab", not runUntil("LedgeHang", 1.5), M.state())
M.pressed = {}

-------------------------------------------------------------------------------
-- The wall jump. A wall at arm's length, its top above a hang's reach.
local function wallJumpSetup(top, pitch)
    M.reset(v3(0, 0, 0), 0)
    M.box("wall", -300, 40, 0, 300, 400, top)
    M.pitch = pitch or 0.4
    M.run(0.3)                   -- long enough on the ground to count as a landing
    M.player.vz = 200            -- in the air against the wall
    M.run(0.15)
end
local function press()
    M.pressed.Jump = true
    M.step()
    M.pressed.Jump = nil
end

print("[6] the wall jump: press against the wall, looking up")
M.setSetting('skillChecks', false)
wallJumpSetup(300)
check("airborne at the wall", M.state() == "Airborne", M.state())
M.events = {}
local jumps0 = M.engineJumps or 0
local acro0 = M.stats.acrobatics.modifier
press()
check("press -> WallJump", M.state() == "WallJump", M.state() .. " / " .. WJ.lastRefusal)
check("a pad under the feet", M.padCount() == 1, M.padCount())
check("brace clip (pwwalljump1) first", M.anim.played[#M.anim.played] ~= nil and
    table.concat(M.anim.played, ","):find("pwwalljump1") ~= nil, table.concat(M.anim.played, ","))
check("acrobatics boosted during the kick", M.stats.acrobatics.modifier == acro0 + 60, M.stats.acrobatics.modifier)
local held = 0
for _ = 1, 60 do
    M.step()
    if M.state() ~= "WallJump" then break end
    held = held + 1 / 60
end
check("the engine jumped once, off the pad", (M.engineJumps or 0) == jumps0 + 1, (M.engineJumps or 0) - jumps0)
check("controls back within pwwalljump1-ish time, never past BRACE_LIMIT (" .. string.format("%.2f", held) .. " s)",
    held >= 0.1 and held <= 0.45, held)
check("back in Airborne, rising", M.state() == "Airborne" and M.player.vz > 0, M.state() .. " vz=" .. M.player.vz)
check("pad gone at lift-off", M.padCount() == 0, M.padCount())
local z0 = M.player.position.z
M.step()                         -- Airborne's first frame shows the rise
check("rise pose pwboostup", M.anim.played[#M.anim.played] == "pwboostup", table.concat(M.anim.played, ","))
local apex = z0
for _ = 1, 90 do M.step(); apex = math.max(apex, M.player.position.z) end
check("the boost ended shortly after lift-off", M.stats.acrobatics.modifier == acro0, M.stats.acrobatics.modifier)
check("a real second jump (rose " .. math.floor(apex - z0) .. " units)", apex - z0 > 100, apex - z0)
M.run(2)

print("[7] the wall jump hands over to the hang on the way up")
wallJumpSetup(300)
M.pressed.MoveForward = true
press()
check("press -> WallJump", M.state() == "WallJump", M.state() .. " / " .. WJ.lastRefusal)
check("then LedgeHang on the rise", runUntil("LedgeHang", 1.5), M.state())
M.pressed = {}
M.run(2)

print("[8] refusals")
wallJumpSetup(300, 0)
press()
check("level camera, no forward: refused", M.state() == "Airborne" and WJ.lastRefusal == "not pressing into the wall", WJ.lastRefusal)
-- third person: forward into the wall is enough, whatever the camera does
wallJumpSetup(300, 0)
M.pressed.MoveForward = true
press()
check("level camera, forward held: WallJump", M.state() == "WallJump", M.state() .. " / " .. WJ.lastRefusal)
M.pressed = {}
M.run(3)
wallJumpSetup(2000)
press()
check("featureless wall: refused", M.state() == "Airborne" and WJ.lastRefusal == "no ledge above a hang's reach", WJ.lastRefusal)
M.reset(v3(0, 0, 0), 0)
M.pitch = 0.4
M.run(0.1)
M.player.vz = 200
M.run(0.15)
press()
check("no wall: refused", M.state() == "Airborne" and WJ.lastRefusal == "no wall at the body", WJ.lastRefusal)
-- a ledge a hang can reach is hung, not wall-jumped past
wallJumpSetup(150)
M.pressed.MoveForward = true
press()
check("ledge in reach: the ladder takes it first", M.state() ~= "WallJump", M.state())
M.pressed = {}

print("[9] once per jump")
wallJumpSetup(300)
press()
for _ = 1, 60 do M.step(); if M.state() ~= "WallJump" then break end end
M.run(0.65)                      -- past the cooldown, still in the air
-- asked directly: a press here would go to the ladder first (the lip is in
-- reach by now, which is the point of the wall jump)
local ok = M.state() == "Airborne"
check("a second wall jump in the same flight is refused",
    ok and WJ:canEnter(nil, "Airborne") == nil and WJ.lastRefusal == "spent this jump",
    M.state() .. " / " .. WJ.lastRefusal)
M.run(3)
M.run(0.5)
wallJumpSetup(300)
press()
check("re-armed by the landing", M.state() == "WallJump", M.state() .. " / " .. WJ.lastRefusal)
M.run(3)

print("[10] no lift-off: the controls are still handed back")
wallJumpSetup(300)
press()
M.notGrounded = true             -- the engine never sees the feet down
held = 0
for _ = 1, 60 do
    M.step()
    if M.state() ~= "WallJump" then break end
    held = held + 1 / 60
end
M.notGrounded = nil
check("left WallJump by BRACE_LIMIT", M.state() ~= "WallJump" and held <= 0.46, held)
check("pad removed", M.padCount() == 0, M.padCount())
check("boost removed", M.stats.acrobatics.modifier == acro0, M.stats.acrobatics.modifier)
M.run(3)

print("[11] a botched wall jump slips")
M.setSetting('skillChecks', nil)  -- on; the roll comes up a stumble
M.SkillCheck.clearBotch()
M.roll = 0
wallJumpSetup(300)
M.pressed.MoveForward = true
press()
check("still a WallJump (a botch never blocks)", M.state() == "WallJump", M.state())
check("no boost", M.stats.acrobatics.modifier == acro0, M.stats.acrobatics.modifier)
check("no grab on the way up", not runUntil("LedgeHang", 1.5), M.state())
check("lands as a Stumble", runUntil("Stumble", 3), M.state())
M.pressed = {}
M.roll = nil
M.run(3)

print("[12] a load removes saved pads")
local backend = M.backend
local data = { pads = {}, padRecordId = nil }
M.setSetting('skillChecks', false)
wallJumpSetup(300)
press()
local saved = backend.engineHandlers.onSave()
check("the pad is in the save", #saved.pads == 1, #saved.pads)
backend.engineHandlers.onLoad(saved)
check("and removed on load", M.padCount() == 0, M.padCount())
M.setSetting('skillChecks', nil)

print("[13] the brace stands the body off the wall (v0.88)")
M.run(2)                         -- let [12]'s wall jump finish
local Body = require('scripts/Flow/core/body')
local half = Body.collisionHalfWidth()
check("the collision half-width, not the drawn one (" .. string.format("%.1f", half) .. ")", half > 28 and half < 31, half)
local function standoffAt(y0, behind)
    M.reset(v3(0, y0, 0), 0)
    M.stats.fatigue.current = M.stats.fatigue.base   -- rested: the stand-off, not the fatigue gate
    M.run(1)
    WJ.reset()
    M.box("wall", -300, 40, 0, 300, 400, 300)
    if behind then M.box("back", -300, behind - 200, 0, 300, behind, 300) end
    M.pitch = 0.4
    M.run(0.3)
    M.player.position = v3(0, y0, M.player.position.z)
    M.player.vz = 200
    M.run(0.15)
    M.player.position = v3(0, y0, M.player.position.z)
    press()
    local st = M.state()
    M.step(); M.step()
    return st, M.player.position.y
end
local st1, y1 = standoffAt(15)
check("pressed into the wall -> WallJump", st1 == "WallJump", st1 .. " / " .. WJ.lastRefusal)
check("held with the box 11 off the face (centre " .. string.format("%.1f", 40 - y1) .. " from it)",
    math.abs((40 - y1) - (half + 11)) < 1.5, 40 - y1)
local padTop
for o in pairs(M.objects) do
    if o.box then padTop = o.position.z + 5 end
end
check("the pad lies under the held spot, not inside the body", padTop ~= nil and padTop <= M.player.position.z + 0.01,
    tostring(padTop) .. " vs feet " .. M.player.position.z)
M.run(1)
-- W held all the way: nothing walks the body into the wall while braced
M.reset(v3(0, 15, 0), 0); M.run(1); WJ.reset()
M.box("wall", -300, 40, 0, 300, 400, 300)
M.pitch = 0.4
M.pressed.MoveForward = true
M.run(0.3); M.player.vz = 200; M.run(0.15)
press()
local fwdHeld = M.state() == "WallJump" and (M.player.controls.movement or 0)
M.step()
check("forward is zeroed while braced, though W is held", M.state() ~= "WallJump" or M.player.controls.movement == 0,
    tostring(M.player.controls.movement) .. " / " .. tostring(fwdHeld))
M.pressed = {}
M.run(2)
local st2, y2 = standoffAt(15, -20)
check("a wall behind: moved back only as far as it allows", st2 == "WallJump" and y2 <= 15 and (y2 - half) >= -20 - 0.5, st2 .. " " .. y2 .. " / " .. WJ.lastRefusal .. " fatigue " .. M.stats.fatigue.current)
M.run(2)
WJ.reset()

print(string.format("\n%d passed, %d failed", pass, fail))
if fail > 0 then os.exit(1) end
