-- No AnimRefresh: FLOW keeps its pose through a model rebuild (a first/third-
-- person switch) from a playBlended handler, run inside the engine's rebuild.
--   python3 tools/sim/run_lua.py tools/sim/test_rebuild.lua .
-- The mock's M.rebuild() drops every animation state and replays the engine's
-- through the handlers, as NpcAnimation::rebuild -> refreshCurrentAnims does.
MOD_ROOT = arg[1] or "."
local here = (arg[0] or ""):match("^(.*)/[^/]*$") or "."
package.path = here .. "/?.lua;" .. package.path
local M = require("mock")
local Anim = require('scripts/Flow/playerAnim')

local pass, fail = 0, 0
local function check(name, cond, detail)
    if cond then pass = pass + 1; print("  ok   " .. name)
    else fail = fail + 1; print("  FAIL " .. name .. (detail and ("  -- " .. tostring(detail)) or "")) end
end
local function plays(g) local n = 0; for _, x in ipairs(M.anim.played) do if x == g then n = n + 1 end end; return n end

check("one handler registered at onActive", #M.playHandlers == 1, #M.playHandlers)
M.main.engineHandlers.onActive()
check("a second onActive does not register again", #M.playHandlers == 1, #M.playHandlers)

-- 1. a looping pose across a rebuild
local HANG = "pwwallhangidle"
Anim.setPose("LedgeHang", nil, true)
M.step()
local before, r0 = plays(HANG), Anim.restores
M.rebuild()
check("rebuild: the hang is replayed inside the rebuild", M.anim.playing[HANG] == true and plays(HANG) == before + 1)
check("rebuild: counted as one restore", Anim.restores == r0 + 1, Anim.restores - r0)
M.step(); M.enginePlay('walkforward'); M.enginePlay('idle')
check("later engine plays while it plays: no replay", plays(HANG) == before + 1, plays(HANG) - before)

-- 2. race: the engine plays over the old model before the rebuild
M.cameraMode = 2
M.enginePlay('walkforward')
check("race: a play before the rebuild does not replay", plays(HANG) == before + 1)
M.rebuild('walkforward')
check("race: the rebuild after it does", plays(HANG) == before + 2 and M.anim.playing[HANG] == true)
M.step()

-- 3. a pose that was cleared is not brought back
Anim.clearPose(); M.step()
local n = #M.anim.played
M.rebuild()
check("cleared pose: nothing replayed", #M.anim.played == n, #M.anim.played - n)

-- 4. a one-shot that ended on its own is not replayed by the next engine play
local WJ = "pwwalljump1"
Anim.setPose("WallJump", "brace", false)
M.step()
local wj = plays(WJ)
M.anim.playing[WJ] = nil   -- the clip ran out
M.step()
M.enginePlay('idle')
check("finished one-shot: the engine's idle does not restart it", plays(WJ) == wj, plays(WJ) - wj)
M.rebuild()
check("finished one-shot: nor does a rebuild", plays(WJ) == wj, plays(WJ) - wj)

-- 5. a one-shot cut by a rebuild resumes where it was
Anim.setPose("WallJump", "brace", false)
M.anim.completion[WJ] = 0.6
M.step()
wj = plays(WJ)
M.rebuild()
local o = M.anim.opts[WJ]
check("cut one-shot: replayed", plays(WJ) == wj + 1)
check("cut one-shot: resumes at its completion", o and o.startPoint and math.abs(o.startPoint - 0.6) < 1e-6,
    o and o.startPoint)

-- 5b. a one-shot whose last frame falls in the rebuild's frame is over, not
-- cut (a view switch the engine queued during a vault lands exactly there)
Anim.clearPose(); M.step()
Anim.setPose("WallJump", "brace", false)
M.anim.completion[WJ] = 0.7; M.step()
M.anim.completion[WJ] = 0.85; M.step()    -- 0.15 a frame: ends in the next
wj = plays(WJ)
M.anim.playing[WJ] = nil                    -- ran out in this frame's update
M.rebuild()
check("one-shot ending in the rebuild's frame: not replayed", plays(WJ) == wj, plays(WJ) - wj)
Anim.setPose("WallJump", "brace", false)
M.anim.completion[WJ] = 0.5; M.step()
M.anim.completion[WJ] = 0.6; M.step()
wj = plays(WJ)
M.rebuild()
check("one-shot with frames left: replayed", plays(WJ) == wj + 1, plays(WJ) - wj)

-- 5c. the same one-shot played again after it ended is watched again
Anim.clearPose(); M.step()
Anim.setPose("WallJump", "brace", false); M.step()
M.anim.playing[WJ] = nil; M.step(); M.step()      -- over, and passed over
Anim.setPose("WallJump", "brace", false)
M.anim.completion[WJ] = 0.3; M.step()
wj = plays(WJ)
M.rebuild()
check("same one-shot again: replayed after a rebuild", plays(WJ) == wj + 1, plays(WJ) - wj)
M.step(); wj = plays(WJ)
M.rebuild()
check("...and after a second rebuild", plays(WJ) == wj + 1, plays(WJ) - wj)

-- 6. a clip started this frame counts if the next frame rebuilds
Anim.clearPose(); M.step()
M.anim.completion[WJ] = nil
Anim.setPose("LedgeHang", nil, true)   -- as a state would, inside onUpdate
M.main.engineHandlers.onUpdate(1 / 60)
before = plays(HANG)
M.rebuild()
check("started the frame before: replayed", plays(HANG) == before + 1)

-- 7. the handler never cancels the engine's play, and survives an error
local okReturn = true
for _, h in ipairs(M.playHandlers) do if h('idle', {}) == false then okReturn = false end end
check("handler never returns false", okReturn)

-- 8. view change empties the group cache (the 1st-person skeleton differs)
M.cameraMode = 0
M.rebuild()                   -- into first person
local hasCalls = 0
local animation = require('openmw.animation')
local realHas = animation.hasGroup
animation.hasGroup = function(...) hasCalls = hasCalls + 1; return realHas(...) end
Anim.groupExists(HANG)
local c1 = hasCalls
M.enginePlay('idle')          -- same view: cache kept
Anim.groupExists(HANG)
check("same view: group cache kept", hasCalls == c1)
M.cameraMode = 2
M.rebuild()
Anim.groupExists(HANG)
check("view changed: group cache rebuilt", hasCalls > c1)
animation.hasGroup = realHas

print(string.format("%d passed, %d failed", pass, fail))
if fail > 0 then os.exit(1) end
