---@omw-context player
-- First-person camera tilt over a move: the view dips and comes back.
-- Setting "Camera Tilt"; first person only (in third person the camera is
-- not the head, and a dip there only looks like a camera fault).
--
-- One profile at a time. start() at the move's entry, stop() at its exit;
-- tick() each frame from main.lua. Written only while a tilt runs, and set
-- back to 0 when it ends, so another mod's extra pitch or roll is only ever
-- overwritten during a FLOW move.
local camera = require('openmw.camera')
local Settings = require('scripts/Flow/settings')

local CamTilt = {}

-- pitch: degrees down at the peak; roll: degrees at the peak, + = the view
-- leans right (the head tilts toward the right shoulder);
-- peak: where in the move (0..1) the dip is deepest
-- Vault has one per clip, following the body in the third-person clip
-- (measured from the keyframes: the pelvis->head line and the head's own
-- roll, over each group's start..stop):
--   pwvault1  leans hard to the left (head roll -60, spine -90 at 0.75)
--   pwvault2  goes over forward (spine +40 forward at 0.5, a little right,
--             then left as it lands)
--   pwvault3  leans hard to the right and back (head roll +75 at 0.5)
-- The camera keeps a share of that: 10 degrees of roll the same way (the
-- size and the 0.4 peak are the v1.3 tuning), a small dip. "vault" is the
-- start, before the clip is known.
local PROFILES = {
    vault       = { pitch = 3,  roll = 0,     peak = 0.4 },
    vault_left  = { pitch = 2,  roll = -10.0, peak = 0.4 },
    vault_ahead = { pitch = 4,  roll = 0,     peak = 0.4 },
    vault_right = { pitch = 1,  roll = 10.0,  peak = 0.4 },
    -- 15 to the left, as v1.3 tuned it on screen (it wrote +15 as the
    -- engine's extra roll, which leans the view left)
    mantle = { pitch = 9,  roll = -15.0, peak = 0.55 },
    -- a forward roll: the view goes down with the head and comes back up
    roll   = { pitch = 32, roll = 0,   peak = 0.4 },
}
CamTilt.PROFILES = PROFILES

local active = nil       -- profile
local duration = 1
local elapsed = 0
local applied = false

local function firstPerson()
    return camera.getMode() == camera.MODE.FirstPerson
end

local function clear()
    if applied then
        camera.setExtraPitch(0)
        camera.setExtraRoll(0)
        applied = false
    end
end

-- 0 -> 1 -> 0 over the move, deepest at `peak`: a half sine on each side.
local function shape(p, peak)
    if p <= 0 or p >= 1 then return 0 end
    if p < peak then return math.sin(0.5 * math.pi * p / peak) end
    return math.sin(0.5 * math.pi * (1 - p) / (1 - peak))
end
CamTilt.shape = shape

-- The current tilt in degrees (pitch, roll), for tests and the debug HUD.
CamTilt.pitch, CamTilt.roll = 0, 0

function CamTilt.start(name, seconds)
    active = PROFILES[name]
    duration = math.max(0.05, seconds or 1)
    elapsed = 0
end

-- The move's clip is known (playerAnim picks it right after the state's
-- entry): switch to its profile, keeping the time already run.
function CamTilt.setProfile(name)
    if active and PROFILES[name] then active = PROFILES[name] end
end

function CamTilt.stop()
    active = nil
    CamTilt.pitch, CamTilt.roll = 0, 0
    clear()
end

function CamTilt.tick(dt)
    if not active then return end
    elapsed = elapsed + dt
    local p = elapsed / duration
    if p >= 1 then CamTilt.stop(); return end
    if not (Settings.cameraTilt() and firstPerson()) then
        CamTilt.pitch, CamTilt.roll = 0, 0
        clear()
        return
    end
    local k = shape(p, active.peak)
    CamTilt.pitch, CamTilt.roll = active.pitch * k, active.roll * k
    -- extra pitch: positive looks down (OpenMW's pitch grows downward).
    -- extra roll: positive leans the view LEFT (seen in OpenMW 0.52: +0.3
    -- rad turns the picture clockwise), so a lean to the right is negative.
    camera.setExtraPitch(math.rad(CamTilt.pitch))
    camera.setExtraRoll(math.rad(-CamTilt.roll))
    applied = true
end

return CamTilt
