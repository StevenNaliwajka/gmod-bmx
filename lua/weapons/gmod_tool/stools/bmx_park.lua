--[[--------------------------------------------------------------------------
    weapons/gmod_tool/stools/bmx_park.lua

    THE PARK TOOL. Left click puts the chosen piece where you aim; aimed at
    another park piece it snaps edge to edge against the side you are nearest
    (BMX.Park.Snap, sh_park.lua, where the arithmetic is and is tested).
    Right click turns the next piece a quarter turn. Reload removes the piece
    you are aiming at.

    Everything with a rule in it is BMX.Park's: this file is the buttons and
    the panel. The count cap, the freeze and the owner are BMX.Park.Place's.
    A stool file is sent to clients by the toolgun itself; the AddCSLuaFile
    below is only so the offline loader test sees it sent.

    Tool options are the tool's own client convars (bmx_park_shape and so on),
    which the toolgun makes; they are a piece of the toolgun's panel, not
    Options > BMX settings.
----------------------------------------------------------------------------]]

AddCSLuaFile()

TOOL.Category = "Construction"
TOOL.Name = "#tool.bmx_park.name"         -- (the engine looks it up: BMX.LangPhrase below)
TOOL.Command = nil
TOOL.ConfigName = ""

TOOL.ClientConVar = {
    shape = "quarterpipe",
    size = "2",
    variant = "1",
    rot = "0",
    snap = "1",
    slide = "0",
}

if CLIENT then
    TOOL.Information = {
        { name = "left" }, { name = "right" }, { name = "reload" },
    }
    -- What the toolgun looks these up as, and the name and line at the top of its panel
    -- and on its screen. Without them it shows the keys themselves.
    for key, text in pairs({
        name   = "BMX Park",
        desc   = "Build a skatepark out of ramps, rails, ledges and street furniture",
        left   = "Place the piece (aim at another piece to snap to its nearest side)",
        right  = "Turn the next piece a quarter turn",
        reload = "Remove the piece you are aiming at",
    }) do BMX.LangPhrase("tool.bmx_park." .. key, text) end
    BMX.LangPhrase("BMX park piece", "BMX park piece")     -- what Z says it undid
end

local function options(self)
    -- Quarter turns, 0-3: the setting is the client's to send, and "nan" or a huge
    -- number went on into the piece's angles.
    local q = self:GetClientNumber("rot", 0)
    if q ~= q or q == math.huge or q == -math.huge then q = 0 end
    return {
        snap = self:GetClientNumber("snap", 1) ~= 0,
        slide = self:GetClientNumber("slide", 0) ~= 0,
        rot = (math.floor(q + 0.5) % 4) * 90,
        yaw = self:GetOwner():EyeAngles().y,
    }
end

function TOOL:LeftClick(trace)
    if CLIENT then return true end
    local P = BMX.Park
    local ply = self:GetOwner()
    local shape = self:GetClientInfo("shape")
    local params = { self:GetClientNumber("size", 2), self:GetClientNumber("variant", 1) }
    if not P.Shapes[shape] then return false end
    local pos, yaw = P.Placement(trace, shape, params, options(self))
    if not pos then return false end
    -- The spawn menu's door, as the /bike window asks it (sv_menu.lua): the server's
    -- entity limit and its admin mod's rules on the piece's class.
    if hook.Run("PlayerSpawnSENT", ply, P.ClassName(shape, params)) == false then return false end
    local e, why = P.Place(ply, shape, params, pos, Angle(0, yaw, 0))
    if not e then
        BMX.Tell(ply, tostring(why))
        return false
    end
    undo.Create("BMX park piece")
    undo.AddEntity(e)
    undo.SetPlayer(ply)
    undo.Finish()
    -- And it is the builder's, for the limit's count and the prop protection.
    hook.Run("PlayerSpawnedSENT", ply, e)
    return true
end

function TOOL:RightClick()
    if CLIENT then return true end
    local rot = (self:GetClientNumber("rot", 0) + 1) % 4
    self:GetOwner():ConCommand("bmx_park_rot " .. rot)
    return true
end

-- Your own pieces, or anybody's with "BMX - Build Parks": a park somebody else built
-- (or an admin loaded) was taken apart a piece at a time by whoever had the tool.
function TOOL:Reload(trace)
    if CLIENT then return true end
    local e = trace.Entity
    if not BMX.Park.IsPiece(e) then return false end
    local ply = self:GetOwner()
    if e.BMXOwner ~= ply and not BMX.Can(ply, "BMX - Build Parks") then
        BMX.Tell(ply, "that piece is not yours to remove.")
        return false
    end
    e:Remove()
    return true
end

if CLIENT then
    -- The ghost: where a click would put the piece, as a footprint box.
    function TOOL:Think()
        local P = BMX.Park
        local ply = LocalPlayer()
        local shape = self:GetClientInfo("shape")
        local params = { self:GetClientNumber("size", 2), self:GetClientNumber("variant", 1) }
        local b = P.Build(shape, params)
        if not b then return end
        local pos, yaw = P.Placement(ply:GetEyeTrace(), shape, params, options(self))
        if not pos then return end
        P.Ghost = { pos = pos, ang = Angle(0, yaw, 0), mins = b.mins, maxs = b.maxs, t = CurTime() }
    end

    -- THE PICKERS. Every piece is chosen by its picture, the spawn menu's own
    -- (BMX.Menu.ParkIcon), and so is its size and which kind of it: the pictures in
    -- each row are of the piece as the other two rows have it. What is picked is the
    -- tool's convars, and the rows follow them however they were changed.
    local PICKED, HOVER = Color(232, 64, 52), Color(120, 130, 142)
    local cvShape, cvSize, cvVariant = "bmx_park_shape", "bmx_park_size", "bmx_park_variant"

    local function read(name, fallback)
        local cv = GetConVar(name)
        return cv and cv:GetString() or fallback
    end

    -- A picture with its name under it; `Picked` marks the one chosen.
    local function tile(row, size, label, pick)
        local b = vgui.Create("DButton", row)
        b:SetText("")
        b:SetSize(size, size + 16)
        b:SetTooltip(label)
        b.Label = label
        b.DoClick = pick
        b.Paint = function(self, w, h)
            if self.Picked or self:IsHovered() then
                draw.RoundedBox(4, 0, 0, w, h, self.Picked and PICKED or HOVER)
            end
            draw.SimpleText(self.Label, "DermaDefault", w / 2, h - 9, self.Picked and color_white or color_black,
                TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
        end
        local img = vgui.Create("DImage", b)
        img:SetPos(2, 2)
        img:SetSize(size - 4, size - 4)
        img:SetMouseInputEnabled(false)
        b.Picture = img
        return b
    end

    local function picture(b, shape, size, variant)
        local path = BMX.Menu.ParkIcon(shape, size, variant)
        if b.Path ~= path then
            b.Path = path
            b.Picture:SetImage(path)
        end
    end

    local function build(panel)
        local P, L = BMX.Park, BMX.L
        panel:Help("#tool.bmx_park.desc")

        local function row(title)
            local head = panel:Help(title)
            local r = vgui.Create("DIconLayout")
            r:SetSpaceX(4)
            r:SetSpaceY(4)
            panel:AddItem(r)
            return r, head
        end

        local shapes, sizes, variants = {}, {}, {}
        local pieceRow = row(L("Piece"))
        for _, id in ipairs(P.Order) do
            shapes[#shapes + 1] = tile(pieceRow, 84, L(P.Shapes[id].name), function() RunConsoleCommand(cvShape, id) end)
            shapes[#shapes].Shape = id
        end
        local sizeRow = row(L("Size"))
        for i, s in ipairs(P.SIZES) do
            sizes[i] = tile(sizeRow, 84, L(s.name), function() RunConsoleCommand(cvSize, tostring(i)) end)
        end
        -- As many as the shape with the most kinds has; a shape with none has no row.
        local variantRow, variantHead = row(L("Kind"))
        local most = 0
        for _, id in ipairs(P.Order) do most = math.max(most, #(P.Shapes[id].variants or {})) end
        for i = 1, most do
            variants[i] = tile(variantRow, 84, "", function() RunConsoleCommand(cvVariant, tostring(i)) end)
        end

        -- A form puts each thing it is given in a padded box of its own: the box goes with
        -- it, or a row that is not there leaves its padding behind.
        local function show(p, on)
            p:SetVisible(on)
            local box = p:GetParent()
            if IsValid(box) and box ~= panel then
                box:SetVisible(on)
                box:InvalidateLayout()
            end
        end

        local shape, size, variant
        local function refresh()
            local a, b, c = read(cvShape, "quarterpipe"), read(cvSize, "2"), read(cvVariant, "1")
            if a == shape and b == size and c == variant then return end
            shape, size, variant = a, b, c
            local id = P.Shapes[a] and a or P.Order[1]
            local def = P.Shapes[id]
            local p = P.Params(id, { tonumber(b), tonumber(c) })
            for _, t in ipairs(shapes) do
                t.Picked = t.Shape == a
                picture(t, t.Shape, p[1], tonumber(c))
            end
            for i, t in ipairs(sizes) do
                t.Picked = i == p[1]
                picture(t, id, i, p[2])
            end
            local names = def.variants
            show(variantRow, names ~= nil)
            show(variantHead, names ~= nil)
            for i, t in ipairs(variants) do
                local name = names and names[i] and L(names[i])
                t:SetVisible(name ~= nil)
                if name then
                    t.Label = name
                    t:SetTooltip(name)
                    t.Picked = i == p[2]
                    picture(t, id, p[1], i)
                end
            end
            variantRow:Layout()          -- (DIconLayout only lays out again when it is asked to)
            panel:InvalidateLayout()
        end
        pieceRow.Think = refresh
        refresh()

        panel:NumSlider(L("Turn (quarter turns)"), "bmx_park_rot", 0, 3, 0)
        panel:CheckBox(L("Snap to pieces"), "bmx_park_snap")
        panel:CheckBox(L("Slide along the side you snap to"), "bmx_park_slide")
        panel:Help(L("bmx_park_save <name>, bmx_park_load <name> and bmx_park_preset <name> keep and build whole parks (admins)."))
    end
    function TOOL.BuildCPanel(panel) BMX.LangPanel(panel, build) end
end
