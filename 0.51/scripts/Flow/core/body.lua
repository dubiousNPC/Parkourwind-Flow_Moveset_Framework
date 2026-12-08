---@omw-context player
-- Actor dimensions from the engine, cached. Replaces a hardcoded 128.
local mwSelf = require('openmw.self')
local types = require('openmw.types')

local Body = {}

local height = nil
local halfWidth = nil

local FALLBACK_HEIGHT = 128.0
local FALLBACK_HALF_WIDTH = 22.0

local function measure()
    local box = mwSelf:getBoundingBox()
    if not box then return end
    local h = box.halfSize.z * 2
    if h < 32 or h > 512 then return end   -- model not loaded yet; retry next call
    height = h
    halfWidth = math.max(box.halfSize.x, box.halfSize.y)
end

function Body.height()
    if not height then measure() end
    return height or FALLBACK_HEIGHT
end

function Body.halfWidth()
    if not halfWidth then measure() end
    return halfWidth or FALLBACK_HALF_WIDTH
end

-- The half-width of the body's COLLISION box: what physics keeps out of a
-- wall. getBoundingBox() is the drawn model's box, which for a standing
-- player is about 20 x 7 units: no use for standing off a wall (v0.88; the
-- wall jump was placing the body with it). OpenMW sizes an NPC's collision
-- box from the skeleton's "Bounding Box" node (base_anim.nif: 29.3 x 28.5 x
-- 66.5 half-extents), scaled across by the race's weight. Measured in
-- OpenMW 0.52 by walking into a wall: the centre stops 28.9 from the face.
local SKELETON_HALF_WIDTH = 29.3
local collisionHalf = nil

function Body.collisionHalfWidth()
    if collisionHalf then return collisionHalf end
    local scale = 1
    local rec = types.NPC.objectIsInstance(mwSelf) and types.NPC.record(mwSelf)
    local race = rec and rec.race and types.NPC.races and types.NPC.races.records[rec.race]
    if race and race.weight then
        local w = rec.isMale and race.weight.male or race.weight.female
        if type(w) == 'number' and w > 0.3 and w < 3 then scale = w end
    end
    collisionHalf = SKELETON_HALF_WIDTH * scale
    return collisionHalf
end

-- Height as a fraction of the actor's own height.
function Body.frac(f)
    return Body.height() * f
end

return Body
