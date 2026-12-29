---@omw-context player
-- Shimmy. Lateral steps along a held ledge.
--
-- 2026-12-28: flown by the engine (core/hang_drive.lua): the hanging player
-- levitates, and each step is sideways flight along the wall at the step's
-- speed, in both views, with the look split. That needs "player movement
-- ignores animation" on (FLOW's recommended setting): with it off, in third
-- person the engine moves the actor by the movement clip's speed, and while
-- the full-body pwshimmy* holds the legs there is none (measured: the step
-- stood still ~0.7 s, then `walkright` lurched 47 units). So a step that does
-- not move latches HangDrive, and steps glide on the backend (FLOW_Glide_Start,
-- a straight line, no gravity) for the rest of the session, as before.
local core = require('openmw.core')
local mwSelf = require('openmw.self')
local util = require('openmw.util')
local nearby = require('openmw.nearby')
local Log = require('scripts/Flow/core/log')
local BaseState = require('scripts/Flow/states/base_state')
local SkillCheck = require('scripts/Flow/core/skill_check')
local Anim = require('scripts/Flow/playerAnim')
local Geom = require('scripts/Flow/core/geom')
local Sfx = require('scripts/Flow/core/sfx')
local StateManager = require('scripts/Flow/core/state_manager')
local HangDrive = require('scripts/Flow/core/hang_drive')

-- Same traits as LedgeHang, so a step costs no Levitate or override churn.
-- (`teleports` only matters for the glide fallback.)
local ShimmyState = BaseState.new("Shimmy", {
    overrides = "all", suspend = true, anim = "oneshot", teleports = true,
})
local STEP_LATCH_TIME = 0.2   -- s into a flown step with under STEP_LATCH_DIST moved: latch the glide
local STEP_LATCH_DIST = 3.0
local STEP_MAX_SPEED = 150.0  -- units/s at most, catching up

local STEP_DISTANCE = 30.0   -- units per step, roughly a hitbox width
local STEP_TIME = 0.5        -- seconds per step; pwshimmy* (1.07 s) is played to fit it
local STEP_TIMEOUT = 2.0

local LIP_PROBE_UP = 30.0    -- start the lip probe this far above the lip
local LIP_PROBE_DOWN = 40.0  -- and end it this far below
local BODY_CLEARANCE = 25.0  -- lateral clearance the torso needs to exist

local RAY_OPTS = { ignore = mwSelf }
local CLEAR_OPTS = {
    ignore = mwSelf,
    collisionType = nearby.COLLISION_TYPE.World + nearby.COLLISION_TYPE.HeightMap + nearby.COLLISION_TYPE.Door,
}

local function lateralVector(wallNormal)
    local flat = Geom.flat(wallNormal)
    return flat and util.vector3(-flat.y, flat.x, 0)
end

-- payload { lip, normal, dir } from LedgeHang. Refuses when the next 30 units
-- have no body room or no lip.
function ShimmyState:canEnter(payload)
    if not (payload and payload.lip and payload.normal) then return nil end
    local lateral = lateralVector(payload.normal)
    if not lateral then return nil end

    local pos = mwSelf.position
    local offset = lateral * (STEP_DISTANCE * payload.dir)

    if nearby.castRay(pos, pos + offset + (lateral * (BODY_CLEARANCE * payload.dir)), RAY_OPTS).hit then
        return nil
    end

    local stepLip = payload.lip + offset
    local lipRes = nearby.castRay(
        util.vector3(stepLip.x, stepLip.y, stepLip.z + LIP_PROBE_UP),
        util.vector3(stepLip.x, stepLip.y, stepLip.z - LIP_PROBE_DOWN), RAY_OPTS)
    if not lipRes.hit then return nil end
    if lipRes.hitNormal and lipRes.hitNormal.z < 0.7 then return nil end

    -- the body at the end of the step (safety prototype): along a curved
    -- rock the straight step runs into the rock
    if not Geom.bodyClear(pos + offset, CLEAR_OPTS, nil, pos) then return nil end
    if Geom.indoors() and not Geom.standingRoomAbove(lipRes.hitPos, CLEAR_OPTS) then return nil end

    return { dir = payload.dir, normal = payload.normal, lip = lipRes.hitPos,
             startPos = pos, endPos = pos + offset }
end

local timeInState = 0
local step = nil
local climbQueued = false
local flown = false
local stepYaw = 0

local function glide(from)
    core.sendGlobalEvent('FLOW_Glide_Start', {
        actor = mwSelf,
        velocity = (step.endPos - from) / math.max(0.1, STEP_TIME - timeInState),
        gravity = 0,
        maxDuration = math.max(0.1, STEP_TIME - timeInState),
    })
end

function ShimmyState:enter(plan)
    SkillCheck.attempt("Shimmy")
    timeInState = 0
    step = plan
    climbQueued = false
    local into = -plan.normal
    stepYaw = math.atan2(into.x, into.y)
    Anim.setVariant(plan.dir < 0 and "left" or "right")
    Anim.fitNext(STEP_TIME + 0.1)   -- the clip outlasts the step a little: no walk frames at its end
    HangDrive.beginView()
    flown = not HangDrive.latched
    if not flown then glide(plan.startPos) end
end

function ShimmyState:exit(nextName)
    if not flown then core.sendGlobalEvent('FLOW_Move_Cancel', { actor = mwSelf }) end
    HangDrive.endView(nextName)
    mwSelf.controls.sideMovement = 0
    step = nil
end

-- A flown step: sideways at the step's speed, facing the wall.
function ShimmyState:frame(dt)
    if not step then return end
    local v = util.vector3(0, 0, 0)
    if flown then
        local left = step.endPos - mwSelf.position
        left = util.vector3(left.x, left.y, left.z)
        local dist = left:length()
        if dist > 1.0 then
            -- what is left over the time left, so the step (and its clip,
            -- fitted to STEP_TIME) ends on time whatever the engine's
            -- flying speed makes of the command
            local want = dist / math.max(STEP_TIME - timeInState, 0.08)
            v = left / dist * math.min(STEP_MAX_SPEED, want, dist / math.max(dt, 1e-3))
        end
    end
    HangDrive.frame(dt, v, stepYaw)
end

function ShimmyState:update(dt, syncData, inputData)
    timeInState = timeInState + dt

    if inputData.jumpPressed then
        if math.abs(inputData.moveVector.x) > 0.1 then
            return "WallBoost", { normal = step.normal, dir = step.dir }
        end
        climbQueued = true
    end

    if inputData.crouch then
        Sfx.play("dismount")
        return "Airborne"
    end

    local travelled = (mwSelf.position - step.startPos):length()
    if flown and timeInState >= STEP_LATCH_TIME and travelled < STEP_LATCH_DIST then
        -- not flown: "player movement ignores animation" is off
        HangDrive.latched = true
        flown = false
        Log.print("[FLOW][shimmy] the step was not flown ('player movement ignores animation' is off?): "
            .. "gliding for this session")
        glide(mwSelf.position)
    end
    if travelled >= STEP_DISTANCE - 1 or timeInState >= STEP_TIME + 0.1 or timeInState >= STEP_TIMEOUT then
        if travelled < STEP_DISTANCE * 0.5 then
            core.sendGlobalEvent('FLOW_SnapTo', {
                actor = mwSelf, position = step.endPos, rotation = mwSelf.rotation, debug = Log.on(),
            })
        end
        if climbQueued then
            -- the climb pressed for during the step: refused, it is heard
            -- (Denied Move Sound) and the hang goes on
            if StateManager.setState("Mantle", { ledge = step.lip, vouched = true }) then return end
            Sfx.deny()
        end
        return "LedgeHang", { lip = step.lip, normal = step.normal, dir = step.dir, pos = step.endPos }
    end
end

return ShimmyState
