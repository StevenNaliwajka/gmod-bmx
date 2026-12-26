--[[--------------------------------------------------------------------------
    bmx/cl_park_detail.lua

    WHAT A PARK PIECE IS MADE OF. BMX.Park.Build gives a ramp's shape, one flat
    colour a surface; this adds what a built one has on it: sheets of ply with
    their seams, screws and grain, a steel plate at the foot, a timber frame
    down the sides, joints, chips and a steel edge on concrete, wax where a
    ledge is ground, worn coping, clods on a dirt jump.

    IT IS PAINT, NOT SHAPE. Every mark is a flat polygon cut to the face it is
    on (Sutherland-Hodgman, `rect` below) and stood off it by a hair, at most
    D.LIFT units, so nothing here can stick out over an edge or tell a rider
    something about the collision that is not so. Build's hulls, faces and grind
    lines are read, never changed.

    COLOURED TRIANGLES ONLY, like the piece itself (cl_park.lua): no texture, no
    file, the same material. One more mesh per distinct piece, at most D.MAX_TRIS
    triangles, drawn right after the piece's own.

    NEVER MADE IN A DRAW. The first draw of a kind only asks for its detail; a
    Think makes one kind at a time, outside the drawing, and takes itself off when
    the list is empty. Past D.FAR units (stretched by bmx_lod_scale, as the
    vehicles' levels are; 0 = always) it is not drawn: the marks are under a pixel
    there and a hair's depth is no longer told apart. bmx_park_detail 0 turns it
    all off.

    D.Build(b) is plain arithmetic, so the offline suite (tests/test_park.lua) and
    the renders (tools/bike/export_park.lua) run the very same thing.
----------------------------------------------------------------------------]]

BMX = BMX or {}
local P = BMX.Park
P.Detail = P.Detail or {}
local D = P.Detail

D.MAX_TRIS = 3000       -- a piece
D.LIFT     = 0.25       -- the furthest any mark stands off its face
D.FAR      = 1800       -- units: not drawn past this

local abs, floor, ceil, max, min, sqrt = math.abs, math.floor, math.ceil, math.max, math.min, math.sqrt

-- The marks' colours, beside the surfaces' own (sh_park.lua). A mark is a face
-- like Build's, { key, pts }, with its normal `n`, so it is shaded by the same rule
-- (P.Triangles).
for k, c in pairs({
    ply_a       = { 174, 131, 86 },     -- sheets of ply, no two cut from one log
    ply_b       = { 162, 120, 77 },
    ply_c       = { 180, 138, 94 },
    grain       = { 148, 107, 66 },
    seam        = { 92, 66, 42 },
    screw       = { 74, 62, 52 },
    plate       = { 152, 158, 168 },    -- the steel at a ramp's foot and lip
    stud        = { 186, 148, 102 },    -- the frame, and the dark between its timbers
    hollow      = { 96, 70, 46 },
    deck_a      = { 156, 158, 164 },
    deck_b      = { 143, 145, 152 },
    deck_seam   = { 88, 90, 96 },
    joint       = { 98, 100, 106 },     -- concrete
    chip        = { 184, 182, 176 },
    grime       = { 120, 121, 124 },
    edge_steel  = { 176, 182, 194 },
    wax         = { 92, 88, 86 },
    worn        = { 240, 240, 244 },    -- steel rubbed bright, and rubbed dark
    scuffed     = { 156, 158, 166 },
    weld        = { 134, 139, 150 },
    clod_dark   = { 84, 60, 39 },
    clod_light  = { 142, 107, 73 },
    packed      = { 127, 96, 66 },
    amber       = { 236, 150, 40 },
}) do P.Colors[k] = c end

-- How far each layer stands off: a sheet's tint, what lies on it, what lies on that.
local L1, L2, L3 = 0.08, 0.16, D.LIFT

--------------------------------------------------------------------------
-- A face as a flat sheet to draw on: two axes, its outline in them, and the
-- way out of the piece.
--------------------------------------------------------------------------
-- Worked in plain { x, y, z } tables: an engine Vector answers every .x through a
-- call, and this reads tens of thousands of them for a spine.
local function plain(v) return { x = v.x, y = v.y, z = v.z } end
local function dot(a, b) return a.x * b.x + a.y * b.y + a.z * b.z end
local function away(n) return { x = -n.x, y = -n.y, z = -n.z } end
local function cross(a, b)
    return { x = a.y * b.z - a.z * b.y, y = a.z * b.x - a.x * b.z, z = a.x * b.y - a.y * b.x }
end

-- The way out of a face, as Build does not wind them. A face that looks up is
-- the top of something. An upright one has its solid behind it: the hull it is a
-- side of, which is the one whose corners it shares.
local function outward(n, pts, hulls)
    if n.z > 0.15 then return n elseif n.z < -0.15 then return away(n) end
    local best, way
    local d0 = dot(n, pts[1])
    for _, h in ipairs(hulls) do
        local lo, hi = 0, 0
        for _, p in ipairs(h) do
            local d = dot(n, p) - d0
            lo, hi = min(lo, d), max(hi, d)
            if lo < -0.01 and hi > 0.01 then break end
        end
        if lo >= -0.01 or hi <= 0.01 then
            local far = 0
            for _, q in ipairs(pts) do
                local near = math.huge
                for _, p in ipairs(h) do
                    local x, y, z = p.x - q.x, p.y - q.y, p.z - q.z
                    near = min(near, x * x + y * y + z * z)
                end
                far = far + near
            end
            if not best or far < best then best, way = far, hi <= 0.01 and 1 or -1 end
        end
    end
    return way == -1 and away(n) or n
end

-- `u` is level and `v` climbs. On a face that looks up along x (a strip of a
-- ramp, any flat top) u is y and v runs with +x, so that strips laid end to end
-- can carry one measure of the way along (`runs`, below).
local function sheet(face, hulls)
    local pts = {}
    for i, p in ipairs(face.pts) do pts[i] = plain(p) end
    local o, p2, p3 = pts[1], pts[2], pts[3]
    local n = cross({ x = p2.x - o.x, y = p2.y - o.y, z = p2.z - o.z }, { x = p3.x - o.x, y = p3.y - o.y, z = p3.z - o.z })
    local len = sqrt(dot(n, n))
    if len < 1e-6 then return nil end
    n = outward({ x = n.x / len, y = n.y / len, z = n.z / len }, pts, hulls)
    local u, v
    if abs(n.y) < 1e-3 and n.z > 0.15 then
        u, v = { x = 0, y = 1, z = 0 }, { x = n.z, y = 0, z = -n.x }
    else
        local h = sqrt(n.x * n.x + n.y * n.y)
        u = { x = -n.y / h, y = n.x / h, z = 0 }
        if u.x < -1e-6 or (abs(u.x) <= 1e-6 and u.y < 0) then u = away(u) end
        v = cross(u, n)
        if v.z < 0 then v = away(v) end
    end
    local F = { key = face.key, n = n, normal = Vector(n.x, n.y, n.z), u = u, v = v, o = o,
        du = dot(u, o), dv = dot(v, o), poly = {} }
    F.u0, F.u1, F.v0, F.v1 = math.huge, -math.huge, math.huge, -math.huge
    local area = 0
    for i, p in ipairs(pts) do
        local a, b = dot(u, p), dot(v, p)
        F.poly[i] = { a, b }
        F.u0, F.u1, F.v0, F.v1 = min(F.u0, a), max(F.u1, a), min(F.v0, b), max(F.v1, b)
    end
    for i, a in ipairs(F.poly) do
        local b = F.poly[i % #F.poly + 1]
        area = area + a[1] * b[2] - a[2] * b[1]
    end
    F.wind = area >= 0 and 1 or -1
    return F
end

--------------------------------------------------------------------------
-- Marks
--------------------------------------------------------------------------
-- A polygon in a face's own axes, cut to the face, `lift` off it. Returns how
-- many triangles it added.
local function mark(out, F, poly, key, lift)
    if out.tris >= D.MAX_TRIS then return end
    local cut = poly
    local E = F.poly
    for i = 1, #E do
        local a, b = E[i], E[i % #E + 1]
        local ex, ey = (b[1] - a[1]) * F.wind, (b[2] - a[2]) * F.wind
        local kept = {}
        local p = cut[#cut]
        local dp = ex * (p[2] - a[2]) - ey * (p[1] - a[1])
        for j = 1, #cut do
            local q = cut[j]
            local dq = ex * (q[2] - a[2]) - ey * (q[1] - a[1])
            if (dp >= 0) ~= (dq >= 0) then
                local t = dp / (dp - dq)
                kept[#kept + 1] = { p[1] + (q[1] - p[1]) * t, p[2] + (q[2] - p[2]) * t }
            end
            if dq >= 0 then kept[#kept + 1] = q end
            p, dp = q, dq
        end
        cut = kept
        if #cut < 3 then return end
    end
    if out.tris + #cut - 2 > D.MAX_TRIS then return end
    -- a sliver nobody would see
    local area = 0
    for i = 2, #cut - 1 do
        area = area + abs((cut[i][1] - cut[1][1]) * (cut[i + 1][2] - cut[1][2])
            - (cut[i][2] - cut[1][2]) * (cut[i + 1][1] - cut[1][1]))
    end
    if area < 0.02 then return end
    local pts = {}
    local o, u, v, n = F.o, F.u, F.v, F.n
    for i, c in ipairs(cut) do
        local a, b = c[1] - F.du, c[2] - F.dv
        pts[i] = Vector(o.x + u.x * a + v.x * b + n.x * lift, o.y + u.y * a + v.y * b + n.y * lift,
            o.z + u.z * a + v.z * b + n.z * lift)
    end
    out.faces[#out.faces + 1] = { key = key, pts = pts, n = F.normal }
    out.tris = out.tris + #cut - 2
end

local function rect(out, F, u0, v0, u1, v1, key, lift)
    if u1 <= F.u0 or u0 >= F.u1 or v1 <= F.v0 or v0 >= F.v1 then return end
    mark(out, F, { { u0, v0 }, { u1, v0 }, { u1, v1 }, { u0, v1 } }, key, lift)
end

-- A band along edge i of a face, from `w0` to `w1` in from it; `a0`, `a1` are
-- how far along it (0 to 1). The polygon, in the face's axes.
local function strip(F, i, w0, w1, a0, a1)
    local a, b = F.poly[i], F.poly[i % #F.poly + 1]
    local dx, dy = b[1] - a[1], b[2] - a[2]
    local l = sqrt(dx * dx + dy * dy)
    if l < 1e-6 then return end
    local nx, ny = -dy / l * F.wind, dx / l * F.wind
    a0, a1 = a0 or 0, a1 or 1
    local x0, y0, x1, y1 = a[1] + dx * a0, a[2] + dy * a0, a[1] + dx * a1, a[2] + dy * a1
    return { { x0 + nx * w0, y0 + ny * w0 }, { x1 + nx * w0, y1 + ny * w0 },
        { x1 + nx * w1, y1 + ny * w1 }, { x0 + nx * w1, y0 + ny * w1 } }
end
local function band(out, F, i, w0, w1, key, lift, a0, a1)
    local poly = strip(F, i, w0, w1, a0, a1)
    if poly then mark(out, F, poly, key, lift) end
end

-- A lump: five uneven corners round a middle.
local function lump(out, F, rnd, u, v, r, key, lift)
    local poly = {}
    local turn = rnd() * 6.283
    for i = 0, 4 do
        local a, q = turn + i * 1.2566, r * (0.55 + 0.45 * rnd())
        poly[i + 1] = { u + math.cos(a) * q, v + math.sin(a) * q }
    end
    mark(out, F, poly, key, lift)
end

local function screw(out, F, u, v)
    rect(out, F, u - 0.45, v - 0.45, u + 0.45, v + 0.45, "screw", L3)
end

-- The same marks every time, on every client: a generator of our own, seeded by
-- the piece (math.random is the game's, and everybody else's).
local function dice(b)
    local seed = 7
    local s = b.shape .. b.params[1] .. b.params[2]
    for i = 1, #s do seed = (seed * 31 + s:byte(i)) % 2147483647 end
    return function()
        seed = (seed * 16807) % 2147483647
        return seed / 2147483647
    end
end

--------------------------------------------------------------------------
-- Strips laid end to end along x, as one surface with one measure of the way
-- along it: a list of { key, faces, len, z0, z1 }, each face's v made to go on
-- from the one before. A gap or a step in height starts another.
--------------------------------------------------------------------------
local function runs(sheets, key)
    local list = {}
    for _, F in ipairs(sheets) do
        if F.key == key and F.n.z > 0.15 and abs(F.n.y) < 1e-3 then list[#list + 1] = F end
    end
    local function ends(F)
        local lo, hi
        for _, p in ipairs(F.poly) do
            if not lo or p[2] < lo[2] then lo = p end
            if not hi or p[2] > hi[2] then hi = p end
        end
        local function at(p)
            return F.o.x + F.v.x * (p[2] - F.dv), F.o.z + F.v.z * (p[2] - F.dv)
        end
        local x0, z0 = at(lo)
        local x1, z1 = at(hi)
        return x0, z0, x1, z1
    end
    for _, F in ipairs(list) do F.x0, F.z0, F.x1, F.z1 = ends(F) end
    table.sort(list, function(a, b)
        if abs(a.x0 - b.x0) > 0.01 then return a.x0 < b.x0 end
        return a.u0 < b.u0
    end)
    local out = {}
    for _, F in ipairs(list) do
        local run
        for i = #out, max(1, #out - 2), -1 do
            local e = out[i].last
            if abs(e.x1 - F.x0) < 0.02 and abs(e.z1 - F.z0) < 0.02 and abs(e.u0 - F.u0) < 0.02 then run = out[i] break end
        end
        if not run then
            run = { faces = {}, len = 0, u0 = F.u0, u1 = F.u1, z0 = F.z0 }
            out[#out + 1] = run
        end
        -- from here on the face is measured from the start of the run
        local shift = run.len - F.v0
        for _, p in ipairs(F.poly) do p[2] = p[2] + shift end
        F.dv, F.v0, F.v1 = F.dv + shift, F.v0 + shift, F.v1 + shift
        run.len = F.v1
        run.z1 = F.z1
        run.last = F
        run.faces[#run.faces + 1] = F
    end
    return out
end

local function onRun(out, run, u0, v0, u1, v1, key, lift)
    for _, F in ipairs(run.faces) do rect(out, F, u0, v0, u1, v1, key, lift) end
end

local function screwOnRun(out, run, u, v)
    for _, F in ipairs(run.faces) do
        if v >= F.v0 and v <= F.v1 then return screw(out, F, u, v) end
    end
end

-- Where `len` is cut into pieces of about `size`: the cuts, both ends included.
local function cuts(from, len, size)
    local n = max(1, floor(len / size + 0.5))
    local at = {}
    for i = 0, n do at[i + 1] = from + len * i / n end
    return at
end

--------------------------------------------------------------------------
-- Timber
--------------------------------------------------------------------------
local PLY = { "ply_a", "ply_b", "ply_c" }
local DECK = { "deck_a", "deck_b" }

-- A ramp's riding surface or its deck: sheets of ply with their seams, a few
-- streaks of grain, and the screws in rows where the timbers run under it.
local function plySurface(out, run, tones, seam, rnd, plates)
    local across = cuts(run.u0, run.u1 - run.u0, 48)
    local along = cuts(0, run.len, 64)
    local pick = floor(rnd() * #tones)
    for i = 1, #across - 1 do
        for k = 1, #along - 1 do
            onRun(out, run, across[i], along[k], across[i + 1], along[k + 1], tones[(pick + i + k * 2) % #tones + 1], L1)
        end
    end
    if tones == PLY then
        local n = min(26, floor((run.u1 - run.u0) * run.len / 650))
        for _ = 1, n do
            local u, v = run.u0 + rnd() * (run.u1 - run.u0), rnd() * run.len
            onRun(out, run, u, v, u + 0.5 + rnd() * 0.5, v + 8 + rnd() * 14, "grain", L2)
        end
    end
    for i = 2, #across - 1 do onRun(out, run, across[i] - 0.35, 0, across[i] + 0.35, run.len, seam, L2) end
    for k = 2, #along - 1 do onRun(out, run, run.u0, along[k] - 0.35, run.u1, along[k] + 0.35, seam, L2) end
    -- the steel a ramp meets the floor on, and its lip where there is no coping
    local v0, v1 = 0, run.len
    if plates.foot then
        onRun(out, run, run.u0, 0, run.u1, 7, "plate", L2)
        v0 = 7
    end
    if plates.tail then
        onRun(out, run, run.u0, run.len - 7, run.u1, run.len, "plate", L2)
        v1 = v1 - 7
    end
    if plates.lip then
        onRun(out, run, run.u0, run.len - 2.5, run.u1, run.len, "plate", L2)
        v1 = v1 - 2.5
    end
    out.later[#out.later + 1] = function()
        local rows = cuts(v0 + 2, v1 - v0 - 4, 22)
        local cols = cuts(run.u0 + 2, run.u1 - run.u0 - 4, 14)
        for _, v in ipairs(rows) do
            for _, u in ipairs(cols) do screwOnRun(out, run, u, v) end
        end
        for _, at in ipairs({ plates.foot and 3.5 or false, plates.tail and run.len - 3.5 or false }) do
            if at then
                for _, u in ipairs(cuts(run.u0 + 6, run.u1 - run.u0 - 12, 30)) do screwOnRun(out, run, u, at) end
            end
        end
    end
end

-- The upright sides of a ramp: the frame it is built on. Dark between the
-- timbers, a stud every 16 units, a plate along the floor and under the surface,
-- and a brace across the tall ones.
local function frame(out, sides)
    -- faces in one plane are one wall
    local walls = {}
    for _, F in ipairs(sides) do
        local d = dot(F.n, F.o)
        local wall
        for _, w in ipairs(walls) do
            if dot(w.n, F.n) > 0.999 and abs(w.d - d) < 0.05 then wall = w break end
        end
        if not wall then
            wall = { n = F.n, d = d, u0 = math.huge, u1 = -math.huge, top = 0 }
            walls[#walls + 1] = wall
        end
        wall[#wall + 1] = F
        wall.u0, wall.u1, wall.top = min(wall.u0, F.u0), max(wall.u1, F.u1), max(wall.top, F.v1)
    end
    for _, w in ipairs(walls) do
        for _, F in ipairs(w) do mark(out, F, F.poly, "hollow", L1) end
        local at = cuts(w.u0 + 1.5, w.u1 - w.u0 - 3, 18)
        for _, F in ipairs(w) do
            for _, u in ipairs(at) do rect(out, F, u - 1.5, 0, u + 1.5, F.v1, "stud", L2) end
            rect(out, F, F.u0, 0, F.u1, 3, "stud", L2)
            if w.top > 50 then rect(out, F, F.u0, w.top * 0.5 - 1.5, F.u1, w.top * 0.5 + 1.5, "stud", L2) end
            -- The timber under the riding surface follows it: the edge that is neither
            -- upright nor on the floor. Under a steep strip it is as wide as several of
            -- them, so it goes on every face of the wall it reaches (one plane, one pair
            -- of axes).
            for i, a in ipairs(F.poly) do
                local b = F.poly[i % #F.poly + 1]
                if abs(a[1] - b[1]) > 0.01 and max(a[2], b[2]) > 0.01 then
                    local poly = strip(F, i, 0, 3)
                    local lo, hi = math.huge, -math.huge
                    for _, c in ipairs(poly or {}) do lo, hi = min(lo, c[1]), max(hi, c[1]) end
                    for _, F2 in ipairs(w) do
                        if poly and F2.u0 < hi - 0.01 and F2.u1 > lo + 0.01 then mark(out, F2, poly, "stud", L3) end
                    end
                end
            end
            -- a brace corner to corner across a wall that is all one face (the back)
            local wide = F.u1 - F.u0
            if #w == 1 and w.top > 30 and wide > 60 then
                for _, s in ipairs({ { F.u0, at[max(2, floor(#at / 3))] }, { F.u1, at[min(#at - 1, #at + 1 - floor(#at / 3))] } }) do
                    local a, b = s[1], s[2]
                    local t = 2.6 * (b > a and 1 or -1)
                    mark(out, F, { { a, 0 }, { a + t, 0 }, { b + t, w.top }, { b, w.top } }, "stud", L2)
                end
            end
        end
    end
end

-- Boards laid along x with a gap between them: a bench's seat, a table's top.
local function planks(out, F, across, width, rnd)
    -- which axis of the face is the long way
    local along = across == "u" and "v" or "u"
    local a0, a1 = F[across .. "0"], F[across .. "1"]
    local l0, l1 = F[along .. "0"], F[along .. "1"]
    local at = cuts(a0, a1 - a0, width)
    local function put(p0, q0, p1, q1, key, lift)
        if across == "u" then rect(out, F, p0, q0, p1, q1, key, lift) else rect(out, F, q0, p0, q1, p1, key, lift) end
    end
    for i = 1, #at - 1 do
        put(at[i], l0, at[i + 1], l1, PLY[(i + floor(rnd() * 2)) % 3 + 1], L1)
        for _ = 1, 3 do
            local p, q = at[i] + 0.8 + rnd() * (at[i + 1] - at[i] - 1.6), l0 + rnd() * (l1 - l0)
            put(p, q, p + 0.35, q + 10 + rnd() * 16, "grain", L2)
        end
        if i > 1 then put(at[i] - 0.35, l0, at[i] + 0.35, l1, "hollow", L2) end
    end
    return at
end

--------------------------------------------------------------------------
-- Concrete and steel
--------------------------------------------------------------------------
-- Joints every 48 units, grime where it meets the floor, chips off its corners.
local function concrete(out, sheets, rnd, nochips)
    for _, F in ipairs(sheets) do
        local flat = F.n.z > 0.15 and abs(F.n.y) < 1e-3
        local ends = abs(F.n.x) > 0.9
        if not ends then
            -- the long way of the piece is x: v on a top, u on a side
            local a, l0, l1 = flat and "v" or "u", flat and F.v0 or F.u0, flat and F.v1 or F.u1
            local at = cuts(l0, l1 - l0, 48)
            for i = 2, #at - 1 do
                if a == "v" then rect(out, F, F.u0, at[i] - 0.4, F.u1, at[i] + 0.4, "joint", L1)
                else rect(out, F, at[i] - 0.4, F.v0, at[i] + 0.4, F.v1, "joint", L1) end
            end
        end
        if not flat and F.floor then rect(out, F, F.u0, F.v0, F.u1, F.v0 + 1.6, "grime", L1) end
        if not nochips then
            for i, a in ipairs(F.poly) do
                local b = F.poly[i % #F.poly + 1]
                local l = sqrt((a[1] - b[1]) ^ 2 + (a[2] - b[2]) ^ 2)
                local n = l > 12 and min(5, ceil(l / 60)) or 0
                for _ = 1, n do
                    local t = rnd()
                    lump(out, F, rnd, a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t, 0.7 + rnd() * 1.1, "chip", L2)
                end
            end
        end
    end
end

-- The edge of a face that a grind line lies along, or nil.
local function edgeOn(F, a, b)
    local function on(p)
        local x, y, z = p.x - F.o.x, p.y - F.o.y, p.z - F.o.z
        if abs(x * F.n.x + y * F.n.y + z * F.n.z) > 0.05 then return nil end
        return dot(F.u, p) - dot(F.u, F.o) + F.du, dot(F.v, p) - dot(F.v, F.o) + F.dv
    end
    local au, av = on(a)
    local bu, bv = on(b)
    if not au or not bu then return nil end
    for i, p in ipairs(F.poly) do
        local q = F.poly[i % #F.poly + 1]
        local dx, dy = q[1] - p[1], q[2] - p[2]
        local l = sqrt(dx * dx + dy * dy)
        if l > 1 and abs((au - p[1]) * dy - (av - p[2]) * dx) / l < 0.05
            and abs((bu - p[1]) * dy - (bv - p[2]) * dx) / l < 0.05 then return i, l end
    end
end

-- A ground edge: the steel let into it (`steel`, how wide, or nothing), and the
-- wax and the scrapes on it, thickest where people get on. Timber is rubbed darker
-- and lighter instead.
local function groundEdges(out, b, sheets, rnd, steel, timber)
    local dark, light = timber and "grain" or "wax", timber and "stud" or "scuffed"
    for _, g in ipairs(b.grind) do
        if g.kind == "ledge" then
            local waxAt = {}
            for k = 1, 5 do
                local t = 0.12 + 0.76 * (k - 1) / 4 + (rnd() - 0.5) * 0.12
                waxAt[k] = { max(0, t - 0.03 - rnd() * 0.05), min(1, t + 0.03 + rnd() * 0.06) }
            end
            for _, F in ipairs(sheets) do
                local i, l = edgeOn(F, g.a, g.b)
                if i then
                    local w = steel or 1.6
                    if steel then
                        band(out, F, i, 0, steel, "edge_steel", L2)
                        local n = max(2, ceil(l / 48))
                        for k = 1, n - 1 do band(out, F, i, 0, steel, "joint", L3, k / n - 0.3 / l, k / n + 0.3 / l) end
                    end
                    -- the same places on both sides of the corner, whichever way this edge runs
                    local p = F.poly[i]
                    local px = F.o.x + F.u.x * (p[1] - F.du) + F.v.x * (p[2] - F.dv)
                    local back = abs(px - g.a.x) > abs(px - g.b.x)
                    for k, s in ipairs(waxAt) do
                        local s0, s1 = s[1], s[2]
                        if back then s0, s1 = 1 - s1, 1 - s0 end
                        -- a smear, thinning out at its ends: square ones read as clamps
                        local poly = strip(F, i, 0, w * (k % 2 == 0 and 1 or 0.7), s0, s1)
                        if poly then
                            local from, to = poly[1], poly[2]
                            local dx, dy = (to[1] - from[1]) * 0.3, (to[2] - from[2]) * 0.3
                            poly[3][1], poly[3][2] = poly[3][1] - dx, poly[3][2] - dy
                            poly[4][1], poly[4][2] = poly[4][1] + dx, poly[4][2] + dy
                            mark(out, F, poly, k % 2 == 0 and dark or light, L3)
                        end
                    end
                end
            end
        end
    end
end

-- Coping and rails: rubbed bright along the top, dull patches where the paint
-- held, a joint between lengths of pipe.
local function pipe(out, F, rnd)
    local long = F.u1 - F.u0 > F.v1 - F.v0
    local l0, l1 = long and F.u0 or F.v0, long and F.u1 or F.v1
    local w0, w1 = long and F.v0 or F.u0, long and F.v1 or F.u1
    local len, mid = l1 - l0, (w0 + w1) * 0.5
    if len < 10 then return end
    local function put(a0, a1, b0, b1, key, lift)
        if long then rect(out, F, a0, b0, a1, b1, key, lift) else rect(out, F, b0, a0, b1, a1, key, lift) end
    end
    if F.n.z > 0.5 then
        put(l0, l1, mid - 0.8, mid + 0.8, "worn", L1)
        for _ = 1, min(8, ceil(len / 26)) do
            local at = l0 + rnd() * len
            put(at, at + 3 + rnd() * 7, mid - 1.5 + rnd() * 0.6, mid + 0.5 + rnd(), "scuffed", L2)
        end
    end
    local at = cuts(l0, len, 60)
    for i = 2, #at - 1 do put(at[i] - 0.3, at[i] + 0.3, w0, w1, "weld", L3) end
end

--------------------------------------------------------------------------
-- Dirt
--------------------------------------------------------------------------
local function dirt(out, sheets, rnd)
    local rs = runs(sheets, "dirt")
    for _, run in ipairs(rs) do
        local mid, w = (run.u0 + run.u1) * 0.5, (run.u1 - run.u0) * 0.2
        for _, F in ipairs(run.faces) do
            local long = F.v1 - F.v0
            -- the line everybody rides, packed hard, with the bites of tyres in it
            for _ = 1, max(2, ceil(long * w / 90)) do
                lump(out, F, rnd, mid + (rnd() - 0.5) * 2 * w, F.v0 + rnd() * long, 5 + rnd() * 5, "packed", L1)
            end
            for _, s in ipairs({ -0.35, 0.5 }) do
                for v = F.v0, F.v1, 5 do
                    local u = mid + w * s + (rnd() - 0.5) * 1.6
                    rect(out, F, u - 0.9, v, u + 0.9, v + 2 + rnd() * 1.5, "clod_dark", L2)
                end
            end
            local n = min(70, ceil(long * (run.u1 - run.u0) / 110))
            for _ = 1, n do
                local t = rnd()
                local u = run.u0 + (run.u1 - run.u0) * t
                local lane = abs(u - mid) < w
                lump(out, F, rnd, u, F.v0 + rnd() * (F.v1 - F.v0), (lane and 0.6 or 1.6) + rnd() * 2.6,
                    rnd() < 0.55 and "clod_dark" or "clod_light", L3)
            end
        end
    end
    for _, F in ipairs(sheets) do
        if F.n.z <= 0.15 then
            local n = min(40, ceil((F.u1 - F.u0) * (F.v1 - F.v0) / 45))
            for _ = 1, n do
                lump(out, F, rnd, F.u0 + rnd() * (F.u1 - F.u0), F.v0 + rnd() * (F.v1 - F.v0), 1.6 + rnd() * 3,
                    rnd() < 0.5 and "clod_dark" or "clod_light", L2)
            end
        end
    end
end

--------------------------------------------------------------------------
-- Which shape is finished how. One with no row here (an addon's) is taken for
-- timber, which goes by its faces' colours.
--------------------------------------------------------------------------
local function split(sheets)
    local tops, sides = {}, {}
    for _, F in ipairs(sheets) do
        if F.key == "wood" or F.key == "deck" then
            if F.n.z > 0.15 then tops[#tops + 1] = F else sides[#sides + 1] = F end
        end
    end
    return tops, sides
end

local function byKey(sheets, key)
    local t = {}
    for _, F in ipairs(sheets) do if F.key == key then t[#t + 1] = F end end
    return t
end

local function stairs(out, sheets, rnd)
    local steps = byKey(sheets, "stairs")
    concrete(out, steps, rnd, true)
    for _, F in ipairs(steps) do
        -- a worn nosing at the front of each tread (they go down along +x)
        if F.n.z > 0.5 then
            rect(out, F, F.u0, F.v1 - 2, F.u1, F.v1, "chip", L2)
            for _ = 1, 3 do
                lump(out, F, rnd, F.u0 + rnd() * (F.u1 - F.u0), F.v0 + rnd() * (F.v1 - F.v0), 1 + rnd() * 1.6, "grime", L2)
            end
        end
    end
end

local Finish = {}

function Finish.timber(out, b, sheets, rnd)
    local _, sides = split(sheets)
    local pipes = {}
    for _, g in ipairs(b.grind) do if g.kind == "coping" then pipes[#pipes + 1] = g end end
    frame(out, sides)
    for _, run in ipairs(runs(sheets, "wood")) do
        plySurface(out, run, PLY, "seam", rnd, {
            foot = run.z0 < 0.05 and run.len > 20, tail = run.z1 < 0.05 and run.len > 20,
            lip = run.z0 < 0.05 and #pipes == 0 and #runs(sheets, "deck") == 0 and run.z1 > 1,
        })
    end
    -- a drop-in's deck and its run-up are one surface: a deck that comes down to
    -- the floor gets its plate there
    for _, run in ipairs(runs(sheets, "deck")) do
        plySurface(out, run, DECK, "deck_seam", rnd, { tail = run.z1 < 0.05 and run.len > 20 })
    end
    groundEdges(out, b, sheets, rnd, 2)
end

-- Four sides that lean every way: each on its own axes, the hips capped in steel.
function Finish.pyramid(out, b, sheets, rnd)
    for _, F in ipairs(sheets) do
        local top = F.n.z > 0.999
        local tones = top and DECK or PLY
        local across = cuts(F.u0, F.u1 - F.u0, 48)
        for i = 1, #across - 1 do
            rect(out, F, across[i], F.v0, across[i + 1], F.v1, tones[i % #tones + 1], L1)
            if i > 1 then rect(out, F, across[i] - 0.35, F.v0, across[i] + 0.35, F.v1, top and "deck_seam" or "seam", L2) end
        end
        if not top then
            for _ = 1, 8 do
                local u, v = F.u0 + rnd() * (F.u1 - F.u0), F.v0 + rnd() * (F.v1 - F.v0)
                rect(out, F, u, v, u + 0.5 + rnd() * 0.5, v + 8 + rnd() * 14, "grain", L2)
            end
        end
        for i, p in ipairs(F.poly) do
            local q = F.poly[i % #F.poly + 1]
            local level = abs(p[2] - q[2]) < 0.01
            if top or not level then band(out, F, i, 0, 1.6, "plate", L3)
            elseif abs(p[2] - F.v0) < 0.01 then band(out, F, i, 0, 7, "plate", L2) end
        end
        out.later[#out.later + 1] = function()
            for _, v in ipairs(cuts(F.v0 + 9, F.v1 - F.v0 - 12, 22)) do
                for _, u in ipairs(cuts(F.u0 + 4, F.u1 - F.u0 - 8, 14)) do screw(out, F, u, v) end
            end
        end
    end
end

-- The bowl's surface runs round a corner, two triangles a cell. A seam up it at
-- every second joint and one round it halfway up, on the cells' own edges; the
-- deck in its wedges; the frame behind.
function Finish.bowl(out, b, sheets, rnd)
    local _, sides = split(sheets)
    frame(out, sides)
    local cx, cy = b.mins.x, b.mins.y          -- the corner it turns about, once centred
    local quarter = math.pi / 2
    local function turnOf(x, y) return math.atan2(y - cy, x - cx) / quarter * 6 end
    for _, F in ipairs(sheets) do
        if F.n.z > 0.15 and (F.key == "wood" or F.key == "deck") then
            local wood = F.key == "wood"
            -- each corner as (which joint round, how far out)
            local pts, sum = {}, 0
            for i, p in ipairs(F.poly) do
                local x = F.o.x + F.u.x * (p[1] - F.du) + F.v.x * (p[2] - F.dv)
                local y = F.o.y + F.u.y * (p[1] - F.du) + F.v.y * (p[2] - F.dv)
                local z = F.o.z + F.u.z * (p[1] - F.du) + F.v.z * (p[2] - F.dv)
                pts[i] = { turnOf(x, y), z }
                sum = sum + pts[i][1] / #F.poly
            end
            local sector = min(2, floor(sum / 2))
            mark(out, F, F.poly, wood and PLY[sector + 1] or DECK[sector % 2 + 1], L1)
            for i, p in ipairs(pts) do
                local q = pts[i % #pts + 1]
                local j = floor(p[1] + 0.5)
                if abs(p[1] - q[1]) < 0.02 and j % 2 == 0 and j > 0 and j < 6 then
                    band(out, F, i, 0, 0.4, wood and "seam" or "deck_seam", L2)
                end
                if wood and abs(p[2] - q[2]) < 0.02 and abs(p[1] - q[1]) > 0.5 and p[2] < 0.02 then
                    band(out, F, i, 0, 4, "plate", L2)
                end
            end
        end
    end
end

function Finish.rail(out, b, sheets, rnd)
    stairs(out, sheets, rnd)
    for _, F in ipairs(byKey(sheets, "metal")) do
        -- where a post is welded on, and the rust line where it goes into the floor
        if abs(F.n.z) < 0.01 and F.v1 - F.v0 > 6 then
            rect(out, F, F.u0, F.v1 - 1.2, F.u1, F.v1, "weld", L2)
            rect(out, F, F.u0, F.v0, F.u1, F.v0 + 1, "weld", L2)
        end
    end
end

function Finish.concrete(out, b, sheets, rnd)
    concrete(out, byKey(sheets, "deck"), rnd)
    stairs(out, sheets, rnd)
    groundEdges(out, b, byKey(sheets, "deck"), rnd, 2)
end

function Finish.barrier(out, b, sheets, rnd)
    local deck = byKey(sheets, "deck")
    concrete(out, deck, rnd)
    for _, F in ipairs(deck) do
        -- the slots a fork truck lifts it by, at the foot, and a reflector up each side
        if F.floor and abs(F.n.y) > 0.9 then
            for _, u in ipairs({ -0.28, 0.28 }) do
                local c = (F.u1 - F.u0) * u
                rect(out, F, c - 7, F.v0, c + 7, F.v0 + 2.4, "wax", L2)
            end
        elseif abs(F.n.y) > 0.9 then
            for _, u in ipairs({ -0.4, 0.4 }) do
                local c = (F.u1 - F.u0) * u
                rect(out, F, c - 1.6, F.v1 - 7, c + 1.6, F.v1 - 4, "amber", L2)
            end
            -- tyre marks climbing it
            for _ = 1, 4 do
                local u, v = F.u0 + (0.1 + 0.8 * rnd()) * (F.u1 - F.u0), F.v0 + rnd() * 6
                mark(out, F, { { u, v }, { u + 1.1, v }, { u + 9, v + 6 }, { u + 7.9, v + 6 } }, "scuffed", L1)
            end
        end
    end
    groundEdges(out, b, deck, rnd)
end

function Finish.furniture(out, b, sheets, rnd)
    concrete(out, byKey(sheets, "deck"), rnd)
    for _, F in ipairs(byKey(sheets, "wood")) do
        if F.n.z > 0.5 then
            local at = planks(out, F, "u", 5.5, rnd)
            -- a pair of bolts through each board over each leg
            for i = 1, #at - 1 do
                for _, v in ipairs({ F.v0 + 12, F.v1 - 12 }) do screw(out, F, (at[i] + at[i + 1]) * 0.5, v) end
            end
        elseif abs(F.n.x) > 0.9 then
            planks(out, F, "u", 5.5, rnd)
        end
    end
    groundEdges(out, b, byKey(sheets, "wood"), rnd, nil, true)
end

function Finish.dirt(out, b, sheets, rnd) dirt(out, sheets, rnd) end

local FINISH = {
    pyramid = "pyramid", bowlcorner = "bowl", dirtjump = "dirt",
    flatrail = "rail", downrail = "rail", kinkedrail = "rail",
    ledge = "concrete", hubba = "concrete",
    bench = "furniture", picnictable = "furniture", jerseybarrier = "barrier",
}

-- The marks of a build: { faces = { { key, pts }, ... }, tris }, the faces in the
-- form Build's are. A new table every time: the mesh is what is kept.
function D.Build(b)
    local out = { faces = {}, tris = 0, later = {} }
    local rnd = dice(b)
    local sheets, hulls = {}, {}
    for i, h in ipairs(b.hulls) do
        local t = {}
        for j, p in ipairs(h) do t[j] = plain(p) end
        hulls[i] = t
    end
    for _, f in ipairs(b.faces) do
        local F = sheet(f, hulls)
        if F then
            local lo = math.huge
            for _, p in ipairs(f.pts) do lo = min(lo, p.z) end
            F.floor = lo < 0.01
            sheets[#sheets + 1] = F
        end
    end
    for _, F in ipairs(sheets) do
        if (F.key == "coping" or F.key == "metal") and b.shape ~= "picnictable" then pipe(out, F, rnd) end
    end
    Finish[FINISH[b.shape] or "timber"](out, b, sheets, rnd)
    -- the screws last: they are what a piece at the cap goes without
    for _, fn in ipairs(out.later) do fn() end
    out.later = nil
    return out
end

--------------------------------------------------------------------------
-- Making the meshes, one kind at a time, never in a draw
--------------------------------------------------------------------------
D._meshes = D._meshes or {}
D._wanted = D._wanted or {}

local enabled = CreateClientConVar("bmx_park_detail", "1", true, false,
    "Park pieces show what they are built of: ply seams, screws, frames, worn edges (1 on, 0 off).")
local lodScale

-- Two frames a kind: the marks are worked out in one, made a mesh in the next. A kind
-- comes off the list before it is worked on, so one that fails (an addon's shape) is an
-- error once and a plain piece after, not an error every frame with the rest waiting.
local function work()
    local job = table.remove(D._wanted, 1)
    if not job then
        hook.Remove("Think", "BMXParkDetail")
        return
    end
    if job.detail then
        D._meshes[job.key] = P.MakeMesh(P.Triangles(job.detail))
        return
    end
    local b = P.Build(job.shape, job.params)
    local detail = b and D.Build(b)
    if detail and detail.tris > 0 then          -- (no mesh is made of nothing)
        job.detail = detail
        table.insert(D._wanted, 1, job)
    end
end

-- The detail of a kind, or nil while it is on its way.
function D.For(key, shape, params)
    local m = D._meshes[key]
    if m then return m end
    if m == nil then
        D._meshes[key] = false              -- asked for
        D._wanted[#D._wanted + 1] = { key = key, shape = shape, params = params }
        hook.Add("Think", "BMXParkDetail", work)
    end
    return nil
end

-- Is a piece at `pos` near enough to show it?
function D.Shows(pos)
    if not enabled:GetBool() then return false end
    lodScale = lodScale or GetConVar("bmx_lod_scale")
    local s = lodScale and lodScale:GetFloat() or 1
    if s <= 0 then return true end
    local far = D.FAR * s
    return pos:DistToSqr(EyePos()) < far * far
end

function D.Free()
    for _, m in pairs(D._meshes) do if m and m.Destroy then m:Destroy() end end
    D._meshes, D._wanted = {}, {}
end
