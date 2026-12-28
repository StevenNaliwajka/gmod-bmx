--[[--------------------------------------------------------------------------
    What a CLIENT frame costs, held to a budget.

    test_perf.lua budgets the server's traces; this budgets the client's frame:
    the engine work a rider near the view costs every frame on every player's
    machine, counted, not timed (a count is the same on any box, every run).

    The dearest thing a client does for this addon is have the engine pose a
    rider's whole skeleton (InvalidateBoneCache + SetupBones): the IK reads bones
    after every joint it turns. 1.3.4 posed 58 times a frame for each
    BMX rider in view, 49 for a scooter's, 42 for a board's, about half of them on
    a skeleton nothing had touched (tools/bench/client_frame.lua). The budgets carry
    headroom: they catch a doubling, not noise. tools/bench/client_frame.lua is
    where to look when one fails: it times and counts every hook.

    The first sight of a vehicle kind builds its model, a few ms a frame: the
    longest stretch the build runs without looking at its clock, and the largest
    mesh it hands the engine in one call, are budgeted here too (--build in the
    bench times it).
----------------------------------------------------------------------------]]

local F = require("lib.fixture")
local SR = require("lib.skeleton_real")
local VA = require("lib.vecang")
local MF = require("lib.meshfake")
local UD = require("lib.udcount")

local function seatPod(cl, ent, seat)
    local pod = cl.makeEntity("prop_vehicle_prisoner_pod")
    pod:SetParent(ent)
    pod:SetPos(ent:LocalToWorld(seat.offset))
    pod:SetAngles(ent:LocalToWorldAngles(seat.angles))
    return pod
end

-- Engine calls a client frame makes, counted on the client realm: every explicit
-- SetupBones (the engine posing a skeleton), every bone looked up by name, and
-- every Vector the addon's own Lua makes (constructed, or out of an operator in a
-- file under lua/: the shim's stand-ins for the engine make their own, uncounted).
local function counter(cl)
    local E, P = cl.env, cl.ENGINE.player
    local n = { setup = 0, lookup = 0, vec = 0 }
    local setup, lookup = P.SetupBones, P.LookupBone
    n.by = {}
    P.SetupBones = function(...)
        n.setup = n.setup + 1
        if os.getenv("BMX_SB_BY") then
            local k = {}
            for lv = 3, 6 do local i = debug.getinfo(lv, "Sl") if i and i.source:find("cl_rider") then k[#k + 1] = i.currentline end end
            local key = table.concat(k, "<")
            n.by[key] = (n.by[key] or 0) + 1
        end
        return setup(...)
    end
    P.LookupBone = function(...) n.lookup = n.lookup + 1 return lookup(...) end
    local V0 = E.Vector
    E.Vector = function(...) n.vec = n.vec + 1 return V0(...) end
    local getinfo = debug.getinfo
    local VMT, saved = VA.VMT, {}
    for _, k in ipairs({ "__add", "__sub", "__mul", "__div", "__unm", "Cross", "GetNormalized" }) do
        local f = VMT[k]
        saved[k] = f
        VMT[k] = function(...)
            if getinfo(2, "S").source:sub(1, 5) == "@lua/" then n.vec = n.vec + 1 end
            return f(...)
        end
    end
    -- EVERY VECTOR, ANGLE AND MATRIX, however it was made (n.made): the operators and
    -- constructors above, and whatever a call into the engine hands back (GetPos,
    -- LocalToWorld, a matrix's GetTranslation), each counted once, at the addon's own line.
    local made = UD.count(cl)
    function n.stop()
        made.stop()
        n.made, n.sites = made.n, made.sites
        P.SetupBones, P.LookupBone, E.Vector = setup, lookup, V0
        for k, f in pairs(saved) do VMT[k] = f end
    end
    return n
end

-- `id` ridden by kleiner near the view at `speed`, at 60 frames a second: what one
-- frame costs, averaged over `frames` after half a settling second. Worn skates have no
-- entity: the skater is drawn in PrePlayerDraw / PostPlayerDraw.
-- How far the fists and feet are from what the vehicle drew for them (as the camera
-- sweep judges it): a cheaper pose that lands worse is no saving.
local function limbMiss(B, ply, ik)
    if not ik then return nil end
    local function seg(P, A, Bv)
        local g = Bv - A
        local t = math.max(0, math.min(1, (P - A):Dot(g) / math.max(g:Dot(g), 1e-6)))
        return (A + g * t - P):Length()
    end
    local function bpos(name)
        local b = ply:LookupBone(name)
        local m = b and ply:GetBoneMatrix(b)
        return m and m:GetTranslation()
    end
    local miss = 0
    for _, side in ipairs({ "r", "l" }) do
        local k = side .. "Hand"
        local fc = B.RiderFistCentre and B.RiderFistCentre(ply, side:upper())
        if fc and ik[k] then
            local A2, B2 = ik[k .. "A"], ik[k .. "B"]
            miss = math.max(miss, (A2 and B2) and seg(fc, A2, B2) or (fc - ik[k]):Length())
        end
    end
    for k, bones in pairs({ rFoot = { "ValveBiped.Bip01_R_Foot", "ValveBiped.Bip01_R_Toe0" },
                            lFoot = { "ValveBiped.Bip01_L_Foot", "ValveBiped.Bip01_L_Toe0" } }) do
        local a, t = bpos(bones[1]), bpos(bones[2])
        if a and t and ik[k] then miss = math.max(miss, seg(ik[k], a, t)) end
    end
    return miss
end

-- `model`: the built model is drawn, as a client sees it a moment after the first sight; else
-- the shapes that stand in for it while it builds.
local function rideCost(id, speed, frames, warm, prev, files, model, prepare)
    local sv, world = F.server()
    local cl = F.client(world)
    if model then MF.enable(cl) end
    for k, v in pairs(files or {}) do cl.files[k] = v end
    local E, B = cl.env, cl.env.BMX
    if prepare then prepare(E) end
    world.dt = 1 / 60
    if prev then
        -- ridden first, in this client, and got off: on foot for a second
        local p = cl:player("Rider")
        p._skel = SR.load("kleiner_seated")
        cl.localPlayer = sv:player("Looker")
        local e = cl:clientEntity(B.ClassFor(prev))
        local C0 = e:Cfg()
        e:SetPos(E.Vector(0, 0, C0.Wheel.radius)); e:SetGrounded(true)
        if e.SetPedalling then e:SetPedalling(true) end
        e:SetSpeedUPS(speed); e._vel = e:GetForward() * speed
        local pod = seatPod(cl, e, B.SeatFor(e:Bike(), C0, "rider"))
        e:SetPod(pod); e:SetDriver(p); p._vehicle = pod
        cl.eyePos = p:GetPos() + E.Vector(-110, 0, 60)
        for _ = 1, 30 do
            world.time = world.time + world.dt
            e:Draw(); E.hook.Run("PrePlayerDraw", p); E.hook.Run("PostPlayerDraw", p)
        end
        e:SetDriver(nil); p._vehicle = nil
        for _ = 1, 60 do
            world.time = world.time + world.dt
            E.hook.Run("PrePlayerDraw", p); E.hook.Run("PostPlayerDraw", p)
        end
        e:Remove()
    end
    local def = B.Vehicles[id] or B.Bikes[id]
    local standing = def.family == "board" or def.family == "scooter" or def.worn
    local ply = cl:player("Rider")
    ply._skel = SR.load(standing and "kleiner_standing" or "kleiner_seated")
    cl.localPlayer = sv:player("Looker")
    local ent
    if def.worn then
        ply._pos = E.Vector(0, 0, 0)
        ply._vel = E.Vector(speed, 0, 0)
        ply:SetNWString("BMXWorn", id)
        ply:SetNWFloat("BMXSkatePhase", -1)
    else
        ent = cl:clientEntity(B.ClassFor(id))
        local C = ent:Cfg()
        ent:SetPos(E.Vector(0, 0, C.Wheel.radius))
        ent:SetGrounded(true)
        if ent.SetPedalling then ent:SetPedalling(true) end
        if ent.SetPushPhase then ent:SetPushPhase(-1) end
        ent:SetSpeedUPS(speed)
        ent._vel = ent:GetForward() * speed
        local pod = seatPod(cl, ent, B.SeatFor(ent:Bike(), C, "rider"))
        ent:SetPod(pod)
        ent:SetDriver(ply)
        ply._vehicle = pod
    end
    cl.eyePos = ply:GetPos() + E.Vector(-110, 0, 60)
    local function frame()
        world.time = world.time + world.dt
        if ent then ent:Draw() end
        E.hook.Run("PrePlayerDraw", ply)
        E.hook.Run("PostPlayerDraw", ply)
    end
    if model then
        for _ = 1, 8000 do
            cl.groups = {}
            frame()
            if #cl.groups > 0 then break end
        end
        T.ok(#cl.groups > 0, id .. ": its model is built and drawn")
    end
    for _ = 1, warm or 30 do frame() end
    local n = counter(cl)
    local worst, last = 0, 0
    for _ = 1, frames do
        frame()
        worst = math.max(worst, n.setup - last)
        if os.getenv("BMX_SB_BY") then io.write(" [", n.setup - last, "]") end
        last = n.setup
    end
    n.stop()
    if os.getenv("BMX_SB_BY") then
        local rows = {}
        for k, v in pairs(n.by) do rows[#rows + 1] = { k, v } end
        table.sort(rows, function(a, b) return a[2] > b[2] end)
        for i = 1, math.min(8, #rows) do print("      " .. id .. " " .. rows[i][1] .. " x" .. rows[i][2]) end
    end
    T.eq(#cl.errors, 0, id .. ": no errors: " .. table.concat(cl.errors, " | "))
    -- (the data folder as this session leaves it: a getting-off that wrote the warm pose)
    local out = { setup = n.setup / frames, lookup = n.lookup / frames, vec = n.vec / frames, worst = worst,
                  made = n.made / frames, sites = n.sites, frames = frames,
                  files = cl.files, cl = cl, world = world, ply = ply, ent = ent }
    out.miss = ent and limbMiss(B, ply, ent.ikTargets)
    if os.getenv("BMX_TRACE") then
        print(string.format("    %s: %.1f SetupBones, %.1f LookupBone, %.0f Vectors a frame",
            id, out.setup, out.lookup, out.vec))
    end
    return out
end

T.test("client perf: a BMX rider near the view poses the skeleton a dozen times a frame, not sixty", function()
    local c = rideCost("stock", 150, 20)
    -- 1.3.4: 58 a frame; now about 11 (the legs follow the cranks: each joint turned is seen)
    T.between(c.setup, 1, 24, "SetupBones a frame, a BMX rider pedalling")
    T.between(c.lookup, 0, 4, "bones looked up by name a frame (1.3.4: 82)")
    -- the IK and the simple bike's drawing together: about 1,100
    T.between(c.vec, 0, 2200, "Vectors made a frame, the rider and the bike drawn")
end)

T.test("client perf: the first frames on a vehicle pose the rider at most a few ordinary frames' worth each", function()
    for _, id in ipairs({ "stock", "mini", "penny", "unicycle" }) do
        local c = rideCost(id, 150, 4, 0)
        if os.getenv("BMX_TRACE") then
            print(string.format("    mount %s: worst %d SetupBones in a frame of the first 4, %.1f a frame", id, c.worst, c.setup))
        end
        -- 2026-11-11: 61 (stock), 58 (mini), 72 (penny), 42 (unicycle) in the first frame,
        -- the hand calibration included, against ~11 an ordinary frame: every joint starts
        -- from the animation's pose. On a real client that frame was 11-15 ms of Lua, and
        -- each first spawn of the mini, penny and unicycle went just over 16.7 ms (the first
        -- whole GPU gate run). A cap on poses a frame cut it to 31-43 but starved a rider
        -- posed twice at one time (the preview tool, a re-pose before the bike is drawn):
        -- not shipped. This holds today's level until a warm start does better.
        T.between(c.worst, 1, 80, id .. ": SetupBones in the worst of the first frames on it")
    end
end)

if os.getenv("BMX_PAIRS") then
    T.test("client perf: (diagnostic) the first frame after each previous vehicle", function()
        for pair in os.getenv("BMX_PAIRS"):gmatch("[^,]+") do
            local prev, id = pair:match("([^:]+):([^:]+)")
            local c = rideCost(id, 150, 4, 0, prev)
            print(string.format("    %s after %s: worst %d", id, prev, c.worst))
        end
    end)
end

T.test("client perf: back on a bike after another, the rider starts from the pose they had (a warm start)", function()
    -- The spawn benchmark's first-ride frames (mini, road, city; 17-20 ms on a real client,
    -- the GPU gate run 11, 2026-11-12) came after another bike had been ridden. The solve
    -- starts where the model's last one settled, not from the animation's pose.
    for _, id in ipairs({ "mini", "road", "city", "penny" }) do
        local cold = rideCost(id, 150, 4, 0)
        local warm = rideCost(id, 150, 4, 0, "stock")
        if os.getenv("BMX_TRACE") then
            print(string.format("    mount %s: worst %d cold, %d after the stock bike; limbs off %.2f cold, %.2f warm",
                id, cold.worst, warm.worst, cold.miss or -1, warm.miss or -1))
        end
        T.ok(cold.miss and warm.miss, id .. ": the limbs were measured")
        T.between(warm.miss or 99, 0, math.max((cold.miss or 0) + 0.5, 1.5), id .. ": the fists and feet land as well after another ride (u)")
        T.between(warm.worst, 1, math.max(cold.worst * 0.75, 12), id .. ": SetupBones in the worst first frame, after another ride")
    end
end)

T.test("client perf: the first ride of a session starts warm from the pose kept from the last one, per vehicle", function()
    -- Cold, the session's first ride was its slowest frame on a real client (29-31 ms, GPU
    -- gate runs 16-17), and a motorbike seeded from a pedal bike's pose still took 21.5 ms.
    -- Ride, get off (the pose is written to data/bmx/ik_warm.json), then a NEW session with
    -- that data folder: its first ride starts from the same vehicle's kept pose.
    for _, id in ipairs({ "stock", "dirtbike", "emoto" }) do
        local cold = rideCost(id, 150, 4, 0)
        -- a session that rode it and got off
        local r = rideCost(id, 150, 4, 30)
        local E = r.cl.env
        r.ent:SetDriver(nil); r.ply._vehicle = nil
        for _ = 1, 60 do
            r.world.time = r.world.time + r.world.dt
            E.hook.Run("PrePlayerDraw", r.ply); E.hook.Run("PostPlayerDraw", r.ply)
        end
        r.world.time = r.world.time + 3
        r.cl:runTimers()
        local saved = r.files["bmx/ik_warm.json"]
        T.ok(saved and #saved > 20, id .. ": the pose was kept in data/bmx/ik_warm.json")
        local warm = rideCost(id, 150, 4, 0, nil, { ["bmx/ik_warm.json"] = saved })
        if os.getenv("BMX_TRACE") then
            print(string.format("    %s, a session's first ride: worst %d cold, %d from the kept pose; limbs off %.2f / %.2f",
                id, cold.worst, warm.worst, cold.miss or -1, warm.miss or -1))
        end
        T.between(warm.worst, 1, math.max(cold.worst * 0.6, 12), id .. ": SetupBones in the worst first frame, from the kept pose")
        T.between(warm.miss or 99, 0, math.max((cold.miss or 0) + 0.5, 1.5), id .. ": the fists and feet land as well (u)")
    end
end)

T.test("client perf: the cruiser's bars are within the rider's reach (its first frame costs what other bikes' do)", function()
    -- The whole BMX scaled x 43/39 put the cruiser's grips past the rider's reach: the torso
    -- searched for them every frame and its first ride took 18.2 ms on a real client (GPU
    -- gate run 18, 2026-11-12; 34 skeleton poses offline against the mini's 22). barBack
    -- sweeps its bar ends 1 inch back toward the rider.
    local c = rideCost("cruiser", 150, 4, 0, "cruiser")
    local m = rideCost("mini", 150, 4, 0, "mini")
    if os.getenv("BMX_TRACE") then print(string.format("    cruiser %d, mini %d; limbs off %.2f", c.worst, m.worst, c.miss or -1)) end
    -- (1 inch, not more: further back, its X-up crossed the arms deeper than any bike's)
    T.between(c.worst, 1, m.worst + 7, "cruiser: SetupBones in its worst first frame, against the mini's (34 before)")
    T.between(c.miss or 99, 0, 1, "cruiser: the fists and feet on their marks (u)")
end)

T.test("client perf: a kept-pose file that is damaged or foreign is ignored, not trusted", function()
    for _, junk in ipairs({ "not json", "[]", '{"x":{"last":{"a":[1,2]},"by":5}}', '{"models/player/kleiner.mdl":{"last":{"1":["a","b","c"]}}}' }) do
        local c = rideCost("stock", 150, 4, 0, nil, { ["bmx/ik_warm.json"] = junk })
        T.ok(c.worst >= 1, "rode with a damaged file: " .. junk)
    end
end)

T.test("client perf: back on the SAME vehicle after a pause, the rider is posed from a clean skeleton, not the pose before", function()
    -- The warm start is for a different vehicle. Seeded on the same one after a pause,
    -- a parked dirt bike's foot-down came 14 u off its mark in every pass of the camera
    -- sweep (the GPU gate, run 14, 2026-11-12).
    for _, id in ipairs({ "dirtbike", "stock", "city" }) do
        local sv, world = F.server()
        local cl = F.client(world)
        local E, B = cl.env, cl.env.BMX
        world.dt = 1 / 60
        local ply = cl:player("Rider")
        ply._skel = SR.load("kleiner_seated")
        cl.localPlayer = sv:player("Looker")
        local ent = cl:clientEntity(B.ClassFor(id))
        local C = ent:Cfg()
        ent:SetPos(E.Vector(0, 0, C.Wheel.radius)); ent:SetGrounded(true)
        if ent.SetPedalling then ent:SetPedalling(true) end
        ent:SetSpeedUPS(250); ent._vel = ent:GetForward() * 250
        local pod = seatPod(cl, ent, B.SeatFor(ent:Bike(), C, "rider"))
        ent:SetPod(pod); ent:SetDriver(ply); ply._vehicle = pod
        cl.eyePos = ply:GetPos() + E.Vector(-110, 0, 60)
        local function frame()
            world.time = world.time + world.dt
            ent:Draw(); E.hook.Run("PrePlayerDraw", ply); E.hook.Run("PostPlayerDraw", ply)
        end
        for _ = 1, 40 do frame() end
        -- a second not drawn, and parked when next seen
        world.time = world.time + 1
        if ent.SetPedalling then ent:SetPedalling(false) end
        ent:SetSpeedUPS(0); ent._vel = E.Vector(0, 0, 0)
        frame()
        local first = limbMiss(B, ply, ent.ikTargets)
        for _ = 1, 3 do frame() end
        local settled = limbMiss(B, ply, ent.ikTargets)
        if os.getenv("BMX_TRACE") then
            print(string.format("    %s parked after a pause: limbs off %.2f the first frame, %.2f settled", id, first or -1, settled or -1))
        end
        T.eq(#cl.errors, 0, id .. ": no errors")
        T.between(first or 99, 0, 7, id .. ": the first frame back, every fist and foot within 7 u (the sweep's bad frame)")
    end
end)

T.test("client perf: a scooter kicking at 30 fps keeps the kicking foot on this frame's mark", function()
    -- The rider is posed before the vehicle is drawn, from the targets carried on from the
    -- last drawing. At 30 fps the kick sweeps far in a frame: the kicking foot was 7-14 u off
    -- mid-stroke in 7 of 9 GPU gate runs (the 30 fps sweep, scooter pedal@180). On a slow
    -- frame through a kick the vehicle is drawn first now.
    local function worstKick(dt)
        local sv, world = F.server()
        local cl = F.client(world)
        local E, B = cl.env, cl.env.BMX
        world.dt = dt
        local ply = cl:player("Rider")
        ply._skel = SR.load("kleiner_standing")
        cl.localPlayer = sv:player("Looker")
        local ent = cl:clientEntity(B.ClassFor("scooter"))
        local C = ent:Cfg()
        ent:SetPos(E.Vector(0, 0, C.Wheel.radius)); ent:SetGrounded(true)
        ent:SetSpeedUPS(60); ent._vel = ent:GetForward() * 60
        local pod = seatPod(cl, ent, B.SeatFor(ent:Bike(), C, "rider"))
        ent:SetPod(pod); ent:SetDriver(ply); ply._vehicle = pod
        cl.eyePos = ply:GetPos() + E.Vector(-110, 0, 60)
        local worst, phase, seen = 0, -1, 0
        for i = 1, 90 do
            world.time = world.time + dt
            -- kicking from frame 20, one stroke a second
            if i >= 20 then phase = ((i - 20) * dt) % 1 end
            if ent.SetPushPhase then ent:SetPushPhase(phase) end
            E.hook.Run("PrePlayerDraw", ply); E.hook.Run("PostPlayerDraw", ply)
            ent:Draw()
            if i > 24 and ent.ikTargets and ent.ikTargets.kicking then
                seen = seen + 1
                local b = ply:LookupBone("ValveBiped.Bip01_R_Foot")
                local t = ply:LookupBone("ValveBiped.Bip01_R_Toe0")
                local A, Tt = b and ply:GetBoneMatrix(b), t and ply:GetBoneMatrix(t)
                if A and Tt then
                    local P, a, c = ent.ikTargets.rFoot, A:GetTranslation(), Tt:GetTranslation()
                    local g = c - a
                    local u = math.max(0, math.min(1, (P - a):Dot(g) / math.max(g:Dot(g), 1e-6)))
                    worst = math.max(worst, (a + g * u - P):Length())
                end
            end
        end
        T.eq(#cl.errors, 0, "no errors: " .. table.concat(cl.errors, " | "))
        T.ok(seen > 10, "kicking frames measured: " .. seen)
        return worst
    end
    local w30, w60 = worstKick(1 / 30), worstKick(1 / 60)
    if os.getenv("BMX_TRACE") then print(string.format("    kicking foot off its mark: worst %.2f u at 30 fps, %.2f at 60", w30, w60)) end
    T.between(w30, 0, 2, "the kicking foot at 30 fps on its mark (4.4 u off, posed from the last frame's targets) (u)")
end)

T.test("client perf: at 30 fps your own rider's hands are on this frame's grips through a hard turn", function()
    -- Posed before the bike is drawn, from last frame's targets: at a real 30 fps the hands
    -- were 7-9 u off on five bikes (the first truly held low-fps sweep, GPU gate run 27).
    local function worstHand(dt)
        local sv, world = F.server()
        local cl = F.client(world)
        local E, B = cl.env, cl.env.BMX
        world.dt = dt
        local ply = cl:player("Rider")
        ply._skel = SR.load("kleiner_seated")
        cl.localPlayer = ply
        local ent = cl:clientEntity(B.ClassFor("stock"))
        local C = ent:Cfg()
        ent:SetPos(E.Vector(0, 0, C.Wheel.radius)); ent:SetGrounded(true)
        if ent.SetPedalling then ent:SetPedalling(true) end
        ent:SetSpeedUPS(200); ent._vel = ent:GetForward() * 200
        local pod = seatPod(cl, ent, B.SeatFor(ent:Bike(), C, "rider"))
        ent:SetPod(pod); ent:SetDriver(ply); ply._vehicle = pod
        cl.eyePos = ply:GetPos() + E.Vector(-110, 0, 60)
        local worst, n = 0, 0
        for i = 1, 90 do
            world.time = world.time + dt
            world.frame = (world.frame or 0) + 1
            -- the bars swing hard, side to side, twice a second
            if ent.SetSteer then ent:SetSteer(0.5 * math.sin(world.time * 4 * math.pi)) end
            E.hook.Run("PrePlayerDraw", ply); E.hook.Run("PostPlayerDraw", ply)
            ent:Draw()
            if i > 30 then
                local m = limbMiss(B, ply, ent.ikTargets)
                if m then n = n + 1 worst = math.max(worst, m) end
            end
        end
        T.eq(#cl.errors, 0, "no errors: " .. table.concat(cl.errors, " | "))
        T.ok(n > 30, "frames measured: " .. n)
        return worst
    end
    local w30 = worstHand(1 / 30)
    if os.getenv("BMX_TRACE") then print(string.format("    hands and feet off their marks at 30 fps: worst %.2f u", w30)) end
    T.between(w30, 0, 2, "your own rider at 30 fps, every fist and foot on this frame's mark (u)")
end)

T.test("client perf: a scooter drawn twice in one frame sets the same targets both times", function()
    -- A slow frame mid-kick draws the vehicle before the rider is posed, and again in its
    -- own turn: the kick's planted foot and lift-off are worked out once a frame, or the
    -- second drawing moved the foot after the pose (8-14 u, GPU gate run 22's sweep).
    local sv, world = F.server()
    local cl = F.client(world)
    local E, B = cl.env, cl.env.BMX
    world.dt = 1 / 30
    local ply = cl:player("Rider")
    ply._skel = SR.load("kleiner_standing")
    cl.localPlayer = sv:player("Looker")
    local ent = cl:clientEntity(B.ClassFor("scooter"))
    local C = ent:Cfg()
    ent:SetPos(E.Vector(0, 0, C.Wheel.radius)); ent:SetGrounded(true)
    ent:SetSpeedUPS(60)
    local pod = seatPod(cl, ent, B.SeatFor(ent:Bike(), C, "rider"))
    ent:SetPod(pod); ent:SetDriver(ply); ply._vehicle = pod
    local worst, n = 0, 0
    for i = 1, 90 do
        world.time = world.time + world.dt
        world.frame = (world.frame or 0) + 1
        -- moving on, so the planted foot's spot matters
        ent:SetPos(ent:GetPos() + ent:GetForward() * (60 * world.dt))
        ent:SetPushPhase(i >= 10 and ((i - 10) * world.dt) % 1 or -1)
        ent:Draw()
        local a = ent.ikTargets and ent.ikTargets.rFoot
        ent:Draw()
        local b = ent.ikTargets and ent.ikTargets.rFoot
        if a and b and ent.ikTargets.kicking then n = n + 1 worst = math.max(worst, (a - b):Length()) end
    end
    if os.getenv("BMX_TRACE") then print(string.format("    kicking foot moved by a second drawing: worst %.2f u over %d frames", worst, n)) end
    T.ok(n > 10, "kicking frames: " .. n)
    T.between(worst, 0, 0.01, "the second drawing in a frame leaves the kicking foot where the first put it (u)")
end)

T.test("client perf: a rider standing still on a scooter or a board is barely posed at all", function()
    -- 1.3.4: 49 (scooter) and 42 (board) a frame for a rider who did not move; now 2
    T.between(rideCost("scooter", 0, 20).setup, 0, 6, "SetupBones a frame, a scooter rider standing")
    T.between(rideCost("skateboard", 0, 20).setup, 0, 6, "SetupBones a frame, a board rider standing")
end)

T.test("client perf: a skater's legs on the ground cost a few poses a frame", function()
    -- 1.3.4: 20 a frame; now 4
    T.between(rideCost("skates", 150, 20).setup, 0, 9, "SetupBones a frame, a skater gliding")
end)

T.test("client perf: a coiled shock spring works out each ring once, not once per corner", function()
    local _, world = F.server()
    local cl = F.client(world)
    MF.enable(cl)
    local E, BM = cl.env, cl.env.BMX.BikeMesh
    local verts = 0
    E.mesh = setmetatable({ AdvanceVertex = function() verts = verts + 1 end },
        { __index = function() return function() end end })
    E.render.SetMaterial = function() end
    -- the dirt bike's spring: 7 turns, 71 rings, 5 sides
    local pts = {}
    for i = 0, 70 do
        local t = i / 70
        local an = t * 7 * math.pi * 2
        pts[#pts + 1] = E.Vector(t * 12, math.cos(an) * 1.4, math.sin(an) * 1.4)
    end
    local n = counter(cl)
    BM.DrawTube(pts, 0.2, "chrome", 5)
    n.stop()
    T.eq(verts, 70 * 5 * 4, "every quad's four corners emitted")
    -- each ring point's direction, tangent frame and position once (1.3.4: 27 a ring point)
    local per = n.vec / (71 * 6)
    if os.getenv("BMX_TRACE") then print(string.format("    spring: %.1f Vectors a ring point", per)) end
    T.between(per, 0, 14, "Vectors made per ring point")
    T.eq(#cl.errors, 0, "no errors")
end)

-- A MODEL BUILD KEEPS TO ITS SLICE. The first time a client sees a vehicle kind it
-- builds its model, a slice a frame (cl_bikemesh.lua): the build looks at the clock
-- every few dozen triangles or vertices and gives the frame back once its
-- bmx_bike_build_ms are spent, so a frame is the budget plus the longest stretch it
-- runs WITHOUT looking. That stretch is counted here, not timed: a clock that moves a
-- second at every look makes the build give the frame back at every look, and a count
-- hook gives each resume's Lua instructions (the same on every machine). 1.3.6 gave
-- way every 128 triangles or 1500 vertices and stepped the collector there: its steps
-- were up to 367,000 instructions (the BMX) and 347,000 (the dirt bike), collector not
-- counted, and its frames 20-90 ms. Now 22,000-55,000 for every kind. And no mesh is
-- handed to the engine in one call over 12,288 vertices (it was up to 58,000).
local MAX_MESH_VERTS = 12288      -- 4096 triangles (cl_bikemesh.lua MAX_TRIS)
-- A MOTORBIKE'S SHOCK IS BUILT ONCE. Its body, shaft and coil were streamed to the engine
-- vertex by vertex every frame (the coil alone 1,400 vertices, ~10,000 engine calls, the
-- dearest thing a motorbike drew: tools/bench --sites, 2026-11-08). Now they are meshes
-- built the first frame and drawn under a matrix from the frame's mount to the swingarm's.
T.test("client perf: a motorbike's shock is built once and drawn under a matrix, its ends on their mounts", function()
    for _, id in ipairs({ "dirtbike", "dh" }) do
        local _, world = F.server()
        local cl = F.client(world)
        MF.enable(cl)
        local E, B = cl.env, cl.env.BMX
        B.BikeMesh.Clear()
        local streamed, built, pushed, drawnUnder = 0, 0, {}, {}
        local into
        E.mesh.Begin = function(a) into = type(a) == "table" end
        E.mesh.AdvanceVertex = function() if not into then streamed = streamed + 1 end end
        local tubes = {}
        local realTube = B.BikeMesh.TubeMesh
        B.BikeMesh.TubeMesh = function(pts, ...)
            built = built + 1
            local m = realTube(pts, ...)
            local mine = { pts = pts }
            function mine:Draw() drawnUnder[#drawnUnder + 1] = { mesh = self, m = pushed[#pushed] } end
            tubes[#tubes + 1] = mine
            return mine
        end
        E.cam.PushModelMatrix = function(m) pushed[#pushed + 1] = m end
        E.cam.PopModelMatrix = function() pushed[#pushed] = nil end
        local ent = cl:clientEntity(B.ClassFor(id))
        ent:SetPos(E.Vector(0, 0, ent:Cfg().Wheel.radius))
        cl.eyePos = E.Vector(-80, 0, 40)
        local shock
        local dd = ent.DrawDetailed
        ent.DrawDetailed = function(self, model, S) shock = model.layout and model.layout.shock return dd(self, model, S) end
        T.ok(MF.ready(cl, ent), id .. ": the model is built")
        local before = built
        for _ = 1, 3 do
            streamed, drawnUnder = 0, {}
            MF.draw(cl, ent)
        end
        T.eq(built, before, id .. ": no shock part is rebuilt after its first frame")
        T.ok(before >= 3, id .. ": the shock's body, shaft and coil are meshes (" .. before .. ")")
        -- What is still streamed is what really bends (a cable, a stand), far less than a coil.
        T.between(streamed, 0, 400, id .. ": vertices streamed a frame")
        -- The shaft (the second tube built) ends on the swingarm's mount, the body starts on the frame's.
        local frameM, swingM = MF.group(cl, "frame"), MF.group(cl, "swingarm")
        local L = nil
        for _, d in ipairs(drawnUnder) do
            if d.mesh == tubes[2] and d.m then
                local shaftEnd = d.mesh.pts[#d.mesh.pts]
                L = { a = d.m:Apply(E.Vector(0, 0, 0)), b = d.m:Apply(shaftEnd) }
            end
        end
        T.ok(L ~= nil, id .. ": the shaft is drawn under a matrix")
        if L and frameM and swingM and shock then
            T.between((L.a - frameM:Apply(shock.frame)):Length(), 0, 0.05, id .. ": the shock's top on the frame's mount")
            T.between((L.b - swingM:Apply(shock.swing)):Length(), 0, 0.05, id .. ": the shaft's end on the swingarm's mount")
        else
            T.ok(shock ~= nil, id .. ": the layout's shock is known to the test")
        end
        T.eq(#cl.errors, 0, id .. ": no errors: " .. table.concat(cl.errors, " | "))
    end
end)

-- A PARKED BMX'S CABLE AND STAND HOLD STILL, so after a frame they are a mesh drawn under the
-- bike's matrix, not ~1,500 engine calls a frame (2026-11-08, the real-client profile);
-- drawn either way, the cable's points are the same places in the world.
T.test("client perf: a parked bike's cable and stand are built once they hold still, in the same place", function()
    local _, world = F.server()
    local cl = F.client(world)
    MF.enable(cl)
    local E, B = cl.env, cl.env.BMX
    B.BikeMesh.Clear()
    local streamed, into = 0, false
    E.mesh.Begin = function(a) into = type(a) == "table" end
    E.mesh.AdvanceVertex = function() if not into then streamed = streamed + 1 end end
    local pushed, cableDraw = {}, nil
    E.cam.PushModelMatrix = function(m) pushed[#pushed + 1] = m end
    E.cam.PopModelMatrix = function() pushed[#pushed] = nil end
    local realTube = B.BikeMesh.TubeMesh
    local streamedPts
    local realDraw = B.BikeMesh.DrawTube
    B.BikeMesh.DrawTube = function(pts, r, role, ...)
        if role == "plastic" then streamedPts = pts end
        return realDraw(pts, r, role, ...)
    end
    B.BikeMesh.TubeMesh = function(pts, r, sides)
        local m = realTube(pts, r, sides)
        local mine = { pts = pts, r = r }
        function mine:Draw() if r < 0.2 then cableDraw = { pts = self.pts, m = pushed[#pushed] } end end
        function mine:Destroy() end
        return mine
    end
    local ent = cl:clientEntity(B.ClassFor("stock"))
    ent:SetPos(E.Vector(10, 20, ent:Cfg().Wheel.radius))
    ent:SetAngles(E.Angle(0, 37, 0))
    if ent.SetStandDown then ent:SetStandDown(true) end
    cl.eyePos = E.Vector(-80, 0, 40)
    T.ok(MF.ready(cl, ent), "the model is built")
    MF.draw(cl, ent)
    local firstPts = streamedPts
    for _ = 1, 3 do streamed = 0 MF.draw(cl, ent) end
    T.eq(streamed, 0, "no vertices streamed a frame once the bike holds still")
    T.ok(cableDraw ~= nil and cableDraw.m ~= nil, "the cable is drawn as a mesh under a matrix")
    if cableDraw and cableDraw.m and firstPts then
        local worst = 0
        for i, p in ipairs(cableDraw.pts) do
            local w = cableDraw.m:GetTranslation() + cableDraw.m:Dir(p)
            worst = math.max(worst, (w - firstPts[i]):Length())
        end
        T.between(worst, 0, 0.06, "the cable's points where the streamed cable had them (u)")
    end
    T.eq(#cl.errors, 0, "no errors: " .. table.concat(cl.errors, " | "))
end)

-- THE ENGINE TAKES A MESH IN ONE CALL, so a mesh is no bigger than a slice can afford:
-- BuildFromTriangles measured 0.73 us a vertex on a real client (2026-11-08), and a
-- 4096-triangle mesh was a 9 ms frame -- every build's worst.
T.test("client perf: no mesh handed to the engine is more than a build slice can take", function()
    local _, world = F.server()
    local cl = F.client(world)
    MF.enable(cl)
    local BM = cl.env.BMX.BikeMesh
    local budgetMs = 4
    T.between(BM.MAX_TRIS * 3 * 0.73e-3, 0, budgetMs, "the biggest mesh's handover at the measured rate, ms")
end)

-- A FINISHED MODEL IS WARMED BEFORE IT IS SHOWN: the first frame that drew one handed
-- every mesh to the GPU at once (a 30 ms frame on a real client). Each mesh is drawn once
-- with colour and depth writes off, a slice a frame, from a drawn vehicle only (the
-- prebuild's Think has no 3D draw), and the model is ready after the last.
T.test("client perf: a built model is warmed a slice a frame before it is drawn, never from the prebuild", function()
    local _, world = F.server()
    local cl = F.client(world)
    MF.enable(cl)
    local E, B = cl.env, cl.env.BMX
    local BM = B.BikeMesh
    BM.Clear()
    local writesOff, warmDraws, visibleDraws = false, 0, 0
    E.render.OverrideColorWriteEnable = function(on, write) writesOff = on and not write end
    E.render.OverrideDepthEnable = function() end
    E.Mesh = function()
        local m = { valid = true }
        function m:BuildFromTriangles() end
        function m:Draw() if writesOff then warmDraws = warmDraws + 1 else visibleDraws = visibleDraws + 1 end end
        function m:Destroy() self.valid = false end
        function m:IsValid() return self.valid end
        return m
    end
    local clock = 0
    E.SysTime = function() clock = clock + 0.0001 return clock end
    -- build it to the end, asked by a drawn vehicle each frame
    local m
    for _ = 1, 20000 do
        m = BM.Get(1, 10)
        if m or BM.Status()["1.000/10.000"] == "warming" then break end
    end
    T.eq(m, nil, "not ready the moment the build ends")
    T.eq(BM.Status()["1.000/10.000"], "warming", "warming")
    -- the prebuild's asks do not warm it
    local before = warmDraws
    BM.Background(true)
    for _ = 1, 5 do BM.Get(1, 10) end
    BM.Background(false)
    T.eq(warmDraws, before, "no warming from the prebuild")
    -- drawn asks do, a slice a frame, until it is ready
    local frames = 0
    while not m and frames < 1000 do m = BM.Get(1, 10) frames = frames + 1 end
    T.ok(m ~= nil and m.ready, "ready once warmed")
    T.ok(frames > 1, "spread over frames (" .. frames .. ")")
    local meshes = 0
    for _, list in pairs(m.groups) do for _, e in ipairs(list) do meshes = meshes + #e.meshes end end
    T.eq(warmDraws, meshes, "every mesh drawn once with nothing written")
    T.eq(visibleDraws, 0, "and none drawn visibly before it is ready")
    T.eq(#cl.errors, 0, "no errors: " .. table.concat(cl.errors, " | "))
end)

-- BUILT WHILE YOU CHOOSE: pointing at a vehicle in the /bike menu (or the Q menu's icon)
-- builds that kind's model before the click, so the spawn has nothing left to build.
-- Only that kind (all of them would be ~200 MB of a 32-bit game), and nothing drawn from
-- outside a 3D draw: the spawned vehicle's own Draw warms it.
T.test("client perf: pointing at a vehicle in the menu builds its model before the click, that one only", function()
    local _, world = F.server()
    local cl = F.client(world)
    MF.enable(cl)
    local E, B = cl.env, cl.env.BMX
    local BM = B.BikeMesh
    BM.Clear()
    local drawn = 0
    E.render.OverrideColorWriteEnable = function() end
    E.render.OverrideDepthEnable = function() end
    E.Mesh = function()
        local m = { valid = true }
        function m:BuildFromTriangles() end
        function m:Draw() drawn = drawn + 1 end
        function m:Destroy() self.valid = false end
        function m:IsValid() return self.valid end
        return m
    end
    local clock = 0
    E.SysTime = function() clock = clock + 0.0001 return clock end
    local button = { BMXVehicleId = "road" }
    function button:IsValid() return true end
    function button:GetParent() return nil end
    local hovered = button
    E.vgui = E.vgui or {}
    E.vgui.GetHoveredPanel = function() return hovered end
    local think = E.hook.GetTable().Think["BMX.ModelIntent"]
    T.ok(think ~= nil, "the menu-intent hook is there")
    local function status()
        local n, st = 0, nil
        for k, v in pairs(BM.Status()) do n = n + 1 st = v end
        return n, st
    end
    for _ = 1, 20000 do
        think()
        local n, st = status()
        if st == "warming" or st == "ready" then break end
    end
    local n, st = status()
    T.eq(n, 1, "one model asked for: the one pointed at")
    T.ok(st == "warming", "built, left to warm in a 3D draw (" .. tostring(st) .. ")")
    T.eq(drawn, 0, "nothing drawn from the menu's Think")
    -- the world's 3D pass under the open menu warms it: ready before any click
    local warm = E.hook.GetTable().PostDrawOpaqueRenderables["BMX.ModelIntentWarm"]
    T.ok(warm ~= nil, "the menu-intent warming hook is there")
    warm(true, false)
    T.eq(drawn, 0, "not in the depth pass")
    warm(false, true, true)
    T.eq(drawn, 0, "nor in the 3D skybox's")
    for _ = 1, 2000 do
        warm(false, true, false)      -- the world, on a map without a 3D skybox
        local _, st2 = status()
        if st2 == "ready" then break end
    end
    local _, st3 = status()
    T.eq(st3, "ready", "ready before the click")
    T.ok(drawn > 0, "warmed in the 3D pass")
    -- pointing away: it keeps going a few seconds, then nothing more is asked
    hovered = nil
    E.RealTime = function() return 1e6 end
    think()
    T.eq((status()), 1, "no other model started")
    T.eq(#cl.errors, 0, "no errors: " .. table.concat(cl.errors, " | "))
end)

-- MODELS NOBODY USES ARE LET GO: every model built stayed for the session, ~200 MB of a
-- 32-bit game's memory once every kind had been seen. Idle 5 minutes, a model is freed,
-- but the bmx_model_keep most recent are kept to 15; one a vehicle asks for, never.
T.test("client perf: a model nothing uses is freed after a while, a few kept, one in use never", function()
    local _, world = F.server()
    local cl = F.client(world)
    MF.enable(cl)
    local E, B = cl.env, cl.env.BMX
    local BM = B.BikeMesh
    BM.Clear()
    local destroyed = 0
    E.Mesh = function()
        local m = { valid = true }
        function m:BuildFromTriangles() end
        function m:Draw() end
        function m:Destroy() self.valid = false destroyed = destroyed + 1 end
        function m:IsValid() return self.valid end
        return m
    end
    local clock, now = 0, 0
    E.SysTime = function() clock = clock + 0.0001 return clock end
    E.RealTime = function() return now end
    local function build(k, r) local m for _ = 1, 20000 do m = BM.Get(k, r) if m then return m end end end
    local a, b = build(1, 10), build(1.1, 12)
    T.ok(a and b, "two models built")
    local function count() local n = 0 for _ in pairs(BM.Status()) do n = n + 1 end return n end
    -- keep 0: both idle past 5 minutes are freed; while one is still asked for it stays
    E.GetConVar("bmx_model_keep"):SetInt(0)
    for t = 10, 400, 10 do now = t BM.Get(1, 10) BM.Sweep() end
    T.eq(count(), 1, "the idle one freed, the one still asked for kept")
    T.ok(b.cleared and destroyed > 0, "its meshes destroyed")
    T.ok(not a.cleared, "the one in use untouched")
    -- keep 4: idle, it stays until fifteen minutes
    E.GetConVar("bmx_model_keep"):SetInt(4)
    for t = 410, 1250, 10 do now = t BM.Sweep() end
    T.eq(count(), 1, "kept while idle under fifteen minutes")
    for t = 1260, 1400, 10 do now = t BM.Sweep() end
    T.eq(count(), 0, "freed after fifteen minutes idle")
    T.eq(#cl.errors, 0, "no errors: " .. table.concat(cl.errors, " | "))
end)

-- THE MATERIALS ARE MADE WHILE THE GAME LOADS, one a tick after joining, not all in the
-- frame of the session's first spawn (26 ms of it on a real client).
T.test("client perf: after joining, every vehicle material is made one a tick, before any spawn", function()
    local _, world = F.server()
    local cl = F.client(world)
    MF.enable(cl)
    local E, BM = cl.env, cl.env.BMX.BikeMesh
    local made = {}
    local real = BM.Material
    BM.Material = function(role, ...) made[role] = true return real(role, ...) end
    T.ok(E.hook.GetTable().InitPostEntity["BMX.WarmMaterials"] ~= nil, "it starts after joining")
    BM.WarmMaterials()
    for _ = 1, 400 do world.time = world.time + 0.05 cl:runTimers() end
    for _, role in ipairs({ "decal", "tyretext", "paint", "black", "chrome", "rubber", "lens" }) do
        T.ok(made[role], role .. " made")
    end
    BM.Material = real
    T.eq(#cl.errors, 0, "no errors: " .. table.concat(cl.errors, " | "))
end)

-- ...AND A VEHICLE'S LETTERING WHILE ITS MODEL IS BUILT. Each livery (cl_livery.lua) is two
-- textures of its own, half a megabyte each, so they are made for the vehicles this client
-- meets, not all while joining: in the build, one a slice, a slice a frame. The first frame
-- that draws the model (and every one after) finds them made. Every livery is tried.
T.test("client perf: a vehicle's lettering is made during its build, one texture a frame, never in the frame that draws it", function()
    local _, world = F.server()
    local cl = F.client(world)
    MF.enable(cl)
    local E, B = cl.env, cl.env.BMX
    local BM = B.BikeMesh
    BM.Clear()
    local made = 0
    local rt = E.GetRenderTargetEx
    E.GetRenderTargetEx = function(name, ...)
        if name:find("decal") or name:find("tyretext") then made = made + 1 end
        return rt(name, ...)
    end
    -- A box for a model, one of each lettered part: what is tested is when the textures are
    -- made, and twenty real models would be a minute of building.
    B.BikeGeo.RegisterKind("lettered", function()
        local M = B.BikeGeo.prim.newModel()
        for _, role in ipairs({ "paint", "decal", "tyretext" }) do
            B.BikeGeo.prim.box(M:bucket("frame", role, role ~= "paint"), { 0, 0, 0 }, { 1, 0, 0 }, { 0, 1, 0 }, { 0, 0, 1 })
        end
        M.layout = {}
        return M
    end)
    local tried = 0
    for id in pairs(B.Livery.all) do
        tried = tried + 1
        local before, most, m = made, 0, nil
        for _ = 1, 200 do
            local was = made
            m = BM.Get(1, 10, "lettered", { livery = id })
            most = math.max(most, made - was)
            if m then break end
        end
        T.ok(m, id .. ": built")
        T.eq(made - before, 2, id .. ": its two textures were made while it was built")
        T.between(most, 0, 1, id .. ": at most one a frame")
        local was = made
        BM.DrawGroup(m, "frame", BM.Matrix(E.Vector(0, 0, 0), E.Vector(1, 0, 0), E.Vector(0, 1, 0), E.Vector(0, 0, 1)), nil, 0)
        T.eq(made, was, id .. ": none is made in the frame that draws it")
    end
    T.ok(tried >= 16, "liveries tried: " .. tried)
    T.eq(#cl.errors, 0, "no errors: " .. table.concat(cl.errors, " | "))
end)

-- THE STAND-IN'S SHAPES LOADED WHILE JOINING: the first spawn of a session drew its
-- stand-in from base-game models (a cylinder, a ball, a box, the tyre) nothing had
-- loaded, in four materials, all in that spawn's frames. Each is drawn once after
-- joining, invisibly, a shape a frame, and nothing is left behind.
T.test("client perf: after joining, the stand-in's shapes are drawn once each, invisibly, and let go", function()
    local _, world = F.server()
    local cl = F.client(world)
    local E, B = cl.env, cl.env.BMX
    T.ok(E.hook.GetTable().InitPostEntity["BMX.WarmStandIn"] ~= nil, "it starts after joining")
    local writesOff, hidden, visible = false, {}, 0
    E.render.OverrideColorWriteEnable = function(on, write) writesOff = on and not write end
    E.render.OverrideDepthEnable = function() end
    local made = {}
    local CSM = E.ClientsideModel
    E.ClientsideModel = function(...)
        local m = CSM(...)
        if m then
            made[#made + 1] = m
            local d = m.DrawModel
            m.DrawModel = function(self)
                if writesOff then hidden[self.model .. "|" .. tostring(self.material)] = true else visible = visible + 1 end
                return d(self)
            end
        end
        return m
    end
    B.WarmStandIn()
    local frames = 0
    for _ = 1, 40 do E.hook.Run("PostDrawOpaqueRenderables", false, true, false) frames = frames + 1 end
    for _, kind in ipairs({ "cyl", "sph", "box" }) do
        for _, mt in pairs(B.BikeMaterials) do
            T.ok(hidden[B.BikePrimitives[kind].model .. "|" .. mt], kind .. " drawn in " .. mt)
        end
    end
    T.ok(hidden[B.TyreModel .. "|nil"], "the tyre drawn")
    T.eq(visible, 0, "nothing drawn visibly")
    T.ok(#made >= 13 and #made <= 14, "a shape a frame: " .. #made .. " made")
    for _, m in ipairs(made) do T.ok(m.removed, "let go: " .. m.model) end
    T.eq(E.hook.GetTable().PostDrawOpaqueRenderables["BMX.WarmStandIn"], nil, "and its hook gone when done")
    E.ClientsideModel = CSM
    T.eq(#cl.errors, 0, "no errors: " .. table.concat(cl.errors, " | "))
end)

-- THE STAND-IN, CHEAPER: while a vehicle's model is on its way it is drawn from shapes,
-- a prop draw per tube and joint (67 for a BMX up close: dearer than the model it
-- stands in for). It is drawn at the middle detail meanwhile, about half the draws. Not
-- for a vehicle with the models off (that is its look, in full), and not past 10 s (a
-- build that has given up leaves the full stand-in).
T.test("client perf: while its model builds, a vehicle up close is drawn from half the shapes", function()
    local _, world = F.server()
    local cl = F.client(world)
    MF.enable(cl)
    local E, B = cl.env, cl.env.BMX
    local ent = cl:clientEntity(B.ClassFor("stock"))
    ent:SetPos(E.Vector(0, 0, 10))
    ent:SetGrounded(true)
    cl.eyePos = E.Vector(-110, 0, 60)
    local real = B.BikeModelFor
    B.BikeModelFor = function() return nil end
    local function shapes()
        cl.drawnCS = {}
        ent:Draw()
        return #cl.drawnCS
    end
    world.time = world.time + 0.1
    local pending = shapes()
    E.GetConVar("bmx_bike_model"):SetInt(0)
    local full = shapes()
    E.GetConVar("bmx_bike_model"):SetInt(1)
    T.ok(full >= 60, "the full stand-in: " .. full .. " shapes")
    T.ok(pending <= full * 0.65, "while the model builds: " .. pending .. " of " .. full)
    T.ok(B.StandingIn(ent), "standing in")
    -- asking whether it stands in does not ask for the model (an ask advances its build)
    local asked = 0
    B.BikeModelFor = function() asked = asked + 1 return nil end
    B.StandingIn(ent)
    T.eq(asked, 0, "StandingIn reads the memo, it does not ask for the model")
    B.BikeModelFor = function() return nil end
    world.time = world.time + 11
    T.eq(shapes(), full, "a build that never finishes: the full stand-in after 10 s")
    B.BikeModelFor = real
    T.eq(#cl.errors, 0, "no errors: " .. table.concat(cl.errors, " | "))
end)

-- SOUNDS HEARD ONCE, SILENTLY, WHILE JOINING: the first play of a sound of ours loaded it
-- inside PlayEx (10.9 ms on a real client; the e-bike's first motor whine). Every sound,
-- every variant, is played at volume 0 and stopped after joining.
T.test("client perf: after joining, every sound is played once at volume 0 and stopped", function()
    local sv, world = F.server()
    local cl = F.client(world)
    local E, B = cl.env, cl.env.BMX
    cl.localPlayer = sv:player("Joiner")
    T.ok(E.hook.GetTable().InitPostEntity["BMX.WarmSounds"] ~= nil, "it starts after joining")
    local n0 = #cl.patches
    B.WarmSounds()
    -- held a while, silent, so the engine has loaded it before it is stopped (stopped in the
    -- frame it started, the e-bike's whine still cost its first ride a 60-65 ms frame)
    for _ = 1, 6 do world.time = world.time + 0.05 cl:runTimers() end
    local first = cl.patches[n0 + 1]
    T.ok(first and first.playing and first.vol == 0, "the first is still playing, silent, 0.1 s after it started")
    for _ = 1, 400 do world.time = world.time + 0.05 cl:runTimers() end
    local warmed = {}
    for i = n0 + 1, #cl.patches do
        local p = cl.patches[i]
        T.eq(p.vol, 0, "silent: " .. p.path)
        T.ok(not p.playing, "stopped: " .. p.path)
        warmed[p.path] = true
    end
    local want = 0
    for _, snd in pairs(B.Sounds) do
        if snd.path then
            for i = 1, snd.variants or 1 do
                local path = snd.variants and string.format(snd.path, i) or snd.path
                want = want + 1
                T.ok(warmed[path], "warmed: " .. path)
            end
        end
    end
    T.ok(want >= 10 and warmed["bmx/motor.wav"], "the motor's whine among " .. want)
    -- (the base game's own, for a rider who meets the ground: read off a cold disk at the first
    -- crash of a session, a 25-28 ms frame on a real client, 2026-12-28)
    T.eq(#B.FallSounds, 13, "a body's hard and soft impacts")
    for i, path in ipairs(B.FallSounds) do
        T.ok(warmed[path], "warmed: " .. path)
        T.eq(cl.patches[#cl.patches - 13 + i] and cl.patches[#cl.patches - 13 + i].path, path, "after our own, " .. i)
    end
    T.ok((want + 13) * 0.05 + 2 <= 7, "and those within ~7 s of joining")
    -- the riding sounds first: a bike spawned soon after joining found its rolling loop cold
    -- (a 28.4 ms frame, 23.6 ms of it PlayEx; GPU spawn bench, run 19)
    local rollPath = B.Sounds.roll and (B.Sounds.roll.variants and string.format(B.Sounds.roll.path, 1) or B.Sounds.roll.path)
    local rollAt
    for i = n0 + 1, #cl.patches do if cl.patches[i].path == rollPath then rollAt = i - n0 break end end
    T.ok(rollAt and rollAt <= 4, "the rolling loop among the first warmed (it was #" .. tostring(rollAt) .. ")")
    T.ok(want * 0.05 + 2 <= 6, "every sound warm within ~6 s of joining (" .. want .. " of them)")
    T.eq(#cl.errors, 0, "no errors: " .. table.concat(cl.errors, " | "))
end)

-- A BUSY FRAME GETS HALF A SLICE: after a long frame (the collector working through a
-- build's garbage, charged to the rider's pose) the build takes half its slice, so the
-- two together stay under a 60 fps frame.
T.test("client perf: a ride's first frames get no model-build slice (the dearest pose has the frame)", function()
    -- The rider posed from a clean skeleton, a build slice and the collector's work in one
    -- frame: the mini's first ride 20.9 ms with a 9.3 ms slice in it (GPU gate run 25).
    local _, world = F.server()
    local cl = F.client(world)
    local BM = cl.env.BMX.BikeMesh
    world.dt = 1 / 250
    for _ = 1, 300 do cl.env.hook.Run("Think") end
    world.frame = 1
    cl.env.FrameNumber = cl.env.FrameNumber or function() return world.frame end
    T.ok(BM.SliceBudget() > 0, "an ordinary frame has its slice")
    BM.QuietFor(3)
    for i = 1, 3 do
        T.eq(BM.SliceBudget(), 0, "frame " .. i .. " of the ride: no slice")
        world.frame = world.frame + 1
    end
    world.frame = world.frame + 1
    T.ok(BM.SliceBudget() > 0, "after them, the build goes on")
end)

T.test("client perf: the very frame the player gets on has no model-build slice either", function()
    -- (a slice is taken in Think, before the solve that asks for quiet: a 2-8 ms slice was
    -- in every first-ride frame over the budget, GPU gate, 2026-12-22)
    local sv, world = F.server()
    local cl = F.client(world)
    local E = cl.env
    local BM = E.BMX.BikeMesh
    world.dt = 1 / 250
    for _ = 1, 300 do E.hook.Run("Think") end
    world.frame = 1
    E.FrameNumber = function() return world.frame end
    local ply = cl:player("Rider")
    cl.localPlayer = ply
    local bike = cl:clientEntity("bmx_base")
    local on
    E.BMX.LocalBike = function(p) return p == ply and on or nil end
    T.ok(BM.SliceBudget() > 0, "on foot: an ordinary slice")
    world.frame, on = 2, bike
    T.eq(BM.SliceBudget(), 0, "the frame they get on: none")
    world.frame = 5
    T.eq(BM.SliceBudget(), 0, "nor the three after it")
    -- (at 290 fps those are 10 ms, and the rider is first drawn, and solved, after them: a
    -- 2-7 ms slice beside 48-65 poses, GPU gate, 2026-12-26)
    world.frame = 20
    T.eq(BM.SliceBudget(), 0, "nor any until the rider has been posed on it")
    ply.bmxIK, ply.bmxIKBike = {}, bike
    world.frame = 21
    T.ok(BM.SliceBudget() > 0, "then the build goes on, still riding")
    -- in first person nobody is drawn, so nobody is posed: the wait has an end
    ply.bmxIK, ply.bmxIKBike = nil, nil
    world.frame, on = 30, nil
    BM.SliceBudget()
    world.frame, on = 31, bike
    T.eq(BM.SliceBudget(), 0, "on again, never drawn: none")
    world.frame, world.time = 60, world.time + 0.35
    T.ok(BM.SliceBudget() > 0, "and after a third of a second the build goes on without it")
    world.frame, on = 70, nil
    T.ok(BM.SliceBudget() > 0, "getting off costs it nothing")
end)

T.test("client perf: after a long frame the model build takes half its slice", function()
    local _, world = F.server()
    local cl = F.client(world)
    local BM = cl.env.BMX.BikeMesh
    local full = cl.env.GetConVar("bmx_bike_build_ms"):GetFloat()
    local function settle(dt) world.dt = dt for _ = 1, 300 do cl.env.hook.Run("Think") end end
    settle(1 / 250)
    T.near(BM.SliceBudget(), full, 1e-9, "a quick frame: the whole slice")
    world.dt = 0.018
    T.near(BM.SliceBudget(), full * 0.5, 1e-9, "an 18 ms frame on a 250 fps machine: half")
    settle(1 / 60)
    T.near(BM.SliceBudget(), full, 1e-9, "a steady 60 fps machine: the whole slice, every frame")
    world.dt = 0.034
    T.near(BM.SliceBudget(), full * 0.5, 1e-9, "and half after a 34 ms frame there")
    -- the frame a vehicle arrives (the engine makes it and its seat then): no slice
    world.dt = 1 / 60
    local fn = 100
    cl.env.FrameNumber = function() return fn end
    local e = cl:clientEntity(cl.env.BMX.ClassFor("stock"))
    cl.env.hook.Run("OnEntityCreated", e)
    T.eq(BM.SliceBudget(), 0, "none in the frame a vehicle arrives")
    fn = 101
    T.near(BM.SliceBudget(), full, 1e-9, "the whole slice the frame after")
end)

local function buildStretches(id)
    local _, world = F.server()
    local cl = F.client(world)
    MF.enable(cl)
    local E, B = cl.env, cl.env.BMX
    local BM = B.BikeMesh
    BM.Clear()
    local sizes = {}
    E.Mesh = function()
        local m = { valid = true }
        function m:BuildFromTriangles(v) sizes[#sizes + 1] = #v end
        function m:Draw() end
        function m:Destroy() self.valid = false end
        function m:IsValid() return self.valid end
        return m
    end
    local clock = 0
    E.SysTime = function() clock = clock + 1 return clock end
    local resumes, k = {}, 0
    local realResume = coroutine.resume
    E.coroutine = setmetatable({ resume = function(co, ...)
        k = 0
        debug.sethook(co, function() k = k + 1 end, "", 100)
        local r = { realResume(co, ...) }
        debug.sethook(co)
        resumes[#resumes + 1] = k
        return unpack(r)
    end }, { __index = coroutine })
    -- (the skates are worn, not an entity: their model is asked for by the skater's drawing)
    local ask
    if B.Vehicles[id].worn then
        ask = B.Skates.Model
    else
        local ent = cl:clientEntity(B.ClassFor(id))
        ask = function() return B.BikeModelFor(ent) end
    end
    cl.eyePos = E.Vector(-100, 0, 50)
    local model
    for _ = 1, 200000 do
        model = ask()
        if model then break end
    end
    E.coroutine = nil
    T.ok(model, id .. ": the model was built")
    T.eq(#cl.errors, 0, id .. ": no errors: " .. table.concat(cl.errors, " | "))
    local worst, total = 0, 0
    for _, n in ipairs(resumes) do worst, total = math.max(worst, n), total + n end
    local verts, big = 0, 0
    for _, n in ipairs(sizes) do verts, big = verts + n, math.max(big, n) end
    if os.getenv("BMX_TRACE") then
        print(string.format("    %s: %d resumes, longest %d00 instructions of %d00; %d meshes, the largest %d vertices",
            id, #resumes, worst, total, #sizes, big))
    end
    return { worst = worst * 100, total = total * 100, resumes = #resumes, meshes = #sizes, biggest = big,
             verts = verts, tris = model.stats.total }
end

T.test("client perf: a model build gives the frame back within a few thousand instructions, a mesh at a time", function()
    for _, id in ipairs({ "stock", "dirtbike", "road", "scooter", "unicycle", "skates" }) do
        local b = buildStretches(id)
        T.eq(b.verts, b.tris * 3, id .. ": every triangle meshed, once")
        T.ok(b.biggest <= MAX_MESH_VERTS, string.format("%s: no mesh over %d vertices in one call: %d",
            id, MAX_MESH_VERTS, b.biggest))
        T.ok(b.worst <= 60000, string.format("%s: the longest stretch without looking at the clock: %d instructions (budget 60000)",
            id, b.worst))
    end
end)

-- THE VEHICLE ON SCREEN FIRST. The prebuild Think asks for every vehicle in the world's
-- model, drawn or not, and the first ask of a frame used to run its build: a bike in
-- view could wait behind one across the map. A build a drawing asks for now runs first
-- (and at the full budget); the prebuild's own, after it.
T.test("client perf: the vehicle being drawn has its model built first, the rest of the world's after", function()
    local _, world = F.server()
    local cl = F.client(world)
    MF.enable(cl)
    local E, B = cl.env, cl.env.BMX
    local BM = B.BikeMesh
    BM.Clear()
    local frame, t = 0, 0
    E.FrameNumber = function() return frame end
    E.RealTime = function() return t end
    local away = cl:clientEntity(B.ClassFor("stock"))
    away:SetPos(E.Vector(-3000, 0, 20))
    local inView = cl:clientEntity(B.ClassFor("road"))
    inView:SetPos(E.Vector(0, 0, 20))
    cl.eyePos = E.Vector(-100, 0, 50)
    local think = cl.hooks.Think and cl.hooks.Think["BMX.BikeModelPrebuild"]
    T.ok(think, "the prebuild Think")
    -- (the BMX's key is its size alone, "k/radius"; every other kind's begins with its name)
    local roadAt, bmxAt
    for f = 1, 40000 do
        frame, t = f, f / 60
        think()
        MF.draw(cl, inView)          -- the road bike is on screen, the BMX is not
        for key, st in pairs(BM.Status()) do
            if st == "ready" then
                if key:find("^road/") then roadAt = roadAt or f
                elseif not key:find("/.*/") then bmxAt = bmxAt or f end
            end
        end
        if roadAt and bmxAt then break end
    end
    T.ok(roadAt and bmxAt, "both built (the BMX by the prebuild alone)")
    T.ok((roadAt or 1e9) < (bmxAt or 0), string.format("the drawn road bike first: frame %s, the BMX frame %s",
        tostring(roadAt), tostring(bmxAt)))
    T.eq(#cl.errors, 0, "no errors: " .. table.concat(cl.errors, " | "))
end)

T.test("client perf: a vehicle's ready model is remembered, and forgotten when it must be", function()
    local _, world = F.server()
    local cl = F.client(world)
    local E, B = cl.env, cl.env.BMX
    local BM = B.BikeMesh
    local owner, bike, C = {}, { look = "x" }, {}
    local asks, model = 0, { ready = true }
    local function get() asks = asks + 1 return model end
    E.Mesh = E.Mesh or function() return {} end
    local enabled = BM.Enabled
    BM.Enabled = function() return true end
    T.eq(BM.Remembered(owner, bike, C, get), model, "asked the first time")
    T.eq(BM.Remembered(owner, bike, C, get), model, "remembered after")
    T.eq(asks, 1, "asked once for two frames")
    B.ConfigRevision = B.ConfigRevision + 1
    BM.Remembered(owner, bike, C, get)
    T.eq(asks, 2, "asked again when the config moved")
    BM.Remembered(owner, bike, {}, get)
    T.eq(asks, 3, "asked again for another config table")
    model.cleared = true
    local fresh = { ready = true }
    model = fresh
    T.eq(BM.Remembered(owner, bike, {}, get), fresh, "a cleared model is never handed back")
    BM.Enabled = function() return false end
    T.eq(BM.Remembered(owner, bike, {}, get), nil, "nothing with the models switched off")
    -- still building (nil): asked for again every time, nothing remembered
    BM.Enabled = function() return true end
    local building, owner2 = 0, {}
    local function none() building = building + 1 return nil end
    T.eq(BM.Remembered(owner2, bike, C, none), nil, "still building: nil")
    T.eq(BM.Remembered(owner2, bike, C, none), nil, "and again")
    T.eq(building, 2, "asked both times")
    BM.Enabled = enabled
end)

-- The GPU gate fails when a vehicle its baseline lists did not run, so one that is not
-- listed (the trail bike, at first) could go missing from it unsaid.
T.test("client perf: the GPU gate's baseline lists every vehicle there is", function()
    local J = require("lib.json")
    local here = debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$") or "tests"
    local f = assert(io.open(here .. "/../tools/bench/baseline.json", "rb"))
    local base = J.decode(f:read("*a"))
    f:close()
    local sweep, spawns = {}, {}
    for _, id in ipairs(base.camsweep_vehicles) do sweep[id] = true end
    for _, id in ipairs(base.spawn_kinds) do spawns[id] = true end
    local n = 0
    for id, def in pairs(F.server().env.BMX.Vehicles) do
        if not def.hidden then      -- (the test cart is in no menu)
            n = n + 1
            T.ok(sweep[id], id .. " is in camsweep_vehicles")
            T.ok(spawns[id] or def.worn, id .. " is in spawn_kinds")
        end
    end
    T.ok(n >= 21, n .. " vehicles")
end)

-- THE PLAYER'S OWN BIKE IS LAID OVER A LITTLE all the time it is ridden: drawn ahead of the
-- network's lean (BMX.PredictRollOffset). The other scenes here ride a stranger's, upright, and
-- did not see that every point of the frame then cost two Vectors more (a twin-link 691 a
-- frame on a real client, 198 of them there; 2026-12-28).
T.test("client perf: a bike drawn leaning makes hardly more Vectors a frame than one drawn upright", function()
    local function leaning(E) E.BMX.PredictRollOffset = function() return 0.06 end end
    for _, id in ipairs({ "twinlink", "stock", "trail" }) do
        local up = rideCost(id, 150, 20, nil, nil, nil, true)
        local over = rideCost(id, 150, 20, nil, nil, nil, true, leaning)
        T.ok(over.made > 20, id .. ": counted")
        T.ok(over.made <= up.made + 60, string.format("%s: %.0f a frame leaning, %.0f upright", id, over.made, up.made))
    end
end)

-- What each of those was before 2026-12-27, and is now (tests/lib/udcount.lua has why it
-- matters: every one is looked at in the collector's one long step, and at the old numbers the
-- step was ~10 ms on a real client, every couple of seconds of riding).
T.test("client perf: riding makes a few hundred Vectors, Angles and matrices a frame, not a thousand", function()
    local BUDGET = {
        -- id, made a frame: the budget, a quarter over what it is
        { "stock", 480 },
        { "road", 440 },
        { "tandem", 495 },
        { "dirtbike", 360 },
        { "twinlink", 485 },
        { "unicycle", 290 },
        { "penny", 500 },
        { "scooter", 340 },
        { "skateboard", 505 },
        { "skates", 190 },
    }
    for _, row in ipairs(BUDGET) do
        local id, most = row[1], row[2]
        local c = rideCost(id, 150, 20, nil, nil, nil, true)
        if os.getenv("BMX_COST") then
            print(string.format("        { %q, %d },", id, math.ceil(c.made * 1.25)))
        end
        if c.made > most then
            local r = {}
            for at, n in pairs(c.sites) do r[#r + 1] = { at, n / c.frames } end
            table.sort(r, function(a, b) return a[2] > b[2] end)
            for i = 1, math.min(12, #r) do r[i] = string.format("%s %.0f", r[i][1], r[i][2]) end
            T.ok(false, string.format("%s: %.0f a frame, budget %d; the most at %s", id, c.made, most,
                table.concat(r, ", ", 1, math.min(12, #r))))
        end
        T.between(c.made, 20, most, id .. ": made a frame")
    end
end)
