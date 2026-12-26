--[[--------------------------------------------------------------------------
    bmx/sh_tricks.lua

    THE TRICK REGISTRY. Every trick the addon knows is registered here, by
    one call:

        BMX.RegisterTrick{
            id       = "tailwhip",          unique, [%w_]+
            name     = "Tailwhip",          what the callout and the combo say
            input    = "LMB + A/D in the air",   for the trick list overlay
            points   = 600,                 per rotation / per second / per
                                            0.1 s held, by `kind` (below)
            pose     = "superman",          optional: the rider pose this trick
                                            puts the body in (cl_rider.lua)
            canStart = function(st, inp)    optional: may it run right now?
            onTick   = function(ent, st, inp, dt)   optional: runs every
                                            substep while canStart says yes
            kind     = "spin" | "part" | "pose" | "ground" | "grind" | "custom"

            -- For showing it, never for scoring it:
            families = { "board" },         optional: the vehicle families the guide
                                            lists it for (def.family). Without it, every
                                            vehicle whose `tricks` allow it
            fits     = function(def)        optional: false = not on this vehicle (the
                                            fixie's two, a stoppie with no front brake)
            inputs   = { board = "..." }    optional: the keys on another family, where
                                            they are not `input`
            look     = "spin" | "flip" | "grind" | "manual" | "grab" | "air"
                                            optional: the glyph and colour of its chip in
                                            the trick HUD. Without it, from kind and axis
        }

    WHY A REGISTRY. Until now a trick was a row in a table in sv_air.lua, a
    name in sv_grind.lua and a string in TrackManual, and a new one meant
    finding all three. The flips, the barrel roll, the 360, the wheelie, the
    stoppie and the grinds are all registered here and the scoring reads them
    back, so the built-ins and anything a modder (G20) or another vehicle
    (G23, a skateboard's grabs) adds are the same kind of thing.

    WHAT EACH KIND MEANS
        spin     a rotation of the whole bike about an axis, counted in full
                 turns (sv_air.lua). `axis` is spinPitch / spinRoll / spinYaw,
                 `sign` is +1, -1, or 0 for either way. points = per turn.
        part     a rotation of a PART about the steer axis (sv_tricks.lua):
                 `part` is "whip" (the frame) or "bar" (the bars).
                 points = per turn.
        pose     a held body position. points = per `Tricks.poseTick` seconds
                 held. Its `pose` is both the IK target on the client and the
                 byte on the wire.
        ground   held on the ground (TrackManual). points = per second. The
                 numbers the bike actually pays are the config's
                 (Tricks.wheeliePerSec ...) so a bike can override them; the
                 registry holds the defaults.
        grind    a rail trick (sv_grind.lua). points = per second.
        custom   whatever onTick says. It may return points, which are banked
                 and paid under this trick's name on landing.

    This file is shared: the client lists the same registry in the trick
    overlay (cl_tricks.lua) and the pose ids on the wire come from it.
----------------------------------------------------------------------------]]

BMX = BMX or {}

-- Kept when this file runs again. Lua autorefresh re-runs a saved file ALONE, so
-- starting these from empty threw away every trick the other files registered
-- (sh_motor, sh_board, sh_scooter, sh_skates) and dealt the pose ids out again.
BMX.Tricks     = BMX.Tricks     or {}     -- id -> trick
BMX.TrickOrder = BMX.TrickOrder or {}     -- ids, in registration order
BMX.PoseNames  = BMX.PoseNames  or {}     -- pose id (1..255) -> pose name; 0 is "no pose"
BMX.PoseIDs    = BMX.PoseIDs    or {}     -- pose name -> pose id
BMX.PoseTricks = BMX.PoseTricks or {}     -- pose name -> the pose trick that owns it
BMX.TickList   = BMX.TickList   or {}     -- the tricks that have an onTick, in order
BMX.TrickBy    = BMX.TrickBy    or {}     -- id -> { file =, chunk = } that registered it

local KINDS = { spin = true, part = true, pose = true, ground = true,
                grind = true, custom = true }
local AXES  = { spinPitch = true, spinRoll = true, spinYaw = true }
local PARTS = { whip = true, bar = true }
-- What a trick looks like in the HUD (cl_trickhud.lua draws a glyph for each).
BMX.TrickLooks = { spin = true, flip = true, grind = true, manual = true, grab = true, air = true }
local LOOK_OF_KIND = { part = "spin", pose = "grab", ground = "manual", grind = "grind", custom = "air" }

local function bad(id, why)
    error("BMX.RegisterTrick(" .. tostring(id) .. "): " .. why, 3)
end

-- Who called RegisterTrick: the file, as "bmx/sh_board.lua" whichever path the
-- engine loaded it by (lua/..., addons/<name>/lua/...), and that file's main
-- chunk, found up the stack through the file's own frames. Every run of a file
-- is a freshly compiled chunk, so the chunk tells one run from the next. nil
-- when the call is not made while the file runs (a hook, a console command).
local function registrar()
    local info = debug and debug.getinfo and debug.getinfo(3, "S")
    if not info then return "?", nil end
    local src, chunk = info.source, nil
    for level = 3, 40 do
        local f = debug.getinfo(level, "Sf")
        if not f or f.source ~= src then break end
        if f.what == "main" then chunk = f.func break end
    end
    local file = src:gsub("^@", "")
    return file:match("^lua/(.+)$") or file:match(".*/lua/(.+)$") or file, chunk
end

function BMX.RegisterTrick(t)
    if type(t) ~= "table" then bad(nil, "expected a table") end
    local id = t.id
    if type(id) ~= "string" or not id:match("^[%w_]+$") then
        bad(id, "id must be a non-empty string of letters, digits and _")
    end
    -- The same id again from the same file, but from a NEW run of it, is that
    -- file running again (a saved edit, autorefresh) and replaces the trick in
    -- place. Twice in one run, or from any other file, is two tricks claiming
    -- one name.
    local file, chunk = registrar()
    local old, by = BMX.Tricks[id], BMX.TrickBy[id]
    if old and not (by and chunk and by.file == file and by.chunk ~= chunk) then
        bad(id, "duplicate id" .. (by and " (" .. by.file .. " registered it first)" or ""))
    end
    if type(t.name) ~= "string" or t.name == "" then bad(id, "name must be a non-empty string") end
    if type(t.input) ~= "string" or t.input == "" then bad(id, "input must be a non-empty string") end
    if type(t.points) ~= "number" or t.points ~= t.points or t.points < 0 or t.points == math.huge then
        bad(id, "points must be a finite number >= 0")
    end
    if t.pose ~= nil and (type(t.pose) ~= "string" or t.pose == "") then
        bad(id, "pose must be a non-empty string when given")
    end
    if t.canStart ~= nil and type(t.canStart) ~= "function" then bad(id, "canStart must be a function") end
    if t.onTick   ~= nil and type(t.onTick)   ~= "function" then bad(id, "onTick must be a function") end

    local kind = t.kind or "custom"
    if not KINDS[kind] then bad(id, "unknown kind " .. tostring(kind)) end
    if kind == "spin" then
        if not AXES[t.axis] then bad(id, "a spin needs axis = spinPitch / spinRoll / spinYaw") end
        if t.sign ~= 1 and t.sign ~= -1 and t.sign ~= 0 then bad(id, "a spin needs sign = 1, -1 or 0") end
    elseif kind == "part" then
        if not PARTS[t.part] then bad(id, "a part trick needs part = whip / bar") end
    elseif kind == "pose" and not t.pose then
        bad(id, "a pose trick needs a pose")
    end

    local families
    if t.families ~= nil then
        if type(t.families) ~= "table" or #t.families == 0 then
            bad(id, "families must be a list of vehicle families when given")
        end
        families = {}
        for i, f in ipairs(t.families) do
            if type(f) ~= "string" or f == "" then bad(id, "families must hold family ids (strings)") end
            families[i] = f
        end
    end
    if t.inputs ~= nil and type(t.inputs) ~= "table" then bad(id, "inputs must be a table by family") end
    if t.fits ~= nil and type(t.fits) ~= "function" then bad(id, "fits must be a function") end
    if t.look ~= nil and not BMX.TrickLooks[t.look] then bad(id, "unknown look " .. tostring(t.look)) end
    local look = t.look or LOOK_OF_KIND[kind] or (t.axis == "spinYaw" and "spin" or "flip")

    local trick = {
        id = id, name = t.name, input = t.input, points = t.points, kind = kind,
        pose = t.pose, canStart = t.canStart, onTick = t.onTick,
        axis = t.axis, sign = t.sign, part = t.part,
        families = families, fits = t.fits, look = look, inputs = t.inputs,
    }
    BMX.TrickBy[id] = { file = file, chunk = chunk }
    if old then
        -- Into the old table, so whatever holds it (the tick list, the pose
        -- owners, a local in another file) sees the new definition.
        if old.pose and BMX.PoseTricks[old.pose] == old then BMX.PoseTricks[old.pose] = nil end
        for k in pairs(old) do old[k] = nil end
        for k, v in pairs(trick) do old[k] = v end
        trick = old
    else
        BMX.Tricks[id] = trick
        BMX.TrickOrder[#BMX.TrickOrder + 1] = id
    end
    BMX.TrickLookCache = {}          -- names may have changed (BMX.TrickLookOf)
    -- A trick that still ticks keeps its turn in the tick order.
    local ticking = false
    for i = #BMX.TickList, 1, -1 do
        if BMX.TickList[i] == trick then
            if t.onTick then ticking = true else table.remove(BMX.TickList, i) end
        end
    end
    if t.onTick and not ticking then BMX.TickList[#BMX.TickList + 1] = trick end
    if kind == "pose" and not BMX.PoseTricks[t.pose] then BMX.PoseTricks[t.pose] = trick end

    -- A pose gets its wire id the first time anything names it. One byte, so
    -- 255 poses is the ceiling, and 255 is far more than a rider has limbs for.
    if t.pose and not BMX.PoseIDs[t.pose] then
        local n = #BMX.PoseNames + 1
        if n > 255 then bad(id, "more than 255 poses") end
        BMX.PoseNames[n] = t.pose
        BMX.PoseIDs[t.pose] = n
    end
    return trick
end

-- The registered tricks of one kind, in registration order.
function BMX.TricksOfKind(kind)
    local out = {}
    for _, id in ipairs(BMX.TrickOrder) do
        local t = BMX.Tricks[id]
        if t.kind == kind then out[#out + 1] = t end
    end
    return out
end

--------------------------------------------------------------------------
-- WHAT A VEHICLE CAN DO, for showing it (the guide, sh_guide.lua). `tricks = "all"` lets
-- a BMX score anything in the registry, a kickflip included, but no key of a BMX does
-- one: so on top of what the vehicle allows, the trick's own `families` and `fits` say
-- where it can be done. Scoring does not ask this; it asks BMX.VehicleAllows.
--------------------------------------------------------------------------
function BMX.TrickFits(def, trick)
    if not BMX.VehicleAllows(def, trick.id) then return false end
    if not def then return true end
    if trick.families then
        local fam, hit = def.family or "bike", false
        for _, f in ipairs(trick.families) do if f == fam then hit = true end end
        if not hit then return false end
    end
    return not trick.fits or trick.fits(def) ~= false
end

-- The keys that do it on this vehicle.
function BMX.TrickInputFor(def, trick)
    return trick.inputs and trick.inputs[def and def.family or "bike"] or trick.input
end

function BMX.TricksFor(def)
    local out = {}
    for _, id in ipairs(BMX.TrickOrder) do
        local t = BMX.Tricks[id]
        if BMX.TrickFits(def, t) then out[#out + 1] = t end
    end
    return out
end

-- THE LOOK OF A TRICK BY ITS NAME AS THE WIRE SAYS IT. The callout and the combo carry
-- names, and a name is more than a registered one: "2x Backflip", "Switch Kickflip",
-- "Backflip Superman", "Tailwhip to Barspin". The first registered name in it says which
-- kind of trick it is (the longest, where two begin at one place); none is "air" (Air
-- Time). Remembered per name, so a name costs its search once.
BMX.TrickLookCache = {}
function BMX.TrickLookOf(name)
    name = tostring(name or "")
    local known = BMX.TrickLookCache[name]
    if known then return known end
    local s = name:gsub("^%d+x ", "")
    -- How it was ridden is not the trick, unless it is all there is ("Fakie").
    s = s:match("^Switch (.+)$") or s:match("^Fakie (.+)$") or s
    local look, at, len = "air", math.huge, 0
    for _, id in ipairs(BMX.TrickOrder) do
        local t = BMX.Tricks[id]
        local i = s:find(t.name, 1, true)
        if i and (i < at or (i == at and #t.name > len)) then look, at, len = t.look, i, #t.name end
    end
    BMX.TrickLookCache[name] = look
    return look
end

-- The pose trick for a pose name, or nil.
function BMX.TrickForPose(pose) return BMX.PoseTricks[pose] end

--------------------------------------------------------------------------
-- WHICH POSE IS THE RIDER ASKING FOR? A pure function of the keys, so the
-- server's usercmd decode and the tests share it.
--
--   k.alt    the trick modifier (IN_WALK, Alt by default)
--   k.rmb    right mouse
--   k.fwd    W is down       k.back   S is down      (both = superman)
--   k.side   -1 A, +1 D, 0 neither
--   k.jump   SPACE
--   k.air    both wheels off the ground
--   k.manual in a wheelie or a stoppie
--
-- Alt turns W/S/A/D into poses instead of rotations. RMB + W is X-up, and
-- RMB + A/D stays the 360 it always was (a rider's hands know it), so the
-- turndown, which wants RMB + A/D, takes Alt as well: Alt + RMB + A/D.
-- On the ground only X-up in a manual is a pose, and it takes Alt there:
-- RMB + W in a manual is just a wheelie under power, and a pose that paid
-- every powered wheelie would change what a wheelie is worth.
--------------------------------------------------------------------------
function BMX.DecodePose(k)
    -- A MOTORCYCLE'S POSES (G15, FMX): Alt + W + S is the superman as ever, Alt + A / D
    -- a heel clicker and Alt + S a cliffhanger. Only for a vehicle that says so (`moto`),
    -- so a BMX rider's Alt + A is still a can-can and nothing there moved.
    if k.moto and k.air and k.alt and not k.rmb and not k.jump then
        if k.fwd and k.back then return "superman" end
        if (k.side or 0) ~= 0 then return "heelclicker" end
        if k.back then return "cliffhanger" end
    end
    if k.air then
        if k.alt then
            if k.rmb then
                if (k.side or 0) ~= 0 then return "turndown" end
                return "tabletop"
            end
            if k.jump then return "nothing" end
            if k.fwd and k.back then return "superman" end
            if (k.side or 0) < 0 then return "cancan_l" end
            if (k.side or 0) > 0 then return "cancan_r" end
            if k.fwd then return "nohander" end
            if k.back then return "nofooter" end
            return nil
        end
        if k.rmb and k.fwd and not k.back then return "xup" end
        return nil
    end
    if k.manual and k.alt and k.rmb and k.fwd and not k.back then return "xup" end
    return nil
end

--------------------------------------------------------------------------
-- THE WIRE. The frame spin, the bar spin and the pose travel as ONE int on the
-- bike, a byte each: where each part is in its turn as 0..255 of a revolution,
-- and the pose id (BMX.PoseIDs, 0 = none). Packed by sv_tricks.lua, read here
-- by cl_init.lua, so it lives where both can see it.
--------------------------------------------------------------------------
function BMX.UnpackTrickBits(bits)
    bits = bits or 0
    local w = bits % 256
    local b = math.floor(bits / 256) % 256
    local id = math.floor(bits / 65536) % 256
    return w / 256 * math.pi * 2, b / 256 * math.pi * 2, id
end

-- How long the rider takes to move into, or out of, a pose (cl_rider.lua).
BMX.PoseBlendTime = 0.2

--------------------------------------------------------------------------
-- THE BUILT-INS. Same names, same numbers, as when they were rows in
-- sv_air.lua: registering them changed where they live and nothing else.
--------------------------------------------------------------------------
local K = BMX.Config.Tricks
local G = BMX.Config.Grind

-- Whole-bike rotations: points per full turn.
BMX.RegisterTrick{ id = "backflip",    name = "Backflip",    kind = "spin", axis = "spinPitch", sign =  1,
    points = 500, input = "S in the air (hold)" }
BMX.RegisterTrick{ id = "frontflip",   name = "Frontflip",   kind = "spin", axis = "spinPitch", sign = -1,
    points = 500, input = "W in the air (hold)" }
BMX.RegisterTrick{ id = "barrel_roll", name = "Barrel Roll", kind = "spin", axis = "spinRoll",  sign =  0,
    points = 400, input = "A / D in the air (hold)" }
BMX.RegisterTrick{ id = "spin360",     name = "360",         kind = "spin", axis = "spinYaw",   sign =  0,
    points = 250, input = "RMB + A / D in the air (hold)",
    inputs = { board = "CTRL + A / D in the air, held for a whole turn",
               skates = "turn the mouse (or hold A / D) in the air, a whole turn" } }

-- Frame and bar spins (G03). Rate, snap-back and landing rules are the
-- config's (Tricks.whipRate ... partMaxOut) and are applied in sv_tricks.lua.
BMX.RegisterTrick{ id = "tailwhip", name = "Tailwhip", kind = "part", part = "whip",
    points = 600, input = "LMB + A / D in the air (hold; let go past 270 deg to finish)" }
BMX.RegisterTrick{ id = "barspin",  name = "Barspin",  kind = "part", part = "bar",
    points = 400, input = "R in the air or a manual (A / D picks the way); LMB + R = both" }

-- Style poses (G17): held, paid per Tricks.poseTick, and you must be out of
-- them before the wheels touch.
local function inAir(st) return st.airMode and true or false end
local function inAirOrManual(st) return (st.airMode or st.manual) and true or false end

-- A motorcycle's Alt + S and Alt + A / D are its own two poses (BMX.DecodePose), so
-- these three cannot be asked for on one.
local function notMoto(def) return def.family ~= "moto" end

local function pose(id, name, per, input, pname, canStart, fits)
    BMX.RegisterTrick{ id = id, name = name, kind = "pose", pose = pname or id,
        points = per, input = input, canStart = canStart or inAir, fits = fits }
end
pose("nohander",  "No-Hander",  8,  "Alt + W in the air")
pose("nofooter",  "No-Footer",  8,  "Alt + S in the air", nil, nil, notMoto)
pose("cancan_l",  "Can-Can",    10, "Alt + A in the air (left leg)", nil, nil, notMoto)
pose("cancan_r",  "Can-Can",    10, "Alt + D in the air (right leg)", nil, nil, notMoto)
pose("superman",  "Superman",   15, "Alt + W + S in the air")
pose("nothing",   "Nothing",    30, "Alt + SPACE in the air (no hands, no feet)")
pose("xup",       "X-Up",       10, "RMB + W in the air; Alt + RMB + W in a manual", nil, inAirOrManual)
pose("turndown",  "Turndown",   12, "Alt + RMB + A / D in the air")
pose("tabletop",  "Tabletop",   14, "Alt + RMB in the air")

-- Vert tricks (G06). No onTick: sv_air.lua's VertAir flies them and
-- BMX.ScoreAir pays them on landing, from the config's Air.vert* / Air.spine*.
-- Registered so the trick list shows them and a vehicle's `tricks` can name them.
local AIR = BMX.Config.Air
BMX.RegisterTrick{ id = "air180", name = "Air 180", kind = "custom", look = "spin", points = AIR.vertBase,
    input = "A / D off a vert ramp (no RMB): turns you round to ride back down; higher is worth more" }
BMX.RegisterTrick{ id = "spine_transfer", name = "Spine Transfer", kind = "custom", points = AIR.spinePoints,
    input = "W (a fresh press) over the coping of a back-to-back ramp" }

-- Ground tricks and grinds: names for the scoring; the config pays.
-- Two of them are done on the front brake, which a fixie's and a city bike's map has not.
local function frontBrake(def)
    local map = BMX.InputMaps and BMX.InputMaps[def.input or "bike"]
    local a = map and map.actions.brakeFront
    for _, c in ipairs(a and a.ctx or {}) do if c == "ground" then return true end end
    return false
end
BMX.RegisterTrick{ id = "wheelie", name = "Wheelie", kind = "ground",
    points = K.wheeliePerSec, input = "RMB (weight back), with W for power" }
BMX.RegisterTrick{ id = "stoppie", name = "Stoppie", kind = "ground",
    points = K.stoppiePerSec, fits = frontBrake, input = "LMB (front brake) at speed" }
BMX.RegisterTrick{ id = "nose_manual", name = "Nose Manual", kind = "ground",
    points = K.noseManualPerSec, fits = frontBrake, input = "lean forward (LMB + CTRL), let go of the brake, W / S trim (bmx_nose_manual)" }
BMX.RegisterTrick{ id = "crank_grind", name = "Crank Grind", kind = "grind",
    points = G.pointsPerSec, input = "bunny hop onto a pipe, along it" }
BMX.RegisterTrick{ id = "peg_grind", name = "Double Peg Grind", kind = "grind",
    points = G.pointsPerSec, input = "bunny hop onto a ledge edge, along it" }

-- THE FIXIE'S TWO (G10): held on the ground and paid a second at a time by
-- BMX.Fixie.Tick (sv_fixie.lua). Registered for every vehicle and paid only on a
-- fixed gear (canStart), so the overlay lists them and no other bike earns them.
-- The functions are the server's; the client only ever reads the names.
local function fixedGear(st) return BMX.Fixie ~= nil and BMX.Fixie.IsFixed(st) end
local function fixieOnly(def) return def.drive ~= nil and def.drive.kind == "fixed" and def.balance ~= "unicycle" end
BMX.RegisterTrick{ id = "fakie", name = "Fakie", kind = "custom", points = 40, look = "manual", fits = fixieOnly,
    input = "S at a standstill on a fixie: pedal backwards and roll back (paid per second)",
    canStart = function(st, inp) return fixedGear(st) end,
    onTick = function(ent, st, inp, dt) BMX.Fixie.Tick("fakie", ent, st, inp, dt) end }
BMX.RegisterTrick{ id = "trackstand", name = "Trackstand", kind = "custom", points = 25, look = "manual", fits = fixieOnly,
    input = "A or D held at a standstill on a fixie, nothing else (paid per second)",
    canStart = function(st, inp) return fixedGear(st) end,
    onTick = function(ent, st, inp, dt) BMX.Fixie.Tick("trackstand", ent, st, inp, dt) end }

-- THE UNICYCLE'S TWO (G13): paid as they happen by BMX.Unicycle.Tick (sv_unicycle.lua),
-- only on a vehicle with the unicycle balance (canStart), like the fixie's. Idle is
-- rocking in place; the hop is the ordinary hop key, paid when it leaves the ground.
local function unicycle(st) return BMX.Unicycle ~= nil and BMX.Unicycle.IsUnicycle(st) end
local function uniOnly(def) return def.balance == "unicycle" end
BMX.RegisterTrick{ id = "uni_idle", name = "Idle", kind = "custom", points = 20, look = "manual", fits = uniOnly,
    input = "W and S in turn at a standstill on a unicycle: rock in place (paid per second)",
    canStart = function(st, inp) return unicycle(st) end,
    onTick = function(ent, st, inp, dt) BMX.Unicycle.Tick("idle", ent, st, inp, dt) end }
BMX.RegisterTrick{ id = "uni_hop", name = "Unicycle Hop", kind = "custom", points = 30, fits = uniOnly,
    input = "SPACE on a unicycle: hop the wheel off the ground",
    canStart = function(st, inp) return unicycle(st) end,
    onTick = function(ent, st, inp, dt) BMX.Unicycle.Tick("hop", ent, st, inp, dt) end }
