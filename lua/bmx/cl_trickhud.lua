--[[--------------------------------------------------------------------------
    bmx/cl_trickhud.lua

    THE TRICK AND COMBO STRIP, and the three sounds that go with it.

        upper centre   a chip for each trick as it lands: its glyph, name and points
        lower centre   the chain as it builds: a chip per trick, what it is worth, the
                       multiplier in a badge that grows with it, and the time left to
                       link the next one; then COMBO LANDED or BAILED

    A chip's colour and glyph say what kind of trick it is (BMX.TrickLookOf, off the
    trick registry): spin, flip, grind, manual, grab, or air. The glyphs are lists of
    convex polygons drawn with surface.DrawPoly, so no picture ships.

    WHERE IT HEARS OF THEM. cl_hud.lua receives bmx_tricks and bmx_combo, as it always
    did, and hands each on (TrickHUD.Landed, TrickHUD.Combo): a bike's and a skater's
    alike, since both senders (entities/bmx_base/init.lua, sv_worn.lua) write the same
    messages. bmx_combo_clock is the server saying the grace clock started or is held.

    NOTHING IS MADE PER FRAME. A chain's chips are measured and placed when its message
    arrives; a frame moves them. Colours are one table each with its alpha written in,
    and every polygon goes through one of the vertex lists made here at load.

        bmx_trick_hud 0      none of it is drawn (bmx_hud 0 hides it with the rest)
        bmx_trick_sounds 0   no sounds; bmx_vol_ride is their volume
----------------------------------------------------------------------------]]

BMX = BMX or {}
BMX.TrickHUD = BMX.TrickHUD or {}
local T = BMX.TrickHUD

local cv_strip = CreateClientConVar("bmx_trick_hud", "1", true, false,
    "BMX: 1 = trick names and the combo strip on screen; 0 = neither.")
local cv_cues = CreateClientConVar("bmx_trick_sounds", "1", true, false,
    "BMX: 1 = short sounds when a trick lands and when a combo is banked or lost; 0 = none.")

local sin, cos, pi, min, max, floor = math.sin, math.cos, math.pi, math.min, math.max, math.floor

--------------------------------------------------------------------------
-- THE GLYPHS, in a box from -1 to 1 (y down, as the screen is). Every polygon is
-- convex and clockwise, which is what surface.DrawPoly fills.
--------------------------------------------------------------------------
local function clockwise(p)
    local area = 0
    for i = 1, #p, 2 do
        local j = i + 2 > #p and 1 or i + 2
        area = area + p[i] * p[j + 1] - p[j] * p[i + 1]
    end
    if area < 0 then
        local r = {}
        for i = #p - 1, 1, -2 do r[#r + 1] = p[i] r[#r + 1] = p[i + 1] end
        return r
    end
    return p
end

local function add(g, ...) g[#g + 1] = clockwise({ ... }) end

-- A line of a thickness.
local function bar(g, x0, y0, x1, y1, th)
    local dx, dy = x1 - x0, y1 - y0
    local l = math.sqrt(dx * dx + dy * dy)
    local nx, ny = -dy / l * th * 0.5, dx / l * th * 0.5
    add(g, x0 + nx, y0 + ny, x1 + nx, y1 + ny, x1 - nx, y1 - ny, x0 - nx, y0 - ny)
end

local function disc(g, cx, cy, r, n)
    local p = {}
    for i = 0, n - 1 do
        local a = i / n * pi * 2
        p[#p + 1] = cx + cos(a) * r
        p[#p + 1] = cy + sin(a) * r
    end
    g[#g + 1] = clockwise(p)
end

-- A piece of a ring (rx, ry) from angle a0 to a1, with an arrow head on its end when asked.
local function arc(g, rx, ry, a0, a1, th, n, arrow)
    local kx, ky = (rx - th) / rx, (ry - th) / ry
    for i = 0, n - 1 do
        local a, b = a0 + (a1 - a0) * i / n, a0 + (a1 - a0) * (i + 1) / n
        local ax, ay, bx, by = cos(a) * rx, sin(a) * ry, cos(b) * rx, sin(b) * ry
        add(g, ax, ay, bx, by, bx * kx, by * ky, ax * kx, ay * ky)
    end
    if arrow then
        local mx, my = cos(a1) * rx * (1 + kx) / 2, sin(a1) * ry * (1 + ky) / 2
        local way = a1 > a0 and 1 or -1
        local dx, dy = -sin(a1) * rx * way, cos(a1) * ry * way
        local l = math.sqrt(dx * dx + dy * dy)
        dx, dy = dx / l * arrow, dy / l * arrow
        add(g, mx + dx, my + dy, mx - dy * 0.8, my + dx * 0.8, mx + dy * 0.8, my - dx * 0.8)
    end
end

local G = {}
-- Round a standing axis: a flat ring seen from the side.
G.spin = {}
bar(G.spin, 0, -0.95, 0, -0.5, 0.2)
arc(G.spin, 0.95, 0.5, -pi * 0.25, pi * 1.35, 0.24, 14, 0.5)
bar(G.spin, 0, 0.55, 0, 0.95, 0.2)
-- Over and round: a loop.
G.flip = {}
arc(G.flip, 0.85, 0.85, pi * 0.65, pi * 2.1, 0.26, 14, 0.55)
disc(G.flip, 0, 0, 0.2, 8)
-- A rail on its posts, and the sparks.
G.grind = {}
bar(G.grind, -0.95, 0.3, 0.95, 0.3, 0.24)
bar(G.grind, -0.55, 0.35, -0.55, 0.95, 0.18)
bar(G.grind, 0.55, 0.35, 0.55, 0.95, 0.18)
add(G.grind, -0.62, 0.08, -0.85, -0.6, -0.28, 0.08)
add(G.grind, -0.2, 0.08, 0.05, -0.95, 0.24, 0.08)
add(G.grind, 0.3, 0.08, 0.85, -0.55, 0.64, 0.08)
-- One wheel down, one up.
G.manual = {}
disc(G.manual, -0.5, 0.42, 0.4, 12)
disc(G.manual, 0.62, -0.3, 0.32, 12)
bar(G.manual, -0.5, 0.42, 0.62, -0.3, 0.2)
bar(G.manual, -0.95, 0.9, 0.95, 0.9, 0.14)
-- An open hand: the palm, four fingers and a thumb.
G.grab = {}
add(G.grab, -0.55, -0.1, 0.45, -0.1, 0.4, 0.65, 0.1, 0.95, -0.25, 0.95, -0.55, 0.6)
bar(G.grab, -0.44, 0.1, -0.52, -0.62, 0.2)
bar(G.grab, -0.18, 0.1, -0.2, -0.88, 0.2)
bar(G.grab, 0.08, 0.1, 0.11, -0.92, 0.2)
bar(G.grab, 0.34, 0.1, 0.42, -0.7, 0.2)
bar(G.grab, 0.3, 0.6, 0.85, -0.05, 0.24)
-- Up.
G.air = {}
for i = 0, 1 do
    local y = i * 0.75 - 0.1
    add(G.air, -0.8, y + 0.1, 0, y - 0.7, 0, y - 0.3, -0.8, y + 0.5)
    add(G.air, 0, y - 0.7, 0.8, y + 0.1, 0.8, y + 0.5, 0, y - 0.3)
end
G.landed = {}
bar(G.landed, -0.8, 0.05, -0.25, 0.6, 0.32)
bar(G.landed, -0.32, 0.62, 0.8, -0.6, 0.32)
G.bailed = {}
bar(G.bailed, -0.7, -0.7, 0.7, 0.7, 0.32)
bar(G.bailed, -0.7, 0.7, 0.7, -0.7, 0.32)
T.Glyphs = G

-- One vertex list per number of corners, filled in for each polygon and drawn at once.
local scratch = {}
for n = 3, 24 do
    local v = {}
    for i = 1, n do v[i] = { x = 0, y = 0 } end
    scratch[n] = v
end

local function glyph(g, x, y, s)
    for k = 1, #g do
        local p = g[k]
        local v = scratch[#p / 2]
        for i = 1, #v do
            v[i].x = x + p[i * 2 - 1] * s
            v[i].y = y + p[i * 2] * s
        end
        surface.DrawPoly(v)
    end
end

-- A box leaning forward, the shape everything here is made of.
local function slab(x, y, w, h, lean)
    local v = scratch[4]
    v[1].x, v[1].y = x + lean, y
    v[2].x, v[2].y = x + w + lean, y
    v[3].x, v[3].y = x + w, y + h
    v[4].x, v[4].y = x, y + h
    surface.DrawPoly(v)
end

--------------------------------------------------------------------------
-- Colours: one table each, the alpha written in before it is used.
--------------------------------------------------------------------------
local LOOK = {
    spin   = Color(88, 200, 232),
    flip   = Color(247, 148, 70),
    grind  = Color(242, 204, 78),
    manual = Color(132, 214, 122),
    grab   = Color(240, 128, 172),
    air    = Color(160, 184, 232),
}
local DARK, TEXT = Color(18, 20, 25), Color(240, 242, 246)
local GOLD, GREEN, RED, GREY = Color(255, 212, 84), Color(86, 204, 112), Color(230, 72, 62), Color(120, 126, 136)
local GAIN = Color(140, 235, 160)       -- the points of one trick, on the dark plate

local function ink(c, a) surface.SetDrawColor(c.r, c.g, c.b, a) end
local function write(text, font, x, y, c, a, ax)
    c.a = a
    draw.SimpleText(text, font, x, y, c, ax or TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
end

BMX.ScaledFont("BMX.Chip",  { font = "Roboto", weight = 700 }, 22, 16)
BMX.ScaledFont("BMX.Worth", { font = "Roboto", weight = 800 }, 40, 28)
BMX.ScaledFont("BMX.Badge", { font = "Roboto", weight = 900 }, 34, 24)
BMX.ScaledFont("BMX.Plate", { font = "Roboto", weight = 900 }, 34, 24)

local function commas(n)
    local s = tostring(floor(n))
    local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
    return (out:gsub("^,", ""))
end
T.Commas = commas

local function widthOf(font, text)
    surface.SetFont(font)
    return (surface.GetTextSize(text))
end

-- The unit everything is measured in: 1 at 1080 lines, a little more than its share on a
-- small screen, where the text is too (BMX.ScaledFont).
local function unit() return max(0.7, ScrH() / 1080) end

local CHIP_H, CHIP_ICON, CHIP_PAD, CHIP_GAP = 32, 36, 12, 6

local function chipWidth(u, text) return floor((CHIP_ICON + CHIP_PAD * 2) * u) + widthOf("BMX.Chip", text) end

-- A chip with its left edge at x, centred on y. `tint` draws over its kind's colour.
local function chip(u, x, y, w, text, look, a, tint)
    local h, lean = CHIP_H * u, 9 * u
    local c = tint or LOOK[look] or LOOK.air
    y = y - h * 0.5
    ink(DARK, a * 0.86)
    slab(x, y, w, h, lean)
    ink(c, a)
    slab(x, y, CHIP_ICON * u, h, lean)
    ink(DARK, a)
    glyph(G[look] or G.air, x + (CHIP_ICON * u + lean) * 0.5, y + h * 0.5, 10.5 * u)
    write(text, "BMX.Chip", x + (CHIP_ICON + CHIP_PAD) * u + lean * 0.5, y + h * 0.5, TEXT, a, TEXT_ALIGN_LEFT)
end

--------------------------------------------------------------------------
-- WHAT IS UP. `callouts` is the tricks landed in the last seconds, oldest first;
-- `chain` the combo, with its chips placed.
--------------------------------------------------------------------------
local callouts, chain = {}, nil
local CALLOUTS = 6            -- on screen at once; a landing has at most seven
local clock                   -- { ends, grace } while the server's grace clock runs

-- The words are made with the places, once for a screen and a language: a trick's name is
-- the English one (the wire's) until here.
local function placeCallout(c)
    c.u, c.sw, c.sh, c.gen = unit(), ScrW(), ScrH(), BMX.Lang.Gen
    c.text = (c.count > 1 and (c.count .. "x ") or "") .. BMX.TrickText(c.name)
    c.w = chipWidth(c.u, c.text)
    c.pw = widthOf("BMX.Chip", c.gain)
end

-- The newest chips that fit across the screen, centred.
local function placeChain(c)
    local u = unit()
    c.u, c.sw, c.sh, c.gen = u, ScrW(), ScrH(), BMX.Lang.Gen
    for i, name in ipairs(c.names) do c.shown[i] = BMX.TrickText(name) end
    c.plate = c.state == 1 and BMX.L("COMBO LANDED  +%s", commas(c.bonus)) or c.state == 2 and BMX.L("BAILED") or nil
    local gap, room = CHIP_GAP * u, c.sw * 0.92
    local first, total = #c.names + 1, 0
    for i = #c.names, 1, -1 do
        local w = chipWidth(u, c.shown[i])
        if first <= #c.names and total + gap + w > room then break end
        c.wide[i] = w
        total = total + w + (first <= #c.names and gap or 0)
        first = i
    end
    c.first, c.left = first, (c.sw - total) * 0.5
    local x = c.left
    for i = first, #c.names do
        c.xs[i] = x
        x = x + c.wide[i] + gap
    end
    c.worthW = widthOf("BMX.Worth", c.worth)
    c.plateW = c.plate and widthOf("BMX.Plate", c.plate) or 0
end

local function sameScreen(c) return c.sw == ScrW() and c.sh == ScrH() and c.gen == BMX.Lang.Gen end

--------------------------------------------------------------------------
-- THE CUES. The rider's own, at the ride volume, one per event: a landing with three
-- tricks in it is one landing. A longer chain lands a little higher.
--------------------------------------------------------------------------
function T.Cue(key, pitch)
    if not cv_cues:GetBool() or not BMX.SoundsOn() then return false end
    if BMX.ReplayActive and BMX.ReplayActive() then return false end
    local S, ply = BMX.Sounds[key], LocalPlayer()
    if not S or not IsValid(ply) then return false end
    local vol = S.vol * BMX.VolRide()
    if vol <= 0 then return false end
    ply:EmitSound(BMX.SoundFile(key), S.level, pitch or 100, vol)
    return true
end

-- A landing's tricks (cl_hud.lua, from bmx_tricks): { name, count, points } each.
function T.Landed(tricks)
    for _, t in ipairs(tricks) do
        local c = {
            name = t.name, count = t.count,
            gain = "+" .. t.points,
            look = BMX.TrickLookOf(t.name),
            born = CurTime(),
        }
        placeCallout(c)
        callouts[#callouts + 1] = c
        if #callouts > CALLOUTS then table.remove(callouts, 1) end
    end
    if #tricks > 0 then
        local n = chain and chain.state == 0 and chain.n or 0
        T.Cue("trick_landed", 100 + 3 * min(n, 8))
    end
end

-- The combo changed (cl_hud.lua, from bmx_combo): { state, n, base, bonus, names, at }.
function T.Combo(c)
    clock = nil                    -- a trick just added holds the clock
    if c.state == 1 and c.bonus <= 0 then chain = nil return end        -- a lone trick
    local s = { state = c.state, n = c.n, names = c.names, shown = {}, looks = {}, at = c.at, bonus = c.bonus,
                heard = c.at, wide = {}, xs = {}, worth = commas(c.base), badge = "x" .. c.n }
    for i, name in ipairs(c.names) do s.looks[i] = BMX.TrickLookOf(name) end
    s.grew = not (chain and chain.state == 0) or chain.n ~= c.n
    chain = s
    placeChain(s)
    if c.state == 1 then T.Cue("combo_bank", 100)
    elseif c.state == 2 and c.n >= 2 then T.Cue("combo_lost", 100) end
end

-- The grace clock (sv_combo.lua): running, with what is left of it, or held.
net.Receive("bmx_combo_clock", function()
    if chain then chain.heard = CurTime() end
    if not net.ReadBool() then clock = nil return end
    local left, grace = net.ReadUInt(10) / 100, net.ReadUInt(10) / 100
    clock = { ends = CurTime() + left, grace = max(grace, 0.01) }
end)

-- 0..1 of the chain's time left: 1 while it is held.
function T.TimeLeft()
    if not clock then return 1 end
    return max(0, min(1, (clock.ends - CurTime()) / clock.grace))
end

local cv_hud
local function hidden()
    cv_hud = cv_hud or GetConVar("bmx_hud")
    if not cv_strip:GetBool() or (cv_hud and not cv_hud:GetBool()) then return true end
    return BMX.ReplayActive and BMX.ReplayActive() or false       -- the replay draws its own
end

--------------------------------------------------------------------------
-- THE TRICKS JUST LANDED: they rise and fade, the newest at the bottom.
--------------------------------------------------------------------------
local SHOW, FADE = 2.4, 0.8

function T.PaintCallouts()
    local now = CurTime()
    while callouts[1] and now - callouts[1].born > SHOW do table.remove(callouts, 1) end
    if #callouts == 0 or hidden() then return end
    draw.NoTexture()
    local y = ScrH() * 0.34
    for i = #callouts, 1, -1 do
        local c = callouts[i]
        if not sameScreen(c) then placeCallout(c) end
        local u, age = c.u, now - c.born
        local a = 255 * min(1, 0.3 + age / 0.12) * (1 - max(0, (age - SHOW + FADE) / FADE))
        local slide = (1 - min(1, age / 0.12)) * 24 * u
        local pw = c.pw + 26 * u
        local total = c.w + 3 * u + pw
        local x = (c.sw - total) * 0.5 - slide
        local cy = y - age * 22 * u
        draw.NoTexture()
        chip(u, x, cy, c.w, c.text, c.look, a)
        -- The points on a plate of their own: green on a bright wall could not be read.
        local px = x + c.w + 3 * u
        ink(DARK, a * 0.86)
        slab(px, cy - CHIP_H * u * 0.5, pw, CHIP_H * u, 9 * u)
        write(c.gain, "BMX.Chip", px + pw * 0.5, cy, GAIN, a, TEXT_ALIGN_CENTER)
        y = y - (CHIP_H + 8) * u
    end
end

--------------------------------------------------------------------------
-- THE CHAIN.
--------------------------------------------------------------------------
-- An open chain goes OPEN_FOR after the server last spoke of it (it says "held" every two
-- seconds, sv_combo.lua), so one whose end was lost, or whose bike was removed, does not stay.
local OPEN_FOR, END_FOR, END_FADE = 6, 2.2, 0.8

-- 0..1 over the first moments of something new: fast at first, then settling.
local function arrive(age)
    local t = 1 - min(1, age / 0.14)
    return 1 - t * t
end

local function chips(c, y, a, age, bailed)
    local u = c.u
    for i = c.first, #c.names do
        local x, cy, ca = c.xs[i], y, a
        if bailed then
            -- They fall, the later ones a little after the earlier.
            local t = max(0, age - (i - c.first) * 0.05)
            cy = y + t * t * 260 * u
            ca = a * max(0, 1 - t / 1.1)
        elseif i == #c.names and c.state == 0 and c.grew then
            -- The one just added slides in.
            local t = arrive(age)
            x = x + (1 - t) * 30 * u
            ca = a * (0.3 + 0.7 * t)
        end
        if ca > 1 then
            draw.NoTexture()
            chip(u, x, cy, c.wide[i], c.shown[i], c.looks[i], ca, bailed and GREY or nil)
        end
    end
end

-- The multiplier in a disc: bigger with every trick, up to a point, and a kick when it grows.
local BADGE = {}
disc(BADGE, 0, 0, 1, 24)
local function badge(c, x, y, a, age)
    local u = c.u
    local r = (23 + 1.05 * min(c.n, 12)) * u        -- at its biggest it clears the chips
    if c.grew then r = r * (1 + 0.35 * max(0, 1 - age / 0.22)) end
    draw.NoTexture()
    ink(DARK, a)
    glyph(BADGE, x, y, r + 3 * u)
    ink(c.n >= 8 and LOOK.flip or GOLD, a)
    glyph(BADGE, x, y, r)
    write(c.badge, "BMX.Badge", x, y, DARK, a)
end

local function plate(c, y, a, age, col, mark)
    local u = c.u
    local h, lean = 46 * u, 13 * u
    local w = c.plateW + 92 * u
    local x = (c.sw - w) * 0.5
    if c.state == 2 then
        x = x + sin(age * 60) * 7 * u * max(0, 1 - age / 0.3)       -- shaken
    else
        local t = arrive(age)
        x = x - (1 - t) * 60 * u
        a = a * (0.3 + 0.7 * t)
    end
    draw.NoTexture()
    ink(DARK, a)
    slab(x, y - h * 0.5, w, h, lean)
    ink(col, a)
    slab(x, y - h * 0.5, 48 * u, h, lean)
    slab(x + 48 * u, y + h * 0.5 - 4 * u, w - 48 * u, 4 * u, lean * 4 / 46)
    ink(DARK, a)
    glyph(mark, x + (48 * u + lean) * 0.5, y, 13 * u)
    write(c.plate, "BMX.Plate", x + 48 * u + (w - 48 * u) * 0.5, y - 1 * u, TEXT, a)
end

function T.PaintChain()
    local c = chain
    if not c then return end
    local age = CurTime() - c.at
    if c.state == 0 then
        if CurTime() - c.heard > OPEN_FOR then chain = nil return end
    elseif age > END_FOR then chain = nil return end
    if hidden() or (c.state == 0 and c.n < 2) then return end       -- one trick is not a combo yet
    if not sameScreen(c) then placeChain(c) end
    local u = c.u
    local y = c.sh * 0.75
    local under = y + 54 * u
    if c.state ~= 0 then
        local a = 255 * (1 - max(0, (age - END_FOR + END_FADE) / END_FADE))
        chips(c, y, a, age, c.state == 2)
        if c.state == 1 then plate(c, under, a, age, GREEN, G.landed)
        else plate(c, under, a, age, RED, G.bailed) end
        return
    end

    chips(c, y, 255, age, false)
    -- What it is worth, and by how much it is multiplied.
    local r = 40 * u
    local x = (c.sw - (c.worthW + 14 * u + r * 2)) * 0.5
    write(c.worth, "BMX.Worth", x + 2, under + 2, DARK, 255, TEXT_ALIGN_LEFT)
    write(c.worth, "BMX.Worth", x, under, TEXT, 255, TEXT_ALIGN_LEFT)
    badge(c, x + c.worthW + 14 * u + r, under + 2 * u, 255, age)
    -- The time left to link the next one: full and gold while the chain is held, draining
    -- and turning red once the wheels are plainly on the ground.
    local f = T.TimeLeft()
    local w, h, by = 280 * u, 7 * u, under + 50 * u
    local bx = (c.sw - w) * 0.5
    draw.NoTexture()
    ink(DARK, 215)
    slab(bx - 2 * u, by - 2 * u, w + 4 * u, h + 4 * u, 3 * u)
    if f > 0 then
        ink(f < 0.4 and RED or GOLD, 255)
        slab(bx, by, w * f, h, 2 * u)
    end
end

hook.Add("HUDPaint", "BMX.CalloutPaint", T.PaintCallouts)
hook.Add("HUDPaint", "BMX.ComboPaint", T.PaintChain)
