---@omw-context player
-- Input intents, sampled once per frame.

local input = require('openmw.input')
local core = require('openmw.core')
local util = require('openmw.util')
local I = require('openmw.interfaces')
local async = require('openmw.async')
local Settings = require('scripts/Flow/settings')

local InputManager = {
    intents = {
        moveVector = nil,
        jump = false,
        crouch = false,
        jumpPressed = false,
        -- the climb key went down since the last update (one update only)
        climbPressed = false,
    },
    -- Simulation time of the last jump PRESS (edge), or -inf. Airborne reads it
    -- to tell a jump the player started from a step off a ledge.
    lastJumpPress = -math.huge,
}

local wasJumpHeld = false
-- Set by latchJump: jump reads as released until the key really is.
local jumpLatched = false

-- The nine possible move vectors, built once.
local MOVE = {}
for x = -1, 1 do
    MOVE[x] = {}
    for y = -1, 1 do MOVE[x][y] = util.vector2(x, y) end
end
InputManager.intents.moveVector = MOVE[0][0]

-- A stick counts as a direction past this much of its throw. OpenMW's own
-- deadzone has already been applied to the value.
local STICK_THRESHOLD = 0.35
local function axisDir(v)
    if v > STICK_THRESHOLD then return 1 elseif v < -STICK_THRESHOLD then return -1 end
    return 0
end

-- Jump held. For keys and buttons, isActionPressed. A trigger is an axis: the
-- engine fires the Jump action once it passes 0.6, but isActionPressed reads
-- true only at exactly 1.0, so a trigger pulled most of the way jumped the
-- engine and nothing in FLOW. A trigger counts as held when it is past the
-- engine's threshold AND it fired the Jump action on the way (so it really is
-- bound to Jump).
local TRIGGER_THRESHOLD = 0.6
local TRIGGERS = { input.CONTROLLER_AXIS.TriggerLeft, input.CONTROLLER_AXIS.TriggerRight }
local triggerJump = {}   -- axis -> true while that trigger, which fired Jump, stays past the threshold
input.registerTriggerHandler("Jump", async:callback(function()
    for _, ax in ipairs(TRIGGERS) do
        if input.getAxisValue(ax) > TRIGGER_THRESHOLD then triggerJump[ax] = true end
    end
end))
local function jumpIsHeld()
    local held = input.isActionPressed(input.ACTION.Jump)
    for _, ax in ipairs(TRIGGERS) do
        if triggerJump[ax] then
            if input.getAxisValue(ax) > TRIGGER_THRESHOLD then held = true else triggerJump[ax] = nil end
        end
    end
    return held
end

-- The climb key: a setting (a choice of keys), read on the key event. A
-- press is kept for the next update only if it is fresh: updates stop while
-- FLOW has yielded, and a press made then is not a request to FLOW.
local CLIMB_KEYS = {
    key_G = input.KEY.G, key_F = input.KEY.F, key_V = input.KEY.V, key_C = input.KEY.C,
    key_B = input.KEY.B, key_X = input.KEY.X, key_LeftAlt = input.KEY.LeftAlt,
}
local CLIMB_PRESS_LIFE = 0.25   -- s, real time
local climbPressAt = nil

-- main.lua's onKeyPress.
function InputManager.keyPress(key)
    if I.UI.getMode() ~= nil then return end
    local code = CLIMB_KEYS[Settings.climb().climbKey]
    if code ~= nil and key.code == code then climbPressAt = core.getRealTime() end
end

function InputManager.update()
    if I.UI.getMode() ~= nil then
        InputManager.reset()
        return
    end

    InputManager.intents.climbPressed = climbPressAt ~= nil
        and core.getRealTime() - climbPressAt <= CLIMB_PRESS_LIFE
    climbPressAt = nil

    -- Movement from OpenMW's Lua movement actions, which merge the keys and
    -- the controller's left stick (0..1 each). input.isActionPressed only
    -- sees the KEY binding: a stick never reaches it, so on a controller
    -- FLOW saw no direction at all (no Shimmy, no Roll, no kick).
    local mx = axisDir(input.getRangeActionValue("MoveRight") - input.getRangeActionValue("MoveLeft"))
    local my = axisDir(input.getRangeActionValue("MoveForward") - input.getRangeActionValue("MoveBackward"))
    InputManager.intents.moveVector = MOVE[mx][my]

    local jumpHeld = jumpIsHeld()
    if jumpLatched then
        if jumpHeld then jumpHeld = false else jumpLatched = false end
    end

    InputManager.intents.jump = jumpHeld
    InputManager.intents.crouch = input.isActionPressed(input.ACTION.Sneak)

    InputManager.intents.jumpPressed = jumpHeld and not wasJumpHeld
    if InputManager.intents.jumpPressed then
        InputManager.lastJumpPress = core.getSimulationTime()
    end

    wasJumpHeld = jumpHeld
end

-- A jump held across a hand-over from another mod (see main.lua, yield) is
-- that mod's input, not a request to FLOW: ignore it until it is let go.
function InputManager.latchJump()
    jumpLatched = true
end

function InputManager.reset()
    InputManager.intents.moveVector = MOVE[0][0]
    InputManager.intents.jump = false
    InputManager.intents.crouch = false
    InputManager.intents.jumpPressed = false
    InputManager.intents.climbPressed = false
    climbPressAt = nil
    wasJumpHeld = false
end

return InputManager
