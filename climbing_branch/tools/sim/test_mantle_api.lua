-- I.Flow.findMantle / I.Flow.mantle (interface v6, 2026-12-16): a mod that
-- holds the player against a wall (Rope Arrow at a rope's top) asks FLOW for
-- its Mantle.
--   python3 tools/sim/run_lua.py tools/sim/test_mantle_api.lua .
MOD_ROOT = arg[1] or "."
local here = (arg[0] or ""):match("^(.*)/[^/]*$") or "."
package.path = here .. "/?.lua;" .. package.path
local M = require("mock")
local v3 = M.v3
local Sensor = require('scripts/Flow/core/sensor')

local pass, fail = 0, 0
local function check(name, cond, detail)
    if cond then pass = pass + 1; print("  ok   " .. name)
    else fail = fail + 1; print("  FAIL " .. name .. (detail and ("  -- " .. tostring(detail)) or "")) end
end
local F
-- held on a rope: feet 60 up, against a cliff whose top is 160 above them
-- (1.25 body heights: a hand hold)
local function onRope(extra)
    M.reset(v3(0, 0, 60), 0)
    M.box("cliff", -300, 60, 0, 300, 400, 220)
    if extra then extra() end
    F = M.main.interface
    M.player.vz = 0
end

print("[1] from a rope")
onRope()
F.yield("RopeArrow")
local plan, why = F.findMantle({ yaw = 0 })
check("findMantle while yielded finds the lip", plan ~= nil and plan.ledge ~= nil, why)
check("the lip is the cliff top", plan and math.abs(plan.ledge.z - 220) < 2, plan and plan.ledge)
local ok, why2 = F.mantle(plan)
check("mantle while yielded: refused", ok == false and why2 == "yielded", tostring(ok) .. " " .. tostring(why2))
check("still yielded and Idle", F.isYielded() and M.state() == "Idle", M.state())
F.resume("RopeArrow")
ok, why2 = F.mantle(plan)
check("after resume: mantle(plan) enters Mantle", ok == true and M.state() == "Mantle", tostring(why2) .. " " .. M.state())
M.run(1.5)
check("and climbs onto the top", M.player.position.z >= 219 and M.state() == "Idle",
    tostring(M.player.position) .. " " .. M.state())

print("[2] what it refuses")
onRope()
plan, why = F.findMantle({ yaw = math.pi })
check("facing away from the wall: no lip", plan == nil and type(why) == "string", why)
onRope(function() M.box("lintel", -300, 60, 225, 300, 400, 260) end)
plan, why = F.findMantle({ yaw = 0 })
check("no room over the lip: nil", plan == nil, why)
onRope()
M.setSetting("stateMantle", false)
plan, why = F.findMantle({ yaw = 0 })
check("Mantle switched off: nil, says so", plan == nil and why == "Mantle is disabled", why)
ok, why2 = F.mantle({ yaw = 0 })
check("mantle with no plan and Mantle off: false", ok == false, why2)
M.setSetting("stateMantle", nil)

print("[3] no side effects")
onRope()
Sensor.data.interaction, Sensor.data.debugReason = "Vault", "kept"
plan = F.findMantle({ yaw = 0 })
check("FLOW's own sensor table is left as it was", Sensor.data.interaction == "Vault" and Sensor.data.debugReason == "kept",
    tostring(Sensor.data.interaction) .. " " .. tostring(Sensor.data.debugReason))
check("looking changes no state", M.state() == "Idle", M.state())

print("[4] from the ground, by the ground sensor")
M.reset(v3(0, 0, 0), 0)
M.box("wall", -100, 60, 0, 100, 200, 100)    -- 78% of height: a mantle, not a hand hold
F = M.main.interface
M.run(0.2)
plan, why = F.findMantle()
check("no yaw: the facing; a waist-high wall found by the ground sensor", plan and math.abs(plan.ledge.z - 100) < 2, why)
ok = F.mantle({})
check("mantle without a plan looks for itself", ok == true and M.state() == "Mantle", M.state())

print(string.format("%d passed, %d failed", pass, fail))
if fail > 0 then os.exit(1) end
