--[[--------------------------------------------------------------------------
    bmx/cl_livery.lua

    What is written on each vehicle: the graphic on its frame and the lettering
    on its tyres, as lists of shapes and words. Nothing here draws: the game's
    drawing (cl_bikemesh.lua) puts them into a texture each, and the offline
    preview (tools/bike/export.lua, lettering.py) does the same from the same
    lists, so a picture made without the game shows the words a player reads.

    Pure Lua, no game calls. Every name is invented, and so is every shape.

    A LIVERY is { size =, tyre =, decal = }:
      size    the tyre's size as it is written on it. tests/test_livery.lua holds
              it to the wheel the vehicle is registered with.
      tyre, decal   a SHEET: a texture w x h pixels, and the regions drawn on it.
    A REGION is { x, y, w, h, vw =, vh =, ops }: a rectangle of the texture, and
      what is drawn there in its own units, vw x vh. vw / vh is the shape of the
      surface the region ends up on, so a letter drawn square is square on the
      bike however the texture is stretched over it.
    AN OP is a shape or some words:
      { "poly", colour, { { x =, y = }, ... } }     convex, clockwise as seen
      { "text", words, font, x, y, maxw, colour, align, outline }
              y is the words' middle, x their left edge or (align 1) their middle.
              Words wider than maxw are squeezed to it, so they never run off
              the edge or into the next shape, whatever font the client has.

    WHICH ONE a vehicle wears: its registry entry's `livery`, or its own id, or
    for a vehicle from another addon drawn with one of our models, that model's.
    "plain" has no size on it, for a bike whose wheels we cannot know.
----------------------------------------------------------------------------]]

BMX = BMX or {}
local L = {}
BMX.Livery = L
L.all = {}

-- The lettering's fonts, by the name the ops use: height in the region's units.
L.FONTS = {
    mark  = { size = 118, weight = 800, italic = true },
    name  = { size = 84,  weight = 800, italic = true },
    half  = { size = 62,  weight = 800, italic = true },
    sub   = { size = 34,  weight = 600, italic = true },
    tyre  = { size = 52,  weight = 800, italic = false },
    plate = { size = 150, weight = 800, italic = false },
}

local function rgb(r, g, b) return { r = r, g = g, b = b, a = 255 } end
local WHITE, DARK = rgb(245, 245, 245), rgb(20, 20, 22)
local GUM_INK, RUBBER_INK = rgb(28, 20, 14), rgb(150, 150, 146)
L.WHITE, L.DARK = WHITE, DARK

-- A convex shape from x, y, x, y, ..., turned clockwise if it was given the other way
-- (the game draws only that side of one).
local function poly(colour, ...)
    local q, pts, twice = { ... }, {}, 0
    for i = 1, #q, 2 do pts[#pts + 1] = { x = q[i], y = q[i + 1] } end
    for i, a in ipairs(pts) do
        local b = pts[i % #pts + 1]
        twice = twice + a.x * b.y - b.x * a.y
    end
    if twice < 0 then
        for i = 1, math.floor(#pts / 2) do pts[i], pts[#pts + 1 - i] = pts[#pts + 1 - i], pts[i] end
    end
    return { "poly", colour, pts }
end
local function text(words, font, x, y, maxw, colour, align, outline)
    return { "text", words, font, x, y, maxw, colour, align or 0, outline or 0 }
end
L.poly, L.text = poly, text

-- A bar leaning the way italic letters do.
local function slash(colour, x, w, y0, y1)
    local lean = (y1 - y0) * 0.3
    return poly(colour, x + lean, y0, x + lean + w, y0, x + w, y1, x, y1)
end
-- A stripe from x0 to x1 about y, h0 tall at its start and h1 at its end.
local function stripe(colour, x0, x1, y, h0, h1)
    return poly(colour, x0, y - h0 / 2, x1, y - h1 / 2, x1, y + h1 / 2, x0, y + h0 / 2)
end
-- An arrowhead pointing right, its tip at x, `w` thick and `h` tall: two bars.
local function chevron(ops, colour, x, y, w, h)
    ops[#ops + 1] = poly(colour, x - h / 2 - w, y - h / 2, x - h / 2, y - h / 2, x, y, x - w, y)
    ops[#ops + 1] = poly(colour, x - w, y, x, y, x - h / 2, y + h / 2, x - h / 2 - w, y + h / 2)
end

--------------------------------------------------------------------------
-- TYRES: the same words twice round, half a turn apart. `long` is how many times
-- longer than tall one half of the band is on this vehicle's tyre (tools/bike/sides.py
-- prints it).
--------------------------------------------------------------------------
local function tyre(size, name, note, ink, long)
    local vw = 64 * long / 1.5              -- letters half as wide again, as a mould has them
    local function half(x)
        return { x, 0, 1024, 64, vw = vw, vh = 64, ops = {
            text(name, "tyre", vw * 0.04, 32, vw * 0.40, ink),
            text(size, "tyre", vw * 0.50, 32, vw * 0.18, ink),
            text(note, "tyre", vw * 0.76, 32, vw * 0.18, ink),
        } }
    end
    return { w = 2048, h = 64, regions = { half(0), half(1024) } }
end

-- A sheet of one graphic, `long` times longer than tall, 128 units tall; a short one
-- needs only half the texture.
local function whole(long, ops)
    local w = long < 5 and 512 or 1024
    return { w = w, h = 128, regions = { { 0, 0, w, 128, vw = 128 * long, vh = 128, ops = ops } } }
end

--------------------------------------------------------------------------
-- THE BMX FAMILY: two slanted bars, the wordmark, a long tapering speed stripe, and the
-- wheel's size over it.
--------------------------------------------------------------------------
local function bmxGraphic(sub)
    local ops = {
        slash(DARK, 40, 22, 14, 114), slash(WHITE, 78, 22, 14, 114),
        text("BMX", "mark", 140, 64, 260, WHITE, 0, 3),
        poly(WHITE, 420, 46, 1140, 58, 1136, 66, 412, 80),
        poly(DARK, 430, 88, 1040, 84, 1038, 88, 428, 96),
    }
    if sub then ops[#ops + 1] = text(sub, "sub", 440, 22, 520, WHITE) end
    return whole(9.1, ops)
end

L.all.plain = {
    tyre = tyre("", "STREET SKINWALL", "MAX 65 PSI", GUM_INK, 70.6),
    decal = bmxGraphic(nil),
}
L.all.stock = {
    size = "20 x 2.30",
    tyre = tyre("20 x 2.30", "STREET SKINWALL", "MAX 65 PSI", GUM_INK, 70.6),
    decal = bmxGraphic("STREET  20\""),
}
L.all.cruiser = {
    size = "24 x 2.30",
    tyre = tyre("24 x 2.30", "BOARDWALK SKINWALL", "MAX 60 PSI", GUM_INK, 70.6),
    decal = bmxGraphic("CRUISER  24\""),
}
L.all.mini = {
    size = "16 x 1.95",
    tyre = tyre("16 x 1.95", "SMALL FRY SKINWALL", "MAX 50 PSI", GUM_INK, 70.6),
    decal = bmxGraphic("MINI  16\""),
}

--------------------------------------------------------------------------
-- 700c AND THE CITY
--------------------------------------------------------------------------
-- The road bike: thin stripes gathering into the name, like speed lines.
L.all.road = {
    size = "700 x 28C",
    tyre = tyre("700 x 28C", "SLIPSTREAM", "MAX 115 PSI", RUBBER_INK, 255),
    decal = whole(7.5, {
        stripe(WHITE, 20, 250, 40, 1, 7), stripe(DARK, 60, 250, 62, 1, 7), stripe(WHITE, 100, 250, 84, 1, 7),
        text("SWIFTLET", "name", 272, 64, 440, WHITE, 0, 3),
        stripe(WHITE, 740, 925, 78, 5, 5), text("700c", "sub", 742, 52, 180, WHITE),
    }),
}
-- The fixie: one cog's worth of teeth, and that is the whole joke.
do
    local ops = {}
    for i = 0, 7 do ops[#ops + 1] = poly(i % 2 == 0 and WHITE or DARK, 40 + i * 34, 84, 48 + i * 34, 44, 58 + i * 34, 44, 66 + i * 34, 84) end
    ops[#ops + 1] = stripe(WHITE, 40, 304, 92, 10, 10)
    ops[#ops + 1] = text("ONE COG", "name", 350, 64, 460, WHITE, 0, 3)
    ops[#ops + 1] = stripe(WHITE, 850, 1330, 84, 10, 2)
    ops[#ops + 1] = text("FIXED GEAR  700c", "sub", 852, 50, 460, WHITE)
    L.all.fixie = { size = "700 x 28C", tyre = tyre("700 x 28C", "BACKPEDAL", "MAX 110 PSI", GUM_INK, 255), decal = whole(10.7, ops) }
end
-- The city bike: a tulip each side of the name on the down tube, the name again along
-- the chaincase.
do
    local function tulip(ops, x, y, s)
        ops[#ops + 1] = poly(WHITE, x - 17 * s, y - 26 * s, x, y - 6 * s, x, y + 20 * s, x - 10 * s, y + 16 * s, x - 17 * s, y + 2 * s)
        ops[#ops + 1] = poly(WHITE, x + 17 * s, y - 26 * s, x + 17 * s, y + 2 * s, x + 10 * s, y + 16 * s, x, y + 20 * s, x, y - 6 * s)
        ops[#ops + 1] = poly(DARK, x, y - 30 * s, x + 8 * s, y - 12 * s, x, y - 2 * s, x - 8 * s, y - 12 * s)
        ops[#ops + 1] = stripe(WHITE, x - 2 * s, x + 2 * s, y + 32 * s, 26 * s, 26 * s)
    end
    local tube, case = {}, {}
    tube[#tube + 1] = stripe(WHITE, 60, 300, 64, 2, 6)
    tulip(tube, 350, 58, 1.2)
    tube[#tube + 1] = text("TULIP", "name", 410, 64, 300, WHITE, 0, 3)
    tulip(tube, 770, 58, 1.2)
    tube[#tube + 1] = stripe(WHITE, 820, 1080, 64, 6, 2)
    tulip(case, 80, 54, 1.4)
    case[#case + 1] = text("TULIP CITY", "name", 140, 62, 420, WHITE, 0, 3)
    case[#case + 1] = stripe(WHITE, 145, 700, 114, 5, 5)
    L.all.city = {
        size = "28 x 1.75",
        tyre = tyre("28 x 1.75", "CANAL STREET", "MAX 65 PSI", GUM_INK, 138),
        decal = { w = 1024, h = 256, regions = {
            { 0, 0, 1024, 128, vw = 128 * 8.96, vh = 128, ops = tube },
            { 0, 128, 1024, 128, vw = 128 * 5.83, vh = 128, ops = case },
        } },
    }
end
-- The tandem: a name in two halves with a pair of rings between them.
do
    local ops = { stripe(WHITE, 40, 330, 64, 2, 8) }
    for i = 0, 1 do chevron(ops, i == 0 and WHITE or DARK, 400 + i * 44, 64, 24, 76) end
    ops[#ops + 1] = text("TWOSOME", "mark", 480, 64, 520, WHITE, 0, 3)
    ops[#ops + 1] = stripe(WHITE, 1030, 1260, 64, 8, 2)
    L.all.tandem = { size = "26 x 1.50", decal = whole(10, ops) }
end

--------------------------------------------------------------------------
-- DOWNHILL: big, short words, one bike a shape of its own
--------------------------------------------------------------------------
local function dhTyre(size, long) return tyre(size, "LANDSLIDE DH", "TUBELESS", RUBBER_INK, long) end
-- the single pivot: a falling line of steps
do
    local ops = {}
    for i = 0, 3 do ops[#ops + 1] = slash(i % 2 == 0 and WHITE or DARK, 14 + i * 18, 10, 20 + i * 14, 112) end
    ops[#ops + 1] = text("DROP", "half", 100, 36, 200, WHITE, 0, 3)
    ops[#ops + 1] = text("LINE", "half", 124, 92, 182, WHITE, 0, 3)
    L.all.dh = { size = "27.5 x 2.40", tyre = dhTyre("27.5 x 2.40", 90), decal = whole(2.43, ops) }
end
-- the twin-link: the word between its two links
L.all.twinlink = {
    size = "27.5 x 2.40",
    tyre = dhTyre("27.5 x 2.40", 90),
    decal = whole(3.48, {
        slash(WHITE, 14, 16, 22, 106), slash(DARK, 40, 16, 22, 106),
        text("TWOFOLD", "name", 80, 58, 288, WHITE, 0, 3),
        stripe(WHITE, 80, 364, 106, 8, 3),
        slash(DARK, 380, 14, 22, 106), slash(WHITE, 404, 14, 22, 106),
    }),
}
-- the four-bar: four bars
do
    local ops = {}
    for i = 0, 3 do ops[#ops + 1] = stripe(i % 2 == 0 and WHITE or DARK, 24 + i * 16, 170 + i * 16, 28 + i * 24, 14, 14) end
    ops[#ops + 1] = text("QUARTET", "mark", 250, 64, 420, WHITE, 0, 3)
    ops[#ops + 1] = text("29", "sub", 700, 40, 60, WHITE)
    ops[#ops + 1] = stripe(WHITE, 696, 770, 72, 8, 2)
    L.all.fourbar = { size = "29 x 2.40", tyre = dhTyre("29 x 2.40", 97), decal = whole(6.06, ops) }
end
-- the high pivot: a shot going up and over
do
    local ops = {}
    for i = 0, 2 do ops[#ops + 1] = poly(i % 2 == 0 and WHITE or DARK, 16 + i * 26, 112, 34 + i * 26, 112, 60 + i * 26, 80, 42 + i * 26, 80) end
    ops[#ops + 1] = text("CATAPULT", "name", 14, 44, 230, WHITE, 0, 3)
    ops[#ops + 1] = stripe(WHITE, 126, 244, 96, 12, 3)
    L.all.highpivot = { size = "27.5 x 2.40", tyre = dhTyre("27.5 x 2.40", 90), decal = whole(1.97, ops) }
end

--------------------------------------------------------------------------
-- THE TRAIL BIKE: a ridge line with the sun behind it, and the path running off from it
--------------------------------------------------------------------------
L.all.trail = {
    size = "29 x 2.35",
    tyre = tyre("29 x 2.35", "ROOT CANAL", "TUBELESS", RUBBER_INK, 104),
    decal = whole(8.2, {
        poly(DARK, 20, 104, 78, 30, 136, 104), poly(WHITE, 60, 104, 124, 18, 188, 104), poly(DARK, 140, 104, 186, 48, 232, 104),
        poly(WHITE, 262, 34, 282, 22, 302, 34, 302, 54, 282, 66, 262, 54),
        text("GOAT PATH", "name", 330, 62, 400, WHITE, 0, 3),
        stripe(WHITE, 250, 980, 108, 3, 7),
    }),
}

--------------------------------------------------------------------------
-- MOTORS
--------------------------------------------------------------------------
-- A lightning bolt, its middle at x, y, `s` units tall.
local function bolt(ops, colour, x, y, s)
    ops[#ops + 1] = poly(colour, x + 0.10 * s, y - 0.5 * s, x + 0.30 * s, y - 0.5 * s, x + 0.02 * s, y + 0.06 * s, x - 0.28 * s, y + 0.06 * s)
    ops[#ops + 1] = poly(colour, x - 0.02 * s, y - 0.06 * s, x + 0.28 * s, y - 0.06 * s, x - 0.20 * s, y + 0.5 * s)
end
do
    local ops = {}
    bolt(ops, WHITE, 52, 64, 104)
    ops[#ops + 1] = text("TAILWIND", "name", 100, 52, 370, WHITE, 0, 3)
    ops[#ops + 1] = text("PEDAL ASSIST", "sub", 104, 106, 220, WHITE)
    ops[#ops + 1] = stripe(WHITE, 340, 510, 106, 10, 2)
    L.all.ebike = { size = "24 x 2.10", tyre = tyre("24 x 2.10", "COMMUTER", "MAX 55 PSI", RUBBER_INK, 84), decal = whole(4.17, ops) }
end
-- The e-moto: a bolt, and a name for the noise it makes.
do
    local ops = {}
    bolt(ops, WHITE, 30, 60, 100)
    ops[#ops + 1] = text("HUSH", "name", 64, 46, 122, WHITE, 0, 3)
    ops[#ops + 1] = text("ELECTRIC", "sub", 62, 94, 120, WHITE)
    ops[#ops + 1] = stripe(WHITE, 58, 184, 118, 8, 2)
    L.all.emoto = {
        size = "80/100-19", tyre = tyre("80/100-19", "SILT EATER", "MX MEDIUM", RUBBER_INK, 64),
        decal = whole(1.49, ops),
    }
end
-- The dirt bike: claw marks under the name on the shrouds, its race number on the plates.
do
    local shroud = {
        poly(WHITE, 0, 222, 176, 88, 176, 122), poly(DARK, 6, 240, 176, 128, 176, 150),
        poly(WHITE, 20, 254, 176, 158, 176, 178),
        text("ROOST", "name", 8, 44, 160, WHITE, 0, 3),
    }
    local function number(vw) return { text("47", "plate", vw / 2, 66, vw - 20, DARK, 1) } end
    L.all.dirtbike = {
        size = "80/100-21", tyre = tyre("80/100-21", "SILT EATER", "MX MEDIUM", RUBBER_INK, 60.6),
        decal = { w = 512, h = 256, regions = {
            { 0, 0, 256, 256, vw = 176, vh = 256, ops = shroud },
            { 256, 0, 256, 128, vw = 215, vh = 128, ops = number(215) },
            { 256, 128, 256, 128, vw = 173, vh = 128, ops = number(173) },
        } },
    }
end
-- The moped: the name in a long lozenge.
L.all.moped = {
    size = "2.50-17",
    tyre = tyre("2.50-17", "ERRAND", "4 PLY NYLON", RUBBER_INK, 70),
    decal = whole(3.38, {
        poly(DARK, 30, 24, 402, 24, 424, 64, 402, 104, 30, 104, 8, 64),
        stripe(WHITE, 36, 396, 33, 5, 5), stripe(WHITE, 36, 396, 95, 5, 5),
        text("PUTTER 50", "name", 216, 64, 340, WHITE, 1),
    }),
}

--------------------------------------------------------------------------
-- The livery a vehicle wears: `want` (its registry's `livery`, or its id) if there is
-- one by that name, else the one its model is known by, else the plain one.
--------------------------------------------------------------------------
function L.Id(want, kind)
    if want and L.all[want] then return want end
    if kind == nil or kind == "bmx" then return want and "plain" or "stock" end
    return L.all[kind] and kind or "plain"
end

-- Its sheet for a role ("decal", "tyretext"); the plain one if it has none.
function L.Sheet(id, role)
    local v = L.all[id] or L.all.plain
    if role == "tyretext" then return v.tyre or L.all.plain.tyre end
    return v.decal or L.all.plain.decal
end

return L
