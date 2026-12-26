--[[--------------------------------------------------------------------------
    tests/lib/langtour.lua

    EVERYTHING THE ADDON SHOWS A PLAYER, SHOWN. Boots a client, opens each window and
    page, puts it on each kind of vehicle, lands every trick, plays a replay, stands it
    at a kiosk, and writes down every text a panel or a draw call was given, in order:

        local seen = Tour(function(cl) ... end)     -- `before` it is shown: the language
        seen[i] = { where = "options", text = "Camera distance", font = ... }

    The real code runs; only the panels are stand-ins. So two tours, in two languages, say
    the same things in the same order, which is what tests/test_lang.lua compares.
----------------------------------------------------------------------------]]

local F = require("lib.fixture")

local function Tour(before)
    local sv, world = F.server()
    local cl = F.client(world)
    local E = cl.env
    local B = E.BMX
    local seen, where = {}, "boot"
    local function note(text, font, kind)
        if type(text) == "string" and text ~= "" then
            seen[#seen + 1] = { where = where, text = text, font = font, kind = kind }
        end
    end

    ----------------------------------------------------------------------
    -- What shows text
    ----------------------------------------------------------------------
    local texts = E.draw.SimpleText
    E.draw.SimpleText = function(t, f, ...) note(tostring(t), f, "draw") return texts(t, f, ...) end
    E.draw.DrawText = function(t, f) note(tostring(t), f, "draw") end
    E.chat = { AddText = function(...)
        local line = {}
        for i = 1, select("#", ...) do local v = select(i, ...) if type(v) == "string" then line[#line + 1] = v end end
        note(table.concat(line), nil, "chat")
    end }

    E.surface.DrawTexturedRectRotated = E.surface.DrawTexturedRectRotated or function() end

    local made = {}
    local new
    -- (every method a panel has; a field somebody asks for and never set is nil)
    local FIELD = { Info = true, Label = true, TextX = true, Picked = true, Path = true, Picture = true, Think = true, Shape = true }
    local catch = { __index = function(_, k)
        if type(k) == "string" and k:match("^[A-Z]") and not FIELD[k] then return function() end end
    end }
    function new(class, parent)
        local p = setmetatable({ class = class, parent = parent, choices = {} }, catch)
        local function shows(kind) return function(_, t) note(t, nil, kind) end end
        p.SetText, p.SetTooltip, p.SetTitle = shows("text"), shows("tooltip"), shows("title")
        p.SetPlaceholderText, p.SetLabel = shows("text"), shows("text")
        function p:IsValid() return true end
        function p:IsHovered() return true end
        function p:GetParent() return self.parent end
        function p:GetWide() return 600 end
        function p:GetTall() return 400 end
        function p:Add(c) return new(c, self) end
        function p:AddChoice(t, d, on)
            note(t, nil, "choice")
            self.choices[#self.choices + 1] = d
            if on then self.picked = #self.choices end
        end
        function p:GetSelected() return self.picked, self.choices[self.picked or 0] end
        function p:AddSheet(t) note(t, nil, "tab") end
        function p:AddOption(t) note(t, nil, "option") end
        function p:AddSubMenu() return new("DMenu", self) end
        -- (a DForm's)
        function p:Help(t) note(t, nil, "heading") return new("DLabel", self) end
        function p:ControlHelp(t) note(t, nil, "help") end
        function p:NumSlider(t) note(t, nil, "label") end
        function p:CheckBox(t) note(t, nil, "label") end
        function p:Button(t) note(t, nil, "text") return new("DButton", self) end
        if class == "DNumSlider" then p.Label = new("DLabel", p) end
        made[#made + 1] = p
        return p
    end
    E.vgui = { Create = new }
    -- Every panel made since, painted once.
    local function paint()
        local list = made
        made = {}
        for _, p in ipairs(list) do
            local fn = rawget(p, "Paint")
            if fn then fn(p, 300, 92) end
        end
    end
    local pages = {}
    E.spawnmenu = { AddToolMenuOption = function(_, _, _, name, _, _, fn) pages[#pages + 1] = { name, fn } end }
    E.input = E.input or {}
    E.input.GetKeyName = function() return "o" end
    for k, v in pairs(cl.tools.bmx_park.ClientConVar) do E.CreateClientConVar("bmx_park_" .. k, v, true, true) end

    local me = cl:player("Human", { superadmin = true })
    cl.localPlayer = me
    if before then before(cl, E) end
    local function set(name, v) E.GetConVar(name):SetString(v) end
    local function frame() E.hook.Run("HUDPaint") end

    ----------------------------------------------------------------------
    -- The windows and the pages
    ----------------------------------------------------------------------
    where = "engine phrases"
    local keys = {}
    for k in pairs(cl.phrases) do keys[#keys + 1] = k end
    table.sort(keys)
    for _, k in ipairs(keys) do note(cl.phrases[k], nil, "phrase") end

    where = "menu"
    B.Menu.Open() paint()
    where = "rental"
    B.Rental.OpenWindow(E.NULL) paint()

    where = "options"
    E.hook.Run("PopulateToolMenu")
    for _, p in ipairs(pages) do p[2](new("ControlPanel")) end
    paint()
    where = "options, not an admin"
    cl.localPlayer = cl:player("Guest")
    for _, p in ipairs(pages) do p[2](new("ControlPanel")) end
    cl.localPlayer = me
    where = "park tool"
    local tool = new("ControlPanel")
    cl.tools.bmx_park.BuildCPanel(tool)
    paint()
    where = "context menu"
    for _, id in ipairs({ "bmx_color", "bmx_childseat" }) do
        local prop = cl.properties and cl.properties[id]
        if prop and prop.MenuOpen then prop:MenuOpen(new("DMenu"), E.NULL) end
    end

    ----------------------------------------------------------------------
    -- The guide, of every vehicle, with an auto rider about and without
    ----------------------------------------------------------------------
    where = "guide"
    -- (VehicleIDs is what the guide steps through; skates are worn, and have a guide too)
    local ids = B.VehicleIDs()
    ids[#ids + 1] = "skates"
    for round = 1, 3 do
        B.AutoRide.Available = function() return round > 1 end
        B.AutoRide.KeyName = function() return round == 2 and "O" or nil end
        for _, id in ipairs(round == 1 and ids or { "stock" }) do
            if B.Bikes[id] then
                B.GuideShow(true, id)
                frame()
                for _, page in ipairs(B.GuideCurrentLayout().pages) do
                    for _, it in ipairs(page) do note(it.text, it.font, "guide") end
                end
                for _, foot in ipairs(B.GuideCurrentLayout().foot) do note(foot, "BMX.GuideKeys", "guide") end
            end
        end
        B.GuideShow(false)
    end

    ----------------------------------------------------------------------
    -- Riding
    ----------------------------------------------------------------------
    where = "hud"
    local ride
    B.LocalBike = function() return ride end
    local function on(class, dress)
        ride = cl:clientEntity(class)
        if dress then dress(ride) end
        frame()
    end
    on("bmx_base", function(b) b:SetStamina(1) b:SetScore(1234) end)
    for _, u in ipairs({ "mph", "ups", "kmh" }) do set("bmx_units", u) frame() end
    B.TrickHUD.Combo({ state = 0, n = 3, base = 900, bonus = 0, names = { "Backflip", "Wheelie" }, at = E.CurTime() })
    B.ComboHUD = function() return { state = 0, n = 3, at = E.CurTime() } end
    ride.GetGrounded = function() return false end
    frame()
    world.time = world.time + 1.5
    frame()
    B.ComboHUD = function() return nil end
    on("bmx_road")
    on("bmx_ebike", function(b) b:SetAssist(3) b:SetBattery(0.625) end)
    ride:SetBattery(-1) frame()
    on("bmx_dirtbike", function(b) b:SetRpm(5250) b:SetGear(3) b:SetClutch(1) end)
    ride:SetClutch(0) frame()
    local skate = B.ClassFor("skateboard")
    for _, flags in ipairs({ { meter = true, grind = true, switch = true }, { meter = true, nose = true, fakie = true },
            { meter = true, nollie = true } }) do
        on(skate, function(b) b:SetBoardFlags(B.Board.PackFlags(flags)) end)
    end
    where = "auto ride"
    me:SetNWBool(B.AutoRide.NW, true)
    frame()
    B.AutoRide.KeyName = function() return "O" end
    frame()
    me:SetNWBool(B.AutoRide.NW, false)

    where = "skates"
    ride = nil
    me:SetNWString("BMXWorn", "skates")
    me:SetNWInt("BMXSkateGrind", 1)
    frame()
    me:SetNWInt("BMXSkateGrind", 0)
    me:SetNWString("BMXWorn", "")

    where = "tricks"
    ride = cl:clientEntity("bmx_base")
    local names = {}
    for _, id in ipairs(B.TrickOrder) do names[#names + 1] = B.Tricks[id].name end
    for _, n in ipairs({ "Tailwhip to Barspin", "Switch Kickflip", "Air Time", "Somebody's Own Trick" }) do names[#names + 1] = n end
    for i, name in ipairs(names) do
        B.TrickHUD.Landed({ { name = name, count = i % 7 == 0 and 2 or 1, points = 100 } })
        B.TrickHUD.PaintCallouts()
        world.time = world.time + 5
    end
    for state = 0, 2 do
        B.TrickHUD.Combo({ state = state, n = 2, base = 5000, bonus = 5000, names = { "Backflip", "Tailwhip to Barspin" }, at = E.CurTime() })
        frame()
        world.time = world.time + 10
    end
    ride = nil

    ----------------------------------------------------------------------
    -- The replay, the filmer, the camera's word, the hint
    ----------------------------------------------------------------------
    where = "replay"
    local R = B.Replay
    local function command(name, ...) cl:command(name, me, ...) end
    local e = { id = 1, x = 0, y = 0, z = 0, p = 0, yw = 0, r = 0, st = 0, wf = 0, wr = 0,
                cr = 0, wp = 0, br = 0, pose = 0, stance = 1, air = 0 }
    local function sample(map)
        return { map = map, subject = 1, date = 0, meta = { { id = 1, bike = "stock", color = 1, name = "Human", model = "" } },
            frames = { { t = 0, e = { e } }, { t = 10, e = { e } } },
            events = { { t = 1, k = "trick", text = "2x Backflip", pts = 100 },
                { t = 1, k = "combo", state = 0, n = 2, base = 10, bonus = 0, names = { "Backflip", "Wheelie" } },
                { t = 4, k = "combo", state = 1, n = 2, base = 10, bonus = 10, names = {} },
                { t = 8, k = "combo", state = 2, n = 2, base = 10, bonus = 0, names = {} } } }
    end
    command("bmx_replay")
    command("bmx_replay_save")
    command("bmx_replay_list")
    command("bmx_replay_load", "nope")
    command("bmx_replay_load")
    R.Start(sample(E.game.GetMap()))
    for _, mode in ipairs({ "chase", "free", "filmer", "follow" }) do command("bmx_replay_mode", mode) frame() end
    for _, t in ipairs({ 1.5, 4.5, 8.5 }) do R.Seek(t) frame() end
    command("bmx_replay_pause") frame()
    command("bmx_replay_save", "mine")
    command("bmx_replay_save", "")
    command("bmx_replay")
    R.Save("theirs", sample("gm_elsewhere"))
    command("bmx_replay_load", "theirs")
    for _, junk in ipairs({ "BMXR0\n{}", "BMXR0\n" .. E.util.TableToJSON({ v = 1, f = {} }), "junk", "BMXR1\nxx" }) do
        E.file.Write(R.DIR .. "/junk.txt", junk)
        command("bmx_replay_load", "junk")
    end

    where = "filmer"
    command("bmx_filmer_view")
    local cam = cl:clientEntity("bmx_filmer_cam")
    B.Filmers = function() return { cam } end
    command("bmx_filmer_view")
    frame()
    command("bmx_filmer_view")

    where = "camera"
    local f = 0
    E.FrameNumber = function() return f end
    B.CameraOwnsRide = function() return true end
    B.CameraTakeOver = function() return { "Somebody.View" } end
    for i = 1, 3 do f = i E.hook.Run("PostRender") end

    where = "hint"
    local jar = {}
    E.cookie = { GetString = function(k, d) return jar[k] or d end, Set = function(k, v) jar[k] = v end }
    me:SetNWString("BMXWorn", "skates")
    for _, t in ipairs(cl.timers) do if t.name == "BMX.GuideWatch" then t.fn() end end
    me:SetNWString("BMXWorn", "")

    ----------------------------------------------------------------------
    -- The weapons and the kiosk
    ----------------------------------------------------------------------
    where = "weapons"
    for _, class in ipairs({ "weapon_bmx_board", "weapon_bmx_skates", "weapon_bmx_lock" }) do
        local wep = setmetatable({}, { __index = cl.sweps[class] })
        if wep.DrawHUD then wep:DrawHUD() end
        wep.PrintWeaponInfo = function(self) note(self.Instructions, nil, "draw") end
        if wep.DrawWeaponSelection then wep:DrawWeaponSelection(0, 0, 200, 150, 255) end
    end
    where = "kiosk"
    local machine = cl:clientEntity("bmx_rental")
    machine:SetPos(E.Vector(0, 0, 0))
    machine:SetAngles(E.Angle(0, 0, 0))
    E.EyePos = function() return E.Vector(100, 0, 10) end
    B.Kiosk.Draw(machine)

    return seen, cl, sv, world
end

return Tour
