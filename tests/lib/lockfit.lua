--[[--------------------------------------------------------------------------
    tests/lib/lockfit.lua

    How the bike lock sits on a vehicle (cl_lock.lua's anchors), measured against the
    vehicle's BUILT model: the triangles the client draws, not a formula for them.

        local fit = LF.measure(LF.model(cl, id), o, across, legs)

    gives, in units:
        wheel     the least gap between the lock and any wheel's tyre and rim, the wheel
                  taken all the way round (a locked wheel stands at any angle). Spokes are
                  not counted: a shackle goes between them.
        part      the least gap between the lock and everything else (frame, swingarm,
                  chain, deck...); under 0 it runs into it
        through   what goes through the closed lock: { frame = true, wheel = true }
        pedals    the least gap to the cranks and the pedals, wherever they stand
        ground    the lock's lowest point over the ground the vehicle stands on
        bar, shackle    `part`, for each of the two
----------------------------------------------------------------------------]]

local LF = {}
local sqrt, abs, min, max, floor, huge = math.sqrt, math.abs, math.min, math.max, math.floor, math.huge

-- The groups each kind of thing is drawn in (docs/MODELS.md). What steers, spins with
-- the cranks or belongs to a rider is not something a lock is measured against.
local BODY = { frame = true, swingarm = true, deck = true, truck = true, hanger = true, childSeat = false }
local WHEEL = { wheel = true, wheelR = true, wheelF = true }

-- A vehicle's triangles in its own space: { body = { x1..z3, ... }, wheels = { { x, z, rim profile } } }
function LF.model(cl, id)
    local E = cl.env
    local B = E.BMX
    local def = B.Vehicles[id]
    local C = B.ConfigFor(def)
    -- the very sizes the client builds it with
    local got
    local get = B.BikeMesh.Get
    B.BikeMesh.Get = function(k, radius, kind, opt) got = { k, radius, kind, opt } end
    B.BikeModelFor({ Bike = function() return def end, Cfg = function() return C end })
    B.BikeMesh.Get = get
    assert(got, id .. " asks for no model")
    local build = { k = got[1], radius = got[2] }
    for k, v in pairs(got[4] or {}) do build[k] = v end
    if got[3] ~= "bmx" then build.kind = got[3] end
    local M = B.BikeGeo.Build(build)
    local lay = M.layout

    local out = { id = id, def = def, C = C, body = {}, wheels = {}, layout = lay }
    local body = out.body
    local function put(f, map)
        for i = 1, #f, 24 do
            for c = 0, 2 do
                local x, y, z = f[i + c * 8], f[i + c * 8 + 1], f[i + c * 8 + 2]
                if map then x, y, z = map(x, y, z) end
                body[#body + 1] = x body[#body + 1] = y body[#body + 1] = z
            end
        end
    end
    local profile = {}          -- group -> { { rho, y }, ... }
    for _, g in ipairs(M.order) do
        for _, b in ipairs(M.groups[g]) do
            local f = b.f
            if WHEEL[g] then
                local P, seen = profile[g] or {}, {}
                profile[g] = P
                -- the valve is one stick, the spokes are long ones: neither is the wheel's shape
                local solid = not (b.mat == "steel" and #f / 24 == 80)
                for i = 1, solid and #f or 0, 24 do
                    local r = {}
                    for c = 0, 2 do r[c] = sqrt(f[i + c * 8] ^ 2 + f[i + c * 8 + 2] ^ 2) end
                    if max(r[0], r[1], r[2]) - min(r[0], r[1], r[2]) < 2 then
                        for c = 0, 2 do
                            local y = f[i + c * 8 + 1]
                            local key = floor(r[c] * 10) * 1000 + floor(y * 10)
                            if not seen[key] then seen[key] = true P[#P + 1] = { r[c], y } end
                        end
                    end
                end
            elseif g == "truck" or g == "hanger" then
                -- built once, the rear one the front one turned half round (cl_board.lua ModelMaps)
                local t = lay.truckAt
                put(f, function(x, y, z) return t[1] + x, y, t[3] + z end)
                put(f, function(x, y, z) return -t[1] - x, -y, t[3] + z end)
            elseif BODY[g] or g:find("^link") then
                put(f)
            end
        end
    end
    if lay.truckAt then                  -- a board: four wheels, on the axles its trucks hold
        for _, sx in ipairs({ 1, -1 }) do
            for _, sy in ipairs({ 1, -1 }) do
                out.wheels[#out.wheels + 1] = { x = sx * (lay.truckAt[1] + lay.axle[1]), y = sy * lay.track,
                                                z = lay.truckAt[3] + lay.axle[3], p = profile.wheel }
            end
        end
    else
        out.wheels[1] = { x = lay.rear[1], y = 0, z = lay.rear[3], p = profile.wheelR or profile.wheel }
        if lay.front[1] ~= lay.rear[1] then
            out.wheels[2] = { x = lay.front[1], y = 0, z = lay.front[3], p = profile.wheelF or profile.wheel }
        end
    end
    local low = huge
    for _, w in ipairs(out.wheels) do
        w.r = 0
        for _, q in ipairs(w.p) do w.r = max(w.r, q[1]) end
        low = min(low, w.z - w.r)
    end
    out.ground = low
    return out
end

-- The squared distance from a point to a triangle (Ericson, Real-Time Collision Detection 5.1.5).
local function pointTri2(px, py, pz, ax, ay, az, bx, by, bz, cx, cy, cz)
    local abx, aby, abz, acx, acy, acz = bx - ax, by - ay, bz - az, cx - ax, cy - ay, cz - az
    local apx, apy, apz = px - ax, py - ay, pz - az
    local d1, d2 = abx * apx + aby * apy + abz * apz, acx * apx + acy * apy + acz * apz
    local qx, qy, qz
    if d1 <= 0 and d2 <= 0 then qx, qy, qz = ax, ay, az
    else
        local bpx, bpy, bpz = px - bx, py - by, pz - bz
        local d3, d4 = abx * bpx + aby * bpy + abz * bpz, acx * bpx + acy * bpy + acz * bpz
        local cpx, cpy, cpz = px - cx, py - cy, pz - cz
        local d5, d6 = abx * cpx + aby * cpy + abz * cpz, acx * cpx + acy * cpy + acz * cpz
        local vc, vb, va = d1 * d4 - d3 * d2, d5 * d2 - d1 * d6, d3 * d6 - d5 * d4
        if d3 >= 0 and d4 <= d3 then qx, qy, qz = bx, by, bz
        elseif vc <= 0 and d1 >= 0 and d3 <= 0 then
            local v = d1 / (d1 - d3)
            qx, qy, qz = ax + abx * v, ay + aby * v, az + abz * v
        elseif d6 >= 0 and d5 <= d6 then qx, qy, qz = cx, cy, cz
        elseif vb <= 0 and d2 >= 0 and d6 <= 0 then
            local w = d2 / (d2 - d6)
            qx, qy, qz = ax + acx * w, ay + acy * w, az + acz * w
        elseif va <= 0 and d4 - d3 >= 0 and d5 - d6 >= 0 then
            local w = (d4 - d3) / ((d4 - d3) + (d5 - d6))
            qx, qy, qz = bx + (cx - bx) * w, by + (cy - by) * w, bz + (cz - bz) * w
        else
            local s = va + vb + vc
            if s == 0 then qx, qy, qz = ax, ay, az
            else
                local v, w = vb / s, vc / s
                qx, qy, qz = ax + abx * v + acx * w, ay + aby * v + acy * w, az + abz * v + acz * w
            end
        end
    end
    return (px - qx) ^ 2 + (py - qy) ^ 2 + (pz - qz) ^ 2
end

local STEP = 0.2
-- The lock's middle line in the world of the vehicle: { x, y, z, radius }...
local function line(S, o, ac, lg)
    local out = {}
    local function add(y, z, r, bar)
        out[#out + 1] = { o.x + ac.x * y + lg.x * z, o.y + ac.y * y + lg.y * z, o.z + ac.z * y + lg.z * z, r, bar }
    end
    for i = 0, floor(S.leg / STEP) do add(S.half, i * STEP, S.r) add(-S.half, i * STEP, S.r) end
    local n = floor(S.half * math.pi / STEP)
    for i = 0, n do
        local a = math.pi * i / n
        add(S.half * math.cos(a), S.leg + S.half * math.sin(a), S.r)
    end
    -- the bar's flat ends are its radius in from its length, so its round samples end where it does
    local e = S.barEnd - S.barR
    for i = 0, floor(2 * e / STEP) do add(-e + i * STEP, 0, S.barR, true) end
    return out
end

function LF.measure(m, S, o, ac, lg)
    local L = line(S, o, ac, lg)
    local res = { wheel = huge, bar = huge, shackle = huge, through = {}, ground = huge }
    for _, s in ipairs(L) do
        res.ground = min(res.ground, s[3] - s[4] - m.ground)
        for _, w in ipairs(m.wheels) do
            local rho, y = sqrt((s[1] - w.x) ^ 2 + (s[3] - w.z) ^ 2), s[2] - w.y
            if rho - s[4] < w.r + 1 then
                for _, q in ipairs(w.p) do
                    local d = sqrt((q[1] - rho) ^ 2 + (q[2] - y) ^ 2) - s[4]
                    if d < res.wheel then res.wheel = d end
                end
            end
        end
    end
    -- the lock's plane: `n` across its opening
    local n = ac:Cross(lg)
    local half, depth = S.half - S.r, S.leg + S.half
    local function inside(x, y, z)
        local u = (x - o.x) * ac.x + (y - o.y) * ac.y + (z - o.z) * ac.z
        local v = (x - o.x) * lg.x + (y - o.y) * lg.y + (z - o.z) * lg.z
        if abs(u) > half or v < S.barR or v > depth then return false end
        return v <= S.leg or (v - S.leg) ^ 2 + u * u < half * half
    end
    local f = m.body
    for i = 1, #f, 9 do
        local ax, ay, az, bx, by, bz, cx, cy, cz = f[i], f[i + 1], f[i + 2], f[i + 3], f[i + 4], f[i + 5], f[i + 6], f[i + 7], f[i + 8]
        local mx, my, mz = (ax + bx + cx) / 3, (ay + by + cy) / 3, (az + bz + cz) / 3
        local rad = sqrt(max((ax - mx) ^ 2 + (ay - my) ^ 2 + (az - mz) ^ 2, (bx - mx) ^ 2 + (by - my) ^ 2 + (bz - mz) ^ 2,
            (cx - mx) ^ 2 + (cy - my) ^ 2 + (cz - mz) ^ 2))
        if (mx - o.x) ^ 2 + (my - o.y) ^ 2 + (mz - o.z) ^ 2 < (depth + 2 + rad) ^ 2 then
            for _, s in ipairs(L) do
                local best = s[5] and res.bar or res.shackle
                local reach = min(best, 1.5) + s[4]
                local lim = reach + rad
                if lim > 0 and (s[1] - mx) ^ 2 + (s[2] - my) ^ 2 + (s[3] - mz) ^ 2 < lim * lim then
                    local d = sqrt(pointTri2(s[1], s[2], s[3], ax, ay, az, bx, by, bz, cx, cy, cz)) - s[4]
                    if d < best then if s[5] then res.bar = d else res.shackle = d end end
                end
            end
            -- does an edge of it cross the opening?
            local da = (ax - o.x) * n.x + (ay - o.y) * n.y + (az - o.z) * n.z
            local db = (bx - o.x) * n.x + (by - o.y) * n.y + (bz - o.z) * n.z
            local dc = (cx - o.x) * n.x + (cy - o.y) * n.y + (cz - o.z) * n.z
            for e = 1, 3 do
                local x1, y1, z1, d1, x2, y2, z2, d2
                if e == 1 then x1, y1, z1, d1, x2, y2, z2, d2 = ax, ay, az, da, bx, by, bz, db
                elseif e == 2 then x1, y1, z1, d1, x2, y2, z2, d2 = bx, by, bz, db, cx, cy, cz, dc
                else x1, y1, z1, d1, x2, y2, z2, d2 = cx, cy, cz, dc, ax, ay, az, da end
                if d1 * d2 < 0 then
                    local t = d1 / (d1 - d2)
                    if inside(x1 + (x2 - x1) * t, y1 + (y2 - y1) * t, z1 + (z2 - z1) * t) then res.through.frame = true end
                end
            end
        end
    end
    -- and does the wheel? A leg or the bend passes its middle plane inside its rim,
    -- so the closed lock and the closed rim are linked: the wheel cannot leave, or turn.
    for _, w in ipairs(m.wheels) do
        local rim = huge
        for _, q in ipairs(w.p) do if q[1] > w.r * 0.55 then rim = min(rim, q[1]) end end
        for i = 1, #L do
            local s = L[i]
            if abs(s[2] - w.y) < STEP and sqrt((s[1] - w.x) ^ 2 + (s[3] - w.z) ^ 2) + s[4] < rim then res.through.wheel = true end
        end
    end
    -- The cranks turned right round, each pedal level at its end (its block, and the arm
    -- on the inner side of it).
    local lay = m.layout
    res.pedals = huge
    if lay.bb and lay.crank then
        for step = 0, 35 do
            local a = step / 36 * 2 * math.pi
            local cx, cz = lay.crank * math.cos(a), lay.crank * math.sin(a)
            for _, s in ipairs(L) do
                for _, side in ipairs({ 1, -1 }) do
                    local dx, dy, dz = s[1] - lay.bb[1], s[2] * side, s[3] - lay.bb[3]
                    local ox, oy, oz = max(abs(dx - cx) - 1.95, 0), max(abs(dy - lay.pedalY) - 2, 0), max(abs(dz - cz) - 0.55, 0)
                    res.pedals = min(res.pedals, sqrt(ox * ox + oy * oy + oz * oz) - s[4])
                    local t = max(0, min(1, (dx * cx + dz * cz) / (lay.crank * lay.crank)))
                    local ay = max(abs(dy - (lay.pedalY - 2.3)) - 0.3, 0)
                    res.pedals = min(res.pedals, sqrt((dx - cx * t) ^ 2 + (dz - cz * t) ^ 2 + ay * ay) - 0.5 - s[4])
                end
            end
        end
    end
    res.part = min(res.bar, res.shackle)
    return res
end

return LF
