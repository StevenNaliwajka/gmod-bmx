-- Export a procedural vehicle model (lua/bmx/cl_bikegeo.lua and the kinds in
-- lua/bmx/cl_geo_*.lua) for the offline preview: one block per bucket, a header
-- line then one vertex a line, after the layout's anchors.
--
--   lua5.1 tools/bike/export.lua [k] [radius] > bike.txt            the BMX
--   lua5.1 tools/bike/export.lua kind=road > road.txt               a kind, at its
--        registry size (tools/bike/sizes.lua), or override any of
--        wb=48 r=13.8 rr=6 seat=-12.9,0,22.2 k=1.23
--   python3 tools/bike/preview.py bike.txt out.png [view]
--
-- The lettering goes with it (lua/bmx/cl_livery.lua): the vertices of a "decal" or
-- "tyretext" bucket carry their u and v after the normal, and the sheets the livery draws
-- them from are written as T, R, P and W lines (lettering.py reads them). `livery=cruiser`
-- names one; otherwise it is the kind's own.
--
-- Runs the real builders in a stock Lua, the same code the client runs.
local here = (arg and arg[0] or "tools/bike/export.lua"):match("^(.*)/[^/]*$") or "."
local root = here .. "/../.."
dofile(root .. "/lua/bmx/cl_bikegeo.lua")
dofile(root .. "/lua/bmx/cl_livery.lua")
local p = io.popen('ls "' .. root .. '/lua/bmx/" 2>/dev/null')
for f in p:lines() do
    if f:match("^cl_geo_.*%.lua$") then dofile(root .. "/lua/bmx/" .. f) end
end
p:close()

local opt = {}
local pos = {}
for _, a in ipairs(arg or {}) do
    local key, val = a:match("^(%w+)=(.*)$")
    if key then opt[key] = val else pos[#pos + 1] = a end
end
local G = BMX.BikeGeo
local build
if opt.kind and opt.kind ~= "bmx" then
    local sizes = dofile(here .. "/sizes.lua")
    local S = sizes[opt.kind] or {}
    local function vec(s) local x, y, z = s:match("([^,]+),([^,]+),([^,]+)") return { tonumber(x), tonumber(y), tonumber(z) } end
    build = {
        kind = opt.kind,
        wheelbase = tonumber(opt.wb or "") or S.wheelbase,
        radius = tonumber(opt.r or "") or S.radius,
        rearRadius = tonumber(opt.rr or "") or S.rearRadius,
        seat = opt.seat and vec(opt.seat) or S.seat,
        restLength = S.restLength,
        k = tonumber(opt.k or "") or (S.wheelbase and S.wheelbase / 39) or 1,
        extra = S.extra,
    }
else
    local k = tonumber(pos[1] or opt.k or "1")
    build = { k = k, radius = tonumber(pos[2] or opt.r or tostring(10 * k)) }
end
local t0 = os.clock()
local M = G.Build(build)
io.stderr:write(string.format("built %s in %.2fs\n", build.kind or "bmx", os.clock() - t0))
local st = G.Stats(M)
for _, g in ipairs(M.order) do io.stderr:write(string.format("  %-10s %6d tris\n", g, st[g])) end
io.stderr:write(string.format("  total      %6d tris\n", st.total))
local L = M.layout or {}
local steer = L.steer or { 0, 0, 1 }
io.write(string.format("L %g %g %g %g\n", L.k or 1, steer[1], steer[2], steer[3]))
-- anchors: vectors as A, numbers as N, nested tables flattened with dots
local function emit(prefix, t)
    for key, v in pairs(t) do
        local name = prefix .. tostring(key)
        if type(v) == "table" and type(v[1]) == "number" and #v == 3 then
            io.write(string.format("A %s %g %g %g\n", name, v[1], v[2], v[3]))
        elseif type(v) == "table" then
            emit(name .. ".", v)
        elseif type(v) == "number" then
            io.write(string.format("N %s %g\n", name, v))
        end
    end
end
emit("", L)
-- The sheets: T role w h, then R (a region: its rectangle, its own units), then in it
-- P (a shape: r g b, then x y ...) and W (words: r g b, the font's height, weight and
-- slant, x y maxw align outline, the outline's r g b, then the words to the line's end).
local function sheet(role, S)
    io.write(string.format("T %s %d %d\n", role, S.w, S.h))
    for _, r in ipairs(S.regions) do
        io.write(string.format("R %g %g %g %g %g %g\n", r[1], r[2], r[3], r[4], r.vw, r.vh))
        for _, op in ipairs(r.ops) do
            if op[1] == "poly" then
                local c, xy = op[2], {}
                for _, p in ipairs(op[3]) do xy[#xy + 1] = string.format("%g %g", p.x, p.y) end
                io.write(string.format("P %d %d %d %s\n", c.r, c.g, c.b, table.concat(xy, " ")))
            elseif op[2] ~= "" then
                local c, f, o = op[7], BMX.Livery.FONTS[op[3]], BMX.Livery.DARK
                io.write(string.format("W %d %d %d %d %d %d %g %g %g %d %d %d %d %d %s\n", c.r, c.g, c.b, f.size, f.weight,
                    f.italic and 1 or 0, op[4], op[5], op[6], op[8], op[9], o.r, o.g, o.b, op[2]))
            end
        end
    end
end
local livery = BMX.Livery.Id(opt.livery, opt.kind)
for _, role in ipairs({ "decal", "tyretext" }) do sheet(role, BMX.Livery.Sheet(livery, role)) end
for _, g in ipairs(M.order) do
    for _, b in ipairs(M.groups[g]) do
        local uv = b.mat == "decal" or b.mat == "tyretext"
        io.write(string.format("B %s %s %d %d\n", g, b.mat, b.detail and 1 or 0, #b.v))
        for _, v in ipairs(b.v) do
            io.write(string.format("%.4f %.4f %.4f %.3f %.3f %.3f", v.p[1], v.p[2], v.p[3], v.n[1], v.n[2], v.n[3]))
            io.write(uv and string.format(" %.5f %.5f\n", v.u or 0, v.v or 0) or "\n")
        end
    end
end
