--[[--------------------------------------------------------------------------
    tools/hud/dump.lua: the HUD's draw calls, as JSON, from the real client files.

        bmx-luajit tools/hud/dump.lua <scene> <width> <height> > scene.json

    Boots the client in the test shim, sets the scene up through the same doors the game
    uses (the console command, the net messages) and records one HUDPaint
    (tests/lib/hud.lua). render.py runs this and paints the calls; see it for the list.
----------------------------------------------------------------------------]]
local here = (arg[0] or ""):match("^(.*)/[^/]*$") or "."
package.path = here .. "/../../tests/?.lua;" .. package.path
local gmod = require("lib.gmod")
gmod.ROOT = here .. "/../.."
local F, H = require("lib.fixture"), require("lib.hud")

local scene, sw, sh = arg[1], tonumber(arg[2]), tonumber(arg[3])
local sv, world = F.server()
local cl = F.client(world)
local E = cl.env
local me = cl:player("Rider")
cl.localPlayer = me
E.input = E.input or { GetKeyName = function() return "o" end }
H.Screen(cl, sw, sh)

-- What the server sends a rider (entities/bmx_base/init.lua, sv_combo.lua), delivered.
local function send(name, write)
    sv.env.net.Start(name)
    write(sv.env.net)
    sv.env.net.Send(me)
    cl:deliver(world.wire[#world.wire])
end
local function tricks(list)
    send("bmx_tricks", function(net)
        local total = 0
        net.WriteUInt(#list, 3)
        for _, t in ipairs(list) do
            net.WriteString(t[1]) net.WriteUInt(t[3] or 1, 4) net.WriteUInt(t[2], 16)
            total = total + t[2]
        end
        net.WriteUInt(total, 20)
    end)
end
local function combo(state, n, value, bonus, names)
    send("bmx_combo", function(net)
        net.WriteUInt(state, 2) net.WriteUInt(n, 8) net.WriteUInt(value, 20) net.WriteUInt(bonus, 22)
        net.WriteUInt(#names, 3)
        for _, s in ipairs(names) do net.WriteString(s) end
    end)
end
local function wait(s) world.time = world.time + s end

local LINE = { "Backflip", "Crank Grind", "Wheelie", "Tailwhip to Barspin", "Superman", "2x 360" }
local kind, id, pg = scene:match("^(%a+):([%w_]+):?(%d*)$")
if kind == "guide" then
    world.globals.BMXAutoRider = true
    cl:command("bmx_guide", me, id)
    for _ = 2, tonumber(pg) or 1 do E.hook.Run("PlayerButtonDown", me, 91) end
elseif scene == "glyphs" then
    -- Each glyph on its own, big: what a chip shows at 21 pixels.
    cl.env.bmxGlyphs = true
elseif scene == "open" then
    combo(0, 6, 4350, 0, LINE)
    tricks({ { "360", 500, 2 } })
    wait(0.5)
elseif scene == "start" then
    combo(0, 2, 900, 0, { "Backflip", "Air Time" })
    tricks({ { "Backflip", 500 }, { "Air Time", 400 } })
    wait(0.05)
elseif scene == "clock" then
    combo(0, 12, 41250, 0, { "Switch Double Varial Heelflip", "Crooked Grind", "Nose Manual", "Bigspin Hardflip", "Method", "Revert" })
    send("bmx_combo_clock", function(net) net.WriteBool(true) net.WriteUInt(80, 10) net.WriteUInt(80, 10) end)
    wait(0.45)
elseif scene == "landed" then
    combo(0, 6, 4350, 0, LINE) wait(1)
    combo(1, 6, 4350, 21750, LINE) wait(0.5)
elseif scene == "bailed" then
    combo(0, 6, 4350, 0, LINE) wait(1)
    combo(2, 6, 4350, 0, LINE) wait(0.55)
else
    error("no such scene: " .. tostring(scene))
end

local calls = H.Frame(cl)
if E.bmxGlyphs then
    calls = {}
    local names = { "spin", "flip", "grind", "manual", "grab", "air", "landed", "bailed" }
    for i, name in ipairs(names) do
        for _, p in ipairs(E.BMX.TrickHUD.Glyphs[name]) do
            local v = {}
            for k = 1, #p, 2 do v[#v + 1] = { (i - 0.5) * sw / #names + p[k] * sw / 22, sh / 2 + p[k + 1] * sw / 22 } end
            calls[#calls + 1] = { op = "poly", v = v, col = { 18, 20, 25, 255 } }
        end
        calls[#calls + 1] = { op = "text", text = name, font = "BMX.Chip", x = (i - 0.5) * sw / #names - 20, y = sh - 30,
            w = 60, h = 22, col = { 18, 20, 25, 255 } }
    end
end
local function json(v)
    if type(v) == "number" then return string.format("%.3f", v) end
    if type(v) == "string" then return '"' .. v:gsub('[\\"]', "\\%0") .. '"' end
    if type(v) == "boolean" then return tostring(v) end
    local out = {}
    if #v > 0 then
        for i, x in ipairs(v) do out[i] = json(x) end
        return "[" .. table.concat(out, ",") .. "]"
    end
    for k, x in pairs(v) do out[#out + 1] = '"' .. k .. '":' .. json(x) end
    return "{" .. table.concat(out, ",") .. "}"
end
io.write(json({ w = sw, h = sh, fonts = cl.fonts, calls = #calls > 0 and calls or nil }), "\n")
