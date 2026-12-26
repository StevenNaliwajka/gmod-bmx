--[[--------------------------------------------------------------------------
    bmx/sh_effects.lua

    What a ride does to the ground it is on, as far as the server has a say: which
    kind of ground it is (for the colour of the dust), how hard a landing has to be to
    raise any, and the one message a client cannot do without. A landing and a crash are
    decided on the server and nothing networked says that they happened; tyre marks and
    the dust behind a wheel need no message, the client works them out (cl_effects.lua).
----------------------------------------------------------------------------]]

BMX = BMX or {}
BMX.Effects = BMX.Effects or {}
local FX = BMX.Effects

FX.NET = "bmx_effect"
FX.LAND, FX.CRASH = 1, 2

-- The kinds of ground, by the colour of what comes off them. Part of the message
-- (3 bits): add to the end only.
FX.HARD, FX.DIRT, FX.GRASS, FX.SAND, FX.SNOW = 0, 1, 2, 3, 4

local KIND = {
    [MAT_GRASS or 85] = FX.GRASS, [MAT_FOLIAGE or 79] = FX.GRASS,
    [MAT_SAND or 78] = FX.SAND, [MAT_SNOW or 74] = FX.SNOW,
}

-- `mat`, `ent`: MatType and Entity of the trace that found it, by the same rule the
-- sounds go by (BMX.SoftGround: a park piece by its shape, the dirt jump is dirt).
function FX.GroundKind(mat, ent)
    if not BMX.SoftGround(mat, ent) then return FX.HARD end
    if BMX.SoftGround(nil, ent) then return FX.DIRT end      -- a dirt jump, whatever its cube is made of
    return KIND[mat] or FX.DIRT
end

-- How big a puff a landing falling at `fall` u/s raises, 0..1, or nil for none. On hard
-- ground only what is also heard as a hard landing (BMX.LandingSound: over 320); loose
-- ground lifts sooner.
function FX.LandStrength(fall, ground)
    if (fall or 0) <= (ground == FX.HARD and 320 or 180) then return nil end
    return math.Clamp(fall / 800, 0.3, 1)
end

if not SERVER then return end

util.AddNetworkString(FX.NET)

-- Unreliable, and only to whoever is in sight of it: a puff nobody was sent is a puff
-- nobody misses.
function FX.Send(what, pos, ground, strength)
    net.Start(FX.NET, true)
        net.WriteUInt(what, 2)
        net.WriteUInt(ground, 3)
        net.WriteUInt(math.floor(math.Clamp(strength, 0, 1) * 15 + 0.5), 4)
        net.WriteVector(pos)
    net.SendPVS(pos)
end

-- A landing, on what the wheel that touched is standing on (sv_wheel.lua keeps it).
function FX.Landing(ent, wheel, fall)
    if not wheel then return end
    local ground = FX.GroundKind(wheel.groundMat, wheel.groundEnt)
    local k = FX.LandStrength(fall, ground)
    if not k then return end
    FX.Send(FX.LAND, wheel.contactPos or ent:GetPos(), ground, k)
end

-- A crash (`v` its severity, 0..1), or a landing with no wheel to ask, a skater's (`v` the
-- fall): one short look down for the ground. A crash against a wall or in the air finds
-- none, and is where it is.
local UP, DOWN = Vector(0, 0, 8), Vector(0, 0, 48)
function FX.At(what, pos, filter, v)
    -- (a step off a kerb asks nothing: no ground raises a puff for that)
    if what == FX.LAND and not FX.LandStrength(v, FX.DIRT) then return end
    local tr = util.TraceLine({ start = pos + UP, endpos = pos - DOWN, filter = filter, mask = MASK_SOLID })
    local ground = tr.Hit and FX.GroundKind(tr.MatType, tr.Entity) or FX.HARD
    if what == FX.LAND then
        v = tr.Hit and FX.LandStrength(v, ground)
        if not v then return end
    end
    FX.Send(what, tr.Hit and tr.HitPos or pos, ground, v)
end
