-- Unit/FSM tests (v1.3): the fatigue drain and the stumble as a critical
-- failure, the fatigue gate and the deny sound, the move sounds, the
-- first-person camera tilt, and the "needs movement" gate.
--   python3 tools/sim/run_lua.py tools/sim/test_moves.lua .
MOD_ROOT = arg[1] or "."
local here = (arg[0] or ""):match("^(.*)/[^/]*$") or "."
package.path = here .. "/?.lua;" .. package.path
local M = require("mock")
local SkillCheck = M.SkillCheck
local CamTilt = require("scripts/Flow/core/cam_tilt")
local Sfx = require("scripts/Flow/core/sfx")
local util = require("openmw.util")
local v3 = util.vector3

local pass, fail = 0, 0
local function check(name, ok, got)
    if ok then pass = pass + 1; print("  ok   " .. name)
    else fail = fail + 1; print("  FAIL " .. name .. (got ~= nil and ("  -- " .. tostring(got)) or "")) end
end
local function near(a, b, eps) return math.abs(a - b) < (eps or 0.01) end
local function stat(b) return setmetatable({ base = b, modifier = 0, damage = 0 }, {
    __index = function(t, k) if k == "modified" then return t.base + t.modifier end end }) end
local function set(acro, agi, luck, fatiguePct, load)
    M.stats.acrobatics = stat(acro); M.stats.agility = stat(agi); M.stats.luck = stat(luck)
    M.stats.fatigue = { current = 200 * fatiguePct, base = 200, modifier = 0 }
    M.encumbrance = (load or 0) * 100
end
local function sounds() local t = {} for _, s in ipairs(M.sounds) do t[#t + 1] = s.file:match("([%w_]+)%.wav$") end return t end
local function clearSounds() M.sounds = {} end

-------------------------------------------------------------------------------
print("[1] the drain: skill sets it, load raises it")
set(50, 50, 50, 1.0)
check("Mantle at Acrobatics 50, Agility 50: 10", near(SkillCheck.fatigueCost("Mantle"), 10), SkillCheck.fatigueCost("Mantle"))
set(100, 50, 50, 1.0)
check("Acrobatics 100 halves it: 5", near(SkillCheck.fatigueCost("Mantle"), 5), SkillCheck.fatigueCost("Mantle"))
set(5, 50, 50, 1.0)
check("Acrobatics 5: 14.5", near(SkillCheck.fatigueCost("Mantle"), 14.5), SkillCheck.fatigueCost("Mantle"))
set(50, 70, 50, 1.0)
check("Agility counts half: 70 Agility = Acrobatics +10 (9)", near(SkillCheck.fatigueCost("Mantle"), 9), SkillCheck.fatigueCost("Mantle"))
set(200, 100, 50, 1.0)
check("never below 0.4 of the base, however Fortified (4)", near(SkillCheck.fatigueCost("Mantle"), 4), SkillCheck.fatigueCost("Mantle"))
set(50, 50, 50, 1.0, 1.0)
check("a full pack doubles it (20)", near(SkillCheck.fatigueCost("Mantle"), 20), SkillCheck.fatigueCost("Mantle"))
set(50, 50, 50, 1.0, 0.5)
check("half a pack: 15", near(SkillCheck.fatigueCost("Mantle"), 15), SkillCheck.fatigueCost("Mantle"))
set(50, 50, 50, 1.0)
M.setSetting("staminaScale", 2.0)
check("Fatigue Cost 2: 20", near(SkillCheck.fatigueCost("Mantle"), 20), SkillCheck.fatigueCost("Mantle"))
M.setSetting("staminaScale", nil)
check("the order of cost: Shimmy < Vault < Mantle = WallBoost < WallJump",
    SkillCheck.fatigueCost("Shimmy") < SkillCheck.fatigueCost("Vault")
    and SkillCheck.fatigueCost("Vault") < SkillCheck.fatigueCost("Mantle")
    and SkillCheck.fatigueCost("Mantle") == SkillCheck.fatigueCost("WallBoost")
    and SkillCheck.fatigueCost("WallBoost") < SkillCheck.fatigueCost("WallJump"))
check("exempt moves cost nothing", SkillCheck.fatigueCost("LedgeHang") == 0 and SkillCheck.fatigueCost("Roll") == 0)

-------------------------------------------------------------------------------
print("[2] the stumble chance: Luck, load, and a bar running out")
set(50, 50, 50, 1.0)
check("full bar, Luck 50, Mantle: 1%", near(SkillCheck.stumbleChance("Mantle"), 0.01, 1e-6), SkillCheck.stumbleChance("Mantle"))
set(50, 50, 50, 0.5)
check("half a bar: 8.5%", near(SkillCheck.stumbleChance("Mantle"), 0.085, 1e-6), SkillCheck.stumbleChance("Mantle"))
set(50, 50, 50, 0.0)
check("empty: 31%", near(SkillCheck.stumbleChance("Mantle"), 0.31, 1e-6), SkillCheck.stumbleChance("Mantle"))
local prev, rising = -1, true
for pct = 100, 0, -10 do
    set(50, 50, 50, pct / 100)
    local c = SkillCheck.stumbleChance("Mantle")
    if c <= prev then rising = false end
    prev = c
end
check("rises at every step down the bar", rising)
set(50, 50, 50, 0.25); local q1 = SkillCheck.stumbleChance("Mantle")
set(50, 50, 50, 0.75); local q3 = SkillCheck.stumbleChance("Mantle")
check("steeper on the last quarter: 75%->25% gains more than 3x", q1 > 3 * q3, string.format("%.3f vs %.3f", q1, q3))
set(50, 50, 100, 0.5); local lucky = SkillCheck.stumbleChance("Mantle")
set(50, 50, 0, 0.5); local unlucky = SkillCheck.stumbleChance("Mantle")
check("Luck 100 halves it, Luck 0 makes it 1.5x", near(lucky, 0.0425, 1e-6) and near(unlucky, 0.1275, 1e-6),
    string.format("%.4f %.4f", lucky, unlucky))
set(50, 50, 50, 0.5, 1.0)
check("a full pack doubles it", near(SkillCheck.stumbleChance("Mantle"), 0.17, 1e-6), SkillCheck.stumbleChance("Mantle"))
set(0, 0, 50, 0.5)
check("Acrobatics does not enter the chance (it sets the drain)", near(SkillCheck.stumbleChance("Mantle"), 0.085, 1e-6))
set(50, 50, 50, 0.5)
check("Wall Jump riskiest, Shimmy safest",
    SkillCheck.stumbleChance("WallJump") > SkillCheck.stumbleChance("WallBoost")
    and SkillCheck.stumbleChance("WallBoost") > SkillCheck.stumbleChance("Mantle")
    and SkillCheck.stumbleChance("Mantle") > SkillCheck.stumbleChance("Vault")
    and SkillCheck.stumbleChance("Vault") > SkillCheck.stumbleChance("Shimmy"))
M.setSetting("skillDifficulty", 2.0)
check("Stumble Chance 2 doubles it", near(SkillCheck.stumbleChance("Mantle"), 0.17, 1e-6))
M.setSetting("skillDifficulty", 0)
check("Stumble Chance 0: never", SkillCheck.stumbleChance("Mantle") == 0)
M.setSetting("skillDifficulty", nil)
M.setSetting("skillChecks", false)
check("Stumbles off: never", SkillCheck.stumbleChance("WallJump") == 0)
M.setSetting("skillChecks", nil)
set(50, 50, 0, 0.0, 1.0)
M.setSetting("skillDifficulty", 3)
check("capped at 90%", SkillCheck.stumbleChance("WallJump") == 0.9)
M.setSetting("skillDifficulty", nil)

print("[3] attempt: pays, then rolls")
set(50, 50, 50, 0.5)
M.roll = 0.0849
SkillCheck.clearBotch()
local clean = SkillCheck.attempt("Mantle")
check("roll under the chance: stumble", not clean and SkillCheck.botched() and SkillCheck.botchSource() == "Mantle")
check("the chance read after paying (100 -> 90 of 200)", near(SkillCheck.last.chance, (0.01 + 0.3 * 0.55 ^ 2), 1e-6), SkillCheck.last.chance)
SkillCheck.clearBotch()
M.roll = 0.5
check("roll over it: clean", SkillCheck.attempt("Mantle") and not SkillCheck.botched())
M.roll = nil

-------------------------------------------------------------------------------
print("[4] Low Stamina Denies Maneuvers, and the deny sound")
local function mantleWall()
    M.reset(v3(0, 0, 0), 0)
    M.box("wall", -100, 60, 0, 100, 200, 100)
    M.run(0.2)
end
local function hangGrab()
    M.reset(v3(0, 0, 60), 0)
    M.box("cliff", -300, 60, 0, 300, 400, 220)
    M.player.vz = 250
    M.pitch = 0.4
    M.pressed.Jump = true
    for _ = 1, 30 do M.step(); if M.state() == "LedgeHang" then break end end
end
set(50, 50, 50, 1.0)
-- off (the default): too little fatigue never refuses; the move empties the bar
mantleWall()
M.stats.fatigue.current = 3   -- Mantle costs 10
clearSounds()
M.pressed.Jump = true
M.step()
check("default (off): fatigue 3, Mantle anyway", M.state() == "Mantle", M.state())
check("...emptying the bar", near(M.stats.fatigue.current, 0), M.stats.fatigue.current)
check("...at the empty bar's stumble chance, not a certainty (31%)", near(SkillCheck.last.chance, 0.31, 1e-6), SkillCheck.last.chance)
M.pressed = {}
M.run(1.5)
set(50, 50, 0, 0.0, 1.0)
M.setSetting("skillDifficulty", 3)
check("never certain, whatever the settings (90% cap)", SkillCheck.stumbleChance("WallJump") <= 0.9, SkillCheck.stumbleChance("WallJump"))
M.setSetting("skillDifficulty", nil)
set(50, 50, 50, 1.0)
-- on: refused, silently on the ground
M.setSetting("lowStaminaDenies", true)
M.setSetting("soundDeny", true)
mantleWall()
M.stats.fatigue.current = 9
clearSounds()
M.pressed.Jump = true
M.step()
check("on: fatigue 9 < 10, no Mantle", M.state() ~= "Mantle", M.state())
check("...and no deny sound on the ground (deny is for the hang's climb)", #M.sounds == 0, table.concat(sounds(), ","))
M.pressed = {}
M.run(1.5)
mantleWall()
M.stats.fatigue.current = 10
clearSounds()
M.pressed.Jump = true
M.step()
check("on: exactly enough, Mantle", M.state() == "Mantle", M.state())
check("mantle sound, no deny", sounds()[1] and sounds()[1]:match("^mantle") ~= nil and #M.sounds == 1, table.concat(sounds(), ","))
M.pressed = {}
M.run(1.5)
-- the hang: a climb refused for fatigue is the deny sound
M.stats.fatigue.current = 200
hangGrab()
M.pressed = {}
M.run(0.4)
M.stats.fatigue.current = 2
clearSounds()
M.pressed.Jump = true
M.step()
check("on, hanging, too tired: no climb", M.state() == "LedgeHang", M.state())
check("...and the deny sound", sounds()[1] == "deny", table.concat(sounds(), ","))
for _ = 1, 30 do M.step() end
local n = 0 for _, x in ipairs(sounds()) do if x == "deny" then n = n + 1 end end
check("once per press, not every frame", n == 1, n)
M.pressed = {}
M.setSetting("soundDeny", nil)
M.run(0.3)
clearSounds()
M.pressed.Jump = true
M.step()
check("Denied Move Sound off (the default): silent", #M.sounds == 0, table.concat(sounds(), ","))
M.pressed = {}
M.setSetting("lowStaminaDenies", nil)
M.run(0.3)
M.pressed.Jump = true
M.step()
check("off again: the same tired climb goes", M.state() == "Mantle", M.state())
M.pressed = {}
M.run(1.5)
M.stats.fatigue.current = 200
-- a WallBoost refused from the hang is not a climb: no deny
M.setSetting("soundDeny", true)
M.setSetting("stateWallBoost", false)
hangGrab()
M.pressed = {}
M.run(0.4)
clearSounds()
M.pressed.MoveRight = true
M.pressed.Jump = true
M.step()
check("a refused Wall Boost makes no deny sound", #M.sounds == 0 or sounds()[1] ~= "deny", table.concat(sounds(), ","))
M.pressed = {}
M.setSetting("stateWallBoost", nil)
M.setSetting("soundDeny", nil)
M.run(2)

-------------------------------------------------------------------------------
print("[5] move sounds")
set(50, 50, 50, 1.0)
local seen, repeats, last = {}, 0, nil
for _ = 1, 30 do
    clearSounds()
    Sfx.play("vault")
    local s = sounds()[1]
    seen[s] = true
    if s == last then repeats = repeats + 1 end
    last = s
end
check("every vault sound gets used", seen.vault1 and seen.vault2 and seen.vault3)
check("never the same one twice running", repeats == 0, repeats)
clearSounds()
for _ = 1, 8 do Sfx.hand() end
local hands = sounds()
local alt = true
for i = 2, #hands do if hands[i]:sub(1, 7) == hands[i - 1]:sub(1, 7) then alt = false end end
check("ledge hands alternate left and right", alt and #hands == 8, table.concat(hands, ","))
local l1, l2 = false, false
for _, h in ipairs(hands) do if h == "ledge_l1" then l1 = true elseif h == "ledge_l2" then l2 = true end end
check("and vary within a side (l1 and l2 both heard)", l1 and l2, table.concat(hands, ","))
M.setSetting("soundVolume", 0.3)
clearSounds(); Sfx.play("roll")
check("the volume setting is passed", M.sounds[1] and near(M.sounds[1].volume, 0.3), M.sounds[1] and M.sounds[1].volume)
M.setSetting("soundVolume", nil)
M.setSetting("soundEnabled", false)
clearSounds(); Sfx.play("roll"); Sfx.hand(); Sfx.deny()
check("Move Sounds off: silent", #M.sounds == 0, #M.sounds)
M.setSetting("soundEnabled", nil)

-- through the state machine
M.stats.fatigue.current = 200
clearSounds()
hangGrab()
check("a ledge catch: one hand", M.state() == "LedgeHang" and #sounds() == 1 and sounds()[1]:match("^ledge_") ~= nil,
    M.state() .. " " .. table.concat(sounds(), ","))
M.pressed = {}
M.pressed.MoveRight = true
for _ = 1, 200 do M.step(); if #sounds() >= 3 then break end end
M.pressed = {}
local hs = sounds()
check("shimmy steps: one hand each, alternating", #hs >= 3 and hs[2]:sub(1, 7) ~= hs[3]:sub(1, 7), table.concat(hs, ","))
for _ = 1, 120 do M.step(); if M.state() == "LedgeHang" then break end end
clearSounds()
M.setSetting("backDismount", nil)
M.pressed.MoveBackward = true
M.run(0.4)
M.pressed = {}
check("Back lets go, with the dismount sound", M.state() ~= "LedgeHang" and sounds()[1] == "dismount",
    M.state() .. " " .. table.concat(sounds(), ","))
M.run(2)

-------------------------------------------------------------------------------
print("[6] first-person camera tilt")
M.cameraMode = 0
set(50, 50, 50, 1.0)
mantleWall()
M.pressed.Jump = true
M.step()
M.pressed = {}
local peak = 0
for _ = 1, 90 do
    M.step()
    if M.extraPitch > peak then peak = M.extraPitch end
    if M.state() ~= "Mantle" then break end
end
check("Mantle dips the view (first person)", peak > math.rad(8) and peak <= math.rad(9.01), math.deg(peak))
check("and gives it back at the end", M.extraPitch == 0 and M.extraRoll == 0, M.extraPitch)
M.run(1)
M.cameraMode = 2
mantleWall()
M.extraPitch = 0
M.pressed.Jump = true
M.step()
M.pressed = {}
peak = 0
for _ = 1, 90 do M.step(); if M.extraPitch > peak then peak = M.extraPitch end end
check("third person: no tilt", peak == 0, math.deg(peak))
M.cameraMode = 0
M.setSetting("cameraTilt", false)
mantleWall()
M.pressed.Jump = true
M.step()
M.pressed = {}
peak = 0
for _ = 1, 90 do M.step(); if M.extraPitch > peak then peak = M.extraPitch end end
check("Camera Tilt off: no tilt", peak == 0, math.deg(peak))
M.setSetting("cameraTilt", nil)
-- the profiles: vault the least, roll the most, each rising and returning
check("vault < mantle < roll", CamTilt.PROFILES.vault.pitch < CamTilt.PROFILES.mantle.pitch
    and CamTilt.PROFILES.mantle.pitch < CamTilt.PROFILES.roll.pitch)
check("the dip shape: 0 at the ends, 1 at the peak",
    CamTilt.shape(0, 0.4) == 0 and near(CamTilt.shape(0.4, 0.4), 1) and CamTilt.shape(1, 0.4) == 0
    and CamTilt.shape(0.2, 0.4) > 0.5 and CamTilt.shape(0.8, 0.4) > 0)
CamTilt.start("roll", 1.0)
local rp = 0
for _ = 1, 70 do CamTilt.tick(1 / 60); rp = math.max(rp, M.extraPitch) end
check("a roll tips the view down about 32 degrees and back", near(math.deg(rp), 32, 0.5) and M.extraPitch == 0, math.deg(rp))

-- Vault: the tilt follows the clip drawn (pwvault1 leans left, pwvault3 right)
local seenSide = {}
for _ = 1, 24 do
    M.reset(v3(0, 0, 0), 0)
    M.box("crate", -60, 60, 0, 60, 100, 50)
    M.run(0.2)
    M.anim.played = {}
    M.pressed.Jump = true
    M.step()
    M.pressed = {}
    local clip
    for _, g in ipairs(M.anim.played) do if g:match("^pwvault") then clip = g end end
    local maxRoll, minRoll, maxPitch = 0, 0, 0
    for _ = 1, 60 do
        M.step()
        maxRoll = math.max(maxRoll, M.extraRoll); minRoll = math.min(minRoll, M.extraRoll)
        maxPitch = math.max(maxPitch, M.extraPitch)
        if M.state() ~= "Vault" then break end
    end
    -- the engine's extra roll: + leans the view left
    local side = (maxRoll > math.rad(3) and "left") or (minRoll < -math.rad(3) and "right") or "ahead"
    if clip then seenSide[clip] = seenSide[clip] or {}; seenSide[clip][side] = true end
    M.run(1)
end
local function only(clip, side)
    local t = seenSide[clip]
    if not t then return false end
    for k in pairs(t) do if k ~= side then return false end end
    return t[side] == true
end
check("vault tilt follows the clip: pwvault1 rolls left", only("pwvault1", "left"), seenSide.pwvault1 and next(seenSide.pwvault1))
check("...pwvault2 goes over straight", only("pwvault2", "ahead"), seenSide.pwvault2 and next(seenSide.pwvault2))
check("...pwvault3 rolls right", only("pwvault3", "right"), seenSide.pwvault3 and next(seenSide.pwvault3))

-------------------------------------------------------------------------------
print("[7] Vault and Mantle need movement")
M.setSetting("needMovement", true)
set(50, 50, 50, 1.0)
-- the engine's speed reads above 0 on the jump press itself (the jump's
-- upward part is in its speed factor): no direction held is no run-up
M.speed = 200
mantleWall()
M.pressed.Jump = true
M.step()
check("no direction held (speed above 0 from the jump): a jump, not a Mantle", M.state() ~= "Mantle", M.state())
M.pressed = {}
M.run(2)
mantleWall()
M.pressed.MoveForward = true
M.speed = 0
M.step()
M.pressed.Jump = true
M.step()
check("forward held but no speed (over-encumbered): no Mantle", M.state() ~= "Mantle", M.state())
M.pressed = {}
M.run(2)
M.speed = 200
mantleWall()
M.pressed.MoveForward = true
M.step()
M.pressed.Jump = true
M.step()
check("moving forward: Mantle", M.state() == "Mantle", M.state())
M.pressed = {}
M.run(1.5)
mantleWall()
M.pressed.MoveLeft = true
M.step()
M.pressed.Jump = true
M.step()
check("strafing counts as moving: Mantle", M.state() == "Mantle", M.state())
M.pressed = {}
M.run(1.5)
mantleWall()
M.pressed.MoveBackward = true
M.step()
M.pressed.Jump = true
M.step()
check("backing off the wall: no Mantle", M.state() ~= "Mantle", M.state())
M.pressed = {}
M.run(2)
M.speed = 0
M.setSetting("needMovement", false)
mantleWall()
M.pressed.Jump = true
M.step()
check("setting off: Mantle from a standstill", M.state() == "Mantle", M.state())
M.pressed = {}
M.run(1.5)
M.setSetting("needMovement", true)
M.speed = 0
M.stats.fatigue.current = 200
hangGrab()
check("a ledge catch needs no movement", M.state() == "LedgeHang", M.state())
M.pressed = {}
M.run(0.4)
M.pressed.Jump = true
M.step()
check("nor the climb up from the hang", M.state() == "Mantle", M.state())
M.pressed = {}
M.run(1.5)
M.speed = nil
M.setSetting("needMovement", false)

-------------------------------------------------------------------------------
print("[8] a proud lip: a hang on a dock's rail climbs over it onto the deck")
local function railDock(railTop)
    M.reset(v3(0, 0, 60), 0)
    M.box("deck", -300, 60, 0, 300, 400, 150)            -- the deck, 150 up
    M.box("rail", -300, 60, 150, 300, 76, railTop)        -- a beam along its edge, 16 deep
    M.player.vz = 250
    M.pitch = 0.4
    M.pressed.Jump = true
    for _ = 1, 40 do M.step(); if M.state() == "LedgeHang" then break end end
    M.pressed = {}
end
M.stats.fatigue.current = 200
-- (the sim's sensor vaults the rail from the ground; the hang is what is tested)
M.setSetting("stateVault", false)
railDock(240)
local hungRail = M.state() == "LedgeHang"
check("caught the rail (top 240, the deck 90 below it)", hungRail, M.state())
M.run(0.4)
M.pressed.Jump = true
M.step()
M.pressed = {}
check("the climb is not refused (\"floor too low\" before)", M.state() == "Mantle", M.state())
M.run(3)
check("...and ends on the deck", M.state() == "Idle" and math.abs(M.player.position.z - 150) < 3, M.state() .. " z " .. M.player.position.z)
M.setSetting("stateVault", nil)
-- a wall with nothing within a short drop behind it stays refused
M.reset(v3(0, 0, 60), 0)
M.box("wall", -300, 60, 0, 300, 70, 240)
M.player.vz = 250
M.pitch = 0.4
M.pressed.Jump = true
for _ = 1, 40 do M.step(); if M.state() == "LedgeHang" then break end end
M.pressed = {}
M.run(0.4)
M.pressed.Jump = true
M.step()
M.pressed = {}
check("a thin wall, the ground 240 down behind it: no climb", M.state() ~= "Mantle", M.state())
M.run(3)

print(string.format("%d passed, %d failed", pass, fail))
if fail > 0 then os.exit(1) end
