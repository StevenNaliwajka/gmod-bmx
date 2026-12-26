--[[--------------------------------------------------------------------------
    The trail bike: a hardtail, the mountain bike that is not a downhill one.

    It is numbers over the bike's own code, so what is checked is what it is sold on --
    it climbs and hops better than any of the downhill bikes, at the cost of what it can
    land -- and the one thing in the drawing that is new with it: a fork that slides on a
    frame with no swingarm (cl_init.lua DrawDetailed). The model itself is in
    tests/test_geo_city_mtb.lua, its lock in test_lock.lua, its lettering in
    test_livery.lua, its grips and pedals in test_contacts.lua.
----------------------------------------------------------------------------]]

local F = require("lib.fixture")
local MF = require("lib.meshfake")

local DH = { "dh", "twinlink", "fourbar", "highpivot" }

local function ridden(id, opts, gear)
    local sv, world = F.server(opts)
    local B = sv.env.BMX
    local cfg = B.ConfigFor(B.Bikes[id])
    local e = F.bike(sv, B.ClassFor(id), sv.env.Vector(0, 0, sv.world.groundZ + B.RestHeight(cfg)))
    F.scripted(sv, e)
    sv:run(0.5)
    if gear then B.SetGear(e, gear) end
    return sv, e, world
end

T.test("trail: it registers clean, as a bike, with its own class, row, gears and hub", function()
    local sv = F.server()
    local B = sv.env.BMX
    local d = B.Bikes.trail
    T.ok(d, "registered")
    T.eq(#sv.errors, 0, "nothing rejected: " .. table.concat(sv.errors, " | "))
    T.eq(d.family, "bike", "a bike")
    T.eq(d.look, "trail", "with a model of its own")
    T.eq(sv.lists.SpawnableEntities.bmx_trail.Subcategory, "Bikes", "in the spawn menu under Bikes")
    T.ok(sv.dupe.bmx_trail, "the duplicator knows it")
    T.eq(d.input, "road", "reads the map that has the shift keys")
    T.ok(d.description:lower():find("mountain bike", 1, true), "and says it is a mountain bike, which is what people ask for")
    -- the road bike's gears, moved down one
    local r, road = d.gears.ratios, B.Bikes.road.gears.ratios
    T.eq(#r, #road, "eight gears")
    for i = 2, #r do T.eq(r[i], road[i - 1], "gear " .. i .. " is the road bike's " .. (i - 1)) end
    T.ok(r[1] < road[1], "and a lower one under them")
    T.between(B.FreewheelPoints(d), 37, 53, "its hub is quicker than a BMX's and not a downhill one's")
end)

T.test("trail: its numbers sit where its note says, and its suspension holds it up", function()
    local sv, e = ridden("trail")
    local B = sv.env.BMX
    local function cfg(id) return B.ConfigFor(B.Bikes[id]) end
    local t, st = cfg("trail"), cfg("stock")
    T.near(t.Wheel.radius - t.Wheel.restLength, st.Wheel.radius - st.Wheel.restLength, 1e-9, "the wheel boxes' floor is the BMX's")
    local sag = t.Chassis.mass * 600 * 0.5 / t.Wheel.spring
    T.ok(sag < t.Wheel.stepMax and sag < t.Wheel.restLength * 0.4, "the sag " .. sag .. " is under the step limit, with travel left")
    T.ok(t.Wheel.stepMax <= t.Wheel.radius * 0.5, "no step taller than half the wheel")
    for _, id in ipairs(DH) do
        local c = cfg(id)
        T.ok(t.Chassis.mass < c.Chassis.mass, "lighter than the " .. id)
        T.ok(t.Wheel.rollingResistance < c.Wheel.rollingResistance, "rolls easier than the " .. id)
        T.ok(t.Wheel.restLength < c.Wheel.restLength, "less travel than the " .. id)
        T.ok(t.Crash.maxImpactSpeed < c.Crash.maxImpactSpeed and t.Crash.soakSpeed < c.Crash.soakSpeed, "and lands less than the " .. id)
    end
    for i, w in ipairs(e.wheels) do
        T.ok(w.compression > 1.5 and w.compression < t.Wheel.restLength * 0.5, "wheel " .. i .. " is sprung: " .. w.compression)
    end
end)

T.test("trail: up a hill it leaves every downhill bike behind", function()
    -- the best of its gears for the hill, as a rider finds with the wheel
    local function climbed(id, gears)
        local best = 0
        for _, g in ipairs(gears or { false }) do
            local sv, e = ridden(id, { groundSlope = 10 }, g or nil)
            local z = e:GetPos().z
            F.input(e, { throttle = 1 })
            sv:run(8)
            T.ok(sv.env.IsValid(e:GetDriver()), id .. ": still aboard")
            best = math.max(best, e:GetPos().z - z)
        end
        return best
    end
    local trail = climbed("trail", { 4, 5 })
    for _, id in ipairs(DH) do
        local h = climbed(id)
        T.ok(trail > h * 1.05, string.format("8 s up a 10 degree hill: trail %.0f u, %s %.0f u", trail, id, h))
    end
end)

T.test("trail: it hops higher than the road bike and the downhill bikes, not as high as the BMX", function()
    local top = {}
    for _, id in ipairs({ "stock", "road", "trail", "dh", "twinlink", "fourbar", "highpivot" }) do
        local sv, e = ridden(id)
        F.accelerateTo(sv, e, 160)
        F.input(e, { throttle = 0.5 })
        local z = e:GetPos().z
        e.hopHeld, e.hopCharge = true, 0
        sv:run(e:Cfg().Hop.chargeTime + 0.05)
        e.hopRelease = true
        top[id] = 0
        sv:run(1.6, function() top[id] = math.max(top[id], e:GetPos().z - z) return false end)
        T.ok(e.st.grounded and sv.env.IsValid(e:GetDriver()), id .. " landed, still aboard")
    end
    T.ok(top.trail < top.stock, string.format("trail %.1f < BMX %.1f", top.trail, top.stock))
    for _, id in ipairs({ "road", "dh", "twinlink", "fourbar", "highpivot" }) do
        T.ok(top.trail > top[id], string.format("trail %.1f > %s %.1f", top.trail, id, top[id]))
    end
end)

T.test("trail: a higher gear tops out higher, with the legs in their range in each", function()
    local prev = 0
    for _, gear in ipairs({ 1, 4, 8 }) do
        local sv, e = ridden("trail", nil, gear)
        F.input(e, { throttle = 1 })
        local peak, rpm = 0, 0
        sv:run(20, function()
            if e.st.speed > peak then peak, rpm = e.st.speed, e.st.cadence * 60 / (2 * math.pi) end
            return false
        end)
        T.ok(peak > prev, string.format("gear %d: %.0f over %.0f", gear, peak, prev))
        T.between(rpm, 55, 125, "cadence at the top of gear " .. gear)
        prev = peak
    end
end)

-- THE HARDTAIL AS DRAWN. The wheels are put where a simulation could have them, one end at
-- a time, and the drawn parts measured: the rear wheel is on the frame's dropouts and on the
-- simulated axle, always; the front wheel on its own, while the fork reaches; and the frame
-- does not nod for what the fork can take.
T.test("trail (client): the frame sits on its rear axle, and the fork alone takes up the front wheel's travel", function()
    local sv, world = F.server()
    local cl = F.client(world)
    MF.enable(cl)
    local E, B = cl.env, cl.env.BMX
    local C = B.ConfigFor(B.Bikes.trail)
    local rest = B.RestHeight(C)
    local cb = cl:clientEntity("bmx_trail")
    cb:SetPos(E.Vector(0, 0, sv.world.groundZ + rest))
    cb:SetGrounded(true)
    cl.eyePos = cb:GetPos() + E.Vector(0, -90, 30)
    T.ok(MF.ready(cl, cb), "the model builds")
    local lay = B.BikeModelFor(cb).layout
    local gz = sv.world.groundZ
    local V = E.Vector
    local function at(group, p) return MF.group(cl, group):Apply(p) end
    -- pitched nose up / down on the ground: the front wheel is lower / higher against the
    -- frame than the rear. (The drawing traces each wheel to the ground itself.)
    local function drawn(pitch)
        cb:SetAngles(E.Angle(pitch, 0, 0))
        MF.draw(cl, cb)
        local rearW, frontW = at("wheelR", V(0, 0, 0)), at("wheelF", V(0, 0, 0))
        local drop = at("frame", lay.rear)
        local a, b = at("frame", lay.headB), at("frame", lay.headT)
        local slide = (at("forkLower", lay.front) - at("fork", lay.front)):Length()
        local down = (at("forkLower", lay.front) - at("fork", lay.front)):Dot(b - a) < 0
        return { rear = rearW, front = frontW, drop = drop, slide = down and -slide or slide,
                 pitch = math.deg(math.asin(((b - a):GetNormalized()):Dot(E.Vector(1, 0, 0)))) }
    end
    local flat = drawn(0)
    T.near(flat.slide, 0, 0.05, "level, both ends as loaded as each other: the fork is where it was built")
    for _, pitch in ipairs({ -4, -2, 2, 4 }) do
        local d = drawn(pitch)
        T.ok((d.rear - d.drop):Length() < 0.02, pitch .. " deg: the rear wheel is in the dropouts: " .. (d.rear - d.drop):Length())
        T.near(d.rear.z - gz, C.Wheel.radius, 0.35, pitch .. " deg: the rear tyre is on the ground")
        T.near(d.front.z - gz, C.Wheel.radius, 0.6, pitch .. " deg: and the front one")
        T.ok(d.slide <= lay.forkSlide + 0.01 and d.slide >= -lay.forkSlide * 0.25 - 0.01, pitch .. " deg: the fork is within its travel: " .. d.slide)
    end
    local nose = drawn(3)                               -- nose down: the front is loaded
    T.between(nose.slide, 1.0, lay.forkSlide, "nose down, the fork is compressed")
    T.eq(#cl.errors, 0, table.concat(cl.errors, " | "))
end)
