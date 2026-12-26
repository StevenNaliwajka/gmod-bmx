# Design

Why this addon is built the way it is, and what is deliberately not built yet.

---

## 1. The decision that shapes everything: not a Source vehicle

Garry's Mod gives you three ways to make something driveable, and two of them
are dead ends for a bicycle.

**`prop_vehicle_jeep` plus a vehicle script.** This is Source's own vehicle
system: a four-wheel VPhysics controller configured by a `.txt` in
`scripts/vehicles/`. The wheel count is structural, not a parameter. It has no
representation of lean, and its controller actively resists torque applied from
Lua because it is continuously correcting the chassis toward its own solution.
Every motorbike in GMod built this way is a four-wheeler with two wheels made
invisible, which is exactly why none of them feel like bikes.

**Real two-wheel physics.** Two thin cylinders resting on a plane at Source's
physics rate jitter, tunnel through displacement seams, and catch on brush
edges. The contact patch is small, the mass above it is high, and VPhysics is
not a solver you can tune your way out of that with.

**A scripted entity with a Lua-driven simulation.** What this addon does. One
box hull for world collision, two raycast wheels, and the whole vehicle model
written out where it can be read and changed. It is more work up front and it is
the only one of the three that can produce the target behaviour.

## 2. Raycast wheels

A wheel here is a downward trace from an axle mount, plus a force applied at the
contact point. It has no collision hull at all, so it cannot tunnel or jitter,
and its behaviour is a function you can read rather than a solver you can only
observe. Same model as Bullet's `btRaycastVehicle` and Unity's `WheelCollider`.

Per wheel, per substep:

1. Trace down `restLength + radius` from the mount.
2. Suspension: `N = k*compression + c*d(compression)/dt`, clamped to `N >= 0`
   because a wheel can push and never pull. A separate, much stiffer bump-stop
   term past `restLength` keeps a hard landing from putting the hull through the
   floor, which VPhysics resolves by launching the bike.
3. Tyre forces from **slip velocity**, not slip ratio.
4. Clamp both into a friction circle of radius `grip * N`.
5. Integrate the wheel's own `omega` against the drive torque, the brake, and
   the reaction from the tyre force.

### Why slip velocity and not slip ratio

The classic tyre model uses slip *ratio*, which divides by ground speed. A BMX
spends a great deal of its life at or near zero ground speed: track stands,
rolling out of a stall, landing a stoppie. Slip ratio is singular there and
every implementation papers over it with a low-speed special case that has its
own tuning and its own failure modes.

Slip velocity (`omega*radius - v_forward`) has no singularity, is stable from
zero to top speed with no special-casing, and produces the same behaviour
everywhere it matters. The stiffness constant changes units; nothing else does.

### What comes free from the friction circle

Because both tyre forces are clamped into one circle, several behaviours that
would otherwise need explicit code fall out:

- Grabbing the brake mid-corner washes out the front, because braking and
  cornering spend the same budget.
- Locking the rear (`omega` driven to zero by the brake) makes `slipLong`
  become `-v_forward`, which saturates immediately: a skid.
- Landing sideways saturates laterally and the bike slides out.

Saturation per wheel is on the tuning overlay for exactly this reason. When the
bike does something surprising, that number usually explains it.

### Two things a ray and a slip velocity cannot do

Two behaviours the wheel model above does not have, both found by reading
luttje/gmod-bicycle's issue list (docs/goals/G04, G05, G16) and both added
without changing what a bike does when nothing needs them.

**Static friction: the stick-slip anchor (`bmx_wheel_stiction`, default 1).**
Slip velocity answers a slip that already exists, so at zero slip it gives zero
force. A braked wheel on a slope therefore creeps at `m*g*sin(slope) / stiffness`
for as long as the brake is held, which a real tyre does not: below a few u/s
the contact patch sticks, and what holds it is a *displacement*. So a wheel that
is locked (brake held, or parked on its stand on a slope) and slower than
`Wheel.stickSpeed` pins its contact patch to where it is, and from then on the
tyre force is a spring-damper on how far the patch has been dragged from that
point, along and across the wheel:

- **Critically damped against the mass the patch really feels**: `k = m_eff*w^2`,
  `c = 2*m_eff*w`, with `m_eff` from the same `effectiveMass` the damper and the
  tyre caps use, and `w = Wheel.stickFreq` (25 rad/s).
- **Integrated implicitly** (`F = -(k x + (k dt + c) v) / (1 + c dt/m + k dt^2/m)`),
  so it needs no stability cap and cannot buzz at 33 or 66 ticks. The sag of a
  held patch is `F/k`: ~0.35 u on 10 degrees, ~0.7 u on 20.
- **Limited by the friction circle.** If holding takes more than `grip*N` the
  anchor breaks and sliding resumes, and it may not stick again for
  `stickCooldown`. A wheel that is rolling never reaches it, so free rolling is
  untouched.

Two facts about the bike that shape what it can hold. The rear brake key is
also the paddle-backwards key (below walking pace it lets go of the brake and
pedals back), so at a standstill it is the *front* brake or the stand that
holds a bike. And which wheel holds matters: facing uphill the weight is on the
rear, so a front-only hold gives up near 12 degrees on the shim's plant; facing
downhill the front carries it and 20 degrees holds. A riderless bike on its
stand is held by both: 7c in sv_physics.lua still bleeds its horizontal motion
at the mass centre, and the anchor adds the slope.

**The swept wheel (`bmx_wheel_sweep`, default 0).** A ray down the strut finds
the floor under the axle. It cannot find a face in front of the tyre: at the
foot of a 45 degree wedge it still hits flat ground while the front of the tyre
is already inside the ramp, and a curb is invisible until the axle is over its
edge. With the sweep on:

1. **A bumper**: one extra ray from under the axle, a unit above the floor,
   along the travel direction and a little past the tyre. Flat ground costs two
   rays a wheel instead of one. A face rising from the floor cannot hide from
   it, which a fan can (a fan has gaps and a corner lives in them: the first
   version of this probed at 35, 60 and 85 degrees and missed a 4 u curb's
   corner at 59 degrees until the tyre was 4 u into it).
2. **The fan** (`BMX.SweepContact`), only when the bumper hit something that is
   not the floor, the floor under the strut is steeper than 25 degrees, or a
   face was touched in the last `sweepHold` seconds: nine rays from the axle in
   the wheel's own plane over -40..92 degrees, each a radius long. A hit inside
   the radius is the tyre inside something. Hits that are the floor the strut
   already has are skipped, or the floor's 3 u of sag out-ranks the first unit
   of a curb beside it. The **deepest** wins (the goal document said
   "shallowest", which would leave the deeper overlap inside the geometry).
3. **Resolved** (`BMX.SweepResolve`) as a *plane* (floor, wedge, wall: the
   contact is the foot of the perpendicular from the axle, the depth is exact
   however oblique the ray, the force acts along the plane's normal) or an
   *edge* (a curb's corner: the force acts along the line from the corner to the
   axle, which tilts up as the wheel comes over, and that tilt is what lifts it).
   An oblique hit is told apart by firing one more ray along the plane's normal:
   if it does not find the same plane at the implied distance, it was the side
   of something whose top is below the axle.
4. **A second contact, normal-only.** The floor keeps its tyre; the face gets a
   spring, a damper and a bump stop along its normal at its contact point, with
   the damper cap, and no tyre: a face is not something a wheel is driven
   along. A face steeper than `wallCos` (80 degrees) pushed against does not
   climb. With no floor under the strut, a face that is not a wall stands in as
   the wheel's whole contact, tyre and all.

What it does not do: a thin hull trace (an AABB cannot be rotated into the wheel
plane, and the fan plus the second contact gives the same push), tyre friction
on a face (a wedge is climbed on momentum and the floor's traction, not
on the ramp's), or move the *drawn* wheel off a face (the client still draws
from the strut ray, so against a steep face the tyre can be drawn through it by
the strut's compression). The penetration a face has is the strut's travel, by
design, as the 3 u of sag into the ground is: the chassis is what is compliant.

Cost: `crowd` is the budget (25 bikes at 66 tps). Off, nothing changed. On,
flat ground is one extra trace a wheel.

## 3. Steering is an output

This is the part that makes it feel like GTA rather than like a prop with
wheels.

A real bicycle does not turn because the bars moved. It turns because it is
leaning, and the bars moved to sustain the lean. Binding `A`/`D` to a steer
angle inverts cause and effect, and no amount of tuning fixes a model that is
backwards.

So the chain is:

```
rider input  ->  target roll angle
                 PD controller drives actual roll toward it
                 steer angle DERIVED from the roll that resulted
                 steered front tyre generates lateral force
                 bike yaws, centripetal acceleration appears
                 that acceleration is what holds the lean up
```

The derivation is the steady-state cornering relation plus the bicycle model:

```
tan(roll)  = v^2 / (g * R)          leaning balances centripetal acceleration
R          = wheelbase / tan(steer) turn radius from steer angle
=> tan(steer) = wheelbase * g * tan(roll) / v^2
```

As `v` falls this saturates to `maxSteer`, which is not a failure mode: slow
riding genuinely does need large steering inputs. Below `walkSpeed` it blends
into direct steering so a rider can paddle the bike around on the spot, where
there is no lean-driven cornering to derive from.

### The assist, and its ceiling

The PD holding roll on target is an assist. It is capped at
`Balance.maxAssistAccel` and its authority ramps in with speed, both
deliberately:

- **Below `fadeInLow` there is no assist at all**, so a stationary bike falls
  over. A bike that balances itself at walking pace reads as a hovering prop.
- **The cap is finite**, so a bad landing can beat it. With no cap, no landing
  can ever go wrong because the controller simply undoes it, and the game has no
  failure state.

The cap is sized against the gravity torque it has to beat at full lean
(`m * g * h * sin(maxLean)`), with about 1.4x margin. That derivation is written
out in `sh_config.lua` next to the number, so a future tuner knows which end of
the range they are working in.

The centre of mass **height** is load-bearing here and is not a cosmetic
detail: it sets that gravity torque, and it sets how readily rear drive force
lifts the front. Dropping it toward the axle is the classic arcade cheat. It
makes the bike almost untippable and it also kills wheelies stone dead.

## 4. Air

Air control is far more authoritative than anything on the ground. That is not a
cheat: a rider really can whip an 11 kg bike around underneath 75 kg of
themselves, and it is the entire reason the sport exists.

The one honest cheat is `Air.autoLevel`: a weak pull back toward upright,
applied to roll only and only while descending. Without it every jump ends in a
crash for a casual player. It never touches pitch, because levelling pitch would
fight every intentional flip. `bmx_autolevel 0` for the purist version.

Air mode does not engage the instant both wheels lose contact. A bump in the
road unloads both wheels for a substep or two, and switching control modes there
makes the bike twitch on rough ground and scores phantom tricks for riding over
a kerb. `Air.engageDelay` is that debounce.

### Tricks

Rotation is integrated about each **local** axis while airborne. The angle tells
you where the bike is; only the integral tells you how it got there, which is
the difference between a backflip and a bike that happens to be upside down.

Landing is judged after scoring, so a trick that ends in a crash is still
reported. It just does not pay.

## 5. Networking

Server-authoritative. GMod exposes no vehicle prediction API, so a custom
vehicle cannot be predicted the way a player's movement is. simfphys and LVS
have the same constraint. High-ping riders will feel it.

The mitigations here are honest ones: client-side camera smoothing, and input
read from the usercmd rather than from a second `net` channel. What is
deliberately *not* attempted is local prediction, which in the absence of engine
support means reconciling two divergent physics simulations and produces
rubber-banding worse than the latency it hides.

**G30 adds two opt-in things, neither of which is that.** `bmx_predict` (client,
default 0) does not simulate a second bike: it draws the rider's own bike's lean
and steer a moment *ahead* of the networked state, by replaying the rider's recent
input through the shared lean/steer arithmetic (`sh_lean.lua`, `sh_predict.lua`),
rooted in the networked state every frame so nothing accumulates to be snapped
back. It is a picture and nothing else: the server never reads it, so the
simulation stays authoritative. `bmx_lagcomp` (server, default 0) stamps each
usercmd's input with its age and judges takeoff decisions (hop release, ollie
pop, spine W) against the bike's recorded state at that moment; it changes which
tick an input is attributed to and nothing it does. Measure with
`bmx_latency_probe` (docs/TUNING.md).

What actually crosses the wire:

- **Usercmds** (free, already sent every tick, already ordered, already
  rate-limited, and already carrying analog axes for gamepads). Read in
  `StartCommand` server-side. A `net` message for lean would only add a second,
  unordered, unvalidated channel saying the same thing.
- **A handful of networked vars at 20 Hz**: speed, grounded, steer, stamina,
  cadence, hop charge, score.
- **Nothing for wheel position.** The client re-runs the same suspension trace
  and places the wheel from the result. Two traces per bike per frame beats
  networking two floats at physics rate, and the world geometry is identical on
  both ends so the answer is exactly right.
- **Steer is networked** and cannot be derived, because it is an *output* of the
  balance controller rather than a function of the rider's key.
- **The debug stream** only exists while a rider sets `bmx_debug 1`, only goes
  to that rider, and is sent unreliable.

## 6. Two implementation details worth knowing

**`PhysicsSimulate`, not `Think`.** It is the only hook in GMod called once per
VPhysics substep with that substep's `dt`. `Think` runs at frame rate with a
`dt` that varies with how many props someone just spawned, and a PD controller
tuned at 60 fps oscillates at 200. Forces are applied inside it via
`ApplyForceOffset`, so `SIM_NOTHING` is the correct return: it means "not
overriding your integration, only adding to it".

**Torque via a force couple, not `ApplyTorqueCenter`.** That function takes an
`Angle` whose component-to-axis mapping is documented inconsistently and has
bitten enough addons to be worth avoiding. `BMX.ApplyTorque` instead applies two
equal and opposite forces at a lever arm perpendicular to the chosen axis. The
linear components cancel exactly, leaving `torque = 2*r*F` about that axis and
nothing else. Slightly more expensive, completely unambiguous, and it can be
checked on paper when the bike misbehaves.

Similarly, angular velocity is estimated from successive orientations rather
than read from `PhysObj:GetAngleVelocity`:

```
w ~= 1/2 * (f_prev x f_now + r_prev x r_now + u_prev x u_now) / dt
```

Exact in the limit, accurate to well under a degree at substep sizes, three
cross products, and no ambiguity about what the components mean.

## 6b. Nine traps, all found by running it

Every one of these produced correct-looking code, no error, and a symptom
several steps from its cause. They are written down because none of them is
guessable and all of them cost real time. The first six are engine traps; the
last two are traps in the physics and in the harness, and they are the ones that
made six of twelve cases fail while pointing at five different subsystems.

**1. `PhysObj:SetMassCenter` does not exist.** `GetMassCenter` does; there is no
setter. Calling it throws *inside* `Initialize`, which silently abandons the
rest of the function. The entity comes out with correct physics and no seat, and
looks completely normal until someone presses E. Place the centre of mass by
choosing the hull: VPhysics puts it at the box's geometric centre.

**2. `ENT:PhysicsSimulate` is the motion-controller callback.** Defining the
method does nothing at all. Without `StartMotionController()` and
`AddToMotionController(phys)` the entire simulation is dead code: the bike falls
under stock gravity and tips over, which reads as "the balance controller is
broken" rather than "the balance controller has never executed".

**3. An empty dedicated server hibernates.** It stops running the game
simulation, so `GM:Think` never fires and any headless harness gets zero ticks
and hangs while the server reports itself perfectly healthy. `sv_hibernate_think 1`.

**4. VPhysics reports inertia in kg·m², not kg·units².** Everything else in the
engine's Lua surface is in inches. The controllers convert angular acceleration
to torque with `T = I·alpha`, so a wrong `I` scales *every* torque by the same
factor. Multiply `GetInertia()` by 39.37².

**5. The rider collides with the bike they are sitting on.** The chassis hull
stands in for the rider's body and the seat is inside it, so mounting
interpenetrates two hulls and the engine pushes them apart as hard as it takes.
Measured: a settled bike reached 88 u/s and went airborne in one frame.
`SetCustomCollisionCheck(true)` plus a `ShouldCollide` hook.

**6. GMod's RCON refuses two packet shapes.** The end-of-response sentinel every
Source RCON tutorial recommends (an empty type-0 packet from the client) is
treated as an HTTP probe, and so is any packet of exactly 26 wire bytes, which
is a 12-character command. Both drop the connection and count toward a ban.
Only relevant if you drive the server remotely, which a headless loop must.

**7. A stiffness is a timestep decision, and a clamp can hide a divergence.**
Both tyre slip stiffnesses were relaxation rates integrated explicitly, and both
were far past the point where that is stable at 66 Hz. That should have been a
NaN, which is loud. Instead the friction circle clamped the runaway every tick,
so it presented as a bounded oscillation with no error -- and because the clamp
radius is `grip*N` and `N` was oscillating in phase with the force, the clamp
RECTIFIED it. The bike made free energy: 0 to 296 u/s in two seconds, no rider,
no throttle. Anything that limits a value is also capable of hiding the fact
that the value was diverging, and of turning a symmetric oscillation into a net
force.

**8. An assumption that holds only because something else is broken comes due
the moment you fix the other thing.** The harness picked test ground by
flatness, with a note that an acceleration run travels about 1,200 units. True
at the time -- while the tyre bug held the bike to a third of its speed. With
that fixed, runs went off the edge of the flat area at 1,310 units, and four
cases started taking their measurements on a bike in free fall: lean, steering,
pitch and top speed, all reported against the controller, none of them its
fault. `st.speed` is a velocity magnitude, so a falling bike reports a top speed
that climbs forever and passes any band you give it.

**9. Which body are you talking about?** `I_pitch` from VPhysics is the
free-body pitch inertia. A bike doing a wheelie is not a free body: it pivots on
its rear contact patch, where the inertia is `I_pitch + m*d^2` = 72,574 against
11,837, a factor of 6.1. THREE separate numbers in this addon were derived
against the wrong one -- a recommendation to halve `Pitch.torque` (withdrawn),
the wheelie hold's P term, and its damping -- and each time the result looked
carefully worked out and was six times wrong. The roll axis has the twin:
`maxAssistAccel` was sized first against an invented inertia and then against a
lever arm that reached to the axle line instead of the contact patch, and both
times came out below requirement while reading as a tuning problem.

**The generalisable lesson** is in trap 5. Five separate cases were failing --
acceleration, lean, test speed, wheelies, braking -- and each read like a tuning
problem in a different subsystem. They had one cause. The measurement that found
it ignored all five subsystems and printed the bike's speed on the first frame
after mounting: 88 where it should have been 0. When several unrelated things
fail at once, look for the shared precondition, not for a common factor in the
symptoms.

## 6c. The vehicle platform (G22)

The simulation was written for a bike and most of it never needed to be: the
raycast wheel, the tyre model, air control, launch classification, grinds,
combos and scoring know nothing about pedals. What was bike-shaped was a handful
of places that said "the front wheel and the rear wheel", so the refactor made
those places data, and the bike became one client of a platform.

A vehicle is **a registry entry, a balance mode, an input map, a rider pose set
and a trick list** (`BMX.RegisterVehicle`, `sh_bikes.lua`; the vocabulary and the
checks in `sh_vehicles.lua`; the reference in `docs/MODDING.md`). The pieces, and
where each one went:

| Part | Was | Is now |
|---|---|---|
| Wheels | `{ front, rear }` hard-coded in `ENT:Initialize` | the vehicle's `wheels` list (any count, any layout), each with `pos`, `radius`, a `steer` of `false`, `"fork"` or a function, and a `drive` flag. `sv_physics.lua` loops over them: drive torque is shared between the drive wheels, a wheel takes its axle's brake. |
| Balance | `BMX.Balance` and `BMX.PitchControl` called by name | `BMX.BalanceModes[mode].Ground / .Pitch`, chosen by the vehicle's `balance`. `singletrack` is the old code, in place; `none` only keeps the roll and pitch books; `board` is reserved for the skateboard. |
| Drive | the pedal drivetrain | `BMX.Drives[kind]`: `pedal` (the old function), `throttle` (torque falling to zero at a top speed), `none`; `push` is reserved. |
| Input | a block of `IN_*` tests in the usercmd hook | an input map, a table of action to key and context, that `sv_input.lua` reads. The `bike` map is the old keys. |
| Rider | `BMX.RiderPose` and the style poses | a pose set (`BMX.PoseSets`), named by the vehicle; `cl_rider.lua` fills in the bike's and a plain seated one. |
| Grinds | the crank point and peg offsets read from the config | the vehicle's `grindPoints`, read by `sv_grind.lua` and by the sparks in `cl_grind.lua`. |
| Tricks | everything registered | the vehicle's `tricks` list gates what is scored from motion. |
| Registry | `BMX.Bikes` | `BMX.Vehicles`, with `BMX.Bikes` the same table, so `bmx_spawn <id>`, the class names, the duplicator and every convar are what they were. |

**What did not move.** The entity class is still `bmx_base`, because the
duplicator and saved games depend on it, and a vehicle is a derived class
`bmx_<id>` of it exactly as a bike always was. The single-track controller stayed
in `sv_balance.lua`, registered as a mode: four hundred lines of tuned controller
are not worth moving to make a registry, and the history of that file is the
record of why each line is there.

**The proof is not a bicycle.** The test cart (`bmx_spawn testcart`, hidden,
needs `bmx_debug 1`) is four wheels in a rectangle, `balance = "none"`, a
throttle on the rear pair and a front pair steered by a function. It is in the
shipped files so the suites run what ships, and it is what made two assumptions
visible that a bike never tests:

- **Wheels are evaluated together, not in turn.** Each wheel applies its force
  to the chassis as it goes and reads a patch velocity that includes whatever
  the wheels before it just did. For two wheels on the centreline that never
  mattered. For four, the left wheel's suspension push rolls the body, the right
  wheel reads that roll as a sideways slip, and the two tyres answer each other
  instead of the chassis: equal and opposite forces, no net effect, and a cart
  that crept sideways at 5 u/s for ever. With more than two wheels every one now
  reads its patch velocity from a snapshot taken at the top of the substep
  (`snap` in `Wheel:Simulate`), and carries a share of the mass in the tyre's
  stability caps (`coupling`). A vehicle with two wheels is bit for bit what it
  was.
- **A balance mode must still keep the books.** `none` applies no torque and
  holds nothing up, but the tip rule, the landing judge, the air control and the
  HUD all read `st.roll`, `st.pitch` and their rates, so it keeps writing them
  the way the single-track mode does.

What the board (G23) adds on top is a `board` balance module, a `push` drive, a
`steer` function for truck lean, an input map and a pose set; none of it needs a
change to the core.

## 6d. Four bikes on the platform (G09-G12)

The road bike, the fixie, passengers and the city bike are the first things written
on the platform that are not the BMX, and each one took a change to the core of about
a line or two; the rest is new files. What each taught:

- **A gear is a different answer to one question** (G09). The drive asked
  `Drive.gearRatio` for how the legs turn for a wheel speed; it asks
  `BMX.GearRatio(ent, cfg)`, which is that constant for a bike with no gears and the
  current gear's ratio for one with (`sh_gears.lua`). The torque curve, the cadence on
  the HUD and the drawn cranks all follow with nothing else changed. What keeps a gear
  box honest is a checkable property, not a feel: some gear puts the legs at 60-110 rpm
  at every speed from a jog to the top, so neighbouring bands overlap
  (`BMX.Gears.Covers`).
- **A key that is not a usercmd bit** (G09). The wheel and `[` / `]` are seen by the
  client, not carried in the usercmd, so an input-map action may carry `buttons` instead
  of a `key`: the client sends one net message, the server decides who may shift and how
  often. The map stays the one table the keybind panel is generated from.
- **A drive may speak for the brake** (G10). The fixed gear's legs push back on the wheel
  whenever the bike slows, so "the drive's torque is negative" stopped meaning "the rider is
  pedalling backwards, release the brake". A drive now returns its torque and optionally a
  verdict on the rear brake, and the old rule is what nil means.
- **A stiff spring is solved implicitly** (G10). Cranks locked to a wheel through a
  spring much stiffer than anything it joins is a 150 rad/s oscillator at a 66 Hz step; a
  forward Euler step rings itself apart. Backward Euler on the relative velocity is stable
  at any step (it is tested down to a stalled server's 0.2 s) and costs one division.
- **A passenger is a different config, not a different bike** (G11). The bike runs on
  `ENT:Cfg()`, so a second rider is the same config with more mass over it by reference
  (`BMX.WithMass`), and everything that reads the mass or the inertia reads the heavier
  bike. VPhysics cannot move a mass centre, so the passenger's weight is applied where they
  sit as a couple: no net force, the torque a person on the back of a bike puts on it.
- **A basket is a volume, not an entity** (G12). "Welded to the frame" is a box in the
  bike's own space: nothing to constrain, nothing to break, nothing for the duplicator to
  copy. A prop in it is placed where it sits every tick with the bike's velocity, and the
  whole load is released when the bike's acceleration, measured over a window, passes a
  number. Which number is the one thing the plant cannot tell us; it is a registry field.

## 6e. The skateboard (G23)

The second client of the platform, and the first that is not a bike in any part of
how it stays up. Six decisions, each one a thing the bike's design does not answer.

**The deck's lean is a state, not the chassis's roll.** A real deck pivots on its
trucks with the wheels flat on the ground; a rigid raycast body that rolls lifts a
wheel. So the chassis is held flat to the ground (`board` balance: a PD on roll and
pitch against the surface normal, plus the cancellation of the roll the tyres'
sideways force would give it, `lat * h / I`, which does not depend on the thing it
controls) and the lean is `st.board.lean`, a second-order spring after the key. The
trucks turn by `atan(sin(lean) * k)`, the front with the lean and the rear against
it, limited to what the tyres hold (`aLatMax`). The lean is networked and drawn.

**The deck is a separate body from the rider.** Flips rotate the deck (three angles,
a byte each) on a clock from the pop, the way the tailwhip turns a frame; the
physics body flies its own path. The catch is a rule (within 20 degrees of flat,
wheels down, else a bail through the ordinary crash path), so it is testable offline.

**The tyre cap sets the carving.** On this light chassis the explicit tyre cap
(`effectiveMass / dt`) is what limits sideways force, not the stiffness, so a hard
carve runs at 5 to 10 degrees of slip and costs speed. `aLatMax` of 160 u/s^2 keeps
that to a few u/s^2; raising it makes boards draggy in turns (measured on the plant).

**Grinds reuse the bike's finder and placement**, with one new hook: the vehicle is
asked which move this is (`grindPoints.moves`) and the pose takes a yaw and pitch.
The contact heights are below every hull box (trucks 0.2 under the axle line,
slides 0.1 over it with the 0.3 clearance), because a pose that overlaps the hull is
refused.

**Kinematic turns.** The kick-turn, the revert and the powerslide turn the physics
object directly (four tyres resist a yaw torque with far more than a foot can give).
A powerslide is the turn and the cost is the tyres'.

**The balance meter** is an inverted pendulum with a wobble and a start offset:
unattended it is lost in about three seconds whatever the phase, and held it stays
held, so a manual or a grind is a skill and not a timer.

## 6f. The oddballs (G13)

The unicycle, penny-farthing, tandem and downhill bike, then a rack and a lock. Each
took a small change to shared code (an optional field, one guard) and the rest is new
files. What they taught the platform:

- **A balance mode is allowed to be two inverted pendulums.** The single-track mode's
  trick is that the front wheel's angle is derived from the lean. A unicycle has no front
  wheel to derive and no second wheel to hold it fore and aft, so `sv_unicycle.lua`
  balances roll and pitch each as `-assist * topple + Kp (target - angle) - Kd (rate)`, and
  the fore-and-aft actuator is not faked at all: the fixed drive's torque at the tyre
  patch pitches the body, which is what pedalling a unicycle is.
- **Write a spring as a fraction of the plant's own gradient, not as a number.** The
  engine measures the inertia; the offline plant approximates it (the unicycle's roll
  inertia is 10,900 there and ~7,500 by hand). A spring of `hold * m g h / I` makes the
  break-even assist `1 - hold` whatever the inertia is, so the same tuning stands on both,
  and a test scales the inertia 30% either way to say so.
- **The assist is one convar and the part of the toppling it switches on.** Scaling the
  whole controller by the assist (what the bike does) leaves a rider with no authority at
  assist 0: the lean target goes through the scaled spring and does nothing. The spring is
  the rider's own legs and stays on; the assist is the feed-forward.
- **A guard that a new vehicle walked into.** `Wheel.stepMax` refuses a compression rise of
  more than 5 units in one substep, to stop a ledge being read as a spring. A spawned wheel
  starts from zero compression, so a bike whose static sag is over 5 (the first DH numbers:
  5.06) is refused its own weight every substep and sits on its hull: `comp 0, load 9,000
  of 70,000`. Nothing flags it; the rest height looks right. The note in the registry and a
  test (`dh: it rests ON ITS SPRINGS`) are the defence.
- **A hull is built from the wheels.** `BMX.CollisionBoxes` put a box on each of two
  identical wheels; a one-wheeled vehicle and a penny-farthing's two sizes needed it to ask
  how many axles and how big. `Wheel.rearRadius` and a wheelbase of nothing are the two
  words it learned.
- **A header does not need a script.** A mass centre 62 units up and 18 behind the front
  patch goes over under a ~0.3 g front brake on the same tyre model every bike rides on; the
  `pennyfarthing` balance only decides that it is a crash and which way the rider goes.
- **A second pair of legs is one number added inside one function.** The pedal drive's
  push is `crankTorque * (1 - spin) * throttle`; the stoker's throttle is added to the
  driver's, so two riders' torque sum through the same falling curve and the legs run out of
  cadence at the same speed (a stronger start, not a higher top speed).
- **A prop that carries a bike must switch the bike off.** Welding a bike to a car and
  leaving its tyre model on shakes both; `ent.BMXRack` stops the physics step. The offline
  shim records constraints rather than simulating them, because the rules (capacity, the
  permission to unlock) are what is worth testing and they do not need a solver.

## 6g. Motors on the platform (G14, G15)

The e-bike, the e-moto, the dirt bike and the moped are the first powered vehicles, and the
core took four small edits for them: a drive may be any function (it already was), the wheel
may carry extra inertia (`sv_wheel.lua`), a shift key may mean an assist level, and the input
and tricks decode know about a clutch and a motorcyclist's poses. The rest is new files
(`sh_motor.lua`, `sh_motorbikes.lua`, `sv_motor.lua`, `cl_motor.lua`). What each taught:

- **Energy has a unit.** A torque here is `kg u^2 / s^2`, 1/1550 of a newton-metre, so the
  battery is in Wh and the drain is `torque * omega * (1 / 39.37^2) / efficiency`. The suite
  checks that the pack gave up exactly the motor's work over the efficiency, measured from
  what the drives return and not from the model's own books, and that the bike's kinetic
  energy never exceeds the motor's and the legs' work together.
- **An engine and a wheel are not one kind of thing.** Reflected through a first gear the
  wheel's inertia is 0.03 against the engine's 14. A clutch solved like a tyre (the torque
  that would lock it, clamped to its capacity) chattered between plus and minus its capacity
  every tick for as long as the throttle was held: a capacity of torque spins the wheel past
  the engine in one step. The cure is not a smaller step. While locked, engine and wheel ARE
  one body, so the wheel carries the engine's inertia (`Ie / ratio^2`, about 400 wheels' worth)
  and the engine's torque is the torque on it; slipping, the clutch passes at most the
  capacity, at most what closes the speeds this step, and at most what the tyre can hold.
- **Traction control is what keeps a strong motor a bicycle.** Level 3 is four times the
  rider's push at one tyre and looped the plant's e-bike over backwards in 0.6 s. The motor's
  torque is cut as the nose comes up (6 to 16 degrees; 22 to 38 when the rider is holding a
  wheelie): a real controller limits current for the same reason.
- **A clutch pop needs no special torque.** Dumping 9,600 rpm of engine inertia into a
  locked drivetrain is a 16 degree wheelie for a third of a second by itself; a nose-up kick
  on top (`popGain`) makes it a wheelie a rider can catch with RMB.

## 6h. The kick scooter (G24)

The third client of the platform, and the one that needed no new physics. A scooter is
a single-track vehicle (so the bike's balance holds it up and steers it from the lean)
that is pushed by a foot (so the board's `push` drive kicks it) and braked by a
fender on the rear wheel (so S is the platform's rear brake, and the drive's
`footBrake = false` switches off the board's foot drag, which would have fought it).
Four decisions:

**The small trail is a rate.** The balance derives the steer from the lean and lags
the bars behind it, "standing in for trail" (`Balance.steerRate`). A scooter's steep
head tube has almost none, which is the twitchiness, so it is a higher rate and a
wider `maxSteer`, and nothing else about the controller changed.

**The tailwhip is the deck.** G03's whip turns the rear group about the head tube
while the bars and rider stay. On a bike that group is the frame; on a scooter it is
the deck, rear wheel and fender, which is exactly what a scooter tailwhip turns. So the
trick is the same state machine (auto-complete past 270 degrees, snap-back under
90, a landing more than 30 degrees out of line bails), and only the drawing
(`cl_scooter.lua`) is new. The bri flip is a merge of the whip and a flip in one air
(`BMX.Scooter.MergeBri`), counted as two tricks by the combo.

**The peg grinds have to fit the hull.** The pegs are on the axles, so a smith or a
feeble hangs the wheels over a ledge's drop and rides a peg on the top, and a pose
that puts any hull box inside the ledge is refused (`sv_grind.lua`). The wheel at the
peg is a box 10 long and 2.4 wide, so the pose may be turned only about 18 degrees off
the line, and the nose goes to the side that keeps the other wheel clear: onto the
top for the smith (the tail swings out over the drop), out over the drop for the feeble.
Found by running a smith on the plant, where a 20 degree yaw put the front wheel's
corner 0.2 units over the ledge and the grind never locked.

**Everything is the bike's where it can be.** The decoder, the air control, the
trick scoring, the combo, the crash and the landing judge are the bike's, with three
small wrappers (`sv_scooter.lua`: the grind sparks, the bri flip, and a manual being
called a manual).

## 6i. Worn vehicles: the skates (G25)

The first vehicle that is not an entity. A skater has no chassis and no seat: the player
is the thing that moves, and the platform's idea of a vehicle (a registry entry, a state,
an input map, a trick list, scoring and combos) has to work with nothing to spawn. Seven
decisions.

**`worn = true` is a registration flag and nothing else.** A worn vehicle has no entity
class (`BMX.ClassFor` is nil, `BMX.VehicleIDs`, which is the classes, leaves it out) and
no spawn row, may not have a seat or a single-track or board balance, and is equipped
(a SWEP) and holstered. It stays in `BMX.Vehicles` (the config, the trick list and the
grind points are read from there) and in `BMX.GettableIDs` (the entities and the worn ones: what
the /bike window lists and `bmx_spawn` accepts, so `bmx_spawn skates` gives the weapon); it is not in
`BMX.BikeIDs`, which is the entities.

**The scoring runs through a stand-in.** `ENT:AwardTricks`, the combo chain and the trick
tracking take an entity and ask it for `st`, `Cfg`, `Bike`, `GetDriver` and the score.
`w.proxy` is a plain table that answers those from the wearer, so there is one scoring
path and a trick on skates builds a combo, fires `BMX_TrickLanded` and shows a callout
like any other. (The hooks that took an entity are handed the player.)

**The player's own movement does the colliding; the skates only own the velocity.**
Writing a player mover means rewriting collision, stairs and slopes, so each tick
(`SetupMove`) the player's velocity is taken, run through a pure step and written
back, their walk keys are zeroed so the engine adds none, and `Entity:SetFriction(0)`
so it takes none away. What the engine then does to that velocity is collide with the
world, which is right. The one thing it can do wrong is leave a velocity that is slower
than ours for a reason that is not a wall, so the velocity last written is kept and the
engine's is taken in its place only when it came back more than 12 percent slower. That
is an assumption about the engine nobody has run: it is stated in `sv_skates.lua`, and
the headless case `skates_stride_to_speed` is what checks it.

**A skater steers by where they look.** The heading chases the view, rate-limited by a
turn rate that falls with speed (a carve at 400 u/s is wide), and the velocity is carried
round with it while the part across the boots is gripped away: that is a carve, and it is
the whole of steering. A and D turn the VIEW, on the client, at the rate the server will
follow (`CreateMove`), so a keyboard carve and a mouse carve are the same thing and no
usercmd ever has to carry a heading. (Scripted skaters, which have no view, are turned by
A and D on the server.) The crossing legs pump a little speed back in.

**The wheels are cast from the feet.** Eight rays, four in a line under each boot, give
the slope under the skater (the part of gravity along it is added to the velocity: a
downhill gains), and are what the client draws. There is no spring: the legs are the
suspension and the player's own hull stands.

**A grind places the skater, as a bike's does.** `sv_grind.lua`'s rail finder is entity-free
and is reused as it is; what a skater adds is the placing (the player's origin is set each
tick and the engine's movement is taken over, `Move` returns true), the balance meter (the
board's) and the end. The contact is the sole, at the player's origin, so a standing hull
rests on the rail's top and is not inside it when it lets go.

**The skater is predicted, as a walking player is.** Unlike a bike (section 5), a skater's
movement is the player's, and the engine predicts that on the client: `cl_skates.lua` runs the
same shared step in the client's `SetupMove`. Three rules keep the two ends agreeing under a
ping (`tests/test_skates_ping.lua` measures it). The client's own state (the heading, the
stride's clock, the last SPACE) is kept per usercmd, so when the engine predicts commands again
after a correction it starts each from the state it had then, and the first takes the server's
velocity. On a rail the client does what the server does: no walking, the skater carried along
the rail and the engine's movement skipped, and SPACE let go pops off at once. And the skates
go on and off at the weapon switch, the server's own command, not when `BMXWorn` arrives. What
the client cannot do is the lock onto a rail (it has no rail finder): until the server's flag
comes it lands on the rail's top and rolls.

## 7. Roadmap

| Phase | Deliverable | Status |
|---|---|---|
| 0 | Entity, pod seat, chassis hull, debug overlay | done |
| 1 | Raycast wheels, suspension, drive, brakes, skids | done |
| 2 | Lean PD, derived steering, balance assist | done |
| 3 | Wheelies, stoppies, bunny hop, air mode, tricks | done |
| 4 | Crash and ejection, damage, sound | done |
| 6f | Rolling, skid, freewheel and landing sound | done, the addon's own (`tools/sound/make_sounds.py`) |
| 5 | Headless regression harness (bot rider, no client) | done |
| 6 | First live bring-up: six engine traps found and fixed | done |
| 6b | Tyre integration, drag, and a harness that measured falling bikes | done |
| 6c | Balance and pitch gains that could not meet their own spec | done |
| 6d | Per-bike physics: a bike carries its own config overrides | done |
| 6e | Duplicator, grab guards, client-file delivery | done |
| 6g | Offline suite: client half, wire format, usercmd decode, plant | done |
| 6h | Disc tyre contact, stoppie inertia, hop landing, ground tricks | done |
| 6i | Procedural bike body, kickstand, foot down, pick up a fallen bike | done |
| 6j | Base-game tyre model, rider animation, E to mount, grippy when fallen | done |
| 7 | Tuning pass with a human rider | **in progress** |
| 8 | Workshop release | icon and packer done |

Phases 0 to 6i are done. **The offline suite (218 tests) and the headless
suite (19 cases, on a real dedicated server) both pass.** The bike rides,
brakes, skids, steers from lean, hops and lands, holds a wheelie and a stoppie,
and tracks a commanded lean to within 11 degrees.

### The tyre touches down below its axle, not where the ray lands

The suspension is a ray from each mount along the chassis's own down axis,
and the contact used to be wherever that ray met the ground. On the level that
is exact. Under lean it is also right, because a thin tyre touches down inside
its own plane, and the balance feed-forward depends on that offset. Under
PITCH it is wrong: a round wheel touches directly below its axle, and the ray
hit slides r*sin(pitch) behind it. At 35 degrees the rear spring, carrying most
of the bike, pushed up about 6 units behind the tyre: roughly 290,000 of
nose-up torque, twice the gravity torque the wheelie hold balances against.
Wheelies were levered past their balance point by geometry.

`BMX.DiscContact` models the tyre as a disc in the wheel's plane and finds its
lowest point toward the ground. It reproduces the ray exactly on the level and
under pure lean and differs only under pitch. The client draws the wheels from
the same function, so they are drawn where the simulation has them.

**How it feels has not been tuned by a rider** (players ride it, nobody has recorded a pass over
the values in docs/TUNING.md); that is phase 7 and it is the only thing a harness cannot answer.

The harness in phase 5 is what makes that split workable: correctness runs
headless and continuously on a server with no graphics hardware, so the only
thing a human client is needed for is feel. See `lua/bmx/sv_test.lua` for what
it can and cannot see.

### Per-bike physics, and the option that was not on the list

A bike entry in `sh_bikes.lua` can carry a `physics` table of config overrides,
grouped exactly as `BMX.Config` is. Anything omitted comes from the base.

This section used to describe a choice between two options:

- **Thread a `cfg` table through every function** in `sv_wheel`, `sv_balance`,
  `sv_air` and `sv_physics`. Explicit, no global state, touches every signature.
- **Swap `BMX.Config` to point at the active bike's table for the duration of
  its substep.** Two lines, safe because `PhysicsStep` is never re-entrant, and
  a form of global mutation that will surprise the next reader.

There is a third that is better than both, and it was invisible until someone
listed the call sites: **every function in the simulation that needs the config
already receives the entity.** So the config does not have to be threaded from
anywhere or stashed in a global for a while -- it can travel with the bike it
belongs to. `ENT:Cfg()` resolves it, `PhysicsStep` resolves it once per substep
and passes it down the hot path, and the cold paths ask the entity directly.

That keeps the explicitness of the first option and most of the brevity of the
second, and it has a property neither has: at any point in a stack trace, the
config in scope provably belongs to the bike in scope.

**A bike with no overrides shares `BMX.Config` by reference.** No copy, no
merge, and live convar tuning reaches it for free. A bike WITH overrides gets a
merged copy, cached against `BMX.ConfigRevision`, which `ApplyConVars` bumps
only when a convar has actually moved -- so tuning still reaches every bike on
the next tick without rebuilding tables twenty times a second for nothing.

**Overrides are validated at registration**, against the real config, and a key
that does not exist is a loud error. That check is the entire reason this field
did not exist for six phases: a `physics = {}` that silently does nothing is
worse than no field at all, and the only difference between the two is whether
it validates.

Two things fell out of doing it. `init.lua` had a file-scope
`local C = BMX.Config`, which bound the base table once at LOAD time -- so an
override could never have reached the hull, the mass or the wheel mounts however
much was threaded through everything else. And a bike registered *after* load
never got an entity class at all, because the pass that derives `bmx_<id>` runs
once on a timer and anything later joined a queue that had already been drained.

## 8. Content and licensing

The stock bike ships no model file. Its model is BUILT, in code:
`bmx/cl_bikegeo.lua` makes a mid-school street BMX at real dimensions as
triangles (swept and lathed tubes, extruded plates, lofted saddle and cranks:
~75k triangles), `bmx/cl_bikemesh.lua` turns it into IMeshes once per bike size
(in a coroutine, a few ms a frame; the simple bike stands in meanwhile), makes
its VertexLitGeneric materials over render-target textures (white base, flat
normal map for Phong, a fixed HL2 reflection cubemap, each vehicle's frame
graphic and tyre lettering drawn at runtime from `bmx/cl_livery.lua`), and lights it. `cl_init.lua`'s `DrawDetailed`
places each rigid part -- frame, fork, bars, both wheels, cranks, two pedals --
by one matrix read off a point map, so the tricks (whip, barspin, turndown)
compose exactly the rotations the simple bike uses, and the rider's hands and
feet come from the same maps. The frame is rigid, so it is pitched about the
rear axle until its front dropouts meet the front wheel: the rear wheel is
exactly where the simulation has it, the front within a fraction of a unit.

Three things about drawing IMeshes in GMod that cost an evening each:
an IMesh is not lit by the engine (engine lighting is suppressed and an
ambient cube sampled with `render.ComputeLighting` along the six axes is set,
plus one directional light from the bright side); a local light given without
its falloff terms divides by zero and turns everything flat full-bright; and
Source's front faces are wound the other way from the builder's right-handed
convention, so the converter swaps each triangle's last two vertices (with
`$nocull` the model looked fine and drew every back face too).

The simple bike -- camera-facing beams, XQM cylinders and spheres, the stays
and fork running to where the wheels actually are -- remains as
`bmx_bike_model 0` and as what `bmx_debug` draws: it shows exactly where the
simulation has its wheels, the debugging property the old placeholder (a
Hunter plate with wheel rings) was kept for. Zero content dependencies, clone
and ride.

A real model needs: a frame, a fork that steers with the front wheel, two
wheels, and cranks. `frameOffset` / `frameAngles` align it against the axle
line, which is where the entity origin sits.

**Every spawn-menu entry has a picture of itself** (`materials/entities/<class>.png`,
128x128): the vehicles, every park piece in every variant and size, the rack, the
filmer camera and the weapons. Nobody should have to pick "Bowl corner, Mid (M)"
from its name. The pictures are renders of the real thing in game, not drawings.
`tools/icons/` spawns each one on a test server, the client draws it through its
own `Draw`, and the difference between a black and a white shot is the matte. The
sizes and variants of a park shape share one camera, so S looks smaller than L and
Tall looks taller than Low. `tests/test_spawn_icons.lua` fails for an entry with no
picture, and for a picture with no entry. `tools/icons/README.md` says how to shoot
one.

**Ripped assets do not go in a public repository.** A GTA 5 BMX model, or
anything extracted from another game, is the fastest way to have the repository
taken down. Original, CC0 or CC BY 4.0 only (owner decision 2026-10-08, G20),
licensed separately from the code and stated explicitly: every third-party piece
needs a row in `CREDITS.md` with its author, source and licence, and CC BY work is
credited on the Workshop page too.

**That includes audio, and audio is where the temptation is worst**, because a
sound file is small, easy to extract and feels less like theft than a model.
It is not: a Workshop item with lifted game audio gets the item removed and the
account warned, and the repository behind it follows.

So the addon's sounds are COMPUTED: `tools/sound/make_sounds.py` works each one out
from the physics of the thing it is and writes the same bytes every time, so they are
original work (`sound/bmx/LICENSE.txt`). `tools/sound/check_sounds.py` measures them
(clipping, offset, a loop's seam, loudness) and draws them. Three entries of
`sh_sound.lua` are still base-game paths (the wind, a splash, the puff of a colour
change). The suite walks every entry to prove the file is really there, because a
wrong path is silent for the player and noisy in their console. Any recorded audio
would follow the model's rules: CC0 or CC BY 4.0, a stated licence, separate from the
code.

**What a surface sounds like** is asked where the sound is made. A landing is the
server's one-shot, so it reads the material the wheel's own trace found
(`wheel.groundMat`); a skid and a grind are the client's loops, so the client looks,
with one short trace, when they start. A park piece goes by its shape id: its base
model is a stock cube and the material is the cube's.

**What a ride does to the ground** (`sh_effects.lua`, `cl_effects.lua`): tyre marks, dust,
the puff of a hard landing, the scatter of a crash. The client makes them from what it
already has: drawing a wheel traces the ground for it, and `axlePos` keeps what that
trace found (`ent.wheelContacts[i]`: the contact point, normal, material and entity), so
the effects trace nothing and a vehicle nobody draws leaves nothing. The server adds two
things only it knows: which wheels are sliding (`GetSkidWheels`, a bit each in the order
of the wheel list) and that a landing or a crash happened (`bmx_effect`, unreliable, to
the PVS). The marks are the addon's own ring of 256 quads and not map decals, faded over
12 s; 160 particles at most are alive at once; nothing is made or drawn past 1500 units;
`bmx_effects 0` turns it all off. A drawer of your own passes the wheel's index as
`axlePos`'s last argument to get marks and dust. `tools/bike/export_effects.lua` and
`effects_sheet.py` draw them offline.
