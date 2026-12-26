--[[--------------------------------------------------------------------------
    The riding effects: tyre marks, dust, landing puffs and crash debris
    (sh_effects.lua, cl_effects.lua), and the two things the server says about them.

    tools/bike/export_effects.lua and effects_sheet.py draw what they look like; here they are measured.
----------------------------------------------------------------------------]]

local F = require("lib.fixture")
local gmod = require("lib.gmod")

local DIRT, CONCRETE, GRASS, SAND, SNOW = 68, 67, 85, 78, 74

--------------------------------------------------------------------------
-- A client watching vehicles ride
--------------------------------------------------------------------------
local function client()
    local _, world = F.server()
    local cl = F.client(world)
    cl.eyePos = cl.env.Vector(0, 0, 100)
    cl:run(4)                       -- joined: the materials are made
    cl.particles, cl.emitters = {}, {}
    return cl, world
end

local function vehicle(cl, id, x, y)
    local B, E = cl.env.BMX, cl.env
    local ent = cl:clientEntity(B.ClassFor(id or "stock"))
    local C = ent:Cfg()
    ent.restZ = cl.world.groundZ + C.Wheel.radius - 1
    ent:SetPos(E.Vector(x or 0, y or 0, ent.restZ))
    ent:SetGrounded(true)
    return ent
end

-- Every vehicle's wheel `mask` sliding (0: rolling).
local function skid(ent, mask)
    ent:SetSkidding(mask > 0)
    ent:SetSkidWheels(mask)
end

-- What drawing a vehicle does that matters here: its wheels are looked for (axlePos), at a
-- hundredth of the price of drawing the rest. That every kind's own drawing does it is a
-- test of its own, below.
local function wheelsDrawn(cl, ent)
    local B, E = cl.env.BMX, cl.env
    local C = ent:Cfg()
    for i, w in ipairs(B.WheelDefs(ent:Bike(), C)) do
        B.DrawKit.axlePos(ent, w.pos + E.Vector(0, 0, C.Wheel.restLength), w.radius, i)
    end
end

-- One frame: everything moves, is drawn, and the hooks run.
local function frame(cl, moves, dt)
    local E, world = cl.env, cl.world
    dt = dt or 1 / 60
    world.time = world.time + dt
    for ent, m in pairs(moves) do
        local yaw = ent:GetAngles().y + (m.turn or 0) * dt
        ent:SetAngles(E.Angle(0, yaw, 0))
        ent:SetPos(ent:GetPos() + ent:GetForward() * (m.speed * dt))
        ent:SetSpeedUPS(m.speed)
        ent._vel = ent:GetForward() * m.speed
        if not m.unseen then wheelsDrawn(cl, ent) end
    end
    E.hook.Run("Think")
end

local function ride(cl, moves, seconds, dt)
    dt = dt or 1 / 60
    for _ = 1, math.floor(seconds / dt + 0.5) do frame(cl, moves, dt) end
    T.eq(#cl.errors, 0, "no errors: " .. table.concat(cl.errors, " | "))
end

-- What is drawn this frame: a list of quads, four { pos, alpha } each.
local function drawn(cl)
    local E = cl.env
    local quads, v, begun, ended = {}, {}, nil, 0
    E.mesh = {
        Begin = function(kind, n) T.eq(kind, E.MATERIAL_QUADS, "quads") begun = n end,
        Position = function(p) v.pos = E.Vector(p.x, p.y, p.z) end,
        Color = function(r, g, b, a) v.r, v.g, v.b, v.a = r, g, b, a end,
        AdvanceVertex = function()
            local q = quads[#quads]
            if not q or #q == 4 then q = {} quads[#quads + 1] = q end
            q[#q + 1] = v
            v = {}
        end,
        End = function() ended = ended + 1 end,
    }
    E.hook.Run("PostDrawOpaqueRenderables", false, true, false)      -- the world, on a map without a 3D skybox
    T.eq(#cl.errors, 0, "no errors: " .. table.concat(cl.errors, " | "))
    if begun then
        T.eq(#quads, begun, "as many quads as the mesh was begun for")
        T.eq(ended, 1, "and it was ended")
    end
    return quads
end

local function ends(q)
    return (q[1].pos + q[4].pos) * 0.5, (q[2].pos + q[3].pos) * 0.5
end

--------------------------------------------------------------------------
-- Marks
--------------------------------------------------------------------------

T.test("effects: a sliding tyre leaves a mark its own width under its own wheel, and a rolling one none", function()
    local cl = client()
    local ent = vehicle(cl)
    skid(ent, 0)
    ride(cl, { [ent] = { speed = 200 } }, 1)
    T.eq(#drawn(cl), 0, "rolling: nothing")
    local from = ent:GetPos().x
    skid(ent, 2)                       -- the rear
    ride(cl, { [ent] = { speed = 200 } }, 1)
    local to = ent:GetPos().x
    skid(ent, 0)
    ride(cl, { [ent] = { speed = 200 } }, 0.5)
    local q = drawn(cl)
    T.between(#q, 2, 8, "200 units straight on is a few long quads, not sixty")
    local half = ent:Cfg().Wheel.wheelbase * 0.5
    local lo, hi, len = 1e9, -1e9, 0
    for _, one in ipairs(q) do
        local a, b = ends(one)
        lo, hi, len = math.min(lo, a.x, b.x), math.max(hi, a.x, b.x), len + (b - a):Length()
        T.between((one[1].pos - one[4].pos):Length(), 2.29, 2.31, "a 20 x 2.3 tyre (start)")
        T.between((one[2].pos - one[3].pos):Length(), 2.29, 2.31, "a 20 x 2.3 tyre (end)")
        T.near(a.y, 0, 0.05, "on the wheel's own line")
        for _, p in ipairs(one) do T.between(p.pos.z - cl.world.groundZ, 0.05, 0.3, "just off the floor") end
        T.ok(one[1].r < 40 and one[1].a > 120, "dark")
    end
    T.between(lo, from - half - 1, from - half + 8, "starts where the rear wheel began to slide")
    T.between(hi, to - half - 8, to - half + 18, "and ends where it stopped")
    T.near(len, hi - lo, 0.5, "with no gap and no overlap")
end)

T.test("effects: every vehicle's own drawing says what each of its wheels stands on", function()
    local cl, world = client()
    world.groundMat = GRASS
    local B, n = cl.env.BMX, 0
    for id, def in pairs(B.Vehicles) do
        if not def.worn and not def.debugOnly then
            local ent = vehicle(cl, id)
            local wheels = B.WheelDefs(def, ent:Cfg())
            ent:Draw()
            T.eq(#cl.errors, 0, id .. ": no errors")
            local c = ent.wheelContacts or {}
            T.eq(#c, #wheels, id .. ": as many as it has wheels")
            for i, w in ipairs(wheels) do
                T.ok(c[i] and c[i].hit and c[i].mat == GRASS, id .. ": wheel " .. i .. " on the grass")
                T.near(c[i].pos.x, w.pos.x, 1.5, id .. ": wheel " .. i .. " is where that wheel is")
                T.near(c[i].pos.z, world.groundZ, 0.2, id .. ": at the ground")
            end
            ent:Remove()
            n = n + 1
        end
    end
    T.ok(n > 15, "vehicles drawn: " .. n)
end)

T.test("effects: both wheels sliding is two marks, and a wheel in the air leaves none", function()
    local cl = client()
    local ent = vehicle(cl)
    skid(ent, 3)
    ride(cl, { [ent] = { speed = 200 } }, 0.15)
    T.eq(#drawn(cl), 2, "front and rear")
    ent:SetPos(ent:GetPos() + cl.env.Vector(0, 0, 60))
    ent:SetGrounded(false)
    ride(cl, { [ent] = { speed = 200 } }, 1)
    T.eq(#drawn(cl), 2, "and no more of either in the air")
    ent:SetPos(ent:GetPos() - cl.env.Vector(0, 0, 60))
    ent:SetGrounded(true)
    ride(cl, { [ent] = { speed = 200 } }, 0.15)
    T.eq(#drawn(cl), 4, "back down: new ones")
    for _, q in ipairs(drawn(cl)) do
        local a, b = ends(q)
        T.ok((b - a):Length() < 60, "never one across the jump")
    end
end)

T.test("effects: a curved skid has no gaps in it", function()
    local cl = client()
    local ent = vehicle(cl)
    skid(ent, 2)
    ride(cl, { [ent] = { speed = 220, turn = 120 } }, 1.2)
    local q = drawn(cl)
    T.between(#q, 12, 40, "bent often enough to look round: " .. #q)
    local joined = 0
    for i = 2, #q do
        if (q[i - 1][2].pos - q[i][1].pos):Length() < 1e-6 and (q[i - 1][3].pos - q[i][4].pos):Length() < 1e-6 then
            joined = joined + 1
        end
    end
    T.eq(joined, #q - 1, "each quad starts on the two corners the last one ended on")
end)

T.test("effects: marks fade, are gone after their life, and there are never more than the cap", function()
    local cl = client()
    local FX = cl.env.BMX.Effects
    local moves = {}
    for i = 1, 8 do
        local ent = vehicle(cl, "stock", 0, i * 40)
        skid(ent, 3)
        moves[ent] = { speed = 260, turn = i % 2 == 0 and 260 or -260 }
    end
    -- The corners are made when the file loads: a skid makes none.
    ride(cl, moves, 0.5)
    local made, real, info = 0, cl.env.Vector, debug.getinfo
    cl.env.Vector = function(...)
        if info(2, "S").source:find("cl_effects", 1, true) then made = made + 1 end
        return real(...)
    end
    ride(cl, moves, 3)
    local q = drawn(cl)
    cl.env.Vector = real
    T.eq(made, 0, "not one Vector made by the effects in 180 frames of eight bikes skidding")
    T.ok(#q > FX.MAX_MARKS * 0.9 and #q <= FX.MAX_MARKS, "the ring is full and no fuller: " .. #q)
    for ent in pairs(moves) do skid(ent, 0) moves[ent] = { speed = 0 } end
    local function strongest()
        local a = 0
        for _, one in ipairs(drawn(cl)) do a = math.max(a, one[1].a, one[2].a) end
        return a
    end
    ride(cl, moves, 1, 0.1)
    local early = strongest()
    ride(cl, moves, 8, 0.1)
    local late = strongest()
    T.ok(late < early * 0.7 and late > 0, "fading: " .. early .. " then " .. late)
    ride(cl, moves, 5, 0.1)
    T.eq(#drawn(cl), 0, "and gone")
end)

T.test("effects: nothing for a vehicle out of sight, not drawn, or too far; a teleport is not a mark", function()
    local cl = client()
    local E = cl.env
    local ent = vehicle(cl)
    skid(ent, 2)
    function ent:IsDormant() return true end
    ride(cl, { [ent] = { speed = 200 } }, 0.5)
    T.eq(#drawn(cl), 0, "dormant")
    function ent:IsDormant() return false end
    ent.wheelContacts = nil
    ride(cl, { [ent] = { speed = 200, unseen = true } }, 0.5)
    T.eq(#drawn(cl), 0, "nobody drew it, so nobody knows where its wheels are")
    cl.eyePos = ent:GetPos() + E.Vector(2000, 0, 0)
    ride(cl, { [ent] = { speed = 200 } }, 0.5)
    cl.eyePos = ent:GetPos()
    T.eq(#drawn(cl), 0, "2000 units off")
    ride(cl, { [ent] = { speed = 200 } }, 0.3)
    ent:SetPos(ent:GetPos() + E.Vector(0, 900, 0))
    ride(cl, { [ent] = { speed = 200 } }, 0.3)
    local q = drawn(cl)
    T.ok(#q >= 2, "a mark each side of it")
    for _, one in ipairs(q) do
        local a, b = ends(one)
        T.ok((b - a):Length() < 60, "none across")
    end
    cl.eyePos = ent:GetPos() + E.Vector(3000, 0, 0)
    T.eq(#drawn(cl), 0, "laid, and not drawn from too far")
    cl.eyePos, cl.eyeVector = ent:GetPos() + E.Vector(400, 0, 0), E.Vector(1, 0, 0)
    T.eq(#drawn(cl), 0, "nor when it is all behind the view")
end)

T.test("effects: a mark on a prop goes with the prop, and none is left on a moving one", function()
    local cl, world = client()
    local E = cl.env
    local ent = vehicle(cl)
    local prop = cl.makeEntity("prop_physics")
    world.solids = { { E.Vector(-500, -50, -60), E.Vector(2000, 50, world.groundZ + 0.5), mat = CONCRETE, ent = prop } }
    skid(ent, 2)
    ride(cl, { [ent] = { speed = 200 } }, 0.5)
    T.ok(#drawn(cl) > 0, "a still one is a floor like any other")
    -- (asked where it is once, however many marks are on it)
    local asked, getPos = 0, prop.GetPos
    prop.GetPos = function(self) asked = asked + 1 return getPos(self) end
    world.time = world.time + 0.01
    local n = 0
    for _, m in ipairs(cl.env.BMX.Effects.Marks) do if m.on == prop then n = n + 1 end end
    T.ok(n > 1, "more than one mark on it: " .. n)
    asked = 0
    cl.env.BMX.Effects.DrawMarks()
    T.eq(asked, 1, "one look at the prop a frame")
    prop.GetPos = getPos
    prop:SetPos(E.Vector(0, 0, 40))
    T.eq(#drawn(cl), 0, "moved: its marks are not left hanging")
    prop._vel = E.Vector(100, 0, 0)
    ride(cl, { [ent] = { speed = 200 } }, 0.5)
    T.eq(#drawn(cl), 0, "and none on it while it moves")
end)

-- How wide the rubber is on a built model's wheel: across its axle (y).
local function rubber(G, M, group)
    local lo, hi = 1e9, -1e9
    for _, b in ipairs(M.groups[group]) do
        if b.mat == "rubber" or b.mat == "gum" or group == "wheel" then
            for o = 0, #b.f - G.VS, G.VS do lo, hi = math.min(lo, b.f[o + 2]), math.max(hi, b.f[o + 2]) end
        end
    end
    return hi - lo
end

T.test("effects: the width of the mark is the width of the tyre the model is built with", function()
    local cl = F.client(select(2, F.server()))
    local B = cl.env.BMX
    local G, FX = B.BikeGeo, B.Effects
    local sizes = dofile(gmod.ROOT .. "/tools/bike/sizes.lua")
    local real = G.WheelDims
    local n = 0
    for id, def in pairs(B.Vehicles) do
        local look = def.look
        -- (nobody leaves a mark in skates, which have no entity)
        if look and look ~= "skates" and (look ~= "bmx" or id == "stock") then
            -- Every tyre is sized by WheelDims, front first; the build is cut short at the
            -- second. A penny-farthing's solid tyres and a board's wheels are lathes of
            -- their own, and are measured.
            local seen = {}
            G.WheelDims = function(...)
                local R = real(...)
                seen[#seen + 1] = R.tyreW
                if #seen == 2 then error("enough") end
                return R
            end
            local S = sizes[look] or { wheelbase = 39, radius = 10 }
            local ok, M = pcall(G.Build, { kind = look, wheelbase = S.wheelbase, radius = S.radius,
                rearRadius = S.rearRadius, seat = S.seat, restLength = S.restLength, extra = S.extra, k = S.wheelbase / 39 })
            G.WheelDims = real
            if #seen == 0 then
                T.ok(ok, id .. " builds: " .. tostring(M))
                seen = M.groups.wheel and { rubber(G, M, "wheel") } or { rubber(G, M, "wheelF"), rubber(G, M, "wheelR") }
            end
            local rear = look == "penny" and S.rearRadius or S.radius
            T.near(FX.TyreWidth(def, S.radius, true), seen[1], 0.06, id .. ": front")
            T.near(FX.TyreWidth(def, rear, false), seen[2] or seen[1], 0.06, id .. ": rear")
            n = n + 1
        end
    end
    T.ok(n > 15, "looked at: " .. n)
end)

--------------------------------------------------------------------------
-- Dust
--------------------------------------------------------------------------

T.test("effects: dust behind a wheel on loose ground in the ground's colour, none on concrete or at a walk", function()
    local cl, world = client()
    local ent = vehicle(cl)
    skid(ent, 0)
    ride(cl, { [ent] = { speed = 300 } }, 1)
    T.eq(#cl.particles, 0, "concrete")
    local colours = {}
    for _, mat in ipairs({ DIRT, GRASS, SAND, SNOW }) do
        world.groundMat = mat
        cl.particles = {}
        ride(cl, { [ent] = { speed = 300 } }, 1)
        T.between(#cl.particles, 4, 20, "at 300 on " .. string.char(mat))
        local p = cl.particles[#cl.particles]
        T.ok(p.Lighting, "lit by the map, or it glows at night")
        T.between(p.pos.z - world.groundZ, 0, 4, "from the ground")
        T.ok(p.pos.x < ent:GetPos().x + 30, "from under the wheels")
        colours[p.color.r .. " " .. p.color.g .. " " .. p.color.b] = true
    end
    local n = 0
    for _ in pairs(colours) do n = n + 1 end
    T.eq(n, 4, "four grounds, four colours")
    cl.particles, cl.eyePos = {}, ent:GetPos()
    ride(cl, { [ent] = { speed = 80 } }, 1)
    T.eq(#cl.particles, 0, "at a walk")
    skid(ent, 2)
    ride(cl, { [ent] = { speed = 80 } }, 1)
    T.ok(#cl.particles > 4, "but a slide digs at any speed")
end)

T.test("effects: a dirt jump is dirt by its shape, whatever its cube is made of", function()
    local cl, world = client()
    local E, FX = cl.env, cl.env.BMX.Effects
    local jump, box = cl:clientEntity("bmx_park_piece"), cl:clientEntity("bmx_park_piece")
    jump:SetShape("dirtjump")
    box:SetShape("funbox")
    T.eq(FX.GroundKind(CONCRETE, jump), FX.DIRT, "dirt jump")
    T.eq(FX.GroundKind(SAND, jump), FX.DIRT, "and never sand")
    T.eq(FX.GroundKind(DIRT, box), FX.HARD, "a box is hard")
    local ent = vehicle(cl)
    world.solids = { { E.Vector(-500, -50, -60), E.Vector(2000, 50, world.groundZ + 0.5), mat = CONCRETE, ent = jump } }
    ride(cl, { [ent] = { speed = 300 } }, 1)
    T.ok(#cl.particles > 4, "it dusts")
end)

T.test("effects: sixteen bikes sliding in the dirt never have more than the cap in the air", function()
    local cl, world = client()
    local FX = cl.env.BMX.Effects
    world.groundMat = DIRT
    local moves = {}
    for i = 1, 16 do
        local ent = vehicle(cl, "stock", 0, i * 30)
        skid(ent, 2)
        moves[ent] = { speed = 300 }
    end
    local worst = 0
    for _ = 1, 60 do
        ride(cl, moves, 0.05)
        cl.env.BMX.Effects.Burst(FX.CRASH, cl.env.Vector(500, 0, 0), FX.DIRT, 1)
        local n = 0
        for _, p in ipairs(cl.particles) do if p.at + p.DieTime > world.time then n = n + 1 end end
        worst = math.max(worst, n)
    end
    T.ok(worst > FX.MAX_PARTICLES * 0.8 and worst <= FX.MAX_PARTICLES, "most alive at once: " .. worst)
    local open = 0
    for _, em in ipairs(cl.emitters) do if not em.finished then open = open + 1 end end
    T.between(open, 1, 16, "one emitter a bike, the bursts' let go at once")
end)

T.test("effects: an emitter is let go when the dust stops, the bike leaves, or it goes out of sight", function()
    local cl, world = client()
    world.groundMat = DIRT
    local function open()
        local n = 0
        for _, em in ipairs(cl.emitters) do if not em.finished then n = n + 1 end end
        return n
    end
    local ent = vehicle(cl)
    ride(cl, { [ent] = { speed = 300 } }, 1)
    T.eq(open(), 1, "riding")
    ride(cl, { [ent] = { speed = 0 } }, 3)
    T.eq(open(), 0, "stopped for a while")
    ride(cl, { [ent] = { speed = 300 } }, 1)
    T.eq(open(), 1, "riding again")
    function ent:IsDormant() return true end
    ride(cl, { [ent] = { speed = 300 } }, 0.1)
    T.eq(open(), 0, "out of sight")
    function ent:IsDormant() return false end
    ride(cl, { [ent] = { speed = 300 } }, 1)
    T.eq(open(), 1, "and back")
    ent:Remove()
    ride(cl, {}, 0.1)
    T.eq(open(), 0, "removed")
end)

--------------------------------------------------------------------------
-- The switch, and what is made before the first frame that needs it
--------------------------------------------------------------------------

T.test("effects: bmx_effects 0 turns off every one of them, the grind's sparks too, and wipes the marks", function()
    local cl, world = client()
    local FX = cl.env.BMX.Effects
    world.groundMat = DIRT
    local ent = vehicle(cl)
    skid(ent, 2)
    ent:SetGrind(2)
    ride(cl, { [ent] = { speed = 300 } }, 0.5)
    T.ok(#drawn(cl) > 0 and #cl.particles > 0, "on: marks, dust and sparks")
    cl.env.GetConVar("bmx_effects"):SetString("0")
    ride(cl, { [ent] = { speed = 300 } }, 0.1)
    cl.particles = {}
    ride(cl, { [ent] = { speed = 300 } }, 0.5)
    FX.Burst(FX.CRASH, ent:GetPos(), FX.DIRT, 1)
    T.eq(#cl.particles, 0, "off: not a particle")
    T.eq(#drawn(cl), 0, "not a mark")
    skid(ent, 0)
    cl.env.GetConVar("bmx_effects"):SetString("1")
    ride(cl, { [ent] = { speed = 300 } }, 0.1)
    T.eq(#drawn(cl), 0, "and the old ones do not come back")
    local row = cl.env.BMX.Settings.Get("bmx_effects")
    T.ok(row and row.scope == "client" and row.kind == "bool", "and it is in the menu")
end)

T.test("effects: the material is made while joining, not in the first frame that skids", function()
    local _, world = F.server()
    local cl = F.client(world)
    local made, real = {}, cl.env.CreateMaterial
    cl.env.CreateMaterial = function(name, ...) made[#made + 1] = name return real(name, ...) end
    local function count()
        local n = 0
        for _, name in ipairs(made) do if name == "bmx_tyre_mark" then n = n + 1 end end
        return n
    end
    cl:run(4)
    T.eq(count(), 1, "made a few seconds after joining")
    cl.eyePos = cl.env.Vector(0, 0, 100)
    local ent = vehicle(cl)
    skid(ent, 2)
    ride(cl, { [ent] = { speed = 200 } }, 0.3)
    T.ok(#drawn(cl) > 0, "drawn")
    T.eq(count(), 1, "and never again")
end)

--------------------------------------------------------------------------
-- The server's side
--------------------------------------------------------------------------

local function sent(sv)
    local out = {}
    for _, m in ipairs(sv.world.wire) do
        if m.name == "bmx_effect" then
            local i = m.items
            out[#out + 1] = { what = i[1].value, ground = i[2].value, strength = i[3].value / 15, pos = i[4].value,
                              pvs = m.pvs, unreliable = m.unreliable }
        end
    end
    return out
end

local function dropped(class, mat, height)
    local sv = F.server()
    sv.world.groundMat = mat
    local bike = F.bike(sv, class)
    sv:run(0.5)
    F.scripted(sv, bike)
    sv:run(1.2)
    sv.world.wire = {}
    F.place(bike, bike:GetPos() + sv.env.Vector(0, 0, height), sv.env.Angle(0, 0, 0))
    sv:run(1.5)
    T.eq(#sv.errors, 0, "no errors: " .. table.concat(sv.errors, " | "))
    return sent(sv), sv, bike
end

T.test("effects: the server says which wheels are sliding: the rear under a rear brake, none at rest", function()
    local sv = F.server()
    local bike = F.bike(sv)
    sv:run(0.5)
    F.scripted(sv, bike)
    sv:run(1)
    T.eq(bike:GetSkidWheels(), 0, "standing")
    T.ok(F.accelerateTo(sv, bike, 200), "up to speed")
    F.input(bike, { brakeRear = 1 })
    local rear, front = 0, 0
    -- (at speed the brake drags the wheel round; it lets go of the ground as the bike slows)
    for _ = 1, 200 do
        if bike.st.speed < 25 then break end
        sv:tick()
        T.eq(bike:GetSkidWheels() > 0, bike:GetSkidding(), "the two always agree")
        if bike:GetSkidWheels() % 2 == 1 then front = front + 1 end
        if math.floor(bike:GetSkidWheels() / 2) % 2 == 1 then rear = rear + 1 end
    end
    T.ok(rear > 10, "the rear slides: " .. rear .. " ticks")
    T.eq(front, 0, "and the front does not")
end)

T.test("effects: a hard landing is sent once, where the wheels came down and on what; a small one is not", function()
    local got, sv, bike = dropped("bmx_base", CONCRETE, 170)
    local FX = sv.env.BMX.Effects
    T.eq(#got, 1, "a big drop onto concrete")
    T.eq(got[1].what, FX.LAND, "a landing")
    T.eq(got[1].ground, FX.HARD, "on hard ground")
    T.ok(got[1].unreliable and got[1].pvs, "unreliable, and only to those in sight")
    T.near(got[1].pos.z, sv.world.groundZ, 2, "at the ground")
    T.between((got[1].pos - bike:GetPos()):Length(), 0, 60, "under the bike")
    T.eq(#dropped("bmx_base", CONCRETE, 60), 0, "a small drop onto concrete raises nothing")
    local soft = dropped("bmx_base", GRASS, 60)
    T.eq(#soft, 1, "but does off the grass")
    T.eq(soft[1].ground, FX.GRASS, "which is grass")
    T.ok(soft[1].strength < got[1].strength, "and smaller")
end)

-- Two wheels to an axle, and a deck that is slowed onto the ground before it touches.
T.test("effects: a four-wheeled board's landing puff is its ground's too, at its wheels", function()
    local got, sv, board = dropped("bmx_skateboard", GRASS, 60)
    local FX = sv.env.BMX.Effects
    T.eq(#got, 1, "a small drop onto grass")
    T.eq(got[1] and got[1].ground, FX.GRASS, "is off the grass")
    T.near(got[1] and got[1].pos.z or 0, sv.world.groundZ, 1, "from the ground")
    T.eq(#dropped("bmx_skateboard", CONCRETE, 60), 0, "none off concrete")
    T.eq(#dropped("bmx_skateboard", CONCRETE, 170), 1, "but from a roof")
end)

T.test("effects: a crash is sent once, with its ground, and scatters dust and sparks, or clods", function()
    local sv = F.server()
    sv.world.groundMat = DIRT
    local bike = F.bike(sv)
    sv:run(0.5)
    F.scripted(sv, bike)
    sv:run(1)
    sv.world.wire = {}
    bike:Crash("test", 0.8)
    sv:run(0.5)
    local got = sent(sv)
    local FX = sv.env.BMX.Effects
    T.eq(#got, 1, "one message")
    T.eq(got[1].what, FX.CRASH, "a crash")
    T.eq(got[1].ground, FX.DIRT, "on dirt")
    T.near(got[1].strength, 0.8, 0.05, "how bad it was")
    T.near(got[1].pos.z, sv.world.groundZ, 1, "on the ground")

    local cl = client()
    local cfx = cl.env.BMX.Effects
    local function burst(ground, what)
        cl.particles, cl.emitters = {}, {}
        cfx.Burst(what or FX.CRASH, cl.env.Vector(50, 0, 0), ground, 0.8)
        local by = {}
        for _, p in ipairs(cl.particles) do
            local k = p.mat:match("spark") or p.mat:match("fleck") or "dust"
            by[k] = (by[k] or 0) + 1
        end
        T.eq(#cl.emitters, 1, "one emitter")
        T.ok(cl.emitters[1].finished, "let go at once")
        return by
    end
    local hard, soft = burst(FX.HARD), burst(FX.DIRT)
    T.ok(hard.spark and hard.dust and not hard.fleck, "concrete: dust and sparks")
    T.ok(soft.fleck and soft.dust and not soft.spark, "dirt: dust and clods")
    T.ok(not burst(FX.HARD, FX.LAND).spark, "a landing: dust alone")
    cl.particles = {}
    cfx.Burst(FX.CRASH, cl.env.Vector(4000, 0, 0), FX.HARD, 1)
    T.eq(#cl.particles, 0, "too far to see: nothing")
end)

T.test("effects: the message reads back as it was written", function()
    local sv, world = F.server()
    local cl = F.client(world)
    cl.eyePos = cl.env.Vector(0, 0, 0)
    local got
    cl.env.BMX.Effects.Burst = function(...) got = { ... } end
    sv.env.BMX.Effects.Send(1, sv.env.Vector(10, 20, 30), 3, 1)
    for _, m in ipairs(world.wire) do if m.name == "bmx_effect" then cl:deliver(m) end end
    T.ok(got, "it arrived")
    T.eq(got[1] .. " " .. got[2].x .. " " .. got[2].y .. " " .. got[2].z .. " " .. got[3] .. " " .. got[4],
        "1 10 20 30 3 1", "whole")
end)

T.test("effects: a skater's bail and hard landing are sent too, and a step off a kerb is not", function()
    local sv = F.server()
    local E, FX = sv.env, sv.env.BMX.Effects
    sv.world.groundMat = SNOW
    local ply = sv:player("Skater", { bot = true })
    ply.BMXScripted = true
    ply:SetPos(E.Vector(0, 0, sv.world.groundZ))
    local w = E.BMX.Worn.Equip(ply, "skates")
    sv.world.wire = {}
    E.BMX.Skates.Bail(ply, w, "fall", 0.6, E.Vector(300, 0, -200))
    local got = sent(sv)
    T.eq(#got, 1, "the bail")
    T.eq(got[1].what .. " " .. got[1].ground, FX.CRASH .. " " .. FX.SNOW, "a crash in the snow")
    sv.world.wire = {}
    FX.At(FX.LAND, ply:GetPos(), ply, 90)
    T.eq(#sent(sv), 0, "a kerb")
    FX.At(FX.LAND, ply:GetPos(), ply, 400)
    T.eq(#sent(sv), 1, "a roof")
end)

-- The engine's second argument is true in every frame of the world on a map without a 3D
-- skybox, so a hook that skips on it draws nothing there: the tyre marks, the replay's
-- stand-ins, the time trial's gates and both warm-ups did (petopia_bmx_fall, 2026-12-25).
T.test("effects: no drawing hook asks the engine's second argument if this is the skybox", function()
    local here = debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$") or "tests"
    local p = assert(io.popen("grep -rnE 'Post?Draw(Opaque|Translucent)Renderables|PreDraw(Opaque|Translucent)Renderables' " .. here .. "/../lua --include='*.lua'"))
    local found = 0
    for line in p:lines() do
        local second = line:match("hook%.Add%(.-function%([%w_]+,%s*([%w_]+)")
        if line:find("hook.Add", 1, true) then found = found + 1 end
        T.ok(second == nil or second == "_", "goes by its second argument: " .. line)
    end
    p:close()
    T.ok(found >= 5, "the hooks were found: " .. found)
end)
