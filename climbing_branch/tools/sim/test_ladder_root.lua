-- Ladder, root mode (2026-12-22 prototype): mode choice, tilt, Levitate for
-- the climb speed, controls, clips, Jump to let go, Jump + side to jump off,
-- top and bottom. The mock has no flying physics, so the climb itself is
-- moved by hand along the ladder; the engine run is flow_ladder.lua.
--   python3 tools/sim/run_lua.py tools/sim/test_ladder_root.lua .
MOD_ROOT = arg[1] or "."
local here = (arg[0] or ""):match("^(.*)/[^/]*$") or "."
package.path = here .. "/?.lua;" .. package.path
local M = require("mock")
local v3 = M.v3
local Ladder = require('scripts/Flow/states/ladder')

local pass, fail = 0, 0
local function check(name, cond, detail)
    if cond then pass = pass + 1; print("  ok   " .. name)
    else fail = fail + 1; print("  FAIL " .. name .. (detail and ("  -- " .. tostring(detail)) or "")) end
end

local THIRD = 2
local function ladderWorld(top, opts)
    opts = opts or {}
    M.reset(v3(0, 0, 0), 0)
    M.run(1.0)    -- past the re-grab window of an earlier let-go
    M.cameraMode = opts.camera or THIRD
    M.box("ex_ladder_01", -20, 40, 0, 20, 45, top)
    if opts.platform then M.box("loft", -200, 45, 0, 200, 300, top) end
    M.run(0.2)
    M.pressed = { MoveForward = true }
    for _ = 1, 20 do M.step(); if M.state() == "Ladder" then break end end
end
-- move along the ladder by hand (the engine's job) while the state runs
local function climb(sec, dz)
    local p0 = M.player.position
    for _ = 1, math.floor(sec * 60) do
        local p = M.player.position
        -- x, y held: the mock walks a pitched actor flat, the engine doesn't
        M.player.position = v3(p0.x, p0.y, p.z + dz / 60)
        M.step(1 / 60)
        if M.state() ~= "Ladder" then return end
    end
end
local c = function() return M.player.controls end

print("[1] which climb")
ladderWorld(300)
local mode, t, pitch = Ladder.mode()
check("third person: root mode", M.state() == "Ladder" and mode == "root", tostring(mode))
check("the camera stays third person (no forced view)", M.cameraMode == THIRD and M.cameraStatic == nil, M.cameraMode)
check("a vertical face: pitched straight up", math.abs(pitch + math.pi / 2) < 1e-3, pitch)
check("Levitate brought to the climb speed's magnitude (not 200)", (M.effects.Levitate or 0) > 0 and M.effects.Levitate < 50,
    M.effects.Levitate)
M.run(0.3)
local ap = M.player.rotation:getPitch()
check("the actor is pitched up the ladder ...", math.abs(ap + math.pi / 2) < 1e-3, ap)
check("... and the view isn't: extra pitch takes it back out (view level)", math.abs(ap + M.extraPitch) < 1e-3,
    string.format("actor %.2f extra %.2f", ap, M.extraPitch))
M.mouse = { pitch = 0.01, yaw = 0.02 }
M.run(0.5)
M.mouse = nil
M.step()
local vp, vy = Ladder.view()
check("mouse look still moves the view (pitch, yaw)", vp > 0.2 and vy > 0.4, string.format("%.2f %.2f", vp, vy))
check("... the actor's yaw stays on the ladder", math.cos(M.player.rotation:getYaw()) > 0.999, M.player.rotation:getYaw())
M.pressed = { Sneak = true }; M.step(); M.pressed = {}; M.run(1.0)
ladderWorld(300, { camera = 0 })
check("first person: root mode too", M.state() == "Ladder" and Ladder.mode() == "root", tostring(Ladder.mode()))
M.setSetting("ladderRootMotion", false)
ladderWorld(300)
check("setting off: the scripted climb", Ladder.mode() == "tween", tostring(Ladder.mode()))
M.setSetting("ladderRootMotion", nil)

print("[2] tilt")
local function deg(tv) return math.deg(math.asin(tv.z)) end
check("normal (0,-1,0): 90 deg", math.abs(deg(Ladder.tangentFrom(v3(0, -1, 0))) - 90) < 0.1)
check("normal (0,-.87,.5): 60 deg", math.abs(deg(Ladder.tangentFrom(v3(0, -0.866, 0.5))) - 60) < 0.2)
check("normal (0,-.71,.71): 45 deg", math.abs(deg(Ladder.tangentFrom(v3(0, -0.7071, 0.7071))) - 45) < 0.2)
local t45 = Ladder.tangentFrom(v3(0, -0.7071, 0.7071))
check("45: the tangent leans into the ladder (+y here)", t45.y > 0.6, t45.y)
check("near-flat: climbed straight up", deg(Ladder.tangentFrom(v3(0, -0.1, 0.995))) == 90)

print("[3] controls and clips")
ladderWorld(600)
climb(1.5, 110)
check("up held: movement +1", c().movement == 1, c().movement)
check("pitch held on the target", math.abs(M.player.rotation:getPitch() + math.pi / 2) < 1e-3, M.player.rotation:getPitch())
check("up: dbsladderup", M.anim.played[#M.anim.played] == "dbsladderup", M.anim.played[#M.anim.played])
M.pressed = { MoveBackward = true }
climb(0.3, 0)
check("down held: movement -1 (back, still facing up)", c().movement == -1, c().movement)
check("down: dbsladderdwn", M.anim.played[#M.anim.played] == "dbsladderdwn", M.anim.played[#M.anim.played])
M.pressed = {}
climb(0.3, 0)
check("nothing held: still, dbsladderidle", c().movement == 0 and M.anim.played[#M.anim.played] == "dbsladderidle",
    tostring(c().movement) .. " " .. tostring(M.anim.played[#M.anim.played]))
local rays0 = M.rays
climb(1.0, 0)
check("probes 10 a second, not every frame (<= 40 rays/s)", M.rays - rays0 <= 40, M.rays - rays0)

print("[3b] a descent clip whose root travels forward")
ladderWorld(600)
climb(1.0, 110)
M.pressed = { MoveBackward = true }
climb(0.5, 110)     -- S held, but the body rises (the engine carries a forward clip forward)
local Anim = require('scripts/Flow/playerAnim')
check("seen rising: the descent moves to the upper body (LadderUpper)", Anim.pose() == "LadderUpper",
    tostring(Anim.pose()))
check("still S: movement -1, the engine's legs carry it", c().movement == -1, c().movement)
check("the upper-body clip is dbsladderdwn on the torso and arms", M.anim.opts.dbsladderdwn and M.anim.opts.dbsladderdwn.blendMask == 14,
    M.anim.opts.dbsladderdwn and M.anim.opts.dbsladderdwn.blendMask)
M.pressed = { MoveForward = true }
climb(0.3, 110)
check("up again: the full-body climb clip", Anim.pose() == "Ladder" and M.anim.played[#M.anim.played] == "dbsladderup",
    tostring(Anim.pose()))

print("[3c] first person: the view turns along the climb first")
ladderWorld(600, { camera = 0 })
M.run(0.3)
M.pressed = { MoveForward = true }
M.step()
check("W pressed: no movement yet, the view turns", c().movement == 0 and select(4, Ladder.view()), c().movement)
M.run(0.15)
local vmid = Ladder.view()
check("half way (0.15 s): the view part way up", vmid < -0.3 and vmid > -1.3, vmid)
M.run(0.2)
vmid = Ladder.view()
climb(0.5, 110)
check("after 0.3 s: looking up the ladder, climbing", math.abs(vmid + math.pi / 2) < 0.05 and c().movement == 1,
    string.format("%.2f %d", vmid, c().movement))
check("looking up the ladder = the actor's pitch: extra pitch ~0", math.abs(M.extraPitch) < 0.05, M.extraPitch)
M.pressed = { MoveBackward = true }
climb(1 / 60, 0)
check("S: stops while the view turns down", c().movement == 0, c().movement)
climb(0.4, 0)
local vd, vyd, pr = Ladder.view()
check("then looks down (at most 70 deg) and goes down", math.abs(vd - math.rad(70)) < 0.05 and c().movement == -1,
    string.format("%.2f %d", vd, c().movement))
check("going down: peering left (extra yaw) with the head tilted left (extra roll +)",
    pr == 1 and M.extraYaw < -0.3 and M.extraRoll > 0.15, string.format("peer %.2f yaw %.2f roll %.2f", pr, M.extraYaw, M.extraRoll))
M.pressed = {}
climb(0.4, 0)
local _, _, pr2 = Ladder.view()
check("stopped: the peer eases out", pr2 == 0 and math.abs(M.extraRoll) < 1e-6, pr2)
ladderWorld(600)
M.run(0.3)
M.pressed = { MoveForward = true }
climb(2 / 60, 0)
check("third person: no turn, the climb starts at once", c().movement == 1, c().movement)
climb(1.0, 110)
M.pressed = { MoveBackward = true }
climb(0.4, 0)
local _, _, pr3 = Ladder.view()
check("third person going down: no peer (first person only)", pr3 == 0 and M.extraRoll == 0, M.extraRoll)

print("[4] letting go")
ladderWorld(600)
climb(0.5, 0)
M.pressed = { MoveForward = true, Jump = true }
M.step()
check("Jump: let go, free fall (Airborne)", M.state() == "Airborne", M.state())
check("let go: Levitate back to 0", (M.effects.Levitate or 0) == 0, M.effects.Levitate)
check("let go: still third person, the extras released", M.cameraMode == THIRD and M.extraPitch == 0, M.cameraMode)
M.pressed = { MoveForward = true }
M.step(); M.step()
check("no re-grab straight after letting go (W still held)", M.state() ~= "Ladder", M.state())
ladderWorld(600)
climb(0.5, 0)
M.pressed = { MoveForward = true, MoveRight = true, Jump = true }
M.step()
check("Jump + right: jumps off to the right (WallBoost)", M.state() == "WallBoost", M.state())
local boost = M.eventData and M.eventData.FLOW_Boost_Start
local hv = boost and math.sqrt(boost.velocity.x ^ 2 + boost.velocity.y ^ 2) or 0
check("the side jump is a short hop: ~130 u/s out, apex 40 (a wall boost: 448, 160)",
    hv > 100 and hv < 160 and boost.velocity.z < 250, string.format("%.0f %.0f", hv, boost and boost.velocity.z or 0))
check("the arc goes right and away from the ladder", boost and boost.velocity.x > 100 and boost.velocity.y < 0,
    boost and string.format("%.0f %.0f %.0f", boost.velocity.x, boost.velocity.y, boost.velocity.z))
ladderWorld(600)
M.pressed = { MoveForward = true, Jump = true }   -- jump already held on the way in
M.step(); M.step()
check("a jump held from the walk in doesn't let go", M.state() == "Ladder", M.state())
M.pressed = { Sneak = true }
M.step()
check("Sneak lets go too", M.state() == "Airborne", M.state())

print("[5] top and bottom")
ladderWorld(200, { platform = true })
climb(3.0, 110)
check("the top: stepped off onto the loft (Idle)", M.state() == "Idle", M.state())
check("off the ladder, forward over it", M.player.position.y > 45, M.player.position)
ladderWorld(600)
climb(1.0, 110)
M.pressed = { MoveBackward = true }
climb(3.0, -110)
check("the bottom: down to the floor, Idle", M.state() == "Idle", M.state() .. " z " .. M.player.position.z)

print(string.format("%d passed, %d failed", pass, fail))
if fail > 0 then os.exit(1) end
