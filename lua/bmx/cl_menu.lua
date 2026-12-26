--[[--------------------------------------------------------------------------
    bmx/cl_menu.lua

    The /bike window (sh_menu.lua says what it is). One tab per section of
    BMX.Menu.Catalog(): a vehicle tab is a grid of big buttons, one per
    vehicle; the Park tab is a row per piece with its size and variant.

    A vehicle click runs bmx_spawn and closes the window, so you can ride at
    once. A park click sends bmx_menu_spawn and leaves the window open, since a
    park is built from several pieces.

        bmx_menu    open it from the console (or bind a key to it)
----------------------------------------------------------------------------]]

local M = BMX.Menu
local L = BMX.L             -- the catalogue is English; it is translated as it is shown

local COL = {
    bg     = Color(24, 28, 34, 245),
    panel  = Color(36, 42, 50),
    hover  = Color(52, 60, 72),
    accent = Color(232, 64, 52),
    text   = Color(236, 238, 240),
    dim    = Color(150, 158, 168),
}

surface.CreateFont("BMX.MenuTitle", { font = "Roboto", size = 24, weight = 800 })
surface.CreateFont("BMX.MenuItem",  { font = "Roboto", size = 20, weight = 700 })
surface.CreateFont("BMX.MenuInfo",  { font = "Roboto", size = 15, weight = 500 })

local function flatButton(parent, label, font)
    local b = vgui.Create("DButton", parent)
    b:SetText("")
    b.Label = label
    b.Paint = function(self, w, h)
        draw.RoundedBox(4, 0, 0, w, h, self:IsHovered() and COL.hover or COL.panel)
        if self.Info then
            local x = self.TextX or 12
            draw.SimpleText(self.Label, font or "BMX.MenuItem", x, 10, COL.text)
            draw.DrawText(self.Info, "BMX.MenuInfo", x, 36, COL.dim)
        else
            draw.SimpleText(self.Label, font or "BMX.MenuItem", w / 2, h / 2, COL.text,
                TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
        end
        if self:IsHovered() then surface.SetDrawColor(COL.accent) surface.DrawRect(0, h - 3, w, 3) end
    end
    return b
end

-- Wrap `text` to fit `w` pixels in `font`, at most `lines` lines.
local function wrap(text, font, w, lines)
    surface.SetFont(font)
    local out = BMX.WrapText(text, font, w, function(_, s) return (surface.GetTextSize(s)) end)
    return table.concat(out, "\n", 1, math.min(lines, #out))
end

-- `pick(id)` is what a click does; the /bike window spawns, the rental machine
-- rents (cl_rental.lua).
local function vehicleTab(sheet, sec, frame, pick)
    local scroll = vgui.Create("DScrollPanel", sheet)
    local grid = vgui.Create("DIconLayout", scroll)
    grid:Dock(FILL)
    grid:SetSpaceX(8)
    grid:SetSpaceY(8)
    for _, it in ipairs(sec.items) do
        local b = flatButton(grid, L(it.name))
        b:SetSize(300, 92)
        b.TextX = 92
        b.Info = wrap(L(it.info), "BMX.MenuInfo", 196, 2)
        if it.icon then
            local img = vgui.Create("DImage", b)
            img:SetPos(10, 10)
            img:SetSize(72, 72)
            img:SetImage(it.icon)
            img:SetMouseInputEnabled(false)
        end
        b:SetTooltip(L(it.info))
        b.BMXVehicleId = it.id          -- pointed at: its model is built (BMX.ModelIntent)
        b.DoClick = function()
            if pick then pick(it.id) else RunConsoleCommand("bmx_spawn", it.id) end
            surface.PlaySound("ui/buttonclick.wav")
            frame:Close()
        end
    end
    return scroll
end
M.VehicleTab = vehicleTab
M.Colors = COL

local function parkTab(sheet, sec)
    local scroll = vgui.Create("DScrollPanel", sheet)
    local hint = scroll:Add("DLabel")
    hint:Dock(TOP)
    hint:DockMargin(4, 0, 4, 6)
    hint:SetFont("BMX.MenuInfo")
    hint:SetTextColor(COL.dim)
    hint:SetText(L("Look where you want it, then click. Ramps face the way you look. Z undoes."))
    for _, it in ipairs(sec.items) do
        local row = scroll:Add("DPanel")
        row:Dock(TOP)
        row:DockMargin(0, 0, 0, 6)
        row:SetTall(56)
        row.Paint = function(_, w, h) draw.RoundedBox(4, 0, 0, w, h, COL.panel) end

        local pic = vgui.Create("DImage", row)
        pic:Dock(LEFT)
        pic:DockMargin(4, 4, 0, 4)
        pic:SetWide(48)
        pic:SetImage(it.icon)

        local name = vgui.Create("DLabel", row)
        name:Dock(LEFT)
        name:DockMargin(10, 0, 0, 0)
        name:SetWide(170)
        name:SetFont("BMX.MenuItem")
        name:SetTextColor(COL.text)
        name:SetText(L(it.name))

        local go = flatButton(row, L("Spawn"), "BMX.MenuInfo")
        go:Dock(RIGHT)
        go:DockMargin(0, 12, 6, 12)
        go:SetWide(80)

        local size = vgui.Create("DComboBox", row)
        size:Dock(RIGHT)
        size:DockMargin(0, 16, 8, 16)
        size:SetWide(90)
        for i, s in ipairs(BMX.Park.SIZES) do size:AddChoice(L(s.name), i, i == 2) end

        local variant
        if it.variants then
            variant = vgui.Create("DComboBox", row)
            variant:Dock(RIGHT)
            variant:DockMargin(0, 16, 8, 16)
            variant:SetWide(130)
            for i, v in ipairs(it.variants) do variant:AddChoice(L(v), i, i == 1) end
        end

        -- The picture follows the size and variant picked, as the Q menu's do.
        local function repic()
            local _, sz = size:GetSelected()
            local v = 1
            if variant then local _, vv = variant:GetSelected(); v = vv or 1 end
            pic:SetImage(M.ParkIcon(it.id, sz or 2, v))
        end
        size.OnSelect = repic
        if variant then variant.OnSelect = repic end

        go.DoClick = function()
            local _, s = size:GetSelected()
            local v = 1
            if variant then local _, vv = variant:GetSelected(); v = vv or 1 end
            net.Start(M.NET_SPAWN)
            net.WriteString(it.id)
            net.WriteUInt(s or 2, 4)
            net.WriteUInt(v, 4)
            net.SendToServer()
            surface.PlaySound("ui/buttonclick.wav")
        end
    end
    return scroll
end

function M.Open()
    if IsValid(M.Frame) then M.Frame:Remove() end
    local f = vgui.Create("DFrame")
    M.Frame = f
    f:SetSize(math.min(600, ScrW() - 40), math.min(520, ScrH() - 40))
    f:Center()
    f:SetTitle("")
    f:MakePopup()
    f.Paint = function(_, w, h)
        draw.RoundedBox(6, 0, 0, w, h, COL.bg)
        surface.SetDrawColor(COL.accent)
        surface.DrawRect(0, 0, w, 3)
        draw.SimpleText("BMX", "BMX.MenuTitle", 14, 12, COL.text)
        draw.SimpleText(L("pick something to spawn"), "BMX.MenuInfo", 72, 18, COL.dim)
    end

    local sheet = vgui.Create("DPropertySheet", f)
    sheet:Dock(FILL)
    sheet:DockMargin(0, 18, 0, 0)
    sheet.Paint = nil
    for _, sec in ipairs(M.Catalog()) do
        local panel = sec.kind == "park" and parkTab(sheet, sec) or vehicleTab(sheet, sec, f)
        sheet:AddSheet(L(sec.title), panel)
    end

    -- AUTO RIDE (sh_autoride.lua), from here as well as O: the bike rides
    -- itself, the way the trick bot does. Off the bike the server says so.
    local on = BMX.AutoRide and BMX.AutoRide.Active(LocalPlayer())
    local ar = flatButton(f, on and L("Stop auto ride") or L("Auto ride"), "BMX.MenuInfo")
    ar:SetSize(120, 24)
    ar:SetPos(f:GetWide() - 120 - 110, 8)
    ar:SetTooltip(L("The bike rides itself round the park and does tricks, the way the trick bot does. "
        .. "O, or any ride key, gives you the bars back."))
    ar.DoClick = function()
        RunConsoleCommand("bmx_autoride")
        surface.PlaySound("ui/buttonclick.wav")
        f:Close()
    end

    -- HOW TO RIDE IT: the controls and tricks of what you are on (cl_tricks.lua).
    local gd = flatButton(f, L("Controls"), "BMX.MenuInfo")
    gd:SetSize(120, 24)
    gd:SetPos(f:GetWide() - 120 - 110 - 128, 8)
    gd:SetTooltip(L("The controls and tricks of the vehicle you are on. /guide in chat opens it too."))
    gd.DoClick = function()
        BMX.GuideShow(true)
        surface.PlaySound("ui/buttonclick.wav")
        f:Close()
    end
end

BMX.LangPhrase("BMX Park", "BMX Park")     -- what Z says it undid (sv_menu.lua)

net.Receive(M.NET_OPEN, function() M.Open() end)
net.Receive(M.NET_GUIDE, function() BMX.GuideShow(not BMX.TricksOverlayVisible()) end)
concommand.Add("bmx_menu", function() M.Open() end)
