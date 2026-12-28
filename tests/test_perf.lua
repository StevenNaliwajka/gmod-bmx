--[[--------------------------------------------------------------------------
    What a bike COSTS, held to a budget.

    Every trace is engine work, and the physics step runs 66 times a second
    for every bike on the server. These count the traces one substep makes in
    each state a bike is in, and fail when a change makes any state dearer
    than its budget -- the way the grind search once cost 27 a substep for
    every airborne bike, jumping over nothing (now ~4), and a grind 43 (~25).
    The budgets carry headroom; they catch a doubling, not noise.
----------------------------------------------------------------------------]]

local F = require("lib.fixture")

-- A server whose traces are counted.
local function counted(opts)
    local sv = F.server(opts)
    local E = sv.env
    local n = { 0 }
    local tl, th = E.util.TraceLine, E.util.TraceHull
    E.util.TraceLine = function(t) n[1] = n[1] + 1 return tl(t) end
    E.util.TraceHull = function(t) n[1] = n[1] + 1 return th(t) end
    local bike = F.bike(sv)
    F.scripted(sv, bike)
    sv:run(0.5)
    return sv, bike, n
end

-- Traces per tick over `secs`.
local function rate(sv, n, secs)
    n[1] = 0
    local ticks = math.max(1, math.floor(secs / sv.world.dt + 0.5))
    sv:run(secs)
    return n[1] / ticks
end

-- In the air at `height` over the ground below the origin, moving along +x.
local function airborne(sv, bike, height)
    local E = sv.env
    F.place(bike, E.Vector(0, 0, height), E.Angle(0, 0, 0))
    bike:GetPhysicsObject():SetVelocity(E.Vector(250, 0, 0))
    bike.st.grounded = false
end

T.test("perf: parked and riding cost the two wheel traces", function()
    local sv, bike, n = counted()
    T.between(rate(sv, n, 1), 0, 2.5, "parked, rider aboard: traces a tick")
    F.input(bike, { throttle = 1 })
    T.between(rate(sv, n, 1), 0, 2.5, "riding on the flat: traces a tick")
end)

T.test("perf: in the air, the grind search is nearly free unless a rail might be there", function()
    local sv, bike, n = counted()
    airborne(sv, bike, 200)
    -- The wheels (2), the grind pre-check (1) and the landing look-ahead
    -- (3 traces every third substep, sv_air.lua) = ~4.
    T.between(rate(sv, n, 0.2), 0, 4.5, "high in the air: traces a tick")
    airborne(sv, bike, 30)
    T.between(rate(sv, n, 0.2), 0, 8, "just over flat ground: traces a tick")

    local sv2, bike2, n2 = counted({ groundSlope = 30 })
    local E = sv2.env
    F.place(bike2, E.Vector(0, 0, 25), E.Angle(0, 90, 0))
    bike2:GetPhysicsObject():SetVelocity(E.Vector(0, 250, 0))
    bike2.st.grounded = false
    T.between(rate(sv2, n2, 0.2), 0, 8, "just over a 30-degree ramp: traces a tick")
end)

T.test("perf: grinding follows the rail for ~25 traces a substep", function()
    local E0 = F.server().env
    local sv, bike, n = counted({ solids = { { E0.Vector(-3000, -1, 28), E0.Vector(3000, 1, 30) } } })
    local E = sv.env
    local crank = E.BMX.GrindCrankPoint(bike:Cfg())
    F.place(bike, E.Vector(-2000, 0, 34 - crank.z), E.Angle(0, 0, 0))
    bike:GetPhysicsObject():SetVelocity(E.Vector(300, 0, -20))
    bike.st.grounded = false
    sv:run(0.3)
    T.ok(bike.st.grind, "grinding")
    T.between(rate(sv, n, 1), 0, 30, "grinding: traces a tick")
    T.ok(bike.st.grind, "still grinding after the measured second")
end)

--------------------------------------------------------------------------
-- What a vehicle costs the SERVER in Lua, by riding state. The GPU gate times it, but a
-- slow box fails that too (the evening run of 2026-12-22 had the idle server twice as dear,
-- and three vehicles over their ceilings on the same code that held them all that morning).
-- Instructions do not depend on the box: the same code gives the same count.
--------------------------------------------------------------------------
-- Thousands of Lua instructions a simulated second.
local function cost(sv, secs)
    if rawget(_G, "jit") then jit.off() jit.flush() end      -- (compiled code is not counted)
    local k = 0
    debug.sethook(function() k = k + 1 end, "", 1000)
    sv:run(secs)
    debug.sethook()
    if rawget(_G, "jit") then jit.on() end
    return k / secs
end

T.test("perf: what a second of riding costs the server in Lua, for each kind of vehicle", function()
    -- (measured 2026-12-24 on Lua 5.1, thousands a second; the budget is half as much again)
    local BUDGET = {
        -- id, aboard and still, riding, in the air
        { "stock", 2380, 2605, 2123 },
        { "city", 3705, 3658, 2256 },
        { "mini", 2621, 2659, 2166 },
        { "unicycle", 1053, 1634, 1270 },
        { "dirtbike", 3654, 3711, 2186 },
        { "trail", 3552, 3535, 2203 },
        { "tandem", 3624, 3725, 2110 },
        { "scooter", 2603, 2620, 2160 },
        { "skateboard", 2895, 3271, 2420 },
    }
    for _, row in ipairs(BUDGET) do
        local id, parked, riding, air = row[1], row[2], row[3], row[4]
        local sv = F.server()
        local E = sv.env
        local bike = F.bike(sv, E.BMX.ClassFor(id))
        F.scripted(sv, bike)
        sv:run(0.5)
        F.input(bike, {})
        local p = cost(sv, 1)
        F.input(bike, { throttle = 1 })
        sv:run(1)
        local r = cost(sv, 1)
        F.place(bike, E.Vector(0, 0, 400), E.Angle(0, 0, 0))
        bike:GetPhysicsObject():SetVelocity(E.Vector(250, 0, 0))
        bike.st.grounded = false
        local a = cost(sv, 0.3)
        if os.getenv("BMX_COST") then print(string.format("    { %q, %d, %d, %d },", id, p, r, a)) end
        T.between(p, 1, parked * 1.5, id .. ", rider aboard and still")
        T.between(r, 1, riding * 1.5, id .. ", riding")
        T.between(a, 1, air * 1.5, id .. ", in the air")
        T.eq(#sv.errors, 0, id .. ": no errors: " .. table.concat(sv.errors, " | "))
    end
end)

--------------------------------------------------------------------------
-- The CLIENT: what one bike costs to draw, by distance (cl_init.lua LOD).
--------------------------------------------------------------------------
local function drawAt(dist, lodScale)
    local sv, world = F.server()
    local bike = F.bike(sv)
    sv:run(0.3)
    local cl = F.client(world)
    local E = cl.env
    if lodScale then E.GetConVar("bmx_lod_scale"):SetFloat(lodScale) end
    local cb = cl:clientEntity("bmx_base")
    cb:SetPos(bike:GetPos())
    cb:SetAngles(bike:GetAngles())
    cb:SetGrounded(true)
    cl.eyePos = bike:GetPos() + E.Vector(0, -dist, 20)
    cl.lines, cl.beams, cl.drawnModels, cl.boxes3d = 0, {}, 0, 0
    cl.drawnCS = {}
    local traces = 0
    local tl = E.util.TraceLine
    E.util.TraceLine = function(t) traces = traces + 1 return tl(t) end
    cb:Draw()
    E.util.TraceLine = tl
    local tyres = 0
    for _, d in ipairs(cl.drawnCS) do if d.model:find("tire") then tyres = tyres + 1 end end
    return #cl.drawnCS, traces, tyres, cb, cl
end

T.test("perf: a bike's draw cost falls with distance, and it is still a bike far away", function()
    local near, tNear, tyNear = drawAt(200)
    local mid, tMid, tyMid = drawAt(1500)
    local far, tFar, tyFar, cb = drawAt(4000)
    T.between(near, 45, 70, "near: model draws a frame")
    T.between(mid, 0, near * 0.7, "mid: at most 70% of near (" .. near .. ")")
    T.between(far, 0, near * 0.45, "far: at most 45% of near")
    T.ok(far >= 12, "but far still draws frame, fork, bars and seat: " .. far)
    T.eq(tyNear, 2, "near: both tyres")
    T.eq(tyMid, 2, "mid: both tyres")
    T.eq(tyFar, 2, "far: both tyres")
    T.eq(tFar, 0, "far: no ground traces for the wheels")
    T.ok(tNear >= 2, "near: the wheels are traced to the ground")
    if os.getenv("BMX_TRACE") then
        print(string.format("    draws near %d / mid %d / far %d; traces %d / %d / %d", near, mid, far, tNear, tMid, tFar))
    end
end)

T.test("perf: the rider's hand and foot targets do not depend on the level of detail", function()
    local _, _, _, cbN = drawAt(200)
    local _, _, _, cbF = drawAt(4000)
    local function targets(cb)
        for k, v in pairs(cb) do
            if type(v) == "table" and v.rFoot and v.lFoot and v.rHand then return v end
        end
    end
    local a, b = targets(cbN), targets(cbF)
    T.ok(a and b, "targets recorded at both distances")
    if a and b then
        for _, key in ipairs({ "rFoot", "lFoot", "rHand", "lHand" }) do
            T.ok(a[key] and b[key], key .. " at both")
        end
    end
end)

T.test("perf: bmx_lod_scale 0 is full detail at any distance", function()
    local near = drawAt(200)
    local farFull = drawAt(4000, 0)
    T.eq(farFull, near, "4000 units away with LOD off draws what near does")
end)

-- A VEHICLE AT REST SLEEPS. Every vehicle was woken 20 times a second for good, so a parked
-- one nobody was near ran the whole physics step every tick: eight cost 78 ms of a
-- server's second in a real game (2026-11-08). Now one with nobody aboard, on the ground
-- and still for a second is left asleep, and its step stops; a rider or a knock wakes it.
T.test("perf: a parked vehicle with nobody on it falls asleep and costs nothing, and wakes for a rider or a knock", function()
    local sv = F.server()
    local bike = F.bike(sv)
    local steps = 0
    local step = bike.PhysicsSimulate
    bike.PhysicsSimulate = function(self, ...) steps = steps + 1 return step(self, ...) end
    sv:run(2.5)
    local phys = bike:GetPhysicsObject()
    T.ok(phys:IsAsleep(), "asleep after standing still for a while")
    steps = 0
    sv:run(1)
    T.eq(steps, 0, "physics steps in a second asleep")
    local z = bike:GetPos().z
    T.near(bike:GetPos().z, z, 1e-6, "it stays where it was")
    -- a rider gets on: awake within a Think, and riding
    sv:run(0.3)        -- (well into its slower, asleep Think)
    local ply = F.scripted(sv, bike)
    sv:run(1 / 66)
    T.ok(not phys:IsAsleep(), "awake the tick a rider gets on")
    steps = 0
    F.input(bike, { throttle = 1 })
    sv:run(1)
    T.ok(steps > 50, "the step runs every tick for a rider (" .. steps .. ")")
    T.ok(bike:GetVelocity():Length() > 20, "and the bike rides off")
    -- parked again (braked to a stop, then off: the stand goes down), asleep again;
    -- then a knock wakes it
    F.input(bike, { brakeRear = 1, brakeFront = 1 })
    sv:run(4)
    ply:ExitVehicle()
    F.input(bike, {})
    sv:run(3)
    T.ok(bike.st.onStand, "parked on its stand")
    T.ok(phys:IsAsleep(), "asleep again once parked and still")
    phys:ApplyForceCenter(sv.env.Vector(0, 2000, 0))
    T.ok(not phys:IsAsleep(), "a knock wakes it")
    T.eq(#sv.errors, 0, "no errors")
end)

-- ...and one that TREMBLES where it lies sleeps too. Bikes dropped in a heap can move a
-- little every Think and go nowhere for good (the features bench's rack scene, 2026-12-28).
local function restOf(sv, move)
    local env = sv.env
    local at, ang, asleep, pos0 = 0, env.Angle(0, 0, 0), false, env.Vector(0, 0, 10)
    local ent = { bmxFallen = true, GetDriver = function() return nil end,
        GetPos = function() return pos0 + env.Vector(move(at), 0, 0) end, GetAngles = function() return ang end }
    local phys = { IsAsleep = function() return asleep end }
    local real = env.CurTime
    env.CurTime = function() return at end
    local out = {}
    -- run `secs` of Thinks; the time it was let sleep, or nil
    function out.run(secs)
        local stop = at + secs
        while at < stop - 1e-9 do
            at = at + 0.05
            asleep = env.BMX.AtRest(ent, {}, phys)
            if asleep then return at end
        end
    end
    function out.wake() asleep = false end
    function out.done() env.CurTime = real end
    return out
end

T.test("perf: a vehicle trembling on the spot falls asleep after three seconds, one creeping away does not", function()
    local sv = F.server()
    local n = 0
    local trembling = restOf(sv, function() n = n + 1 return n % 2 == 0 and 0.29 or 0 end)
    local t = trembling.run(10)
    trembling.done()
    T.between(t or 99, 2.9, 3.3, "asleep after, s")
    local creeping = restOf(sv, function(at) return at * 4 end)       -- 0.2 u a Think, 4 u/s
    T.eq(creeping.run(10), nil, "one on its way somewhere stays awake")
    creeping.done()
end)

T.test("perf: a sleeping vehicle something wakes is not put straight back to sleep while it moves", function()
    local sv = F.server()
    local fallAt
    local r = restOf(sv, function(at) return fallAt and 300 * (at - fallAt) ^ 2 or (math.floor(at / 0.05 + 0.5) % 2) * 0.29 end)
    local slept = r.run(10)
    T.ok(slept, "asleep first")
    fallAt = slept                 -- what it lay on is gone: it falls from here
    r.wake()
    T.eq(r.run(1), nil, "awake all the way down")
    r.done()
end)

-- A FALLEN BIKE IS NOT HELD ON ITS STAND. Standing on its nose off its wheels it kept
-- `onStand` from before, and the parked hold turned it on the spot, 16 degrees a tick.
T.test("perf: a fallen bike off its wheels is not turned by the parked hold", function()
    local sv = F.server()
    local bike = F.bike(sv)
    sv:run(1)
    T.ok(bike.st.onStand, "parked first")
    local env, phys = sv.env, bike:GetPhysicsObject()
    -- the heading it is held at (`parkYaw`) is kept while the hold is on it, and only then
    local function noseDown(fallen)
        bike.st.parkYaw = nil
        for _ = 1, 10 do
            phys:SetPos(env.Vector(0, 0, 500)) phys:SetAngles(env.Angle(72, 0, 0))
            phys:SetVelocity(env.Vector(0, 0, 0))
            bike.st.onStand, bike.bmxFallen = true, fallen
            env.BMX.PhysicsStep(bike, phys, 1 / 66)
        end
        return bike.st.parkYaw
    end
    T.ok(noseDown(false), "(the hold, on a bike that has not fallen)")
    T.eq(noseDown(true), nil, "the hold on a fallen one")
end)
