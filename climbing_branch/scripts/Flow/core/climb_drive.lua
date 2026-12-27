---@omw-context player
-- Steering a levitating actor to a wanted velocity. For Climb.
--
-- A flying actor moves along its own facing, pitch included, at the engine's
-- fly speed times the size of the movement control (movementsolver.cpp). So a
-- velocity is reached by turning the actor (yawChange, pitchChange) and
-- setting movement and sideMovement. Jump, sneak and run do nothing in flight.
--
-- Drive.apply writes the controls and must run in a state's frame(), after
-- the built-in scripts: see StateManager.frame. Everything else here only
-- computes. Carried over from the standalone BOTW Climbing mod.
local mwSelf = require('openmw.self')
local util = require('openmw.util')
local C = require('scripts/Flow/core/climb_const')

local v3 = util.vector3

local Drive = {
    -- what the last apply asked for, for the checks made on the next update
    lastCmdSpeed = 0,
    lastCmdZ = 0,
    -- measured travel over commanded travel, slowly followed: the engine's
    -- speed differs from the formula with the animation's cadence and the race
    speedScale = 1.0,
}

-- Which way the pitch leans when the motion is near vertical. Latched, or a
-- climb straight up flips the body 180 degrees on a sign change of ~0.
local pitchSide = 1

local function isFinite(x)
    return type(x) == 'number' and x == x and math.abs(x) < math.huge
end

local function clamp(x, lo, hi)
    if not isFinite(x) then return lo end
    if x < lo then return lo end
    if x > hi then return hi end
    return x
end
Drive.clamp = clamp

local function wrapAngle(a)
    if not isFinite(a) then return 0 end
    return ((a + math.pi) % (2 * math.pi)) - math.pi
end

function Drive.reset()
    Drive.lastCmdSpeed, Drive.lastCmdZ = 0, 0
    Drive.speedScale = 1.0
    pitchSide = 1
end

-- All channels to rest. yawChange and pitchChange are per frame in the
-- engine, but another script's value may still be in them.
function Drive.hold()
    local c = mwSelf.controls
    c.movement = 0
    c.sideMovement = 0
    c.yawChange = 0
    c.pitchChange = 0
    c.jump = false
    c.use = mwSelf.ATTACK_TYPE.NoAttack
    Drive.lastCmdSpeed, Drive.lastCmdZ = 0, 0
end

-- Fly at `vCmd` (world units/s), turning toward `targetYaw`. `yawOnly`: no
-- sideMovement (for "turn to movement direction" users; the body then faces
-- along the wall while moving sideways). `nativeFly`: the engine's fly speed
-- now (Hull.computeNativeFlySpeed). `pitchCap` (radians, optional; the
-- first-person tilt cap) and `wallN` (the wall's normal): when the motion
-- would pitch the body further than the cap, the body points `pitchCap` off
-- the wall's inward normal, toward the motion along the wall, and moves
-- FORWARD at the speed whose share along the wall is the wanted speed. The
-- rest presses into the wall, and the wall's collision turns the push into the
-- climb (SahJop's "always forward, tilt toward where you're going",
-- 2026-12-26). Measured off the wall, not off level: on a wall leaning back,
-- a tilt off level pressed against the way down. The spring's small push off
-- the wall is dropped there: the hull rests on the wall.
function Drive.apply(vCmd, targetYaw, yawOnly, nativeFly, dt, pitchCap, wallN)
    local c = mwSelf.controls
    local actorYaw = mwSelf.rotation:getYaw()
    local actorPitch = mwSelf.rotation:getPitch()
    if not (isFinite(actorYaw) and isFinite(actorPitch)) then return end
    local speedCmd = vCmd:length()
    if not isFinite(speedCmd) then return end

    Drive.lastCmdSpeed = speedCmd
    Drive.lastCmdZ = vCmd.z

    local dyaw = wrapAngle(targetYaw - actorYaw)
    local maxTurn = C.YAW_TURN_RATE * dt
    if math.abs(dyaw) < C.YAW_DEADBAND then
        dyaw = 0
    else
        dyaw = clamp(dyaw, -maxTurn, maxTurn)
    end

    c.use = mwSelf.ATTACK_TYPE.NoAttack

    if speedCmd <= 1.0 or nativeFly <= 1.0 then
        c.movement = 0
        c.sideMovement = 0
        c.yawChange = dyaw
        c.pitchChange = clamp(-actorPitch, -maxTurn, maxTurn)
        c.jump = false
        return
    end

    local nextYaw = actorYaw + dyaw
    local fx, fy = math.sin(nextYaw), math.cos(nextYaw)
    local vNorm = vCmd / speedCmd
    local forward = vNorm.x * fx + vNorm.y * fy
    local side = yawOnly and 0 or (vNorm.x * fy - vNorm.y * fx)
    local vz = vNorm.z

    local pitched = math.sqrt(forward * forward + vz * vz)
    if math.abs(forward) > C.VERTICAL_LEAN * pitched then
        pitchSide = forward > 0 and 1 or -1
    end
    local sign = (math.abs(forward) > 1e-4) and (forward > 0 and 1 or -1) or pitchSide

    local pitchLimit = math.pi / 2 - C.PITCH_MARGIN
    local targetPitch = pitched > 1e-6
        and clamp(-math.atan2(vz * sign, math.abs(forward)), -pitchLimit, pitchLimit)
        or 0

    local effFly = math.max(10.0, nativeFly * Drive.speedScale)
    if pitchCap and pitchCap > 0.05 and math.abs(targetPitch) > pitchCap then
        local n = wallN or v3(-fx, -fy, 0)
        local along = vCmd - n * vCmd:dot(n)
        local alongSpeed = along:length()
        if alongSpeed > 1.0 then
            local t = along / alongSpeed
            local fwd = (t * math.sin(pitchCap) - n * math.cos(pitchCap))
            local fwdSpeed = alongSpeed / math.sin(pitchCap)
            -- in the body's frame: facing (fx, fy), right (fy, -fx)
            local fF = fwd.x * fx + fwd.y * fy
            local fR = fwd.x * fy - fwd.y * fx
            local wantPitch = clamp(-math.atan2(fwd.z, math.max(1e-4, fF)), -pitchLimit, pitchLimit)
            local dp = wantPitch - actorPitch
            c.yawChange = dyaw
            c.pitchChange = dp
            c.jump = false
            if math.abs(dp) > 0.35 then
                c.movement, c.sideMovement = 0, 0
            else
                local fPlane = math.sqrt(fF * fF + fwd.z * fwd.z)
                c.movement = clamp(fwdSpeed * fPlane / effFly, 0, C.CONTROL_CAP)
                c.sideMovement = yawOnly and 0 or clamp(fwdSpeed * fR / effFly, -C.CONTROL_CAP, C.CONTROL_CAP)
            end
            return
        end
    end

    local dpitch = targetPitch - actorPitch
    local mag = clamp(speedCmd / effFly, 0, C.CONTROL_CAP)

    -- all four channels, every frame: whatever a built-in script wrote is gone
    c.yawChange = dyaw
    c.pitchChange = dpitch
    c.jump = false

    -- a large pitch swing takes a frame to land: no thrust along the old pitch
    if math.abs(dpitch) > 0.35 then
        c.movement = 0
        c.sideMovement = 0
    else
        c.movement = mag * sign * pitched
        c.sideMovement = mag * side
    end
end

-- The velocity that takes the feet to `targetFeet`, easing in over the last
-- units. Returns it and the distance left; a zero velocity within 1 unit.
function Drive.toward(targetFeet, maxSpeed)
    local delta = targetFeet - mwSelf.position
    local dist = delta:length()
    if dist <= 1.0 then return v3(0, 0, 0), 0 end
    local speed = math.min(maxSpeed, math.max(35.0, dist * 7.5))
    return (delta / dist) * speed, dist
end

-- Follow the measured speed, gently.
function Drive.observe(actualSpeed)
    if Drive.lastCmdSpeed > 45.0 and actualSpeed > 20.0 then
        local obs = clamp(actualSpeed / Drive.lastCmdSpeed, 0.5, 1.8)
        Drive.speedScale = clamp(Drive.speedScale * 0.94 + (Drive.speedScale * obs) * 0.06, 0.65, 1.55)
    end
end

return Drive
