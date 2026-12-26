-- The park pieces' faces as they are drawn in game, for the offline icon renderer
-- (park_offline.py): every triangle of BMX.Park.Triangles with its baked colour, and
-- its detail's (cl_park_detail.lua), one block a spawn-menu class.
--
--   lua5.1 tools/icons/park_offline.lua [filter] > park.txt
--
-- G <group> minx miny minz maxx maxy maxz   the group's box: every variant at size L,
--                                           which the studio's one camera is set from
-- P <class> <group> <vertices>              then x y z r g b a line
local here = (arg and arg[0] or "tools/icons/park_offline.lua"):match("^(.*)/[^/]*$") or "."
package.path = here .. "/../../tests/?.lua;" .. package.path
local gmod = require("lib.gmod")
gmod.ROOT = here .. "/../.."
local F = require("lib.fixture")
local _, world = F.server()
local P = F.client(world).env.BMX.Park

for _, id in ipairs(P.Order) do
    local def = P.Shapes[id]
    local nv = def.variants and #def.variants or 1
    if not arg[1] or ("bmx_park_" .. id):find(arg[1]) then
        local lo, hi = { math.huge, math.huge, math.huge }, { -math.huge, -math.huge, -math.huge }
        for v = 1, nv do
            local b = P.Build(id, { #P.SIZES, v })
            for i, k in ipairs({ "x", "y", "z" }) do
                lo[i], hi[i] = math.min(lo[i], b.mins[k]), math.max(hi[i], b.maxs[k])
            end
        end
        print("G", id, lo[1], lo[2], lo[3], hi[1], hi[2], hi[3])
        for v = 1, nv do
            for s = 1, #P.SIZES do
                local b = P.Build(id, { s, v })
                local tris = P.Triangles(b)
                for _, t in ipairs(P.Triangles(P.Detail.Build(b))) do tris[#tris + 1] = t end
                print("P", P.ClassName(id, { s, v }), id, #tris)
                for _, t in ipairs(tris) do
                    print(string.format("%.3f %.3f %.3f %d %d %d", t[1].x, t[1].y, t[1].z, t[2], t[3], t[4]))
                end
            end
        end
    end
end
