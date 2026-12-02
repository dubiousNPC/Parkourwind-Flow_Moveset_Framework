---@omw-context player
-- Mantle. Climbs onto a waist-to-head surface.
local BaseState = require('scripts/Flow/states/base_state')
local SkillCheck = require('scripts/Flow/core/skill_check')
local Anim = require('scripts/Flow/playerAnim')
local mwSelf = require('openmw.self')
local util = require('openmw.util')
local core = require('openmw.core')
local camera = require('openmw.camera')
local nearby = require('openmw.nearby')
local Settings = require('scripts/Flow/settings')
local Sensor = require('scripts/Flow/core/sensor')
local Geom = require('scripts/Flow/core/geom')
local Refusal = require('scripts/Flow/core/refusal')
local Body = require('scripts/Flow/core/body')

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
local LEDGE_PUSH_IN = 45.0   -- distance past the ledge edge to finish
local PUSH_INS = { LEDGE_PUSH_IN, 32.0, 60.0 }   -- tried in order until the body fits
local TIMEOUT_MAX = 2.0
local COMPLETION_GRACE = 0.06

local CAM_PITCH_DIP = 5.0    -- degrees
local CAM_ROLL_MAG = 2.0     -- degrees

local refusal = Refusal.new(0.35, 40.0)

local timeInState = 0
local totalDuration = 0

local function refuse(ledge, why)
    refusal:block(ledge)
    if Settings.debugMode() then print("[FLOW][mantle] refused: " .. why) end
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
        ledge = Sensor.data.targetPos
    end
    if not ledge then return nil end
    if not vouched and refusal:blocks(ledge) then return nil end

    local startPos = mwSelf.position
    local pushDir = Geom.flat(ledge - startPos) or Geom.forward(mwSelf)

    local targetPos, why
    for _, push in ipairs(PUSH_INS) do
        local t = ledge + util.vector3(0, 0, LANDING_BUFFER) + pushDir * push
        if t.z <= startPos.z then why = "target at or below start height"; break end
        local ok, w = Geom.standable(t, Body.height(), DEST_FLOOR_PROBE, DEST_FLOOR_TOLERANCE, DEST_RAY_OPTS)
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

function MantleState:enter(plan)
    Anim.fitNext(plan.duration + COMPLETION_GRACE)
    SkillCheck.attempt("Mantle")
    totalDuration = plan.duration
    timeInState = 0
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
    camera.setExtraPitch(0)
    camera.setExtraRoll(0)
end

function MantleState:update(dt, syncData, inputData)
    timeInState = timeInState + dt

    -- Camera heave: 0 -> 1 -> 0 over the climb.
    local progress = timeInState / totalDuration
    if progress <= 1.0 then
        local heave = math.sin(progress * math.pi)
        camera.setExtraPitch(math.rad(CAM_PITCH_DIP * heave))
        camera.setExtraRoll(math.rad(CAM_ROLL_MAG * heave * 0.5))
    end

    if timeInState >= totalDuration + COMPLETION_GRACE then
        if SkillCheck.botched() then return "Stumble" end
        return "Idle"
    end

    if timeInState > TIMEOUT_MAX then
        return "Airborne"
    end
end

return MantleState
