--[[--------------------------------------------------------------------------
    The trick and combo strip (cl_trickhud.lua) and its three sounds: what is drawn,
    that it stays on the screen, that it is gone in a replay and with its switch off,
    one sound per event, and the grace clock the server sends for the bar
    (sv_combo.lua).
----------------------------------------------------------------------------]]

local F = require("lib.fixture")
local H = require("lib.hud")

-- A ridden bike on the server and its rider's own client.
local function scene()
    local sv, world = F.server()
    local bike = F.bike(sv)
    local ply = F.rider(sv, bike, { name = "Human" })
    sv:run(0.5)
    local cl = F.client(world)
    cl.localPlayer = cl:player("Human")
    local s = { sv = sv, cl = cl, world = world, bike = bike, ply = ply, E = cl.env }
    s.read = #world.wire
    -- Everything the server sent this rider since the last call, delivered in order.
    function s.deliver()
        local got = {}
        while s.read < #world.wire do
            s.read = s.read + 1
            local m = world.wire[s.read]
            if m.name:find("^bmx_trick") or m.name:find("^bmx_combo") then cl:deliver(m) got[#got + 1] = m.name end
        end
        return got
    end
    function s.cues()
        local out = {}
        for _, e in ipairs(cl.sounds) do
            local k = tostring(e.name):match("^bmx/(trick_landed)%.wav$") or tostring(e.name):match("^bmx/(combo_%a+)%.wav$")
            if k then out[#out + 1] = k end
        end
        return out
    end
    return s
end

local function words(calls)
    local t = {}
    for _, d in ipairs(calls) do if d.op == "text" then t[#t + 1] = d.text end end
    return table.concat(t, " | ")
end

local function trick(name, points, count) return { name = name, points = points or 100, count = count or 1 } end

T.test("trick strip: a chain is chips by kind, its worth, its multiplier and a full bar", function()
    local s = scene()
    H.Screen(s.cl, 1920, 1080)
    s.bike:AwardTricks({ trick("Backflip", 500) })
    s.deliver()
    local one = words(H.Frame(s.cl))
    T.ok(one:find("Backflip", 1, true) and one:find("+500", 1, true), "a landed trick and its points: " .. one)
    T.ok(not one:find("x1", 1, true), "one trick is not a combo yet")
    s.bike:AwardTricks({ trick("Crank Grind", 140), trick("Wheelie", 60) })
    s.deliver()
    s.world.time = s.world.time + 0.5
    local calls = H.Frame(s.cl)
    local all = words(calls)
    T.ok(all:find("700", 1, true) and all:find("x3", 1, true), "worth and multiplier: " .. all)
    for _, w in ipairs({ "Backflip", "Crank Grind", "Wheelie" }) do T.ok(all:find(w, 1, true), w .. " is a chip") end
    local polys = 0
    for _, d in ipairs(calls) do if d.op == "poly" then polys = polys + 1 end end
    T.ok(polys > 30, "drawn as polygons, no picture: " .. polys)
end)

T.test("trick strip: every kind has a glyph, convex and clockwise, and every trick a kind", function()
    local s = scene()
    local B = s.E.BMX
    for look in pairs(B.TrickLooks) do T.ok(B.TrickHUD.Glyphs[look], look .. " has a glyph") end
    for name, g in pairs(B.TrickHUD.Glyphs) do
        for _, p in ipairs(g) do
            local n = #p / 2
            T.ok(n >= 3 and n <= 24, name .. ": " .. n .. " corners")
            for i = 0, n - 1 do
                local ax, ay = p[i * 2 + 1], p[i * 2 + 2]
                local j, k = (i + 1) % n, (i + 2) % n
                local bx, by, cx, cy = p[j * 2 + 1], p[j * 2 + 2], p[k * 2 + 1], p[k * 2 + 2]
                T.ok((bx - ax) * (cy - by) - (by - ay) * (cx - bx) >= -1e-9, name .. ": turns one way, clockwise on screen")
                T.ok(math.abs(ax) <= 1.3 and math.abs(ay) <= 1.3, name .. ": inside its box")
            end
        end
    end
    for _, id in ipairs(B.TrickOrder) do T.ok(B.TrickLooks[B.Tricks[id].look], id .. " has a look") end
    -- names as the wire says them
    for name, want in pairs({ Backflip = "flip", ["2x Backflip"] = "flip", ["360"] = "spin", ["Switch Kickflip"] = "flip",
        ["Fakie 180"] = "spin", Fakie = "manual", ["Tailwhip to Barspin"] = "spin", ["Backflip Superman"] = "flip",
        Superman = "grab", ["50-50"] = "grind", ["Switch Nose Manual"] = "manual", ["Air Time"] = "air",
        ["Pop Shove-it"] = "spin", ["Bri Flip"] = "flip", ["Somebody's own"] = "air" }) do
        T.eq(B.TrickLookOf(name), want, name)
    end
end)

T.test("trick strip: nothing leaves the screen, at any size, however long the names", function()
    local s = scene()
    local long = { "Switch Double Varial Heelflip", "Bigspin Hardflip 360", "Switch Nose Manual", "Double Peg Grind",
                   "Backflip Superman", "Tailwhip to Barspin", "Switch Impossible 360" }
    for _, size in ipairs({ { 1280, 720 }, { 1920, 1080 }, { 3440, 1440 }, { 800, 600 } }) do
        H.Screen(s.cl, size[1], size[2])
        for _, ending in ipairs({ "open", "landed", "bailed" }) do
            for _, name in ipairs(long) do s.bike:AwardTricks({ trick(name, 65000, 3) }) end
            if ending ~= "open" then s.E.BMX.TrickHUD.Landed({}) s.sv.env.BMX.ComboEnd(s.bike, ending == "landed") end
            s.deliver()
            for _ = 1, 14 do
                s.world.time = s.world.time + 0.05
                for _, d in ipairs(H.Frame(s.cl)) do
                    if d.col[4] > 1 then
                        local x0, y0, x1, y1 = H.Bounds(d)
                        T.ok(x0 >= 0 and y0 >= 0 and x1 <= size[1] and y1 <= size[2],
                            string.format("%dx%d %s: %s %s at %.0f,%.0f..%.0f,%.0f", size[1], size[2], ending, d.op, d.text or "", x0, y0, x1, y1))
                    end
                end
            end
            s.bike.st.combo = nil
        end
    end
end)

T.test("trick strip: LANDED and BAILED are told apart, and go", function()
    for _, landed in ipairs({ true, false }) do
        local s = scene()
        H.Screen(s.cl, 1920, 1080)
        s.bike:AwardTricks({ trick("Backflip", 500), trick("Wheelie", 100) })
        s.deliver()
        s.world.time = s.world.time + 0.4
        s.sv.env.BMX.ComboEnd(s.bike, landed)
        s.deliver()
        s.world.time = s.world.time + 0.3
        local calls = H.Frame(s.cl)
        local all = words(calls)
        T.eq(all:find("COMBO LANDED  +600", 1, true) ~= nil, landed, "landed with its bonus: " .. all)
        T.eq(all:find("BAILED", 1, true) ~= nil, not landed, "or bailed: " .. all)
        local reds, greens = 0, 0
        for _, d in ipairs(calls) do
            if d.op == "poly" and d.col[1] > 200 and d.col[2] < 100 then reds = reds + 1 end
            if d.op == "poly" and d.col[2] > 190 and d.col[1] < 100 then greens = greens + 1 end
        end
        T.eq(reds > 0, not landed, "red is the bail's")
        T.eq(greens > 0, landed, "green the landing's")
        s.world.time = s.world.time + 3
        T.eq(#H.Frame(s.cl), 0, "and then the screen is clear")
    end
end)

T.test("trick strip: hidden in a replay, by its own switch and with the rider HUD", function()
    local s = scene()
    H.Screen(s.cl, 1280, 720)
    s.bike:AwardTricks({ trick("Backflip", 500), trick("Wheelie", 100) })
    s.deliver()
    T.ok(#H.Frame(s.cl) > 0, "drawn")
    s.E.RunConsoleCommand("bmx_trick_hud", "0")
    T.eq(#H.Frame(s.cl), 0, "bmx_trick_hud 0")
    s.E.RunConsoleCommand("bmx_trick_hud", "1")
    s.E.RunConsoleCommand("bmx_hud", "0")
    T.eq(#H.Frame(s.cl), 0, "bmx_hud 0")
    s.E.RunConsoleCommand("bmx_hud", "1")
    local active = s.E.BMX.ReplayActive
    s.E.BMX.ReplayActive = function() return true end
    s.E.BMX.TrickHUD.PaintCallouts() s.E.BMX.TrickHUD.PaintChain()
    T.eq(#s.cl.draws, 0, "the replay draws its own")
    T.eq(s.E.BMX.TrickHUD.Cue("trick_landed"), false, "and is not talked over")
    s.E.BMX.ReplayActive = active
    T.ok(#H.Frame(s.cl) > 0, "back again")
end)

T.test("trick strip: a frame of it makes no colour and no vertex list of its own", function()
    local s = scene()
    H.Screen(s.cl, 1920, 1080)
    s.bike:AwardTricks({ trick("Backflip", 500), trick("Crank Grind", 100), trick("Method", 100) })
    s.deliver()
    H.Frame(s.cl)
    s.cl.draws = nil
    local colours, lists, n = 0, {}, 0
    s.E.Color = function(r, g, b, a) colours = colours + 1 return { r = r, g = g, b = b, a = a or 255 } end
    s.E.surface.DrawPoly = function(v) if not lists[v] then lists[v] = true n = n + 1 end end
    local function frame() s.world.time = s.world.time + 0.015 s.E.BMX.TrickHUD.PaintCallouts() s.E.BMX.TrickHUD.PaintChain() end
    for _ = 1, 5 do frame() end
    local first = n
    T.ok(first > 0 and first <= 22, "one list per number of corners: " .. first)
    for _ = 1, 30 do frame() end
    T.eq(n, first, "the same lists, frame after frame")
    T.eq(colours, 0, "no Color() while drawing")
end)

T.test("trick cues: one sound per event, at the ride volume, and one switch", function()
    local s = scene()
    s.bike:AwardTricks({ trick("Backflip", 500), trick("Air Time", 100) })
    s.deliver()
    T.eq(table.concat(s.cues(), ","), "trick_landed", "a landing with two tricks is one landing")
    s.sv.env.BMX.ComboEnd(s.bike, true)
    s.deliver()
    T.eq(table.concat(s.cues(), ","), "trick_landed,combo_bank", "banked")
    s.cl.sounds = {}
    s.bike:AwardTricks({ trick("Backflip", 500) })
    s.bike:AwardTricks({ trick("Wheelie", 100) })
    s.sv.env.BMX.ComboEnd(s.bike, false)
    s.deliver()
    T.eq(table.concat(s.cues(), ","), "trick_landed,trick_landed,combo_lost", "two landings, one loss")
    -- a lone trick is not a combo: nothing banked, nothing lost
    for _, landed in ipairs({ true, false }) do
        s.cl.sounds = {}
        s.bike:AwardTricks({ trick("Backflip", 500) })
        s.sv.env.BMX.ComboEnd(s.bike, landed)
        s.deliver()
        T.eq(table.concat(s.cues(), ","), "trick_landed", "a lone trick " .. (landed and "landed" or "lost"))
    end
    -- the volume and the switches
    local function vol()
        s.cl.sounds = {}
        s.E.BMX.TrickHUD.Cue("combo_bank")
        return s.cl.sounds[1] and s.cl.sounds[1].vol or 0
    end
    local full = vol()
    T.near(full, s.E.BMX.Sounds.combo_bank.vol, 1e-9, "as designed at bmx_vol_ride 1")
    s.E.RunConsoleCommand("bmx_vol_ride", "0.5")
    T.near(vol(), full * 0.5, 1e-9, "under the ride volume")
    s.E.RunConsoleCommand("bmx_vol_ride", "0")
    T.eq(vol(), 0, "silent at 0")
    s.E.RunConsoleCommand("bmx_vol_ride", "1")
    s.E.RunConsoleCommand("bmx_trick_sounds", "0")
    T.eq(vol(), 0, "and with its own switch off")
    s.E.RunConsoleCommand("bmx_trick_sounds", "1")
    for _, key in ipairs({ "trick_landed", "combo_bank", "combo_lost" }) do
        local f = io.open("sound/" .. s.E.BMX.Sounds[key].path, "rb")
        T.ok(f, key .. " is on disk")
        local size = f and f:seek("end") or 0
        if f then f:close() end
        T.ok(size > 1000 and size < 100000, key .. " is short: " .. size .. " bytes")
    end
end)

-- The bar: ComboThink holds the clock in the air, on a rail and in a manual, and only the
-- server knows which. It says so when the clock starts and when it is held, and not for
-- wheels that touch for an instant.
T.test("combo clock: one message when it runs, one when it is held, none for a touch", function()
    local s = scene()
    local B, st = s.sv.env.BMX, s.bike.st
    local TH = s.E.BMX.TrickHUD
    local grace = s.bike:Cfg().Combo.grace
    s.bike:AwardTricks({ trick("Backflip", 500), trick("Wheelie", 100) })
    s.deliver()
    local heard = 0
    local function clocks() local n = heard heard = 0 return n end
    -- by hand, with the wheels where the case wants them
    local function think(grounded, seconds)
        st.grounded, st.grind, st.manual = grounded, nil, nil
        for _ = 1, math.floor(seconds / 0.02 + 0.5) do
            s.world.time = s.world.time + 0.02
            B.ComboThink(s.bike, st)
            for _, name in ipairs(s.deliver()) do if name == "bmx_combo_clock" then heard = heard + 1 end end
        end
    end
    think(false, 1)
    T.eq(clocks(), 0, "nothing in the air")
    T.eq(TH.TimeLeft(), 1, "the bar is full")
    think(true, 0.04) think(false, 0.04) think(true, 0.04) think(false, 0.04)
    T.eq(clocks(), 0, "nothing for a touch")
    think(true, 0.4)
    T.eq(clocks(), 1, "one when it runs")
    T.near(TH.TimeLeft(), 1 - 0.4 / grace, 0.08, "and the bar is where the server's clock is")
    think(false, 0.2)
    T.eq(clocks(), 1, "one when the next air holds it")
    T.eq(TH.TimeLeft(), 1, "full again")
    think(true, 0.4)
    s.deliver()
    T.ok(TH.TimeLeft() < 0.8, "running")
    s.bike:AwardTricks({ trick("Stoppie", 100) })
    s.deliver()
    T.eq(TH.TimeLeft(), 1, "another trick fills it")
    think(true, grace + 0.1)
    T.eq(st.combo, nil, "and it still banks at the grace, as before")
    -- a lone trick has no strip, so no clock
    clocks()
    s.bike:AwardTricks({ trick("Backflip", 500) })
    think(true, 0.5)
    T.eq(clocks(), 0, "none for a lone trick")
end)

-- A long rail or manual adds no trick for many seconds, and the strip went after six of
-- them with the chain still alive on the server.
T.test("trick strip: a chain held for a long time stays up, and one nobody ends goes", function()
    local s = scene()
    H.Screen(s.cl, 1280, 720)
    local B, st, TH = s.sv.env.BMX, s.bike.st, s.E.BMX.TrickHUD
    s.bike:AwardTricks({ trick("Backflip", 500), trick("Wheelie", 100) })
    s.deliver()
    local sent = 0
    st.grounded, st.manual, st.grind = false, nil, nil
    for _ = 1, 150 do
        s.world.time = s.world.time + 0.1
        B.ComboThink(s.bike, st)
        sent = sent + #s.deliver()
        TH.PaintChain()
    end
    T.ok(words(H.Frame(s.cl)):find("x2", 1, true), "15 s in the air and it is still there")
    T.between(sent, 5, 8, "a message every two seconds, no more")
    -- the bike is removed: nothing more comes
    s.world.time = s.world.time + 6.5
    T.eq(#H.Frame(s.cl), 0, "a chain the server has gone quiet about is gone")
end)

T.test("trick strip: getting off with a combo open tells the rider it landed", function()
    local s = scene()
    H.Screen(s.cl, 1280, 720)
    s.bike:AwardTricks({ trick("Backflip", 500), trick("Wheelie", 100) })
    s.deliver()
    s.ply:ExitVehicle()
    T.ok(not s.E.IsValid(s.bike:GetDriver()), "off it")
    s.sv:run(0.1)
    T.eq(s.bike.st.combo, nil, "the server banked it")
    s.deliver()
    s.world.time = s.world.time + 0.3
    T.ok(words(H.Frame(s.cl)):find("COMBO LANDED  +600", 1, true), "and the strip says so")
end)

-- The badge is the biggest thing under the chips; at its biggest it ran into them.
T.test("trick strip: the settled badge clears the chips above it", function()
    local s = scene()
    for _, size in ipairs({ { 1280, 720 }, { 1920, 1080 } }) do
        H.Screen(s.cl, size[1], size[2])
        s.bike.st.combo = nil
        for i = 1, 14 do s.bike:AwardTricks({ trick("Trick " .. i, 100) }) end
        s.deliver()
        s.world.time = s.world.time + 4
        local chips, badge = 0, math.huge
        for _, d in ipairs(H.Frame(s.cl)) do
            if d.op == "poly" then
                local _, y0, _, y1 = H.Bounds(d)
                if #d.v == 4 and y1 < size[2] * 0.78 then chips = math.max(chips, y1) end
                if #d.v == 24 then badge = math.min(badge, y0) end
            end
        end
        T.ok(chips > 0 and badge < math.huge, "both drawn")
        T.ok(badge >= chips, string.format("%d lines: badge from %.1f, chips to %.1f", size[2], badge, chips))
    end
end)

T.test("trick strip: a skater's combo shows and sounds the same", function()
    local sv, world = F.server()
    local ply = sv:player("Skater")
    local W = sv.env.BMX.Worn
    W.Equip(ply, "skates")
    local cl = F.client(world)
    cl.localPlayer = cl:player("Skater")
    H.Screen(cl, 1280, 720)
    local from = #world.wire
    W.Of(ply).proxy:AwardTricks({ trick("Soul Grind", 200), trick("180", 120) })
    for i = from + 1, #world.wire do
        if world.wire[i].name:find("^bmx_trick") or world.wire[i].name:find("^bmx_combo") then
            T.eq(world.wire[i].to, ply, "to the skater")
            cl:deliver(world.wire[i])
        end
    end
    world.time = world.time + 0.3
    local all = words(H.Frame(cl))
    T.ok(all:find("180", 1, true) and all:find("x2", 1, true), "chips and multiplier: " .. all)
    local n = 0
    for _, e in ipairs(cl.sounds) do if e.name == "bmx/trick_landed.wav" then n = n + 1 end end
    T.eq(n, 1, "and one cue")
end)
