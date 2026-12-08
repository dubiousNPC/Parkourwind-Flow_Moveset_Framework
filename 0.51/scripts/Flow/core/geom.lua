---@omw-context player
-- Shared geometry: facing vectors and the landing-spot probe Vault and Mantle
-- both run.
local nearby = require('openmw.nearby')
local util = require('openmw.util')
local Body = require('scripts/Flow/core/body')
local mwSelf = require('openmw.self')

local Geom = {}

-- How far a probe starts OFF a surface it was derived from. A ray that starts
-- exactly on a collision surface hits that surface, at distance 0 - measured
-- in OpenMW 0.52 on real meshes: up from the top of ex_dwrv_block00 it hit
-- the block itself, normal (0,0,-1); started 0.5 higher it was clear. Every
-- headroom and clearance probe FLOW cast from a hit point therefore found its
-- own floor, and on real geometry every vault, mantle and ledge grab was
-- refused ("Ceiling Blocked", "no headroom", lip not clear).
Geom.SURFACE_LIFT = 2.0

local Y = util.vector3(0, 1, 0)
local X = util.vector3(1, 0, 0)
local UP = util.vector3(0, 0, 1)
Geom.UP = UP

function Geom.forward(obj)
    return util.transform.rotateZ(obj.rotation:getYaw()):apply(Y)
end

function Geom.right(obj)
    return util.transform.rotateZ(obj.rotation:getYaw()):apply(X)
end

-- Unit XY direction, or nil for a near-vertical vector.
function Geom.flat(v)
    local f = util.vector3(v.x, v.y, 0)
    if f:length() < 0.01 then return nil end
    return f:normalize()
end

-- A spot the actor can stand on: floor within `tolerance` below `pos`, found
-- by a ray from `head` above it down to `floor` below, and nothing between
-- the spot and the head height. Refused for "floor too low", the floor's
-- height comes back third, for a caller that can stand there instead.
local FLOOR_RAY_FROM = 90
function Geom.standable(pos, head, floor, tolerance, opts)
    local top = pos + util.vector3(0, 0, head)
    -- The floor ray starts at most FLOOR_RAY_FROM above (as it did when the
    -- head probe was 90): started a full body height up it began inside the
    -- rock over a cave ledge, and a ray that starts inside a mesh passes out
    -- through it unseen and on through the ledge (2026-12-02, Addamasartus).
    local from = pos + util.vector3(0, 0, math.min(head, FLOOR_RAY_FROM))
    local floorRes = nearby.castRay(from, pos - util.vector3(0, 0, floor), opts)
    if not floorRes.hit then return false, "no floor" end
    if (pos.z - floorRes.hitPos.z) > tolerance then return false, "floor too low", floorRes.hitPos.z end
    if nearby.castRay(pos + util.vector3(0, 0, Geom.SURFACE_LIFT), top, opts).hit then
        return false, "no headroom"
    end
    return true
end

-- ---------------------------------------------------------------------------
-- Body clearance (safety prototype, 2026-12-01). A teleport puts the actor
-- wherever it is told: physics does not check the destination, and a body
-- placed inside a mesh stays inside it (rays from inside a mesh still hit
-- its faces, but an actor inside a closed mesh touches none of them, falls
-- onto the inside of its floor and walks about in there). So every place
-- FLOW teleports to is checked for the whole collision box first.
-- ---------------------------------------------------------------------------
local CLEAR_OPTS_DEFAULT = {
    collisionType = nearby.COLLISION_TYPE.World + nearby.COLLISION_TYPE.HeightMap
        + nearby.COLLISION_TYPE.Door,
}

-- Room for the collision box with its feet at `feet`: the centre column and
-- four edge columns feet to crown, and two diameters at hip, chest and
-- crown. `lift` raises the bottom of the columns (default SURFACE_LIFT).
-- `from`, when given, is a point the body is at now (free space): the body
-- must reach `feet` from there without crossing a surface (Geom.pathClear),
-- which is what tells a body wholly inside a thick solid (its own rays see no
-- face) from one in open air.
--
-- (Until 2026-12-02 this counted the surfaces a ray from 2000 above crossed:
-- odd = inside. Under a room's ceiling - one surface - that read "inside",
-- and FLOW refused every move in every interior.)
-- About 11-14 rays: for a destination, once per move, never per frame.
function Geom.bodyClear(feet, opts, lift, from)
    opts = opts or CLEAR_OPTS_DEFAULT
    lift = lift or Geom.SURFACE_LIFT
    local H = Body.height()
    local r = Body.collisionHalfWidth() * 0.9
    local up = util.vector3(0, 0, H - lift)
    local edges = { util.vector3(0, 0, 0), X * r, X * -r, Y * r, Y * -r }
    for i = 1, #edges do
        local b = feet + edges[i] + util.vector3(0, 0, lift)
        if nearby.castRay(b, b + up, opts).hit then return false, "no room (column)" end
    end
    for _, f in ipairs({ 0.35, 0.7, 0.97 }) do
        local m = feet + util.vector3(0, 0, H * f)
        if nearby.castRay(m - X * r, m + X * r, opts).hit
            or nearby.castRay(m - Y * r, m + Y * r, opts).hit then
            return false, "no room (across)"
        end
    end
    if from then
        local ok, why = Geom.pathClear(from, feet, opts, lift)
        if not ok then return false, "not reachable (" .. why .. ")" end
    elseif Geom.insideSolid(feet + util.vector3(0, 0, H * 0.5), opts) then
        return false, "inside a solid"
    end
    return true
end

-- Inside a closed solid (a rock, a slab, under the terrain). Rays cast from
-- inside a mesh do not see its faces; from outside they do. So: the first
-- surface above the point, seen from above, must NOT be seen from the point
-- looking up (a room's ceiling is: its face looks down into the room), and
-- the same object must show the same one-way faces sideways, from at least
-- two of four sides (a single-sided awning or tree canopy does not).
-- 2-10 rays; for a destination or a check after a move, never per frame.
local SOLID_ABOVE = 1500
local SOLID_SIDES = { 300, 900 }
function Geom.insideSolid(pt, opts)
    opts = opts or CLEAR_OPTS_DEFAULT
    local down = nearby.castRay(pt + util.vector3(0, 0, SOLID_ABOVE), pt, opts)
    if not down.hit then return false end
    local obj = down.hitObject
    if nearby.castRay(pt, down.hitPos + util.vector3(0, 0, 1), opts).hit then return false end
    local n = 0
    for _, d in ipairs({ X, X * -1, Y, Y * -1 }) do
        -- from 300 out, and from 900 when 300 out is itself still inside a
        -- big rock (a ray starting inside sees nothing)
        for _, dist in ipairs(SOLID_SIDES) do
            local far = pt + d * dist
            local inn = nearby.castRay(far, pt, opts)
            if inn.hit and inn.hitObject == obj then
                local out = nearby.castRay(pt, far, opts)
                if not out.hit or out.hitObject ~= obj then n = n + 1 end
                break
            end
        end
    end
    return n >= 2
end

-- The path a teleported move takes from `a` to `b` (feet positions), as
-- rays at the feet (lifted), the waist and the crown.
function Geom.pathClear(a, b, opts, lift)
    opts = opts or CLEAR_OPTS_DEFAULT
    lift = lift or Geom.SURFACE_LIFT
    local H = Body.height()
    for _, z in ipairs({ lift, H * 0.5, H - 2 }) do
        local o = util.vector3(0, 0, z)
        if nearby.castRay(a + o, b + o, opts).hit then return false, "path blocked" end
    end
    return true
end

-- An actor already standing somewhere: is any of the world inside it?
-- (Columns lifted well off the feet so a slope underfoot does not count.)
function Geom.embedded(feet, opts)
    opts = opts or CLEAR_OPTS_DEFAULT
    local H = Body.height()
    local r = Body.collisionHalfWidth() * 0.8
    if nearby.castRay(feet + util.vector3(0, 0, H * 0.3), feet + util.vector3(0, 0, H - 2), opts).hit then
        return true, "column"
    end
    for _, f in ipairs({ 0.5, 0.95 }) do
        local m = feet + util.vector3(0, 0, H * f)
        if nearby.castRay(m - X * r, m + X * r, opts).hit
            or nearby.castRay(m - Y * r, m + Y * r, opts).hit then
            return true, "across"
        end
    end
    if Geom.insideSolid(feet + util.vector3(0, 0, H * 0.5), opts) then return true, "inside a solid" end
    return false
end

-- ---------------------------------------------------------------------------
-- Interiors without a sky (2026-12-02). A room is a shell: above its ceiling
-- and outside its walls is the void, and the shell's pieces overlap at the
-- seams, so a lip FLOW finds can be the top of a wall piece poking through
-- the ceiling. In v0.88 a jump at a wall of a low room (Seyda Neen's Census
-- office, Arrille's, the Balmora Mages Guild) hung from that seam and the
-- climb stood the player ON the roof, 16 times in 25 moves. Indoors (no sky)
-- every destination must be under the roof and over a floor.
-- ---------------------------------------------------------------------------
local ROOF_PROBE = 4000
local FLOOR_PROBE = 4000
function Geom.indoors()
    local cell = mwSelf.cell
    return cell ~= nil and not (cell.isExterior or cell.hasSky)
end
-- Under the roof and over a floor (for a cell without a sky).
function Geom.insideShell(feet, opts)
    opts = opts or CLEAR_OPTS_DEFAULT
    local H = Body.height()
    if not nearby.castRay(feet + util.vector3(0, 0, H), feet + util.vector3(0, 0, H + ROOF_PROBE), opts).hit then
        return false, "above the roof"
    end
    if not nearby.castRay(feet + util.vector3(0, 0, 10), feet - util.vector3(0, 0, FLOOR_PROBE), opts).hit then
        return false, "over the void"
    end
    return true
end
-- A ledge indoors needs room to stand on it: a lip with the ceiling (or the
-- next shell piece) within a body height above it is a seam, not a ledge.
function Geom.standingRoomAbove(lip, opts)
    opts = opts or CLEAR_OPTS_DEFAULT
    return not nearby.castRay(lip + util.vector3(0, 0, 2), lip + util.vector3(0, 0, Body.height()), opts).hit
end

return Geom
