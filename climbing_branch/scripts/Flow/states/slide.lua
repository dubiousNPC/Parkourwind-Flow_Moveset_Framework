---@omw-context player
-- Running down a steep slope (entered by core/slope.lua from Idle).
--
--   stagger1 -> stagger2 -> stagger3 -> skid   as Slope.severity climbs (the
--                                              grade, cubed, plus time on it)
--   each step up rolls for a stumble first (SkillCheck, "SlideStagger2" ...):
--   failed -> tumble: `falling` looped over the whole body, then a stumbled
--             landing (Stumble, the "Slide" botch set) once the ground flattens
--   skid -> skidout once on flat ground, then Idle
--
-- Staggers follow the move keys: let go, turn away or jump, and it is Idle
-- again (with root motion driving, a stagger would otherwise walk on by
-- itself). The skid and the tumble carry on without input; Jump or Sneak
-- ends a skid. Movement is FLOW's here ("overrides movement"), written each
-- frame like Roll does. Decisions are taken on Slope's checks (4 a second),
-- never per frame. The speed is the Speed attribute's (Slope's share); the
-- clip is re-timed to it on each check (Anim.slidePlayback), so it is the
-- same with "player movement ignores animation" on or off.
local mwSelf = require('openmw.self')
local types = require('openmw.types')
local BaseState = require('scripts/Flow/states/base_state')
local Anim = require('scripts/Flow/playerAnim')
local SkillCheck = require('scripts/Flow/core/skill_check')
local Slope = require('scripts/Flow/core/slope')
local Surface = require('scripts/Flow/core/surface')

local SlideState = BaseState.new("Slide", { overrides = "movement" })

local STAGES = { "stagger1", "stagger2", "stagger3", "skid" }
local THRESHOLD = { 0, 0.25, 0.5, 0.8 }          -- Slope.severity to reach each
local ROLL = { nil, "SlideStagger2", "SlideStagger3", "SlideSkid" }
local LOW_CHECKS = 2        -- checks in a row below the line before leaving
local STAGGER_EXIT = 0.17   -- grade (~10 deg): a stagger ends below this
local AIR_GRACE = 0.3       -- s off the ground before it is a fall
local TUMBLE_MAX = 8.0      -- s: a tumble ends in its landing by then anyway
local SKIDOUT_LEN = 1.233   -- s at playback 1 (pwskidout start..stop)

local stage = 1
local mode = "stagger"      -- "stagger" | "skid" | "tumble" | "skidout"
local lastCheck = 0
local low = 0
local air = 0
local t = 0
local fresh = false         -- the first clip starts on the first update: the
                            -- FSM stops the pose slot right after enter()
SlideState.lastRoll = nil   -- tests and HUD: { move, chance, roll }

local function play(variant, looping)
    Anim.setPose("Slide", variant, looping ~= false)
end

local function stageFor(sev)
    local s = 1
    for i = 2, #STAGES do if sev >= THRESHOLD[i] then s = i end end
    return s
end

function SlideState:enter()
    stage, mode, low, air, t = 1, "stagger", 0, 0, 0
    lastCheck = Slope.checks
    fresh = true
end

function SlideState:exit()
    if Anim.pose() == "Slide" then Anim.clearPose() end
end

-- The stumble roll before the next stage starts. No fatigue is paid and no
-- botch is flagged: a failure is handled right here.
local function stumbles(move)
    local chance = SkillCheck.stumbleChance(move)
    local roll = SkillCheck.random()
    SlideState.lastRoll = { move = move, chance = chance, roll = roll }
    return roll < chance
end

local function landing()
    local acro = types.NPC.stats.skills.acrobatics(mwSelf).modified
    -- straight on, the way the slope went
    Anim.overrideFallContext(0, false, 0.5)
    return "Stumble", { kind = "stumble", source = "Slide",
        landing = { outcome = "fail", highSkill = acro >= SkillCheck.HIGH_SKILL } }
end

local function onCheck()
    local g = Slope.grade
    if mode == "stagger" then
        if g < STAGGER_EXIT then
            low = low + 1
            if low >= LOW_CHECKS then return "Idle" end
        else
            low = 0
        end
        if stageFor(Slope.severity) > stage then
            local nextStage = stage + 1
            if stumbles(ROLL[nextStage]) then
                mode, t, low = "tumble", 0, 0
                play("tumble")
                return
            end
            stage = nextStage
            if STAGES[stage] == "skid" then mode, low = "skid", 0 end
            play(STAGES[stage])
            return
        end
        Anim.setPlaybackSpeed(Anim.slidePlayback(STAGES[stage]))
    elseif mode == "skid" then
        if g < Slope.DEAD then
            low = low + 1
            if low >= LOW_CHECKS then
                mode, t = "skidout", 0
                play("skidout", false)
                return
            end
        else
            low = 0
        end
        Anim.setPlaybackSpeed(Anim.slidePlayback("skid"))
    elseif mode == "tumble" then
        if g < Slope.DEAD then low = low + 1 else low = 0 end
        if low >= LOW_CHECKS or t >= TUMBLE_MAX then return landing() end
        Anim.setPlaybackSpeed(Anim.slidePlayback("tumble"))
    end
end

function SlideState:update(dt, syncData, inputData)
    if types.Actor.isDead(mwSelf) then return "Idle" end
    if Surface.inWater() then return "Underwater" end
    if not syncData.isGrounded then
        air = air + dt
        if air > AIR_GRACE then
            -- a tumble that leaves the ground lands as a stumble (Airborne)
            if mode == "tumble" then SkillCheck.botch("Slide") end
            return "Airborne"
        end
    else
        air = 0
    end
    t = t + dt
    if fresh then
        fresh = false
        play(STAGES[1])
    end

    local c = mwSelf.controls
    local mv = inputData.moveVector
    if mode == "stagger" then
        if inputData.jump or mv.y <= 0 then return "Idle" end
        c.movement, c.sideMovement = mv.y, mv.x
    elseif mode == "skid" then
        if inputData.jump or inputData.crouch then return "Idle" end
        c.movement, c.sideMovement = 1, mv.x
    elseif mode == "tumble" then
        c.movement, c.sideMovement = 1, 0
    else -- skidout: stands it out
        c.movement, c.sideMovement = 0, 0
        c.jump = false
        if t >= SKIDOUT_LEN then return "Idle" end
        return nil
    end
    c.run = true
    c.jump = false

    if Slope.checks ~= lastCheck then
        lastCheck = Slope.checks
        return onCheck()
    end
    return nil
end

function SlideState.mode() return mode, STAGES[stage] end

return SlideState
