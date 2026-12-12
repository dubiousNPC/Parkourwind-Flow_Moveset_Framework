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
local Surface = require('scripts/Flow/core/surface')
local Safety = require('scripts/Flow/core/safety')
local CamTilt = require('scripts/Flow/core/cam_tilt')
local Sfx = require('scripts/Flow/core/sfx')
local SkillCheck = require('scripts/Flow/core/skill_check')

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

local function onInit()
    EngineSync.init()
    StateManager.init(REGISTERED_STATES)
end

local function onActive()
    Sensor.registerSharedRay()
    Anim.registerRebuildRestore()
end

local function onSave()
    return { owned = Owned.save() }
end

local function onLoad(data)
    Owned.undo(data and data.owned)
    WallJumpState.reset()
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

    local active = Settings.modEnabled()
        and not (Settings.disableInInteriors() and indoors(dt))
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
local function onUpdate(dt)
    update(dt)
    Anim.tick()
end

return {
    interfaceName = "Flow",
    interface = {
        version = 4,
        yield = yield,
        resume = resume,
        isYielded = isYielded,
        getState = function() return StateManager.getActiveStateName() end,
        handsBusy = function() return StateManager.handsBusy() end,
        getWallJumpRefusal = function() return WallJumpState.lastRefusal end,
        getWallJumpOk = function() return WallJumpState.lastOk end,
        getLastSound = function() return Sfx.last end,
        getLastAttempt = function() return SkillCheck.last end,
        -- poses replayed inside a model rebuild (a view switch); tests
        getRebuildRestores = function() return Anim.restores end,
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
        Flow_Yield = function(data)
            if type(data) ~= "table" or data.owner == nil then return end
            if data.yield == false then resume(data.owner) else yield(data.owner) end
        end,
    },
    engineHandlers = {
        onInit = onInit,
        onActive = onActive,
        onUpdate = onUpdate,
        onSave = onSave,
        onLoad = onLoad,
    }
}
