---@omw-context player
-- Climbing's numbers (states/climb.lua and its core/climb_*.lua, core/hull.lua).
-- Carried over from the standalone BOTW Climbing mod, where they were tuned in
-- the game on OpenMW 0.51 with default settings (async physics, any of the
-- three actor collision shapes). Change one at a time.
return {
    -- wall probes (sphere casts)
    PROBE_RADIUS        = 8.0,
    PROBE_BACKOFF       = 14.0,   -- a probe starts this far behind the hull centre
    PROBE_REACH         = 105.0,  -- the wall fan's reach while on the wall
    MOUNT_REACH         = 118.0,  -- taking hold with the climb key
    -- Taking hold in a jump, Forward held. Measured from the hull's centre
    -- along the look: a hull touching a wall the player looks at from 45
    -- degrees is 41 to 58 from it that way, so 58 (the standalone mod's
    -- figure, for a head-on jump) missed a wall the body was against.
    JUMP_GRAB_CLOSE     = 72.0,
    JUMP_GRAB_AIR_REACH = 96.0,   -- taking hold by Jump pressed in the air
    REGRAB_COOLDOWN     = 0.35,   -- s after letting go before Jump takes hold again

    -- the grip: fatigue
    EXHAUST_AT          = 0.5,    -- fatigue at or under this: the grip is lost
    GRAB_MIN_FATIGUE    = 2.0,    -- under this no hold is taken
    EXHAUST_MIN_RATIO   = 0.15,   -- of the bar, back before a hold can be taken again
    REST_RATE_MAX       = 6.0,    -- fatigue/s: resting's most (2.5 + 0.02 x Endurance)

    -- standing off the wall: a spring on the hull's distance to the wall plane
    STANDOFF_MARGIN     = 3.0,
    STANDOFF_DEADBAND   = 2.0,
    SPRING_GAIN         = 3.0,    -- low enough for a position one physics step late
    SPRING_MAX_SPEED    = 55.0,

    -- What sticks out over the head (the edge of a roof, a band of trim, a
    -- sill): the hull stands that much further off until the feet are past
    -- it. Its flat top stops dead under such a thing; the wall fan, at the
    -- chest, never sees it.
    BUMP_LEAD           = 6.0,    -- the feeler's height over the head
    BUMP_MAX_OUT        = 60.0,   -- further out than this is a ceiling, not a bump
    BUMP_TOUCH          = 0.5,    -- over the hull's top by less than this: not in its way
    BUMP_UNDER_INSET    = 4.0,    -- in from its edge: where its underside is looked for,
    BUMP_UNDER_DROP     = 12.0,   -- from this far under the head's height;
    BUMP_UNDER_NZ       = -0.5,   -- a face that looks down this much is one
    -- The head stopped under something is the surest sign of one: Up held and
    -- flown, and the hull not rising. Then no underside is asked for, and the
    -- whole width of the hull is felt over.
    BUMP_STALL_TIME     = 0.2,    -- s of that
    BUMP_STALL_CMD      = 20.0,   -- u/s up, flown at least
    BUMP_STALL_RATIO    = 0.25,   -- of it, risen at most
    BUMP_GAIN           = 8.0,    -- the spring's, moving out from under it
    BUMP_MAX_SPEED      = 120.0,
    BUMP_SLOW_FROM      = 1.0,    -- short of clear by this: the way up slows,
    BUMP_STOP_AT        = 4.0,    -- by this: it waits
    BUMP_NEAR           = 4.0,    -- as far out as its furthest, within this: still "it"
    BUMP_PASS_MARGIN    = 4.0,    -- the feet this far over it: back to the wall
    BUMP_DROP_MARGIN    = 24.0,   -- or the head this far back under where it began,
    BUMP_SIDE_RANGE     = 48.0,   -- or the climber this far along the wall from it

    TARGET_FLY_MIN      = 220.0,  -- least fly speed, so the control stays under its cap
    CONTROL_CAP         = 0.88,
    PITCH_MARGIN        = 0.002,  -- short of straight up or down (gimbal lock)
    VERTICAL_LEAN       = 0.25,   -- when the pitch side may flip
    YAW_TURN_RATE       = 10.0,   -- rad/s
    YAW_DEADBAND        = 0.035,  -- ~2 deg: no turn-left/turn-right chatter at rest

    -- what counts as a wall, a floor, one face
    CORNER_DOT_MIN      = 0.78,   -- ~39 deg: fan hits further apart are another face
    NORMAL_SMOOTH_RATE  = 12.0,   -- 1/s, exponential smoothing of the wall normal
    MAX_WALL_NZ         = 0.70,   -- flatter than ~45 deg is ground, not a wall
    FLOOR_MIN_NZ        = 0.70,

    -- leaving
    DETACH_PITCH_CLAMP  = 0.45,   -- the actor's pitch is put back within +-26 deg
    NO_LEV_FRAMES       = 5,      -- falling this many frames while not descending:
    NO_LEV_VZ_THRESH    = -52.0,  -- Levitate does nothing here (Mournhold)

    -- rounding an outer corner
    CORNER_WRAP_TIMEOUT = 1.15,
    CORNER_WRAP_SPEED   = 135.0,

    -- The fan's rays reach 22 up the wall from the hull's centre. With the
    -- upper one on nothing, the wall is looked for this far up: found, it is
    -- a gap the fan can span; not found, the wall ends there.
    GAP_PROBE_RISE      = 55.0,

    -- The top of a wall, as Rope Arrow's mantle does it (the owner's choice
    -- there, 2026-10-16: "a hang on every mantle"): up to where the hang's
    -- hands reach the edge, a short hang, then over.
    HAND_REACH          = 118.0,  -- feet below the edge when the hands are on it
    HAND_SLACK          = 8.0,    -- the top is looked for 10 times a second
    HANG_TIME           = 0.4,    -- s on the ledge before going over
    MANTLE_CLIP_TIME    = 0.4,    -- s, pwmantle1-3 at speed 1

    -- going over by the climb's own flight, where FLOW's Mantle refuses
    TOPOUT_TIMEOUT      = 1.35,   -- s at least; longer for a longer way
    TOPOUT_SPEED        = 160.0,

    -- A ledge the whole body does not fit on: a walkway along a house with
    -- the wall close behind it, a deep sill, the rim of a roof. It is stood
    -- on all the same, as Rope Arrow's narrow-ledge landing does (its README,
    -- 2026-10-07 and 2026-10-11, measured in the game: the body stands while
    -- any part of its box is over the ledge). The ledge is measured from its
    -- edge with thin rays down, the wall behind it with thin rays in, and the
    -- hull is put where at least NARROW_MIN_FOOTING of its depth is over the
    -- ledge: over the middle of it, or held back from the wall behind, its
    -- centre outside the edge if that is all the room there is.
    NARROW_GATE         = 24.0,   -- the edge is looked for this far in from the hull's face
    NARROW_STEP         = 2.0,    -- between the rays down
    NARROW_PRECISION    = 0.5,    -- the edge and the ledge's end, to this
    NARROW_SAME         = 4.0,    -- a hit this far under the edge's height is still the ledge
    NARROW_STEP_UP      = 16.0,   -- ...and this far over it; higher is in the body's way
    NARROW_MIN_FOOTING  = 16.0,   -- Rope Arrow's default (its owner's choice)
    NARROW_ARRIVAL      = 6.0,    -- the flight over may end this far short
    NARROW_HOVER        = 4.0,    -- the feet over the ledge when the flight ends
    NARROW_SIDE         = 0.5,    -- of the hull's half width: the ledge is there on both sides

    -- the clips' speed is authored for this climb speed
    ANIM_REF_SPEED      = 125.0,
}
