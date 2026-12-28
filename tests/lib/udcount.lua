-- WHAT A FRAME LEAVES FOR THE COLLECTOR TO WALK. In Garry's Mod a Vector, an Angle and a
-- VMatrix are userdata, and LuaJIT looks at every userdata there is, dead ones included, in
-- ONE step at the end of each round (lj_gc_separateudata): the round's pause is the number
-- made since the last. Measured on the real server's Lua, 2026-12-27: 100,000 dead Vectors
-- 1.2-1.4 ms, 300,000 3.7 ms, 850,000 9.7-11.3 ms; as many dead tables 2.9 ms. Riding made
-- about 850,000 between two rounds, a ~10 ms pause on top of the frame it fell in.
local VA = require("lib.vecang")
local M = {}
local function pack(...) return { n = select("#", ...), ... } end

local ADDON = { "lua/bmx/", "lua/entities/" }
-- Counting from here until .stop(): .n made, .sites[file:line].
function M.count(cl)
    local E = cl.env
    local m = { n = 0, sites = {} }
    local getinfo = debug.getinfo
    local undo = {}
    local AMT, VMT, MMT = VA.AMT, VA.VMT, getmetatable(require("lib.skeleton").Matrix())
    local isUD = { [AMT] = true, [VMT] = true, [MMT] = true }
    local function wrap(tbl, k)
        local f = rawget(tbl, k)
        if type(f) ~= "function" then return end
        undo[#undo + 1] = { tbl, k, f }
        -- (what it returned goes back as it came: a nil after a number is an argument more)
        local function tally(a, b, c)
            if isUD[getmetatable(a)] then
                local i = getinfo(3, "Sl")
                local src = i and i.source or ""
                for _, dir in ipairs(ADDON) do
                    if src:find(dir, 1, true) then
                        -- (WorldToLocal and its like hand back two)
                        local more = (isUD[getmetatable(b)] and 1 or 0) + (isUD[getmetatable(c)] and 1 or 0)
                        m.n = m.n + 1 + more
                        local at = src:match("([^/]+/[^/]+)$") .. ":" .. (i.currentline or 0)
                        m.sites[at] = (m.sites[at] or 0) + 1 + more
                        break
                    end
                end
            end
        end
        tbl[k] = function(...)
            local r = pack(f(...))
            tally(r[1], r[2], r[3])
            return unpack(r, 1, r.n)
        end
    end
    -- (stored vectors handed out by a getter that makes none are the shim's, not counted:
    -- every engine getter makes one)
    local tables = { VMT, AMT, MMT, cl.ENGINE.player }
    -- the shim keeps its entity methods to itself: they are what an entity's __index ends in
    local ix = getmetatable(cl.ents[1] or cl.makeEntity("prop_physics")).__index
    for i = 1, 20 do
        local name, v = debug.getupvalue(ix, i)
        if not name then break end
        if name == "Ent" then tables[#tables + 1] = v end
    end
    for _, tbl in ipairs(tables) do
        for _, k in ipairs((function() local ks = {} for k in pairs(tbl) do ks[#ks + 1] = k end return ks end)()) do
            if k ~= "__index" and k ~= "__eq" and k ~= "__tostring" then wrap(tbl, k) end
        end
    end
    for _, k in ipairs({ "Vector", "Angle", "Matrix", "LocalToWorld", "WorldToLocal", "LerpVector", "LerpAngle", "EyePos", "EyeAngles" }) do wrap(E, k) end
    function m.stop() for i = #undo, 1, -1 do undo[i][1][undo[i][2]] = undo[i][3] end end
    return m
end

return M
