---@omw-context player
-- Every line FLOW writes to the log goes through here, and only while the
-- Debug HUD setting is on. With it off FLOW prints nothing at all - not even
-- warnings. (The GLOBAL backend cannot read player settings: the player sends
-- `debug = Log.on()` with each event that may print there.)
local Settings = require('scripts/Flow/settings')

local Log = {}

function Log.on()
    return Settings.debugMode() == true
end

function Log.print(...)
    if Settings.debugMode() then print(...) end
end

-- string.format only runs when the line will be printed.
function Log.printf(fmt, ...)
    if Settings.debugMode() then print(string.format(fmt, ...)) end
end

return Log
