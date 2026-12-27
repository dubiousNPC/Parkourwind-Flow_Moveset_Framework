---@omw-context player
-- The lip a climb could go over from where the player is, for whoever holds
-- them against a wall: Climb at the top of its wall, and another mod through
-- I.Flow.findMantle (Rope Arrow at a rope's top).
--
-- Looks, changes nothing. First the hang's lip probe (a lip 0.78-1.38 body
-- heights above the feet: a hand hold), then, if asked, the ground sensor (a
-- lower top). The ground sensor writes its shared table, so what FLOW last
-- saw there is put back.
local SensorExt = require('scripts/Flow/core/optional/sensor_ext')
local Sensor = require('scripts/Flow/core/sensor')

local LipFind = {}

-- from: the feet. forward: flat unit vector into the wall.
-- withGround: also try the ground sensor (some rays more and a navmesh query).
-- Returns lip, wallNormal (nil from the ground sensor), true when the lip is a
-- hand hold; or nil and the reason.
function LipFind.find(from, forward, withGround)
    local lip, normalOrWhy = SensorExt.probeLip(from, forward)
    if lip then return lip, normalOrWhy, true end
    if not withGround then return nil, normalOrWhy end

    local why = normalOrWhy
    local saved = {}
    for k, v in pairs(Sensor.data) do saved[k] = v end
    Sensor.update(0, nil, { forwardVelocity = 0 }, forward)
    if Sensor.data.interaction == "Mantle" then
        lip = Sensor.data.targetPos
    else
        why = tostring(why) .. "; " .. tostring(Sensor.data.debugReason)
    end
    for k in pairs(Sensor.data) do Sensor.data[k] = saved[k] end
    if not lip then return nil, why end
    return lip, nil, false
end

return LipFind
