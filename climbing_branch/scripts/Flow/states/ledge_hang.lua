---@omw-context player
-- LedgeHang. Holds an overhead ledge; routes to Shimmy, WallBoost and Mantle.
local BaseState = require('scripts/Flow/states/base_state')
local core = require('openmw.core')
local mwSelf = require('openmw.self')
local util = require('openmw.util')
local camera = require('openmw.camera')
local nearby = require('openmw.nearby')
local SensorExt = require('scripts/Flow/core/optional/sensor_ext')
local Refusal = require('scripts/Flow/core/refusal')
local Settings = require('scripts/Flow/settings')
local Log = require('scripts/Flow/core/log')
local Body = require('scripts/Flow/core/body')
local Geom = require('scripts/Flow/core/geom')
local Sfx = require('scripts/Flow/core/sfx')
local StateManager = require('scripts/Flow/core/state_manager')
local InputManager = require('scripts/Flow/core/input')
local EngineSync = require('scripts/Flow/core/engine_sync')
local MantleState = require('scripts/Flow/states/mantle')
local HangDrive = require('scripts/Flow/core/hang_drive')
local Drive = require('scripts/Flow/core/climb_drive')

local LedgeHangState = BaseState.new("LedgeHang", {
    overrides = "all", suspend = true, anim = "loop",
})

local KICK_RAY_OPTS = { ignore = mwSelf }
local CLEAR_OPTS = {
    ignore = mwSelf,
    collisionType = nearby.COLLISION_TYPE.World + nearby.COLLISION_TYPE.HeightMap + nearby.COLLISION_TYPE.Door,
}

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
-- Dismount: Back held this long with no Jump press lets go (a Jump press
-- inside the window is the kick, Back + Jump). Long enough that the kick's
-- usual Back-then-Jump order is not taken as a drop.
local DISMOUNT_HOLD = 0.25
local backHeld = 0
local lip = nil
local hangPos = nil
local nextLipCheck = 0
local lastDir = 0   -- last shimmy step on this ledge; the kick turns that way
-- Taking hold (2026-12-28): flown to the hang spot, not snapped there.
local ARRIVE_SPEED = 450.0     -- units/s at most on the way in
local ARRIVE_DONE = 4.0        -- units from the spot: there
local ARRIVE_LATCH_TIME = 0.3  -- s with no progress: the engine does not fly this player (HangDrive)
local arriving = false
local arriveCheck = nil        -- { t, dist }
local wallYaw = 0

local function snapTo(pos, rot)
    core.sendGlobalEvent('FLOW_SnapTo', { actor = mwSelf, position = pos, rotation = rot, debug = Log.on() })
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
-- Where the body hangs from `lip`: below it and out from the wall. Checked
-- for the whole collision box (safety prototype): on a rock, a buttress or
-- a tapering wall the face below the lip stands proud of it, and the fixed
-- 35-unit offset put the body inside the rock. Further out first, then
-- refuse.
local WALL_OFFSETS = { WALL_OFFSET, WALL_OFFSET + 12, WALL_OFFSET + 24, WALL_OFFSET + 36 }
-- A lip let go of on purpose (kick, drop) is not caught again at once: the
-- kick's jump press is still held, or grab-on-tap is on, and Airborne caught
-- the same lip in the next frames - the kick never left the wall.
local RELEASE_IGNORE_TIME = 0.8
local RELEASE_IGNORE_DIST = 80.0
local releasedLip, releasedAt = nil, -math.huge
local function release()
    releasedLip, releasedAt = lip, core.getSimulationTime()
end

local spotRefusal = Refusal.new(0.35, 40.0)   -- no re-probing a refused lip every frame
local function hangSpot(lip, normal)
    if spotRefusal:blocks(lip) then return nil end
    local indoors = Geom.indoors()
    -- indoors (no sky): a lip with no standing room over it is a seam of the room's shell
    if indoors and not (Geom.standingRoomAbove(lip, CLEAR_OPTS) and Geom.insideShell(lip, CLEAR_OPTS)) then
        spotRefusal:block(lip); return nil
    end
    -- The hands must reach the lip without going through anything. In a low
    -- room the "lip" FLOW found was the top of the ceiling strip at the
    -- wall: reached from below, through the ceiling.
    local H = Body.height()
    -- (aimed 20 over the lip: the lip the sensor reports lies a little past
    -- the face, on the top, so a line to the lip itself clips the corner)
    local reachTo = lip + util.vector3(0, 0, 20)
    if nearby.castRay(mwSelf.position + util.vector3(0, 0, H * 0.9), reachTo, CLEAR_OPTS).hit then
        spotRefusal:block(lip); return nil
    end
    for _, off in ipairs(WALL_OFFSETS) do
        local p = lip - util.vector3(0, 0, HANG_OFFSET_Z) + (normal * off)
        if Geom.bodyClear(p, CLEAR_OPTS, nil, mwSelf.position)
            and (not indoors or Geom.insideShell(p, CLEAR_OPTS)) then
            return p
        end
    end
    spotRefusal:block(lip)
    return nil
end

-- The look-ahead is the Mantle's full destination check (some 10-50 rays):
-- one answer per lip for a moment, not one per frame of the rise.
local CLIMB_CACHE_TIME, CLIMB_CACHE_DIST = 0.25, 20.0
local cachedLip, cachedAt, cachedOk = nil, -math.huge, false
local function climbableCached(lipPos, from)
    local now = core.getSimulationTime()
    if cachedLip and now - cachedAt < CLIMB_CACHE_TIME and (lipPos - cachedLip):length() < CLIMB_CACHE_DIST then
        return cachedOk
    end
    cachedLip, cachedAt, cachedOk = lipPos, now, MantleState.climbableFrom(lipPos, from)
    return cachedOk
end

-- payload from Shimmy: { lip, normal, dir, pos }. Otherwise a fresh grab from
-- SensorExt, gated on reach and aim.
function LedgeHangState:canEnter(payload)
    if payload and payload.lip then
        if (payload.lip - mwSelf.position):length() > LIP_SANITY_RANGE then return nil end
        -- the shimmy step checked its own end spot: hang where it ended
        local pos = payload.pos or hangSpot(payload.lip, payload.normal or -Geom.forward(mwSelf))
        if not pos then return nil end
        return { lip = payload.lip, normal = payload.normal, dir = payload.dir or 0, pos = pos }
    end

    local d = SensorExt.data
    if d.interaction ~= "LedgeHang" or not d.targetPos then return nil end
    if releasedLip and core.getSimulationTime() - releasedAt < RELEASE_IGNORE_TIME
        and (d.targetPos - releasedLip):length() < RELEASE_IGNORE_DIST then
        return nil
    end
    -- The bottom of what the hands can catch: not the hands height, and not the
    -- lower wall-probe height.
    if d.targetPos.z <= mwSelf.position.z + SensorExt.grabFloorHeight() then return nil end
    if not lookingAtLedge() then return nil end
    local normal = d.wallNormal or -Geom.forward(mwSelf)
    local pos = hangSpot(d.targetPos, normal)
    if not pos then return nil end
    -- On the way up, a lip that could not be climbed from the hang is left for
    -- now: the jump goes on, and Vault and Mantle (tried first, every frame)
    -- may still take the same spot from higher up. Ledge Hang on used to
    -- catch it first and then refuse the climb, where Ledge Hang off climbed.
    -- Falling, it is caught anyway: there is nothing left to wait for.
    if (EngineSync.data.verticalVelocity or 0) > 0 and not climbableCached(d.targetPos, pos) then return nil end
    return { lip = d.targetPos, normal = normal, dir = 0, pos = pos }
end

function LedgeHangState:enter(plan, prevName)
    -- A step along the same ledge is not a new grab: the climb press that
    -- follows it is the player's, not the grab's held jump carried over.
    -- Restarting the cooldown here dropped a press made within 0.3 s of a
    -- shimmy step finishing, silently.
    timeInState = (prevName == "Shimmy") and CLIMB_COOLDOWN or 0
    backHeld = 0
    lip = plan.lip
    lastDir = plan.dir
    wallNormal = plan.normal or -Geom.forward(mwSelf)
    nextLipCheck = SNAP_GRACE

    hangPos = plan.pos
    local lookDir = -wallNormal
    wallYaw = math.atan2(lookDir.x, lookDir.y)
    HangDrive.beginView()
    if prevName == "Shimmy" then
        arriving = false
    elseif HangDrive.latched then
        arriving = false
        snapTo(hangPos, util.transform.rotateZ(wallYaw))
    else
        arriving = true
        arriveCheck = { t = 0, dist = (hangPos - mwSelf.position):length() }
        nextLipCheck = SNAP_GRACE + ARRIVE_LATCH_TIME
    end
end

function LedgeHangState:exit(nextName)
    HangDrive.endView(nextName)
    arriving = false
    lip = nil
    hangPos = nil
end

-- The body flown in to the spot, then held there facing the wall; the view
-- stays the player's (core/hang_drive.lua).
function LedgeHangState:frame(dt)
    if not hangPos then return end
    local v = util.vector3(0, 0, 0)
    if arriving then
        local dist
        v, dist = Drive.toward(hangPos, ARRIVE_SPEED)
        if dist <= ARRIVE_DONE then arriving = false; v = util.vector3(0, 0, 0) end
    end
    HangDrive.frame(dt, v, wallYaw)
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

    if arriving and arriveCheck then
        arriveCheck.t = arriveCheck.t + dt
        if arriveCheck.t >= ARRIVE_LATCH_TIME then
            local dist = (hangPos - mwSelf.position):length()
            if dist > ARRIVE_DONE and dist > arriveCheck.dist - 10.0 then
                -- not flown: "player movement ignores animation" is off
                HangDrive.latched = true
                Log.print("[FLOW][hang] the hang was not flown in ('player movement ignores animation' "
                    .. "is off?): snapping to ledges for this session")
                arriving = false
                snapTo(hangPos, util.transform.rotateZ(wallYaw))
            end
            arriveCheck = nil
        end
    end

    nextLipCheck = nextLipCheck - dt
    if nextLipCheck <= 0 then
        nextLipCheck = LIP_RECHECK
        if not stillHanging() then return "Airborne" end
    end

    -- The climb key: off the ledge and onto the wall under it (states/climb.lua).
    -- The wall is the hang's own, wherever the camera looks; the lip goes
    -- along so that climb does not hang from it again on its way up.
    if inputData.climbPressed then
        local into = Geom.flat(-wallNormal) or Geom.forward(mwSelf)
        if StateManager.setState("Climb", { yaw = math.atan2(into.x, into.y), heldLip = lip }) then return end
    end

    local lateralInput = inputData.moveVector.x
    local lateral = math.abs(lateralInput) > 0.1
    local dir = (lateralInput > 0) and 1 or -1

    if inputData.jumpPressed then
        if inputData.moveVector.y < 0 then
            local forward = Geom.forward(mwSelf)
            local kneePos = mwSelf.position + util.vector3(0, 0, 30)
            local res = nearby.castRay(kneePos, kneePos + (forward * KNEE_CHECK_DIST), KICK_RAY_OPTS)

            local turnSign = (lastDir < 0) and -1 or 1
            local awayRot = util.transform.rotateZ(mwSelf.rotation:getYaw() + (turnSign * math.pi * 0.5))

            local kickTo = mwSelf.position + (-forward * (KICK_FORCE_BACK * 0.15)) + util.vector3(0, 0, 20)
            if res.hit and Geom.bodyClear(kickTo, CLEAR_OPTS, nil, mwSelf.position) then
                snapTo(kickTo, awayRot)
            else
                -- Nothing to push off, but still turn to face the fall.
                snapTo(mwSelf.position, awayRot)
            end
            Sfx.play("walljump")
            release()
            return "Airborne"
        end

        if lateral then
            return "WallBoost", { normal = wallNormal, dir = dir }
        end

        -- the climb up, pressed for: a refusal (no room over the top, or too
        -- tired) is the one the deny sound is for
        if timeInState > CLIMB_COOLDOWN then
            if StateManager.setState("Mantle", { ledge = lip, vouched = true }) then return end
            Sfx.denyPress(InputManager.lastJumpPress)
            return
        end
    end

    if lateral then
        return "Shimmy", { lip = lip, normal = wallNormal, dir = dir }
    end

    -- Back on its own: let go (setting "Back Lets Go of a Ledge")
    if inputData.moveVector.y < 0 and not lateral then
        backHeld = backHeld + dt
    else
        backHeld = 0
    end
    if inputData.crouch or (backHeld >= DISMOUNT_HOLD and Settings.backDismount()) then
        local dropTo = mwSelf.position + (-Geom.forward(mwSelf) * 20)
        if Geom.bodyClear(dropTo, CLEAR_OPTS, nil, mwSelf.position) then snapTo(dropTo) end
        Sfx.play("dismount")
        release()
        return "Airborne"
    end
end

return LedgeHangState
