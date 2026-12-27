-- Logging only in debug mode; the Debug HUD can be dragged (TimeHUD's way).
--   python3 tools/sim/run_lua.py tools/sim/test_debuglog.lua .
MOD_ROOT = arg[1] or "."
local here = (arg[0] or ""):match("^(.*)/[^/]*$") or "."
package.path = here .. "/?.lua;" .. package.path

-- every print, from the moment the mod loads
local printed = {}
local realPrint = print
print = function(...)
    local t = {}
    for i = 1, select('#', ...) do t[#t + 1] = tostring((select(i, ...))) end
    printed[#printed + 1] = table.concat(t, ' ')
end

local M = require("mock")
local v3 = M.v3
local util = require('openmw.util')
local Log = require('scripts/Flow/core/log')
local StateManager = require('scripts/Flow/core/state_manager')
local DebugHUD = require('scripts/Flow/core/debug_hud')

local pass, fail = 0, 0
local function check(name, cond, detail)
    if cond then pass = pass + 1; realPrint("  ok   " .. name)
    else fail = fail + 1; realPrint("  FAIL " .. name .. (detail and ("  -- " .. tostring(detail)) or "")) end
end

-- debug off (the default): load, moves, an error path - nothing printed
check("debug off by default", Log.on() == false)
M.reset(v3(0, 0, 0), 0)
M.box("wall", -100, 60, 0, 100, 200, 115)
M.run(0.2)
M.pressed.Jump = true; M.step(); M.pressed = {}
M.run(1.5)
StateManager.setState("NoSuchState")             -- an error FLOW used to print
Log.print("x"); Log.printf("%d", 1)
check("debug off: nothing printed (load, a mantle, an invalid state)", #printed == 0,
    printed[1])

-- debug on
M.setSetting("debugMode", true)
printed = {}
StateManager.setState("NoSuchState")
check("debug on: the error is printed", #printed == 1 and printed[1]:find("invalid state") ~= nil, printed[1])
Log.printf("%s %d", "n", 5)
check("debug on: Log.printf formats", printed[#printed] == "n 5", printed[#printed])

-- the HUD
M.ui = {}
DebugHUD.destroy()
DebugHUD.update("Idle", "sensor", "op")
local e = DebugHUD.element
check("HUD created", e ~= nil and #M.ui == 1)
local L = e.layout
check("unlocked: Modal layer, drag events", L.layer == "Modal" and L.events and L.events.mousePress ~= nil, L.layer)
check("unlocked: a box marks the grab area", L.template and L.template.name == "boxTransparent")
check("default spot: 70% across, 80% down", math.abs(L.props.position.x - 1344) < 1 and math.abs(L.props.position.y - 864) < 1,
    L.props.position.x .. "," .. L.props.position.y)
check("text lines filled", DebugHUD.lines.state.props.text == "STATE: Idle" and DebugHUD.lines.action.props.text == "LAST OP: op")

-- drag: press, move twice, release (TimeHUD's mousePress / mouseMove / mouseRelease)
local v2 = util.vector2
L.events.mousePress({ button = 1, position = v2(1400, 800) }, L)
L.events.mouseMove({ position = v2(1300, 700) }, L)
L.events.mouseMove({ position = v2(1250, 650) }, L)
check("dragging moves it by the mouse delta", L.props.position.x == 1344 - 150 and L.props.position.y == 864 - 150,
    L.props.position.x .. "," .. L.props.position.y)
check("not saved while dragging", M.settings.debugHudX == nil)
L.events.mouseRelease({ button = 1, position = v2(1250, 650) }, L)
check("saved on release", M.settings.debugHudX == 1194 and M.settings.debugHudY == 714,
    tostring(M.settings.debugHudX) .. "," .. tostring(M.settings.debugHudY))
L.events.mouseMove({ position = v2(1000, 400) }, L)
check("moving after release does nothing", L.props.position.x == 1194)
L.events.mousePress({ button = 3, position = v2(1, 1) }, L)
L.events.mouseMove({ position = v2(500, 500) }, L)
check("right button does not drag", L.props.position.x == 1194)

-- dragged off screen: kept grabbable
L.events.mousePress({ button = 1, position = v2(0, 0) }, L)
L.events.mouseMove({ position = v2(-5000, -5000) }, L)
L.events.mouseRelease({ button = 1, position = v2(-5000, -5000) }, L)
check("clamped: some of it stays on screen", L.props.position.x == 40 - 350 and L.props.position.y == 40,
    L.props.position.x .. "," .. L.props.position.y)

-- the position typed on the settings page is followed
M.setSetting("debugHudX", 100); M.setSetting("debugHudY", 500)
DebugHUD.update("Idle", "sensor", "op")
check("typed position followed", L.props.position.x == 100 and L.props.position.y == 500)
check("the same element (moved, not rebuilt)", DebugHUD.element == e)

-- lock: rebuilt on the HUD layer, no events, same spot
M.setSetting("debugHudLock", true)
DebugHUD.update("Idle", "sensor", "op")
local L2 = DebugHUD.element.layout
check("locked: HUD layer, no events, no box", L2.layer == "HUD" and L2.events == nil and L2.template == nil, L2.layer)
check("locked: same spot", L2.props.position.x == 100 and L2.props.position.y == 500)
check("the old element destroyed", e.destroyed == true)

-- HUD hidden (ToggleHUD): the Modal layer would not hide by itself
M.setSetting("debugHudLock", false)
M.hudVisible = false
DebugHUD.update("Idle", "sensor", "op")
check("hidden with the HUD", DebugHUD.element.layout.props.visible == false)
M.hudVisible = nil

M.setSetting("debugMode", false)
check("debug off again: HUD calls are no-ops", (function() DebugHUD.update("a", "b", "c"); return true end)())
printed = {}
StateManager.setState("NoSuchState")
check("debug off again: silent", #printed == 0)

print = realPrint
print(string.format("%d passed, %d failed", pass, fail))
if fail > 0 then os.exit(1) end
