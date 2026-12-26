--[[--------------------------------------------------------------------------
    bmx/sh_guide.lua

    WHAT THE GUIDE SAYS: the controls and the tricks of ONE vehicle, as data.

        BMX.ControlsFor(def, opts)   rows of { text, input }: its input map's own
                                     labels, then getting on, going backward, and
                                     auto ride where the server has one
        BMX.GuideLines(def, opts)    the whole guide: the controls, then the tricks
                                     it can do (BMX.TricksFor), under { header } rows

    The guide used to list every trick in the registry under the BMX's riding keys,
    whatever you sat on: 107 lines, 1,966 px of them, 93 tricks on a penny-farthing
    that can do none. Both halves are read off the registries now (the input maps in
    sh_vehicles.lua, the tricks in sh_tricks.lua), so a vehicle or a trick somebody
    registers is in the guide with nothing to add here.

    cl_tricks.lua lays it out and draws it. This file is pure, so the suite can ask
    any vehicle what it says.
----------------------------------------------------------------------------]]

BMX = BMX or {}

-- The keys the way the trick list writes them. The game's default binds: somebody who
-- has moved a key knows it, and the tricks' own lines name the same ones.
local KEYS = {
    [IN_FORWARD] = "W", [IN_BACK] = "S", [IN_MOVELEFT] = "A", [IN_MOVERIGHT] = "D",
    [IN_SPEED] = "SHIFT", [IN_DUCK] = "CTRL", [IN_WALK] = "ALT", [IN_JUMP] = "SPACE",
    [IN_ATTACK] = "LMB", [IN_ATTACK2] = "RMB", [IN_RELOAD] = "R", [IN_USE] = "E",
}

-- The order a rider learns them in. An action of a map that is not named here comes
-- after these, by its name.
local ORDER = { "forward", "back", "left", "right", "sprint", "clutch", "hop", "jump",
                "weightBack", "grab", "brakeFront", "swap", "tuck", "crouch", "bar", "alt",
                "shiftUp", "shiftDown" }
local RANK = {}
for i, name in ipairs(ORDER) do RANK[name] = i end

-- What a key needs said about it beyond its name.
local HOW = { hop = "hold %s, then let go", tuck = "%s (turns faster in the air)" }

local function hasContext(a, ctx)
    for _, c in ipairs(a and a.ctx or {}) do if c == ctx then return true end end
    return false
end

-- WHAT A LABEL OF A SHARED MAP MEANS ON THIS VEHICLE. The motorcycles, the moped and the
-- e-moto ride on the bike's map or one made from it, whose words are a bicycle's. Returns
-- the text to show, or nil for a key that does nothing here.
local MOTOR = { throttle = true, engine = true }
local function labelFor(def, name, text)
    if text:find("(reserved)", 1, true) then return nil end      -- a key kept for later
    local motor = def.drive and MOTOR[def.drive.kind]
    if motor and name == "sprint" then return nil end            -- no legs to sprint with
    if motor and name == "forward" then
        text = text:gsub("^Pedal", def.drive.pedalStart and "Pedal it off, then throttle" or "Throttle")
    end
    if def.bell == "horn" then text = text:gsub("^Bell", "Horn") end
    return text
end

-- Who can be taken backwards from a standstill with S: everything that is pedalled.
local PEDALLED = { pedal = true, coaster = true, fixed = true, assist = true, ["front-direct"] = true }

local function gettingOn(def, rows)
    local function add(text, input) rows[#rows + 1] = { text = text, input = input } end
    if def.worn then
        add("Put them on", "spawn them from /bike, then hold them like a weapon")
        add("Take them off", "switch to another weapon")
        return
    end
    add("Get on, get off", "E")
    local seats = def.seats or {}
    if seats.pegs or seats.rider then add("Ride with somebody", "E on the back while they ride it") end
    if def.family == "board" then
        add("Carry it", "bmx_pickup_board in the console, looking at it; LMB puts it down")
    end
end

-- `opts.autoride`: the key's name, or true for no key, where the server has an auto rider.
function BMX.ControlsFor(def, opts)
    local rows = {}
    local map = def and (BMX.InputMaps[def.input or "bike"] or BMX.InputMaps.bike)
    if not map then return rows end

    local names = {}
    for name in pairs(map.actions) do names[#names + 1] = name end
    table.sort(names, function(a, b)
        local ra, rb = RANK[a] or math.huge, RANK[b] or math.huge
        if ra ~= rb then return ra < rb end
        return a < b
    end)
    for _, name in ipairs(names) do
        local a = map.actions[name]
        local text, key = labelFor(def, name, a.label or name), a.key and KEYS[a.key]
        if text and not key then
            -- A button the client reads ([ ] and the wheel) is named in its label's brackets.
            local t, k = text:match("^(.-)%s*%((.+)%)$")
            text, key = t or text, k or "?"
        end
        if text then
            if HOW[name] then key = string.format(HOW[name], key) end
            rows[#rows + 1] = { text = text, input = key, action = name }
        end
    end
    -- The one chord on the ground that no single key says.
    if hasContext(map.actions.brakeFront, "ground") and map.actions.tuck then
        rows[#rows + 1] = { text = "Lean over the bars", input = "CTRL + LMB (or LMB alone: bmx_lmb_mode lean)" }
    end

    local kind = def.drive and def.drive.kind or "pedal"
    if PEDALLED[kind] then
        rows[#rows + 1] = { text = "Go backward", input = "hold S once you have stopped" }
    elseif def.balance == "board" then
        rows[#rows + 1] = { text = "Go backward", input = "stop, then tap S: a kick-turn, and you push off the other way" }
    elseif def.family == "moto" or def.family == "scooter" then
        rows[#rows + 1] = { text = "Go backward", input = "it has no reverse: turn round, or get off" }
    elseif def.worn then
        rows[#rows + 1] = { text = "Go backward", input = "no reverse: turn round with the mouse" }
    end
    gettingOn(def, rows)
    local auto = opts and opts.autoride
    if auto and not def.worn then
        -- (`say` is what `input` was made of, for a language to make it of: BMX.GuideText)
        local say = auto == true and { "bmx_autoride in the console (any ride key takes it back)" }
            or { "%s (any ride key takes it back)", auto }
        rows[#rows + 1] = { text = "Auto ride", input = string.format(say[1], say[2]), say = say }
    end
    return rows
end

-- The tricks' headings, and which tricks go under each.
local SECTIONS = {
    { "Flips and spins", function(t) return t.kind == "spin" or (t.kind == "custom" and (t.look == "flip" or t.look == "spin")) end },
    { "Frame and bars",  function(t) return t.kind == "part" end },
    { "Style in the air", function(t) return t.kind == "pose" end },
    { "On the ground",   function(t) return t.kind == "ground" or (t.kind == "custom" and t.look == "manual") end },
    { "Grinds",          function(t) return t.kind == "grind" end },
    { "Other",           function() return true end },
}

-- A row's two halves as they are shown, in the player's own language. The rows themselves
-- are English, like the registries they are read from; a trick's row has its `id`.
function BMX.GuideText(row)
    if row.header then return BMX.L(row.header) end
    return row.id and BMX.TrickText(row.text) or BMX.L(row.text),
        row.say and BMX.L(row.say[1], row.say[2]) or BMX.L(row.input)
end

-- Rows of { text, input, id } with { header = "..." } between the sections.
function BMX.GuideLines(def, opts)
    local out = { { header = "Riding" } }
    for _, r in ipairs(BMX.ControlsFor(def, opts)) do out[#out + 1] = r end
    local tricks, placed = BMX.TricksFor(def), {}
    for _, sec in ipairs(SECTIONS) do
        local headed = false
        for _, t in ipairs(tricks) do
            if not placed[t.id] and sec[2](t) then
                placed[t.id] = true
                if not headed then out[#out + 1] = { header = sec[1] } headed = true end
                out[#out + 1] = { text = t.name, input = BMX.TrickInputFor(def, t), id = t.id }
            end
        end
    end
    if #tricks == 0 then
        out[#out + 1] = { header = "Tricks" }
        out[#out + 1] = { text = "None", input = "this one is for riding, not for tricks" }
    end
    return out
end
