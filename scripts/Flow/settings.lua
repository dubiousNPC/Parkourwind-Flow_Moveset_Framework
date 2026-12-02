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
            description = "Shows the live state/sensor readout on screen. Off by default - the HUD redraws ten times a second, and also forces the sensor to resolve object names it otherwise wouldn't need. Leave off unless diagnosing something.",
            default = false, renderer = "checkbox"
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
            key = "grabOnTap",
            name = "Automatic Mantling",
            description = "On: a jump you started keeps reaching for ledges for the whole flight while you hold forward. Off: only while jump is held, as before.",
            default = true, renderer = "checkbox"
        },
        {
            key = "backDismount",
            name = "Back Lets Go of a Ledge",
            description = "On: holding Back (S, or the stick pulled back) lets go and drops from a Ledge Hang. Back with a quick Jump press still kicks off the wall. Sneak drops as well, either way.",
            default = true, renderer = "checkbox"
        },
        {
            key = "stateWallJump",
            name = "Wall Jump",
            description = "Mid-air timed jump against a wall. Then a Ledge Hang or Mantle can catch the higher ledge. A hard skill check. Once per jump.",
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
            key = "stateSkydive",
            name = "Skydive",
            description = "A long enough fall from a long enough height goes into a skydive, with Acrobatics heavily boosted and the animation steering on the movement keys. Press jump to cancel.",
            default = true, renderer = "checkbox"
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
            name = "Skill Checks",
            description = "Measure Acrobatics, Agility and remaining fatigue against each move (a fixed threshold, not a dice roll). A failed check never blocks the move, instead the landing becomes a stumble. Ledge Hang, Landing Roll, Ladder Climb and Skydive are never checked.",
            default = true, renderer = "checkbox"
        },
        numberSetting({
            key = "skillDifficulty",
            name = "Skill Check Threshold",
            description = "Scales every move's difficulty. 0.5 is half as demanding, 2.0 twice. At 0 every check passes.",
            default = 1.0, min = 0.0, max = 3.0, step = 0.05
        }),
        numberSetting({
            key = "staminaScale",
            name = "Fatigue Cost",
            description = "Scales the fatigue every move spends; carrying more raises it, up to double at full encumbrance. 0 stops the spending. Fatigue is never a gate on its own - an empty bar lowers the skill check, it does not take the move away.",
            default = 1.0, min = 0.0, max = 3.0, step = 0.05
        }),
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

local STATE_KEYS = {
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
    backDismount = function()
        local v = stateCache.backDismount
        if v == nil then
            v = statesSection:get("backDismount")
            if v == nil then v = true end
            stateCache.backDismount = v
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
    skydiveWindup = function() return challenge("skydiveWindup", 3.0) end,

    -- Distances (multipliers, and a height in units)
    reachScale = function() return reachValue("reachScale", 1.0, 0.75, 1.5) end,
    climbHeightScale = function() return reachValue("climbHeightScale", 1.0, 0.85, 1.15) end,
    skydiveMinHeight = function() return reachValue("skydiveMinHeight", 1200, 600, 3000) end,
    REACH_SCALE_MAX = 1.5,

    stateEnabled = stateEnabled,
}