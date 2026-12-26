--[[--------------------------------------------------------------------------
    What is written on the vehicles: lua/bmx/cl_livery.lua (the words and shapes),
    the decals and the tyres' lettering in the models (cl_bikegeo.lua, cl_geo_*.lua),
    and the materials they are drawn with (cl_bikemesh.lua).

    One texture of each kind used to be shared by every vehicle, so the cruiser, the
    mini, the road bike and the dirt bike all said 20 inches. Each has its own now, and
    this file holds it to the wheel the vehicle is registered with, and holds every
    graphic to its surface: the right way round, a hair above the paint, and under
    nothing else.
----------------------------------------------------------------------------]]

local F = require("lib.fixture")
local MF = require("lib.meshfake")
local gmod = require("lib.gmod")
local SIZES = dofile(gmod.ROOT .. "/tools/bike/sizes.lua")

-- The builders and the liveries in a stock Lua, as the offline tools run them.
local geoEnv = setmetatable({ BMX = {} }, { __index = _G })
do
    local files = { "cl_bikegeo.lua", "cl_livery.lua" }
    local p = io.popen('ls "' .. gmod.ROOT .. '/lua/bmx/"')
    for f in p:lines() do if f:match("^cl_geo_.*%.lua$") then files[#files + 1] = f end end
    p:close()
    for _, f in ipairs(files) do
        local chunk = assert(loadfile(gmod.ROOT .. "/lua/bmx/" .. f))
        setfenv(chunk, geoEnv)
        chunk()
    end
end
local G, LV = geoEnv.BMX.BikeGeo, geoEnv.BMX.Livery

-- Opaque triangles of one group, found by where they are.
local CELL = 1.0
local function index(M, group)
    local cells = {}
    local function put(k, t) local c = cells[k] if not c then c = {} cells[k] = c end c[#c + 1] = t end
    for _, b in ipairs(M.groups[group]) do
        if b.mat ~= "decal" and b.mat ~= "tyretext" then
            local f = b.f
            for o = 0, #f - 24, 24 do
                local t = { { f[o + 1], f[o + 2], f[o + 3] }, { f[o + 9], f[o + 10], f[o + 11] }, { f[o + 17], f[o + 18], f[o + 19] } }
                local lo, hi = {}, {}
                for q = 1, 3 do
                    lo[q] = math.floor(math.min(t[1][q], t[2][q], t[3][q]) / CELL)
                    hi[q] = math.floor(math.max(t[1][q], t[2][q], t[3][q]) / CELL)
                end
                for x = lo[1], hi[1] do for y = lo[2], hi[2] do for z = lo[3], hi[3] do
                    put(x .. "," .. y .. "," .. z, t)
                end end end
            end
        end
    end
    return cells
end

-- The nearest crossing of the ray p + n t, t0 < t < t1 (t1 - t0 short), or nil.
local function hit(cells, p, n, t0, t1)
    local best
    local seen = {}
    for s = 0, 4 do
        local at = G.vec.add(p, G.vec.mul(n, t0 + (t1 - t0) * s / 4))
        local c = cells[math.floor(at[1] / CELL) .. "," .. math.floor(at[2] / CELL) .. "," .. math.floor(at[3] / CELL)]
        for _, t in ipairs(c or {}) do
            if not seen[t] then
                seen[t] = true
                local e1, e2 = G.vec.sub(t[2], t[1]), G.vec.sub(t[3], t[1])
                local h = G.vec.cross(n, e2)
                local det = G.vec.dot(e1, h)
                if math.abs(det) > 1e-9 then
                    local s0 = G.vec.sub(p, t[1])
                    local u = G.vec.dot(s0, h) / det
                    local q = G.vec.cross(s0, e1)
                    local w = G.vec.dot(n, q) / det
                    local d = G.vec.dot(e2, q) / det
                    if u >= -1e-6 and w >= -1e-6 and u + w <= 1 + 1e-6 and d > t0 and d < t1 and (not best or d < best) then best = d end
                end
            end
        end
    end
    return best
end

-- How a graphic lies on its surface: { n, floating, covered, least, most }.
local function lies(M, group, b)
    local cells = index(M, group)
    local L = { n = 0, floating = 0, covered = 0, least = 1, most = 0 }
    for i = 1, #b.v, 6 do                      -- one triangle of each pair is enough
        local p1, p2, p3 = b.v[i], b.v[i + 1], b.v[i + 2]
        local p = G.vec.mul(G.vec.add(G.vec.add(p1.p, p2.p), p3.p), 1 / 3)
        local nrm = G.vec.norm(G.vec.add(G.vec.add(p1.n, p2.n), p3.n))
        L.n = L.n + 1
        local d = hit(cells, p, G.vec.mul(nrm, -1), -0.03, 0.3)
        if d then L.least, L.most = math.min(L.least, d), math.max(L.most, d) else L.floating = L.floating + 1 end
        if hit(cells, p, nrm, 0.03, 0.6) then L.covered = L.covered + 1 end
    end
    return L
end

-- Every vehicle of ours that is drawn as a built model: its registry entry and that model,
-- built at the registry's own size. A model is some twenty megabytes, so only its
-- lettering is kept, and how each graphic lies, worked out while the rest is there.
local vehicles
local function each()
    if vehicles then return vehicles end
    vehicles = {}
    local _, world = F.server()
    local cl = F.client(world)
    local B = cl.env.BMX
    local ids = {}
    for id, def in pairs(B.Bikes) do if def.look and not def.debugOnly then ids[#ids + 1] = id end end
    table.sort(ids)
    for _, id in ipairs(ids) do
        local def = B.Bikes[id]
        local W = B.ConfigFor(def).Wheel
        local opt
        if def.look == "bmx" then
            opt = { k = W.wheelbase / 39, radius = W.radius, barBack = def.barBack }
        else
            local S = SIZES[def.look]
            opt = { kind = def.look, k = math.max(W.wheelbase, 1) / 39, wheelbase = W.wheelbase, radius = W.radius,
                    rearRadius = S.rearRadius, seat = S.seat, restLength = S.restLength, extra = S.extra }
        end
        local M = G.Build(opt)
        local kept = { order = {}, groups = {} }
        for _, g in ipairs(M.order) do
            for _, b in ipairs(M.groups[g]) do
                if b.mat == "decal" or b.mat == "tyretext" then
                    if not kept.groups[g] then kept.groups[g] = {} kept.order[#kept.order + 1] = g end
                    table.insert(kept.groups[g], b)
                    if b.mat == "decal" then b.lies = lies(M, g, b) end
                end
            end
        end
        vehicles[#vehicles + 1] = { id = id, def = def, radius = W.radius, M = kept,
                                    livery = LV.Id(def.livery or id, def.look) }
    end
    return vehicles
end

local function buckets(M, role)
    local out = {}
    for _, g in ipairs(M.order) do
        for _, b in ipairs(M.groups[g]) do if b.mat == role then out[#out + 1] = { group = g, b = b } end end
    end
    return out
end

-- A tyre size as it is written, as the wheel's radius in units (an inch across a unit).
local function radiusOf(size)
    local w, bead = size:match("^(%d+) x (%d+)C$")                    -- 700 x 28C: the bead seat is 622 mm
    if w then return (622 + 2 * tonumber(bead)) / 25.4 / 2 end
    local mm, ratio, rim = size:match("^(%d+)/(%d+)%-(%d+)$")         -- 80/100-21
    if mm then return (tonumber(rim) + 2 * tonumber(mm) * tonumber(ratio) / 100 / 25.4) / 2 end
    local inch, r2 = size:match("^([%d%.]+)%-(%d+)$")                 -- 2.50-17
    if inch then return (tonumber(r2) + 2 * tonumber(inch)) / 2 end
    return tonumber(size:match("^([%d%.]+) x [%d%.]+$")) / 2           -- 24 x 2.30
end

local function words(sheet)
    local out = {}
    for _, rg in ipairs(sheet.regions) do
        for _, op in ipairs(rg.ops) do if op[1] == "text" then out[#out + 1] = op[2] end end
    end
    return out
end

T.test("livery: every vehicle with lettering has its own, and its tyres say the size of its wheels", function()
    local seen, lettered = {}, 0
    for _, v in ipairs(each()) do
        local d, t = buckets(v.M, "decal"), buckets(v.M, "tyretext")
        if #d > 0 or #t > 0 then
            lettered = lettered + 1
            local own = LV.all[v.livery]
            T.ok(own and v.livery ~= "plain", v.id .. " has a livery of its own: " .. v.livery)
            T.ok(not seen[v.livery], v.id .. " shares its livery with no other vehicle")
            seen[v.livery] = v.id
            T.ok(own.size, v.id .. "'s livery has a size")
            local r = radiusOf(own.size)
            T.between(r / v.radius, 0.95, 1.05, string.format("%s: %s on a wheel of radius %.1f", v.id, own.size, v.radius))
            if #d > 0 then T.ok(own.decal, v.id .. " has a graphic for its decal") end
            if #t > 0 then
                local n = 0
                for _, w in ipairs(words(own.tyre)) do if w == own.size then n = n + 1 end end
                T.eq(n, 2, v.id .. ": the size is on the tyre, twice round")
            end
        end
    end
    T.ok(lettered >= 15, "vehicles with lettering: " .. lettered)
end)

T.test("livery: the vehicles whose frames were blank have a graphic now", function()
    local has = {}
    for _, v in ipairs(each()) do has[v.id] = #buckets(v.M, "decal") > 0 end
    for _, id in ipairs({ "stock", "cruiser", "mini", "road", "fixie", "dh", "twinlink", "fourbar", "highpivot",
                          "ebike", "emoto", "dirtbike", "moped", "city", "tandem", "trail" }) do
        T.ok(has[id], id .. " has a frame graphic")
    end
end)

T.test("livery: no two frame graphics say the same, and none says another bike's wheel size", function()
    local said = {}
    for _, v in ipairs(each()) do
        if #buckets(v.M, "decal") > 0 then
            local all = table.concat(words(LV.Sheet(v.livery, "decal")), " | ")
            T.ok(#all > 0, v.id .. " says something")
            T.ok(not said[all], v.id .. " says what " .. tostring(said[all]) .. " says: " .. all)
            said[all] = v.id
            for inch in all:gmatch('(%d+)"') do T.eq(tonumber(inch), v.radius * 2, v.id .. ": " .. all) end
            if all:find("700c", 1, true) then T.between(v.radius, 13.2, 14, v.id .. ": 700c") end
        end
    end
end)

-- To the right of someone looking at it from outside is where u grows, and up where v falls:
-- (dP/du x dP/dv) . n is negative then, and positive for a mirrored word.
T.test("livery: every word reads the right way round, on both sides, front and rear", function()
    for _, v in ipairs(each()) do
        for _, role in ipairs({ "decal", "tyretext" }) do
            local L, R = 0, 0
            for _, q in ipairs(buckets(v.M, role)) do
                local bad, n = 0, 0
                for i = 1, #q.b.v, 3 do
                    local a, b, c = q.b.v[i], q.b.v[i + 1], q.b.v[i + 2]
                    local e1, e2 = G.vec.sub(b.p, a.p), G.vec.sub(c.p, a.p)
                    local u1, v1, u2, v2 = b.u - a.u, b.v - a.v, c.u - a.u, c.v - a.v
                    local det = u1 * v2 - u2 * v1
                    -- dP/du x dP/dv = (e1 x e2) / det
                    if G.vec.dot(G.vec.cross(e1, e2), a.n) * det >= 0 then bad = bad + 1 end
                    n = n + 1
                    if a.n[2] > 0.3 then L = L + 1 elseif a.n[2] < -0.3 then R = R + 1 end
                end
                T.eq(bad, 0, v.id .. "/" .. q.group .. "/" .. role .. ": mirrored triangles of " .. n)
            end
            if #buckets(v.M, role) > 0 then T.ok(L > 20 and R > 20, v.id .. "/" .. role .. " is on both sides: " .. L .. ", " .. R) end
        end
    end
end)

T.test("livery: every frame graphic lies a hair above its surface, and nothing cuts through or covers it", function()
    local bad = {}
    for _, v in ipairs(each()) do
        for _, q in ipairs(buckets(v.M, "decal")) do
            T.ok(q.b.detail, v.id .. ": a detail part, so a bike far away skips it")
            T.between(q.b.tris, 40, 3000, v.id .. "/" .. q.group .. ": triangles")
            local L = q.b.lies
            local function want(ok, what) if not ok then bad[#bad + 1] = v.id .. "/" .. q.group .. " " .. what end end
            want(L.floating == 0, L.floating .. " of " .. L.n .. " parts have no surface under them")
            want(L.covered == 0, L.covered .. " of " .. L.n .. " parts have something over them")
            want(L.least >= 0.005 and L.most <= 0.05, string.format("stands off %.3f to %.3f", L.least, L.most))
        end
    end
    T.eq(#bad, 0, table.concat(bad, "; "))
end)

T.test("livery: each sheet is what the renderer takes, and nothing is drawn off its region", function()
    local pow2 = { [64] = true, [128] = true, [256] = true, [512] = true, [1024] = true, [2048] = true }
    for id, l in pairs(LV.all) do
        for _, role in ipairs({ "tyretext", "decal" }) do
            local s, tag = LV.Sheet(id, role), id .. "/" .. role
            T.ok(pow2[s.w] and pow2[s.h] and s.w * s.h * 4 <= 1024 * 1024, tag .. ": a texture of at most a megabyte: " .. s.w .. "x" .. s.h)
            for _, rg in ipairs(s.regions) do
                T.ok(rg[1] >= 0 and rg[2] >= 0 and rg[1] + rg[3] <= s.w and rg[2] + rg[4] <= s.h, tag .. ": the region is on the texture")
                for _, op in ipairs(rg.ops) do
                    if op[1] == "poly" then
                        local turn, ok = 0, true
                        for i, p in ipairs(op[3]) do
                            local a, b = op[3][i % #op[3] + 1], op[3][(i + 1) % #op[3] + 1]
                            local cr = (a.x - p.x) * (b.y - a.y) - (a.y - p.y) * (b.x - a.x)
                            if cr < -1e-6 then ok = false end
                            turn = turn + cr
                            T.ok(p.x >= 0 and p.x <= rg.vw + 1e-6 and p.y >= 0 and p.y <= rg.vh, tag .. ": a shape's corner is on the region: " .. p.x .. ", " .. p.y)
                        end
                        T.ok(ok and turn > 0, tag .. ": a shape is convex and wound the way the game draws")
                    else
                        local x0 = op[8] == 1 and op[4] - op[6] / 2 or op[4]
                        T.ok(LV.FONTS[op[3]], tag .. ": its font is one of ours")
                        T.ok(x0 >= 0 and x0 + op[6] <= rg.vw + 1e-6, tag .. ": '" .. op[2] .. "' keeps to its region")
                    end
                end
            end
        end
    end
end)

T.test("livery: the decals' u and v stay inside one region of the vehicle's own sheet", function()
    for _, v in ipairs(each()) do
        local s = LV.Sheet(v.livery, "decal")
        local used = {}
        for _, q in ipairs(buckets(v.M, "decal")) do
            for i = 1, #q.b.v, 3 do
                local found
                for r, rg in ipairs(s.regions) do
                    local inside = true
                    for k = 0, 2 do
                        local x, y = q.b.v[i + k].u * s.w, q.b.v[i + k].v * s.h
                        if x < rg[1] - 0.01 or x > rg[1] + rg[3] + 0.01 or y < rg[2] - 0.01 or y > rg[2] + rg[4] + 0.01 then inside = false end
                    end
                    if inside then found = r end
                end
                if not found then T.ok(false, v.id .. ": a triangle across two regions") return end
                used[found] = true
            end
        end
        if next(used) then
            for r in ipairs(s.regions) do T.ok(used[r], v.id .. ": region " .. r .. " of its sheet is on the bike") end
        end
    end
end)

T.test("livery: a bike from another addon gets the model's lettering, or one that names no size", function()
    T.eq(LV.Id(nil, nil), "stock", "the BMX model, asked for without a vehicle")
    T.eq(LV.Id("cruiser", "bmx"), "cruiser", "one of the family")
    T.eq(LV.Id("somebodys_bmx", "bmx"), "plain", "somebody's own BMX: its wheels could be any size")
    T.eq(LV.Id("somebodys_racer", "road"), "road", "somebody's bike drawn as our road bike")
    T.eq(LV.Id("somebodys_bmx", "somebodys_model"), "plain", "a model of their own with our wheel on it")
    for _, role in ipairs({ "decal", "tyretext" }) do
        for _, w in ipairs(words(LV.Sheet("plain", role))) do
            T.ok(not w:find('%d+"') and not w:find("%d x %d"), "plain names no size: " .. w)
        end
    end
end)

-- ---- in the game's drawing ------------------------------------------------------------

-- A client that records which materials are drawn with and when a texture is made.
local function client()
    local _, world = F.server()
    local cl = F.client(world)
    MF.enable(cl)
    local E = cl.env
    local R = { drawn = {}, made = {}, filled = 0, mats = {} }
    E.render.SetMaterial = function(m) if m and m.name then R.drawn[m.name:gsub("_%d+$", "")] = true end end
    local rt = E.GetRenderTargetEx
    E.GetRenderTargetEx = function(name, ...) R.made[#R.made + 1] = name return rt(name, ...) end
    E.cam.Start2D = function() R.filled = R.filled + 1 end
    E.BMX.BikeMesh.Clear()
    return cl, E, R
end

-- (Named here and built from the registry, so a vehicle added with lettering is covered.)
T.test("livery (client): every vehicle draws with its own lettering, all of it made before the frame that first shows it", function()
    local cl, E, R = client()
    local B, n = E.BMX, 0
    for _, v in ipairs(each()) do
        local want = {}
        for _, role in ipairs({ "decal", "tyretext" }) do
            if #buckets(v.M, role) > 0 then want[#want + 1] = "bmx_" .. role .. "_" .. v.livery end
        end
        if #want > 0 then
            n = n + 1
            local ent = cl:clientEntity(B.ClassFor(v.id))
            ent:SetPos(E.Vector(0, 0, ent:Cfg().Wheel.radius))
            cl.eyePos = E.Vector(-80, 0, 40)
            local shown, before = false, 0
            for _ = 1, 8000 do
                before = #R.made
                R.drawn = {}
                MF.draw(cl, ent)
                if #cl.groups > 0 then shown = true break end
            end
            T.ok(shown, v.id .. ": the model is built")
            T.eq(#R.made, before, v.id .. ": no texture is made in the frame that first shows it")
            local lettering = {}
            for name in pairs(R.drawn) do
                if name:find("^bmx_decal") or name:find("^bmx_tyretext") then lettering[#lettering + 1] = name end
            end
            table.sort(lettering)
            table.sort(want)
            T.eq(table.concat(lettering, " "), table.concat(want, " "), v.id .. ": its own lettering and nobody else's")
            ent:Remove()
        end
    end
    T.ok(n >= 15, "vehicles tried: " .. n)
    T.eq(#cl.errors, 0, "no errors: " .. table.concat(cl.errors, " | "))
end)

T.test("livery (client): bmx_lettering 0 draws the bike without it, and it comes back", function()
    local cl, E, R = client()
    local ent = cl:clientEntity(E.BMX.ClassFor("road"))
    ent:SetPos(E.Vector(0, 0, 13.8))
    cl.eyePos = E.Vector(-80, 0, 40)
    T.ok(MF.ready(cl, ent), "built")
    local function lettered()
        R.drawn = {}
        MF.draw(cl, ent)
        T.ok(R.drawn.bmx_rubber, "the bike is drawn")
        return R.drawn.bmx_decal_road, R.drawn.bmx_tyretext_road
    end
    local d, t = lettered()
    T.ok(d and t, "on: both")
    E.GetConVar("bmx_lettering"):SetString("0")
    d, t = lettered()
    T.ok(not d and not t, "off: neither")
    E.GetConVar("bmx_lettering"):SetString("1")
    d, t = lettered()
    T.ok(d and t, "on again: both")
end)

T.test("livery (client): the textures are drawn again in turn, never two in a frame", function()
    local cl, E, R = client()
    local BM, t = E.BMX.BikeMesh, 100
    E.RealTime = function() return t end
    for _, r in ipairs({ "decal:road", "tyretext:road", "decal:city", "tyretext:moped" }) do BM.Material(r) end
    local pre = E.hook.GetTable().PreRender["BMX.BikeDecal"]
    T.ok(pre, "a PreRender hook")
    R.filled = 0
    pre()
    T.eq(R.filled, 1, "a new texture is drawn once more at the next frame's start")
    local most, total = 0, 0
    for _ = 1, 600 do
        t = t + 0.02
        R.filled = 0
        pre()
        most, total = math.max(most, R.filled), total + R.filled
    end
    T.eq(most, 1, "one a frame at most")
    T.between(total, 4, 6, "all four in twelve seconds, and not much more")
    E.GetConVar("bmx_lettering"):SetString("0")
    t, R.filled = t + 60, 0
    pre()
    T.eq(R.filled, 0, "and none with the lettering switched off, when nothing shows them")
    E.GetConVar("bmx_lettering"):SetString("1")
    pre()
    T.eq(R.filled, 1, "switched on again, they are drawn again")
end)
