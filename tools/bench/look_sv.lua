-- THE LOOK-OVER, server half (tools/bench/sp.sh look DIR [reel] [filter]). Sets up one
-- scene after another for a person to check afterwards from the pictures and the sound:
-- what no test can say, that a thing looks and sounds right in the game itself.
--   reel "addon"   this addon in sandbox, on a map with grass and concrete (gm_construct)
--   reel "city"    with the BMX gamemode and Petopia: the kiosks, a time trial, games
-- When each scene began goes to data/look/times.txt (to find it in a recording), and DONE.
LOOK = LOOK or {}
local L = LOOK
util.AddNetworkString("look_code")
file.CreateDir("look")
file.Write("look/times.txt", "")
file.Delete("look/errors.txt")
local o = player.GetHumans()[1]
L.ents = L.ents or {}

hook.Add("OnLuaError", "look_errors", function(err)
    file.Append("look/errors.txt", "server: " .. tostring(err) .. "\n")
end)

-- Lua on the player's client; picture `name` in `delay` seconds; a camera of our own.
local function cl(code) net.Start("look_code") net.WriteString(code) net.Send(o) end
local function shot(name, delay) cl(string.format("LOOK.Shot(%q, %f)", name, delay or 0)) end
local function vec(v) return string.format("Vector(%f,%f,%f)", v.x, v.y, v.z) end
local function from(a, b, fov) cl(string.format("LOOK.From(%s, %s, %d)", vec(a), vec(b), fov or 60)) end
local function follow(e, a, b, fov)
    cl(string.format("LOOK.From(%s, %s, %d, Entity(%d))", vec(a), vec(b), fov or 60, e:EntIndex()))
end
local function free() cl("LOOK.Free()") end

-- FLAT OPEN GROUND of a kind of surface (nil: any): a point with `radius` clear and level round it,
-- the nearest one to the player's start. nil if the map has none.
local start = o:GetPos()
local function flat(kinds, radius)
    local best, bestD
    for x = -6000, 6000, 250 do
        for y = -6000, 6000, 250 do
            local top = Vector(start.x + x, start.y + y, start.z + 600)
            local d = x * x + y * y
            if (not bestD or d < bestD) and util.IsInWorld(top) then
                local tr = util.TraceLine({ start = top, endpos = top - Vector(0, 0, 1500), mask = MASK_SOLID })
                if tr.Hit and not tr.StartSolid and tr.HitNormal.z > 0.99 and (not kinds or kinds[tr.MatType]) then
                    local ok = true
                    for a = 0, 330, 30 do
                        local r = Angle(0, a, 0):Forward() * radius
                        local c = tr.HitPos + Vector(0, 0, 30)
                        local out = util.TraceLine({ start = c, endpos = c + r, mask = MASK_SOLID })
                        local down = util.TraceLine({ start = c + r, endpos = c + r - Vector(0, 0, 40), mask = MASK_SOLID })
                        if out.Hit or not down.Hit or math.abs(down.HitPos.z - tr.HitPos.z) > 2
                            or kinds and not kinds[down.MatType] then ok = false break end
                    end
                    if ok then best, bestD = tr.HitPos, d end
                end
            end
        end
    end
    return best
end
local HARD = { [MAT_CONCRETE] = true, [MAT_TILE] = true, [MAT_DEFAULT] = true }
local SOFT = { [MAT_GRASS] = true, [MAT_DIRT] = true }
local hard = flat(HARD, 600) or flat(HARD, 350) or start
local soft = flat(SOFT, 600) or flat(SOFT, 350) or start

local function clearAll()
    hook.Remove("Think", "look_drive")
    if IsValid(o:GetVehicle()) then o:ExitVehicle() end
    if BMX.Worn and BMX.Worn.Of(o) then BMX.Worn.Unequip(o) end
    if not o:Alive() then o:Spawn() end
    o:SetHealth(100)
    o.BMXScripted = nil
    for _, e in ipairs(L.ents) do if IsValid(e) then e:Remove() end end
    L.ents = {}
    if BMX.Park and BMX.Park.Clear then BMX.Park.Clear() end
    cl([[LOOK.Free() RunConsoleCommand("-menu") RunConsoleCommand("bmx_language", "auto")
        RunConsoleCommand("bmx_effects", "1") if BMX.GuideShow then BMX.GuideShow(false) end]])
end
local function put(class, pos, yaw)
    local e = ents.Create(class)
    e:SetPos(pos) e:SetAngles(Angle(0, yaw or 0, 0)) e:Spawn() e:Activate()
    L.ents[#L.ents + 1] = e
    return e
end
local function stand(pos, at)
    o:SetPos(pos + Vector(0, 0, 4))
    o:SetEyeAngles((at - (pos + Vector(0, 0, 68))):Angle())
end

-- Ride `id` from `pos`; `plan(t, inp, bike)` sets the controls, t seconds after getting on.
local function ride(id, pos, yaw, plan)
    o:SetPos(pos + Vector(-60, 0, 6))
    o.BMXScripted = true
    local def, bike = BMX.Vehicles[id], nil
    if def.worn then
        BMX.Worn.Equip(o, id)
    else
        bike = put(BMX.ClassFor(id), pos + Vector(0, 0, 16), yaw)
        timer.Simple(0.4, function() if IsValid(bike) then o:EnterVehicle(bike:GetPod()) end end)
    end
    local t0 = CurTime() + 1
    hook.Add("Think", "look_drive", function()
        local inp
        if IsValid(bike) then inp = bike.input else local w = BMX.Worn.Of(o) inp = w and w.input end
        if not inp then return end
        inp.throttle, inp.leanTarget, inp.brakeRear, inp.brakeFront, inp.pitch = 0, 0, 0, 0, 0
        local t = CurTime() - t0
        if t > 0 then plan(t, inp, bike) end
    end)
    return bike
end
local function hop(bike, inp, held)
    if held then
        if not bike.lookHop then bike.hopCharge, bike.hopHeld, bike.lookHop = 0, true, true end
        inp.hop = true
    else
        if bike.lookHop then bike.hopRelease, bike.lookHop = true, nil end
        inp.hop = false
    end
end

-- Up to `speed` along its own nose, `after` seconds from now: a run-up without the room for one.
local function push(b, after, speed)
    timer.Simple(after, function()
        if IsValid(b) then b:GetPhysicsObject():SetVelocity(b:GetForward() * speed) end
    end)
end

local scenes = {}
local function scene(name, secs, fn) scenes[#scenes + 1] = { name = name, secs = secs, fn = fn } end

local function addonReel()
    for _, w in ipairs({ { "hard", hard }, { "grass", soft } }) do
        local kind, g = w[1], w[2]
        scene("skid-" .. kind, 8, function()
            local b = ride("stock", g + Vector(-450, 0, 0), 0, function(t, inp)
                if t < 1.6 then inp.throttle = 1 else inp.brakeRear, inp.leanTarget = 1, t < 2.4 and 0.3 or -0.3 end
            end)
            push(b, 2.5, 420)
            timer.Simple(2.4, function() if IsValid(b) then follow(b, Vector(-190, 150, 70), Vector(-30, 0, 0), 60) end end)
            for i = 0, 5 do shot("skid-" .. kind .. "-" .. i, 2.7 + i * 0.25) end
            shot("skid-" .. kind .. "-marks", 6)
        end)
        scene("drop-" .. kind, 6, function()
            local b = ride("stock", g, 0, function() end)
            timer.Simple(1.6, function()
                if not IsValid(b) then return end
                follow(b, Vector(-60, 210, 40), Vector(0, 0, 10), 60)
                b:GetPhysicsObject():SetPos(g + Vector(0, 0, 190))
                for i = 0, 9 do shot("drop-" .. kind .. "-" .. i, 0.55 + i * 0.08) end
            end)
        end)
    end
    scene("skid-effects-off", 7, function()
        cl([[RunConsoleCommand("bmx_effects", "0")]])
        local b = ride("stock", hard + Vector(-450, 0, 0), 0, function(t, inp)
            if t < 1.6 then inp.throttle = 1 else inp.brakeRear, inp.leanTarget = 1, 0.3 end
        end)
        push(b, 2.5, 420)
        timer.Simple(2.4, function() if IsValid(b) then follow(b, Vector(-190, 150, 70), Vector(-30, 0, 0), 60) end end)
        shot("skid-effects-off", 3.4)
    end)
    for _, id in ipairs({ "stock", "skateboard", "dirtbike", "scooter" }) do
        scene("crash-" .. id, 6, function()
            local b = ride(id, hard + Vector(-400, 0, 0), 0, function(t, inp)
                inp.throttle = 1
                if BMX.Vehicles[id].family == "board" then BMX.Board.InputOf(inp).fwd = 1 end
            end)
            timer.Simple(3.4, function()
                if not IsValid(b) then return end
                follow(b, Vector(-120, 160, 80), Vector(0, 0, 20), 75)
                b:GetPhysicsObject():SetVelocity(b:GetForward() * 380)
                timer.Simple(0.1, function() if IsValid(b) then b:Crash("look", 0.9) end end)
                for i = 0, 4 do shot("crash-" .. id .. "-" .. i, 0.15 + i * 0.2) end
            end)
        end)
    end
    scene("trail-ride", 12, function()
        local b = ride("trail", hard + Vector(-200, 0, 0), 0, function(t, inp, bike)
            inp.throttle, inp.leanTarget = 0.6, 0.3
            hop(bike, inp, t % 4 > 2 and t % 4 < 2.4)
        end)
        shot("trail-ride-1", 3) shot("trail-ride-hop", 4.1)
        timer.Simple(6, function() if IsValid(b) then follow(b, Vector(20, -130, 40), Vector(0, 0, 14), 50) end end)
        shot("trail-ride-side", 7)
    end)
    for _, id in ipairs({ "dh", "twinlink", "fourbar", "highpivot" }) do
        scene("wheelie-" .. id, 8, function()
            local b = ride(id, hard + Vector(-450, 0, 0), 0, function(t, inp)
                inp.throttle = t > 1.4 and 1 or 0
                if t > 2 then inp.pitch = 1 end
            end)
            push(b, 2.4, 150)
            timer.Simple(2.5, function() if IsValid(b) then follow(b, Vector(10, -190, 30), Vector(0, 0, 16), 60) end end)
            for i = 0, 3 do shot("wheelie-" .. id .. "-" .. i, 3.1 + i * 0.5) end
        end)
    end
    -- STARTS, LISTENED TO: the kick start, the pedalled moped, then riding and getting off.
    for _, id in ipairs({ "dirtbike", "moped", "emoto", "ebike", "skateboard", "scooter", "skates" }) do
        scene("sound-" .. id, 13, function()
            ride(id, hard + Vector(-250, 0, 0), 0, function(t, inp, bike)
                inp.throttle, inp.leanTarget = t > 1.5 and t < 7 and 0.7 or 0, 0.35
                if t > 8 then inp.brakeRear = 1 end
                if BMX.Vehicles[id].family == "board" then
                    local bi = BMX.Board.InputOf(inp)
                    bi.fwd, bi.side = t > 1.5 and t < 7 and 1 or 0, 0.3
                elseif not bike then
                    inp.fwd, inp.w = t > 1.5 and t < 7 and 1 or 0, t > 1.5 and t < 7
                    inp.turn, inp.eyeYaw = 1, math.rad(t * 25)
                end
            end)
            shot("sound-" .. id, 5)
            timer.Simple(10.5, function() if IsValid(o:GetVehicle()) then o:ExitVehicle() end end)
        end)
    end
    -- GRINDS: dropped onto the edge the way the headless cases do it (sv_test_cases.lua).
    for _, it in ipairs({ { "flatrail", 1 }, { "bench", 1 }, { "picnictable", 1 }, { "jerseybarrier", 1 }, { "ledge", 1 } }) do
        local shape = it[1]
        if BMX.Park.Shapes[shape] then
            scene("grind-" .. shape, 6, function()
                local at = hard + Vector(150, 0, 0)
                BMX.Park.Place(nil, shape, { 3 }, at, Angle(0, 0, 0))
                local line
                for _, l in ipairs(BMX.Park.WorldGrind(BMX.Park.Build(shape, { 3 }), at, 0)) do
                    if (shape == "flatrail" or l.a.y < at.y) and (not line or l.a.z > line.a.z) then line = l end
                end
                local b = ride("stock", hard + Vector(-300, 0, 0), 0, function() end)
                timer.Simple(1.8, function()
                    if not (IsValid(b) and line) then return end
                    local crank, ang = BMX.GrindCrankPoint(b:Cfg()), Angle(0, 0, 0)
                    local p = b:GetPhysicsObject()
                    p:SetAngles(ang)
                    p:SetPos(Vector(math.min(line.a.x, line.b.x) + 26, line.a.y - (shape == "flatrail" and 0 or 3), line.a.z + 5)
                        - (ang:Forward() * crank.x - ang:Right() * crank.y + ang:Up() * crank.z))
                    p:SetVelocity(Vector(200, 0, -30)) p:SetAngleVelocity(Vector(0, 0, 0))
                    b.st.grounded, b.st.groundedFor = false, 0
                    follow(b, Vector(10, -170, 50), Vector(0, 0, 5), 60)
                    for i = 0, 4 do shot("grind-" .. shape .. "-" .. i, 0.1 + i * 0.2) end
                end)
            end)
        end
    end
    scene("park-city-spot", 9, function()
        BMX.Park.LoadPreset(nil, "city_spot", hard, 0)
        stand(hard + Vector(-500, -300, 0), hard)
        from(hard + Vector(-420, -420, 260), hard, 70) shot("park-city-spot-high", 2)
        timer.Simple(3, function() from(hard + Vector(-260, -160, 60), hard, 70) shot("park-city-spot-near", 0.6) end)
        timer.Simple(4.5, function() from(hard + Vector(-900, -900, 200), hard, 40) shot("park-city-spot-far", 0.6) end)
        -- the same view twice, a hair apart: detail that fights for the same depth differs
        timer.Simple(6, function()
            from(hard + Vector(-300, -300, 150), hard, 60) shot("park-flicker-1", 0.5)
            timer.Simple(0.8, function() from(hard + Vector(-300.5, -300, 150), hard, 60) shot("park-flicker-2", 0.3) end)
        end)
    end)
    for _, id in ipairs(BMX.Park.PresetOrder) do
        scene("park-" .. id, 5, function()
            BMX.Park.LoadPreset(nil, id, hard, 0)
            from(hard + Vector(-650, -650, 420), hard, 75) shot("park-preset-" .. id, 2.5)
        end)
    end
    scene("trick-display", 10, function()
        stand(hard, hard + Vector(300, 0, 60))
        cl([[local T = BMX.TrickHUD
            local function add(n, names) T.Landed({ { name = names[#names], count = 1, points = 250 * n } })
                T.Combo({ state = 0, n = n, base = 900 * n, bonus = 450 * n, names = names, at = CurTime() }) end
            local all = { "360", "Backflip", "Wheelie", "Double Peg Grind", "Tailwhip", "Barspin", "Air 180" }
            for i = 1, 7 do timer.Simple(i * 0.6, function() local t = {} for j = 1, i do t[j] = all[j] end add(i, t) end) end
            timer.Simple(5.4, function() T.Combo({ state = 1, n = 7, base = 6300, bonus = 3150, names = all, at = CurTime() }) end)]])
        shot("trick-display-1", 1.5) shot("trick-display-3", 2.8) shot("trick-display-7", 4.8) shot("trick-display-banked", 6)
    end)
    scene("trick-display-chinese", 6, function()
        cl([[RunConsoleCommand("bmx_language", "zh-cn") timer.Simple(0.5, function() local T = BMX.TrickHUD
            T.Landed({ { name = "Backflip", count = 1, points = 500 } })
            T.Combo({ state = 0, n = 3, base = 2700, bonus = 900, names = { "360", "Wheelie", "Backflip" }, at = CurTime() }) end)]])
        shot("trick-display-chinese", 1.5)
    end)
    for _, id in ipairs({ "stock", "skateboard", "skates", "dirtbike", "unicycle" }) do
        scene("guide-" .. id, 4, function() cl(string.format("BMX.GuideShow(true, %q)", id)) shot("guide-" .. id, 1.5) end)
    end
    scene("guide-chinese", 4, function()
        cl([[RunConsoleCommand("bmx_language", "zh-cn") timer.Simple(0.5, function() BMX.GuideShow(true, "stock") end)]])
        shot("guide-chinese", 2)
    end)
    local CLOSE = [[for _, p in ipairs(vgui.GetWorldPanel():GetChildren()) do if p.GetTitle then p:Remove() end end]]
    scene("menu", 5, function() cl("BMX.Menu.Open()") shot("menu", 2.5) timer.Simple(4, function() cl(CLOSE) end) end)
    scene("menu-chinese", 6, function()
        cl([[RunConsoleCommand("bmx_language", "zh-cn") timer.Simple(0.5, function() BMX.Menu.Open() end)]])
        shot("menu-chinese", 3) timer.Simple(5, function() cl(CLOSE) end)
    end)
    scene("park-tool-panel", 8, function()
        o:Give("gmod_tool") o:SelectWeapon("gmod_tool")
        cl([[RunConsoleCommand("gmod_tool", "bmx_park") timer.Simple(1, function() RunConsoleCommand("+menu") end)]])
        shot("park-tool-panel", 4) stand(hard, hard + Vector(300, 0, 0))
        timer.Simple(5, function() cl([[RunConsoleCommand("-menu")]]) shot("park-tool-ghost", 1.5) end)
    end)
    scene("lock-in-hand", 7, function()
        o:Give("weapon_bmx_lock") o:Give("weapon_bmx_board") o:Give("weapon_bmx_skates")
        o:SelectWeapon("weapon_bmx_lock") stand(hard, hard + Vector(300, 0, 20))
        shot("lock-first-person", 2)
        timer.Simple(3, function() from(o:GetPos() + Vector(75, 35, 55), o:GetPos() + Vector(0, 0, 42), 50) shot("lock-third-person", 0.7) end)
        timer.Simple(4.5, function() free() cl([[RunConsoleCommand("slot6")]]) shot("weapon-selector", 0.9) end)
    end)
    for i, ids in ipairs({ { "stock", "road", "city", "tandem" }, { "trail", "dh", "dirtbike", "emoto" }, { "moped", "ebike", "penny", "fixie" } }) do
        scene("locked-" .. i, 6, function()
            for k, id in ipairs(ids) do
                local b = put(BMX.ClassFor(id), hard + Vector(0, (k - 2.5) * 90, 16), 0)
                timer.Simple(1.5, function() if IsValid(b) then BMX.Lock.Lock(b, o) end end)
                timer.Simple(1 + k, function()
                    if IsValid(b) then follow(b, Vector(-45, -70, 30), Vector(-16, 0, 8), 45) shot("locked-" .. id, 0.6) end
                end)
            end
        end)
    end
    for i, ids in ipairs({ { "trail", "dh", "stock", "road" }, { "dirtbike", "moped", "ebike", "emoto" } }) do
        scene("lettering-" .. i, 7, function()
            stand(hard + Vector(-250, 0, 0), hard)
            for k, id in ipairs(ids) do
                local b = put(BMX.ClassFor(id), hard + Vector(0, (k - 2.5) * 90, 16), 0)
                timer.Simple(1 + k, function()
                    if IsValid(b) then follow(b, Vector(12, -62, 26), Vector(6, 0, 16), 40) shot("lettering-" .. id, 0.7) end
                end)
            end
        end)
    end
    scene("lettering-after-reload", 18, function()
        local b = put(BMX.ClassFor("trail"), hard + Vector(0, 0, 16), 0)
        timer.Simple(2, function() cl([[RunConsoleCommand("mat_reloadallmaterials")]]) end)
        timer.Simple(5, function()
            if IsValid(b) then follow(b, Vector(12, -62, 26), Vector(6, 0, 16), 40) shot("lettering-after-reload", 11) end
        end)
    end)
    scene("kiosk", 9, function()
        local k = put("bmx_rental", hard + Vector(0, 0, 50), 180)
        k:SetPos(hard + Vector(0, 0, -k:OBBMins().z))
        stand(hard + Vector(-90, 0, 0), hard + Vector(0, 0, 50))
        from(hard + Vector(-150, 0, 60), hard + Vector(0, 0, 45), 55) shot("kiosk-front", 2)
        timer.Simple(3, function() from(hard + Vector(-90, 110, 70), hard + Vector(0, 0, 45), 55) shot("kiosk-side", 0.5) end)
        timer.Simple(4, function() from(hard + Vector(110, 80, 90), hard + Vector(0, 0, 45), 55) shot("kiosk-back", 0.5) end)
        timer.Simple(5, function() from(hard + Vector(-700, 200, 80), hard + Vector(0, 0, 45), 30) shot("kiosk-far", 0.5) end)
        timer.Simple(6, function() free() k:Use(o, o, USE_ON, 1) shot("kiosk-window", 1.5) end)
        timer.Simple(8.5, function() cl(CLOSE) end)
    end)
end

local function cityReel()
    local G, T = BMX.Games, BMX.Trial
    -- any level floor will do for these: the city's is no kind of concrete the engine knows
    local open = flat(nil, 450) or flat(nil, 300) or start
    scene("city-idle", 40, function()
        -- (tools/ride turns the city off for its recordings, and the client remembers it)
        cl([[for _, n in ipairs({ "draw", "trains", "signs", "plants", "mood", "leaves", "ambience" }) do
            RunConsoleCommand("bmx_city_" .. n, "1") end]])
        stand(start, start + Vector(500, 0, 60)) shot("city-idle", 3)
        for i = 1, 5 do
            timer.Simple(3 + i * 2, function() o:SetEyeAngles(Angle(-8, i * 60, 0)) shot("city-round-" .. i, 0.6) end)
        end
    end)
    scene("city-kiosks", 8, function()
        local ks = ents.FindByClass("bmx_rental")
        local k = ks[math.ceil(#ks / 2)]
        if not IsValid(k) then return end
        local c = k:GetPos()
        stand(c + k:GetForward() * 200, c)
        from(c + k:GetForward() * 220 + Vector(0, 0, 20), c, 60) shot("city-kiosks-front", 2)
        timer.Simple(3, function() from(c + k:GetForward() * 110 + Vector(0, 0, 15), c, 60) shot("city-kiosk-close", 0.6) end)
        timer.Simple(4.5, function() from(c + k:GetForward() * 120 + k:GetRight() * 170 + Vector(0, 0, 25), c, 60) shot("city-kiosks-side", 0.6) end)
    end)
    -- A course of four gates across the open floor in front of the start.
    local function course()
        local g = open
        local gates = {}
        for i = 0, 3 do gates[#gates + 1] = { x = g.x - 240 + i * 200, y = g.y, z = g.z, yaw = 0, half = 70 } end
        local ok, why = T.Put({ name = "look", loop = false, gates = gates })
        if not ok then file.Append("look/errors.txt", "course: " .. tostring(why) .. "\n") end
        return g
    end
    scene("trial", 26, function()
        RunConsoleCommand("bmx_trials", "1")
        local g = course()
        T.current = "look"
        local b = ride("stock", g + Vector(-430, 0, 0), 0, function(t, inp) if t > 6 then inp.throttle = 1 end end)
        timer.Simple(1.5, function() G.CmdStart(o, "trial") end)
        timer.Simple(3, function() G.CmdStart(o, "trial") end)
        shot("trial-lobby", 2.5)
        for i = 0, 7 do shot("trial-run-" .. i, 5 + i * 1.2) end
        timer.Simple(16, function() from(g + Vector(-420, -420, 260), g, 70) shot("trial-gates", 0.6) end)
        shot("trial-after", 19)
        timer.Simple(24, function() G.Leave(o) T.Remove("look") end)
        return b
    end)
    scene("trial-sign", 8, function()
        local g = open
        local s = put("bmx_leaderboard", g + Vector(0, 0, 60), 0)
        s:SetAngles(Angle(90, 180, 0))
        from(g + Vector(-150, 0, 60), g + Vector(0, 0, 60), 60) shot("leaderboard", 3)
    end)
    scene("skate-bot", 60, function()
        local g = open
        ride("skateboard", g, 0, function(t, inp)
            local go = t % 10 < 3 and 1 or 0
            inp.throttle, BMX.Board.InputOf(inp).fwd = go * 0.7, go
        end)
        timer.Simple(2, function() G.CmdStart(o, "skate", true) end)
        timer.Simple(5, function() G.CmdStart(o, "skate") end)
        for i = 0, 9 do shot("skate-bot-" .. i, 4 + i * 5.5) end
        timer.Simple(58, function() G.Leave(o) end)
    end)
    scene("mode-chinese", 8, function()
        cl([[RunConsoleCommand("bmx_language", "zh-cn")]])
        timer.Simple(1, function() G.CmdList(o) cl([[RunConsoleCommand("bmx_scores")]]) end)
        shot("mode-chinese", 3)
    end)
end

if (LOOK_REEL or "addon") == "city" then cityReel() else addonReel() end

file.Append("look/times.txt", string.format("hard ground %s  soft ground %s\n", tostring(hard), tostring(soft)))
local i = 0
local function nextScene()
    clearAll()
    i = i + 1
    local s = scenes[i]
    if not s then file.Append("look/times.txt", "DONE\n") return end
    if LOOK_FILTER then                 -- parts of scene names, with commas between
        local wanted = false
        for _, part in ipairs(string.Explode(",", LOOK_FILTER)) do
            if s.name:find(part, 1, true) then wanted = true end
        end
        if not wanted then return nextScene() end
    end
    timer.Simple(1, function()
        file.Append("look/times.txt", string.format("%.2f %s\n", SysTime(), s.name))
        local ok, err = pcall(s.fn)
        if not ok then file.Append("look/errors.txt", s.name .. ": " .. tostring(err) .. "\n") end
        timer.Simple(s.secs, nextScene)
    end)
end
L.Start = nextScene
if not LOOK_HOLD then nextScene() end
