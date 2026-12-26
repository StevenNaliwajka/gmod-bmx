--[[--------------------------------------------------------------------------
    bmx/cl_kiosk.lua

    THE BIKE RENTAL KIOSK, DRAWN (entities/bmx_rental; the renting is sh_rental.lua and
    sv_rental.lua). A painted steel cabinet with a lit header that says what it is and
    what to press, pictures of the real vehicles behind its glass, a big button and an
    awning. It was the HL2 vending machine with a text panel: that machine is still the
    entity's model, for its collision and its size, and the cabinet is built round it.

    The cabinet is a built model (cl_geo_kiosk.lua, kind "kiosk"), lit like the vehicles.
    What is on its face is 2D in the world: the header is lit from inside, so it is drawn
    at full brightness on purpose, and so are the pictures.

    THE PICTURES are the vehicles' own (materials/entities/<class>.png, BMX.Menu.IconFor),
    the same the window behind the button lists (BMX.Rental.Catalog), so a vehicle added
    to the addon is behind the glass the day it is registered. They are read one at a time
    once a kiosk is about, not all on the frame it is first seen.
----------------------------------------------------------------------------]]

BMX = BMX or {}
BMX.Kiosk = BMX.Kiosk or {}
local K = BMX.Kiosk

-- What each group of the model is painted.
K.Colors = { cabinet = Color(24, 92, 134), awning = Color(255, 196, 38) }

surface.CreateFont("BMX.KioskTitle", { font = "Roboto", size = 150, weight = 900 })
surface.CreateFont("BMX.KioskLine",  { font = "Roboto", size = 74, weight = 900 })
surface.CreateFont("BMX.KioskLabel", { font = "Roboto", size = 58, weight = 900 })
surface.CreateFont("BMX.KioskKey",   { font = "Roboto", size = 84, weight = 900 })

local PICTURES_FAR = 800 * 800      -- u^2: past this the glass is just dark
local WORDS_FAR    = 1600 * 1600    -- ...and past this the header is lit, with nothing to read
local S = 0.05                      -- units a pixel on the face

local COL_LIT   = Color(255, 244, 208)
local COL_TITLE = Color(206, 44, 34)
local COL_LINE  = Color(24, 40, 58)
local COL_INK   = Color(28, 34, 42)

--------------------------------------------------------------------------
-- THE MODEL
--------------------------------------------------------------------------
local memo = {}                     -- (BikeMesh.Remembered's place: every kiosk is the same one)
local function getKiosk() return BMX.BikeMesh.Get(1, 1, "kiosk") end
function K.Model()
    local BM = BMX.BikeMesh
    if not BM or not BM.Remembered then return nil end
    return BM.Remembered(memo, memo, memo, getKiosk)
end

--------------------------------------------------------------------------
-- THE PICTURES BEHIND THE GLASS
--------------------------------------------------------------------------
-- `n` square pictures in a window `w` by `h`: as big as they can all be, in rows across
-- it, the last row in the middle. Returns the side of one and { x, y } of each one's
-- corner from the window's middle (y down), `gap` between them.
function K.Layout(n, w, h, gap)
    local best, cols = 0, 1
    for c = 1, n do
        local rows = math.ceil(n / c)
        local side = math.min((w - gap * (c + 1)) / c, (h - gap * (rows + 1)) / rows)
        if side > best then best, cols = side, c end
    end
    local at = {}
    local rows = math.ceil(n / cols)
    local step = best + gap
    for i = 0, n - 1 do
        local r = math.floor(i / cols)
        local inRow = r == rows - 1 and n - cols * (rows - 1) or cols
        at[i + 1] = { (i % cols) * step - (inRow * step - gap) / 2, r * step - (rows * step - gap) / 2 }
    end
    return best, at
end

local shelf                         -- { side, { m = material or nil, x, y } ... } in pixels
function K.Shelf() return shelf end
function K.LoadPictures()
    if shelf then return end
    local icons = {}
    for _, sec in ipairs(BMX.Rental.Catalog()) do
        for _, it in ipairs(sec.items) do if it.icon then icons[#icons + 1] = it.icon end end
    end
    local g = BMX.BikeGeo.Kiosk.glass
    local side, at = K.Layout(#icons, g.half * 2 / S, (g.z1 - g.z0) / S, 12)
    shelf = { side = side }
    for i, p in ipairs(at) do shelf[i] = { x = p[1], y = p[2] } end
    if #icons == 0 then return end
    local i = 0
    timer.Create("BMX.KioskPictures", 0.05, #icons, function()
        i = i + 1
        local m = Material(icons[i], "smooth")
        if not m:IsError() then shelf[i].m = m end
    end)
end

--------------------------------------------------------------------------
-- THE FACE
--------------------------------------------------------------------------
-- The 3D2D planes of one machine, and its model's matrix, kept on it while it stands still (a machine does).
local function planes(ent)
    local p, a = ent:GetPos(), ent:GetAngles()
    local f = ent.bmxFace
    if f and f.p == p and f.a == a then return f end
    local G = BMX.BikeGeo.Kiosk
    local ang = ent:GetAngles()
    ang:RotateAroundAxis(ang:Up(), 90)
    ang:RotateAroundAxis(ang:Forward(), 90)
    f = {
        p = p, a = a, ang = ang,
        header = ent:LocalToWorld(Vector(G.header.x + 0.05, 0, (G.header.z0 + G.header.z1) / 2)),
        glass  = ent:LocalToWorld(Vector(G.front + 0.35, 0, (G.glass.z0 + G.glass.z1) / 2)),
        panel  = ent:LocalToWorld(Vector(G.front + 0.62, G.button.y, G.button.z)),
        key    = ent:LocalToWorld(Vector(G.front + 1.75, G.button.y, G.button.z)),
        light  = ent:LocalToWorld(Vector(G.front + 14, 0, 0)),
        mtx    = BMX.BikeMesh.Matrix(p, ent:GetForward(), -ent:GetRight(), ent:GetUp()),
        out    = ent:GetForward(),
    }
    f.face = f.glass:Dot(f.out)         -- (how far along its own front the glass is)
    ent.bmxFace = f
    return f
end

local function header(near)
    local h = BMX.BikeGeo.Kiosk.header
    local w, t = h.half * 2 / S, (h.z1 - h.z0) / S
    draw.RoundedBox(12, -w / 2, -t / 2, w, t, COL_LIT)
    if not near then return end
    draw.SimpleText(BMX.L("BIKE RENTAL"), "BMX.KioskTitle", 0, -t * 0.17, COL_TITLE, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
    draw.SimpleText(BMX.L("FREE  -  press E"), "BMX.KioskLine", 0, t * 0.31, COL_LINE, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
end

local function glass()
    local g = BMX.BikeGeo.Kiosk.glass
    local w, t = g.half * 2 / S, (g.z1 - g.z0) / S
    -- the case behind the glass, lit from its top
    surface.SetDrawColor(30, 44, 58, 255)
    surface.DrawRect(-w / 2, -t / 2, w, t)
    surface.SetDrawColor(120, 160, 190, 60)
    surface.DrawRect(-w / 2, -t / 2, w, 14)
    if not shelf then return end
    surface.SetDrawColor(255, 255, 255, 255)
    for _, p in ipairs(shelf) do
        if p.m then
            surface.SetMaterial(p.m)
            surface.DrawTexturedRect(p.x, p.y, shelf.side, shelf.side)
        end
    end
end

-- Before the model is built, and with bmx_bike_model 0: the same cabinet as plain boxes.
local function standIn(ent)
    local H = BMX.Draw
    if not H then ent:DrawModel() return end
    if BMX.DrawKit and BMX.DrawKit.begin then BMX.DrawKit.begin(ent) end
    local G = BMX.BikeGeo.Kiosk
    local ang = ent:GetAngles()
    local a, h = G.awning, G.header
    H.solid("box", ent:LocalToWorld(Vector((G.front + G.back) / 2, 0, (G.top + G.floor) / 2)), ang,
        Vector(G.front - G.back, G.half * 2, G.top - G.floor), K.Colors.cabinet)
    H.solid("box", ent:LocalToWorld(Vector((G.front + h.x) / 2, 0, (h.z0 + h.z1) / 2)), ang,
        Vector(h.x - G.front, h.half * 2 + 2, h.z1 - h.z0 + 2), K.Colors.cabinet)
    H.solid("box", ent:LocalToWorld(Vector((G.front + a.x) / 2, 0, (a.z0 + a.z1) / 2)), ang,
        Vector(a.x - G.front, a.half * 2, 0.6), K.Colors.awning)
end

-- One machine. `ent` is a bmx_rental: nothing of its own model is drawn.
function K.Draw(ent)
    local f = planes(ent)
    local model = K.Model()
    local eye = EyePos()
    local d = eye:DistToSqr(f.glass)
    if model then
        local BM = BMX.BikeMesh
        local lod = d > WORDS_FAR and 2 or 0
        BM.BeginLighting(f.light, ent)
            BM.DrawGroup(model, "cabinet", f.mtx, K.Colors.cabinet, lod)
            BM.DrawGroup(model, "awning", f.mtx, K.Colors.awning, lod)
        BM.EndLighting()
    else
        standIn(ent)
    end
    -- Its face, for somebody in front of it.
    if eye:Dot(f.out) <= f.face then return end
    cam.Start3D2D(f.header, f.ang, S)
        header(d < WORDS_FAR)
    cam.End3D2D()
    if d > PICTURES_FAR then return end
    cam.Start3D2D(f.glass, f.ang, S)
        glass()
    cam.End3D2D()
    cam.Start3D2D(f.panel, f.ang, S)
        draw.SimpleText(BMX.L("PRESS"), "BMX.KioskLabel", -190, 0, COL_INK, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
        draw.SimpleText(BMX.L("TO RIDE"), "BMX.KioskLabel", 194, 0, COL_INK, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
    cam.End3D2D()
    cam.Start3D2D(f.key, f.ang, S)
        draw.SimpleText("E", "BMX.KioskKey", 0, 0, COL_TITLE, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
    cam.End3D2D()
end
