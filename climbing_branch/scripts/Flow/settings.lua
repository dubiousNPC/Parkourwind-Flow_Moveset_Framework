---@omw-context player
-- Settings page and read cache.
local async = require("openmw.async")
local I = require("openmw.interfaces")
local storage = require("openmw.storage")

local MOD_ID = "FLOW_AMF"
local SETTINGS_KEY = "Settings" .. MOD_ID

-- Sliders: SuperSettingsRenderers' SuperSlider6, bundled (MENU script in
-- FLOW_AMF.omwscripts; a copy from SuperSettingsRenderers itself has the same
-- path and simply wins). It registers in the menu context, before any game
-- loads, and flags itself in the session-only "InstalledSettingsRenderers"
-- section. Without it (file removed), the engine's number field: an unknown
-- renderer would stop the whole settings page from drawing.
local HAVE_SLIDER = storage.playerSection("InstalledSettingsRenderers"):get("SuperSlider6") == true

-- One argument table per setting: SuperSlider6 tells its sliders apart by it.
local function numberSetting(def)
    if HAVE_SLIDER then
        def.renderer = "SuperSlider6"
        def.argument = {
            min = def.min, max = def.max, step = def.step,
            default = def.default, showDefaultMark = true,
            showResetButton = true, tinyReset = true,
            unit = def.unit or "",
            minLabel = def.minLabel, maxLabel = def.maxLabel,
        }
    else
        def.renderer = "number"
        def.argument = { min = def.min, max = def.max, integer = def.integer }
    end
    def.min, def.max, def.step, def.unit, def.integer, def.minLabel, def.maxLabel = nil, nil, nil, nil, nil, nil, nil
    return def
end

I.Settings.registerPage({
    key = MOD_ID,
    l10n = MOD_ID,
    name = "FLOW Movement",
    description = "Advanced Movement Framework Configuration"
})

I.Settings.registerGroup({
    key = SETTINGS_KEY,
    page = MOD_ID,
    l10n = MOD_ID,
    name = "SettingsFLOW_AMF",
    permanentStorage = false,
    settings = {
        {
            key = "modEnabled",
            name = "Enable FLOW",
            description = "Master switch. When off, FLOW does nothing at all - no raycasts, no state tracking, pure vanilla movement.",
            default = true, renderer = "checkbox"
        },
        {
            key = "disableInInteriors",
            name = "Disable Indoors",
            description = "When on, FLOW is inactive inside interior cells. Interiors with a sky (Mournhold's districts) count as outdoors.",
            default = false, renderer = "checkbox"
        },
        {
            key = "debugMode",
            name = "Debug HUD",
            description = "Shows the live state/sensor readout on screen and turns on FLOW's log lines. Off: FLOW writes nothing to the log at all. Off by default - the HUD redraws ten times a second, and also forces the sensor to resolve object names it otherwise wouldn't need. Leave off unless diagnosing something.",
            default = false, renderer = "checkbox"
        },
        {
            key = "debugHudLock",
            name = "Lock Debug HUD Position",
            description = "Off: drag the Debug HUD with the left mouse button whenever the cursor is shown (open any menu, e.g. the inventory). On: it stays put and never takes a click.",
            default = false, renderer = "checkbox"
        },
        {
            key = "debugHudX",
            name = "Debug HUD X",
            description = "Left edge in pixels. -1: the default spot. Dragging the HUD sets this.",
            default = -1, renderer = "number", argument = { integer = true, min = -1 }
        },
        {
            key = "debugHudY",
            name = "Debug HUD Y",
            description = "Bottom edge in pixels. -1: the default spot. Dragging the HUD sets this.",
            default = -1, renderer = "number", argument = { integer = true, min = -1 }
        },
    }
})

local STATES_KEY = SETTINGS_KEY .. "States"

I.Settings.registerGroup({
    key = STATES_KEY,
    page = MOD_ID,
    l10n = MOD_ID,
    name = "SettingsFLOW_AMF_States",
    permanentStorage = false,
    settings = {
        {
            key = "grabOnTap",
            name = "Automatic Mantling",
            description = "On: a jump you started keeps reaching for ledges for the whole flight while you hold forward. Off: only while jump is held, as before.",
            default = true, renderer = "checkbox"
        },
        {
            key = "needMovement",
            name = "Vault and Mantle Need Movement",
            description = "On: Vault and Mantle only start while you are moving (any direction but back). Jumping on the spot in front of a wall is just a jump.",
            default = true, renderer = "checkbox"
        },
        {
            key = "backDismount",
            name = "Back Lets Go of a Ledge",
            description = "On: holding [Back] lets go and drops from a Ledge Hang. Back with a quick Jump press still kicks off the wall. Sneak drops as well, either way.",
            default = true, renderer = "checkbox"
        },
        {
            key = "stateVault",
            name = "Vault",
            description = "Hurdling knee-to-waist-height obstacles. Turning this and Mantle off also stops the forward obstacle scan.",
            default = true, renderer = "checkbox"
        },
        {
            key = "stateMantle",
            name = "Mantle",
            description = "Climbing onto waist-to-head-height surfaces. Also used to climb up from a ledge hang - with this off, hanging still works but you cannot pull yourself over the top.",
            default = true, renderer = "checkbox"
        },
        {
            key = "stateLedgeHang",
            name = "Ledge Hang",
            description = "Catching overhead ledges in mid-air while holding jump. Turning this off also removes the per-frame ledge probe while airborne, and makes Shimmy and Wall Boost unreachable.",
            default = true, renderer = "checkbox"
        },
        {
            key = "stateWallJump",
            name = "Wall Jump",
            description = "Mid-air timed jump against a wall. Then a Ledge Hang or Mantle can catch the higher ledge. Hold forward into the wall (or look up at it). The dearest and riskiest move. Once per jump.",
            default = true, renderer = "checkbox"
        },
        {
            key = "stateShimmy",
            name = "Shimmy",
            description = "Strafe sideways along a ledge you are hanging from. Requires Ledge Hang.",
            default = true, renderer = "checkbox"
        },
        {
            key = "stateWallBoost",
            name = "Wall Boost",
            description = "From a ledge hang or shimmy, a strafe key plus a jump press launches away from the wall at an angle, boosted by Acrobatics. Requires Ledge Hang.",
            default = true, renderer = "checkbox"
        },
        {
            key = "stateRoll",
            name = "Landing Roll",
            description = "Tapping jump with forward held just before landing does a roll with boosted Acrobatics. Turning this off also skips the ground-height probe that arming the roll would cast.",
            default = true, renderer = "checkbox"
        },
        {
            key = "stateLadder",
            name = "Ladder Climb",
            description = "Climbing statics recognised as ladders. Turning this off also skips the forward probe that looks for them.",
            default = true, renderer = "checkbox"
        },
        {
            key = "stateClimb",
            name = "Wall Climbing",
            description = "Free climbing on any steep surface: press the Climb key facing a wall, then move with the movement keys. Third person for the climb. At a ledge the Ledge Hang and the Mantle take over. See the Climbing group for the key.",
            default = true, renderer = "checkbox"
        },
        {
            key = "stateSkydive",
            name = "Skydive",
            description = "A long enough fall from a long enough height goes into a skydive, with Acrobatics heavily boosted and the animation steering on the movement keys. Press jump to cancel.",
            default = true, renderer = "checkbox"
        },
    }
})

local CLIMB_KEY = SETTINGS_KEY .. "Climb"

I.Settings.registerGroup({
    key = CLIMB_KEY,
    page = MOD_ID,
    l10n = MOD_ID,
    name = "SettingsFLOW_AMF_Climb",
    permanentStorage = false,
    settings = {
        {
            key = "climbKey",
            name = "Climb Key",
            description = "Press facing a climbable wall to take hold of it; press again on the wall to let go. Sneak lets go as well. In a Ledge Hang, it goes from the ledge onto the wall under it.",
            default = "key_G", renderer = "select",
            argument = {
                l10n = MOD_ID,
                items = { "key_G", "key_F", "key_V", "key_C", "key_B", "key_X", "key_LeftAlt", "key_None" },
            },
        },
        {
            key = "jumpDetaches",
            name = "Jump Lets Go of a Wall",
            description = "On: pressing Jump while climbing lets go of the wall.",
            default = true, renderer = "checkbox"
        },
        {
            key = "climbOver",
            name = "Climb Over Ledges",
            description = "On: climbing up to a ledge goes straight over it. Off: at a ledge that can be climbed, the climb stops in a Ledge Hang first; Jump climbs up from there, and the Climb key goes back onto the wall.",
            default = true, renderer = "checkbox"
        },
        {
            key = "jumpGrab",
            name = "Jump Takes Hold of a Wall",
            description = "On: Jump pressed in the air facing a wall takes hold of it, and so does a jump off the ground with Forward held into a wall, at the top of the jump. A vault, a mantle, a ledge and a wall jump come first.",
            default = true, renderer = "checkbox"
        },
        numberSetting({
            key = "fatigueDrain",
            name = "Climbing Fatigue (per second)",
            description = "Fatigue taken each second while moving on a wall, at Acrobatics 50 carrying nothing. Skill, load and Fatigue Cost scale it as they do a move's cost. Fatigue does not come back while on a wall. At none left the grip is lost. 0 makes climbing free.",
            default = 8.0, min = 0.0, max = 30.0, step = 0.5
        }),
        numberSetting({
            key = "exhaustedCooldown",
            name = "Exhaustion Recovery (seconds)",
            description = "After the grip is lost to exhaustion, no wall can be taken hold of for this long, and not before 15% of the fatigue bar is back.",
            default = 1.5, min = 0.0, max = 6.0, step = 0.1, unit = " s"
        }),
        {
            key = "showClimbBar",
            name = "Show Climbing Fatigue Bar",
            description = "A small fatigue bar beside the character while climbing, and while too exhausted to take hold again.",
            default = true, renderer = "checkbox"
        },
        numberSetting({
            key = "climbSpeed",
            name = "Climb Speed",
            description = "Units per second along the wall.",
            default = 125, min = 60, max = 220, step = 5
        }),
        {
            key = "skillSpeedBonus",
            name = "Skill Changes Climb Speed",
            description = "On: Acrobatics and Athletics set the climb speed, from 0.85 times at no skill to 1.25 times at 100.",
            default = true, renderer = "checkbox"
        },
        numberSetting({
            key = "maxOverhangDeg",
            name = "Steepest Overhang (degrees)",
            description = "How far past vertical a wall may lean and still be climbed.",
            default = 16, min = 0, max = 35, step = 1
        }),
        {
            key = "autoCornerWrap",
            name = "Climb Round Corners",
            description = "On: moving sideways past an outer corner goes round it onto the next face.",
            default = true, renderer = "checkbox"
        },
        {
            key = "steerMode",
            name = "Steering",
            description = "Facing the wall: the body keeps facing the wall and moves sideways along it. Turning: the body turns the way it moves.",
            default = "steer_wallFace", renderer = "select",
            argument = { l10n = MOD_ID, items = { "steer_wallFace", "steer_yawOnly" } },
        },
        {
            key = "animProfile",
            name = "Climbing Animation",
            description = "Full body (default): the whole climb clip; FLOW is meant to be played with 'player movement ignores animation = true' in the engine's settings (if the clips stop the climb with it off, FLOW goes back to Hybrid for the session). Hybrid: arms and torso climb, the legs follow the engine's movement. None: no climb clips.",
            default = "anim_fullbody", renderer = "select",
            argument = { l10n = MOD_ID, items = { "anim_hybrid", "anim_fullbody", "anim_none" } },
        },
        {
            key = "fpTiltCap",
            name = "First Person: Body Tilt",
            description = "Experimental. Off: the body points straight along the climb, and in first person the arms (which turn with the body, not the view) point up out of sight on a vertical wall. 30 or 45 degrees: in first person the body tilts only that far and presses into the wall, which turns the push into the climb, so the arms stay in front of you. Needs more Levitate. Tested on vertical walls; on sloped walls, trim and overhangs the speed and the hold can differ.",
            default = "tilt_off", renderer = "select",
            argument = { l10n = MOD_ID, items = { "tilt_off", "tilt_30", "tilt_45" } },
        },
    }
})

local CHALLENGE_KEY = SETTINGS_KEY .. "Challenge"

I.Settings.registerGroup({
    key = CHALLENGE_KEY,
    page = MOD_ID,
    l10n = MOD_ID,
    name = "SettingsFLOW_AMF_Challenge",
    permanentStorage = false,
    settings = {
        {
            key = "skillChecks",
            name = "Stumbles",
            description = "A move can end in a stumble, a critical failure. The chance is small on a full fatigue bar and rises steeply as it empties; good Luck lowers it, carrying weight raises it. Wall Jump is the riskiest, Shimmy the safest. Ledge Hang, Landing Roll, Ladder Climb and Skydive never stumble.",
            default = true, renderer = "checkbox"
        },
        numberSetting({
            key = "skillDifficulty",
            name = "Stumble Chance",
            description = "Scales the chance of a stumble, and how hard a long fall is to land. 0 never stumbles.",
            default = 1.0, min = 0.0, max = 3.0, step = 0.05
        }),
        numberSetting({
            key = "staminaScale",
            name = "Fatigue Cost",
            description = "Scales the fatigue every move takes. Acrobatics sets the cost (Agility counts half): it halves from Acrobatics 50 to 100. Carrying weight raises it, up to double at full encumbrance. 0 makes every move free.",
            default = 1.0, min = 0.0, max = 3.0, step = 0.05
        }),
        {
            key = "lowStaminaDenies",
            name = "Low Stamina Denies Maneuvers",
            description = "On: a move you have not got the fatigue for does not happen. Off: it happens anyway, emptying the bar, and low fatigue only makes a stumble likelier (never certain).",
            default = false, renderer = "checkbox"
        },
        numberSetting({
            key = "skydiveWindup",
            name = "Skydive Windup (seconds)",
            description = "How long the skydive entry takes before release. The clip runs 5.5 seconds from its start key to its release key, longer than any fall here, so it is played faster to fit.",
            default = 3.0, min = 0.5, max = 10.0, step = 0.1, unit = " s"
        }),
    }
})

local REACH_KEY = SETTINGS_KEY .. "Reach"

I.Settings.registerGroup({
    key = REACH_KEY,
    page = MOD_ID,
    l10n = MOD_ID,
    name = "SettingsFLOW_AMF_Reach",
    permanentStorage = false,
    settings = {
        numberSetting({
            key = "reachScale",
            name = "Reach",
            description = "How far ahead FLOW looks for something to vault, mantle or catch,",
            default = 1.0, min = 0.75, max = 1.5, step = 0.05, unit = "x", minLabel = "Short", maxLabel = "Long"
        }),
        numberSetting({
            key = "climbHeightScale",
            name = "Climb Height",
            description = "How high a Mantle and a ledge catch reach.",
            default = 1.0, min = 0.85, max = 1.15, step = 0.01, unit = "x", minLabel = "Low", maxLabel = "High"
        }),
        numberSetting({
            key = "skydiveMinHeight",
            name = "Skydive Minimum Height",
            description = "How much clear air there must be below you, in game units, before a fall turns into a skydive.",
            default = 1200, min = 600, max = 3000, step = 50, integer = true
        }),
    }
})

local FEEL_KEY = SETTINGS_KEY .. "Feel"

I.Settings.registerGroup({
    key = FEEL_KEY,
    page = MOD_ID,
    l10n = MOD_ID,
    name = "SettingsFLOW_AMF_Feel",
    permanentStorage = false,
    settings = {
        {
            key = "soundEnabled",
            name = "Move Sounds",
            description = "A sound for each move: vault, mantle, roll, wall jump, each hand on a ledge, letting go, and a stumble's fall.",
            default = true, renderer = "checkbox"
        },
        numberSetting({
            key = "soundVolume",
            name = "Move Sound Volume",
            description = "Volume of the move sounds, on top of the game's effects volume.",
            default = 0.8, min = 0.0, max = 1.0, step = 0.05
        }),
        {
            key = "soundDeny",
            name = "Denied Move Sound",
            description = "Plays a sound when a climb up from a ledge hang is refused, and when the Climb key is pressed at a wall while too exhausted to take hold of it.",
            default = false, renderer = "checkbox"
        },
        {
            key = "cameraTilt",
            name = "Camera Tilt",
            description = "First person only.",
            default = true, renderer = "checkbox"
        },
        {
            key = "slopeMomentum",
            name = "Slope Momentum",
            description = "Running downhill builds speed a little at a time and leans you back; running uphill slows you a little and leans you forward. Checked a few times a second, no extra rays.",
            default = true, renderer = "checkbox"
        },
        {
            key = "ladderRootMotion",
            name = "Ladder: Root-Motion Climb (prototype)",
            description = "The engine climbs you up the ladder's own tilt with the root-motion climb clips (Levitate, the body pitched to the ladder), in first or third person; your view stays yours. Beast races keep the scripted climb. Jump lets go; Jump with left or right hops off to that side.",
            default = true, renderer = "checkbox"
        },
        {
            key = "slopeStagger",
            name = "Steep Slopes: Stagger and Skid",
            description = "With Slope Momentum on: running down very steep ground staggers, faster and harder the longer and steeper it goes, and ends in a skid (Jump or Sneak to stop it). Each step up can stumble you into a fall. Not for beast races yet.",
            default = true, renderer = "checkbox"
        },
    }
})

local section = storage.playerSection(SETTINGS_KEY)
local statesSection = storage.playerSection(STATES_KEY)
local challengeSection = storage.playerSection(CHALLENGE_KEY)

local cache = {}

section:subscribe(async:callback(function()
    cache = {}
end))

local function get(key, default)
    local v = cache[key]
    if v == nil then
        v = section:get(key)
        if v == nil then v = default end
        cache[key] = v
    end
    return v
end

local stateCache = {}

statesSection:subscribe(async:callback(function()
    stateCache = {}
end))

local reachSection = storage.playerSection(REACH_KEY)
local reachCache = {}
reachSection:subscribe(async:callback(function()
    reachCache = {}
end))
-- read once per change; clamped, since storage can hold anything a script set
local function reachValue(key, default, lo, hi)
    local v = reachCache[key]
    if v == nil then
        v = reachSection:get(key)
        if type(v) ~= "number" then v = default end
        v = math.min(hi, math.max(lo, v))
        reachCache[key] = v
    end
    return v
end

local feelSection = storage.playerSection(FEEL_KEY)
local feelCache = {}
feelSection:subscribe(async:callback(function()
    feelCache = {}
end))
local function feel(key, default)
    local v = feelCache[key]
    if v == nil then
        v = feelSection:get(key)
        if v == nil or type(v) ~= type(default) then v = default end
        feelCache[key] = v
    end
    return v
end

local challengeCache = {}

challengeSection:subscribe(async:callback(function()
    challengeCache = {}
end))

local function challenge(key, default)
    local v = challengeCache[key]
    if v == nil then
        v = challengeSection:get(key)
        if v == nil then v = default end
        challengeCache[key] = v
    end
    return v
end

-- Climbing (states/climb.lua). One table, rebuilt when a setting changes.
-- The defaults are the standalone BOTW Climbing mod's, tuned in the game.
local climbSection = storage.playerSection(CLIMB_KEY)
local CLIMB_DEFAULTS = {
    climbKey = "key_G",
    jumpDetaches = true,
    climbOver = true,
    jumpGrab = true,
    fatigueDrain = 8.0,        -- fatigue/s while moving, before skill and load
    exhaustedCooldown = 1.5,   -- s
    showClimbBar = true,
    climbSpeed = 125,          -- units/s along the wall
    skillSpeedBonus = true,    -- 0.85x at no skill to 1.25x at 100 (Acrobatics and Athletics)
    maxOverhangDeg = 16,       -- how far past vertical a wall may lean
    autoCornerWrap = true,     -- round an outer corner when moving sideways past it
    steerMode = "steer_wallFace",
    animProfile = "anim_fullbody",
    fpTiltCap = "tilt_off",
}
local climbCfg = nil
climbSection:subscribe(async:callback(function()
    climbCfg = nil
end))
local function climbValue(key, lo, hi)
    local d = CLIMB_DEFAULTS[key]
    local v = climbSection:get(key)
    if type(v) ~= type(d) then v = d end
    if lo then v = math.min(hi, math.max(lo, v)) end
    return v
end
local function climb()
    if climbCfg then return climbCfg end
    local overhang = climbValue("maxOverhangDeg", 0, 35)
    climbCfg = {
        climbKey = climbValue("climbKey"),
        jumpDetaches = climbValue("jumpDetaches"),
        climbOver = climbValue("climbOver"),
        jumpGrab = climbValue("jumpGrab"),
        fatigueDrain = climbValue("fatigueDrain", 0, 30),
        exhaustedCooldown = climbValue("exhaustedCooldown", 0, 6),
        showClimbBar = climbValue("showClimbBar"),
        climbSpeed = climbValue("climbSpeed", 40, 300),
        skillSpeedBonus = climbValue("skillSpeedBonus"),
        maxOverhangDeg = overhang,
        -- the lowest normal.z a climbable wall may have (negative: overhanging)
        minWallNz = -math.sin(math.rad(overhang)),
        autoCornerWrap = climbValue("autoCornerWrap"),
        steerYawOnly = climbValue("steerMode") == "steer_yawOnly",
        animProfile = climbValue("animProfile"),
        -- first person: the body's tilt at most this (radians), or nil
        fpTiltCap = ({ tilt_30 = math.rad(30), tilt_45 = math.rad(45) })[climbValue("fpTiltCap")],
    }
    return climbCfg
end

local STATE_KEYS = {
    Climb     = "stateClimb",
    Vault     = "stateVault",
    Mantle    = "stateMantle",
    LedgeHang = "stateLedgeHang",
    Shimmy    = "stateShimmy",
    WallBoost = "stateWallBoost",
    Roll      = "stateRoll",
    Ladder    = "stateLadder",
    Skydive   = "stateSkydive",
    WallJump  = "stateWallJump",
}

local function stateEnabled(name)
    local key = STATE_KEYS[name]
    if not key then return true end

    local v = stateCache[key]
    if v == nil then
        v = statesSection:get(key)
        if v == nil then v = true end
        stateCache[key] = v
    end
    return v
end

return {
    modEnabled = function() return get("modEnabled", true) end,
    disableInInteriors = function() return get("disableInInteriors", false) end,
    debugMode = function() return get("debugMode", false) end,
    debugHudLock = function() return get("debugHudLock", false) end,
    debugHudPos = function() return get("debugHudX", -1), get("debugHudY", -1) end,
    setDebugHudPos = function(x, y)
        section:set("debugHudX", math.floor(x))
        section:set("debugHudY", math.floor(y))
    end,
    backDismount = function()
        local v = stateCache.backDismount
        if v == nil then
            v = statesSection:get("backDismount")
            if v == nil then v = true end
            stateCache.backDismount = v
        end
        return v
    end,

    needMovement = function()
        local v = stateCache.needMovement
        if v == nil then
            v = statesSection:get("needMovement")
            if v == nil then v = true end
            stateCache.needMovement = v
        end
        return v
    end,

    grabOnTap = function()
        local v = stateCache.grabOnTap
        if v == nil then
            v = statesSection:get("grabOnTap")
            if v == nil then v = true end
            stateCache.grabOnTap = v
        end
        return v
    end,

    skillChecks = function() return challenge("skillChecks", true) end,
    skillDifficulty = function() return challenge("skillDifficulty", 1.0) end,
    staminaScale = function() return challenge("staminaScale", 1.0) end,
    lowStaminaDenies = function() return challenge("lowStaminaDenies", false) end,
    skydiveWindup = function() return challenge("skydiveWindup", 3.0) end,

    -- Distances (multipliers, and a height in units)
    reachScale = function() return reachValue("reachScale", 1.0, 0.75, 1.5) end,
    climbHeightScale = function() return reachValue("climbHeightScale", 1.0, 0.85, 1.15) end,
    skydiveMinHeight = function() return reachValue("skydiveMinHeight", 1200, 600, 3000) end,
    REACH_SCALE_MAX = 1.5,

    -- Sound and camera
    soundEnabled = function() return feel("soundEnabled", true) end,
    soundVolume = function() return math.min(1, math.max(0, feel("soundVolume", 0.8))) end,
    soundDeny = function() return feel("soundDeny", false) end,
    cameraTilt = function() return feel("cameraTilt", true) end,
    slopeMomentum = function() return feel("slopeMomentum", true) end,
    slopeStagger = function() return feel("slopeStagger", true) end,
    ladderRootMotion = function() return feel("ladderRootMotion", true) end,

    stateEnabled = stateEnabled,
    climb = climb,
}