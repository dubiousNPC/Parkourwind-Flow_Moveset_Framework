---@omw-context player
-- Climb. Free climbing on any steep surface, in any direction.
--
-- The player is held with Levitate and flown along the wall: the state turns
-- the actor (its pitch points up or down the wall) and sets the movement
-- controls, and a spring keeps the collision hull at its exact distance from
-- the wall plane. Real physics and collision; nothing teleports. The camera
-- stays the player's (first or third person, mouse look free): the body's
-- pitch and yaw are taken back out of the view (core/view_split.lua).
-- Carried over from the standalone BOTW Climbing mod.
--
-- update() decides: it feels the wall, picks a velocity, requests transitions.
-- frame() only writes the controls, after the built-in scripts (see
-- StateManager.frame).
--
-- Ways out:
--   a top that can be stood on, moving up  -> a short hang with the hands on
--                                             the edge (an inner phase, the
--                                             hang's pose), then Mantle; where
--                                             Mantle refuses (a thin wall, a
--                                             rock, a pitched roof, a ledge
--                                             with the wall close behind it)
--                                             the climb flies over itself, on
--                                             a mantle clip, then Idle
--     with "Climb Over Ledges" off         -> LedgeHang, where Mantle can
--                                             follow from it
--   a top nothing can take (no room on it) -> none: the climb stops under it
--   moving down onto ground                -> Idle
--   the climb key, Sneak, Jump (setting)   -> Airborne
--   no fatigue left (the grip is lost)     -> Airborne, and no hold again
--                                             until some of it is back
--   the wall ends with nothing to take     -> Airborne
--   dead, held, over capacity, no Levitate -> Airborne
local BaseState = require('scripts/Flow/states/base_state')
local core = require('openmw.core')
local camera = require('openmw.camera')
local input = require('openmw.input')
local mwSelf = require('openmw.self')
local types = require('openmw.types')
local util = require('openmw.util')
local I = require('openmw.interfaces')
local Settings = require('scripts/Flow/settings')
local Log = require('scripts/Flow/core/log')
local Anim = require('scripts/Flow/playerAnim')
local Geom = require('scripts/Flow/core/geom')
local Body = require('scripts/Flow/core/body')
local Hull = require('scripts/Flow/core/hull')
local Sense = require('scripts/Flow/core/climb_sense')
local Drive = require('scripts/Flow/core/climb_drive')
local LipFind = require('scripts/Flow/core/lip_find')
local C = require('scripts/Flow/core/climb_const')
local InputManager = require('scripts/Flow/core/input')
local StateManager = require('scripts/Flow/core/state_manager')
local SkillCheck = require('scripts/Flow/core/skill_check')
local MantleState = require('scripts/Flow/states/mantle')
local Sfx = require('scripts/Flow/core/sfx')
local ViewSplit = require('scripts/Flow/core/view_split')
local Bar = require('scripts/Flow/core/climb_bar')

local v3 = util.vector3
local Actor = types.Actor

-- The Levitate the climb needs: enough fly speed for the climb speed, given
-- the Speed attribute, the load and any Levitate from elsewhere.
-- With the first-person tilt cap on, the climb is the vertical share of a
-- forward push at the cap's tilt: more fly speed for the same climb speed.
local function levitate(heldNow)
    local cfg = Settings.climb()
    local speed = Hull.computeEffectiveClimbSpeed(mwSelf, cfg)
    if cfg.fpTiltCap then speed = speed / math.sin(cfg.fpTiltCap) end
    return Hull.computeNeededLevitate(mwSelf, heldNow, speed)
end

local ClimbState = BaseState.new("Climb", {
    overrides = "all", suspend = levitate, anim = "loop",
})

local AXIS_DEADZONE = 0.08
local LIP_POLL = 0.1         -- s between looks at the top while moving up
local CLIP_RETRY = 0.1       -- s between tries while the clip is not on the model
local STALL_TIME = 0.45      -- s of no travel before the full-body clips give way
local FAN_STILL_INTERVAL = 0.1   -- s between looks at the wall while hanging still

local lastFan, lastFanAt, lastFanPos = nil, -math.huge, nil

local wallPos, wallNormal = nil, nil
local corner = nil           -- rounding an outer corner: { plan, step, timer, sign }
-- The top of the wall, taken: { phase = "hang" | "rise" | "cross", timer,
-- plan (the climb's own way over, or nil), lip (FLOW's, when Mantle said it
-- could climb it) }
local top = nil
-- The wall ends over the chest and nothing can take the top: no further up.
-- Going on lost the wall a little higher, and the player fell its height.
local upBlocked = false
-- The lip of the hang this climb was resumed from. It is not hung from again
-- on the way up: the player chose the wall over that hang.
local heldLip = nil
local HELD_LIP_RANGE = 80.0
-- Something sticks out over the head, in the hull's way (Sense.probeOverhead):
-- the hull stands clear of it, from when the feeler first finds it (at height
-- `zFrom`) until the feet are over where it last reached that far (`zTo`).
-- { dir (flat, out of the wall), reach and floor (along dir: its furthest,
-- and where the feelers stop), at (the last touch), zFrom, zTo }. nil otherwise.
local bump = nil
local bumpOut = 0            -- how much further off the wall it holds the hull now
local stallUp = 0            -- s of Up flown and the hull not rising
local cmd = nil              -- what frame() flies: { v, yaw, yawOnly, fly }
local lastPos = nil
local noLev = 0
local failed = false
local nextLipPoll = 0
local narrowQuiet = 0        -- s until a ledge that is not stood on is logged again
local clipKey, clipSpeed, clipRetry = nil, 1, 0
-- "Full body" clips have no root motion: with the engine's default "player
-- movement ignores animation = false" they stop all travel. Found out by
-- watching, since Lua cannot read that setting; then hybrid for the session.
local fullBodyLatched, stallTimer = false, 0

-- The grip. Fatigue goes while the climb moves and does not come back on a
-- wall. At none left the grip is lost, and no hold is taken again before
-- `exhaustedUntil` has passed and some of the bar is back.
local lastFatigue = nil
local moving = false
local exhaustedUntil = nil
local letGoAt = -math.huge   -- Jump does not take hold again at once

local function fatigueStat() return Actor.stats.dynamic.fatigue(mwSelf) end
-- once an update: the bar and the grip both ask
local drainAt, drainMemo = nil, 0
local function drainRate(cfg)
    local now = core.getSimulationTime()
    if drainAt ~= now then drainAt, drainMemo = now, SkillCheck.drainRate(cfg.fatigueDrain) end
    return drainMemo
end

local function exhausted()
    if not exhaustedUntil then return false end
    if drainRate(Settings.climb()) <= 0
       or (core.getSimulationTime() >= exhaustedUntil
           and SkillCheck.fatigueRatio() >= C.EXHAUST_MIN_RATIO) then
        exhaustedUntil = nil
        return false
    end
    return true
end

-- Once an update on the wall. False when the grip is lost.
local function grip(dt, cfg)
    local rate = drainRate(cfg)
    if rate <= 0 then
        lastFatigue = nil
        return true
    end
    local stat = fatigueStat()
    local now = stat.current
    if lastFatigue then
        -- resting gives nothing back on a wall; what a potion or a spell
        -- restores (more than resting can) still comes through
        local gain = now - lastFatigue
        if gain > 0 then now = lastFatigue + math.max(0, gain - C.REST_RATE_MAX * dt) end
        if moving then now = math.max(0, now - rate * dt) end
        if now ~= stat.current then stat.current = now end
    end
    lastFatigue = now
    if now <= C.EXHAUST_AT then
        exhaustedUntil = core.getSimulationTime() + cfg.exhaustedCooldown
        return false
    end
    return true
end

-- The actor's pitch pointed along the wall. The body takes over the view the
-- player had (the split's look, clamped near level; a climb that was not
-- split: the camera's own pitch). The yaw too when leaving into the air or
-- onto the ground; a Mantle or a hang keeps facing its wall. One write, in the
-- next frame hook: after the built-ins.
local function levelPitch(nextName)
    local look, yawOff = ViewSplit.finish()
    local target = Drive.clamp(look or camera.getPitch() or 0, -C.DETACH_PITCH_CLAMP, C.DETACH_PITCH_CLAMP)
    local turn = (nextName == "Airborne" or nextName == "Idle" or nextName == nil) and yawOff or 0
    StateManager.onNextFrame(function()
        mwSelf.controls.pitchChange = target - mwSelf.rotation:getPitch()
        mwSelf.controls.yawChange = turn or 0
    end)
end

local function overCapacity()
    local cap = Actor.getCapacity(mwSelf) or 100
    return cap > 0 and (Actor.getEncumbrance(mwSelf) or 0) > cap
end

-- payload (all optional): { reach, yaw, heldLip, jumpGrab, resume, view }.
-- The wall is looked for along the CAMERA's yaw, where the player looks,
-- unless the caller knows where it is (LedgeHang: `yaw` into its
-- wall, and its lip; a climb resumed from a save: `resume`, the wall's `yaw`
-- and the `view` to go back to). `jumpGrab`: asked for by Jump, not the key.
function ClimbState:canEnter(payload)
    if Actor.isDead(mwSelf) or not Actor.canMove(mwSelf) then return nil end
    if overCapacity() then return nil end   -- an over-encumbered actor cannot fly
    local byJump = payload and payload.jumpGrab
    if byJump and (not Settings.climb().jumpGrab
                   or core.getSimulationTime() - letGoAt < C.REGRAB_COOLDOWN) then
        return nil
    end
    local yaw = (payload and payload.yaw) or camera.getYaw()
    if type(yaw) ~= "number" or yaw ~= yaw then return nil end
    local cfg = Settings.climb()
    local _, he = Hull.getEffectiveBounds(mwSelf)
    local reach = (payload and payload.reach) or C.MOUNT_REACH
    Hull.forgetBounds()
    _, he = Hull.getEffectiveBounds(mwSelf)
    local hitPos, hitNormal = Sense.probeInitialWall(mwSelf, he, yaw, reach, cfg.minWallNz)
    if not hitPos then return nil end
    -- A wall is there. Too tired for it: the key gets the deny sound, a jump
    -- nothing (it is still a jump). A climb that was saved is not asked.
    if not (payload and payload.resume) then
        local tired = exhausted()
        if not tired and drainRate(cfg) > 0 and fatigueStat().current <= C.GRAB_MIN_FATIGUE then
            tired = true
            exhaustedUntil = core.getSimulationTime() + math.min(0.5, cfg.exhaustedCooldown)
        end
        if tired then
            if not byJump then Sfx.deny() end
            return nil
        end
    end
    -- FLOW measures the body once, from the drawn model, the first time it is
    -- asked. Ask now, standing or falling: the first question in a session
    -- must not come mid-climb, with the arms over the head.
    Body.height()
    return { wallPos = hitPos, wallNormal = hitNormal, heldLip = payload and payload.heldLip,
             view = payload and payload.view }
end

function ClimbState:enter(plan)
    wallPos, wallNormal = plan.wallPos, plan.wallNormal
    heldLip = plan.heldLip
    corner = nil
    top = nil
    lastFan = nil
    bump, bumpOut, stallUp = nil, 0, 0
    upBlocked = false
    cmd = nil
    lastPos = mwSelf.position
    noLev = 0
    failed = false
    nextLipPoll = 0
    narrowQuiet = 0
    clipKey, clipSpeed, clipRetry = nil, 1, 0
    stallTimer = 0
    lastFatigue = nil
    moving = false
    -- a climb resumed from a save: the engine's camera starts again in first
    -- person on a load, whatever the player had
    if plan.view ~= nil and plan.view ~= camera.getMode()
       and (plan.view == camera.MODE.FirstPerson or plan.view == camera.MODE.ThirdPerson) then
        camera.setMode(plan.view, true)
    end
    -- the view stays where the player looks; the body turns to the wall under it
    ViewSplit.begin(mwSelf.rotation:getPitch(), 0)
    Drive.reset()
    -- the hang pose first; onStateChange plays it right after this
    Anim.climb.speed = 1
    Anim.climb.profile = Settings.climb().animProfile
    Anim.setVariant("idle")
end

function ClimbState:exit(nextName)
    Drive.hold()
    levelPitch(nextName)
    letGoAt = core.getSimulationTime()
    lastFatigue = nil
    wallPos, wallNormal, corner, top, bump, cmd = nil, nil, nil, nil, nil, nil
    bumpOut = 0
end

-- Raw axes rather than the FSM's -1/0/1 intents: a stick climbs slowly.
local function axes()
    if I.UI.getMode() ~= nil then return 0, 0 end
    local up = input.getRangeActionValue('MoveForward') - input.getRangeActionValue('MoveBackward')
    local right = input.getRangeActionValue('MoveRight') - input.getRangeActionValue('MoveLeft')
    if math.abs(up) < AXIS_DEADZONE then up = 0 end
    if math.abs(right) < AXIS_DEADZONE then right = 0 end
    return up, right
end

local function dirKey(inUp, inRight)
    if inUp == 0 and inRight == 0 then return "idle" end
    if math.abs(inUp) >= math.abs(inRight) then return inUp > 0 and "up" or "down" end
    return inRight > 0 and "right" or "left"
end

-- The clip for the direction held, at a speed that follows the climb speed.
-- Taking hold from first person, the first play finds no clip, or plays into
-- nothing: the model is still the first-person one, which has no climb clips,
-- and the third-person model appears a frame or two later. So while no clip
-- of the climb's is really playing, ask again.
local function setClip(dt, cfg, dir, speedMult)
    local profile = cfg.animProfile
    if profile == "anim_fullbody" and fullBodyLatched then profile = "anim_hybrid" end
    if profile == "anim_none" then
        if clipKey ~= "none" then clipKey = "none"; Anim.clearPose() end
        return
    end
    local speed = 1.0
    if dir ~= "idle" then speed = Drive.clamp(1.15 * speedMult, 0.70, 1.75) end

    local key = dir .. "|" .. profile
    local _, owner = Anim.current()
    local missing = owner ~= "Climb" or not Anim.playing()
    if missing then
        clipRetry = clipRetry - dt
        if clipRetry > 0 and key == clipKey then return end
        clipRetry = CLIP_RETRY
        Anim.forgetGroupAvailability()
    end
    if key ~= clipKey or missing then
        local sameClip = clipKey ~= nil and clipKey:match("^[^|]*") == dir
        clipKey, clipSpeed = key, speed
        Anim.climb.speed, Anim.climb.profile = speed, profile
        Anim.climb.velocity = speedMult * C.ANIM_REF_SPEED
        Anim.setVariant(dir)
        -- the same clip under another profile: its priorities change, replay it
        Anim.replay(sameClip or missing)
    elseif speed ~= clipSpeed then
        clipSpeed = speed
        Anim.climb.velocity = speedMult * C.ANIM_REF_SPEED
        local root = Anim.CLIMB_ROOT[Anim.current() or ""]
        Anim.setPlaybackSpeed(root and math.max(0.4, math.min(2.5, Anim.climb.velocity / root)) or speed)
    end
end

local function watchStall(dt, cfg, actualSpeed)
    if cfg.animProfile ~= "anim_fullbody" or fullBodyLatched then stallTimer = 0; return end
    if Drive.lastCmdSpeed > 50.0 and actualSpeed < 10.0 then
        stallTimer = stallTimer + dt
        if stallTimer >= STALL_TIME then
            fullBodyLatched, stallTimer = true, 0
            Log.print("[FLOW][climb] the full-body clips stopped the climb ('player movement "
                .. "ignores animation' is off): hybrid clips for this session")
        end
    else
        stallTimer = 0
    end
end

-- One clip in place of another. Anim.setPose alone lays a pose OVER what
-- plays (it is for the slope lean); the clip before has to be stopped here.
local function pose(name, variant, looping)
    Anim.clearPose()
    Anim.setPose(name, variant, looping)
end

-- What the climb decides at a top, for the debug log. A line is not
-- repeated while it stays the same (the top is looked at 10 times a second).
local lastTrace = nil
local function trace(fmt, ...)
    if not Log.on() then return end
    local line = "[FLOW][climb] " .. string.format(fmt, ...)
    if line == lastTrace then return end
    lastTrace = line
    Log.print(line)
end

-- The top of the wall, while the player moves up. Returns a state and its
-- payload when one should take over, or sets `top` when the climb takes the
-- top itself (stepTop).
--
-- Two looks at it. The climb's own (Sense.probeLedgeTopOut): a surface to
-- stand on just past the edge, with room to rise, to cross and to stand; it
-- is at home on thin walls, rocks and pitched roofs, and on a ledge the body
-- does not fit on whole (a walkway with the wall close behind it), where it
-- stands with part of the hull over the edge. And FLOW's (the hang's
-- lip probe, then Mantle's whole destination check), which wants a level top
-- some 55 units deep. Either one is enough to take the top; a top neither
-- accepts is not hung from, because the hang's only way up is Mantle (that
-- was a dead end at first: every hang reached from a climb was one Jump
-- could not leave upward). This is FLOW's own rule for a jump: on the way
-- up, a lip that cannot be climbed is left alone (states/ledge_hang.lua).
local function topOut(dt, cfg, pos, fan, shape, he)
    -- at the last frame on the wall (no fan) always look; else at LIP_POLL
    nextLipPoll = nextLipPoll - dt
    if fan and nextLipPoll > 0 then return nil end
    nextLipPoll = LIP_POLL

    local into = Geom.flat(-wallNormal)
    if not into then return nil end
    -- the wall is ending over the chest: FLOW's ground sensor may look as
    -- well (a top lower than the hands' band; it costs a navmesh query)
    local wallEnds = (not fan) or not fan.rayHits.up

    local plan, narrowWhy = Sense.probeLedgeTopOut(mwSelf, he, shape, wallPos, wallNormal)
    if narrowWhy then
        narrowQuiet = narrowQuiet - LIP_POLL
        if narrowQuiet <= 0 then
            narrowQuiet = 2.0
            trace("%s: not stood on", narrowWhy)
        end
    end
    local lip, lipNormal, handHold = LipFind.find(pos, into, wallEnds)
    local topZ = (plan and plan.ledgePos.z) or (lip and lip.z)
    -- taken when the hands reach the edge (or lower than that already)
    local atHand = topZ ~= nil and (topZ - pos.z <= C.HAND_REACH + C.HAND_SLACK or not fan)

    if atHand then
        -- FLOW's Mantle is asked now only where the answer decides something
        local mantleOk = nil
        local function canMantle()
            if mantleOk == nil then
                mantleOk = lip ~= nil and Settings.stateEnabled("Mantle") and SkillCheck.affordable("Mantle")
                    and MantleState.climbableFrom(lip, pos)
            end
            return mantleOk
        end
        if handHold and not cfg.climbOver and Settings.stateEnabled("LedgeHang")
           and not (heldLip and (lip - heldLip):length() < HELD_LIP_RANGE) and canMantle() then
            trace("top %.0f over the feet: LedgeHang (Climb Over Ledges is off)", topZ - pos.z)
            return "LedgeHang", { lip = lip, normal = Geom.flat(lipNormal or wallNormal) or -into }
        end
        if plan or canMantle() then
            top = { phase = "hang", timer = 0, plan = plan, lip = lip }
            pose("ClimbHang", nil, true)
            trace("top %.0f over the feet: hanging on it (own way over: %s, FLOW lip: %s)",
                topZ - pos.z, plan and "yes" or "no", lip and (handHold and "hand hold" or "low top") or "none")
            local narrow = plan and plan.narrow
            if narrow then
                trace("  a narrow ledge %.0f deep, %s: the hull's centre goes %.0f %s its edge", narrow.depth,
                    narrow.wall and string.format("a wall %.0f behind its edge", narrow.wall) or "nothing behind it",
                    math.abs(narrow.at), narrow.at >= 0 and "past" or "outside")
            end
            return nil
        end
        trace("top %.0f over the feet: nothing takes it (own way over: no, Mantle: %s)",
            topZ - pos.z, lip and tostring(MantleState.probeReason() or "refused") or "no lip for it")
    end

    upBlocked = false
    if wallEnds and fan then
        -- nothing takes the top. A gap with the wall there again above it is
        -- climbed past; the wall's end is not climbed off.
        upBlocked = not Sense.probeWallAbove(mwSelf, he, wallNormal, cfg.minWallNz, C.GAP_PROBE_RISE)
    end
    return nil
end

local function tangentMove(inUp, inRight)
    local wallRight, wallUp = Sense.wallFrame(wallNormal)
    local moveDir = wallUp * inUp + wallRight * inRight
    local len = moveDir:length()
    if len > 1.0 then
        moveDir = moveDir / len
        len = 1.0
    end
    return moveDir, len
end

-- The edge of a roof, a band of trim, a sill: whatever sticks out over the
-- head. The hull's flat top stops dead under it, so the hull is stood clear
-- of it and goes up past it there, still held by Levitate, then back in once
-- the feet are over it. Returns how far the hull's centre is short of clear,
-- along bump.dir (negative: further out than it needs), or nil for no such
-- thing.
--
-- Found two ways. Ahead of the head, by one feeler, when it has an underside.
-- And by the head having stopped under it (`stalled`): then whatever is over
-- the hull's top is it.
local function standOut(pos, he, shape, goingUp, stalled)
    if bump then
        local along = v3(0, 0, 1):cross(bump.dir)
        if pos.z > bump.zTo + C.BUMP_PASS_MARGIN
           or pos.z + he.z * 2.0 + C.BUMP_LEAD < bump.zFrom - C.BUMP_DROP_MARGIN
           or math.abs((pos - bump.at):dot(along)) > C.BUMP_SIDE_RANGE then
            bump = nil
        end
    end
    if goingUp then
        local dir = bump and bump.dir or Sense.safeNorm(v3(wallNormal.x, wallNormal.y, 0))
        if dir and (bump or dir:dot(wallNormal) >= 0.3) then
            local sure = bump ~= nil or stalled
            local f = Sense.probeOverhead(mwSelf, he, shape, dir, bump and bump.floor, sure, not sure)
            if f and not bump then
                bump = { dir = dir, reach = f.reach, floor = f.floor, at = f.at, zFrom = f.z, zTo = f.z }
                trace("%s %.0f out over the hull's top: going out round it",
                    stalled and "stopped under something" or "something sticks", f.reach - f.floor)
            elseif f and f.reach - bump.floor <= C.BUMP_MAX_OUT then
                if f.reach > bump.reach - C.BUMP_NEAR then bump.zTo = math.max(bump.zTo, f.z) end
                bump.reach = math.max(bump.reach, f.reach)
                bump.at = f.at
            elseif stalled and not bump then
                trace("stopped on the way up, and nothing over the hull's top to go round")
            end
        end
    end
    if not bump then return nil end
    local clearAt = bump.reach + Hull.computeStandoff(shape, he, bump.dir, mwSelf.rotation:getYaw())
    return clearAt - (pos + v3(0, 0, he.z)):dot(bump.dir)
end

local function stepWall(dt, cfg, shape, he, nativeFly, rose)
    local inUp, inRight = axes()
    local pos = mwSelf.position
    local climbSpeed = Hull.computeEffectiveClimbSpeed(mwSelf, cfg)

    -- down onto ground that can be walked on
    if inUp < -0.15 and Sense.probeFloorExit(mwSelf) then return "Idle" end

    -- Hanging still, nothing pressed: the wall has not moved, look at it a
    -- few times a second, not every update.
    local fan
    local now = core.getSimulationTime()
    if inUp == 0 and inRight == 0 and lastFan and now - lastFanAt < FAN_STILL_INTERVAL
       and (pos - lastFanPos):length() < 1.0 then
        fan = lastFan
    else
        fan = Sense.sampleWallFan(mwSelf, he, wallNormal, cfg.minWallNz)
        lastFan, lastFanAt, lastFanPos = fan, now, pos
    end

    if inUp > 0.20 then
        local next, payload = topOut(dt, cfg, pos, fan, shape, he)
        if next then return next, payload end
        if top then return nil end
    else
        -- look at once when Up is pressed again: tapping it must not gain a
        -- little height each time, past the block
        upBlocked = false
        nextLipPoll = 0
    end
    if not fan then return "Airborne" end
    if upBlocked then
        if fan.rayHits.up then upBlocked = false else inUp = math.min(inUp, 0) end
    end

    -- the wall under the hands, its normal smoothed over time
    local alpha = 1.0 - math.exp(-C.NORMAL_SMOOTH_RATE * dt)
    wallNormal = Sense.safeNorm(wallNormal * (1.0 - alpha) + fan.normal * alpha) or fan.normal
    wallPos = fan.pos
    local wallFacingYaw = math.atan2(-wallNormal.x, -wallNormal.y)

    -- moving sideways past an outer corner: go round it
    if cfg.autoCornerWrap and math.abs(inRight) > 0.25 then
        local sign = inRight > 0 and 1 or -1
        local leadingMissed = (sign > 0 and not fan.rayHits.right) or (sign < 0 and not fan.rayHits.left)
        if leadingMissed then
            local plan = Sense.probeConvexCorner(mwSelf, he, shape, sign, wallPos, wallNormal, cfg.minWallNz)
            if plan then
                corner = { plan = plan, step = 1, timer = 0, sign = sign }
                bump, bumpOut, stallUp = nil, 0, 0
                return nil
            end
        end
    end

    -- the hull's distance from the wall plane, and how far it should be
    local hullCenter = pos + v3(0, 0, he.z)
    local actualDist = (hullCenter - wallPos):dot(wallNormal)
    local err = actualDist - Hull.computeStandoff(shape, he, wallNormal, mwSelf.rotation:getYaw())

    -- Up held and flown, and the hull not rising: its top is under something
    if inUp > 0.20 and Drive.lastCmdZ > C.BUMP_STALL_CMD and rose < Drive.lastCmdZ * C.BUMP_STALL_RATIO then
        stallUp = stallUp + dt
    else
        stallUp = 0
    end
    -- What sticks out over the head: the hull stands at the further out of
    -- the two, the wall's distance and clear of that. `short`: how far it is
    -- from clear, along bump.dir.
    local short = standOut(pos, he, shape, inUp > 0.20, stallUp >= C.BUMP_STALL_TIME)
    local held = false
    bumpOut = 0
    if short then
        local lean = math.max(0.3, bump.dir:dot(wallNormal))
        local errClear = -short / lean
        if errClear < err then
            held, bumpOut, err = true, err - errClear, errClear
        end
    end
    -- still under it: the way up waits for the way out
    local clipUp = inUp
    if held and inUp > 0 and short > C.BUMP_SLOW_FROM then
        inUp = inUp * Drive.clamp((C.BUMP_STOP_AT - short) / (C.BUMP_STOP_AT - C.BUMP_SLOW_FROM), 0, 1)
    end

    local moveDir, moveLen = tangentMove(inUp, inRight)
    moving = moveLen > 0.1 or clipUp ~= inUp

    -- what the move runs into: an inner corner to turn onto, or something
    -- (a ceiling, too steep an overhang) to slide along
    if moveLen > 0.1 then
        local obs = Sense.probeConcaveObstacle(mwSelf, he, moveDir, wallNormal, cfg.minWallNz)
        if obs and obs.kind == 'concave' then
            local pivot = 1.0 - math.exp(-7.0 * dt)
            wallNormal = Sense.safeNorm(wallNormal * (1.0 - pivot) + obs.normal * pivot) or wallNormal
            moveDir = tangentMove(inUp, inRight)
            wallFacingYaw = math.atan2(-wallNormal.x, -wallNormal.y)
        elseif obs and obs.kind == 'blocked' then
            local into = moveDir:dot(obs.normal)
            if into < 0 then moveDir = moveDir - obs.normal * into end
        end
    end

    local vTangent = moveDir * climbSpeed

    -- the stand-off spring: the hull's centre at its exact distance from the
    -- wall plane, whatever the hull's shape and the wall's angle (quicker
    -- when it moves out from under something)
    local vPull = v3(0, 0, 0)
    if held and short > 0 then
        vPull = bump.dir * math.min(short * C.BUMP_GAIN, C.BUMP_MAX_SPEED)
    elseif math.abs(err) > C.STANDOFF_DEADBAND then
        vPull = -wallNormal * Drive.clamp(err * C.SPRING_GAIN, -C.SPRING_MAX_SPEED, C.SPRING_MAX_SPEED)
    end

    setClip(dt, cfg, dirKey(clipUp, inRight), climbSpeed / C.ANIM_REF_SPEED)

    local vCmd = vTangent + vPull
    local targetYaw = wallFacingYaw
    if cfg.steerYawOnly and math.sqrt(vCmd.x * vCmd.x + vCmd.y * vCmd.y) > 5.0 then
        targetYaw = math.atan2(vCmd.x, vCmd.y)
    end
    cmd = { v = vCmd, yaw = targetYaw, yawOnly = cfg.steerYawOnly, fly = nativeFly }
    return nil
end

-- Round an outer corner: out past the edge, then in against the new face.
local function stepCorner(dt, cfg, he, nativeFly)
    local plan = corner.plan
    corner.timer = corner.timer + dt
    moving = true
    if corner.timer > C.CORNER_WRAP_TIMEOUT then
        wallPos, wallNormal = plan.newPos, plan.newNormal
        lastFan = nil
        corner = nil
        return nil
    end

    setClip(dt, cfg, corner.sign > 0 and "right" or "left", C.CORNER_WRAP_SPEED / C.ANIM_REF_SPEED)
    local newYaw = math.atan2(-plan.newNormal.x, -plan.newNormal.y)

    if corner.step == 1 then
        local v, dist = Drive.toward(plan.apexFeet, C.CORNER_WRAP_SPEED)
        cmd = { v = v, yaw = newYaw, yawOnly = false, fly = nativeFly }
        if dist < 12.0 then corner.step = 2 end
    else
        local v, dist = Drive.toward(plan.settleFeet, C.CORNER_WRAP_SPEED)
        cmd = { v = v, yaw = newYaw, yawOnly = false, fly = nativeFly }
        local check = Sense.sampleWallFan(mwSelf, he, plan.newNormal, cfg.minWallNz)
        if dist < 10.0 or (dist < 22.0 and check and check.hits >= 2) then
            wallPos = (check and check.pos) or plan.newPos
            wallNormal = (check and check.normal) or plan.newNormal
            corner = nil
        end
    end
    return nil
end

-- The top, taken: the hang on the edge, then over it.
--   hang   still, in the hang's pose, for C.HANG_TIME. Then FLOW's Mantle is
--          asked for the rest (its own move, sound, fatigue and checks). If
--          it refuses and the climb has its own way over:
--   rise   up past the edge, flying, on a mantle clip
--   cross  in onto the top. Then the wall is let go of: Idle.
-- The two pull-up parts' lengths at playback 1 (xParkourwind2CLIMBING1root.kf).
local VAULT_RISE_CLIP, VAULT_CROSS_CLIP = 0.667, 0.833

local function stepTop(dt, cfg, nativeFly)
    top.timer = top.timer + dt
    local yaw = math.atan2(-wallNormal.x, -wallNormal.y)
    local pos = mwSelf.position
    local plan = top.plan

    if top.phase == "hang" then
        cmd = { v = v3(0, 0, 0), yaw = yaw, yawOnly = false, fly = nativeFly }
        if top.timer < C.HANG_TIME then return nil end

        local ledge = top.lip or plan.ledgePos
        -- 2026-12-28: with the climb's own way over and the two-part pull-up
        -- (pwclimbvault1 / 2), the climb flies over itself: no teleporting
        -- Mantle. FLOW's Mantle stays for a top the climb has no way over.
        local ownVault = plan ~= nil and Anim.groupExists("pwclimbvault1") and Anim.groupExists("pwclimbvault2")
        if not ownVault and StateManager.setState("Mantle", { ledge = ledge, vouched = true }) then
            trace("over the top: FLOW's Mantle")
            return nil   -- the state has changed: nothing more here
        end
        if not plan then
            -- Mantle said yes a moment ago and no now, and there is no other
            -- way over: back on the wall
            trace("over the top: Mantle refused after all, back on the wall")
            top = nil
            clipKey = nil
            pose("Climb", "idle", true)
            return nil
        end
        -- (Mantle has just logged why it refused, when the debug log is on)
        trace("over the top: the climb's own way")
        -- the clip once over the whole way, as Rope Arrow's does
        local way = math.max(0, plan.riseFeet.z - pos.z) + (plan.standFeet - plan.riseFeet):length()
        top.limit = math.max(C.TOPOUT_TIMEOUT, way / C.TOPOUT_SPEED * 1.5 + 0.5)
        Anim.climb.profile = (cfg.animProfile == "anim_fullbody" and not fullBodyLatched)
            and "anim_fullbody" or "anim_hybrid"
        if ownVault then
            -- each part fitted to its own stretch of the way
            local rise = math.max(1, plan.riseFeet.z - pos.z)
            top.crossWay = math.max(1, (plan.standFeet - plan.riseFeet):length())
            Anim.climb.finishRate = Drive.clamp(VAULT_RISE_CLIP * C.TOPOUT_SPEED / rise, 0.3, 2.0)
            pose("ClimbVault", "rise", false)
            top.vault = true
        else
            Anim.climb.finishRate = Drive.clamp(C.MANTLE_CLIP_TIME * C.TOPOUT_SPEED / math.max(1, way), 0.2, 1.0)
            pose("ClimbMantle", nil, false)
        end
        top.phase, top.timer = "rise", 0
        return nil
    end

    if top.timer > (top.limit or C.TOPOUT_TIMEOUT) then return "Airborne" end

    if top.phase == "rise" then
        local v, dist = Drive.toward(plan.riseFeet, C.TOPOUT_SPEED)
        cmd = { v = v, yaw = yaw, yawOnly = false, fly = nativeFly }
        if pos.z >= plan.riseFeet.z - 6.0 or dist < 10.0 then
            top.phase = "cross"
            if top.vault then
                Anim.climb.finishRate = Drive.clamp(VAULT_CROSS_CLIP * C.TOPOUT_SPEED / top.crossWay, 0.3, 2.0)
                pose("ClimbVault", "cross", false)
            end
        end
    else
        local v, dist = Drive.toward(plan.standFeet, C.TOPOUT_SPEED)
        cmd = { v = v, yaw = yaw, yawOnly = false, fly = nativeFly }
        local dx, dy = plan.standFeet.x - pos.x, plan.standFeet.y - pos.y
        if plan.narrow then
            -- all the way: the footing was reckoned for this spot, less
            -- C.NARROW_ARRIVAL, and the floor probe (at the hull's centre)
            -- may have nothing under it there
            if dx * dx + dy * dy < (C.NARROW_ARRIVAL - 1.0) ^ 2 then
                trace("on the narrow ledge, %.1f short of the spot", math.sqrt(dx * dx + dy * dy))
                return "Idle"
            end
            return nil
        end
        local floorPos = Sense.probeFloorExit(mwSelf)
        if dx * dx + dy * dy < 144.0 or dist < 12.0
           or (floorPos and floorPos.z >= plan.ledgePos.z - 12.0) then
            return "Idle"
        end
    end
    return nil
end

local function step(dt, inputData)
    if failed then return "Airborne" end
    if Actor.isDead(mwSelf) or not Actor.canMove(mwSelf) then return "Airborne" end

    local cfg = Settings.climb()
    local byJump = inputData.jumpPressed and cfg.jumpDetaches
    if inputData.crouch or inputData.climbPressed or byJump then
        if byJump then
            -- the press let go of the wall: it is not a jump, and the fall
            -- that follows does not reach for ledges on its account
            InputManager.latchJump()
            InputManager.lastJumpPress = -math.huge
        end
        return "Airborne"
    end

    -- travel since the last update
    local pos = mwSelf.position
    local dp = pos - lastPos
    lastPos = pos
    -- falling while not asked to go down: Levitate does nothing in this cell
    if dp.z / dt < C.NO_LEV_VZ_THRESH and Drive.lastCmdZ >= -10.0 then
        noLev = noLev + 1
        if noLev >= C.NO_LEV_FRAMES then return "Airborne" end
    else
        noLev = 0
    end
    local actualSpeed = dp:length() / dt
    local rose = dp.z / dt
    watchStall(dt, cfg, actualSpeed)
    Drive.observe(actualSpeed)

    local shape, he = Hull.getEffectiveBounds(mwSelf)
    local eff = Actor.activeEffects(mwSelf):getEffect(core.magic.EFFECT_TYPE.Levitate)
    local nativeFly = Hull.computeNativeFlySpeed(mwSelf, (eff and eff.magnitude) or 0)
    if nativeFly <= 1.0 then return "Airborne" end   -- over capacity now

    moving = false
    -- A top that is taken is finished, however little fatigue is left: the
    -- hang is still, and going over is one move (FLOW's Mantle has its own
    -- cost). Elsewhere the wall takes its fatigue, and the grip with the last.
    if top then return stepTop(dt, cfg, nativeFly) end
    local next, payload
    if corner then
        next, payload = stepCorner(dt, cfg, he, nativeFly)
    else
        next, payload = stepWall(dt, cfg, shape, he, nativeFly, rose)
    end
    if next == nil and not grip(dt, cfg) then
        Log.print("[FLOW][climb] no fatigue left: the grip is lost")
        return "Airborne"
    end
    return next, payload
end

function ClimbState:update(dt, syncData, inputData)
    if dt <= 0 then return nil end
    -- the up pair (pwclimb1r, pwclimb1l) plays one clip after the other
    Anim.tickChain()
    return step(dt, inputData)
end

-- The mouse into the look first (ViewSplit.read: the engine hands it back in
-- the controls Drive is about to write), then the body's controls, then the
-- view for the body as it will be this frame.
function ClimbState:frame(dt)
    if dt <= 0 or core.isWorldPaused() then return end
    ViewSplit.read()
    if not cmd or I.UI.getMode() ~= nil then
        Drive.hold()
    else
        local cap = Settings.climb().fpTiltCap
        if cap and camera.getMode() ~= camera.MODE.FirstPerson then cap = nil end
        Drive.apply(cmd.v, cmd.yaw, cmd.yawOnly, cmd.fly, dt, cap, wallNormal)
    end
    ViewSplit.show(mwSelf.rotation:getPitch() + (mwSelf.controls.pitchChange or 0))
end

-- Every update, climbing or not (main.lua): the fatigue bar, while on a wall
-- and while too exhausted to take hold of one.
function ClimbState.tick(dt)
    local climbing = StateManager.getActiveStateName() == "Climb"
    if not climbing and not exhaustedUntil then
        Bar.hide()
        return
    end
    local cfg = Settings.climb()
    local tired = exhausted()
    local show = cfg.showClimbBar and (climbing or tired) and drainRate(cfg) > 0
        and I.UI.getMode() == nil and (not I.UI.isHudVisible or I.UI.isHudVisible())
    Bar.update(show, SkillCheck.fatigueRatio(), tired, dt)
end

-- A save made on a wall. The script starts afresh on a load, the body is
-- where it was (in the air beside the wall, pitched along it), and the
-- engine's camera is in first person again. So the save carries the wall's
-- direction and the view the player had, and the load takes hold again.
function ClimbState.saveData()
    if StateManager.getActiveStateName() ~= "Climb" or not wallNormal then return nil end
    return { yaw = math.atan2(-wallNormal.x, -wallNormal.y), view = camera.getMode() }
end

-- True when the climb is on again. If not (no wall there now, climbing
-- switched off, or `hold` false: FLOW may not take the player now): the body
-- level again, and the view the player had.
function ClimbState.resume(saved, hold)
    if type(saved) ~= "table" then return false end
    if hold ~= false and type(saved.yaw) == "number"
       and StateManager.setState("Climb", { yaw = saved.yaw, resume = true, view = saved.view }) then
        return true
    end
    levelPitch()
    if saved.view ~= nil and saved.view ~= camera.getMode()
       and (saved.view == camera.MODE.FirstPerson or saved.view == camera.MODE.ThirdPerson) then
        camera.setMode(saved.view, true)
    end
    return false
end

-- onLoad: nothing of the session before the load holds.
function ClimbState.reset()
    exhaustedUntil, letGoAt, lastFatigue = nil, -math.huge, nil
    Bar.hide()
end

-- For tests and the debug HUD.
function ClimbState.debug()
    return { wallNormal = wallNormal, wallPos = wallPos, corner = corner ~= nil, top = top and top.phase,
             upBlocked = upBlocked, cmd = cmd, bumpOut = bump and bumpOut or 0,
             fullBodyLatched = fullBodyLatched,
             exhausted = exhaustedUntil ~= nil, moving = moving }
end

return ClimbState
