--[[--------------------------------------------------------------------------
    bmx/cl_lock.lua

    THE BIKE LOCK, DRAWN (G13; the rules are sv_lock.lua). One U-lock, the model
    "ulock" (cl_geo_odd.lua), wherever a lock is seen: on a locked vehicle, in the
    player's hand (weapon_bmx_lock, both views), dropped on the ground, and in its
    spawn-menu picture (tools/icons/studio_cl.lua draws it through BMX.DrawLockAt).
    They used to be three different things: the tool gun, a ring with a box on it and
    a drawing.

    WHERE IT GOES. A lock goes round something, and what that is differs from vehicle
    to vehicle: through the rear wheel and round the stays of a bicycle, round a
    motorbike's swingarm, over a unicycle's fork crown, round a skateboard's deck
    ahead of its truck, round a kick scooter's neck. So each vehicle has an ANCHOR
    (BMX.LockAnchors, below), measured from its REAR axle in the vehicle's own space
    (x forward, y left, z up):

        at      the middle of the crossbar
        legs    the way the shackle runs from it (default: across the bike to its
                right, through the wheel)
        pitch   degrees the lock is turned about those legs from upright (the
                crossbar's top end tipped forward)
        round   what it goes round, in words

    They were found against the built models, a leg resting on the part and nothing
    run through; tests/test_lock.lua measures every one again, so a changed frame or a
    new vehicle that would have a lock through its tyre fails there. A vehicle from
    another addon can give its own as `lockAt` in its registration (docs/MODDING.md);
    without one the lock goes through the rear wheel just ahead of its hub.
----------------------------------------------------------------------------]]

BMX = BMX or {}

BMX.LockAnchors = {
    -- Bicycles: through the rear wheel, one leg lying on the stays.
    stock      = { round = "the rear stays", at = Vector(3.0, 4.0, 1.94) },
    mini       = { round = "the rear stays", at = Vector(2.0, 4.0, 0.51) },
    cruiser    = { round = "the rear stays", at = Vector(3.0, 4.0, 1.98) },
    road       = { round = "the rear stays", at = Vector(3.5, 4.0, 2.38) },
    fixie      = { round = "the rear stays", at = Vector(3.0, 4.0, -0.27) },
    city       = { round = "the rear stays", at = Vector(2.5, 4.0, 0.21), pitch = -15 },
    ebike      = { round = "the rear stays", at = Vector(3.5, 4.0, 1.85) },
    tandem     = { round = "the rear stays", at = Vector(3.5, 4.0, 1.60) },
    dh         = { round = "the swingarm",   at = Vector(4.0, 4.0, -1.40), pitch = 15 },
    twinlink   = { round = "the swingarm",   at = Vector(4.0, 4.6, 2.74), pitch = -15 },
    fourbar    = { round = "the rear stays", at = Vector(3.5, 4.6, -1.61), pitch = 15 },
    highpivot  = { round = "the swingarm",   at = Vector(4.0, 4.6, -1.02) },
    trail      = { round = "the rear stays", at = Vector(4.0, 4.6, 1.98), pitch = -15 },
    -- The motorised ones: round what carries the rear wheel, and through it.
    moped      = { round = "the rear carrier's struts", at = Vector(-2.0, 5.0, 3.17), pitch = 60 },
    emoto      = { round = "the swingarm",   at = Vector(4.0, 5.0, -3.98), pitch = 30 },
    dirtbike   = { round = "the swingarm",   at = Vector(5.0, 5.0, -3.0), pitch = 15 },
    penny      = { round = "the rear fork",  at = Vector(0.5, 4.0, 0.02), pitch = -15 },
    -- Lying across the back: the tyre and the fork's left leg inside it.
    unicycle   = { round = "the fork and the wheel", at = Vector(-9.0, -1.75, 6.3), pitch = 90,
                   legs = Vector(math.cos(math.rad(28)), math.sin(math.rad(28)), 0) },
    -- A leg over the deck and a leg under it, between the trucks: it cannot pass them.
    skateboard = { round = "the deck", at = Vector(6.0, 4.95, 1.5), pitch = 72 },
    -- The crossbar where the neck leaves the deck, the shackle down past the deck's sides
    -- and back under it.
    scooter    = { round = "the deck's neck", at = Vector(20.5, 0, 3.35), pitch = 90,
                   legs = Vector(-math.sin(math.rad(46)), 0, -math.cos(math.rad(46))) },
}

local YELLOW = Color(232, 190, 40)
BMX.LockColor = YELLOW

--------------------------------------------------------------------------
-- THE MODEL, and what stands in for it while it is built (a frame or two) or with
-- bmx_bike_model 0: the same lock from straight pieces.
--------------------------------------------------------------------------
local memo = {}               -- (BikeMesh.Remembered's place for the one lock)
local function getLock() return BMX.BikeMesh.Get(1, 1, "ulock") end
function BMX.LockModel()
    local BM = BMX.BikeMesh
    if not BM or not BM.Remembered then return nil end
    return BM.Remembered(memo, memo, memo, getLock)
end

local pieces                  -- { a, b, width, yellow } in the lock's own space, made once
local function standIn()
    if pieces then return pieces end
    local S = BMX.BikeGeo and BMX.BikeGeo.ULock or { half = 3.3, leg = 7.5, r = 0.42, barR = 0.8, barEnd = 4.8 }
    local out = {}
    local function add(y0, z0, y1, z1, w, yellow)
        out[#out + 1] = { Vector(0, y0, z0), Vector(0, y1, z1), w, yellow }
    end
    add(S.half, 0, S.half, S.leg, S.r * 2)
    add(-S.half, 0, -S.half, S.leg, S.r * 2)
    local n = 8
    for i = 0, n - 1 do
        local a, b = math.pi * i / n, math.pi * (i + 1) / n
        add(S.half * math.cos(a), S.leg + S.half * math.sin(a), S.half * math.cos(b), S.leg + S.half * math.sin(b), S.r * 2)
    end
    add(-S.barEnd, 0, S.barEnd, 0, S.barR * 2, true)
    pieces = out
    return out
end

-- A straight piece where the bike's own tube cannot be used (nothing is being drawn
-- that could hold its shapes: the hand, the icon studio).
local function boxTube(a, b, width, col)
    local d = b - a
    local h = width * 0.5
    render.SetColorMaterial()
    render.DrawBox((a + b) * 0.5, d:Angle(), Vector(-d:Length() * 0.5 - h * 0.4, -h, -h),
        Vector(d:Length() * 0.5 + h * 0.4, h, h), col)
end

-- Draw one lock: its crossbar's middle at `o`, the crossbar along `across`, the shackle
-- along `legs` (unit vectors, square to each other). `lightEnt` keeps the light's samples
-- (nil: none kept). Returns whether it was the model.
function BMX.DrawLockAt(o, across, legs, lightEnt, lod, tube)
    local model = BMX.LockModel()
    if model then
        local BM = BMX.BikeMesh
        BM.BeginLighting(o + legs * 5, lightEnt)
        BM.DrawGroup(model, "lock", BM.Matrix(o, across:Cross(legs), across, legs), YELLOW, lod or 0)
        BM.EndLighting()
        return true
    end
    tube = tube or boxTube
    local steel = BMX.Draw and BMX.Draw.COL.chrome or YELLOW
    for _, p in ipairs(standIn()) do
        tube(o + across * p[1].y + legs * p[1].z, o + across * p[2].y + legs * p[2].z, p[3], p[4] and YELLOW or steel)
    end
    return false
end

--------------------------------------------------------------------------
-- ON A LOCKED VEHICLE
--------------------------------------------------------------------------
local DOWN_THE_AXLE = Vector(0, -1, 0)

-- A vehicle's anchor: its own, its registration's, or one worked out from its rear wheel.
function BMX.LockAnchorFor(def, C)
    local a = def.lockAt or BMX.LockAnchors[def.id]
    if a then return a end
    local r = C.Wheel.rearRadius or C.Wheel.radius
    return { at = Vector(r * 0.27, 0, 0) - DOWN_THE_AXLE * 4, round = "the rear wheel" }
end

-- Where the lock is in the vehicle's own space: the crossbar's middle, a unit vector
-- along it, a unit vector along the legs.
function BMX.LockPlace(def, C)
    local a = BMX.LockAnchorFor(def, C)
    local rx, rz = -C.Wheel.wheelbase * 0.5, 0
    for i, w in ipairs(BMX.WheelDefs(def, C)) do
        if i == 1 or w.pos.x < rx then rx, rz = w.pos.x, w.pos.z end
    end
    local legs = (a.legs or DOWN_THE_AXLE):GetNormalized()
    -- upright: the way up that is square to the legs, then turned about them
    local up = Vector(0, 0, 1) - legs * legs.z
    if up:Length() < 1e-3 then up = Vector(1, 0, 0) end
    up = up:GetNormalized()
    local p = math.rad(a.pitch or 0)
    local across = up * math.cos(p) + up:Cross(legs) * math.sin(p)
    return Vector(rx, 0, rz) + a.at, across, legs
end

-- The lock on `ent`, drawn after it. The drawings that turn or slide the part it is on
-- leave the map they drew that part by in ent.bmxLockMap (vehicle space to world);
-- without one it is the chassis, at the height it rides at.
-- Its place is worked out once and kept on the vehicle until its settings change.
function BMX.DrawLock(ent)
    local bike, C = ent:Bike(), ent:Cfg()
    local at = ent.bmxLockAt
    if not at or at.bike ~= bike or at.cfg ~= C or at.rev ~= BMX.ConfigRevision then
        local o, across, legs = BMX.LockPlace(bike, C)
        local g = physenv.GetGravity():Length()
        local sag = math.Clamp(C.Chassis.mass * g * (C.Wheel.loadShare or 0.5) / C.Wheel.spring, 0, C.Wheel.restLength)
        at = { bike = bike, cfg = C, rev = BMX.ConfigRevision, sag = Vector(0, 0, sag),
               o = o, a = o + across, l = o + legs }
        ent.bmxLockAt = at
    end
    local map = ent.bmxLockMap
    local o, a, l
    if map then
        o, a, l = map(at.o), map(at.a), map(at.l)
    else
        o, a, l = ent:LocalToWorld(at.o + at.sag), ent:LocalToWorld(at.a + at.sag), ent:LocalToWorld(at.l + at.sag)
    end
    BMX.DrawLockAt(o, a - o, l - o, ent, BMX.BikeLOD and BMX.BikeLOD(ent) or 0, BMX.Draw and BMX.Draw.tube)
end

--------------------------------------------------------------------------
-- IN THE HAND, and on the ground once dropped (weapon_bmx_lock)
--------------------------------------------------------------------------
-- Held by the crossbar, the shackle out ahead of the fist, the way a lock is put
-- through a wheel. The fist is measured from the hand bone of the base-game player and
-- arms models (tests/data/skeleton_kleiner_standing.lua): its forward runs to the
-- knuckles, the first finger is on the far side of its up, the palm on the far side of
-- its left.
BMX.LockGrip = { out = 3.2, palm = 1.4 }

-- `ent`: a player, or a view model with the same bones. Whether it was drawn.
function BMX.DrawLockHeld(ent, lightEnt)
    local b = ent:LookupBone("ValveBiped.Bip01_R_Hand")
    local m = b and ent:GetBoneMatrix(b)
    if not m then return false end
    local G = BMX.LockGrip
    local ang = m:GetAngles()
    local f, r, u = ang:Forward(), ang:Right(), ang:Up()
    BMX.DrawLockAt(m:GetTranslation() + f * G.out + r * G.palm, -u, f, lightEnt, 0)
    return true
end

-- Lying where it was dropped. The weapon falls as the tool gun it is to the engine, and
-- that comes to rest on its side: whichever of its other two axes is nearer upright is the
-- one the lock lies square to, so it is flat on the floor however the gun landed.
function BMX.DrawLockLying(ent)
    local f, r, u = ent:GetForward(), ent:GetRight(), ent:GetUp()
    BMX.DrawLockAt(ent:GetPos() - f * 4, math.abs(r.z) > math.abs(u.z) and u or r, f, ent, 0)
end
