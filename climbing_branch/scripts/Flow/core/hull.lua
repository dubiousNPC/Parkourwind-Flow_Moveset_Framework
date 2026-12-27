---@omw-context player
-- The actor's COLLISION hull, and what Levitate does with it. For Climb.
--
-- OpenMW's default hull is an axis-aligned box that does not turn with the
-- actor (settings.cfg "actor collision shape type": 0 box, 1 rotating box,
-- 2 cylinder). How far its centre sits from a wall it touches therefore
-- depends on the wall's normal: 29.3 head-on, 40.8 on a wall at 45 degrees.
-- A fixed stand-off pushes a corner of the box into the wall for ever.
-- (core/body.lua's collisionHalfWidth is the head-on figure only.)
local core = require('openmw.core')
local nearby = require('openmw.nearby')
local types = require('openmw.types')
local util = require('openmw.util')
local C = require('scripts/Flow/core/climb_const')

local v3 = util.vector3

local Hull = {}

local function clamp(x, lo, hi)
    if x < lo then return lo end
    if x > hi then return hi end
    return x
end

-- The shape and its half extents. In an exterior the engine returns the
-- unscaled default bounds, in an interior the actor's own scaled ones
-- (worldimp.cpp), so outdoors the race's weight and height are applied here.
-- Kept until the cell kind or the scale changes, or Hull.forgetBounds()
-- (Climb asks afresh each time it takes hold): it is asked every update on
-- a wall, and the answer is three engine look-ups.
local cached = nil   -- { exterior, scale, shape, he }

local function measureBounds(actor, exterior)
    local shape = nearby.COLLISION_SHAPE_TYPE.Aabb
    local he = v3(29.28, 28.48, 66.5)
    local b = types.Actor.getPathfindingAgentBounds and types.Actor.getPathfindingAgentBounds(actor)
    if b and b.halfExtents then
        shape = b.shapeType or shape
        he = b.halfExtents
    end
    if exterior then
        local w, h = 1.0, 1.0
        local NPC = types.NPC
        local npc = NPC.record and NPC.objectIsInstance(actor) and NPC.record(actor)
        local race = npc and npc.race and NPC.races and NPC.races.record and NPC.races.record(npc.race)
        if race then
            local sex = npc.isMale and 'male' or 'female'
            if race.weight and race.weight[sex] then w = race.weight[sex] end
            if race.height and race.height[sex] then h = race.height[sex] end
        end
        local s = actor.scale or 1.0
        he = v3(he.x * w * s, he.y * w * s, he.z * h * s)
    end
    return shape, he
end

function Hull.getEffectiveBounds(actor)
    local exterior = actor.cell and actor.cell.isExterior or false
    local scale = actor.scale or 1.0
    local c = cached
    if not (c and c.exterior == exterior and c.scale == scale) then
        local shape, he = measureBounds(actor, exterior)
        c = { exterior = exterior, scale = scale, shape = shape, he = he }
        cached = c
    end
    return c.shape, c.he
end

function Hull.forgetBounds() cached = nil end

-- Distance from the hull's centre to a wall plane it just touches (the hull's
-- support function along the normal), plus a margin.
function Hull.computeStandoff(shape, he, normal, actorYaw, margin)
    margin = margin or C.STANDOFF_MARGIN
    local nx, ny, nz = normal.x, normal.y, normal.z

    if shape == nearby.COLLISION_SHAPE_TYPE.Cylinder then
        local r = math.max(he.x, he.y)
        return r * math.sqrt(nx * nx + ny * ny) + he.z * math.abs(nz) + margin
    elseif shape == nearby.COLLISION_SHAPE_TYPE.RotatingBox then
        local cy, sy = math.cos(actorYaw), math.sin(actorYaw)
        local nlx = nx * cy - ny * sy
        local nly = nx * sy + ny * cy
        return he.x * math.abs(nlx) + he.y * math.abs(nly) + he.z * math.abs(nz) + margin
    end
    -- the world-axis box
    return he.x * math.abs(nx) + he.y * math.abs(ny) + he.z * math.abs(nz) + margin
end

-- The engine's fly speed (Npc::getMaxSpeed) at a total Levitate magnitude.
-- 0 over capacity: an over-encumbered actor does not fly.
function Hull.computeNativeFlySpeed(actor, levitateTotal)
    local minFly = core.getGMST('fMinFlySpeed') or 5.0
    local maxFly = core.getGMST('fMaxFlySpeed') or 300.0
    local encMult = core.getGMST('fEncumberedMoveEffect') or 0.3

    local speedStat = types.Actor.stats.attributes.speed(actor).modified or 40
    local cap = types.Actor.getCapacity(actor) or 100
    local enc = types.Actor.getEncumbrance(actor) or 0
    if cap > 0 and enc > cap then return 0 end
    local normEnc = cap > 0 and clamp(enc / cap, 0, 1) or 0

    local fly = (minFly + 0.01 * (speedStat + levitateTotal) * (maxFly - minFly))
              * (1.0 - encMult * normEnc)
    return math.max(0.0, fly)
end

-- The Levitate FLOW has to hold so the fly speed suits `desiredClimbSpeed`,
-- given what it holds now (`ownedLevitate`) and whatever else is active.
function Hull.computeNeededLevitate(actor, ownedLevitate, desiredClimbSpeed)
    local curEff = types.Actor.activeEffects(actor):getEffect(core.magic.EFFECT_TYPE.Levitate)
    local curTotal = (curEff and curEff.magnitude) or 0
    local externalLev = curTotal - ownedLevitate

    local minFly = core.getGMST('fMinFlySpeed') or 5.0
    local maxFly = core.getGMST('fMaxFlySpeed') or 300.0
    local encMult = core.getGMST('fEncumberedMoveEffect') or 0.3
    local speedStat = types.Actor.stats.attributes.speed(actor).modified or 40
    local cap = types.Actor.getCapacity(actor) or 100
    local enc = types.Actor.getEncumbrance(actor) or 0
    local normEnc = cap > 0 and clamp(enc / cap, 0, 1) or 0
    local encFactor = math.max(0.1, 1.0 - encMult * normEnc)

    local targetFly = math.max(C.TARGET_FLY_MIN, desiredClimbSpeed * 1.65)
    local desiredPreEnc = targetFly / encFactor
    local span = math.max(1.0, maxFly - minFly)
    local reqTotal = math.ceil(((desiredPreEnc - minFly) / span) * 100.0 - speedStat)
    local neededOwned = math.max(10, reqTotal - math.floor(externalLev))
    return clamp(neededOwned, 10, 400)
end

-- Climb speed in units/s: the setting, scaled by Acrobatics and Athletics
-- (0.85x at 0, about 1.0x at 37, 1.25x at 100) when that is on.
function Hull.computeEffectiveClimbSpeed(actor, cfg)
    local base = cfg.climbSpeed
    if not cfg.skillSpeedBonus then return base end
    local skills = types.NPC.stats.skills
    local acro = skills.acrobatics(actor).modified or 30
    local athl = skills.athletics(actor).modified or 30
    local avg = clamp(0.5 * (acro + athl), 0, 100)
    return base * (0.85 + 0.40 * (avg / 100.0))
end

return Hull
