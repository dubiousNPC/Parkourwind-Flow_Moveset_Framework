-- No SharedRay: the sensor aims with the engine's focus ray (camera.getFocusRay,
-- OpenMW 0.52) and casts a physics view ray only where that cannot see.
--   python3 tools/sim/run_lua.py tools/sim/test_lookray.lua .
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
local function settle()
    M.pressed = {}
    for _ = 1, 600 do
        M.step()
        if M.state() == "Idle" and M.grounded() then break end
    end
    M.run(0.3)
end
-- a 115 wall `d` ahead; Jump; what did it do, and how many view rays
local function jumpAt(d, pitch)
    M.reset(v3(0, 0, 0), 0)
    M.pitch = pitch or 0
    M.box("wall", -100, d, 0, 100, d + 140, 115)
    M.run(0.2)
    local v0 = Sensor.viewRays
    M.pressed.Jump = true
    M.step()
    local st = M.state()
    M.pressed = {}
    M.run(1.2); settle()
    return st, Sensor.viewRays - v0
end

check("the engine's focus ray is there (0.52)", Sensor.hasFocusRay == true)
check("SharedRay is not used", M.I.SharedRay == nil)

local st, vr = jumpAt(60)
check("wall in reach, focus ray sees it: Mantle", st == "Mantle", st)
check("...and no physics view ray was cast", vr == 0, vr)

-- terrain: the focus ray ignores it ([Game] terrain obstructs focus = false).
-- The wall box stands in for a terrain face (an exterior cell).
M.focusOverride = function() return { hit = false } end
st, vr = jumpAt(60)
check("focus ray blind (terrain): Mantle through the view ray", st == "Mantle", st)
check("...one view ray, on the jump frame only", vr >= 1 and vr <= 2, vr)

-- an interior: no terrain, so the focus ray's miss is final - no view ray
M.player.cell.isExterior = false
st, vr = jumpAt(400)
check("interior, focus ray sees nothing: no view ray", vr == 0, vr)
M.player.cell.isExterior = true
M.focusOverride = nil

-- past the activation reach (a mod that shortens iMaxActivateDist): the focus
-- ray stops short of the wall, and the wall starts above the knee scan
local function highWall(d)
    M.reset(v3(0, 0, 0), 0)
    M.box("wall", -100, d, 40, 100, d + 140, 115)
    M.run(0.2)
    local v0 = Sensor.viewRays
    M.pressed.Jump = true
    M.step()
    local s = M.state()
    M.pressed = {}
    M.run(1.2); settle()
    return s, Sensor.viewRays - v0
end
M.gmst = { iMaxActivateDist = 30 }; M.focusRange = 30
st, vr = highWall(60)
check("wall past the focus ray's end: Mantle through the view ray", st == "Mantle", st)
check("...which was cast", vr >= 1, vr)
M.gmst = nil; M.focusRange = nil
st, vr = highWall(60)
check("same wall inside the focus ray: Mantle, no view ray", st == "Mantle" and vr == 0, st .. " " .. vr)

-- the focus ray sees a wall that is out of FLOW's reach: no move
M.focusOverride = nil
st = jumpAt(170)
check("wall out of reach: no Mantle", st ~= "Mantle" and st ~= "Vault", st)

-- looking up: no view ray is cast at all
M.focusOverride = function() return { hit = false } end
st, vr = jumpAt(60, 1.5)   -- near straight up
check("looking straight up: no view ray", vr == 0, vr)
M.pitch = 0
M.focusOverride = nil

-- idle: nothing asked, nothing cast
M.reset(v3(0, 0, 0), 0)
M.box("wall", -100, 60, 0, 100, 200, 115)
M.run(0.2)
local v0 = Sensor.viewRays
M.run(2.0)
check("standing at a wall, no input: no view ray", Sensor.viewRays == v0, Sensor.viewRays - v0)

print(string.format("%d passed, %d failed", pass, fail))
if fail > 0 then os.exit(1) end
