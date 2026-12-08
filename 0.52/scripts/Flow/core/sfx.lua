---@omw-context player
-- Move sounds. Files in sound/flow/, several per move: each play picks one
-- at random, never the one that played last for that move. Ledge hands
-- alternate left and right (ledge_l*, ledge_r*), each side picked from its
-- own set. Non-positional (ambient): they are the player's own sounds.
--
-- Every sound goes through here, and every one is off with "Move Sounds" off.
-- deny has its own switch, off by default, and is for one thing: a climb up
-- from a ledge hang that was refused.
local ambient = require('openmw.ambient')
local core = require('openmw.core')
local Settings = require('scripts/Flow/settings')

local Sfx = {}

local DIR = "sound/flow/"
local SETS = {
    vault    = { "vault1", "vault2", "vault3" },
    mantle   = { "mantle1", "mantle2", "mantle3" },
    roll     = { "roll1", "roll2", "roll3", "roll4" },
    walljump = { "walljump1", "walljump2", "walljump3" },
    ledge_l  = { "ledge_l1", "ledge_l2" },
    ledge_r  = { "ledge_r1", "ledge_r2" },
    dismount = { "dismount" },
    fall     = { "fall1", "fall2", "fall3", "fall4" },
    deny     = { "deny" },
}

-- A little pitch spread on top of the file choice, so a run of the same
-- move never repeats exactly.
local PITCH_SPREAD = 0.04
-- One deny per this long: a held key re-asks every frame.
local DENY_INTERVAL = 1.0

local lastPick = {}
local nextHand = "ledge_l"
local denyAt = -math.huge

-- The sound that played (for tests and the debug log), or nil.
Sfx.last = nil

local function pick(setName)
    local set = SETS[setName]
    local n = #set
    local i = 1
    if n > 1 then
        i = math.random(n - 1)
        if lastPick[setName] and i >= lastPick[setName] then i = i + 1 end
    end
    lastPick[setName] = i
    return set[i]
end

local function playFile(name)
    local file = DIR .. name .. ".wav"
    Sfx.last = name
    ambient.playSoundFile(file, {
        volume = Settings.soundVolume(),
        pitch = 1 + (math.random() * 2 - 1) * PITCH_SPREAD,
    })
end

function Sfx.play(setName)
    if not SETS[setName] or not Settings.soundEnabled() then return end
    playFile(pick(setName))
end

-- One hand on a ledge: left, then right, then left...
function Sfx.hand()
    if not Settings.soundEnabled() then return end
    local side = nextHand
    nextHand = (side == "ledge_l") and "ledge_r" or "ledge_l"
    playFile(pick(side))
end

-- A climb up from a hang the player asked for and did not get.
function Sfx.deny()
    if not (Settings.soundEnabled() and Settings.soundDeny()) then return end
    local now = core.getRealTime()
    if now - denyAt < DENY_INTERVAL then return end
    denyAt = now
    playFile("deny")
end

-- A refusal that answers a Jump press: one deny per press, and only for a
-- press made just now (a move tried for the whole of a held jump, or offered
-- without a press, stays quiet).
local PRESS_WINDOW = 0.35
local deniedPress = nil
function Sfx.denyPress(pressTime)
    if not pressTime or pressTime == deniedPress then return end
    if core.getSimulationTime() - pressTime > PRESS_WINDOW then return end
    deniedPress = pressTime
    Sfx.deny()
end

-- The sound a state makes as it starts. Called by the state manager on every
-- transition. Steps along one ledge (LedgeHang <-> Shimmy) are hands: a step
-- is one hand moved, a hand-back after a step is silent.
local ON_ENTER = {
    Vault = "vault",
    Mantle = "mantle",
    Roll = "roll",
    WallJump = "walljump",
    WallBoost = "walljump",
    Stumble = "fall",
}
-- A skydive landed clean by a skilled player is a tumble or a handspring,
-- not a fall: it rolls.
local function landedWell(payload)
    local l = payload and payload.kind == "knockdown" and payload.landing
    return l and l.highSkill and (l.outcome == "clean" or l.outcome == "close")
end
function Sfx.onEnter(name, prevName, payload)
    if name == "Stumble" and landedWell(payload) then Sfx.play("roll"); return end
    if name == "LedgeHang" then
        if prevName ~= "Shimmy" then Sfx.hand() end
        return
    end
    if name == "Shimmy" then Sfx.hand(); return end
    local set = ON_ENTER[name]
    if set then Sfx.play(set) end
end

Sfx.SETS = SETS
return Sfx
