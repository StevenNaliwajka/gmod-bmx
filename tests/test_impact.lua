--[[--------------------------------------------------------------------------
    Riding into something that stays put: a post, a goal, a kerb's face.

    A rider: "when I drive into a post/goal or bump with the bike the bike
    freaks out and does some weird physics thing and flings sometimes or clips
    through the floor". Measured on a real server (a 12-unit pole at 300 u/s):
    VPhysics stops the hull at its front wheel box, low and ahead of the mass
    centre, and the bike came out of that substep spinning over its bars at
    770 deg/s and lifting at 110 u/s; the front strut caught the nose at seven
    times its static load and the bike went up, round 40 degrees and back down
    5 units into the floor.

    The offline plant has no hull to collide, so the hit is written in the way
    VPhysics hands it over: the substep's motion replaced by the post-hit one,
    and the collision noted through ENT:NoteImpact, exactly as PhysicsCollide
    calls it. Crash.impactSoak (sv_physics.lua, 2c) is what is held here.
----------------------------------------------------------------------------]]

local F = require("lib.fixture")

-- A ridden bike at speed, and the hit: what VPhysics left it with on the
-- substep it met a post head-on, as measured.
local function hitPost(soak)
    local sv = F.server()
    local E = sv.env
    local bike = F.bike(sv)
    F.scripted(sv, bike)
    bike:Cfg().Crash.impactSoak = soak
    sv:run(0.5)
    F.accelerateTo(sv, bike, 280, 6)
    F.input(bike, { throttle = 0.5 })
    sv:run(0.2)
    local phys = bike:GetPhysicsObject()
    local z0 = phys:LocalToWorld(phys:GetMassCenter()).z
    phys:SetVelocity(E.Vector(65, 0, 110))
    phys:SetAngleVelocity(E.Vector(0, 770, -90))
    bike:NoteImpact({ Speed = 295, HitNormal = E.Vector(1, 0, 0), HitEntity = E.game.GetWorld() },
        bike:Cfg().Crash)
    return sv, E, bike, phys, z0
end

local function outcome(sv, bike, phys, z0)
    local rise, spin = 0, 0
    sv:run(1.5, function()
        rise = math.max(rise, phys:LocalToWorld(phys:GetMassCenter()).z - z0)
        spin = math.max(spin, phys:GetAngleVelocity():Length())
    end)
    return rise, spin
end

T.test("impact: a post hit head-on stops the bike without flinging it", function()
    local sv, E, bike, phys, z0 = hitPost(true)
    T.ok(bike.bmxImpact ~= nil, "the hit was noted for the next substep")
    -- The very next tick: the soak has run.
    sv:run(sv.world.dt)
    T.ok(bike.bmxImpact == nil, "and soaked")
    T.between(phys:GetVelocity().z, -1e9, 60, "upward speed after the hit, u/s (was 110)")
    T.between(phys:GetAngleVelocity():Length(), 0, 250, "spin after the hit, deg/s (was 770)")
    local rise = outcome(sv, bike, phys, z0)
    T.between(rise, -1e9, 6, "mass centre rise after the hit, units")
    T.between(math.deg(math.abs(bike.st.roll)), 0, 15, "roll after, deg")
    T.between(math.deg(math.abs(bike.st.pitch)), 0, 15, "pitch after, deg")
    T.ok(F.wheels(bike) ~= nil and bike:GetDriver() ~= nil, "rider still aboard")
end)

-- A crossbar at the bars, in the game: contact on several ticks running, and the pop of each
-- one added to the last (up at 72 to 85 u/s, one ride in twenty).
T.test("impact: a hit that goes on for several ticks pops the bike up once, not once a tick", function()
    local function rideInto(run)
        local sv, E, bike, phys = hitPost(true)
        bike:Cfg().Crash.impactRun = run or bike:Cfg().Crash.impactRun
        local top, up = -1e9, 0
        for _ = 1, 4 do
            sv:run(sv.world.dt)
            local v = phys:GetVelocity()
            top = math.max(top, v.z)
            -- pressed on the bar still: VPhysics throws it up again
            phys:SetVelocity(E.Vector(v.x, v.y, v.z + 60))
            bike:NoteImpact({ Speed = 200, HitNormal = E.Vector(1, 0, 0), HitEntity = E.game.GetWorld() },
                bike:Cfg().Crash)
        end
        sv:run(sv.world.dt)
        return math.max(top, phys:GetVelocity().z), sv, E, bike, phys
    end
    local one, sv, E, bike, phys = rideInto()
    T.between(one, -1e9, 60, "five hits in a row: fastest up, u/s")
    T.between((rideInto(0)), 85, 1e9, "each with a pop of its own, as it was (the test can see the bug)")
    -- The next one, after a moment, is a new impact and has its pop.
    sv:run(0.6)
    local z = math.max(phys:GetVelocity().z, 0)
    phys:SetVelocity(E.Vector(100, 0, z + 60))
    bike:NoteImpact({ Speed = 200, HitNormal = E.Vector(1, 0, 0), HitEntity = E.game.GetWorld() }, bike:Cfg().Crash)
    sv:run(sv.world.dt)
    T.between(bike.st.impactRose, 15, 25.1, "a later impact: up by its own pop, u/s")
end)

T.test("impact: without the soak the same hit throws the bike up (the test can see the bug)", function()
    local sv, E, bike, phys, z0 = hitPost(false)
    local rise = outcome(sv, bike, phys, z0)
    T.between(rise, 6, 1e9, "mass centre rise with impactSoak off, units")
end)

T.test("impact: the soak leaves the hit's stop alone and takes off the bounce back", function()
    local sv = F.server()
    local E = sv.env
    local bike = F.bike(sv)
    F.scripted(sv, bike)
    sv:run(0.5)
    F.accelerateTo(sv, bike, 250, 6)
    local phys = bike:GetPhysicsObject()
    -- Bounced straight back off a wall at 120 u/s.
    phys:SetVelocity(E.Vector(-120, 0, 0))
    bike:NoteImpact({ Speed = 250, HitNormal = E.Vector(1, 0, 0), HitEntity = E.game.GetWorld() },
        bike:Cfg().Crash)
    sv:run(sv.world.dt)
    T.between(phys:GetVelocity().x, -bike:Cfg().Crash.impactBounce - 5, 5,
        "speed coming back off the wall, u/s (was -120)")
end)

T.test("impact: only side hits on things that stay put, with a rider, are soaked", function()
    local sv = F.server()
    local E = sv.env
    local bike = F.bike(sv)
    local CR = bike:Cfg().Crash
    local world = E.game.GetWorld()
    -- No rider: nothing.
    bike:NoteImpact({ Speed = 300, HitNormal = E.Vector(1, 0, 0), HitEntity = world }, CR)
    T.ok(bike.bmxImpact == nil, "a riderless bike is left to VPhysics")
    F.scripted(sv, bike)
    sv:run(0.3)
    -- The floor (a landing) is not an impact.
    bike:NoteImpact({ Speed = 300, HitNormal = E.Vector(0, 0, -1), HitEntity = world }, CR)
    T.ok(bike.bmxImpact == nil, "a hit from below is a landing, not an impact")
    -- Too slow to matter.
    bike:NoteImpact({ Speed = 10, HitNormal = E.Vector(1, 0, 0), HitEntity = world }, CR)
    T.ok(bike.bmxImpact == nil, "a nudge is left alone")
    -- Something moving into the bike (a car, a thrown prop) still pushes it.
    local prop = E.ents.Create("prop_physics")
    prop:Spawn()
    bike:NoteImpact({ Speed = 300, HitNormal = E.Vector(1, 0, 0), HitEntity = prop,
        TheirOldVelocity = E.Vector(-400, 0, 0) }, CR)
    T.ok(bike.bmxImpact == nil, "a moving thing hitting the bike is not soaked")
    -- A post: soaked.
    bike:NoteImpact({ Speed = 300, HitNormal = E.Vector(0.8, 0.6, 0.1), HitEntity = world }, CR)
    T.ok(bike.bmxImpact ~= nil, "a post from the side is soaked")
    T.near(bike.bmxImpact.normal.z, 0, 1e-9, "along the ground")
end)

--------------------------------------------------------------------------
-- THE LANDING AFTER THE BUMP. Off an 8-unit bump at 300 u/s (real server)
-- the bike came down 32 degrees nose-first on the front wheel with too little
-- air for the air assist to level it, and the landing's pitch assist
-- (Crash.recoverPitchKp/Kd) -- sized as if the front axle were a hinge, on a
-- strut that had not taken the load yet -- turned the free body 7 times too
-- hard: past level onto the rear wheel at 900 deg/s, back at 1000, 1240,
-- over. Here the touchdown is set up as it was, recovery window open.
--------------------------------------------------------------------------
T.test("impact: a nose-first touchdown off a bump levels without see-sawing", function()
    for _, deg in ipairs({ 20, 32, 40 }) do
        local sv = F.server()
        local E = sv.env
        local bike = F.bike(sv)
        F.scripted(sv, bike)
        sv:run(0.5)
        F.input(bike, { throttle = 0.5 })
        local C = bike:Cfg()
        local phys = bike:GetPhysicsObject()
        -- Pitched nose-down about the front axle, the front tyre just on the ground.
        local half, r = C.Wheel.wheelbase * 0.5, C.Wheel.radius
        local a = math.rad(deg)
        local axleZ = sv.world.groundZ + r
        local origin = E.Vector(-half * math.cos(a) + half, 0, axleZ + half * math.sin(a))
        phys:SetAngles(E.Angle(deg, 0, 0))
        phys:SetPos(origin)
        phys:SetVelocity(E.Vector(200, 0, -50))
        phys:SetAngleVelocity(E.Vector(0, 0, 0))
        bike.st.recoverUntil = E.CurTime() + C.Crash.recoverTime
        bike.st.landedAt = E.CurTime()
        local peakRate, past = 0, 0
        sv:run(1.2, function()
            peakRate = math.max(peakRate, math.abs(phys:GetAngleVelocity().y))
            past = math.max(past, math.deg(bike.st.pitch or 0))     -- nose UP past level
        end)
        local label = string.format("%d deg nose-down on the front wheel", deg)
        T.between(past, -1e9, 12, label .. ": furthest nose-up past level after, deg")
        T.between(peakRate, 0, 400, label .. ": fastest pitch, deg/s (was 900+)")
        T.between(math.deg(math.abs(bike.st.pitch)), 0, 8, label .. ": pitch at the end, deg")
        T.ok(bike:GetDriver() ~= nil, label .. ": rider still aboard")
    end
end)

--------------------------------------------------------------------------
-- A WHEEL THAT COMES BACK DOWN PAST ITS TRAVEL. Cresting an 18-unit hump
-- nose-down (real server) the rear wheel was off the ground for a few ticks
-- and came back with the slope already 4 units past its full travel: the
-- bump stop answered at the 309,600 ceiling and threw the bike over its bars.
-- A fresh contact while riding (not landing) is held to full travel; the
-- rest is the wheel box's to meet.
--------------------------------------------------------------------------
T.test("impact: a wheel finding the ground past its travel does not fire the bump stop", function()
    local sv = F.server()
    local E = sv.env
    local bike = F.bike(sv)
    F.scripted(sv, bike)
    sv:run(0.5)
    local C = bike:Cfg()
    local phys = bike:GetPhysicsObject()
    -- Sunk 4 units past full travel, both wheels coming to it fresh.
    local z = sv.world.groundZ + F.restHeight(sv) - (C.Wheel.restLength - bike.wheels[1].compression) - 4
    F.place(bike, E.Vector(0, 0, z), E.Angle(0, 0, 0))
    phys:SetVelocity(E.Vector(150, 0, 0))
    phys:SetAngleVelocity(E.Vector(0, 0, 0))
    for _, w in ipairs(bike.wheels) do w.lastComp = nil end
    bike.st.recoverUntil, bike.st.airMode = 0, false
    sv:run(sv.world.dt)
    local ceiling = C.Wheel.spring * C.Wheel.restLength * 2
    for i, w in ipairs(bike.wheels) do
        T.between(w.load, 0, ceiling, (i == 1 and "front" or "rear") .. " strut on its first contact (bump stop: 240,000+)")
    end
    local up = 0
    sv:run(0.3, function() up = math.max(up, phys:GetVelocity().z) end)
    T.between(up, -1e9, 150, "thrown up by it, u/s")
end)

--------------------------------------------------------------------------
-- A HARD STOP AND A RAMP'S FOOT (a 36-unit park quarter pipe at 190 u/s,
-- real server: the rider was thrown on 12 rides in 20). Scrapes on the way
-- up had the nose turning up at 250 deg/s when the front wheel met the
-- vertical top and stopped; kept, that spin looped the bike over backwards.
-- And at the foot the wheel box's corner took 183 u/s down to 60, so it
-- stalled there instead of rolling up.
--------------------------------------------------------------------------
T.test("impact: a hard stop takes the pitch the bike was already turning at", function()
    local sv = F.server()
    local E = sv.env
    local bike = F.bike(sv)
    F.scripted(sv, bike)
    sv:run(0.5)
    F.accelerateTo(sv, bike, 150, 6)
    local phys = bike:GetPhysicsObject()
    -- Already pitching nose-up at 250 deg/s, then stopped dead by the face.
    phys:SetAngleVelocity(E.Vector(0, -250, 30))
    sv:run(sv.world.dt)
    phys:SetVelocity(E.Vector(-10, 0, 40))
    bike:NoteImpact({ Speed = 120, HitNormal = E.Vector(1, 0, 0), HitEntity = E.game.GetWorld() },
        bike:Cfg().Crash)
    sv:run(sv.world.dt)
    local w = phys:GetAngleVelocity()
    T.between(math.abs(w.y), 0, 60, "pitch spin after a hard stop, deg/s (was 250)")
    T.between(math.abs(w.x), 0, 60, "roll spin after it, deg/s")
end)

T.test("impact: a wheel meeting the foot of a slope keeps its speed along it", function()
    local sv = F.server()
    local E = sv.env
    local bike = F.bike(sv)
    F.scripted(sv, bike)
    sv:run(0.5)
    F.accelerateTo(sv, bike, 180, 6)
    local phys = bike:GetPhysicsObject()
    local before = phys:GetVelocity()
    -- What VPhysics left after the box's corner met a 22-degree face.
    phys:SetVelocity(E.Vector(60, 0, 83))
    local a = math.rad(22)
    local n = E.Vector(math.sin(a), 0, -math.cos(a))           -- as HitNormal reports it
    local body = E.BMX.CollisionBoxes(bike:Cfg())[1]
    bike:NoteImpact({ Speed = 43, HitNormal = n, HitEntity = E.game.GetWorld(),
        HitPos = bike:LocalToWorld(E.Vector(29.6, 0, body[1].z - 4)) }, bike:Cfg().Crash)
    T.ok(bike.bmxImpact and bike.bmxImpact.ramp, "noted as a slope it rides onto")
    sv:run(sv.world.dt)
    T.between(phys:GetVelocity():Length(), before:Length() * math.cos(a) - 25, before:Length() + 5,
        "speed after meeting the slope, u/s (VPhysics left 102)")
end)

--------------------------------------------------------------------------
-- NOT OVER THE BARS BY ACCIDENT (Crash.noseGuardStart). Cresting an 18-unit
-- hump shorter on top than the bike, at 150 u/s, the bike pivoted on its
-- front wheel on to 74 degrees and over, one ride in ten: no rider asked for
-- it. A stoppie the rider does ask for is left alone.
--------------------------------------------------------------------------
local function onTheFront(sv, bike, E, deg, inp)
    local C = bike:Cfg()
    local half, r = C.Wheel.wheelbase * 0.5, C.Wheel.radius
    local a = math.rad(deg)
    local phys = bike:GetPhysicsObject()
    -- pivoted nose-down about the front axle, front tyre on the ground
    phys:SetAngles(E.Angle(deg, 0, 0))
    phys:SetPos(E.Vector(half - half * math.cos(a), 0, sv.world.groundZ + r + half * math.sin(a)))
    phys:SetVelocity(E.Vector(80, 0, 0))
    phys:SetAngleVelocity(E.Vector(0, 120, 0))           -- still going over, nose-down
    F.input(bike, inp)
    local worst = 0
    sv:run(1.0, function() worst = math.max(worst, -math.deg(bike.st.pitch or 0)) end)
    return worst
end

T.test("impact: on its front wheel with no stoppie asked for, the bike does not go over the bars", function()
    local sv = F.server()
    local E = sv.env
    local bike = F.bike(sv)
    F.scripted(sv, bike)
    sv:run(0.5)
    local worst = onTheFront(sv, bike, E, 40, { throttle = 0.5 })
    T.between(worst, 0, 55, "furthest nose-down, deg (over the bars: 75+)")
    T.between(-math.deg(bike.st.pitch), -10, 30, "nose-down a second later, deg")
end)

T.test("impact: the guard leaves a stoppie the rider asks for alone", function()
    local sv = F.server()
    local E = sv.env
    local bike = F.bike(sv)
    F.scripted(sv, bike)
    sv:run(0.5)
    local guard = bike:Cfg().Crash.noseGuardStart
    bike:Cfg().Crash.noseGuardStart = nil
    local off = onTheFront(sv, bike, E, 40, { pitch = -1, brakeFront = 1 })
    local sv2 = F.server()
    local bike2 = F.bike(sv2)
    F.scripted(sv2, bike2)
    sv2:run(0.5)
    bike2:Cfg().Crash.noseGuardStart = guard
    local on = onTheFront(sv2, bike2, sv2.env, 40, { pitch = -1, brakeFront = 1 })
    T.near(on, off, 1, "a stoppie's deepest nose-down, deg, with and without the guard")
end)

-- ...and the same mirrored: stalled on top of a 12-unit, 45-degree hump the
-- rear jammed against its face and the bike stood up to 85 degrees and went
-- over backwards (1 ride in 150). A wheelie the rider asks for is left alone.
local function onTheRear(sv, bike, E, deg, inp)
    local C = bike:Cfg()
    local half, r = C.Wheel.wheelbase * 0.5, C.Wheel.radius
    local a = math.rad(deg)
    local phys = bike:GetPhysicsObject()
    -- pivoted nose-up about the rear axle, rear tyre on the ground
    phys:SetAngles(E.Angle(-deg, 0, 0))
    phys:SetPos(E.Vector(-half + half * math.cos(a), 0, sv.world.groundZ + r + half * math.sin(a)))
    phys:SetVelocity(E.Vector(20, 0, 0))
    phys:SetAngleVelocity(E.Vector(0, -120, 0))          -- still going over, nose-up
    F.input(bike, inp)
    local worst = 0
    sv:run(1.0, function() worst = math.max(worst, math.deg(bike.st.pitch or 0)) end)
    return worst
end

T.test("impact: on its rear wheel with no wheelie asked for, the bike does not go over backwards", function()
    local sv = F.server()
    local E = sv.env
    local bike = F.bike(sv)
    F.scripted(sv, bike)
    sv:run(0.5)
    local worst = onTheRear(sv, bike, E, 50, { throttle = 0.5 })
    T.between(worst, 0, 70, "furthest nose-up, deg (over backwards: 85+)")
    T.between(math.deg(bike.st.pitch), -10, 40, "nose-up a second later, deg")
end)

T.test("impact: the rear guard leaves a wheelie the rider asks for alone", function()
    local function deepest(guard)
        local sv = F.server()
        local bike = F.bike(sv)
        F.scripted(sv, bike)
        sv:run(0.5)
        bike:Cfg().Crash.tailGuardStart = guard
        return onTheRear(sv, bike, sv.env, 30, { pitch = 1, throttle = 1 })
    end
    local on = deepest(math.rad(35))
    local off = deepest(nil)
    T.near(on, off, 1, "a wheelie's highest nose-up, deg, with and without the guard")
end)
