---@omw-context player
-- Safety net (prototype, 2026-12-01). The moves check their destinations
-- first (Geom.bodyClear); this is the second line, for whatever those checks
-- miss: when a teleported move ends, look at the body once. If the world is
-- inside it, put the player back where the move began - a place they were a
-- moment ago - or else at the last place they stood idle. No rays in an
-- ordinary frame: one check (about 10 rays) per finished move.
local mwSelf = require('openmw.self')
local Log = require('scripts/Flow/core/log')
local nearby = require('openmw.nearby')
local types = require('openmw.types')
local util = require('openmw.util')
local core = require('openmw.core')
local Geom = require('scripts/Flow/core/geom')

local Safety = {}

local MOVES = { Mantle = true, Vault = true, LedgeHang = true, Shimmy = true, WallJump = true, WallBoost = true }
local CHECK_AFTER = 0.3   -- s after the move ends (the last teleport lands a frame or two later)
local SAFE_EVERY = 0.5    -- s between idle-spot samples
local QUIET = 1.0         -- s after a move before an idle spot counts as safe
local MAX_RESCUE = 600    -- FLOW_SnapTo's own limit

local OPTS = {
    ignore = mwSelf,
    collisionType = nearby.COLLISION_TYPE.World + nearby.COLLISION_TYPE.HeightMap + nearby.COLLISION_TYPE.Door,
}

local prevState, moveStart, pending, lastSafe = nil, nil, nil, nil
-- During a move, the body's waist is traced frame to frame: a teleported
-- move whose centre passes THROUGH a surface (into a solid, through a wall,
-- up through a ceiling onto the roof) is wrong whatever the end spot looks
-- like. One ray a frame, during moves only.
local lastWaist, crossed = nil, nil
local Body = require('scripts/Flow/core/body')
local function waist() return mwSelf.position + util.vector3(0, 0, Body.height() * 0.5) end
local safeT, quietT = 0, 0
Safety.rescues = 0
Safety.lastReason = nil

local function rescue(why)
    local here = mwSelf.position
    for _, spot in ipairs({ moveStart, lastSafe }) do
        if spot and (spot - here):length() <= MAX_RESCUE then
            local to = spot + util.vector3(0, 0, 2)
            if Geom.bodyClear(to, OPTS, 10) then
                core.sendGlobalEvent('FLOW_SnapTo', { actor = mwSelf, position = to, rotation = mwSelf.rotation, debug = Log.on() })
                Safety.rescues = Safety.rescues + 1
                Safety.lastReason = why
                Log.printf('[FLOW] safety: the body ended inside the world (%s) - put back %.0f units',
                    why, (to - here):length())
                return true
            end
        end
    end
    Log.print('[FLOW] safety: the body ended inside the world (' .. why .. ') and no safe spot was in reach')
    return false
end

function Safety.tick(dt, stateName)
    if stateName ~= prevState then
        local wasMove, isMove = MOVES[prevState or ''], MOVES[stateName]
        if isMove and not wasMove then
            moveStart = mwSelf.position   -- the move's first teleport has not landed yet
            pending = nil
            lastWaist, crossed = waist(), nil
        elseif wasMove and not isMove then
            pending = CHECK_AFTER
            quietT = QUIET
        end
        prevState = stateName
    end
    if MOVES[stateName] and lastWaist then
        local w = waist()
        if (w - lastWaist):length() > 1 then
            local r = nearby.castRay(lastWaist, w, OPTS)
            if r.hit and not crossed then
                crossed = 'crossed ' .. (r.hitObject and r.hitObject.recordId or 'terrain')
            end
            lastWaist = w
        end
    end
    if pending then
        pending = pending - dt
        if pending <= 0 then
            pending = nil
            local bad, why = Geom.embedded(mwSelf.position, OPTS)
            if not bad and crossed then bad, why = true, crossed end
            if not bad and Geom.indoors() then
                local ok, w = Geom.insideShell(mwSelf.position, OPTS)
                if not ok then bad, why = true, w end
            end
            crossed, lastWaist = nil, nil
            if bad then rescue(why) end
        end
    end
    if quietT > 0 then quietT = quietT - dt; return end
    if stateName == 'Idle' then
        safeT = safeT - dt
        if safeT <= 0 then
            safeT = SAFE_EVERY
            if types.Actor.isOnGround(mwSelf) then lastSafe = mwSelf.position end
        end
    end
end

return Safety
