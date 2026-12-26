-- Export the riding effects (lua/bmx/cl_effects.lua) as the addon would draw them, for
-- tools/bike/effects_sheet.py: the real file run in the offline realm (tests/lib), a
-- scripted ride, and then every tyre-mark quad and every live particle of one moment.
--
--   luajit tools/bike/export_effects.lua > effects.txt
--   python3 tools/bike/effects_sheet.py effects.txt out.png
--
-- Lines: S <name> <ground r g b> <camera x y z  target x y z>   a scene
--        Q <x y z a> x4 <r g b>                                a quad
--        P <x y z> <size> <alpha> <r g b> <length>             a particle (length: a spark)
--        W <x y z> <radius> <yaw>                              a wheel, for the scale
local here = (arg and arg[0] or "tools/bike/export_effects.lua"):match("^(.*)/[^/]*$") or "."
local root = here .. "/../.."
package.path = root .. "/tests/?.lua;" .. package.path
local gmod = require("lib.gmod")
gmod.ROOT = root
local F = require("lib.fixture")

local GROUND = { [67] = "120 118 114", [68] = "112 86 60", [85] = "86 104 52", [78] = "188 166 124", [74] = "214 220 228" }

local function scene(name, mat, cam, target, run)
    local _, world = F.server()
    local cl = F.client(world)
    local E, B = cl.env, cl.env.BMX
    world.groundMat = mat
    cl.eyePos = E.Vector(0, 0, 100)
    cl:run(4)
    cl.particles = {}
    io.write(string.format("S %s %s %g %g %g %g %g %g\n", name, GROUND[mat], cam[1], cam[2], cam[3], target[1], target[2], target[3]))
    local wheels = {}
    local function ride(id, x, y, yaw, speed, turn, mask, seconds)
        local ent = cl:clientEntity(B.ClassFor(id))
        local C = ent:Cfg()
        ent:SetPos(E.Vector(x, y, world.groundZ + C.Wheel.radius - 1))
        ent:SetAngles(E.Angle(0, yaw, 0))
        ent:SetGrounded(true)
        ent:SetSkidding(mask > 0)
        ent:SetSkidWheels(mask)
        for _ = 1, math.floor(seconds * 60) do
            world.time = world.time + 1 / 60
            yaw = yaw + turn / 60
            ent:SetAngles(E.Angle(0, yaw, 0))
            ent:SetPos(ent:GetPos() + ent:GetForward() * (speed / 60))
            ent._vel = ent:GetForward() * speed
            ent:SetSpeedUPS(speed)
            ent:Draw()
            E.hook.Run("Think")
        end
        for _, w in ipairs(B.WheelDefs(ent:Bike(), C)) do
            local p = ent:LocalToWorld(w.pos)
            wheels[#wheels + 1] = string.format("W %g %g %g %g %g", p.x, p.y, p.z, w.radius or C.Wheel.radius, yaw)
        end
        ent:SetSkidding(false)
        ent:SetSkidWheels(0)
        ent:SetSpeedUPS(0)
    end
    run(ride, cl, world, B.Effects)
    -- the marks, through the real drawing
    local v, n = {}, 0
    E.mesh = {
        Begin = function() end, End = function() end,
        Position = function(p) v[#v + 1] = string.format("%g %g %g", p.x, p.y, p.z - world.groundZ) end,
        Color = function(r, g, b, a) v[#v] = v[#v] .. " " .. a v.c = r .. " " .. g .. " " .. b end,
        AdvanceVertex = function() if #v == 4 then io.write("Q ", table.concat(v, " "), " ", v.c, "\n") v = {} n = n + 1 end end,
    }
    cl.eyeVector = (E.Vector(target[1], target[2], target[3]) - E.Vector(cam[1], cam[2], cam[3])):GetNormalized()
    E.hook.Run("PostDrawOpaqueRenderables", false, false)
    -- the particles, moved as the engine moves them (air resistance, gravity)
    local alive = 0
    for _, p in ipairs(cl.particles) do
        local t = world.time - p.at
        if t < p.DieTime then
            alive = alive + 1
            local f, k = t / p.DieTime, (p.AirResistance or 0) / 100
            local d = k > 0 and (1 - math.exp(-k * t)) / k or t
            local g = p.Gravity and p.Gravity.z or 0
            local z = math.max(0.3, p.pos.z - world.groundZ + p.Velocity.z * d + 0.5 * g * t * t)
            io.write(string.format("P %g %g %g %g %g %d %d %d %g\n", p.pos.x + p.Velocity.x * d, p.pos.y + p.Velocity.y * d, z,
                p.StartSize + (p.EndSize - p.StartSize) * f, p.StartAlpha + (p.EndAlpha - p.StartAlpha) * f,
                p.color.r, p.color.g, p.color.b, p.StartLength or 0))
        end
    end
    for _, w in ipairs(wheels) do io.write(w, "\n") end
    for _, e in ipairs(cl.errors) do io.stderr:write(name, ": ", tostring(e), "\n") end
    io.stderr:write(string.format("%s: %d quads, %d particles alive of %d made\n", name, n, alive, #cl.particles))
end

scene("skid_concrete", 67, { 40, -150, 110 }, { 60, 10, 0 }, function(ride)
    ride("stock", -20, -20, 0, 220, 50, 2, 0.8)
    ride("dirtbike", -20, 60, 0, 220, -10, 3, 0.8)
end)
scene("skid_from_above", 67, { 75, 14, 230 }, { 75, 15, 0 }, function(ride)
    ride("stock", -20, -20, 0, 220, 50, 2, 0.8)
    ride("road", -20, 40, 0, 220, 30, 3, 0.8)
    ride("dirtbike", -20, 70, 0, 220, -10, 3, 0.8)
end)
scene("ride_on_dirt", 68, { 60, -170, 60 }, { 90, 0, 8 }, function(ride)
    ride("dh", -200, 0, 0, 420, 0, 0, 0.8)
end)
scene("skid_on_grass", 85, { 40, -160, 80 }, { 70, 0, 4 }, function(ride)
    ride("stock", -40, -10, 0, 220, 40, 2, 0.8)
end)
local function burst(what, strength, after)
    return function(_, cl, world, FX)
        FX.Burst(what, cl.env.Vector(0, 0, world.groundZ), FX.GroundKind(world.groundMat), strength)
        world.time = world.time + after
    end
end
scene("landing_concrete", 67, { 0, -120, 45 }, { 0, 0, 5 }, burst(1, 0.7, 0.25))
scene("landing_sand", 78, { 0, -120, 45 }, { 0, 0, 5 }, burst(1, 0.7, 0.25))
scene("crash_concrete", 67, { 0, -120, 45 }, { 0, 0, 10 }, burst(2, 0.8, 0.2))
scene("crash_dirt", 68, { 0, -120, 45 }, { 0, 0, 10 }, burst(2, 0.8, 0.2))
