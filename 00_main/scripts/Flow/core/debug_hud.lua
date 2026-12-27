---@omw-context player
-- Debug HUD. Created lazily, only while the setting is on.
--
-- Movable: with "Lock Debug HUD Position" off it sits on the Modal layer, so
-- it takes the mouse whenever the cursor is shown (any menu open), and a
-- left-button drag moves it. The drag handling is TimeHUD's (TH_p.lua:
-- mousePress / mouseMove / mouseRelease on the outer container, moving
-- props.position by the mouse delta), saved here on release rather than on
-- every move. Locked, it goes back on the HUD layer and takes no clicks.
-- The position lives in the settings (Debug HUD X / Y, -1 = the default spot),
-- so it can also be typed in, and a change there is picked up on the next
-- update.

local ui = require('openmw.ui')
local util = require('openmw.util')
local async = require('openmw.async')
local I = require('openmw.interfaces')

local Settings = require('scripts/Flow/settings')

local v2 = util.vector2
local SIZE = v2(350, 150)
local DEFAULT_SPOT = v2(0.7, 0.80)   -- relative, bottom-left corner (the old spot)
local KEEP_ON_SCREEN = 40            -- pixels of the box that always stay visible

local DebugHUD = {
    element = nil,
}

local function layerSize()
    local i = ui.layers.indexOf("HUD")
    return (i and ui.layers[i].size) or v2(1920, 1080)
end

-- The anchor is the bottom-left corner: keep enough of the box on screen to
-- grab it again.
local function clampPos(p)
    local s = layerSize()
    return v2(math.max(KEEP_ON_SCREEN - SIZE.x, math.min(p.x, s.x - KEEP_ON_SCREEN)),
              math.max(KEEP_ON_SCREEN, math.min(p.y, s.y + SIZE.y - KEEP_ON_SCREEN)))
end

local function settingsPos()
    local x, y = Settings.debugHudPos()
    local s = layerSize()
    if not x or x < 0 then x = s.x * DEFAULT_SPOT.x end
    if not y or y < 0 then y = s.y * DEFAULT_SPOT.y end
    return clampPos(v2(x, y))
end

local function textLine(name, size, color, multiline)
    return {
        type = ui.TYPE.Text,
        name = name,
        props = {
            text = "",
            textSize = size,
            textColor = color,
            textShadow = true,
            textShadowColor = util.color.rgba(0, 0, 0, 0.9),
            multiline = multiline or nil,
            autoSize = multiline or nil,
        },
    }
end

local function dragEvents()
    return {
        mousePress = async:callback(function(data, layout)
            if data.button == 1 then   -- left mouse button
                layout.userData = layout.userData or {}
                layout.userData.isDragging = true
                layout.userData.lastMousePos = data.position
            end
        end),
        mouseRelease = async:callback(function(_, layout)
            if layout.userData and layout.userData.isDragging then
                layout.userData.isDragging = false
                local p = layout.props.position
                Settings.setDebugHudPos(p.x, p.y)
                DebugHUD.savedX, DebugHUD.savedY = math.floor(p.x), math.floor(p.y)
            end
        end),
        mouseMove = async:callback(function(data, layout)
            local ud = layout.userData
            if ud and ud.isDragging and DebugHUD.element then
                local delta = data.position - ud.lastMousePos
                ud.lastMousePos = data.position
                layout.props.position = clampPos((layout.props.position or v2(0, 0)) + delta)
                DebugHUD.element:update()
            end
        end),
    }
end

local function build()
    local locked = Settings.debugHudLock() == true
    local lines = {
        state = textLine("StateLine", 16, util.color.rgb(0.8, 0.8, 1.0)),
        sensor = textLine("SensorLine", 14, util.color.rgb(1.0, 1.0, 0.8), true),
        action = textLine("ActionLine", 18, util.color.rgb(0.5, 1.0, 0.5)),
    }
    local flex = {
        type = ui.TYPE.Flex,
        props = {
            size = SIZE,
            horizontal = false,
            arrange = ui.ALIGNMENT.End,
        },
        content = ui.content({ lines.state, lines.sensor, lines.action }),
    }
    local templates = I.MWUI and I.MWUI.templates
    local layout = {
        type = ui.TYPE.Container,
        -- unlocked: above the menus, so it can be grabbed while the cursor
        -- is shown; a light box marks the area to grab
        layer = locked and "HUD" or "Modal",
        template = (not locked and templates) and templates.boxTransparent or nil,
        props = {
            position = settingsPos(),
            anchor = v2(0, 1),
        },
        content = ui.content({ flex }),
        userData = {},
    }
    if not locked then layout.events = dragEvents() end

    DebugHUD.element = ui.create(layout)
    DebugHUD.lines = lines
    DebugHUD.locked = locked
    DebugHUD.savedX, DebugHUD.savedY = Settings.debugHudPos()
    DebugHUD.lastState, DebugHUD.lastSensor, DebugHUD.lastAction = nil, nil, nil
end

function DebugHUD.create()
    if not Settings.debugMode() then return end
    if DebugHUD.element then return end
    build()
end

-- The settings page changed the lock or typed a position: follow it.
local function followSettings()
    if (Settings.debugHudLock() == true) ~= DebugHUD.locked then
        DebugHUD.destroy()
        build()
        return true
    end
    local layout = DebugHUD.element.layout
    if layout.userData and layout.userData.isDragging then return false end
    local x, y = Settings.debugHudPos()
    if x ~= DebugHUD.savedX or y ~= DebugHUD.savedY then
        DebugHUD.savedX, DebugHUD.savedY = x, y
        layout.props.position = settingsPos()
        return true
    end
    return false
end

function DebugHUD.update(stateName, sensorInfo, actionName)
    if not Settings.debugMode() then return end
    if not DebugHUD.element then DebugHUD.create() end
    if not DebugHUD.element then return end

    local dirty = followSettings()
    local lines = DebugHUD.lines

    local visible = not (I.UI and I.UI.isHudVisible) or I.UI.isHudVisible()
    local layout = DebugHUD.element.layout
    if layout.props.visible ~= visible then
        layout.props.visible = visible
        dirty = true
    end

    local stateText = "STATE: " .. tostring(stateName)
    local sensorText = tostring(sensorInfo)

    if DebugHUD.lastState ~= stateText then
        lines.state.props.text = stateText
        DebugHUD.lastState = stateText
        dirty = true
    end

    if DebugHUD.lastSensor ~= sensorText then
        lines.sensor.props.text = sensorText
        DebugHUD.lastSensor = sensorText
        dirty = true
    end

    if actionName then
        local actionText = "LAST OP: " .. tostring(actionName)
        if DebugHUD.lastAction ~= actionText then
            lines.action.props.text = actionText
            DebugHUD.lastAction = actionText
            dirty = true
        end
    end

    if dirty then
        DebugHUD.element:update()
    end
end

function DebugHUD.destroy()
    if not DebugHUD.element then return end
    if DebugHUD.element.destroy then
        DebugHUD.element:destroy()
    end
    DebugHUD.element = nil
    DebugHUD.lines = nil
    DebugHUD.lastState = nil
    DebugHUD.lastSensor = nil
    DebugHUD.lastAction = nil
end

return DebugHUD
