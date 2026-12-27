---@omw-context player
-- The look split: the body's pitch and yaw for travel, the view for the player.
--
-- A levitating actor moves along its own facing, pitch included
-- (movementsolver.cpp), so a state that flies the body along a wall or a
-- ladder has to pitch it. In first and third person the camera follows the
-- body (camera.cpp: the view is the actor's pitch and yaw plus the camera's
-- extra pitch and yaw), and the first-person arms turn with it
-- (npcanimation.cpp: actor pitch x 0.75). This keeps the player's view where
-- the player looks while the state owns the body:
--
--   * The mouse. Once a script writes controls.pitchChange / yawChange, its
--     value replaces the mouse's turn, and the engine hands the mouse's turn
--     back in those fields (actors.cpp updateLuaControls). ViewSplit.read()
--     takes it, BEFORE the state writes its own, and moves the look by it.
--   * The view. ViewSplit.show() sets the camera's extra pitch to the look
--     minus the body's pitch for this frame (with the change just written),
--     and the extra yaw to the look's offset from the body.
--
-- Both run in the state's frame() (StateManager.frame, from onFrame): the
-- engine's frame is onFrame, mechanics and physics, the camera, then onUpdate,
-- so values written there are the last word for this frame's view.
-- omw/camera/camera.lua zeroes the extras each update, and CamTilt and other
-- scripts write theirs after it: the split ADDS its part to what is there, and
-- takes its own part back out if nothing zeroed it since.
--
-- Preview and Vanity turn the camera with the mouse and do not follow the
-- body; Static is someone else's. In those modes the split reads and shows
-- nothing.
local camera = require('openmw.camera')
local mwSelf = require('openmw.self')

local ViewSplit = {}

local PITCH_LIMIT = math.rad(89)
local YAW_LIMIT = math.rad(150)    -- either side of the body

local active = false
local look, yawOff = 0, 0
local wroteP, wroteY = nil, nil    -- what the state wrote last frame
-- the split's own part of each extra, and the value it left there
local partP, partY, partR = 0, 0, 0
local leftP, leftY, leftR = nil, nil, nil

local function clamp(x, lo, hi)
    if x ~= x then return 0 end
    if x < lo then return lo end
    if x > hi then return hi end
    return x
end

local function follows()
    local m = camera.getMode()
    return m == camera.MODE.FirstPerson or m == camera.MODE.ThirdPerson
end
ViewSplit.follows = follows

-- What is in an extra now, without the split's own part if nothing has
-- zeroed it since the split wrote it.
local function base(cur, left, part)
    if left ~= nil and math.abs(cur - left) < 1e-6 then return cur - part end
    return cur
end

local function setParts(p, y, r)
    local bp = base(camera.getExtraPitch(), leftP, partP)
    local by = base(camera.getExtraYaw(), leftY, partY)
    local br = base(camera.getExtraRoll(), leftR, partR)
    leftP, leftY, leftR = bp + p, by + y, br + r
    partP, partY, partR = p, y, r
    camera.setExtraPitch(leftP)
    camera.setExtraYaw(leftY)
    camera.setExtraRoll(leftR)
end

-- Start the split: the look where the body points now (or as given).
function ViewSplit.begin(lookPitch, lookYawOff)
    active = true
    look = clamp(lookPitch or mwSelf.rotation:getPitch(), -PITCH_LIMIT, PITCH_LIMIT)
    yawOff = clamp(lookYawOff or 0, -YAW_LIMIT, YAW_LIMIT)
    wroteP, wroteY = nil, nil
    partP, partY, partR = 0, 0, 0
    leftP, leftY, leftR = nil, nil, nil
end

function ViewSplit.active() return active end

-- The mouse's turn since the last frame, into the look. Call before the
-- state writes its controls. Returns the turn taken (pitch, yaw).
function ViewSplit.read()
    if not active then return 0, 0 end
    local c = mwSelf.controls
    local dp, dy = c.pitchChange or 0, c.yawChange or 0
    -- a frame the engine skipped the actor hands back what was written
    if wroteP ~= nil and dp ~= 0 and dp == wroteP then dp = 0 end
    if wroteY ~= nil and dy ~= 0 and dy == wroteY then dy = 0 end
    wroteP, wroteY = nil, nil
    if not follows() then return 0, 0 end
    look = clamp(look + dp, -PITCH_LIMIT, PITCH_LIMIT)
    yawOff = clamp(yawOff + dy, -YAW_LIMIT, YAW_LIMIT)
    return dp, dy
end

-- The view for this frame. After the state's writes: `bodyPitch` is the body's
-- pitch once they land (now + the pitchChange written). `addYaw`, `addRoll`
-- and `addPitch`: the state's own camera motion on top of the look (the
-- ladder's peer). The look itself can be moved with ViewSplit.set.
function ViewSplit.show(bodyPitch, addYaw, addRoll, addPitch)
    if not active then return end
    local c = mwSelf.controls
    wroteP, wroteY = c.pitchChange, c.yawChange
    if not follows() then
        setParts(0, 0, 0)
        return
    end
    setParts(look + (addPitch or 0) - bodyPitch, yawOff + (addYaw or 0), addRoll or 0)
end

function ViewSplit.get() return look, yawOff end

function ViewSplit.set(lookPitch, lookYawOff)
    if lookPitch ~= nil then look = clamp(lookPitch, -PITCH_LIMIT, PITCH_LIMIT) end
    if lookYawOff ~= nil then yawOff = clamp(lookYawOff, -YAW_LIMIT, YAW_LIMIT) end
end

-- End the split: the look and its yaw offset, for the state to turn the body
-- to (so the view does not jump), and the split's part out of the extras.
function ViewSplit.finish()
    if not active then return nil, nil end
    active = false
    setParts(0, 0, 0)
    leftP, leftY, leftR = nil, nil, nil
    return look, yawOff
end

return ViewSplit
