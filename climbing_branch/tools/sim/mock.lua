-- Mock OpenMW runtime for FLOW. Loads the real main.lua and global backend,
-- with a box world, a ray caster, simple gravity and a clock.
local ROOT = assert(MOD_ROOT, "set MOD_ROOT")
package.path = ROOT .. "/?.lua;" .. package.path

local M = { log = {}, events = {}, rays = 0, navQueries = 0,
            -- engine behaviour on real collision (see rayBox); on by default
            surfaceStartHits = true,
            -- SharedRay is a RENDERING ray: on a carved or decorated face its
            -- normal is the visual triangle's, not the collision plane's.
            -- Measured on ex_dae_wall_512_01 head-on: (0.93, -0.36, 0.08)
            -- where the physics ray gives (0, -1, 0). nil = no skew.
            renderNormal = nil }

---------------------------------------------------------------- util
local V3 = {}
V3.__index = V3
local function v3(x, y, z) return setmetatable({ x = x, y = y, z = z }, V3) end
V3.__add = function(a, b) return v3(a.x + b.x, a.y + b.y, a.z + b.z) end
V3.__sub = function(a, b) return v3(a.x - b.x, a.y - b.y, a.z - b.z) end
V3.__unm = function(a) return v3(-a.x, -a.y, -a.z) end
V3.__mul = function(a, b)
    if type(a) == "number" then a, b = b, a end
    return v3(a.x * b, a.y * b, a.z * b)
end
V3.__div = function(a, b) return v3(a.x / b, a.y / b, a.z / b) end
V3.__tostring = function(a) return string.format("(%.1f, %.1f, %.1f)", a.x, a.y, a.z) end
function V3:length() return math.sqrt(self.x ^ 2 + self.y ^ 2 + self.z ^ 2) end
function V3:normalize() local l = self:length(); return l > 0 and self / l or self end
function V3:dot(o) return self.x * o.x + self.y * o.y + self.z * o.z end
function V3:cross(o)
    return v3(self.y * o.z - self.z * o.y, self.z * o.x - self.x * o.z, self.x * o.y - self.y * o.x)
end
local V2 = {}
V2.__index = V2
local function v2(x, y) return setmetatable({ x = x, y = y }, V2) end
function V2:length() return math.sqrt(self.x ^ 2 + self.y ^ 2) end
V2.__add = function(a, b) return v2(a.x + b.x, a.y + b.y) end
V2.__sub = function(a, b) return v2(a.x - b.x, a.y - b.y) end

local Rot = {}
Rot.__index = Rot
local function rotZ(a) return setmetatable({ yaw = a, pitch = 0 }, Rot) end
function Rot:getYaw() return self.yaw end
-- the engine's sign: a positive pitch looks DOWN
function Rot:getPitch() return self.pitch or 0 end
function Rot:apply(v)
    -- yaw 0 faces +Y; positive yaw turns toward +X
    local c, s = math.cos(self.yaw), math.sin(self.yaw)
    return v3(v.x * c + v.y * s, -v.x * s + v.y * c, v.z)
end

local util = {
    vector3 = v3, vector2 = v2,
    transform = { rotateZ = rotZ },
    color = { rgb = function() return {} end, rgba = function() return {} end },
    clamp = function(x, a, b) return math.max(a, math.min(b, x)) end,
}
M.v3 = v3

---------------------------------------------------------------- world
M.boxes = {}
function M.box(id, minx, miny, minz, maxx, maxy, maxz)
    M.boxes[#M.boxes + 1] = { id = id, min = v3(minx, miny, minz), max = v3(maxx, maxy, maxz) }
end
function M.resetWorld()
    M.boxes = {}
    M.box("ground", -5000, -5000, -100, 5000, 5000, 0)
end

local function rayBox(from, to, b)
    local d = to - from
    local tmin, tmax, nrm = 0, 1, nil
    for _, ax in ipairs({ "x", "y", "z" }) do
        if math.abs(d[ax]) < 1e-9 then
            if from[ax] < b.min[ax] or from[ax] > b.max[ax] then return nil end
        else
            local t1 = (b.min[ax] - from[ax]) / d[ax]
            local t2 = (b.max[ax] - from[ax]) / d[ax]
            local n1 = -1
            if t1 > t2 then t1, t2 = t2, t1; n1 = 1 end
            if t1 > tmin then
                tmin = t1
                nrm = v3(ax == "x" and n1 or 0, ax == "y" and n1 or 0, ax == "z" and n1 or 0)
            end
            if t2 < tmax then tmax = t2 end
            if tmin > tmax then return nil end
        end
    end
    if not nrm then
        -- Origin inside or ON the box. Strictly inside: Bullet does not hit.
        -- On a face, measured in OpenMW 0.52 on real meshes: the face IS hit,
        -- at distance 0, with the normal facing the ray (a ray cast up from
        -- the top of a block hits that top, normal (0,0,-1)). The boxes here
        -- missed it, and with them every probe Flow started on the surface it
        -- had just found, which on real geometry refused every vault, mantle
        -- and ledge grab.
        if M.surfaceStartHits then
            for _, ax in ipairs({ "x", "y", "z" }) do
                local onMin = math.abs(from[ax] - b.min[ax]) < 1e-3
                local onMax = math.abs(from[ax] - b.max[ax]) < 1e-3
                if (onMin or onMax) and math.abs(d[ax]) > 1e-9 then
                    local s = d[ax] > 0 and -1 or 1
                    return 0, v3(ax == "x" and s or 0, ax == "y" and s or 0, ax == "z" and s or 0)
                end
            end
        end
        return nil
    end
    return tmin, nrm
end

-- A sphere of `radius` moved from `from` to `to` against one box: where its
-- centre is when it first touches, the normal there (from the box to the
-- centre: slanted at an edge or a corner) and the point of contact. A sphere
-- that starts touching the box does not hit it.
local function sphereBox(from, to, b, radius)
    local d = to - from
    local len = d:length()
    if len < 1e-9 then return nil end
    local function gap(t)
        local c = from + d * t
        local q = v3(math.max(b.min.x, math.min(b.max.x, c.x)), math.max(b.min.y, math.min(b.max.y, c.y)),
            math.max(b.min.z, math.min(b.max.z, c.z)))
        return (c - q):length(), c, q
    end
    local function inGrown(t)
        local c = from + d * t
        return c.x >= b.min.x - radius and c.x <= b.max.x + radius and c.y >= b.min.y - radius
            and c.y <= b.max.y + radius and c.z >= b.min.z - radius and c.z <= b.max.z + radius
    end
    local t0
    if inGrown(0) then
        if gap(0) <= radius then return nil end
        t0 = 0
    else
        local r = v3(radius, radius, radius)
        t0 = rayBox(from, to, { min = b.min - r, max = b.max + r })
        if not t0 then return nil end
    end
    -- on a face of the grown box this is the touch; past an edge of the box
    -- itself the sphere is still clear of it, and goes on
    local dt = 0.25 / len
    local t = t0
    while gap(t) > radius + 1e-6 do
        local nt = t + dt
        if nt > 1 or not inGrown(nt) then return nil end
        if gap(nt) <= radius then
            local lo, hi = t, nt
            for _ = 1, 20 do
                local mid = (lo + hi) * 0.5
                if gap(mid) <= radius then hi = mid else lo = mid end
            end
            nt = hi
        end
        t = nt
    end
    local g, c, q = gap(t)
    if g < 1e-6 then return nil end
    return t, (c - q) / g, q
end

-- `radius` (opt-in, M.sphereCasts = true): a sphere cast, as the engine does
-- one: the hit is the point of contact, not the sphere's centre. Without it a
-- probe with a radius is a plain ray here.
local function castRay(from, to, radius)
    M.rays = M.rays + 1
    radius = (M.sphereCasts and radius) or 0
    local best, bn, bb, bp = 2, nil, nil, nil
    for _, b in ipairs(M.boxes) do
        local t, n, p
        if radius > 0 then t, n, p = sphereBox(from, to, b, radius) else t, n = rayBox(from, to, b) end
        if t and t < best then best, bn, bb, bp = t, n, b, p end
    end
    if not bb then return { hit = false } end
    return { hit = true, hitPos = bp or (from + (to - from) * best), hitNormal = bn,
             hitObject = { recordId = bb.id } }
end
M.castRay = castRay

---------------------------------------------------------------- clock / events
M.now = 0
local queued = {}

---------------------------------------------------------------- actor
local stat = function(base) return setmetatable({ base = base, modifier = 0, damage = 0 }, {
    __index = function(t, k) if k == "modified" then return t.base + t.modifier end end }) end

local player = {
    id = "player",
    position = v3(0, 0, 0),
    rotation = rotZ(0),
    cell = { isExterior = true, hasWater = false },
    controls = { movement = 0, sideMovement = 0, jump = false, run = false,
                 yawChange = 0, pitchChange = 0 },
    ATTACK_TYPE = { NoAttack = 0, Any = 1 },
    vz = 0,
}
player.object = player
function player:isValid() return true end
function player:getBoundingBox() return { halfSize = v3(20, 20, 64) } end
function player:teleport(cell, pos, opts)
    self.position = pos
    if opts and opts.rotation then self.rotation = opts.rotation end
    self.vz = 0
    M.teleports = (M.teleports or 0) + 1
end
M.player = player

-- An attribute with the engine's own rules (mwmechanics/stat.cpp,
-- mwlua/stats.cpp), measured in 0.52 by attr_modifier_dmg:
--   modifier < 0  -> modifier 0, damage += -value
--   damage = v    -> restore all damage (a no-op when damage <= 0), then add v
--   modified      =  max(0, base - damage + modifier)
local function attrStat(base)
    local raw = { base = base, modifier = 0, damage = 0 }
    return setmetatable({}, {
        __index = function(_, k)
            if k == 'modified' then return math.max(0, raw.base - raw.damage + raw.modifier) end
            return raw[k]
        end,
        __newindex = function(_, k, v)
            if k == 'modifier' then
                if v < 0 then raw.modifier = 0; raw.damage = raw.damage - v else raw.modifier = v end
            elseif k == 'damage' then
                if raw.damage > 0 then raw.damage = 0 end
                raw.damage = raw.damage + v
            else
                raw[k] = v
            end
        end,
    })
end
M.attrStat = attrStat

M.stats = {
    speed = attrStat(30),
    fatigue = { current = 200, base = 200, modifier = 0 },
    health = { current = 100, base = 100, modifier = 0 },
    acrobatics = stat(30), agility = stat(40),
}
M.effects = {}

---------------------------------------------------------------- modules
local pre = package.preload
pre['openmw.util'] = function() return util end
pre['openmw.self'] = function() return player end
pre['openmw.async'] = function() return { callback = function(_, f) return f end } end
pre['openmw.vfs'] = function() return { fileExists = function() return false end } end
-- Move sounds: recorded, not played.
M.sounds = {}
pre['openmw.ambient'] = function() return {
    playSoundFile = function(file, opts) M.sounds[#M.sounds + 1] = { file = file, volume = opts and opts.volume } end,
} end
M.cameraMode = 0   -- FirstPerson
M.extraPitch, M.extraRoll = 0, 0
pre['openmw.camera'] = function() return {
    MODE = { Static = 4, FirstPerson = 0, ThirdPerson = 2, Vanity = 3, Preview = 1 },
    getMode = function() return M.cameraMode end,
    setMode = function(m) M.cameraMode = m; M.cameraSets = (M.cameraSets or 0) + 1 end,
    instantTransition = function() end,
    getYaw = function() return player.rotation:getYaw() end,
    getPitch = function() return -M.pitch end,
    setMode = function(m) M.cameraMode = m end,
    setStaticPosition = function(p) M.cameraStatic = p end,
    setYaw = function(v) M.cameraYaw = v end,
    setPitch = function(v) M.cameraPitch = v end,
    getPosition = function() return player.position + v3(0, 0, 110) end,
    setExtraPitch = function(v) M.extraPitch = v end, setExtraRoll = function(v) M.extraRoll = v end,
    setExtraYaw = function(v) M.extraYaw = v end,
    getExtraPitch = function() return M.extraPitch end, getExtraRoll = function() return M.extraRoll end,
    getExtraYaw = function() return M.extraYaw or 0 end,
    -- the view direction at the screen centre: the player's yaw and M.pitch
    viewportToWorldVector = function()
        local fwd = rotZ(player.rotation:getYaw()):apply(v3(0, 1, 0))
        return v3(fwd.x * math.cos(M.pitch), fwd.y * math.cos(M.pitch), math.sin(M.pitch))
    end,
} end
-- Placed objects. A record whose model is FLOW's wall pad becomes a solid
-- 32 x 32 x 10 box in the box world while it exists, like the engine's
-- collision-only "Collision" node.
M.objects = {}
local recordModels = {}
pre['openmw.world'] = function() return {
    createRecord = function(draft)
        local id = 'mock_record_' .. tostring(#recordModels + 1)
        recordModels[#recordModels + 1] = draft.model
        recordModels[id] = draft.model
        return { id = id }
    end,
    createObject = function(recordId)
        local obj = { recordId = recordId, valid = true }
        function obj:isValid() return self.valid end
        function obj:teleport(_, pos)
            self.position = pos
            if self.box then
                for i, b in ipairs(M.boxes) do if b == self.box then table.remove(M.boxes, i) break end end
            end
            if recordModels[recordId] == 'meshes/flow/wall_pad.dae' then
                M.box("pad", pos.x - 16, pos.y - 16, pos.z - 5, pos.x + 16, pos.y + 16, pos.z + 5)
                self.box = M.boxes[#M.boxes]
            end
        end
        function obj:remove()
            self.valid = false
            for i, b in ipairs(M.boxes) do if b == self.box then table.remove(M.boxes, i) break end end
            M.objects[self] = nil
        end
        M.objects[obj] = true
        return obj
    end,
} end
function M.padCount()
    local n = 0
    for _, b in ipairs(M.boxes) do if b.id == 'pad' then n = n + 1 end end
    return n
end
pre['openmw.ui'] = function() return {
    printToConsole = function(t) M.log[#M.log + 1] = t end,
    showMessage = function() end,
    CONSOLE_COLOR = { Default = 0, Error = 1, Success = 2, Info = 3 },
    TYPE = { Flex = 1, Text = 2, Container = 3, Image = 4, Widget = 5 }, ALIGNMENT = { End = 1 },
    texture = function(t) return t end,
    content = function(t) return t end,
    -- M.ui: every element created, with its update and destroy counts
    create = function(l)
        local e = { layout = l, updates = 0, destroyed = false }
        e.update = function(self) self.updates = self.updates + 1 end
        e.destroy = function(self) self.destroyed = true end
        M.ui[#M.ui + 1] = e
        return e
    end,
    layers = { indexOf = function() return 1 end, { size = v2(1920, 1080) } },
} end
pre['openmw.core'] = function() return {
    getRealTime = function() return M.now end,
    getSimulationTime = function() return M.now end,
    isWorldPaused = function() return false end,
    sendGlobalEvent = function(name, data)
        queued[#queued + 1] = { name, data }
        M.events[#M.events + 1] = name
        M.eventData = M.eventData or {}
        M.eventData[name] = data
    end,
    magic = { EFFECT_TYPE = setmetatable({}, { __index = function(_, k) return k end }) },
    -- Morrowind.esm values for what FLOW reads
    getGMST = function(k) return ({ fFallDamageDistanceMin = 400, fMinFlySpeed = 5, fMaxFlySpeed = 300, fEncumberedMoveEffect = 0.3 })[k] end,
} end
-- needMovement off: the older sims climb from a standstill (test_moves turns it on)
M.settings = { needMovement = false }
M.ui = {}
local subscribers = {}
function M.setSetting(k, v)
    M.settings[k] = v
    for _, cb in ipairs(subscribers) do cb() end
end
pre['openmw.storage'] = function() return {
    playerSection = function() return {
        get = function(_, k) return M.settings[k] end,
        set = function(_, k, v) M.setSetting(k, v) end,
        subscribe = function(_, cb) subscribers[#subscribers + 1] = cb end,
    } end,
} end
M.pressed = {}
M.triggers = {}
-- Several scripts may handle one trigger (Airborne's roll tap and the input
-- layer's trigger tracking both handle Jump): M.triggers[name]() fires them all.
local triggerLists = {}
pre['openmw.input'] = function() return {
    ACTION = setmetatable({}, { __index = function(_, k) return k end }),
    KEY = setmetatable({}, { __index = function(_, k) return k end }),
    CONTROLLER_AXIS = setmetatable({}, { __index = function(_, k) return k end }),
    isActionPressed = function(a) return M.pressed[a] == true end,
    -- the Lua movement actions: keys only in the sim (no stick)
    getRangeActionValue = function(a) return M.pressed[a] == true and 1 or 0 end,
    getAxisValue = function() return 0 end,
    registerTriggerHandler = function(name, cb)
        local list = triggerLists[name]
        if not list then
            list = {}
            triggerLists[name] = list
            M.triggers[name] = function(...) for i = 1, #list do list[i](...) end end
        end
        list[#list + 1] = cb
    end,
} end
M.anim = { played = {}, playing = {}, startedAt = {}, opts = {}, completion = {} }
-- The engine's own plays reach I.AnimationController's playBlended handlers
-- (LuaManager::playAnimation) before they happen; a model rebuild drops every
-- state and replays the engine's current ones that way.
M.playHandlers = {}
function M.enginePlay(group)
    for i = #M.playHandlers, 1, -1 do
        if M.playHandlers[i](group, {}) == false then return end
    end
    M.anim.playing[group] = true
end
function M.rebuild(engineGroup)
    M.anim.playing = {}
    M.enginePlay(engineGroup or 'idle')
end
-- A one-pass fall clip ends after its measured length, so a planned landing
-- chains (Anim.tickChain) as it does in the engine. Everything else plays on
-- until cancelled, as before.
local fallLength = {}
do
    local ok, clips = pcall(require, "scripts/Flow/core/fall_clips")
    if ok then for _, c in ipairs(clips) do fallLength[c.group] = c.dur end end
end
pre['openmw.animation'] = function() return {
    BONE_GROUP = { LowerBody = 0, Torso = 1, LeftArm = 2, RightArm = 3 },
    PRIORITY = setmetatable({}, { __index = function(_, k) return k end }),
    BLEND_MASK = { All = 15, LowerBody = 1, Torso = 2, LeftArm = 4, RightArm = 8, UpperBody = 14 },
    playBlended = function(_, g, o)
        -- a group the model does not have plays nothing, silently
        if M.absentGroups and M.absentGroups[g] then return end
        M.anim.played[#M.anim.played + 1] = g; M.anim.playing[g] = true
        M.anim.opts[g] = o
        M.anim.startedAt[g] = { t = M.now, speed = (o and o.speed) or 1, loops = o and o.loops }
    end,
    cancel = function(_, g) M.anim.playing[g] = nil end,
    setSpeed = function(_, g, s) M.anim.speedSet = M.anim.speedSet or {}; M.anim.speedSet[#M.anim.speedSet + 1] = { g = g, s = s } end,
    isPlaying = function(_, g)
        if M.anim.playing[g] ~= true then return false end
        local st, len = M.anim.startedAt[g], fallLength[g]
        if st and len and (st.loops or 0) == 0 and M.now - st.t >= len / st.speed then
            M.anim.playing[g] = nil
            return false
        end
        return true
    end,
    -- M.absentGroups[g] = true: not on the model now (the first-person skeleton)
    hasGroup = function(_, g) return not (M.absentGroups and M.absentGroups[g]) end,
    getTextKeyTime = function() return nil end,
    getCompletion = function(_, g) return M.anim.playing[g] and (M.anim.completion[g] or 0) or nil end,
} end

-- Water: M.water = level (nil = dry). A swimmer floats with its feet
-- M.SWIM_DEPTH under the surface (measured 120-133 in OpenMW 0.52); with
-- WaterWalking the engine lifts it onto the water, where it stands.
M.water = nil
M.SWIM_DEPTH = 125
local function walkingOnWater()
    return M.water and (M.effects.WaterWalking or 0) > 0 and math.abs(player.position.z - M.water) < 2
end
local function swimming()
    return M.water ~= nil and player.position.z < M.water - 20 and not walkingOnWater()
end
M.swimming = swimming
local function grounded()
    -- A teleported actor skips its physics step, so the engine never reports
    -- one pinned every frame as on the ground (WhyWalk caravans_player notes).
    if M.notGrounded then return false end
    if walkingOnWater() then return true end
    if swimming() then return false end
    local below = castRay(player.position + v3(0, 0, 2), player.position - v3(0, 0, 2))
    M.rays = M.rays - 1
    return below.hit and player.vz <= 0
end
M.grounded = grounded
local function activeEffects()
    return { modify = function(_, amount, id, arg)
        local k = arg and (id .. "|" .. arg) or id
        M.effects[k] = (M.effects[k] or 0) + amount
        if M.effects[k] == 0 then M.effects[k] = nil end
    end,
    getEffect = function(_, id) return { magnitude = M.effects[id] or 0 } end }
end
pre['openmw.types'] = function() return {
    Actor = {
        STANCE = { Nothing = 0, Weapon = 1, Spell = 2 },
        getStance = function() return M.stance or 0 end,
        setStance = function(_, v) M.stance = v end,
        isOnGround = function() return grounded() end,
        canMove = function() return not M.knockedDown end,
        isDead = function() return false end,
        isSwimming = function() return swimming() end,
        getEncumbrance = function() return M.encumbrance or 0 end,
        getCapacity = function() return 100 end,
        -- the engine's desired movement speed: moving unless a test stands still
        getCurrentSpeed = function() return M.speed or 200 end,
        -- Npc::getRunSpeed: (fMinWalk 100 + Speed) * run multiplier; 231 at
        -- Speed 30, as measured on the harness character
        getRunSpeed = function() return 1.775 * (100 + M.stats.speed.modified) end,
        activeEffects = activeEffects,
        stats = {
            dynamic = {
                fatigue = function() return M.stats.fatigue end,
                health = function() return M.stats.health end,
            },
            attributes = setmetatable({}, { __index = function(_, k)
                return function() return M.stats[k] or stat(40) end end }),
        },
    },
    Activator = { createRecordDraft = function(t) return t end },
    NPC = { stats = { skills = setmetatable({}, { __index = function(_, k)
        return function() return M.stats[k] or stat(30) end end }) },
        -- a Dark Elf man: race weight 1.0 (Body.collisionHalfWidth)
        objectIsInstance = function() return true end,
        record = function() return { race = 'dark elf', isMale = true } end,
        races = { records = { ['dark elf'] = { weight = { male = 1.0, female = 1.0 } } } } },
} end
pre['openmw.nearby'] = function() return {
    COLLISION_TYPE = { World = 1, Door = 2, Actor = 4, HeightMap = 8, Projectile = 16, Water = 32 },
    COLLISION_SHAPE_TYPE = { Aabb = 0, RotatingBox = 1, Cylinder = 2 },
    castRay = function(a, b, opts) return castRay(a, b, opts and opts.radius) end,
    findNearestNavMeshPosition = function(p)
        M.navQueries = M.navQueries + 1
        local r = castRay(p + v3(0, 0, 60), p - v3(0, 0, 200))
        return r.hit and r.hitPos or nil
    end,
} end

M.pitch = 0  -- camera pitch, radians, positive = up
M.camOff = { mode = {}, standing = {} }
M.override = { movement = false, combat = false, writes = 0 }
local I = {
    MWUI = { templates = { boxTransparent = { name = 'boxTransparent' } } },
    Controls = {
        overrideMovementControls = function(b) M.override.movement = b; M.override.writes = M.override.writes + 1 end,
        overrideCombatControls = function(b) M.override.combat = b end,
    },
    -- the built-in camera script's switches, by tag (true = disabled)
    Camera = {
        disableModeControl = function(tag) M.camOff.mode[tag] = true end,
        enableModeControl = function(tag) M.camOff.mode[tag] = nil end,
        disableStandingPreview = function(tag) M.camOff.standing[tag] = true end,
        enableStandingPreview = function(tag) M.camOff.standing[tag] = nil end,
    },
    UI = { getMode = function() return M.uiMode end, isHudVisible = function() return M.hudVisible ~= false end },
    Settings = { registerPage = function() end, registerGroup = function() end },
    AnimationController = { addTextKeyHandler = function() end,
        addPlayBlendedAnimationHandler = function(f) M.playHandlers[#M.playHandlers + 1] = f end },
    SharedRay = {
        version = 2,
        requestDistance = function() end,
        getUnclipped = function()
            local cam = player.position + v3(0, 0, 110)
            local fwd = rotZ(player.rotation:getYaw()):apply(v3(0, 1, 0))
            local dir = v3(fwd.x * math.cos(M.pitch), fwd.y * math.cos(M.pitch), math.sin(M.pitch))
            local r = castRay(cam, cam + dir * 500)
            M.rays = M.rays - 1   -- shared ray: not FLOW's cost
            if r.hit and M.renderNormal then
                r = { hit = true, hitPos = r.hitPos, hitObject = r.hitObject, hitNormal = M.renderNormal }
            end
            return r
        end,
    },
}
pre['openmw.interfaces'] = function() return I end
M.I = I

---------------------------------------------------------------- load
local function loadfileOr(path)
    local chunk = assert(loadfile(ROOT .. "/" .. path))
    return chunk()
end
M.main = loadfileOr("scripts/Flow/main.lua")
-- What another script on the player sees as I.Flow.
if M.main.interfaceName then I[M.main.interfaceName] = M.main.interface end
M.backend = loadfileOr("scripts/Flow/global/flow_amf_backend.lua")
M.SM = require('scripts/Flow/core/state_manager')
M.Sensor = require('scripts/Flow/core/sensor')
M.SkillCheck = require('scripts/Flow/core/skill_check')
-- the stumble roll: never a stumble unless a test sets M.roll
M.SkillCheck.random = function() return M.roll or 0.999 end

function M.state() return M.SM.getActiveStateName() end

local function backendBusy()
    -- the backend's table is local; infer from the last teleport frame
    return M.movedThisFrame
end

local GRAVITY = 627.2
function M.step(dt)
    dt = dt or (1 / 60)
    M.now = M.now + dt
    -- camera.lua zeroes the extras each update before other scripts run
    M.extraPitch, M.extraRoll, M.extraYaw = 0, 0, 0
    M.main.engineHandlers.onUpdate(dt)
    local q = queued; queued = {}
    for _, e in ipairs(q) do
        local h = M.backend.eventHandlers[e[1]]
        if h then h(e[2]) end
    end
    local before = M.teleports or 0
    M.backend.engineHandlers.onUpdate(dt)
    M.movedThisFrame = (M.teleports or 0) > before
    -- The engine's frame is onFrame, movement and physics, then onUpdate. A
    -- built-in script that writes the controls in onFrame (move360 in
    -- Preview) does so BEFORE the mod's onFrame: M.builtinFrame emulates one.
    if M.builtinFrame then M.builtinFrame(dt) end
    if M.main.engineHandlers.onFrame then M.main.engineHandlers.onFrame(dt) end
    -- mechanics (actors.cpp updateLuaControls): a written yawChange /
    -- pitchChange turns the actor for this frame, and the fields read back
    -- the mouse's turn (M.mouse = { pitch, yaw } per frame; none: 0)
    do
        local c = player.controls
        M.wrotePitch, M.wroteYaw = c.pitchChange, c.yawChange
        if (c.yawChange or 0) ~= 0 or (c.pitchChange or 0) ~= 0 then
            local r = rotZ(player.rotation:getYaw() + (c.yawChange or 0))
            r.pitch = math.max(-math.pi / 2, math.min(math.pi / 2, player.rotation:getPitch() + (c.pitchChange or 0)))
            player.rotation = r
        end
        c.pitchChange = M.mouse and M.mouse.pitch or 0
        c.yawChange = M.mouse and M.mouse.yaw or 0
    end
    -- physics: gravity unless levitating or the backend drove the actor
    player.cell.hasWater = M.water ~= nil
    player.cell.waterLevel = M.water or false
    if not M.movedThisFrame and M.water and (M.effects.WaterWalking or 0) > 0
       and player.position.z < M.water and player.vz <= 0 then
        -- the engine lifts a water walker to the surface
        player.position = v3(player.position.x, player.position.y, M.water); player.vz = 0
    elseif not M.movedThisFrame and swimming() then
        -- float at swim depth; forward stroke while the move key is held
        player.vz = 0
        local target = M.water - M.SWIM_DEPTH
        local z = player.position.z + math.max(-200 * dt, math.min(200 * dt, target - player.position.z))
        local fwd = rotZ(player.rotation:getYaw()):apply(v3(0, 1, 0))
        local stroke = (M.pressed and M.pressed.MoveForward) and fwd * (120 * dt) or v3(0, 0, 0)
        local nxt = v3(player.position.x, player.position.y, z) + stroke
        if castRay(player.position + v3(0, 0, 60), nxt + v3(0, 0, 60)).hit then nxt = v3(player.position.x, player.position.y, z) end
        player.position = nxt
    elseif not M.movedThisFrame and not (M.effects.Levitate and M.effects.Levitate > 0) then
        -- the engine's jump: a fresh press of controls.jump while standing.
        -- Height rises with Acrobatics (roughly; enough to tell a boost).
        local jumpNow = player.controls.jump and true or false
        if jumpNow and not M.jumpWasDown and player.vz == 0 and grounded() then
            local acro = M.stats.acrobatics and M.stats.acrobatics.modified or 30
            player.vz = math.sqrt(2 * GRAVITY * (80 + acro))
            M.engineJumps = (M.engineJumps or 0) + 1
        end
        M.jumpWasDown = jumpNow
        player.vz = player.vz - GRAVITY * dt
        local nz = player.position.z + player.vz * dt
        local floor = castRay(player.position + v3(0, 0, 1), v3(player.position.x, player.position.y, nz - 1))
        M.rays = M.rays - 1
        if floor.hit and player.vz < 0 then
            nz = floor.hitPos.z; player.vz = 0
        end
        player.position = v3(player.position.x, player.position.y, nz)
    end
    -- Flying (Levitate, controls written by the mod): the actor moves along
    -- its own facing, PITCH included, at the engine's fly speed times the
    -- control's size (movementsolver.cpp, Npc::getMaxSpeed). The body is a
    -- point at hull-centre height: it stops at a surface and never enters it.
    local c0 = player.controls
    -- Opt-in (M.flight = true): the older sims move a levitating actor with
    -- the flat model below, and their distances are tuned to it.
    if M.flight and M.override.movement and (M.effects.Levitate or 0) > 0 and not M.movedThisFrame
       and ((c0.movement or 0) ~= 0 or (c0.sideMovement or 0) ~= 0) then
        local yaw, pitch = player.rotation:getYaw(), player.rotation:getPitch()
        local f = rotZ(yaw):apply(v3(0, 1, 0))
        local right = rotZ(yaw):apply(v3(1, 0, 0))
        local f3 = v3(f.x * math.cos(pitch), f.y * math.cos(pitch), -math.sin(pitch))
        local fly = (5 + 0.01 * (M.stats.speed.modified + M.effects.Levitate) * 295)
            * (1 - 0.3 * math.min(1, (M.encumbrance or 0) / 100))
        local move = (f3 * (c0.movement or 0) + right * (c0.sideMovement or 0)) * (fly * dt)
        local centre = player.position + v3(0, 0, 66.5)
        local hit = castRay(centre, centre + move)
        M.rays = M.rays - 1
        if not hit.hit then
            local nxt = player.position + move
            local floor = castRay(player.position + v3(0, 0, 30), nxt - v3(0, 0, 0.5))
            M.rays = M.rays - 1
            if floor.hit and floor.hitNormal.z > 0.7 and nxt.z < floor.hitPos.z then
                nxt = v3(nxt.x, nxt.y, floor.hitPos.z)
            end
            -- Opt-in (M.hullBox = true): the default hull as well, a box that
            -- does not turn. It stops at what it would enter and slides along
            -- it, up or down first, then level: so its flat top stops dead
            -- under a thing that sticks out of the wall.
            if M.hullBox then
                local function enters(p)
                    local e = 0.01
                    for _, b in ipairs(M.boxes) do
                        if p.x + 29.28 - e > b.min.x and p.x - 29.28 + e < b.max.x
                           and p.y + 28.48 - e > b.min.y and p.y - 28.48 + e < b.max.y
                           and p.z + 133.0 - e > b.min.z and p.z + e < b.max.z then
                            return true
                        end
                    end
                    return false
                end
                if enters(nxt) then
                    local p = player.position
                    local up = v3(p.x, p.y, nxt.z)
                    if not enters(up) then p = up end
                    local level = v3(nxt.x, nxt.y, p.z)
                    if not enters(level) then p = level end
                    nxt = p
                end
            end
            player.position = nxt
        end
        M.flew = (M.flew or 0) + move:length()
    elseif M.override.movement then
        local c = player.controls
        local fwd = rotZ(player.rotation:getYaw()):apply(v3(0, 1, 0))
        local right = rotZ(player.rotation:getYaw()):apply(v3(1, 0, 0))
        local move = fwd * ((c.movement or 0) * 150 * dt) + right * ((c.sideMovement or 0) * 60 * dt)
        local target = player.position + move
        if not castRay(player.position + v3(0, 0, 60), target + v3(0, 0, 60)).hit then
            player.position = target
        end
        M.rays = M.rays - 1
    end
end

function M.run(seconds, dt)
    dt = dt or (1 / 60)
    for _ = 1, math.floor(seconds / dt + 0.5) do M.step(dt) end
end

function M.reset(pos, yaw)
    M.resetWorld()
    M.water = nil
    player.position = pos or v3(0, 0, 0)
    player.rotation = rotZ(yaw or 0)
    M.mouse = nil
    player.vz = 0
    M.pressed = {}
    M.pitch = 0
    M.uiMode = nil
    M.builtinFrame = nil
    M.flight = false
    M.absentGroups = nil
    M.knockedDown = nil
    player.controls.movement, player.controls.sideMovement = 0, 0
    M.step()                       -- sample released input
    M.SM.setState("Idle")
    M.SkillCheck.clearBotch()
end

M.resetWorld()
M.main.engineHandlers.onInit()
M.main.engineHandlers.onActive()
return M
