--[[--------------------------------------------------------------------------
    The bike rental kiosk as it is seen (cl_geo_kiosk.lua, cl_kiosk.lua,
    entities/bmx_rental): a cabinet built round the HL2 vending machine that is still
    the entity's model, with nothing of that machine showing, no bigger than three in a
    row 70 units apart have room for, and a face that says what it is and shows the
    vehicles it rents.
----------------------------------------------------------------------------]]

local F = require("lib.fixture")
local MF = require("lib.meshfake")

local function scene()
    local sv, world = F.server()
    local E = sv.env
    local m = E.ents.Create("bmx_rental")
    m:SetPos(E.Vector(0, 0, 0))
    m:SetAngles(E.Angle(0, 0, 0))
    m:Spawn()
    local cl = F.client(world)
    cl.localPlayer = sv:player("Looker")
    return sv, m, cl
end

-- Every triangle of a group, as { a, b, c } of { x, y, z }.
local function tris(M, group)
    local out = {}
    for _, b in ipairs(M.groups[group].list or M.groups[group]) do
        local f = b.f
        for i = 1, #f, 24 do
            out[#out + 1] = { { f[i], f[i + 1], f[i + 2] }, { f[i + 8], f[i + 9], f[i + 10] }, { f[i + 16], f[i + 17], f[i + 18] } }
        end
    end
    return out
end

local function bounds(list)
    local lo, hi = { 1e9, 1e9, 1e9 }, { -1e9, -1e9, -1e9 }
    for _, t in ipairs(list) do
        for _, p in ipairs(t) do
            for k = 1, 3 do lo[k], hi[k] = math.min(lo[k], p[k]), math.max(hi[k], p[k]) end
        end
    end
    return lo, hi
end

-- How far along `axis` (1..3) in direction `s` the furthest surface over (u, v) is.
local function reach(list, axis, s, u, v)
    local iu, iv = axis % 3 + 1, (axis + 1) % 3 + 1
    local best
    for _, t in ipairs(list) do
        local a, b, c = t[1], t[2], t[3]
        local d = (b[iu] - a[iu]) * (c[iv] - a[iv]) - (c[iu] - a[iu]) * (b[iv] - a[iv])
        if math.abs(d) > 1e-9 then
            local wb = ((u - a[iu]) * (c[iv] - a[iv]) - (c[iu] - a[iu]) * (v - a[iv])) / d
            local wc = ((b[iu] - a[iu]) * (v - a[iv]) - (u - a[iu]) * (b[iv] - a[iv])) / d
            if wb >= -1e-6 and wc >= -1e-6 and wb + wc <= 1 + 1e-6 then
                local h = (a[axis] + wb * (b[axis] - a[axis]) + wc * (c[axis] - a[axis])) * s
                if not best or h > best then best = h end
            end
        end
    end
    return best
end

T.test("kiosk: the cabinet closes over the vending machine it stands for, on every side", function()
    local _, m, cl = scene()
    local M = cl.env.BMX.BikeGeo.Build({ kind = "kiosk" })
    local list = tris(M, "cabinet")
    local lo, hi = m:OBBMins(), m:OBBMaxs()
    local mins, maxs = { lo.x, lo.y, lo.z }, { hi.x, hi.y, hi.z }
    -- Look at the old model's box from the front, the back, both sides and above, over a
    -- grid with its edges in: there is cabinet outside it everywhere.
    local N = 12
    for _, side in ipairs({ { 1, 1 }, { 1, -1 }, { 2, 1 }, { 2, -1 }, { 3, 1 } }) do
        local axis, s = side[1], side[2]
        local iu, iv = axis % 3 + 1, (axis + 1) % 3 + 1
        local face = s > 0 and maxs[axis] or -mins[axis]
        for i = 0, N do
            for j = 0, N do
                local u = mins[iu] + (maxs[iu] - mins[iu]) * (0.001 + 0.998 * i / N)
                local v = mins[iv] + (maxs[iv] - mins[iv]) * (0.001 + 0.998 * j / N)
                local h = reach(list, axis, s, u, v)
                T.ok(h and h > face + 0.3, string.format("axis %d side %d at %.1f, %.1f: cabinet at %s, the machine at %.1f",
                    axis, s, u, v, tostring(h), face))
            end
        end
    end
end)

T.test("kiosk: it stays within a few units of the machine, so a row of them has room", function()
    local _, m, cl = scene()
    local M = cl.env.BMX.BikeGeo.Build({ kind = "kiosk" })
    local all = tris(M, "cabinet")
    for _, t in ipairs(tris(M, "awning")) do all[#all + 1] = t end
    local lo, hi = bounds(all)
    local mins, maxs = m:OBBMins(), m:OBBMaxs()
    T.ok(hi[2] - maxs.y <= 8 and mins.y - lo[2] <= 8, string.format("8 a side at most: %.1f to %.1f", lo[2], hi[2]))
    T.ok(hi[2] - lo[2] < 70 - 6, "machines 70 apart (Petopia's) stand clear of each other")
    T.ok(mins.x - lo[1] <= 3, "against a wall behind it: " .. lo[1])
    T.ok(hi[1] - maxs.x <= 14, "the awning is not in the way of who walks up: " .. hi[1])
    T.ok(math.abs(lo[3] - mins.z) < 0.1, "it stands on the floor the machine stands on: " .. lo[3])
    T.ok(hi[3] - maxs.z <= 8, "no taller than a doorway takes: " .. hi[3])
end)

T.test("kiosk: the entity draws the cabinet and never the vending machine", function()
    local _, m, cl = scene()
    local E = cl.env
    local B, BM = E.BMX, E.BMX.BikeMesh
    MF.enable(cl)
    m:SetPos(E.Vector(300, 40, 60))
    m:SetAngles(E.Angle(0, 90, 0))
    E.EyePos = function() return E.Vector(200, 0, 10) end
    local own, groups, under = 0, {}, nil
    m.DrawModel = function() own = own + 1 end
    local real = BM.DrawGroup
    BM.DrawGroup = function(model, name, mtx, ...)
        groups[name], under = (groups[name] or 0) + 1, mtx
        return real(model, name, mtx, ...)
    end
    local class = cl.classes and cl.classes.bmx_rental or E.scripted_ents.GetStored("bmx_rental").t
    class.Draw(m)       -- (the model is not built on the frame it is first asked for)
    T.eq(next(groups), nil, "plain boxes until it is built")
    for _ = 1, 8000 do
        class.Think(m)
        if B.Kiosk.Model() then break end
    end
    T.ok(B.Kiosk.Model(), "built from Think, with nobody looking at it")
    class.Draw(m)
    T.eq(groups.cabinet, 1, "the cabinet")
    T.eq(groups.awning, 1, "the awning")
    -- its face to the entity's front, its left to the entity's left
    for _, p in ipairs({ E.Vector(20, 0, 0), E.Vector(0, 20, 0), E.Vector(0, 0, 20) }) do
        T.near((under:Apply(p) - m:LocalToWorld(p)):Length(), 0, 1e-6, "placed as the entity is")
    end
    T.eq(own, 0, "the vending machine's model is never drawn")
    T.eq(#cl.errors, 0, tostring(cl.errors[1]))
end)

T.test("kiosk: with nobody near it for twenty minutes its model is still there to walk back to", function()
    local _, m, cl = scene()
    local E = cl.env
    local B = E.BMX
    MF.enable(cl)
    local class = cl.classes and cl.classes.bmx_rental or E.scripted_ents.GetStored("bmx_rental").t
    E.EyePos = function() return E.Vector(200, 0, 10) end
    for _ = 1, 8000 do
        class.Think(m)
        class.Draw(m)
        if B.Kiosk.Model() then break end
    end
    local model = B.Kiosk.Model()
    T.ok(model, "built")
    -- nothing draws it, and no idle model is kept
    E.GetConVar("bmx_model_keep"):SetInt(0)
    local now = E.RealTime()
    E.RealTime = function() return now end
    for _ = 1, 240 do
        now = now + 5
        class.Think(m)
        B.BikeMesh.Sweep(now)
    end
    T.ok(not model.cleared, "not let go while a kiosk stands there")
    T.eq(B.Kiosk.Model(), model, "and the same one")
end)

T.test("kiosk: taken away, it leaves none of its plain boxes behind", function()
    local _, m, cl = scene()
    local E = cl.env
    E.GetConVar("bmx_bike_model"):SetInt(0)
    E.EyePos = function() return E.Vector(200, 0, 10) end
    local class = cl.classes and cl.classes.bmx_rental or E.scripted_ents.GetStored("bmx_rental").t
    class.Draw(m)
    local boxes = {}
    for _, b in pairs(m.prims or {}) do if b then boxes[#boxes + 1] = b end end
    T.ok(#boxes > 0, "drawn with clientside boxes")
    class.OnRemove(m)
    for _, b in ipairs(boxes) do T.ok(not E.IsValid(b), "removed") end
    T.eq(m.prims, nil, "and forgotten")
    class.OnRemove(m)       -- (a second time is no error)
end)

T.test("kiosk: the face says what it is, and the glass has a picture of every vehicle it rents", function()
    local _, m, cl = scene()
    local E = cl.env
    local B = E.BMX
    local said, shown, last = {}, {}, nil
    E.draw.SimpleText = function(t) said[#said + 1] = t end
    local mat = E.Material
    E.Material = function(p, ...) local r = mat(p, ...) shown[r] = p return r end
    local drawn = {}
    E.surface.SetMaterial = function(x) last = shown[x] end
    E.surface.DrawTexturedRect = function(x, y, w, h) drawn[#drawn + 1] = { last, x, y, w, h } end
    local function look(x) said, drawn = {}, {} E.EyePos = function() return E.Vector(x, 0, 10) end B.Kiosk.Draw(m) end

    B.Kiosk.LoadPictures()
    local want, n = {}, 0
    for _, sec in ipairs(B.Rental.Catalog()) do
        for _, it in ipairs(sec.items) do want[it.icon] = true n = n + 1 end
    end
    T.ok(n > 10, "there are vehicles to show")
    local loaded = 0
    for _ in pairs(shown) do loaded = loaded + 1 end
    T.ok(loaded <= 1, "the pictures are not all read on the frame a kiosk appears: " .. loaded)
    -- one is read every 0.05 s, which is four ticks: enough of them for however many there are
    for _ = 1, n * 4 + 8 do cl:tick() end

    look(150)
    local text = table.concat(said, "|")
    T.ok(text:find("BIKE RENTAL", 1, true) and text:find("FREE", 1, true) and text:find("press E", 1, true), text)
    T.eq(#drawn, n, "one picture a vehicle")
    local g = B.BikeGeo.Kiosk.glass
    local w, h = g.half / 0.05, (g.z1 - g.z0) / 2 / 0.05
    for i, d in ipairs(drawn) do
        T.ok(want[d[1]], "a rented vehicle's own: " .. tostring(d[1]))
        want[d[1]] = nil
        T.ok(d[2] >= -w and d[2] + d[4] <= w and d[3] >= -h and d[3] + d[5] <= h, "inside the glass: " .. d[1])
        for j = 1, i - 1 do
            local o = drawn[j]
            T.ok(d[2] >= o[2] + o[4] or o[2] >= d[2] + d[4] or d[3] >= o[3] + o[5] or o[3] >= d[3] + d[5], "over no other one")
        end
    end
    T.eq(next(want), nil, "none left out")

    look(-150)
    T.eq(#said + #drawn, 0, "nothing of its face from behind")
    look(1200)
    T.eq(#drawn, 0, "no pictures from across the map")
    T.ok(#said > 0, "but it still reads as a rental")
    look(4000)
    T.eq(#said + #drawn, 0, "and far off, a lit header with nothing written")
end)

T.test("kiosk: any number of pictures fits the window", function()
    local _, _, cl = scene()
    local L = cl.env.BMX.Kiosk.Layout
    for n = 1, 60 do
        local side, at = L(n, 1000, 1200, 12)
        T.eq(#at, n, n .. " places")
        T.ok(side > 100, n .. " are big enough to see: " .. side)
        for _, p in ipairs(at) do
            T.ok(p[1] >= -500 and p[1] + side <= 500 and p[2] >= -600 and p[2] + side <= 600, n .. ": inside")
        end
    end
    local _, none = L(0, 1000, 1200, 12)
    T.eq(#none, 0, "and none is no error")
end)
