--[[--------------------------------------------------------------------------
    Every spawn-menu entry has a picture (materials/entities/<class>.png).

    THE RULE. Nobody should have to pick a bike, a ramp or a weapon from its name
    alone: the Q menu shows each entry's icon, and an entry without one is the
    engine's grey placeholder, which is what all 101 of ours were until 2026-10-07.
    So a new vehicle, park shape or SWEP fails here until it ships a picture, and an
    icon whose entry is gone fails too, so the folder never fills with dead files.

    The icons are rendered from the real thing in game, not drawn by hand:
    tools/icons/README.md says how to shoot new ones.

    WHAT COUNTS AS AN ENTRY is what the menu lists: a SpawnableEntities row, a
    scripted entity with Spawnable = true, and a weapon with Spawnable = true. A
    hidden vehicle (the debug test cart) is none of those, and is checked to stay so.
----------------------------------------------------------------------------]]

local F = require("lib.fixture")
local gmod = require("lib.gmod")

local SIZE = 128
local DIR = gmod.ROOT .. "/materials/entities/"

local function entries()
    local sv = F.server()
    local out = {}
    for class in pairs(sv.lists.SpawnableEntities or {}) do out[class] = true end
    for class, t in pairs(sv.stored or {}) do
        if t.Spawnable then out[class] = true end
    end
    for class, t in pairs(sv.sweps or {}) do
        if t.Spawnable then out[class] = true end
    end
    return out, sv
end

-- width, height from a PNG's IHDR, or nil if it is not a PNG
local function pngSize(path)
    local fh = io.open(path, "rb")
    if not fh then return nil end
    local head = fh:read(24) or ""
    fh:close()
    if head:sub(1, 8) ~= "\137PNG\r\n\26\n" or head:sub(13, 16) ~= "IHDR" then return nil end
    local function u32(i)
        local a, b, c, d = head:byte(i, i + 3)
        return ((a * 256 + b) * 256 + c) * 256 + d
    end
    return u32(17), u32(21)
end

T.test("spawn icons: the menu has the entries this test expects to police", function()
    local list = entries()
    local n, park, sweps = 0, 0, 0
    for class in pairs(list) do
        n = n + 1
        if class:find("^bmx_park_") then park = park + 1 end
        if class:find("^weapon_") then sweps = sweps + 1 end
    end
    -- if these drop to nothing, the collection above broke, and the next test proves nothing
    T.ok(n >= 90, "found " .. n .. " entries")
    T.ok(park >= 60, "found " .. park .. " park pieces")
    T.ok(sweps >= 3, "found " .. sweps .. " weapons")
end)

T.test("spawn icons: every spawn-menu entry has a 128x128 PNG picture", function()
    local missing, bad = {}, {}
    for class in pairs(entries()) do
        local w, h = pngSize(DIR .. class .. ".png")
        if not w then missing[#missing + 1] = class
        elseif w ~= SIZE or h ~= SIZE then bad[#bad + 1] = class .. " (" .. w .. "x" .. h .. ")" end
    end
    table.sort(missing)
    table.sort(bad)
    T.eq(#missing, 0, "no picture (tools/icons/README.md): " .. table.concat(missing, ", "))
    T.eq(#bad, 0, "wrong size: " .. table.concat(bad, ", "))
end)

T.test("spawn icons: every icon belongs to an entry that is still in the menu", function()
    local list = entries()
    local stale = {}
    local p = io.popen('ls "' .. DIR .. '" 2>/dev/null')
    for name in p:lines() do
        local class = name:match("^(.+)%.png$")
        if not class or not list[class] then stale[#stale + 1] = name end
    end
    p:close()
    table.sort(stale)
    T.eq(#stale, 0, "icons for nothing: " .. table.concat(stale, ", "))
end)

T.test("spawn icons: a hidden vehicle (the test cart) is not in the menu at all", function()
    local list, sv = entries()
    local class = sv.env.BMX.ClassFor("testcart")
    T.ok(class, "the test cart is registered")
    T.ok(not list[class], class .. " must not be spawnable from the menu")
end)

-- Pictures still to shoot in game (tools/icons/pending.txt). Being on the list does not
-- excuse an entry from having a picture (above); a class that is no longer an entry must
-- come off it, or the upload scripts would refuse for ever.
T.test("spawn icons: every picture still to shoot belongs to an entry", function()
    local list, unknown = entries(), {}
    for line in io.lines(gmod.ROOT .. "/tools/icons/pending.txt") do
        local class = line:match("^%s*([%w_]+)%s*$")
        if class and not list[class] then unknown[#unknown + 1] = class end
    end
    T.eq(#unknown, 0, "in tools/icons/pending.txt but not in the menu: " .. table.concat(unknown, ", "))
end)

-- Two entries with one picture tell the player nothing. The Skateboard weapon is shot as
-- the skateboard it puts down, on purpose.
T.test("spawn icons: no two entries share a picture", function()
    local seen, same = {}, {}
    local SAME_ON_PURPOSE = { weapon_bmx_board = "bmx_skateboard" }
    for class in pairs(entries()) do
        local fh = io.open(DIR .. class .. ".png", "rb")
        if fh then
            local data = fh:read("*a")
            fh:close()
            local other = seen[data]
            if other and SAME_ON_PURPOSE[class] ~= other and SAME_ON_PURPOSE[other] ~= class then
                same[#same + 1] = class .. " = " .. other
            end
            seen[data] = class
        end
    end
    T.eq(#same, 0, "the same picture twice: " .. table.concat(same, ", "))
end)

-- The weapon selector is a pick list as well: a weapon with no picture of its own is a
-- stock icon there (cl_weapons.lua).
T.test("weapon selector: every BMX weapon draws its own picture, whole, inside its box", function()
    local _, sv = entries()
    local cl = F.client(sv.world)
    local n = 0
    for class, t in pairs(sv.sweps) do
        if t.Spawnable then
            n = n + 1
            local S = cl.sweps[class]
            T.ok(S and S.DrawWeaponSelection, class .. " has no picture in the weapon selector (cl_weapons.lua)")
            local told
            local w = setmetatable({ PrintWeaponInfo = function() told = true end }, { __index = S })
            for _, box in ipairs({ { 252, 180 }, { 120, 200 }, { 400, 90 } }) do
                cl.pictures = {}
                w:DrawWeaponSelection(100, 50, box[1], box[2], 200)
                local p = cl.pictures[1]
                T.eq(#cl.pictures, 1, class .. ": one picture")
                T.eq(p.mat, "entities/" .. class .. ".png", class .. ": its own")
                T.ok(pngSize(gmod.ROOT .. "/materials/" .. p.mat), p.mat .. " is there")
                T.eq(p.w, p.h, class .. ": square")
                T.ok(p.x >= 100 and p.x + p.w <= 100 + box[1] and p.y >= 50 and p.y + p.h <= 50 + box[2] * 0.8,
                    class .. ": inside the box, clear of the name under it")
            end
            T.ok(told, class .. ": the box with its instructions is still drawn")
        end
    end
    T.ok(n >= 3, "found " .. n .. " weapons")
end)

T.test("weapon selector: opening it reads no file", function()
    local _, sv = entries()
    local cl = F.client(sv.world)
    local read = 0
    local material = cl.env.Material
    cl.env.Material = function(...) read = read + 1 return material(...) end
    for _, S in pairs(cl.sweps) do if S.DrawWeaponSelection then S.DrawWeaponSelection(S, 0, 0, 200, 150, 255) end end
    T.eq(read, 0, "the pictures were read as the weapons loaded")
end)
