--[[--------------------------------------------------------------------------
    bmx/sh_config.lua

    Every tunable number in the simulation, in one table.

    UNITS. Source works in inches and kilograms:
        distance   1 unit  = 1 inch, 1 metre = 39.37 units
        mass       kilograms
        force      kg * units/s^2   (so F = m*a with a in units/s^2)
        torque     kg * units^2/s^2
        angles     RADIANS inside the simulation, degrees only at the edges

    Source gravity is 600 u/s^2. Real gravity is 386 u/s^2. The engine is
    therefore ~1.55x "heavy", which is why the derived-from-reality numbers
    below still need a tuning pass: a real BMX in Source gravity feels sluggish
    until the drive torque and grip are scaled up to match. Where a default came
    from a real-world figure the figure is named, so a future tuner knows which
    numbers are physics and which are taste.

    Anything here can be overridden per bike in sh_bikes.lua, and the ones a
    tuner touches every five minutes are also exposed as convars (see the
    CONVARS block at the bottom) so you can tune without a map reload.
----------------------------------------------------------------------------]]

BMX = BMX or {}
BMX.Config = BMX.Config or {}

local C = BMX.Config

--------------------------------------------------------------------------
-- CHASSIS
--------------------------------------------------------------------------
C.Chassis = {
    -- Bike + rider. A BMX is ~11 kg, a rider ~75 kg. The rider is part of the
    -- sprung mass because we never simulate them separately.
    mass = 86,

    -- Collision hull, local space. Entity origin sits on the AXLE LINE (the
    -- height of both wheel centres), so the ground is at z = -10.
    --
    -- The hull is TALL because it stands in for the rider as well as the frame:
    -- a rider clips walls, and a hull that stops at the top tube lets them ride
    -- through one. Its floor is at z = +2, i.e. 12 units clear of the ground,
    -- because the raycast wheels hold the bike up and a hull that touches the
    -- ground fights them and makes the bike buzz.
    -- THE HULL IS ALSO THE MASS CENTRE, and that is not a coincidence to be
    -- tidied away later. **GMod has no PhysObj:SetMassCenter** -- GetMassCenter
    -- exists, the setter does not (verified on a live server, 2026-08-20). So
    -- the only way to place the centre of mass is to place the BOX: VPhysics
    -- puts the COM at the geometric centre of the hull it was given.
    --
    -- These bounds are therefore chosen to put the COM at (-2, 0, 20):
    --     x: (-18 + 14) / 2 = -2      slightly rearward, for the load split
    --     y: (-4  +  4) / 2 =  0
    --     z: (  2 + 38) / 2 = 20      a standing rider's mass above the axles
    --
    -- MOVING EITHER BOUND MOVES THE CENTRE OF MASS. The height is load-bearing:
    -- it sets the gravity torque the balance controller has to fight when
    -- leaning, and how readily rear drive force lifts the front, which is where
    -- wheelies come from without being scripted. Dropping it toward the axle is
    -- the classic arcade cheat; it makes the bike almost untippable and kills
    -- wheelies stone dead.
    --
    -- The entity verifies the actual COM against massCenterExpected at spawn
    -- and complains if they diverge, so this can never silently drift again.
    hullMin = Vector(-18, -4,  2),
    hullMax = Vector( 14,  4, 38),

    -- THE WHEELS HAVE VOLUME TOO, for the ground to push on when the bike is
    -- down. The suspension is raycasts with no collision, so a bike on its
    -- nose or side used to put its wheels into the floor: the front wheel
    -- reaches 15 units past the body box and 12 below it. Each wheel gets a
    -- slim box -- the tyre's width, its full diameter fore and aft, and down
    -- to wheelHullBottom below the axle line.
    --
    -- The box's floor is DERIVED, at -(radius - restLength): it meets flat
    -- ground exactly where the suspension runs out of travel. So it never
    -- touches while riding and it IS the hard stop on a big landing. It was a
    -- written-down -4, right only for one travel; one unit short of it and a
    -- 40-unit drop overcompressed to 3.26, drawing the tyres into the ground.
    -- See BMX.CollisionBoxes: the body box is SHIFTED so the whole shape's
    -- mass centre stays at massCenterExpected.
    wheelHullHalfWidth = 1.6,
    -- false = the derived floor above. A vehicle whose sag takes much of its travel
    -- sets its own (the scooter, sh_scooter.lua), so the square box clears a curb.
    wheelHullBottom = false,

    -- AND THE BARS. They reach 14.5 units out each side, against 4 for the
    -- body box, so a bike lying on its side put its lower bar end 10 units
    -- into the floor. A slim box across them, where cl_init draws them (at
    -- the stock wheelbase; scaled with it), is what it lies on instead. High
    -- enough never to touch while riding: at full lean the bar ends are ~17
    -- units off the ground.
    barHullCentre = Vector(10.5, 0, 29),
    barHullHalf   = Vector(2.5, 14.8, 1.5),

    -- ...AND THE PEGS, which stick out 6.6 units each side of each axle: past
    -- the wheel box, so a bike on its side had them 2.6 units into the floor.
    -- Their own small box per axle, from the axle line UP. The wheel box
    -- could not simply be widened: its bottom corners would then touch down
    -- in a hard corner. This one clears the ground by a unit at full lean.
    pegHullHalfWidth = 6.6,

    massCenterExpected = Vector(-2, 0, 20),

    -- Low-friction so the frame slides off geometry it clips instead of
    -- catching an edge and cartwheeling. Crash feel comes from the crash
    -- handler, not from hull friction.
    surfaceProp = "gmod_ice",

    -- ...and once it has FALLEN OVER, the opposite. Ice is right for a hull
    -- that brushes a wall at speed; it is wrong for a bike lying on its side,
    -- which then skated off across the map on it. A fallen bike's hull grips
    -- like the metal frame it is, and goes back to ice when it is upright.
    fallenSurfaceProp = "metal",

    -- FALLBACK moments of inertia, kg*units^2. THESE ARE NOT WHAT RUNS.
    --
    -- The live values come from PhysObj:GetInertia() via BMX.CacheInertia, and
    -- these are only reached if that returns nothing usable -- which would also
    -- print an error. Tuning them does nothing on a healthy bike.
    --
    -- The comment here used to say the opposite: "deliberately NOT read from
    -- GetInertia, because VPhysics derives it from the collision hull and our
    -- hull is a stand-in for a frame, not a mass distribution". That argument is
    -- still a real one, and it lost, for a reason worth keeping: the invented
    -- constants below are roughly 2.2x the measured figures (9,299 / 11,837 /
    -- 7,353), every controller converts a commanded angular acceleration with
    -- T = I*alpha, and being 2.2x out scaled EVERY torque in the addon. A
    -- defensible model that is wrong by a factor loses to a measurement.
    --
    -- Left as m * k^2 with a radius of gyration k, so the shape of the estimate
    -- survives even though the numbers are dormant:
    --   roll  k ~ 16u  (rider is tall and narrow: hardest axis to flick)
    --   pitch k ~ 17u  (wheelbase dominates)
    --   yaw   k ~ 16u
    inertiaRoll  = 86 * 16 * 16,
    inertiaPitch = 86 * 17 * 17,
    inertiaYaw   = 86 * 16 * 16,

    -- Where the driver's seat sits, local space.
    -- Over the drawn saddle (cl_init FRAME.seat, x -10.5). At -4 the rider's
    -- seat sat six units in front of it, in the middle of the top tube.
    seatOffset = Vector(-10.5, 0, 18),
    -- -90 YAW, because a Source seat model faces along its own +Y, not +X.
    -- At 0 the rider sat across the bike, facing its right-hand side, with
    -- their legs pedalling in thin air. simfphys mounts its seats the same way.
    seatAngles = Angle(0, -90, 0),
}

--------------------------------------------------------------------------
-- WHEELS
--------------------------------------------------------------------------
-- A 20" BMX wheel is 20 inches across, so radius 10 units exactly. Wheelbase on
-- a park/street BMX is ~990 mm = 39 units. Source units being inches is the one
-- genuine convenience the engine offers this project.
C.Wheel = {
    radius    = 10,
    wheelbase = 39,

    -- THE ODD VEHICLES (G13). Two numbers a two-wheeled bike never needed.
    --   loadShare   the fraction of the vehicle's weight ONE wheel carries at rest, for
    --               the rest height (BMX.RestHeight): a bike's two wheels carry half each,
    --               a unicycle's one carries all of it
    --   rearRadius  false, or the radius of the REAR wheel when it is not the front's
    --               (a penny-farthing's small one): the collision boxes (BMX.CollisionBoxes)
    --               are sized from it, and the rear axle sits radius - rearRadius lower
    loadShare  = 0.5,
    rearRadius = false,

    -- Suspension travel. A BMX has no FORK, but it is not rigid: the tyre
    -- carcass deflects and, far more importantly, THE RIDER IS THE SUSPENSION.
    -- Legs and arms absorb impacts on a BMX, which is why riders stand up for
    -- anything rough. 8 units is ~20 cm of rider compliance, which is what
    -- this spring actually represents.
    --
    -- 8, NOT 6, BECAUSE A LANDING IS DECIDED BY DISTANCE. Stopping a fall of
    -- speed v inside travel d takes v^2 / 2d, whatever the spring and damper:
    -- from a 60-unit drop (268 u/s) that is ~10 g over 6 units, and at 66 Hz
    -- the bike crosses 6 units in about a tick and a half, so the damper
    -- barely acts and the hard stop takes the blow. Measured on the tests'
    -- plant: 6 -> 8 cut the peak on that drop from 32 g to 23 g, with the
    -- same ride height (which is radius - sag, not a function of travel).
    --
    -- The original 2.0 was "a BMX has no suspension, keep it tiny", and it was
    -- wrong twice over: physically, because it ignored the rider, and
    -- numerically, because 2 units of travel forces a 43,000 spring to carry
    -- the bike, and a 43,000 spring is not integrable at 66 Hz. See below.
    restLength = 8.0,

    -- STEPS (sv_wheel.lua, "a step is not a spring"). Riding, the ground under
    -- a wheel may rise at most climbRate, u/s -- a tyre rolls up a kerb over
    -- the ~9 units it takes to climb it, ~110 u/s at riding speed -- and a
    -- rise of more than stepMax in one substep is a face, not ground: about
    -- half the radius, the tallest step a wheel rolls onto without a hop.
    climbRate = 150,
    stepMax   = 5,

    -- Sized so each wheel carries m*g/2 at ~3u of sag (it was half the old
    -- 6-unit travel; with 8 it is 3/8, leaving more for the landing):
    --   k = (86*600/2) / 3 ~= 8600
    --
    -- THIS NUMBER IS BOUNDED BY THE TIMESTEP, not just by taste. The natural
    -- frequency the integrator sees is sqrt(k/m_eff), and m_eff at the contact
    -- patch is ~20 kg rather than the 43 kg per-wheel share, because the patch
    -- sits ~21 units from the centre of mass and pushing on it mostly pitches
    -- the bike (see the effective-mass note in sv_wheel.lua). At k = 43000 that
    -- is w = 47 rad/s and w*dt = 0.71, which rings hard and pumps energy in
    -- through the pitch coupling: measured 88,787 of load at 0.62 units of
    -- compression, against a 25,800 static, and a bike thrown 63 units up by
    -- being dropped 1.6. At k = 8600 it is w = 21 rad/s and w*dt = 0.32, which
    -- is comfortable.
    --
    -- If you raise this, check w*dt against the EFFECTIVE mass, not the mass.
    spring = 8600,
    -- ~0.6 of critical against the EFFECTIVE mass at the contact patch:
    -- critical is 2*sqrt(k*m_eff) = 2*sqrt(8600*19.8) = 825. The clamp in
    -- Wheel:Simulate makes any value here stable, so this is a feel number
    -- rather than a stability one, but sizing it against m_eff rather than the
    -- per-wheel share is what makes it feel the way the number says it should.
    damper = 500,
    -- Extra stiffness applied only past restLength, so hard landings bottom out
    -- against something instead of teleporting the hull through the floor.
    -- Kept to ~7x the main spring: stiff enough to be a real stop, soft enough
    -- that arriving at it is not its own explosion.
    bumpStop = 60000,

    -- Tyre model. Both stiffnesses are FORCE PER UNIT OF SLIP VELOCITY
    -- (kg/s), not the classic slip-RATIO stiffness. Slip ratio divides by
    -- ground speed and therefore blows up at a standstill, which is precisely
    -- the state a BMX spends a lot of its life in. Slip velocity has no such
    -- singularity and is stable from 0 to top speed with no special-casing.
    longStiffness = 2600,
    latStiffness  = 5200,

    -- Friction coefficient. Both tyre forces are clamped into a circle of
    -- radius grip*N, so this is the single number that decides when you slide.
    grip = 1.35,

    -- Ceiling on suspension force, as a multiple of the WHOLE bike's weight.
    -- A numerical backstop, not a physical effect: see the clamp in
    -- Wheel:Simulate. Normal riding peaks around 5-8x static on a hard landing,
    -- so 12 never engages in play and only catches the pathological substep.
    maxLoadFactor = 6,

    -- Rotating inertia of one wheel, kg*units^2. Solid-disc approximation for
    -- a 2.2 kg wheel+tyre at r=10: 0.5*m*r^2 = 110.
    inertia = 110,

    -- Coasting losses. Rolling resistance is proportional to load; drag is
    -- proportional to v^2 and is what actually sets the coasting top speed.
    rollingResistance = 0.012,

    -- STICK-SLIP ANCHOR (sv_wheel.lua, "static friction"). A slip-velocity tyre
    -- has no static friction, so a braked or parked wheel on a slope creeps at
    -- m*g*sin(slope)/stiffness. With the anchor, a wheel that is locked (or
    -- parked on a slope) and slower than stickSpeed pins its contact patch to
    -- the ground with a critically damped spring of natural frequency
    -- stickFreq (rad/s), limited by the friction circle: past grip*N it lets go
    -- and the ordinary sliding model takes over again, and may not re-stick for
    -- stickCooldown seconds. Free rolling never reaches it.
    --
    -- stiction is the convar bmx_wheel_stiction (1/0). It is on by default
    -- because it only ever acts on a wheel that is not rolling.
    stiction       = 1,
    stickSpeed     = 2,
    stickFreq      = 25,
    stickCooldown  = 0.25,
    -- ...but a front wheel locked by its BRAKE catches from brakeStickSpeed. The
    -- sliding tyre's force is capped at the one that nulls the slip through
    -- the patch's effective mass, and with the chassis free to pitch about
    -- the patch that mass is small (19 kg of an 86 kg bike, front wheel), so
    -- a braked bike on a slope did not slow to stickSpeed at all: it settled
    -- into a steady slide where that cap equals gravity's pull, 7 u/s facing
    -- up 10 degrees and 13 facing down 20, and slid on for as long as the
    -- brake was held (holds_on_slope, real server). A locked tyre at 24 u/s
    -- stops in two ticks at its grip, so catching it there changes no skid;
    -- the friction circle still lets go of a catch it cannot hold.
    brakeStickSpeed = 24,

    -- THE DISC ON AN EDGE (sv_wheel.lua, BMX.EdgeDiscContact). When the disc's
    -- contact on the ground's plane lies more than edgeCheck from where the strut's
    -- ray met it, a short trace checks the ground is really there; past an edge,
    -- the disc sits on the edge instead of on the plane going on beyond it.
    edgeCheck = 3,

    -- SWEPT CONTACT (sv_wheel.lua, "swept wheel"; BMX.SweepContact). The single
    -- downward ray cannot see a face in front of the tyre, so a wheel at the
    -- foot of a ramp, a curb or a wall sinks into it. With sweep on, a fan of
    -- rays over the tyre's front quadrant finds the contact the disc really
    -- has, and a second, normal-only contact pushes the wheel out of it.
    --
    -- sweep is the convar bmx_wheel_sweep (1/0) and is OFF by default: it
    -- changes the wheel model under everything, so it is ridden before the
    -- default is flipped. wallCos is the face steepness (cos of its angle from
    -- level) past which a contact is a WALL: pushed against, never driven up.
    -- sweepHold is how long the full fan stays on after a steep face was last
    -- touched.
    sweep     = 0,
    wallCos   = 0.17,
    sweepHold = 0.15,
}

--------------------------------------------------------------------------
-- DRIVETRAIN
--------------------------------------------------------------------------
C.Drive = {
    -- 25t chainring / 9t driver = 2.78 wheel revolutions per crank revolution.
    gearRatio = 25 / 9,

    -- Peak crank torque, kg*units^2/s^2. A standing rider puts ~150 Nm through
    -- the cranks; 1 Nm = 39.37^2 = 1550 of our torque units, so 150 Nm is
    -- ~232000. Scaled up here because Source gravity is 1.55x real and an
    -- honest 150 Nm accelerates like a shopping trolley on the moon's evil twin.
    crankTorque = 300000,

    -- Cadence ceiling, rad/s at the crank. 120 rpm = 12.6 rad/s. Past this the
    -- rider is spinning out and contributes nothing, which is what caps top
    -- speed on the flat: 12.6 * 2.78 * 10 = ~350 u/s = ~32 km/h. Correct for a
    -- BMX, and deliberately slow compared to every other GMod vehicle.
    maxCadence = 12.6,

    -- Sprint multiplier on crank torque and cadence while IN_SPEED is held,
    -- drained from stamina below.
    sprintTorque  = 1.55,
    sprintCadence = 1.25,

    staminaMax     = 100,
    staminaDrain   = 34,   -- per second while sprinting
    staminaRegen   = 16,   -- per second while not
    staminaRecover = 30,   -- once empty, no sprint until back to this

    -- Coasting: a BMX freewheel (or a fixed-gear cassette) never drives the
    -- cranks backwards, so no engine braking. Set to true for a fixed gear.
    fixedGear = false,

    -- Uphill help, as a fraction of the slope's pull (m*g*sin(slope)) added to
    -- the crank while pedalling up. 1 means the rider carries the slope and
    -- still has the flat's full push to accelerate with. 0 is the honest
    -- 12-degree bike. See the climbing note in sv_physics.lua.
    climbAssist = 1.0,
    -- ...full up to climbMax, fading to none at climbWall. Past that is a
    -- quarter pipe's vert, which you get up on speed, not on the pedals.
    climbMax  = math.rad(40),
    climbWall = math.rad(55),

    -- Brake torques, kg*units^2/s^2, at the wheel. Most street BMXs run a rear
    -- brake only; the front is here because stoppies are half the point.
    rearBrake  = 95000,
    frontBrake = 150000,

    -- Aerodynamic drag: F = dragArea * v * |v|, so this is 0.5 * rho * Cd * A
    -- expressed in kg per UNIT, not per metre. For a rider on a bike
    -- 0.5 * 1.225 * 0.9 * 0.4 = 0.22 kg/m, and 0.22 / 39.37 = 0.0056.
    --
    -- IT DOES NOT GET THE GRAVITY SCALING. Drive torque is scaled up because
    -- Source pulls 1.55x harder than the real world; drag has nothing to do
    -- with gravity and scaling it too just makes a slow bike.
    --
    -- This was 0.10, eighteen times too much, and it was invisible for as long
    -- as the tyre bug stopped the bike from ever reaching a speed where drag
    -- mattered. Once the bike could actually accelerate, it measured a terminal
    -- 198 u/s against a closed-form prediction of 200 -- the drivetrain model
    -- agreeing with itself perfectly, at the wrong answer. The give-away is in
    -- the cadence: the design says top speed is capped by the RIDER SPINNING
    -- OUT (see maxCadence), and at 0.10 the bike settles at 0.57 of maximum
    -- cadence, which means it was drag-limited and the whole cadence ceiling
    -- was decorative. At 0.0056 terminal is 312 u/s at 0.89 of cadence, which
    -- is the model the rest of this block describes.
    dragArea = 0.0056,
}

--------------------------------------------------------------------------
-- BALANCE AND STEERING
--
-- This block is where the GTA feel lives, so read the comments before touching
-- the numbers.
--
-- The model is DRIVEN LEAN, not simulated balance. Player input sets a TARGET
-- roll angle; a PD controller drives actual roll to it; the front wheel's steer
-- angle is then DERIVED from the roll that resulted. Steering is an output, not
-- an input. That single inversion is most of what makes a GTA bike feel like a
-- GTA bike, and it is why binding A/D straight to steer never does.
--------------------------------------------------------------------------
C.Balance = {
    maxLean = math.rad(42),     -- how far the rider can commit

    -- The PD holding roll on target. Kp is in 1/s^2, Kd in 1/s. Critical-ish
    -- damping is Kd = 2*sqrt(Kp); a little under feels alive, a lot under
    -- oscillates and reads as "twitchy".
    -- THESE ARE NOT FREE, and the number they have to meet is derivable.
    --
    -- The feed-forward cancels the toppling torque, which leaves the lateral
    -- tyre force's RIGHTING torque unopposed, and the PD has to hold the lean
    -- against it with error alone. In the steady state that is exactly
    --
    --     Kp * (target - roll) = topple(roll)
    --
    -- because a developed corner puts the righting torque equal to the toppling
    -- one (see the long note in sv_balance.lua). Solve it for the 25.2-degree
    -- target the suite uses and the gap the design asks for -- 12 degrees:
    --
    --     Kp  26  ->  21.8 deg of lean shortfall     (measured: 22.4)
    --     Kp 120  ->  14.6
    --     Kp 182  ->  12.0   the threshold
    --     Kp 220  ->  10.8   measured: 10.8
    --
    -- So 26 was not an aggressive-versus-relaxed choice, it was a value that
    -- could not meet the spec written next to it. 220 is the first round number
    -- with margin. HOW FAR ABOVE 182 to sit is a feel question and this is
    -- probably the first thing a rider will want to move; the constraint is that
    -- below ~182 the bike cannot hold the lean it is asked for, at any speed,
    -- however long you wait.
    --
    -- Kd: critical is 2*sqrt(Kp) on paper, but the bike is not the paper
    -- plant. When a lean is let go the bike is still carving, and the tyres'
    -- cornering force goes on righting it past upright: at 27 (zeta ~0.9 on
    -- paper) every release of A or D swung 24% of the lean through to the
    -- other side, and a rider called it "bouncing back and forth". The ride is
    -- meant to be CALM (the Tony Hawk games, not a simulator), so Kd is set
    -- well past critical: 65 leaves 6% (1.8 degrees) and settles in half a
    -- second, and Kp went 220 -> 260 to keep the lean as quick to arrive.
    -- tests/test_ride_feel.lua holds the overshoot under 10%.
    -- How fast the smoothed ground normal (pitch is measured against it)
    -- follows the real one, 1/s (sv_physics.lua, section 5): slow enough to
    -- ignore a floor's bumps, fast enough to follow a transition.
    normalFollow = 6,

    -- Balance is upright to GRAVITY (BMX.BalanceUp in sv_balance.lua), except
    -- pointed steeply up or down a surface, where it blends to square to the
    -- surface between these climb angles: a quarter pipe's face.
    surfaceFrom = math.rad(45),
    surfaceTo   = math.rad(70),

    leanKp = 260,
    leanKd = 65,

    -- Ceiling on the assist's angular acceleration, rad/s^2. This is the
    -- difference between an arcade bike and one on rails: with no cap, no
    -- landing can ever go wrong because the controller simply undoes it.
    --
    -- Sized against the gravity torque the assist has to beat at full lean:
    --   T_gravity = m * g * h * sin(maxLean)
    --             = 86 * 600 * 30 * sin(42) = 1,035,800
    --   alpha_min = T_gravity / I_roll = 1035800 / 9299 = 111 rad/s^2
    --
    -- BOTH OF THOSE HAVE BEEN WRONG ONCE, WHICH IS WHY THE WORKING IS SHOWN.
    --
    -- The DENOMINATOR was originally the invented inertia of 22,016, giving 31
    -- and making 45 look like a 1.4x margin. The real roll inertia is 9,299
    -- (VPhysics, measured), so 45 was well BELOW the requirement: the balance
    -- controller could not hold the bike up at any lean worth having, at full
    -- authority, while every diagnostic said the assist was working perfectly.
    --
    -- The LEVER ARM was then wrong the same way. It used massCenterExpected.z,
    -- 20, which is the mass centre above the AXLE LINE -- but the bike topples
    -- about its CONTACT PATCH, a further Wheel.radius down, so the arm is 30.
    -- That put the requirement at 74 where it is really 111, and made a ceiling
    -- of 110 look like a comfortable 1.5x margin when it was actually BELOW the
    -- requirement at full lean. Same failure, same controller, second factor.
    --
    -- 165 restores the ~1.5x this was always meant to have. Most of the
    -- requirement is met by the gravity feed-forward in sv_balance.lua rather
    -- than by the PD, so this is a ceiling on total authority and not the
    -- working value. It still needs to be finite: it is the only thing that lets
    -- a bad landing beat the assist.
    maxAssistAccel = 165,

    -- Assist authority against speed, u/s. Full authority by fadeInHigh. Below
    -- fadeInLow the LEAN assist does nothing and C.Stand holds the bike
    -- instead; in between they share it.
    fadeInLow  = 25,
    fadeInHigh = 110,

    -- Below this the rider is "walking" the bike and gets direct steering
    -- instead of lean-derived steering, so you can turn round on the spot.
    walkSpeed = 45,

    maxSteer = math.rad(38),

    -- HOW FAR THE BARS ARE DRAWN TURNED, against how far they really are. The
    -- simulated steer is the physical one, and at speed that is small: a full
    -- lean at 280 u/s needs about 8 degrees of bar, which a rider watching the
    -- bike reads as "leaning and not turning the handlebars". So the DRAWN bars,
    -- fork and front wheel (and the rider's hands, through the IK) are turned
    -- by up to this many times the real angle, ramping in from walking pace to
    -- visualSteerFull. Display only: nothing simulated reads it.
    visualSteerGain = 3.0,
    visualSteerFull = 250,
    visualSteerMax  = math.rad(34),

    -- Trail/self-centring: mild damping on the derived steer angle so the front
    -- end does not chatter over bumps.
    steerRate = 9.0,
}

--------------------------------------------------------------------------
-- STANDING STILL: THE KICKSTAND AND THE RIDER'S FOOT
--
-- The lean assist above fades in with speed (fadeInLow..fadeInHigh) and does
-- nothing at a standstill. This used to be the whole story, on purpose: "a
-- bike that stands up on its own reads as a hovering prop". In play it read
-- as a bike you could not get on. Spawned, it fell over; stopped, it fell
-- over with you on it; and on its side it could never be ridden again.
--
-- So the slow end now has a support of its own, weighted by exactly the
-- authority the lean assist is NOT using, so the two hand over across the
-- same speed band rather than stacking:
--
--   parked (no rider)  a kickstand. The bike leans a little onto it, to the
--                      left, the side stands are on, and brakes itself.
--   ridden             the rider's foot. Upright, with a small lean from
--                      A/D so turning on the spot still looks like something.
--
-- Knocked past maxRoll it has fallen, and nothing holds it: a kickstand
-- does not stand a bike back up. Getting on picks it up (sv_seat.lua).
--------------------------------------------------------------------------
C.Stand = {
    standLean = math.rad(-9),      -- parked: leaning LEFT onto the stand
    footLean  = math.rad(6),       -- ridden: how far A/D lean at a standstill
    maxRoll   = math.rad(50),      -- beyond this it has fallen over

    -- The stand goes down only when a rider gets off slower than this, u/s
    -- (walking pace). Get off at speed and it stays up: the bike rolls on by
    -- itself and falls over when it stops, as a real one does.
    deploySpeed = 45,

    -- A riderless bike on the ground loses this much speed a second, u/s^2,
    -- on top of drag. Nothing else slowed it but drag and rolling
    -- resistance, and the lean assist kept it balanced at speed with nobody
    -- on it, so a bike let go of at 220 u/s was still rolling at 120 a
    -- minute later. A real one wobbles, scrubs and goes down in seconds:
    -- from 220 this is ~4 s and ~400 units, then it falls over.
    riderlessDecel = 60,

    -- Parked: the nudge that sets the bike down onto its stand from upright,
    -- rad/s^2 per rad of gap. Loses to gravity about 2 degrees right of
    -- upright, which is what lets somebody walking into it knock it over.
    settle    = 30,
    tipOver   = math.rad(6),       -- past this lean the other way, no nudge at all

    -- Stiff enough to beat the toppling gradient with margin: that is
    -- m*g*h/I_roll = 86*600*30/9299 = 166 rad/s^2 per rad, so 400 holds and
    -- 40 is zeta ~1 against it. Clamped by Balance.maxAssistAccel like the
    -- lean assist, so a hard enough shove still knocks a parked bike over.
    kp = 400,
    kd = 40,
}

--------------------------------------------------------------------------
-- PITCH: WHEELIES, STOPPIES, MANUALS
--------------------------------------------------------------------------
C.Pitch = {
    -- Direct rider torque about the local right axis, kg*units^2/s^2. Applied
    -- on the ground; the air block below has its own.
    torque = 1050000,

    -- Wheelie hold assist. Once the front wheel is up, a PD holds pitch near
    -- the rider's target so the bike does not instantly loop out. Without this
    -- a wheelie is a 0.4 second event and nobody can use it.
    -- holdKd IS DERIVABLE, and being under-damped here does not look like
    -- under-damping, it looks like a bike that loops out.
    --
    -- The yank ramps out as the wheelie develops (see the handover note in
    -- sv_balance.lua), and that plus the P term crosses the gravity torque at a
    -- stable equilibrium near 25 degrees. Stable statically -- applied torque
    -- falls off faster with angle than the gravity torque it is beating -- so
    -- the failure is purely dynamic overshoot:
    --
    --   restoring gradient / I_eff = 15.4 1/s^2  ->  omega = 3.93 rad/s
    --   critical = 2*omega = 7.9,  so 4.2 is zeta 0.53
    --
    -- At that damping the nose overshoots the 25-degree equilibrium, passes the
    -- 41.2-degree balance point where gravity changes sides, and from there it
    -- is going over however good the controller is. Measured: 77 degrees.
    -- 7.1 is zeta 0.9.
    --
    -- NOTE THE DENOMINATOR, again. omega uses the effective inertia about the
    -- rear contact patch (72,574), not the free-body pitch inertia (11,837).
    -- That factor of 6.1 is the third place in this addon where using the
    -- free-body figure for a constrained body has produced a number that looked
    -- carefully derived and was wrong.
    holdKp = 9,
    holdKd = 7.1,

    -- WHERE IT AIMS, as a fraction of the balance point. NOT an angle, because
    -- the balance point is a consequence of the chassis geometry and an angle
    -- written here would silently stop matching it the moment someone moved the
    -- hull. See BMX.WheelieBalance().
    --
    -- Past the balance point, gravity stops resisting the wheelie and starts
    -- driving it, so anything aiming beyond it loops out every single time.
    -- holdMax used to be BOTH the target and the give-up ceiling, at 48 degrees
    -- against a balance point of 41.2: the assist drove the bike through the
    -- point of no return and the headless suite could never hold a wheelie.
    -- 0.82 of 41.2 is ~34 degrees, which is a wheelie with somewhere to go.
    holdAim = 0.82,

    holdMax = math.rad(48),      -- beyond this you are looping out, no help
    stoppieMax = math.rad(-40),

    -- Pitch damping on the ground, so the bike settles instead of porpoising.
    groundDamping = 2.6,

    ------------------------------------------------------------------
    -- WEIGHT FORWARD AND THE NOSE MANUAL (G02).
    --
    -- Leaning forward (LMB + Ctrl, or LMB with bmx_lmb_mode lean) moves the
    -- rider's weight over the bars: the mass centre `leanShift` units forward.
    -- That is a gravity torque of m*g*leanShift about the mass centre, applied
    -- where nothing else is holding the pitch (see PitchControl); the rider's
    -- IK shows the same shift (cl_rider.lua). 7 u is ~18 cm: a rider lying
    -- over the bars, and ~360,000 of torque against the ~800,000 it takes to
    -- lift the rear, so leaning alone only loads the front tyre and the front
    -- brake is still what lifts the rear (a stoppie).
    ------------------------------------------------------------------
    leanShift = 7,
    leanRate  = 6,           -- per second the shift comes on and off (smooths a key)

    -- THE NOSE MANUAL: rolling on the front wheel. The stoppie's hold PD, kept
    -- on after the brake comes off while the weight is still forward. It aims
    -- at noseAim, short of the ~47 degree balance point the bike goes over the
    -- bars at, and W / S trim it by +-noseTrim. Like the wheelie's, the hold
    -- settles SHORT of its aim where the yank and the PD cross gravity: on the
    -- tests' plant a 30 degree aim holds at about 20, and 22 / 38 (S / W) at
    -- about 13 / 30. It needs the rear at least noseMinPitch up so a rider who
    -- merely leans does not start one, and it lets go below noseMinSpeed:
    -- the front wheel has stopped rolling, so this is a stoppie that ended.
    noseAim      = math.rad(30),
    noseTrim     = math.rad(8),
    noseMinPitch = math.rad(5),
    noseMinSpeed = 25,
    -- Its yank, as a share of Pitch.torque, ramping out as the nose comes down to
    -- the aim exactly as the wheelie's does (see PitchControl): a PD alone cannot
    -- hold a bike on its front wheel, because gravity's torque about the front
    -- axle (m*g*R*sin(47 - pitch), ~0.8M at 14 degrees) is several times what
    -- holdKp can produce for the error that is left.
    noseYank = 1.0,
}

--------------------------------------------------------------------------
-- AIR
--------------------------------------------------------------------------
C.Air = {
    -- Angular accelerations in the air, rad/s^2. These are large: air control
    -- in GTA (and in a real bike whip) is much more authoritative than anything
    -- available on the ground.
    pitchAccel = 15.0,
    rollAccel  = 13.0,
    -- RMB + A/D in the air only (sv_air.lua). It was 4, "deliberately weak",
    -- and at 4 a 360 needed over two seconds of air: terminal spin is
    -- yawAccel * tuck / (damping / tuck) = 4.9 rad/s tucked, and the spin-up
    -- costs most of a second. 9 was tried first: 285 degrees, offline, by
    -- touchdown. 12 landed one on gm_flatgrass with nothing to spare, and on
    -- gm_skatepark came round 352 of 360 (the real bike yaws about two thirds
    -- as fast as this model says) -- so 16, which gives a 360 off a kicker
    -- some margin. Only RMB + A/D in the air reads it; riding is untouched.
    yawAccel   = 16.0,
    -- A committed half turn per press of the body spin, { kp, kd }
    -- (sv_air.lua): the skateboard's (sh_boards.lua). false: the free spin above.
    halfTurn   = false,

    -- Damping so releasing the stick stops the rotation rather than leaving you
    -- spinning like a thrown prop.
    damping = 1.5,

    -- Very light pull back toward upright, applied only when descending. GTA
    -- does this subtly and it is why casual play does not end in a crash every
    -- jump. Set to 0 for a pure simulation.
    autoLevel = 1.6,

    -- The pitch half of the same cheat, applied only with NO pitch input and
    -- not mid-flip (see AirControl), for the whole flight rather than only the
    -- descent: it exists to take a bunny hop's own nose-up kick back out
    -- before the landing. With the air damping above that is omega ~3.5 rad/s
    -- at zeta ~0.65, so a full hop peaks near 20 degrees and comes down
    -- close to level. Off whenever autoLevel is 0.
    pitchLevelKp = 12,
    pitchLevelKd = 3.0,

    -- LANDING ON A SLOPE (BMX.LandingNormal in sv_air.lua). The levelling
    -- above aims at the surface the bike is about to land on when one is in
    -- sight: this far ahead along its path, s, and no steeper than a normal
    -- this upright (0.5 = a 60-degree face; steeper is a wall, not a landing).
    landLookAhead  = 0.9,
    landMinNormalZ = 0.5,
    -- ...and roll is then matched firmly, hands off and not mid barrel roll:
    -- 12/3 (the pitch gains) left a 25-degree bank 10 off at touchdown after
    -- a short hop, 40/7 leaves it under 1 (tests/test_landing.lua).
    -- Only for a bike already this close to the surface: a correction, not a
    -- rescue (an upside-down landing still throws you).
    landAssistMax = math.rad(60),
    landRollKp = 40,
    landRollKd = 7,
    -- ...and pitch too, with the same reasoning. Rolling off a ledge the
    -- front wheel drops while the rear is still on the edge, so the bike
    -- leaves nose-down and turning; 12/3 left a 113-unit drop at 230 u/s
    -- landing 32 degrees nose-down on the front wheel (live server), and the
    -- rear then slapped down and the bike rocked front to back. Matching the
    -- surface firmly once it is in sight puts both wheels down together.
    -- Never mid-flip, and never against a held pitch key (see AirControl).
    landPitchKp = 40,
    landPitchKd = 9,

    -- Both wheels must be off the ground for this long before air mode engages,
    -- so a bump in the road is not a "trick".
    engageDelay = 0.08,

    ------------------------------------------------------------------
    -- AIR CONTROL OFF A VERT RAMP (G06, bmx_air_assist).
    --
    -- The takeoff is classified once, when air mode engages (BMX.Launch.Classify
    -- in sv_launch.lua): "vert" when the surface it left was steeper than
    -- vertAngle from level and the bike is moving mostly up (vz / speed over
    -- vertUp); "ramp" from rampAngle up to that; otherwise "flat".
    ------------------------------------------------------------------
    vertAngle = math.rad(60),
    vertUp    = 0.5,
    rampAngle = math.rad(10),

    -- On vert A/D turn the bike about the RAMP FACE'S normal at up to vertYawRate rad/s (a
    -- half turn in ~0.5 s), and a PD settles the heading on a half turn when the
    -- key is let go: vertKp / vertKd as angular acceleration per radian and per
    -- rad/s (zeta ~0.9). A turn under vertMin is a tap and settles back to
    -- where it started. The accumulated heading is st.vertSpin.
    -- 110 / 19 (was 70 / 15, about 8.4 rad/s, the slowest controller in the
    -- flight): a tap let go at 0.24 s on a short flight (0.50 s) came down only
    -- 144 degrees round and fell; at 10.5 rad/s the worst of 40 real-server runs
    -- came down at 156 (vert_turnaround's air timeline, 2026-11-09).
    vertYawRate = 6.0,
    vertKp = 110,
    vertKd = 19,
    vertMin = math.rad(35),
    -- Air 180 pays vertBase + vertPerUnit per unit of height above the lip, per
    -- half turn.
    vertBase    = 100,
    vertPerUnit = 1.2,
    -- Aim a vert landing back down the ramp it left: up to this far off the
    -- fall line, with this much of the yaw authority. Landing only, not the turn.
    vertAimMax  = math.rad(100),
    vertAimKp   = 18,
    vertAimKd   = 5,
    -- ...and once the turn is past vertDropStart on the way down, the whole
    -- attitude is steered onto the landing one (forward down the fall line,
    -- wheels to the face), vertDropKp / vertDropKd per radian and per rad/s:
    -- about 12 rad/s, zeta 0.9, a hundred degrees of nose-over in a quarter of
    -- a second, which is what is left of a flight off a tall quarter pipe.
    -- On a turn the motion out from the face (level, along its normal) is
    -- blended to vertReturn u/s over vertReturnTime, so it comes back down over
    -- the ramp and not onto the deck.
    vertReturn     = 30,
    vertReturnTime = 0.25,
    vertDropStart = math.rad(100),
    vertDropMinNormalZ = 0.17,   -- the drop aims at faces up to 80 degrees steep
    -- Landed off a vert air, for the landing's recovery the heading is steered
    -- onto the ground's fall line (sv_physics.lua, 6), per radian and per rad/s.
    vertLandKp = 60,
    vertLandKd = 12,
    vertDropAim   = math.rad(160),
    vertDropKp    = 150,
    vertDropKd    = 22,

    -- SPINE TRANSFER. Looked for near the apex (|vz| under spineApexVz): a
    -- surface leaning the other way within spineReach units over the coping and
    -- no further than spineDrop below it. A fresh W press then blends the
    -- velocity down its face over spineBlend seconds, at least spineSpeed u/s,
    -- and pays spinePoints. The press counts for spineWindow seconds once found.
    spineApexVz = 130,
    spineReach  = 64,
    spineDrop   = 260,
    spineMirror = math.rad(35),
    spineBlend  = 0.3,
    spineSpeed  = 140,      -- across, when the far face cannot be measured (sv_launch SpineAim)
    spineSpeedMin = 40,     -- the aimed speed across, at least...
    spineSpeedMax = 260,    -- ...and at most
    spinePoints = 350,
    spineWindow = 1.2,
}

--------------------------------------------------------------------------
-- BUNNY HOP
--------------------------------------------------------------------------
C.Hop = {
    -- Preload: hold IN_JUMP to compress, release to pop. (IN_DUCK is tuck.) Charge ramps 0 -> 1
    -- over chargeTime; releasing early gives a proportionally smaller hop.
    chargeTime = 0.42,
    minCharge  = 0.25,

    -- Vertical velocity added at full charge, u/s. 225 u/s against 600 u/s^2
    -- gravity is ~42 units of air, ~1.1 m: a very good rider hops about 1 m.
    -- It was 265 (~1.5 m), and a rider on the server found it "bouncing
    -- really high".
    popSpeed = 225,

    -- Fraction of pop applied forward, so a hop clears an obstacle rather than
    -- landing on it.
    forwardBias = 0.22,

    -- Nose-up impulse at the pop, rad/s, so hops naturally start a manual.
    pitchImpulse = 1.9,
    -- Pitch at which that kick has faded to nothing, rad. See the hop in
    -- sv_physics.lua: from a wheelie it used to stack into a backflip.
    kickFade = math.rad(15),

    cooldown = 0.25,
}

--------------------------------------------------------------------------
-- CRASHING
--------------------------------------------------------------------------
C.Crash = {
    enabled = true,

    -- LAND ON YOUR WHEELS AND YOU STAY ON. A landing is judged the moment a
    -- wheel touches the ground again, and it throws the rider only past this
    -- far off the surface: at 75 degrees the frame or bars reach the ground
    -- before the tyres, so it was not a landing on the wheels at all. It was
    -- 52, which threw riders off flips that came down nose-first on the front
    -- wheel, from any height, whatever their momentum.
    maxLandAngle = math.rad(75),

    -- A sideways landing only slides the tyres; nil turns the check off. It
    -- was 210 u/s of sideways slip, which ejected riders off landings that
    -- were on both wheels.
    maxLandLateral = nil,

    -- AFTER A LANDING, THE BIKE IS HELPED BACK UP. For recoverTime the lean
    -- assist works at full authority whatever the speed, with recoverBoost
    -- times its usual ceiling, a pitch assist levels a nose-down or nose-up
    -- touchdown, and the tip-over rule below waits. So a landing that is on
    -- the wheels but crooked rights itself under the rider instead of falling
    -- over a moment later and throwing them anyway.
    recoverTime  = 0.6,
    -- How far toward the mass centre, fore and aft, a landing's push is moved
    -- (0 = at the tyre, 1 = straight under the mass centre). Sideways it is
    -- always moved all the way. See Wheel:Simulate.
    soakPitch    = 0.7,

    -- STICKING IT. On the touchdown substep of a landing with a rider aboard,
    -- downward speed beyond soakSpeed is taken off at the mass centre (no
    -- lever arm, so it tips nothing), and soakSpin of the bike's pitch and
    -- roll spin with it: the rider's legs and arms absorbing the blow.
    -- Without it a big drop crossed the 8 units of travel in under a tick
    -- and met the ground on the wheel boxes, whose corner levered a
    -- nose-down landing end over end. An arcade assist, and it says so.
    soakSpeed = 250,
    -- ...and NOT SPRINGING BACK UP. For reboundWindow after a landing, upward
    -- speed along the ground's normal past reboundSpeed is soaked too (see
    -- sv_physics.lua, 4c): the bounce that rocked a landed bike front to back.
    reboundSpeed  = 15,
    reboundWindow = 0.4,
    -- ALL of the pitch spin too. At 0.75 a flip landed on a tyre (pitch 21,
    -- live server) kept a quarter of its rotation and went on over the front
    -- onto the bars: sticking a landing on the wheels ends the trick.
    soakSpin  = 1.0,       -- of the pitch spin
    -- ALL of the roll spin. A barrel roll landed with the tyres flat (roll
    -- -18, measured on the live server) still carried a quarter of its spin
    -- after soakSpin and rolled on over onto the bars. Sideways spin has no
    -- business surviving a landing on the wheels.
    soakRollSpin = 1.0,
    recoverBoost = 2.0,
    recoverPitchKp = 40,
    recoverPitchKd = 9,
    -- On the front wheel alone with no stoppie asked for, past this nose-down
    -- the rider leans back (sv_balance.lua, BMX.PitchControl). nil turns it off.
    noseGuardStart = math.rad(20),
    -- ...and on the rear wheel alone with no wheelie asked for, past this
    -- nose-up the rider leans forward. nil turns it off.
    tailGuardStart = math.rad(35),

    -- Impact into geometry: chassis hull collision above this speed throws the
    -- rider regardless of angle.
    maxImpactSpeed = 430,

    -- Damage dealt to the ejected rider, scaled by how bad it was.
    damageScale = 0.09,

    -- Ejection: rider keeps the bike's velocity plus a bit of lift, which reads
    -- as being thrown rather than teleported.
    ejectLift = 120,

    -- Grace period after spawning or entering, so a bike dropped by the spawn
    -- menu does not immediately eject its first rider.
    grace = 1.0,

    -- Tipped over on the ground with a rider aboard: past this lean (or this
    -- pitch, a looped wheelie) near the ground for tipTime, the rider is thrown.
    -- Full lean in a corner is Balance.maxLean, 42 degrees, well short.
    tipRoll  = math.rad(65),
    tipPitch = math.rad(75),
    tipTime  = 0.15,
    tipMaxVz = 80,          -- u/s: moving vertically faster than this is flight
    vertTipGrace = 1.2,     -- s: a vert air's first this-long is not judged by the tip rule

    -- RIDING INTO SOMETHING THAT DOES NOT MOVE (a post, a goal, a kerb's face)
    -- with a rider aboard. VPhysics stops the hull with an impulse at the box
    -- it hit -- a wheel box, low and ahead of the mass centre -- and that
    -- impulse levered the bike over its bars at 770 deg/s; the front strut
    -- caught the nose at seven times its static load and threw the bike up at
    -- 110 u/s, round 40 degrees and back down through the floor (measured on
    -- a 12-unit pole at 300 u/s). A rider's arms take that blow. So on the
    -- substep after such a hit (sv_physics.lua, 2c) only impactKeepSpin of the
    -- spin the hit added is kept, no more than impactPop of upward speed is
    -- gained, and no more than impactBounce comes back off the obstacle. Hits
    -- whose normal is steeper than impactNormalZ are the floor's (a landing),
    -- and below impactMinSpeed nothing is changed.
    impactSoak     = true,
    impactMinSpeed = 40,
    impactNormalZ  = 0.7,
    impactKeepSpin = 0.15,
    impactPop      = 25,
    impactRun      = 0.15,      -- hits closer than this, in seconds, are one impact: one pop
    impactBounce   = 30,
    -- ...and a HARD STOP (over impactStopSpeed into the obstacle, at least
    -- impactStopFrac of it gone) takes the pitch and roll spin it already had.
    impactStopSpeed = 50,
    impactStopFrac  = 0.6,
    -- A wheel meeting a slope it rides onto (normal between rampMinNormalZ and
    -- rampNormalZ: 14 to 30 degrees) at rampMinSpeed or more keeps its motion
    -- along the slope (sv_physics.lua, 2c). Not steeper: kept whole along a
    -- 40-degree bump face, the bump became a kicker and looped the bike.
    rampNormalZ    = 0.97,
    rampMinNormalZ = 0.87,
    rampMinSpeed = 20,
    -- With bmx_wheel_sweep on, a wheel box meeting a face from sweepRampMinNormalZ
    -- (53 degrees) up to rampNormalZ is a wheel rolling into the corner it found:
    -- turned up the face keeping sweepRampKeep of its speed (sv_physics.lua, 2c).
    sweepRampMinNormalZ = 0.6,
    sweepRampKeep = 0.9,
}

--------------------------------------------------------------------------
-- GROUND TRICKS
--
-- Air tricks are scored by rotation (sv_air.lua). A wheelie or a stoppie has
-- no rotation to count, only DURATION, so it pays by the second once it has
-- been held long enough to be deliberate.
--------------------------------------------------------------------------
C.Tricks = {
    -- Held at least this long, or it was a bump and not a trick. A preloaded
    -- hop lifts the front for about half a second on its own, so this sits
    -- well clear of it.
    manualMin = 1.0,

    -- A stoppie is a stop: it lasts as long as the bike takes to halt, about
    -- half a second from riding speed. Held that long, it was meant.
    stoppieMin = 0.4,

    -- A wheel leaving the ground for a substep over a bump does not end the
    -- trick, and a rear wheel working its suspension mid-wheelie is not
    -- "both wheels down". The trick ends only once its shape has been gone
    -- for this long. Same reasoning as Air.engageDelay.
    manualGrace = 0.15,

    -- Below this the bike is being walked, not ridden, and no trick STARTS.
    -- One already under way carries on down to a standstill.
    manualMinSpeed = 30,

    wheeliePerSec = 150,
    stoppiePerSec = 200,    -- harder, and much shorter
    -- A nose manual is a stoppie that carries on rolling (Pitch.nose*): held a
    -- second to count, and worth a little more a second than a wheelie because
    -- it is harder to stay on and a rider has to keep trimming it.
    noseManualMin    = 1.0,
    noseManualPerSec = 220,

    ------------------------------------------------------------------
    -- FRAME AND BAR SPINS, AND STYLE POSES (sv_tricks.lua, G03 and G17)
    --
    -- A tailwhip swings the frame round the steer axis, a barspin spins the
    -- bars. Both are kinematic: the part turns at a fixed rate while the
    -- input is held, and the rest is a rule about letting go.
    ------------------------------------------------------------------
    whipRate = 11.5,        -- rad/s: a full whip in 0.55 s
    barRate  = 15.0,        -- rad/s: bars are light, 0.42 s a turn
    -- Let go with more than this much of a turn done and it finishes by
    -- itself; with less than snapBack it springs back to where it was.
    -- In between the part stays out of line, and so does the landing.
    autoComplete = math.rad(270),
    snapBack     = math.rad(90),
    -- Landing with the frame or the bars further out of line than this
    -- bails: the bike is not rideable.
    partMaxOut   = math.rad(30),
    -- The rider "throws" the frame, and the chassis answers with a small
    -- yaw the other way (rad/s^2, while a whip is under way).
    whipKick     = 2.0,

    -- Held poses pay per poseTick seconds held, and only count once held
    -- poseMinHold seconds, so brushing the key is not a trick.
    poseTick     = 0.1,
    poseMinHold  = 0.3,
    -- While a pose is held with no rotation key down, the spin you had
    -- coasts on with this share of the usual air damping, so a flip can
    -- carry a pose.
    poseSpinDamp = 0.25,
    -- A pose with a rotation in the same air is ONE named trick
    -- ("Backflip Superman"), paid as both plus this share of the sum.
    compoundBonus = 0.25,

    -- bmx_flip_doubletap 1: a double-tap of W or S inside this window is a
    -- flip. The rotation key is let go once the spin so far plus what the
    -- air damping will still carry it (w / damping) reaches doubleTapTurn,
    -- a full turn and a little over; it then coasts to a stop level.
    doubleTapWindow = 0.3,
    doubleTapTurn   = math.pi * 2 + 0.15,
}

--------------------------------------------------------------------------
-- GRINDING (sv_grind.lua)
--
-- Hop onto a rail or a ledge edge moving roughly along it and the bike locks
-- on and slides. Two grinds, chosen by what is under the middle of the bike:
--
--   crank grind       a PIPE (narrower than pipeMaxWidth): the pipe runs under
--                     the middle, the chainring rides it, and the bike is
--                     turned crankYaw off the pipe so the wheels hang down
--                     either side of it
--   double peg grind  an EDGE (a ledge, a box, a wide beam): the bike hangs off
--                     the drop side, both pegs on the edge
--
-- No map needs marking up: rails are found with traces, so a brush rail, a
-- prop and a kerb all work the same way.
--------------------------------------------------------------------------
C.Grind = {
    enabled = true,

    -- Where the frame meets a pipe: the bottom of the chainring, drawn by
    -- cl_init.lua (FRAME.bb, RING) on the frame's riding line. Move one and
    -- move the other.
    bb   = Vector(-4.5, 0, 2.5),
    ring = 3.8,
    -- A peg's contact, per side: out along the axle, just under its centre.
    pegY = 4.4,
    pegZ = -1.0,
    -- A peg rests this far onto the edge's top, not on the corner itself.
    pegInset = 0.8,
    -- Gap kept between the contact and the rail top, units.
    clearance = 0.3,

    -- The crank grind's angle to the pipe. Large enough that the peg boxes
    -- (6.6 out from each axle, 19.5 fore and aft of the middle) are clear of
    -- a pipe: 19.5 * sin(25 deg) = 8.2.
    crankYaw = math.rad(25),

    -- FINDING A RAIL. The rail top must be within snapAbove below the
    -- contact point (falling onto it) or snapBelow above it (a little past).
    snapAbove = 10,
    snapBelow = 3,
    reach     = 6,      -- half-width of the grid searched round the contact
    ring      = 7,      -- radius of the ring that tells a pipe from an edge
    drop      = 6,      -- lower than the top by this much is off the rail
    topTol    = 1.5,    -- within this of the top is still on it
    pipeMaxWidth = 6,   -- wider than this is a beam: grind its edge on pegs
    edgeSearch   = 12,  -- how far across the top an edge is looked for
    edgeCheck    = 2.5, -- this far past an edge the surface must be `drop`
                        -- lower: a ramp falls away too, but gently

    -- GETTING ON. Hopping onto it or just landed, moving along it.
    minSpeed      = 70,             -- u/s along the rail
    maxEntryAngle = math.rad(40),   -- between the travel and the rail
    maxEntryVz    = 120,            -- rising faster than this is not landing on it
    landedWindow  = 0.2,            -- s on the ground that still counts as landing

    -- ON IT. Gravity along a sloped rail speeds it up or slows it down.
    friction   = 40,     -- u/s^2
    brakeDecel = 220,    -- u/s^2 more with a brake held
    stopSpeed  = 30,     -- slower than this and the grind is over

    -- GETTING OFF: hop (the jump key), the rail ending, or too slow.
    hopSpeed = 190,      -- u/s up
    minHop   = 0.6,      -- of hopSpeed, for a tap of the key
    hopAway  = 60,       -- u/s off the ledge side of a peg grind
    cooldown = 0.4,      -- s before the same bike can lock on again
    -- A rail's top moves this little per substep; a bigger jump is some
    -- other surface, and the grind ends rather than follow it.
    maxStepZ = 2,
    maxStepSide = 0.15, -- an edge further aside than this in one step (0.04 is usual) may be the end's
    cornerLook  = 2,    -- so it must still be there this much further on
    -- While grinding the rail is followed cheaply (one side, the wheels' and
    -- pegs' room) and found in full, drop and whole bike, every this many
    -- substeps: ~25 traces a substep instead of 43 (tests/test_perf.lua).
    fullEvery = 6,
    -- For this long after letting go the bike may go no faster than it left
    -- (sv_physics.lua): the backstop for a pose the room check missed.
    exitGuard = 0.3,

    minTime      = 0.3,  -- s: shorter was a brush, not a grind
    pointsPerSec = 140,
}

--------------------------------------------------------------------------
-- COMBOS (sv_combo.lua): tricks chained together pay a bonus when landed.
--------------------------------------------------------------------------
C.Combo = {
    enabled = true,
    -- Seconds on the ground, not in a trick, before a combo banks: the time a
    -- rider has to link the next trick. A manual or a grind holds it open.
    grace = 0.8,
    -- REPEATS (bmx_combo_variety 1, sv_combo.lua): the k-th time one trick (by
    -- name) is in one combo, it adds repeats[k] of its points to the chain and
    -- one to the multiplier; past the end of the list it adds nothing to
    -- either. A trick's own points are paid in full every time regardless.
    -- So one trick can lift a combo to x4 at most, and only a varied line goes
    -- further: the Tony Hawk rule, without which ten backflips (50,000) beat
    -- ten different tricks (35,550).
    repeats = { 1, 0.75, 0.5, 0.25 },
}

--------------------------------------------------------------------------
-- THE UNICYCLE (G13; sv_unicycle.lua, the `unicycle` balance mode).
--
-- One wheel, no fork: nothing turns the wheel, so the vehicle is balanced as an
-- inverted pendulum on TWO axes at once. Fore and aft the rider keeps the wheel
-- under them by pedalling (W / S: the fixed drive's torque at the patch pitches
-- the body, which is what really happens); from side to side by leaning (A / D),
-- and it turns by twisting (mouse yaw) and by the lean it is in.
--
-- THE ASSIST (bmx_unicycle_assist, 0..1) is how much of gravity's toppling is cancelled
-- for the rider: alpha = -assist * topple + Kp (target - angle) - Kd (rate), on each
-- axis. The spring is the rider's own and always on, and is a FRACTION of the toppling's
-- gradient G = m*g*h/I (roll ~110-170 rad/s^2 per rad, pitch ~140-220; the bike's is
-- 166): Kp = hold * G, so the vehicle holds itself above assist (1 - hold) whatever the
-- engine measures for the inertia. 0.6 is the default: it stands, with a wobble.
--
--   holdRoll, holdPitch   the spring, as a fraction of G (0.7: self-standing above assist 0.3)
--   zeta               the damper, as a fraction of critical for that spring
--   maxLean            how far A / D lean the target, radians: a unicycle is not leaned
--                      into a corner like a bike
--   maxAccel           the ceiling on the assist's angular acceleration, rad/s^2
--   turnGain           the share of a coordinated turn (g * tan(roll) / v) the lean gives
--   twistRate          rad/s of yaw per unit of mouse movement in a tick (clamped)
--   accelLean          how far forward the assist leans the target for full pedalling, radians
--   fallFrom, fallTo   the assist is whole up to the first angle (the worse of roll and
--                      pitch) and gone at the second: past it the vehicle falls
--   twistMax           the fastest the rider may twist the unicycle round, rad/s
--   yawKp              how hard the yaw is brought to the rate wanted, 1/s
--   idleReversals, idleWindow, idleSpeed   the idle trick: this many changes of the
--                      pedalling's direction inside this long at under this speed (u/s)
--   hopPoints, idlePoints   what they pay (idle per second)
--------------------------------------------------------------------------
C.Unicycle = {
    holdRoll = 0.7, holdPitch = 0.7, zeta = 0.9,
    maxLean = math.rad(8),
    maxAccel = 260,
    turnGain = 1.0,
    twistRate = 0.25, twistMax = 3.0,
    accelLean = math.rad(6),
    fallFrom = math.rad(20), fallTo = math.rad(32),
    yawKp = 6,
    idleReversals = 3, idleWindow = 2.0, idleSpeed = 30,
    hopPoints = 30, idlePoints = 20,
}

--------------------------------------------------------------------------
-- THE PENNY-FARTHING (G13; sv_penny.lua). A pedal drive straight on the front wheel,
-- a rider a long way up, and the physics of that: a hard front brake pitches the whole
-- thing over the bars, a HEADER, which is what the bike was famous for.
--
--   headerPitch   nose-down angle past which, with the front brake held, the rider is
--                 over the bars (radians)
--   headerBrake   how much front brake counts as "hard" (0..1)
--   headerSpeed   u/s below which a stoppie is only a stoppie
--   headerSeverity  the crash's severity (0..1), which scales the throw and the damage
--   headerThrow   extra forward speed on the throw, u/s: over the bars, not just off
--------------------------------------------------------------------------
C.Penny = {
    headerPitch = math.rad(14),
    headerBrake = 0.6,
    headerSpeed = 90,
    headerSeverity = 0.85,
    headerThrow = 140,
}

--------------------------------------------------------------------------
-- CONVARS
--
-- Only the numbers a tuner reaches for repeatedly. Everything else is a code
-- edit on purpose: a hundred convars is not a tuning interface, it is a haystack.
--------------------------------------------------------------------------
C.ConVars = {
    -- name              default                          field path
    { "bmx_lean_kp",     C.Balance.leanKp,                "Balance.leanKp"      },
    { "bmx_lean_kd",     C.Balance.leanKd,                "Balance.leanKd"      },
    { "bmx_max_lean",    math.deg(C.Balance.maxLean),     "Balance.maxLean",     true },
    { "bmx_grip",        C.Wheel.grip,                    "Wheel.grip"          },
    { "bmx_spring",      C.Wheel.spring,                  "Wheel.spring"        },
    { "bmx_damper",      C.Wheel.damper,                  "Wheel.damper"        },
    { "bmx_crank",       C.Drive.crankTorque,             "Drive.crankTorque"   },
    { "bmx_pitch",       C.Pitch.torque,                  "Pitch.torque"        },
    { "bmx_hop",         C.Hop.popSpeed,                  "Hop.popSpeed"        },
    { "bmx_air_pitch",   C.Air.pitchAccel,                "Air.pitchAccel"      },
    { "bmx_air_roll",    C.Air.rollAccel,                 "Air.rollAccel"       },
    { "bmx_autolevel",   C.Air.autoLevel,                 "Air.autoLevel"       },
    { "bmx_wheel_stiction", C.Wheel.stiction,             "Wheel.stiction"      },
    { "bmx_wheel_sweep",    C.Wheel.sweep,                "Wheel.sweep"         },
}

-- Live-tuning plumbing. A convar whose fourth element is true is authored in
-- DEGREES and stored in radians, because typing 42 in a console is humane and
-- typing 0.733 is not.
--
-- These are REPLICATED, and made on BOTH realms. This used to say only the
-- server may create them and the client receives them automatically: on a real
-- client (2026-10-11) GetConVar("bmx_crank") was nil, so a server's tuning never
-- reached the client's drawing, HUD or prediction. Created on the client too
-- (REPLICATED alone: it mirrors, it keeps nothing of its own), it carries the
-- server's value and follows every change. tests/test_realms.lua holds the client
-- to every replicated convar the server makes.
function BMX.SetupConVars()
    local flags = SERVER and bit.bor(FCVAR_ARCHIVE, FCVAR_REPLICATED, FCVAR_NOTIFY) or FCVAR_REPLICATED
    for _, row in ipairs(C.ConVars) do
        local name, default, path = row[1], row[2], row[3]
        CreateConVar(name, tostring(default), flags, "BMX tuning: " .. path)
    end
end

-- Pull convar values into the config table. Called at 20 Hz from the bike's
-- Think, and once from the client HUD, so a tuner sees a change on the next
-- tick instead of having to respawn the bike.
--
-- Runs on both realms: the client draws wheels and a HUD from the same table,
-- and a lean limit that differs between the two would show up as a camera that
-- disagrees with the bike.
-- Each row's "Group.key" split once (the client HUD calls this every frame).
local pathParts = {}
function BMX.ApplyConVars()
    local changed = false

    for _, row in ipairs(C.ConVars) do
        local name, _, path, isDegrees = row[1], row[2], row[3], row[4]
        local cv = GetConVar(name)
        if cv then
            local v = cv:GetFloat()
            if isDegrees then v = math.rad(v) end
            local parts = pathParts[path]
            if not parts then
                parts = { string.match(path, "^(%w+)%.(%w+)$") }
                pathParts[path] = parts
            end
            local group, key = parts[1], parts[2]
            if group and C[group] and C[group][key] ~= v then
                C[group][key] = v
                changed = true
            end
        end
    end

    -- Bikes with physics overrides hold a MERGED copy of this table, and they
    -- need to know when the thing they were merged from has moved. Bumping a
    -- counter is enough: they compare it against the revision they built at and
    -- rebuild lazily, so live tuning still reaches every bike on the next tick
    -- without rebuilding a table 20 times a second for nothing.
    if changed then BMX.ConfigRevision = BMX.ConfigRevision + 1 end
end

--------------------------------------------------------------------------
-- PER-BIKE PHYSICS
--
-- A bike registered with a `physics` table gets the base config with those
-- values merged over the top. A bike without one SHARES this table by
-- reference -- no copy, no merge, and live convar tuning reaches it for free.
--
-- WHY MERGE INSTEAD OF SWAPPING BMX.Config FOR THE DURATION OF A SUBSTEP.
-- The swap is two lines and it works, because PhysicsSimulate is never
-- re-entrant. It is also a global that means something different depending on
-- who is on the stack, which is a thing to inflict on a reader only if the
-- alternative is worse. It is not: every function that needs the config
-- already receives the entity, so the config can travel WITH the entity.
-- See ENT:Cfg() in entities/bmx_base/shared.lua.
--
-- A NOTE FOR TUNERS. Overriding a field that has a convar (see the ConVars
-- block above) opts that bike out of live tuning for that one field, because
-- an explicit override is meant to win. That is the correct behaviour and it
-- is also surprising at 2am, so it is written here.
--------------------------------------------------------------------------
BMX.ConfigRevision = 0

-- READ OFF THE CONFIG, NOT WRITTEN OUT. This used to be a hand-kept list, and
-- Grind and Combo were added to the config after it: a bike with a `physics`
-- table then had no Cfg().Grind or Cfg().Combo at all, and its first grind or
-- its first trick was a nil index. Every table in C except the ConVars rows is
-- a group, so a new group is merged the moment it exists.
local GROUPS = {}
for name, v in pairs(C) do
    if type(v) == "table" and name ~= "ConVars" then GROUPS[#GROUPS + 1] = name end
end
table.sort(GROUPS)

-- Public, so bmx_dump_config walks the same list the merge does: two copies of
-- it is how a new group gets merged per bike and silently left out of the dump.
BMX.ConfigGroups = GROUPS

-- Check a physics override table against the base BEFORE anything runs, so a
-- typo is a loud error at registration rather than a bike that quietly handles
-- like every other one. This is the whole reason the field did not exist until
-- now: `physics = {}` that silently does nothing is worse than no field at all.
function BMX.ValidatePhysics(id, phys)
    if not phys then return true end
    local bad = {}

    for group, over in pairs(phys) do
        if not C[group] then
            bad[#bad + 1] = string.format("no config group %q", tostring(group))
        elseif not istable(over) then
            bad[#bad + 1] = string.format("%s is not a table", tostring(group))
        else
            for key in pairs(over) do
                if C[group][key] == nil then
                    bad[#bad + 1] = string.format("%s.%s does not exist", group, tostring(key))
                end
            end
        end
    end

    if #bad > 0 then
        ErrorNoHalt(string.format("[BMX] bike %q has physics overrides that go " ..
            "nowhere: %s. They would have been silently ignored.\n",
            tostring(id), table.concat(bad, ", ")))
        return false
    end
    return true
end

-- The effective config for a bike definition. Cached on the def and rebuilt
-- only when a convar has actually moved the base.
function BMX.ConfigFor(def)
    local phys = def and def.physics
    if not phys then return C end

    if def._cfg and def._cfgRev == BMX.ConfigRevision then return def._cfg end

    local out = { ConVars = C.ConVars }
    for _, g in ipairs(GROUPS) do
        local base = C[g]
        if base then
            local t = {}
            for k, v in pairs(base) do t[k] = v end
            local over = phys[g]
            if over then
                for k, v in pairs(over) do
                    if base[k] ~= nil then t[k] = v end
                end
            end
            out[g] = t
        end
    end

    def._cfg, def._cfgRev = out, BMX.ConfigRevision
    return out
end
