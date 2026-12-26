--[[--------------------------------------------------------------------------
    bmx/cl_effects.lua

    What a ride leaves behind it: a dark mark under a skidding tyre, dust off loose
    ground, a puff on a hard landing, and a short scatter where somebody crashed.

        marks    under each wheel the server says is sliding (GetSkidWheels). A ring of
                 MAX_MARKS quads for the whole client, laid along the ground the wheel
                 really touched, faded over MARK_LIFE seconds. Not map decals: those
                 stay, and the engine drops them when it likes.
        dust     behind wheels rolling fast, or sliding, on dirt, grass, sand or snow.
        landing, crash
                 one message from the server (sh_effects.lua): nothing networked says
                 that either happened.

    WHAT IT COSTS. Nothing is traced here: where a wheel touches, and on what, is what the
    drawing of that wheel found (axlePos in bmx_base/cl_init.lua: ent.wheelContacts), so a
    vehicle that is not being drawn leaves nothing. The marks' corners are made once, when
    this file loads, and moved after that; a straight skid is one long quad and not one a
    frame. No more than MAX_PARTICLES of ours are ever alive. Nothing is laid, raised or
    drawn past RANGE. bmx_effects 0 turns all of it off, and the sparks of a grind.
----------------------------------------------------------------------------]]

BMX = BMX or {}
BMX.Effects = BMX.Effects or {}
local FX = BMX.Effects

FX.MAX_MARKS     = 256       -- quads, all vehicles together
FX.MARK_LIFE     = 12        -- seconds
FX.MAX_PARTICLES = 160       -- alive at once, all vehicles together
FX.RANGE         = 1500      -- units from the eye
local MAX_MARKS, MARK_LIFE, MAX_PARTICLES = FX.MAX_MARKS, FX.MARK_LIFE, FX.MAX_PARTICLES
local RANGE2 = FX.RANGE ^ 2
local FADE2 = (FX.RANGE * 0.75) ^ 2      -- marks thin out from here to RANGE, so none pops

local cvOn = CreateClientConVar("bmx_effects", "1", true, false,
    "BMX: 1 = tyre marks, dust, landing puffs and sparks; 0 = none of them.")
function FX.On() return cvOn:GetBool() end

local rand, max, min, sqrt, floor = math.Rand, math.max, math.min, math.sqrt, math.floor

--------------------------------------------------------------------------
-- HOW WIDE THE TYRE IS, by the model that is drawn (`look`), front and rear: the figures
-- each model is built from (cl_geo_*.lua), which are not known until it has been built.
-- tests/test_effects.lua builds every one and fails if a width here is not its tyre's.
-- Anything else is a BMX's 2.3 inches at a 10 inch radius, scaled with the wheel.
--------------------------------------------------------------------------
local WIDTH = {
    road = { 1.02, 1.02 }, fixie = { 1.02, 1.02 }, city = { 1.75, 1.75 },
    dh = { 2.5, 2.5 }, twinlink = { 2.5, 2.5 }, fourbar = { 2.5, 2.5 }, highpivot = { 2.5, 2.5 },
    trail = { 2.35, 2.35 },
    ebike = { 2.25, 2.25 }, dirtbike = { 3.2, 3.9 }, emoto = { 2.8, 3.1 }, moped = { 2.3, 2.4 },
    tandem = { 1.18, 1.18 }, penny = { 0.94, 0.76 }, skateboard = { 1.26, 1.26 },
}
function FX.TyreWidth(def, radius, front)
    local w = WIDTH[def.look]
    if w then return w[front and 1 or 2] end
    if def.family == "scooter" then return max(0.9, min(2, 0.4 * radius)) end
    return 0.23 * radius
end

--------------------------------------------------------------------------
-- MATERIALS, made while the game loads and not in the first frame that skids (as
-- BM.WarmMaterials). The mark is near black through its own alpha, so it darkens what
-- is under it and needs no lighting; $decal pulls it in front of the floor.
--------------------------------------------------------------------------
local SMOKE, SPARK = "particle/particle_smokegrenade", "effects/spark"
local CLODS = { "effects/fleck_cement1", "effects/fleck_cement2" }
local markMat
function FX.Warm()
    if markMat then return end
    markMat = CreateMaterial("bmx_tyre_mark", "UnlitGeneric", {
        ["$basetexture"] = "vgui/white", ["$vertexcolor"] = 1, ["$vertexalpha"] = 1,
        ["$translucent"] = 1, ["$decal"] = 1, ["$nocull"] = 1,
    })
    for _, path in ipairs({ SMOKE, SPARK, CLODS[1], CLODS[2] }) do Material(path) end
end
hook.Add("InitPostEntity", "BMX.WarmEffects", function() timer.Simple(3, FX.Warm) end)

--------------------------------------------------------------------------
-- THE MARKS
--------------------------------------------------------------------------
-- Colour and strength on each kind of ground (FX.HARD first): rubber on a hard floor,
-- turned earth, pressed grass, sand and snow a shade darker than they were.
local INK = {
    [FX.HARD]  = { 12, 12, 13, 170 }, [FX.DIRT] = { 38, 27, 17, 130 }, [FX.GRASS] = { 34, 30, 16, 120 },
    [FX.SAND]  = { 92, 74, 46, 110 }, [FX.SNOW] = { 96, 106, 122, 90 },
}
-- Urethane is pale and hard: it draws a much fainter line than a tyre.
local URETHANE = { board = 0.45, scooter = 0.45 }

local LIFT    = 0.15      -- off the floor, on top of $decal
local MIN_LEN = 3         -- shorter than this has no direction worth drawing
local SETTLE  = 8         -- up to here a new quad still turns to follow the tyre
local MAX_LEN = 48
-- cos 2 degrees off its first direction (the heading has turned twice that by then: more,
-- and a curve is seen to have corners), and of 2 degrees of slope: then a new quad.
local BEND, TILT = 0.9994, 0.9994
local JUMP2   = 80 ^ 2    -- further than this between two frames is a teleport

local marks, laid, newest = {}, 0, -1e9
for i = 1, MAX_MARKS do
    -- a, b the start's left and right; c, d the end's
    marks[i] = { a = Vector(), b = Vector(), c = Vector(), d = Vector(), t0 = -1e9, t1 = -1e9,
                 x = 0, y = 0, z = 0, r = 0, g = 0, bl = 0, alpha = 0 }
end
FX.Marks = marks
local shown = {}
for i = 1, MAX_MARKS do shown[i] = 0 end

local function clearMarks()
    for i = 1, MAX_MARKS do marks[i].t1, marks[i].strip, marks[i].on = -1e9, nil, nil end
    newest = -1e9
end

local function lift(strip) strip.down, strip.seg = false, nil end

-- The wheel is at x, y, z on a surface facing nx, ny, nz, and sliding. `strip` is this
-- wheel's own state: `down` while a mark is being laid, `seg` the quad whose end is
-- following the wheel, and the joint (jx, jy, jz, its corners l and r) that quad left from.
local function lay(strip, x, y, z, nx, ny, nz, half, ink, k, on, now)
    if strip.down then
        local sx, sy, sz = x - strip.x, y - strip.y, z - strip.z
        if sx * sx + sy * sy + sz * sz > JUMP2 then lift(strip) end
    end
    strip.x, strip.y, strip.z = x, y, z
    if not strip.down then
        strip.down, strip.joined, strip.seg = true, false, nil
        strip.jx, strip.jy, strip.jz, strip.jt = x, y, z, now
        return
    end
    local seg = strip.seg
    -- Ours no longer: the ring came round and somebody else has it.
    if seg and seg.strip ~= strip then
        lift(strip)
        return
    end
    local dx, dy, dz = x - strip.jx, y - strip.jy, z - strip.jz
    local len = sqrt(dx * dx + dy * dy + dz * dz)
    if len < MIN_LEN then return end
    if seg then
        local dot = (dx * seg.dx + dy * seg.dy + dz * seg.dz) / len
        local tilt = nx * seg.nx + ny * seg.ny + nz * seg.nz
        if len > MAX_LEN or tilt < TILT or (len > SETTLE and dot < BEND) or seg.ink ~= ink or seg.on ~= on then
            -- This one is done, where it ends now. The next leaves from there, off the
            -- same two corners, so a curve has no gaps in it.
            strip.jx, strip.jy, strip.jz, strip.jt = seg.ex, seg.ey, seg.ez, seg.t1
            strip.l:Set(seg.c)
            strip.r:Set(seg.d)
            strip.joined, strip.seg, seg = true, nil, nil
            dx, dy, dz = x - strip.jx, y - strip.jy, z - strip.jz
            len = sqrt(dx * dx + dy * dy + dz * dz)
            if len < MIN_LEN then return end
        end
    end
    dx, dy, dz = dx / len, dy / len, dz / len
    -- across the mark, to its left
    local wx, wy, wz = (ny * dz - nz * dy) * half, (nz * dx - nx * dz) * half, (nx * dy - ny * dx) * half
    local lx, ly, lz = nx * LIFT, ny * LIFT, nz * LIFT
    if not seg then
        laid = laid % MAX_MARKS + 1
        seg = marks[laid]
        strip.seg, seg.strip = seg, strip
        seg.t0, seg.ink, seg.on = strip.jt, ink, on
        seg.r, seg.g, seg.bl, seg.alpha = ink[1], ink[2], ink[3], ink[4] * k
        seg.dx, seg.dy, seg.dz, seg.nx, seg.ny, seg.nz = dx, dy, dz, nx, ny, nz
        if on then
            local p = on:GetPos()
            seg.ox, seg.oy, seg.oz = p.x, p.y, p.z
        end
        if strip.joined then
            seg.a:Set(strip.l)
            seg.b:Set(strip.r)
        end
    elseif len <= SETTLE then
        seg.dx, seg.dy, seg.dz = dx, dy, dz
    end
    if not strip.joined then
        local jx, jy, jz = strip.jx + lx, strip.jy + ly, strip.jz + lz
        seg.a:SetUnpacked(jx + wx, jy + wy, jz + wz)
        seg.b:SetUnpacked(jx - wx, jy - wy, jz - wz)
    end
    seg.c:SetUnpacked(x + lx + wx, y + ly + wy, z + lz + wz)
    seg.d:SetUnpacked(x + lx - wx, y + ly - wy, z + lz - wz)
    seg.ex, seg.ey, seg.ez = x, y, z
    seg.x, seg.y, seg.z = (x + strip.jx) * 0.5, (y + strip.jy) * 0.5, (z + strip.jz) * 0.5
    seg.t1, newest = now, now
end

-- A mark on something that is not the map (a park piece, a frozen prop) goes with it.
-- A skid is a run of quads on the one thing, so where that is now is asked once for the run.
local askedOn, onX, onY, onZ
local function stillThere(seg)
    local on = seg.on
    if not on then return true end
    if on ~= askedOn then
        askedOn, onX = on, nil
        if IsValid(on) then
            local p = on:GetPos()
            onX, onY, onZ = p.x, p.y, p.z
        end
    end
    if onX and (onX - seg.ox) ^ 2 + (onY - seg.oy) ^ 2 + (onZ - seg.oz) ^ 2 < 1 then return true end
    seg.t1, seg.on = -1e9, nil
    return false
end

-- How much of a mark laid at `t` is left: most of it for most of the time, then gone.
local function left(t, now)
    local f = (now - t) / MARK_LIFE
    if f >= 1 then return 0 end
    return 1 - f * f
end

function FX.DrawMarks()
    local now = CurTime()
    if now - newest >= MARK_LIFE or not markMat or not cvOn:GetBool() then return end
    local eye, fwd = EyePos(), EyeVector()
    local ex, ey, ez, fx, fy, fz = eye.x, eye.y, eye.z, fwd.x, fwd.y, fwd.z
    local n = 0
    askedOn = nil
    for i = 1, MAX_MARKS do
        local s = marks[i]
        if now - s.t1 < MARK_LIFE then
            local dx, dy, dz = s.x - ex, s.y - ey, s.z - ez
            local d2 = dx * dx + dy * dy + dz * dz
            -- (behind the view, by more than its own length, there is nothing to see)
            if d2 < RANGE2 and dx * fx + dy * fy + dz * fz > -MAX_LEN and stillThere(s) then
                s.far = d2 > FADE2 and (RANGE2 - d2) / (RANGE2 - FADE2) or 1
                n = n + 1
                shown[n] = i
            end
        end
    end
    FX.Drawn = n
    if n == 0 then return end
    render.SetMaterial(markMat)
    local Position, Color4, Next = mesh.Position, mesh.Color, mesh.AdvanceVertex
    mesh.Begin(MATERIAL_QUADS, n)
    for k = 1, n do
        local s = marks[shown[k]]
        local al = s.alpha * s.far
        local a0, a1 = floor(al * left(s.t0, now)), floor(al * left(s.t1, now))
        local r, g, b = s.r, s.g, s.bl
        Position(s.a) Color4(r, g, b, a0) Next()
        Position(s.c) Color4(r, g, b, a1) Next()
        Position(s.d) Color4(r, g, b, a1) Next()
        Position(s.b) Color4(r, g, b, a0) Next()
    end
    mesh.End()
end
-- THE THIRD ARGUMENT says "the 3D skybox's own pass", the second does not: on a map without
-- a 3D skybox it is true in every frame of the world (petopia_bmx_fall, in the game,
-- 2026-12-25), and what is skipped on it is never drawn there. Every hook here goes by the third.
hook.Add("PostDrawOpaqueRenderables", "BMX.TyreMarks", function(depth, _, sky3d)
    if not depth and not sky3d then FX.DrawMarks() end
end)

--------------------------------------------------------------------------
-- PARTICLES
--------------------------------------------------------------------------
-- When each of the last MAX_PARTICLES dies, as a ring: a new one takes the oldest's
-- place only once that one is gone, so there are never more alive than that.
local dies, dieAt = {}, 0
for i = 1, MAX_PARTICLES do dies[i] = -1e9 end
local function spend(now, life)
    local i = dieAt % MAX_PARTICLES + 1
    if dies[i] > now then return false end
    dies[i], dieAt = now + life, i
    return true
end

local DUST = {
    [FX.HARD] = { 182, 178, 170 }, [FX.DIRT] = { 166, 140, 108 }, [FX.GRASS] = { 156, 146, 108 },
    [FX.SAND] = { 222, 204, 166 }, [FX.SNOW] = { 240, 243, 248 },
}
local at, vel = Vector(), Vector()      -- (one of each, for every particle: the engine copies them)
local FALL = Vector(0, 0, -500)

-- One puff of dust at `at`, moving at `vel`. Lit by the map (SetLighting): in the dark it
-- is dark, where a sprite left alone glows.
local function dust(em, ground, now, life, size, grown, alpha)
    if not spend(now, life) then return end
    local p = em:Add(SMOKE, at)
    if not p then return end
    local c = DUST[ground] or DUST[FX.HARD]
    p:SetVelocity(vel)
    p:SetDieTime(life)
    p:SetStartAlpha(alpha)
    p:SetEndAlpha(0)
    p:SetStartSize(size)
    p:SetEndSize(grown)
    p:SetRoll(rand(0, 360))
    p:SetRollDelta(rand(-1, 1))
    p:SetAirResistance(110)
    p:SetColor(c[1], c[2], c[3])
    p:SetLighting(true)
end

-- A spark off a hard floor, or a clod of a loose one.
local function chip(em, ground, now)
    local life = rand(0.3, 0.7)
    if not spend(now, life) then return end
    local hard = ground == FX.HARD
    local p = em:Add(hard and SPARK or CLODS[math.random(#CLODS)], at)
    if not p then return end
    p:SetVelocity(vel)
    p:SetDieTime(life)
    p:SetStartAlpha(255)
    p:SetEndAlpha(0)
    p:SetGravity(FALL)
    if hard then
        p:SetStartSize(rand(1, 2))
        p:SetEndSize(0)
        p:SetStartLength(rand(3, 7))
        p:SetEndLength(0)
        p:SetColor(255, math.random(170, 220), 90)
    else
        local c, s = DUST[ground] or DUST[FX.DIRT], rand(0.6, 1.5)
        p:SetStartSize(s)
        p:SetEndSize(s * 0.6)
        p:SetRoll(rand(0, 360))
        p:SetRollDelta(rand(-8, 8))
        p:SetColor(floor(c[1] * 0.45), floor(c[2] * 0.45), floor(c[3] * 0.45))
        p:SetLighting(true)
    end
end

-- Thrown outward along the ground from x, y, z: a landing's ring, or a crash's scatter.
function FX.Burst(what, pos, ground, strength)
    if not FX.On() or EyePos():DistToSqr(pos) > RANGE2 then return end
    local em = ParticleEmitter(pos)
    if not em then return end
    local now, x, y, z = CurTime(), pos.x, pos.y, pos.z
    local crash = what == FX.CRASH
    local n = floor((crash and 6 or 4) + 8 * strength)
    for i = 1, n do
        local a = (i + rand(-0.3, 0.3)) / n * math.pi * 2
        local c, s, v = math.cos(a), math.sin(a), rand(50, 110) * (0.5 + 0.5 * strength)
        at:SetUnpacked(x + c * 4, y + s * 4, z + 1.5)
        vel:SetUnpacked(c * v, s * v, rand(8, crash and 60 or 28))
        dust(em, ground, now, rand(0.5, 1), rand(2, 4), rand(11, 20) * (0.6 + 0.4 * strength),
            ground == FX.HARD and 110 or 180)
    end
    if crash then
        for _ = 1, floor(4 + 8 * strength) do
            local a, v = rand(0, math.pi * 2), rand(40, 170)
            at:SetUnpacked(x, y, z + 3)
            vel:SetUnpacked(math.cos(a) * v, math.sin(a) * v, rand(50, 190))
            chip(em, ground, now)
        end
    end
    em:Finish()
end

net.Receive(FX.NET, function()
    local what, ground, strength, pos = net.ReadUInt(2), net.ReadUInt(3), net.ReadUInt(4) / 15, net.ReadVector()
    FX.Burst(what, pos, ground, strength)
end)

--------------------------------------------------------------------------
-- EVERY FRAME, for the vehicles in sight and moving
--------------------------------------------------------------------------
local live = {}          -- [vehicle] = its strips, a wheel each, and its emitter
local FRESH = 0.1        -- a contact older than this is a wheel nobody has drawn since
local HOLD = 0.08        -- a tyre that grips for a tick mid-skid does not break the mark
local IDLE = 2           -- seconds without dust before the emitter is let go

local function drop(ent, s)
    if s.em then s.em:Finish() end
    live[ent] = nil
end

local function stripsUp(s)
    for i = 1, #s.strips do lift(s.strips[i]) end
end

-- Dust a second behind a vehicle at `speed`: none at a stroll, and a slide digs.
local function dustRate(speed, sliding)
    if sliding then return min(28, 8 + speed * 0.07) end
    return min(24, max(0, speed - 110) * 0.07)
end

local function update(ent, s, speed, now, dt)
    local contacts = ent.wheelContacts
    if not contacts then return end
    local def, cfg = ent:Bike(), ent:Cfg()
    local mask = ent:GetSkidding() and ent:GetSkidWheels() or 0
    local loose                     -- a wheel on loose ground, for the dust
    for i = 1, #contacts do
        local c = contacts[i]
        local strip = s.strips[i]
        if not strip then
            strip = { l = Vector(), r = Vector(), untilT = -1e9 }
            s.strips[i] = strip
        end
        if c and c.hit and now - c.at < FRESH then
            -- (a wheel at rest stands where it stood: asked again only for new ground)
            if strip.mat ~= c.mat or strip.ent ~= c.ent then
                strip.mat, strip.ent, strip.ground = c.mat, c.ent, FX.GroundKind(c.mat, c.ent)
            end
            local ground = strip.ground
            if ground ~= FX.HARD and (not loose or math.random() < 0.5) then loose = i end
            if floor(mask / 2 ^ (i - 1)) % 2 == 1 then strip.untilT = now + HOLD end
            local on = IsValid(c.ent) and not c.ent:IsWorld() and c.ent or nil
            -- Not on something that is moving: the mark would hang where it was.
            if now < strip.untilT and not (on and on:GetVelocity():LengthSqr() > 1) then
                if not markMat then FX.Warm() end       -- (a Lua reload: the game is long loaded)
                local w = s.width[i]
                if not w then
                    local wd = (BMX.WheelDefs(def, cfg) or {})[i]
                    local front = i == 1
                    if wd and wd.front ~= nil then front = wd.front elseif wd then front = wd.pos.x > 0 end
                    w = FX.TyreWidth(def, wd and wd.radius or cfg.Wheel.radius, front) * 0.5
                    s.width[i] = w
                end
                local p, nrm = c.pos, c.normal
                lay(strip, p.x, p.y, p.z, nrm.x, nrm.y, nrm.z, w, INK[ground], URETHANE[def.family] or 1, on, now)
            elseif strip.down then
                lift(strip)
            end
        elseif strip.down then
            lift(strip)
        end
    end

    if not loose then return end
    s.owed = min((s.owed or 0) + dustRate(speed, mask > 0) * dt, 3)
    if s.owed < 1 then return end
    if not s.em then s.em = ParticleEmitter(ent:GetPos()) end
    if not s.em then return end
    s.emAt = now
    local p, v = contacts[loose].pos, ent:GetVelocity()
    s.em:SetPos(p)
    local vx, vy = v.x * 0.12, v.y * 0.12
    while s.owed >= 1 do
        s.owed = s.owed - 1
        at:SetUnpacked(p.x + rand(-1.5, 1.5), p.y + rand(-1.5, 1.5), p.z + 1.5)
        vel:SetUnpacked(vx + rand(-14, 14), vy + rand(-14, 14), rand(10, 34))
        dust(s.em, s.strips[loose].ground, now, rand(0.5, 1.1), rand(2.5, 4), rand(11, 21), mask > 0 and 175 or 140)
    end
end

local last, wasOn = 0, true
hook.Add("Think", "BMX.Effects", function()
    local now = CurTime()
    local dt = now - last
    if dt <= 0 then return end
    last = now
    for ent, s in pairs(live) do
        if not IsValid(ent) then drop(ent, s)
        elseif s.em and now - s.emAt > IDLE then s.em:Finish() s.em = nil end
    end
    if not FX.On() then
        if wasOn then
            wasOn = false
            for ent, s in pairs(live) do drop(ent, s) end
            clearMarks()
        end
        return
    end
    wasOn = true

    local eye
    for _, ent in ipairs(BMX.FrameVehicles()) do
        if ent.IsBMX then
            local s = live[ent]
            if ent.IsDormant and ent:IsDormant() then
                if s then drop(ent, s) end
            else
                local speed = ent:GetSpeedUPS()
                eye = eye or EyePos()
                if speed > 25 and ent:GetGrounded() and eye:DistToSqr(ent:GetPos()) < RANGE2 then
                    if not s then s = { strips = {}, width = {}, emAt = now } live[ent] = s end
                    update(ent, s, speed, now, min(dt, 0.1))
                elseif s then
                    stripsUp(s)
                end
            end
        end
    end
end)

hook.Add("PostCleanupMap", "BMX.EffectsClear", clearMarks)
hook.Add("ShutDown", "BMX.EffectsStop", function()
    for ent, s in pairs(live) do drop(ent, s) end
end)
