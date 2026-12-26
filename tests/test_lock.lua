--[[--------------------------------------------------------------------------
    The bike lock as it is SEEN (cl_lock.lua, cl_geo_odd.lua's "ulock"): one U-lock on
    a locked vehicle, in the hand and on the ground, and where it goes on each vehicle.
    The rules of locking are tests/test_rack_lock.lua.

    WHERE IT GOES is measured against the triangles the client draws (lib/lockfit.lua),
    for every vehicle a player can lock, so a vehicle registered tomorrow and a frame
    whose shape changes are both checked: the lock clears the tyres, runs through nothing,
    lies on the part it is anchored to, and that part is INSIDE the closed lock. (Until
    1.5.0 the penny-farthing's was drawn round a wheel four times the size of its own, 20
    units over it, and a locked board and scooter showed no lock at all.)
----------------------------------------------------------------------------]]

local F = require("lib.fixture")
local MF = require("lib.meshfake")
local LF = require("lib.lockfit")

local W
local function world()
    if W then return W end
    local sv, wd = F.server()
    local cl = F.client(wd)
    MF.enable(cl)
    W = { sv = sv, cl = cl, E = cl.env, B = cl.env.BMX }
    return W
end

-- Every vehicle sv_lock.lua will lock: whatever is an entity a player can spawn.
local function ids() return world().B.BikeIDs() end

local function gapsOf(id)
    local w = world()
    local m = LF.model(w.cl, id)
    local o, across, legs = w.B.LockPlace(m.def, m.C)
    return LF.measure(m, w.B.BikeGeo.ULock, o, across, legs), m
end

-- What a lock may touch by, and how near it has to be to count as lying on something: a
-- tenth of an inch is under what the eye finds at arm's length.
local TOUCH, INTO = 0.15, -0.04

T.test("lock: every vehicle that can be locked has an anchor of its own, and says what it is round", function()
    local w = world()
    local n = 0
    for _, id in ipairs(ids()) do
        local def = w.B.Vehicles[id]
        local a = def.lockAt or w.B.LockAnchors[id]
        T.ok(a, id .. " has an anchor (bmx/cl_lock.lua)")
        T.ok(a and type(a.round) == "string", id .. " says what the lock is round")
        n = n + 1
    end
    T.ok(n >= 19, "found " .. n .. " vehicles")
    for id in pairs(w.B.LockAnchors) do T.ok(w.B.Vehicles[id], "an anchor for a vehicle that is gone: " .. id) end
end)

for _, id in ipairs(ids()) do
    T.test("lock on " .. id .. ": clears the tyres, lies on its anchor, and closes round it", function()
        local r, m = gapsOf(id)
        T.ok(r.wheel > 0.1, string.format("clear of tyre and rim, however the wheel stands: %.2f", r.wheel))
        T.ok(r.part > INTO, string.format("runs through nothing: %.2f", r.part))
        T.ok(r.part < TOUCH, string.format("lies on it, not in the air: %.2f", r.part))
        T.ok(r.pedals > 0, string.format("clear of the cranks and pedals at any angle: %.2f", r.pedals))
        T.ok(r.ground > 0, string.format("above the ground: %.2f", r.ground))
        T.ok(r.through.frame, "the frame goes through the closed lock")
        -- What is round a wheel stops it turning; a board's and a scooter's are round the deck.
        local a = world().B.LockAnchors[id]
        if m.def.family == "bike" or m.def.family == "moto" then
            T.ok(r.through.wheel, "and so does the wheel (" .. a.round .. ")")
        end
    end)
end

-- The measuring itself has to be able to say no: the old drawing's place on the penny-
-- farthing (the rear axle taken to be at the front one's height), a lock pushed into the
-- tyre, and one hung in the air beside the bike.
T.test("lock: the measuring finds a lock in the wrong place", function()
    local w = world()
    local S = w.B.BikeGeo.ULock
    local V = w.E.Vector
    local m = LF.model(w.cl, "penny")
    local o, ac, lg = w.B.LockPlace(m.def, m.C)
    local up = LF.measure(m, S, o + V(0, 0, 20), ac, lg)
    T.ok(not up.through.wheel, "20 units over the small wheel it holds no wheel")
    local s = LF.model(w.cl, "stock")
    o, ac, lg = w.B.LockPlace(s.def, s.C)
    T.ok(LF.measure(s, S, o + V(0, 0, 4), ac, lg).wheel < 0, "4 units up it is in the tyre")
    local off = LF.measure(s, S, o + V(0, 14, 0), ac, lg)
    T.ok(off.part > TOUCH and not off.through.frame, "beside the bike it is round nothing")
end)

T.test("lock: a vehicle from another addon gets a place at its own rear wheel, or the one it asks for", function()
    local w = world()
    local B, V = w.B, w.E.Vector
    local C = B.ConfigFor(B.Vehicles.penny)
    local def = setmetatable({ id = "somebody_elses" }, { __index = B.Vehicles.penny })
    -- a registration may say where, and is told when it says it wrong
    local reg = B.RegisterBike("locktest", { hidden = true, lockAt = { round = "x", at = V(0, 0, 0) } })
    T.ok(reg, "registered")
    T.eq(B.LockAnchorFor(reg, C).round, "x", "its own anchor is used")
    B.Vehicles.locktest = nil
    for what, bad in pairs({ ["no place"] = { round = "x" }, ["a misspelt key"] = { at = V(0, 0, 0), leg = V(1, 0, 0) },
                             ["no direction"] = { at = V(0, 0, 0), legs = V(0, 0, 0) }, ["a number"] = 4 }) do
        T.eq(B.RegisterBike("locktest", { hidden = true, lockAt = bad }), false, "refused: " .. what)
    end
    local o = B.LockPlace(def, C)
    T.near(o.z, -20, 1e-6, "at the small wheel's axle, not the big one's")
    T.near(o.x, -22 + 6 * 0.27, 1e-6, "ahead of its hub by its own size")
    def.lockAt = { round = "its rack", at = V(1, 2, 3), legs = V(0, 0, -2), pitch = 0 }
    local o2, across, legs = B.LockPlace(def, C)
    T.near(o2.z, -17, 1e-6, "its own place")
    T.near(legs.z, -1, 1e-6, "its own way, made a unit")
    T.near(across:Dot(legs), 0, 1e-9, "square")
    T.near(across:Length(), 1, 1e-9, "a unit")
end)

--------------------------------------------------------------------------
-- Drawn
--------------------------------------------------------------------------

-- A client vehicle of its own on the ground, locked.
local n = 0
local function locked(id)
    local w = world()
    local B, E = w.B, w.E
    n = n + 1
    local cb = w.cl:clientEntity(B.ClassFor(id))
    cb:SetPos(E.Vector(n * 400, 0, w.sv.world.groundZ + B.RestHeight(B.ConfigFor(B.Vehicles[id]))))
    cb:SetGrounded(true)
    cb._nw.Locked = true
    w.cl.eyePos = cb:GetPos() + E.Vector(0, -60, 30)
    return cb
end

local function ready(fn)
    for _ = 1, 8000 do if fn() then return true end end
    return false
end

T.test("lock: drawn on every locked vehicle, as the built model, where its anchor is; never on an unlocked one", function()
    local w = world()
    local B = w.B
    w.E.GetConVar("bmx_bike_model"):SetInt(1)
    T.ok(ready(function() return B.LockModel() end), "the lock's model builds")
    -- (a board, a scooter, a vehicle with a drawer of its own and a bike: each drawing's way in)
    -- and the part each lock is on, whose drawing it must go with, sag, travel and all
    for _, v in ipairs({ { "skateboard", "deck" }, { "scooter", "deck" }, { "penny", "frame" },
                         { "unicycle", "frame" }, { "stock", "frame" }, { "dh", "swingarm" } }) do
        local id, part = v[1], v[2]
        local cb = locked(id)
        T.ok(ready(function() MF.draw(w.cl, cb) return MF.group(w.cl, part) end), id .. "'s model builds")
        T.eq(MF.count(w.cl, "lock"), 1, id .. ": one lock")
        local m = MF.group(w.cl, "lock")
        local o = B.LockPlace(B.Vehicles[id], B.ConfigFor(B.Vehicles[id]))
        local on = MF.group(w.cl, part)
        local off = (m:GetTranslation() - on:Apply(o)):Length()
        T.ok(off < 0.01, string.format("%s: on its %s, where its anchor is (%.2f off)", id, part, off))
        cb._nw.Locked = false
        MF.draw(w.cl, cb)
        T.eq(MF.count(w.cl, "lock"), 0, id .. ": unlocked, no lock")
    end
end)

T.test("lock: with the models switched off it is still drawn, from simple shapes, at the same place", function()
    local w = world()
    local E = w.E
    E.GetConVar("bmx_bike_model"):SetInt(0)
    for _, id in ipairs({ "skateboard", "scooter", "penny", "stock" }) do
        local cb = locked(id)
        cb._nw.Locked = false
        MF.draw(w.cl, cb)
        local free = #w.cl.beams + #w.cl.drawnCS + w.cl.boxes3d
        cb._nw.Locked = true
        MF.draw(w.cl, cb)
        T.eq(#w.cl.groups, 0, id .. ": no built model")
        T.ok(#w.cl.beams + #w.cl.drawnCS + w.cl.boxes3d > free + 8, id .. ": the lock's pieces")
    end
    E.GetConVar("bmx_bike_model"):SetInt(1)
end)

T.test("lock: a locked bike standing there makes no new model and works its place out once", function()
    local w = world()
    local B = w.B
    local cb = locked("stock")
    MF.draw(w.cl, cb)
    local built, places = #B.BikeMesh.LastBuilds, 0
    local place = B.LockPlace
    B.LockPlace = function(...) places = places + 1 return place(...) end
    for _ = 1, 20 do MF.draw(w.cl, cb) end
    B.LockPlace = place
    T.eq(places, 0, "the anchor is remembered")
    T.eq(#B.BikeMesh.LastBuilds, built, "one lock model for all of them")
end)

--------------------------------------------------------------------------
-- In the hand
--------------------------------------------------------------------------
local function handLock()
    for _, g in ipairs(world().cl.groups) do if g.name == "lock" then return g.m end end
end

local function swep(owner)
    local w = world()
    local s = setmetatable({}, { __index = w.cl.sweps.weapon_bmx_lock })
    s.GetOwner = function() return owner end
    s.IsValid = function() return true end
    s.models = 0
    s.DrawModel = function() s.models = s.models + 1 end
    s.GetPos = function() return w.E.Vector(5, 6, 7) end
    s.GetForward = function() return w.E.Vector(1, 0, 0) end
    s.GetRight = function() return w.E.Vector(0, -1, 0) end
    s.GetUp = function() return w.E.Vector(0, 0, 1) end
    return s
end

T.test("lock: held, it is the lock in the fist, not the tool gun", function()
    local w = world()
    T.ok(ready(function() return w.B.LockModel() end), "built")
    local ply = w.cl:player("Holder")
    ply:SetPos(w.E.Vector(0, 0, 0))
    local s = swep(ply)
    w.cl.groups = {}
    s:DrawWorldModel()
    T.eq(s.models, 0, "the tool gun is not drawn")
    local m = handLock()
    T.ok(m, "the lock is")
    local hand = ply:GetBoneMatrix(ply:LookupBone("ValveBiped.Bip01_R_Hand"))
    local d = (m:GetTranslation() - hand:GetTranslation()):Length()
    T.between(d, 2, 5, "its crossbar in the fist, past the wrist")
    T.near(m:Col(3):Dot(hand:GetAngles():Forward()), 1, 1e-6, "the shackle out ahead of the hand")
end)

T.test("lock: dropped on the ground it is the lock, lying there", function()
    local w = world()
    local s = swep(w.E.NULL)
    w.cl.groups = {}
    s:DrawWorldModel()
    T.eq(s.models, 0, "not the tool gun")
    local m = handLock()
    T.ok(m, "the lock")
    T.near(m:Col(3).z, 0, 1e-9, "flat")
    T.near(m:Col(2).z, 0, 1e-9, "its crossbar too")
    -- a gun comes to rest on its side, not on its grip: the lock is not left standing in the floor
    for _, s2 in ipairs({ 1, -1 }) do
        s.GetRight = function() return w.E.Vector(0, 0, s2) end
        s.GetUp = function() return w.E.Vector(0, s2, 0) end
        w.cl.groups = {}
        s:DrawWorldModel()
        m = handLock()
        T.near(m:Col(3).z, 0, 1e-9, "on its side: the shackle flat")
        T.near(m:Col(2).z, 0, 1e-9, "on its side: the crossbar flat")
    end
end)

T.test("lock: in first person the hands and the lock are drawn, and the engine is told not to draw the tool gun", function()
    local w = world()
    local E = w.E
    local ply = w.cl:player("Me")
    ply:SetPos(E.Vector(0, 0, 0))
    local hands = { drawn = 0, IsValid = function() return true end }
    hands.DrawModel = function() hands.drawn = hands.drawn + 1 end
    ply.GetHands = function() return hands end
    -- a view model has a player's hand bones
    local vm = { IsValid = function() return true end, SetupBones = function() end,
                 LookupBone = function(_, b) return ply:LookupBone(b) end,
                 GetBoneMatrix = function(_, b) return ply:GetBoneMatrix(b) end }
    local s = swep(ply)
    w.cl.groups = {}
    T.eq(s:PreDrawViewModel(vm, s, ply), true, "the view model's own drawing is stopped")
    T.ok(handLock(), "the lock is drawn")
    T.eq(hands.drawn, 1, "and the hands, once")
    -- an addon that draws its own hands is still asked
    E.hook.Add("PreDrawPlayerHands", "test", function() return true end)
    s:PreDrawViewModel(vm, s, ply)
    T.eq(hands.drawn, 1, "PreDrawPlayerHands can take them over")
    E.hook.Remove("PreDrawPlayerHands", "test")
end)
