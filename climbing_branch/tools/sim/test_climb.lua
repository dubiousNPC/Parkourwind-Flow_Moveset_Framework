-- Climb (states/climb.lua): taking hold, moving on the wall, the ways off it,
-- and the hand-over to Mantle and LedgeHang at a ledge.
--   python3 tools/sim/run_lua.py tools/sim/test_climb.lua .
--
-- The sim flies the actor as the engine does (mock.lua, M.flight): along its
-- own facing, pitch included, at the fly speed times the control's size. The
-- body is a point, so the collision hull's contact with the wall is not
-- modelled; the stand-off spring is.
MOD_ROOT = arg[1] or "."
local here = (arg[0] or ""):match("^(.*)/[^/]*$") or "."
package.path = here .. "/?.lua;" .. package.path
local M = require("mock")
local util = require("openmw.util")
local camera = require("openmw.camera")
local mwSelf = require("openmw.self")
local Climb = require("scripts/Flow/states/climb")
local v3 = util.vector3

local pass, fail = 0, 0
local function check(name, ok, got)
    if ok then pass = pass + 1; print("  ok   " .. name)
    else fail = fail + 1; print("  FAIL " .. name .. (got ~= nil and ("  -- " .. tostring(got)) or "")) end
end
local function near(a, b, eps) return math.abs(a - b) < (eps or 0.01) end
local function pos() return mwSelf.position end
local function key() M.main.engineHandlers.onKeyPress({ code = "G" }) end
local function lev() return M.effects.Levitate or 0 end

-- A wall across +y: its face at y = 100, x from -w to w, `h` high.
local function wall(h, w)
    M.box("wall", -(w or 500), 100, 0, (w or 500), 400, h or 600)
end
-- On the wall: stand in front of it, press the key, let it settle.
local function grab(h, w, mode)
    -- rested: the mock gives no fatigue back, and each climb here takes some
    M.stats.fatigue.current = M.stats.fatigue.base
    Climb.reset()
    M.reset(v3(0, 40, 0), 0)
    M.step()                     -- the last climb's hand-over write lands
    M.reset(v3(0, 40, 0), 0)
    M.flight = true
    M.cameraMode = mode or camera.MODE.ThirdPerson
    wall(h, w)
    key(); M.step()
    return M.state() == "Climb"
end
local function tap(action)
    M.pressed[action] = true; M.step(); M.pressed[action] = nil
end

-------------------------------------------------------------------------------
print("[1] taking hold")
M.reset(v3(0, 40, 0), 0); M.flight = true
M.cameraMode = camera.MODE.ThirdPerson
key(); M.step()
check("no wall ahead: the key does nothing", M.state() == "Idle", M.state())
check("  and nothing is held", lev() == 0 and not M.override.movement)

check("facing a wall: Climb", grab(), M.state())
-- fly speed 220 wanted: 5 + 0.01 * (Speed 30 + Levitate) * 295
check("Levitate is held, sized for the climb speed (43 at Speed 30)", lev() == 43, lev())
check("movement and combat controls are FLOW's", M.override.movement and M.override.combat)
check("the camera stays the player's (third person; no Preview)", M.cameraMode == camera.MODE.ThirdPerson, M.cameraMode)
check("the camera script's switches are left alone", not M.camOff.mode.FLOW_AMF and not M.camOff.standing.FLOW_AMF)
check("the hang clip plays", M.anim.playing.botw_climbidle == true)
check("  with the legs under the engine's movement clip (LowerBody = Jump)",
    M.anim.opts.botw_climbidle.priority[0] == "Jump" and M.anim.opts.botw_climbidle.priority[1] == "Block")

M.run(1.0)
local hold = pos()
check("at rest the body settles at the hull's distance from the wall (29.28 + 3)",
    near(100 - hold.y, 32.28, 2.5), 100 - hold.y)
M.run(1.0)
check("  and stays there", (pos() - hold):length() < 0.5, (pos() - hold):length())
check("  off the ground it does not sink", near(pos().z, hold.z, 0.5), pos().z)

M.setSetting("stateClimb", false)
M.reset(v3(0, 40, 0), 0); wall(); key(); M.step()
check("Wall Climbing off: the key does nothing", M.state() == "Idle", M.state())
M.setSetting("stateClimb", true)

M.reset(v3(0, 40, 0), 0); wall(); M.encumbrance = 150; key(); M.step()
check("over capacity: refused (an over-encumbered actor cannot fly)", M.state() == "Idle", M.state())
M.encumbrance = 0

M.reset(v3(0, -200, 0), 0); wall(); key(); M.step()
check("a wall out of reach: refused", M.state() == "Idle", M.state())

-------------------------------------------------------------------------------
print("[2] moving on the wall")
grab()
M.run(0.5)
local z0 = pos().z
M.pressed.MoveForward = true; M.run(1.0); M.pressed.MoveForward = nil
local rise = pos().z - z0
check("up: about the climb speed (121 u/s at skill 30)", rise > 95 and rise < 135, rise)
check("  the up clip, speed following the climb speed", M.anim.playing.botw_climbup == true
    and near(M.anim.opts.botw_climbup.speed, 1.15 * 121.25 / 125, 0.02), M.anim.opts.botw_climbup and M.anim.opts.botw_climbup.speed)
check("  still against the wall", near(100 - pos().y, 32.28, 4), 100 - pos().y)
check("  no sideways drift", math.abs(pos().x) < 3, pos().x)
M.run(0.3)
check("released: the hang clip again", M.anim.playing.botw_climbidle == true and not M.anim.playing.botw_climbup)

local p0 = pos()
M.pressed.MoveRight = true; M.run(1.0); M.pressed.MoveRight = nil
check("right: travels +x", pos().x - p0.x > 90 and pos().x - p0.x < 135, pos().x - p0.x)
check("  at the same height", near(pos().z, p0.z, 3), pos().z - p0.z)
check("  the right clip", M.anim.played[#M.anim.played] == "botw_climbright", M.anim.played[#M.anim.played])
p0 = pos()
M.pressed.MoveLeft = true; M.run(1.0); M.pressed.MoveLeft = nil
check("left: travels -x", p0.x - pos().x > 90 and p0.x - pos().x < 135, p0.x - pos().x)
p0 = pos()
M.pressed.MoveBackward = true; M.run(0.5); M.pressed.MoveBackward = nil
check("down: descends", p0.z - pos().z > 40 and p0.z - pos().z < 70, p0.z - pos().z)
check("the body still faces the wall", near(mwSelf.rotation:getYaw(), 0, 0.05), mwSelf.rotation:getYaw())
check("still climbing", M.state() == "Climb", M.state())

-------------------------------------------------------------------------------
print("[3] another script writes the controls first (onFrame)")
grab(); M.run(1.5)
M.builtinFrame = function()
    local c = mwSelf.controls
    c.movement, c.sideMovement, c.yawChange, c.pitchChange = 1, 1, 0.003, 0.002
end
p0 = pos()
M.run(1.0)
check("at rest nothing of theirs moves the body", (pos() - p0):length() < 1.0, (pos() - p0):length())
check("  or turns it", near(mwSelf.rotation:getYaw(), 0, 0.05), mwSelf.rotation:getYaw())
M.pressed.MoveForward = true; M.run(1.0); M.pressed.MoveForward = nil
check("and the climb goes where the player steers", pos().z - p0.z > 95 and math.abs(pos().x - p0.x) < 3,
    string.format("dz=%.1f dx=%.1f", pos().z - p0.z, pos().x - p0.x))
local lookP, lookY = require("scripts/Flow/core/view_split").get()
check("  their turn moves the view, not the body (as the mouse does)", lookP > 0.05 and lookY > 0.05,
    string.format("look %.2f %.2f", lookP, lookY))
M.builtinFrame = nil

M.uiMode = "Inventory"
M.pressed.MoveForward = true
p0 = pos(); M.run(0.5)
check("a window open: the climb holds still", (pos() - p0):length() < 1.0, (pos() - p0):length())
M.uiMode = nil; M.pressed.MoveForward = nil

-------------------------------------------------------------------------------
print("[4] letting go")
grab(); M.pressed.MoveForward = true; M.run(1.0); M.pressed.MoveForward = nil
key(); M.step()
check("the climb key again: lets go (Airborne)", M.state() == "Airborne", M.state())
check("  Levitate is gone", lev() == 0, lev())
check("  the controls are the player's again", not M.override.movement and not M.override.combat)
check("  the camera is back in third person", M.cameraMode == camera.MODE.ThirdPerson, M.cameraMode)
check("  the camera script's switches are back on", not M.camOff.mode.FLOW_AMF and not M.camOff.standing.FLOW_AMF)
check("  no climb clip is left playing", not M.anim.playing.botw_climbidle and not M.anim.playing.botw_climbup)
M.step()
check("  the body's pitch is level again", near(mwSelf.rotation:getPitch(), 0, 0.01), mwSelf.rotation:getPitch())
M.run(1.5)
check("  and the player falls to the ground", M.state() == "Idle" and near(pos().z, 0, 1), M.state() .. " z=" .. pos().z)

grab(); M.pressed.MoveForward = true; M.run(2.5); M.pressed.MoveForward = nil
local jumps = M.engineJumps or 0
M.pressed.Jump = true; M.step()
check("Jump: lets go", M.state() == "Airborne", M.state())
M.run(0.2)
check("  the held press does not grab the wall's ledge on the way down", M.state() == "Airborne", M.state())
M.pressed.Jump = nil
check("  and is not a jump", (M.engineJumps or 0) == jumps)
M.run(2.0)

M.setSetting("jumpDetaches", false)
grab(); M.run(0.3); tap("Jump")
check("'Jump Lets Go of a Wall' off: Jump does nothing", M.state() == "Climb", M.state())
M.setSetting("jumpDetaches", true)

grab(); M.pressed.MoveForward = true; M.run(1.0); M.pressed.MoveForward = nil
tap("Sneak")
check("Sneak: lets go", M.state() == "Airborne", M.state())
M.run(2.0)

grab(); M.pressed.MoveForward = true; M.run(1.0); M.pressed.MoveForward = nil
M.pressed.MoveBackward = true; M.run(2.0); M.pressed.MoveBackward = nil
check("down to the ground: off the wall, standing (Idle)", M.state() == "Idle" and pos().z < 3, M.state() .. " z=" .. pos().z)
check("  nothing held", lev() == 0 and not M.override.movement)

grab(); M.pressed.MoveForward = true; M.run(1.0); M.pressed.MoveForward = nil
M.knockedDown = true; M.step()
check("knocked down or paralysed: lets go", M.state() ~= "Climb" and lev() == 0, M.state())
M.knockedDown = nil

-------------------------------------------------------------------------------
print("[5] the view the player had comes back")
grab(nil, nil, camera.MODE.FirstPerson)
check("from first person: the climb stays in first person", M.cameraMode == camera.MODE.FirstPerson, M.cameraMode)
M.pressed.MoveForward = true; M.run(1.0); M.pressed.MoveForward = nil
local bodyP = mwSelf.rotation:getPitch()
check("  the body pitched up the wall, the view level (extra pitch takes it back out)",
    bodyP < -1.2 and near(bodyP + M.extraPitch, 0, 0.02), string.format("body %.2f extra %.2f", bodyP, M.extraPitch))
M.mouse = { pitch = 0.01, yaw = -0.01 }; M.run(0.5); M.mouse = nil; M.step()
local lp, ly = require("scripts/Flow/core/view_split").get()
check("  mouse look moves the view (pitch, yaw), not the body", lp > 0.2 and ly < -0.2
    and near(mwSelf.rotation:getYaw(), 0, 0.05), string.format("look %.2f %.2f, body yaw %.2f", lp, ly, mwSelf.rotation:getYaw()))
check("  the view is the look: body + extra pitch, extra yaw", near(mwSelf.rotation:getPitch() + M.extraPitch, lp, 0.03)
    and near(M.extraYaw, ly, 0.01), string.format("%.2f %.2f", mwSelf.rotation:getPitch() + M.extraPitch, M.extraYaw))
key(); M.step(); M.step()
check("  letting go: first person still, the body turned to the look (pitch clamped near level), extras out",
    M.cameraMode == camera.MODE.FirstPerson and near(mwSelf.rotation:getPitch(), math.min(lp, 0.45), 0.02)
    and near(mwSelf.rotation:getYaw(), ly, 0.02) and near(M.extraPitch, 0, 1e-6),
    string.format("pitch %.2f yaw %.2f extra %.2f", mwSelf.rotation:getPitch(), mwSelf.rotation:getYaw(), M.extraPitch))
M.run(1.0)

-- the first-person model has no climb clips: the first play finds none, and
-- the third-person model arrives a frame or two later
M.reset(v3(0, 40, 0), 0); M.flight = true; wall()
M.cameraMode = camera.MODE.FirstPerson
M.absentGroups = { botw_climbidle = true, botw_climbup = true }
M.rebuild()                      -- the switch to first person rebuilt the model
key(); M.step()
check("taken from first person: climbing, no clip yet", M.state() == "Climb" and not M.anim.playing.botw_climbidle)
M.run(0.1)
check("  (asked for again meanwhile, quietly)", M.state() == "Climb" and not M.anim.playing.botw_climbidle)
M.absentGroups = nil; M.rebuild()
M.run(0.3)
check("  the clip plays once the third-person model is there", M.anim.playing.botw_climbidle == true)
key(); M.step(); M.run(1.0)

grab(); M.run(0.2)
M.cameraMode = camera.MODE.ThirdPerson   -- another script, or the view key
M.step()
check("the view key under the climb: left alone, the split carries on", M.cameraMode == camera.MODE.ThirdPerson
    and M.state() == "Climb", M.cameraMode)
key(); M.step(); M.run(1.0)

print("    first person, the body tilt capped (setting, experimental)")
M.setSetting("fpTiltCap", "tilt_30")
check("  the cap asks for more Levitate (climb speed / sin 30)", grab(nil, nil, camera.MODE.FirstPerson) and lev() > 43, lev())
M.hullBox = true             -- the box hull: stops at the wall and slides along it
M.run(0.5)
local zc, yc = pos().z, pos().y
M.pressed.MoveForward = true; M.run(1.0)
local bp = mwSelf.rotation:getPitch()
M.pressed.MoveForward = nil
check("  climbing up: the body tilts 30 deg, not along the wall", near(bp, -math.rad(30), 0.03), math.deg(bp))
check("  and still climbs about the climb speed", pos().z - zc > 85 and pos().z - zc < 140, pos().z - zc)
check("  resting on the wall, not through it", 100 - pos().y > 25 and 100 - pos().y < 36, 100 - pos().y)
check("  the view level all the same", near(bp + M.extraPitch, 0, 0.03), bp + M.extraPitch)
zc = pos().z
M.pressed.MoveBackward = true; M.run(0.8)
bp = mwSelf.rotation:getPitch()
M.pressed.MoveBackward = nil
check("  going down: the body tilts 30 deg down, still pressing on the wall", near(bp, math.rad(30), 0.03)
    and zc - pos().z > 60 and 100 - pos().y < 36, string.format("pitch %.1f, down %.0f, gap %.1f", math.deg(bp), zc - pos().z, 100 - pos().y))
key(); M.step(); M.run(1.5)
M.hullBox = nil
M.setSetting("fpTiltCap", "tilt_off")

-------------------------------------------------------------------------------
print("[6] taking hold in the air")
M.reset(v3(0, 40, 300), 0); M.flight = true; M.cameraMode = camera.MODE.ThirdPerson; wall()
M.run(0.2)
check("falling past a wall", M.state() == "Airborne", M.state())
local zFall = pos().z
key(); M.step()
check("the climb key: Climb", M.state() == "Climb", M.state())
M.run(1.0)
check("  the fall stops", pos().z > zFall - 25, zFall - pos().z)
key(); M.step(); M.run(1.5)

-------------------------------------------------------------------------------
print("[7] the top of the wall")
-- hold Up from the ground; the states passed through, and where it ends
local function climbUp(seconds, stopAt)
    M.pressed.MoveForward = true
    local seen = {}
    for _ = 1, 60 * (seconds or 8) do
        M.step()
        local s = M.state() .. (Climb.debug().top and ("+" .. Climb.debug().top) or "")
        if seen[#seen] ~= s then seen[#seen + 1] = s end
        if s == (stopAt or "Idle") then break end
    end
    M.pressed.MoveForward = nil
    M.run(0.5)
    return table.concat(seen, ">")
end
local function offWall() M.SM.setState("Idle"); M.run(2.0) end

grab(600)
local seq = climbUp()
check("a ledge: a hang on its edge, then FLOW's Mantle", seq == "Climb>Climb+hang>Mantle>Idle", seq)
check("  standing on top of the wall", near(pos().z, 600, 3) and pos().y > 100, tostring(pos()))
check("  nothing held", lev() == 0 and not M.override.movement and M.cameraMode == camera.MODE.ThirdPerson)

-- a wall lower than a hand hold
grab(95)
seq = climbUp(4)
check("a low top (under the hands' reach): the same, hanging where it is", seq == "Climb+hang>Mantle>Idle" and near(pos().z, 95, 3),
    seq .. " z=" .. pos().z)

-- the hang on the edge, looked at closely
grab(600)
M.pressed.MoveForward = true
local hangAtZ, hangFrames, drift, hangClip = nil, 0, 0, false
for _ = 1, 60 * 8 do
    M.step()
    if Climb.debug().top == "hang" then
        hangAtZ = hangAtZ or pos().z
        hangFrames = hangFrames + 1
        drift = math.max(drift, math.abs(pos().z - hangAtZ))
        hangClip = hangClip or (M.anim.playing.pwwallhangidle == true and not M.anim.playing.botw_climbup)
    elseif hangAtZ then break end
end
M.pressed.MoveForward = nil
check("the hang starts with the hands at the edge (feet 106 to 126 under it)", hangAtZ and 600 - hangAtZ >= 106 and 600 - hangAtZ <= 126,
    hangAtZ and 600 - hangAtZ)
check("  in the ledge hang's pose, whole body (LowerBody = Torch)", hangClip and M.anim.opts.pwwallhangidle.priority[0] == "Torch")
check("  for 0.4 s", near(hangFrames / 60, 0.4, 0.05), hangFrames / 60)
check("  still", drift < 1.0, drift)
M.run(2.0)
check("  then up onto the top", M.state() == "Idle" and near(pos().z, 600, 3), M.state() .. " z=" .. pos().z)
check("  no pose left behind", not M.anim.playing.pwwallhangidle and not M.anim.playing.botw_climbup)

grab(600); M.pressed.MoveForward = true
for _ = 1, 60 * 8 do M.step(); if Climb.debug().top == "hang" then break end end
M.pressed.MoveForward = nil
tap("Sneak")
check("Sneak during the hang lets go", M.state() == "Airborne" and lev() == 0, M.state())
M.run(0.1)
check("  the hang's pose with it", not M.anim.playing.pwwallhangidle)
M.run(2.0)

print("    a top Mantle refuses: no hang there (its Jump could not climb either)")
-- a wall 30 thick: Mantle's landing spots are all past its far side
grab(600); M.boxes[#M.boxes].max = v3(500, 130, 600)
seq = climbUp()
check("a thin wall: the hang, then over by the climb's own flight", seq == "Climb>Climb+hang>Climb+rise>Climb+cross>Idle", seq)
check("  on top of it", near(pos().z, 600, 3) and pos().y > 99 and pos().y < 131, tostring(pos()))
check("  nothing held", lev() == 0 and not M.override.movement and M.cameraMode == camera.MODE.ThirdPerson)
M.step()
check("  the body's pitch is level", near(mwSelf.rotation:getPitch(), 0, 0.01), mwSelf.rotation:getPitch())
local mantleClip = nil
for _, g in ipairs(M.anim.played) do if g:match("^pwmantle%d$") then mantleClip = g end end
check("  it went over on a mantle clip, played once and held", mantleClip and M.anim.opts[mantleClip].loops == 0
    and M.anim.opts[mantleClip].autoDisable == false, mantleClip)
check("  with the legs left to the engine's movement (LowerBody = Jump), slowed to the way's length",
    mantleClip and M.anim.opts[mantleClip].priority[0] == "Jump" and M.anim.opts[mantleClip].speed < 1
    and M.anim.opts[mantleClip].speed >= 0.2, mantleClip and M.anim.opts[mantleClip].speed)
check("  no pose left behind", not M.anim.playing.pwwallhangidle and not (mantleClip and M.anim.playing[mantleClip]))

M.setSetting("stateMantle", false)
grab(600)
seq = climbUp()
check("Mantle off: over the top the same way", seq == "Climb>Climb+hang>Climb+rise>Climb+cross>Idle" and near(pos().z, 600, 3), seq .. " z=" .. pos().z)
M.setSetting("stateLedgeHang", false)
grab(600)
seq = climbUp()
check("Mantle and LedgeHang both off: the same", seq == "Climb>Climb+hang>Climb+rise>Climb+cross>Idle" and near(pos().z, 600, 3), seq .. " z=" .. pos().z)
M.setSetting("stateMantle", true); M.setSetting("stateLedgeHang", true)

print("    a top nothing can take: the climb stops under it, and does not fall")
-- a slot 100 high over the top: no room to stand in it
grab(600); M.box("roof", -500, 100, 700, 500, 400, 900)
seq = climbUp(8)
check("no room to stand on top: still on the wall", seq == "Climb" and M.state() == "Climb", seq)
check("  stopped with the chest at the lip, not climbed off it", pos().z > 480 and pos().z < 570, "z=" .. pos().z)
local zs = pos().z
M.pressed.MoveForward = true; M.run(2.0)
check("  holding Up changes nothing", M.state() == "Climb" and near(pos().z, zs, 2) and Climb.debug().upBlocked,
    M.state() .. " z=" .. pos().z)
M.pressed.MoveForward = nil
for _ = 1, 30 do tap("MoveForward"); M.run(0.05) end
check("  nor does tapping it", M.state() == "Climb" and near(pos().z, zs, 2), M.state() .. " z=" .. pos().z)
M.pressed.MoveRight = true; local xr = pos().x; M.run(1.0); M.pressed.MoveRight = nil
check("  sideways is free", pos().x - xr > 90, pos().x - xr)
M.pressed.MoveBackward = true; M.run(1.0); M.pressed.MoveBackward = nil
check("  and so is down", zs - pos().z > 90, zs - pos().z)
offWall()

-- a fence 12 thick: too thin to stand on
grab(600); M.boxes[#M.boxes].max = v3(500, 112, 600)
seq = climbUp(8)
check("a top too thin to stand on: still on the wall", seq == "Climb" and pos().z > 480 and pos().z < 570, seq .. " z=" .. pos().z)
offWall()

-- a ceiling out over the climber
grab(600); M.box("roof", -500, -200, 640, 500, 400, 900)
seq = climbUp(8)
check("a ceiling over the climber: still on the wall, under it", seq == "Climb" and pos().z > 400 and pos().z < 600,
    seq .. " z=" .. pos().z)
offWall()

-- a gap in the wall, the wall there again above it
M.reset(v3(0, 40, 0), 0); M.flight = true; M.cameraMode = camera.MODE.ThirdPerson
M.box("wall", -500, 100, 0, 500, 400, 300); M.box("upper", -500, 100, 330, 500, 400, 600)
key(); M.step()
seq = climbUp()
check("a gap 30 high in the wall: climbed past, to the top", seq == "Climb>Climb+hang>Mantle>Idle" and near(pos().z, 600, 3),
    seq .. " z=" .. pos().z)

print("    'Climb Over Ledges' off: the hang first, where Jump can climb up")
M.setSetting("climbOver", false)
grab(600)
seq = climbUp(6, "LedgeHang")
check("the climb ends in a LedgeHang", seq == "Climb>LedgeHang", seq)
check("  hanging under the lip (feet 125 below it)", M.state() == "LedgeHang" and near(pos().z, 475, 3), M.state() .. " z=" .. pos().z)
check("  Levitate is the hang's (200), the camera the player's", lev() == 200 and M.cameraMode == camera.MODE.ThirdPerson,
    lev() .. " mode " .. M.cameraMode)
tap("Jump")
check("  Jump climbs up from it", M.state() == "Mantle", M.state())
M.run(2.0)
check("  onto the top", M.state() == "Idle" and near(pos().z, 600, 3), M.state() .. " z=" .. pos().z)

grab(600); M.boxes[#M.boxes].max = v3(500, 130, 600)
seq = climbUp()
check("a top Mantle refuses: no LedgeHang even so; the climb's own hang and way over", seq == "Climb>Climb+hang>Climb+rise>Climb+cross>Idle", seq)

print("    from a hang back onto the wall")
grab(600)
climbUp(6, "LedgeHang")
local hangAt = pos()
M.pitch = -0.6     -- looking down, away from the wall: the hang knows where its wall is
key(); M.step()
check("the climb key in a hang: Climb", M.state() == "Climb", M.state())
check("  the player's camera, the climb's Levitate", M.cameraMode == camera.MODE.ThirdPerson and lev() == 43, M.cameraMode .. " lev " .. lev())
M.run(0.5)
check("  where the hang was", (pos() - hangAt):length() < 12, (pos() - hangAt):length())
M.pressed.MoveBackward = true; M.run(1.0); M.pressed.MoveBackward = nil
check("  down the wall", hangAt.z - pos().z > 90 and M.state() == "Climb", hangAt.z - pos().z)
seq = climbUp()
check("  and up again: not into the LedgeHang it left, over the top", seq == "Climb>Climb+hang>Mantle>Idle" and near(pos().z, 600, 3), seq)
M.setSetting("climbOver", true)

-- a hang taken the usual way (a jump at a ledge), then the climb key
M.reset(v3(0, 60, 470), 0); M.flight = true; M.cameraMode = camera.MODE.ThirdPerson; wall(600)
check("(a hang from elsewhere)", M.SM.setState("LedgeHang", { lip = v3(0, 110, 600), normal = v3(0, -1, 0) }), M.state())
M.run(0.5)
key(); M.step()
check("the climb key in any hang: onto the wall under it", M.state() == "Climb", M.state())
M.pressed.MoveBackward = true; M.run(5.0); M.pressed.MoveBackward = nil
check("  and down it to the ground", M.state() == "Idle" and pos().z < 3, M.state() .. " z=" .. pos().z)

M.setSetting("stateClimb", false)
M.reset(v3(0, 60, 470), 0); wall(600)
M.SM.setState("LedgeHang", { lip = v3(0, 110, 600), normal = v3(0, -1, 0) }); M.run(0.5)
key(); M.step()
check("Wall Climbing off: the key does nothing in a hang", M.state() == "LedgeHang", M.state())
M.setSetting("stateClimb", true)
offWall()

-------------------------------------------------------------------------------
print("[8] corners")
-- an outer corner: the wall's end at x = 150, its side face beyond
grab(600, 150)
M.pressed.MoveForward = true; M.run(1.0); M.pressed.MoveForward = nil
M.pressed.MoveRight = true; M.run(4.0); M.pressed.MoveRight = nil
local d = Climb.debug()
check("moving right past the wall's end: round the corner, still climbing", M.state() == "Climb", M.state())
check("  on the side face (its normal +x)", d.wallNormal and d.wallNormal.x > 0.9, d.wallNormal and tostring(d.wallNormal))
check("  beside it, not inside it", pos().x > 150 + 20 and pos().y > 100, tostring(pos()))
check("  facing it", near(math.abs(mwSelf.rotation:getYaw()), math.pi / 2, 0.15), mwSelf.rotation:getYaw())
key(); M.step(); M.run(1.5)

M.setSetting("autoCornerWrap", false)
grab(600, 150)
M.pressed.MoveForward = true; M.run(1.0); M.pressed.MoveForward = nil
M.pressed.MoveRight = true; M.run(4.0); M.pressed.MoveRight = nil
check("corner rounding off: the wall ends, the climb ends", M.state() ~= "Climb", M.state())
M.setSetting("autoCornerWrap", true)
M.run(1.5)

-- an inner corner: a second wall across +x
grab(600); M.box("side", 150, -400, 0, 400, 100, 600)
M.pressed.MoveForward = true; M.run(1.0); M.pressed.MoveForward = nil
M.pressed.MoveRight = true; M.run(4.0); M.pressed.MoveRight = nil
d = Climb.debug()
check("moving right into an inner corner: onto the next wall", M.state() == "Climb" and d.wallNormal.x < -0.9,
    M.state() .. " " .. tostring(d.wallNormal))
check("  outside both walls", pos().x < 150 and pos().y < 100, tostring(pos()))
key(); M.step(); M.run(1.5)

-------------------------------------------------------------------------------
print("[8b] what sticks out of the wall over the head")
-- The hull is modelled here (mock.lua, M.hullBox): a box, whose top stops
-- under a band of trim or the edge of a roof. And the probes are spheres, as
-- in the engine (M.sphereCasts): the feeler over the head depends on it.
local Sense = require("scripts/Flow/core/climb_sense")
local function grabHull(h)
    local ok = grab(h); M.hullBox = true; M.sphereCasts = true
    return ok
end
-- hold Up for `seconds`; the most the hull stood out, and the furthest from the wall
local function upPast(seconds)
    M.pressed.MoveForward = true
    local most, nearestY = 0, 1e9
    for _ = 1, 60 * seconds do
        M.step()
        if M.state() ~= "Climb" then break end
        most = math.max(most, Climb.debug().bumpOut)
        nearestY = math.min(nearestY, pos().y)
    end
    M.pressed.MoveForward = nil
    return most, nearestY
end

-- a band of trim 12 out of the wall, its underside at 300
local realProbe = Sense.probeOverhead
Sense.probeOverhead = function() return nil end
grabHull(900); M.box("band", -500, 88, 300, 500, 100, 330)
upPast(4)
check("(the sim) without the feeler the hull's top stops under a band", M.state() == "Climb" and near(pos().z, 167, 3),
    M.state() .. " z=" .. pos().z)
offWall()
Sense.probeOverhead = realProbe

grabHull(900); M.box("band", -500, 88, 300, 500, 100, 330)
M.run(2.0)
local settledY = pos().y
local most, nearestY = upPast(4)
check("a band of trim 12 out: the climb goes out round it and on up", M.state() == "Climb" and pos().z > 420,
    M.state() .. " z=" .. pos().z)
check("  standing 12 further off while beside it", near(most, 12, 0.5) and near(settledY - nearestY, 12, 4),
    most .. " / " .. (settledY - nearestY))
check("  and back at the wall once the feet are over it", Climb.debug().bumpOut == 0 and near(pos().y, settledY, 4),
    Climb.debug().bumpOut .. " y=" .. pos().y)
offWall()

-- under it and down again
grabHull(900); M.box("band", -500, 88, 300, 500, 100, 330)
M.pressed.MoveForward = true
for _ = 1, 600 do M.step(); if Climb.debug().bumpOut > 0 then break end end
M.pressed.MoveForward = nil
check("  (found: standing out)", Climb.debug().bumpOut > 0, Climb.debug().bumpOut)
M.pressed.MoveBackward = true; M.run(1.0); M.pressed.MoveBackward = nil
check("  down again from under it: back at the wall", M.state() == "Climb" and Climb.debug().bumpOut == 0
    and near(pos().y, settledY, 4), Climb.debug().bumpOut .. " y=" .. pos().y)
offWall()

-- A ledge the hull does not fit on whole, the wall going on behind it. It is
-- stood on with part of the hull, as Rope Arrow's narrow-ledge landing does
-- (the walkway of the tall house by Seyda Neen's census office is 35 deep).
-- Hold Up until the climb is over; where the hull was then, and the way there.
local function ontoLedge(seconds)
    M.pressed.MoveForward = true
    local seen, at = {}, nil
    for _ = 1, 60 * (seconds or 6) do
        M.step()
        local st = M.state() .. (Climb.debug().top and ("+" .. Climb.debug().top) or "")
        if seen[#seen] ~= st then seen[#seen + 1] = st end
        if M.state() ~= "Climb" then at = pos(); break end
    end
    M.pressed.MoveForward = nil
    return table.concat(seen, ">"), at or pos()
end
local HY = 28.48   -- the hull's half depth, facing +y

-- a shelf 40 out of the wall: round its edge first, then onto it
grabHull(900); M.box("shelf", -500, 60, 300, 500, 100, 330)
local way, at = ontoLedge()
check("a shelf 40 deep with the wall behind it: round its edge, a hang on it, and onto it",
    way == "Climb>Climb+hang>Climb+rise>Climb+cross>Idle", way)
check("  the feet at its top, the hull clear of the wall behind", at.z >= 330 and at.z < 338 and at.y + HY <= 100,
    tostring(at))
check("  and at least 16 of the hull's depth over the shelf", at.y + HY - 60 >= 16, at.y + HY - 60)
M.run(1.0)
check("  standing on it", M.state() == "Idle" and near(pos().z, 330, 1) and lev() == 0, M.state() .. " " .. tostring(pos()))
offWall()

-- a walkway 35 deep, set back at the wall's top: the hull's centre stays near its edge
grabHull(300); M.box("upper", -500, 135, 300, 500, 400, 900)
way, at = ontoLedge()
check("a walkway 35 deep under a wall: a hang on its edge, and onto it",
    way == "Climb>Climb+hang>Climb+rise>Climb+cross>Idle", way)
check("  the hull between the edge and the wall behind, 3 off that wall at the most",
    at.z >= 300 and at.z < 308 and at.y + HY <= 135 - 3 + 0.1 and at.y + HY >= 135 - 3 - 6, tostring(at))
check("  its centre within 6 of the edge, and 16 or more of its depth over the walkway",
    math.abs(at.y - 100) <= 6 and at.y + HY - 100 >= 16, at.y - 100)
offWall()

-- with Climb Over Ledges off the hang's Jump could not climb it (Mantle has
-- no room there): the climb takes it all the same
M.setSetting("climbOver", false)
grabHull(300); M.box("upper", -500, 135, 300, 500, 400, 900)
way, at = ontoLedge()
check("  the same with 'Climb Over Ledges' off", way == "Climb>Climb+hang>Climb+rise>Climb+cross>Idle"
    and at.y + HY - 100 >= 16, way)
M.setSetting("climbOver", true)
offWall()

-- a sill 20 deep under a wall: no footing of 16 with the hull clear of the wall
grabHull(300); M.box("upper", -500, 120, 300, 500, 400, 900)
way = ontoLedge(3)
check("a sill 20 deep under a wall: not stood on", way == "Climb", way)
offWall()

-- the walkway again, with the storey above it only 100 over it: no room to stand
grabHull(300); M.box("upper", -500, 135, 300, 500, 400, 400); M.box("over", -500, 100, 400, 500, 400, 900)
way = ontoLedge(3)
check("a walkway with 100 of headroom: not stood on", way == "Climb", way)
offWall()

-- a niche 20 wide and 35 deep in the wall, its floor at 300: the hull is 58 wide
grabHull(300); M.box("left", -500, 100, 300, -10, 400, 900); M.box("right", 10, 100, 300, 500, 400, 900)
M.box("back", -10, 135, 300, 10, 400, 900)
way = ontoLedge(3)
check("a niche 20 wide in the wall: not stood on", way == "Climb", way)
offWall()

-- a block 24 wide standing on a walkway under a wall, looked at from beside
-- the wall with the feet 100 under its top: the block's top ends beside the body
grabHull(200); M.box("upper", -500, 135, 200, 500, 400, 900); M.box("block", -12, 100, 200, 12, 135, 300)
mwSelf.position = v3(0, 100 - HY - 3, 200)
local he = v3(29.28, HY, 66.5)
local shape = require("openmw.nearby").COLLISION_SHAPE_TYPE.Aabb
local plan, why = Sense.probeLedgeTopOut(mwSelf, he, shape, v3(0, 100, 266), v3(0, -1, 0))
check("a top 24 wide and 35 deep under a wall: not stood on, it ends beside the body",
    plan == nil and tostring(why):match("ends beside the body") ~= nil, tostring(why))
-- the same top, wide: taken, and measured
M.boxes[#M.boxes].min = v3(-500, 100, 200)
M.boxes[#M.boxes].max = v3(500, 135, 300)
plan, why = Sense.probeLedgeTopOut(mwSelf, he, shape, v3(0, 100, 266), v3(0, -1, 0))
check("  the same top, wide: 35 deep, the wall 35 behind its edge, the hull's centre 3.5 past the edge",
    plan ~= nil and plan.narrow and near(plan.narrow.depth, 35, 0.6) and near(plan.narrow.wall, 35, 0.6)
    and near(plan.narrow.at, 35 - HY - 3, 0.6) and near(plan.standFeet.z, 304, 0.1),
    plan and plan.narrow and (plan.narrow.depth .. " / " .. tostring(plan.narrow.wall) .. " / " .. plan.narrow.at) or tostring(why))
offWall()

-- the edge of a flat roof, 40 out over the wall
grabHull(600); M.box("eave", -500, 60, 600, 500, 400, 612)
seq = climbUp(10)
check("the edge of a roof 40 out: round it, a hang on it, and over", seq:match("^Climb>Climb%+hang>.*Idle$") ~= nil,
    seq)
check("  standing on the roof", near(pos().z, 612, 3) and pos().y > 60, tostring(pos()))
check("  nothing held", lev() == 0 and not M.override.movement)
offWall()

-- the same with FLOW's Mantle off: the climb's own way over has to clear it
-- (plain rays for this one: the flight over ends when the floor probe, a
-- sphere, first touches the roof's edge; the engine's hull stands there, on
-- its box, and the sim's walking body, a point, would drop past the edge)
M.setSetting("stateMantle", false)
grabHull(600); M.sphereCasts = false; M.box("eave", -500, 60, 600, 500, 400, 612)
seq = climbUp(10)
check("  Mantle off: the climb's own way over", seq == "Climb>Climb+hang>Climb+rise>Climb+cross>Idle"
    and near(pos().z, 612, 3) and pos().y > 60, seq .. " " .. tostring(pos()))
M.setSetting("stateMantle", true)
offWall()

-- The thatched roof of a Seyda Neen shack, as its collision shape showed in
-- the game (2026-12-25): a soffit 8 out at the wall's top, an edge that leans
-- out to 14 at 26 up, then the roof leaning back at 71 degrees. In steps 2
-- high, the boxes here having no slopes.
local function thatch(H)
    local z = H
    while z < H + 25.7 do
        M.box("eave", -500, 100 - (8.3 + (z + 2 - H) * 0.218), z, 500, 400, z + 2)
        z = z + 2
    end
    while z < H + 200 do
        M.box("roof", -500, 100 - (13.9 - (z - (H + 25.7)) * 0.344), z, 500, 400, z + 2)
        z = z + 2
    end
end
-- hold Up until the feet are at `z`, or `seconds`; the least clearance the
-- hull's near top edge had from the roof's edge on the way, and whether the
-- climb ever stood still for half a second
local function upTo(z, seconds)
    M.pressed.MoveForward = true
    local stuck, still, lastZ = false, 0, pos().z
    for _ = 1, 60 * seconds do
        M.step()
        if M.state() ~= "Climb" or pos().z >= z then break end
        if pos().z - lastZ < 0.05 then still = still + 1 else still = 0 end
        if still >= 30 then stuck = true end
        lastZ = pos().z
    end
    M.pressed.MoveForward = nil
    return stuck
end

grabHull(400); thatch(400)
M.run(1.0)
local stuck = upTo(470, 8)
check("a thatched roof's edge (8 to 14 out, leaning): out round it and up past it",
    M.state() == "Climb" and pos().z >= 470, M.state() .. " z=" .. pos().z)
check("  without standing still under it", not stuck)
check("  and on the roof's own slope after it, not held off it", Climb.debug().bumpOut == 0
    and Climb.debug().wallNormal.z > 0.1, Climb.debug().bumpOut .. " " .. tostring(Climb.debug().wallNormal))
offWall()

-- the same edge, and the wall's plane as the fan has it some degrees off (a
-- wall of logs): it leans out over the climber, 10 at the head's height.
-- The feeler measured from that plane and never reached the edge.
grabHull(400); thatch(400)
M.run(1.0)
local realFan = Sense.sampleWallFan
Sense.sampleWallFan = function(...)
    local fan = realFan(...)
    if fan then fan.normal = (fan.normal + v3(0, 0, -0.14)):normalize() end
    return fan
end
stuck = upTo(330, 8)
Sense.sampleWallFan = realFan
check("  with the wall's plane 8 degrees off: still out round it and up", M.state() == "Climb" and pos().z >= 330,
    M.state() .. " z=" .. pos().z)
offWall()

-- the same edge and no underside for the feeler to find (the mesh is open
-- under it): the head stops, and that is enough
grabHull(400); thatch(400)
M.run(1.0)
local underside = false
local nearby = require("openmw.nearby")
local realCast = nearby.castRay
nearby.castRay = function(a, b, opts)
    local r = realCast(a, b, opts)
    -- a ray straight up that finds a face looking down: not there
    if r.hit and not (opts and opts.radius) and math.abs(a.x - b.x) + math.abs(a.y - b.y) < 1e-6 and b.z > a.z
       and r.hitNormal.z < -0.5 then
        underside = true
        return { hit = false }
    end
    return r
end
stuck = upTo(330, 8)
nearby.castRay = realCast
check("  with no underside to find: the head stops under it, then out round it and up",
    underside and M.state() == "Climb" and pos().z >= 330, tostring(underside) .. " " .. M.state() .. " z=" .. pos().z)
offWall()

-- the end of a beam over one shoulder only: the middle feeler passes it
grabHull(900); M.box("beam", 14, 80, 300, 30, 100, 316)
stuck = upTo(250, 8)
check("the end of a beam 20 out over one shoulder: out round it and up", M.state() == "Climb" and pos().z >= 250,
    M.state() .. " z=" .. pos().z)
offWall()

-- a ceiling: deeper than a bump
grabHull(600); M.box("roof", -500, -200, 640, 500, 400, 900)
seq = climbUp(6)
check("a ceiling out over the climber is no bump: still under it", seq == "Climb" and Climb.debug().bumpOut == 0
    and pos().z < 520, seq .. " z=" .. pos().z .. " out=" .. Climb.debug().bumpOut)
offWall()
M.hullBox = false
M.sphereCasts = false

--------------------------------------------------------------------------------
print("[9] fatigue: the grip")
local Bar = require("scripts/Flow/core/climb_bar")
local fat = M.stats.fatigue
local function barShown() local shown = Bar.state(); return shown end
local function barWidth() local _, w = Bar.state(); return w end
local rate = M.SkillCheck.drainRate(8.0)
check("the rate follows skill as a move's cost does (8 x 1.25 at Acrobatics 30, Agility 40)", near(rate, 10.0, 0.01), rate)

grab(600)
M.run(0.5)
local f0 = fat.current
M.run(1.0)
check("holding still takes nothing", fat.current == f0, f0 - fat.current)
for _ = 1, 60 do fat.current = fat.current + 3.5 / 60; M.step() end
check("  and resting gives nothing back on a wall", near(fat.current, f0, 0.01), fat.current - f0)
fat.current = fat.current - 50; M.step()
check("  what else takes fatigue still does", near(fat.current, f0 - 50, 0.01), fat.current - f0)
fat.current = fat.current + 40; M.step()
check("  and a potion's fatigue comes through", near(fat.current, f0 - 10, 0.2), fat.current - f0)
f0 = fat.current
M.pressed.MoveForward = true; M.run(1.0); M.pressed.MoveForward = nil
check("moving takes it: 10 a second here", near(f0 - fat.current, 10.0, 0.6), f0 - fat.current)
check("  the bar shows what is left", barShown() and near(barWidth(), 112 * fat.current / 200, 1.5), barWidth())
tap("Sneak"); M.run(1.0)
check("  and goes when the wall is let go of", not barShown())

grab(600)
M.pressed.MoveForward = true; M.run(1.0)
fat.current = 4
local fell = false
for _ = 1, 60 do M.step(); if M.state() ~= "Climb" then fell = true; break end end
M.pressed.MoveForward = nil
check("no fatigue left: the grip is lost", fell and M.state() == "Airborne" and lev() == 0 and Climb.debug().exhausted,
    M.state() .. " fatigue=" .. fat.current)
M.step()
check("  the bar stays while too exhausted", barShown())
local sounds = #M.sounds
fat.current = 200
key(); M.step()
check("rested at once, but not before the recovery time: the key takes no hold", M.state() ~= "Climb", M.state())
check("  quietly (Denied Move Sound is off by default)", #M.sounds == sounds, #M.sounds - sounds)
M.setSetting("soundDeny", true)
key(); M.step()
check("  with the deny sound when that is on", M.state() ~= "Climb" and #M.sounds == sounds + 1
    and tostring(M.sounds[#M.sounds].file):find("deny") ~= nil, #M.sounds - sounds)
M.setSetting("soundDeny", false)
M.run(1.6)
key(); M.step()
check("after it, with fatigue back: a hold again", M.state() == "Climb" and not Climb.debug().exhausted, M.state())

M.pressed.MoveForward = true; M.run(0.5)
fat.current = 2
for _ = 1, 60 do M.step(); if M.state() ~= "Climb" then break end end
M.pressed.MoveForward = nil
M.run(2.5)
fat.current = 0.10 * 200
key(); M.step()
check("the time is up but a tenth of the bar is not enough", M.state() ~= "Climb" and Climb.debug().exhausted, M.state())
fat.current = 0.16 * 200
key(); M.step()
check("  15% is", M.state() == "Climb", M.state())
tap("Sneak"); M.run(1.0)

-- taking hold with next to nothing
M.stats.fatigue.current = 200; Climb.reset()
M.reset(v3(0, 40, 0), 0); M.flight = true; M.cameraMode = camera.MODE.ThirdPerson
wall(600)
fat.current = 1.5
key(); M.step()
check("under 2 fatigue: no hold is taken", M.state() ~= "Climb" and Climb.debug().exhausted, M.state())

grab(600)
M.pressed.MoveForward = true
for _ = 1, 60 * 8 do M.step(); if Climb.debug().top == "hang" then break end end
fat.current = 0
seq = {}
for _ = 1, 60 * 3 do
    M.step()
    if seq[#seq] ~= M.state() then seq[#seq + 1] = M.state() end
    if M.state() == "Idle" then break end
end
M.pressed.MoveForward = nil
M.run(0.5)
check("out of fatigue with the top in hand: still over it", M.state() == "Idle" and near(pos().z, 600, 3),
    table.concat(seq, ">") .. " z=" .. pos().z)

M.setSetting("fatigueDrain", 0)
grab(600)
fat.current = 0
M.pressed.MoveForward = true; M.run(1.0); M.pressed.MoveForward = nil
check("Climbing Fatigue 0: climbing is free, and needs none", M.state() == "Climb" and fat.current == 0 and pos().z > 50,
    M.state() .. " z=" .. pos().z)
check("  and there is no bar", not barShown())
tap("Sneak"); M.run(1.0)
M.setSetting("fatigueDrain", 8.0)
M.setSetting("staminaScale", 0)
check("Fatigue Cost 0 does the same", M.SkillCheck.drainRate(8.0) == 0)
M.setSetting("staminaScale", 1.0)
M.setSetting("showClimbBar", false)
grab(600); M.run(0.2)
check("the bar can be switched off", M.state() == "Climb" and not barShown())
M.setSetting("showClimbBar", true)
tap("Sneak"); M.run(1.0)

--------------------------------------------------------------------------------
print("[10] Jump takes hold of a wall")
-- in the air against a tall, featureless wall (no ledge for a wall jump)
local function inTheAir()
    M.stats.fatigue.current = 200; Climb.reset()
    M.reset(v3(0, 40, 0), 0); M.flight = true; M.cameraMode = camera.MODE.ThirdPerson
    wall(3000)
    M.run(0.3)
    M.player.vz = 200
    M.run(0.15)
end
inTheAir()
tap("Jump")
check("Jump pressed in the air, facing a wall: a hold", M.state() == "Climb" and lev() > 0, M.state())
tap("Sneak"); M.run(1.0)

M.setSetting("jumpGrab", false)
inTheAir()
tap("Jump")
check("  switched off: none", M.state() == "Airborne", M.state())
M.run(1.0)
M.setSetting("jumpGrab", true)

-- off the ground: the press, the engine's jump, then Jump let go
local function groundJump(forward)
    M.stats.fatigue.current = 200; Climb.reset()
    M.reset(v3(0, 60, 0), 0); M.flight = true; M.cameraMode = camera.MODE.ThirdPerson
    wall(3000)
    M.pressed.MoveForward = forward or nil
    M.run(0.3)
    M.pressed.Jump = true; M.step()
    M.player.vz = 380
    M.pressed.Jump = nil
    local grabbedAt, vzThen = nil, nil
    for _ = 1, 120 do
        local vz = M.player.vz
        M.step()
        if M.state() == "Climb" then grabbedAt, vzThen = pos().z, vz; break end
    end
    M.pressed.MoveForward = nil
    return grabbedAt, vzThen
end
local gz, gvz = groundJump(true)
check("a jump off the ground with Forward held into a wall: a hold", gz ~= nil, M.state())
check("  at the top of the jump, not at its foot", gz and gz > 60 and gvz and gvz < 30, tostring(gz) .. " vz=" .. tostring(gvz))
tap("Sneak"); M.run(1.5)
gz = groundJump(false)
check("  without Forward: a jump", gz == nil and M.state() == "Idle", M.state())

-- a running jump: the engine carries the body toward the wall (150 u/s here)
local function runningJump(fromY, backToIdleAt)
    M.stats.fatigue.current = 200; Climb.reset()
    M.reset(v3(0, fromY, 0), 0); M.flight = true; M.cameraMode = camera.MODE.ThirdPerson
    wall(3000)
    M.pressed.MoveForward = true
    M.run(0.3)
    M.pressed.Jump = true; M.step()
    M.player.vz = 380
    M.pressed.Jump = nil
    local grabbedAt, vzThen = nil, nil
    for i = 1, 150 do
        local p = pos()
        if p.y < 66 then M.player.position = v3(p.x, math.min(66, p.y + 2.5), p.z) end
        if i == backToIdleAt then M.SM.setState("Idle") end
        local vz = M.player.vz
        M.step()
        if M.state() == "Climb" then grabbedAt, vzThen = pos(), vz; break end
        if i > 10 and pos().z <= 0 then break end
    end
    M.pressed.MoveForward = nil
    return grabbedAt, vzThen
end
local gp, gv = runningJump(-100)
check("a running jump, the wall still out of reach at its top: a hold when it comes within reach",
    gp ~= nil and gv < 0 and gp.z > 20, tostring(gp) .. " vz=" .. tostring(gv))
tap("Sneak"); M.run(1.5)
gp = runningJump(-100, 20)
check("  the foot of a rock read as ground for a moment (Idle, then the air again): the same jump still",
    gp ~= nil, M.state())
tap("Sneak"); M.run(1.5)

-- no jump, no hold: a step off an edge with Forward held into a wall
M.stats.fatigue.current = 200; Climb.reset()
M.reset(v3(0, 60, 0), 0); M.flight = true; M.cameraMode = camera.MODE.ThirdPerson
wall(3000)
M.run(1.0)
M.player.position = v3(0, 60, 250)
M.pressed.MoveForward = true
local heldWall = false
for _ = 1, 90 do M.step(); if M.state() == "Climb" then heldWall = true end end
M.pressed.MoveForward = nil
check("a fall no jump began, Forward held into a wall: no hold", not heldWall and M.state() == "Idle", M.state())

-- a hold taken by a jump and let go of with the key, Forward still held
inTheAir()
tap("Jump")
M.pressed.MoveForward = true
M.run(0.5)
key(); M.step()
local again = false
for _ = 1, 60 do M.step(); if M.state() == "Climb" then again = true end end
M.pressed.MoveForward = nil
check("the wall let go of with the key, Forward still held: not taken hold of again", not again, M.state())
M.run(1.5)

-- a ledge in the jump's reach is the ladder's, not the wall's
M.stats.fatigue.current = 200; Climb.reset()
M.reset(v3(0, 60, 0), 0); M.flight = true; M.cameraMode = camera.MODE.ThirdPerson
wall(220)
M.pressed.MoveForward = true; M.run(0.3)
M.pressed.Jump = true; M.step(); M.player.vz = 380
seq = {}
for _ = 1, 120 do
    M.step()
    if seq[#seq] ~= M.state() then seq[#seq + 1] = M.state() end
    if M.state() ~= "Airborne" and #seq > 1 then break end
end
M.pressed = {}
check("a ledge in the jump's reach comes first", seq[#seq] ~= "Climb" and seq[#seq] ~= "Airborne", table.concat(seq, ">"))
M.run(2.0)

-- Jump lets go: the same press, and one right after, do not take hold again
grab(3000)
M.pressed.MoveForward = true; M.run(2.0); M.pressed.MoveForward = nil
tap("Jump")
check("Jump lets go of the wall", M.state() == "Airborne", M.state())
M.run(0.1)
check("  and stays let go", M.state() == "Airborne", M.state())
tap("Jump")
check("  a press right after takes no hold", M.state() == "Airborne", M.state())
M.run(0.3)
tap("Jump")
check("  one a moment later does", M.state() == "Climb", M.state())
tap("Sneak"); M.run(2.0)

--------------------------------------------------------------------------------
print("[11] a save made on the wall")
grab(600)
M.pressed.MoveForward = true; M.run(1.0); M.pressed.MoveForward = nil
local zSaved = pos().z
local saved = M.main.engineHandlers.onSave()
check("the save carries the wall's direction and the view the player had",
    saved.climb ~= nil and near(saved.climb.yaw, 0, 0.05) and saved.climb.view == camera.MODE.ThirdPerson,
    saved.climb and saved.climb.view)
-- What a load leaves: the script afresh, nothing held, the engine's camera
-- in first person, the body where it was.
M.SM.setState("Idle")
M.cameraMode = camera.MODE.FirstPerson
M.main.engineHandlers.onLoad({ climb = saved.climb })
M.step()
check("the load takes hold again, in the view from before the save", M.state() == "Climb"
    and M.cameraMode == camera.MODE.ThirdPerson and lev() > 0, M.state() .. " mode " .. M.cameraMode)
M.run(0.5)
check("  where it was", near(pos().z, zSaved, 8), pos().z - zSaved)
tap("Sneak"); M.step(); M.step()
check("  letting go keeps it", M.cameraMode == camera.MODE.ThirdPerson, M.cameraMode)
M.run(1.5)

grab(600)
M.pressed.MoveForward = true; M.run(1.0); M.pressed.MoveForward = nil
saved = M.main.engineHandlers.onSave()
M.SM.setState("Idle")
M.resetWorld()
M.cameraMode = camera.MODE.Preview
M.main.engineHandlers.onLoad({ climb = saved.climb })
M.step(); M.step()
check("no wall there after the load: no hold", M.state() ~= "Climb" and lev() == 0, M.state())
check("  the view and the body put right", M.cameraMode == camera.MODE.ThirdPerson
    and near(mwSelf.rotation:getPitch(), 0, 0.01), M.cameraMode)
M.run(2.0)

M.reset(v3(0, 40, 0), 0)
check("a save made on the ground carries no climb", M.main.engineHandlers.onSave().climb == nil)

--------------------------------------------------------------------------------
print("[12] nothing leaks")
M.stats.fatigue.current = 200; Climb.reset()
M.reset(v3(0, 40, 0), 0)
check("after all of it: no Levitate, no overrides, camera switches on",
    lev() == 0 and not M.override.movement and not M.override.combat
    and not M.camOff.mode.FLOW_AMF and not M.camOff.standing.FLOW_AMF)
check("the controls are at rest", mwSelf.controls.movement == 0 and mwSelf.controls.sideMovement == 0
    and mwSelf.controls.yawChange == 0 and mwSelf.controls.pitchChange == 0)

print(string.format("\n%d passed, %d failed", pass, fail))
os.exit(fail == 0 and 0 or 1)
