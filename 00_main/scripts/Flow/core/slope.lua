---@omw-context player
-- Slope momentum. Running downhill adds Speed in small steps and leans the
-- torso back; running uphill takes a little away and leans it forward. Very
-- steep descents hand over to the Slide state (states/slide.lua): staggers,
-- faster and harder, ending in a skid. Checked every INTERVAL from FLOW's own
-- position, no rays.
--
-- The grade is the player's own climb over the last check: dz / horizontal
-- distance moved. It is signed along the direction actually travelled, so a
-- strafe across a slope reads flat, and it needs no floor normal. A sample
-- counts only if the player was grounded and in Idle or Slide at both ends and
-- moved a plausible distance (not a teleport, door or a stand-still).
--
-- Speed goes through Owned, so a load undoes it:
--   boost   -> modifier (positive only)
--   penalty -> damage, clamped at 0 (a negative modifier would turn into
--              damage anyway, and damage below 0 can never be cleared)
-- Run speed is proportional to (100 + Speed), so a share of run speed is that
-- share of (100 + Speed) in points. The Slide clips are timed to run speed
-- (playerAnim Anim.slidePlayback), so the speed is the same whether or not
-- "player movement ignores animation" is on.
local types = require('openmw.types')
local mwSelf = require('openmw.self')
local util = require('openmw.util')
local Owned = require('scripts/Flow/core/owned')
local Settings = require('scripts/Flow/settings')
local Anim = require('scripts/Flow/playerAnim')

local Slope = {}

local INTERVAL = 0.25     -- s between checks
local DEAD = 0.09         -- grade under ~5 degrees is flat
local STEEP = 0.21        -- ~12 degrees: the stagger band starts
local STEEP_TOP = 0.78    -- ~38 degrees: the top of the severity scale
local GAIN_DOWN = 0.55    -- share of run speed per unit of grade, DEAD..STEEP
local LEAN_MAX = GAIN_DOWN * (STEEP - DEAD)   -- ~+7% at the start of the steep band
local STEEP_MAX = 0.40    -- +40% run speed at the top, on the cubed curve
local GAIN_UP = 0.30
local MAX_UP = 0.12       -- at most -12% run speed
local STEP_UP = 0.03      -- per check, toward the target: the "small boosts"
local STEP_BACK = 0.05    -- per check, back toward 0
local MIN_MOVE = 0.35     -- of run speed: slower than this is no reading
local MAX_MOVE = 2.5      -- faster than this is a teleport, not running
local AHEAD = 0.5         -- travel must be at least this much along the facing
local HOLD = 1.0          -- s a boost is held off the ground or mid-move
local LEAN_OFF = 0.06     -- a lean holds until the grade is back under this
local RAMP = 0.04         -- severity per second spent on steep ground
local STEEP_CHECKS = 2    -- steep checks in a row before the Slide starts
local NO_READ_HOLD = 1.5  -- s a Slide keeps its last grade without a reading
Slope.DEAD, Slope.STEEP = DEAD, STEEP

local acc = 0
local x0, y0, z0 = 0, 0, 0
local valid = false
local share = 0           -- current share of run speed (+ boost, - penalty)
local held = 0            -- s spent holding (off the ground, or not Idle)
local steepTime = 0       -- s on steep ground, for the severity
local steepRun = 0        -- steep checks in a row
local noRead = 0          -- s in the Slide without a reading
Slope.override = nil      -- tests: false forces off, nil follows the setting
Slope.grade = 0
Slope.severity = 0        -- 0..1: the cubed place in the steep band, plus time
Slope.checks = 0
Slope.enterSlide = nil    -- main.lua: function() -> bool, asks the FSM for Slide

local function enabled()
    if Slope.override ~= nil then return Slope.override end
    return Settings.slopeMomentum()
end

-- Points of Speed for a share of run speed, from the Speed without ours.
local function pointsFor(s)
    local stat = types.Actor.stats.attributes.speed(mwSelf)
    local own = Owned.held('attributes', 'speed') - Owned.held('damage', 'speed')
    return s * (100 + stat.modified - own)
end

local function apply(newShare)
    if newShare == share then return end
    share = newShare
    local pts = math.floor(pointsFor(share) + 0.5)
    local wantBoost = math.max(0, pts)
    local wantPen = math.max(0, -pts)
    local boost = Owned.held('attributes', 'speed')
    local pen = Owned.held('damage', 'speed')
    if wantBoost ~= boost then Owned.attribute('speed', wantBoost - boost) end
    if wantPen ~= pen then Owned.attributeDamage('speed', wantPen - pen) end
end

local function toward(cur, target)
    local step = (math.abs(target) > math.abs(cur) and (target > 0) == (cur >= 0)) and STEP_UP or STEP_BACK
    if target > cur then return math.min(target, cur + step) end
    return math.max(target, cur - step)
end

-- Place in the steep band, cubed: most of the band stays mild, the top end
-- climbs fast ("the exponential ramp").
local function steepCurve(grade)
    local x = math.max(0, math.min(1, (grade - STEEP) / (STEEP_TOP - STEEP)))
    return x * x * x
end

local function downTarget(grade)
    if grade < STEEP then return math.min(LEAN_MAX, GAIN_DOWN * (grade - DEAD)) end
    return LEAN_MAX + (STEEP_MAX - LEAN_MAX) * steepCurve(grade)
end
Slope.downTarget = downTarget

-- Beast races: the slide clips' kna export carries its travel on the pelvis,
-- so with root motion driving they would stand still. Lean only until it is
-- re-exported. Asked only when a slide would start (race can change in chargen).
local function slideClipsFit()
    local rec = types.NPC.record(mwSelf)
    local race = rec and types.NPC.races.records[rec.race]
    return not (race and race.isBeast)
end

-- The lean is a pose in Idle only; another owner of the pose slot (an air
-- pose still finishing) is left alone.
local function lean(want)
    local owner, variant = Anim.pose()
    if owner ~= nil and owner ~= "SlopeLean" then return end
    if want then
        if owner ~= "SlopeLean" or variant ~= want then Anim.setPose("SlopeLean", want, true) end
    elseif owner == "SlopeLean" then
        Anim.clearPose()
    end
end

local function leanFor(grade)
    local _, current = Anim.pose()
    if grade > DEAD then return "down" end
    if grade < -DEAD then return "up" end
    -- hysteresis: hold the lean until clearly flat
    if current == "down" and grade > LEAN_OFF then return "down" end
    if current == "up" and grade < -LEAN_OFF then return "up" end
    return nil
end

-- From main.lua's onUpdate, every frame: one add and one compare unless due.
-- `stateName` is a function, asked only when a check is due.
function Slope.tick(dt, stateName)
    acc = acc + dt
    if acc < INTERVAL - 1e-4 then return end   -- 15 x 1/60 sums to just under 0.25
    local span = acc
    acc = 0
    local st = stateName
    if type(st) == 'function' then st = st() end
    local idle = st == "Idle"
    local measurable = idle or st == "Slide"
    local on = enabled()
    if not on and share == 0 then valid = false; return end
    Slope.checks = Slope.checks + 1

    local p = mwSelf.position
    local grounded = types.Actor.isOnGround(mwSelf)
    -- in the air or mid-move: hold it, but only for HOLD (sliding on a slab
    -- too steep to stand on reads as off the ground for as long as it lasts)
    local target = share
    if not (grounded and measurable) then
        held = held + span
        if held > HOLD then target = 0 end
    else
        held = 0
    end
    local grade = 0
    local reading = false   -- a usable sample this check
    if not on then
        target = 0
    elseif grounded and measurable then
        target = 0
        if valid then
            local dx, dy = p.x - x0, p.y - y0
            local moved = math.sqrt(dx * dx + dy * dy)
            local run = types.Actor.getRunSpeed(mwSelf) * span
            local fwd = mwSelf.rotation:apply(util.vector3(0, 1, 0))
            local along = dx * fwd.x + dy * fwd.y
            -- sliding back down while facing up the slope is not running downhill
            if along > AHEAD * moved and moved > MIN_MOVE * run and moved < MAX_MOVE * run then
                reading = true
                grade = (z0 - p.z) / moved      -- + downhill
                if grade > DEAD then
                    target = downTarget(grade)
                elseif grade < -DEAD then
                    target = -math.min(MAX_UP, GAIN_UP * (-grade - DEAD))
                end
            end
        end
    end
    -- In the Slide a check without a reading keeps the last one: the stagger
    -- clips' root motion stalls the player for ~0.3 s each cycle (authored),
    -- and a check landing in it is not flat ground.
    if reading then noRead = 0 else noRead = noRead + span end
    if st == "Slide" and on and grounded and not reading and noRead <= NO_READ_HOLD then
        grade = Slope.grade
        target = share
        x0, y0, z0 = p.x, p.y, p.z
        valid = true
        apply(toward(share, target))
        return
    end
    Slope.grade = grade
    if grade >= STEEP then
        steepTime = steepTime + span
        steepRun = steepRun + 1
    else
        steepTime = math.max(0, steepTime - 2 * span)
        steepRun = 0
    end
    Slope.severity = math.min(1, steepCurve(grade) + RAMP * steepTime)
    x0, y0, z0 = p.x, p.y, p.z
    valid = grounded and measurable
    apply(toward(share, target))

    if idle then
        if on and steepRun >= STEEP_CHECKS and Settings.slopeStagger() and Slope.enterSlide
           and slideClipsFit() and Slope.enterSlide() then
            return
        end
        lean(on and grounded and leanFor(grade) or nil)
    end
end

-- Switched off, or FLOW stood down: give everything back now.
function Slope.reset()
    share = 0
    local boost = Owned.held('attributes', 'speed')
    local pen = Owned.held('damage', 'speed')
    if boost ~= 0 then Owned.attribute('speed', -boost) end
    if pen ~= 0 then Owned.attributeDamage('speed', -pen) end
    valid = false
    steepTime, steepRun, Slope.severity = 0, 0, 0
    if Anim.pose() == "SlopeLean" then Anim.clearPose() end
end

function Slope.state()
    local owner, variant = Anim.pose()
    return string.format('share %+.2f grade %+.2f sev %.2f boost %d pen %d checks %d pose %s', share, Slope.grade,
        Slope.severity, Owned.held('attributes', 'speed'), Owned.held('damage', 'speed'), Slope.checks,
        owner and (owner .. ':' .. tostring(variant)) or '-')
end

return Slope
