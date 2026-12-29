---@omw-context player
-- FLOW entry point. Registers states and drives the pipeline.
local self = require('openmw.self')

local EngineSync = require('scripts/Flow/core/engine_sync')
local StateManager = require('scripts/Flow/core/state_manager')
local InputManager = require('scripts/Flow/core/input')
local Sensor = require('scripts/Flow/core/sensor')
local SensorExt = require('scripts/Flow/core/optional/sensor_ext')
local DebugHUD = require('scripts/Flow/core/debug_hud')
local Owned = require('scripts/Flow/core/owned')
local Slope = require('scripts/Flow/core/slope')
local LipFind = require('scripts/Flow/core/lip_find')
local Anim = require('scripts/Flow/playerAnim')
local Settings = require('scripts/Flow/settings')
local H3 = require('scripts/Flow/core/h3lp_compat')

local IdleState = require('scripts/Flow/states/idle')
local AirborneState = require('scripts/Flow/states/airborne')
local MantleState = require('scripts/Flow/states/mantle')
local VaultState = require('scripts/Flow/states/vault')
local LedgeHangState = require('scripts/Flow/states/ledge_hang')
local WallJumpState = require('scripts/Flow/states/wall_jump')
local RollState = require('scripts/Flow/states/roll')
local LadderState = require('scripts/Flow/states/ladder')
local ShimmyState = require('scripts/Flow/states/shimmy')
local WallBoostState = require('scripts/Flow/states/wall_boost')
local StumbleState = require('scripts/Flow/states/stumble')
local UnderwaterState = require('scripts/Flow/states/underwater')
local SlideState = require('scripts/Flow/states/slide')
local ClimbState = require('scripts/Flow/states/climb')
local Surface = require('scripts/Flow/core/surface')
local Safety = require('scripts/Flow/core/safety')
local CamTilt = require('scripts/Flow/core/cam_tilt')
local Sfx = require('scripts/Flow/core/sfx')
local SkillCheck = require('scripts/Flow/core/skill_check')
local FallPick = require('scripts/Flow/core/fall_pick')
local util = require('openmw.util')

local REGISTERED_STATES = {
    IdleState,
    AirborneState,
    MantleState,
    VaultState,
    LedgeHangState,
    RollState,
    LadderState,
    ShimmyState,
    WallBoostState,
    WallJumpState,
    StumbleState,
    UnderwaterState,
    SlideState,
    ClimbState,
}

local DEBUG_HUD_INTERVAL = 0.1
local debugTick = H3.every(DEBUG_HUD_INTERVAL)
local debugWasEnabled = nil   -- nil until the first active frame

local wasActive = true

-- Leaving the active state releases whatever its traits held (overrides,
-- Levitate), so switching FLOW off never strands either.
local function standDown()
    Surface.close()
    if StateManager.getActiveStateName() ~= "Idle" then
        StateManager.setState("Idle")
    end
end

-- ---------------------------------------------------------------------------
-- YIELDING TO ANOTHER MOD
-- ---------------------------------------------------------------------------
-- a mod that holds the player says so, and FLOW stands down to Idle and
-- does nothing until every holder has let go:
--
--     if I.Flow then I.Flow.yield('MyMod') end    -- BEFORE writing the
--     ...                                          -- override flag
--     if I.Flow then I.Flow.resume('MyMod') end
--
-- The Flow_Yield event { owner, yield } does the same for a script that cannot
-- or will not depend on the interface (a global script, via player:sendEvent).
local yields = {}
local yieldCount = 0
local resumePending = false

local function yield(owner)
    assert(owner ~= nil, "I.Flow.yield needs an owner name")
    if yields[owner] then return end
    yields[owner] = true
    yieldCount = yieldCount + 1
    if yieldCount == 1 then
        -- Now, not next frame: the caller writes the override flag next.
        standDown()
        InputManager.reset()
        -- The slope stands down too: no lean on a held player's torso (Rope
        -- Arrow's climb read it as a conflict) and its speed given back.
        Slope.reset()
    end
end

local function resume(owner)
    if owner == nil or not yields[owner] then return end
    yields[owner] = nil
    yieldCount = yieldCount - 1
    if yieldCount == 0 then resumePending = true end
end

local function isYielded()
    return yieldCount > 0
end

-- A one-off action by another mod (Hookshot: drawing it, a shot): a state
-- that only plays out a landing stands down at once, so the action is not
-- held up behind it. Nothing else changes; a mod that will hold the player
-- yields as before.
local STANDS_DOWN_FOR_ACTIONS = { Stumble = true }
local function standDownFor(owner)
    assert(owner ~= nil, "I.Flow.standDownFor needs an owner name")
    if STANDS_DOWN_FOR_ACTIONS[StateManager.getActiveStateName()] then standDown() end
end

local function onInit()
    EngineSync.init()
    StateManager.init(REGISTERED_STATES)
end

local function onActive()
    Sensor.registerSharedRay()
    Anim.registerRebuildRestore()
end

-- A climb the save was made in: taken up again on the first update after
-- the load (states/climb.lua, ClimbState.resume).
local savedClimb = nil

local function onSave()
    return { owned = Owned.save(), climb = ClimbState.saveData() }
end

local function onLoad(data)
    Owned.undo(data and data.owned)
    WallJumpState.reset()
    ClimbState.reset()
    savedClimb = data and data.climb or nil
    yields, yieldCount, resumePending = {}, 0, false
end

-- Sensors run on demand: only for a state that reads them, and only while jump
-- is held, because every consumer acts on held jump. The forward scan alone is
-- 3 rays a frame with nothing ahead and up to 7 plus a navmesh query facing a
-- wall.
--
-- Debug mode runs them regardless, so the HUD stays live - which means DEBUG
-- MODE CHANGES DETECTION, not just display. Anything reading Sensor.data
-- outside a jump-held frame works with the HUD on and sees a reset table in
-- play. tools/check_sensors.py holds the line: a read outside canEnter needs
-- the trait.
local function runSensors(dt, state, intents, debugOn)
    local want = state and state.traits.sensors
    local asked = want and (intents.jump or debugOn or Surface.climbPending()
        or (state.wantsSensors and state.wantsSensors(intents)))
    if asked and want.forward then
        Sensor.update(dt, intents, EngineSync.data)
    else
        Sensor.reset()
    end
    if asked and want.ledge then
        SensorExt.updateLedgeHang(dt, intents, EngineSync.data)
    else
        SensorExt.reset()
    end
end

local CELL_RECHECK = 0.25
local cellCheckIn, wasIndoors = 0, false
local function indoors(dt)
    cellCheckIn = cellCheckIn - dt
    if cellCheckIn <= 0 then
        cellCheckIn = CELL_RECHECK
        local cell = self.cell
        wasIndoors = cell ~= nil and not (cell.isExterior or cell.hasSky)
    end
    return wasIndoors
end

local function update(dt)
    if StateManager.getActiveStateName() == "None" then
        EngineSync.init()
        StateManager.init(REGISTERED_STATES)
        if Anim.verifyGroups and Settings.debugMode() then Anim.verifyGroups() end
        if StateManager.getActiveStateName() == "None" then return end
    end

    WallJumpState.tick(dt)
    ClimbState.tick(dt)

    local active = Settings.modEnabled()
        and not (Settings.disableInInteriors() and indoors(dt))
    if savedClimb then
        local saved = savedClimb
        savedClimb = nil
        -- FLOW off, or the player another mod's: the climb is not taken up,
        -- but the body it left pitched is still put level
        ClimbState.resume(saved, active and yieldCount == 0)
    end
    if not active then
        if wasActive then standDown() end
        wasActive = false
        return
    end
    wasActive = true

    local debugOn = Settings.debugMode()

    EngineSync.update(dt)
    if yieldCount > 0 then
        if StateManager.getActiveStateName() ~= "Idle" then standDown() end
        return
    end
    if resumePending then
        resumePending = false
        InputManager.latchJump()
    end
    InputManager.update()
    runSensors(dt, StateManager.getActiveState(), InputManager.intents, debugOn)
    StateManager.update(dt, EngineSync.data, InputManager.intents)
    CamTilt.tick(dt)
    Surface.tick(dt, InputManager.intents)
    Safety.tick(dt, StateManager.getActiveStateName())

    if debugOn then
        -- the skeleton report, when debug is switched on mid-game
        if debugWasEnabled == false and Anim.verifyGroups then Anim.verifyGroups() end
        if debugTick() then
            DebugHUD.update(
                StateManager.getActiveStateName(),
                Sensor.getDebugString(),
                AirborneState.getRollDebug()
            )
        end
    elseif debugWasEnabled then
        DebugHUD.destroy()
    end
    debugWasEnabled = debugOn
end


-- After everything that may play a clip this frame, so a rebuild in the next
-- frame's world update knows what was on (playerAnim.registerRebuildRestore).
local function slopeState() return StateManager.getActiveStateName() end
Slope.enterSlide = function() return StateManager.setState("Slide") == true end

local function onUpdate(dt)
    update(dt)
    Anim.tick()
    -- Not while another mod holds the player: a rope climb or a mount moves
    -- the body, which the slope would read as walking up or down hill.
    if not isYielded() then Slope.tick(dt, slopeState) end
end

-- After the built-in scripts' onFrame: the active state's last word on the
-- controls (StateManager.frame). Idle, and every state without a frame(), costs
-- one table lookup.
local function onFrame(dt)
    StateManager.frame(dt)
end

local function onKeyPress(key)
    InputManager.keyPress(key)
end

-- THROWN (2026-12-12): another mod puts the player on the ground hard (WhyWalk:
-- thrown from a mount) and asks FLOW for the fall. It is planned like the
-- engine's knockdown after a landing (the "falldown" kind, sets 1-3 by the
-- direction thrown): with high skill and a lighter hit an acrobatic tumble,
-- otherwise a fall and getting up; impact >= 0.66 is the severe fall. (Not
-- the "knockdown" kind: a failed skydive landing always plays the face-down
-- set 101 and never reads highSkill.)
-- data = { bearing = world yaw the body travels (radians, 0 = +Y, clockwise:
-- math.atan2(dx, dy)), impact = 0..1, highSkill = bool, source = owner }.
-- Returns true when FLOW took it (not while yielded). The Stumbles setting
-- is about botched moves, so it does not refuse a throw. The landing planner wants the travel bearing in degrees off
-- the facing (0 ahead, +90 right), as Airborne gives it; no bearing falls
-- straight.
local function thrown(data)
    data = type(data) == "table" and data or {}
    if isYielded() then return false end
    local impact = tonumber(data.impact) or 0.5
    local yaw = tonumber(data.bearing)
    local rel = nil
    if yaw then
        local f = self.rotation:apply(util.vector3(0, 1, 0))
        rel = FallPick.bearing(math.sin(yaw), math.cos(yaw), f.x, f.y)
    end
    Anim.overrideFallContext(rel or false, impact >= 0.66, impact)
    local high = data.highSkill == true
    local outcome = (impact >= 0.66) and "severe" or (high and "close" or "fail")
    local took = StateManager.setState("Stumble", { kind = "falldown",
        landing = { outcome = outcome, highSkill = high } }) == true
    -- refused: the override must not leak into the next ordinary landing
    if not took then Anim.overrideFallContext(nil) end
    return took
end

-- MANTLE FOR A HOLDER (2026-12-16): a mod that holds the player against a
-- wall (Rope Arrow at a rope's top) asks FLOW to climb off with its own Mantle,
-- the same move and destination checks as a mantle from a hang.
--
--   local plan = I.Flow.findMantle({ yaw = viewYaw })   -- may be yielded
--   if plan then <let go of the player>; I.Flow.resume(me)
--       if I.Flow.mantle(plan) then ... end end
--
-- findMantle looks, changes nothing and may be called while yielded. It runs
-- the hang's lip probe (a lip 0.78-1.38 body heights above the feet: a hand
-- hold), then the ground sensor (a lower top), along `yaw` (world yaw,
-- radians; the actor's facing if absent), and keeps the lip only if Mantle's
-- full destination check passes from where the player is. Returns
-- { ledge = vector3 } or nil and a reason. Gates: the Mantle setting only.
-- mantle({ ledge }) enters Mantle on that lip, vouched like a hang's; not
-- while yielded. Returns true, or false and a reason (refused, too tired).
local function findMantle(data)
    data = type(data) == "table" and data or {}
    if not Settings.stateEnabled("Mantle") then return nil, "Mantle is disabled" end
    local yaw = tonumber(data.yaw)
    local forward = yaw and util.transform.rotateZ(yaw):apply(util.vector3(0, 1, 0))
        or util.transform.rotateZ(self.rotation:getYaw()):apply(util.vector3(0, 1, 0))
    local from = self.position
    local lip, why = LipFind.find(from, forward, true)
    if not lip then return nil, why end
    if not MantleState.climbableFrom(lip, from) then return nil, "no room to climb onto it" end
    return { ledge = lip }
end

local function mantle(data)
    if isYielded() then return false, "yielded" end
    local ledge = type(data) == "table" and data.ledge or nil
    if ledge == nil then
        local plan, why = findMantle(data)
        if not plan then return false, why end
        ledge = plan.ledge
    end
    if StateManager.setState("Mantle", { ledge = ledge, vouched = true }) ~= true then
        return false, "refused"
    end
    return true
end

return {
    interfaceName = "Flow",
    interface = {
        version = 7,   -- 7: standDownFor
        thrown = thrown,
        findMantle = findMantle,
        mantle = mantle,
        yield = yield,
        resume = resume,
        isYielded = isYielded,
        standDownFor = standDownFor,
        getState = function() return StateManager.getActiveStateName() end,
        handsBusy = function() return StateManager.handsBusy() end,
        getWallJumpRefusal = function() return WallJumpState.lastRefusal end,
        getWallJumpOk = function() return WallJumpState.lastOk end,
        getLastSound = function() return Sfx.last end,
        getLastAttempt = function() return SkillCheck.last end,
        -- poses replayed inside a model rebuild (a view switch); tests
        getRebuildRestores = function() return Anim.restores end,
        -- slope momentum and the Slide; tests
        slope = function()
            local m, st = SlideState.mode()
            return { state = Slope.state(), grade = Slope.grade, severity = Slope.severity,
                slide = StateManager.getActiveStateName() == "Slide" and (m .. ":" .. st) or nil,
                lastRoll = SlideState.lastRoll }
        end,
        -- tests: the ladder climb's mode ("root" / "tween"), tangent and pitch
        ladder = function()
            local m, t, p = LadderState.mode()
            return { mode = m, tilt = math.deg(math.asin(math.min(1, t.z))), pitch = p }
        end,
        -- tests: true makes every stumble roll fail (any chance above 0)
        setStumbleRoll = function(fails) SkillCheck.random = fails and function() return 0 end or math.random end,
        setSlope = function(v) Slope.override = v; if v == false then Slope.reset() end end,
        resetSlope = function() Slope.reset() end,
        getWater = function()
            return {
                swimming = Surface.swimming(),
                depth = Surface.depth(),
                atSurface = Surface.atSurface(),
                surfacing = Surface.isOpen(),
            }
        end,
    },
    eventHandlers = {
        Flow_Thrown = function(data) thrown(data) end,
        Flow_Yield = function(data)
            if type(data) ~= "table" or data.owner == nil then return end
            if data.yield == false then resume(data.owner) else yield(data.owner) end
        end,
    },
    engineHandlers = {
        onInit = onInit,
        onActive = onActive,
        onUpdate = onUpdate,
        onFrame = onFrame,
        onKeyPress = onKeyPress,
        onSave = onSave,
        onLoad = onLoad,
    }
}
