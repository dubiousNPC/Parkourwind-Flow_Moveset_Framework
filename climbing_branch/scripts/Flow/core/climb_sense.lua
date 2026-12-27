---@omw-context player
-- What Climb feels of the wall: the first probe, the five-point fan it holds
-- on by, the floor under it, the corners (inner and outer) and the top to
-- climb over. Carried over from the standalone BOTW Climbing mod. At a ledge
-- FLOW's Mantle is asked first; probeLedgeTopOut is for the tops it refuses
-- (states/climb.lua).
--
-- Every probe is a sphere cast. The engine refuses `ignore` on a cast with a
-- radius, so the collision mask leaves actors out instead.
local nearby = require('openmw.nearby')
local util   = require('openmw.util')

local C    = require('scripts/Flow/core/climb_const')
local hull = require('scripts/Flow/core/hull')

local v3 = util.vector3

local CLIMB_MASK = nearby.COLLISION_TYPE.World + nearby.COLLISION_TYPE.HeightMap + nearby.COLLISION_TYPE.Door

local M = {}

local function safeNorm(vec)
    local len = vec:length()
    if len <= 1e-6 then return nil end
    return vec / len
end

M.safeNorm = safeNorm
M.CLIMB_MASK = CLIMB_MASK

-- Right-handed wall tangent basis for an actor facing INTO the wall (-normal):
--   wallRight = Up x normal   (player's right)
--   wallUp    = normal x wallRight (upward along the wall)
function M.wallFrame(normal)
    local wallRight = safeNorm(v3(0, 0, 1):cross(normal)) or v3(1, 0, 0)
    local wallUp = safeNorm(normal:cross(wallRight)) or v3(0, 0, 1)
    return wallRight, wallUp
end

-- Initial mount probe from chest (with lower-chest fallback for shorter ledges/rocks).
function M.probeInitialWall(actor, he, yaw, maxReach, minWallNz)
    local fwd = v3(math.sin(yaw), math.cos(yaw), 0)
    local heights = { he.z * 0.95, he.z * 0.60 }
    local lastReason = nil

    for _, zOff in ipairs(heights) do
        local origin = actor.position + v3(0, 0, zOff)
        local from = origin - fwd * C.PROBE_BACKOFF
        local to = origin + fwd * maxReach
        local res = nearby.castRay(from, to, { radius = C.PROBE_RADIUS, collisionType = CLIMB_MASK })
        if res and res.hit and res.hitNormal and res.hitPos then
            local n = safeNorm(res.hitNormal)
            if n then
                if n.z > C.MAX_WALL_NZ then
                    lastReason = 'too_flat'
                elseif n.z < minWallNz then
                    lastReason = 'too_steep'
                else
                    local dist = (res.hitPos - origin):dot(fwd)
                    if dist >= -C.PROBE_BACKOFF and dist <= maxReach then
                        return res.hitPos, n, math.max(0, dist), nil
                    end
                end
            end
        end
    end

    return nil, nil, nil, lastReason or 'no_wall'
end

-- 5-point chest/shoulder spherecast fan with coherent anchor filtering
-- (prevents rapid corner oscillation when rays span two perpendicular walls).
-- built once: the fan runs every update on a wall
local FAN = {
    { id = 'center', r = 0,   u = 0,   w = 2.0 },
    { id = 'up',     r = 0,   u = 22,  w = 1.0 },
    { id = 'down',   r = 0,   u = -22, w = 1.0 },
    { id = 'left',   r = -18, u = 0,   w = 1.0 },
    { id = 'right',  r = 18,  u = 0,   w = 1.0 },
}
local FAN_CAST = { radius = C.PROBE_RADIUS, collisionType = CLIMB_MASK }

function M.sampleWallFan(actor, he, prevNormal, minWallNz)
    local center = actor.position + v3(0, 0, he.z)
    local intoWall = safeNorm(v3(-prevNormal.x, -prevNormal.y, -prevNormal.z))
    if not intoWall then return nil end

    local wallRight, wallUp = M.wallFrame(prevNormal)
    local back, reach = intoWall * C.PROBE_BACKOFF, intoWall * C.PROBE_REACH

    local valid = {}
    local rayHits = { center = false, up = false, down = false, left = false, right = false }
    local centerHit = nil
    local bestPrevHit = nil
    local bestPrevDot = -2.0

    for i = 1, #FAN do
        local o = FAN[i]
        local at = center
        if o.r ~= 0 then at = at + wallRight * o.r end
        if o.u ~= 0 then at = at + wallUp * o.u end
        local res = nearby.castRay(at - back, at + reach, FAN_CAST)
        if res and res.hit and res.hitNormal and res.hitPos then
            local n = safeNorm(res.hitNormal)
            if n and n.z <= C.MAX_WALL_NZ and n.z >= minWallNz then
                local dPrev = n:dot(prevNormal)
                if dPrev > 0.25 then
                    local h = { id = o.id, pos = res.hitPos, n = n, w = o.w, dPrev = dPrev }
                    valid[#valid + 1] = h
                    if o.id == 'center' then centerHit = h end
                    if dPrev > bestPrevDot then
                        bestPrevDot = dPrev
                        bestPrevHit = h
                    end
                end
            end
        end
    end

    if #valid == 0 then
        return nil
    end

    -- Anchor on the face most consistent with prevNormal (preferring center if coherent)
    local anchor = bestPrevHit
    if centerHit and centerHit.dPrev >= C.CORNER_DOT_MIN then
        anchor = centerHit
    end
    local anchorN = anchor.n

    local sumN = v3(0, 0, 0)
    local sumP = v3(0, 0, 0)
    local sumW = 0
    local hits = 0

    for _, h in ipairs(valid) do
        if h.n:dot(anchorN) >= C.CORNER_DOT_MIN then
            sumN = sumN + h.n * h.w
            sumP = sumP + h.pos * h.w
            sumW = sumW + h.w
            hits = hits + 1
            rayHits[h.id] = true
        end
    end

    if hits == 0 or sumW <= 0 then
        rayHits[anchor.id] = true
        return {
            pos = anchor.pos,
            normal = anchorN,
            hits = 1,
            rayHits = rayHits,
        }
    end

    local avgN = safeNorm(sumN) or anchorN
    return {
        pos = sumP / sumW,
        normal = avgN,
        hits = hits,
        rayHits = rayHits,
    }
end

-- Downward floor probe (replaces Actor.isOnGround, which has 64u hysteresis while flying).
function M.probeFloorExit(actor)
    local from = actor.position + v3(0, 0, 26)
    local to   = actor.position - v3(0, 0, 12)
    local res = nearby.castRay(from, to, { radius = 12.0, collisionType = CLIMB_MASK })
    if res and res.hit and res.hitNormal and res.hitPos then
        local n = safeNorm(res.hitNormal)
        if n and n.z >= C.FLOOR_MIN_NZ then
            return res.hitPos, n
        end
    end
    return nil, nil
end

-- Lookahead probe along active travel direction for concave inner walls or ceiling blocks.
function M.probeConcaveObstacle(actor, he, moveDir, wallNormal, minWallNz)
    local dir = safeNorm(moveDir)
    if not dir then return nil end

    local center = actor.position + v3(0, 0, he.z)
    local horizR = math.max(he.x, he.y)
    local reach = horizR + 22.0
    local from = center - dir * 8.0
    local to   = center + dir * reach

    local res = nearby.castRay(from, to, { radius = 9.0, collisionType = CLIMB_MASK })
    if not res or not res.hit or not res.hitNormal or not res.hitPos then
        return nil
    end
    local n = safeNorm(res.hitNormal)
    if not n then return nil end

    -- Ignore the wall we're already climbing
    local dWall = n:dot(wallNormal)
    if dWall >= 0.78 then
        return nil
    end

    -- Walkable floor ahead while climbing down -> handled by floor exit
    if n.z >= C.FLOOR_MIN_NZ then
        return { kind = 'floor', pos = res.hitPos, normal = n }
    end

    -- Climbable adjoining concave wall (angled ~39..105 deg from current wall)
    if n.z >= minWallNz and n.z <= C.MAX_WALL_NZ and dWall > -0.28 then
        return { kind = 'concave', pos = res.hitPos, normal = n }
    end

    -- Ceiling or too-steep overhang obstructing travel
    return { kind = 'blocked', pos = res.hitPos, normal = n }
end

-- Convex outer corner L-probe (only called when strafing and leading ray missed).
function M.probeConvexCorner(actor, he, shape, rightSign, wallPos, wallNormal, minWallNz)
    local wallRight, _ = M.wallFrame(wallNormal)
    local sideDir = wallRight * rightSign
    local intoWall = safeNorm(v3(-wallNormal.x, -wallNormal.y, 0))
    if not intoWall then return nil end

    local center = actor.position + v3(0, 0, he.z)
    local horizR = math.max(he.x, he.y)
    local curYaw = math.atan2(-wallNormal.x, -wallNormal.y)
    local curStand = hull.computeStandoff(shape, he, wallNormal, curYaw)

    -- 1. Lateral clearance past the outer corner apex
    local apexDist = horizR + 24.0
    local apexCenter = center + sideDir * apexDist
    local r1 = nearby.castRay(center, apexCenter, { radius = 10.0, collisionType = CLIMB_MASK })
    if r1 and r1.hit then return nil end

    -- 2. Forward clearance past the edge into the space beside the new wall
    local pastDist = curStand + 22.0
    local pastCenter = apexCenter + intoWall * pastDist
    local r2 = nearby.castRay(apexCenter, pastCenter, { radius = 10.0, collisionType = CLIMB_MASK })
    if r2 and r2.hit then return nil end

    -- 3. Sweep back toward -sideDir to locate the perpendicular outer wall face
    local sweepEnd = pastCenter - sideDir * (horizR + 48.0)
    local r3 = nearby.castRay(pastCenter, sweepEnd, { radius = C.PROBE_RADIUS, collisionType = CLIMB_MASK })
    if not r3 or not r3.hit or not r3.hitNormal or not r3.hitPos then
        return nil
    end

    local newN = safeNorm(r3.hitNormal)
    if not newN then return nil end
    if newN.z > C.MAX_WALL_NZ or newN.z < minWallNz then
        return nil
    end

    -- Verify it is genuinely a corner turning 30..110 deg around the edge
    local dOld = newN:dot(wallNormal)
    if dOld > 0.87 or dOld < -0.35 then
        return nil
    end
    if newN:dot(sideDir) < 0.15 then
        return nil
    end

    local newYaw = math.atan2(-newN.x, -newN.y)
    local newStand = hull.computeStandoff(shape, he, newN, newYaw)
    local settleCenter = r3.hitPos + newN * (newStand + 2.0)

    -- 4. Verify clear line from pastCenter to settleCenter
    local r4 = nearby.castRay(pastCenter, settleCenter, { radius = 10.0, collisionType = CLIMB_MASK })
    if r4 and r4.hit then return nil end

    return {
        apexFeet   = apexCenter - v3(0, 0, he.z),
        settleFeet = settleCenter - v3(0, 0, he.z),
        newPos     = r3.hitPos,
        newNormal  = newN,
    }
end

-- A ledge the hull does not fit on whole (C.NARROW_*): shallow, or with the
-- wall close behind it. Returns a plan as probeLedgeTopOut's, with
-- narrow = { depth, wall, at } (all from the ledge's edge, into the wall: how
-- deep it is, where the wall behind it stands or nil, and where the hull's
-- centre goes, negative for outside the edge); or nil, and why when there is
-- a ledge and it is not taken.
--
-- Rays that start inside a mesh pass out of it unseen (core/geom.lua), so
-- past the wall behind the ledge the rays down find nothing: the ledge ends
-- there, and the rays in say where the wall is.
local function narrowTop(actor, he, shape, into)
    local opts = { collisionType = CLIMB_MASK }
    local sphere = { radius = 12.0, collisionType = CLIMB_MASK }
    local yaw = actor.rotation:getYaw()
    local right = v3(into.y, -into.x, 0)
    local reach = hull.computeStandoff(shape, he, into, yaw, 0)
    local side = hull.computeStandoff(shape, he, right, yaw, 0)
    local base = actor.position
    local fullH = he.z * 2.0
    local zFrom = base.z + fullH + 34.0

    -- one ray down, `d` in from the hull's centre and `y` across. Before the
    -- ledge is known: its height and normal, where there is a top to stand
    -- on in the hands' band. After: what is there, by the edge's height.
    local topZ, topN
    local function sample(d, y)
        local p = base + into * d + right * (y or 0)
        local floorZ = topZ and (topZ - 64.0) or (base.z + he.z * 0.45)
        local res = nearby.castRay(v3(p.x, p.y, zFrom), v3(p.x, p.y, floorZ), opts)
        if not (res and res.hit and res.hitPos and res.hitNormal) then return "drop" end
        local n = safeNorm(res.hitNormal)
        local z = res.hitPos.z
        if not topZ then
            if n and n.z >= C.FLOOR_MIN_NZ and z - base.z <= fullH + 22.0 then return "surface", z, n end
            return "none"
        end
        if z - topZ > C.NARROW_STEP_UP then return "over", z end
        if z - topZ < -C.NARROW_SAME then return "drop", z end
        if not n or n.z < C.FLOOR_MIN_NZ then return "end", z end
        return "surface", z
    end
    -- between a ray on the ledge and one off it: where the ledge stops
    local function bisect(on, off, kind)
        while math.abs(off - on) > C.NARROW_PRECISION do
            local mid = (on + off) * 0.5
            local k = sample(mid)
            if k == "surface" then on = mid else off, kind = mid, k end
        end
        return on, kind
    end

    -- the edge, from the hull's face inward
    local first
    local d = reach + 1.0
    while d <= reach + C.NARROW_GATE do
        local kind, z, n = sample(d)
        if kind == "surface" then first, topZ, topN = d, z, n; break end
        d = d + C.NARROW_STEP
    end
    if not first then return nil end
    local edge = bisect(first, first - C.NARROW_STEP)

    -- its depth: an unbroken run of rays on it
    local limit = edge + reach * 2.0 + C.NARROW_ARRIVAL + 8.0
    local last, fail, failKind = first, nil, nil
    local highest = topZ
    d = first + C.NARROW_STEP
    while d <= limit do
        local kind, z = sample(d)
        if kind ~= "surface" then fail, failKind = d, kind; break end
        last = d
        if z > highest then highest = z end
        d = d + C.NARROW_STEP
    end
    local finish = limit
    if fail then finish, failKind = bisect(last, fail, failKind) end
    local depth = finish - edge
    if depth < C.NARROW_MIN_FOOTING then
        return nil, string.format("a ledge %.0f deep, under the footing of %.0f", depth, C.NARROW_MIN_FOOTING)
    end

    -- the wall behind it: what the rays down ran into, and rays in at the
    -- feet, the middle and the head, along the middle and both sides
    local wall = (failKind == "over") and depth or nil
    local farAt = edge + depth + reach * 2.0
    for _, h in ipairs({ 8.0, he.z, fullH - 8.0 }) do
        for _, y in ipairs({ 0, side, -side }) do
            local from = base + into * (edge + 0.5) + right * y
            local to = base + into * farAt + right * y
            local z = highest + h
            local res = nearby.castRay(v3(from.x, from.y, z), v3(to.x, to.y, z), opts)
            if res and res.hit and res.hitPos then
                local at = (res.hitPos - base):dot(into) - edge
                if not wall or at < wall then wall = at end
            end
        end
    end

    -- where the hull goes: over the ledge's middle, held back from the wall
    local lower = C.NARROW_MIN_FOOTING - reach + C.NARROW_ARRIVAL
    local upper = depth + reach - C.NARROW_MIN_FOOTING - C.NARROW_ARRIVAL
    if lower > upper then return nil, string.format("a ledge %.0f deep: no footing for this body", depth) end
    local at = math.max(lower, math.min(depth * 0.5, upper))
    if wall then
        at = math.min(at, wall - reach - C.STANDOFF_MARGIN)
        if at < lower then
            return nil, string.format("a ledge %.0f deep, a wall %.0f behind its edge: no room for the body", depth, wall)
        end
    end

    -- the ledge is there on both sides of the middle, under the hull
    local mid = (math.max(at - reach, 0) + math.min(at + reach, depth)) * 0.5
    for _, y in ipairs({ side * C.NARROW_SIDE, -side * C.NARROW_SIDE }) do
        if sample(edge + mid, y) ~= "surface" then
            return nil, string.format("a ledge %.0f deep that ends beside the body", depth)
        end
    end

    local stand = base + into * (edge + at)
    local standFeet = v3(stand.x, stand.y, highest + C.NARROW_HOVER)
    -- room to rise where the hull is
    local rUp = nearby.castRay(base + v3(0, 0, he.z), v3(base.x, base.y, highest + he.z * 1.15), sphere)
    if rUp and rUp.hit then return nil, string.format("a ledge %.0f deep: no room to rise to it", depth) end
    -- room to stand: over the hull's middle, its front and back, and its sides
    local span = math.max(0, reach - sphere.radius - C.STANDOFF_MARGIN)
    local wide = math.max(0, side - sphere.radius - C.STANDOFF_MARGIN)
    for _, o in ipairs({ { 0, 0 }, { span, 0 }, { -span, 0 }, { 0, wide }, { 0, -wide } }) do
        local p = stand + into * o[1] + right * o[2]
        local r = nearby.castRay(v3(p.x, p.y, highest + 22.0),
            v3(p.x, p.y, standFeet.z + fullH - sphere.radius), sphere)
        if r and r.hit then return nil, string.format("a ledge %.0f deep: no room to stand on it", depth) end
    end
    -- room to cross from here to there, at the waist and at the head
    for _, h in ipairs({ he.z * 0.85, C.NARROW_HOVER + fullH - sphere.radius }) do
        local z = highest + h
        local r = nearby.castRay(v3(base.x, base.y, z), v3(stand.x, stand.y, z), sphere)
        if r and r.hit then return nil, string.format("a ledge %.0f deep: no room to cross onto it", depth) end
    end

    local lip = base + into * (edge + 1.0)
    return {
        ledgePos  = v3(lip.x, lip.y, topZ),
        topNormal = topN,
        riseFeet  = v3(base.x - into.x * 4.0, base.y - into.y * 4.0, highest + 8.0),
        standFeet = standFeet,
        narrow    = { depth = depth, wall = wall, at = at },
    }
end

-- Ledge top-out probe with full headroom and lip-bridge clearance checks.
-- Where the hull does not fit whole, the narrow ledge is tried (narrowTop):
-- then the plan has `narrow`, or nil comes with why.
function M.probeLedgeTopOut(actor, he, shape, wallPos, wallNormal)
    local intoWall = safeNorm(v3(-wallNormal.x, -wallNormal.y, 0))
    if not intoWall then return nil end

    local curYaw = math.atan2(-wallNormal.x, -wallNormal.y)
    local curStand = hull.computeStandoff(shape, he, wallNormal, curYaw)
    local horizR = math.max(he.x, he.y)
    local basePos = actor.position
    local fullH = he.z * 2.0

    -- Try two forward depths so both narrow parapets and wide cliffs resolve cleanly
    local depths = { curStand + 16.0, curStand + horizR + 12.0 }

    for _, depth in ipairs(depths) do
        local topStart = basePos + v3(0, 0, fullH + 34.0) + intoWall * depth
        local topEnd   = basePos + v3(0, 0, he.z * 0.55)  + intoWall * depth
        local downRes  = nearby.castRay(topStart, topEnd, { radius = 12.0, collisionType = CLIMB_MASK })

        if downRes and downRes.hit and downRes.hitNormal and downRes.hitPos then
            local topN = safeNorm(downRes.hitNormal)
            local lp = downRes.hitPos
            local dz = lp.z - basePos.z

            if topN and topN.z >= C.FLOOR_MIN_NZ and dz >= he.z * 0.45 and dz <= fullH + 22.0 then
                -- 1. Check upward headroom at current XY so we don't smash into an overhang/ceiling
                local riseStart = basePos + v3(0, 0, he.z)
                local riseTop   = v3(basePos.x, basePos.y, lp.z + he.z * 1.15)
                local rUp = nearby.castRay(riseStart, riseTop, { radius = 12.0, collisionType = CLIMB_MASK })

                if not (rUp and rUp.hit) then
                    -- 2. Check horizontal clearance over the lip at waist/chest height above ledge
                    local bridgeFrom = v3(basePos.x, basePos.y, lp.z + he.z * 0.85)
                    local bridgeTo   = v3(lp.x, lp.y, lp.z + he.z * 0.85)
                    local rBridge = nearby.castRay(bridgeFrom, bridgeTo, { radius = 12.0, collisionType = CLIMB_MASK })

                    if not (rBridge and rBridge.hit) then
                        -- 3. Check standing headroom above landing point
                        local headFrom = lp + v3(0, 0, 22.0)
                        local headTo   = lp + v3(0, 0, math.max(40.0, fullH - 12.0))
                        local rHead = nearby.castRay(headFrom, headTo, { radius = 12.0, collisionType = CLIMB_MASK })

                        -- 4. Room for the whole body there. With the wall close behind it (a
                        -- band of trim, a sill, a walkway) the hull does not fit: narrowTop
                        -- below takes the ones deep enough to stand on with part of it, and
                        -- states/climb.lua goes out round the rest
                        local bodyFrom = lp + v3(0, 0, he.z * 0.85)
                        local rBody = (rHead and rHead.hit) and rHead
                            or nearby.castRay(bodyFrom, bodyFrom + intoWall * horizR, { radius = 12.0, collisionType = CLIMB_MASK })

                        if not (rBody and rBody.hit) then
                            return {
                                ledgePos  = lp,
                                topNormal = topN,
                                riseFeet  = v3(basePos.x - intoWall.x * 4.0, basePos.y - intoWall.y * 4.0, lp.z + 8.0),
                                standFeet = v3(lp.x, lp.y, lp.z + 4.0),
                            }
                        end
                    end
                end
            end
        end
    end

    return narrowTop(actor, he, shape, intoWall)
end

-- What sticks out over the head, in the hull's way up: the edge of a roof, a
-- band of trim, a sill, the end of a beam. nil for nothing there, and for
-- something the hull would have to go more than C.BUMP_MAX_OUT out for (a
-- ceiling, a balcony: the climb stops under those).
--
-- Measured against the HULL, not the wall: level probes C.BUMP_LEAD over the
-- hull's top, from outside in along `dir` (flat, out of the wall), as far as
-- `floor`: the hull's own near face when not given. What they touch on the
-- way is over the hull's top. (It was measured from the wall's plane as the
-- fan has it at the chest, carried 70 up to the head: on a wall of logs or
-- rough stone that plane is some degrees off, and a roof's edge 10 deep was
-- missed or doubled.) All along `dir`, as coordinates (a point's dot with it):
--   reach  the furthest out it was touched
--   floor  where the probes stop
--   z, at  the probes' height, and where that touch was
--
-- `wide`: three probes across the hull's width, for a thing over one
-- shoulder only; else one, over the middle.
-- `needUnder`: the thing must have an underside, a face that looks down,
-- found by a ray up from under its edge. A rock that only swells out over the
-- head has none, and the hull slides up it as it is.
function M.probeOverhead(actor, he, shape, dir, floor, wide, needUnder)
    local yaw = actor.rotation:getYaw()
    local right = v3(0, 0, 1):cross(dir)
    local reachOut = hull.computeStandoff(shape, he, dir, yaw, 0)
    local headZ = actor.position.z + he.z * 2.0
    local z = headZ + C.BUMP_LEAD
    local base = v3(actor.position.x, actor.position.y, z)
    local centre = base:dot(dir)
    local nearFace = centre - reachOut
    floor = floor or nearFace
    local fromAt = nearFace + C.BUMP_MAX_OUT + C.PROBE_RADIUS
    local toAt = floor + C.PROBE_RADIUS
    if fromAt - toAt < 1.0 then return nil end

    local side = math.max(0, hull.computeStandoff(shape, he, right, yaw, 0) - C.PROBE_RADIUS)
    local offsets = wide and { 0, side, -side } or { 0 }
    local reach, at = nil, nil
    for _, o in ipairs(offsets) do
        local p = base + right * o
        local res = nearby.castRay(p + dir * (fromAt - centre), p + dir * (toAt - centre),
            { radius = C.PROBE_RADIUS, collisionType = CLIMB_MASK })
        if res and res.hit and res.hitPos then
            local r = res.hitPos:dot(dir)
            if r > floor + C.BUMP_TOUCH and (not reach or r > reach) then reach, at = r, res.hitPos end
        end
    end
    if not reach or reach + C.STANDOFF_MARGIN - nearFace > C.BUMP_MAX_OUT then return nil end

    if needUnder then
        local under = at - dir * math.min((reach - floor) * 0.5, C.BUMP_UNDER_INSET)
        local up = nearby.castRay(v3(under.x, under.y, headZ - C.BUMP_UNDER_DROP),
            v3(under.x, under.y, z + C.PROBE_RADIUS + 2.0), { collisionType = CLIMB_MASK })
        local n = up and up.hit and up.hitNormal and safeNorm(up.hitNormal)
        if not (n and n.z < C.BUMP_UNDER_NZ) then return nil end
    end
    return { reach = reach, floor = floor, z = z, at = at }
end

-- Does the wall go on above? One probe, `rise` up the wall from the hull's
-- centre, judged as the fan judges its own. For the moment the fan's upper
-- ray finds nothing: a gap the climb can cross (the wall is there again
-- within the fan's span), or the wall's end.
function M.probeWallAbove(actor, he, prevNormal, minWallNz, rise)
    local intoWall = safeNorm(v3(-prevNormal.x, -prevNormal.y, -prevNormal.z))
    if not intoWall then return false end
    local _, wallUp = M.wallFrame(prevNormal)
    local p = actor.position + v3(0, 0, he.z) + wallUp * rise
    local res = nearby.castRay(p - intoWall * C.PROBE_BACKOFF, p + intoWall * C.PROBE_REACH,
        { radius = C.PROBE_RADIUS, collisionType = CLIMB_MASK })
    if not (res and res.hit and res.hitNormal) then return false end
    local n = safeNorm(res.hitNormal)
    return n ~= nil and n.z <= C.MAX_WALL_NZ and n.z >= minWallNz and n:dot(prevNormal) > 0.25
end

return M
