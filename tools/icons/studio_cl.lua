--[[--------------------------------------------------------------------------
    tools/icons/studio_cl.lua -- the icon studio, client half (NOT shipped). Pushed
    to the rendering client by studio_sv.lua; see tools/icons/README.md.

    It draws ONE entity, alone, into a render target, through the entity's own Draw:
    the picture is the thing the player will spawn, not an illustration of it. It is
    drawn twice, on black and on white, and compose.py takes the difference as the
    matte, so the icon has clean edges whatever the item's colours are.

    Things with no entity of their own (the skates, the lock) are drawn below by the
    functions that draw them in the game.
----------------------------------------------------------------------------]]
local SZ = 512
local rt = GetRenderTargetEx("bmxstudio_rt3", SZ, SZ, RT_SIZE_LITERAL, MATERIAL_RT_DEPTH_SEPARATE,
    bit.bor(4, 8), 0, IMAGE_FORMAT_RGBA8888)
STUDIOCL = { cams = {} }      -- fresh on every push: a camera is only good for one run
local C = STUDIOCL

local function send(name, data, after)
    local n = math.ceil(#data / 60000)
    for i = 1, n do
        timer.Simple(i * 0.12, function()
            local s = data:sub((i - 1) * 60000 + 1, i * 60000)
            net.Start("bmxstudio_img")
            net.WriteString(name) net.WriteUInt(i, 16) net.WriteUInt(n, 16)
            net.WriteUInt(#s, 32) net.WriteData(s, #s)
            net.SendToServer()
        end)
    end
    timer.Simple(n * 0.12 + 0.1, after)
end

local function done(msg)
    net.Start("bmxstudio_done") net.WriteString(msg or "") net.SendToServer()
end

-- Things with no entity of their own, drawn the way the game draws them.
local CUSTOM = {}
CUSTOM.weapon_bmx_skates = {
    -- the pair side by side, the left a little ahead, standing on the stage: drawn by
    -- the function that draws them on a skater's feet (cl_skates.lua S.DrawBoots), so
    -- the picture is the built skate model
    mins = Vector(-8, -8, 0), maxs = Vector(11, 8, 13),
    -- the model is built a slice a frame: the warm-up waits for it
    ready = function() return BMX.Skates.Model() ~= nil end,
    draw = function(o)
        local SK = BMX.Skates
        local radius = BMX.ConfigFor(BMX.Vehicles[SK.ID]).Wheel.radius
        -- BootFrame stands the wheels 2 * radius - 0.4 under the sole
        local up = 2 * radius - 0.4
        SK.DrawBoots(nil, {
            { sole = o + Vector(2.5, 4.5, up), side = 1 },
            { sole = o + Vector(-1, -4.5, up), side = -1 },
        }, 0, radius, 0, false)
    end,
}
CUSTOM.weapon_bmx_lock = {
    -- standing on its crossbar: the model and the drawing a locked bike and the hand have
    -- (bmx/cl_lock.lua), so the picture is that lock
    mins = Vector(-1, -5, 0), maxs = Vector(1, 5, 11.7),
    ready = function() return BMX.LockModel() ~= nil end,
    draw = function(o)
        BMX.DrawLockAt(o + Vector(0, 0, 0.8), Vector(0, 1, 0), Vector(0, 0, 1), nil, 0)
    end,
}

local VEHDIR = Vector(0.42, -1, 0.32)      -- the right-hand side, a little from the front
local PARKDIR = Vector(-0.85, -0.7, 0.75)  -- in front of the ramp face, from above

-- Their own camera directions (entity-local): the leaderboard is a plate stood on its
-- edge with the sign on its local +z, so it is shot from in front of that.
local DIRS = {
    weapon_bmx_skates = Vector(0.3, -1, 0.5),
    weapon_bmx_lock = Vector(0.86, -0.52, 0.27),   -- across the U, not along it
    bmx_leaderboard = Vector(-0.2, -0.35, 1),
    -- the rack's cradles run along its local y: seen from the side they stand apart
    bmx_bike_rack = Vector(-1, -0.4, 0.6),
}

local function camFor(center, radius, dir, fov)
    dir = dir:GetNormalized()
    local dist = radius / math.sin(math.rad(fov / 2)) * 1.02
    return center + dir * dist, (-dir):Angle()
end

local function shoot(class, group, ent, stage, gmins, gmaxs)
    local custom = CUSTOM[class]
    local mins, maxs, origin, toWorldDir
    if custom then
        mins, maxs, origin = custom.mins, custom.maxs, stage
        toWorldDir = function(v) return v end
    else
        mins, maxs = ent:GetRenderBounds()
        if gmins and gmaxs and gmaxs ~= gmins then mins, maxs = gmins, gmaxs end
        -- signs only draw their face to a reader in range: the camera is the reader here
        if ent.ReadRange then ent.ReadRange = 1e6 end
        origin = ent:GetPos()
        toWorldDir = function(v) return ent:LocalToWorld(v) - ent:GetPos() end
    end
    local fov = 30
    local pos, ang
    if group ~= "" and C.cams[group] then
        pos, ang = C.cams[group][1], C.cams[group][2]
    else
        local localCenter = (mins + maxs) / 2
        local center = custom and (origin + localCenter) or ent:LocalToWorld(localCenter)
        local radius = (maxs - mins):Length() / 2
        local isPark = class:find("^bmx_park_") ~= nil
        pos, ang = camFor(center, radius, toWorldDir(DIRS[class] or (isPark and PARKDIR or VEHDIR)), fov)
        if group ~= "" then C.cams[group] = { pos, ang } end
    end
    local shots = {}
    local lod = GetConVar("bmx_lod_scale")
    local oldLod = lod and lod:GetString()
    if lod then RunConsoleCommand("bmx_lod_scale", "0") end
    local frames = 0
    local function drawIt()
        if custom then return custom.draw(stage) end
        -- the drawing kit caches its shapes on the entity being drawn
        if BMX.DrawKit and BMX.DrawKit.begin then BMX.DrawKit.begin(ent) end
        ent:Draw(STUDIO_RENDER)
    end
    hook.Add("PostRender", "bmxstudio", function()
        frames = frames + 1
        if not custom and not IsValid(ent) then hook.Remove("PostRender", "bmxstudio") return done(class .. ": gone") end
        -- WARM UP: the bike eases its lean, bars and pose toward the networked state a
        -- frame at a time, so it is drawn (off screen) until it has stopped moving.
        -- ...and until a vehicle's built model is ready (BMX.BikeModelFor advances the
        -- build a few ms a frame), or the picture would be the simple stand-in.
        local building = not custom and IsValid(ent) and ent.Cfg and BMX.BikeModelFor
            and ent:Bike().look ~= nil and BMX.BikeModelFor(ent) == nil and frames < 3000
        if frames < 45 or building or (custom and custom.ready and not custom.ready() and frames < 1500) then
            render.PushRenderTarget(rt)
            cam.Start3D(pos, ang, fov, 0, 0, SZ, SZ, 2, 20000)
            pcall(drawIt)
            cam.End3D()
            render.PopRenderTarget()
            return
        end
        hook.Remove("PostRender", "bmxstudio")
        local err
        render.PushRenderTarget(rt)
        for _, bg in ipairs({ { "k", 0 }, { "w", 255 } }) do
            render.Clear(bg[2], bg[2], bg[2], 255, true, true)
            cam.Start3D(pos, ang, fov, 0, 0, SZ, SZ, 2, 20000)
            local ok, e = pcall(drawIt)
            if not ok then err = tostring(e) end
            cam.End3D()
            shots[bg[1]] = render.Capture({ format = "png", x = 0, y = 0, w = SZ, h = SZ, alpha = false })
        end
        render.PopRenderTarget()
        if lod then RunConsoleCommand("bmx_lod_scale", oldLod) end
        send(class .. "_k", shots.k, function()
            send(class .. "_w", shots.w, function() done(err and (class .. ": " .. err) or nil) end)
        end)
    end)
end

net.Receive("bmxstudio_shoot", function()
    local class, group, idx, stage = net.ReadString(), net.ReadString(), net.ReadUInt(16), net.ReadVector()
    local gmins, gmaxs = net.ReadVector(), net.ReadVector()
    local tries = 0
    local function attempt()
        local ent = Entity(idx)
        if CUSTOM[class] then return shoot(class, group, nil, stage) end
        if IsValid(ent) then
            -- one more beat so Think has built whatever the entity builds
            return timer.Simple(1.2, function()
                if IsValid(ent) then shoot(class, group, ent, stage, gmins, gmaxs) else done(class .. ": gone") end
            end)
        end
        tries = tries + 1
        if tries > 40 then return done(class .. ": never arrived (" .. idx .. ")") end
        timer.Simple(0.1, attempt)
    end
    attempt()
end)
print("[studio] client ready")
