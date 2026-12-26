--[[--------------------------------------------------------------------------
    bmx/sh_settings.lua

    EVERY SETTING A PLAYER OR AN ADMIN CAN CHANGE, in one list.

    That list is what the Options > BMX menu (cl_options.lua) is built from,
    what bmx_reset_client and bmx_reset_server reset, what server.json saves
    and loads (sv_settings.lua), and what bmx_dump_config prints. Nothing else
    keeps its own copy of "what are the settings", so a new one is added in
    exactly one place and shows up in all four.

    THE CONVARS THEMSELVES ARE NOT CREATED HERE. They stay where they always
    were (cl_view.lua makes bmx_cam_dist, sv_rules.lua makes bmx_scoring, and so
    on), under the same names, because a name is an API: people have it in a
    server.cfg, a bind, a workshop description. This file only DESCRIBES them.
    tests/test_settings.lua boots both realms and fails if a bmx_ convar exists
    that is not described here, or if a description disagrees with the convar
    about its default, so the two cannot drift apart.

    A ROW:

        name      the convar's name, unchanged
        kind      "bool" | "int" | "float" | "choice" | "string"
        default   what the convar is created with
        min, max  the range for int and float (both required)
        choices   the allowed values for a choice
        names     what the menu calls them, by value; without it, the value
        maxLen    the longest a string may be
        decimals  how many places a float slider shows (menu only)
        scope     "client" (each player's own, saved by the engine) or
                  "server" (everyone's; changed through a net message that is
                  checked against CAMI, see sv_settings.lua)
        category  a category id (see Categories below)
        label     the short name on the control
        help      what it does, in a player's words. The tooltip, and the line
                  under the control.

    EXTENDING IT. A later goal (passengers, water, ragmod, air assist, motor
    vehicles, vehicle enable/disable) adds its rows with BMX.Settings.Add from
    its own file, and a category of its own with BMX.Settings.AddCategory if it
    wants one. Nothing in the menu, the reset commands or the persistence needs
    touching. The file must be loaded before cl_options / sv_settings read the
    list at the first InitPostEntity; any file in the loader's lists is.
----------------------------------------------------------------------------]]

BMX = BMX or {}
BMX.Settings = BMX.Settings or {}
local S = BMX.Settings

S.List = S.List or {}          -- rows, in the order they are added
S.ByName = S.ByName or {}
S.Categories = S.Categories or { client = {}, server = {} }

-- The operations of the bmx_setting net message (client -> server), shared so
-- both ends agree. Part of the wire format: add to the end only.
S.OP_SET, S.OP_RESET, S.OP_RESET_ALL = 0, 1, 2

-- The CAMI privilege for changing the server rows (sh_permissions.lua). Shared:
-- the server checks it on every request (sv_settings.lua) and the client asks
-- it to decide whether the Server panel is locked (cl_options.lua).
S.PRIV = "BMX - Change Server Settings"

--------------------------------------------------------------------------
-- Categories. THE EXTENSION POINT for the menu's grouping: each is a heading
-- on its panel, in the order they were added.
--------------------------------------------------------------------------
function S.AddCategory(scope, id, label)
    local list = S.Categories[scope]
    assert(list, "BMX.Settings.AddCategory: scope must be client or server")
    for _, c in ipairs(list) do
        if c.id == id then c.label = label return c end
    end
    local c = { id = id, label = label }
    list[#list + 1] = c
    return c
end

S.AddCategory("client", "camera",   "Camera")
S.AddCategory("client", "hud",      "Display")
S.AddCategory("client", "rider",    "Rider")
S.AddCategory("client", "world",    "Scenery")
S.AddCategory("client", "sound",    "Sound")
S.AddCategory("client", "advanced", "Advanced")

S.AddCategory("server", "rules",    "Rules and scoring")
S.AddCategory("server", "vehicles", "Vehicles")
S.AddCategory("server", "world",    "The park")
S.AddCategory("server", "feel",     "How the bike rides")
S.AddCategory("server", "sound",    "Sound")

--------------------------------------------------------------------------
-- Rows
--------------------------------------------------------------------------
local KINDS = { bool = true, int = true, float = true, choice = true, string = true }

function S.Add(row)
    assert(isstring(row.name) and row.name ~= "", "a setting needs a name")
    assert(KINDS[row.kind], row.name .. ": unknown kind " .. tostring(row.kind))
    assert(row.scope == "client" or row.scope == "server", row.name .. ": scope")
    assert(isstring(row.help) and row.help ~= "", row.name .. ": a setting needs help text")
    assert(isstring(row.label), row.name .. ": a setting needs a label")
    if row.kind == "int" or row.kind == "float" then
        assert(isnumber(row.min) and isnumber(row.max) and row.min < row.max,
            row.name .. ": a number needs min < max")
    elseif row.kind == "choice" then
        assert(istable(row.choices) and #row.choices > 0, row.name .. ": a choice needs choices")
    elseif row.kind == "string" then
        assert(isnumber(row.maxLen) and row.maxLen > 0, row.name .. ": a string needs maxLen")
    end
    if S.ByName[row.name] then
        -- Replacing in place keeps the order stable across a Lua reload.
        for i, r in ipairs(S.List) do if r.name == row.name then S.List[i] = row end end
    else
        S.List[#S.List + 1] = row
    end
    S.ByName[row.name] = row
    -- A SERVER ROW'S CONVAR ON THE CLIENT TOO. On a dedicated server a client sees
    -- a replicated convar only if its own Lua creates it as well; it then carries
    -- the server's value and follows its changes (measured on a real client,
    -- 2026-10-11). Made on the server only, every one of these read nil on the
    -- client: the Server settings panel showed the defaults, not what the server
    -- runs. REPLICATED alone here: the client keeps no copy of its own (no
    -- archive), it only mirrors. In singleplayer this is the server's own convar.
    if CLIENT and row.scope == "server" then
        CreateConVar(row.name, S.ToConVar(row, row.default), FCVAR_REPLICATED, row.help)
    end
    return row
end

function S.Get(name) return S.ByName[name] end

-- The rows of one scope, optionally of one category, in order.
function S.Rows(scope, category)
    local out = {}
    for _, r in ipairs(S.List) do
        if r.scope == scope and (not category or r.category == category) then
            out[#out + 1] = r
        end
    end
    return out
end

--------------------------------------------------------------------------
-- Values. What a menu, a net message or a JSON file hands us is a string or a
-- number or a bool; Coerce turns any of them into the row's own type, inside
-- its range, or says why not. Out-of-range numbers are CLAMPED rather than
-- refused: a slider dragged past its end, or a hand-edited file saying 9999,
-- should land on the nearest sensible value, not on nothing.
--------------------------------------------------------------------------
function S.Coerce(row, v)
    local kind = row.kind
    if kind == "bool" then
        if v == true or v == 1 or v == "1" or v == "true" then return true end
        if v == false or v == 0 or v == "0" or v == "false" then return false end
        return nil, BMX.L("not a yes or no")
    elseif kind == "int" or kind == "float" then
        local n = tonumber(v)
        if not n or n ~= n or n == math.huge or n == -math.huge then
            return nil, BMX.L("not a number")
        end
        if kind == "int" then n = math.floor(n + 0.5) end
        return math.max(row.min, math.min(row.max, n))
    elseif kind == "choice" then
        local s = string.lower(tostring(v))
        for _, c in ipairs(row.choices) do
            if c == s then return c end
        end
        return nil, BMX.L("one of %s", table.concat(row.choices, ", "))
    else
        if v == nil or istable(v) then return nil, BMX.L("not text") end
        local s = tostring(v)
        s = string.gsub(s, "[%c\"\\]", "")       -- no control characters, quotes or slashes
        return string.sub(s, 1, row.maxLen)
    end
end

-- The string a convar is set to for a coerced value.
function S.ToConVar(row, v)
    if row.kind == "bool" then return v and "1" or "0" end
    if row.kind == "int" then return tostring(math.floor(v)) end
    if row.kind == "float" then
        local s = string.format("%.6f", v)
        s = string.gsub(s, "0+$", "")
        s = string.gsub(s, "%.$", "")
        return s
    end
    return tostring(v)
end

-- What a convar currently says, as the row's own type (nil if it is not there
-- yet, which is a realm that does not own it).
function S.Current(row)
    local cv = GetConVar(row.name)
    if not cv then return nil end
    local v = S.Coerce(row, cv:GetString())
    if v == nil then return row.default end
    return v
end

function S.IsDefault(row)
    local v = S.Current(row)
    return v == nil or v == row.default
end

--------------------------------------------------------------------------
-- THE SETTINGS
--------------------------------------------------------------------------
local function client(row) row.scope = "client" return S.Add(row) end
local function server(row) row.scope = "server" return S.Add(row) end

-- ---- Rider (client) ------------------------------------------------------
client{ name = "bmx_cam_first", kind = "bool", default = false, category = "camera",
    label = "First-person view",
    help = "Ride looking out from the handlebars instead of from behind the bike." }
client{ name = "bmx_cam_body", kind = "bool", default = false, category = "camera",
    label = "First-person body",
    help = "In first person, look out from your rider's eyes and see your own body ride: the leaning, pedalling and tricks. On by itself while a full-body first-person addon is on." }
client{ name = "bmx_cam_dist", kind = "float", default = 115, min = 40, max = 300, decimals = 0,
    category = "camera", label = "Camera distance",
    help = "How far behind the bike the camera sits when you are standing still. It pulls back a little as you speed up." }
client{ name = "bmx_cam_height", kind = "float", default = 26, min = -10, max = 120, decimals = 0,
    category = "camera", label = "Camera height",
    help = "How high the camera sits above the bike. Higher looks down on the ramp; lower feels faster." }
client{ name = "bmx_cam_roll", kind = "float", default = 0.34, min = 0, max = 1, decimals = 2,
    category = "camera", label = "Camera lean",
    help = "How much the view tilts when the bike leans into a turn. 0 keeps the horizon level, 1 tilts with the bike." }
client{ name = "bmx_cam_smooth", kind = "bool", default = true, category = "camera",
    label = "Smooth camera",
    help = "The camera eases after the bike through turns and ramps. Turn it off to bolt the camera to the bike." }
client{ name = "bmx_cinematic", kind = "bool", default = false, category = "camera",
    label = "Cinematic camera",
    help = "Cut between film-style shots of your ride. You can also toggle it with L while riding. It is not remembered between sessions." }
client{ name = "bmx_cam_own", kind = "bool", default = true, category = "camera",
    label = "BMX camera while riding",
    help = "Use BMX's camera while you ride even if another camera addon (third person and the like) would take over. Those follow your eye, which leans with the bike, and shake." }
client{ name = "bmx_cam_air", kind = "float", default = 0.6, min = 0, max = 1, decimals = 2,
    category = "camera", label = "Trick camera",
    help = "In the air the camera pulls back and widens a little so the whole trick is in frame, then eases back on landing. 0 turns it off." }

client{ name = "bmx_cam_skates", kind = "bool", default = true, category = "camera",
    label = "Chase camera on skates",
    help = "On inline skates, the same chase camera as on a bike: you see your skater, and the mouse turns them. Off: first person." }

client{ name = "bmx_model_keep", kind = "int", default = 4, min = 0, max = 20, category = "advanced",
    label = "Vehicle models kept in memory",
    help = "How many built vehicle models stay in memory when none of that kind is about (about 12 MB each). Fewer saves memory; a kind let go is built again the next time it is spawned." }

client{ name = "bmx_replay_buffer", kind = "bool", default = true, category = "camera",
    label = "Record the replay buffer",
    help = "Keep the last 30 seconds of you and nearby riders so you can watch them back (bmx_replay). Turn it off to save a little memory." }
client{ name = "bmx_replay_key", kind = "int", default = 20, min = 0, max = 159, category = "camera",
    label = "Replay key",
    help = "The key that starts and stops the replay while you ride, as a Garry's Mod key number (20 is J, 0 turns the key off). You can also bind bmx_replay to any key." }
client{ name = "bmx_replay_fov", kind = "float", default = 112, min = 80, max = 140, decimals = 0,
    category = "camera", label = "Fisheye replay FOV",
    help = "How wide the 'filmer follow' replay camera sees. Wider looks more like a fisheye skate video." }

client{ name = "bmx_effects", kind = "bool", default = true, category = "hud",
    label = "Riding effects",
    help = "Tyre marks, dust, landing puffs, and the sparks of a grind or a crash. Off draws none of them, which is lighter on an old PC." }
client{ name = "bmx_hud", kind = "bool", default = true, category = "hud",
    label = "Show the rider HUD",
    help = "The speedometer, trick names, score and combo while you ride." }
client{ name = "bmx_trick_hud", kind = "bool", default = true, category = "hud",
    label = "Trick names and combo strip",
    help = "The tricks you land and the combo as it builds: a chip for each trick, what it is worth and its multiplier, and the time left to link the next one." }
client{ name = "bmx_units", kind = "choice", default = "kmh", choices = { "kmh", "mph", "ups" },
    category = "hud", label = "Speed units",
    help = "What the speedometer counts in: kmh (kilometres an hour), mph (miles an hour) or ups (the game's own units a second)." }

client{ name = "bmx_language", kind = "choice", default = "auto", choices = { "auto", "en", "zh-cn" },
    names = { auto = "Same as the game", en = "English", ["zh-cn"] = "简体中文 (zh-CN)" },
    category = "hud", label = "Language",
    help = "What BMX's menus, HUD and messages are written in: the language your game is set to, or one you pick here. What has not been translated is in English." }

client{ name = "bmx_stick_deadzone", kind = "float", default = 0.1, min = 0, max = 0.9, decimals = 2,
    category = "rider", label = "Gamepad stick deadzone",
    help = "How far a gamepad stick can drift from the middle before it counts as steering. Raise it if your bike turns by itself." }
client{ name = "bmx_flip_doubletap", kind = "bool", default = false, category = "rider",
    label = "Double-tap flips",
    help = "Double-tap W or S in the air for a whole flip that stops itself near a full turn. Off: hold the key to rotate." }
client{ name = "bmx_air_invert_flip", kind = "bool", default = false, category = "rider",
    label = "Invert flips in the air",
    help = "In the air, W does a back flip and S a front flip, the other way round from normal." }
client{ name = "bmx_air_invert_roll", kind = "bool", default = false, category = "rider",
    label = "Invert rolling in the air",
    help = "In the air, A and D roll the bike the other way (the barrel roll)." }
client{ name = "bmx_air_invert_spin", kind = "bool", default = false, category = "rider",
    label = "Invert turning in the air",
    help = "In the air, right mouse + A / D spins the bike the other way, and A / D turn it the other way off a vert ramp." }
client{ name = "bmx_lmb_mode", kind = "choice", default = "brake", choices = { "brake", "lean" },
    category = "rider", label = "Left mouse",
    help = "What left mouse does on the ground. brake: the front brake (hold Ctrl as well to lean forward over the bars). lean: lean forward, like other bike mods (hold Ctrl as well to brake, for a stoppie)." }
client{ name = "bmx_autoride_key", kind = "int", default = 25, min = 0, max = 159, category = "rider",
    label = "Auto ride key",
    help = "The key that lets the bike ride itself, the way the trick bot rides, and gives you the bars back, as a Garry's Mod key number (25 is O, 0 turns the key off). Any ride key also takes the bars back. You can also bind bmx_autoride to any key." }
client{ name = "bmx_rider_anim", kind = "bool", default = true, category = "rider",
    label = "Animate riders",
    help = "Riders pedal, lean and crouch with the bike. Off leaves everyone sitting in the plain seated pose." }
client{ name = "bmx_rider_ik", kind = "bool", default = true, category = "rider",
    label = "Hands on the bars",
    help = "Put riders' hands on the grips and feet on the pedals. Off uses a simpler swing, which looks worse but costs less." }
client{ name = "bmx_shift_wheel", kind = "bool", default = true, category = "rider",
    label = "Shift gears with the mouse wheel",
    help = "On a bike with gears (the road bike, the dirt bike) or an assist level (the e-bike), the mouse wheel changes it as well as [ and ]. Off leaves the wheel to the weapon switch." }
client{ name = "bmx_rider_pose", kind = "choice", default = "seated", choices = { "seated", "standing", "attack" },
    category = "rider", label = "Riding position",
    help = "How you sit on the bike: seated, standing on the pedals, or the low attack position. Other players see it too." }
client{ name = "bmx_stance", kind = "choice", default = "regular", choices = { "regular", "goofy" },
    category = "rider", label = "Skateboard stance",
    help = "Which foot goes forward on a skateboard: regular (the left) or goofy (the right). Other riders see it." }
client{ name = "bmx_board_flick", kind = "bool", default = false, category = "rider",
    label = "Flick flips (skateboard)",
    help = "Pick a flip trick by flicking the mouse in the air, as in Skate, instead of pressing W, A, S or D after the pop." }
client{ name = "bmx_board_autogrind", kind = "bool", default = false, category = "rider",
    label = "Grind on contact (skateboard, skates)",
    help = "A skateboard or a pair of inline skates locks onto a rail or ledge the moment it meets one. Off: hold SPACE in the air to grind." }
client{ name = "bmx_skates_brake", kind = "choice", default = "tstop", choices = { "tstop", "heel" },
    category = "rider", label = "Skate brake",
    help = "How S stops you on inline skates. tstop: drag the back foot, a hard stop that scuffs your turning. heel: the rear pad, gentler and it costs you no steering." }
client{ name = "bmx_color_default", kind = "string", default = "red", maxLen = 24, category = "rider",
    label = "Colour of new bikes",
    help = "The paint on bikes you spawn: a colour name (red, blue, pink ...) or a number from the palette." }


client{ name = "bmx_bike_model", kind = "bool", default = true, category = "advanced",
    label = "Detailed bike model",
    help = "Draw bikes as the detailed model. Off draws the simple bike made of shapes, which is lighter on an old PC." }
client{ name = "bmx_lettering", kind = "bool", default = true, category = "advanced",
    label = "Frame graphics and tyre lettering",
    help = "Draw the names and stripes on the frames and the lettering on the tyres. Off leaves them plain, which is a little lighter on an old PC." }
client{ name = "bmx_bike_build_ms", kind = "float", default = 4, min = 0.5, max = 50, decimals = 1,
    category = "advanced", label = "Bike model build time",
    help = "Milliseconds a frame spent building the detailed bike the first time one is seen. Higher builds it sooner, with a bigger hitch." }
client{ name = "bmx_predict", kind = "bool", default = false, category = "advanced",
    label = "Predict my own bike's lean",
    help = "On a server with ping, your bike's lean and steering are drawn a moment ahead of what the network has told you, so it answers your keys sooner. Only your own bike, only the picture: the server still decides. Off draws exactly what the server sent." }
client{ name = "bmx_lod_scale", kind = "float", default = 1, min = 0, max = 4, decimals = 1,
    category = "advanced", label = "Bike detail distance",
    help = "How far away bikes and park pieces keep full detail. 1 is normal, 2 is twice as far, 0 always draws every part." }
client{ name = "bmx_park_detail", kind = "bool", default = true, category = "world",
    label = "Detailed park pieces",
    help = "Ramps, ledges and rails show what they are built of: sheets of ply, screws, frames, joints and worn edges. Off draws them in plain colours, which is lighter on an old PC." }
client{ name = "bmx_debug", kind = "bool", default = false, category = "advanced",
    label = "Tuning overlay",
    help = "Draw the bike's inner workings (wheel forces, lean, grip) over your view. Only useful if you are tuning the bike." }

-- ---- Sound (client) ------------------------------------------------------
client{ name = "bmx_trick_sounds", kind = "bool", default = true, category = "sound",
    label = "Trick and combo sounds",
    help = "A short sound when a trick lands, when a combo is banked and when one is lost. Only you hear them, at the ride sounds volume." }
client{ name = "bmx_vol_ride", kind = "float", default = 1, min = 0, max = 1, decimals = 2,
    category = "sound", label = "Ride sounds volume",
    help = "How loud wheels, skids, grinds, the freewheel and engines are for you. 0 mutes them." }
client{ name = "bmx_vol_wind", kind = "float", default = 1, min = 0, max = 1, decimals = 2,
    category = "sound", label = "Wind volume",
    help = "How loud the wind whoosh is as you speed up. 0 mutes it." }
client{ name = "bmx_vol_bell", kind = "float", default = 1, min = 0, max = 1, decimals = 2,
    category = "sound", label = "Bell volume",
    help = "How loud bike bells are for you, yours and everyone else's. 0 mutes them." }

-- ---- Server (admin) ------------------------------------------------------
server{ name = "bmx_nav_eager", kind = "bool", default = false, category = "world",
    label = "Find trick spots on load",
    help = "Search the map for the trick bot's ramps and rails as soon as it loads, and again whenever park pieces change. Off, it is done the first time the bot or auto-ride asks, so nobody pays for it otherwise. Always on under the BMX gamemode." }
server{ name = "bmx_scoring", kind = "bool", default = true, category = "rules",
    label = "Score tricks",
    help = "Tricks earn points and callouts. Off turns scoring and combos off completely." }
server{ name = "bmx_combos", kind = "bool", default = true, category = "rules",
    label = "Combos",
    help = "Tricks chained together build a combo that pays a bonus when the rider lands it." }
server{ name = "bmx_combo_variety", kind = "bool", default = true, category = "rules",
    label = "Combos reward variety",
    help = "A trick repeated in one combo adds less to it each time (all of it, then 3/4, 1/2, 1/4) and after the fourth nothing, not even to the multiplier, so a combo grows by doing different tricks. Every trick still pays its own points. Off: every repeat counts in full." }
server{ name = "bmx_autoride_allow", kind = "bool", default = true, category = "rules",
    label = "Auto ride",
    help = "Riders may let their bike ride itself (O, or bmx_autoride), the way the trick bot rides. Needs the BMX (Mode) gamemode, which has the bot. What an auto ride lands never counts towards scores." }
server{ name = "bmx_max_per_player", kind = "int", default = 0, min = 0, max = 50, category = "rules",
    label = "Bikes per player",
    help = "How many bikes one player may have out at once. 0 means no limit from BMX (the sandbox's own entity limit still applies)." }
-- ---- Vehicles (G22) ------------------------------------------------------
-- One switch per spawn menu heading (BMX.SpawnCategories, sh_vehicles.lua, which
-- loads after this file, so the four are written out and tests/test_platform.lua
-- checks they are the same four). Off means no player can spawn anything of that
-- family -- from bmx_spawn or the spawn menu -- and nothing already out is
-- removed. Created in sv_rules.lua; BMX.VehicleEnabled reads them. Only Bikes has
-- anything in it today: the rest are ready for the boards, scooters and motor
-- vehicles that follow.
server{ name = "bmx_allow_bikes", kind = "bool", default = true, category = "vehicles",
    label = "Allow bikes",
    help = "Players may spawn bikes (BMX, cruiser, mini and any other bike). Off stops new ones being spawned; the ones already out stay." }
server{ name = "bmx_allow_boards", kind = "bool", default = true, category = "vehicles",
    label = "Allow boards",
    help = "Players may spawn boards and equip skates. Off stops new ones being spawned or put on." }
server{ name = "bmx_allow_scooters", kind = "bool", default = true, category = "vehicles",
    label = "Allow scooters",
    help = "Players may spawn scooters. Off stops new ones being spawned." }
server{ name = "bmx_allow_motor", kind = "bool", default = true, category = "vehicles",
    label = "Allow motor vehicles",
    help = "Players may spawn the e-bike, e-moto, dirt bike and moped. Off stops new ones being spawned. (They also need the CAMI privilege \"BMX - Spawn Motor Vehicles\", an admin by default.)" }

-- Motor vehicles (G14): the e-bike's cut-off and its battery. Created in sv_motor.lua;
-- sh_motor.lua reads them. The privilege "BMX - Spawn Motor Vehicles" (an admin by
-- default) says who may spawn them at all.
server{ name = "bmx_ebike_limit", kind = "float", default = 25, min = 5, max = 100, decimals = 0,
    category = "vehicles", label = "E-bike assist limit (km/h)",
    help = "The speed an e-bike's motor stops helping at. Above it the rider pedals on alone. 25 is the legal limit in much of Europe." }
server{ name = "bmx_ebike_battery", kind = "int", default = 500, min = 0, max = 5000,
    category = "vehicles", label = "E-bike battery (Wh)",
    help = "An e-bike's battery in watt-hours; an e-moto carries three times as much. It drains with the motor's work and recharges while the bike is parked. 0 means it never runs down." }

server{ name = "bmx_air_assist", kind = "bool", default = true, category = "feel",
    label = "Air assist on vert ramps",
    help = "Off a vertical ramp A/D turn the bike round to ride back down (an Air 180), the landing aims back into the ramp, and a W press at the top carries a spine transfer. Off leaves the air entirely to the rider." }

server{ name = "bmx_stamina", kind = "bool", default = true, category = "feel",
    label = "Stamina",
    help = "Sprinting (SHIFT) spends stamina, and once it runs out there is no sprint until it has come back. Off: sprint for as long as you like." }

server{ name = "bmx_nose_manual", kind = "bool", default = true, category = "feel",
    label = "Nose manual",
    help = "Lean forward (left mouse with Ctrl) and let go of the brake to keep rolling on the front wheel, W and S trimming the balance. Off: a stoppie ends when the brake does." }
server{ name = "bmx_passengers", kind = "bool", default = true, category = "vehicles",
    label = "Allow passengers",
    help = "A second player may ride on a bike's rear pegs or in a child seat (E on the back of a ridden bike). Off: nobody can get on, and anyone already aboard is put off." }
server{ name = "bmx_fixie_frontbrake", kind = "bool", default = false, category = "vehicles",
    label = "Front brake on the fixie",
    help = "A fixed gear's only brake is its legs, and LMB does nothing on one. On, LMB brakes the front wheel of a fixie as it does on a BMX." }

server{ name = "bmx_unicycle_assist", kind = "float", default = 0.6, min = 0, max = 1, decimals = 2, category = "feel",
    label = "Unicycle balance assist",
    help = "How much of the unicycle's balance is done for the rider. 0 is as hard as the real thing (it falls over the moment the rider stops correcting it), 1 is a unicycle that cannot fall. 0.6 is a wobble you can ride out." }

server{ name = "bmx_crash_ragdoll", kind = "bool", default = true, category = "rules",
    label = "Crashes throw the rider",
    help = "A rider who crashes is thrown off as a ragdoll for a moment. Off just shoves them off the bike." }


server{ name = "bmx_park_max", kind = "int", default = 120, min = 1, max = 500, category = "world",
    label = "Park piece limit",
    help = "The most park pieces (ramps, rails, quarter pipes) that can stand at once, however they were placed or loaded. Each is a physics object, so a very large park costs the server." }
server{ name = "bmx_park_ground", kind = "bool", default = true, category = "world",
    label = "Park pieces sit on the ground",
    help = "A park piece settles onto the ground under it when it is placed, spawned or let go of with the physgun. Off, it stays exactly where it is put, in mid-air if need be." }


server{ name = "bmx_ragmod", kind = "bool", default = true, category = "rules",
    label = "Hand crashes to RagMod",
    help = "If RagMod is installed, a rider who crashes becomes its ragdoll instead of ours. Off always uses the built-in tumble." }

server{ name = "bmx_bell", kind = "bool", default = true, category = "sound",
    label = "Bells",
    help = "Riders can ring their bell with R on the ground. Off removes the bell for everyone." }
server{ name = "bmx_bell_cooldown", kind = "float", default = 0.3, min = 0, max = 10, decimals = 2,
    category = "sound", label = "Bell cooldown (seconds)",
    help = "The least time between one rider's rings, so nobody can spam the bell." }
server{ name = "bmx_sounds", kind = "bool", default = true, category = "sound",
    label = "Bike sounds",
    help = "Tyres, wind, the freewheel tick and bells. Off mutes every bike sound for everyone." }

server{ name = "bmx_water", kind = "bool", default = true, category = "world",
    label = "Water slows bikes",
    help = "Wheels drag and splash in water. Off makes water change nothing for bikes." }
server{ name = "bmx_water_eject", kind = "bool", default = true, category = "world",
    label = "Deep water throws riders",
    help = "A rider is thrown off when the water reaches their chest. Off keeps them aboard." }

server{ name = "bmx_lagcomp", kind = "bool", default = true, category = "feel",
    label = "Tricks count where they were pressed",
    help = "A hop, ollie or spine transfer pressed at the lip counts at the lip even if it reaches the server a moment late. Only changes when a press is judged, not what the bike does. Off judges a press when it arrives." }
server{ name = "bmx_lagcomp_max", kind = "float", default = 0.15, min = 0, max = 0.5, decimals = 2,
    category = "feel", label = "Most a press may be back-dated (seconds)",
    help = "The longest the server will back-date a trick press for lag. Higher forgives a worse connection and a later, easier takeoff for everyone." }

server{ name = "bmx_wheel_stiction", kind = "bool", default = true, category = "feel",
    label = "Parked wheels stick",
    help = "A wheel that is not rolling grips the ground instead of creeping, so a stopped bike on a slope stays put." }
server{ name = "bmx_wheel_sweep", kind = "bool", default = false, category = "feel",
    label = "Wheels feel ramps and walls",
    help = "Wheels sense a curb, ramp foot or wall in front of the tyre instead of sinking into it. Experimental." }

-- The feel sliders. Their defaults are READ from the config's own table
-- (C.ConVars), so this list can never disagree with the number the bike was
-- tuned at. Only the range and the words are written here.
local FEEL = {
    bmx_lean_kp   = { 50, 600,  0, "Lean response",
        "How hard the rider fights to hold the lean they chose. Higher is snappier steering, lower is lazier." },
    bmx_lean_kd   = { 10, 200,  0, "Lean damping",
        "How quickly the lean settles down. Too low and the bike wobbles through a turn; too high and it feels stiff." },
    bmx_max_lean  = { 20, 60,   0, "Maximum lean (degrees)",
        "The furthest a rider can lean the bike over before it is out of control." },
    bmx_grip      = { 0.5, 3,   2, "Tyre grip",
        "How well the tyres hold the ground. Lower slides in corners, higher sticks." },
    bmx_spring    = { 3000, 20000, 0, "Suspension stiffness",
        "How stiff the suspension is. Softer rides smoother over bumps, stiffer is crisper on landings." },
    bmx_damper    = { 100, 1500, 0, "Suspension damping",
        "How fast the suspension stops bouncing after a landing." },
    bmx_crank     = { 100000, 600000, 0, "Pedalling power",
        "How hard each pedal stroke pushes. Higher gets to top speed faster." },
    bmx_pitch     = { 400000, 2500000, 0, "Wheelie and stoppie strength",
        "How strongly the rider can pitch the bike up or down to lift a wheel." },
    bmx_hop       = { 100, 450, 0, "Bunny hop height",
        "How hard the bike jumps when you release the hop key. Higher hops go higher." },
    bmx_air_pitch = { 4, 30,    1, "Air flip speed",
        "How fast you can rotate forward and back in the air for flips." },
    bmx_air_roll  = { 4, 30,    1, "Air roll speed",
        "How fast you can spin and barrel roll in the air." },
    bmx_autolevel = { 0, 5,     1, "Air auto-level",
        "How strongly the bike straightens itself in the air if you are not steering it. 0 leaves it to you." },
}
for _, cv in ipairs(BMX.Config.ConVars) do
    local f = FEEL[cv[1]]
    if f then
        -- Rounded, because math.deg(math.rad(42)) is 42.00000000000001 and a
        -- default that is not equal to the "42" the convar holds would show the
        -- setting as changed forever.
        local default = math.floor(cv[2] * 1e6 + 0.5) / 1e6
        server{ name = cv[1], kind = "float", default = default, min = f[1], max = f[2],
            decimals = f[3], category = "feel", label = f[4], help = f[5] }
    end
end

-- A readable dump for bmx_dump_config: every setting, its value, and a marker
-- on the ones that are not at their default.
function S.DumpLines()
    local out = { "-- BMX settings (* = changed from the default)" }
    for _, r in ipairs(S.List) do
        local v = S.Current(r)
        if v ~= nil then
            out[#out + 1] = string.format("%s %-22s %-8s %s", S.IsDefault(r) and " " or "*",
                r.name, r.scope, tostring(v))
        end
    end
    return out
end
