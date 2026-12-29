---@omw-context player
-- Ladder climb. Detects ladder statics by recordId.
--
-- Two ways to climb (2026-12-22 prototype):
--
-- ROOT (the default): the Rope Arrow / Hookshot mechanic. The
--   engine moves the player: Levitate on (the state's suspend trait, brought
--   down to the magnitude whose flying speed is CLIMB_SPEED), the actor
--   pitched to face up the ladder's own tilt, movement written each frame,
--   and the full-body root-motion clip (first person: xrootCLIMB.kf,
--   dbsladderup / dbsladderdwn; third person: xParkourwind2CLIMBroot.kf,
--   pwladderup / pwladderdwn, 2026-12-28) at playback CLIMB_SPEED / its root
--   speed (Anim.LADDER_ROOT). With "player
--   movement ignores animation" off the clip's root motion carries the
--   player; on, the controls do at the matched flying speed. Same speed both
--   ways. Up = move forward; down = move BACK, still facing up the ladder:
--   the engine turns a back command's root motion only if the clip itself
--   travels backward (-Y), which is what keeps the body on the ladder's line
--   on a slanted ladder.
--
--   The camera stays the player's (first or third person, mouse look free):
--   the actor's forced pitch and yaw are taken back out of the view with the
--   camera's extra pitch / yaw, so the view is where the player looks. In
--   first person, each time movement starts the view first turns along it
--   (up or down the ladder) over TURN_TIME, and the climb begins after.
--   Going down, the first-person view eases into a peer to the left and down
--   (extra yaw and roll; setting "Camera Tilt").
--
-- TWEEN (beast races, or the clips missing): the backend move
--   (FLOW_Climb_Start / _Cancel), as before.
--
-- Jump lets go (free fall); Jump with left or right held jumps off to that
-- side (WallBoost's arc). Sneak lets go too.
local core = require('openmw.core')
local mwSelf = require('openmw.self')
local types = require('openmw.types')
local util = require('openmw.util')
local camera = require('openmw.camera')
local animation = require('openmw.animation')
local Settings = require('scripts/Flow/settings')
local ViewSplit = require('scripts/Flow/core/view_split')
local StateManager = require('scripts/Flow/core/state_manager')
local Log = require('scripts/Flow/core/log')
local nearby = require('openmw.nearby')
local BaseState = require('scripts/Flow/states/base_state')
local Anim = require('scripts/Flow/playerAnim')
local Body = require('scripts/Flow/core/body')
local Geom = require('scripts/Flow/core/geom')
local Owned = require('scripts/Flow/core/owned')
local AirborneState = require('scripts/Flow/states/airborne')

local LadderState = BaseState.new("Ladder", {
    overrides = "all", suspend = true, anim = "loop",
})

local CLIMB_SPEED = 110.0      -- units/sec, up or down
local DETECT_REACH = 95.0      -- how far ahead to look for a ladder
local DETECT_HEIGHT = 70.0     -- cast from roughly chest height
local WALL_OFFSET = 28.0       -- how far to sit off the ladder face
local TOP_CLEARANCE = 40.0     -- headroom needed before stepping off the top
local EXIT_PUSH = 45.0         -- how far forward to place the player on exit
local GRIP_REACH = WALL_OFFSET + 30.0   -- re-probe reach while on the ladder
local HEAD_MARGIN = 12.0       -- crown clearance kept while climbing
local PROBE_INTERVAL = 0.1     -- entry probe rate while walking forward
local KNEE_HEIGHT = 25.0       -- the entry ray ends this high at full reach (leaning ladders)

-- root mode
local ROOT_UP, ROOT_DOWN = 35.4, 37.1   -- clip root travel, units/s at playback 1
local CHECK_INTERVAL = 0.1     -- s between the root mode's probes (not per frame)
local FOOT_REACH = 10.0        -- ground this close below the feet ends a descent
local SUSPEND_LEVITATE = 200   -- the suspend trait's magnitude (state_manager)
local SIDE_JUMP_OUT = 0.5      -- side jump direction: this much away from the ladder
-- the side jump: a short hop off, not a wall boost (its apex 160, 450 u/s out)
local SIDE_JUMP_APEX = 40.0    -- units above the hands
local SIDE_JUMP_SPEED = 130.0  -- u/s along the ground: about 70 units out in the arc
-- the view (root mode)
local TURN_TIME = 0.3          -- s: first person, the view turns along the climb before it starts
local LOOK_DOWN_MAX = math.rad(70)   -- the descent's look down, at most
local PEER_YAW = math.rad(20)  -- going down: the peer to the left ...
local PEER_ROLL = math.rad(10) -- ... with the head tilted that way
local VIEW_YAW_MAX = math.rad(120)   -- mouse look either side of the ladder

local LADDER_IDS = {
    "ladder",
    "_lad_",
}

local RAY_OPTS = {
    ignore = mwSelf,
    collisionType = nearby.COLLISION_TYPE.World + nearby.COLLISION_TYPE.Door,
}
local UP = util.vector3(0, 0, 1)

local function looksLikeLadder(obj)
    if not obj then return false end
    local id = obj.recordId
    if type(id) ~= "string" then return false end
    id = string.lower(id)
    for i = 1, #LADDER_IDS do
        if string.find(id, LADDER_IDS[i], 1, true) then return true end
    end
    return false
end

-- The ladder's up-tangent from a hit normal: up with the normal's share taken
-- out. Vanilla's three ladders have planar collision faces (90, 60, 45 deg),
-- so one normal is enough (ladder_tilt_survey: normal and two-hit agree).
local function tangentFrom(normal)
    local t = UP - normal * normal.z
    if t:length() < 0.2 then return UP end
    t = t:normalize()
    if t.z < 0.2 then return UP end            -- a near-flat "ladder" is not climbed by tilt
    return t
end
LadderState.tangentFrom = tangentFrom

local nextProbe = 0
local noEnterUntil = -1        -- after a let-go: no re-grab while still in reach
local RELEASE_WINDOW = 0.8     -- s
local LETGO_CLEAR = 45.0       -- past the ladder's foot, for the body's width
local LETGO_MAX_STEP = 300.0   -- the furthest a let-go steps out
function LadderState:canEnter()
    local now = core.getRealTime()
    if now < nextProbe or now < noEnterUntil then return nil end
    nextProbe = now + PROBE_INTERVAL
    local origin = mwSelf.position + util.vector3(0, 0, DETECT_HEIGHT)
    local reach = DETECT_REACH * math.max(1.0, Settings.reachScale())
    local fwd = Geom.forward(mwSelf)
    local res
    if Settings.ladderRootMotion() then
        -- one ray, chest height down to knee height at full reach: it finds a
        -- vertical ladder like the chest ray does, and a leaning one whose face
        -- is out of the chest's reach but close at the knees (the root climb
        -- takes either). One ray a probe, not a chest ray then a knee ray.
        res = nearby.castRay(origin, origin + fwd * reach + util.vector3(0, 0, KNEE_HEIGHT - DETECT_HEIGHT), RAY_OPTS)
    else
        res = nearby.castRay(origin, origin + fwd * reach, RAY_OPTS)
    end
    if not (res.hit and looksLikeLadder(res.hitObject)) then return nil end
    local flat = Geom.flat(res.hitNormal)
    if not flat then return nil end
    return { pos = res.hitPos, flat = flat, normal = res.hitNormal, height = res.hitPos.z - mwSelf.position.z,
        obj = res.hitObject }
end

local flat = nil      -- unit XY normal out of the ladder face
local climbDir = 0    -- what the backend is currently doing
local lastInput = 0
local mode = "tween"
local tangent = UP
local pitchTarget = -math.pi / 2
local faceYaw = 0
local levDelta = 0    -- owned Levitate on top of the suspend trait's
local turn = nil      -- first person: { from, to, fromYaw, t } while the view turns
local heading = 0     -- first person: the direction the view last turned along
local peer = 0        -- 0..1: the descent's peer to the left
local checkAcc = 0
local blocked = false -- root mode: the last probe said stop (no room / no ladder)
local entryJumpHeld = false
local settleLeft = 0  -- root mode: s still waiting for the entry snap to land
local entryZ = 0
local SETTLE_TIME = 0.25      -- the snap is a global event: a frame or two late
local ladderTop = nil         -- z of the ladder object's box top (root mode)
local ladderBottom = nil
local entryNormal = nil
local MAX_LADDER_BOX = 2000   -- a taller box is a building with a ladder in it: rays only
local TOP_REACH = 25.0        -- the top is reached when the crown gets this close to it
                              -- (a loft over the top stops the head just under its edge)
local lastCheckZ = nil
local TOP_MIN_CLIMB = 30.0    -- no top exit before climbing this far

local function setClimb(dir)
    if dir == climbDir then return end
    climbDir = dir
    if dir == 0 then
        core.sendGlobalEvent('FLOW_Climb_Cancel', { actor = mwSelf })
    else
        core.sendGlobalEvent('FLOW_Climb_Start', { actor = mwSelf, speed = CLIMB_SPEED * dir })
    end
end

-- Root mode: true once a descent was seen to rise (dbsladderdwn's root
-- travels forward, and the engine carries a forward clip forward whatever the
-- command): the descent then plays on the upper body over the engine's legs.
local descentUpper = false

local function setClipFor(dir)
    if mode == "root" then
        if dir < 0 and descentUpper then
            -- the same group full-body would stay: setPose does not cancel it
            animation.cancel(mwSelf, "dbsladderdwn")
            animation.cancel(mwSelf, "pwladderdwn")
            Anim.setPose("LadderUpper", "down", true)
        else Anim.setPose("Ladder", dir > 0 and "rup" or (dir < 0 and "rdown" or "ridle"), true) end
        return
    end
    if dir > 0 then Anim.setVariant("up")
    elseif dir < 0 then Anim.setVariant("down")
    else Anim.setVariant("idle") end
    Anim.replay()
end

-- A slanted ladder's face is further away the higher you look: lean is the
-- horizontal step per unit of height (0 vertical, 0.58 at 60, 1 at 45 deg).
local function leanOf(t)
    return math.sqrt(t.x * t.x + t.y * t.y) / math.max(0.2, t.z)
end

local function ladderAhead(pos, offset)
    local origin = pos + util.vector3(0, 0, DETECT_HEIGHT) + (offset or util.vector3(0, 0, 0))
    local reach = GRIP_REACH
    if mode == "root" then reach = GRIP_REACH + DETECT_HEIGHT * leanOf(tangent) end
    local res = nearby.castRay(origin, origin - flat * reach, RAY_OPTS)
    if res.hit and looksLikeLadder(res.hitObject) then return res end
    return nil
end

local function isBeast()
    local rec = types.NPC.record(mwSelf)
    local race = rec and types.NPC.races.records[rec.race]
    return race and race.isBeast or false
end

-- Root mode needs a human skeleton (the kna clips carry their
-- travel on the pelvis) and the clips.
local function rootFits()
    if not Settings.ladderRootMotion() then return false end
    if isBeast() then return false end
    -- first person's dbsladder* (xrootCLIMB.kf) or third person's pwladder*
    -- (xParkourwind2CLIMBroot.kf, 2026-12-28): the skeleton in use has one set
    local function has(a, b) return animation.hasGroup(mwSelf, a) or animation.hasGroup(mwSelf, b) end
    return has("dbsladderup", "pwladderup") and has("dbsladderdwn", "pwladderdwn")
        and has("dbsladderidle", "pwladderidle")
end

-- The Levitate magnitude whose flying speed is `speed` (Npc::getMaxSpeed):
--   fMinFlySpeed + 0.01 (Speed + Levitate) (fMaxFlySpeed - fMinFlySpeed),
--   times (1 - fEncumberedMoveEffect x normalised encumbrance).
local function levitateFor(speed)
    local fmin = core.getGMST('fMinFlySpeed') or 5
    local fmax = core.getGMST('fMaxFlySpeed') or 50
    local encEffect = core.getGMST('fEncumberedMoveEffect') or 0.3
    local cap = types.Actor.getCapacity(mwSelf)
    local enc = cap > 0 and types.Actor.getEncumbrance(mwSelf) / cap or 0
    local factor = math.max(0.1, 1 - encEffect * enc)
    local spd = types.Actor.stats.attributes.speed(mwSelf).modified
    local mag = ((speed / factor - fmin) / math.max(1, fmax - fmin)) * 100 - spd
    return math.max(1, math.floor(mag + 0.5))
end

local function wrap(a)
    while a > math.pi do a = a - 2 * math.pi end
    while a < -math.pi do a = a + 2 * math.pi end
    return a
end

local function firstPerson() return camera.getMode() == camera.MODE.FirstPerson end

local function smooth(x) return x * x * (3 - 2 * x) end

-- The pitch that looks along the climb: up the ladder, or down it.
local function lookAlong(dir)
    if dir > 0 then return pitchTarget end
    return math.min(LOOK_DOWN_MAX, -pitchTarget)
end

local moveDir = 0     -- root mode: the movement update() decided, written in frame()

-- Per update: the first-person turn along the climb and the descent's peer
-- (both move the view, not the body). The mouse and the camera are frame()'s.
local function updateView(dt, dir)
    if turn then
        turn.t = turn.t + dt
        local k = smooth(math.min(1, turn.t / TURN_TIME))
        ViewSplit.set(turn.from + (turn.to - turn.from) * k, turn.fromYaw * (1 - k))
        if turn.t >= TURN_TIME then turn = nil end
    end
    -- first person only, like core/cam_tilt.lua: in third person the camera
    -- is not the head, and the yaw swings the orbit into the ladder's rails
    local want = (dir < 0 and firstPerson() and Settings.cameraTilt()) and 1 or 0
    if peer < want then peer = math.min(want, peer + dt / TURN_TIME)
    elseif peer > want then peer = math.max(want, peer - dt / TURN_TIME) end
end
LadderState.view = function()
    local look, yawOff = ViewSplit.get()
    return look, yawOff, peer, turn ~= nil
end

local function enterRoot(plan)
    tangent = tangentFrom(plan.normal or util.vector3(flat.x, flat.y, 0))
    pitchTarget = -math.asin(math.min(1, tangent.z))
    levDelta = levitateFor(CLIMB_SPEED) - SUSPEND_LEVITATE
    Owned.effect(core.magic.EFFECT_TYPE.Levitate, levDelta)
    -- the view starts where the player was looking
    ViewSplit.begin(mwSelf.rotation:getPitch(),
        util.clamp(wrap(mwSelf.rotation:getYaw() - faceYaw), -VIEW_YAW_MAX, VIEW_YAW_MAX))
    turn, heading, peer, moveDir = nil, 0, 0, 0
    checkAcc = 0
    blocked = false
    settleLeft = SETTLE_TIME
    entryZ = mwSelf.position.z
    lastCheckZ = nil
    ladderTop, ladderBottom = nil, nil
    if plan.obj and plan.obj.getBoundingBox then
        local box = plan.obj:getBoundingBox()
        if box and box.halfSize.z * 2 < MAX_LADDER_BOX then
            ladderTop = box.center.z + box.halfSize.z
            ladderBottom = box.center.z - box.halfSize.z
        end
    end
    entryNormal = plan.normal
    Log.printf("[FLOW:Ladder] root climb: tilt %.1f deg, Levitate %d, normal (%.2f %.2f %.2f)",
        math.deg(math.asin(math.min(1, tangent.z))), SUSPEND_LEVITATE + levDelta,
        (plan.normal or flat).x, (plan.normal or flat).y, (plan.normal or util.vector3(0, 0, 0)).z)
end

local function exitRoot()
    if levDelta ~= 0 then Owned.effect(core.magic.EFFECT_TYPE.Levitate, -levDelta) end
    levDelta = 0
    local c = mwSelf.controls
    c.movement, c.sideMovement = 0, 0
    -- the actor takes over the view: it ends up looking where the player was
    -- (one write, in the next frame hook: after the built-ins)
    local look, yawOff = ViewSplit.finish()
    StateManager.onNextFrame(function()
        mwSelf.controls.pitchChange = (look or 0) - mwSelf.rotation:getPitch()
        mwSelf.controls.yawChange = yawOff or 0
    end)
    turn, peer, moveDir = nil, 0, 0
end

local ENTRY_TIME = 0.15   -- s onto the ladder's line

function LadderState:enter(plan)
    flat = plan.flat
    climbDir = 0
    lastInput = 0
    mode = rootFits() and "root" or "tween"
    entryJumpHeld = true            -- a jump held from the walk in is not a let-go
    faceYaw = math.atan2(flat.x, flat.y) + math.pi
    if mode == "root" then Anim.setVariant("ridle") else Anim.setVariant("idle") end
    local at = plan.pos
    if mode == "root" then
        -- the gap is kept at the feet: on a slanted ladder the face is closer
        -- there than at the chest, where the entry ray hit it
        tangent = tangentFrom(plan.normal or util.vector3(flat.x, flat.y, 0))
        at = plan.pos - tangent * ((plan.height or DETECT_HEIGHT) / math.max(0.2, tangent.z))
    end
    -- 2026-12-28: onto the ladder's line over ENTRY_TIME (a backend glide, no
    -- gravity), not in one 50-unit snap; the facing is set at once.
    local target = util.vector3(at.x, at.y, mwSelf.position.z) + flat * WALL_OFFSET
    core.sendGlobalEvent('FLOW_SnapTo', {
        actor = mwSelf,
        position = mwSelf.position,
        rotation = util.transform.rotateZ(faceYaw),
        debug = Log.on(),
    })
    core.sendGlobalEvent('FLOW_Glide_Start', {
        actor = mwSelf,
        velocity = (target - mwSelf.position) / ENTRY_TIME,
        gravity = 0,
        maxDuration = ENTRY_TIME,
    })
    if mode == "root" then enterRoot(plan) end
end

function LadderState:exit()
    setClimb(0)
    if mode == "root" then exitRoot() end
    flat = nil
end

-- Jump: let go, or with left/right held, jump off to that side.
local function letGo(inputData)
    noEnterUntil = core.getRealTime() + RELEASE_WINDOW
    AirborneState.suppressGrabs(RELEASE_WINDOW)
    local side = inputData.moveVector.x
    Log.printf("[FLOW:Ladder] Jump: %s", math.abs(side) > 0.3 and "jump off to the side" or "let go")
    -- a leaning ladder slopes toward the body below the feet: its foot is
    -- (height above it x lean) closer. Step out that far and a body's width
    -- more, so the let-go is a fall to the floor and not a landing on its rungs.
    local lean = mode == "root" and leanOf(tangent) or 0
    if lean > 0.2 and math.abs(side) <= 0.3 then
        local above = ladderBottom and math.max(0, mwSelf.position.z - ladderBottom) or Body.height()
        local out = math.min(LETGO_MAX_STEP, above * lean + LETGO_CLEAR)
        core.sendGlobalEvent('FLOW_SnapTo', {
            actor = mwSelf,
            position = mwSelf.position + flat * out,
            rotation = util.transform.rotateZ(faceYaw),
            debug = Log.on(),
        })
    end
    if math.abs(side) > 0.3 then
        local s = side > 0 and 1 or -1
        local right = util.vector3(-flat.y, flat.x, 0)   -- the player's right, facing the ladder
        local dirv = (right * s + flat * SIDE_JUMP_OUT):normalize()
        return "WallBoost", { normal = dirv, dir = s, apex = SIDE_JUMP_APEX, speed = SIDE_JUMP_SPEED }
    end
    return "Airborne"
end

local function updateTween(dt, syncData, inputData, input)
    if input ~= lastInput then
        lastInput = input
        setClipFor(input)
    end
    local pos = mwSelf.position
    local dir = input
    if dir > 0 then
        local headOrigin = pos + util.vector3(0, 0, DETECT_HEIGHT + TOP_CLEARANCE)
        if not nearby.castRay(headOrigin, headOrigin - flat * EXIT_PUSH, RAY_OPTS).hit then
            core.sendGlobalEvent('FLOW_SnapTo', {
                actor = mwSelf,
                position = pos + util.vector3(0, 0, TOP_CLEARANCE) - flat * EXIT_PUSH,
                rotation = mwSelf.rotation,
                debug = Log.on(),
            })
            return "Idle"
        end
        local crown = pos + util.vector3(0, 0, Body.height())
        if not ladderAhead(pos)
           or nearby.castRay(crown, crown + util.vector3(0, 0, HEAD_MARGIN + CLIMB_SPEED * dt), RAY_OPTS).hit then
            dir = 0
        end
    elseif dir < 0 then
        if syncData.isGrounded then return "Idle" end
        if not ladderAhead(pos) then return "Airborne" end
    end
    setClimb(dir)
end

-- Root mode: per frame only the controls, the pitch and the view; the rays
-- run every CHECK_INTERVAL.
local function updateRoot(dt, syncData, inputData, input)
    updateView(dt, input)
    if settleLeft > 0 then
        -- wait for the snap onto the ladder before moving or probing
        settleLeft = settleLeft - dt
        moveDir = 0
        return nil
    end
    checkAcc = checkAcc + dt
    if checkAcc >= CHECK_INTERVAL then
        checkAcc = 0
        local pos = mwSelf.position
        blocked = false
        -- whatever carried it there, never past the ladder's top: let go
        if ladderTop and pos.z > ladderTop + 20 then
            Log.print("[FLOW:Ladder] above the ladder's top: let go")
            noEnterUntil = core.getRealTime() + RELEASE_WINDOW
            return "Airborne"
        end
        local here = ladderAhead(pos)
        if here then
            -- follow the ladder's tilt (re-read each probe; vanilla faces are planar)
            local t = tangentFrom(here.hitNormal)
            -- a ray that clipped a rung's top or side is not the face: keep
            -- only readings within 20 deg of the entry's
            local n = here.hitNormal
            local same = not entryNormal or (n.x * entryNormal.x + n.y * entryNormal.y + n.z * entryNormal.z) > 0.94
            if same and t.z ~= tangent.z then
                Log.printf("[FLOW:Ladder] tilt %.1f -> %.1f deg", math.deg(math.asin(math.min(1, tangent.z))),
                    math.deg(math.asin(math.min(1, t.z))))
                tangent = t
                pitchTarget = -math.asin(math.min(1, t.z))
            end
        end
        if input > 0 then
            -- the ladder 40 further along its own line: gone -> look for a
            -- floor over the top edge and step onto it; none -> carry on
            -- while the ladder is still in front of the chest
            local along = tangent * (TOP_CLEARANCE / math.max(0.2, tangent.z))
            -- the top: from the ladder's own box when it has one (rays can pass
            -- between rungs), else the ladder 40 further along is gone
            local atTop
            if ladderTop then atTop = pos.z + Body.height() + TOP_REACH >= ladderTop
            else atTop = pos.z > entryZ + TOP_MIN_CLIMB and not ladderAhead(pos, along) end
            if atTop then
                local spot = pos + along - flat * (EXIT_PUSH + WALL_OFFSET + DETECT_HEIGHT * leanOf(tangent))
                local h = Body.height()
                local f = nearby.castRay(spot + util.vector3(0, 0, h), spot - util.vector3(0, 0, h), RAY_OPTS)
                -- over the ladder's own top (its rails stand over the loft):
                -- step further out until clear of it, or the feet land inside it
                for _ = 1, 3 do
                    if not (f.hit and looksLikeLadder(f.hitObject)) then break end
                    spot = spot - flat * 30
                    f = nearby.castRay(spot + util.vector3(0, 0, h), spot - util.vector3(0, 0, h), RAY_OPTS)
                end
                if f.hit and not looksLikeLadder(f.hitObject) and f.hitPos.z > pos.z - 10 then
                    local feet = util.vector3(spot.x, spot.y, f.hitPos.z + 2)
                    if not nearby.castRay(feet + util.vector3(0, 0, Geom.SURFACE_LIFT or 5), feet + util.vector3(0, 0, h), RAY_OPTS).hit then
                        Log.printf("[FLOW:Ladder] the top at z %.0f: stepping off onto z %.0f", pos.z, feet.z)
                        -- the snap lands a frame late: no re-grab of the ladder
                        -- still in front meanwhile (its snap would land after)
                        noEnterUntil = core.getRealTime() + RELEASE_WINDOW
                        core.sendGlobalEvent('FLOW_SnapTo', {
                            actor = mwSelf,
                            position = feet,
                            rotation = util.transform.rotateZ(faceYaw),
                            debug = Log.on(),
                        })
                        return "Idle"
                    end
                end
                if ladderTop then
                    if pos.z + Body.height() * 0.5 >= ladderTop then blocked = true end
                elseif not here then blocked = true end
                if blocked then Log.printf("[FLOW:Ladder] at the top (z %.0f), no floor to step onto: holding", pos.z) end
            end
            local crown = pos + util.vector3(0, 0, Body.height())
            local roof = nearby.castRay(crown, crown + tangent * (HEAD_MARGIN + CLIMB_SPEED * CHECK_INTERVAL), RAY_OPTS)
            if roof.hit then
                blocked = true
                Log.printf("[FLOW:Ladder] no room overhead at z %.0f (%s)", pos.z,
                    roof.hitObject and roof.hitObject.recordId or "terrain")
            end
        elseif input < 0 then
            if not descentUpper and lastCheckZ and lastInput < 0 and pos.z > lastCheckZ + 3 then
                descentUpper = true
                Log.print("[FLOW:Ladder] going down rose: dbsladderdwn's root travels forward (it needs to travel "
                    .. "backward); the descent plays on the upper body over the engine's legs from now on")
                lastInput = 99   -- re-pick the clip below
            end
            local feet = pos + util.vector3(0, 0, 2)
            if nearby.castRay(feet, feet - util.vector3(0, 0, FOOT_REACH), RAY_OPTS).hit then
                Log.print("[FLOW:Ladder] the bottom: Idle")
                noEnterUntil = core.getRealTime() + RELEASE_WINDOW
                return "Idle"
            end
            -- with the ladder's box known, a ray through a rung gap is not the
            -- end; below the box's foot (a ladder ending mid-air) it is
            local lost = ladderBottom and (pos.z < ladderBottom - 20) or (not ladderBottom and not here)
            if lost then
                Log.print("[FLOW:Ladder] no ladder in front going down: let go")
                return "Airborne"
            end
        end
        Anim.setPlaybackSpeed(input > 0 and CLIMB_SPEED / ROOT_UP or (input < 0 and CLIMB_SPEED / ROOT_DOWN or 1))
        lastCheckZ = pos.z
    end

    local dir = blocked and 0 or input
    -- first person: each time movement starts, the view turns along it first
    if firstPerson() then
        if dir ~= 0 and dir ~= heading then
            local look, yawOff = ViewSplit.get()
            turn = { from = look, to = lookAlong(dir), fromYaw = yawOff, t = 0 }
            Log.printf("[FLOW:Ladder] first person: the view turns %s before the climb", dir > 0 and "up" or "down")
        end
        heading = dir
        if turn then dir = 0 end
    else
        turn, heading = nil, 0
    end
    if dir ~= lastInput then
        lastInput = dir
        setClipFor(dir)
    end
    moveDir = dir
end

-- Root mode, per frame after the built-ins (StateManager.frame): the mouse
-- into the look, the body held on the ladder's tilt and facing, the movement
-- update() chose, and the view (core/view_split.lua). The body's yaw is the
-- ladder's (the entry snap); never read back: pitched straight up,
-- rotation:getYaw() is gimbal-locked.
function LadderState:frame(dt)
    if mode ~= "root" or dt <= 0 or core.isWorldPaused() then return end
    ViewSplit.read()
    local c = mwSelf.controls
    c.pitchChange = pitchTarget - mwSelf.rotation:getPitch()
    c.yawChange = 0
    c.sideMovement = 0
    c.run = false
    c.jump = false
    c.movement = moveDir
    local k = smooth(peer)
    -- + extra roll leans the view left (core/cam_tilt.lua)
    ViewSplit.show(pitchTarget, -k * PEER_YAW, k * PEER_ROLL)
end

function LadderState:update(dt, syncData, inputData)
    if inputData.crouch then
        noEnterUntil = core.getRealTime() + RELEASE_WINDOW
        AirborneState.suppressGrabs(RELEASE_WINDOW)
        return "Airborne"
    end
    if inputData.jump then
        if not entryJumpHeld then return letGo(inputData) end
    else
        entryJumpHeld = false
    end
    local input = 0
    if inputData.moveVector.y > 0.1 then input = 1
    elseif inputData.moveVector.y < -0.1 then input = -1 end
    if mode == "root" then return updateRoot(dt, syncData, inputData, input) end
    return updateTween(dt, syncData, inputData, input)
end

function LadderState.mode() return mode, tangent, pitchTarget end

return LadderState
