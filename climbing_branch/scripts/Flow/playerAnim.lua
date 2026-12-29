---@omw-context player
-- Animation controller. The only file where group names appear.
local self = require('openmw.self')
local animation = require('openmw.animation')
local types = require('openmw.types')
local camera = require('openmw.camera')
local I = require('openmw.interfaces')

local Anim = {}

local AnimPriority = require('scripts/Flow/core/anim_priority')
local CamTilt = require('scripts/Flow/core/cam_tilt')
local Settings = require('scripts/Flow/settings')
local Log = require('scripts/Flow/core/log')
local PRIORITY_FLOW       = AnimPriority.FLOW
local PRIORITY_FLOW_MAJOR = AnimPriority.FLOW_MAJOR
local PRIORITY_SCRIPTED   = AnimPriority.FLOW_SCRIPTED
local PRIORITY_LEAN       = AnimPriority.LEAN
local PRIORITY_CLIMB      = AnimPriority.CLIMB

-- Set by states/climb.lua before it asks for a clip: the playback speed (it
-- follows the climb speed) and which priorities the clip plays at.
Anim.climb = { speed = 1, profile = "anim_hybrid", finishRate = 1 }
local function climbPriority()
    return Anim.climb.profile == "anim_fullbody" and PRIORITY_FLOW_MAJOR or PRIORITY_CLIMB
end

-- Fall clips: chosen by the authored layout (core/fall_plan.lua); the
-- measured manifest (core/fall_clips.lua) supplies their lengths.
local FallClips = require('scripts/Flow/core/fall_clips')
local FallPlan = require('scripts/Flow/core/fall_plan')
local clipLength = {}
for _, c in ipairs(FallClips) do clipLength[c.group] = c.dur end
local DEFAULT_CLIP_LENGTH = 1.667

local GROUPS = {
    Vault     = { group = { "pwvault1", "pwvault2", "pwvault3" }, speed = .8,
        -- the first-person camera tilt that goes with each clip (core/cam_tilt.lua)
        camTilt = { pwvault1 = "vault_left", pwvault2 = "vault_ahead", pwvault3 = "vault_right" },
        priority = PRIORITY_FLOW,
        blendMask = animation.BLEND_MASK.All,
        startKey = "start",
        stopKey = "stop",
    },
    Mantle    = { group = { "pwmantle1", "pwmantle2", "pwmantle3" }, speed = .7,
        priority = PRIORITY_FLOW_MAJOR,
        blendMask = animation.BLEND_MASK.All,
        startKey = "start",
        stopKey = "stop",
    },
    -- The hang pose: FLOW's own pwwallhangidle1 (2026-12-28 set; renamed so
    -- Rope Arrow's pwwallhangidle no longer replaces it), the first-person
    -- skeleton's pwwallhangidle. `first`: the first one this skeleton has.
    LedgeHang = {
        group = { "pwwallhangidle1", "pwwallhangidle", first = true }, speed = .7,  -- looping hang pose
        priority = PRIORITY_FLOW_MAJOR,
        blendMask = animation.BLEND_MASK.All,
        startKey = "start",
        stopKey = "stop",
    },

    -- The climb's clips: botwclimb.kf on every skeleton, first person's too
    -- (the third-person files, copied: they play on the first-person arms).
    -- "anim_fullbody" puts the whole body in the clip; it needs "player
    -- movement ignores animation = true" (see CLIMB).
    -- Up: the 2026-12-28 climb pair, right hand then left (pwclimb1r /
    -- pwclimb1l, xParkourwind2CLIMBING1root.kf), one after the other, each at
    -- the climb speed over its own linear root travel; botw_climbup where the
    -- skeleton has neither (first person).
    Climb = {
        variants = { idle = "botw_climbidle",
                     up = { "pwclimb1r", "pwclimb1l", "botw_climbup", alternate = true },
                     down = "botw_climbdown",
                     left = "botw_climbleft", right = "botw_climbright" },
        variantChain = { up = true },
        speed = function(group)
            local root = Anim.CLIMB_ROOT[group]
            if root and Anim.climb.velocity then
                return math.max(0.4, math.min(2.5, Anim.climb.velocity / root))
            end
            return Anim.climb.speed
        end,
        priority = climbPriority,
        blendMask = animation.BLEND_MASK.All,
        startKey = "start",
        stopKey = "stop",
    },
    -- The top of a climb (poses, through Anim.setPose; the state stays Climb).
    -- The hang on the ledge: the body is still, so the whole body is the
    -- clip's. Going over by the climb's own flight: the body MOVES through
    -- the engine, so the legs stay under the engine's movement clip as they
    -- do in Climb (see AnimPriority.CLIMB); played once and held at its end.
    ClimbHang = {
        group = { "pwwallhangidle1", "pwwallhangidle", first = true }, speed = .7,
        priority = PRIORITY_FLOW_MAJOR,
        blendMask = animation.BLEND_MASK.All,
        startKey = "start",
        stopKey = "stop",
    },
    -- The climb's own way over the top in two parts (2026-12-28): the pull-up
    -- while rising past the edge, then the step in onto the top. Each part's
    -- playback is fitted to its phase (Anim.climb.finishRate).
    ClimbVault = {
        variants = { rise = "pwclimbvault1", cross = "pwclimbvault2" },
        speed = function() return Anim.climb.finishRate end,
        priority = climbPriority,
        autoDisable = false,
        blendMask = animation.BLEND_MASK.All,
        startKey = "start",
        stopKey = "stop",
    },
    ClimbMantle = {
        group = { "pwmantle1", "pwmantle2", "pwmantle3" },
        speed = function() return Anim.climb.finishRate end,
        priority = climbPriority,
        autoDisable = false,
        blendMask = animation.BLEND_MASK.All,
        startKey = "start",
        stopKey = "stop",
    },

    -- up/down/idle: the backend tween's clips (no root motion); rup/rdown/ridle:
    -- the root-motion set (xrootCLIMB.kf), timed to the climb speed by the
    -- Ladder state (Anim.setPlaybackSpeed on its probes).
    -- 2026-12-28: the third-person skeletons have pwladder* again
    -- (xParkourwind2CLIMBroot.kf, linear root: up +200 Y per 2.833 s, down
    -- -198 Y per 2.667 s, backward as the root climb wants); first person
    -- keeps dbsladder* (xrootCLIMB.kf), whose root lets it climb with
    -- "player movement ignores animation" off too. The root set is played at
    -- the climb speed over the clip's own root speed (Anim.LADDER_ROOT).
    Ladder = {
        variants = { up = "pwladderup", down = "pwladderdwn", idle = "pwladderidle",
                     rup = { "dbsladderup", "pwladderup", first = true },
                     rdown = { "dbsladderdwn", "pwladderdwn", first = true },
                     ridle = { "dbsladderidle", "pwladderidle", first = true } },
        variantSpeed = {
            rup = function(group) return 110 / (Anim.LADDER_ROOT[group] or 70.6) end,
            rdown = function(group) return 110 / (Anim.LADDER_ROOT[group] or 75.0) end,
        },
        speed = 1,
        priority = PRIORITY_FLOW_MAJOR,
        blendMask = animation.BLEND_MASK.All,
        startKey = "start",
        stopKey = "stop",
    },

    -- The descent on the torso and arms only, the engine's own legs carrying
    -- the body (WalkBack while levitating, at the flying speed): the Ladder's
    -- fallback when dbsladderdwn's root travels forward and would climb.
    LadderUpper = {
        variants = { down = { "dbsladderdwn", "pwladderdwn", first = true } },
        speed = 1,
        priority = PRIORITY_FLOW_MAJOR,
        blendMask = animation.BLEND_MASK.UpperBody,
        startKey = "start",
        stopKey = "stop",
    },

    -- pwshimmyl2 / r2: FLOW's own (2026-12-28 set); pwshimmy1l / 1r: first person.
    Shimmy = {
        variants = { left = { "pwshimmyl2", "pwshimmy1l", "pwshimmyl1", first = true },
                     right = { "pwshimmyr2", "pwshimmy1r", "pwshimmyr1", first = true } },
        speed = 1,
        priority = PRIORITY_FLOW_MAJOR,
        blendMask = animation.BLEND_MASK.All,
        startKey = "start",
        stopKey = "stop",
    },

    WallBoost = {
        variants = { left = "pwboostbkl", right = "pwboostbkr" },
        speed = 1,
        priority = PRIORITY_FLOW_MAJOR,
        blendMask = animation.BLEND_MASK.All,
        startKey = "start",
        stopKey = "stop",
    },

    -- Wall jump: the brace on the pad, then the rise as an Airborne pose. The
    -- group is pwwalljump1 WITH the digit: a bare pwwalljump exists in no set.
    WallJump = {
        variants = { brace = "pwwalljump1", up = "pwboostup" },
        speed = 1,
        priority = PRIORITY_FLOW_MAJOR,
        blendMask = animation.BLEND_MASK.All,
        startKey = "start",
        stopKey = "stop",
    },

    Roll      = {
        group = "pwroll1", speed = 1,  -- one-shot landing roll
        priority = PRIORITY_FLOW_MAJOR,
        blendMask = animation.BLEND_MASK.All,
        startKey = "start",
        stopKey = "stop",
    },

    Skydive   = {
        variants = { entry = "skydive1", loop = "skydive",
                     left = "skydivel", right = "skydiver",
                     forward = "skydivefwd" },
        variantSpeed = { entry = function() return Anim.skydiveWindupSpeed() end },
        speed = 1,
        priority = PRIORITY_FLOW_MAJOR,
        blendMask = animation.BLEND_MASK.All,
        startKey = "start",
        stopKey = "stop",
    },

    -- Out-of-control fall: a clip drawn from the manifest's `air` pool by the
    -- fall's bearing
    Falling   = {
        fallPick = "air", chain = true,
        group = "dbsfall", speed = 1,
        priority = PRIORITY_FLOW,
        blendMask = animation.BLEND_MASK.All,
        startKey = "start",
        stopKey = "stop",
    },

    -- Slope lean (core/slope.lua): a still pose on the torso over the run. The
    -- torso group starts at Bip01 Spine1, so the arms keep swinging; the
    -- clips have no loop keys, so start..stop looped.
    SlopeLean = {
        variants = { up = "pwleanup", down = "pwleandwn" },
        speed = 1,
        priority = PRIORITY_LEAN,
        blendMask = animation.BLEND_MASK.Torso,
        startKey = "start",
        stopKey = "stop",
    },

    -- Running down a steep slope (states/slide.lua). Full body, so the clip's
    -- root motion carries the player whenever "player movement ignores
    -- animation" is off: playback is set to run speed / the clip's own root
    -- speed (Anim.SLIDE_ROOT), and the speed stays the Speed attribute's
    -- either way. `falling` has a malformed "falling:start" key, so it plays
    -- from its loop keys.
    Slide = {
        variants = { stagger1 = "pwstagger1", stagger2 = "pwstagger2", stagger3 = "pwstagger3",
                     skid = "pwskid1", tumble = "falling", skidout = "pwskidout" },
        variantStartKey = { tumble = "loop start" },
        variantStopKey = { tumble = "loop stop" },
        variantSpeed = {
            stagger1 = function() return Anim.slidePlayback("stagger1") end,
            stagger2 = function() return Anim.slidePlayback("stagger2") end,
            stagger3 = function() return Anim.slidePlayback("stagger3") end,
            skid = function() return Anim.slidePlayback("skid") end,
            tumble = function() return Anim.slidePlayback("tumble") end,
        },
        speed = 1,
        priority = PRIORITY_FLOW_MAJOR,
        blendMask = animation.BLEND_MASK.All,
        startKey = "start",
        stopKey = "stop",
    },

    -- "stumble" after a botched manoeuvre; "knockdown" after a skydive and
    -- "fallen" after a botched fall that showed the Falling pose
    Stumble   = {
        -- the variants are only the fallback when no sequence could be planned
        variants = { stumble = "pwfall1c", knockdown = "pwfall1b", fallen = "pwfall101c", falldown = "pwfall1c" },
        seqVariants = { stumble = true, knockdown = true, fallen = true, falldown = true },
        variantPriority = { stumble = PRIORITY_SCRIPTED, knockdown = PRIORITY_SCRIPTED, fallen = PRIORITY_SCRIPTED,
                            falldown = PRIORITY_SCRIPTED },
        speed = 1,
        priority = PRIORITY_FLOW_MAJOR,
        blendMask = animation.BLEND_MASK.All,
        startKey = "start",
        stopKey = "stop",
    },
}

local currentGroup = nil

local fallCtx = { bearing = nil, heavy = false, impact = 0 }
local fallSeq = nil       -- remaining clips of a planned landing
local lastPicked = nil    -- the air clip just played: the next draw prefers a change
local chainFirst = false  -- first clip of a Falling pose: desync with startPoint


function Anim.setFallContext(bearing, heavy, impact)
    fallCtx.bearing = bearing
    fallCtx.heavy = heavy and true or false
    fallCtx.impact = impact or 0
end

local fallProvider = nil
function Anim.setFallContextProvider(fn) fallProvider = fn end
-- One landing's context given from outside (a throw from a mount: I.Flow.thrown),
-- used by the next plan instead of the provider's. bearing in degrees off the
-- facing, or false for none (a straight fall); nil clears the override.
local fallOverride = nil
function Anim.overrideFallContext(bearing, heavy, impact)
    if bearing == nil then fallOverride = nil; return end
    fallOverride = { bearing = bearing or nil, heavy = heavy, impact = impact }
end
local function refreshFallContext()
    if fallOverride then
        local o = fallOverride
        fallOverride = nil
        Anim.setFallContext(o.bearing, o.heavy, o.impact)
        return
    end
    if fallProvider then Anim.setFallContext(fallProvider()) end
end

-- Plans the clips of a Stumble from the landing check and returns their total
-- length in seconds, or nil (nothing to play: a plain landing, or none of the
-- clips on this skeleton). landing = { outcome = "clean"|"close"|"fail"|"severe",
-- highSkill = bool }; see core/fall_plan.lua for what each plays.
-- `source` is the move whose check failed: its own stumble set (fall_plan's
-- BOTCH), drawn at random like Vault's and Mantle's clips, never the same
-- opening clip twice running.
local lastLanding = nil
function Anim.planLanding(kind, landing, source)
    refreshFallContext()
    landing = landing or { outcome = "fail" }
    -- a botch landing continues the direction of the air clip that showed
    local airDir = (kind == "stumble" or kind == "fallen") and FallPlan.dirOf(lastPicked) or nil
    lastPicked = nil
    local groups = FallPlan.landing(landing.outcome, {
        bearing = fallCtx.bearing,
        highSkill = landing.highSkill,
        fallen = (kind == "fallen"),
        skydive = (kind == "knockdown"),
        dir = airDir,
        source = (kind == "stumble") and source or nil,
        rnd = math.random,
        avoid = lastLanding,
    }, Anim.groupExists)
    if #groups == 0 then fallSeq = nil; return nil end
    if #groups > 1 or groups[1] ~= FallPlan.RECOVER then lastLanding = groups[1] end
    local seq, total = {}, 0
    for i, g in ipairs(groups) do
        local dur = clipLength[g] or DEFAULT_CLIP_LENGTH
        seq[i] = { group = g, dur = dur }
        total = total + dur
    end
    fallSeq = seq
    return total / (GROUPS.Stumble.speed or 1)
end

-- What a landing would play, without starting it (Airborne asks first, so a
-- clean ordinary landing never enters Stumble at all).
function Anim.landingGroups(kind, landing)
    refreshFallContext()
    return FallPlan.landing(landing.outcome, { bearing = fallCtx.bearing,
        highSkill = landing.highSkill, fallen = (kind == "fallen"),
        skydive = (kind == "knockdown") }, Anim.groupExists)
end

local pendingVariant = nil

local reissue = nil   -- forward declaration; defined once playGroup exists

-- Keeping FLOW's pose through a model rebuild (a first/third-person switch,
-- a race or werewolf change). The engine rebuilds the model in its world
-- update: NpcAnimation::rebuild -> forceStateUpdate -> refreshCurrentAnims
-- -> playBlendedAnimation, which calls the AnimationController handlers
-- synchronously, before the skeleton is posed for that frame. A replay made
-- here is in the first frame drawn on the new model; one made from Lua's
-- update (AnimRefresh, a timer, onUpdate) is first drawn a frame or more
-- later, which is the visible blend into the pose.
--
-- The handler sees every playBlended the engine makes for the player, so it
-- only replays when FLOW's clip was playing at the last update and is gone
-- now. Not on the camera mode: setMode and a movement start in one frame
-- make the engine play a walk over the OLD model with the new mode already
-- reported, and a mode test fires there, before the rebuild, and loses the
-- pose. Never returns false: the engine's own play goes ahead.
local alive = false        -- currentGroup was playing at the last tick
local aliveAt = nil        -- its completion then (0..1), to resume a one-shot
local aliveStep = 0        -- how far it moved over the last frame
local currentLooping = false
local playSerial, aliveSerial = 0, -1   -- which playGroup call `alive` is about
local restoring = false    -- reentry guard: our replay goes through playBlended
local viewFirst = nil      -- the view the group cache was built for
local rebuildRegistered = false
Anim.restores = 0          -- replays made inside a rebuild (tests, debug HUD)

local function firstPersonView()
    return camera.getMode() == camera.MODE.FirstPerson
end

local function onEnginePlay()
    if restoring then return end
    -- the first-person skeleton has its own groups
    local first = firstPersonView()
    if first ~= viewFirst then
        viewFirst = first
        Anim.forgetGroupAvailability()
    end
    if not alive or not currentGroup then return end
    if animation.isPlaying(self, currentGroup) then return end
    -- A one-shot that reached its end in this frame's update is not cut by
    -- the rebuild, it is over. This is how a view switch queued by the
    -- engine during a vault (upperBodyReady is false while it holds Weapon)
    -- lands: in the frame the clip ends.
    -- Two frames' worth of margin: frame times vary, and replaying the
    -- last sliver of a clip only flashes its end pose again.
    if not currentLooping and aliveAt and aliveAt + 2 * aliveStep >= 1 then
        alive = false
        return
    end
    restoring = true
    local ok, err = pcall(reissue, aliveAt)
    restoring = false
    alive = false
    if ok then
        Anim.restores = Anim.restores + 1
    else
        Log.print("[FLOW:Anim] restoring the pose after a model rebuild failed: " .. tostring(err))
    end
end

function Anim.registerRebuildRestore()
    if rebuildRegistered then return end
    local ac = I.AnimationController
    if not (ac and ac.addPlayBlendedAnimationHandler) then
        Log.print("[FLOW:Anim] I.AnimationController.addPlayBlendedAnimationHandler not "
            .. "found - poses will not survive a first/third-person switch. FLOW "
            .. "needs OpenMW 0.50 or newer.")
        return
    end
    rebuildRegistered = true
    viewFirst = firstPersonView()
    ac.addPlayBlendedAnimationHandler(onEnginePlay)
end

-- Once a frame from main.lua: is FLOW's clip still running, and how far in.
function Anim.tick()
    if not currentGroup then alive = false; return end
    -- a clip that has stopped stays stopped until playGroup plays one again
    -- (which sets currentGroup): no engine call for it every frame
    if not alive and aliveSerial == playSerial then return end
    alive = animation.isPlaying(self, currentGroup)
    -- completion only matters for a one-shot (resume, and its last frame)
    local at = alive and not currentLooping and animation.getCompletion
        and animation.getCompletion(self, currentGroup) or nil
    if at and aliveAt and aliveSerial == playSerial and at >= aliveAt then
        aliveStep = at - aliveAt
    else
        aliveStep = 0
    end
    aliveAt, aliveSerial = at, playSerial
end

local SKYDIVE_RELEASE_SPAN = 5.467   -- fallback if the key is missing

function Anim.skydiveWindupSpeed()
    local windup = math.max(0.5, Settings.skydiveWindup())
    local span = SKYDIVE_RELEASE_SPAN
    if animation.getTextKeyTime then
        local release = animation.getTextKeyTime(self, "skydive1: release")
        local from = animation.getTextKeyTime(self, "skydive1: start")
        if release and from and release > from then span = release - from end
    end
    return span / windup
end

function Anim.setVariant(name)
    pendingVariant = name
end


local lastVariant = {}

local groupAvailable = {}
local absentWarned = {}

function Anim.forgetGroupAvailability()
    groupAvailable = {}
end

local function groupExists(group)
    if not animation.hasGroup then return true end
    local known = groupAvailable[group]
    if known == nil then
        known = animation.hasGroup(self, group)
        groupAvailable[group] = known
    end
    return known
end

local alternateAt = {}
local function pickAvailable(list)
    if list.first then
        for i = 1, #list do
            if groupExists(list[i]) then return list[i] end
        end
        return list[1]
    end
    if list.alternate then
        -- the next one this skeleton has, in order, round and round; the last
        -- entry is the fallback when none of the others is there
        local n = #list
        local at = alternateAt[list] or 0
        for k = 1, n - 1 do
            local i = (at + k - 1) % (n - 1) + 1
            if groupExists(list[i]) then alternateAt[list] = i; return list[i] end
        end
        return list[n]
    end
    local pool = {}
    for i = 1, #list do
        if groupExists(list[i]) then pool[#pool + 1] = list[i] end
    end
    if #pool == 0 then return list[1] end
    return pool[math.random(#pool)]
end

Anim.groupExists = groupExists

-- Resolves a GROUPS entry to an actual group name, honouring `variants`.
local function resolveGroup(entry)
    if not entry then return nil end
    if entry.fallPick then
        refreshFallContext()
        local g = FallPlan.airClip(fallCtx.bearing, fallCtx.heavy, groupExists, lastPicked)
        if g then lastPicked = g; return g end
        return entry.group
    end
    if entry.variants then
        local key = pendingVariant or lastVariant[entry]
        if key and entry.seqVariants and entry.seqVariants[key] and fallSeq and #fallSeq > 0 then
            lastVariant[entry] = key
            return table.remove(fallSeq, 1).group, key
        end
        local group = key and entry.variants[key]
        if not group then
            for k, g in pairs(entry.variants) do key, group = k, g; break end
        end
        if type(group) == "table" then group = pickAvailable(group) end
        if key then lastVariant[entry] = key end
        return group, key
    end

    if type(entry.group) == "table" then
        if #entry.group == 0 then return nil end
        return pickAvailable(entry.group)
    end
    return entry.group
end

local verified = false

function Anim.verifyGroups()
    if verified then return end
    verified = true

    if not animation.hasGroup then
        Log.print("[FLOW][anim] animation.hasGroup unavailable - skipping group probe")
        return
    end

    -- One slot per thing the state can play; alts are interchangeable clips.
    local slots = {}
    for stateName, entry in pairs(GROUPS) do
        if type(entry) == "table" then
            if entry.variants then
                for dir, g in pairs(entry.variants) do
                    slots[#slots + 1] = { stateName .. "/" .. dir,
                        type(g) == "table" and g or { g },
                        (entry.variantStartKey and entry.variantStartKey[dir]) or entry.startKey,
                        (entry.variantStopKey and entry.variantStopKey[dir]) or entry.stopKey }
                end
            elseif type(entry.group) == "table" then
                slots[#slots + 1] = { stateName, entry.group, entry.startKey, entry.stopKey }
            elseif entry.group then
                slots[#slots + 1] = { stateName, { entry.group }, entry.startKey, entry.stopKey }
            end
        else
            Log.print(string.format("[FLOW][anim] MALFORMED GROUPS entry '%s' (%s, expected table)",
                tostring(stateName), type(entry)))
        end
    end

    local function keysMissing(group, sk, tk)
        if not animation.getTextKeyTime then return nil end
        local bad = {}
        for _, key in ipairs({ sk or "start", tk or "stop" }) do
            if not animation.getTextKeyTime(self, group .. ": " .. key) then
                bad[#bad + 1] = key
            end
        end
        return #bad > 0 and table.concat(bad, ", ") or nil
    end

    for i = 1, #slots do
        local label, alts, sk, tk = slots[i][1], slots[i][2], slots[i][3], slots[i][4]
        local playable, notes = {}, {}
        for j = 1, #alts do
            local group = alts[j]
            if not animation.hasGroup(self, group) then
                notes[#notes + 1] = group .. " absent"
            else
                local bad = keysMissing(group, sk, tk)
                if bad then
                    notes[#notes + 1] = group .. " missing key(s) " .. bad
                else
                    playable[#playable + 1] = group
                end
            end
        end
        local detail = #notes > 0 and ("  [" .. table.concat(notes, "; ") .. "]") or ""
        if #playable == 0 then
            Log.print(string.format("[FLOW][anim] %-18s -> UNPLAYABLE%s", label, detail))
        else
            Log.print(string.format("[FLOW][anim] %-18s -> OK %d/%d: %s%s", label,
                #playable, #alts, table.concat(playable, ", "), detail))
        end
    end

    Log.print(string.format("[FLOW][anim] vanilla   'jump' -> %s",
        animation.hasGroup(self, 'jump') and "OK" or "MISSING"))
end

local currentOwner = nil   -- the GROUPS entry (a state's or pose's name) currentGroup was played for

local function stopCurrent()
    if not currentGroup then return end
    animation.cancel(self, currentGroup)
    currentGroup = nil
    currentOwner = nil
end

-- The group FLOW last played and whose it is, or nil. A state whose clip may
-- not be on the model yet (Climb, taken from first person) asks before it
-- tries again.
function Anim.current()
    return currentGroup, currentGroup and currentOwner or nil
end

-- Is that group really playing? One engine call. A play made in the frame of
-- a view switch can land on the model about to be replaced, or on one that
-- has no such group, and then nothing plays although a group is recorded.
function Anim.playing()
    return currentGroup ~= nil and animation.isPlaying(self, currentGroup)
end

local hintGiven = false

local fitSeconds = nil
function Anim.fitNext(seconds) fitSeconds = seconds end
local FIT_MIN_SPEED, FIT_MAX_SPEED = 0.4, 2.5

local function playGroup(stateName, looping, resume)
    local fit = fitSeconds
    fitSeconds = nil   -- consumed by this call, played or not
    local entry = GROUPS[stateName]
    local group, variant = resolveGroup(entry)
    pendingVariant = nil   -- consumed; never let a direction leak forward
    if not group then return end

    -- playBlended on an undefined group is a silent no-op; say so once.
    if not groupExists(group) then
        -- warned once, and only while logging is on (so turning debug on
        -- later still shows it)
        if Log.on() and not absentWarned[group] then
            absentWarned[group] = true
            Log.print(string.format("[FLOW][anim] '%s' is not defined on this skeleton "
                .. "- %s will play nothing", group, stateName))
            if not hintGiven then
                hintGiven = true
                Log.print("[FLOW][anim] If FLOW's moves play no animation at all, turn on "
                    .. "'Use additional animation sources' in the OpenMW launcher "
                    .. "(settings.cfg: [Game] use additional anim sources = true).")
            end
        end
        return
    end

    if currentGroup == group then return end -- already playing, avoid restart stutter
    stopCurrent()

    local autoDisable = entry.autoDisable
    if autoDisable == nil then autoDisable = not looping end

    local startKey = entry.startKey
    local stopKey = entry.stopKey
    if variant then
        local vs = entry.variantStartKey and entry.variantStartKey[variant]
        local vt = entry.variantStopKey and entry.variantStopKey[variant]
        if vs ~= nil then startKey = vs or nil end
        if vt ~= nil then stopKey = vt or nil end
    end

    local speed = entry.speed or 1
    if variant and entry.variantSpeed and entry.variantSpeed[variant] then
        speed = entry.variantSpeed[variant]
    end
    if type(speed) == "function" then speed = speed(group) end
    if fit and fit > 0 and animation.getTextKeyTime then
        local a = animation.getTextKeyTime(self, group .. ": " .. (startKey or "start"))
        local b = animation.getTextKeyTime(self, group .. ": " .. (stopKey or "stop"))
        if a and b and b > a then
            speed = math.max(FIT_MIN_SPEED, math.min(FIT_MAX_SPEED, (b - a) / fit))
        end
    end

    local priority = entry.priority
    if variant and entry.variantPriority and entry.variantPriority[variant] then
        priority = entry.variantPriority[variant]
    end
    if type(priority) == "function" then priority = priority() end

    local chained = entry.chain or (entry.seqVariants and variant and entry.seqVariants[variant])
        or (entry.variantChain and variant and entry.variantChain[variant])
    local startPoint = nil
    if entry.chain then
        looping, autoDisable = false, false
        if chainFirst then startPoint = math.random() * 0.3 end
        chainFirst = false
    elseif chained then
        autoDisable = false
        -- a chained variant plays each clip once; tickChain starts the next
        if entry.variantChain and entry.variantChain[variant] then looping = false end
    end

    -- a replay after a rebuild picks a one-shot up where it was
    if not startPoint and resume and not looping and resume > 0 and resume < 1 then
        startPoint = resume
    end

    animation.playBlended(self, group, {
        startKey = startKey,
        stopKey = stopKey,
        startPoint = startPoint,
        priority = priority,
        blendMask = entry.blendMask,
        speed = speed,
        loops = looping and -1 or 0,
        forceLoop = looping and true or nil,
        autoDisable = autoDisable,
    })
    currentGroup = group
    currentOwner = stateName
    currentLooping = looping and true or false
    playSerial = playSerial + 1
    if entry.camTilt and entry.camTilt[group] then CamTilt.setProfile(entry.camTilt[group]) end
end

local lastRequest = nil

reissue = function(resume)
    if not lastRequest then return end

    if currentGroup and animation.isPlaying(self, currentGroup) then return end

    currentGroup = nil   -- force playGroup past its "already playing" guard
    playGroup(lastRequest.state, lastRequest.looping, resume)
end

function Anim.replay(force)
    if not lastRequest then return end
    if force then currentGroup = nil end
    playGroup(lastRequest.state, lastRequest.looping)
end

-- Cosmetic pose. The requesting state stays active and keeps its movement
-- authority; this only drives the skeleton. A model rebuild replays it
-- (registerRebuildRestore).
function Anim.setPose(name, variant, looping)
    pendingVariant = variant
    chainFirst = true
    lastPicked = nil
    lastRequest = { state = name, looping = looping and true or false }
    currentGroup = nil
    playGroup(name, looping and true or false)
end

function Anim.clearPose()
    lastRequest = nil
    stopCurrent()
end

-- The pose slot's owner and variant ("SlopeLean", "down"), or nil.
function Anim.pose()
    if not lastRequest then return nil end
    return lastRequest.state, lastVariant[GROUPS[lastRequest.state]]
end

-- Root travel of the slide clips, units/s at playback 1 (the 2026-12-14
-- export, human skeleton; measured with assets/checkers kflib). Playback =
-- run speed / this keeps the clip's feet on the ground and, with root motion
-- driving, the player at run speed.
-- Root travel of the climbing clips, units/s at playback 1 (2026-12-28, the
-- linear exports; measured with climb28 audit / kflib).
Anim.CLIMB_ROOT = { pwclimb1r = 150.2, pwclimb1l = 200.2 }
Anim.LADDER_ROOT = { pwladderup = 70.6, pwladderdwn = 75.0, dbsladderup = 35.4, dbsladderdwn = 37.1 }

Anim.SLIDE_ROOT = { stagger1 = 357, stagger2 = 375, stagger3 = 342, skid = 375, tumble = 140 }
local SLIDE_PLAYBACK_MIN, SLIDE_PLAYBACK_MAX = 0.4, 2.5

function Anim.slidePlayback(variant)
    local root = Anim.SLIDE_ROOT[variant]
    if not root then return 1 end
    local run = types.Actor.getRunSpeed(self)
    return math.max(SLIDE_PLAYBACK_MIN, math.min(SLIDE_PLAYBACK_MAX, run / root))
end

-- Re-time the clip now playing (no restart). One engine call; the caller
-- does it on a check, not every frame.
function Anim.setPlaybackSpeed(speed)
    if currentGroup and animation.setSpeed then animation.setSpeed(self, currentGroup, speed) end
end

function Anim.tickChain()
    if not lastRequest or not currentGroup then return end
    local entry = GROUPS[lastRequest.state]
    if not entry then return end
    local seq = entry.seqVariants and fallSeq and #fallSeq > 0
    local vchain = entry.variantChain and entry.variantChain[lastVariant[entry]]
    if not (entry.chain or seq or vchain) then return end
    local done = not animation.isPlaying(self, currentGroup)
    if not done and animation.getCompletion then
        local c = animation.getCompletion(self, currentGroup)
        done = (c == nil) or c >= 0.999
    end
    if not done then return end
    currentGroup = nil
    playGroup(lastRequest.state, lastRequest.looping)
end

-- `mode` is the entering state's traits.anim: "oneshot", "loop" or nil.
function Anim.onStateChange(newState, oldState, mode)
    if mode == "oneshot" or mode == "loop" then
        local looping = mode == "loop"
        lastRequest = { state = newState, looping = looping }
        playGroup(newState, looping)
    else
        lastRequest = nil
        stopCurrent()
    end
end

return Anim
