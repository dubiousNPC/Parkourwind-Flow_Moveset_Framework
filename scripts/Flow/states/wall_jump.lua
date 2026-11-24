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

-- Contact: the wall within reach of the body, at waist and chest height.
local CONTACT_FRACS = { 0.45, 0.75 }
local CONTACT_MARGIN = 26          -- beyond the body's half-width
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
    local reach = Body.halfWidth() + CONTACT_MARGIN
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
    -- The body held still for a moment (the brace teleports it to one spot
    -- each frame, which zeroes the rise or fall the press came in with) and
    -- the pad placed just under the feet at that same spot. Both take the
    -- actor's position in the same global frame, Brace first.
    core.sendGlobalEvent('FLOW_Brace_Start', { actor = mwSelf, duration = BRACE_HOLD })
    core.sendGlobalEvent('FLOW_Pad_Spawn', { actor = mwSelf, under = true })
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
