-- THE LOOK-OVER, client half (tools/bench/sp.sh look). Takes the pictures the server half
-- (look_sv.lua) asks for: the whole screen with its HUD, to data/look/<name>.jpg, through
-- the player's own view or a camera of ours. Client Lua errors go to data/look/errors.txt.
LOOK = LOOK or {}
local L = LOOK
file.CreateDir("look")
L.queue, L.cam = {}, nil

-- A picture of the screen in `delay` seconds.
function L.Shot(name, delay)
    L.queue[#L.queue + 1] = { name = name, at = RealTime() + (delay or 0) }
end

-- Look from `from` at `at` until L.Free(); an entity to look at moves the camera with it.
function L.From(from, at, fov, ent)
    L.cam = { from = from, at = at, fov = fov or 60, ent = ent }
    -- The first CalcView hook to answer wins, and while riding that is the addon's: every
    -- other one is set aside until L.Free(). (Ours is named like one of BMX's own and says it
    -- ran, or the addon's guard against other cameras, cl_view.lua, takes the frame back.)
    L.aside = L.aside or {}
    for id, fn in pairs(hook.GetTable().CalcView or {}) do
        if id ~= "BMX.LookCam" then L.aside[id] = fn hook.Remove("CalcView", id) end
    end
end
function L.Free()
    L.cam = nil
    for id, fn in pairs(L.aside or {}) do hook.Add("CalcView", id, fn) end
    L.aside = nil
end

hook.Add("CalcView", "BMX.LookCam", function()
    local c = L.cam
    if not c then return end
    local from, at = c.from, c.at
    if c.ent then
        if not IsValid(c.ent) then return end
        from, at = c.ent:LocalToWorld(from), c.ent:LocalToWorld(at)
    end
    if BMX and BMX.CameraRan then BMX.CameraRan() end
    return { origin = from, angles = (at - from):Angle(), fov = c.fov, drawviewer = true }
end)

-- (after the panels are drawn, so that menus are in the picture)
hook.Add("PostRenderVGUI", "look_shot", function()
    local now = RealTime()
    for i, s in ipairs(L.queue) do
        if now >= s.at then
            table.remove(L.queue, i)
            local data = render.Capture({ format = "jpeg", x = 0, y = 0, w = ScrW(), h = ScrH(), quality = 88 })
            if data then file.Write("look/" .. s.name .. ".jpg", data) end
            return                              -- one capture a frame
        end
    end
end)

hook.Add("OnLuaError", "look_errors", function(err)
    file.Append("look/errors.txt", "client: " .. tostring(err) .. "\n")
end)

net.Receive("look_code", function() RunString(net.ReadString(), "look") end)
file.Write("look/client.txt", "ready")
