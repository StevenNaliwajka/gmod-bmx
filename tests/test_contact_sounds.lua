--[[--------------------------------------------------------------------------
    The contact sounds: landings, skids, grinds, crashes, an engine started and stopped,
    and which of them a surface or a vehicle picks (sh_sound.lua, cl_sound.lua,
    cl_grind.lua, cl_motor.lua). A skater's own are in test_skates.lua.

    The files themselves are checked by number here (a loop that clicks at its seam or a
    clipped landing is a bug nobody sees in a diff); whether they sound like the thing is
    for tools/sound/check_sounds.py's pictures and a person's ear.
----------------------------------------------------------------------------]]

local F = require("lib.fixture")
local gmod = require("lib.gmod")

local DIRT, CONCRETE, METAL, GRASS = 68, 67, 77, 85

--------------------------------------------------------------------------
-- The files
--------------------------------------------------------------------------

local function wav(path)
    local f = assert(io.open(gmod.ROOT .. "/sound/" .. path, "rb"), path)
    local raw = f:read("*a")
    f:close()
    local function u32(i) local a, b, c, d = raw:byte(i, i + 3) return a + b * 256 + c * 65536 + d * 16777216 end
    local out = { size = #raw }
    local i = 13
    while i + 8 <= #raw do
        local id, n = raw:sub(i, i + 3), u32(i + 4)
        if id == "fmt " then out.rate = u32(i + 12) out.channels = raw:byte(i + 10) end
        if id == "cue " then out.loop = true end
        if id == "data" then
            local s = {}
            for k = i + 8, i + 7 + n, 2 do
                local a, b = raw:byte(k, k + 1)
                local v = a + b * 256
                s[#s + 1] = v >= 32768 and v - 65536 or v
            end
            out.samples = s
        end
        i = i + 8 + n + n % 2
    end
    return out
end

T.test("contact sounds: every file is mono, unclipped, centred, and joins or ends without a click", function()
    local B = F.server().env.BMX
    local loops = { grind = true, grind_ledge = true, skid = true, skid_dirt = true }
    local bytes, files = 0, 0
    for _, key in ipairs({ "grind", "grind_ledge", "skid", "skid_dirt", "land_soft", "land_hard",
            "land_soft_dirt", "land_hard_dirt", "land_wood", "land_metal", "land_skate", "board_pop",
            "board_push", "hop", "crash", "crash_moto", "crash_board", "crash_skates",
            "engine_start", "engine_stop", "engine2t_start", "engine2t_stop" }) do
        local S = B.Sounds[key]
        T.ok(S and S.path:find("^bmx/"), key .. " is the addon's own")
        for v = 1, S.variants or 1 do
            local path = S.variants and string.format(S.path, v) or S.path
            local w = wav(path)
            bytes, files = bytes + w.size, files + 1
            T.eq(w.channels, 1, path .. " is mono (a stereo file is not heard from a place)")
            T.ok(w.rate == 22050 or w.rate == 44100, path .. ": a rate Source plays: " .. w.rate)
            T.eq(w.loop or false, loops[key] or false, path .. ": a cue only on a loop")
            local s, peak, sum, step = w.samples, 0, 0, 0
            for i = 1, #s do
                peak = math.max(peak, math.abs(s[i]))
                sum = sum + s[i]
                if i > 1 then step = math.max(step, math.abs(s[i] - s[i - 1])) end
            end
            T.between(peak, 16000, 31500, path .. ": loud enough and not clipped")
            T.between(sum / #s, -60, 60, path .. ": no offset")
            if loops[key] then
                T.ok(math.abs(s[1] - s[#s]) <= step, path .. ": the seam is no bigger than the steps inside it")
            else
                T.ok(math.abs(s[1]) < 160 and math.abs(s[#s]) < 160, path .. ": from silence and back to it")
            end
        end
    end
    T.ok(files >= 45, "the whole kit: " .. files)
    T.ok(bytes < 2 * 1024 * 1024, "under 2 MB of it: " .. bytes)
end)

--------------------------------------------------------------------------
-- Which one
--------------------------------------------------------------------------

T.test("contact sounds: soft ground, steel and concrete are told apart, and a park piece by its shape", function()
    local sv = F.server()
    local E = sv.env
    local B = E.BMX
    for name, want in pairs({ MAT_DIRT = true, MAT_GRASS = true, MAT_SAND = true, MAT_SNOW = true,
            MAT_CONCRETE = false, MAT_METAL = false, MAT_WOOD = false }) do
        T.eq(B.SoftGround(E[name]), want, name)
    end
    T.eq(B.SkidSoundKey(GRASS), "skid_dirt", "a skid on grass ploughs")
    T.eq(B.SkidSoundKey(CONCRETE), "skid", "on concrete it squeals")
    T.eq(B.GrindSoundKey(METAL), "grind", "a steel rail")
    T.eq(B.GrindSoundKey(CONCRETE), "grind_ledge", "a kerb")
    T.eq(B.GrindSoundKey(nil), "grind", "nothing found: a rail is what is easy to miss")
    -- Real pieces, whatever material the engine says their cube has.
    local function piece(shape)
        local p = E.ents.Create("bmx_park_piece")
        p.ParkShape = shape
        p:Spawn()
        return p
    end
    T.eq(B.SoftGround(CONCRETE, piece("dirtjump")), true, "a dirt jump is dirt")
    T.eq(B.SoftGround(DIRT, piece("quarterpipe")), false, "a quarter pipe is not")
    for shape, want in pairs({ ledge = "grind_ledge", hubba = "grind_ledge", flatrail = "grind",
            quarterpipe = "grind", downrail = "grind" }) do
        T.eq(B.GrindSoundKey(CONCRETE, piece(shape)), want, "grinding a " .. shape)
    end
    -- Every shape there is, by the lines it says you can grind: a new one cannot be missed.
    local seen = 0
    for _, shape in ipairs(B.Park.Order) do
        local want
        for _, g in ipairs(B.Park.Build(shape, "2,1").grind or {}) do
            local key = (g.kind == "rail" or g.kind == "coping") and "grind" or g.kind == "ledge" and "grind_ledge" or nil
            T.ok(not (key and want) or key == want, shape .. " has both steel and stone to grind: one sound will not do")
            want = want or key
        end
        if want then
            seen = seen + 1
            T.eq(B.GrindSoundKey(CONCRETE, piece(shape)), want, "grinding a " .. shape)
        end
    end
    T.ok(seen >= 9, "the park has shapes to grind: " .. seen)
end)

T.test("contact sounds: what a crash sounds like is what crashed", function()
    local B = F.server().env.BMX
    for id, want in pairs({ stock = "crash", city = "crash", scooter = "crash", ebike = "crash",
            dirtbike = "crash_moto", emoto = "crash_moto", moped = "crash_moto",
            skateboard = "crash_board", skates = "crash_skates" }) do
        T.ok(B.Bikes[id] or B.Vehicles[id], id .. " exists")
        T.eq(B.CrashSoundKey(B.Vehicles[id] or B.Bikes[id]), want, id)
    end
end)

-- A ride dropped from `height` onto the ground, ridden: the one-shots it made.
local function dropped(class, groundMat, height)
    local sv = F.server()
    sv.world.groundMat = groundMat
    local bike = F.bike(sv, class)
    sv:run(0.5)
    F.scripted(sv, bike)
    sv:run(1.2)
    F.place(bike, bike:GetPos() + sv.env.Vector(0, 0, height), sv.env.Angle(0, 0, 0))
    sv.sounds = {}
    local n = #sv.sounds
    sv:run(1.5)
    T.eq(#sv.errors, 0, "no errors: " .. table.concat(sv.errors, " | "))
    local out = {}
    for i = n + 1, #sv.sounds do
        local name = sv.sounds[i].name
        if name:find("^bmx/land") then out[#out + 1] = name:match("^bmx/(.-)%d%.wav$") end
    end
    return out
end

T.test("contact sounds: a landing is heard once, soft or hard, on what the wheels are standing on", function()
    local soft = dropped("bmx_base", CONCRETE, 40)
    T.eq(#soft, 1, "one landing sound")
    T.eq(soft[1], "land_soft", "a small drop on concrete")
    T.eq(dropped("bmx_base", CONCRETE, 140)[1], "land_hard", "a big one")
    T.eq(dropped("bmx_base", DIRT, 40)[1], "land_soft_dirt", "a small drop on dirt")
    T.eq(dropped("bmx_base", GRASS, 140)[1], "land_hard_dirt", "a big one on grass")
    T.eq(dropped("bmx_skateboard", DIRT, 40)[1], "land_wood", "a deck is a deck on any ground")
end)

-- The fall is measured into the ground: the same drop, met by a slope that falls away
-- with it, is not a hard landing.
T.test("contact sounds: a landing on a ramp ridden into is quieter than the same fall on the flat", function()
    local sv = F.server()
    local E = sv.env
    local bike = F.bike(sv)
    sv:run(0.2)
    local function landed(n)
        sv.sounds = {}
        bike.st.airVel, bike.st.groundNormal = E.Vector(400, 0, -400), n
        local f, r = F.wheels(bike)
        bike:OnLanded({}, f, r)
        for _, s in ipairs(sv.sounds) do if s.name:find("^bmx/land") then return s end end
    end
    local flat, ramp = landed(E.Vector(0, 0, 1)), landed(E.Vector(1, 0, 1):GetNormalized())
    T.ok(flat and flat.name:find("land_hard"), "square onto the flat: hard")
    T.ok(ramp and ramp.name:find("land_soft"), "down the slope: soft, but heard")
end)

--------------------------------------------------------------------------
-- The client's loops
--------------------------------------------------------------------------

local function client(class)
    local _, world = F.server()
    local cl = F.client(world)
    local cb = cl:clientEntity(class or "bmx_base")
    cb:SetPos(cl.env.Vector(0, 0, world.groundZ + 9))
    cb:SetGrounded(true)
    return cl, cb, world
end

-- Is this sound's loop playing, and audibly?
local function plays(cl, key)
    local path = cl.env.BMX.Sounds[key].path
    for _, p in ipairs(cl.patches) do
        if p.path == path and p.playing and p.vol > 0 then return true end
    end
    return false
end

T.test("contact sounds: a skid is chosen by the ground under the wheel, and follows it", function()
    local cl, cb, world = client()
    cb:SetSpeedUPS(200)
    cb:SetSkidding(true)
    cl:run(0.2)
    T.ok(plays(cl, "skid") and not plays(cl, "skid_dirt"), "on concrete")
    world.groundMat = GRASS
    cl:run(0.6)
    T.ok(plays(cl, "skid_dirt") and not plays(cl, "skid"), "off the edge onto the grass")
    cb:SetSkidding(false)
    cl:run(0.3)
    T.ok(not plays(cl, "skid_dirt") and not plays(cl, "skid"), "and both stop with the skid")
end)

T.test("contact sounds: a parked bike starts no loop, and one out of sight stops its own", function()
    local cl, cb = client()
    cb:SetSpeedUPS(0)
    cl:run(0.5)
    for _, p in ipairs(cl.patches) do T.ok(not p.playing or p.vol == 0, "parked: " .. p.path) end
    cb:SetSpeedUPS(250)
    cb:SetSkidding(true)
    cb:SetGrind(2)
    cl:run(0.3)
    T.ok(plays(cl, "roll") and plays(cl, "skid") and plays(cl, "grind_ledge"), "ridden: they play")
    function cb:IsDormant() return true end
    cl:run(0.1)
    for _, p in ipairs(cl.patches) do T.ok(not p.playing, "dormant: " .. p.path) end
    function cb:IsDormant() return false end
    cl:run(0.1)
    T.ok(plays(cl, "roll"), "and in sight again it rolls")
end)

T.test("contact sounds: a grind rings on steel and crunches on concrete, asked when it starts", function()
    local cl, cb, world = client()
    local E = cl.env
    local traces, real = 0, E.util.TraceHull
    E.util.TraceHull = function(t) traces = traces + 1 return real(t) end
    local peg = cb:LocalToWorld(E.BMX.GrindContacts(cb, 2)[1])
    local function on(mat, ent)
        cb:SetGrind(0)
        cl:run(0.1)
        world.solids = { { peg - E.Vector(100, 1, 30), peg + E.Vector(100, 1, 0), mat = mat, ent = ent } }
        cb:SetGrind(2)
        traces = 0
        cl:run(1)
        return plays(cl, "grind"), plays(cl, "grind_ledge")
    end
    local steel, stone = on(METAL)
    T.ok(steel and not stone, "a steel edge")
    T.eq(traces, 1, "one trace for the whole grind")
    steel, stone = on(CONCRETE)
    T.ok(stone and not steel, "a concrete one: the same grind code")
    local rail = cl:clientEntity("bmx_park_piece")
    rail:SetShape("flatrail")
    steel, stone = on(CONCRETE, rail)
    T.ok(steel and not stone, "a park rail is steel, whatever its cube is made of")
    -- Nothing there: steel, and it does not go on asking for ever.
    cb:SetGrind(0)
    cl:run(0.1)
    world.solids = {}
    cb:SetPos(E.Vector(0, 0, world.groundZ + 200))
    cb:SetGrind(2)
    traces = 0
    cl:run(2)
    T.ok(plays(cl, "grind"), "a miss is a rail")
    T.between(traces, 2, 5, "asked again a few times, then settled")
    E.util.TraceHull = real
end)

T.test("contact sounds: an engine is heard starting and stopping, once each, and not by a passer-by", function()
    local cl, cb = client("bmx_dirtbike")
    local rider = cl.makeEntity("player")
    local function count(name)
        local n = 0
        for _, s in ipairs(cl.sounds) do if s.name == "bmx/" .. name .. ".wav" then n = n + 1 end end
        return n
    end
    cb:SetRpm(0)
    cl:run(0.2)
    T.eq(count("engine_stop") + count("engine_start"), 0, "a parked one is a parked one")
    cb:SetDriver(rider)
    cb:SetRpm(1800)
    cl:run(0.2)
    T.eq(count("engine_start"), 1, "somebody gets on: the kick starter")
    T.ok(not plays(cl, "engine"), "the idle waits for it to catch")
    cl:run(1)
    T.ok(plays(cl, "engine"), "then it runs")
    cb:SetDriver(nil)
    cb:SetRpm(0)
    cl:run(0.5)
    T.eq(count("engine_stop"), 1, "off again: it runs down")
    T.ok(not plays(cl, "engine"), "and the note stops")
    T.eq(count("engine_start"), 1, "each once")

    -- The moped: not when it is sat on, but when the pedals have started it.
    local m = cl:clientEntity("bmx_moped")
    m:SetDriver(rider)
    m:SetRpm(0)
    cl:run(0.3)
    T.eq(count("engine2t_start"), 0, "pedalled, not started yet")
    m:SetRpm(1500)
    cl:run(0.8)
    T.eq(count("engine2t_start"), 1, "it catches")
    m:SetDriver(nil)
    m:SetRpm(0)
    cl:run(0.7)
    T.eq(count("engine2t_stop"), 1, "and runs down")

    -- First seen already running: no start. Muted: none either.
    local d = cl:clientEntity("bmx_dirtbike")
    d:SetDriver(rider)
    d:SetRpm(4000)
    cl:run(0.2)
    T.eq(count("engine_start"), 1, "one that comes into view running was not just started")
    T.ok(plays(cl, "engine"), "its note plays at once")
    cl.env.GetConVar("bmx_vol_ride"):SetString("0")
    d:SetDriver(nil)
    d:SetRpm(0)
    cl:run(0.7)
    T.eq(count("engine_stop"), 1, "bmx_vol_ride 0: not heard stopping")
    cl.env.GetConVar("bmx_vol_ride"):SetString("1")
end)

-- On and straight off: the kick starter does not go on without the rider.
T.test("contact sounds: a start is cut off when the rider gets off during it", function()
    local cl, cb = client("bmx_dirtbike")
    local rider, stopped = cl.makeEntity("player"), {}
    cb.StopSound = function(_, path) stopped[#stopped + 1] = path end
    cb:SetRpm(0)
    cl:run(0.2)
    cb:SetDriver(rider)
    cl:run(0.2)
    T.eq(#stopped, 0, "left to play")
    cb:SetDriver(nil)
    cl:run(0.2)
    T.eq(table.concat(stopped, " "), "bmx/engine_start.wav", "cut off")
end)

T.test("contact sounds: warming covers every new loop, the first ride's first", function()
    local cl = client()
    local B = cl.env.BMX
    local first = {}
    for _, k in ipairs(B.WarmFirst) do first[k] = true T.ok(B.Sounds[k], k .. " is a sound") end
    for _, k in ipairs({ "skid", "skid_dirt", "grind", "grind_ledge" }) do T.ok(first[k], k .. " is warmed early") end
end)
