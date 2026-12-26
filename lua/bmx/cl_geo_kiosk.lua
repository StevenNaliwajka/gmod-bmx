--[[--------------------------------------------------------------------------
    bmx/cl_geo_kiosk.lua

    THE BIKE RENTAL KIOSK, built in code like the vehicles (docs/MODELS.md; kind
    "kiosk"). Drawn by entities/bmx_rental/cl_init.lua in place of the HL2 vending
    machine that is still its collision and its size (BMX.Rental.Model): so the cabinet
    is built round that machine's box, a little outside it on every side, and nothing of
    it shows through (tests/test_kiosk.lua).

    Its space is the entity's own: the origin in the middle of the machine, x out of its
    face, y left, z up; its floor is z = -48.3.

        cabinet   the painted steel body, plinth, door frame, vents, the button panel,
                  the header's box, the roof
        awning    the striped awning over the door (its own paint)

    What is written and lit is not here: the header, the pictures behind the glass and
    the button's label are 2D, on the planes in layout.face (cl_kiosk.lua).
----------------------------------------------------------------------------]]

BMX = BMX or {}
local G = BMX.BikeGeo
if not G then return end

local Pm = G.prim
local sweep, lathe, plate, box = Pm.sweep, Pm.lathe, Pm.plate, Pm.box
local ringPlate, roundRect, quad = Pm.ringPlate, Pm.roundRect, Pm.quad
local Vv = G.vec
local V, norm, cross = Vv.V, Vv.norm, Vv.cross

local X, Y, Z = V(1, 0, 0), V(0, 1, 0), V(0, 0, 1)

-- The sizes, which the drawing's 2D half and the tests read too.
G.Kiosk = {
    floor  = -48.3,
    top    = 52,          -- the cabinet's roof
    back   = -23.2,       -- the cabinet's back
    front  = 23.4,        -- the cabinet's face
    half   = 29.4,        -- the cabinet's half width
    -- on the face: the glass's opening and the lit header (y half width, z from, z to)
    glass  = { half = 25.4, z0 = -30, z1 = 30 },
    header = { half = 28.2, z0 = 38.6, z1 = 50.6, x = 27.2 },
    awning = { x = 33.2, z0 = 31.6, z1 = 37.6, half = 30.6 },   -- its front edge, that edge's height, the back's
    button = { y = 0, z = -38.2 },
}

local function build()
    local K = G.Kiosk
    local M = Pm.newModel()
    local P = M:bucket("cabinet", "paint")
    local Bk = M:bucket("cabinet", "black")
    local A = M:bucket("cabinet", "alloy")
    local C = M:bucket("cabinet", "chrome")
    local W = M:bucket("cabinet", "white")
    local midX, depth = (K.front + K.back) / 2, K.front - K.back

    -- THE BODY: a box with rounded upright edges, a plinth set in under it, a cap on top.
    local plinth = 4.2
    plate(P, roundRect(depth, K.half * 2, 2.2, 5), V(midX, 0, (K.floor + plinth + K.top) / 2), X, Y,
        K.top - K.floor - plinth, { smooth = true })
    plate(Bk, roundRect(depth - 1.2, K.half * 2 - 1.4, 1.8, 4), V(midX, 0, K.floor + plinth / 2), X, Y, plinth, { smooth = true })
    plate(Bk, roundRect(depth + 0.9, K.half * 2 + 0.9, 2.6, 5), V(midX, 0, K.top + 0.6), X, Y, 1.2, { smooth = true })
    -- pressed seams round the body, where its panels meet
    for _, z in ipairs({ -32.6, 35.4 }) do
        plate(Bk, roundRect(depth + 0.12, K.half * 2 + 0.12, 2.25, 5), V(midX, 0, z), X, Y, 0.3, { smooth = true })
    end

    -- THE DOOR: a raised frame round the glass, a dark backing behind it, a rubber seal.
    local g = K.glass
    local gh, gm = g.z1 - g.z0, (g.z1 + g.z0) / 2
    ringPlate(P, roundRect(g.half * 2 + 5.0, gh + 5.0, 2.4, 6), roundRect(g.half * 2 + 0.6, gh + 0.6, 1.2, 6),
        V(K.front + 0.75, 0, gm), Y, Z, 1.5)
    ringPlate(Bk, roundRect(g.half * 2 + 0.7, gh + 0.7, 1.2, 6), roundRect(g.half * 2, gh, 0.8, 6),
        V(K.front + 0.7, 0, gm), Y, Z, 1.5)
    plate(Bk, roundRect(g.half * 2 + 0.4, gh + 0.4, 1.0, 6), V(K.front + 0.05, 0, gm), Y, Z, 0.2)
    -- the handle: a chrome bar down the frame, on two feet
    local hy = -(g.half + 1.7)
    for _, z in ipairs({ -9, 9 }) do
        lathe(C, { { 0.45, 0, true }, { 0.45, 1.7, true } }, V(K.front + 1.4, hy, z), X, 14)
    end
    sweep(C, { V(K.front + 3.1, hy, -10.6), V(K.front + 3.1, hy, 10.6) }, 0.55, 14)
    -- the hinges, on the other side
    for _, z in ipairs({ -24, 24 }) do
        sweep(A, { V(K.front + 1.2, g.half + 2.9, z - 2), V(K.front + 1.2, g.half + 2.9, z + 2) }, 0.6, 12)
    end

    -- THE BUTTON PANEL under the glass: a brushed plate, the big round button's collar and
    -- its white dome (the letter on it is written by cl_kiosk.lua), four screws.
    local b = K.button
    plate(A, roundRect(32, 8.4, 1.4, 5), V(K.front + 0.25, 0, b.z), Y, Z, 0.5, { smooth = true })
    lathe(Bk, { { 3.3, 0, true }, { 3.3, 0.7 }, { 3.0, 1.0 }, { 2.7, 1.0, true }, { 2.7, 0.5, true } },
        V(K.front + 0.5, b.y, b.z), X, 28)
    lathe(W, { { 2.65, 0.4, true }, { 2.65, 0.9 }, { 2.4, 1.15, true }, { 0, 1.15, true } }, V(K.front + 0.5, b.y, b.z), X, 28)
    local S = M:bucket("cabinet", "steel", true)
    for _, sy in ipairs({ -1, 1 }) do
        for _, sz in ipairs({ -1, 1 }) do
            lathe(S, { { 0.42, 0, true }, { 0.42, 0.14 }, { 0.26, 0.24 }, { 0, 0.24, true } },
                V(K.front + 0.5, sy * 14.6, b.z + sz * 2.9), X, 10)
        end
    end

    -- THE HEADER: a box out over the door, its lit face framed in black.
    local h = K.header
    local hh, hm = h.z1 - h.z0, (h.z0 + h.z1) / 2
    box(P, V((K.front + h.x) / 2 - 0.5, 0, hm), V((h.x - K.front) / 2 + 0.4, 0, 0), V(0, h.half + 1.0, 0), V(0, 0, hh / 2 + 1.0))
    ringPlate(Bk, roundRect(h.half * 2 + 2.0, hh + 2.0, 1.0, 5), roundRect(h.half * 2, hh, 0.7, 5), V(h.x + 0.1, 0, hm), Y, Z, 0.9)

    -- THE SIDES: louvred vents low down, and a recessed panel's outline above them.
    for _, s in ipairs({ -1, 1 }) do
        for i = 0, 7 do
            box(Bk, V(midX, s * (K.half + 0.02), -28 + i * 1.8), V(11, 0, 0), V(0, 0.18, 0), V(0, 0, 0.45))
        end
        ringPlate(P, roundRect(depth - 9, 40, 2, 5), roundRect(depth - 10.4, 38.6, 1.5, 5),
            V(midX, s * (K.half + 0.1), 10), X, Z, 0.5)
    end
    -- the levelling feet
    for _, sx in ipairs({ K.back + 4, K.front - 4 }) do
        for _, sy in ipairs({ -1, 1 }) do
            lathe(S, { { 1.3, 0, true }, { 1.3, 0.5, true } }, V(sx, sy * (K.half - 4), K.floor), Z, 14)
        end
    end

    -- THE AWNING: cloth over a bent frame, yellow and white stripes, a scalloped valance.
    local a = K.awning
    local Aw = { M:bucket("awning", "paint"), M:bucket("awning", "white") }
    local STRIPES, HUNG = 9, 2.3
    local x0 = K.front - 0.2
    local w = a.half * 2 / STRIPES
    -- its line out from the cabinet, a little bellied, as cloth is
    local line, N = {}, 6
    for i = 0, N do
        local t = i / N
        line[#line + 1] = { x0 + (a.x - x0) * t, a.z1 + (a.z0 - a.z1) * t + 0.55 * math.sin(math.pi * t) }
    end
    for k = 1, STRIPES do
        local B = Aw[(k - 1) % 2 + 1]
        local y0, y1 = -a.half + (k - 1) * w, -a.half + k * w
        for i = 1, N do
            local p, q = line[i], line[i + 1]
            local n = norm(cross(V(q[1] - p[1], 0, q[2] - p[2]), Y))
            if n[3] < 0 then n = V(-n[1], 0, -n[3]) end
            local d = V(-n[1], 0, -n[3])
            quad(B, V(p[1], y0, p[2]), V(q[1], y0, q[2]), V(q[1], y1, q[2]), V(p[1], y1, p[2]), n, n, n, n)
            -- (and its underside, which a player looks up at)
            quad(B, V(p[1], y0, p[2] - 0.12), V(q[1], y0, q[2] - 0.12), V(q[1], y1, q[2] - 0.12), V(p[1], y1, p[2] - 0.12), d, d, d, d)
        end
        -- the valance: each stripe hangs to a half round
        local loop = { { y0, a.z0 + 0.05 }, { y1, a.z0 + 0.05 } }
        for i = 0, 8 do
            local g2 = math.pi * i / 8
            loop[#loop + 1] = { (y0 + y1) / 2 + w / 2 * math.cos(g2), a.z0 - HUNG * (0.45 + 0.55 * math.sin(g2)) }
        end
        plate(B, loop, V(a.x, 0, 0), Y, Z, 0.14)
    end
    -- the frame it is stretched on: two arms, and a bar along its front edge
    for _, s in ipairs({ -1, 1 }) do
        sweep(Bk, { V(x0, s * (a.half - 0.5), a.z1 - 0.7), V(a.x - 0.3, s * (a.half - 0.5), a.z0 - 0.35) }, 0.32, 8)
    end
    sweep(Bk, { V(a.x - 0.3, -a.half + 0.2, a.z0 - 0.35), V(a.x - 0.3, a.half - 0.2, a.z0 - 0.35) }, 0.32, 8)

    M.layout = { front = V(K.front, 0, 0) }
    return M
end

G.RegisterKind("kiosk", build)
