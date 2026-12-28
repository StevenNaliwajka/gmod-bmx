include("shared.lua")

--[[--------------------------------------------------------------------------
    entities/bmx_base/cl_init.lua

    Drawing. Two things are worth knowing before editing this file.

    1. WHEEL POSITION IS NOT NETWORKED. The client re-runs the same downward
       trace the server's suspension uses and places the wheel from the result.
       Two traces per bike per frame is far cheaper than networking two floats
       at physics rate, and it is exactly right on every client because the
       world geometry is identical on both ends.

    2. THE WHEELS ARE DRAWN PROCEDURALLY until a bike supplies a wheelModel.
       That is not laziness dressed up: seeing the ring the simulation thinks it
       is rolling on is the single most useful debugging aid this addon has. If
       the bike is behaving oddly, look at where the wheels are. They turn red
       when the trace finds no ground.
----------------------------------------------------------------------------]]

local TYRE_SEGMENTS = 48
local SPOKES        = 12

local COL_TYRE   = Color(24, 24, 27)
local COL_TREAD  = Color(58, 58, 62)
local COL_RIM    = Color(190, 194, 202)
local COL_SPOKE  = Color(160, 165, 175)
local COL_PART   = Color(34, 34, 38)       -- bars, cranks, seat, fork crown
local COL_CHROME = Color(200, 204, 212)
local COL_AIR    = Color(235, 90, 60)
local COL_SPRING = Color(230, 120, 20)     -- a shock's coil, unless its model paints it

-- Big enough for the frame, the bars and a rider, in chassis units at the
-- stock wheelbase; scaled per bike. Without it the engine culls the drawing
-- by the hidden model's bounds, and the bike vanishes at the edge of the view.
local BOUNDS_MIN, BOUNDS_MAX = Vector(-36, -18, -14), Vector(36, 18, 72)

-- THE TIME A DRAW MOVES THINGS ON BY: this frame's, the first time the vehicle is
-- drawn in it, and none after. A bike in view of a water reflection, a mirror or a
-- camera screen is drawn two or three times a frame, and each pass spun the wheels,
-- turned the cranks (so the rider pedalled faster) and blended the tricks and poses
-- again: two or three times too fast. (cl_rider.lua guards the rider the same way.)
function BMX.DrawDT(ent)
    local frame = FrameNumber and FrameNumber()
    if not frame then return FrameTime() end
    if ent.bmxDrawFrame == frame then return 0 end
    ent.bmxDrawFrame = frame
    return FrameTime()
end

function ENT:Initialize()
    self.spinAngle  = 0
    self.crankAngle = 0
    -- (A one-wheeled vehicle's wheelbase is nothing, G13: never smaller than a third.)
    local k = math.max(self:Cfg().Wheel.wheelbase / 39, 0.34)
    self:SetRenderBounds(BOUNDS_MIN * k, BOUNDS_MAX * k)
end

--------------------------------------------------------------------------
-- ROTATIONS FOR THE TRICKS: a tailwhip swings the frame about the steer axis,
-- a barspin turns the bars about it, a tabletop lays the whole bike over.
-- Rodrigues, right-handed, so the three agree with each other.
--------------------------------------------------------------------------
-- (In numbers, one Vector made: v * c + axis x v * s + axis * (axis . v) * (1 - c). Drawing
-- a bike calls this dozens of times a frame, and every Vector made is one more the
-- collector looks at in its one long step: tests/lib/udcount.lua.)
local function rotVec(v, axis, ang)
    if ang == 0 then return v end
    local c, s = math.cos(ang), math.sin(ang)
    local x, y, z = v:Unpack()
    local ax, ay, az = axis:Unpack()
    local k = (ax * x + ay * y + az * z) * (1 - c)
    return Vector(x * c + (ay * z - az * y) * s + ax * k, y * c + (az * x - ax * z) * s + ay * k,
        z * c + (ax * y - ay * x) * s + az * k)
end

-- `p`, turned about `axis` through `from`, `from` itself put at `to`.
local function turnTo(p, from, axis, ang, to)
    local x, y, z = p:Unpack()
    local ox, oy, oz = from:Unpack()
    local tx, ty, tz = to:Unpack()
    x, y, z = x - ox, y - oy, z - oz
    if ang == 0 then return Vector(tx + x, ty + y, tz + z) end
    local c, s = math.cos(ang), math.sin(ang)
    local ax, ay, az = axis:Unpack()
    local k = (ax * x + ay * y + az * z) * (1 - c)
    return Vector(tx + (x * c + (ay * z - az * y) * s + ax * k), ty + (y * c + (az * x - ax * z) * s + ay * k),
        tz + (z * c + (ax * y - ay * x) * s + az * k))
end
local function rotAbout(p, origin, axis, ang)
    if ang == 0 then return p end
    return turnTo(p, origin, axis, ang, origin)
end

-- The signed short way from `cur` to `target` (both radians mod a turn),
-- closed at `rate` a second: the drawn part follows the networked angle, which
-- arrives a byte at a time, without jumping.
local function approachAngle(cur, target, rate, dt)
    local d = (target - cur + math.pi) % (math.pi * 2) - math.pi
    if math.abs(d) < 1e-4 then return target end
    return cur + d * math.min(1, rate * dt)
end
local TRICK_FOLLOW = 40     -- 1/s

--------------------------------------------------------------------------
-- Where a wheel's axle is in world space right now, and whether it found
-- ground. Same geometry as Wheel:Simulate, forces omitted.
--
-- `i`, the wheel's place in the vehicle's wheel list: what this wheel is standing on is
-- kept in ent.wheelContacts[i] (the tyre's contact point, the surface's normal, material
-- and entity, and when), for the tyre marks and the dust (cl_effects.lua). They cost no
-- trace of their own.
--------------------------------------------------------------------------
--
-- `ent`, not `self`: this is a plain local function, not a method, so there is
-- no `self` in scope. It used to read `self:Cfg()`, which is a nil index on
-- every frame of every bike on every client -- so the wheels, the fork and the
-- one debugging aid this file exists for never drew once. The headless suite
-- cannot see it (a dedicated server never calls Draw); tests/test_client.lua
-- can, because it runs this file.
local function axlePos(ent, mountLocal, radius, i)
    local WC     = ent:Cfg().Wheel
    local maxLen = BMX.WheelReach(WC)
    local down   = ent:GetUp()
    down:Mul(-1)
    local mount  = ent:LocalToWorld(mountLocal)

    local tr = util.TraceLine({
        start  = mount,
        endpos = mount + down * maxLen,
        filter = { ent, ent:GetPod(), ent:GetDriver() },
        mask   = MASK_SOLID,
    })

    -- The same disc geometry the server's suspension uses (BMX.DiscContact),
    -- so a wheel is drawn where the simulation thinks it is: the whole value of
    -- drawing them procedurally.
    local s, touch
    if tr.Hit then
        s, touch = BMX.DiscContact(mount, down, ent:GetRight(), maxLen * tr.Fraction,
            tr.HitNormal, radius or WC.radius)
    end
    local off = not s or s > WC.restLength
    if i then
        local all = ent.wheelContacts
        if not all then all = {} ent.wheelContacts = all end
        local c = all[i]
        if not c then c = {} all[i] = c end
        c.at, c.hit = CurTime(), not off
        c.pos, c.normal, c.mat, c.ent = touch, tr.HitNormal, tr.MatType, tr.Entity
    end
    if off then
        return mount + down * WC.restLength, false
    end
    return mount + down * math.max(s, 0), true
end

--------------------------------------------------------------------------
-- DRAWING PRIMITIVES: real 3D shapes.
--
-- Every tube on the bike is a cylinder -- base Garry's Mod's XQM unit cylinder
-- (12.5 across and 12.5 long, along its own X) scaled to the tube's length
-- and thickness -- in glossy paint, tinted per part. Joints are spheres, the
-- saddle a squashed one, the pedals blocks. One clientside model per shape
-- per bike, drawn many times a frame with a different transform each time.
--
-- This replaces flat camera-facing strips, which is what the whole frame
-- used to be: they read as paper cut-outs next to the real tyre model. They
-- remain as the fallback if the shapes will not load.
--------------------------------------------------------------------------
local PRIM = {
    cyl = { model = "models/xqm/cylinderx1.mdl",               size = 12.5 },
    sph = { model = "models/hunter/misc/sphere025x025.mdl",    size = 12.3625 },
    box = { model = "models/hunter/blocks/cube025x025x025.mdl", size = 12.3125 },
}
BMX.BikePrimitives = PRIM

--------------------------------------------------------------------------
-- MATERIALS BY WHAT THE PART IS, all base Garry's Mod. It was one glossy
-- paint for everything, and a mirror-finish saddle read as plastic, not
-- leather. Each is a light, neutral base, so the colour modulation still
-- tints it.
--------------------------------------------------------------------------
local MAT = {
    paint  = "phoenix_storms/mat/mat_phx_metallic",  -- the frame: metallic paint
    chrome = "phoenix_storms/fender_chrome",         -- post, pegs, spindle: the rims' chrome
    satin  = "phoenix_storms/mat/mat_phx_plastic",   -- bars, fork, cranks: anodised black
    matte  = "models/debug/debugwhite",              -- saddle, grips: leather and rubber
}
BMX.BikeMaterials = MAT

local drawing       -- the bike being drawn, for the shape cache
local BAR_KEYS = { "rHand", "lHand", "rHandA", "rHandB", "lHandA", "lHandB" }   -- (on the bars)

-- THE STAND-IN'S SHAPES, LOADED WHILE JOINING. The first vehicle of a session drew its
-- stand-in from three base-game models nothing had loaded yet, and the tyre model, in
-- four materials: each read from disk and handed to the GPU in that spawn's frames
-- (the session's first spawn was its one frame over 20 ms, 2026-11-08). They are
-- precached at load, and each shape is drawn once in every material it is drawn in,
-- invisibly (no colour, no depth written), a shape a frame a few seconds after joining.
for _, p in pairs(PRIM) do if util.PrecacheModel then util.PrecacheModel(p.model) end end
local warmQueue, warmOne
function BMX.WarmStandIn()
    warmQueue = {}
    for _, kind in ipairs({ "cyl", "sph", "box" }) do
        for _, mt in ipairs({ MAT.paint, MAT.chrome, MAT.satin, MAT.matte }) do
            warmQueue[#warmQueue + 1] = { PRIM[kind].model, mt }
        end
    end
    if BMX.TyreModel then warmQueue[#warmQueue + 1] = { BMX.TyreModel } end
    hook.Add("PostDrawOpaqueRenderables", "BMX.WarmStandIn", warmOne)
end
hook.Add("InitPostEntity", "BMX.WarmStandIn", function() timer.Simple(4, BMX.WarmStandIn) end)
function warmOne(depth, _, sky3d)       -- (not the second argument: cl_effects.lua, TyreMarks)
    if depth or sky3d then return end
    local it = warmQueue and table.remove(warmQueue, 1)
    if not it or not (render.OverrideColorWriteEnable and render.OverrideDepthEnable) then
        warmQueue = nil
        hook.Remove("PostDrawOpaqueRenderables", "BMX.WarmStandIn")
        return
    end
    local m = ClientsideModel(it[1], RENDERGROUP_OPAQUE)
    if not IsValid(m) then return end
    m:SetNoDraw(true)
    if it[2] then m:SetMaterial(it[2]) end
    m:SetPos(EyePos())
    m:SetAngles(Angle(0, 0, 0))
    m:SetupBones()
    render.OverrideColorWriteEnable(true, false)
    render.OverrideDepthEnable(true, false)
    m:DrawModel()
    render.OverrideDepthEnable(false, false)
    render.OverrideColorWriteEnable(false, false)
    m:Remove()
end

local function primModel(kind)
    local ent = drawing
    if not ent then return nil end
    ent.prims = ent.prims or {}
    local m = ent.prims[kind]
    if m and IsValid(m) then return m end
    if m == false and CurTime() < (ent.primRetry or 0) then return nil end
    m = ClientsideModel(PRIM[kind].model, RENDERGROUP_OPAQUE)
    if not IsValid(m) then
        ent.prims[kind] = false
        ent.primRetry = CurTime() + 3
        return nil
    end
    m:SetNoDraw(true)
    ent.prims[kind] = m
    return m
end

-- Which material a part gets, from the colour it is drawn in: the chrome and
-- black-part colours are fixed, so anything else is the frame's paint.
local function roleMaterial(col, override)
    if override then return override end
    if col == COL_CHROME or col == COL_RIM then return MAT.chrome end
    if col == COL_PART then return MAT.satin end
    if col == COL_TYRE or col == COL_TREAD then return MAT.matte end
    return MAT.paint
end

-- One matrix for every shape (EnableMatrix copies it), and the material set only when
-- it changes: the stand-in draws a few dozen shapes a frame, and a fresh Matrix and a
-- material lookup for each were most of its garbage.
local primMat = Matrix()
local function drawPrim(m, pos, ang, scale, col, material)
    local mt = roleMaterial(col, material)
    if m.bmxMat ~= mt then m:SetMaterial(mt) m.bmxMat = mt end
    primMat:SetScale(scale)
    m:EnableMatrix("RenderMultiply", primMat)
    m:SetPos(pos)
    m:SetAngles(ang)
    m:SetupBones()
    render.SetColorModulation(col.r / 255, col.g / 255, col.b / 255)
    m:DrawModel()
    render.SetColorModulation(1, 1, 1)
end

-- A tube from a to b, `width` across.
local function tube(a, b, width, col)
    local d = b - a
    local len = d:Length()
    local m = len > 0.01 and primModel("cyl")
    if not m then
        render.DrawBeam(a, b, width, 0, 1, col)
        return
    end
    local s = PRIM.cyl.size
    drawPrim(m, (a + b) * 0.5, d:Angle(), Vector(len / s, width / s, width / s), col)
end

-- A ball, `dia` across: where tubes meet, so a joint is round and not a gap.
local function joint(p, dia, col)
    local m = primModel("sph")
    if not m then return end
    local s = dia / PRIM.sph.size
    drawPrim(m, p, Angle(0, 0, 0), Vector(s, s, s), col)
end

-- A box or an ellipsoid, centred on `p`, `dims` long/wide/tall in `ang`.
local function solid(kind, p, ang, dims, col, material)
    local m = primModel(kind)
    if not m then
        render.DrawBox(p, ang, dims * -0.5, dims * 0.5, col)
        return
    end
    drawPrim(m, p, ang, dims / PRIM[kind].size, col, material)
end

-- A circle in the plane spanned by e1/e2, as a closed chain of beams. Each
-- segment is stretched past its ends by half the beam's width: camera-facing
-- beams meet at a corner with a notch between them, and on a thick ring those
-- notches were the holes that made a tyre look like a row of squares.
local function ring(center, e1, e2, radius, width, col, segments)
    local prev
    for i = 0, segments do
        local t = (i / segments) * math.pi * 2
        local p = center + (e1 * math.cos(t) + e2 * math.sin(t)) * radius
        if prev then
            local d = (p - prev):GetNormalized() * (width * 0.5)
            tube(prev - d, p + d, width, col)
        end
        prev = p
    end
end

--------------------------------------------------------------------------
-- THE TYRE MODEL. A real, round tyre from base Garry's Mod (Phoenix Storms'
-- moped tyre: black tread and sidewall on a chrome rim), so there is still no
-- content dependency and nothing from another game.
--
-- It replaces a tyre drawn as a ring of camera-facing beams, which is what a
-- rider on the server saw as "a few squares": each segment is a flat quad
-- turned to face the viewer, so from anywhere but side-on the ring came apart
-- into tiles. Measured on the live server: 38.4 across and 7.3 thick, axle on
-- the model's Z, origin on one face with the centre 4.37 up it.
--------------------------------------------------------------------------
local TYRE_MODEL   = BMX.TyreModel
local TYRE_RADIUS  = 19.19          -- model units
local TYRE_CENTREZ = 4.37           -- model units, along the axle
local TYRE_THIN    = 0.62           -- BMX tyres are narrower than a moped's

-- One clientside model per wheel, made on first draw and removed with the
-- bike. nil if the model will not load, and the beam drawing takes over.
--
-- NOT GATED ON util.IsValidModel, and a failure is RETRIED. The first version
-- asked IsValidModel first and cached a failure forever, and on a real client
-- the riders saw the beam fallback -- "a bunch of black squares" with spokes
-- turning inside a tyre that did not -- which is what a model that never
-- loaded looks like. The server now precaches the model (sh_bikes.lua) so
-- every client has it, the create is simply attempted, and a failure is tried
-- again a few seconds later rather than never, and reported once.
local RETRY = 3
local warned = false

local function tyreModel(ent, key, radius)
    ent.tyres = ent.tyres or {}
    local t = ent.tyres[key]
    if t and IsValid(t) then return t end
    if t == false and CurTime() < (ent.tyreRetry or 0) then return nil end

    local m = ClientsideModel(TYRE_MODEL, RENDERGROUP_OPAQUE)
    if not IsValid(m) then
        ent.tyres[key] = false
        ent.tyreRetry = CurTime() + RETRY
        if not warned then
            warned = true
            MsgN("[BMX] tyre model " .. TYRE_MODEL .. " did not load; drawing tyres instead")
        end
        return nil
    end
    m:SetNoDraw(true)
    local s = radius / TYRE_RADIUS
    local mat = Matrix()
    mat:Scale(Vector(s, s, s * TYRE_THIN))
    m:EnableMatrix("RenderMultiply", mat)
    m.bmxScale = s
    ent.tyres[key] = m
    return m
end

--------------------------------------------------------------------------
-- A wheel: tyre, rim, spokes, hub, and BMX pegs. The spokes carry the spin,
-- which is what makes speed legible at a glance.
--
-- The tyre turns red when its trace finds no ground, but only with bmx_debug
-- on. It used to be always, which was a debugging aid when the bike was a
-- plate with rings around it and reads as a glitch on something that looks
-- like a bike.
--------------------------------------------------------------------------
local function drawWheel(ent, key, center, axleDir, spin, radius, grounded, debug, lod)
    -- Any orthonormal basis spanning the wheel's plane. Angle():Up()/:Right()
    -- of the axle direction gives one for free.
    local a  = axleDir:Angle()
    local e1 = a:Up()
    local e2 = a:Right()

    local tyreW = radius * 0.24
    local model = tyreModel(ent, key, radius)
    if model and not (debug and not grounded) then
        -- Forward turns with the spin, up is the axle: the tyre rolls.
        local fwd = e1 * math.cos(spin) + e2 * math.sin(spin)
        local s = model.bmxScale
        model:SetPos(center - axleDir * (TYRE_CENTREZ * s * TYRE_THIN))
        model:SetAngles(fwd:AngleEx(axleDir))
        model:SetupBones()
        model:DrawModel()
    else
        -- The beam tyre: the fallback, and bmx_debug's red "no ground" tyre.
        local col = (debug and not grounded) and COL_AIR or COL_TYRE
        ring(center, e1, e2, radius - tyreW * 0.5, tyreW, col, TYRE_SEGMENTS)
        ring(center, e1, e2, radius - tyreW - 0.3, 0.7, COL_RIM, TYRE_SEGMENTS)
        -- Tread blocks, which turn with the wheel: a plain black ring looks
        -- the same at any spin, so without these the tyre read as stationary
        -- while the spokes inside it went round.
        for i = 0, 15 do
            local t = spin + (i / 16) * math.pi * 2
            local dir = e1 * math.cos(t) + e2 * math.sin(t)
            local tang = e1 * -math.sin(t) + e2 * math.cos(t)
            local at = center + dir * (radius - tyreW * 0.15)
            tube(at - tang * 0.5, at + tang * 0.5, tyreW * 0.55, COL_TREAD)
        end
    end

    -- Spokes only on the beam tyre: the model has its own chrome face, and
    -- lines drawn through it would read as scratches rather than spokes.
    if not model or (debug and not grounded) then
        local rim = radius - tyreW - 0.4
        for i = 0, SPOKES - 1 do
            local t = spin + (i / SPOKES) * math.pi * 2
            local p = center + (e1 * math.cos(t) + e2 * math.sin(t)) * rim
            render.DrawLine(center, p, COL_SPOKE, true)
        end
    end

    -- Hub and pegs: the pegs are the one part a BMX has that nothing else does.
    if (lod or 0) >= 2 then return end
    tube(center - axleDir * 2.2, center + axleDir * 2.2, 1.6, COL_CHROME)
    tube(center + axleDir * 2.4, center + axleDir * 6.0, 1.3, COL_CHROME)
    tube(center - axleDir * 2.4, center - axleDir * 6.0, 1.3, COL_CHROME)
end

--------------------------------------------------------------------------
-- How far each wheel has turned, per wheel, from what the client already has.
--
-- A tyre on the ground rolls at the bike's FORWARD speed (signed: backwards
-- is backwards). Off the ground nothing drives it, so it keeps its own spin
-- and winds down slowly on its bearings; on its side, the tyre scrubs the
-- ground and stops quickly. This used to be one angle for both wheels driven
-- by the bike's speed MAGNITUDE, so a crashed bike tumbling along, or falling,
-- spun its wheels as if it were being ridden, and they never stopped while
-- it was moving at all.
--------------------------------------------------------------------------
local BEARING_DRAG = 0.5     -- 1/s, a free wheel in the air
local SCRUB        = 6.0     -- 1/s, a wheel lying against the ground

function ENT:WheelSpin(key, grounded, fallen, dt)
    self.spin = self.spin or {}
    local w = self.spin[key] or { angle = 0, rate = 0 }
    self.spin[key] = w

    local r = self:Cfg().Wheel.radius
    if grounded and not fallen then
        w.rate = self:GetVelocity():Dot(self:GetForward()) / r
    else
        w.rate = w.rate * math.exp(-(fallen and SCRUB or BEARING_DRAG) * dt)
    end
    w.angle = w.angle + w.rate * dt
    return w.angle
end

--------------------------------------------------------------------------
-- The frame, in chassis space.
--
-- Points are in inches, which Source units are, on a stock 20-inch BMX with a
-- 39-unit wheelbase, measured from the design axle line. They scale with the
-- bike's own wheelbase, so a per-bike physics override that makes the bike
-- bigger draws a bigger bike. The two axles are NOT in this table: the stays
-- and the fork run to where the wheels actually are, so the frame stays
-- attached to them as the suspension (the rider's legs) works.
--------------------------------------------------------------------------
local FRAME = {
    bb     = Vector(-4.5, 0,  2.5),    -- bottom bracket: pedals clear the ground
                                        -- even at full travel
    seatJ  = Vector(-9.5, 0, 14.0),    -- where the top tube meets the seat tube
    seat   = Vector(-10.5, 0, 18.5),   -- top of the seat post
    headT  = Vector(12.5, 0, 17.5),    -- head tube, top
    headB  = Vector(14.5, 0, 10.5),    -- head tube, bottom
    bars   = Vector(10.5, 0, 26.0),    -- bar centre (BMX bars are tall and swept back)
}
--------------------------------------------------------------------------
-- THE BARS AND THE BRAKE CABLE (G01).
--
-- The competitor's addon shipped a bug where the right brake cable stayed
-- behind on the frame while the bars turned: a vertex weighted to the wrong
-- bone. Drawn from the steer angle there is no bone to get wrong, but the same
-- failure is still possible in a subtler form -- a cable computed from the
-- wrong transform -- so the geometry is pure functions of the steer angle and
-- tests/test_cable.lua checks, at +-90 degrees and through a full barspin, that
-- the cable's bar end is still on the bar and its frame ends have not moved.
--
-- The bars turn about the head tube: their offset from it is re-expressed
-- along the STEERED forward. `d` is the bar centre's offset from the head tube
-- top in the bike's frame (already scaled by k).
--------------------------------------------------------------------------
function BMX.SteeredBars(headT, fwd, right, up, steer, d, k)
    local c, s = math.cos(steer), math.sin(steer)
    local sf   = fwd * c + right * s
    local axle = sf:Cross(up)
    axle:Normalize()
    local barsC = headT + sf * d:Dot(fwd) + up * d:Dot(up)
    return {
        fwd = sf, axle = axle, barsC = barsC,
        barL = barsC - axle * (11 * k), barR = barsC + axle * (11 * k),
        stemTop = headT + up * (3 * k),
    }
end

-- A quadratic Bezier through three points, as `n + 1` points.
local function bezier(a, c, b, n)
    local pts = {}
    local ax, ay, az = a:Unpack()
    local cx, cy, cz = c:Unpack()
    local bx, by, bz = b:Unpack()
    for i = 0, n do
        local t = i / n
        local u = 1 - t
        local wa, wc, wb = u * u, 2 * u * t, t * t
        pts[#pts + 1] = Vector(ax * wa + cx * wc + bx * wb, ay * wa + cy * wc + by * wb, az * wa + cz * wc + bz * wb)
    end
    return pts
end

-- THE BRAKE CABLE, with a gyro detangler. A BMX with a rear brake and bars that
-- spin all the way round needs one: the cable runs from the lever to a plate
-- under the stem that is part of the FRAME and does not turn, and on from there
-- along the top tube to the brake. The lever end follows the bars; the gyro and
-- the brake end are fixed to the frame; the span between the lever and the gyro
-- is a loop with slack. Because the lever turns about the head tube axis and
-- the gyro sits ON it, their distance is the same at every steer angle, so the
-- slack is the same too: nothing stretches and nothing winds up, at +-90 or
-- through any number of barspins.
--
-- `bars` is BMX.SteeredBars; `brake` is the frame-side stop. Returns the lever,
-- gyro and brake points and the two polylines (`bar`: lever to gyro, `frame`:
-- gyro to brake).
function BMX.BrakeCable(bars, headT, up, brake, k, segments)
    segments = segments or 8
    local lever = bars.barR + bars.axle * (0.6 * k) + bars.fwd * (1.6 * k)
    local gyro  = headT + up * (2.2 * k)

    -- The loop hangs: its control point sags below the straight line in
    -- proportion to how far the ends are apart, which is constant (above).
    local slack = 0.25 * lever:Distance(gyro)
    local c1 = (lever + gyro) * 0.5 - up * slack
    -- Along the top tube, bowed a little up and out of the frame's way.
    local c2 = (gyro + brake) * 0.5 + up * (1.2 * k)

    return {
        lever = lever, gyro = gyro, brake = brake,
        bar   = bezier(lever, c1, gyro, segments),
        frame = bezier(gyro, c2, brake, segments),
    }
end

-- Three short lines: a part's own forward (red), right (green) and up (blue).
-- bmx_debug 2: a mis-weighted or mis-parented part has the wrong axes, and that
-- is visible in one screenshot.
local function axes(pos, f, r, u, len)
    render.DrawLine(pos, pos + f * len, Color(255, 60, 60), true)
    render.DrawLine(pos, pos + r * len, Color(60, 255, 60), true)
    render.DrawLine(pos, pos + u * len, Color(80, 120, 255), true)
end

--------------------------------------------------------------------------
-- LEVEL OF DETAIL. A bike is ~55 model draws and 2 ground traces a frame,
-- every frame, at any distance -- eight riders in view is ~440 draws for
-- bikes that past a street's width are a few pixels across. So by distance
-- from the eye:
--
--   0  near   everything
--   1  mid    the chainring in 6 pieces not 16; no joint balls, no chain,
--             no pedal blocks or spindle: all under a few pixels there
--   (a motorbike's coiled shock spring is drawn with fewer rings past 350, and
--    not at all past mid)
--   2  far    frame, fork, bars, saddle and tyres; the wheels drawn where
--             they sit at rest instead of traced to the ground (the two
--             traces are most of what a far bike costs)
--
-- bmx_lod_scale stretches both distances (2 = twice as far); 0 turns LOD
-- off. The rider's hand and foot targets are worked out at every level:
-- only what is DRAWN changes, never where the rider's limbs go.
--------------------------------------------------------------------------
local LOD_MID, LOD_FAR = 900, 2500
local SPRING_NEAR = 350     -- a shock's coil in full detail this near (DrawDetailed)

-- A shock's body, shaft and coil as meshes, in the shock's own frame (x along it from
-- the frame end, y and z across: dir, e1, e2 in DrawDetailed), built at the first length
-- it is seen at and kept for the layout (weak: a rebuilt model's old layout lets them go).
-- `far` is the coil's lighter build.
local shockCache = setmetatable({}, { __mode = "k" })
local function shockMeshes(shock, r, L, far)
    local c = shockCache[shock]
    if not c then c = { L = L } shockCache[shock] = c end
    local key = far and "far" or "near"
    local sm = c[key]
    if sm then return sm end
    local L0 = c.L
    local function P(x, y, z) return Vector(x, y, z) end
    local turns, n, sides = 7, 70, 5
    if far then n, sides = 42, 4 end
    local pts = {}
    for i = 0, n do
        local t = i / n
        local an = t * turns * math.pi * 2
        pts[#pts + 1] = P(L0 * (0.12 + 0.8 * t), math.cos(an) * r * 1.45, math.sin(an) * r * 1.45)
    end
    sm = {
        L = L0,
        body = c.body or BMX.BikeMesh.TubeMesh({ P(0, 0, 0), P(L0 * 0.55, 0, 0) }, r, 12),
        shaft = c.shaft or BMX.BikeMesh.TubeMesh({ P(L0 * 0.5, 0, 0), P(L0, 0, 0) }, r * 0.45, 10),
        spring = BMX.BikeMesh.TubeMesh(pts, r * 0.22, sides),
    }
    c.body, c.shaft = sm.body, sm.shaft
    c[key] = sm
    return sm
end
local lodScale = CreateClientConVar("bmx_lod_scale", "1", true, false,
    "BMX bike detail by distance: 1 normal, 2 = full detail twice as far, 0 = always full.")

-- THE STAND-IN, CHEAPER. While a vehicle's model is still being built it is drawn from
-- shapes, a clientside prop per tube and joint: 67 draws a frame for a BMX up close,
-- dearer than the finished model (a dozen meshes). For those few frames it is drawn at
-- the middle detail (20 draws: no joint balls, spokes or rings), which is what it looks
-- like from across the street anyway. Only while a model is on its way: a vehicle with
-- no model to build (or one whose build has given up, 10 s on) keeps its full detail.
local STANDIN_FOR = 10
function BMX.StandingIn(ent)
    local BM = BMX.BikeMesh
    if not (BM and BM.Enabled()) then return false end
    local bike = ent.Bike and ent:Bike()
    if not bike or not bike.look or bike.hasModel or bike.wheelModel then return false end
    if ent.bmxDrawnModel and not ent.bmxDrawnModel.cleared then return false end
    -- Ready is read off the vehicle's memo of its model (BikeMesh.Remembered, which every
    -- lookup of it sets): asking for the model here would be one more ask a frame, and
    -- an ask advances the build.
    local memo = ent.bmxModelMemo
    if memo and memo.model and not memo.model.cleared and memo.rev == BMX.ConfigRevision then
        ent.bmxStandInAt = nil
        return false
    end
    local now = RealTime()
    ent.bmxStandInAt = ent.bmxStandInAt or now
    return now - ent.bmxStandInAt < STANDIN_FOR
end

function BMX.BikeLOD(ent)
    local k = lodScale:GetFloat()
    if k <= 0 then return 0 end
    local d = EyePos():Distance(ent:GetPos())
    if d > LOD_FAR * k then return 2 end
    if d > LOD_MID * k then return 1 end
    return 0
end

local CRANK   = 6.8     -- 170 mm cranks
local Q       = 3.4     -- half the distance between the pedals
local RING    = 3.8     -- chainring radius
local COG     = 1.3     -- rear cog radius
local CHAINY  = -2.3    -- the drive side is the RIGHT, which is -Y in Source
local GRIP_IN, GRIP_OUT = 11, 14.5   -- the grips, along the bar from its centre

--------------------------------------------------------------------------
-- THE DETAILED BIKE (bmx/cl_bikegeo.lua, bmx/cl_bikemesh.lua): a real model
-- in rigid parts, each placed by one matrix.
--
-- The frame is RIGID, as a bike's is. The simple bike bends its stays and
-- fork to wherever the two suspension traces put the axles; a model cannot,
-- so the frame is pitched about the rear axle until its front axle points
-- at the front wheel's: both wheels then sit on their dropouts, the rear one
-- exactly where the simulation has it and the front one within a fraction of
-- a unit. The fork turns about the real (raked) head tube axis.
--
-- Every group is placed by a POINT MAP -- a function taking model space to
-- world -- and its matrix read off the map, so the tricks compose the same
-- rotations the simple bike uses (whip about the head tube, barspin, the
-- turndown about the stem) without a second copy of the maths. The rider's
-- hand and foot targets are taken from the same maps.
--------------------------------------------------------------------------
local Y_AXIS = Vector(0, 1, 0)

-- (The four points asked of a map, one of each for every map: a map reads its point and
-- never keeps it.)
local AT_0, AT_X, AT_Y, AT_Z = Vector(0, 0, 0), Vector(1, 0, 0), Vector(0, 1, 0), Vector(0, 0, 1)
local function matFromMap(f)
    local o, ex, ey, ez = f(AT_0), f(AT_X), f(AT_Y), f(AT_Z)
    ex:Sub(o) ey:Sub(o) ez:Sub(o)
    return BMX.BikeMesh.Matrix(o, ex, ey, ez), o
end

-- A wheel's matrix: the carrying part's axes, turned by the spin about its
-- axle (+y, left). Positive spin rolls the top of the wheel forward.
local function wheelMat(map, centre, spin)
    local o, ex, ey, ez = map(centre), map(centre + AT_X), map(centre + AT_Y), map(centre + AT_Z)
    ex:Sub(o) ey:Sub(o) ez:Sub(o)
    return BMX.BikeMesh.Matrix(o, rotVec(ex, ey, spin), ey, rotVec(ez, ey, spin))
end

-- The bell's lever, flicked when it rings (cl_sound.lua sets bellRungAt): out and
-- back in a tenth of a second, twice, for the ring-ring.
local function bellFlick(t)
    local function one(x) return (x >= 0 and x < 0.11) and math.sin(math.pi * x / 0.11) or 0 end
    return math.max(one(t), 0.85 * one(t - 0.15))
end
BMX.BellFlick = bellFlick

-- What a builder may need beyond its sizes (docs/MODELS.md `extra`): the static sag
-- the frame is drawn lifted by, and the registry's basket box (in chassis space).
function BMX.ModelExtra(bike, C)
    local g = physenv and physenv.GetGravity and physenv.GetGravity():Length() or 600
    local out = { sag = math.Clamp(C.Chassis.mass * g * 0.5 / C.Wheel.spring, 0, C.Wheel.restLength) }
    if bike.basket then
        local b = bike.basket
        out.basket = { mins = { b.mins.x, b.mins.y, b.mins.z }, maxs = { b.maxs.x, b.maxs.y, b.maxs.z } }
    end
    return out
end

-- The built model this vehicle is drawn as (its registry `look`), or nil while it
-- is still being built (a few ms a frame: BMX.BikeMesh.Get) or when it has none.
-- Calling it advances the build, so anything that wants the model ready (the icon
-- and ride studios) can pump it.
-- Is this vehicle's simple bike (drawn while its model builds, and with no model) the
-- stock frame at the stock size round the rider's seat, rather than the stock frame
-- stretched to the wheelbase? For every vehicle longer than the BMX that the bike's own
-- drawing draws (cl_init.lua, below): a stretched cockpit is out of a rider's reach.
function BMX.SimpleAtSeat(ent)
    local bike = ent.Bike and ent:Bike()
    if not bike or bike.drawer or bike.hasModel or (bike.family and bike.family ~= "bike" and bike.family ~= "moto") then return false end
    return ent:Cfg().Wheel.wheelbase / 39 > 1.1
end

local function bikeModel(bike, C)
    local WC = C.Wheel
    local k = WC.wheelbase / 39
    if bike.look == "bmx" then
        return BMX.BikeMesh.Get(k, WC.radius, bike.look, { barBack = bike.barBack, livery = bike.livery or bike.id })
    end
    return BMX.BikeMesh.Get(k, WC.radius, bike.look, {
        wheelbase = WC.wheelbase, rearRadius = WC.rearRadius, restLength = WC.restLength,
        seat = { C.Chassis.seatOffset.x, C.Chassis.seatOffset.y, C.Chassis.seatOffset.z },
        extra = BMX.ModelExtra(bike, C), livery = bike.livery or bike.id,
    })
end

function BMX.BikeModelFor(ent)
    local bike = ent.Bike and ent:Bike()
    if not bike or bike.hasModel or bike.wheelModel or not bike.look or not BMX.BikeMesh then return nil end
    -- A vehicle with its own drawer asks for its model its own way: the same cache entry.
    if bike.family == "board" and BMX.BoardModel then return BMX.BoardModel(ent) end
    if bike.family == "scooter" and BMX.ScooterModel then return BMX.ScooterModel(ent) end
    if bike.drawer and BMX.OddModel then return BMX.OddModel(ent, ent:Cfg(), false) end
    local C = ent:Cfg()
    return BMX.BikeMesh.Remembered(ent, bike, C, bikeModel, bike, C)
end

-- BUILT WHILE YOU CHOOSE. A vehicle's model was only started when the vehicle was
-- spawned, and its half-second of building (and the first draw of its meshes) was the
-- hitch players felt at every first spawn of a kind ("frames go down the drain whenever
-- I spawn something", 2026-10-08). Building every kind up front costs ~12 MB each of a
-- 32-bit game's memory (~200 MB for all, measured 2026-11-08), so a kind is built when
-- the player POINTS at it: the Q menu's spawn icons (their GetSpawnName) and the /bike
-- and rental menus' buttons (BMXVehicleId) start it the moment the pointer is on them,
-- and keep it going for a few seconds after, so the click finds it built or nearly.
local proxies = {}
local function proxyFor(id)
    local p = proxies[id]
    if p ~= nil then return p or nil end
    local def = BMX.Vehicles and BMX.Vehicles[id]
    -- the skates are worn, not spawned: their model is their own ask (cl_skates.lua)
    if def and def.worn and BMX.Skates and BMX.Skates.Model and id == BMX.Skates.ID then
        p = { worn = true }
        proxies[id] = p
        return p
    end
    if not def or def.worn or not BMX.ConfigFor then proxies[id] = false return nil end
    local C = BMX.ConfigFor(def)
    p = { Bike = function() return def end, Cfg = function() return C end }
    proxies[id] = p
    return p
end
local classToId
function BMX.VehicleIdOfClass(cls)
    if not classToId then
        classToId = {}
        for id in pairs(BMX.Vehicles or {}) do
            local c = BMX.ClassFor(id)
            if c then classToId[c] = id end
        end
    end
    return classToId[cls]
end
local intentId, intentUntil = nil, 0
function BMX.ModelIntent(id)
    intentId, intentUntil = id, RealTime() + 4
end
local function hoveredVehicle()
    local p = vgui and vgui.GetHoveredPanel and vgui.GetHoveredPanel()
    for _ = 1, 4 do
        if not IsValid(p) then return nil end
        if p.BMXVehicleId then return p.BMXVehicleId end
        if p.GetSpawnName then
            local ok, name = pcall(p.GetSpawnName, p)
            local id = ok and isstring(name) and BMX.VehicleIdOfClass(name)
            if id then return id end
        end
        p = p:GetParent()
    end
end
-- ...and warmed (its first draws, nothing written: BikeMesh.Warm) in the world's own 3D
-- pass, which goes on under an open menu: the click finds it ready, not just built.
hook.Add("PostDrawOpaqueRenderables", "BMX.ModelIntentWarm", function(depth, _, sky3d)
    if depth or sky3d or not intentId or RealTime() >= intentUntil then return end
    local BM = BMX.BikeMesh
    if not (BM and BM.Enabled()) then return end
    local px = proxyFor(intentId)
    if px then if px.worn then BMX.Skates.Model() else BMX.BikeModelFor(px) end end
end)
hook.Add("Think", "BMX.ModelIntent", function()
    local BM = BMX.BikeMesh
    if not (BM and BM.Enabled()) then return end
    local id = hoveredVehicle()
    if id then BMX.ModelIntent(id) end
    if intentId and RealTime() < intentUntil then
        local px = proxyFor(intentId)
        if px then
            BM.NoRender(true)
            if px.worn then BMX.Skates.Model() else BMX.BikeModelFor(px) end
            BM.NoRender(false)
        end
    end
end)

-- BUILT BEFORE IT IS SEEN. A model's build only advanced while a bike asking
-- for it was being drawn, so a bike that rode into view -- a rental, the trick
-- bot, a kind nobody had ridden yet -- showed the old simple bike for seconds
-- and then swapped to the built one. Every bike in the world now asks once a
-- frame, drawn or not (BikeMesh.Get advances one build a frame, a few ms, and a
-- ready model is a table lookup).
-- These asks are the LOW-RATE kind (BikeMesh.Background): a vehicle being drawn has
-- its model built first and at the full bmx_bike_build_ms, and one only asked for
-- here is built at half that, nearest first, when no drawn one waits.
local prebuild, nextScan = {}, 0
hook.Add("Think", "BMX.BikeModelPrebuild", function()
    local BM = BMX.BikeMesh
    if not (BM and BM.Enabled()) then return end
    local now = RealTime()
    if now > nextScan then
        nextScan = now + 1
        prebuild = {}
        for _, e in ipairs(ents.GetAll()) do
            if e.IsBMX and e.Cfg and e.Bike then prebuild[#prebuild + 1] = e end
        end
        local eye = EyePos and EyePos()
        if eye and #prebuild > 1 then
            local d = {}
            for _, e in ipairs(prebuild) do d[e] = e:GetPos():DistToSqr(eye) end
            table.sort(prebuild, function(a, b) return d[a] < d[b] end)
        end
    end
    if BM.Background then BM.Background(true) end
    for _, e in ipairs(prebuild) do
        if IsValid(e) then BMX.BikeModelFor(e) end
    end
    if BM.Background then BM.Background(false) end
end)

-- A VEHICLE WITH NO PEDALS (sh_motor.lua Motor.HasPedals): where its footpegs are,
-- { r = Vector, l = Vector }, in model space (the chassis' own, real units), or nil
-- for anything with pedals. The pegs' positions belong to the model (cl_geo_moto.lua
-- BikeGeo.PegsFor), so the stand-in drawing puts them, and the feet, exactly where
-- the built model will; a vehicle the geometry does not know gets them beside the
-- BMX's bottom bracket, where a footpeg would be.
function BMX.PedallessPegs(ent)
    if not (BMX.Motor and BMX.Motor.HasPedals) or BMX.Motor.HasPedals(ent) then return nil end
    local bike = ent:Bike()
    local wb = ent:Cfg().Wheel.wheelbase
    local G = BMX.BikeGeo
    local p = G and G.PegsFor and G.PegsFor(bike.look, wb)
    if p then
        return { r = Vector(p.r[1], p.r[2], p.r[3]), l = Vector(p.l[1], p.l[2], p.l[3]) }
    end
    local k = wb / 39
    return { r = Vector(-4.5 * k, -6, 2.5 * k), l = Vector(-4.5 * k, 6, 2.5 * k) }
end

-- WHERE A MODEL'S GRIPS ARE, for the stand-in drawn while it builds: the right one's inner
-- and outer end in model space (y to the left; the left one is its mirror), at the
-- wheelbase given. The stand-in had the BMX's flat bars wherever the vehicle's own are, up
-- to 9 units off (the road bike's hoods, the fixie's bullhorns, a dirt bike's bars), so
-- when the model was ready the bars jumped and the rider's hands slid after them for a
-- fifth of a second. That is the likely cause of the single frame with a fist 7-8 units
-- off the bar in the GPU gate's 30 fps sweep (city and fixie in every run, the dirt bike
-- in one); the sweep's note now names the drawing the targets came from, to settle it.
-- Only the ones that were 4 units off or more: the rest (the cruiser, the mountain bikes,
-- the e-bikes) are within 3, and further out their arms would search for the grips on the
-- first ridden frame. tests/test_contacts.lua holds each to the model's; a new vehicle that
-- misses by more than 3.5 fails there: put its layout's gripR here.
local STAND_GRIPS = {
    city      = { wb = 52, a = { 12.01, -14.16, 34.29 }, b = { 7.67, -17.29, 34.85 } },
    dirtbike  = { wb = 58, a = { 12.90, -10.90, 35.26 }, b = { 12.90, -15.80, 35.26 } },
    moped     = { wb = 48, a = { 8.00, -9.60, 30.90 }, b = { 8.00, -13.90, 30.90 } },
    -- (forward grips: the bar runs across this far behind the inner end, then forward)
    fixie     = { wb = 44, a = { 14.40, -7.65, 27.08 }, b = { 18.60, -8.25, 28.03 }, back = 4 },
    road      = { wb = 48, a = { 15.47, -7.75, 29.45 }, b = { 18.27, -8.05, 29.77 }, back = 5, drops = true },
    tandem    = { wb = 70, a = { 30.71, -8.38, 22.98 }, b = { 32.91, -8.42, 23.23 }, back = 4 },
}
-- { a = Vector, b = Vector, back = units, drops = bool } for this vehicle's wheelbase, or
-- nil: its stand-in's own bars then.
function BMX.StandInGrips(ent)
    local g = STAND_GRIPS[ent:Bike().id or ent.BikeID or ""]
    if not g then return nil end
    local f = ent:Cfg().Wheel.wheelbase / g.wb
    if not g.at or g.at ~= f then
        g.at = f
        g.out = { a = Vector(g.a[1], g.a[2], g.a[3]) * f, b = Vector(g.b[1], g.b[2], g.b[3]) * f,
                  back = (g.back or 0) * f, drops = g.drops }
    end
    return g.out
end

-- The anchors a model's layout gives (docs/MODELS.md), in model space:
--   headT headB          the steer axis (the fork and the bars turn about it)
--   rear front           the axles, as the model was built
--   bb crank pedalY      the cranks: centre, arm length, the pedal's offset out
--   pegs = { r, l }      instead of pedals: where the feet go (a motorbike)
--   gripR gripL = {A,B}  each grip, inner and outer end, in the bars' space
--   stemTop              the turndown's pivot (default headT)
--   swingPivot           a swingarm: group "swingarm" (and the rear wheel) turns
--                        about this, about the left-right axis, to meet the rear
--                        wheel where the simulation has it
--   forkSlide            a telescopic fork: group "forkLower" (and the front
--                        wheel) slides along the steer axis, up to this far
--                        (without a swingPivot: a hardtail, its frame on the rear axle)
--   shock = { frame, swing, r }  a rear shock drawn between those two points
--                        (`on = "<link group>"`: its rear eye rides that link)
--   links = { { group, pivot, tip }, { ... } }  a four-bar rear end (a twin-link,
--                        a four-bar): two link groups on frame pivots, their tips
--                        on the swingarm, solved exactly (BMX.BikeGeo.FourBar);
--                        linkRange = { lo, hi }: the rear axle's heights it reaches
--   bb2 gripS = { r, l }  a second crankset and the stoker's grips (a tandem)
--   bellPivot bellAxis   the bell lever's hinge (group "bellLever")
--   stand                where the kickstand hangs from
--   cable lever gyro     the BMX's brake-cable loop
local NO_LINKS = {}               -- DrawDetailed's link maps on a bike without links (never written)
function ENT:DrawDetailed(model, S)
    local BM = BMX.BikeMesh
    local k, fwd, up, right = S.k, S.fwd, S.up, S.right
    local half = S.C.Wheel.wheelbase * 0.5
    local lay = model.layout
    local rearA = lay.rear or Vector(-half, 0, 0)
    local frontA = lay.front or Vector(half, 0, 0)

    -- Chassis space, as the simple bike has it (rolled for a tabletop).
    -- (off the vehicle's own matrix, in numbers: the drawing maps some fifty points a frame,
    -- and each was three or four Vectors on the way)
    local liftX, liftY, liftZ = S.lift0:Unpack()
    local e11, e12, e13, e14, e21, e22, e23, e24, e31, e32, e33, e34 = self:GetWorldTransformMatrix():Unpack()
    -- (the body's roll in the same numbers: the player's own bike is drawn a little ahead of
    -- the network's lean whenever it is ridden (BMX.PredictRollOffset), so it is hardly ever
    -- 0, and as Vectors it was two more a point, 130 a frame on a twin-link)
    local roll = S.bodyRoll
    local rc, rs, cx, cy, cz, fx, fy, fz
    if roll ~= 0 then
        rc, rs = math.cos(roll), math.sin(roll)
        cx, cy, cz = S.bodyC:Unpack()
        fx, fy, fz = self:GetForward():Unpack()
    end
    local function at0(m)
        local x, y, z = m:Unpack()
        x, y, z = x + liftX, y + liftY, z + liftZ
        x, y, z = e14 + e11 * x + e12 * y + e13 * z, e24 + e21 * x + e22 * y + e23 * z, e34 + e31 * x + e32 * y + e33 * z
        if roll == 0 then return x, y, z end
        x, y, z = x - cx, y - cy, z - cz            -- (rotAbout, in numbers)
        local d = (fx * x + fy * y + fz * z) * (1 - rc)
        return cx + (x * rc + (fy * z - fz * y) * rs + fx * d), cy + (y * rc + (fz * x - fx * z) * rs + fy * d),
            cz + (z * rc + (fx * y - fy * x) * rs + fz * d)
    end
    local function P0(m) return Vector(at0(m)) end
    -- The map of a frame pitched about its rear axle: a point through P0, then turned by `phi`
    -- about `right`, the rear axle (rA0) going to where the wheel is (rPos).
    local function pitched(rA0, phi, rPos)
        local ox, oy, oz = rA0:Unpack()
        local tx, ty, tz = rPos:Unpack()
        local ax, ay, az = right:Unpack()
        local c, s = math.cos(phi), math.sin(phi)
        return function(m)
            local x, y, z = at0(m)
            x, y, z = x - ox, y - oy, z - oz
            if phi == 0 then return Vector(tx + x, ty + y, tz + z) end
            local d = (ax * x + ay * y + az * z) * (1 - c)
            return Vector(tx + (x * c + (ay * z - az * y) * s + ax * d), ty + (y * c + (az * x - ax * z) * s + ay * d),
                tz + (z * c + (ax * y - ay * x) * s + az * d))
        end
    end
    local function toModel(w)
        if S.bodyRoll ~= 0 then w = rotAbout(w, S.bodyC, self:GetForward(), -S.bodyRoll) end
        return self:WorldToLocal(w) - S.lift0
    end

    -- A RIGID FRAME is pitched to sit on both axles. A SUSPENDED one rides the
    -- chassis and its swingarm and fork take up the difference, as they do. A HARDTAIL
    -- (a fork that slides, no swingarm) is half of each: its rear axle is on the rear
    -- wheel, the fork takes up what the front wheel does that the rear does not, and
    -- the frame is pitched only by what is past the fork's travel.
    local Pf, upF, hardSlide
    if lay.swingPivot then
        Pf, upF = P0, up
    elseif lay.forkSlide then
        local rA0 = P0(rearA)
        local span = frontA - rearA
        local rise = toModel(S.fPos).z - toModel(S.rPos).z - span.z
        local stz = math.max((lay.headT - lay.headB):GetNormalized().z, 0.3)
        hardSlide = math.Clamp(rise / stz, -lay.forkSlide * 0.25, lay.forkSlide)
        local phi = math.asin(math.Clamp((rise - hardSlide * stz) / math.max(span:Length(), 1), -0.7, 0.7))
        local rPos = S.rPos
        Pf = pitched(rA0, phi, rPos)
        upF = rotVec(up, right, phi)
    else
        local rA0, fA0 = P0(rearA), P0(frontA)
        local a, b = fA0 - rA0, S.fPos - S.rPos
        a = a - right * a:Dot(right)
        b = b - right * b:Dot(right)
        local phi = math.atan2(right:Dot(a:Cross(b)), a:Dot(b))
        local rPos = S.rPos
        Pf = pitched(rA0, phi, rPos)
        upF = rotVec(up, right, phi)
    end
    -- Where this drawing puts a chassis point, for the rider to ride it (cl_rider.lua,
    -- BMX.RiderFollowFrame): a compressed suspension lifts the frame off the chassis.
    self.bmxFrameMap = { Pf = Pf, P0 = P0, lift0 = S.lift0,
                         f = self:GetForward(), r = self:GetRight(), u = self:GetUp() }

    local headB = Pf(lay.headB)
    local steerAxis = (Pf(lay.headT) - headB):GetNormalized()
    local stemTop = lay.stemTop or lay.headT
    local function frameMap(m) return rotAbout(Pf(m), headB, steerAxis, S.whipAng) end
    local function forkMap(m) return rotAbout(Pf(m), headB, steerAxis, S.barAng - S.steer) end
    local function barsMap(spin)
        local stem = rotAbout(Pf(stemTop), headB, steerAxis, spin - S.steer)
        local axis = rotVec(right, steerAxis, spin - S.steer)
        return function(m)
            local p = rotAbout(Pf(m), headB, steerAxis, spin - S.steer)
            return S.barsTurn ~= 0 and rotAbout(p, stem, axis, S.barsTurn) or p
        end
    end
    local barsDraw = barsMap(S.barAng + S.barsSpin)

    -- The swingarm, turned about its pivot until the rear axle is at the height the
    -- simulation has the rear wheel.
    local swingMap = frameMap
    local linkMaps = NO_LINKS       -- (a table and closures only for a bike with links: this runs every frame)
    local GEO = BMX.BikeGeo
    if lay.links and #lay.links == 2 and GEO and GEO.FourBar then
        -- A FOUR-BAR: link 1 turned until the axle is where the simulation has it, link
        -- 2 and the rear triangle wherever that puts them, exactly.
        local function turnedAbout(p, a)
            local c, sn = math.cos(a), math.sin(a)
            local at = Vector(0, 0, 0)
            return function(m)
                local dx, dz = m.x - p.x, m.z - p.z
                at:SetUnpacked(p.x + dx * c - dz * sn, m.y, p.z + dx * sn + dz * c)
                return frameMap(at)
            end
        end
        linkMaps = {}
        local A, B = lay.links[1], lay.links[2]
        local want = toModel(S.rPos).z
        if lay.linkRange then want = math.Clamp(want, lay.linkRange[1], lay.linkRange[2]) end
        local d1, d2, ra, ux, uz = GEO.FourBar(A.pivot.x, A.pivot.z, A.tip.x, A.tip.z, B.pivot.x, B.pivot.z,
            B.tip.x, B.tip.z, rearA.x, rearA.z, want, math.rad(80))
        if d1 then
            local c, sn = math.cos(ra), math.sin(ra)
            local t1 = A.tip
            local at = Vector(0, 0, 0)          -- (one for every point: a map never keeps its point)
            swingMap = function(m)
                local dx, dz = m.x - t1.x, m.z - t1.z
                at:SetUnpacked(ux + dx * c - dz * sn, m.y, uz + dx * sn + dz * c)
                return frameMap(at)
            end
            linkMaps[A.group] = turnedAbout(A.pivot, d1)
            linkMaps[B.group] = turnedAbout(B.pivot, d2)
        else
            linkMaps[A.group], linkMaps[B.group] = frameMap, frameMap
        end
    elseif lay.swingPivot then
        local piv = lay.swingPivot
        local rT = toModel(S.rPos)
        local rx, rz = rearA.x - piv.x, rearA.z - piv.z
        local rl = math.sqrt(rx * rx + rz * rz)
        local a0 = math.atan2(rz, rx)
        local v = math.Clamp((rT.z - piv.z) / math.max(rl, 1e-3), -1, 1)
        local a1 = math.asin(v)
        if rx < 0 then a1 = math.pi - a1 end
        local da = math.NormalizeAngle(math.deg(a1 - a0))
        da = math.rad(math.Clamp(da, -35, 35))
        local c, sn = math.cos(da), math.sin(da)
        local at = Vector(0, 0, 0)              -- (one for every point: a map never keeps its point)
        swingMap = function(m)
            local dx, dz = m.x - piv.x, m.z - piv.z
            at:SetUnpacked(piv.x + dx * c - dz * sn, m.y, piv.z + dx * sn + dz * c)
            return frameMap(at)
        end
    end
    self.bmxLockMap = swingMap      -- (a lock is on the stays: cl_lock.lua)
    -- The fork's lower legs, slid up the stanchions to the front wheel.
    local lowerMap = forkMap
    if lay.forkSlide then
        local st = (lay.headT - lay.headB):GetNormalized()
        local d = hardSlide
        if not d then
            d = (toModel(S.fPos).z - frontA.z) / math.max(st.z, 0.3)
            d = math.Clamp(d, -lay.forkSlide * 0.25, lay.forkSlide)
        end
        lowerMap = function(m) return forkMap(m + st * d) end
    end

    local crank = self.crankAngle or 0
    local bbM = lay.bb
    local function crankMapAt(c0)
        return function(m) return frameMap(turnTo(m, bbM, Y_AXIS, crank, c0)) end
    end
    local function tip(side, c0)        -- side 1 = right (forward at angle 0)
        local arm = rotVec(Vector(lay.crank * side, 0, 0), Y_AXIS, crank)
        local at = (c0 or bbM) + arm
        at.y = at.y + -lay.pedalY * side
        return at
    end

    local pedalless = BMX.PedallessPegs(self)
    local paint = BMX.PaletteColor(self:GetColorIndex())
    local lod = S.lod
    local groups = model.groups
    BM.BeginLighting(self:LocalToWorld(Vector(0, 0, 14 * k)), self)
        BM.DrawGroup(model, "frame", matFromMap(frameMap), paint, lod)
        if groups.swingarm then BM.DrawGroup(model, "swingarm", matFromMap(swingMap), paint, lod) end
        for g, map in pairs(linkMaps) do
            if groups[g] then BM.DrawGroup(model, g, matFromMap(map), paint, lod) end
        end
        BM.DrawGroup(model, "fork", matFromMap(forkMap), paint, lod)
        if groups.forkLower then BM.DrawGroup(model, "forkLower", matFromMap(lowerMap), paint, lod) end
        BM.DrawGroup(model, "bars", matFromMap(barsDraw), paint, lod)
        BM.DrawGroup(model, "wheelR", wheelMat(swingMap, rearA, S.rSpin), paint, lod)
        BM.DrawGroup(model, "wheelF", wheelMat(lowerMap, frontA, S.fSpin), paint, lod)
        -- Never cranks on a vehicle without pedals, whatever its model carries.
        if bbM and groups.cranks and not pedalless then
            BM.DrawGroup(model, "cranks", matFromMap(crankMapAt(bbM)), paint, lod)
            if lay.bb2 then BM.DrawGroup(model, "cranks", matFromMap(crankMapAt(lay.bb2)), paint, lod) end
            for _, c0 in ipairs(lay.bb2 and { bbM, lay.bb2 } or { bbM }) do
                for _, side in ipairs({ 1, -1 }) do
                    local t = tip(side, c0)
                    BM.DrawGroup(model, "pedal", matFromMap(function(m) return frameMap(t + m) end), paint, lod)
                end
            end
        end
        if groups.childSeat and self.GetChildSeat and self:GetChildSeat() then
            BM.DrawGroup(model, "childSeat", matFromMap(frameMap), paint, lod)
        end

        -- The bell's lever, flicked when it rang.
        if groups.bellLever and lay.bellPivot then
            local ang = math.rad(38) * bellFlick(CurTime() - (self.bellRungAt or -10))
            local pv, ax = lay.bellPivot, lay.bellAxis or Vector(0, 0, 1)
            BM.DrawGroup(model, "bellLever", matFromMap(function(m)
                return barsDraw(pv + rotVec(m - pv, ax, ang))
            end), paint, lod)
        end

        -- A rear shock, between the frame and the swingarm, as long as they make it.
        if lay.shock and lod < 2 then
            local a, b = frameMap(lay.shock.frame), (linkMaps[lay.shock.on] or swingMap)(lay.shock.swing)
            local d = b - a
            local L = d:Length()
            if L > 1 then
                local dir = d / L
                local r = (lay.shock.r or 1) * 1
                local e1 = dir:Cross(up):GetNormalized()
                local e2 = dir:Cross(e1)
                -- Past SPRING_NEAR the coil is a few pixels across and its wire under one:
                -- six rings a turn and four sides draw the same pixels (bmx_lod_scale applies).
                local ks = lodScale:GetFloat()
                local far = ks > 0 and EyePos():DistToSqr(a) > (SPRING_NEAR * ks) ^ 2
                local sm = shockMeshes(lay.shock, r, L, far)
                -- BUILT ONCE, DRAWN UNDER A MATRIX. The body, the shaft and the coil were
                -- worked out in Lua and handed to the engine vertex by vertex every frame:
                -- 70 rings of 5 sides is 1,400 vertices and about ten thousand calls into
                -- the engine for the coil alone, more than the rest of a motorbike and its
                -- rider together (tools/bench --sites, 2026-11-08). Every part of a shock
                -- is laid along its axis in proportion to its length (the body 0.55 of it,
                -- the shaft from 0.5, the coil from 0.12 to 0.92), so the same shapes at
                -- the length they were built at, stretched along the axis to this frame's,
                -- are the same shapes; only the coil's wire is drawn a little flatter or
                -- rounder along the axis, by the few percent the suspension moves.
                local s = L / sm.L
                local m = Matrix({
                    { dir.x * s, e1.x, e2.x, a.x },
                    { dir.y * s, e1.y, e2.y, a.y },
                    { dir.z * s, e1.z, e2.z, a.z },
                    { 0, 0, 0, 1 } })
                cam.PushModelMatrix(m)
                render.SetMaterial(BM.Material("black"))
                sm.body:Draw()
                render.SetMaterial(BM.Material("chrome"))
                sm.shaft:Draw()
                if lod == 0 then
                    render.SetMaterial(BM.Material("paint", lay.shock.springPaint and paint or COL_SPRING))
                    sm.spring:Draw()
                end
                cam.PopModelMatrix()
            end
        end

        -- The brake cable's loop from the lever to the gyro, hanging slack (the BMX's).
        if lay.cable and lod < 2 then
            local lever = barsDraw(lay.lever)
            local gyro = frameMap(lay.gyro + Vector(-0.9, 0, -0.25) * k)
            local sag = 0.3 * lever:Distance(gyro)
            local c1 = (lever + gyro) * 0.5 - upF * sag + fwd * (0.4 * sag)
            BM.DrawTubeOn(self, "cable", bezier(lever, c1, gyro, lod == 0 and 10 or 4), 0.1 * k, "plastic", 6)
        end

        -- Kickstand, when it is down: to the ground on the left.
        if self:GetStandDown() then
            local o = frameMap(Vector(0, 0, 0))
            local leftW = frameMap(Vector(0, 1, 0)) - o
            local upW = frameMap(Vector(0, 0, 1)) - o
            local from = frameMap(lay.stand or (bbM or Vector(0, 0, 2.5 * k)) + Vector(-1.2, 2.0, -0.2) * k)
            local want = from - upW * (16 * k) + leftW * (7 * k)
            local to = want
            if lod < 2 then
                local tr = util.TraceLine({ start = from, endpos = want,
                    filter = { self, self:GetPod() }, mask = MASK_SOLID })
                if tr.Hit then to = tr.HitPos end
            end
            BM.DrawTubeOn(self, "stand", { from, to }, 0.33 * k, "black", 8)
            BM.DrawTubeOn(self, "foot", { to + (to - from):GetNormalized() * (-0.6 * k), to + leftW * (0.9 * k) }, 0.3 * k, "black", 8)
        end
    BM.EndLighting()

    -- Where the rider's hands and feet go (cl_rider.lua): the same maps, with
    -- the barspin left out (the hands let go of spinning bars).
    local hands = barsMap(S.barsSpin)
    local ik = {}
    local function grip(g)
        local A, Z = hands(g.A), hands(g.B)
        local d = Z - A
        local hold = A + d:GetNormalized() * math.min(1.75 * k, d:Length() * 0.5)
        return hold, A, Z
    end
    ik.rHand, ik.rHandA, ik.rHandB = grip(lay.gripR)
    ik.lHand, ik.lHandA, ik.lHandB = grip(lay.gripL)
    -- The feet: on the pegs, or on the pedals, the sole tipped as the crank's
    -- angle has it (BMX.PedalSole, cl_rider.lua: the ankle's stroke).
    local pegs = lay.pegs or pedalless
    local pedalSole = BMX.PedalSole or function() return 0 end
    if pegs then
        ik.rFoot = Pf(pegs.r) + upF * (0.9 * k)
        ik.lFoot = Pf(pegs.l) + upF * (0.9 * k)
        ik.rSole, ik.lSole = BMX.PegSole or 0, BMX.PegSole or 0
    elseif bbM then
        ik.rFoot = Pf(tip(1)) + upF * (0.9 * k)
        ik.lFoot = Pf(tip(-1)) + upF * (0.9 * k)
        ik.rSole, ik.lSole = pedalSole(crank), pedalSole(crank + math.pi)
    end
    -- What drew them (the riders' limbs ease across when this changes: cl_rider.lua).
    ik.src = "model"
    self.ikTargets = ik
    -- The grips turn with the steer: a rider posed before this drawing next frame has
    -- the hands carried round to where the bars will be (cl_rider.lua BMX.CarryTargets).
    -- A hard turn's steer, or the steer straightened in a frame (a bike put back at
    -- rest), left the hands 14 u off the bars for that frame (the camera sweep, 2026-11-09).
    if self.bmxTargetsAt then
        self.bmxTargetsAt.bars = { pivot = headB, axis = steerAxis, steer = S.steer, sign = -1,
                                   keys = BAR_KEYS, predict = true }
    end
    -- A tandem's stoker: their own pedals, and bars fixed to the frame.
    if lay.bb2 then
        local ikS = { rFoot = Pf(tip(1, lay.bb2)) + upF * (0.9 * k), lFoot = Pf(tip(-1, lay.bb2)) + upF * (0.9 * k),
                      rSole = pedalSole(crank), lSole = pedalSole(crank + math.pi), src = "model" }
        if lay.gripS then ikS.rHand, ikS.lHand = Pf(lay.gripS.r), Pf(lay.gripS.l) end
        self.ikTargetsStoker = ikS
    end
    BMX.ApplyPoseTargets(ik, S.W, function(v)
        local p = self:LocalToWorld(v * k + S.lift0)
        return S.bodyRoll ~= 0 and rotAbout(p, S.bodyC, self:GetForward(), S.bodyRoll) or p
    end, BMX.PoseSetFor(self).poses, BMX.SomeoneBehind(self))
end

--------------------------------------------------------------------------
-- THE CRANK ANGLE, for the drawing and the rider's legs.
--
-- THE CRANKS TURN WITH THE REAR WHEEL, through the gearing: wheel still,
-- pedals still; rolling forward (or back), pedals forward (or back). They
-- used to follow the rider's networked cadence, which was only loosely the
-- same thing and read as pedals with a mind of their own.
--
-- HELD CRANKS (cl_motor.lua FixedCranks): a motorbike has none, and an
-- engine's ratio would spin them at 20x the wheel; a moped whose engine has
-- caught rests its rider's feet on them, level (Motor.RestCrank eases them
-- there). When they are let go again the wheel picks them up from where they
-- stood, through `crankOffset`, so the legs never jump a half turn.
--
-- A FREEWHEEL COASTS. Geared to the wheel always, the legs went on pedalling
-- down every hill and spun in the air with the rear wheel, which no rider does.
-- On a bike with a freewheel (the pedal drive, a coaster, an e-bike, a moped
-- with its engine off) the wheel drives the cranks only while somebody pedals
-- (Pedalling) on the ground; otherwise they are held, eased level the way a
-- rider sets them for a jump, and picked up again from there. A fixed gear, a
-- unicycle and a penny-farthing have no freewheel: their legs turn with the wheel.
--------------------------------------------------------------------------
local FREEWHEEL = { pedal = true, coaster = true, assist = true, engine = true }
function ENT:Coasting()
    local d = self:Bike().drive
    if not (d and FREEWHEEL[d.kind]) then return false end
    return not (self:GetPedalling() and self:GetGrounded())
end

function ENT:CrankAngle(rSpin, C, dt)
    local free = rSpin / BMX.GearRatio(self, C)
    local Mo = BMX.Motor
    if Mo and Mo.FixedCranks and (Mo.FixedCranks(self) or self:Coasting()) then
        local a = Mo.RestCrank and Mo.RestCrank(self, self.crankAngle, dt) or 0
        self.crankOffset = a - free
        return a
    end
    return free + (self.crankOffset or 0)
end

-- WHAT THE TARGETS WERE DRAWN FROM, in a number: on the ground or not, kicking (a
-- scooter's, a board's push) or not. When it changes between a drawing and the rider's
-- pose, the targets carried from that drawing are a frame stale (cl_rider.lua draws the
-- vehicle first then).
function BMX.TargetSig(e)
    local sig = e.GetGrounded and e:GetGrounded() and 1 or 0
    if e.GetPushPhase and e:GetPushPhase() >= 0 then sig = sig + 2 end
    return sig
end

function ENT:Draw()
    drawing = self
    local bike = self:Bike()
    -- (where the vehicle is as this drawing sets its riders' targets: a rider posed
    -- before the next drawing carries them on from here, cl_rider.lua BMX.CarryTargets)
    self.bmxTargetsAt = { p = self:GetPos(), f = self:GetForward(), r = self:GetRight(), u = self:GetUp(),
                          sig = BMX.TargetSig(self) }

    -- A FAMILY THAT DRAWS ITSELF (cl_board.lua: BMX.DrawVehicle.board). The bike is
    -- the procedural drawing below; a skateboard has no frame, fork or bars, and
    -- is drawn from the same shapes by its own function, handed this file's
    -- primitives (BMX.DrawKit, at the bottom).
    local custom = BMX.DrawVehicle and BMX.DrawVehicle[bike.family]
    self.bmxLockMap = nil           -- (where this drawing puts the part a lock is on: cl_lock.lua)
    if custom then
        custom(self, BMX.DrawKit)
        if BMX.DrawLock and self:GetLocked() then BMX.DrawLock(self) end
        return
    end

    local C    = self:Cfg()
    local WC   = C.Wheel
    local half = WC.wheelbase * 0.5
    local debug = GetConVar("bmx_debug") and GetConVar("bmx_debug"):GetInt() > 0
    local lod = debug and 0 or BMX.BikeLOD(self)
    if lod == 0 and not debug and BMX.StandingIn(self) then lod = 1 end
    local debug2 = GetConVar("bmx_debug") and GetConVar("bmx_debug"):GetInt() >= 2

    -- A VEHICLE THAT IS NOT THE STOCK BIKE'S SHAPE draws itself (G13, `drawer` in its
    -- registration; cl_oddbikes.lua): a unicycle has no front wheel, a penny-farthing's
    -- two are different sizes, a tandem has two of everything. It is handed this file's
    -- own drawing primitives (BMX.Draw, below) so it looks like the rest.
    local drawer = bike.drawer and BMX.Drawers and BMX.Drawers[bike.drawer]
    if drawer then
        drawer(self, BMX.Draw, lod, debug)
        if BMX.DrawLock and self:GetLocked() then BMX.DrawLock(self) end
        return
    end
    -- Asked once per draw, after the drawers above have asked for theirs.
    local dt = BMX.DrawDT(self)

    ----------------------------------------------------------------------
    -- A bike that ships a real model draws it, through a pushed matrix so
    -- the physics origin stays on the axle line while the model sits
    -- wherever it looks right. The stock bike ships none and is drawn below.
    ----------------------------------------------------------------------
    if bike.hasModel then
        local m = Matrix()
        m:SetTranslation(self:LocalToWorld(bike.frameOffset))
        m:SetAngles(self:LocalToWorldAngles(bike.frameAngles))
        m:Scale(Vector(bike.scale, bike.scale, bike.scale))

        cam.PushModelMatrix(m)
            self:DrawModel()
        cam.PopModelMatrix()
    end

    ----------------------------------------------------------------------
    -- Wheels
    ----------------------------------------------------------------------

    local fwd       = self:GetForward()
    local up        = self:GetUp()
    local right     = self:GetRight()

    ----------------------------------------------------------------------
    -- THE TRICKS, as networked (sv_tricks.lua): how far the frame and the
    -- bars are round their turn, and which pose the rider holds. The angles
    -- arrive a byte at a time, so they are FOLLOWED rather than shown; the
    -- pose weights blend over BMX.PoseBlendTime (cl_rider.lua).
    ----------------------------------------------------------------------
    local whipA, barA, poseId = BMX.UnpackTrickBits(self:GetTrickBits())
    self.drawWhip = approachAngle(self.drawWhip or whipA, whipA, TRICK_FOLLOW, dt)
    self.drawBar  = approachAngle(self.drawBar  or barA,  barA,  TRICK_FOLLOW, dt)
    local whipAng, barAng = self.drawWhip, self.drawBar
    local W = BMX.UpdatePoseWeights(self, BMX.PoseNames[poseId], dt)
    local bodyRoll, barsTurn, barsSpin = BMX.PoseDrawAngles(W, BMX.PoseSetFor(self).poses)
    -- G30 (bmx_predict): the rider's own bike leans a little AHEAD of the network
    -- by the shared controller's reckoning; zero for every other bike and with the
    -- switch off. Display only (cl_predict.lua).
    bodyRoll = bodyRoll + (BMX.PredictRollOffset and BMX.PredictRollOffset(self) or 0)

    -- Tabletop: the whole bike laid over about its own long axis. Everything
    -- below is then built from the laid-over up and right.
    local bodyAng = self:GetAngles()
    if bodyRoll ~= 0 then
        right = rotVec(right, fwd, bodyRoll)
        up    = rotVec(up,    fwd, bodyRoll)
        bodyAng = fwd:AngleEx(up)
    end
    local rearAxle  = right
    local frontAxle = right

    -- Steer is networked because it is an OUTPUT of the balance controller: it
    -- is derived from the lean that actually happened, so the client has no way
    -- to work it out from anything it already holds.
    local steer = BMX.VisualSteer(BMX.PredictSteer and BMX.PredictSteer(self, self:GetSteer()) or self:GetSteer(), self:GetSpeedUPS(), C)
    local steeredFwd = fwd
    if steer ~= 0 then
        local c, s = math.cos(steer), math.sin(steer)
        steeredFwd = fwd * c + right * s
        frontAxle = steeredFwd:Cross(up)
        frontAxle:Normalize()
    end

    render.SetColorMaterial()

    -- The SUSPENSION MOUNTS, exactly as ENT:Initialize places them: restLength
    -- above the axle line. axlePos slides the axle down the strut from there.
    local lift = WC.restLength
    local fPos, fHit, rPos, rHit
    if lod >= 2 then
        -- Far: where the wheels sit at rest (the axle line lifted by the
        -- static sag), and grounded as the server says, with no traces.
        local g = physenv.GetGravity():Length()
        local sag = math.Clamp(C.Chassis.mass * g * 0.5 / WC.spring, 0, WC.restLength)
        fPos = self:LocalToWorld(Vector( half, 0, sag))
        rPos = self:LocalToWorld(Vector(-half, 0, sag))
        fHit = self:GetGrounded()
        rHit = fHit
    else
        fPos, fHit = axlePos(self, Vector( half, 0, lift), nil, 1)
        rPos, rHit = axlePos(self, Vector(-half, 0, lift), nil, 2)
    end

    local fallen = math.abs((BMX.Attitude(self, vector_up))) > C.Stand.maxRoll
    local fSpin = self:WheelSpin("front", fHit, fallen, dt)
    local rSpin = self:WheelSpin("rear",  rHit, fallen, dt)

    ----------------------------------------------------------------------
    -- The frame's own measures, up here because the tricks move parts about
    -- the steer axis (the head tube), and the wheels hang off those parts.
    -- Chassis points sit on the axle line the bike RIDES at, which is the
    -- design line lifted by the static sag, so an unladen frame lines up with
    -- wheels at their resting compression.
    ----------------------------------------------------------------------
    local k   = WC.wheelbase / 39
    local g   = physenv.GetGravity():Length()
    local sag = math.Clamp(C.Chassis.mass * g * 0.5 / WC.spring, 0, WC.restLength)
    local lift0 = Vector(0, 0, sag)
    local bodyC = self:LocalToWorld(Vector(0, 0, 10 * k))
    local simpleAt = Vector(0, 0, 0)        -- (see BMX.SimpleAtSeat, below)
    local function P(v)
        local p = self:LocalToWorld(v * k + simpleAt + lift0)
        return bodyRoll ~= 0 and rotAbout(p, bodyC, fwd, bodyRoll) or p
    end
    if bodyRoll ~= 0 then
        fPos = rotAbout(fPos, bodyC, fwd, bodyRoll)
        rPos = rotAbout(rPos, bodyC, fwd, bodyRoll)
    end

    local headT, headB = P(FRAME.headT), P(FRAME.headB)
    local steerAxis = (headT - headB):GetNormalized()
    -- The frame group (rear wheel, stays, cranks, seat) turns by the whip,
    -- the front end (fork, front wheel, bars) by the barspin.
    local function Wh(p) return rotAbout(p, headB, steerAxis, whipAng) end
    local function Wv(v) return rotVec(v, steerAxis, whipAng) end
    local function Bs(p) return rotAbout(p, headB, steerAxis, barAng) end
    local function Bv(v) return rotVec(v, steerAxis, barAng) end

    local rPosD, rearAxleD = Wh(rPos), Wv(rearAxle)
    local fPosD, frontAxleD = Bs(fPos), Bv(frontAxle)

    -- The detailed model, once it is built (bmx_bike_model), for the bikes
    -- whose registry entry asks for it (`look = "bmx"`: the BMX, the cruiser
    -- and the mini; a road bike drawn as a BMX would be wrong). bmx_debug draws
    -- the simple bike instead: its red no-ground tyres and part axes are the
    -- debugging aid.
    -- Every other kind is its own builder (cl_geo_*.lua: `look = "road"`, ...), handed
    -- the vehicle's own sizes so the saddle is under its rider and the wheels on
    -- its axles.
    local model = not debug and BMX.BikeModelFor(self)
    -- WHILE A NEW ONE BUILDS, THE LAST ONE. A bike whose size changes under it
    -- (the server's settings arriving after it spawned) asks for a model that is
    -- not built yet; drawn as the simple bike meanwhile, it flashed back to the
    -- old look for a few seconds and then swapped again. It keeps the model it
    -- was last drawn with until the new one is ready (not after a rebuild,
    -- which destroys the old meshes: BikeMesh.Clear marks them).
    if model then
        self.bmxDrawnModel = model
    elseif not debug and self.bmxDrawnModel and not self.bmxDrawnModel.cleared
        and BMX.BikeMesh and BMX.BikeMesh.Enabled() then
        model = self.bmxDrawnModel
    end
    -- A tandem's stoker targets come only from the detailed model (DrawDetailed): a
    -- frame drawn without it must not leave last frame's world points behind.
    if not model then self.ikTargetsStoker = nil end
    self.crankAngle = self:CrankAngle(rSpin, C, dt)
    if model then
        self:DrawDetailed(model, {
            k = k, lift0 = lift0, fwd = fwd, up = up, right = right,
            bodyRoll = bodyRoll, bodyC = bodyC, fPos = fPos, rPos = rPos,
            fSpin = fSpin, rSpin = rSpin, steer = steer,
            whipAng = whipAng, barAng = barAng, barsSpin = barsSpin, barsTurn = barsTurn,
            W = W, lod = lod, C = C,
        })
        if BMX.DrawLock and self:GetLocked() then BMX.DrawLock(self) end
        return
    end

    if not bike.wheelModel then
        drawWheel(self, "front", fPosD, frontAxleD, fSpin, WC.radius, fHit, debug, lod)
        drawWheel(self, "rear",  rPosD, rearAxleD,  rSpin, WC.radius, rHit, debug, lod)
    end

    -- A model's own bones (the `bones` table in its registry entry), axes drawn
    -- at each, when bmx_debug is 2.
    if debug2 and bike.bones then
        for _, name in pairs(bike.bones) do
            local i = self:LookupBone(name)
            local bp, ba = nil, nil
            if i then bp, ba = self:GetBonePosition(i) end
            if bp then axes(bp, ba:Forward(), ba:Right(), ba:Up(), 5) end
        end
    end

    if bike.hasModel then return end
    self.bmxFrameMap = nil          -- the simple frame is the chassis': nothing to follow

    -- A LONG VEHICLE'S SIMPLE BIKE (BMX.SimpleAtSeat). The simple bike is the stock
    -- frame scaled to the wheelbase, which for a tandem (x1.8) put its saddle 28 units
    -- behind the captain and its pedals out of their legs' reach (the feet hung six
    -- units off them for the seconds the model took to build), and for a dirt bike
    -- (x1.5) made bars 43 units wide that the hands came off as they turned (3.7 units,
    -- the reach lean at its limit; measured on kleiner's skeleton, 2026-10-11). For a
    -- vehicle longer than the BMX it is the stock frame at the stock size with its
    -- saddle where the rider sits, and long stays out to the wheels: a rider fits it
    -- as they fit the BMX.
    local anchored = BMX.SimpleAtSeat(self)
    local kWheel = k                    -- the vehicle's own scale, for its model's parts
    if anchored then
        k = 1
        simpleAt = C.Chassis.seatOffset - FRAME.seat
        headT, headB = P(FRAME.headT), P(FRAME.headB)
        steerAxis = (headT - headB):GetNormalized()
        rPosD, fPosD = Wh(rPos), Bs(fPos)
    end

    -- The paint: this bike's palette colour (sh_color.lua), networked.
    local col = BMX.PaletteColor(self:GetColorIndex())
    local bb0 = P(FRAME.bb)         -- where the bottom bracket is, whip or not
    local bb, seatJ, seat = Wh(bb0), Wh(P(FRAME.seatJ)), Wh(P(FRAME.seat))
    local fwdW, upW, rightW = Wv(fwd), Wv(up), Wv(right)
    local whipAngles = whipAng ~= 0 and fwdW:AngleEx(upW) or bodyAng

    tube(seatJ, headT, 1.5 * k, col)            -- top tube
    tube(headB, bb, 1.7 * k, col)               -- down tube
    tube(bb, seatJ, 1.5 * k, col)               -- seat tube
    tube(headT, headB, 1.9 * k, col)            -- head tube
    for _, side in ipairs({ 1, -1 }) do
        local off = rightW * (1.6 * k * side)
        tube(bb + off, rPosD + off, 0.95 * k, col)      -- chain stays
        tube(seatJ + off, rPosD + off, 0.95 * k, col)   -- seat stays
        if lod == 0 then joint(rPosD + off, 1.3 * k, col) end  -- dropouts
    end
    -- Where the tubes meet: round, not a notch.
    if lod == 0 then
        joint(bb, 2.4 * k, col)
        joint(seatJ, 1.9 * k, col)
        joint(headT, 2.1 * k, col)
        joint(headB, 2.1 * k, col)
    end

    -- Seat post and seat: a padded saddle, not a brick.
    tube(seatJ, seat, 1.0 * k, COL_CHROME)
    solid("sph", seat + upW * (0.8 * k) - fwdW * (0.5 * k), whipAngles,
        Vector(9.5, 4.0, 2.0) * k, COL_PART, MAT.matte)

    ----------------------------------------------------------------------
    -- Fork, stem and bars. The fork runs from the head tube to the front
    -- axle where it really is, so it steers and compresses with the wheel.
    ----------------------------------------------------------------------
    for _, side in ipairs({ 1, -1 }) do
        local off = frontAxleD * (1.7 * k * side)
        tube(headB + off, fPosD + off, 1.0 * k, COL_PART)
    end
    tube(headB - frontAxleD * (1.9 * k), headB + frontAxleD * (1.9 * k), 1.2 * k, COL_PART)

    -- The bars turn about the head tube with the steer angle: the bar centre's
    -- offset from the head tube is re-expressed along the STEERED forward.
    -- Then the tricks: a barspin turns them about the steer axis, an X-up
    -- half a turn more, and a turndown folds them forward about the stem.
    local d = P(FRAME.bars - Vector(bike.barBack or 0, 0, 0)) - headT
    local barsC0 = headT + steeredFwd * d:Dot(fwd) + up * d:Dot(up)
    local stemTop0 = headT + up * (3 * k)
    -- The model's own grips, where its layout has them (BMX.StandInGrips), about the same
    -- steered head: { inner right, inner left, outer right, outer left }.
    local stand = anchored and BMX.StandInGrips(self)
    local sAR, sAL, sBR, sBL
    if stand then
        local function at(v, side)
            local q = self:LocalToWorld(Vector(v.x, v.y * side, v.z) + lift0)
            if bodyRoll ~= 0 then q = rotAbout(q, bodyC, fwd, bodyRoll) end
            local o = q - headT
            return headT + steeredFwd * o:Dot(fwd) + frontAxle * o:Dot(right) + up * o:Dot(up)
        end
        sAR, sAL, sBR, sBL = at(stand.a, 1), at(stand.a, -1), at(stand.b, 1), at(stand.b, -1)
        barsC0 = (sAR + sAL) * 0.5 - steeredFwd * stand.back
    end
    local function barsAt(spin, turn)
        local stem = rotAbout(stemTop0, headB, steerAxis, spin)
        local function R(p)
            p = rotAbout(p, headB, steerAxis, spin)
            return rotAbout(p, stem, frontAxle, turn)
        end
        if stand then return R(stemTop0), R(barsC0), R(sAL), R(sAR), R(sBL), R(sBR) end
        return R(stemTop0), R(barsC0), R(barsC0 - frontAxle * (11 * k)),
            R(barsC0 + frontAxle * (11 * k)), R(barsC0 - frontAxle * (14.5 * k)),
            R(barsC0 + frontAxle * (14.5 * k))
    end
    local stemTop, barsC, barL, barR, gripL, gripR = barsAt(barAng + barsSpin, barsTurn)
    -- The same bars as BMX.SteeredBars would give, spun and turned: the brake
    -- cable's lever end follows them, its frame end does not.
    local barAxle = (barR - barL):GetNormalized()
    local bars = {
        barsC = barsC, stemTop = stemTop, barL = barL, barR = barR,
        axle = barAxle,
        fwd = up:Cross(barAxle):GetNormalized(),
    }
    tube(headT, stemTop, 1.4 * k, COL_PART)
    tube(stemTop, barsC, 1.0 * k, COL_PART)         -- the rise of the bar
    if stand and stand.back > 0 then
        -- across, then forward to the grips
        local half = barAxle * ((barR - barL):Length() * 0.5)
        tube(barsC - half, barsC + half, 0.95 * k, COL_PART)
        tube(barsC - half, barL, 0.95 * k, COL_PART)
        tube(barsC + half, barR, 0.95 * k, COL_PART)
    else
        tube(barL, barR, 0.95 * k, COL_PART)
    end
    tube(barL, gripL, 1.5 * k, COL_TYRE)            -- grips
    tube(barR, gripR, 1.5 * k, COL_TYRE)

    -- THE BAR SHAPE (`barStyle`, G09/G12): the BMX's flat riser is the default.
    -- DROP bars carry on forward and curl down and back from each outer end, the
    -- road bike's hoods and drops; SWEPT bars run back toward the rider, the city
    -- bike's. Both are drawn from the same bar points the hands are aimed at, so
    -- they turn, spin and fold with the bars exactly as the flat bar does.
    local style = bike.barStyle
    if stand then
        -- The grips above are where the hands go already; a road bike's drops hang from its hoods.
        style = nil
        if stand.drops then
            for _, g in ipairs({ gripL, gripR }) do
                local a = g + bars.fwd * (0.5 * k) - up * (4.0 * k)
                local b = a - bars.fwd * (6.0 * k) - up * (2.0 * k)
                tube(g, a, 1.2 * k, COL_TYRE)
                tube(a, b, 1.2 * k, COL_TYRE)
            end
        end
    end
    if style == "drop" or style == "swept" then
        local f = bars.fwd
        for _, g in ipairs({ gripL, gripR }) do
            if style == "drop" then
                local a = g + f * (4.5 * k) - up * (1.2 * k)
                local b = a + f * (2.0 * k) - up * (6.5 * k)
                local c = b - f * (5.5 * k) - up * (1.0 * k)
                tube(g, a, 1.2 * k, COL_TYRE)
                tube(a, b, 1.2 * k, COL_TYRE)
                tube(b, c, 1.2 * k, COL_TYRE)
            else
                local a = g - f * (6.5 * k) + up * (1.5 * k)
                tube(g, a, 1.4 * k, COL_TYRE)
            end
        end
    end

    -- The brake cable, from the right lever through the gyro to the rear brake
    -- (BMX.BrakeCable). Not at the far LOD, where it is under a pixel wide.
    if lod < 2 then
        local brake = seatJ + (rPos - seatJ) * 0.8
        local cab = BMX.BrakeCable(bars, headT, up, brake, k, lod == 0 and 5 or 2)
        for _, line in ipairs({ cab.bar, cab.frame }) do
            for i = 1, #line - 1 do tube(line[i], line[i + 1], 0.35 * k, COL_PART) end
        end
        tube(barR, cab.lever, 0.5 * k, COL_CHROME)         -- the brake lever
        if lod == 0 then joint(cab.gyro, 1.8 * k, COL_CHROME) end   -- the detangler
    end

    -- bmx_debug 2: each moving part's own axes.
    if debug2 then
        axes(headT, steeredFwd, frontAxle, up, 5 * k)          -- fork and bars
        axes(fPos, steeredFwd, frontAxle, up, 5 * k)           -- front wheel
        axes(rPos, fwd, right, up, 5 * k)                      -- rear wheel
        axes(bb, fwd, right, up, 5 * k)                        -- cranks
    end

    -- Where the rider's hands and feet belong, for the IK in cl_rider.lua.
    -- Recorded every frame the bike is drawn: the rider is drawn in the same
    -- frame, at worst one frame behind.
    -- A hand holds a grip ANYWHERE along it: rHandA..rHandB is the grip's
    -- length, and the IK takes the point nearest the shoulder (a stretched
    -- rider slides in toward the stem). rHand is the middle, for everything
    -- that just wants "the grip".
    -- THE HANDS HOLD THE BARS AS THE POSE TURNS THEM (an X-up crosses the
    -- arms, a turndown pushes them forward) but NOT as a barspin does: the
    -- targets come from the bars without the spin, so the hands let go while
    -- the bars go round, and catch them when they are back.
    local _, _, hbL, hbR, hgL, hgR = barsAt(barsSpin, barsTurn)
    -- SWEPT BARS are held on their swept-back ends, which come back toward the rider:
    -- the hands were put on the straight bar's ends, short of reach on the city bike
    -- (1.7 units, its reach lean maxed) and off the grips drawn.
    if style == "swept" then
        local fH = up:Cross((hgR - hgL):GetNormalized()):GetNormalized()
        local function back(g) return g - fH * (6.5 * k) + up * (1.5 * k) end
        hbR, hgR, hbL, hgL = hgR, back(hgR), hgL, back(hgL)
    end
    local gripDirR, gripDirL = (hgR - hbR):GetNormalized(), (hgL - hbL):GetNormalized()
    local ik = { rHand = hbR + gripDirR * (1.75 * k), lHand = hbL + gripDirL * (1.75 * k),
                 rHandA = hbR, rHandB = hgR,
                 lHandA = hbL, lHandB = hgL, src = "simple" }
    self.ikTargets = ik

    ----------------------------------------------------------------------
    -- Drivetrain: the cranks at self.crankAngle (ENT:CrankAngle, worked out
    -- above for both drawings), so pedalling is visible, and coasting (the
    -- freewheel ticking) shows them still.
    --
    -- A VEHICLE WITHOUT PEDALS (Motor.HasPedals: the e-moto, the dirt bike)
    -- draws its FOOTPEGS here instead, where its model has them, and the feet
    -- go on those: no crank arms, no pedal blocks, no chainring. This drawing
    -- is what anyone sees while the model is building, with bmx_bike_model 0
    -- and under bmx_debug, and it used to put a BMX's cranks and pedals on a
    -- motorbike.
    ----------------------------------------------------------------------
    local pegs = BMX.PedallessPegs(self)
    if pegs then
        for _, side in ipairs({ 1, -1 }) do
            local m = side == 1 and pegs.r or pegs.l
            -- The peg's top, in chassis space (the model's own space is the
            -- chassis', lifted by the sag): drawn with the frame, whip and all,
            -- and the foot where the peg is without the whip, as for a pedal.
            -- (The model's own pegs, in chassis space: not moved with a seat-anchored
            -- frame, so the feet do not move when the model is ready.)
            local function Pc(v)
                local q = self:LocalToWorld(v + lift0)
                return bodyRoll ~= 0 and rotAbout(q, bodyC, fwd, bodyRoll) or q
            end
            local p0 = Pc(m)
            local p = Wh(p0)
            local inner = p - rightW * (1.6 * kWheel * side)
            if lod < 2 then
                -- the mount from the frame's centre line, and the peg itself
                tube(Wh(Pc(Vector(m.x, 0, m.z + 1.2 * kWheel))), inner - upW * (0.4 * kWheel), 1.1 * kWheel, COL_PART)
                solid("box", p - upW * (0.4 * kWheel), whipAngles, Vector(2.0, 3.2, 0.8) * kWheel, COL_CHROME, MAT.satin)
            end
            ik[side == 1 and "rFoot" or "lFoot"] = p0 + up * (0.9 * kWheel)
            ik[side == 1 and "rSole" or "lSole"] = BMX.PegSole or 0
        end
    else
        local cr = rightW * (-CHAINY * k)            -- -Y local is +right world
        local ringC = bb + cr
        if lod < 2 then ring(ringC, fwdW, upW, RING * k, 0.6 * k, COL_CHROME, lod == 0 and 16 or 6) end
        local cogC = rPosD + cr
        if lod == 0 then
            tube(ringC + upW * (RING * k), cogC + upW * (COG * k), 0.45 * k, COL_PART)   -- chain, top
            tube(ringC - upW * (RING * k), cogC - upW * (COG * k), 0.45 * k, COL_PART)   -- chain, bottom
        end

        for _, side in ipairs({ 1, -1 }) do
            local t = self.crankAngle + (side == 1 and 0 or math.pi)
            local arm = (fwdW * math.cos(t) - upW * math.sin(t)) * (CRANK * k)
            local root = bb + rightW * (Q * k * side)
            local pedal = root + arm
            -- THE FEET STAY WHERE THE PEDALS WERE. In a tailwhip the cranks go
            -- round with the frame and the rider's feet do not: they leave the
            -- pedals and meet them again at the top of the turn.
            local arm0 = (fwd * math.cos(t) - up * math.sin(t)) * (CRANK * k)
            local pedal0 = bb0 + right * (Q * k * side) + arm0
            ik[side == 1 and "rFoot" or "lFoot"] = pedal0 + right * (1.8 * k * side) + up * (0.9 * k)
            ik[side == 1 and "rSole" or "lSole"] = BMX.PedalSole and BMX.PedalSole(t) or 0
            if lod < 2 then tube(root, pedal, 0.9 * k, COL_PART) end
            -- Matte: pedals are grippy plastic and pins, not polished metal.
            if lod == 0 then
                solid("box", pedal + rightW * (1.8 * k * side), whipAngles,
                    Vector(3.6, 3.6, 1.0) * k, COL_PART, MAT.matte)
            end
        end
        if lod == 0 then
            tube(bb - rightW * (Q * k), bb + rightW * (Q * k), 1.3 * k, COL_PART)     -- spindle
        end
    end

    -- THE STOKER'S COCKPIT, on a seat-anchored simple bike with a second seat that
    -- pedals (the tandem's): the captain's saddle, cranks and bars again, round the
    -- stoker's seat, the bars on a stem back from the captain's seat tube. Without it
    -- the stoker's limbs went to a passenger's places (the captain's shoulders, pegs at
    -- the rear axle) out of reach until the model was built.
    local seat2 = anchored and not pegs and BMX.SeatFor and BMX.SeatFor(bike, C, "pegs")
    if seat2 and bike.seats and bike.seats.pegs and bike.seats.pegs.pedals then
        local d = self:LocalToWorld(seat2.offset - C.Chassis.seatOffset) - self:GetPos()
        local function S2(v) return Wh(P(v) + d) end
        local bb2, seatJ2, seatT2 = S2(FRAME.bb), S2(FRAME.seatJ), S2(FRAME.seat)
        tube(bb2, seatJ2, 1.5 * k, col)
        tube(seatJ2, seatT2, 1.0 * k, COL_CHROME)
        tube(bb2, bb, 1.5 * k, col)                     -- the boom to the captain's cranks
        tube(seatJ2, seatJ, 1.5 * k, col)               -- and the top tube
        solid("sph", seatT2 + upW * (0.8 * k) - fwdW * (0.5 * k), whipAngles,
            Vector(9.5, 4.0, 2.0) * k, COL_PART, MAT.matte)
        local barsC2 = S2(FRAME.bars)
        tube(seatJ + (seat - seatJ) * 0.5, barsC2, 1.0 * k, COL_PART)      -- stem off the seat post
        local ikS = { src = "simple" }
        for _, side in ipairs({ 1, -1 }) do
            local key = side == 1 and "r" or "l"
            local g0 = barsC2 + rightW * (11 * k * side)
            local g1 = barsC2 + rightW * (14.5 * k * side)
            tube(barsC2, g0, 0.95 * k, COL_PART)
            tube(g0, g1, 1.5 * k, COL_TYRE)
            ikS[key .. "HandA"], ikS[key .. "HandB"] = g0, g1
            ikS[key .. "Hand"] = g0 + (g1 - g0):GetNormalized() * (1.75 * k)
            local t = self.crankAngle + (side == 1 and 0 or math.pi)
            local root = bb2 + rightW * (Q * k * side)
            local pedal = root + (fwdW * math.cos(t) - upW * math.sin(t)) * (CRANK * k)
            if lod < 2 then tube(root, pedal, 0.9 * k, COL_PART) end
            if lod == 0 then
                solid("box", pedal + rightW * (1.8 * k * side), whipAngles, Vector(3.6, 3.6, 1.0) * k, COL_PART, MAT.matte)
            end
            ikS[key .. "Foot"] = pedal + rightW * (1.8 * k * side) + upW * (0.9 * k)
            ikS[key .. "Sole"] = BMX.PedalSole and BMX.PedalSole(t) or 0
        end
        self.ikTargetsStoker = ikS
    end

    -- Style poses move the hands and feet off the bike's own points (an
    -- IK target each, blended in and out: cl_rider.lua).
    BMX.ApplyPoseTargets(ik, W, function(v)
        local p = self:LocalToWorld(v * k + lift0)
        return bodyRoll ~= 0 and rotAbout(p, bodyC, fwd, bodyRoll) or p
    end, BMX.PoseSetFor(self).poses, BMX.SomeoneBehind(self))

    ----------------------------------------------------------------------
    -- Kickstand, when it is DOWN (networked: put down by a rider stopping, or
    -- a bike spawned parked). Drawn from the bottom bracket to the ground on
    -- the LEFT, the side a parked bike leans on (Stand.standLean).
    ----------------------------------------------------------------------
    ----------------------------------------------------------------------
    -- THE BASKET (G12), if the vehicle has one: a wire box over the front wheel,
    -- drawn from the same corners the server catches props in (sv_basket.lua), with
    -- struts down to the head tube so it is a carrier and not a floating cage.
    ----------------------------------------------------------------------
    if bike.basket then
        local bk = bike.basket
        local function pt(x, y, z)
            return self:LocalToWorld(Vector(x and bk.maxs.x or bk.mins.x, y and bk.maxs.y or bk.mins.y,
                z and bk.maxs.z or bk.mins.z))
        end
        local w = 0.7
        -- The twelve edges.
        for _, a in ipairs({ false, true }) do
            for _, b in ipairs({ false, true }) do
                tube(pt(false, a, b), pt(true, a, b), w, COL_PART)      -- along x
                tube(pt(a, false, b), pt(a, true, b), w, COL_PART)      -- along y
                tube(pt(a, b, false), pt(a, b, true), w, COL_PART)      -- up z
            end
        end
        -- The slats of the floor and the struts to the head tube.
        if lod < 2 then
            for i = 1, 3 do
                local f = i / 4
                local x = bk.mins.x + (bk.maxs.x - bk.mins.x) * f
                tube(self:LocalToWorld(Vector(x, bk.mins.y, bk.mins.z)),
                     self:LocalToWorld(Vector(x, bk.maxs.y, bk.mins.z)), w * 0.8, COL_PART)
            end
            for _, side in ipairs({ -1, 1 }) do
                tube(self:LocalToWorld(Vector(bk.mins.x, bk.maxs.y * side, bk.mins.z)),
                     headB + rightW * (2.5 * side), w, COL_CHROME)
            end
        end
    end

    ----------------------------------------------------------------------
    -- THE CHILD SEAT (G11), when it is switched on and the bike has one: a pan, a
    -- back and two rails to the rear dropouts, over the rear wheel, where the pod
    -- (sv_passenger.lua) puts the child. Drawn from the seat registration's own
    -- offset so it sits under whoever is in it.
    ----------------------------------------------------------------------
    if self.GetChildSeat and self:GetChildSeat() and BMX.HasSeat(bike, "child") then
        local sd = BMX.SeatFor(bike, C, "child")
        local pan = self:LocalToWorld(sd.offset - Vector(0, 0, 3))
        solid("box", pan, bodyAng, Vector(9, 9, 2) * 1, COL_PART, MAT.matte)
        local back = pan - fwdW * 4.5
        tube(back - rightW * 4, back - rightW * 4 + upW * 9, 1.0, COL_PART)
        tube(back + rightW * 4, back + rightW * 4 + upW * 9, 1.0, COL_PART)
        tube(back - rightW * 4 + upW * 9, back + rightW * 4 + upW * 9, 1.0, COL_PART)
        for _, side in ipairs({ 1, -1 }) do
            tube(pan - fwdW * 3 + rightW * (4 * side) - upW * 1, rPosD + rightW * (2.5 * side), 0.8, COL_CHROME)
        end
    end

    -- LOCKED to the world (G13, sv_lock.lua): the bike lock through the rear wheel.
    if BMX.DrawLock and self:GetLocked() then BMX.DrawLock(self) end

    if self:GetStandDown() then
        local from = bb - rightW * (2 * k)
        local want = from - upW * (16 * k) - rightW * (7 * k)
        local to = want
        if lod < 2 then
            local tr = util.TraceLine({ start = from, endpos = want,
                filter = { self, self:GetPod() }, mask = MASK_SOLID })
            if tr.Hit then to = tr.HitPos end
        end
        tube(from, to, 0.8 * k, COL_PART)
    end
end

-- THE PRIMITIVES, for the procedural drawers of the other vehicles (cl_oddbikes.lua).
BMX.Draw = {
    tube = tube, joint = joint, solid = solid, ring = ring, wheel = drawWheel, axle = axlePos,
    MAT = MAT, rotVec = rotVec, rotAbout = rotAbout,
    COL = { tyre = COL_TYRE, tread = COL_TREAD, rim = COL_RIM, spoke = COL_SPOKE, part = COL_PART,
            chrome = COL_CHROME, air = COL_AIR },
}
BMX.Drawers = BMX.Drawers or {}

-- The tyre models are clientside and belong to nobody else: remove them with
-- the bike, or every bike ever spawned leaves two behind until the map changes.
function ENT:OnRemove()
    for _, set in ipairs({ self.tyres or {}, self.prims or {} }) do
        for _, m in pairs(set) do
            if m and IsValid(m) then m:Remove() end
        end
    end
    self.tyres, self.prims = nil, nil
end

--------------------------------------------------------------------------
-- THE DRAWING KIT: the primitives this file draws a bike from, for a family that
-- draws itself (a board's deck, trucks and wheels, cl_board.lua). `begin` is the
-- one thing a custom drawer must call first: the primitives' shape cache is the
-- entity being drawn.
--------------------------------------------------------------------------
BMX.DrawVehicle = BMX.DrawVehicle or {}
BMX.DrawKit = {
    tube = tube, joint = joint, solid = solid, ring = ring, axlePos = axlePos,
    begin = function(ent) drawing = ent end,
    lod = function(ent, debug) return debug and 0 or BMX.BikeLOD(ent) end,
}

-- Its riders posed from here as well as from their own PrePlayerDraw (BMX.PoseRidersOf,
-- cl_rider.lua): another addon's hook cannot stand in front of an entity's own Draw.
local drawVehicle = ENT.Draw
function ENT:Draw(...)
    drawVehicle(self, ...)
    if BMX.PoseRidersOf then BMX.PoseRidersOf(self) end
end
