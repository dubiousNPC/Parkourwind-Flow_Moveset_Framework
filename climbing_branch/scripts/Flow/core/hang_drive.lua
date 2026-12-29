---@omw-context player
-- The ledge hang and the shimmy flown by the engine (2026-12-28), the way
-- Climb flies: Levitate holds the hanging player (the states' suspend trait),
-- Drive steers the body to a velocity, and the look split keeps the view the
-- player's while the body faces the wall.
--
--   * Taking hold: the body flies the last stretch to the hang spot (a few
--     frames) instead of one snap.
--   * A shimmy step: sideways along the wall at the step's speed.
--   * Free look: the mouse turns the view, not the body (view_split).
--
-- With "player movement ignores animation" off, a full-body hang clip has no
-- root motion and the engine moves nothing: then the hang snaps (FLOW_SnapTo)
-- and the shimmy glides (FLOW_Glide_Start) as before, for the rest of the
-- session (HangDrive.latched).
local core = require('openmw.core')
local camera = require('openmw.camera')
local mwSelf = require('openmw.self')
local types = require('openmw.types')
local ViewSplit = require('scripts/Flow/core/view_split')
local Drive = require('scripts/Flow/core/climb_drive')
local Hull = require('scripts/Flow/core/hull')
local StateManager = require('scripts/Flow/core/state_manager')

local HangDrive = {
    -- true once the engine was seen not to fly a held player (see above)
    latched = false,
}

local LEDGE_STATES = { LedgeHang = true, Shimmy = true }
local PITCH_CLAMP = math.rad(60)   -- the body's pitch on letting go, from the look

function HangDrive.beginView()
    if not ViewSplit.active() then ViewSplit.begin(camera.getPitch(), 0) end
end

-- Leaving the ledge: the split ends, and the body takes the view's pitch (and
-- its yaw, into the air or onto the ground), one write in the next frame hook.
function HangDrive.endView(nextName)
    if LEDGE_STATES[nextName] then return end
    local look, yawOff = ViewSplit.finish()
    if look == nil then return end
    local target = Drive.clamp(look, -PITCH_CLAMP, PITCH_CLAMP)
    local turn = (nextName == "Airborne" or nextName == "Idle" or nextName == nil) and yawOff or 0
    StateManager.onNextFrame(function()
        mwSelf.controls.pitchChange = target - mwSelf.rotation:getPitch()
        mwSelf.controls.yawChange = turn or 0
    end)
end

function HangDrive.nativeFly()
    local eff = types.Actor.activeEffects(mwSelf):getEffect(core.magic.EFFECT_TYPE.Levitate)
    return Hull.computeNativeFlySpeed(mwSelf, (eff and eff.magnitude) or 0)
end

-- In a state's frame(): the mouse into the look, the body flown at `v`
-- (a zero vector holds it) facing `yaw`, the view shown.
function HangDrive.frame(dt, v, yaw)
    if dt <= 0 or core.isWorldPaused() then return end
    ViewSplit.read()
    Drive.apply(v, yaw, false, HangDrive.nativeFly(), dt)
    ViewSplit.show(mwSelf.rotation:getPitch() + (mwSelf.controls.pitchChange or 0))
end

return HangDrive
