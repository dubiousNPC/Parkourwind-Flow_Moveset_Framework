---@omw-context player
-- "Is the player on the move": the gate for moves that need a run-up.
--
-- Two things, both needed:
--   * a direction held (keys or stick; any but straight back): the player
--     is asking to go somewhere. Backing away does not count: the sensor
--     looks where the body faces, and a jump while backing off a wall is a
--     jump, not a climb onto it.
--   * types.Actor.getCurrentSpeed above 0: the engine's own movement speed,
--     max speed x the smoothed speed factor, so 0 when the player cannot move
--     (over-encumbered, paralysed). It cannot be the whole test: the engine
--     builds the speed factor from the whole movement vector, the JUMP's
--     upward part included, so on the frame Jump is pressed a player
--     standing still reads as moving (measured in OpenMW 0.52: 0 the frame
--     before, a Mantle from a standstill on the press).
local types = require('openmw.types')
local mwSelf = require('openmw.self')
local Settings = require('scripts/Flow/settings')
local InputManager = require('scripts/Flow/core/input')

local Moving = {}

local MIN_SPEED = 1   -- units/s; the engine reports exactly 0 standing

function Moving.speed()
    return types.Actor.getCurrentSpeed(mwSelf) or 0
end

-- True when the move may start: moving and not backing off, or the setting off.
function Moving.ok()
    if not Settings.needMovement() then return true end
    local mv = InputManager.intents.moveVector
    if mv.y < 0 or (mv.x == 0 and mv.y == 0) then return false end
    return Moving.speed() >= MIN_SPEED
end

return Moving
