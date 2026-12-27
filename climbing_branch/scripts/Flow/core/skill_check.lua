---@omw-context player
-- Moves: fatigue drain, and the stumble as a critical failure. See README.
--
-- What a move costs is the skill: Acrobatics (and half as much Agility) sets
-- the drain, carry weight raises it. With "Low Stamina Denies Maneuvers" on
-- (off by default), a move the player cannot pay for is refused; off, it
-- happens and empties the bar. A move that starts always happens; then a
-- stumble may follow, a critical failure, at a chance set by Luck and carry
-- weight that rises as the bar empties (never certain: CRIT_MAX).
local types = require('openmw.types')
local mwSelf = require('openmw.self')
local Settings = require('scripts/Flow/settings')

local SkillCheck = {}

-- Never charged and never failed: these are traversal, not feats.
local EXEMPT = { LedgeHang = true, Roll = true, Ladder = true, Skydive = true }

-- fatigue: the drain at Acrobatics 50, Agility 50, carrying nothing.
-- risk: this move's share of the stumble chance (1 = Mantle).
local MOVES = {
    Vault     = { fatigue = 5,  risk = 0.6 },
    Mantle    = { fatigue = 10, risk = 1.0 },
    Shimmy    = { fatigue = 2,  risk = 0.4 },
    WallBoost = { fatigue = 10, risk = 1.2 },
    -- a kick off a sheer wall into a second jump: the dearest, the riskiest
    WallJump  = { fatigue = 14, risk = 1.6 },
    -- running down a steep slope: each step up the stages (stagger 2, 3, the
    -- skid) rolls before it starts; no fatigue of its own, the run pays
    SlideStagger2 = { fatigue = 0, risk = 0.8 },
    SlideStagger3 = { fatigue = 0, risk = 1.0 },
    SlideSkid     = { fatigue = 0, risk = 1.3 },
}
SkillCheck.MOVES = MOVES

-- The drain's skill factor: 1.5 at no skill, 1.0 at 50, 0.5 at 100, and no
-- less than 0.4 however far Fortify Skill takes it.
local SKILL_FACTOR_TOP = 1.5
local SKILL_FACTOR_MIN = 0.4
local AGILITY_SHARE = 0.5   -- an Agility point off 50 counts half an Acrobatics point

-- The stumble chance, before Luck, load, the move's risk and the setting:
-- CRIT_BASE on a full bar, rising with the square of what is gone, so it
-- climbs slowly at first and steeply on the last quarter of the bar.
--   full 1%, half 8.5%, quarter 18%, a tenth left 25%, empty 31%
local CRIT_BASE = 0.01
local CRIT_SPAN = 0.30
local CRIT_MAX = 0.9
local LUCK_PER_POINT = 0.01   -- Luck 100 halves it, Luck 0 makes it 1.5x
local LUCK_MIN, LUCK_MAX = 0.5, 1.5

-- Rolls the stumble; the sims swap it for a fixed value.
SkillCheck.random = math.random

local function fatigueStat() return types.Actor.stats.dynamic.fatigue(mwSelf) end

local function fatigueRatio()
    local f = fatigueStat()
    local maximum = f.base + f.modifier
    if maximum <= 0 then return 0 end
    return math.max(0.0, math.min(1.0, f.current / maximum))
end
SkillCheck.fatigueRatio = fatigueRatio

-- Carried weight over capacity, 0..1.
local function loadRatio()
    local cap = types.Actor.getCapacity(mwSelf)
    if cap <= 0 then return 1.0 end
    return math.max(0.0, math.min(1.0, types.Actor.getEncumbrance(mwSelf) / cap))
end

function SkillCheck.skillFactor()
    local acro = types.NPC.stats.skills.acrobatics(mwSelf).modified or 0
    local agi = types.Actor.stats.attributes.agility(mwSelf).modified or 50
    local skill = acro + AGILITY_SHARE * (agi - 50)
    return math.max(SKILL_FACTOR_MIN, math.min(SKILL_FACTOR_TOP, SKILL_FACTOR_TOP - skill / 100))
end

-- Fatigue the move takes. A full pack doubles it.
function SkillCheck.fatigueCost(moveName)
    local move = MOVES[moveName]
    if not move or EXEMPT[moveName] then return 0 end
    return move.fatigue * SkillCheck.skillFactor() * (1.0 + loadRatio()) * Settings.staminaScale()
end

-- Fatigue per second for a move paid for as it goes (Climb), from its rate
-- at Acrobatics 50, Agility 50, carrying nothing. Scaled as a move's cost is.
function SkillCheck.drainRate(basePerSecond)
    return basePerSecond * SkillCheck.skillFactor() * (1.0 + loadRatio()) * Settings.staminaScale()
end

-- Enough fatigue left to pay for it. Always, for an exempt or unknown move,
-- with "Low Stamina Denies Maneuvers" off (the default), or at Fatigue Cost 0.
function SkillCheck.affordable(moveName)
    if not MOVES[moveName] or EXEMPT[moveName] then return true end
    if not Settings.lowStaminaDenies() then return true end
    local cost = SkillCheck.fatigueCost(moveName)
    if cost <= 0 then return true end
    return fatigueStat().current >= cost
end

-- The chance (0..1) that the move ends in a stumble, read at the fatigue left
-- once it is paid for. 0 with stumbles off.
function SkillCheck.stumbleChance(moveName)
    local move = MOVES[moveName]
    if not move or EXEMPT[moveName] then return 0 end
    if not Settings.skillChecks() then return 0 end
    local gone = 1.0 - fatigueRatio()
    local luck = types.Actor.stats.attributes.luck(mwSelf).modified or 50
    local luckF = math.max(LUCK_MIN, math.min(LUCK_MAX, 1.0 - (luck - 50) * LUCK_PER_POINT))
    local p = (CRIT_BASE + CRIT_SPAN * gone * gone) * move.risk * luckF
        * (1.0 + loadRatio()) * Settings.skillDifficulty()
    return math.min(CRIT_MAX, p)
end

function SkillCheck.spend(moveName)
    local cost = SkillCheck.fatigueCost(moveName)
    if cost <= 0 then return end
    local f = fatigueStat()
    f.current = math.max(0, f.current - cost)
end

local botched = false
local botchedBy = nil

-- Set by a state whose move stumbled; read by Airborne, which shows the
-- falling pose and lands the player in a Stumble. `source` is the move's name:
-- the Stumble that follows plays that move's set (core/fall_plan.lua BOTCH).
function SkillCheck.botch(source)
    botched = true
    botchedBy = source
end

-- The move that botched, until the botch is cleared.
function SkillCheck.botchSource()
    return botched and botchedBy or nil
end

function SkillCheck.botched()
    return botched
end

function SkillCheck.clearBotch()
    botched = false
    botchedBy = nil
end

-- The last roll, for the debug HUD and tests: { move, chance, roll, cost }.
SkillCheck.last = nil

-- One call for a state's entry: pay, roll for the stumble, flag it.
-- True when the move went clean.
function SkillCheck.attempt(moveName)
    if EXEMPT[moveName] then return true end
    local cost = SkillCheck.fatigueCost(moveName)
    SkillCheck.spend(moveName)
    local chance = SkillCheck.stumbleChance(moveName)
    local roll = SkillCheck.random()
    SkillCheck.last = { move = moveName, chance = chance, roll = roll, cost = cost }
    if roll >= chance then return true end
    SkillCheck.botch(moveName)
    return false
end

-- ============================================================================
-- Landing check (falls). Same skill/agility base as the moves, plus LUCK, all
-- scaled by the remaining FATIGUE percentage, against a difficulty that grows
-- with the impact speed. The caller adds the landing's roll (FallPlan.roll):
-- this file stays deterministic, as the move checks require. Returns the
-- margin (chance - difficulty + roll) and whether the player is in the high
-- skill tier that owns the acrobatic set. core/fall_plan.lua bands the margin.
-- ============================================================================
local BASE = 30.0
local SKILL_WEIGHT = 0.55
local AGILITY_WEIGHT = 0.35
local FATIGUE_TERM_BASE = 1.25
local FATIGUE_TERM_SPAN = 0.50
local LUCK_WEIGHT = 0.25            -- per point of Luck off 50 (Agility is 0.35)
local FALL_BASE_DIFFICULTY = 20     -- at or below FALL_EASY_SPEED
local FALL_EASY_SPEED = 600         -- u/s down at touchdown
local FALL_DIFFICULTY_PER_SPEED = 0.035   -- +35 per 1000 u/s above that
-- ...up to here. A released skydive always lands at the engine's ~3000 u/s
-- (measured 2958-2996), so without a cap every skydive landing would be the
-- hardest check there is; past this, faster is not harder.
local FALL_MAX_SPEED = 2000
SkillCheck.HIGH_SKILL = 60          -- Acrobatics (modified) for the acrobatic set

function SkillCheck.fallChance()
    local acro = types.NPC.stats.skills.acrobatics(mwSelf).modified or 0
    local agi = types.Actor.stats.attributes.agility(mwSelf).modified or 50
    local luck = types.Actor.stats.attributes.luck(mwSelf).modified or 50
    local raw = BASE + SKILL_WEIGHT * acro + AGILITY_WEIGHT * (agi - 50) + LUCK_WEIGHT * (luck - 50)
    local term = FATIGUE_TERM_BASE - FATIGUE_TERM_SPAN * (1.0 - fatigueRatio())
    return math.max(0.0, raw * term), acro
end

function SkillCheck.fallDifficulty(impactSpeed)
    local v = math.min(impactSpeed or 0, FALL_MAX_SPEED)
    local extra = math.max(0, v - FALL_EASY_SPEED) * FALL_DIFFICULTY_PER_SPEED
    return (FALL_BASE_DIFFICULTY + extra) * Settings.skillDifficulty()
end

-- With skill checks turned off the landing always succeeds by a clean margin.
function SkillCheck.fallCheck(impactSpeed, roll)
    local chance, acro = SkillCheck.fallChance()
    local high = acro >= SkillCheck.HIGH_SKILL
    if not Settings.skillChecks() then return 100, high, chance, 0 end
    roll = roll or 0
    local difficulty = SkillCheck.fallDifficulty(impactSpeed)
    return chance - difficulty + roll, high, chance, difficulty
end

function SkillCheck.debugString(moveName)
    return string.format("%s cost %.0f stumble %.0f%%%s", moveName, SkillCheck.fatigueCost(moveName),
        100 * SkillCheck.stumbleChance(moveName), botched and " BOTCH" or "")
end

return SkillCheck
