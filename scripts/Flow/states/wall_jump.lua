---@omw-context player
-- WallJump. Against a wall in mid-air, with a ledge above that a hang cannot
-- reach: kick off the wall and jump again, straight up, on the ENGINE's own
-- jump. A transition, not a climb: the higher ledge is then caught by
-- LedgeHang or Mantle on the way up (Airborne's ladder, reaching for the
-- whole flight after a wall jump).
--
-- The mechanic is Air Jump's (Double Jump, Nexus 57563): an invisible pad is
-- placed under the feet for a moment, so the engine sees the player standing,
-- and a held Jump makes it jump again - real physics, real collision, the
-- player's own jump height. Nothing here moves the player along a scripted
-- arc. FLOW's pad is its own mesh (meshes/flow/wall_pad.dae, a collision-only
-- box) and its own backend events; no Air Jump file is used.
--
-- Presentation: pwwalljump1 (the brace against the wall, 0.333 s) while the
-- pad takes the feet and the jump fires, then pwboostup (0.5 s) over the
-- rise, as an Airborne pose (core/air_pose.lua) so the ladder stays live.
--
-- Controls are held only from the press to lift-off, about the brace's
-- length: BRACE_LIMIT is the most the state will ever hold them.
--
-- STANDING OFF THE WALL (v0.88). The brace puts the hands on the wall: in
-- pwwalljump1 they reach 28 units ahead of the body's centre in third person
-- and 39 in first person (measured from the .kf over the real skeleton), and
-- the first-person head moves 16 units forward with them. The body's own
-- collision box is about 29 units deep each way. So the brace holds the body
-- with its box STANDOFF units off the wall, as far as the space behind
-- allows: the hands meet the face instead of going through
-- it. Forward and side movement are zeroed for the whole state (the override
-- kept whatever was held, so W walked the body into the wall while it stood
-- on the pad). The pad is placed under that held spot, PAD_DROP below the
-- feet, never under where the body happened to be when the event was
-- sent: a falling body passed the old pad's top before it appeared and was
-- pushed out of it, sideways where the wall allowed.
local core = require('openmw.core')
local mwSelf = require('openmw.self')
local util = require('openmw.util')
local nearby = require('openmw.nearby')
local camera = require('openmw.camera')
local BaseState = require('scripts/Flow/states/base_state')
local SkillCheck = require('scripts/Flow/core/skill_check')
local Owned = require('scripts/Flow/core/owned')
local Anim = require('scripts/Flow/playerAnim')
local Body = require('scripts/Flow/core/body')
local Geom = require('scripts/Flow/core/geom')
local EngineSync = require('scripts/Flow/core/engine_sync')
local SensorExt = require('scripts/Flow/core/optional/sensor_ext')

local WallJumpState = BaseState.new("WallJump", {
    overrides = "movement", teleports = true, anim = "oneshot",
})

-- Contact: the wall within reach of the body, at waist and chest height. The
-- reach is from the COLLISION box (Body.collisionHalfWidth, about 29), not
-- the drawn one (about 20): a body touching a wall at an angle touches it with
-- a corner of the box, and was refused as "no wall" (v0.88).
local CONTACT_FRACS = { 0.45, 0.75 }
local CONTACT_MARGIN = 26          -- beyond the body's half-width
-- The stand-off: the collision box this far off the face while braced.
local STANDOFF = 11
local STANDOFF_FRACS = { 0.2, 0.45, 0.75, 0.95 }   -- heights checked for the face and the room behind
local PAD_HALF, PAD_DROP = 5, 0.5  -- the pad's half-height; its top this far under the held feet
local WALL_MAX_NZ = 0.35           -- |normal.z| above this is a slope, not a wall
local FACING_DOT = -0.55           -- forward . normal: facing into the wall
-- No HeightMap: terrain slopes read as walls (the parked WallJump's lesson).
local WALL_RAY_OPTS = {
    ignore = mwSelf,
    collisionType = nearby.COLLISION_TYPE.World + nearby.COLLISION_TYPE.Door,
}
local RAY_OPTS = { ignore = mwSelf }

-- The ledge above: past a hang's reach (its band ceiling) and within about
-- one more body height. A featureless wall has no lip and is refused, or
-- repeated presses would climb it.
local LIP_ABOVE_REACH = 1.0        -- body heights above the hang ceiling
local LIP_DEPTH = 14               -- into the top, past the wall face
local LIP_MIN_UP_NZ = 0.7
local LIP_HEADROOM = 70            -- clear space above the lip

-- The camera must look up: about 8 degrees or more.
local LOOK_UP_SLOPE = 0.14

-- Above the head, room for the jump.
local HEADROOM = 110

-- Timing. pwwalljump1 is 0.333 s. In the engine the feet are reported down
-- a frame or two after the brace lets go (a teleported actor is never on the
-- ground), and the jump leaves the pad a frame or two after the press.
local BRACE_LIMIT = 0.45           -- the most the controls are ever held
local BRACE_HOLD = 0.10            -- the body held still on the pad: kills the
                                   -- rise or fall the press came in with
local PRESS_FALLBACK = 0.12        -- after the hold: press even if the engine
                                   -- has not reported the feet down yet
local LIFT_RISE = 6                -- feet this far above the pad: in the air
local COOLDOWN = 0.6

-- A brief Acrobatics boost for the second jump: the engine's jump height
-- rises with Acrobatics. Removed shortly after lift-off.
local ACROBATICS_BONUS = 60
local BOOST_AFTER_LIFT = 0.30

-- Once per jump: spent on launch, re-armed by the next confirmed landing
-- (EngineSync.data.landings). Re-arming on Airborne:enter would allow an
-- unlimited climb, since WallJump exits back into Airborne.
local spentAtLanding = nil
local lastLaunch = -math.huge

local timeInState = 0
local phase = nil                  -- "contact" | "settle" | "press" | "lifted"
local settleTime = 0
local padTop = nil
local boostLeft = 0
local boosted = false
WallJumpState.lastStandoff = nil   -- { moved, face } for the debug HUD and tests

local function setBoost(on)
    if on == boosted then return end
    Owned.skill('acrobatics', on and ACROBATICS_BONUS or -ACROBATICS_BONUS)
    boosted = on
end


-- The camera looks up. Sign-free: the view vector at the screen centre.
local function lookingUp()
    local v = camera.viewportToWorldVector(util.vector2(0.5, 0.5))
    local run = math.sqrt(v.x * v.x + v.y * v.y)
    if run < 1e-3 then return v.z > 0 end
    return v.z / run > LOOK_UP_SLOPE
end

-- The wall in front: hit position and normal, or nil.
local function wallContact()
    local pos = mwSelf.position
    local fwd = Geom.forward(mwSelf)
    local reach = Body.collisionHalfWidth() + CONTACT_MARGIN
    for _, f in ipairs(CONTACT_FRACS) do
        local from = pos + util.vector3(0, 0, Body.frac(f))
        local res = nearby.castRay(from, from + fwd * reach, WALL_RAY_OPTS)
        if res.hit and math.abs(res.hitNormal.z) < WALL_MAX_NZ and fwd:dot(res.hitNormal) < FACING_DOT then
            return res.hitPos, res.hitNormal
        end
    end
    return nil
end

-- A lip above a hang's reach and within LIP_ABOVE_REACH body heights of it.
local function lipAbove(wallPos, normal)
    local pos = mwSelf.position
    local into = Geom.flat(-normal) or Geom.forward(mwSelf)
    local spot = wallPos + into * LIP_DEPTH
    local low = pos.z + SensorExt.grabMaxHeight()
    local high = low + Body.frac(LIP_ABOVE_REACH)
    local res = nearby.castRay(util.vector3(spot.x, spot.y, high), util.vector3(spot.x, spot.y, low), RAY_OPTS)
    if not (res.hit and res.hitNormal.z > LIP_MIN_UP_NZ) then return nil end
    local lip = res.hitPos
    local above = lip + util.vector3(0, 0, Geom.SURFACE_LIFT)
    if nearby.castRay(above, above + util.vector3(0, 0, LIP_HEADROOM), RAY_OPTS).hit then return nil end
    return lip
end

local function headroom()
    local head = mwSelf.position + util.vector3(0, 0, Body.height())
    return not nearby.castRay(head, head + util.vector3(0, 0, HEADROOM), RAY_OPTS).hit
end

-- Why the last attempt was refused (debug HUD, tests).
WallJumpState.lastRefusal = ""
local function refuse(why)
    WallJumpState.lastRefusal = why
    return nil
end

-- Where to hold the body: its collision box STANDOFF off the nearest part of
-- the wall at any of the body's heights, moved straight out along the wall's
-- normal and no further back than the room behind allows. The facing is left
-- alone: turning the body would turn a first-person view with it. Returns the
-- position and how far it moved.
local function braceSpot(normal)
    local pos = mwSelf.position
    local out = Geom.flat(normal)
    if not out then return pos, 0 end
    local into = -out
    local half = Body.collisionHalfWidth()
    local want = half + STANDOFF
    -- the nearest face along the normal, over the body's height
    local face = math.huge
    for _, f in ipairs(STANDOFF_FRACS) do
        local from = pos + util.vector3(0, 0, Body.frac(f))
        local res = nearby.castRay(from, from + into * (want + 40), WALL_RAY_OPTS)
        if res.hit then face = math.min(face, (res.hitPos - from):dot(into)) end
    end
    if face == math.huge then return pos, 0 end
    local need = want - face
    if need > 0 then
        -- the room behind: never back into something else
        for _, f in ipairs(STANDOFF_FRACS) do
            local from = pos + util.vector3(0, 0, Body.frac(f))
            local res = nearby.castRay(from, from + out * (need + half), WALL_RAY_OPTS)
            if res.hit then need = math.min(need, (res.hitPos - from):dot(out) - half) end
        end
    end
    need = math.max(0, need)
    return pos + out * need, need
end

function WallJumpState:canEnter(payload, from)
    if from ~= "Airborne" then return refuse("not airborne") end
    local landings = EngineSync.data.landings
    if spentAtLanding ~= nil and spentAtLanding == landings then return refuse("spent this jump") end
    if core.getSimulationTime() - lastLaunch < COOLDOWN then return refuse("cooldown") end
    local wallPos, normal = wallContact()
    if not wallPos then return refuse("no wall at the body") end
    if not lookingUp() then return refuse("not looking up") end
    local lip = lipAbove(wallPos, normal)
    if not lip then return refuse("no ledge above a hang's reach") end
    if not headroom() then return refuse("no headroom") end
    WallJumpState.lastRefusal = ""
    return { normal = normal, lip = lip }
end

-- A botched wall jump still jumps (a failed check never blocks a move), but
-- without the boost and without reaching for the ledge: the kick slips, and
-- Airborne lands it as a stumble.
WallJumpState.lastOk = true

function WallJumpState:enter(plan)
    WallJumpState.lastOk = SkillCheck.attempt("WallJump")
    spentAtLanding = EngineSync.data.landings
    lastLaunch = core.getSimulationTime()
    timeInState = 0
    phase = "contact"
    settleTime = 0
    padTop = nil
    WallJumpState.lastLip = plan.lip
    Anim.setVariant("brace")
    setBoost(WallJumpState.lastOk)
    boostLeft = 0
    -- The body held still for a moment at the stand-off spot (the brace
    -- teleports it there each frame, which also kills the rise or fall the
    -- press came in with), and the pad placed under THAT spot, PAD_DROP below
    -- the feet.
    local spot, moved = braceSpot(plan.normal)
    WallJumpState.lastStandoff = { moved = moved }
    core.sendGlobalEvent('FLOW_Brace_Start', { actor = mwSelf, duration = BRACE_HOLD,
        position = spot })
    core.sendGlobalEvent('FLOW_Pad_Spawn', { actor = mwSelf,
        position = spot - util.vector3(0, 0, PAD_HALF + PAD_DROP) })
end

local function liftOff()
    phase = "lifted"
    boostLeft = BOOST_AFTER_LIFT
    core.sendGlobalEvent('FLOW_Pad_Remove', { actor = mwSelf })
end

function WallJumpState:exit()
    -- Spent again on the way out: the feet on the pad can count as a landing
    -- (EngineSync confirms one after a moment on the ground), which would
    -- re-arm the jump it was standing on.
    spentAtLanding = EngineSync.data.landings
    mwSelf.controls.jump = false
    core.sendGlobalEvent('FLOW_Move_Cancel', { actor = mwSelf })
    core.sendGlobalEvent('FLOW_Pad_Remove', { actor = mwSelf })
    if phase ~= "lifted" then
        setBoost(false)
    else
        -- the boost outlives the state by a moment, into the rise
        WallJumpState.boostTimer = boostLeft
    end
    phase = nil
end

-- Called by main.lua every frame: ends the post-lift boost on time, in
-- whatever state the player is by then.
function WallJumpState.tick(dt)
    if WallJumpState.boostTimer then
        WallJumpState.boostTimer = WallJumpState.boostTimer - dt
        if WallJumpState.boostTimer <= 0 then
            WallJumpState.boostTimer = nil
            setBoost(false)
        end
    end
end

function WallJumpState:update(dt, syncData, inputData)
    timeInState = timeInState + dt
    -- nothing carries the body toward the wall while it stands on the pad
    mwSelf.controls.movement = 0
    mwSelf.controls.sideMovement = 0

    if phase == "contact" then
        -- Jump held up the whole time, so the press below is a fresh one
        mwSelf.controls.jump = false
        if timeInState >= BRACE_HOLD then
            -- still: let go of the hold, so the feet settle on the pad and the
            -- jump is free to rise
            core.sendGlobalEvent('FLOW_Move_Cancel', { actor = mwSelf })
            padTop = mwSelf.position.z
            phase = "settle"
        end
    elseif phase == "settle" then
        mwSelf.controls.jump = false
        settleTime = settleTime + dt
        if syncData.isGrounded or settleTime >= PRESS_FALLBACK then phase = "press" end
    end
    if phase == "press" then
        mwSelf.controls.jump = true
        local rose = padTop and mwSelf.position.z - padTop > LIFT_RISE
        if not syncData.isGrounded and (rose or (syncData.verticalVelocity or 0) > 50) then
            mwSelf.controls.jump = false
            liftOff()
            return "Airborne"
        end
    end

    if timeInState >= BRACE_LIMIT then
        -- no lift-off in time: give the controls back and fall as before
        return "Airborne"
    end
    return nil
end

function WallJumpState.reset()
    spentAtLanding, lastLaunch = nil, -math.huge
    WallJumpState.boostTimer = nil
    boosted = false
end

return WallJumpState
