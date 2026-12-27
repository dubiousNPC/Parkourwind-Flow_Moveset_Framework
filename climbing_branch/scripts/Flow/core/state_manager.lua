---@omw-context player
-- FSM. Single choke point for transitions, the engine-side holds a state
-- declares in its traits, and animation.
local core = require('openmw.core')
local ui = require('openmw.ui')
local I = require('openmw.interfaces')
local Anim = require('scripts/Flow/playerAnim')
local Settings = require('scripts/Flow/settings')
local Log = require('scripts/Flow/core/log')
local Owned = require('scripts/Flow/core/owned')
local EngineSync = require('scripts/Flow/core/engine_sync')
local Sfx = require('scripts/Flow/core/sfx')
local SkillCheck = require('scripts/Flow/core/skill_check')
local mwSelf = require('openmw.self')
local types = require('openmw.types')

local StateManager = {
    states = {},
    activeState = nil,
}

local LEVITATE_MAG = 200
local NO_TRAITS = {}

-- What the FSM currently holds. overrideMovementControls is ONE shared flag:
-- it is written only when this changes, so FLOW never releases another mod's
-- override while it sits in a state that holds none.
-- suspend is the Levitate magnitude held (0: none).
local held = { movement = false, combat = false, suspend = 0, teleports = false, hands = false }

-- Hands busy: a state that overrides everything has both hands on a wall,
-- a ladder or an obstacle (Vault, Mantle, LedgeHang, Shimmy, Ladder). Its
-- clip owns every bone, so a weapon or a spell readied there only shows as a
-- sword or a glow stuck in a hanging hand, and attacking from it is blocked
-- anyway. The weapon keys are blocked by overrideCombatControls, but that is
-- ONE flag shared by every mod (another mod releasing it frees the keys
-- mid-hang), and nothing stops a quick key or a script setting the stance.
-- So: put the weapon or magic away when the hands become busy, keep it away
-- while they are (one getStance a frame, in these states only), and ready it
-- again when they are free. The pattern is Consuming Animated's
-- beginStanceOverride / endStanceOverride.
local Actor = types.Actor
local savedStance = nil
local function handsBusy(busy)
    if busy == held.hands then return end
    held.hands = busy
    if busy then
        local st = Actor.getStance(mwSelf)
        savedStance = (st ~= Actor.STANCE.Nothing) and st or nil
        if savedStance then Actor.setStance(mwSelf, Actor.STANCE.Nothing) end
    else
        if savedStance and Actor.getStance(mwSelf) == Actor.STANCE.Nothing then
            Actor.setStance(mwSelf, savedStance)
        end
        savedStance = nil
    end
end
local function keepHandsEmpty()
    if Actor.getStance(mwSelf) ~= Actor.STANCE.Nothing then
        Actor.setStance(mwSelf, Actor.STANCE.Nothing)
        -- someone readied it past our override: that override was released
        -- under us (shared flag), so hold it again
        I.Controls.overrideCombatControls(true)
    end
end

local function applyTraits(t)
    t = t or NO_TRAITS
    local movement = t.overrides ~= nil
    local combat = t.overrides == "all"
    if movement ~= held.movement then
        I.Controls.overrideMovementControls(movement)
        held.movement = movement
    end
    if combat ~= held.combat then
        I.Controls.overrideCombatControls(combat)
        held.combat = combat
    end
    -- suspend = true holds LEVITATE_MAG. A function sizes it instead (Climb:
    -- the fly speed has to suit the climb speed); it is given what FLOW holds
    -- now, so it can tell another source's Levitate from FLOW's own.
    local suspend = 0
    if t.suspend == true then
        suspend = LEVITATE_MAG
    elseif type(t.suspend) == "function" then
        suspend = math.max(1, math.floor(tonumber(t.suspend(held.suspend)) or LEVITATE_MAG))
    end
    if suspend ~= held.suspend then
        Owned.effect(core.magic.EFFECT_TYPE.Levitate, suspend - held.suspend)
        held.suspend = suspend
    end
    handsBusy(t.overrides == "all")
    local teleports = t.teleports == true
    if teleports ~= held.teleports then
        EngineSync.suspendTeleportDetection(teleports)
        held.teleports = teleports
    end
end

-- Steps along one ledge are one continuous hang; no announcement between them.
local CONTINUATION = {
    LedgeHang = { Shimmy = true },
    Shimmy    = { LedgeHang = true },
}

local lastRefusal = nil

local function debugPrint(text, colour)
    if Settings.debugMode() then ui.printToConsole(text, colour) end
end

function StateManager.init(stateModules)
    StateManager.states = {}
    for _, module in pairs(stateModules) do
        -- traits is indexed unguarded in setState. BaseState.new defaults it,
        -- so this only catches a hand-rolled module - which would otherwise
        -- crash the transition rather than warn here.
        if module and module.name and type(module.traits) == "table" then
            StateManager.states[module.name] = module
        else
            Log.print("[FLOW:Error] state module rejected: needs 'name' and a "
                .. "'traits' table (got name=" .. tostring(module and module.name)
                .. ", traits=" .. type(module and module.traits) .. ")")
        end
    end

    if StateManager.states["Idle"] then
        StateManager.setState("Idle")
    else
        Log.print("[FLOW:Error] 'Idle' state not found in registry!")
    end
end

-- Returns true if the transition happened.
function StateManager.setState(nextStateName, payload)
    local nextState = StateManager.states[nextStateName]
    if not nextState then
        Log.print("[FLOW:Error] Attempted to set invalid state: " .. tostring(nextStateName))
        return false
    end

    if not Settings.stateEnabled(nextStateName) then return false end

    local prev = StateManager.activeState
    local prevName = prev and prev.name or "None"

    -- Refusal happens here, while the current state is still intact. A state
    -- that refused inside enter() stayed active for a frame and ran its exit:
    -- cancel events, override toggles, camera resets for a move that never
    -- started.
    local plan = payload
    if nextState.canEnter then
        plan = nextState:canEnter(payload, prevName)
        if plan == nil then
            local msg = nextStateName .. " refused from " .. prevName
            if msg ~= lastRefusal then
                lastRefusal = msg
                debugPrint("[FLOW:FSM] " .. msg, ui.CONSOLE_COLOR.Error)
            end
            return false
        end
    end
    -- Too tired for it ("Low Stamina Denies Maneuvers" on): refused, like a
    -- move with nowhere to go. Checked after canEnter, so it is only ever
    -- "too tired", never "nothing there". (The deny sound is the hang's own:
    -- states/ledge_hang.lua.)
    if not SkillCheck.affordable(nextStateName) then
        local msg = nextStateName .. " refused from " .. prevName .. ": too tired"
        if msg ~= lastRefusal then
            lastRefusal = msg
            debugPrint("[FLOW:FSM] " .. msg, ui.CONSOLE_COLOR.Error)
        end
        return false
    end
    lastRefusal = nil

    if prev then prev:exit(nextStateName) end
    StateManager.activeState = nextState
    applyTraits(nextState.traits)
    nextState:enter(plan, prevName)
    Sfx.onEnter(nextStateName, prevName, plan)

    Anim.onStateChange(nextStateName, prevName, nextState.traits.anim)

    local continuation = CONTINUATION[nextStateName] and CONTINUATION[nextStateName][prevName]
    if not continuation then
        debugPrint("[FLOW:FSM] Transition > " .. nextStateName, ui.CONSOLE_COLOR.Success)
    end
    return true
end

-- First of `names` that accepts wins. For a state's update to offer several
-- targets in priority order and carry on itself if every one refuses:
--     if StateManager.tryAny(RUNGS) then return end
function StateManager.tryAny(names, payload)
    for i = 1, #names do
        if StateManager.setState(names[i], payload) then return true end
    end
    return false
end

function StateManager.update(dt, syncData, inputData)
    local state = StateManager.activeState
    if not state then return end

    if held.hands then keepHandsEmpty() end
    local requested, payload = state:update(dt, syncData, inputData)
    -- The update may already have transitioned through tryAny.
    if requested and StateManager.activeState == state then
        StateManager.setState(requested, payload)
    end
end

-- The frame hook (main.lua's onFrame). The engine's order in a frame is
-- onFrame, then movement and physics, then onUpdate; and the built-in scripts'
-- onFrame runs before FLOW's. So a control written from a state's update can
-- be written over before the engine reads it (omw/camera/move360.lua rewrites
-- movement, sideMovement, yawChange and pitchChange every frame in Preview,
-- whatever the override flag says), and one written from frame() is the last
-- word. A state decides in update() and, if it steers, writes in frame().
-- frame() requests no transition: it runs outside the FSM's update.
local nextFrame = nil

-- Run `fn(dt)` once, in the next frame hook: for a state's exit, which runs
-- in update and still has one control to write after the built-ins.
function StateManager.onNextFrame(fn)
    nextFrame = fn
end

function StateManager.frame(dt)
    local once = nextFrame
    if once then
        nextFrame = nil
        once(dt)
    end
    local state = StateManager.activeState
    if state and state.frame then state:frame(dt) end
end

function StateManager.getActiveState()
    return StateManager.activeState
end

-- For other mods (Consuming Animated, quick-key mods): true while FLOW holds
-- the player's hands (no weapon, no magic, no item animations).
function StateManager.handsBusy() return held.hands end

function StateManager.getActiveStateName()
    return StateManager.activeState and StateManager.activeState.name or "None"
end

return StateManager
