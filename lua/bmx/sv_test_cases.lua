--[[--------------------------------------------------------------------------
    bmx/sv_test_cases.lua

    The cases. Each one is a coroutine that gets a context and asserts on the
    simulation's own state.

    A NOTE ON THE BANDS. Every expectation here is a RANGE, not a value, and the
    ranges are wide. That is deliberate. These are regression tests, not a
    specification: their job is to catch "the drivetrain gearing changed by 3x"
    or "leaning right now steers left", not to freeze numbers that
    docs/TUNING.md explicitly expects a human to change. A band tight enough to
    fail on an honest tuning pass is a band that will be deleted rather than
    fixed.

    Where a case asserts a SIGN or a DIRECTION rather than a magnitude, that
    assertion IS the specification and should be tightened, not loosened.
----------------------------------------------------------------------------]]

local T = BMX.Test

-- Put the bike somewhere, at rest or moving, with nothing carried over.
local function putBike(ctx, pos, ang, vel)
    local phys = ctx.bike:GetPhysicsObject()
    phys:SetAngles(ang)
    phys:SetPos(pos)
    phys:SetVelocity(vel or Vector(0, 0, 0))
    phys:SetAngleVelocity(Vector(0, 0, 0))
end

--------------------------------------------------------------------------
T.Case("forces", { rider = false, timeout = 15,
    desc = "ApplyForceCenter takes an impulse, which every force here assumes" },
function(ctx)
    -- The single assumption the whole simulation rests on. If this fails, every
    -- other number in the suite is wrong by a factor of the tick interval and
    -- nothing else will say so.
    local test = ents.Create("prop_physics")
    test:SetModel("models/hunter/blocks/cube025x025x025.mdl")
    test:SetPos(ctx.ground + Vector(0, 0, 300))
    test:Spawn()

    local phys = test:GetPhysicsObject()
    if not ctx:ok(IsValid(phys), "test prop has a physics object") then return end

    local mass, want = 100, 100
    phys:SetMass(mass)
    phys:EnableGravity(false)
    phys:EnableDrag(false)
    phys:SetDamping(0, 0)
    phys:SetVelocity(vector_origin)
    phys:Wake()
    phys:ApplyForceCenter(Vector(0, 0, 1) * mass * want)

    ctx:wait(0.25)

    local dv = IsValid(phys) and phys:GetVelocity().z or 0
    ctx:log(string.format("tick %.4fs, gravity %.0f u/s^2",
        engine.TickInterval(), physenv.GetGravity():Length()))
    ctx:between(dv, want * 0.85, want * 1.15, "dv from a mass*100 impulse", "u/s")

    if math.abs(dv - want * engine.TickInterval()) < want * 0.05 then
        ctx:log("^ that is FORCE semantics, not impulse. Every ApplyForce* call")
        ctx:log("  in sv_wheel.lua and sv_physics.lua is multiplied by dt and")
        ctx:log("  must NOT be. Fix that before trusting anything below.")
    end

    SafeRemoveEntity(test)
end)

--------------------------------------------------------------------------
T.Case("torque", { rider = false, timeout = 20,
    desc = "commanding an angular acceleration actually produces it" },
function(ctx)
    -- The rotational twin of `forces`, and it exists because the original
    -- version of this addon got it wrong. Every controller here commands an
    -- angular ACCELERATION and converts with T = I*alpha, so if I is wrong then
    -- every torque is wrong by the same factor and the bike rotates that much
    -- too fast. The invented constants were ~2x the real inertia, which is what
    -- made the balance controller flip the bike.
    --
    -- VPhysics reports inertia in kg*m^2 while this addon works in kg*units^2,
    -- so the conversion is 39.37^2. This asserts the whole chain end to end
    -- rather than the conversion in isolation.
    local probe = ents.Create("bmx_base")
    probe:SetPos(ctx.ground + Vector(0, 0, 260))
    probe:SetAngles(Angle(0, 0, 0))
    probe:Spawn()
    probe:Activate()

    -- Neuter the simulation on this one: PhysicsStep bails out without state,
    -- so nothing but our own impulse acts on it.
    probe.st = nil

    local phys = probe:GetPhysicsObject()
    if not ctx:ok(IsValid(phys), "probe has a physics object") then
        SafeRemoveEntity(probe) return
    end

    phys:EnableGravity(false)
    phys:SetDamping(0, 0)
    phys:SetVelocity(vector_origin)
    phys:Wake()

    ctx:log(string.format("inertia (roll,pitch,yaw) = %.0f, %.0f, %.0f kg*u^2",
        BMX.IRoll(probe), BMX.IPitch(probe), BMX.IYaw(probe)))

    -- Command exactly 2 rad/s^2 about the roll axis for one substep-sized
    -- impulse, so the expected result is a clean 2 * dt rad/s.
    local ALPHA, DT = 2.0, 0.0152
    local r0, t0 = probe:GetAngles().r, CurTime()
    BMX.ApplyTorque(phys, probe, probe:GetForward(),
        BMX.TorqueFor(BMX.IRoll(probe), ALPHA / DT), DT)

    ctx:wait(1.5)

    local elapsed = CurTime() - t0
    local swept = math.rad(math.AngleDifference(probe:GetAngles().r, r0))
    local omega = swept / elapsed

    ctx:log(string.format("swept %.1f deg in %.2fs", math.deg(swept), elapsed))
    -- Commanded alpha/DT for DT seconds is an angular impulse of I*ALPHA, so
    -- the body should end up rotating at ALPHA rad/s.
    ctx:between(math.abs(omega), ALPHA * 0.7, ALPHA * 1.4,
        "resulting omega for a commanded 2.0", "rad/s")

    SafeRemoveEntity(probe)
end)

--------------------------------------------------------------------------
T.Case("rest", { timeout = 15,
    desc = "settles on both wheels at the designed ride height" },
function(ctx)
    -- READ THE SUSPENSION WHILE THE BIKE IS STILL UPRIGHT.
    --
    -- With no speed there is no balance authority, by design -- and that gate is
    -- on SPEED (Balance.fadeInLow), not on whether anyone is aboard, so a
    -- stationary RIDDEN bike topples exactly like a riderless one. It does it
    -- quickly, too: the roll time constant is sqrt(I_roll / m*g*h) = 95 ms, so
    -- it is a good way over inside a second.
    --
    -- This case used to read at a flat 0.75s and call that "early". It was, back
    -- when a tyre bug shook the bike hard enough to keep it moving and therefore
    -- upright. With that fixed, the bike honestly topples, and reading
    -- compression and load off one that is already 27 degrees over measures the
    -- geometry of a falling bike rather than the spring: it reported 0.64 of the
    -- bike's weight supported, with both wheels legitimately on the ground and
    -- the suspension behaving perfectly.
    local UPRIGHT = math.rad(5)
    local t0, snap = CurTime(), nil

    ctx:runUntil(2.5, function()
        -- Skip the spawn transient: the bike is dropped one unit and bounces.
        if CurTime() - t0 < 0.35 then return false end
        if math.abs(ctx:st().roll) > UPRIGHT then return true end

        local f, r = ctx:wheels()
        snap = {
            fg = f.onGround, rg = r.onGround,
            fc = f.compression, rc = r.compression,
            load = f.load + r.load,
            h = ctx.bike:GetPos().z - ctx.ground.z,
            at = CurTime() - t0,
        }
        return false
    end)

    if not ctx:ok(snap ~= nil,
        "the bike was upright and settled at some point in the first 2.5s") then
        return
    end
    ctx:log(string.format("read at t=%.2fs, still within %.0f deg of upright",
        snap.at, math.deg(UPRIGHT)))

    ctx:ok(snap.fg, "front wheel found ground")
    ctx:ok(snap.rg, "rear wheel found ground")

    local WC = ctx.cfg.Wheel
    ctx:between(snap.fc, 0.15, WC.restLength, "front compression", "u")
    ctx:between(snap.rc, 0.15, WC.restLength, "rear compression", "u")

    -- Both wheels carrying load, and between them roughly the whole bike.
    local weight = ctx.cfg.Chassis.mass * physenv.GetGravity():Length()
    ctx:between(snap.load / weight, 0.75, 1.35, "supported weight / actual weight")

    -- Ride height: the origin sits on the design axle line, so at rest it sits
    -- one wheel radius up MINUS the static sag. Derived from the config rather
    -- than hardcoded, so retuning the spring does not "break" this test.
    local sag = (weight * 0.5) / WC.spring
    ctx:log(string.format("predicted sag %.2f u -> ride height %.2f u",
        sag, WC.radius - sag))
    ctx:between(snap.h, WC.radius - sag - 2, WC.radius - sag + 2, "ride height", "u")

    -- And then it STAYS UP. This used to assert the opposite -- that a ridden
    -- bike at a standstill topples, "the assist gate is on speed, not on
    -- having a rider" -- and it was the design until the first person to
    -- ride it found a bike they could not stand on. The rider's foot
    -- (C.Stand) now holds it below walking pace.
    local fell = false
    ctx:runUntil(3, function()
        if math.abs(ctx:st().roll) > math.rad(10) then fell = true end
        return false
    end)
    ctx:ok(not fell, "a ridden bike at a standstill stays upright (the rider's foot)")
end)

--------------------------------------------------------------------------
T.Case("parked_on_stand", { rider = false, timeout = 20,
    desc = "a riderless bike stands on its kickstand and stays where it was left" },
function(ctx)
    -- This case used to be riderless_falls, asserting that an unattended bike
    -- tips over. That was the design until someone rode it: a bike that falls
    -- over the moment it is spawned, and cannot be ridden once it has, is not
    -- realism anybody wanted. See C.Stand.
    -- Three and a half seconds to settle, as offline: the nudge that lays a
    -- parked bike onto its stand is gentle on purpose (it must lose to a push).
    ctx:wait(3.5)
    local start = ctx.bike:GetPos()
    ctx:wait(3)

    local st, S = ctx:st(), ctx.bike:Cfg().Stand
    ctx:log(string.format("roll %.1f deg", math.deg(st.roll)))
    ctx:between(math.deg(st.roll), math.deg(S.standLean) - 4, math.deg(S.standLean) + 4,
        "leaning onto the stand", "deg")
    local d = ctx.bike:GetPos() - start
    ctx:between(math.sqrt(d.x * d.x + d.y * d.y), 0, 1.5, "drift in 3 s once settled", "u")
    local f, r = ctx:wheels()
    ctx:ok(f.onGround and r.onGround, "both wheels on the ground")
end)

--------------------------------------------------------------------------
T.Case("fallen_is_picked_up", { rider = false, timeout = 25,
    desc = "a bike knocked flat stays down, and getting on stands it up" },
function(ctx)
    ctx:wait(1)
    -- Through the PHYSICS OBJECT. Entity:SetAngles on a VPhysics entity does
    -- not stick: the first run of this case set 85 degrees, read -1 a quarter
    -- second later, and watched the stand recover a bike it thought it had
    -- knocked flat.
    local phys = ctx.bike:GetPhysicsObject()
    if not ctx:ok(IsValid(phys), "bike has a physics object") then return end
    phys:SetAngles(Angle(0, 0, 85))
    phys:SetPos(ctx.bike:GetPos() + Vector(0, 0, 10), true)
    phys:SetVelocity(vector_origin)
    phys:Wake()
    ctx:wait(2.5)
    ctx:ok(math.abs(ctx:st().roll) > ctx.bike:Cfg().Stand.maxRoll,
        "knocked flat, it stays down")

    local bot = nil
    for _, p in ipairs(player.GetAll()) do
        if p:IsBot() and p:Nick() == "BMXTestBot" then bot = p end
    end
    if not bot then bot = player.CreateNextBot("BMXTestBot") end
    if not ctx:ok(IsValid(bot), "a bot to ride it") then return end
    ctx.bot = bot
    bot.BMXScripted = true
    bot:EnterVehicle(ctx.bike:GetPod())
    ctx:input({})
    ctx:wait(2)

    ctx:log(string.format("roll after mounting %.1f deg", math.deg(ctx:st().roll)))
    ctx:between(math.deg(math.abs(ctx:st().roll)), 0, 8, "upright after getting on", "deg")
    local f, r = ctx:wheels()
    ctx:ok(f.onGround and r.onGround, "on its wheels")
end)

--------------------------------------------------------------------------
T.Case("accelerate", { timeout = 25,
    desc = "pedalling reaches a plausible speed, capped by cadence not drag" },
function(ctx)
    -- RUN UNTIL THE SPEED STOPS RISING, not for a fixed number of seconds. A
    -- fixed wait is really a DISTANCE, and the test ground is finite: nine
    -- seconds at terminal speed is about 2,800 units against roughly 1,300 of
    -- runway on gm_flatgrass. The old version of this case rode off the edge at
    -- eight seconds and then reported the speed of a bike falling down a pit --
    -- 453 u/s, comfortably inside the band, from a bike that was not touching
    -- anything.
    local peak, cadence = 0, 0
    local mark, markSpeed = CurTime(), 0
    local start, ranOut = ctx.bike:GetPos(), false

    local grounded = ctx:runUntil(9, function()
        local st = ctx:st()

        -- ONLY WHILE A WHEEL IS ON THE GROUND. runUntil tolerates half a second
        -- of no contact before it gives up, because a bump unloads both wheels
        -- for a substep or two -- and half a second of free fall is 300 u/s of
        -- vertical velocity, which `speed` (a magnitude, not a ground speed)
        -- happily counts. That grace period was quietly feeding the peak: the
        -- case reported 467 u/s while also, correctly, reporting that the bike
        -- had left the ground.
        if st.grounded and st.speed > peak then peak, cadence = st.speed, st.cadence end

        -- Stop before the edge rather than at it. Terminal speed is an
        -- asymptote and chasing the last few u/s costs a lot of ground, so on a
        -- short runway this case reports the best it could actually reach and
        -- says the run was cut short -- which is a far more useful answer than
        -- the speed of a bike falling into a pit.
        if ctx.runway > 0 and ctx.bike:GetPos():Distance(start) > ctx.runway then
            ranOut = true
            return true
        end

        -- Terminal speed is an asymptote, so stop when the approach to it has
        -- gone flat. MEASURED OVER HALF A SECOND, not per tick: the gain
        -- between two consecutive substeps at 66 Hz is 1/66th of the
        -- acceleration, so comparing it against a threshold written in u/s
        -- declares victory at 33 u/s^2 and walks away with the bike still
        -- pulling hard. That stopped the run at 237 u/s of a 312 u/s terminal,
        -- which is inside the speed band and therefore looked fine -- except
        -- the cadence check, which reads the throttle the rider still has left,
        -- failed at exactly the boundary and gave it away.
        if CurTime() - mark >= 0.5 then
            if st.speed - markSpeed < 1 then return true end
            mark, markSpeed = CurTime(), st.speed
        end
        return false
    end, { throttle = 1 })

    -- Said first, because every number below is meaningless without it.
    ctx:ok(grounded, "the bike stayed on the ground for the whole run")

    local cut = ranOut or ctx.stoppedAtEdge
    if cut then
        ctx:log(string.format(
            "run cut short after %.0f units by the edge of the test ground: the " ..
            "speed below is a FLOOR, not the terminal speed",
            ctx.bike:GetPos():Distance(start)))
    end

    -- ~350 u/s is the design target: 120 rpm crank * 2.78 gear * 10u radius.
    -- The band is deliberately generous; it catches a gearing or torque error
    -- of the kind that changes the answer by a factor, not by 10%.
    ctx:between(peak, 210, 460, "top speed", "u/s")
    ctx:log(string.format("that is %.1f km/h", BMX.ToKMH(peak)))

    -- Cadence, not drag, is what caps speed. If this is well short of the
    -- ceiling then something else is limiting and the model has changed shape.
    -- It is not a redundant check on the line above: a bike held back by drag
    -- reaches a perfectly plausible top speed with the rider barely turning the
    -- cranks, which is exactly how an 18x drag error survived unnoticed.
    --
    -- Only assertable on a run that finished, though. A bike still pulling hard
    -- when it reaches the edge of the map has cadence in hand BY DEFINITION, and
    -- failing it for that is reporting the size of gm_flatgrass as a bug in the
    -- drivetrain. The top-speed floor above still catches a factor-level change.
    local ratio = cadence / ctx.cfg.Drive.maxCadence
    if cut then
        ctx:log(string.format("cadence / maxCadence = %.2f, not asserted: the " ..
            "run never reached terminal speed", ratio))
    else
        ctx:between(ratio, 0.75, 1.05, "cadence / maxCadence")
    end

    local _, r = ctx:wheels()
    ctx:ok(r.onGround, "rear wheel still driving on the ground")
end)

--------------------------------------------------------------------------
T.Case("brake_locks", { timeout = 30,
    desc = "the rear brake locks the wheel and the bike stops" },
function(ctx)
    -- 200, not 230: the case is about what a locked wheel does, which is the
    -- same at any speed well above the 60 u/s it samples down to, but 230 is
    -- above the city bike's reach on the test ground (a 112 kg Dutch bike tops
    -- out at ~226 u/s on the 1,200 u run, CI 1004: "timed out waiting for
    -- speed >= 230").
    if not ctx:accelerateTo(200, 14) then return end

    local _, rear = ctx:wheels()
    ctx:input({ brakeRear = 1 })

    -- Catch it mid-stop: a locked wheel means omega at zero while the bike is
    -- still moving, which is what makes the tyre saturate and skid. Sampling
    -- after it stops would prove nothing.
    local locked, sat = false, 0
    local deadline = CurTime() + 3
    while CurTime() < deadline and ctx:st().speed > 60 do
        if math.abs(rear.omega) < 1.5 then locked = true end
        sat = math.max(sat, rear.saturation)
        coroutine.yield()
    end

    ctx:ok(locked, "rear wheel locked (omega ~ 0 while still moving)")
    ctx:between(sat, 0.85, 1.0, "peak rear friction-circle saturation")

    local stopped = ctx:waitUntil(function() return ctx:st().speed < 25 end,
        8, "the bike to stop")
    ctx:ok(stopped, "braking brings it to a stop")
end)

--------------------------------------------------------------------------
T.Case("lean_steers", { timeout = 35,
    desc = "leaning turns, and leaning the OTHER way turns the other way" },
function(ctx)
    -- The core claim of the whole design: steering is an output of lean. A
    -- single-direction test would pass with the sign inverted, so this measures
    -- both and asserts they are opposites.
    -- 150 u/s, not 230. What these cases actually require is that the balance
    -- assist be at FULL authority, and that happens at Balance.fadeInHigh, which
    -- is 110 -- so 150 is comfortable margin and everything above it is just
    -- distance. 230 was an arbitrary number that cost a thousand extra units of
    -- runway, and once the bike could really accelerate that bought a turn taken
    -- past the edge of the map.
    local ENOUGH = 150

    -- ACCUMULATE THE YAW, do not subtract the ends. math.AngleDifference
    -- returns -180..180, so a bike that turns further than half a circle during
    -- the sweep reports the short way round -- with the WRONG SIGN. A 183-degree
    -- right-hand turn comes back as +177, which is what "leaning right turns
    -- left" looks like from a test. Both directions read +170-odd and the case
    -- failed on a bike that was cornering symmetrically and correctly.
    --
    -- It only started mattering when the bike got sharper: at the old gains it
    -- managed about 55 degrees in the 2.5s and never came near the wrap. Same
    -- shape as the runway: a measurement that was safe only because the thing it
    -- measured was worse.
    local start, reach = ctx.bike:GetPos(), 0       -- and how far along +x the first run got
    local function sweep(lean)
        if not ctx:accelerateTo(ENOUGH, 14) then return nil end

        local last, total, began = ctx.bike:GetAngles().y, 0, CurTime()
        ctx:runUntil(2.5, function()
            local y = ctx.bike:GetAngles().y
            reach = math.max(reach, ctx.bike:GetPos().x - start.x)
            total = total + math.AngleDifference(y, last)
            last = y
            return false
        end, { throttle = 0.6, lean = lean })

        -- A sweep the edge of the ground cut short is not a weak turn, and was read as one
        -- (the high pivot, 44 degrees to the left against 253 to the right, CI 7a30255).
        if ctx.stoppedAtEdge then
            ctx:ok(false, string.format("the ground ran out %.1f s into a 2.5 s sweep, so its yaw means nothing",
                CurTime() - began))
            return nil
        end

        local st = ctx:st()
        ctx:input({})
        return { yaw = total, roll = st.roll, steer = st.steer }
    end

    local right = sweep(1)
    if not right then return end
    ctx:log(string.format("lean right: roll %+.0f deg, steer %+.1f deg, yaw %+.0f deg",
        math.deg(right.roll), math.deg(right.steer), right.yaw))

    -- roll > 0 is leaning right; in Source, turning right DECREASES yaw.
    ctx:ok(right.roll > math.rad(8), "leaning right produces a positive roll")
    ctx:ok(right.steer > 0, "positive roll derives a positive (right) steer angle")
    ctx:ok(right.yaw < -12, "and the bike actually turns right")

    -- THE OTHER DIRECTION RIDES THE SAME STRIP OF GROUND, BACK THE OTHER WAY. From wherever the
    -- first turn ended, a bike that needs a long run to get up to speed reached the edge of the
    -- ground in the second; and from the start again it does too, because gm_flatgrass has 400
    -- units to the left of the start and over 1,000 to the right (mapped on the test server).
    -- Facing back from where the first run got to, a turn to the left goes where that one went.
    ctx:input({})
    putBike(ctx, Vector(start.x + reach + 200, start.y, ctx.ground.z + BMX.RestHeight(ctx.cfg)), Angle(0, 180, 0))
    ctx:wait(0.5)
    ctx:waitUntil(function() return math.abs(ctx:st().roll) < math.rad(10) end, 4)

    local left = sweep(-1)
    if not left then return end
    ctx:log(string.format("lean left:  roll %+.0f deg, steer %+.1f deg, yaw %+.0f deg",
        math.deg(left.roll), math.deg(left.steer), left.yaw))

    ctx:ok(left.roll < -math.rad(8), "leaning left produces a negative roll")
    ctx:ok(left.yaw > 12, "and the bike turns left")

    -- Symmetry. A big asymmetry means a sign or a bias has crept in somewhere.
    local ratio = math.abs(left.yaw) / math.max(math.abs(right.yaw), 0.001)
    ctx:between(ratio, 0.55, 1.8, "left/right turn symmetry")
end)

--------------------------------------------------------------------------
T.Case("lean_tracks_target", { timeout = 30,
    desc = "the balance PD actually holds the lean it was asked for" },
function(ctx)
    -- 150 rather than 280, for the reason spelled out in lean_steers: the
    -- assist is at full authority from 110 u/s (Balance.fadeInHigh) and the
    -- extra speed only bought runway this map does not have.
    if not ctx:accelerateTo(150, 14) then return end

    ctx:input({ throttle = 0.7, lean = 0.6 })
    ctx:wait(2.5)

    local st = ctx:st()
    local target = 0.6 * ctx.cfg.Balance.maxLean
    ctx:log(string.format("authority %.2f at %.0f u/s", st.leanAuthority, st.speed))

    ctx:between(st.leanAuthority, 0.6, 1.0, "assist authority at speed")
    -- Tracking within 12 degrees. A persistent gap larger than that means the
    -- assist ran out of authority, which is the exact failure the overlay's
    -- "roll / target" line exists to show.
    ctx:between(math.deg(math.abs(target - st.roll)), 0, 12,
        "|target - actual| roll", "deg")
end)

--------------------------------------------------------------------------
T.Case("bunny_hop", { timeout = 30,
    desc = "a preloaded hop leaves the ground and gains height" },
function(ctx)
    if not ctx:accelerateTo(160, 12) then return end
    ctx:input({ throttle = 0.5 })

    local z0 = ctx.bike:GetPos().z
    -- Record WHY, if the landing throws the rider: "angle", "sideways" or
    -- "impact" point at three different things.
    local crashWhy
    hook.Add("BMX_Crash", "BMX.TestHopCrash", function(b, ply, reason, sev)
        if b == ctx.bike then crashWhy = string.format("%s (severity %.2f)", reason, sev) end
    end)
    ctx:hop()

    local airborne = ctx:waitUntil(function()
        local f, r = ctx:wheels()
        return not f.onGround and not r.onGround
    end, 1.5, "both wheels to leave the ground")
    ctx:ok(airborne, "the hop leaves the ground")

    local peak = 0
    local deadline = CurTime() + 1.6
    while CurTime() < deadline do
        peak = math.max(peak, ctx.bike:GetPos().z - z0)
        coroutine.yield()
    end

    -- popSpeed 265 against 600 u/s^2 is ~56 units of rise. Wide band because
    -- forwardBias and the ground normal both shave off some of it.
    ctx:between(peak, 18, 100, "peak hop height", "u")

    -- AND IT LANDS. This case used to stop at the peak, which is how a plain
    -- hop that rotated to 50+ degrees nose-up and threw its rider on landing
    -- stayed green: the hop's own nose-up kick was never taken back out in
    -- the air. The offline suite found it (tests/test_sim.lua); this is the
    -- same claim on real VPhysics.
    local landed = ctx:waitUntil(function() return ctx:st().grounded end, 2,
        "the bike to come back down")
    if landed then
        -- A SETTLED landing, not the touchdown. Read at 0.3 s this reported
        -- -2.8 deg on one run and 28 on the next, on the same commit: a hop can
        -- come down rear wheel first, and 0.3 s is sometimes still the front
        -- wheel on its way down. What matters is that the bike ends up back on
        -- both wheels with its rider, so that is what is read, a second on.
        ctx:runUntil(1.0, nil, { throttle = 0.5 })
        hook.Remove("BMX_Crash", "BMX.TestHopCrash")
        if crashWhy then ctx:log("crashed: " .. crashWhy) end
        ctx:ok(IsValid(ctx.bike:GetDriver()), "a plain hop lands without a crash")
        ctx:between(math.deg(ctx:st().pitch), -12, 18, "pitch once the landing settles", "deg")
    end
end)

--------------------------------------------------------------------------
T.Case("wheelie", { timeout = 30,
    desc = "weight back under power lifts the front wheel and holds it" },
function(ctx)
    if not ctx:accelerateTo(140, 12) then return end

    ctx:input({ throttle = 1, pitch = 1 })

    local lifted = ctx:waitUntil(function()
        local f, r = ctx:wheels()
        return (not f.onGround) and r.onGround
    end, 4, "the front wheel to lift with the rear still down")
    ctx:ok(lifted, "front wheel lifts under power")

    if lifted then
        -- runUntil, not wait, so the hold inherits the edge guard. A plain wait
        -- had this case reading +15 degrees on one run and -50 on the next with
        -- nothing changed in between, because the bike was riding off the map
        -- mid-wheelie and the second number was a nose-dive into a pit. It also
        -- gives "it is a wheelie, not a jump" for free: a wheelie keeps the rear
        -- wheel down, so a bike that goes fully airborne fails the run itself.
        -- MEASURE THE REAR WHEEL OVER THE HOLD, not at one instant at the end of
        -- it. A wheelie works its rear suspension, so `onGround` is false for
        -- the odd substep without the bike having left the ground -- and a
        -- single sample landing on one of those reported "that is a jump" for a
        -- bike that was sitting on its back wheel the whole time. The case
        -- failed and passed on identical code depending on which tick it read.
        local down, ticks = 0, 0
        local held = ctx:runUntil(1.2, function()
            local _, rw = ctx:wheels()
            ticks = ticks + 1
            if rw.onGround then down = down + 1 end
            return false
        end)

        local st = ctx:st()
        ctx:log(string.format("pitch %.0f deg after 1.2s", math.deg(st.pitch)))

        if not held then
            ctx:ok(false, "the bike went fully airborne: that is a jump, not a wheelie")
        elseif ctx.stoppedAtEdge then
            ctx:ok(false, "the bike reached the edge of the test ground mid-wheelie")
        else
            local share = ticks > 0 and (down / ticks) or 0
            ctx:between(share * 100, 80, 100,
                "share of the hold with the rear wheel down (a wheelie, not a jump)", "%")
            -- The hold assist has a ceiling on purpose, so a wheelie can still be
            -- blown. Past holdMax plus a margin it has looped out.
            ctx:between(math.deg(st.pitch), 5, math.deg(ctx.cfg.Pitch.holdMax) + 30,
                "wheelie pitch", "deg")

            -- Let it down, and it pays: a wheelie held this long is past
            -- Tricks.manualMin, and ground tricks score through the same
            -- AwardTricks path as air tricks.
            local before = ctx.bike:GetScore()
            ctx:input({ throttle = 0.5 })
            local paid = ctx:waitUntil(function()
                return ctx.bike:GetScore() > before
            end, 2, "the wheelie to pay out on release")
            ctx:ok(paid, "a held wheelie scores when it ends")
        end
    end
end)

--------------------------------------------------------------------------
T.Case("stoppie", { timeout = 30,
    desc = "the front brake lifts the rear, and the hold keeps it off the bars" },
function(ctx)
    -- New with the fix to the stoppie hold's inertia: it used the free-body
    -- pitch inertia for a bike pivoting on its FRONT axle, which is 7.3x too
    -- small (the wheelie's old mistake, in its mirror image). Nothing tested
    -- a stoppie at all until then.
    -- 160, not 200: every extra u/s is runway, and a run that reaches the
    -- edge has its input zeroed by runUntil, which lets go of the brake.
    if not ctx:accelerateTo(160, 12) then return end

    -- What StartCommand writes for LMB: the front brake, and the weight
    -- shift forward that comes with it.
    ctx:input({ brakeFront = 1, pitch = -0.6 })

    -- The SLOWEST it got while braking, not the speed at the end. The first
    -- live run read 55 u/s at the end of a stoppie that had already happened:
    -- the case had reached the edge of the test ground, runUntil zeroed the
    -- input, and a bike with no brake held coasts.
    local lifted, deepest, slowest = false, 0, math.huge
    ctx:runUntil(2.5, function()
        local f, r = ctx:wheels()
        if f.onGround and not r.onGround then lifted = true end
        deepest = math.min(deepest, ctx:st().pitch)
        slowest = math.min(slowest, ctx:st().speed)
        return false
    end)

    ctx:log(string.format("deepest %.0f deg, slowest %.0f u/s%s",
        math.deg(deepest), slowest, ctx.stoppedAtEdge and " (reached the edge)" or ""))
    ctx:ok(lifted, "the rear wheel came up with the front still down")
    -- Over the bars would be past the stoppie balance point, ~47 degrees.
    ctx:between(math.deg(deepest), -45, -5, "deepest stoppie pitch", "deg")
    ctx:ok(IsValid(ctx.bike:GetDriver()), "the rider is still aboard")
    ctx:between(slowest, 0, 40, "the front brake stopped the bike", "u/s")
end)

--------------------------------------------------------------------------
T.Case("air_mode", { timeout = 30,
    desc = "air mode engages off a jump and rotation accumulates" },
function(ctx)
    if not ctx:accelerateTo(200, 12) then return end
    ctx:input({ throttle = 0.6 })
    ctx:hop()

    local engaged = ctx:waitUntil(function() return ctx:st().airMode end,
        2, "air mode to engage")
    ctx:ok(engaged, "air mode engages after the debounce")
    if not engaged then return end

    -- Nose up: pitch +1 is a backflip. A hop only buys a fraction of a second,
    -- so this asserts that rotation ACCUMULATES, not that a flip completes.
    ctx:input({ pitch = 1 })
    local peak = 0
    local deadline = CurTime() + 1.4
    while CurTime() < deadline and ctx:st().airMode do
        peak = math.max(peak, math.abs(ctx:st().spinPitch or 0))
        coroutine.yield()
    end

    ctx:log(string.format("accumulated %.2f rad of pitch rotation", peak))
    ctx:between(peak, 0.35, 12, "|spinPitch| while airborne", "rad")
end)

--------------------------------------------------------------------------
-- THE REVERSED AIR CONTROLS, ridden (a demo of bmx_air_invert_flip). The
-- harness writes bike.input below the key decode, so this case drives the
-- REAL decode itself: the StartCommand hook is called each tick with a
-- stand-in usercmd holding W, and the bot's userinfo is answered for the
-- run. One hop (the flat ground has runway for one): W with the option on
-- must write the back flip's pitchTarget (+1, as air_mode rides it) and the
-- bike must turn that way (spinPitch > 0; nose up measured +2.3 rad on the box,
-- 2026-11-10). And the decode alone: off, W is a front flip; on the ground, W pedals.
--------------------------------------------------------------------------
T.Case("air_invert_flip_ridden", { timeout = 50,
    desc = "with bmx_air_invert_flip 1, W in the air turns the bike the back-flip way" },
function(ctx)
    local hookFn = (hook.GetTable().StartCommand or {})["BMX.ReadInput"]
    if not ctx:ok(hookFn ~= nil, "the key decode hook is installed") then return end
    local bot, inp = ctx.bot, ctx.bike.input
    local PLY = FindMetaTable("Player")
    local realInfo = PLY.GetInfoNum
    local info = {}
    PLY.GetInfoNum = function(p, name, def)
        if p == bot and info[name] ~= nil then return info[name] end
        return realInfo(p, name, def)
    end
    ctx.undo = ctx.undo or {}
    table.insert(ctx.undo, function() PLY.GetInfoNum = realInfo end)
    local cmd = { GetButtons = function() return IN_FORWARD end,
        GetForwardMove = function() return 0 end, GetSideMove = function() return 0 end,
        SetButtons = function() end, SetForwardMove = function() end,
        SetSideMove = function() end, SetUpMove = function() end }
    local function decodeW()
        bot.BMXScripted = nil
        local ok, err = pcall(hookFn, bot, cmd)
        bot.BMXScripted = true
        if not ok then error(err) end
    end

    -- On the ground, with the option on, W still pedals.
    info.bmx_air_invert_flip = 1
    decodeW()
    ctx:ok((inp.throttle or 0) > 0, "on the ground W still pedals with the option on")
    ctx:input({})

    if not ctx:accelerateTo(200, 12) then return end
    ctx:input({ throttle = 0.6 })
    ctx:hop()
    if not ctx:waitUntil(function() return ctx:st().airMode end, 2, "air mode") then return end
    inp.groundFwd, inp.groundSide, inp.wasAirborne = 0, 0, false   -- W is a fresh press, not latched
    -- First airborne tick with the option off: W is the front flip.
    info.bmx_air_invert_flip = 0
    decodeW()
    ctx:ok(inp.pitchTarget == -1, "option off: W in the air is a front flip (pitchTarget " .. tostring(inp.pitchTarget) .. ")")
    -- Then on, for the rest of the hop.
    info.bmx_air_invert_flip = 1
    local best, target = 0, nil
    local deadline = CurTime() + 1.4
    while CurTime() < deadline and ctx:st().airMode do
        decodeW()
        target = target or inp.pitchTarget
        local sp = ctx:st().spinPitch or 0
        if math.abs(sp) > math.abs(best) then best = sp end
        coroutine.yield()
    end
    ctx:input({})
    ctx:log(string.format("W inverted: pitchTarget %s, spinPitch peaked at %+.2f rad", tostring(target), best))
    ctx:ok(target == 1, "W with the option on asks for the back flip (pitchTarget +1)")
    ctx:between(best, 0.35, 12, "spinPitch on W inverted (back-flip way)", "rad")
end)

--------------------------------------------------------------------------
T.Case("crash_ejects", { timeout = 25,
    desc = "a hard impact throws the rider off" },
function(ctx)
    ctx:wait(ctx.cfg.Crash.grace + 0.3)   -- the grace period is real; respect it

    local phys = ctx.bike:GetPhysicsObject()
    if not ctx:ok(IsValid(phys), "bike has a physics object") then return end

    -- Drop it inverted from high enough that the hull arrives above
    -- Crash.maxImpactSpeed. sqrt(2 * 600 * 500) is ~775 u/s, comfortably over.
    -- Through the physics object: Entity:SetPos/SetAngles do not reliably
    -- move a VPhysics body (measured in fallen_is_picked_up).
    phys:SetPos(ctx.ground + Vector(0, 0, 500), true)
    phys:SetAngles(Angle(0, 0, 165))
    phys:SetVelocity(Vector(0, 0, -150))
    phys:Wake()

    local ejected = ctx:waitUntil(function()
        return not IsValid(ctx.bike:GetDriver())
    end, 6, "the rider to be ejected")

    ctx:ok(ejected, "a hard inverted impact ejects the rider")
end)

-- The get-up's Spawn put a fire out: a rider set alight crashed on purpose to be
-- cured (a real DarkRP server, 2026-10-15). The ragdoll burns for the tumble, and
-- the rider gets up still burning, for the time the fire had left (sv_seat.lua).
T.Case("crash_on_fire_gets_up_burning", { timeout = 30,
    desc = "a rider on fire who crashes tumbles as a burning ragdoll and gets up still burning" },
function(ctx)
    local p = ctx.bot
    if not ctx:ok(BMX.TumbleAllowed() and GetConVar("bmx_crash_ragdoll"):GetBool(),
        "this server throws crashed riders off as ragdolls") then return end
    ctx:wait(ctx.cfg.Crash.grace + 0.3)
    p:SetHealth(1000)                       -- the fire's own damage is not the point
    p:Ignite(20)
    local outAt = CurTime() + 20
    ctx:ok(p:IsOnFire(), "the rider is on fire")

    local phys = ctx.bike:GetPhysicsObject()
    if not ctx:ok(IsValid(phys), "bike has a physics object") then return end
    phys:SetPos(ctx.ground + Vector(0, 0, 500), true)
    phys:SetAngles(Angle(0, 0, 165))
    phys:SetVelocity(Vector(0, 0, -150))
    phys:Wake()

    local rag
    ctx:waitUntil(function() rag = p.BMXTumbling return IsValid(rag) end, 6, "the rider to tumble")
    if not ctx:ok(IsValid(rag), "thrown off as a ragdoll") then p:Extinguish() return end
    ctx:wait(0.2)
    ctx:ok(IsValid(rag) and rag:IsOnFire(), "the ragdoll burns")
    ctx:ok(not p:IsOnFire(), "the hidden rider does not (its flames would float where it was)")

    local up = ctx:waitUntil(function() return not p.BMXTumbling end, BMX.TumbleTime + 3, "the get-up")
    ctx:wait(0.2)
    ctx:ok(up and p:Alive(), "back up")
    ctx:ok(p:IsOnFire(), "still burning")
    local left
    for _, f in ipairs(ents.FindByClass("entityflame")) do
        if f:GetParent() == p then left = (tonumber(f:GetInternalVariable("m_flLifetime")) or 0) - CurTime() end
    end
    local want = outAt - CurTime()
    ctx:log(string.format("fire left %.2f s, expected %.2f s", left or -1, want))
    ctx:between(left or -1, want - 0.5, want + 0.5, "the fire's time left", "s")
    p:Extinguish()
    p:SetHealth(100)
end)

--------------------------------------------------------------------------
T.Case("per_bike_physics", { rider = false, timeout = 20,
    desc = "a bike's physics overrides actually reach the simulation" },
function(ctx)
    -- THE POINT OF THIS CASE. `physics = {}` that silently does nothing is
    -- worse than no field at all -- that sentence is why per-bike physics did
    -- not exist for the first six phases of this addon. So the field is not
    -- considered to work because the merge function returns the right table;
    -- it is considered to work when a bike built from it SITS AT A DIFFERENT
    -- RIDE HEIGHT on a real server, which is a number no amount of plumbing
    -- can fake.
    --
    -- Registered here rather than shipped in sh_bikes.lua, because a test
    -- fixture in the spawn menu is a different thing from a bike.
    BMX.RegisterBike("testtall", {
        printName = "BMX (test fixture)",
        physics = {
            Wheel   = { radius = 16 },
            Chassis = { mass = 120 },
        },
    })

    local def = BMX.Bikes.testtall
    if not ctx:ok(def ~= nil, "the test bike registered") then return end

    ----------------------------------------------------------------------
    -- The merge itself: overridden keys change, untouched ones do not, and
    -- the BASE is not modified -- which is the failure that would make every
    -- other bike on the server quietly inherit this one's numbers.
    ----------------------------------------------------------------------
    local cfg = BMX.ConfigFor(def)
    ctx:between(cfg.Wheel.radius, 16, 16, "override reached Wheel.radius", "u")
    ctx:between(cfg.Chassis.mass, 120, 120, "override reached Chassis.mass", "kg")
    ctx:between(cfg.Wheel.wheelbase, BMX.Config.Wheel.wheelbase,
        BMX.Config.Wheel.wheelbase, "untouched key still comes from the base", "u")
    ctx:between(BMX.Config.Wheel.radius, 10, 10,
        "the BASE config was not modified by the merge", "u")

    -- A bike with no overrides shares the base by reference, so the common
    -- case costs nothing.
    ctx:ok(BMX.ConfigFor(BMX.Bikes.stock) == BMX.Config,
        "a bike with no overrides shares the base table rather than copying it")

    ----------------------------------------------------------------------
    -- And now the part that plumbing cannot fake: two bikes, same server, same
    -- moment, different numbers. Both are spawned at THEIR OWN resting height
    -- (radius - sag, with sag = m*g/2 / spring) rather than at a shared one,
    -- because dropping a bike thirty units onto its own suspension measures the
    -- bump stop and not the spring.
    ----------------------------------------------------------------------
    local g = physenv.GetGravity():Length()
    local function restingHeight(mass, radius)
        return radius - (mass * g * 0.5) / BMX.Config.Wheel.spring
    end

    local function drop(class, y, mass, radius)
        local e = ents.Create(class)
        if not IsValid(e) then return nil end
        e:SetPos(ctx.ground + Vector(0, y, restingHeight(mass, radius) + 1))
        e:SetAngles(Angle(0, 0, 0))
        e:Spawn()
        e:Activate()
        return e
    end

    local tall  = drop(BMX.ClassFor("testtall"), 140, 120, 16)
    local stock = drop("bmx_base", -140, BMX.Config.Chassis.mass, BMX.Config.Wheel.radius)

    if not ctx:ok(IsValid(tall) and IsValid(stock), "both bikes spawned") then
        SafeRemoveEntity(tall) SafeRemoveEntity(stock)
        BMX.Bikes.testtall = nil
        return
    end

    ctx:ok(tall:Cfg().Wheel.radius == 16,
        "the spawned entity resolves its own config, not the base")

    -- Long enough to settle, short enough that neither has toppled: both are
    -- riderless, and a riderless bike falling over is the design.
    ctx:wait(0.6)

    local hTall  = tall:GetPos().z  - ctx.ground.z
    local hStock = stock:GetPos().z - ctx.ground.z
    ctx:log(string.format("predicted: tall %.2f u, stock %.2f u",
        restingHeight(120, 16), restingHeight(BMX.Config.Chassis.mass, BMX.Config.Wheel.radius)))
    ctx:log(string.format("measured:  tall %.2f u, stock %.2f u", hTall, hStock))

    ctx:between(hTall, restingHeight(120, 16) - 2, restingHeight(120, 16) + 2,
        "test bike ride height", "u")
    ctx:between(hStock,
        restingHeight(BMX.Config.Chassis.mass, BMX.Config.Wheel.radius) - 2,
        restingHeight(BMX.Config.Chassis.mass, BMX.Config.Wheel.radius) + 2,
        "and the stock bike beside it is unaffected", "u")

    -- The claim in one number: they are not the same bike.
    ctx:between(hTall - hStock, 3, 7,
        "difference between the two, which is the whole point", "u")

    SafeRemoveEntity(tall)
    SafeRemoveEntity(stock)
    BMX.Bikes.testtall = nil
end)

--------------------------------------------------------------------------
T.Case("duplicator_and_grab", { timeout = 25,
    desc = "a bike survives a copy/paste, and cannot be grabbed while ridden" },
function(ctx)
    ----------------------------------------------------------------------
    -- DUPLICATOR. The failure this guards against is SILENT: the duplicator
    -- skips a class it was never told about, so a bike that is not registered
    -- copies as nothing at all and the player finds out when their dupe comes
    -- back one bike short.
    ----------------------------------------------------------------------
    ctx:ok(duplicator.FindEntityClass(ctx.bike:GetClass()) ~= nil,
        "the bike's class is registered with the duplicator")

    -- CopyEntTable, not Copy. duplicator.Copy returns ONE entity table --
    -- Class, Pos, Mins, PhysicsObjects and so on -- while Paste wants a LIST of
    -- them keyed by entity index. Handing the first straight to the second gets
    -- you an error from inside GMod's CreateEntityFromTable that reads like the
    -- addon's registration is broken when it is the caller's shape that is
    -- wrong. Verified on a live server: the addon's own handler pastes fine
    -- once the shape is right.
    local t = duplicator.CopyEntTable(ctx.bike)
    ctx:ok(istable(t) and t.Class == ctx.bike:GetClass(),
        "duplicator.CopyEntTable captured it")

    local pasted = duplicator.Paste(ctx.bot, { [ctx.bike:EntIndex()] = t }, {})
    local copy
    for _, e in pairs(pasted or {}) do
        if IsValid(e) and e ~= ctx.bike and e.IsBMX then copy = e break end
    end

    if ctx:ok(IsValid(copy), "and pasting produced a working bike") then
        -- Rebuilt, not half-built: a pasted bike whose Initialize did not
        -- finish looks completely normal until someone presses E on it, which
        -- is a lesson this addon has already learned once.
        ctx:ok(IsValid(copy:GetPod()), "the pasted bike has a seat")
        ctx:ok(copy.wheels and #copy.wheels == 2, "the pasted bike has its wheels")

        -- Exactly one seat. The pod is parented, so without DoNotDuplicate the
        -- paste brings its own along and Initialize builds another.
        local pods = 0
        for _, e in ipairs(ents.FindByClass("prop_vehicle_prisoner_pod")) do
            if e:GetParent() == copy then pods = pods + 1 end
        end
        ctx:between(pods, 1, 1, "and exactly one seat, not a pasted one plus a built one")

        SafeRemoveEntity(copy)
    end

    ----------------------------------------------------------------------
    -- GRABBING. A ridden bike held in the physgun is under the engine's shadow
    -- controller while PhysicsSimulate keeps applying suspension and tyre
    -- forces to it, with the rider in a pod parented to the argument.
    ----------------------------------------------------------------------
    local occupied = IsValid(ctx.bike:GetDriver())
    if ctx:ok(occupied, "the test bike has a rider aboard") then
        ctx:ok(hook.Run("PhysgunPickup", ctx.bot, ctx.bike) == false,
            "physgun refuses a bike with a rider on it")
        ctx:ok(hook.Run("GravGunPickupAllowed", ctx.bot, ctx.bike) == false,
            "gravity gun refuses it too")
        ctx:ok(hook.Run("PhysgunPickup", ctx.bot, ctx.bike:GetPod()) == false,
            "and the seat is never grabbable")
    end

    -- An EMPTY bike is ordinary furniture and must stay pickup-able, or the
    -- guard has quietly broken building with them.
    local spare = ents.Create("bmx_base")
    spare:SetPos(ctx.ground + Vector(0, 200, 20))
    spare:Spawn()
    spare:Activate()
    ctx:ok(hook.Run("PhysgunPickup", ctx.bot, spare) ~= false,
        "an empty bike is still pickup-able")
    SafeRemoveEntity(spare)
end)

--------------------------------------------------------------------------
T.Case("removed_under_rider", { timeout = 20, removesBike = true,
    desc = "deleting a bike out from under its rider does not strand them" },
function(ctx)
    -- The scenario is not exotic: an admin cleanup, a prop limit, a map reset,
    -- or someone pointing the remover tool at a bike somebody is riding. The
    -- seat is a parented pod that is removed with the bike, and a player whose
    -- vehicle vanishes mid-frame is the classic way to end up welded in place
    -- with no way out but suicide.
    if not ctx:ok(IsValid(ctx.bot) and ctx.bike:GetDriver() == ctx.bot,
        "the rider is aboard to begin with") then return end

    local pod = ctx.bike:GetPod()
    ctx:ok(IsValid(pod), "and the seat exists")

    SafeRemoveEntity(ctx.bike)
    ctx:wait(0.5)

    ctx:ok(not IsValid(ctx.bike), "the bike is gone")
    ctx:ok(not IsValid(pod), "the seat went with it rather than being orphaned")

    if IsValid(ctx.bot) then
        ctx:ok(not IsValid(ctx.bot:GetVehicle()),
            "the rider is not still in a vehicle that no longer exists")
        ctx:ok(ctx.bot:GetMoveType() ~= MOVETYPE_NONE,
            "and can move again rather than being frozen where the bike was")
    end
end)

--------------------------------------------------------------------------
-- GRINDING on the real engine. The offline suite places boxes; here the rail
-- is a real prop, VPhysics really collides the frame with it, and the bike is
-- really moved by setting its physics object inside PhysicsSimulate.
--------------------------------------------------------------------------

-- A frozen prop, returned with its world bounds once it has settled in place.
local function railProp(ctx, model, pos, ang)
    local e = ents.Create("prop_physics")
    e:SetModel(model)
    e:SetPos(pos)
    e:SetAngles(ang)
    e:Spawn()
    local p = e:GetPhysicsObject()
    if IsValid(p) then p:EnableMotion(false) end
    ctx:wait(0.1)
    local lo, hi = e:WorldSpaceAABB()
    return e, lo, hi
end

-- Put the bike in the air with its crank contact `above` over `at`, moving.
local function launchAt(ctx, at, above, yaw, vel)
    local b = ctx.bike
    local crank = BMX.GrindCrankPoint(b:Cfg())
    local ang = Angle(0, yaw, 0)
    local off = ang:Forward() * crank.x - ang:Right() * crank.y + ang:Up() * crank.z
    local phys = b:GetPhysicsObject()
    phys:SetAngles(ang)
    phys:SetPos(at + Vector(0, 0, above) - off)
    phys:SetVelocity(vel)
    phys:SetAngleVelocity(Vector(0, 0, 0))
    b.st.grounded, b.st.groundedFor = false, 0
end

-- Watch one grind from start to end.
local function watchGrind(ctx, timeout, each)
    local started, ended
    hook.Add("BMX_GrindStarted", "BMX.TestGrind", function(e, kind)
        if e == ctx.bike then started = started or kind end
    end)
    hook.Add("BMX_GrindEnded", "BMX.TestGrind", function(e, kind, why, t)
        if e == ctx.bike then ended = ended or { kind = kind, why = why, t = t } end
    end)
    ctx:waitUntil(function()
        if ctx:st().grind and each then each(ctx:st().grind) end
        return ended ~= nil
    end, timeout, "the grind to end")
    hook.Remove("BMX_GrindStarted", "BMX.TestGrind")
    hook.Remove("BMX_GrindEnded", "BMX.TestGrind")
    return started, ended
end

T.Case("grind_pipe", { timeout = 25,
    desc = "hopping onto a pipe along it locks into a crank grind, and lets go at the end" },
function(ctx)
    ctx:input({})
    ctx:st().grindExitClamped = 0
    local pole, lo, hi = railProp(ctx, "models/props_c17/signpole001.mdl",
        ctx.ground + Vector(0, 0, 45), Angle(90, 0, 0))
    local long = hi.x - lo.x
    ctx:log(string.format("pole %.0f long, %.1f x %.1f across", long, hi.y - lo.y, hi.z - lo.z))
    local y = (lo.y + hi.y) * 0.5
    launchAt(ctx, Vector(lo.x + 8, y, hi.z), 5, 8, Vector(240, 0, -30))

    local worstUp, worstSide = 0, 0
    local started, ended = watchGrind(ctx, 4, function(g)
        local c = ctx.bike:LocalToWorld(BMX.GrindCrankPoint(ctx.bike:Cfg()))
        worstUp = math.max(worstUp, math.abs(c.z - g.point.z))
        worstSide = math.max(worstSide, math.abs(c.y - y))
    end)
    ctx:ok(started == "crank", "locked into a crank grind: " .. tostring(started))
    if ended then
        ctx:log(string.format("ended by %s after %.2fs", ended.why, ended.t))
        ctx:ok(ended.why == "end", "let go where the pipe ends")
        ctx:between(ended.t, 0.2, 2, "grind time along the pole", "s")
    end
    ctx:between(worstUp, 0, 1.5, "chainring kept on the pipe's top", "u")
    ctx:between(worstSide, 0, 2.5, "and on its line", "u")
    ctx:ok(IsValid(ctx.bike:GetDriver()), "rider still aboard")
    ctx:ok((ctx:st().grindExitClamped or 0) == 0, "let go without being shoved out of the pipe")
    SafeRemoveEntity(pole)
end)

T.Case("grind_ledge", { timeout = 25,
    desc = "hopping onto a ledge's edge along it locks into a double peg grind" },
function(ctx)
    ctx:input({})
    ctx:st().grindExitClamped = 0
    local box, lo, hi = railProp(ctx, "models/hunter/blocks/cube1x8x1.mdl",
        ctx.ground + Vector(0, 0, 24), Angle(0, 90, 0))
    ctx:log(string.format("ledge %.0f long, top at +%.0f", hi.x - lo.x, hi.z - ctx.ground.z))
    launchAt(ctx, Vector(lo.x + 20, lo.y + 2, hi.z), 6, 0, Vector(240, 0, -30))

    local code, dropSide = 0, true
    -- What else is on the ledge when the bike gets there: the edge finder reads
    -- the top by tracing down onto it, and anything lying on it is "top".
    local others = {}
    for _, e in ipairs(ents.FindInBox(lo - Vector(4, 4, 0), hi + Vector(4, 4, 40))) do
        if e ~= box and e ~= ctx.bike and not (IsValid(ctx.bike) and e:GetParent() == ctx.bike)
            and e ~= ctx.bot and e:GetClass() ~= "prop_vehicle_prisoner_pod"
            and (e:IsPlayer() or IsValid(e:GetPhysicsObject())) then
            others[#others + 1] = e:GetClass() .. (e:IsPlayer() and (" " .. e:Nick()) or "")
        end
    end
    if #others > 0 then ctx:log("on the ledge before the grind: " .. table.concat(others, ", ")) end
    local worst, worstAt = -math.huge, nil
    local started, ended = watchGrind(ctx, 5, function(g)
        code = ctx.bike:GetGrind()
        local half = ctx.bike:Cfg().Wheel.wheelbase * 0.5
        local over = ctx.bike:LocalToWorld(Vector(half, 0, 0)).y - lo.y
        if over > 0 then dropSide = false end
        if over > worst then
            worst = over
            worstAt = string.format("%.2f s in, yaw %.1f, grind point %.2f off the edge, along %.0f",
                CurTime() - g.started, ctx.bike:GetAngles().y, g.point.y - lo.y, g.point.x - lo.x)
        end
    end)
    if worstAt then ctx:log(string.format("front axle at most %.2f u past the edge (%s)", worst, worstAt)) end
    ctx:ok(started == "peg", "locked into a peg grind: " .. tostring(started))
    ctx:ok(code == 2, "pegs on the left, the ledge's side: " .. code)
    ctx:ok(dropSide, "the wheels hung off the drop side the whole way")
    ctx:ok((ctx:st().grindExitClamped or 0) == 0, "let go without being shoved out of the ledge")
    if ended then ctx:log(string.format("ended by %s after %.2fs", ended.why, ended.t)) end
    ctx:ok(IsValid(ctx.bike:GetDriver()), "rider still aboard")
    SafeRemoveEntity(box)
end)

T.Case("grind_hop_on", { timeout = 30,
    desc = "a rider coming at a beam from the side hops onto it, grinds, and comes off without being launched" },
function(ctx)
    -- The whole move on the real engine: rolling on the ground, a real hop
    -- (the preload and the pop), the lock-on in mid-air, the grind, and the
    -- beam ending under it. Nothing is placed but the start.
    --
    -- FROM THE SIDE, AT AN ANGLE, the way a rider does it. Rolling straight
    -- alongside a beam at bar height puts the bars (14.8 out) into its end
    -- before any hop, which is a test of riding into things.
    ctx:st().grindExitClamped = 0
    local b = ctx.bike
    local phys = b:GetPhysicsObject()
    local C = b:Cfg()
    local TOP, YAW, SPEED = 18, 6, 260
    local beam, lo, hi = railProp(ctx, "models/hunter/blocks/cube025x8x025.mdl",
        ctx.ground + Vector(290, 0, TOP), Angle(0, 90, 0))
    -- By its BOUNDS: a model's origin is wherever its author left it (this
    -- one's is at its base).
    local shift = Vector(ctx.ground.x + 290 - (lo.x + hi.x) * 0.5,
                         ctx.ground.y - (lo.y + hi.y) * 0.5,
                         ctx.ground.z + TOP - hi.z)
    local bp = beam:GetPhysicsObject()
    beam:SetPos(beam:GetPos() + shift)
    if IsValid(bp) then bp:SetPos(beam:GetPos()) bp:EnableMotion(false) end
    ctx:wait(0.1)
    lo, hi = beam:WorldSpaceAABB()

    -- Where the crank point should cross the near edge: on the way down, a
    -- unit or two onto the top. Worked back from the hop (Hop.popSpeed off
    -- the ground, Hop.chargeTime of preload) to a start beside the beam.
    local g = physenv.GetGravity():Length()
    local vz = C.Hop.popSpeed / math.sqrt(1 + C.Hop.forwardBias ^ 2)
    local crank0 = BMX.RestHeight(C) + BMX.GrindCrankPoint(C).z
    local rise = TOP + 4 - crank0
    local tDown = (vz + math.sqrt(math.max(vz * vz - 2 * g * rise, 0))) / g
    local t = C.Hop.chargeTime + 0.05 + tDown
    local lateral = SPEED * math.sin(math.rad(YAW))
    local y0 = lo.y + 2 - lateral * t
    local x0 = lo.x + 60 - SPEED * math.cos(math.rad(YAW)) * t
    ctx:log(string.format("beam x %.0f..%.0f, near edge y %.1f, top +%.0f; start %.0f,%.0f; over it at %.2fs",
        lo.x - ctx.ground.x, hi.x - ctx.ground.x, lo.y - ctx.ground.y, hi.z - ctx.ground.z,
        x0 - ctx.ground.x, y0 - ctx.ground.y, t))

    local ang = Angle(0, YAW, 0)
    phys:SetAngles(ang)
    phys:SetPos(Vector(x0, y0, ctx.ground.z + BMX.RestHeight(C)))
    phys:SetVelocity(ang:Forward() * SPEED)
    phys:SetAngleVelocity(Vector(0, 0, 0))
    ctx:input({ throttle = 1 })
    ctx:wait(0.05)

    local out, worstUp, worstFast, started = nil, -math.huge, -math.huge, nil
    local closest = math.huge
    hook.Add("BMX_GrindEnded", "BMX.TestHopOn", function(e)
        if e == b and not out then out = b.st.grindExit and b.st.grindExit.vel end
    end)
    hook.Add("BMX_GrindStarted", "BMX.TestHopOn", function(e, kind)
        if e == b then started = started or kind end
    end)
    ctx:hop()
    ctx:waitUntil(function()
        local c = b:LocalToWorld(BMX.GrindCrankPoint(C))
        if c.x > lo.x and c.x < hi.x then
            closest = math.min(closest, math.abs(c.z - hi.z) + math.max(lo.y - c.y, 0))
        end
        if out then
            if b.st.grounded then return true end
            local v = phys:GetVelocity()
            worstUp = math.max(worstUp, v.z - math.max(out.z, 0))
            worstFast = math.max(worstFast, v:Length() - out:Length())
        end
        return false
    end, 5, "grind, exit and landing")
    hook.Remove("BMX_GrindEnded", "BMX.TestHopOn")
    hook.Remove("BMX_GrindStarted", "BMX.TestHopOn")
    ctx:input({})
    ctx:log(string.format("closest the crank point came to the near edge's top: %.1f u", closest))

    ctx:ok(started == "peg", "hopped onto the beam into a peg grind: " .. tostring(started))
    ctx:ok(out ~= nil, "and came off it")
    if out then
        ctx:between(worstUp, -1e9, 10, "climbing faster than it left the beam", "u/s")
        ctx:between(worstFast, -1e9, 40, "going faster than it left the beam", "u/s")
    end
    ctx:ok((b.st.grindExitClamped or 0) == 0, "let go without being shoved out of the beam")
    ctx:ok(IsValid(b:GetDriver()), "rider still aboard")
    SafeRemoveEntity(beam)
end)

T.Case("lands_on_a_transition", { timeout = 25,
    desc = "hands off, the bike comes down onto a 30-degree slope matching it, not level" },
function(ctx)
    -- A skatepark lands you on slopes. The air assist levels toward the
    -- surface it is about to land on (BMX.LandingNormal), which on a tilted
    -- plate the offline plant cannot model is a question for VPhysics.
    ctx:input({})
    local b = ctx.bike
    local phys = b:GetPhysicsObject()
    local plate = ents.Create("prop_physics")
    plate:SetModel("models/hunter/plates/plate8x8.mdl")
    plate:SetPos(ctx.ground + Vector(0, 0, 120))
    plate:SetAngles(Angle(30, 0, 0))        -- falls away toward +x
    plate:Spawn()
    local pp = plate:GetPhysicsObject()
    if IsValid(pp) then pp:EnableMotion(false) end
    ctx:wait(0.1)
    local n = plate:GetUp()
    ctx:log(string.format("slope normal (%.2f, %.2f, %.2f)", n.x, n.y, n.z))

    -- Above the uphill half, level, riding down the fall line.
    local over = plate:GetPos() - Vector(90, 0, 0)
    local tr = util.TraceLine({ start = over + Vector(0, 0, 200), endpos = over - Vector(0, 0, 200),
        filter = { b, b:GetPod(), b:GetDriver() } })
    if not ctx:ok(tr.Hit and tr.Entity == plate, "found the slope under the start") then
        SafeRemoveEntity(plate) return
    end
    phys:SetAngles(Angle(0, 0, 0))
    phys:SetPos(tr.HitPos + Vector(0, 0, 70))
    phys:SetVelocity(Vector(250, 0, 0))
    phys:SetAngleVelocity(Vector(0, 0, 0))

    -- AIRBORNE FIRST. The entity's position follows its physics object one
    -- tick late, so the first substep after the teleport still sees the bike
    -- on its start ground and reports it grounded -- which the first version
    -- of this case took for the landing, with the bike still level: exactly
    -- 30.00 degrees off, every run.
    -- Not by the grounded flag: this case has just set it false itself, which
    -- is why the second version still "landed" 0.02 s in. By where the bike
    -- really is, and then by a couple of substeps of real air.
    local t0 = CurTime()
    local startZ = tr.HitPos.z + 40
    ctx:waitUntil(function() return b:GetPos().z > startZ end, 1, "the bike up at its start")
    local airTicks = 0
    ctx:waitUntil(function()
        if b.st.grounded then airTicks = 0 else airTicks = airTicks + 1 end
        return airTicks >= 3
    end, 1, "leaving the start")
    local off, sawRef, airMode, tLand = nil, false, false, nil
    ctx:waitUntil(function()
        if b.st.landRef then sawRef = true end
        if b.st.airMode then airMode = true end
        if b.st.grounded then
            off = math.deg(math.acos(math.Clamp(b:GetUp():Dot(n), -1, 1)))
            tLand = CurTime() - t0
            return true
        end
        return false
    end, 3, "the landing")
    ctx:log(string.format("landed after %.2fs; air mode %s; landing surface seen %s",
        tLand or -1, tostring(airMode), tostring(sawRef)))
    -- Aboard just after touchdown, not a second later: by then the bike has
    -- ridden off the plate's lower edge, 25 units up and nose-down, which is
    -- a drop off a ledge and a different question (it threw the rider on one
    -- run in two, with the landing itself identical).
    ctx:wait(0.3)
    if off then ctx:between(off, 0, 15, "off the slope at touchdown", "deg") end
    ctx:ok(IsValid(b:GetDriver()), "rider still aboard after the landing")
    SafeRemoveEntity(plate)
end)

T.Case("into_a_ledge", { timeout = 25,
    desc = "riding straight into a ledge does not launch the bike" },
function(ctx)
    -- A rider: "if I drive into a ledge my bike launches". The suspension ray
    -- landed on the ledge's top the tick the fork crossed its edge; now a rise
    -- past Wheel.stepMax is a face, not ground. Here the wheel's own collision
    -- box really meets the face, which the offline plant cannot show.
    ctx:input({})
    local b = ctx.bike
    local phys = b:GetPhysicsObject()
    local worstVz, worstRise = -math.huge, -math.huge
    for _, model in ipairs({ "models/hunter/blocks/cube025x8x025.mdl",
                             "models/hunter/blocks/cube05x8x05.mdl" }) do
        local box, lo, hi = railProp(ctx, model, ctx.ground + Vector(260, 0, 30), Angle(0, 0, 0))
        local shift = Vector(ctx.ground.x + 260 - lo.x, 0, ctx.ground.z - lo.z)
        local bp = box:GetPhysicsObject()
        box:SetPos(box:GetPos() + shift)
        if IsValid(bp) then bp:SetPos(box:GetPos()) bp:EnableMotion(false) end
        ctx:wait(0.1)
        lo, hi = box:WorldSpaceAABB()
        local h = hi.z - ctx.ground.z
        local z0 = ctx.ground.z + BMX.RestHeight(b:Cfg())
        phys:SetAngles(Angle(0, 0, 0))
        phys:SetPos(Vector(ctx.ground.x + 20, (lo.y + hi.y) * 0.5, z0))
        phys:SetVelocity(Vector(250, 0, 0))
        phys:SetAngleVelocity(Vector(0, 0, 0))
        ctx:input({ throttle = 1 })
        -- The MASS CENTRE's rise, not the origin's: a bike that hits a face
        -- tips forward over its bars, which lifts the origin (on the axle
        -- line, well below the mass centre) 30 units on one run in two while
        -- the mass centre pivots. A launch throws the mass centre up.
        local vz, rise = -math.huge, -math.huge
        local com0 = phys:LocalToWorld(phys:GetMassCenter()).z
        local t0 = CurTime()
        ctx:waitUntil(function()
            if not IsValid(b) then return true end
            vz = math.max(vz, phys:GetVelocity().z)
            rise = math.max(rise, phys:LocalToWorld(phys:GetMassCenter()).z - com0)
            return CurTime() - t0 > 2
        end, 4, "the ride into it")
        ctx:input({})
        ctx:log(string.format("%.0f-unit ledge: fastest upward %.0f u/s, mass centre up %.1f units", h, vz, rise))
        worstVz, worstRise = math.max(worstVz, vz), math.max(worstRise, rise)
        SafeRemoveEntity(box)
        -- Back aboard for the next ledge if the impact threw the rider.
        if IsValid(ctx.bot) and not IsValid(b:GetDriver()) and IsValid(b:GetPod()) then
            ctx.bot:EnterVehicle(b:GetPod())
        end
        ctx:wait(0.2)
    end
    ctx:between(worstVz, -1e9, 120, "fastest the bike went UP off a ledge it hit", "u/s")
    ctx:between(worstRise, -1e9, 25, "highest the mass centre went", "u")
end)

--------------------------------------------------------------------------
T.Case("sounds_exist", { rider = false, timeout = 15,
    desc = "every sound the addon references ships with it or with the game" },
function(ctx)
    -- Most of BMX.Sounds is the addon's own (sound/bmx/), a few are the base game's.
    -- A path that is in neither is SILENT for the player and noisy in their console,
    -- and neither end of that tells you which line referenced it.
    local missing, checked = {}, 0

    for key, s in pairs(BMX.Sounds) do
        for i = 1, (s.variants or 1) do
            local path = s.variants and string.format(s.path, i) or s.path
            checked = checked + 1
            if not file.Exists("sound/" .. path, "GAME") then
                missing[#missing + 1] = key .. " -> " .. path
            end
        end
    end

    ctx:log(string.format("checked %d files across %d sound families",
        checked, table.Count(BMX.Sounds)))
    for _, m in ipairs(missing) do ctx:log("MISSING: " .. m) end

    ctx:between(checked, 40, 128, "sound files referenced")
    ctx:ok(#missing == 0, "every referenced sound file exists in mounted content")

    -- SoundFile has to return a real path for every family, including the ones
    -- with numbered variants -- a %d left unsubstituted is a path that will
    -- never resolve.
    local bad = {}
    for key in pairs(BMX.Sounds) do
        local p = BMX.SoundFile(key)
        if not p or string.find(p, "%%d") then bad[#bad + 1] = key end
    end
    ctx:ok(#bad == 0, "BMX.SoundFile resolves every family to a concrete path")
end)

--------------------------------------------------------------------------
T.Case("skid_is_networked", { timeout = 30,
    desc = "the client is told when a tyre is actually sliding" },
function(ctx)
    -- The skid sound is client-side, and whether a tyre is sliding is something
    -- the client cannot work out: it is grip*N against the force the tyre was
    -- asked for, and the client has neither the load nor the slip. So the
    -- server sets a bool, and this is the check that the bool means something.
    ctx:ok(ctx.bike:GetSkidding() == false, "not skidding while sitting still")

    if not ctx:accelerateTo(150, 14) then return end

    -- Lock the rear under brakes. brake_locks already proves this saturates the
    -- friction circle; the question here is only whether it reaches the client.
    local sawSkid = false
    ctx:runUntil(3, function()
        if ctx.bike:GetSkidding() then sawSkid = true return true end
        return false
    end, { brakeRear = 1 })

    ctx:ok(sawSkid, "locking the rear wheel sets the networked skid flag")

    -- And it has to CLEAR, or the sound loops forever on a stationary bike.
    ctx:input({})
    local cleared = ctx:waitUntil(function()
        return not ctx.bike:GetSkidding()
    end, 6, "the skid flag to clear once the bike stops sliding")
    ctx:ok(cleared, "and clears again when it stops")
end)

--------------------------------------------------------------------------
-- (crowd used to count the server's ticks per real second and want 0.9 of nominal:
-- on the shared CI box, other private servers beside it, that is the box's load as
-- much as the bikes', the flake board_crowd had. It now times the bikes' own code
-- against a reference job run beside it, board_crowd's method, which see. On a
-- private server on the CI box: 5.2-5.5 as it is, 5.3-6.6 over ten runs with three
-- cores busy-looping beside it, and 10.9-12.4 with the bikes' code made twice as dear
-- (bmx_test_crowd_slow 2). Over 10 fails.)
local CROWD_LIMIT = 10
CreateConVar("bmx_test_crowd_slow", "1", FCVAR_NONE, "headless crowd case: make the timed bike code this many times as dear (1 = as it is)")
T.Case("crowd", { timeout = 40,
    desc = "two dozen bikes out (parked, fallen, dropped): their code's CPU per tick, against a reference job timed in the same ticks, stays under its budget; none NaNs" },
function(ctx)
    -- THE QUESTION A PUBLIC SERVER ASKS FIRST, and the one the offline suite
    -- cannot answer: what the bikes cost the Lua substep for real. The ridden
    -- bike (standing, so it cannot run out of test ground), eight parked, eight
    -- fallen and eight dropped tumbling from height -- every state a bike on a
    -- busy server is in. Their code (BMX.PhysicsStep and each bike's Think) is
    -- timed in CPU time, and after every fourth call a small fixed reference
    -- job (a ray, some float maths) is timed the same way, so contention from
    -- outside slows both and the ratio stays put (board_crowd).
    local tick = engine.TickInterval()
    local refTrace = { start = ctx.ground + Vector(0, 0, 60), endpos = ctx.ground - Vector(0, 0, 20), mask = MASK_SOLID }
    local stepCpu, refCpu, calls = 0, 0, 0
    -- bmx_test_crowd_slow N: each timed call spins as long again N-1 times
    -- over -- how this case was shown to catch bike code made twice as dear.
    local slowCv = GetConVar("bmx_test_crowd_slow")
    local slow = slowCv and slowCv:GetFloat() or 1
    local function timed(fn, ...)
        local c = os.clock()
        local r = fn(...)
        local c1 = os.clock()
        if slow > 1 then
            local til = c1 + (c1 - c) * (slow - 1)
            while os.clock() < til do end
            c1 = os.clock()
        end
        stepCpu = stepCpu + c1 - c
        calls = calls + 1
        if calls % 4 == 0 then
            util.TraceLine(refTrace)
            local a = 0
            for i = 1, 40 do a = a + math.sin(i) * math.sqrt(i) end
            refCpu = refCpu + (os.clock() - c1) * 4
        end
        return r
    end
    local step = BMX.PhysicsStep
    BMX.PhysicsStep = function(...) return timed(step, ...) end
    ctx.undo = ctx.undo or {}
    ctx.undo[#ctx.undo + 1] = function() BMX.PhysicsStep = step end
    local function timeThink(e)
        local think = e.Think
        e.Think = function(...) return timed(think, ...) end
    end
    timeThink(ctx.bike)
    local function measure(secs)
        local n, t0, c0 = 0, SysTime(), os.clock()
        stepCpu, refCpu = 0, 0
        hook.Add("Tick", "BMX.Test.Crowd", function() n = n + 1 end)
        ctx:wait(secs)
        hook.Remove("Tick", "BMX.Test.Crowd")
        n = math.max(n, 1)
        return n / math.max(SysTime() - t0, 1e-3), (os.clock() - c0) / n, stepCpu / n, refCpu / n
    end

    ctx:input({})
    local aloneRate, aloneCpu, aloneStep, aloneRef = measure(2)

    local ids, made = BMX.BikeIDs(), {}
    ctx.solids = ctx.solids or {}           -- removed with the case, however it ends
    local function put(i, pos, ang)
        local id = ids[(i - 1) % #ids + 1]
        local e = ents.Create(BMX.ClassFor(id))
        if not IsValid(e) then return end
        e:SetPos(pos)
        e:SetAngles(ang)
        e:Spawn()
        e:Activate()
        made[#made + 1] = e
        ctx.solids[#ctx.solids + 1] = e
        timeThink(e)
        return e
    end
    for i = 1, 8 do
        local cfg = BMX.ConfigFor(BMX.Bikes[ids[(i - 1) % #ids + 1]])
        put(i, ctx.ground + Vector(-200 + i * 50, 260, BMX.RestHeight(cfg) + 1), Angle(0, 90, 0))
        put(i, ctx.ground + Vector(-200 + i * 50, -260, 20), Angle(0, 0, 90))
        put(i, ctx.ground + Vector(-200 + i * 50, 420, 200 + i * 20), Angle(i * 40, i * 25, i * 60))
    end
    ctx:wait(1)     -- the drops land and the tumbling starts

    local rate, cpu, stepc, ref = measure(4)
    BMX.PhysicsStep = step
    ctx:log(string.format("one bike: %.1f ticks/s, CPU %.2f ms/tick (BMX step %.2f)",
        aloneRate, aloneCpu * 1000, aloneStep * 1000))
    ctx:log(string.format("%d bikes: %.1f ticks/s of %.0f, CPU %.2f ms/tick (BMX step %.2f) of a %.2f ms tick",
        #made + 1, rate, 1 / tick, cpu * 1000, stepc * 1000, tick * 1000))
    ctx:log(string.format("bikes' code / reference job: %.2f with 25 (reference %.3f ms/tick), %.2f with one",
        stepc / math.max(ref, 1e-9), ref * 1000, aloneStep / math.max(aloneRef, 1e-9)))
    ctx:ok(#made == 24, "all 24 extra bikes spawned")
    ctx:ok(stepc > aloneStep, "the crowd's bike code was timed")
    ctx:between(stepc / math.max(ref, 1e-9), 0, CROWD_LIMIT, "the bikes' code per tick, in reference jobs run beside it", "x")

    local bad = 0
    for _, e in ipairs(made) do
        if not IsValid(e) then
            bad = bad + 1
        else
            local p, v = e:GetPos(), e:GetVelocity()
            if p.x ~= p.x or p.z ~= p.z or v.x ~= v.x or v.z ~= v.z then bad = bad + 1 end
        end
    end
    ctx:ok(bad == 0, "every bike in the crowd survived, with finite state (" .. bad .. " bad)")
    ctx:ok(IsValid(ctx.bike:GetDriver()), "the ridden bike's rider is still aboard")
end)

--------------------------------------------------------------------------
-- SLOPES, CURBS, WEDGES AND WALLS (G04, G05, G16)
--
-- Terrain is built out of bmx_test_solid entities carrying hulls (T.Solid), so
-- none of these depends on a map having a ramp where the bike happens to be.
-- It is laid out from the test ground along +x, which findTestGround
-- guarantees is open for ~2,000 units, and it goes when the case does.
--
-- NOT RUN YET. Written against the shim and the other cases by reading them;
-- the offline suite cannot say what VPhysics's hull does when a wheel box
-- meets a corner, which is half of what these measure. The bands are wide and
-- the first CI run is expected to move some of them.
--------------------------------------------------------------------------
local function hull(pts2d, y0, y1)
    local h = {}
    for _, p in ipairs(pts2d) do
        h[#h + 1] = Vector(p[1], y0, p[2])
        h[#h + 1] = Vector(p[1], y1, p[2])
    end
    return h
end

local function boxHull(x0, x1, z0, z1)
    return hull({ { x0, z0 }, { x1, z0 }, { x1, z1 }, { x0, z1 } }, -300, 300)
end

-- A slope rising toward +x from the ground at x0, `deg` degrees, `len` long.
local function slopeHull(g, x0, len, deg)
    local rise = len * math.tan(math.rad(deg))
    return hull({ { x0, g.z - 8 }, { x0 + len, g.z - 8 }, { x0 + len, g.z + rise },
                  { x0, g.z } }, -300, 300)
end

local function ignoring(ctx)
    return { ctx.bike, ctx.bike:GetPod(), ctx.bike:GetDriver() }
end

local function surfaceAt(ctx, x, y)
    return util.TraceLine({
        start = Vector(x, y, ctx.ground.z + 500), endpos = Vector(x, y, ctx.ground.z - 50),
        filter = ignoring(ctx), mask = MASK_SOLID })
end

-- Hold the bike on a slope and measure what it does. `deg` is the slope;
-- `downhill` faces it down the fall line. Returns drift (units) and RMS speed
-- (u/s) over `seconds`, after a settling second and a half.
--
-- THE FRONT BRAKE (inp.brakeFront), not the rear: below walking pace the rear
-- key is the paddle-backwards key and lets go of the brake (sv_physics.lua,
-- drivetrain). And a front-only hold has a limit that depends on which way
-- the bike faces -- uphill the weight is on the rear -- so the steep hold is
-- done facing downhill, where the front carries it.
local function heldOnSlope(ctx, deg, downhill, seconds)
    local g = ctx.ground
    local x0 = g.x + 300
    local len = 400
    local slope = T.Solid(ctx, { slopeHull(g, x0, len, deg) })
    ctx:wait(0.3)
    local tr = surfaceAt(ctx, x0 + len * 0.5, g.y)
    if not ctx:ok(tr.Hit and math.abs(tr.HitNormal.z - math.cos(math.rad(deg))) < 0.05,
                  string.format("found the %d degree slope under the start (normal z %.3f)",
                      deg, tr.HitNormal.z)) then
        SafeRemoveEntity(slope)
        return nil
    end
    ctx:input({ brakeFront = 1 })
    local rest = BMX.RestHeight(ctx.cfg)
    putBike(ctx, tr.HitPos + tr.HitNormal * rest,
        Angle(downhill and deg or -deg, downhill and 180 or 0, 0))
    ctx:wait(1.5)

    local p0 = ctx.bike:GetPos()
    local sum, n, t0 = 0, 0, CurTime()
    ctx:waitUntil(function()
        -- HORIZONTAL speed. A bike held still on its suspension still reads a
        -- steady ~9.0 u/s on the physics object -- one tick of gravity, 600/66 =
        -- 9.1, the vertical part of the solver's per-tick correction -- on every
        -- bike and every slope (CI 2663 and 1004: 9.02 .. 9.06 everywhere).
        -- That is jitter, not creep. Creep is motion along the ground, and on a
        -- 5 to 20 degree slope that is nearly all horizontal.
        local vel = ctx.bike:GetPhysicsObject():GetVelocity()
        local v = math.sqrt(vel.x * vel.x + vel.y * vel.y)
        sum, n = sum + v * v, n + 1
        return CurTime() - t0 >= seconds
    end, seconds + 5, "the hold")
    local drift = (ctx.bike:GetPos() - p0):Length()
    local rms = n > 0 and math.sqrt(sum / n) or 0
    SafeRemoveEntity(slope)
    return drift, rms
end

-- (Was wip, CI a326eb6: facing up 10 degrees it crept 6-35 u in 10 s, facing
-- down 20 degrees 80-500 u. Two things, both measured on a real server: the
-- locked tyre settled into a steady slide at 7 / 13 u/s, above the speed the
-- stick-slip anchor catches at (Wheel.brakeStickSpeed now catches a braked
-- wheel from 24 u/s); and once caught the anchor's spring, sized on the 9-19
-- kg the patch feels, swung the whole bike on it at 1-3 u/s for three seconds
-- (sv_physics.lua 7d bleeds the mass centre's motion while a brake holds it).
-- 10/10 on all six bikes, drift 0.00-0.07 u.)
T.Case("holds_on_slope", { timeout = 60,
    desc = "front brake held on 5, 10 degrees (facing up) and 20 (facing down), the bike does not creep" },
function(ctx)
    for _, c in ipairs({ { 5, false }, { 10, false }, { 20, true } }) do
        local drift, rms = heldOnSlope(ctx, c[1], c[2], 10)
        if drift then
            local label = c[1] .. " degrees " .. (c[2] and "facing down" or "facing up")
            ctx:between(drift, 0, 1.5, label .. ": drift in 10 s", "u")
            ctx:between(rms, 0, 0.5, label .. ": RMS speed while held", "u/s")
        end
    end
end)

T.Case("parked_on_slope", { rider = false, timeout = 110,
    desc = "a riderless bike on its kickstand on a 10 degree slope does not move in 60 s" },
function(ctx)
    local g = ctx.ground
    local x0, len, deg = g.x + 300, 400, 10
    local slope = T.Solid(ctx, { slopeHull(g, x0, len, deg) })
    ctx:wait(0.3)
    local tr = surfaceAt(ctx, x0 + len * 0.5, g.y)
    if not ctx:ok(tr.Hit, "found the slope under the start") then return end
    putBike(ctx, tr.HitPos + tr.HitNormal * BMX.RestHeight(ctx.cfg), Angle(-deg, 0, 0))
    ctx:wait(3)
    local p0 = ctx.bike:GetPos()
    ctx:wait(60)
    ctx:between((ctx.bike:GetPos() - p0):Length(), 0, 1, "drift in 60 s", "u")
    ctx:ok(ctx.bike.st.onStand, "still on its stand")
    SafeRemoveEntity(slope)
end)

T.Case("rolls_on_gentle_slope", { timeout = 25,
    desc = "no brake on 2 degrees: the bike rolls and picks up speed (no stiction on a free wheel)" },
function(ctx)
    local g = ctx.ground
    local x0, len, deg = g.x + 300, 600, 2
    T.Solid(ctx, { slopeHull(g, x0, len, deg) })
    ctx:wait(0.3)
    local tr = surfaceAt(ctx, x0 + len - 150, g.y)
    if not ctx:ok(tr.Hit, "found the slope under the start") then return end
    ctx:input({})
    putBike(ctx, tr.HitPos + tr.HitNormal * BMX.RestHeight(ctx.cfg), Angle(deg, 180, 0))
    local top = 0
    ctx:waitUntil(function()
        top = math.max(top, ctx.bike.st.speed)
        return top > 25
    end, 6, "the bike to roll off down 2 degrees")
    ctx:between(top, 15, 200, "speed reached rolling down 2 degrees", "u/s")
end)

-- The sweep cases run with bmx_wheel_sweep on for their own length, and
-- teardown gives it back whatever happens (T.ConVar).
local function sweepOn(ctx) T.ConVar(ctx, "bmx_wheel_sweep", 1) end

-- How far into a face the strut is pushed by it, at most, over a run: the
-- obstacle contact's depth. It is the chassis's compliance against the face,
-- bounded by the strut's travel; hitting the bump stop is the failure.
local function faceDepth(ctx)
    local worst = 0
    for _, w in ipairs(ctx.bike.wheels) do
        if w.obstacle then worst = math.max(worst, w.obstacle.depth) end
    end
    return worst
end

-- Ride at `speed` u/s from `from` along +x with a light throttle, watching.
local function rideAt(ctx, from, speed, throttle, seconds, each)
    ctx:input({ throttle = throttle or 0.3 })
    putBike(ctx, Vector(from, ctx.ground.y, ctx.ground.z + BMX.RestHeight(ctx.cfg)),
        Angle(0, 0, 0), Vector(speed, 0, 0))
    local t0 = CurTime()
    ctx:waitUntil(function()
        if each then each() end
        return CurTime() - t0 >= seconds
    end, seconds + 5, "the ride")
end

T.Case("rides_up_wedge_45", { timeout = 30,
    desc = "sweep on: into a 45 degree wedge at speed, the bike goes up it and over, and the face never bottoms the strut" },
function(ctx)
    sweepOn(ctx)
    local g = ctx.ground
    local xa, rise = g.x + 500, 30
    -- ramp, then a plateau to land on. 700 u of it: a bike that keeps its
    -- speed over the lip (no phantom wall under it, BMX.SweepContact's
    -- floorAt) is 320-370 u past the foot after 3.5 s, and a 330 u plateau
    -- had it falling off the far end when it was measured (30.2 u up).
    T.Solid(ctx, { hull({ { xa, g.z - 8 }, { xa + 700, g.z - 8 }, { xa + 700, g.z + rise },
                          { xa + rise, g.z + rise }, { xa, g.z } }, -300, 300) })
    ctx:wait(0.3)
    local worst = 0
    rideAt(ctx, xa - 320, 240, 1, 3.5, function() worst = math.max(worst, faceDepth(ctx)) end)
    local travel = ctx.cfg.Wheel.restLength
    ctx:log(string.format("deepest face contact %.2f u of %.1f travel", worst, travel))
    ctx:between(worst, 0, travel, "deepest the ramp face pushed a strut (bump stop = the travel)", "u")
    ctx:ok(ctx.bike:GetPos().x > xa + rise + 10, "it went up and over: x = " .. math.floor(ctx.bike:GetPos().x))
    ctx:between(ctx.bike:GetPos().z - g.z, rise, rise + 40, "on the plateau", "u")
    ctx:ok(IsValid(ctx.bike:GetDriver()), "rider still aboard")
end)

-- (Was wip, CI a326eb6: on its side at the bottom on every bike. Passing on
-- main since the riding-into-things work (04141d0, d2d700d: the hard stop and
-- the ramp foot) and the landing assist's limit: 10/10 stock and on every
-- other bike, real server, 2026-10-08; @road with the edge contact, below.)
T.Case("rolls_in_to_quarter", { timeout = 30,
    desc = "sweep on: dropping in down a 75 degree quarter pipe and riding out of it" },
function(ctx)
    sweepOn(ctx)
    local g = ctx.ground
    local R, top = 100, math.rad(75)
    local xb = g.x + 800                   -- where the curve meets the floor
    local pts, hulls = {}, {}
    for i = 0, 6 do
        local a = top * i / 6
        pts[#pts + 1] = { xb - R * math.sin(a), g.z + R * (1 - math.cos(a)) }
    end
    for i = 1, #pts - 1 do
        local a, b = pts[i + 1], pts[i]           -- a: higher, further back
        hulls[#hulls + 1] = hull({ a, b, { b[1], g.z - 8 }, { a[1], g.z - 8 } }, -300, 300)
    end
    local xt, zt = pts[#pts][1], pts[#pts][2]
    hulls[#hulls + 1] = hull({ { xt - 240, g.z - 8 }, { xt, g.z - 8 }, { xt, zt }, { xt - 240, zt } }, -300, 300)
    T.Solid(ctx, hulls)
    ctx:wait(0.3)

    ctx:input({})
    putBike(ctx, Vector(xt - 100, g.y, zt + BMX.RestHeight(ctx.cfg) + 1), Angle(0, 0, 0), Vector(120, 0, 0))
    local out = ctx:waitUntil(function()
        return ctx.bike.st.grounded and ctx.bike:GetPos().x > xb + 60
            and ctx.bike:GetPos().z < g.z + BMX.RestHeight(ctx.cfg) + 6
    end, 8, "the bike to ride out onto the floor")
    ctx:ok(out, "rode out of the transition onto the floor")
    ctx:ok(IsValid(ctx.bike:GetDriver()), "rider still aboard")
    ctx:between(math.deg(math.abs(ctx.bike.st.roll or 0)), 0, 30, "roll on the way out", "deg")
end)

T.Case("into_a_wall_stops", { timeout = 25,
    desc = "sweep on: 10 mph into a wall, the tyre stops at it and is neither driven up it nor thrown by it" },
function(ctx)
    sweepOn(ctx)
    local g = ctx.ground
    local xa = g.x + 500
    T.Solid(ctx, { boxHull(xa, xa + 60, g.z - 8, g.z + 120) })
    ctx:wait(0.3)
    local WC = ctx.cfg.Wheel
    local reach = WC.wheelbase * 0.5 + WC.radius        -- origin to front of the front tyre
    local deepest, vz = 0, -math.huge
    rideAt(ctx, xa - 260, 176, 0, 3, function()
        deepest = math.max(deepest, ctx.bike:GetPos().x + reach - xa)
        vz = math.max(vz, ctx.bike:GetPhysicsObject():GetVelocity().z)
    end)
    ctx:log(string.format("front of the tyre %.1f u past the face at most; fastest up %.0f u/s", deepest, vz))
    ctx:between(deepest, -1e9, 4, "how far the front of the tyre went past the face", "u")
    ctx:between(vz, -1e9, 120, "fastest the bike went UP off the wall", "u/s")
    ctx:between(ctx.bike.st.speed, 0, 40, "speed after hitting it", "u/s")
end)

T.Case("climbs_curb_slow", { timeout = 25,
    desc = "sweep on: at 3 mph both wheels climb a curb of 0.4 of the wheel's radius" },
function(ctx)
    sweepOn(ctx)
    local g = ctx.ground
    local WC = ctx.cfg.Wheel
    -- 0.4 of the radius is what a tyre rolls onto (docs/goals/G16: the goal
    -- document's "8 u" is 0.8 of a 20 inch tyre's 10 u radius). It scales
    -- with the bike: the mini's curb is lower.
    local h = 0.4 * WC.radius
    local xa = g.x + 500
    T.Solid(ctx, { boxHull(xa, xa + 300, g.z - 8, g.z + h) })
    ctx:wait(0.3)
    -- MEASURED WHEN THE REAR WHEEL IS UP, NOT AT A FIXED TIME. At 3 mph (53 u/s)
    -- from 200 u back the bikes arrive at the curb at different moments (a
    -- 4.5 s clock left the long ones short of it, x = -8, CI a326eb6; a 7 s clock
    -- left the stock bike off the far end of the 300 u curb, ride height 7.1 =
    -- the floor again, CI a0ad944). So it rides until the rear wheel is 10 u
    -- onto the curb, and reads the height a quarter second later. And at
    -- THROTTLE 0.5, not 0.2: the mini, the fixie and the 112 kg city bike
    -- stalled against the edge on 0.2 with the front up and the rear not
    -- (x = -1, 1; CI 2649522): the wheel that climbs needs drive torque. The
    -- approach is still the 53 u/s the case is named for.
    -- THE LONG-TRAVEL BIKES GET ALL OF IT, which is what W gives a rider (sv_input.lua). Their
    -- suspension takes the push out of the climb, and at half of it whether the rear wheel got up
    -- was luck: the high pivot 4 rides in 15, on 1 it and the three others 15 in 15 (a real
    -- server, 2026-12-25). Every other bike is still held to half.
    rideAt(ctx, xa - 200, 53, WC.restLength >= 14 and 1 or 0.5, 0)
    ctx:waitUntil(function() return ctx.bike:GetPos().x - WC.wheelbase * 0.5 > xa + 10 end, 9,
        "the rear wheel to get onto the curb")
    ctx:wait(0.25)
    local pos = ctx.bike:GetPos()
    local f, r = ctx:wheels()
    ctx:ok(pos.x - WC.wheelbase * 0.5 > xa + 4, "the REAR wheel is over the edge too: x = " .. math.floor(pos.x))
    ctx:between(pos.z - g.z, BMX.RestHeight(ctx.cfg) + h - 1.5, BMX.RestHeight(ctx.cfg) + h + 2,
        "ride height on top of the curb", "u")
    ctx:ok(f.onGround and r.onGround, "both wheels down")
    ctx:ok(IsValid(ctx.bike:GetDriver()), "rider still aboard")
end)

T.Case("stops_at_step_then_manuals_up", { timeout = 40,
    desc = "sweep on: a step of 1.6 radii stops the front wheel at 3 mph; a manual lifts the front" },
function(ctx)
    sweepOn(ctx)
    local g = ctx.ground
    local WC = ctx.cfg.Wheel
    local xa = g.x + 500
    T.Solid(ctx, { boxHull(xa, xa + 300, g.z - 8, g.z + 1.6 * WC.radius) })
    ctx:wait(0.3)
    local reach = WC.wheelbase * 0.5 + WC.radius
    local deepest = 0
    rideAt(ctx, xa - 150, 53, 0.2, 3, function()
        deepest = math.max(deepest, ctx.bike:GetPos().x + reach - xa)
    end)
    ctx:log(string.format("front of the tyre %.1f u past the face at most", deepest))
    ctx:between(deepest, -1e9, 4, "the front tyre stopped at the step", "u")
    ctx:between(ctx.bike.st.speed, 0, 15, "and the bike with it", "u/s")

    -- The manual (weight back under power, as the wheelie case does it).
    ctx:input({ throttle = 1, pitch = 1 })
    local lifted = ctx:waitUntil(function()
        local f = ctx:wheels()
        return not f.onGround
    end, 4, "the front wheel to lift")
    ctx:ok(lifted, "a manual gets the front wheel off the ground at the step")
    ctx:ok(IsValid(ctx.bike:GetDriver()), "rider still aboard")
end)

T.Case("curb_no_pop", { timeout = 25,
    desc = "sweep on: a curb at 10 mph does not pop the chassis (vertical acceleration under 3 g over 50 ms)" },
function(ctx)
    sweepOn(ctx)
    local g = ctx.ground
    local WC = ctx.cfg.Wheel
    local xa = g.x + 500
    T.Solid(ctx, { boxHull(xa, xa + 300, g.z - 8, g.z + 0.4 * WC.radius) })
    ctx:wait(0.3)
    -- Vertical acceleration over a 50 ms window rather than tick to tick: a
    -- tick-to-tick difference of a velocity that VPhysics resolves in steps
    -- reads every contact as a spike. The window is the figure a rider feels.
    local WINDOW = 0.05
    local hist, peak = {}, 0
    rideAt(ctx, xa - 220, 176, 0.3, 2.5, function()
        local now = CurTime()
        local vz = ctx.bike:GetPhysicsObject():GetVelocity().z
        hist[#hist + 1] = { now, vz }
        while #hist > 1 and now - hist[2][1] >= WINDOW do table.remove(hist, 1) end
        if #hist > 1 and now - hist[1][1] >= WINDOW * 0.8 then
            peak = math.max(peak, math.abs(vz - hist[1][2]) / (now - hist[1][1]))
        end
    end)
    ctx:log(string.format("peak vertical acceleration %.0f u/s^2 (%.2f g)", peak, peak / 600))
    ctx:between(peak, 0, 3 * 600, "peak vertical acceleration over 50 ms", "u/s^2")
    ctx:ok(IsValid(ctx.bike:GetDriver()), "rider still aboard")
end)

--------------------------------------------------------------------------
-- RIDING INTO THINGS (Crash.impactSoak, the landing assist's limit, the
-- strut's first contact). A rider: "when I drive into a post/goal or bump
-- with the bike the bike freaks out and does some weird physics thing and
-- flings sometimes or clips through the floor". Measured here before the
-- fix, over 66 runs of these shapes: 9 riders thrown, 10 bikes tipped, 14
-- flung (a 12-unit pole at 300 u/s: up at 115 u/s, the mass centre 12.5
-- units, 770 deg/s over the bars).
--------------------------------------------------------------------------

-- One run at `obstacle`: from 420 u back at `speed`, `y` to the side, the
-- wheels already turning at road speed and nothing kept from the last run.
-- Returns the worst upward speed and mass centre rise near it, and whether
-- the rider is still aboard and upright 2.5 s on.
--
-- A FRESH BIKE EVERY RIDE. Teleported, a bike carries the last ride's state
-- (air mode, a landing's recovery window, the wheels' spin) into the next, and
-- rides over the same 12-unit hump came out anywhere from level to a 37 degree
-- wheelie for it. No rider arrives at a bump like that.
local function rideInto(ctx, xa, y, speed)
    local g = ctx.ground
    local old = ctx.bike
    if IsValid(ctx.bot) and IsValid(ctx.bot:GetVehicle()) then ctx.bot:ExitVehicle() end
    local b = ents.Create(old:GetClass())
    b:SetPos(Vector(xa - 420, g.y + y, g.z + BMX.RestHeight(ctx.cfg) + 0.5))
    b:SetAngles(Angle(0, 0, 0))
    b:Spawn()
    b:Activate()
    SafeRemoveEntity(old)
    ctx.bike = b
    if IsValid(ctx.bot) then
        ctx.bot:SetPos(Vector(xa - 600, g.y - 200, g.z + 8))
        ctx.bot:EnterVehicle(b:GetPod())
    end
    ctx:wait(0.3)
    ctx:input({ throttle = 0.5 })
    putBike(ctx, Vector(xa - 420, g.y + y, g.z + BMX.RestHeight(ctx.cfg)), Angle(0, 0, 0),
        Vector(speed, 0, 0))
    for _, w in ipairs(b.wheels) do
        w.omega = speed / w:WheelConfig(b:Cfg()).radius
        w.lastComp, w.anchor = nil, nil
    end
    local phys = b:GetPhysicsObject()
    local crashed
    hook.Add("BMX_Crashed", "bmx_test_rideinto", function(ent, ply, reason)
        if ent == b and not crashed then
            crashed = string.format("%s at %.0f u/s, x %.0f past it", tostring(reason), ent.st and ent.st.speed or -1, ent:GetPos().x - xa)
        end
    end)
    ctx:waitUntil(function() return b:GetPos().x > xa - 110 end, 6, "the approach")
    local com0 = phys:LocalToWorld(phys:GetMassCenter()).z
    local up, rise, t0 = -math.huge, -math.huge, CurTime()
    ctx:waitUntil(function()
        up = math.max(up, phys:GetVelocity().z)
        rise = math.max(rise, phys:LocalToWorld(phys:GetMassCenter()).z - com0)
        return CurTime() - t0 > 2.5
    end, 5, "the ride past it")
    -- Judged once it has settled: a bike coming down off a hump onto its rear
    -- wheel is nose-up for a moment, and that is a landing, not a fall. STILL
    -- PEDALLING through it: a rider who lets go of everything on a bike that
    -- has stalled on top of a 45-degree hump falls over with it standing
    -- still (2 rides in 150), which is not the bump's doing.
    ctx:wait(1.0)
    ctx:input({})
    local upright = math.abs(b.st.roll or 0) < math.rad(30) and math.abs(b.st.pitch or 0) < math.rad(30)
    hook.Remove("BMX_Crashed", "bmx_test_rideinto")
    ctx:log(string.format("  %d u/s at %d: roll %.0f, pitch %.0f, rider %s%s", speed, y,
        math.deg(b.st.roll or 0), math.deg(b.st.pitch or 0), IsValid(b:GetDriver()) and "aboard" or "off",
        crashed and (" (thrown: " .. crashed .. ")") or ""))
    return up, rise, IsValid(b:GetDriver()) and upright
end

T.Case("into_a_post", { timeout = 60,
    desc = "a 12-unit pole, head-on and grazed at 150 and 300 u/s: the bike stops or glances off, not flung" },
function(ctx)
    local g = ctx.ground
    local xa = g.x + 400
    local pole = railProp(ctx, "models/hunter/blocks/cube025x2x025.mdl", Vector(xa + 6, g.y, g.z + 48), Angle(0, 0, 90))
    local lo, hi = pole:WorldSpaceAABB()
    pole:SetPos(pole:GetPos() + Vector(xa - lo.x, g.y - (lo.y + hi.y) * 0.5, g.z - lo.z))
    if IsValid(pole:GetPhysicsObject()) then pole:GetPhysicsObject():SetPos(pole:GetPos()) end
    ctx:wait(0.1)
    for _, run in ipairs({ { 0, 300 }, { 0, 150 }, { 8, 300 }, { -8, 150 } }) do
        local up, rise, ok = rideInto(ctx, xa, run[1], run[2])
        local label = string.format("%d u/s, %d u to the side", run[2], run[1])
        ctx:log(string.format("%s: up %.0f u/s, mass centre up %.1f", label, up, rise))
        ctx:between(up, -1e9, 70, label .. ": fastest the bike went up", "u/s")
        ctx:between(rise, -1e9, 8, label .. ": highest the mass centre went", "u")
        ctx:ok(ok, label .. ": rider aboard and the bike upright after")
    end
    SafeRemoveEntity(pole)
end)

T.Case("into_a_crossbar", { timeout = 40,
    desc = "a goal's crossbar at bar height, at 150 and 300 u/s: the bike stops under it, not flung" },
function(ctx)
    local g = ctx.ground
    local xa = g.x + 400
    local bar = railProp(ctx, "models/hunter/blocks/cube025x8x025.mdl", Vector(xa + 6, g.y, g.z + 51), Angle(0, 0, 0))
    local lo = bar:WorldSpaceAABB()
    bar:SetPos(bar:GetPos() + Vector(xa - lo.x, 0, g.z + 45 - lo.z))
    if IsValid(bar:GetPhysicsObject()) then bar:GetPhysicsObject():SetPos(bar:GetPos()) end
    ctx:wait(0.1)
    for _, speed in ipairs({ 300, 150 }) do
        local up, rise, ok = rideInto(ctx, xa, 0, speed)
        ctx:log(string.format("%d u/s: up %.0f u/s, mass centre up %.1f", speed, up, rise))
        ctx:between(up, -1e9, 70, speed .. " u/s: fastest the bike went up", "u/s")
        ctx:between(rise, -1e9, 8, speed .. " u/s: highest the mass centre went", "u")
        ctx:ok(ok, speed .. " u/s: rider aboard and the bike upright after")
    end
    SafeRemoveEntity(bar)
end)

T.Case("over_bumps", { timeout = 100,
    desc = "an 8-unit speed bump and an 18-unit, 40 degree hump at 300 u/s, 12 and 18-unit humps at 150: ridden over, rider aboard" },
function(ctx)
    local g = ctx.ground
    local xa = g.x + 400
    -- {base width, height, top width, speed}. The 18-unit hump at 150 is the
    -- hard one: its top is shorter than the bike, so the front drops down the
    -- far face while the rear still climbs, and a rider who never leaned back
    -- went over the bars one ride in ten until Crash.noseGuardStart (0 in 40).
    for _, s in ipairs({ { 50, 8, 20, 300 }, { 40, 12, 12, 150 }, { 60, 18, 20, 300 }, { 60, 18, 20, 150 } }) do
        local w, h, top = s[1], s[2], s[3]
        local inset = (w - top) / 2
        T.Solid(ctx, { hull({ { xa, g.z - 2 }, { xa + w, g.z - 2 },
            { xa + w - inset, g.z + h }, { xa + inset, g.z + h } }, -300, 300) })
        ctx:wait(0.3)
        local _, _, ok = rideInto(ctx, xa, 0, s[4])
        ctx:ok(ok, string.format("%d-unit bump at %d u/s: rider aboard and the bike upright after", h, s[4]))
        for _, e in ipairs(ctx.solids or {}) do SafeRemoveEntity(e) end
        ctx.solids = {}
        ctx:wait(0.2)
    end
end)

--------------------------------------------------------------------------
-- A KERB THAT IS AN ENTITY (petopia_bmx_fall's planting beds and pier
-- plinths, bmx_city_solid): a 20 u bed with a lamp post standing in it, one
-- frozen multi-convex body of 50,000 kg -- the city's own recipe, material
-- set BEFORE the freeze. Built the other way round the engine thaws the body
-- while IsMotionEnabled() still says false, and a bike pushed it 3-6 u per
-- ride and rode into it, wheels sunk in the kerb (tests/test_frozen_solids.lua).
-- Ridden at it square at 50, 100 and 200 u/s, three times each, a fresh bike
-- every ride: it stops at the kerb (or climbs onto it), nothing of the bike's
-- -- tyre or hull -- ends up inside it, and the kerb does not move.
--------------------------------------------------------------------------
T.Case("into_a_kerb_solid", { timeout = 90,
    desc = "a 20 u planting-bed kerb (a frozen entity solid, as the city builds it) at 50/100/200 u/s: stops or climbs, never sinks in, the kerb never moves" },
function(ctx)
    local g = ctx.ground
    local xa, depth, h = g.x + 400, 84, 20
    local kerb = T.Solid(ctx, {
        boxHull(xa, xa + depth, g.z, g.z + h),
        hull({ { xa + 32, g.z + h }, { xa + 52, g.z + h }, { xa + 52, g.z + 440 }, { xa + 32, g.z + 440 } }, -10, 10),
    })
    if not IsValid(kerb) then return end
    local kp = kerb:GetPhysicsObject()
    if IsValid(kp) then kp:SetMass(50000) kp:EnableMotion(false) kp:Sleep() end
    local home = kerb:GetPos()
    ctx:wait(0.3)
    local lo = Vector(xa, g.y - 300, g.z)
    local hi = Vector(xa + depth, g.y + 300, g.z + h)
    local function inside(p)
        return math.min(p.x - lo.x, hi.x - p.x, p.y - lo.y, hi.y - p.y, p.z - lo.z, hi.z - p.z)
    end
    for _, speed in ipairs({ 50, 100, 200 }) do
        for run = 1, 3 do
            local y = (run - 2) * 8
            local old = ctx.bike
            if IsValid(ctx.bot) and IsValid(ctx.bot:GetVehicle()) then ctx.bot:ExitVehicle() end
            local b = ents.Create(old:GetClass())
            b:SetPos(Vector(xa - 160, g.y + y, g.z + BMX.RestHeight(ctx.cfg) + 0.5))
            b:SetAngles(Angle(0, 0, 0))
            b:Spawn()
            b:Activate()
            SafeRemoveEntity(old)
            ctx.bike = b
            if IsValid(ctx.bot) then
                ctx.bot:SetPos(Vector(xa - 400, g.y - 200, g.z + 8))
                ctx.bot:EnterVehicle(b:GetPod())
            end
            ctx:wait(0.3)
            ctx:input({})
            putBike(ctx, Vector(xa - 160, g.y + y, g.z + BMX.RestHeight(ctx.cfg)), Angle(0, 0, 0),
                Vector(speed, 0, 0))
            for _, w in ipairs(b.wheels) do
                w.omega = speed / w:WheelConfig(b:Cfg()).radius
                w.lastComp, w.anchor = nil, nil
            end
            local cfg = b:Cfg()
            local reach = cfg.Wheel.wheelbase * 0.5 + cfg.Wheel.radius
            local worst, what, moved, t0, far, pressing = -math.huge, "", 0, CurTime(), -math.huge, false
            ctx:waitUntil(function()
                if not IsValid(b) then return true end
                -- coasting in at the case's speed, then pedalling INTO it: a
                -- rider pressing on at walking pace is what pushed the thawed
                -- kerbs away
                far = math.max(far, b:GetPos().x + reach - xa)
                if not pressing and far > -10 then pressing = true ctx:input({ throttle = 0.4 }) end
                local fwd, up = b:GetForward(), b:GetUp()
                for _, w in ipairs(b.wheels) do
                    local r = w:WheelConfig(cfg).radius
                    local axle = b:LocalToWorld(w:VisualOffset(cfg))
                    for i = 0, 15 do
                        local a = i / 16 * math.pi * 2
                        local d = inside(axle + fwd * (math.cos(a) * r) + up * (math.sin(a) * r))
                        if d > worst then worst, what = d, "tyre" end
                    end
                end
                for bi, box in ipairs(BMX.CollisionBoxes(cfg)) do
                    for _, cx in ipairs({ box[1].x, box[2].x }) do
                        for _, cy in ipairs({ box[1].y, box[2].y }) do
                            for _, cz in ipairs({ box[1].z, box[2].z }) do
                                local d = inside(b:LocalToWorld(Vector(cx, cy, cz)))
                                if d > worst then worst, what = d, "hull box " .. bi end
                            end
                        end
                    end
                end
                if IsValid(kerb) then moved = math.max(moved, kerb:GetPos():Distance(home)) end
                return CurTime() - t0 > 3
            end, 6, "the ride into the kerb")
            ctx:input({})
            local label = string.format("%d u/s, %d u to the side", speed, y)
            local up = IsValid(b) and math.abs(b.st.roll or 0) < math.rad(30) and math.abs(b.st.pitch or 0) < math.rad(30)
            ctx:log(string.format("%s: deepest %.1f u inside the kerb (%s), kerb moved %.2f u, tyre front got to x %.0f, rider %s",
                label, math.max(worst, 0), what, moved, far,
                IsValid(b) and IsValid(b:GetDriver()) and "aboard" or "off"))
            ctx:between(math.max(worst, 0), 0, 3, label .. ": deepest any tyre or hull point went into the kerb", "u")
            ctx:between(moved, 0, 0.05, label .. ": how far the kerb moved", "u")
            ctx:ok(IsValid(b) and IsValid(b:GetDriver()) and up, label .. ": rider aboard and the bike upright")
            -- and it got there: the front of the tyre at the face (or past it,
            -- up on top), not held up short by something else on the ground
            ctx:ok(far > -6, label .. ": the bike reached the kerb (front of the tyre got to x " .. math.floor(far) .. ")")
        end
    end
end)

--------------------------------------------------------------------------
-- THE OTHER SHIPPED BIKES, held to the same bands.
--
-- The cruiser and the mini are the stock bike with other geometry (see
-- sh_bikes.lua), so every case about riding is run again on each, unchanged:
-- "<case>@cruiser", "<case>@mini". A case that only passes on the bike it was
-- written against was measuring the stock bike's numbers rather than the
-- behaviour, and these are what find out.
--------------------------------------------------------------------------
-- The trail bike and the four downhill bikes are held to them too: numbers moved, no code of
-- their own. The first run of three of them on a real server (2026-12-25) found what the
-- offline plant could not, and the Downhill Bike had been on the Workshop without one.
for _, bike in ipairs({ "cruiser", "mini", "road", "fixie", "city", "trail", "dh", "twinlink", "fourbar", "highpivot" }) do
    for _, name in ipairs({ "rest", "parked_on_stand", "fallen_is_picked_up",
                            "accelerate", "brake_locks", "lean_steers",
                            "lean_tracks_target", "bunny_hop", "wheelie",
                            "stoppie", "air_mode", "crash_ejects",
                            "grind_pipe", "grind_ledge",
                            "holds_on_slope", "parked_on_slope",
                            "rolls_on_gentle_slope", "rides_up_wedge_45",
                            "rolls_in_to_quarter", "into_a_wall_stops",
                            "climbs_curb_slow", "stops_at_step_then_manuals_up",
                            "curb_no_pop" }) do
        -- (wheelie@city was wip, CI 1004: the city bike's front never came up
        -- under power -- its weight 24 u ahead of the rear axle is 1.8x the BMX's
        -- moment, against the BMX's yank; it has its own Pitch.torque now,
        -- sh_bikes.lua, 10/10. holds_on_slope and rolls_in_to_quarter: as their
        -- base cases, above.)
        --
        -- (rides_up_wedge_45 on the mini, road and fixie was wip: they stalled on
        -- the wedge's top edge. Two fixes, 2026-10-08: a wheel rolling into the
        -- face it found is turned up it (Crash.sweepRampKeep), and a wheel at a
        -- convex edge touches the EDGE, not the plane past it (sv_wheel.lua,
        -- BMX.EdgeDiscContact), which had kicked the wheel at full travel.
        -- rolls_in_to_quarter@road was wip, 25/30: the rear strut's ray met the
        -- deck past the lip as a plane and threw the bike over -- the same edge
        -- fix. Each 9-10/10 on a real server, the cruiser and stock still 10/10.)
        T.Variant(name, bike, {})
    end
end

--------------------------------------------------------------------------
-- THE PARK PIECES (sh_park.lua, bmx_park_piece), on the real engine.
--
-- Everything above builds its terrain from T.Solid hulls written out by hand,
-- or leans on a prop the map happens to have. These two stand a real park
-- piece on the test ground, so a quarter pipe and a rail are measured as the
-- game ships them: the generator's own convex hulls in a real
-- PhysicsInitMultiConvex, the rail's own grind tag to aim at. The goal
-- (G27) is that G05, G06 and G16 cases build their terrain from these.
--------------------------------------------------------------------------

-- A park piece for one case, removed with it (teardown clears ctx.solids).
local function parkPiece(ctx, shape, params, pos, yaw)
    local e, why = BMX.Park.Place(nil, shape, params, pos, Angle(0, yaw or 0, 0))
    if not ctx:ok(e, "the " .. shape .. " was placed: " .. tostring(why)) then return nil end
    ctx.solids = ctx.solids or {}
    ctx.solids[#ctx.solids + 1] = e
    return e
end

T.Case("park_quarterpipe_ride_up", { timeout = 30,
    desc = "sweep on: rolling up a low park quarter pipe at 11 mph the bike climbs it, comes back down onto the floor and is still ridden" },
function(ctx)
    sweepOn(ctx)
    local g = ctx.ground
    local b = BMX.Park.Build("quarterpipe", { 2, 1 })
    local H = 36                                   -- the low quarter pipe's deck height
    local xa = g.x + 600                           -- where the transition leaves the floor
    if not parkPiece(ctx, "quarterpipe", { 2, 1 }, Vector(xa + b.hl, g.y, g.z), 0) then return end
    ctx:wait(0.3)

    local rest = BMX.RestHeight(ctx.cfg)
    local peak = -math.huge
    rideAt(ctx, xa - 280, 190, 0, 4, function()
        peak = math.max(peak, ctx.bike:GetPos().z - g.z)
    end)
    ctx:log(string.format("peak %.1f u over the floor on a %d u quarter pipe (rest height %.1f)", peak, H, rest))
    ctx:between(peak, rest + 0.35 * H, rest + H + 25, "how high up the transition it went", "u")
    -- Down again: on the floor, upright, neither stuck on the curve nor thrown.
    ctx:ok(ctx.bike.st.grounded, "back on its wheels")
    ctx:between(ctx.bike:GetPos().z - g.z, rest - 3, rest + 6, "ride height on the floor again", "u")
    ctx:between(math.deg(math.abs(ctx.bike.st.roll or 0)), 0, 25, "roll after the landing", "deg")
    ctx:ok(IsValid(ctx.bike:GetDriver()), "rider still aboard")
end)

T.Case("park_flat_rail_grind", { timeout = 25,
    desc = "hopping onto a park flat rail along its tag locks into a crank grind and lets go where the rail ends" },
function(ctx)
    ctx:input({})
    ctx:st().grindExitClamped = 0
    local g = ctx.ground
    local b = BMX.Park.Build("flatrail", { 2 })
    local at = Vector(g.x + 500, g.y, g.z)
    if not parkPiece(ctx, "flatrail", { 2 }, at, 0) then return end
    ctx:wait(0.3)

    -- The rail's own tag says where its top is: no guessing a point on a prop.
    local line = BMX.Park.WorldGrind(b, at, 0)[1]
    ctx:log(string.format("rail tag %.0f long, top at +%.0f", line.b.x - line.a.x, line.a.z - g.z))
    launchAt(ctx, Vector(line.a.x + 8, line.a.y, line.a.z), 5, 8, Vector(240, 0, -30))

    local worstUp, worstSide = 0, 0
    local started, ended = watchGrind(ctx, 4, function(gr)
        local c = ctx.bike:LocalToWorld(BMX.GrindCrankPoint(ctx.bike:Cfg()))
        worstUp = math.max(worstUp, math.abs(c.z - gr.point.z))
        worstSide = math.max(worstSide, math.abs(c.y - line.a.y))
    end)
    ctx:ok(started == "crank", "locked into a crank grind: " .. tostring(started))
    if ended then
        ctx:log(string.format("ended by %s after %.2fs", ended.why, ended.t))
        ctx:ok(ended.why == "end", "let go where the rail ends")
        ctx:between(ended.t, 0.2, 3, "grind time along the rail", "s")
    end
    ctx:between(worstUp, 0, 1.5, "chainring kept on the rail's top", "u")
    ctx:between(worstSide, 0, 2.5, "and on its line", "u")
    ctx:ok(IsValid(ctx.bike:GetDriver()), "rider still aboard")
    ctx:ok((ctx:st().grindExitClamped or 0) == 0, "let go without being shoved out of the rail")
end)

-- The street furniture: a peg grind the length of the highest edge of each, the bike
-- on the side with the drop. The offline suite asks the same with the piece's hulls
-- in its traces (tests/test_park.lua); this is the engine's own collision.
for _, it in ipairs({ { "bench", "a park bench's seat" }, { "picnictable", "a picnic table's top" },
        { "jerseybarrier", "a jersey barrier's top" } }) do
    local shape, what = it[1], it[2]
    T.Case("park_" .. shape .. "_grind", { timeout = 25,
        desc = "dropping onto the edge of " .. what .. " along it locks into a peg grind and lets go where it ends" },
    function(ctx)
        ctx:input({})
        ctx:st().grindExitClamped = 0
        local g = ctx.ground
        local b = BMX.Park.Build(shape, { 2 })
        local at = Vector(g.x + 500, g.y, g.z)
        if not parkPiece(ctx, shape, { 2 }, at, 0) then return end
        ctx:wait(0.3)

        local line
        for _, l in ipairs(BMX.Park.WorldGrind(b, at, 0)) do
            if l.a.y < g.y and (not line or l.a.z > line.a.z) then line = l end
        end
        ctx:log(string.format("edge %.0f long, top at +%.0f", line.b.x - line.a.x, line.a.z - g.z))
        launchAt(ctx, Vector(line.a.x + 26, line.a.y - 3, line.a.z), 5, 0, Vector(200, 0, -30))
        local started, ended = watchGrind(ctx, 4)
        ctx:ok(started == "peg", "locked into a peg grind: " .. tostring(started))
        if ended then
            ctx:log(string.format("ended by %s after %.2fs", ended.why, ended.t))
            ctx:ok(ended.why == "end", "let go where the edge ends")
        end
        ctx:ok(IsValid(ctx.bike:GetDriver()), "rider still aboard")
        ctx:ok((ctx:st().grindExitClamped or 0) == 0, "let go without being shoved out of it")
    end)
end

--------------------------------------------------------------------------
-- THE PLATFORM'S PROOF (G22): a vehicle that is not a bike.
--
-- The test cart (sh_bikes.lua) is four wheels, `balance = "none"`, a throttle
-- drive on the rear pair and a front pair steered by a function. This is the
-- same claim the offline suite makes on its own plant, on the real engine: it
-- builds all four wheels, drives forward under throttle, keeps all four on the
-- ground without anything balancing it, and steers by the function the right
-- way round. It exists so that the skateboard (G23) is the SECOND vehicle to
-- depend on the platform, not the first.
--
-- It rides `vehicle = "testcart"`, not `bike =`: `bike` is the stock id for
-- every case that is not a variant, and the suite's own bookkeeping checks it.
-- The bands are wide, as everywhere here: they catch "it does not move" and
-- "it steers the wrong way", not a tuning change.
--------------------------------------------------------------------------
T.Case("test_cart_drives", { vehicle = "testcart", timeout = 30,
    desc = "the 4-wheel test cart (no balance mode) drives forward and steers" },
function(ctx)
    local b = ctx.bike
    ctx:ok(#b.wheels == 4, "four wheels were built from the registration: " .. #b.wheels)
    ctx:ok(b:Bike().balance == "none", "it runs the none balance mode")

    local drive = 0
    for _, w in ipairs(b.wheels) do if w.drive then drive = drive + 1 end end
    ctx:ok(drive == 2, "two of them are drive wheels: " .. drive)

    -- Forward. Measured along the cart's own forward, from where it started.
    local start, fwd = b:GetPos(), b:GetForward()
    local peak, four = 0, 0
    local grounded = ctx:runUntil(8, function()
        local st = ctx:st()
        if st.grounded and st.speed > peak then peak = st.speed end
        local down = 0
        for _, w in ipairs(b.wheels) do if w.onGround then down = down + 1 end end
        if down == 4 then four = four + 1 end
        if ctx.runway > 0 and b:GetPos():Distance(start) > ctx.runway then return true end
        return st.speed > 200
    end, { throttle = 1 })

    ctx:ok(grounded, "the cart stayed on the ground")
    local moved = (b:GetPos() - start):Dot(fwd)
    ctx:log(string.format("moved %.0f units forward, peak %.0f u/s", moved, peak))
    ctx:ok(moved > 150, "it drove FORWARD, not just somewhere")
    ctx:between(peak, 100, 360, "top speed reached", "u/s")
    ctx:ok(four > 20, "all four wheels were on the ground together: " .. four .. " substeps")

    -- Nothing holds it up, and it stays up: roll and pitch small at speed.
    local st = ctx:st()
    ctx:between(math.deg(math.abs(st.roll)), 0, 10, "roll with no balance mode", "deg")
    ctx:between(math.deg(math.abs(st.pitch)), 0, 12, "pitch with no balance mode", "deg")

    -- Steering by function: slow to a gentle speed, then hold "right". The
    -- front wheels must take a positive (right) steer angle, and turning right
    -- DECREASES yaw in Source.
    ctx:runUntil(6, function() return ctx:st().speed < 130 end, { brakeRear = 1 })
    local fl, fr
    for _, w in ipairs(b.wheels) do
        if w.def and w.def.name == "front_l" then fl = w end
        if w.def and w.def.name == "front_r" then fr = w end
    end
    local last, total = b:GetAngles().y, 0
    ctx:runUntil(2, function()
        local y = b:GetAngles().y
        total = total + math.AngleDifference(y, last)
        last = y
        return false
    end, { throttle = 0.4, lean = 1 })
    ctx:log(string.format("right: front steer %+.1f deg, yaw %+.0f deg",
        fl and math.deg(fl.steer) or 0, total))
    ctx:ok(fl and fr and fl.steer > 0.05 and fr.steer > 0.05, "both front wheels steer right by the function")
    ctx:ok(total < -8, "and the cart turns right")
    for _, w in ipairs(b.wheels) do
        if w.def and (w.def.name == "rear_l" or w.def.name == "rear_r") then
            ctx:ok(w.steer == 0, "the rear wheels do not steer")
        end
    end
    ctx:input({})
end)

--------------------------------------------------------------------------
-- THE SKATEBOARD (G23), on the real engine. Like the cart these ride
-- `vehicle = "skateboard"`. The board's input is the standard fields (W as
-- throttle, S as brakeRear, A / D as lean) plus its own record (SPACE, ALT, RMB,
-- CTRL and the raw directions), written together by boardInput below.
--------------------------------------------------------------------------
local function boardInput(ctx, t)
    t = t or {}
    ctx:input({ throttle = t.push and 1 or 0, brakeRear = t.brake and 1 or 0, lean = t.lean or 0 })
    local b = BMX.Board.InputOf(ctx.bike.input)
    b.fwd = (t.push and 1 or 0) - (t.brake and 1 or 0)
    b.side = t.side or 0
    b.jump, b.alt, b.grab = t.jump or false, t.alt or false, t.grab or false
    b.duck, b.swap = t.duck or false, t.swap or false
    -- As the usercmd decoder does (sv_board.lua): a press is latched until a step
    -- reads it, so SPACE down and up again inside one tick (a "hold" of 0 s) is
    -- still the shortest tap, a one-tick crouch, as it is for a player.
    if b.jump and not b.jumpTap then b.jumpTap, b.jumpTapKeys = true, BMX.Board.Keys(ctx.bike.input) end
end

-- (The board's state has no fwdSpeed before the first physics tick, and these
-- cases died on "compare number with nil" in CI 1004: read st.speed, which a
-- board never reverses through anyway.)
-- Push until `speed`, or give up. Returns whether it got there on the ground.
local function boardTo(ctx, speed, timeout)
    local got = false
    local ok = ctx:runUntil(timeout or 10, function()
        got = (ctx:st().speed or 0) >= speed
        return got
    end, nil)
    return ok and got
end

T.Case("board_pushes_to_speed", { vehicle = "skateboard", timeout = 30,
    desc = "the skateboard: W kicks it up to speed, one stroke every 0.6 s, flat on four wheels" },
function(ctx)
    local b = ctx.bike
    ctx:ok(#b.wheels == 4, "four wheels: " .. #b.wheels)
    ctx:ok(b:Bike().balance == "board" and b:Bike().drive.kind == "push", "the board balance and the push drive")

    local start, fwd = b:GetPos(), b:GetForward()
    local kicks, was, four, peakRoll, peakPitch = 0, false, 0, 0, 0
    boardInput(ctx, { push = true })
    local grounded = ctx:runUntil(8, function()
        local st = ctx:st()
        local k = st.board and st.board.ps.kicking or false
        if k and not was then kicks = kicks + 1 end
        was = k
        local down = 0
        for _, w in ipairs(b.wheels) do if w.onGround then down = down + 1 end end
        if down == 4 then four = four + 1 end
        peakRoll = math.max(peakRoll, math.abs(st.roll))
        peakPitch = math.max(peakPitch, math.abs(st.pitch))
        if ctx.runway > 0 and b:GetPos():Distance(start) > ctx.runway then return true end
        return (st.speed or 0) > 230
    end)
    ctx:ok(grounded, "it stayed on the ground")
    local moved = (b:GetPos() - start):Dot(fwd)
    local v = (ctx:st().speed or 0)
    ctx:log(string.format("moved %.0f units, %.0f u/s after %d kicks", moved, v, kicks))
    ctx:ok(moved > 200, "it went FORWARD")
    ctx:between(v, 120, 320, "speed from pushing", "u/s")
    ctx:ok(kicks >= 3, "it kicked more than once: " .. kicks)
    ctx:ok(four > 100, "all four wheels were down together: " .. four .. " substeps")
    ctx:between(math.deg(peakRoll), 0, 8, "roll while pushing", "deg")
    ctx:between(math.deg(peakPitch), 0, 8, "pitch while pushing", "deg")

    -- Let go: it rolls on. S: the foot takes the speed off.
    boardInput(ctx, {})
    ctx:wait(1.0)
    local coast = (ctx:st().speed or 0)
    ctx:ok(coast > v * 0.75, "it coasts: " .. math.floor(v) .. " -> " .. math.floor(coast))
    boardInput(ctx, { brake = true })
    ctx:wait(1.5)
    ctx:ok((ctx:st().speed or 0) < coast * 0.5, "the foot drag slows it: " .. math.floor(coast) .. " -> " .. math.floor((ctx:st().speed or 0)))
    boardInput(ctx, {})
end)

T.Case("board_carves_without_tipping", { vehicle = "skateboard", timeout = 30,
    desc = "the skateboard: A and D lean the deck and turn the trucks, it goes round both ways and never tips" },
function(ctx)
    local b = ctx.bike
    local start = b:GetPos()
    boardInput(ctx, { push = true })
    ctx:runUntil(7, function()
        return (ctx:st().speed or 0) > 110 or (ctx.runway > 0 and b:GetPos():Distance(start) > ctx.runway)
    end)
    ctx:ok((ctx:st().speed or 0) > 70, "up to a carving speed: " .. math.floor((ctx:st().speed or 0)))

    local function carve(side, label)
        boardInput(ctx, { lean = side, side = side })
        local last, total, peakRoll, peakLean, steer = b:GetAngles().y, 0, 0, 0, 0
        ctx:runUntil(2.2, function()
            local y = b:GetAngles().y
            total = total + math.AngleDifference(y, last)
            last = y
            peakRoll = math.max(peakRoll, math.abs(ctx:st().roll))
            peakLean = math.max(peakLean, math.abs(ctx:st().board.lean))
            steer = math.max(steer, math.abs(b.wheels[1].steer))
            return false
        end)
        ctx:log(string.format("%s: yaw %+.0f deg, lean %.0f deg, front truck %.1f deg, roll %.1f deg",
            label, total, math.deg(peakLean), math.deg(steer), math.deg(peakRoll)))
        ctx:between(math.deg(peakLean), 14, 26, label .. ": the deck leaned", "deg")
        ctx:ok(steer > 0.02, label .. ": the trucks turned")
        ctx:between(math.deg(peakRoll), 0, 12, label .. ": the chassis never tipped", "deg")
        return total
    end
    local right = carve(1, "right")
    ctx:ok(right < -20, "it went round to the right (yaw falls)")
    local left = carve(-1, "left")
    ctx:ok(left > 20, "and to the left")
    ctx:ok(ctx:st().speed > 20, "still rolling")
    ctx:ok(IsValid(b:GetDriver()), "rider still aboard")
    boardInput(ctx, {})
end)

-- The tap (a 0 s hold) is SPACE down and up inside one tick, which the board
-- reads as the shortest crouch (sv_board.lua latches the press: jumpTap). It
-- lifted the board 0.03 u while the press was lost between two steps.
T.Case("board_ollie_height", { vehicle = "skateboard", timeout = 40,
    desc = "the skateboard: hold SPACE to crouch, release to pop; the longer the hold the higher, and it lands" },
function(ctx)
    local b = ctx.bike
    local start = b:GetPos()
    boardInput(ctx, { push = true })
    ctx:runUntil(7, function()
        return (ctx:st().speed or 0) > 90 or (ctx.runway > 0 and b:GetPos():Distance(start) > ctx.runway)
    end)
    boardInput(ctx, {})

    local function pop(hold)
        -- Roll level, then crouch, release, and watch the height over the ground
        -- the board left.
        ctx:wait(0.4)
        local ground = b:GetPos().z
        boardInput(ctx, { jump = true })
        ctx:wait(hold)
        local crouch = b:GetCrouch()
        boardInput(ctx, {})
        local peak, air, t0 = ground, false, CurTime()
        while CurTime() - t0 < 1.4 do
            peak = math.max(peak, b:GetPos().z)
            if not ctx:st().grounded then air = true end
            coroutine.yield()
        end
        return peak - ground, air, crouch
    end
    local tap, airT = pop(0.0)
    local full, airF, crouch = pop(0.5)
    ctx:log(string.format("a tap %.1f u high, a full crouch %.1f u (crouch %.2f)", tap, full, crouch))
    ctx:ok(airT and airF, "both left the ground")
    ctx:between(tap, 3, 20, "the height of a tap", "u")
    ctx:between(full, 14, 40, "the height of a full crouch", "u")
    ctx:ok(full > tap + 4, "a longer hold goes higher")
    ctx:between(crouch, 0.9, 1.01, "the crouch was networked", "")
    ctx:ok(ctx:waitUntil(function() return ctx:st().grounded end, 3, "landing"), "it came down")
    ctx:ok(IsValid(b:GetDriver()), "and the rider is still on it")
    ctx:between(math.deg(math.abs(ctx:st().roll)), 0, 20, "roll after landing", "deg")
end)

-- Until 1.5.0 every full ollie on the flat, and every ledge rolled off, lost its speed in the
-- air: 197 u/s to none in a tenth of a second (sv_board.lua, transition()).
T.Case("board_keeps_speed_in_air", { vehicle = "skateboard", timeout = 60,
    desc = "the skateboard: a full ollie at speed, and a roll off a 20 unit ledge, come down with the speed they left with" },
function(ctx)
    local b, g = ctx.bike, ctx.ground
    local function across() local v = b:GetVelocity() return math.sqrt(v.x * v.x + v.y * v.y) end
    -- From now until it has been up and is down again: the slowest it went, and for how long.
    local function flight(what)
        local least, up = math.huge, nil
        local down = ctx:waitUntil(function()
            if not ctx:st().grounded then up = up or CurTime() end
            if up then least = math.min(least, across()) end
            return up ~= nil and ctx:st().grounded
        end, 4, what)
        return down, least, up and CurTime() - up or 0
    end
    boardInput(ctx, { push = true })
    ctx:ok(boardTo(ctx, 150, 10), "rolling at 150 u/s")
    boardInput(ctx, { jump = true })
    ctx:wait(0.45)
    local v0 = across()
    boardInput(ctx, {})
    local down, least, air = flight("the ollie to land")
    ctx:log(string.format("ollie: left at %.0f u/s, slowest %.0f, %.2f s in the air", v0, least, air))
    ctx:ok(down, "the ollie landed")
    -- (More than all of it: a pop leans a little along the board, 153 to 170 on a real server.)
    ctx:between(least / v0, 0.95, 1.25, "the ollie's speed kept")
    ctx:between(air, 0.5, 0.85, "time in the air", "s")
    ctx:wait(0.5)
    ctx:ok(IsValid(b:GetDriver()), "rider still aboard after the ollie")

    T.Solid(ctx, { hull({ { g.x + 300, g.z - 8 }, { g.x + 600, g.z - 8 }, { g.x + 600, g.z + 20 }, { g.x + 300, g.z + 20 } }, -100, 100) })
    ctx:wait(0.3)
    boardInput(ctx, {})
    putBike(ctx, Vector(g.x + 480, g.y, g.z + 20 + BMX.RestHeight(ctx.cfg) + 0.5), Angle(0, 0, 0), Vector(150, 0, 0))
    ctx:wait(0.2)
    v0 = across()
    down, least, air = flight("the drop to land")
    ctx:log(string.format("ledge: left at %.0f u/s, slowest %.0f, %.2f s in the air", v0, least, air))
    ctx:ok(down, "came down off the ledge")
    ctx:between(least / v0, 0.88, 1.2, "the ledge's speed kept")
    ctx:wait(0.5)
    ctx:ok(IsValid(b:GetDriver()), "rider still aboard after the ledge")
    ctx:between(math.deg(math.abs(ctx:st().roll or 0)), 0, 20, "roll after landing", "deg")
end)

-- board_crowd measures what the boards' own code COSTS, not how many ticks the
-- server got. It used to count ticks per real second and want 0.8 of nominal; on the
-- shared CI box (4 cores, other private srcds instances on it) that read 52 of 66
-- ticks/s in pipeline 1118 with the board code unchanged, and 24-67 on the same box
-- with three busy loops beside it: a tick count is the box's load as much as the
-- addon's. Plain CPU time (os.clock) of the board code is not enough either: it read
-- 6.3-11.4 ms a tick for the same 25 boards as the load came and went (shared cores
-- and caches make the same work dearer).
--
-- So the boards' code -- BMX.PhysicsStep, every board's substep with its rays, and
-- each board's Think -- is timed in CPU time, and straight after every fourth call a
-- small fixed reference job (a ray and some float maths) is timed the same way. Each
-- reference meets the box as the call before it did, so a contention burst slows
-- both and the ratio stays put: 5.1-6.4 over 30 runs with three cores burning (lower,
-- down to 2.8, when a burst caught the reference harder) on a private sandbox server,
-- and 8.1 on the CI's own server (pipeline 1120: its boards' step was dearer, 11 ms a
-- tick against 8, the reference not). Over 12 fails: half as dear again as the CI's
-- reading. Made twice as dear (each skateboard step spinning as long again, in CPU
-- time) it read 9.8-10.9 on the private server, so ~16 on the CI's. The
-- tick rate and the process's CPU per tick are logged for a person reading the report.
T.Case("board_crowd", { vehicle = "skateboard", timeout = 40,
    desc = "two dozen skateboards out (parked, tipped and dropped): their code's CPU per tick, against a reference job timed in the same ticks, stays under its budget; none NaNs" },
function(ctx)
    local tick = engine.TickInterval()
    -- The reference job: a little of what a board's step does (a ray, float maths) and
    -- no garbage (an allocation here would bill a collection to whichever step ran it).
    -- It runs straight after every timed call, so it meets the box exactly as that
    -- call did: a contention burst that slows a step slows its reference too.
    local refStart, refEnd = ctx.ground + Vector(0, 0, 60), ctx.ground - Vector(0, 0, 20)
    local refTrace = { start = refStart, endpos = refEnd, mask = MASK_SOLID }
    -- Every fourth call, counted four times: after every call it cost the server
    -- another 1.4 ms a tick.
    local stepCpu, refCpu, calls = 0, 0, 0
    local function timed(fn, ...)
        local c = os.clock()
        local r = fn(...)
        local c1 = os.clock()
        stepCpu = stepCpu + c1 - c
        calls = calls + 1
        if calls % 4 == 0 then
            util.TraceLine(refTrace)
            local a = 0
            for i = 1, 40 do a = a + math.sin(i) * math.sqrt(i) end
            refCpu = refCpu + (os.clock() - c1) * 4
        end
        return r
    end
    local step = BMX.PhysicsStep
    BMX.PhysicsStep = function(...) return timed(step, ...) end
    ctx.undo = ctx.undo or {}
    ctx.undo[#ctx.undo + 1] = function() BMX.PhysicsStep = step end
    -- And each board's Think (the 20 Hz housekeeping), on the entity itself.
    local function timeThink(e)
        local think = e.Think
        e.Think = function(...) return timed(think, ...) end
    end
    timeThink(ctx.bike)
    -- Over `secs`: ticks per real second and the process's CPU per tick (both logged
    -- only), and the boards' code and the reference job's CPU per tick.
    local function measure(secs)
        local n, t0, c0 = 0, SysTime(), os.clock()
        stepCpu, refCpu = 0, 0
        hook.Add("Tick", "BMX.Test.BoardCrowd", function() n = n + 1 end)
        ctx:wait(secs)
        hook.Remove("Tick", "BMX.Test.BoardCrowd")
        n = math.max(n, 1)
        return n / math.max(SysTime() - t0, 1e-3), (os.clock() - c0) / n, stepCpu / n, refCpu / n
    end
    boardInput(ctx, {})
    local aloneRate, aloneCpu, aloneStep, aloneRef = measure(2)

    local made = {}
    ctx.solids = ctx.solids or {}           -- removed with the case, however it ends
    local function put(pos, ang)
        local e = ents.Create(BMX.ClassFor("skateboard"))
        if not IsValid(e) then return end
        e:SetPos(pos)
        e:SetAngles(ang)
        e:Spawn()
        e:Activate()
        made[#made + 1] = e
        ctx.solids[#ctx.solids + 1] = e
        timeThink(e)
    end
    local rest = BMX.RestHeight(ctx.cfg)
    for i = 1, 8 do
        put(ctx.ground + Vector(-200 + i * 50, 260, rest + 1), Angle(0, 90, 0))
        put(ctx.ground + Vector(-200 + i * 50, -260, 12), Angle(0, 0, 90))
        put(ctx.ground + Vector(-200 + i * 50, 420, 200 + i * 20), Angle(i * 40, i * 25, i * 60))
    end
    ctx:wait(1)
    local rate, cpu, stepc, ref = measure(4)
    BMX.PhysicsStep = step
    ctx:log(string.format("one board: %.1f ticks/s, CPU %.2f ms/tick (BMX step %.2f)",
        aloneRate, aloneCpu * 1000, aloneStep * 1000))
    ctx:log(string.format("%d boards: %.1f ticks/s of %.0f, CPU %.2f ms/tick (BMX step %.2f) of a %.2f ms tick",
        #made + 1, rate, 1 / tick, cpu * 1000, stepc * 1000, tick * 1000))
    ctx:log(string.format("boards' code / reference job: %.2f with 25 (reference %.3f ms/tick), %.2f with one",
        stepc / math.max(ref, 1e-9), ref * 1000, aloneStep / math.max(aloneRef, 1e-9)))
    ctx:ok(#made == 24, "all 24 extra boards spawned")
    ctx:ok(stepc > aloneStep, "the crowd's board code was timed")
    ctx:between(stepc / math.max(ref, 1e-9), 0, 12, "the boards' code per tick, in reference jobs run beside it", "x")
    local bad = 0
    for _, e in ipairs(made) do
        if not IsValid(e) then bad = bad + 1
        else
            local p, v = e:GetPos(), e:GetVelocity()
            if p.x ~= p.x or p.z ~= p.z or v.x ~= v.x or v.z ~= v.z then bad = bad + 1 end
        end
    end
    ctx:ok(bad == 0, "every board survived, with finite state (" .. bad .. " bad)")
    ctx:ok(IsValid(ctx.bike:GetDriver()), "the ridden board's rider is still aboard")
    for _, e in ipairs(made) do SafeRemoveEntity(e) end
end)

--------------------------------------------------------------------------
-- THE BOARD'S FLIPS (M2). Roll up, crouch, release SPACE with a direction held,
-- and judge it by the addon's own scoring (BMX_TrickLanded) and bail path
-- (BMX_Crashed): a flip off a full crouch is caught and pays, one off a tap does
-- not have the air to finish and bails.
--------------------------------------------------------------------------
local function boardFlip(ctx, keys, hold)
    local b = ctx.bike
    local landed, crashed = {}, nil
    hook.Add("BMX_TrickLanded", "BMX.Test.BoardFlip", function(ply, t) landed[#landed + 1] = t.name end)
    hook.Add("BMX_Crashed", "BMX.Test.BoardFlip", function(ent, ply, reason) if ent == b then crashed = reason end end)
    local start = b:GetPos()
    boardInput(ctx, { push = true })
    ctx:runUntil(7, function()
        return (ctx:st().speed or 0) > 100 or (ctx.runway > 0 and b:GetPos():Distance(start) > ctx.runway)
    end)
    boardInput(ctx, {})
    ctx:wait(0.3)
    boardInput(ctx, { jump = true })
    ctx:wait(hold)
    boardInput(ctx, { side = (keys.d and 1 or 0) - (keys.a and 1 or 0), duck = keys.duck })
    local inp = b.input.board
    inp.w, inp.s = keys.w or false, keys.s or false
    local id, sawBits = nil, false
    local t0 = CurTime()
    while CurTime() - t0 < 2.2 do
        local f = ctx:st().board and ctx:st().board.flip
        if f then id = f.id end
        if b:GetBoardBits() ~= 0 then sawBits = true end
        coroutine.yield()
    end
    hook.Remove("BMX_TrickLanded", "BMX.Test.BoardFlip")
    hook.Remove("BMX_Crashed", "BMX.Test.BoardFlip")
    return landed, crashed, id, sawBits
end

T.Case("board_kickflip_lands", { vehicle = "skateboard", timeout = 40,
    desc = "the skateboard: a kickflip off a full crouch turns the deck, is caught inside 20 degrees, and pays" },
function(ctx)
    local landed, crashed, id, sawBits = boardFlip(ctx, { a = true }, 0.45)
    ctx:log("flip " .. tostring(id) .. ", landed: " .. table.concat(landed, ", ") .. ", crash " .. tostring(crashed))
    ctx:ok(id == "kickflip", "A after the pop picks the kickflip: " .. tostring(id))
    ctx:ok(sawBits, "the deck's flip was networked while it turned")
    ctx:ok(crashed == nil, "it did not bail: " .. tostring(crashed))
    local paid = false
    for _, n in ipairs(landed) do if n:find("Kickflip", 1, true) then paid = true end end
    ctx:ok(paid, "a Kickflip was paid")
    ctx:ok(IsValid(ctx.bike:GetDriver()), "and the rider is still aboard")
    ctx:ok(ctx.bike:GetBoardBits() == 0, "the deck is flat again")
    ctx:between(math.deg(math.abs(ctx:st().roll)), 0, 20, "the chassis is level after it", "deg")
end)

-- 1.4.8: CTRL held makes the shove a whole turn (a Workshop player's idea). CTRL + S +
-- A off a full crouch is a 360 flip that turns all the way, is caught, and pays.
T.Case("board_ctrl_360_flip_lands", { vehicle = "skateboard", timeout = 40,
    desc = "the skateboard: CTRL + S + A after a full pop is a 360 flip, turned all the way round, caught and paid" },
function(ctx)
    local landed, crashed, id, sawBits = boardFlip(ctx, { s = true, a = true, duck = true }, 0.45)
    ctx:log("flip " .. tostring(id) .. ", landed: " .. table.concat(landed, ", ") .. ", crash " .. tostring(crashed))
    ctx:ok(id == "flip360", "CTRL + S + A picks the 360 flip: " .. tostring(id))
    ctx:ok(sawBits, "the deck's flip was networked while it turned")
    ctx:ok(crashed == nil, "it did not bail: " .. tostring(crashed))
    local paid = false
    for _, n in ipairs(landed) do if n:find("360 Flip", 1, true) then paid = true end end
    ctx:ok(paid, "a 360 Flip was paid")
    ctx:ok(IsValid(ctx.bike:GetDriver()), "and the rider is still aboard")
end)

-- 1.4.9: the flip key pressed again (let go, pressed) inside the upgrade window is a
-- double: A, let go, A again off a full crouch is a Double Kickflip, caught and paid.
T.Case("board_double_kickflip_lands", { vehicle = "skateboard", timeout = 40,
    desc = "the skateboard: A, let go, A again after a full pop is a double kickflip, finished, caught and paid" },
function(ctx)
    local b = ctx.bike
    local landed, crashed = {}, nil
    hook.Add("BMX_TrickLanded", "BMX.Test.Double", function(ply, t) landed[#landed + 1] = t.name end)
    hook.Add("BMX_Crashed", "BMX.Test.Double", function(ent, ply, reason) if ent == b then crashed = reason end end)
    local start = b:GetPos()
    boardInput(ctx, { push = true })
    ctx:runUntil(7, function()
        return (ctx:st().speed or 0) > 100 or (ctx.runway > 0 and b:GetPos():Distance(start) > ctx.runway)
    end)
    boardInput(ctx, {})
    ctx:wait(0.3)
    boardInput(ctx, { jump = true })
    ctx:wait(0.45)
    boardInput(ctx, { side = -1 })
    ctx:wait(0.1)
    boardInput(ctx, {})
    ctx:wait(0.05)
    boardInput(ctx, { side = -1 })
    ctx:wait(0.3)
    boardInput(ctx, {})
    ctx:wait(2.0)
    hook.Remove("BMX_TrickLanded", "BMX.Test.Double")
    hook.Remove("BMX_Crashed", "BMX.Test.Double")
    ctx:log("landed: " .. table.concat(landed, ", ") .. ", crash " .. tostring(crashed))
    local paid = false
    for _, n in ipairs(landed) do if n:find("Double Kickflip", 1, true) then paid = true end end
    ctx:ok(crashed == nil, "it did not bail: " .. tostring(crashed))
    ctx:ok(paid, "a Double Kickflip was paid")
    ctx:ok(IsValid(ctx.bike:GetDriver()), "and the rider is still aboard")
end)

-- (It never bailed while the tap pop was lost: no pop, no flip to judge. And A
-- pressed in the tick SPACE came up is a flip, not a key held into the crouch.)
T.Case("board_bails_on_bad_catch", { vehicle = "skateboard", timeout = 40,
    desc = "the skateboard: a kickflip off a tap pop lands mid-flip, outside the 20 degree catch, and bails" },
function(ctx)
    local landed, crashed, id = boardFlip(ctx, { a = true }, 0.0)
    ctx:log("flip " .. tostring(id) .. ", landed: " .. table.concat(landed, ", ") .. ", crash " .. tostring(crashed))
    ctx:ok(id == "kickflip", "A after the pop picked the kickflip: " .. tostring(id))
    ctx:ok(crashed == "flip", "bailed on the flip: " .. tostring(crashed))
    for _, n in ipairs(landed) do ctx:ok(not n:find("Kickflip", 1, true), "no Kickflip was paid") end
end)

--------------------------------------------------------------------------
-- THE BOARD'S GRINDS AND MANUALS (M3), on a real park flat rail and in a manual.
--------------------------------------------------------------------------
T.Case("board_50_50_on_rail", { vehicle = "skateboard", timeout = 40,
    desc = "the skateboard: SPACE in the air over a park flat rail locks a 50-50, trucks on the rail, and pays it" },
function(ctx)
    local g = ctx.ground
    local b = ctx.bike
    local rail = BMX.Park.Build("flatrail", { 2 })
    local at = Vector(g.x + 500, g.y, g.z)
    if not parkPiece(ctx, "flatrail", { 2 }, at, 0) then return end
    ctx:wait(0.3)
    local line = BMX.Park.WorldGrind(rail, at, 0)[1]
    ctx:log(string.format("rail %.0f long, top at +%.0f", line.b.x - line.a.x, line.a.z - g.z))

    local landed = {}
    hook.Add("BMX_TrickLanded", "BMX.Test.Board5050", function(ply, t) landed[#landed + 1] = t.name end)
    boardInput(ctx, { jump = true })
    -- In the air, the middle of the deck's underside over the rail's top, moving along it.
    local crank = BMX.GrindPointsFor(b:Bike(), ctx.cfg).crank
    local ang = Angle(0, 0, 0)
    local off = ang:Forward() * crank.x - ang:Right() * crank.y + ang:Up() * crank.z
    local phys = b:GetPhysicsObject()
    phys:SetAngles(ang)
    phys:SetPos(Vector(line.a.x + 8, line.a.y, line.a.z + 5) - off)
    phys:SetVelocity(Vector(240, 0, -30))
    phys:SetAngleVelocity(Vector(0, 0, 0))
    ctx:st().grounded, ctx:st().groundedFor = false, 0

    local worstUp, worstSide, started, move = 0, 0, false, nil
    local endedWhy
    hook.Add("BMX_GrindEnded", "BMX.Test.Board5050", function(e, kind, why) if e == b then endedWhy = endedWhy or why end end)
    ctx:waitUntil(function()
        local gr = ctx:st().grind
        if gr then
            started, move = true, gr.move
            local c = b:LocalToWorld(BMX.Board.GrindContact(gr.move, false))
            worstUp = math.max(worstUp, math.abs(c.z - (gr.point.z + ctx.cfg.Grind.clearance)))
            worstSide = math.max(worstSide, math.abs(c.y - line.a.y))
            -- Hold the balance meter near zero with A / D while it lasts.
            local m = ctx:st().board.meter or 0
            boardInput(ctx, { jump = true, side = m > 0.1 and -1 or (m < -0.1 and 1 or 0) })
        end
        return endedWhy ~= nil
    end, 5, "the grind to end")
    hook.Remove("BMX_GrindEnded", "BMX.Test.Board5050")
    hook.Remove("BMX_TrickLanded", "BMX.Test.Board5050")
    ctx:ok(started and move == "grind5050", "locked into a 50-50: " .. tostring(move))
    ctx:ok(endedWhy == "end" or endedWhy == "slow", "let go where the rail ends: " .. tostring(endedWhy))
    ctx:between(worstUp, 0, 1.5, "the trucks stayed on the rail's top", "u")
    ctx:between(worstSide, 0, 2.5, "and on its line", "u")
    local paid = false
    for _, n in ipairs(landed) do if n == "50-50" then paid = true end end
    ctx:ok(paid, "a 50-50 was paid: " .. table.concat(landed, ", "))
    ctx:ok(IsValid(b:GetDriver()), "rider still aboard")
end)

T.Case("board_manual_holds", { vehicle = "skateboard", timeout = 40,
    desc = "the skateboard: RMB at speed lifts the nose on the back wheels and holds it for three seconds against the meter, and pays" },
function(ctx)
    local b = ctx.bike
    local start = b:GetPos()
    local landed = {}
    hook.Add("BMX_TrickLanded", "BMX.Test.BoardManual", function(ply, t) landed[#landed + 1] = t.name end)
    boardInput(ctx, { push = true })
    ctx:runUntil(7, function()
        return (ctx:st().speed or 0) > 100 or (ctx.runway > 0 and b:GetPos():Distance(start) > ctx.runway)
    end)
    boardInput(ctx, { grab = true })
    ctx:wait(0.6)
    ctx:ok(ctx:st().board.manual == "manual", "a manual started: " .. tostring(ctx:st().board.manual))
    local front, rear = 0, 0
    for _, w in ipairs(b.wheels) do
        if w.onGround then if w.isFront then front = front + 1 else rear = rear + 1 end end
    end
    ctx:ok(front == 0 and rear == 2, "on the back wheels only: " .. rear .. " rear, " .. front .. " front")
    ctx:between(math.deg(ctx:st().pitch), 6, 25, "the nose is up", "deg")

    -- Hold it three seconds, W / S against the meter, stopping before the end of the ground.
    local t0, worst = CurTime(), 0
    while CurTime() - t0 < 3 do
        local m = ctx:st().board.meter or 0
        worst = math.max(worst, math.abs(m))
        local push = m > 0.1 and 1 or (m < -0.1 and -1 or 0)         -- W lowers it
        boardInput(ctx, { grab = true, push = push > 0, brake = push < 0 })
        local st = ctx:st()
        if not st.board.manual then break end
        if ctx.runway > 0 and b:GetPos():Distance(start) > ctx.runway then break end
        coroutine.yield()
    end
    ctx:ok(ctx:st().board.manual == "manual", "still holding it after three seconds")
    ctx:between(worst, 0, 0.95, "the meter stayed in range", "")
    boardInput(ctx, {})
    ctx:wait(0.6)
    hook.Remove("BMX_TrickLanded", "BMX.Test.BoardManual")
    local paid = false
    for _, n in ipairs(landed) do if n:find("Manual", 1, true) then paid = true end end
    ctx:ok(paid, "a Manual was paid: " .. table.concat(landed, ", "))
    ctx:ok(IsValid(b:GetDriver()), "rider aboard")
    ctx:between(math.deg(math.abs(ctx:st().pitch)), 0, 8, "level again", "deg")
end)

-- The same 75 degree drop-in as rolls_in_to_quarter, on the skateboard. Two
-- things made it fail: the put itself (a board SetPos'd 600 u spun at 1,600
-- deg/s before it rolled -- sv_physics.lua step 0) and the drop (it flew off
-- the coping level and came down nose-first; sv_board.lua transition() keeps
-- it on the face now).
T.Case("board_drops_in_to_quarter", { vehicle = "skateboard", timeout = 40,
    desc = "the skateboard: rolling off the top of a 75 degree quarter pipe it follows the transition down and rides out onto the floor" },
function(ctx)
    local g = ctx.ground
    local R, top = 100, math.rad(75)
    local xb = g.x + 800
    local pts, hulls = {}, {}
    for i = 0, 6 do
        local a = top * i / 6
        pts[#pts + 1] = { xb - R * math.sin(a), g.z + R * (1 - math.cos(a)) }
    end
    for i = 1, #pts - 1 do
        local a, bb = pts[i + 1], pts[i]
        hulls[#hulls + 1] = hull({ a, bb, { bb[1], g.z - 8 }, { a[1], g.z - 8 } }, -300, 300)
    end
    local xt, zt = pts[#pts][1], pts[#pts][2]
    hulls[#hulls + 1] = hull({ { xt - 240, g.z - 8 }, { xt, g.z - 8 }, { xt, zt }, { xt - 240, zt } }, -300, 300)
    T.Solid(ctx, hulls)
    ctx:wait(0.3)

    boardInput(ctx, {})
    local rest = BMX.RestHeight(ctx.cfg)
    putBike(ctx, Vector(xt - 100, g.y, zt + rest + 1), Angle(0, 0, 0), Vector(120, 0, 0))
    local crashed
    hook.Add("BMX_Crashed", "BMX.Test.BoardDropIn", function(ent, ply, reason) if ent == ctx.bike then crashed = reason end end)
    local peakSpeed = 0
    local out = ctx:waitUntil(function()
        peakSpeed = math.max(peakSpeed, ctx:st().speed)
        return ctx:st().grounded and ctx.bike:GetPos().x > xb + 60 and ctx.bike:GetPos().z < g.z + rest + 6
    end, 8, "the board to ride out onto the floor")
    hook.Remove("BMX_Crashed", "BMX.Test.BoardDropIn")
    ctx:log(string.format("peak %.0f u/s, crash %s", peakSpeed, tostring(crashed)))
    ctx:ok(out, "rode out of the transition onto the floor")
    ctx:ok(crashed == nil, "no bail on the way down: " .. tostring(crashed))
    ctx:ok(IsValid(ctx.bike:GetDriver()), "rider still aboard")
    ctx:between(peakSpeed, 150, 700, "speed picked up going down", "u/s")
    ctx:between(math.deg(math.abs(ctx:st().roll or 0)), 0, 30, "roll on the way out", "deg")
end)

--------------------------------------------------------------------------
-- THE FIXED GEAR (G10): the one bike whose brake is its legs.
--
-- "fixie_skid_stop": from 15 mph, S locks the legs and the rear tyre skids it to a
-- stop in under 8 m, with the skid networked (the bike's `Skidding` flag, which is
-- what the client's tyre sound listens to). It rides `vehicle = "fixie"` (like the test
-- cart, so the suite's "every other case is a stock case" check holds); the riding cases
-- above are run on it too (the variants), against the same bands.
--
-- Written against the plant and not yet run on a server (no server was to hand): the
-- bands are the goal's own (8 m, a networked skid), not tuned numbers.
--------------------------------------------------------------------------
T.Case("fixie_skid_stop", { vehicle = "fixie", timeout = 30,
    desc = "a fixie from 15 mph: S stops it in under 8 m, the tyre skids and the skid is networked" },
function(ctx)
    local b = ctx.bike
    ctx:ok(b:Bike().drive.kind == "fixed", "it is on the fixed drive")
    ctx:ok(ctx:accelerateTo(15 * 17.6, 14), "got up to 15 mph")
    ctx:input({})
    local start = b:GetPos()
    local skid = false
    local grounded = ctx:runUntil(6, function()
        skid = skid or b:GetSkidding()
        return ctx:st().speed < 5
    end, { brakeRear = 1 })
    local dist = (b:GetPos() - start):Length()
    ctx:log(string.format("stopped from 15 mph in %.1f m (%.0f u), skid networked: %s",
        dist / 39.37, dist, tostring(skid)))
    ctx:ok(grounded, "stayed on the ground")
    ctx:ok(ctx:st().speed < 5, "it stopped: " .. string.format("%.1f u/s", ctx:st().speed))
    ctx:between(dist / 39.37, 0, 8, "stopping distance", "m")
    ctx:ok(skid, "the skid was networked (b:GetSkidding())")
    ctx:ok(IsValid(b:GetDriver()), "rider still aboard")
end)

--------------------------------------------------------------------------
-- A SECOND RIDER (G11): the pegs, boarded and crashed with two bots.
--
-- THE HARNESS CAN SEAT A SECOND BOT: a bot is a player, player.CreateNextBot makes
-- another by name, and EnterVehicle takes any pod. So this case makes "BMXTestPax"
-- (once, kept for the rest of the run like the rider bot) and has it board the way a
-- person does, minus the aiming: BMX.Passenger.TryBoard, which is what E calls. If the server has no free player
-- slot the case says so and passes nothing it did not check, rather than failing for
-- a reason that is the server's.
--
-- It checks the three things the goal asks: both are seated, the mass changed, and a
-- forced crash puts both off the bike with a BMX_RiderCrashed for each and no error
-- (the harness's own universal check, NaN and a vanished bike, runs after it).
--
-- Written against the offline plant (tests/test_passenger.lua); not yet run on a
-- server, where the second bot's seating is the one thing the plant cannot show.
--------------------------------------------------------------------------
local PAX_NAME = "BMXTestPax"

local function ensurePaxBot()
    for _, p in ipairs(player.GetAll()) do
        if p:IsBot() and p:Nick() == PAX_NAME then return p end
    end
    if #player.GetAll() >= game.MaxPlayers() then return nil, "no free player slot" end
    local b = player.CreateNextBot(PAX_NAME)
    if not IsValid(b) then return nil, "player.CreateNextBot returned nothing" end
    return b
end

T.Case("passenger_mount_and_crash", { timeout = 40,
    desc = "a second bot boards the rear pegs (E), the bike gets heavier, and a forced crash puts both off with BMX_RiderCrashed for each" },
function(ctx)
    local b = ctx.bike
    local pax, why = ensurePaxBot()
    if not pax then
        ctx:log("SKIPPED the boarding: " .. tostring(why))
        return
    end
    pax.BMXScripted = true
    -- The passenger leaves the server when the case ends, however it ends (teardown runs
    -- ctx.undo): a bot left standing on the test ground is a post later cases ride into.
    ctx.undo = ctx.undo or {}
    ctx.undo[#ctx.undo + 1] = function()
        if not IsValid(pax) then return end
        if IsValid(pax:GetVehicle()) then pax:ExitVehicle() end
        pax:Kick("BMX test: passenger done")
    end
    -- Off whatever it sat on FIRST, then out of the way: ExitVehicle puts a player at
    -- the seat's exit point, so the other order can leave it standing on this run's
    -- bike (the tandem shove, 87ac77a). Out of the way is where tandem_rides puts its
    -- stoker: 40 u straight behind the bike is inside its rear wheel.
    if IsValid(pax:GetVehicle()) then pax:ExitVehicle() end
    ctx:wait(0.2)
    pax:SetPos(ctx.ground + Vector(-90, 80, 8))
    pax:SetVelocity(-pax:GetVelocity())

    local base = b:Cfg().Chassis.mass
    local m0 = b:GetPhysicsObject():GetMass()
    ctx:wait(0.3)
    -- Settling after the spawn leaves it at 7-10 u/s; a passenger put down 40 u behind
    -- it (where this case used to put one) shoved it to 180 u/s every run.
    ctx:between(b:GetVelocity():Length(), 0, 40, "the bike was not shoved while the passenger got clear", "u/s")
    BMX.Passenger.TryBoard(b, pax, true)        -- E on the rear, without a trace to point with
    ctx:wait(0.3)
    ctx:ok(pax:InVehicle(), "the passenger is seated")
    ctx:ok(b:GetPaxPegs() == pax, "on the pegs, and the bike knows")
    ctx:ok(b:GetDriver() == ctx.bot, "the rider is undisturbed")
    ctx:between(b:GetPhysicsObject():GetMass() / m0, 1.5, 1.7, "mass with the passenger over without", "x")
    ctx:ok(ctx:st().grounded, "still on its wheels")

    -- Ride a little with the two of them, then crash it.
    ctx:accelerateTo(120, 12)
    local took = {}
    hook.Add("BMX_RiderCrashed", "BMX.TestPaxCrash", function(ply, vel, bike)
        if bike == b then took[#took + 1] = ply end
        return true            -- ours: no ragdoll to clean up after the case
    end)
    b:Crash("angle", 0.6)
    ctx:wait(0.4)
    hook.Remove("BMX_RiderCrashed", "BMX.TestPaxCrash")
    ctx:ok(#took == 2, "BMX_RiderCrashed fired for each: " .. #took)
    ctx:ok(not pax:InVehicle(), "the passenger is off the bike")
    ctx:ok(not IsValid(b:GetDriver()), "and so is the rider")
    ctx:ok(not IsValid(b:GetPaxPegs()), "the pegs are empty")
    ctx:between(b:GetPhysicsObject():GetMass() / m0, 0.99, 1.01, "mass is back", "x")
end)

--------------------------------------------------------------------------
-- THE BASKET (G12), on the real engine: a small prop in a city bike's basket is
-- still in it after riding gently, and is thrown out by a full-speed hop.
--
-- The prop is a pop can (a base-game model; one kilogram or so) put in the middle
-- of the box. The gentle ride is 20 m at 10 mph where the test ground allows it, or
-- as far as it does: the ground is finite, and the claim is "gentle riding does not
-- shake it out", not a length. The hop is the bike's own (ctx:hop()).
--
-- Written against the offline plant (tests/test_citybike.lua); not yet run on
-- VPhysics. What can differ there is the noise in the bike's acceleration, which the
-- basket reads over a 50 ms window against a four-g threshold (sv_basket.lua): a hold
-- that is too tight shows up here as the prop coming out on the ride.
--------------------------------------------------------------------------
T.Case("basket_keeps_prop", { vehicle = "city", timeout = 45,
    desc = "a prop in a city bike's basket stays in for 20 m at 10 mph and is thrown out by a hop at speed" },
function(ctx)
    local b = ctx.bike
    local bk = BMX.Basket.Of(b)
    ctx:ok(bk ~= nil, "the city bike has a basket")
    if not bk then return end

    local prop = ents.Create("prop_physics")
    if not IsValid(prop) then ctx:ok(false, "could not make a prop") return end
    prop:SetModel("models/props_junk/PopCan01a.mdl")
    prop:SetPos(b:LocalToWorld((bk.mins + bk.maxs) * 0.5))
    prop:Spawn()
    prop:Activate()
    ctx.solids = ctx.solids or {}
    ctx.solids[#ctx.solids + 1] = prop            -- removed with the case

    ctx:wait(0.4)
    ctx:ok(prop.BMXBasket == b, "the prop in the box was caught")
    local at = b:WorldToLocal(prop:GetPos())

    -- Gently: up to 10 mph, then hold it for as far as the ground allows, 20 m at most.
    ctx:ok(ctx:accelerateTo(150, 14), "got up to a gentle speed")
    local start = b:GetPos()
    local want = math.min(20 * 39.37, math.max(ctx.runway - 200, 200))
    local peak = 0
    ctx:runUntil(12, function()
        peak = math.max(peak, b.basketAccel or 0)
        return (b:GetPos() - start):Length() >= want
    end, { throttle = 0.45 })
    ctx:log(string.format("rode %.1f m, the bike's peak acceleration %.0f u/s^2 (hold %d)",
        (b:GetPos() - start):Length() / 39.37, peak, select(3, BMX.Basket.Of(b))))
    ctx:ok(prop.BMXBasket == b, "the prop is still in the basket after the ride")
    ctx:ok((b:WorldToLocal(prop:GetPos()) - at):Length() < 4, "and where it was put")
    ctx:ok(IsValid(b:GetDriver()), "rider still aboard")

    -- A hop at speed: out, and flying.
    local v = ctx:st().speed
    ctx:input({ throttle = 0.45 })
    ctx:hop()
    local out = ctx:waitUntil(function() return prop.BMXBasket == nil end, 1.2, "the hop to throw the prop out")
    ctx:log(string.format("hopped at %.0f u/s", v))
    ctx:ok(out, "the hop threw it out")
    ctx:wait(1.5)
    ctx:ok(not BMX.Basket.Contains(b, bk, prop:GetPos()), "and it is not in the basket any more")
    ctx:ok(prop.BMXBasket == nil, "nor taken back")
    ctx:input({})
end)

--------------------------------------------------------------------------
-- AIR CONTROL OFF VERT (G06), on the park pieces (G27).
--
-- A tall park quarter pipe leaves the bike on a 70-degree wall going up: the
-- takeoff the air assist is for (sv_launch.lua Classify, sv_air.lua VertAir).
-- Both cases put the bike on the floor a little before the transition with its
-- speed already up -- a quarter pipe is ridden on momentum, not pedalled up --
-- and ride at it the way a rider does: throttle held, keys pressed in the air.
-- The bands are wide, as everywhere here. They catch "it never leaves the
-- coping", "it is not classified vert" and "it comes down backwards", not a
-- tuning change.
--------------------------------------------------------------------------
-- Ride at a park piece from `back` units before its transition, at `speed`,
-- calling `each(st)` every tick until the bike has been in the air and come
-- down again (or `seconds` run out). Returns whether it flew, and whether it
-- came down.
-- `leaveX`: a flight counts only if it began past this x. Below it, a bounce off the
-- face on the way up (a fast front wheel into the kink where the floor meets a steep
-- face can lift the bike off it for an air's worth of ticks) is logged and ridden on
-- through, as a rider would: what is judged is the flight off the top.
local function rideOffPiece(ctx, xa, back, speed, seconds, each, leaveX)
    ctx:input({ throttle = 1, sprint = true })
    putBike(ctx, Vector(xa - back, ctx.ground.y, ctx.ground.z + BMX.RestHeight(ctx.cfg)),
        Angle(0, 0, 0), Vector(speed, 0, 0))
    local flew, bounce = false, false
    local landed = ctx:waitUntil(function()
        local st = ctx:st()
        if st.airMode and not flew and not bounce and leaveX and ctx.bike:GetPos().x < leaveX then
            bounce = true
            ctx:log(string.format("a bounce on the way up at x %.0f (%s): ridden on through", ctx.bike:GetPos().x, tostring(st.launchKind)))
        end
        if bounce then
            if st.airMode then return false end
            if st.grounded then bounce = false end
            return false
        end
        if st.airMode then flew = true end
        if each then each(st) end
        return flew and st.grounded and not st.airMode
    end, seconds, "the bike to leave the coping and come down")
    return flew, landed
end

-- (Was wip, CI a326eb6 and 1004: turned 86-90 degrees and came down at roll
-- 73. The owner's decision, 2026-10-08: an Air 180 turns about the ramp face's
-- normal, as a rider's does, and is measured about it (st.vertSpin about
-- st.vertAxis). With the turn about the wall, the bike pulled back in over the
-- face (Air.vertReturn), the drop aimed at the face below and the heading
-- squared up after landing: see docs/goals/G06.)
T.Case("vert_turnaround", { timeout = 40,
    desc = "up a tall park quarter pipe with D tapped in the air: classified vert, turned a half turn about the face's normal, lands facing down the ramp and is still ridden" },
function(ctx)
    local g = ctx.ground
    local b = BMX.Park.Build("quarterpipe", { 2, 3 })       -- the tall one: an 84 u deck
    local xa = g.x + 760                                     -- where the transition leaves the floor
    if not parkPiece(ctx, "quarterpipe", { 2, 3 }, Vector(xa + b.hl, g.y, g.z), 0) then return end
    ctx:wait(0.3)

    local kind, peak = nil, 0
    -- Judge the flight off the coping, not a bounce on the way up: now and then the
    -- front wheel hits the kink where the floor meets the face and lifts the bike
    -- for an air's worth of ticks (classified ramp, 42-53 u up; 2026-11-09: 2 runs
    -- in 21 on 1.4.4, 1 in 30 on 1.4.3, so not the 1.4.4 switches), and the case
    -- ended on that bounce. Same rule as spine_transfer's (a242d95): a flight counts
    -- from 80% of the way to the coping, which sits a deck (28 u) short of the end.
    local leaveX = xa + 0.8 * (2 * b.hl - 28)
    -- The flight's timeline, for a run that comes down short of the half turn:
    -- when the key was let go, the turn at the apex, when the drop back in took
    -- over, and the turn at touchdown.
    local t0, tRel, tApex, tDrop, spinApex
    local flew, landed = rideOffPiece(ctx, xa, 380, 430, 12, function(st)
        if st.airMode then
            t0 = t0 or CurTime()
            kind = kind or st.launchKind
            local z = ctx.bike:GetPos().z - g.z
            if z > peak then peak, tApex, spinApex = z, CurTime() - t0, st.vertSpin or 0 end
            -- A tap: D until the heading has turned a little over a radian,
            -- then let go. The assist settles it on the half turn from there.
            local hold = math.abs(st.vertSpin or 0) < 1.0
            if not hold and not tRel then tRel = CurTime() - t0 end
            if st.vertDrop and not tDrop then tDrop = CurTime() - t0 end
            ctx:input({ lean = hold and 1 or 0 })
        end
    end, leaveX)
    ctx:log(string.format("air %.2f s: let go at %s s, apex at %.2f s turned %.0f deg, drop from %s s, touchdown turned %.0f deg",
        t0 and CurTime() - t0 or 0, tRel and string.format("%.2f", tRel) or "-", tApex or 0,
        math.deg(spinApex or 0), tDrop and string.format("%.2f", tDrop) or "-", math.deg(ctx:st().vertSpin or 0)))
    ctx:input({})
    ctx:log(string.format("flew %s, kind %s, peak %.0f u over the floor, turned %.0f deg",
        tostring(flew), tostring(kind), peak, math.deg(ctx:st().vertSpin or 0)))
    if not ctx:ok(flew, "the bike left the top of the quarter pipe") then return end
    ctx:ok(kind == "vert", "the takeoff was classified vert: " .. tostring(kind))
    ctx:ok(landed, "and it came down")
    ctx:between(math.abs(math.deg(ctx:st().vertSpin or 0)), 130, 230, "turned about a half turn", "deg")

    -- Facing back down the ramp, on the wheels.
    ctx:wait(0.8)
    local f = ctx.bike:GetForward()
    ctx:log(string.format("after landing: forward (%.2f, %.2f), x %.0f (the ramp starts at %.0f)",
        f.x, f.y, ctx.bike:GetPos().x, xa))
    ctx:ok(f.x < -0.3, "facing back down the ramp, not at the wall")
    ctx:ok(IsValid(ctx.bike:GetDriver()), "rider still aboard")
    ctx:ok(ctx:st().grounded, "on the wheels")
    ctx:between(math.deg(math.abs(ctx:st().roll or 0)), 0, 35, "roll after the landing", "deg")
end)

-- (Was wip, CI a326eb6: it saw the far face but no Spine Transfer was paid and
-- it never came down. The transfer blended the bike onto the way DOWN the far
-- face from its apex short of the top, and it hung on the spine's coping; it
-- now carries it across the top (Air.spineSpeed) and gravity brings it down.
-- With the vert turn's fixes (sv_air.lua) and 39211f2's tail guard: 20/20 on a
-- real server, 2026-10-08; with the wheels' edge contact and the carry held to
-- spineSpeed, 18/20.)
-- One run over a park spine at `speed` (u/s at the start of the run-up). The far
-- face is AIMED at (sv_air.lua, BMX.Launch.SpineAim): a fixed speed across it
-- overshot onto the floor whenever the bike went higher than usual (x 546 of a
-- spine ending at 492, about one CI run in seven), so the landing must be ON the
-- far face, not merely past the coping.
local function spineRun(ctx, speed)
    local g = ctx.ground
    local b = BMX.Park.Build("spine", { 2, 3 })
    local xa = g.x + 760
    if not parkPiece(ctx, "spine", { 2, 3 }, Vector(xa + b.hl, g.y, g.z), 0) then return end
    ctx:wait(0.3)

    local paid, crash, touch = {}, nil, nil
    hook.Add("BMX_TricksLanded", "BMX.TestSpine", function(e, d, tricks)
        if e ~= ctx.bike then return end
        for _, t in ipairs(tricks) do paid[#paid + 1] = t.name end
    end)
    hook.Add("BMX_Crashed", "BMX.TestSpine", function(e, ply, reason, severity)
        if e ~= ctx.bike or crash then return end
        local _, pitch = BMX.Attitude(e, vector_up)
        crash = string.format("%s (severity %.2f) at x %.0f z %.0f, %.0f u/s, pitch %.0f deg",
            tostring(reason), severity or 0, e:GetPos().x, e:GetPos().z - ctx.ground.z,
            e:GetVelocity():Length(), math.deg(pitch))
    end)
    local kind, seen, pressedAt, flewYet
    local leaveX = xa + b.hl * 0.8          -- (a takeoff is near the apex, xa + hl)
    local flew, landed = rideOffPiece(ctx, xa, 380, speed, 12, function(st)
        if st.airMode and ctx.bike:GetPos().x < leaveX and not flewYet then return end
        if st.airMode then flewYet = true end
        -- where it first came down: the first grounded tick after leaving the coping
        if flewYet and not touch and (st.grounded or ctx.bike.bmxTouchdown) then
            local _, pitch = BMX.Attitude(ctx.bike, vector_up)
            touch = string.format("x %.0f z %.0f, %.0f u/s (%.0f down), pitch %.0f deg",
                ctx.bike:GetPos().x, ctx.bike:GetPos().z - ctx.ground.z, ctx.bike:GetVelocity():Length(),
                -ctx.bike:GetVelocity().z, math.deg(pitch))
            ctx.spineTouchX = ctx.bike:GetPos().x
            ctx.spineLog = st.spineLog
        end
        if not st.airMode then return end
        kind = kind or st.launchKind
        seen = seen or st.spineTarget ~= nil
        -- A fresh W once the far face has been found, held a moment as a rider's is.
        if st.spineTarget and not pressedAt then pressedAt = CurTime() end
        ctx:input({ pitch = (pressedAt and CurTime() - pressedAt < 0.2) and -1 or 0 })
    end, leaveX)
    ctx:input({})
    hook.Remove("BMX_TricksLanded", "BMX.TestSpine")
    hook.Remove("BMX_Crashed", "BMX.TestSpine")
    ctx:log("first touched down at " .. tostring(touch) .. "; crash: " .. tostring(crash))
    ctx:log("transfer: " .. tostring(ctx:st().spineLog or ctx.spineLog))
    local aim = ctx:st().spineAim
    ctx:log(string.format("flew %s, kind %s, far face seen %s, paid %s, landed at x %.0f (spine from %.0f to %.0f; aimed at x %s)",
        tostring(flew), tostring(kind), tostring(seen), table.concat(paid, ", "),
        ctx.bike:GetPos().x, xa, xa + 2 * b.hl, aim and string.format("%.0f", aim.pos.x) or "-"))
    if not ctx:ok(flew, "the bike left the top of the spine") then return end
    ctx:ok(kind == "vert", "the takeoff was classified vert: " .. tostring(kind))
    ctx:ok(seen, "the far face was found near the apex")
    ctx:ok(ctx:st().spineDone, "the W press carried the transfer")
    ctx:ok(landed, "and it came down")
    local got = false
    for _, n in ipairs(paid) do if n == "Spine Transfer" then got = true end end
    ctx:ok(got, "Spine Transfer was scored")
    -- It came down ON the far face: past the coping, short of its foot. (Where it is
    -- once air mode lets go is further on: it has rolled down the face by then.)
    local tx = ctx.spineTouchX or ctx.bike:GetPos().x
    ctx:ok(tx > xa + b.hl, "touched down past the coping: x " .. math.floor(tx))
    ctx:ok(tx < xa + 2 * b.hl, "on the far face, not past its foot onto the floor: x " .. math.floor(tx))
    ctx:ok(IsValid(ctx.bike:GetDriver()), "rider still aboard")
end

T.Case("spine_transfer", { timeout = 40,
    desc = "over a park spine with a fresh W at the top: the far face is seen, the velocity carried onto it, Spine Transfer scored, and it lands on the far face" },
function(ctx) spineRun(ctx, 430) end)

T.Case("spine_transfer_fast", { timeout = 40,
    desc = "the same, coming in faster and going higher: still aimed down onto the far face, not past it onto the floor" },
function(ctx) spineRun(ctx, 500) end)

--------------------------------------------------------------------------
-- THE NOSE MANUAL (G02, bmx_nose_manual): rolling on the front wheel.
--
-- The stoppie's hold, kept on after the brake comes off while the weight is
-- still forward (sv_balance.lua, PitchControl). At 15 mph, the front brake and
-- the lean until the rear is up, then the brake off with the lean held: the rear
-- stays off the ground for the better part of three seconds and the bike does
-- not go over the bars. The offline plant holds it at ~20 degrees; this is the
-- case that says what VPhysics does with it, and the reason the convar ships
-- off until somebody has looked at the log line.
--------------------------------------------------------------------------
T.Case("nose_manual_holds", { timeout = 40,
    desc = "bmx_nose_manual on: at 15 mph, front brake with the weight forward until the rear is up, then the brake off with the lean held: the rear stays off the ground for over 2 s, no flip, it pays as a Nose Manual" },
function(ctx)
    T.ConVar(ctx, "bmx_nose_manual", 1)
    local g = ctx.ground
    -- Already at speed, from the start of the test ground: an acceleration run
    -- to 264 u/s uses most of a short runway, and a bike that reaches the edge
    -- has its input zeroed by runUntil, which lets go of the lean.
    ctx:input({})
    putBike(ctx, Vector(g.x, g.y, g.z + BMX.RestHeight(ctx.cfg)), Angle(0, 0, 0), Vector(264, 0, 0))
    ctx:wait(0.2)

    local paid = {}
    hook.Add("BMX_TricksLanded", "BMX.TestNose", function(e, d, tricks)
        if e ~= ctx.bike then return end
        for _, t in ipairs(tricks) do paid[#paid + 1] = t end
    end)

    -- What StartCommand writes for LMB + Ctrl: the brake, and the lean.
    ctx:input({ brakeFront = 1, pitch = -0.6, leanFwd = true })
    local f, r = ctx:wheels()
    local lifted = ctx:waitUntil(function()
        return f.onGround and not r.onGround and ctx:st().pitch < -0.12
    end, 3, "the stoppie to lift the rear")
    if not ctx:ok(lifted, "the front brake with the weight forward lifted the rear") then
        hook.Remove("BMX_TricksLanded", "BMX.TestNose")
        return
    end

    -- The brake comes off; the lean stays (what the keys give with LMB released
    -- and Ctrl held: -0.35, nothing braking).
    ctx:input({ pitch = -0.35, leanFwd = true })
    local t0 = CurTime()
    local last, upFor, deepest, flips = t0, 0, 0, false
    ctx:waitUntil(function()
        local now = CurTime()
        if not r.onGround then upFor = upFor + (now - last) end
        last = now
        deepest = math.min(deepest, ctx:st().pitch)
        if ctx:st().pitch < -math.rad(55) or ctx:st().pitch > math.rad(30) then flips = true end
        return now - t0 >= 2.6
    end, 6, "the nose manual")
    local held = ctx:st().noseHold
    local speed = ctx:st().speed
    ctx:log(string.format("rear up %.2f s of 2.6, deepest %.0f deg, nose hold %s, %.0f u/s%s",
        upFor, math.deg(deepest), tostring(held), speed, ctx.stoppedAtEdge and " (reached the edge)" or ""))
    ctx:between(upFor, 2.0, 2.7, "the rear off the ground after the brake came off", "s")
    ctx:ok(not flips, "the bike did not flip")
    ctx:between(math.deg(deepest), -45, -5, "deepest pitch", "deg")
    ctx:ok(held, "still a nose manual at the end")
    ctx:ok(IsValid(ctx.bike:GetDriver()), "the rider is still aboard")

    -- Let go of the lean: the rear comes down and it pays.
    ctx:input({})
    ctx:waitUntil(function() return r.onGround end, 3, "the rear to come back down")
    ctx:wait(0.5)
    hook.Remove("BMX_TricksLanded", "BMX.TestNose")
    local got
    for _, t in ipairs(paid) do if t.name == "Nose Manual" then got = t end end
    ctx:ok(got, "paid as a Nose Manual")
    if got then ctx:between(got.held or 0, 1.8, 4, "held for", "s") end
    ctx:ok(IsValid(ctx.bike:GetDriver()), "rider aboard after the rear came down")
end)

--------------------------------------------------------------------------
-- THE OTHER BIKES (G13), on the real engine: the unicycle, the penny-farthing's header,
-- the tandem's two pairs of legs and the downhill bike's drop. Each rides its own
-- vehicle (`vehicle = "<id>"`, like test_cart_drives), and each was first written against
-- the offline plant (tests/test_unicycle.lua, tests/test_oddbikes.lua) and NOT yet run on
-- VPhysics: bands are wide, and what can differ there is said in each case.
--------------------------------------------------------------------------

--------------------------------------------------------------------------
-- unicycle_balances: a scripted INPUT CONTROLLER, in the case and not the bot, keeps it up
-- for 10 s. The controller is what a rider is: lean (A / D) against the roll, pedal (W / S)
-- against the pitch, a little of each one's rate for phase lead. It is given a shove
-- first, so "stands still" is not the whole claim, and then rides, so it is not either.
--
-- The assist is held at its default 0.6 for the case (T.ConVar), whatever the server has
-- it at. What can differ on VPhysics is the inertia the engine measures, which the
-- vehicle's spring is a FRACTION OF (Unicycle.holdRoll, see sv_unicycle.lua): the break-even
-- assist is 1 - hold at any inertia, and 0.6 is above it with room.
--------------------------------------------------------------------------
T.Case("unicycle_balances", { vehicle = "unicycle", timeout = 45,
    desc = "a scripted rider (lean against roll, pedal against pitch) keeps the unicycle up for 10 s, standing and riding, after a shove" },
function(ctx)
    T.ConVar(ctx, "bmx_unicycle_assist", 0.6)
    local b = ctx.bike
    local function controller(base)
        local st = ctx:st()
        local lean = math.Clamp(-4 * (st.roll + 0.15 * st.rollRate), -1, 1)
        local thr = math.Clamp((base or 0) - 4 * (st.pitch + 0.15 * st.pitchRate), -1, 1)
        ctx:input({ lean = lean, throttle = math.max(thr, 0), brakeRear = math.max(-thr, 0) })
    end

    ctx:ok(b:Bike().balance == "unicycle", "it runs the unicycle balance mode")
    ctx:ok(#b.wheels == 1, "on one wheel")
    ctx:wait(0.6)
    ctx:ok(ctx:st().grounded, "standing on its wheel")

    -- A shove, then 6 s of it held in place.
    b:GetPhysicsObject():SetAngleVelocity(Vector(30, 30, 0))
    local worstR, worstP = 0, 0
    local function watch()
        worstR = math.max(worstR, math.abs(ctx:st().roll))
        worstP = math.max(worstP, math.abs(ctx:st().pitch))
        return false
    end
    ctx:runUntil(6, function() controller(0) return watch() end)
    ctx:ok(IsValid(b:GetDriver()), "still aboard after the shove")
    ctx:log(string.format("worst lean %.1f, worst pitch %.1f deg", math.deg(worstR), math.deg(worstP)))
    ctx:between(math.deg(worstR), 0, 14, "worst roll", "deg")
    ctx:between(math.deg(worstP), 0, 14, "worst pitch", "deg")

    -- Then riding, 4 s: pedalling forward, the same controller.
    local start = b:GetPos()
    ctx:runUntil(4, function() controller(0.5) return watch() end)
    ctx:ok(IsValid(b:GetDriver()), "still aboard after riding")
    local moved = (b:GetPos() - start):Length()
    ctx:log(string.format("rode %.0f units, speed %.0f u/s", moved, ctx:st().speed))
    ctx:ok(moved > 60 or ctx.stoppedAtEdge, "it went somewhere: " .. math.floor(moved))
    ctx:between(math.deg(worstR), 0, 14, "worst roll over the whole 10 s", "deg")
    ctx:input({})
end)

--------------------------------------------------------------------------
-- penny_header: full front brake at 15 mph takes the rider over the bars, forward.
--
-- Written against the plant, where a header is what 0.5 g at the front patch does to a
-- mass centre 62 units up and 18 behind it. The penny-farthing's own rule (sv_penny.lua)
-- only decides it is a crash once the nose is 14 degrees down with the brake held; what
-- VPhysics can change is how soon the nose gets there, so the wait is long and the claim
-- is the reason ("header") and the direction of the throw.
--------------------------------------------------------------------------
T.Case("penny_header", { vehicle = "penny", timeout = 45,
    desc = "full front brake at 15 mph ejects the penny-farthing's rider forward, as a header" },
function(ctx)
    local b = ctx.bike
    ctx:ok(#b.wheels == 2 and b.wheels[1].drive and not b.wheels[2].drive, "the front wheel is the drive wheel")
    ctx:wait(0.5)
    if not ctx:accelerateTo(255, 16) then return end
    local why, throw, fwd
    hook.Add("BMX_Crashed", "BMX.TestHeader", function(bike, ply, reason)
        if bike == b then why = reason end
    end)
    hook.Add("BMX_RiderCrashed", "BMX.TestHeader", function(ply, v, bike)
        if bike == b then throw, fwd = v, bike:GetForward() end
    end)
    local v0 = ctx:st().speed
    ctx:log(string.format("braking from %.0f u/s (%.1f mph)", v0, BMX.ToMPH(v0)))
    ctx:input({ brakeFront = 1 })
    local out = ctx:waitUntil(function() return not IsValid(b:GetDriver()) end, 4, "the rider to go over the bars")
    ctx:wait(0.3)
    hook.Remove("BMX_Crashed", "BMX.TestHeader")
    hook.Remove("BMX_RiderCrashed", "BMX.TestHeader")
    ctx:ok(out, "the rider came off")
    ctx:ok(why == "header", "and it was a header: " .. tostring(why))
    if throw then
        ctx:log(string.format("thrown %.0f u/s forward, %.0f up", throw:Dot(fwd), throw.z))
        ctx:ok(throw:Dot(fwd) > v0 * 0.5, "thrown FORWARD, over the bars")
    else
        ctx:ok(false, "BMX_RiderCrashed did not fire")
    end
    ctx:input({})
end)

--------------------------------------------------------------------------
-- tandem_rides: a second bot boards the stoker's seat; with both pedalling the tandem
-- gets away quicker than with the captain alone, the captain steers, and the stoker's
-- seat is the one with pedals. Skipped, with a log line, when the server has no free
-- player slot (like passenger_mount_and_crash, whose second bot this one shares).
--------------------------------------------------------------------------
-- (Was wip, CI a326eb6: "alone 179, both 157, D does not turn it". The drive and the
-- steering were fine; the case was not. The stoker bot left over from the last run was
-- put back down on top of the new tandem and shoved it to 150 u/s before the "alone"
-- launch, and a pedalling stoker out-pushed the captain's rear brake, so the stops
-- rolled 870 units and the turn ran off the end of the test ground. Now the stoker
-- gets off first, both launches start from a standstill, the captain's brake cuts the
-- stoker's push (sv_tandem.lua) and the tandem's brake is sized for two.)
T.Case("tandem_rides", { vehicle = "tandem", timeout = 60,
    desc = "a second bot boards a tandem; both pedalling is quicker off the line than one, and the captain steers" },
function(ctx)
    local b = ctx.bike
    local pax, why = ensurePaxBot()
    if not pax then
        ctx:log("SKIPPED the stoker: " .. tostring(why))
        return
    end
    pax.BMXScripted = true
    -- Off whatever it sat on last run FIRST, then out of the way: ExitVehicle puts a
    -- player at the exit point, and done the other way round that was on top of this
    -- run's tandem, which it shoved to 150 u/s before the first launch (and a bot made
    -- this run spawns a tick late, at the spawn point the bike is on). Both launches
    -- below must start from a standstill to mean anything.
    if IsValid(pax:GetVehicle()) then pax:ExitVehicle() end
    ctx:wait(0.2)
    pax:SetPos(ctx.ground + Vector(-90, 80, 8))
    pax:SetVelocity(-pax:GetVelocity())

    ctx:wait(0.3)
    BMX.Passenger.TryBoard(b, pax, true)
    ctx:wait(0.4)
    -- Held still, not braked: S at a standstill paddles a bike backwards.
    local function standstill()
        ctx:input({})
        local phys = b:GetPhysicsObject()
        for _ = 1, 3 do
            phys:SetVelocity(vector_origin)
            phys:SetAngleVelocity(vector_origin)
            for _, w in ipairs(b.wheels) do w.omega = 0 end
            ctx:wait(0.1)
        end
    end
    standstill()
    ctx:ok(pax:InVehicle(), "the stoker is seated")
    ctx:ok(b:GetPaxPegs() == pax, "on the second seat")
    ctx:ok(b.paxSeats and b.paxSeats.pegs and b.paxSeats.pegs.pedals == true, "which has pedals")
    ctx:ok(b:GetDriver() == ctx.bot, "the captain is undisturbed")

    -- Off the line, twice: the stoker coasting, then pedalling. Two seconds each.
    local function launch(stoker)
        b.input.paxThrottle = stoker
        ctx:runUntil(2, nil, { throttle = 1 })
        local v = ctx:st().speed
        -- The stoker is still pedalling: the captain's brake is what stops it.
        ctx:runUntil(8, function() return ctx:st().speed < 8 end, { brakeRear = 1 })
        standstill()
        return v
    end
    local alone = launch(0)
    local both = launch(1)
    ctx:log(string.format("after 2 s: captain alone %.0f u/s, both pedalling %.0f u/s", alone, both))
    ctx:ok(both > alone * 1.03, "two pairs of legs are quicker off the line")

    -- The captain steers, the stoker's input does nothing: ride, lean right, yaw falls.
    b.input.paxThrottle = 1
    ctx:accelerateTo(110, 10)
    local y0 = b:GetAngles().y
    ctx:runUntil(1.5, nil, { throttle = 0.4, lean = 1 })
    local dy = math.AngleDifference(b:GetAngles().y, y0)
    ctx:log(string.format("right lean turned it %.0f deg", dy))
    ctx:ok(dy < -8, "the captain's D turns it right")
    ctx:ok(IsValid(b:GetDriver()) and b:GetPaxPegs() == pax, "both still aboard")
    b.input.paxThrottle = 0
    ctx:input({})
    -- The stoker leaves the server, not just the seat: a bot left standing on the test
    -- ground is a post every later case can ride into (lean_tracks_target@scooter
    -- circled into it and stopped dead, 0/3 after this case and 3/3 without it).
    -- ensurePaxBot makes a new one when a case wants one.
    if IsValid(pax:GetVehicle()) then pax:ExitVehicle() end
    pax:Kick("BMX test: stoker done")
end)

--------------------------------------------------------------------------
-- dh_lands_drop: a 4 m drop onto flat ground is soaked by the long travel: no crash, the
-- rider aboard, the bike on its wheels, and well short of bottoming out (peak compression
-- under 90% of the travel, where a BMX uses all of its).
--
-- WHAT THE 90% CAN AND CANNOT SEE. A chassis comes to rest on its axle boxes when the wheels
-- are pressed in by their own radius (BMX.CollisionBoxes), and that is 13.5 of this bike's 16:
-- 84%, reached on the offline plant from any drop over about 100 units. So this case holds the
-- bike to landing the drop, and dh_soaks_drop below is the one that measures the suspension.
-- The high pivot (13.5 of 17) is held to the same. The twin-link (13.5 of 14) and the four-bar
-- (14.5 of 15) are not: they do run out on a drop this big, which is no fault, and a limit
-- raised until they passed could not fail on any of the four.
--
-- The drop is the way crash_ejects makes its fall: through the physics object, from 160
-- units up, with a little forward speed. What can differ on VPhysics is the spring's
-- w * dt at the soak (the damper is clamped to the effective mass, so it is stable at any
-- setting) and so how much of the travel the drop takes; the band is wide.
--------------------------------------------------------------------------
T.Case("dh_lands_drop", { vehicle = "dh", timeout = 40,
    desc = "the downhill bike lands a 4 m drop: no crash, rider aboard, the suspension does not bottom out" },
function(ctx)
    local b = ctx.bike
    local travel = ctx.cfg.Wheel.restLength
    ctx:ok(travel >= 14, "long travel: " .. travel)
    ctx:wait(ctx.cfg.Crash.grace + 0.3)
    local crashed
    hook.Add("BMX_Crashed", "BMX.TestDhDrop", function(bike, ply, reason) if bike == b then crashed = reason end end)
    local phys = b:GetPhysicsObject()
    phys:SetPos(b:GetPos() + Vector(0, 0, 160), true)
    phys:SetAngles(Angle(0, b:GetAngles().y, 0))
    phys:SetVelocity(Vector(100, 0, 0))
    phys:Wake()
    local peak = 0
    local landed = false
    ctx:waitUntil(function()
        for _, w in ipairs(b.wheels) do peak = math.max(peak, w.compression or 0) end
        if not ctx:st().grounded then landed = false elseif not landed then landed = CurTime() end
        return landed and CurTime() - landed > 1
    end, 6, "the landing")
    hook.Remove("BMX_Crashed", "BMX.TestDhDrop")
    ctx:log(string.format("peak compression %.1f of %.0f", peak, travel))
    ctx:ok(landed, "it landed")
    ctx:ok(crashed == nil, "no crash: " .. tostring(crashed))
    ctx:ok(IsValid(b:GetDriver()), "the rider is aboard")
    ctx:ok(ctx:st().grounded, "on its wheels")
    ctx:between(peak, 4, travel * 0.9, "peak compression", "u")
    ctx:input({})
end)
T.Variant("dh_lands_drop", "highpivot")

--------------------------------------------------------------------------
-- dh_soaks_drop: a 0.75 m drop is taken by the suspension alone, with travel to spare, on each
-- of the four downhill frames. The measure is what a wheel can really be pressed in: its travel,
-- or its radius where that is less.
--
-- FIVE DROPS: THEIR AVERAGE IS MEASURED, AND NONE MAY BOTTOM OUT. The bike falls 3 units in a tick, so a wheel is 0 to 3
-- units into the ground when it is first found there, and that alone moves the peak by 15% to
-- 20% of the travel: one drop passed or failed by luck (the high pivot, 4 of 6, CI 7a30255).
-- The five start 0.6 apart, which covers the tick.
--
-- WHERE THE LIMITS ARE FROM: a real server, 2026-12-25, thirty drops each. A BMX uses 95% to 98%
-- every time. The downhill bikes' worst are 92% (downhill), 85% (four-bar) and 89% (twin-link).
-- Judged by its worst drop at 94%, the downhill bike still failed 2 runs in 30 (12.75 of 13.5);
-- its average was 79% to 86% in them, the other three bikes' 72% to 80%.
-- From 1 m, where this case began, all four reach 98% on an unlucky tick. The offline plant
-- reads about 2 units lower and showed none of it.
--------------------------------------------------------------------------
T.Case("dh_soaks_drop", { vehicle = "dh", timeout = 60,
    desc = "the downhill bike takes a 0.75 m drop on its suspension, with travel to spare, wherever in the tick it lands" },
function(ctx)
    local b, W = ctx.bike, ctx.cfg.Wheel
    local usable = math.min(W.restLength, W.radius)
    ctx:wait(ctx.cfg.Crash.grace + 0.3)
    local rest, yaw = b:GetPos(), b:GetAngles().y
    local peaks, all = {}, {}
    for i = 0, 4 do
        putBike(ctx, rest + Vector(0, 0, 30 + i * 0.6), Angle(0, yaw, 0), Vector(100, 0, 0))
        b:GetPhysicsObject():Wake()
        local peak, landed, flown = 0, false, false
        if not ctx:waitUntil(function()
            if not ctx:st().grounded then flown, landed = true, false
            elseif flown then
                for _, w in ipairs(b.wheels) do peak = math.max(peak, w.compression or 0) end
                landed = landed or CurTime()
            end
            return landed and CurTime() - landed > 1
        end, 6, "landing " .. (i + 1)) then return end
        peaks[#peaks + 1], all[#all + 1] = peak, string.format("%.1f", peak)
    end
    local mean, worst = 0, 0
    for _, p in ipairs(peaks) do mean, worst = mean + p / #peaks, math.max(worst, p) end
    ctx:log(string.format("peak compression %.1f of %.1f, the average of %s", mean, usable, table.concat(all, " ")))
    ctx:ok(IsValid(b:GetDriver()), "the rider is aboard")
    ctx:ok(ctx:st().grounded, "on its wheels")
    ctx:between(mean, usable * 0.4, usable * 0.9, "peak compression", "u")
    ctx:between(worst, 0, usable * 0.97, "the worst of them", "u")
    ctx:input({})
end)
for _, bike in ipairs({ "twinlink", "fourbar", "highpivot" }) do T.Variant("dh_soaks_drop", bike) end

--------------------------------------------------------------------------
-- THE MOTOR VEHICLES (G14, G15). Each rides `vehicle = "<id>"`, like the cart and
-- the fixie, so the suite's "every other case is a stock case" check holds. Written
-- against the offline plant (tests/test_motor.lua has the same claims there, with
-- the plant's numbers); NOT RUN on a real server yet, so the bands are wide and
-- say what they are about, not what the plant measured.
--------------------------------------------------------------------------
T.Case("ebike_top_speed", { vehicle = "ebike", timeout = 30,
    desc = "an e-bike at assist level 3 on the flat holds the assist limit: the motor fades out at bmx_ebike_limit and the legs cannot take it further" },
function(ctx)
    local b = ctx.bike
    BMX.SetAssist(b, 3)
    local limit = BMX.Motor.LimitUps()
    ctx:ok(BMX.Motor.Level(b) == 3, "assist level 3")

    local peak = 0
    ctx:runUntil(9, function()
        local st = ctx:st()
        if st.grounded and st.speed > peak then peak = st.speed end
        return false
    end, { throttle = 1 })
    ctx:log(string.format("peak %.0f u/s (%.1f km/h) against a limit of %.0f u/s%s", peak, BMX.ToKMH(peak), limit,
        ctx.stoppedAtEdge and " (reached the edge of the test ground)" or ""))
    ctx:ok(peak > limit * 0.8, "it got up to the limit's neighbourhood (else the run was too short to judge)")
    ctx:between(peak, limit * 0.8, limit * 1.05, "top speed on assist", "u/s")
    ctx:ok(IsValid(b:GetDriver()), "rider still aboard (level 3 does not loop the bike)")

    -- The pack was worked, and the HUD's number is networked.
    local cap = BMX.Motor.CapacityWh(b:Bike())
    if cap then
        ctx:ok(ctx:st().battery < cap, "the battery went down with the motor's work")
        ctx:between(b:GetBattery(), 0.5, 1, "networked charge", "of full")
    else
        ctx:ok(b:GetBattery() == -1, "an infinite pack is networked as -1")
    end
    -- Level 0 is a heavy bicycle: slower than the limit, and the pack is not touched.
    ctx:input({})
    ctx:wait(1.5)
    BMX.SetAssist(b, 0)
    local before = ctx:st().battery
    ctx:runUntil(4, nil, { throttle = 1 })
    ctx:ok(ctx:st().battery == before, "level 0 draws nothing")
end)

T.Case("dirtbike_wheelie_on_clutch_pop", { vehicle = "dirtbike", timeout = 30,
    desc = "the dirt bike revved with the clutch in and the lever let go with the throttle open pops its front wheel up; the same throttle with the clutch alone does not" },
function(ctx)
    local b = ctx.bike
    local f = ctx:wheels()
    ctx:ok(BMX.Gears.Count(b) == 5, "five gears")

    -- Revved on the spot with the clutch pulled in: the engine runs up, the bike goes nowhere.
    ctx:runUntil(1.5, nil, { throttle = 1, clutch = true })
    ctx:log(string.format("revved to %.0f rpm, %.0f u/s", ctx:st().rpm or 0, ctx:st().speed))
    ctx:between(ctx:st().rpm or 0, 7000, 11500, "rpm with the clutch in", "rpm")
    ctx:between(ctx:st().speed, 0, 20, "speed with the clutch in", "u/s")

    -- Let go.
    local maxPitch, up, t0, last = 0, 0, CurTime(), CurTime()
    ctx:runUntil(2.5, function()
        local now = CurTime()
        if not f.onGround then up = up + (now - last) end
        last = now
        maxPitch = math.max(maxPitch, ctx:st().pitch)
        return false
    end, { throttle = 1 })
    ctx:log(string.format("max pitch %.0f deg, front wheel up %.2f s", math.deg(maxPitch), up))
    ctx:between(math.deg(maxPitch), 10, 85, "peak pitch after the pop", "deg")
    ctx:between(up, 0.2, 2.4, "front wheel off the ground", "s")
    ctx:ok(IsValid(b:GetDriver()), "rider still aboard")

    -- THE CONTROL: the same bike, the same throttle, the clutch left alone, does not wheelie.
    ctx:input({})
    ctx:wait(2)
    ctx:runUntil(3, nil, { brakeRear = 1 })
    ctx:wait(0.5)
    local plain, upPlain, last2 = 0, 0, CurTime()
    ctx:runUntil(1.5, function()
        local now = CurTime()
        if not f.onGround then upPlain = upPlain + (now - last2) end
        last2 = now
        plain = math.max(plain, ctx:st().pitch)
        return false
    end, { throttle = 1 })
    ctx:log(string.format("a plain launch: max pitch %.0f deg, front up %.2f s", math.deg(plain), upPlain))
    ctx:between(math.deg(plain), -5, 14, "pitch on a plain launch", "deg")
end)

-- (Was wip, CI 2649522: "deepest compression 2.9 of 12.0". The suspension was fine;
-- the reading stopped too soon. Air mode ends on the very tick a wheel touches, when
-- the strut has only just met the ground, so the sample ended at the static sag. Read
-- through the settle, the landing takes 11.6 of the 12 units (measured on gm_flatgrass,
-- 4 runs, 11.6..11.7): the soak's 250 u/s into the long travel, all of it used and
-- the bump stop not reached.)
T.Case("dirtbike_lands_big_jump", { vehicle = "dirtbike", timeout = 30,
    desc = "the dirt bike dropped 250 units lands on its wheels, uses its travel and keeps its rider" },
function(ctx)
    local b = ctx.bike
    local phys = b:GetPhysicsObject()
    if not ctx:ok(IsValid(phys), "a physics object") then return end
    ctx:wait(ctx.cfg.Crash.grace + 0.3)

    local crashed = false
    hook.Add("BMX_Crash", "BMX.TestBigJump", function(e) if e == b then crashed = true end end)

    phys:SetPos(ctx.ground + Vector(0, 0, 250), true)
    phys:SetAngles(Angle(0, 0, 0))
    phys:SetVelocity(Vector(120, 0, 0))
    phys:SetAngleVelocity(Vector(0, 0, 0))
    phys:Wake()

    local f, r = ctx:wheels()
    local deepest = 0
    ctx:ok(ctx:waitUntil(function()
        deepest = math.max(deepest, f.compression or 0, r.compression or 0)
        return ctx:st().airMode
    end, 1, "the drop to be a flight"), "air mode engaged")
    ctx:waitUntil(function()
        deepest = math.max(deepest, f.compression or 0, r.compression or 0)
        return ctx:st().grounded and not ctx:st().airMode
    end, 4, "the landing")
    local t0 = CurTime()
    ctx:waitUntil(function()
        deepest = math.max(deepest, f.compression or 0, r.compression or 0)
        return CurTime() - t0 >= 1.2
    end, 3, "the landing to settle")
    hook.Remove("BMX_Crash", "BMX.TestBigJump")

    ctx:log(string.format("deepest compression %.1f of %.1f travel, roll %.0f deg", deepest, ctx.cfg.Wheel.restLength,
        math.deg(ctx:st().roll)))
    ctx:ok(not crashed, "no crash on a 250 unit drop")
    ctx:ok(IsValid(b:GetDriver()), "the rider is still aboard")
    ctx:ok(f.onGround and r.onGround, "on both wheels afterwards")
    ctx:between(deepest, ctx.cfg.Wheel.restLength * 0.4, ctx.cfg.Wheel.restLength * 2.2, "suspension compression on landing", "u")
    ctx:between(math.deg(math.abs(ctx:st().roll)), 0, 20, "roll once it has settled", "deg")
end)

-- G30: PREDICTION IS DISPLAY-ONLY, and the lag compensation is a no-op for a
-- rider who is on the ground.
--
-- A bot cannot be given net_fakelag, so this is the half that CAN be asserted
-- headless: the client's prediction code is not on this realm at all (nothing the
-- server simulates can read it), and with bmx_lagcomp ON a scripted rider's ride
-- is the ride it always was -- the lean follows the shared controller's own
-- smoothing, and a hop released on the ground still leaves it (the grace only
-- ever turns a press that arrived in the air into one that counts on the ground).
--------------------------------------------------------------------------
T.Case("predict_display_only", { timeout = 40,
    desc = "bmx_lagcomp 1 changes nothing for a rider on the ground: the lean reaches its target at BMX.Lean's rate, a ground hop still hops, and no client prediction exists server-side" },
function(ctx)
    T.ConVar(ctx, "bmx_lagcomp", 1)
    ctx:ok(BMX.PredictRollOffset == nil, "the client's prediction is not loaded on the server")
    ctx:ok(BMX.Lean and BMX.Predict, "the shared controller is loaded on the server")
    if not ctx:accelerateTo(160, 12) then return end

    ctx:input({ throttle = 0.5, lean = 1 })
    local t0 = CurTime()
    ctx:waitUntil(function() return CurTime() - t0 >= 0.6 end, 3, "the lean")
    ctx:between(ctx.bike.input.lean, 0.95, 1.0001, "the smoothed lean reached its target (3/s, so 0.34 s)")
    ctx:ok(ctx:st().roll > math.rad(5), "the bike leaned right")
    ctx:ok((ctx.bike.input.cmdAge or 0) == 0, "no back-dating for a scripted rider")

    ctx:input({ throttle = 0.5 })
    ctx:wait(1.0)
    local z0 = ctx.bike:GetPos().z
    ctx:hop()
    local up = ctx:waitUntil(function()
        local f, r = ctx:wheels()
        return not f.onGround and not r.onGround
    end, 1.5, "both wheels to leave the ground")
    ctx:ok(up, "a hop released on the ground leaves it with bmx_lagcomp on")
    ctx:ok(IsValid(ctx.bike:GetDriver()), "rider aboard")
end)

--------------------------------------------------------------------------
-- THE KICK SCOOTER (G24), on the real engine. NOT RUN YET: no server was to hand when
-- these were written, and the bands are wide for that reason. They ride
-- `vehicle = "scooter"`: two small wheels, the bike's single-track balance and the
-- board's push, so what they check is that the three work together on VPhysics.
--
-- The shipped riding cases that make no assumption about pedals also run on it, as
-- "<case>@scooter" (below); the cases here are the ones that are about a scooter.
--------------------------------------------------------------------------

-- Write the scooter's keys the way the bike's decoder would: W is the kick (throttle on the
-- ground), S the rear fender brake, A / D the lean. Anything omitted is neutral.
local function scooterInput(ctx, t)
    t = t or {}
    ctx:input({ throttle = t.push and 1 or 0, brakeRear = t.brake and 1 or 0, lean = t.lean or 0,
                pitch = t.pitch or 0 })
    ctx.bike.input.whip, ctx.bike.input.bar = t.whip or 0, t.bar or 0
end

-- Kick until `speed`, or give up. Returns whether it got there on the ground.
-- (st.fwdSpeed is nil for the scooter as for the board: st.speed, CI a326eb6.)
local function scooterTo(ctx, speed, timeout)
    local got = false
    scooterInput(ctx, { push = true })
    local ok = ctx:runUntil(timeout or 10, function()
        got = (ctx:st().speed or 0) >= speed
        return got
    end)
    return ok and got
end

T.Case("scooter_pushes_to_speed", { vehicle = "scooter", timeout = 40,
    desc = "the scooter: W kicks it up to speed, stroke by stroke, upright on two small wheels, and the fender brake (S) stops it" },
function(ctx)
    local b = ctx.bike
    ctx:ok(#b.wheels == 2, "two wheels: " .. #b.wheels)
    ctx:ok(b:Bike().balance == "singletrack" and b:Bike().drive.kind == "push", "the bike's balance and the board's push")
    local start = b:GetPos()
    local kicks, was, peakRoll = 0, false, 0
    scooterInput(ctx, { push = true })
    local grounded = ctx:runUntil(9, function()
        local st = ctx:st()
        local k = st.board and st.board.ps.kicking or false
        if k and not was then kicks = kicks + 1 end
        was = k
        peakRoll = math.max(peakRoll, math.abs(st.roll))
        if ctx.runway > 0 and b:GetPos():Distance(start) > ctx.runway then return true end
        return (st.speed or 0) > 230
    end)
    ctx:ok(grounded, "it stayed on the ground")
    local v = (ctx:st().speed or 0)
    ctx:log(string.format("%.0f u/s after %d kicks, %.0f units", v, kicks, (b:GetPos() - start):Length()))
    ctx:between(v, 110, 330, "speed from kicking", "u/s")
    ctx:ok(kicks >= 3, "it kicked more than once: " .. kicks)
    ctx:between(math.deg(peakRoll), 0, 25, "roll while kicking", "deg")
    ctx:ok(IsValid(b:GetDriver()), "rider still aboard")

    scooterInput(ctx, {})
    ctx:wait(1.0)
    local coast = (ctx:st().speed or 0)
    ctx:ok(coast > v * 0.7, "it coasts: " .. math.floor(v) .. " -> " .. math.floor(coast))
    scooterInput(ctx, { brake = true })
    ctx:wait(1.5)
    ctx:ok((ctx:st().speed or 0) < coast * 0.5, "the fender brake slows it: " .. math.floor(coast) .. " -> " .. math.floor((ctx:st().speed or 0)))
    ctx:ok(IsValid(b:GetDriver()), "and the rider is still on")
    scooterInput(ctx, {})
end)

T.Case("scooter_carves_without_tipping", { vehicle = "scooter", timeout = 40,
    desc = "the scooter: A and D lean it round, both ways, the bars follow, and the rider stays on" },
function(ctx)
    local b = ctx.bike
    if not scooterTo(ctx, 110, 9) then ctx:ok(false, "it did not get up to speed") return end
    local function turn(lean)
        scooterInput(ctx, { lean = lean })
        local last, total, steer, peakRoll = b:GetAngles().y, 0, 0, 0
        ctx:runUntil(2.2, function()
            local y = b:GetAngles().y
            total = total + ((y - last + 540) % 360 - 180)
            last = y
            steer = math.max(steer, math.abs(ctx:wheels().steer or 0))
            peakRoll = math.max(peakRoll, math.abs(ctx:st().roll))
        end)
        return total, steer, peakRoll
    end
    local right, steerR, rollR = turn(1)
    ctx:log(string.format("right %.0f deg, steer %.2f, roll %.0f deg", right, steerR, math.deg(rollR)))
    ctx:ok(right < -20, "D goes round to the right: " .. math.floor(right))
    ctx:ok(steerR > 0.02, "the fork turned")
    local left = turn(-1)
    ctx:ok(left > 20, "A to the left: " .. math.floor(left))
    ctx:ok(IsValid(b:GetDriver()), "rider still aboard")
    scooterInput(ctx, {})
end)

-- (Was wip, "written without a server": first run on one 2026-10-08, the deck goes
-- 5.3 rad round, finishes, lands and pays a Tailwhip.)
T.Case("scooter_tailwhip_lands", { vehicle = "scooter", timeout = 45,
    desc = "the scooter: a hop, then LMB + A held for half a second in the air: the deck goes round the bars, finishes by itself, lands, and pays a Tailwhip" },
function(ctx)
    local b = ctx.bike
    local landed, crashed = {}, nil
    hook.Add("BMX_TrickLanded", "BMX.Test.ScooterWhip", function(ply, t) landed[#landed + 1] = t.name end)
    hook.Add("BMX_Crash", "BMX.Test.ScooterWhip", function(e, ply, reason) if e == b then crashed = reason end end)
    if not scooterTo(ctx, 140, 9) then ctx:ok(false, "it did not get up to speed") return end
    scooterInput(ctx, { push = true })
    ctx:hop()
    local air = ctx:waitUntil(function() return ctx:st().airMode end, 2, "air mode to engage")
    ctx:ok(air, "the hop left the ground")
    -- LMB + A: the whip, the deck round the steer axis. Held 0.47 s (a turn is 0.55 s at the rate; past
    -- 270 degrees it finishes by itself).
    local t0, peak = CurTime(), 0
    while CurTime() - t0 < 0.47 and ctx:st().airMode do
        scooterInput(ctx, { whip = 1 })
        peak = math.max(peak, math.abs(ctx:st().parts and ctx:st().parts.whip.angle or 0))
        coroutine.yield()
    end
    scooterInput(ctx, {})
    ctx:ok(peak > 3.5, "the deck went well round: " .. string.format("%.1f rad", peak))
    ctx:waitUntil(function() return ctx:st().grounded and not ctx:st().airMode end, 3, "the landing")
    ctx:wait(0.4)
    hook.Remove("BMX_TrickLanded", "BMX.Test.ScooterWhip")
    hook.Remove("BMX_Crash", "BMX.Test.ScooterWhip")
    local paid = false
    for _, n in ipairs(landed) do if n:find("Tailwhip", 1, true) then paid = true end end
    ctx:ok(crashed == nil, "it did not crash: " .. tostring(crashed))
    ctx:ok(paid, "a Tailwhip was paid: " .. table.concat(landed, ", "))
    ctx:ok(IsValid(b:GetDriver()), "rider still aboard")
    ctx:ok(math.abs(ctx:st().parts.whip.angle or 0) < 0.05, "the deck is back in line")
end)

T.Case("scooter_50_50_on_rail", { vehicle = "scooter", timeout = 40,
    desc = "the scooter: hopping onto a park flat rail along it locks a 50-50 with the deck on the rail, and pays it" },
function(ctx)
    local g = ctx.ground
    local b = ctx.bike
    local rail = BMX.Park.Build("flatrail", { 2 })
    local at = Vector(g.x + 500, g.y, g.z)
    if not parkPiece(ctx, "flatrail", { 2 }, at, 0) then return end
    ctx:wait(0.3)
    local line = BMX.Park.WorldGrind(rail, at, 0)[1]

    local landed = {}
    hook.Add("BMX_TrickLanded", "BMX.Test.Scooter5050", function(ply, t) landed[#landed + 1] = t.name end)
    scooterInput(ctx, {})
    local crank = BMX.GrindPointsFor(b:Bike(), ctx.cfg).crank
    local ang = Angle(0, 0, 0)
    local off = ang:Forward() * crank.x - ang:Right() * crank.y + ang:Up() * crank.z
    local phys = b:GetPhysicsObject()
    phys:SetAngles(ang)
    phys:SetPos(Vector(line.a.x + 8, line.a.y, line.a.z + 5) - off)
    phys:SetVelocity(Vector(240, 0, -30))
    phys:SetAngleVelocity(Vector(0, 0, 0))
    ctx:st().grounded, ctx:st().groundedFor = false, 0

    local started, move, endedWhy = false, nil, nil
    hook.Add("BMX_GrindEnded", "BMX.Test.Scooter5050", function(e, kind, why) if e == b then endedWhy = endedWhy or why end end)
    ctx:waitUntil(function()
        local gr = ctx:st().grind
        if gr then started, move = true, gr.move end
        return endedWhy ~= nil
    end, 5, "the grind to end")
    hook.Remove("BMX_GrindEnded", "BMX.Test.Scooter5050")
    hook.Remove("BMX_TrickLanded", "BMX.Test.Scooter5050")
    ctx:ok(started and move == "scooter_5050", "locked into a 50-50: " .. tostring(move))
    ctx:ok(endedWhy == "end" or endedWhy == "slow", "let go where the rail ends: " .. tostring(endedWhy))
    local paid = false
    for _, n in ipairs(landed) do if n == "50-50" then paid = true end end
    ctx:ok(paid, "a 50-50 was paid: " .. table.concat(landed, ", "))
    ctx:ok(IsValid(b:GetDriver()), "rider still aboard")
end)

-- THE SHIPPED RIDING CASES that make no assumption about pedals, on the scooter too.
for _, name in ipairs({ "rest", "parked_on_stand", "fallen_is_picked_up", "lean_steers", "lean_tracks_target",
                        "bunny_hop", "air_mode", "crash_ejects", "into_a_wall_stops", "climbs_curb_slow",
                        "curb_no_pop" }) do
    -- (The two curb cases were wip from CI a326eb6: rear wheel not over, 2.8 u low on
    -- top, rider off in curb_no_pop. Since the impact fixes (04141d0, d2d700d: the
    -- strut's fresh contact capped at its travel, side hits soaked) both pass: ride
    -- height on top 4.8..5.0, peak 0.8..0.9 g.)
    T.Variant(name, "scooter")
end

--------------------------------------------------------------------------
-- INLINE SKATES (G25), on the real engine. NOT RUN YET: no server was to hand when these
-- were written, so the bands are wide and the first run is expected to move some of them.
--
-- A WORN vehicle has no entity (sv_test.lua, setupWorn): the case's bot is put on the test
-- ground, stopped and equipped, ctx.worn is its wearer state and ctx.bike is nil. The bot
-- is scripted, so these write ctx.worn.input directly, as the usercmd decoder would, and
-- the engine's own movement does the collisions on the velocity the skates' step writes.
-- What they find out, that the offline suite cannot, is whether the player really glides
-- (Entity:SetFriction 0 and the zeroed walk keys: sv_skates.lua) and keeps the speed it was given.
--------------------------------------------------------------------------

-- Write the skater's keys the way the decoder does. Anything omitted is neutral; `eyeYaw` is left
-- nil so that A and D (`turn`) steer, as for a bot.
local function skateInput(ctx, t)
    t = t or {}
    local i = ctx.worn.input
    i.fwd, i.turn = t.fwd or 0, t.turn or 0
    i.w, i.s, i.a, i.d = (t.fwd or 0) > 0, (t.fwd or 0) < 0 or t.brake or false, (t.turn or 0) > 0, (t.turn or 0) < 0
    i.jump, i.crouch, i.brake = t.jump or false, t.crouch or false, t.brake or false
    i.brakeMode = t.brakeMode or "tstop"
    i.eyeYaw = nil
end

local function planarSpeed(p)
    local v = p:GetVelocity()
    return math.sqrt(v.x * v.x + v.y * v.y)
end

T.Case("skates_stride_to_speed", { vehicle = "skates", timeout = 40,
    desc = "inline skates: W strides the player up to speed on the engine's own movement, the legs alternating, and a T-stop stops them" },
function(ctx)
    local p, w = ctx.bot, ctx.worn
    ctx:ok(p:GetFriction() == 0, "the engine's friction is off, so the player can glide")
    ctx:ok(w.def.worn and w.def.balance == "skates", "the worn skates mode")
    local start = p:GetPos()
    local feet, last, peak = 0, nil, 0
    skateInput(ctx, { fwd = 1 })
    local t0 = CurTime()
    while CurTime() - t0 < 8 do
        local v = planarSpeed(p)
        peak = math.max(peak, v)
        if w.sk.foot ~= last then feet = feet + 1 last = w.sk.foot end
        if ctx.runway > 0 and p:GetPos():Distance(start) > ctx.runway then break end
        if v > 230 then break end
        coroutine.yield()
    end
    local v = planarSpeed(p)
    ctx:log(string.format("%.0f u/s (peak %.0f) after %.1f s, %.0f units, %d strides",
        v, peak, CurTime() - t0, p:GetPos():Distance(start), feet))
    ctx:between(peak, 110, 440, "speed from striding", "u/s")
    ctx:ok(feet >= 3, "the legs alternated: " .. feet)
    ctx:ok(p:Alive(), "the player is fine")
    ctx:ok(p:GetPos():Distance(start) > 150, "it went somewhere: the engine kept the velocity the step wrote")

    skateInput(ctx, {})
    ctx:wait(1.0)
    local coast = planarSpeed(p)
    ctx:ok(coast > peak * 0.55, "it coasts, a skater glides: " .. math.floor(peak) .. " -> " .. math.floor(coast))
    skateInput(ctx, { brake = true })
    ctx:wait(1.2)
    ctx:ok(planarSpeed(p) < coast * 0.4, "a T-stop stops it: " .. math.floor(coast) .. " -> " .. math.floor(planarSpeed(p)))
    skateInput(ctx, {})
end)

-- SPACE on flat ground. The step writes the jump's speed (235 u/s up), but the engine keeps a
-- player on the ground below 250 u/s (sv_optimizedmovement) and its walk move zeroes the
-- vertical speed, so on a real client SPACE never jumped (2026-10-19). S.Apply lets go of
-- the ground itself now.
T.Case("skates_flat_jump", { vehicle = "skates", timeout = 30,
    desc = "inline skates: SPACE on flat ground jumps the skater off the engine's ground, and they land on their skates" },
function(ctx)
    local p, w = ctx.bot, ctx.worn
    skateInput(ctx, { fwd = 1 })
    ctx:wait(1.0)
    skateInput(ctx, {})
    ctx:wait(0.3)
    local z0 = p:GetPos().z
    local top, left = z0, false
    skateInput(ctx, { jump = true })
    local t0 = CurTime()
    while CurTime() - t0 < 1.2 do
        top = math.max(top, p:GetPos().z)
        if not p:IsOnGround() then left = true end
        if CurTime() - t0 > 0.2 then skateInput(ctx, {}) end
        coroutine.yield()
    end
    skateInput(ctx, {})
    ctx:log(string.format("rose %.1f units", top - z0))
    ctx:ok(left, "the engine let go of the ground")
    ctx:between(top - z0, 25, 70, "the jump's height", "u")
    ctx:wait(0.6)
    ctx:ok(p:IsOnGround(), "landed")
    ctx:ok(p:Alive() and BMX.Worn.Of(p) ~= nil, "still alive and on skates")
end)

-- It paid 'Air Time' and no 'Soul Grind' because the grind lasted 0.21 s (under
-- Grind.minTime): put over the rail from standing, the engine's ground flag was
-- still the floor's, so SPACE jumped the skater up past the rail and it locked
-- on late, near the end. S.Observe now checks the flag after a teleport.
T.Case("skates_soul_grind", { vehicle = "skates", timeout = 40,
    desc = "inline skates: SPACE in the air over a park flat rail along it locks a soul grind, the soles on the rail's top, and pays it" },
function(ctx)
    local g = ctx.ground
    local p, w = ctx.bot, ctx.worn
    local rail = BMX.Park.Build("flatrail", { 2 })
    local at = Vector(g.x + 500, g.y, g.z)
    if not parkPiece(ctx, "flatrail", { 2 }, at, 0) then return end
    ctx:wait(0.3)
    local line = BMX.Park.WorldGrind(rail, at, 0)[1]
    ctx:log(string.format("rail %.0f long, top at +%.0f", line.b.x - line.a.x, line.a.z - g.z))

    local landed = {}
    hook.Add("BMX_TrickLanded", "BMX.Test.SkatesSoul", function(ply, t) landed[#landed + 1] = t.name end)
    local endedWhy
    local heldFor
    hook.Add("BMX_WornGrindEnded", "BMX.Test.SkatesSoul", function(ply, id, move, why, t)
        if ply == p and not endedWhy then endedWhy, heldFor = why, t end
    end)
    -- In the air, a little over the rail's start, along it, SPACE held.
    p:SetPos(Vector(line.a.x + 8, line.a.y, line.a.z + 6))
    p:SetVelocity(Vector(240, 0, -30) - p:GetVelocity())
    w.sk.heading = 0
    w.expect = nil
    skateInput(ctx, { jump = true })

    local started, move, worstUp, worstSide = false, nil, 0, 0
    ctx:waitUntil(function()
        local gr = w.st.grind
        if gr then
            started, move = true, gr.move
            worstUp = math.max(worstUp, math.abs(p:GetPos().z - (line.a.z + ctx.cfg.Grind.clearance)))
            worstSide = math.max(worstSide, math.abs(p:GetPos().y - line.a.y))
            -- A and D hold the meter near zero: A (turn +1) lowers it.
            local m = w.meter or 0
            skateInput(ctx, { jump = true, turn = m > 0.1 and 1 or (m < -0.1 and -1 or 0) })
        end
        return endedWhy ~= nil
    end, 6, "the grind to end")
    hook.Remove("BMX_WornGrindEnded", "BMX.Test.SkatesSoul")
    hook.Remove("BMX_TrickLanded", "BMX.Test.SkatesSoul")
    skateInput(ctx, {})
    ctx:log(string.format("on the rail %.2f s, ended '%s'", heldFor or -1, tostring(endedWhy)))
    ctx:ok(started and move == "skate_soul", "locked into a soul grind: " .. tostring(move))
    ctx:ok(endedWhy == "end" or endedWhy == "slow", "let go where the rail ends: " .. tostring(endedWhy))
    ctx:between(worstUp, 0, 4, "the soles stayed on the rail's top", "u")
    ctx:between(worstSide, 0, 4, "and on its line", "u")
    local paid = false
    for _, n in ipairs(landed) do if n == "Soul Grind" then paid = true end end
    ctx:ok(paid, "a Soul Grind was paid: " .. table.concat(landed, ", "))
    ctx:ok(p:Alive() and BMX.Worn.Of(p) ~= nil, "still alive and on skates")
end)
