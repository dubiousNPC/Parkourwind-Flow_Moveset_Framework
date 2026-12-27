---@omw-context global
-- Movement backend. Global context: teleport only, no raycasts.
local util = require('openmw.util')
local world = require('openmw.world')
local types = require('openmw.types')

local ActiveMoves = {}

local MIN_STEP_SQ = 0.25   -- 0.5 units

local function bezier(t, p0, p1, p2)
    local u = 1 - t
    local tt = t * t
    local uu = u * u
    return (p0 * uu) + (p1 * 2 * u * t) + (p2 * tt)
end

local function onMantleStart(data)
    local id = data.actor.id
    ActiveMoves[id] = {
        type = "Mantle",
        actor = data.actor,
        startPos = data.startPos,
        risePos = data.risePos,
        targetPos = data.targetPos,
        duration = data.duration,
        phase = 1,
        progress = 0
    }
end

local function onVaultStart(data)
    local id = data.actor.id
    ActiveMoves[id] = {
        type = "Vault",
        actor = data.actor,
        startPos = data.startPos,
        apexPos = data.apexPos,
        landPos = data.landPos,
        duration = data.duration,
        progress = 0
    }
end

-- OpenMW's Constants::GravityConst (8.96) x UnitsPerMeter (69.99). The old
-- 9.81 x 400 was 6.3x the engine's, so every hand-off back to physics jolted.
local GRAVITY = 627.2

-- Ballistic arc on an ABSOLUTE curve from startPos, so the engine's own drift
-- between frames never accumulates into it. The player side ray-checked this
-- exact curve and cut `duration` short of any hit; this file cannot raycast.
local function onBoostStart(data)
    ActiveMoves[data.actor.id] = {
        type = "Boost",
        actor = data.actor,
        startPos = data.startPos,
        velocity = data.velocity,
        gravity = data.gravity,
        duration = data.duration,
        elapsed = 0,
    }
end

-- Constant vertical speed until cancelled. The ladder state re-checks grip and
-- headroom every frame and cancels; this only moves.
local function onClimbStart(data)
    ActiveMoves[data.actor.id] = {
        type = "Climb",
        actor = data.actor,
        speed = data.speed,
    }
end

-- Vertical-only hop: drives Z on a curve, leaves X/Y to the engine.
local function onHopStart(data)
    local id = data.actor.id
    ActiveMoves[id] = {
        type = "Hop",
        actor = data.actor,
        startZ = data.actor.position.z,
        rise = data.rise,
        duration = data.duration,
        elapsed = 0,
    }
end

-- Holds the actor still. This is the wall-jump brace: a platform's worth of
-- support without a platform, so nothing is spawned and nothing is left behind.
-- data.position / data.rotation (optional, v0.88): hold the actor THERE, so
-- the wall jump can stand the body off the wall it braces against. A place
-- more than MAX_BRACE_SHIFT away is refused as stale.
local MAX_BRACE_SHIFT = 64
local function onBraceStart(data)
    local pos = data.actor.position
    if data.position and (data.position - pos):length() <= MAX_BRACE_SHIFT then pos = data.position end
    ActiveMoves[data.actor.id] = {
        type = "Brace",
        actor = data.actor,
        pos = pos,
        rotation = data.rotation,
        duration = data.duration,
        elapsed = 0,
    }
end

-- Raw-velocity integrator. Boost always launches upward; this one takes the
-- vector as given, so it can drive a dive downward.
local function onGlideStart(data)
    ActiveMoves[data.actor.id] = {
        type = "Glide",
        actor = data.actor,
        velocity = data.velocity,
        gravity = data.gravity or GRAVITY,
        maxDuration = data.maxDuration or 1.0,
        elapsed = 0,
    }
end

local function onMoveCancel(data)
    if data.actor then
        ActiveMoves[data.actor.id] = nil
    end
end

local MAX_SNAP_DISTANCE = 600

local function onSnapTo(data)
    local actor = data.actor
    if not (actor and actor:isValid()) then return end

    local pos = data.position
    if not pos then
        if data.debug then print("[FLOW:Backend] SnapTo refused: nil position") end
        return
    end

    local dist = (pos - actor.position):length()
    if dist > MAX_SNAP_DISTANCE then
        -- the player sends its Debug HUD setting along: a global script
        -- cannot read player settings, and FLOW logs only in debug mode
        if data.debug then
            print(string.format(
                "[FLOW:Backend] SnapTo refused: %.0f units is beyond MAX_SNAP_DISTANCE (%d) - " ..
                "almost certainly a stale or cross-cell coordinate",
                dist, MAX_SNAP_DISTANCE))
        end
        return
    end

    local cell = data.cell or actor.cell
    local rot = data.rotation or actor.rotation

    actor:teleport(cell, pos, {
        rotation = rot,
        onGround = false
    })
end

-- ---------------------------------------------------------------------------
-- WallJump's pad: an invisible, collision-only box placed under the feet for a
-- moment so the engine sees the player standing and lets them jump again (the
-- Air Jump mechanic). meshes/flow/wall_pad.dae is FLOW's own: a box under a
-- node named "Collision", which OpenMW uses for collision and does not draw.
-- One pad per actor; it is removed by the player script on lift-off, and by
-- PAD_TTL here whatever happens. A save keeps placed objects, so the pads
-- are saved and removed again on load.
-- ---------------------------------------------------------------------------
local PAD_MODEL = 'meshes/flow/wall_pad.dae'
local PAD_TTL = 1.0
local padRecordId = nil
local pads = {}   -- actor id -> { obj, age }

local function padRecord()
    if not padRecordId then
        local draft = types.Activator.createRecordDraft({ name = '', model = PAD_MODEL })
        padRecordId = world.createRecord(draft).id
    end
    return padRecordId
end

local function removePad(id)
    local p = pads[id]
    pads[id] = nil
    if p and p.obj:isValid() then p.obj:remove() end
end

-- data.under: the pad's top just under the actor's feet as they are NOW, in
-- the same frame a Brace (sent before it) captures them, so the braced feet
-- and the pad agree. Otherwise data.position is the pad's centre.
local PAD_HALF = 5
local function onPadSpawn(data)
    local actor = data.actor
    if not (actor and actor:isValid()) then return end
    local pos = data.position
    if data.under then pos = actor.position - util.vector3(0, 0, PAD_HALF + 0.5) end
    if not pos then return end
    removePad(actor.id)
    local obj = world.createObject(padRecord(), 1)
    obj:teleport(actor.cell, pos)
    pads[actor.id] = { obj = obj, age = 0 }
end

local function onPadRemove(data)
    if data and data.actor then removePad(data.actor.id) end
end

local function agePads(dt)
    for id, p in pairs(pads) do
        p.age = p.age + dt
        if p.age >= PAD_TTL or not p.obj:isValid() then removePad(id) end
    end
end

local function onSave()
    local list = {}
    for _, p in pairs(pads) do list[#list + 1] = p.obj end
    return { pads = list, padRecordId = padRecordId }
end

local function removeSavedPads(list)
    for _, obj in ipairs(list or {}) do
        if obj:isValid() then obj:remove() end
    end
end

local function onLoad(data)
    pads = {}
    padRecordId = data and data.padRecordId or nil
    removeSavedPads(data and data.pads)
end

local function onUpdate(dt)
    agePads(dt)
    for id, move in pairs(ActiveMoves) do
        local actor = move.actor

        if not actor:isValid() then
            ActiveMoves[id] = nil
        else
            local nextPos
            if move.type == "Mantle" then
                local phase1Dur = move.duration * 0.7
                local phase2Dur = move.duration * 0.3

                local currentDur = (move.phase == 1) and phase1Dur or phase2Dur

                move.progress = move.progress + (dt / currentDur)

                local currentStart = (move.phase == 1) and move.startPos or move.risePos
                local currentDest  = (move.phase == 1) and move.risePos or move.targetPos

                if move.progress >= 1.0 then
                    nextPos = currentDest
                    if move.phase == 1 then
                        move.phase = 2
                        move.progress = 0
                    else
                        ActiveMoves[id] = nil
                    end
                else
                    nextPos = currentStart + (currentDest - currentStart) * move.progress
                end
            elseif move.type == "Hop" then
                move.elapsed = move.elapsed + dt
                local t = math.min(1.0, move.elapsed / move.duration)
                local p = actor.position
                -- X/Y read live, so engine movement and collision still apply.
                nextPos = util.vector3(p.x, p.y, move.startZ + move.rise * t * (2 - t))
                if t >= 1.0 then ActiveMoves[id] = nil end

            elseif move.type == "Brace" then
                move.elapsed = move.elapsed + dt
                nextPos = move.pos
                if move.rotation then
                    -- the first frame turns the actor to face the wall, once
                    actor:teleport(actor.cell, nextPos, { onGround = false, rotation = move.rotation })
                    move.rotation = nil
                    nextPos = nil
                end
                if move.elapsed >= move.duration then ActiveMoves[id] = nil end

            elseif move.type == "Glide" then
                move.elapsed = move.elapsed + dt
                move.velocity = move.velocity - util.vector3(0, 0, move.gravity * dt)
                nextPos = actor.position + move.velocity * dt
                if move.elapsed >= move.maxDuration then ActiveMoves[id] = nil end

            elseif move.type == "Boost" then
                move.elapsed = math.min(move.elapsed + dt, move.duration)
                local t = move.elapsed
                nextPos = move.startPos + move.velocity * t
                    - util.vector3(0, 0, 0.5 * move.gravity * t * t)
                if t >= move.duration then ActiveMoves[id] = nil end

            elseif move.type == "Climb" then
                nextPos = actor.position + util.vector3(0, 0, move.speed * dt)

            elseif move.type == "Vault" then
                move.progress = move.progress + (dt / move.duration)
                if move.progress >= 1.0 then
                    nextPos = move.landPos
                    ActiveMoves[id] = nil
                else
                    nextPos = bezier(move.progress, move.startPos, move.apexPos, move.landPos)
                end
            end

            -- Skip a teleport that would not move the actor. Every move eases
            -- out, so its last frames are sub-unit; teleport reinserts the
            -- actor into the physics world and is the most expensive call here.
            if nextPos then
                local p = actor.position
                local dx, dy, dz = nextPos.x - p.x, nextPos.y - p.y, nextPos.z - p.z
                if dx * dx + dy * dy + dz * dz > MIN_STEP_SQ then
                    actor:teleport(actor.cell, nextPos, { onGround = false, rotation = actor.rotation })
                end
            end
        end
    end
end

return {
    interfaceName = "FLOW_AMF_Global",
    interface = { version = 1 },
    engineHandlers = {
        onUpdate = onUpdate,
        onSave = onSave,
        onLoad = onLoad,
    },
    eventHandlers = {
        FLOW_Mantle_Start = onMantleStart,
        FLOW_Vault_Start = onVaultStart,
        FLOW_Mantle_Cancel = onMoveCancel,
        FLOW_Vault_Cancel = onMoveCancel,
        FLOW_SnapTo = onSnapTo,
        FLOW_Boost_Start = onBoostStart,
        FLOW_Boost_Cancel = onMoveCancel,
        FLOW_Climb_Start = onClimbStart,
        FLOW_Climb_Cancel = onMoveCancel,
        FLOW_Hop_Start = onHopStart,
        FLOW_Hop_Cancel = onMoveCancel,
        FLOW_Brace_Start = onBraceStart,
        FLOW_Glide_Start = onGlideStart,
        FLOW_Move_Cancel = onMoveCancel,
        FLOW_Pad_Spawn = onPadSpawn,
        FLOW_Pad_Remove = onPadRemove,
    }
}
