---@omw-context player
-- Mantle. Climbs onto a waist-to-head surface.
local BaseState = require('scripts/Flow/states/base_state')
local SkillCheck = require('scripts/Flow/core/skill_check')
local Anim = require('scripts/Flow/playerAnim')
local mwSelf = require('openmw.self')
local util = require('openmw.util')
local core = require('openmw.core')
local nearby = require('openmw.nearby')
local Settings = require('scripts/Flow/settings')
local Log = require('scripts/Flow/core/log')
local Sensor = require('scripts/Flow/core/sensor')
local Geom = require('scripts/Flow/core/geom')
local Refusal = require('scripts/Flow/core/refusal')
local Body = require('scripts/Flow/core/body')
local CamTilt = require('scripts/Flow/core/cam_tilt')
local Moving = require('scripts/Flow/core/moving')

local MantleState = BaseState.new("Mantle", {
    overrides = "all", teleports = true, anim = "oneshot",
})

local DEST_HEAD_PROBE = 90.0
local DEST_FLOOR_PROBE = 200.0
local DEST_FLOOR_TOLERANCE = 60.0
local DEST_RAY_OPTS = {
    ignore = mwSelf,
    collisionType = nearby.COLLISION_TYPE.World + nearby.COLLISION_TYPE.HeightMap
}

local MIN_DURATION = 0.58   -- pwmantle 0.4s at speed .7; shorter cuts the clip
local CLIMB_SPEED_UNITS_PER_SEC = 200.0
local LANDING_BUFFER = 35.0
-- A floor found under a proud lip is climbed onto only this far above the
-- start (lower is a vault's or a step's, not a climb). From a hang (a
-- vouched lip) any floor over the hanging feet will do: the body is already
-- off the ground, and the hands were on the proud part.
local MIN_RISE = 40.0
local MIN_RISE_HANG = 5.0
-- ...and the finish over it is no higher than this above that floor (a
-- step down off the climb, not a fall).
local MAX_DROP_AFTER = 160.0
local LEDGE_PUSH_IN = 45.0   -- distance past the ledge edge to finish
local PUSH_INS = { LEDGE_PUSH_IN, 32.0, 60.0 }   -- tried in order until the body fits
local TIMEOUT_MAX = 2.0
local COMPLETION_GRACE = 0.06

local refusal = Refusal.new(0.35, 40.0)

local timeInState = 0
local totalDuration = 0

local probing = false   -- a look-ahead (LedgeHang asking "could I climb from there?")
local probeWhy = nil     -- why the last look-ahead said no (for the asker's log)
local function refuse(ledge, why)
    if probing then probeWhy = why; return nil end
    refusal:block(ledge)
    Log.print("[FLOW][mantle] refused: " .. why)
    return nil
end

-- payload: { ledge = pos, vouched = bool } from LedgeHang, else the Sensor.
-- A vouched ledge (from a hang) skips the refusal memory only: the
-- destination is checked either way.
function MantleState:canEnter(payload)
    local ledge, vouched
    if payload and payload.ledge then
        ledge, vouched = payload.ledge, payload.vouched
    elseif Sensor.data.interaction == "Mantle" then
        -- from the sensor only: a hang, a shimmy or the water hands its lip over
        if not Moving.ok() then return nil end
        ledge = Sensor.data.targetPos
    end
    if not ledge then return nil end
    if not vouched and refusal:blocks(ledge) then return nil end

    local startPos = (payload and payload.from) or mwSelf.position
    local pushDir = Geom.flat(ledge - startPos) or Geom.forward(mwSelf)

    local targetPos, why
    for _, push in ipairs(PUSH_INS) do
        local t = ledge + util.vector3(0, 0, LANDING_BUFFER) + pushDir * push
        if t.z <= startPos.z then why = "target at or below start height"; break end
        local ok, w, floorZ = Geom.standable(t, Body.height(), DEST_FLOOR_PROBE, DEST_FLOOR_TOLERANCE, DEST_RAY_OPTS)
        if Log.on() and not ok and not probing then
            print(string.format("[FLOW][mantle] push %d: %s (start %.0f %.0f %.0f, ledge %.0f %.0f %.0f, target %.0f %.0f %.0f, floor %s)", push, w, startPos.x, startPos.y,
                startPos.z, ledge.x, ledge.y, ledge.z, t.x, t.y, t.z, floorZ and string.format("%.0f", floorZ) or "-"))
        end
        -- The lip stands proud of the floor behind it: a railing or a rope bar,
        -- the top of a post, a dock piling or cleat, a trim board. Go over it
        -- at the lip's height and drop onto the floor behind, if that floor is
        -- still above the start (a climb, not a vault) and the drop is short.
        -- (A hang on a dock's rail refused every climb with "floor too low",
        -- while a mantle from below, which saw the deck, went.)
        if not ok and w == "floor too low" and floorZ
            and floorZ >= startPos.z + (vouched and MIN_RISE_HANG or MIN_RISE)
            and t.z - floorZ <= MAX_DROP_AFTER then
            ok, w = Geom.standable(util.vector3(t.x, t.y, floorZ + Geom.SURFACE_LIFT), Body.height(),
                DEST_FLOOR_PROBE, DEST_FLOOR_TOLERANCE, DEST_RAY_OPTS)
        end
        if ok then ok, w = Geom.bodyClear(t, DEST_RAY_OPTS) end
        if ok and Geom.indoors() then ok, w = Geom.insideShell(t, DEST_RAY_OPTS) end
        local rise = util.vector3(startPos.x, startPos.y, t.z)
        local crown = util.vector3(0, 0, Body.height() - 2)
        if ok and nearby.castRay(startPos + crown, rise + crown, DEST_RAY_OPTS).hit then ok, w = false, "no room to rise" end
        if ok then ok, w = Geom.pathClear(rise, t, DEST_RAY_OPTS) end
        if ok then targetPos = t; break end
        why = w
    end
    if not targetPos then return refuse(ledge, why or "no room") end

    return {
        startPos = startPos,
        risePos = util.vector3(startPos.x, startPos.y, targetPos.z),
        targetPos = targetPos,
        duration = math.max(MIN_DURATION, (targetPos.z - startPos.z) / CLIMB_SPEED_UNITS_PER_SEC),
    }
end

-- Would a climb onto `ledge` go from `from` (a hang spot not yet taken)?
-- The full destination check, with no refusal remembered and nothing logged.
function MantleState.climbableFrom(ledge, from)
    probing = true
    probeWhy = nil
    local ok, plan = pcall(MantleState.canEnter, MantleState, { ledge = ledge, vouched = true, from = from })
    probing = false
    if not ok then probeWhy = "error: " .. tostring(plan) end
    return ok and plan ~= nil
end

-- Why the last climbableFrom said no, or nil.
function MantleState.probeReason() return probeWhy end

function MantleState:enter(plan)
    Anim.fitNext(plan.duration + COMPLETION_GRACE)
    SkillCheck.attempt("Mantle")
    totalDuration = plan.duration
    timeInState = 0
    CamTilt.start("mantle", plan.duration)
    core.sendGlobalEvent('FLOW_Mantle_Start', {
        actor = mwSelf,
        startPos = plan.startPos,
        risePos = plan.risePos,
        targetPos = plan.targetPos,
        duration = plan.duration,
    })
end

function MantleState:exit()
    core.sendGlobalEvent('FLOW_Mantle_Cancel', { actor = mwSelf })
    CamTilt.stop()
end

function MantleState:update(dt, syncData, inputData)
    timeInState = timeInState + dt

    if timeInState >= totalDuration + COMPLETION_GRACE then
        if SkillCheck.botched() then return "Stumble" end
        return "Idle"
    end

    if timeInState > TIMEOUT_MAX then
        return "Airborne"
    end
end

return MantleState
