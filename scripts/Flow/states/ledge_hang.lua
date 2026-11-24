---@omw-context player
-- LedgeHang. Holds an overhead ledge; routes to Shimmy, WallBoost and Mantle.
local BaseState = require('scripts/Flow/states/base_state')
local core = require('openmw.core')
local mwSelf = require('openmw.self')
local util = require('openmw.util')
local camera = require('openmw.camera')
local nearby = require('openmw.nearby')
local SensorExt = require('scripts/Flow/core/optional/sensor_ext')
local Geom = require('scripts/Flow/core/geom')

local LedgeHangState = BaseState.new("LedgeHang", {
    overrides = "all", suspend = true, anim = "loop",
})

local KICK_RAY_OPTS = { ignore = mwSelf }

local LIP_SANITY_RANGE = 300
-- How far DOWN the camera may look and still count as looking at the ledge,
-- as a slope (rise over run of the camera ray). It was 34 units of absolute
-- drop to whatever the ray hit: at 300 units that is 6 degrees, so a slightly
-- lowered third-person camera, or one that hit the floor beyond a low wall,
-- refused the grab. 0.45 is about 24 degrees down; level or up always passes.
local LEDGE_AIM_SLOPE = -0.45

local HANG_OFFSET_Z = 125
local WALL_OFFSET = 35
local KICK_FORCE_BACK = 350
local KNEE_CHECK_DIST = 60
local CLIMB_COOLDOWN = 0.3
-- The hang holds no ledge of its own: it snaps the player once and then keeps
-- them there with Levitate. If the player ends up somewhere else - a Recall
-- or Divine Intervention scroll, a scripted teleport, the ledge's object
-- disabled under them - nothing ever let go: the player floated in the hang
-- pose, Levitating, with every control overridden, until they thought to
-- press Sneak. Found in OpenMW 0.52 by teleporting a hanging player.
-- So once the snap has landed, a player this far from the hang spot (or with
-- no lip left under the hands) has left the ledge, and falls.
local HANG_DRIFT_MAX = 60
local SNAP_GRACE = 0.25        -- the snap is a global event; it lands a frame or two later
local LIP_RECHECK = 0.25       -- seconds between lip probes
local LIP_PROBE_UP = 20
local LIP_PROBE_DOWN = 30

local wallNormal = nil
local timeInState = 0
local lip = nil
local hangPos = nil
local nextLipCheck = 0
local lastDir = 0   -- last shimmy step on this ledge; the kick turns that way

local function snapTo(pos, rot)
    core.sendGlobalEvent('FLOW_SnapTo', { actor = mwSelf, position = pos, rotation = rot })
end

-- Camera not looking clearly down. Taken from the camera's own view vector
-- (viewportToWorldVector at the screen centre): no pitch sign convention, and
-- no dependency on what, or how far away, the camera ray happened to hit.
local function lookingAtLedge()
    local v = camera.viewportToWorldVector and camera.viewportToWorldVector(util.vector2(0.5, 0.5))
    if not v then return true end
    local run = math.sqrt(v.x * v.x + v.y * v.y)
    if run < 1e-3 then return v.z > 0 end
    return (v.z / run) > LEDGE_AIM_SLOPE
end
LedgeHangState.lookingAtLedge = lookingAtLedge

-- payload from Shimmy: { lip, normal, dir }. Otherwise a fresh grab from
-- SensorExt, gated on reach and aim.
function LedgeHangState:canEnter(payload)
    if payload and payload.lip then
        if (payload.lip - mwSelf.position):length() > LIP_SANITY_RANGE then return nil end
        return { lip = payload.lip, normal = payload.normal, dir = payload.dir or 0 }
    end

    local d = SensorExt.data
    if d.interaction ~= "LedgeHang" or not d.targetPos then return nil end
    -- The bottom of what the hands can catch: not the hands height, and not the
    -- lower wall-probe height.
    if d.targetPos.z <= mwSelf.position.z + SensorExt.grabFloorHeight() then return nil end
    if not lookingAtLedge() then return nil end
    return { lip = d.targetPos, normal = d.wallNormal, dir = 0 }
end

function LedgeHangState:enter(plan, prevName)
    -- A step along the same ledge is not a new grab: the climb press that
    -- follows it is the player's, not the grab's held jump carried over.
    -- Restarting the cooldown here dropped a press made within 0.3 s of a
    -- shimmy step finishing, silently.
    timeInState = (prevName == "Shimmy") and CLIMB_COOLDOWN or 0
    lip = plan.lip
    lastDir = plan.dir
    wallNormal = plan.normal or -Geom.forward(mwSelf)
    nextLipCheck = SNAP_GRACE

    hangPos = lip - util.vector3(0, 0, HANG_OFFSET_Z) + (wallNormal * WALL_OFFSET)
    local lookDir = -wallNormal
    snapTo(hangPos, util.transform.rotateZ(math.atan2(lookDir.x, lookDir.y)))
end

function LedgeHangState:exit()
    lip = nil
    hangPos = nil
end

-- Still on the ledge: where the hang put us, with a lip under the hands.
local LIP_RAY_OPTS = { ignore = mwSelf }
local function stillHanging()
    if (mwSelf.position - hangPos):length() > HANG_DRIFT_MAX then return false end
    local res = nearby.castRay(lip + util.vector3(0, 0, LIP_PROBE_UP),
                               lip - util.vector3(0, 0, LIP_PROBE_DOWN), LIP_RAY_OPTS)
    return res.hit
end

function LedgeHangState:update(dt, syncData, inputData)
    timeInState = timeInState + dt

    nextLipCheck = nextLipCheck - dt
    if nextLipCheck <= 0 then
        nextLipCheck = LIP_RECHECK
        if not stillHanging() then return "Airborne" end
    end

    local lateralInput = inputData.moveVector.x
    local lateral = math.abs(lateralInput) > 0.1
    local dir = (lateralInput > 0) and 1 or -1

    -- Discrete actions take a fresh PRESS. The grab itself is made with jump
    -- held, so reading held jump here chained grab -> Shimmy -> WallBoost, or
    -- grab -> Mantle 0.3s later, without the player asking for either.
    if inputData.jumpPressed then
        if inputData.moveVector.y < 0 then
            local forward = Geom.forward(mwSelf)
            local kneePos = mwSelf.position + util.vector3(0, 0, 30)
            local res = nearby.castRay(kneePos, kneePos + (forward * KNEE_CHECK_DIST), KICK_RAY_OPTS)

            local turnSign = (lastDir < 0) and -1 or 1
            local awayRot = util.transform.rotateZ(mwSelf.rotation:getYaw() + (turnSign * math.pi * 0.5))

            if res.hit then
                snapTo(mwSelf.position + (-forward * (KICK_FORCE_BACK * 0.15)) + util.vector3(0, 0, 20), awayRot)
            else
                -- Nothing to push off, but still turn to face the fall.
                snapTo(mwSelf.position, awayRot)
            end
            return "Airborne"
        end

        if lateral then
            return "WallBoost", { normal = wallNormal, dir = dir }
        end

        if timeInState > CLIMB_COOLDOWN then
            return "Mantle", { ledge = lip, vouched = true }
        end
    end

    if lateral then
        return "Shimmy", { lip = lip, normal = wallNormal, dir = dir }
    end

    if inputData.crouch then
        snapTo(mwSelf.position + (-Geom.forward(mwSelf) * 20))
        return "Airborne"
    end
end

return LedgeHangState
