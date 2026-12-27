---@omw-context player
-- The fatigue bar shown while climbing (states/climb.lua): what is left of
-- the grip. Green, amber under 45%, red and pulsing under 20% and while too
-- exhausted to take hold again. Carried over from the standalone BOTW
-- Climbing mod. Built on first use; hidden, not destroyed, between climbs.
local ui = require('openmw.ui')
local util = require('openmw.util')

local v2 = util.vector2
local rgba = util.color.rgba

local Bar = {}

local BAR_W = 112
local BAR_H = 10
local PAD = 2
local LOW, MID = 0.20, 0.45

local root, fill = nil, nil
local visible = false
local pulseTime = 0

local function build()
    local white = ui.texture({ path = 'white' })
    fill = {
        type = ui.TYPE.Image,
        props = {
            resource = white,
            position = v2(PAD, PAD),
            size = v2(BAR_W, BAR_H),
            color = rgba(0.26, 0.88, 0.46, 0.92),
        },
    }
    root = ui.create({
        layer = 'HUD',
        type = ui.TYPE.Widget,
        props = {
            visible = false,
            -- beside the character, right of the screen's middle
            relativePosition = v2(0.58, 0.54),
            anchor = v2(0.0, 0.5),
            size = v2(BAR_W + PAD * 2, BAR_H + PAD * 2),
        },
        content = ui.content({
            { type = ui.TYPE.Image, props = { resource = white, position = v2(0, 0),
                size = v2(BAR_W + PAD * 2, BAR_H + PAD * 2), color = rgba(0.05, 0.06, 0.08, 0.72) } },
            { type = ui.TYPE.Image, props = { resource = white, position = v2(PAD, PAD),
                size = v2(BAR_W, BAR_H), color = rgba(0.16, 0.18, 0.20, 0.85) } },
            fill,
        }),
    })
end

function Bar.hide()
    if root and visible then
        visible = false
        root.layout.props.visible = false
        root:update()
    end
end

-- ratio: fatigue left, 0..1.
function Bar.update(show, ratio, exhausted, dt)
    if not show then
        Bar.hide()
        return
    end
    if not root then build() end
    ratio = math.max(0, math.min(1, ratio or 0))
    pulseTime = pulseTime + (dt or 0.05)

    local width = math.floor(BAR_W * ratio + 0.5)
    local color
    if exhausted then
        color = rgba(0.95, 0.22, 0.18, 0.55 + 0.45 * math.sin(pulseTime * 10.0))
        if width < 8 then width = 8 end
    elseif ratio < LOW then
        color = rgba(0.95, 0.26, 0.20, 0.65 + 0.35 * math.sin(pulseTime * 9.0))
    elseif ratio < MID then
        color = rgba(0.95, 0.72, 0.20, 0.92)
    else
        color = rgba(0.26, 0.88, 0.46, 0.92)
    end

    visible = true
    root.layout.props.visible = true
    fill.props.size = v2(width, BAR_H)
    fill.props.color = color
    root:update()
end

-- For tests: shown, and how wide the fill is.
function Bar.state()
    return visible, fill and fill.props.size.x or 0
end

return Bar
