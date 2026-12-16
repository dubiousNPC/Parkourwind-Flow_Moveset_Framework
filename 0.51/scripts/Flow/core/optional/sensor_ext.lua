---@omw-context player
-- WallRun + LedgeHang detection. Owns its own rays and .data.
local nearby = require('openmw.nearby')
local self = require('openmw.self')
local util = require('openmw.util')
local Settings = require('scripts/Flow/settings')
local Body = require('scripts/Flow/core/body')
local Geom = require('scripts/Flow/core/geom')

-- Overhead ledges. HANDS_FRAC is where the hands reach, 110% of actor height.
-- The probe spans well above and below it: this runs ONLY while airborne, from
-- the player's CURRENT feet, so a window measured from the band alone travels
-- upward with the jump and a 30-unit span passes a given lip in two frames.
local HANDS_FRAC = 1.10
local PROBE_ABOVE = 0.28   -- ceiling 138% of height
local PROBE_BELOW = 0.32   -- floor 78%, so a lip is caught while rising to it

local LIP_PROBE_RISE = 4.0

local WALL_PROBE_DROP = 0.15   -- as a fraction of height, below the hands
-- Heights the wall face is looked for at, top first (fractions of height).
local WALL_PROBE_FRACS = { HANDS_FRAC - WALL_PROBE_DROP, 0.75, 0.55 }

local SensorExt = {
    SIDE_REACH = 100,
    WALL_RUN_MIN_SPEED = 150,
    WALL_MAX_Z_NORMAL = 0.6,
    WALL_ALIGN_THRESHOLD = 0.2,
    WAIST_H = 70,

    GRAB_REACH = 115,
    LIP_CHECK_DEPTH = 10,
    LIP_PROBE_RISE = LIP_PROBE_RISE,

    data = {
        interaction = "None",   -- "None" or "LedgeHang"
        targetPos = nil,
        wallDist = 0,
        wallNormal = nil,
        debugReason = "",
        wallRun = { side = "None", normal = nil, runVector = nil, dist = 0 },
    }
}

-- Hands height, and the floor/ceiling of what they can catch.
-- (the Climb Height setting scales the whole band)
function SensorExt.grabMinHeight() return Body.frac(HANDS_FRAC * Settings.climbHeightScale()) end
function SensorExt.grabFloorHeight() return Body.frac((HANDS_FRAC - PROBE_BELOW) * Settings.climbHeightScale()) end
function SensorExt.grabMaxHeight() return Body.frac((HANDS_FRAC + PROBE_ABOVE) * Settings.climbHeightScale()) end

-- Height the forward wall ray is cast at. NOT the catch height.
function SensorExt.wallProbeHeight() return Body.frac((HANDS_FRAC - WALL_PROBE_DROP) * Settings.climbHeightScale()) end

-- From just above the band ceiling down to the band floor.
function SensorExt.ledgeDrop()
    return (SensorExt.grabMaxHeight() + LIP_PROBE_RISE) - SensorExt.grabFloorHeight()
end

local RAY_OPTS = { ignore = self.object }
local WORLD_RAY_OPTS = {
    collisionType = nearby.COLLISION_TYPE.World + nearby.COLLISION_TYPE.HeightMap,
    ignore = self.object
}

local function getForwardVector(rot)
    local yaw = rot:getYaw()
    return util.transform.rotateZ(yaw):apply(util.vector3(0, 1, 0))
end

local function getRightVector(rot)
    local yaw = rot:getYaw()
    return util.transform.rotateZ(yaw):apply(util.vector3(1, 0, 0))
end

function SensorExt.updateWallRun(dt, inputIntents, syncData)
    SensorExt.data.wallRun.side = "None"

    local pos = self.object.position
    local rot = self.object.rotation
    local forward = getForwardVector(rot)
    local right = getRightVector(rot)

    if syncData.forwardVelocity > SensorExt.WALL_RUN_MIN_SPEED or not syncData.isGrounded then
        local function checkSide(directionVec, sideName)
            local startPos = pos + util.vector3(0, 0, SensorExt.WAIST_H)
            local endPos = startPos + (directionVec * SensorExt.SIDE_REACH)

            local res = nearby.castRay(startPos, endPos, WORLD_RAY_OPTS)

            if res.hit then
                if math.abs(res.hitNormal.z) < SensorExt.WALL_MAX_Z_NORMAL then
                    local wallNormal = res.hitNormal
                    local up = util.vector3(0, 0, 1)
                    local runDir = (sideName == "Right") and wallNormal:cross(up) or up:cross(wallNormal)

                    if forward:dot(runDir) > SensorExt.WALL_ALIGN_THRESHOLD then
                        SensorExt.data.wallRun.side = sideName
                        SensorExt.data.wallRun.normal = wallNormal
                        SensorExt.data.wallRun.runVector = runDir
                        SensorExt.data.wallRun.dist = (res.hitPos - startPos):length()
                        return true
                    end
                end
            end
            return false
        end

        if not checkSide(right, "Right") then checkSide(right * -1, "Left") end
    end
end

function SensorExt.reset()
    local d = SensorExt.data
    if d.interaction == "None" and d.targetPos == nil then return end
    d.interaction = "None"
    d.targetPos = nil
    d.wallDist = 0
    d.wallNormal = nil
    d.debugReason = "Not asked"
end

-- The lip a hang would take: a wall ahead at the hands' band, a level top
-- over it within the grab band, and 80 units clear above that top. From `pos`
-- (the feet) along `forward` (flat, unit). Returns lip, wallNormal, distance,
-- or nil and the reason. No gates: updateLedgeHang adds its own (the
-- LedgeHang setting, airborne), and I.Flow.findMantle asks from a rope.
function SensorExt.probeLip(pos, forward)
    local right = util.vector3(forward.y, -forward.x, 0)

    -- The wall face, at the probe height first and then lower: a lip in the
    -- lower part of the band sits BELOW the probe height, so that one ray
    -- passed over the top and the lip was looked for at a fixed 92 units out.
    -- On a wall 30 units away that is 60 units into the top: the hang snapped
    -- to a point inside the wall, and a thin parapet was missed altogether.
    local grabReach = SensorExt.GRAB_REACH * Settings.reachScale()
    local climbScale = Settings.climbHeightScale()
    local wallRes, wallProbePos
    for i = 1, #WALL_PROBE_FRACS do
        wallProbePos = pos + util.vector3(0, 0, Body.frac(WALL_PROBE_FRACS[i] * climbScale))
        wallRes = nearby.castRay(wallProbePos, wallProbePos + (forward * grabReach), WORLD_RAY_OPTS)
        if wallRes.hit and math.abs(wallRes.hitNormal.z) < SensorExt.WALL_MAX_Z_NORMAL then break end
    end

    local lipDist = grabReach * 0.8
    if wallRes.hit then
        local flat = wallRes.hitPos - wallProbePos
        lipDist = math.sqrt(flat.x * flat.x + flat.y * flat.y) + SensorExt.LIP_CHECK_DEPTH
    end

    local lipOriginZ = pos.z + SensorExt.grabMaxHeight() + SensorExt.LIP_PROBE_RISE
    local lipFlat = pos + (forward * lipDist)
    local lipOrigin = util.vector3(lipFlat.x, lipFlat.y, lipOriginZ)
    local lipDest = lipOrigin - util.vector3(0, 0, SensorExt.ledgeDrop())

    local lipRes = nearby.castRay(lipOrigin, lipDest, WORLD_RAY_OPTS)
    if not lipRes.hit then return nil, "no lip" end
    if lipRes.hitNormal:dot(util.vector3(0, 0, 1)) <= 0.7 then return nil, "lip too steep" end

    -- Lifted off the lip: a ray starting on it hits it (Geom.SURFACE_LIFT).
    local lipHit = lipRes.hitPos + util.vector3(0, 0, Geom.SURFACE_LIFT)
    local up80 = util.vector3(0, 0, 80)
    local sideOff = right * 25
    for i = 1, 3 do
        local cStart
        if i == 1 then cStart = lipHit
        elseif i == 2 then cStart = lipHit + sideOff
        else cStart = lipHit - sideOff end
        local cRes = nearby.castRay(cStart, cStart + up80, RAY_OPTS)
        if cRes.hit then return nil, "no room above the lip" end
    end
    return lipRes.hitPos, wallRes.hit and wallRes.hitNormal or -forward, (lipRes.hitPos - pos):length()
end

function SensorExt.updateLedgeHang(dt, inputIntents, syncData)
    SensorExt.data.interaction = "None"
    SensorExt.data.targetPos = nil
    SensorExt.data.wallDist = 0
    SensorExt.data.debugReason = ""
    SensorExt.data.wallNormal = nil

    if not Settings.stateEnabled("LedgeHang") then
        SensorExt.data.debugReason = "Disabled"
        return
    end

    if syncData.isGrounded then return end

    local lip, normal, dist = SensorExt.probeLip(self.object.position, getForwardVector(self.object.rotation))
    if lip then
        SensorExt.data.interaction = "LedgeHang"
        SensorExt.data.targetPos = lip
        SensorExt.data.wallDist = dist
        SensorExt.data.debugReason = "Hangable"
        SensorExt.data.wallNormal = normal
    end
end

-- Convenience: both passes, for when WallRun is also re-enabled.
function SensorExt.update(dt, inputIntents, syncData)
    SensorExt.updateWallRun(dt, inputIntents, syncData)
    SensorExt.updateLedgeHang(dt, inputIntents, syncData)
end

return SensorExt
