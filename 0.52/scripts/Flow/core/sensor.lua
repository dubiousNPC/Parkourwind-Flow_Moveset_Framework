---@omw-context player
-- Vault/Mantle obstacle detector. Where to look comes from the engine's own
-- focus ray (camera.getFocusRay, OpenMW 0.52), with a physics view ray where
-- that cannot see (terrain, past the activation reach, older engines).
local nearby = require('openmw.nearby')
local camera = require('openmw.camera')
local core = require('openmw.core')
local self = require('openmw.self')
local util = require('openmw.util')
local Settings = require('scripts/Flow/settings')
local Body = require('scripts/Flow/core/body')
local Geom = require('scripts/Flow/core/geom')

-- Height bands, widened for reach: vault 18-58%, mantle to 95%, hang from
-- 78% (core/optional/sensor_ext.lua). The bands overlap on purpose - the
-- ladder resolves lowest-first, so an overlap costs nothing and a gap costs
-- a refused move.
local VAULT_MIN_FRAC  = 0.18
local VAULT_MAX_FRAC  = 0.58
local MANTLE_MAX_FRAC = 0.95

local Sensor = {

    -- Detection reach, horizontal from the feet
    BASE_REACH = 95,
    VELOCITY_FACTOR = 0.20,
    MAX_REACH = 200,

    -- Knee-height fallback scan (only fires when the look ray finds no wall)
    LOW_SCAN_HEIGHT = 25,       -- roughly shin/knee height above player origin
    LOW_SCAN_REACH = 75,        -- deliberately short - "don't faceplant into a curb", not a long-range aim
    LOW_SCAN_SIDE_OFFSET = 20,  -- narrow: just wide enough not to miss a dead-ahead hurdle, not a body-width fan

    -- Thresholds
    WALKABLE_SLOPE_Z = 0.65,
    MIN_VAULT_ANGLE = 70.0,
    VAULT_ALIGNMENT_THRESHOLD = -0.50,

    HEAD_CLEARANCE = 120,   -- raised alongside the bigger Vault apex: only offer the move
                            -- when there's genuinely room overhead for the new arc

    VAULT_MAX_DEPTH = 170,  -- how far past the obstacle face to aim the landing

    -- Beam/thin object handling (fence rails, etc.)
    BEAM_PROBE_DEPTH = 3.0,
    BEAM_WIDTH_CHECK = 15.0,
    BEAM_CENTER_BIAS = 10.0,

    data = {
        interaction = "None",
        -- Set when a top surface was found but sits above the Mantle band.
        -- WallJump reads this: a top that exists but is out of reach.
        tooHigh = false,
        targetPos = nil,
        wallDist = 0,
        objHeight = 0,
        debugReason = "",
    },

    lastKnownObject = "None",
    lastKnownAngle = 0.0,
}

function Sensor.minVaultHeight()  return Body.frac(VAULT_MIN_FRAC)  end
function Sensor.maxHurdleHeight() return Body.frac(VAULT_MAX_FRAC)  end
function Sensor.maxMantleHeight() return Body.frac(MANTLE_MAX_FRAC * Settings.climbHeightScale()) end

local function getForwardVector(rot)
    local yaw = rot:getYaw()
    return util.transform.rotateZ(yaw):apply(util.vector3(0, 1, 0))
end

local RAY_OPTS = { ignore = self.object }
local LOW_SCAN_OFFSETS = { 0, Sensor.LOW_SCAN_SIDE_OFFSET, -Sensor.LOW_SCAN_SIDE_OFFSET }
local PROBE_OFFSETS = { 10, 30 }
local SWEEP_RAY_OPTS = {
    radius = 15,
    collisionType = nearby.COLLISION_TYPE.World + nearby.COLLISION_TYPE.HeightMap
}

local NAV_OPTS = { searchAreaHalfExtents = util.vector3(50, 50, 50) }

local function getObjectName(obj)
    if not Settings.debugMode() then return "" end
    if not obj then return "Terrain" end
    local name = nil
    if obj.type and obj.type.record then
        local record = obj.type.record(obj)
        if record then name = record.name end
    end
    if not name or name == "" then name = obj.recordId end
    return name
end

local function tryLowScan(pos, forward, maxReach)
    -- (scaled by the Reach setting like the rest; maxReach already is)
    local reach = math.min(Sensor.LOW_SCAN_REACH * Settings.reachScale(), maxReach)
    if reach <= 0 then return nil end

    local right = util.vector3(-forward.y, forward.x, 0)
    local originZ = pos.z + Sensor.LOW_SCAN_HEIGHT

    for i = 1, #LOW_SCAN_OFFSETS do
        local off = LOW_SCAN_OFFSETS[i]
        local origin = util.vector3(pos.x, pos.y, originZ) + (right * off)
        local dest = origin + (forward * reach)
        local res = nearby.castRay(origin, dest, RAY_OPTS)
        if res.hit and res.hitNormal.z < Sensor.WALKABLE_SLOPE_Z then
            return res.hitPos, res.hitNormal, (res.hitPos - origin):length(), getObjectName(res.hitObject)
        end
    end
    return nil
end

-- The focus ray is a RENDERING ray (castCameraToViewportRay, the one the
-- engine casts every frame for the crosshair), so its hit is a visual
-- triangle: on a carved or decorated face the normal is that triangle's, not
-- the collision plane's, and some meshes render where they do not collide.
-- Measured in OpenMW 0.52 on ex_dae_wall_512_01 head-on: rendering normal
-- (0.93, -0.36, 0.08), physics ray (0, -1, 0) - a straight-on wall read as
-- "Bad Angle". So the look ray picks WHERE to look, and a physics ray, level
-- from the feet column to that spot, says what is there. No collision behind
-- the pixel: no wall.
local CONFIRM_OVERSHOOT = 30
local function confirmWall(pos, hitPos)
    local flat = util.vector3(hitPos.x - pos.x, hitPos.y - pos.y, 0)
    local len = flat:length()
    if len < 1 then return nil end
    local from = util.vector3(pos.x, pos.y, hitPos.z)
    local res = nearby.castRay(from, from + flat * ((len + CONFIRM_OVERSHOOT) / len), RAY_OPTS)
    if res.hit and res.hitNormal.z < Sensor.WALKABLE_SLOPE_Z then return res end
    return nil
end

-- Where the player is looking: the engine's focus ray, read, not cast. It
-- is filled in every frame by World::updateFocusObject (engine.cpp, after the
-- scene update and before Lua's), crosshair or not, so it is this frame's -
-- SharedRay's async ray was last frame's. What it cannot see:
--   * terrain ([Game] terrain obstructs focus, false by default);
--   * anything past iMaxActivateDist (+ the third-person camera distance and
--     Telekinesis) - 192 from a first-person camera, less than FLOW's reach
--     at a run or at a high Reach setting;
--   * on OpenMW before 0.52 it does not exist.
-- For those, one physics ray along the view, only as far as the reach, and
-- only on the frames the sensor is asked (a jump), never every frame - and
-- only when it could find something the focus ray cannot: the reach runs past
-- the focus ray's end, or the cell has terrain (an exterior). Measured per
-- call in OpenMW 0.52: focus ray 0.1-0.3 us, a short physics ray 5-9 us, a
-- heightmap lookup 2.7-3.8 us - so asking the heightmap first (three points)
-- cost more than the ray it would save, and it is not done.
local hasFocusRay = camera.getFocusRay ~= nil
Sensor.hasFocusRay = hasFocusRay
Sensor.viewRays = 0         -- physics view rays cast (tests, perf)
local VIEW_MAX = 1000

local function usable(hit, pos, forward, reach)
    if not (hit and hit.hit and hit.hitPos and hit.hitNormal) then return false end
    if hit.hitNormal.z >= Sensor.WALKABLE_SLOPE_Z then return false end
    local flat = hit.hitPos - pos
    if flat.x * forward.x + flat.y * forward.y <= 0 then return false end
    return util.vector2(flat.x, flat.y):length() <= reach
end

-- How far ahead of the feet the focus ray's end lies along this view:
-- iMaxActivateDist + the camera's distance behind the head (Telekinesis
-- reaches further; leaving it out only casts the view ray more often).
local function focusAhead(camAhead, along)
    if not hasFocusRay then return -math.huge end
    local maxActivate = tonumber(core.getGMST('iMaxActivateDist')) or 192
    local camDist = 0
    if camera.getMode() ~= camera.MODE.FirstPerson and camera.getThirdPersonDistance then
        camDist = camera.getThirdPersonDistance()
    end
    return camAhead + (maxActivate + camDist) * along
end

-- Terrain is only in exteriors (an interior with a sky has none either).
local function mayHaveTerrain()
    local cell = self.object.cell
    return cell ~= nil and cell.isExterior == true
end

local function viewRay(pos, forward, reach)
    local cam = camera.getPosition()
    local dir = camera.viewportToWorldVector(util.vector2(0.5, 0.5))
    local along = dir.x * forward.x + dir.y * forward.y
    if along < 0.1 then return nil end            -- looking up, down or aside
    -- to where the view line is `reach` ahead of the feet column
    local camAhead = (cam.x - pos.x) * forward.x + (cam.y - pos.y) * forward.y
    local t = (reach - camAhead) / along
    if t <= 0 then return nil end
    if reach <= focusAhead(camAhead, along) and not mayHaveTerrain() then
        return nil      -- the focus ray already covered all of it
    end
    Sensor.viewRays = Sensor.viewRays + 1
    return nearby.castRay(cam, cam + dir * math.min(t + CONFIRM_OVERSHOOT, VIEW_MAX), RAY_OPTS)
end

local function lookTarget(pos, forward, reach)
    if hasFocusRay then
        local focus = camera.getFocusRay()
        if usable(focus, pos, forward, reach) then return focus.hitPos end
    end
    local r = viewRay(pos, forward, reach)
    if usable(r, pos, forward, reach) then return r.hitPos end
    return nil
end

function Sensor.registerLookRay()
    if not hasFocusRay then
        print("[FLOW:Sensor] camera.getFocusRay not found (OpenMW before 0.52) - "
            .. "aiming with a physics view ray instead.")
    end
end

-- Called instead of update on frames nothing asked for a reading.
function Sensor.reset()
    local d = Sensor.data
    if d.interaction == "None" and d.debugReason == "Not asked" then return end
    d.interaction = "None"
    d.tooHigh = false
    d.targetPos = nil
    d.wallDist = 0
    d.objHeight = 0
    d.debugReason = "Not asked"
end

function Sensor.update(dt, inputIntents, syncData)
    Sensor.data.interaction = "None"
    Sensor.data.tooHigh = false
    Sensor.data.targetPos = nil
    Sensor.data.wallDist = 0
    Sensor.data.objHeight = 0
    Sensor.data.debugReason = ""

    if not (Settings.stateEnabled("Vault") or Settings.stateEnabled("Mantle")) then
        Sensor.data.debugReason = "Disabled"
        return
    end

    local pos = self.object.position
    local rot = self.object.rotation
    local forward = getForwardVector(rot)

    local reachScale = Settings.reachScale()
    local dynamicReach = Sensor.BASE_REACH * reachScale + (syncData.forwardVelocity * Sensor.VELOCITY_FACTOR)
    dynamicReach = math.min(dynamicReach, Sensor.MAX_REACH * reachScale)

    local wallPos, wallNormal, wallDist, source

    local look = lookTarget(pos, forward, dynamicReach)
    if look then
        local hard = confirmWall(pos, look)
        if hard then
            local hf = hard.hitPos - pos
            wallPos, wallNormal = hard.hitPos, hard.hitNormal
            wallDist = util.vector2(hf.x, hf.y):length()
            source = getObjectName(hard.hitObject)
        end
    end

    if not wallPos then
        wallPos, wallNormal, wallDist, source = tryLowScan(pos, forward, dynamicReach)
    end

    if not wallPos then
        Sensor.data.debugReason = "Clear"
        return
    end

    Sensor.data.wallDist = wallDist
    if Settings.debugMode() then
        Sensor.lastKnownObject = source
        Sensor.lastKnownAngle = math.deg(math.acos(wallNormal.z))
    end

    local intoWall = util.vector3(forward.x, forward.y, 0):normalize()
    local wallRight = wallNormal:cross(util.vector3(0, 0, 1)):normalize()

    local facingDot = forward:dot(wallNormal)
    if facingDot > Sensor.VAULT_ALIGNMENT_THRESHOLD then
        Sensor.data.debugReason = "Bad Angle"
        return
    end

    local topHit = nil
    local isThinBeam = false

    for i = 1, #PROBE_OFFSETS do
        local depth = PROBE_OFFSETS[i]
        local probeOrigin = wallPos + (intoWall * depth)
        local topOrigin = util.vector3(probeOrigin.x, probeOrigin.y, pos.z + 230)
        local topDest = util.vector3(probeOrigin.x, probeOrigin.y, pos.z + Sensor.minVaultHeight())
        topHit = nearby.castRay(topOrigin, topDest, RAY_OPTS)
        if topHit.hit then break end
    end

    if not topHit or not topHit.hit then
        local microOrigin = wallPos + (intoWall * Sensor.BEAM_PROBE_DEPTH)
        local topOrigin = util.vector3(microOrigin.x, microOrigin.y, pos.z + 230)
        local topDest = util.vector3(microOrigin.x, microOrigin.y, pos.z + Sensor.minVaultHeight())
        topHit = nearby.castRay(topOrigin, topDest, RAY_OPTS)
        if topHit.hit then isThinBeam = true end
    end

    if not topHit or not topHit.hit then
        Sensor.data.debugReason = "NoTop"
        return
    end

    local surfaceZ = topHit.hitPos.z
    local relativeHeight = surfaceZ - pos.z
    Sensor.data.objHeight = relativeHeight

    if relativeHeight < Sensor.minVaultHeight() then
        Sensor.data.debugReason = "Too Low"
        return
    end

    -- Lifted off the top it starts from: see Geom.SURFACE_LIFT.
    local ceilingFrom = topHit.hitPos + util.vector3(0, 0, Geom.SURFACE_LIFT)
    local ceilingHit = nearby.castRay(ceilingFrom, ceilingFrom + util.vector3(0, 0, Sensor.HEAD_CLEARANCE), RAY_OPTS)
    if ceilingHit.hit then
        Sensor.data.debugReason = "Ceiling Blocked"
        return
    end

    if relativeHeight > Sensor.maxMantleHeight() then
        Sensor.data.tooHigh = true
        Sensor.data.debugReason = "Too High (see LedgeHang)"
        return
    end

    local adjustedTargetPos = topHit.hitPos
    local centerDebug = ""

    if isThinBeam then
        local origin = topHit.hitPos + util.vector3(0, 0, 10)
        local leftPoint = origin - (wallRight * Sensor.BEAM_WIDTH_CHECK)
        local rightPoint = origin + (wallRight * Sensor.BEAM_WIDTH_CHECK)

        local leftLand = nearby.castRay(leftPoint, leftPoint - util.vector3(0, 0, 20), RAY_OPTS)
        local rightLand = nearby.castRay(rightPoint, rightPoint - util.vector3(0, 0, 20), RAY_OPTS)

        if leftLand.hit and not rightLand.hit then
            adjustedTargetPos = adjustedTargetPos - (wallRight * Sensor.BEAM_CENTER_BIAS)
            centerDebug = " (Auto-L)"
        elseif rightLand.hit and not leftLand.hit then
            adjustedTargetPos = adjustedTargetPos + (wallRight * Sensor.BEAM_CENTER_BIAS)
            centerDebug = " (Auto-R)"
        else
            centerDebug = " (Beam)"
        end
    end

    local rawLanding = wallPos + (intoWall * Sensor.VAULT_MAX_DEPTH)
    local candidateLandPos = util.vector3(rawLanding.x, rawLanding.y, pos.z)

    local sweepStart = topHit.hitPos + util.vector3(0, 0, 50)
    local sweepRes = nearby.castRay(sweepStart, candidateLandPos, SWEEP_RAY_OPTS)
    local isThick = sweepRes.hit

    local vaultHeight = relativeHeight <= Sensor.maxHurdleHeight()

    if not isThick and not isThinBeam then
        -- The navmesh query is the dearest call here; only a vault needs it.
        local navPos = vaultHeight and nearby.findNearestNavMeshPosition(candidateLandPos, NAV_OPTS)

        if not vaultHeight then
            Sensor.data.interaction = "Mantle"
            Sensor.data.targetPos = topHit.hitPos
            Sensor.data.debugReason = "Thin/High"
        elseif navPos then
            if math.deg(math.acos(wallNormal.z)) < Sensor.MIN_VAULT_ANGLE then
                Sensor.data.interaction = "Mantle"
                Sensor.data.targetPos = topHit.hitPos
                Sensor.data.debugReason = "Slope"
            else
                Sensor.data.interaction = "Vault"
                Sensor.data.targetPos = navPos
                Sensor.data.debugReason = "OK (Thin)"
            end
        else
            Sensor.data.interaction = "Mantle"
            Sensor.data.targetPos = topHit.hitPos
            Sensor.data.debugReason = "Thin/NoNav"
        end
    else
        Sensor.data.interaction = "Mantle"
        Sensor.data.targetPos = adjustedTargetPos

        if isThinBeam then
            Sensor.data.debugReason = "Beam" .. centerDebug
        elseif not vaultHeight then
            Sensor.data.debugReason = "Thick/High"
        else
            Sensor.data.interaction = "Vault"
            local t = wallPos + (intoWall * 120)
            Sensor.data.targetPos = util.vector3(t.x, t.y, surfaceZ)
            Sensor.data.debugReason = "Hurdle"
        end
    end
end

function Sensor.getDebugString()
    local str

    if Sensor.data.interaction == "Vault" then
        str = string.format("INT: VAULT (%s) | H: %.0f", Sensor.data.debugReason, Sensor.data.objHeight)
    elseif Sensor.data.interaction == "Mantle" then
        local reason = Sensor.data.debugReason ~= "" and Sensor.data.debugReason or "Default"
        str = string.format("INT: MANTLE [%s] | H: %.0f", reason, Sensor.data.objHeight)
    elseif Sensor.data.wallDist > 0 then
        str = string.format("INT: WALL | D: %.0f", Sensor.data.wallDist)
    else
        str = Sensor.data.debugReason ~= "" and ("INT: CLEAR [" .. Sensor.data.debugReason .. "]") or "INT: CLEAR"
    end

    str = str .. string.format("\n[Mem] %s @ %.1f°", Sensor.lastKnownObject, Sensor.lastKnownAngle)

    return str
end

return Sensor
