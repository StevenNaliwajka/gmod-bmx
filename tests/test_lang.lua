--[[--------------------------------------------------------------------------
    The player's own language (sh_lang.lua, lang/zh_cn.lua).

    ALL OF THE ADDON IS SHOWN (lib/langtour.lua: every window, page, guide, HUD line and
    message of the client) in English, in a made-up language and in Chinese, and the three
    are held against each other. The made-up one marks every letter it is asked for, so
    a letter without a mark on it is text that never went through BMX.L; taken off again,
    what is left has to be the English, letter for letter. What no tour can reach (the
    server's refusals) is read out of the source, as Lua and not as lines.
----------------------------------------------------------------------------]]

local F = require("lib.fixture")
local gmod = require("lib.gmod")
local Tour = require("lib.langtour")
local Read = require("lib.luaread")

local CODE = "zh-cn"

-- WHAT IS LEFT IN ENGLISH ON PURPOSE. Everything else the addon shows has a Chinese line.
local KEPT = {}
local function keep(why, list) for _, k in ipairs(list) do KEPT[k] = why end end
keep("the name of the thing", { "BMX", "BMX Cruiser", "English", "简体中文 (zh-CN)" })
keep("a key's name", { "W", "A", "S", "D", "R", "E", "ALT", "CTRL", "SHIFT", "SPACE", "LMB", "RMB" })
keep("a unit, written so in Chinese too", { "km/h", "u/s", "%d mph" })
keep("riders say it in English", { "SWITCH", "FAKIE", "NOLLIE", "Nollie", "Manual / 360", "MANUAL  W / S", "NOSE MANUAL  W / S" })
-- (A trick's name with no Chinese line is a name riders say in English: the list is zh_cn.lua's own.)
local function kept(key) return KEPT[key] or key:match("^trick::") end

--------------------------------------------------------------------------
-- The made-up language: a mark after every letter, placeholders left alone.
--------------------------------------------------------------------------
local MARK = "\204\129"
local function marked(key)
    key = key:gsub("^%l+::", "")
    local out, i = {}, 1
    while i <= #key do
        local a, b = key:find("^%%[%+%-]?%d?%d?%.?%d?[sdf%%]", i)
        if a then out[#out + 1] = key:sub(a, b) i = b + 1
        else
            local c = key:sub(i, i)
            out[#out + 1] = c:match("%a") and c .. MARK or c
            i = i + 1
        end
    end
    return table.concat(out)
end
local function unmark(s) return (s:gsub(MARK, "")) end
-- The letters with no mark, joined; "" when there are none.
local function bare(s) return (s:gsub("%a" .. MARK, ""):gsub("[^%a]", "")) end

local function speak(cl, code) cl.env.GetConVar("bmx_language"):SetString(code) end

-- The tours, each made once: they boot two realms and show some five thousand texts.
local tours = {}
local function tour(which)
    if not tours[which] then
        local t = { asked = {} }
        t.seen, t.cl = Tour(function(cl)
            cl.env.BMX.AddLanguage("xx", "Marked", setmetatable({}, { __index = function(_, k)
                if type(k) ~= "string" then return nil end
                t.asked[k] = true
                return marked(k)
            end }))
            speak(cl, which)
        end)
        tours[which] = t
    end
    return tours[which]
end

--------------------------------------------------------------------------
-- What the source hands to L and Tell
--------------------------------------------------------------------------
-- Which argument of each is the text. (tell, say, refuse: the files' own short names for Tell.)
local TEXT = { L = 1, LC = 2, T = 1, Tell = 2, TellAs = 3, TellAll = 1, LangPhrase = 2 }
local LOCAL = {
    ["bmx/sh_autoride.lua"] = { tell = 2 },
    ["bmx/sv_rental.lua"] = { refuse = 2 },
    ["weapons/weapon_bmx_lock/shared.lua"] = { say = 2 },
}

local sources
local function eachSource(fn)
    if not sources then
        sources = {}
        local p = io.popen('find "' .. gmod.ROOT .. '/lua" -name "*.lua" | sort')
        for path in p:lines() do
            local rel = path:gsub("^.*/lua/", "")
            -- Not the suite that runs on a server, the languages, or this file's own subject.
            if not rel:find("sv_test") and not rel:find("^bmx/lang/") and rel ~= "bmx/sh_lang.lua" then
                local fh = assert(io.open(path, "r"))
                local tokens = Read.Tokens(fh:read("*a"))
                fh:close()
                sources[#sources + 1] = { rel = rel, tokens = tokens, calls = Read.Calls(tokens) }
            end
        end
        p:close()
        T.ok(#sources > 100, "the source is there to read: " .. #sources)
    end
    for _, s in ipairs(sources) do fn(s.rel, s.tokens, s.calls) end
end

local function translates(name) return TEXT[name] ~= nil end

local written
local function writtenKeys()
    if written then return written end
    written = {}
    eachSource(function(rel, tokens, calls)
        for _, c in ipairs(calls) do
            local n = TEXT[c.last] or (LOCAL[rel] and LOCAL[rel][c.last])
            local arg = n and c.args[n]
            if arg then
                for _, s in ipairs(Read.Strings(tokens, arg[1], arg[2], translates)) do
                    if s.v:find("%a") or TEXT[c.last] then written[s.v] = written[s.v] or (rel .. ":" .. s.line) end
                end
            end
        end
    end)
    return written
end

-- Every English text the addon can show: what the tour asked for, what the source hands
-- over, and what the server says a family of vehicles is.
local function usedKeys()
    local used = {}
    for k in pairs(tour("xx").asked) do used[k] = "shown" end
    for k, at in pairs(writtenKeys()) do used[k] = used[k] or at end
    for _, fam in pairs(tour("xx").cl.env.BMX.Families) do used[fam.category:lower()] = "a family, in chat" end
    used["the server"] = "whose a lock is"
    used["Marked"] = nil
    return used
end

local function words(code) return tour("en").cl.env.BMX.Lang.Tables[code] end
local function sorted(t)
    local out = {}
    for k in pairs(t) do out[#out + 1] = k end
    table.sort(out)
    return out
end
local function none(list, msg)
    table.sort(list)
    T.eq(#list, 0, msg .. ":\n       " .. table.concat(list, "\n       ", 1, math.min(#list, 15)))
end

--------------------------------------------------------------------------
-- English is what it was
--------------------------------------------------------------------------
T.test("lang: everything shown in a made-up language is the English, letter for letter, marked", function()
    local en, xx = tour("en").seen, tour("xx").seen
    T.ok(#en > 4500, "the tour shows the addon: " .. #en .. " texts")
    T.eq(#xx, #en, "the same texts in the same order")
    local wrong = {}
    for i, a in ipairs(en) do
        local b = xx[i]
        if a.where ~= b.where or unmark(b.text) ~= a.text then
            wrong[#wrong + 1] = a.where .. ": " .. a.text .. "  /  " .. unmark(b.text)
        end
    end
    none(wrong, "texts that are not the same")
    T.eq(#tour("en").cl.errors + #tour("xx").cl.errors, 0, "no errors")
end)

T.test("lang: in English every row, vehicle, piece and trick is shown exactly as its registry has it", function()
    local t = tour("en")
    local B = t.cl.env.BMX
    local shown = {}
    for _, s in ipairs(t.seen) do shown[s.text] = true end
    local missing = {}
    local function want(text) if not shown[text] then missing[#missing + 1] = text end end
    for _, r in ipairs(B.Settings.List) do
        want(r.help)
        if r.kind == "bool" or r.kind == "int" or r.kind == "float" then want(r.label) end
        want("Put \"" .. r.label .. "\" back to its default (" .. (r.names and r.names[r.default]
            or B.Settings.ToConVar(r, r.default)) .. ").")
        for _, c in ipairs(r.choices or {}) do want(r.names and r.names[c] or c) end
    end
    for _, id in ipairs(B.GettableIDs()) do want(B.Bikes[id].printName) want(B.Bikes[id].description) end
    for _, id in ipairs(B.Park.Order) do
        want(B.Park.Shapes[id].name)
        for _, v in ipairs(B.Park.Shapes[id].variants or {}) do want(v) end
    end
    for _, p in ipairs(B.Palette) do want(p.name) end
    for _, id in ipairs(B.TrickOrder) do want(B.Tricks[id].name) end
    for _, line in ipairs({ "gear 4/8", "gear 3/5", "assist 2/3", "battery 63%", "battery inf", "5250 rpm", "km/h", "mph", "u/s",
            "combo x3   air 1.50s", "cadence", "BALANCE  A / D", "COMBO LANDED  +5,000", "BAILED", "2x Backflip",
            "REPLAY   chase   x1", "REPLAY   follow   paused x1", "O or any ride key takes the bars back",
            "O (any ride key takes it back)", "BMX: controls and tricks",
            "Up / Down: another vehicle     /guide closes",
            "[BMX] type /guide for the controls and tricks of what you are riding",
            "[BMX] replay: P pause, arrows scrub and change speed, 1-4 cameras, J to stop" }) do want(line) end
    none(missing, "not shown as written")
end)

--------------------------------------------------------------------------
-- Nothing is said past L
--------------------------------------------------------------------------
-- Drawn or shown with a letter in it that is nobody's to translate, and why.
local FREE = {
    { "^BMX$", "the addon's name" },
    { "^E$", "the key on the kiosk's button" },
    { "^x%d+$", "a multiplier" }, { "^[%d,]+  x%d+$", "a multiplier" },
    { "^%dx ", "a count before a trick's name" },
    { "^red$", "a value the player typed" }, { "%(red%)", "the same, as the default" },
    { "^#tool%.", "the engine looks it up" },
    { "BMX %- Change Server Settings", "a privilege's name, as the admin mod lists it" },
    { "^O ", "a key's name" },
    { "^%[BMX%]", "a chat line's tag, and the file, map or addon it names" },
    { "Tailwhip to Barspin$", "a made-up trick's name" }, { "Switch Kickflip$", "a made-up trick's name" },
}
T.test("lang: no text is drawn or put in a panel without going through L", function()
    local past = {}
    for _, s in ipairs(tour("xx").seen) do
        if bare(s.text) ~= "" then
            local plain, ok = unmark(s.text), false
            for _, f in ipairs(FREE) do ok = ok or plain:find(f[1]) ~= nil end
            if not ok then past[#past + 1] = s.where .. " (" .. tostring(s.kind) .. "): " .. plain end
        end
    end
    none(past, "shown, and not asked for in the player's language")
    -- Of a chat line only what it names is bare, never its words.
    for _, s in ipairs(tour("xx").seen) do
        if s.kind == "chat" then
            local rest = s.text:gsub("^%[BMX%] ", ""):gsub("%S+[%./_]%S+", ""):gsub("/guide", ""):gsub("nope", "")
            T.ok(#bare(rest) <= 1, "a chat line with words of its own: " .. unmark(s.text))
        end
    end
end)

-- What shows text, and which argument is the text.
local SINKS = {
    ChatPrint = 1, SetText = 1, SetTooltip = 1, SetTitle = 1, SetPlaceholderText = 1, SetLabel = 1, SimpleText = 1,
    SimpleTextOutlined = 1, DrawText = 1, AddOption = 1, AddChoice = 1, AddSheet = 1, Help = 1, ControlHelp = 1,
    CheckBox = 1, NumSlider = 1, Button = 1, AddText = "all", label = 1, flatButton = 2, AddNotify = 1, AddLegacy = 1,
}
-- file|text -> why it may be there bare.
local BARE = {
    ["bmx/cl_menu.lua|BMX"] = "the addon's name",
    ["bmx/cl_kiosk.lua|E"] = "the key's name, on the button",
    ["bmx/cl_replay.lua|  x"] = "the multiplier's sign",
    ["weapons/gmod_tool/stools/bmx_park.lua|#tool.bmx_park.desc"] = "the engine looks it up (BMX.LangPhrase)",
}
local TAG = "[BMX] "                         -- what a chat line begins with
local DEBUG = {                              -- whole files' worth of tuning output, which stays English
    ["bmx/cl_predict.lua"] = "the latency probe's numbers",
    ["bmx/cl_hud.lua"] = { from = "drawDebug", why = "the tuning overlay (bmx_debug)" },
}
T.test("lang: the source hands no words of its own to a panel, a draw call or the chat", function()
    local past, used = {}, {}
    eachSource(function(rel, tokens, calls)
        local quiet = DEBUG[rel]
        local from, to = quiet and 1 or math.huge, math.huge
        if type(quiet) == "table" then
            -- From that function to the one after it.
            for i, tok in ipairs(tokens) do
                if tok.v == quiet.from and tokens[i - 1].v == "function" then from = tok.line end
                if from ~= 1 and tok.line > from and tok.v == "hook" and to == math.huge then to = tok.line end
            end
            T.ok(from > 1 and to < math.huge, rel .. ": " .. quiet.from .. " is still there")
        end
        for _, c in ipairs(calls) do
            local which = SINKS[c.last]
            if which and not (c.line >= from and c.line <= to) then
                if c.last == "ChatPrint" then past[#past + 1] = rel .. ":" .. c.line .. " ChatPrint: BMX.Tell says it" end
                for n, arg in ipairs(c.args) do
                    if which == "all" or n == which then
                        for _, s in ipairs(Read.Strings(tokens, arg[1], arg[2], translates)) do
                            local key = rel .. "|" .. s.v
                            if BARE[key] then used[key] = true
                            elseif s.v:find("%a") and s.v ~= TAG and s.v ~= "/guide" and s.v:gsub("%%%.?%d*[sdf]", ""):find("%a") then
                                past[#past + 1] = rel .. ":" .. s.line .. " " .. c.name .. " \"" .. s.v .. "\""
                            end
                        end
                    end
                end
            end
        end
    end)
    none(past, "said in English whatever the player reads")
    for key, why in pairs(BARE) do T.ok(used[key], "the allowlist has one that is gone: " .. key .. " (" .. why .. ")") end
end)

T.test("lang: the reading of the source is not fooled, and does find a bare text", function()
    local src = table.concat({ '-- b:SetText("comment")', 'b:SetText(L("fine") .. ": " .. x)', "--[[ b:SetText('no') ]]",
        'b:SetText(function() return "a", "b" end, 2)', 'draw.SimpleText("one " ..', '    "two", "Font", x)' }, "\n")
    local tokens = Read.Tokens(src)
    local calls = {}
    for _, c in ipairs(Read.Calls(tokens)) do if SINKS[c.last] then calls[#calls + 1] = c end end
    T.eq(#calls, 3, "three calls, no comment")
    T.eq(#calls[2].args, 2, "a comma inside a function is not an argument's end")
    local function said(c) return Read.Strings(tokens, c.args[1][1], c.args[1][2], translates) end
    T.eq(#said(calls[1]), 1, "what L has is not counted") T.eq(said(calls[1])[1].v, ": ", "and the rest is")
    T.eq(said(calls[3])[1].v, "one two", "joined strings are one") T.eq(calls[3].line, 5, "with its line")
end)

--------------------------------------------------------------------------
-- The Chinese
--------------------------------------------------------------------------
T.test("lang zh-CN: every line's English is still a text of the addon's", function()
    local used, stale = usedKeys(), {}
    -- (a trick's name that is not a registered one, but is on the wire)
    used["trick::Air Time"] = "sv_tricks.lua"
    for key in pairs(words(CODE)) do if not used[key] then stale[#stale + 1] = key end end
    none(stale, "translated, and nowhere in the addon (did its English change?)")
end)

T.test("lang zh-CN: every text the addon shows has a line, or is on the list of those kept in English", function()
    local zh, missing, idle = words(CODE), {}, {}
    local used = usedKeys()
    for key, at in pairs(used) do
        if not zh[key] and not kept(key) and key:find("%a") then missing[#missing + 1] = key .. "   (" .. at .. ")" end
    end
    none(missing, "no Chinese for")
    for key in pairs(KEPT) do if not used[key] or zh[key] then idle[#idle + 1] = key end end
    none(idle, "kept in English, but gone or translated")
end)

T.test("lang zh-CN: placeholders, UTF-8, key names and commands are as the English has them", function()
    local Lang = tour("en").cl.env.BMX.Lang
    local bad = {}
    local function wrong(key, why) bad[#bad + 1] = why .. ": " .. key end
    local KEYS = { "SPACE", "SHIFT", "CTRL", "Ctrl", "ALT", "Alt", "LMB", "RMB" }
    for key, text in pairs(words(CODE)) do
        if type(text) ~= "string" or text == "" then wrong(key, "not a text")
        else
            local rest = text:gsub("[%z\1-\127]", ""):gsub("[\194-\223][\128-\191]", "")
                :gsub("[\225-\236\238\239][\128-\191][\128-\191]", ""):gsub("\224[\160-\191][\128-\191]", "")
                :gsub("\237[\128-\159][\128-\191]", ""):gsub("\240[\144-\191][\128-\191][\128-\191]", "")
            if rest ~= "" then wrong(key, "not UTF-8") end
            if text:find("%c") or text:find("^%s") or text:find("%s$") then wrong(key, "a stray space or control character") end
            if text == key then wrong(key, "the same as the English") end
            -- Only a text that is filled in has placeholders; a lone % in a help text is a %.
            local a, b = Lang.Placeholders(key), Lang.Placeholders(text)
            if (a and table.concat(a, ",")) ~= (b and table.concat(b, ",")) then wrong(key, "placeholders") end
            for _, spec in ipairs({ "%.%df", "%%%%" }) do
                for s in key:gmatch(spec) do if not text:find(s, 1, true) then wrong(key, "lost " .. s) end end
            end
            for _, k in ipairs(KEYS) do
                if key:find("%f[%w]" .. k .. "%f[%W]") and not text:find("%f[%w]" .. k .. "%f[%W]") then wrong(key, "lost the key " .. k) end
            end
            -- A letter on its own is a key too (A is a word as well: with a slash or a plus it is not).
            for k in key:gmatch("%f[%w]([WSDREOLZQJP])%f[^%w%-]") do
                if not text:find("%f[%w]" .. k .. "%f[%W]") then wrong(key, "lost the key " .. k) end
            end
            for num in key:gsub("%%%.?%d*[sdf]", ""):gmatch("%d[%d%.,/]*%d") do
                if not text:find(num, 1, true) then wrong(key, "lost the number " .. num) end
            end
            for _, pair in ipairs({ "A / D", "A/D", "W / S", "W + S", "S + A", "S + D", "W + A", "W + D", "[ ]" }) do
                if key:find(pair, 1, true) and not text:find(pair, 1, true) then wrong(key, "lost " .. pair) end
            end
            for name in key:gmatch("bmx_[%w_]+") do if not text:find(name, 1, true) then wrong(key, "lost " .. name) end end
            if key:find("/guide", 1, true) and not text:find("/guide", 1, true) then wrong(key, "lost /guide") end
            for q in key:gmatch("\"(BMX %- [^\"]+)\"") do if not text:find(q, 1, true) then wrong(key, "lost " .. q) end end
        end
    end
    none(bad, "wrong lines")
end)

-- An estimate, on the safe side: a Chinese character is one em, a Latin letter Arial's.
local H = require("lib.hud")
local function width(spec, text)
    local latin = text:gsub("[\194-\244][\128-\191]+", "")
    local _, wide = text:gsub("[\225-\239][\128-\191][\128-\191]", "")
    return (H.TextSize(spec, latin)) + math.ceil(wide * spec.size * H.EM)
end

T.test("lang zh-CN: it fits the buttons, the tabs, the HUD and the kiosk", function()
    local cl = tour("en").cl
    local B, zh = cl.env.BMX, words(CODE)
    local function say(key) return zh[key] or key end
    local over = {}
    local function fits(key, font, room, what)
        local w = width(type(font) == "string" and cl.fonts[font] or font, say(key))
        if w > room then over[#over + 1] = string.format("%s: %s is %d px in %d", what, say(key), w, room) end
    end
    for _, id in ipairs(B.GettableIDs()) do fits(B.Bikes[id].printName, "BMX.MenuItem", 300 - 92 - 8, "vehicle button") end
    for _, id in ipairs(B.Park.Order) do
        fits(B.Park.Shapes[id].name, "BMX.MenuItem", 170, "park row")
        fits(B.Park.Shapes[id].name, { size = 13 }, 84, "park tool tile")
        for _, v in ipairs(B.Park.Shapes[id].variants or {}) do fits(v, { size = 13 }, 84, "park tool tile") end
    end
    for _, key in ipairs({ "Auto ride", "Stop auto ride", "Controls" }) do fits(key, "BMX.MenuInfo", 112, "window button") end
    fits("Spawn", "BMX.MenuInfo", 72, "spawn button")
    fits("Reset", { size = 13 }, 44, "reset button")
    fits("pick something to spawn", "BMX.MenuInfo", 600 - 120 - 110 - 128 - 72, "the window's title")
    fits("BIKE RENTAL", "BMX.MenuTitle", 166 - 14 - 6, "the rental's title")
    local tabs = 0
    for _, sec in ipairs(B.Menu.Catalog()) do tabs = tabs + width({ size = 13 }, say(sec.title)) + 30 end
    T.ok(tabs < 560, "the tabs fit side by side: " .. tabs)
    -- The HUD's box is 250 wide; "stamina" begins 62 after "cadence", the battery ends at the right.
    fits("cadence", "BMX.Small", 58, "HUD") fits("clutch", "BMX.Small", 58, "HUD") fits("rpm", "BMX.Small", 58, "HUD")
    T.ok(14 + 62 + width(cl.fonts["BMX.Small"], say("stamina")) + 8 + width(cl.fonts["BMX.Small"], say("battery %d%%"):format(100))
        < 250 - 14, "stamina and the battery side by side")
    T.ok(width(cl.fonts["BMX.Small"], say("gear %d/%d"):format(5, 5)) < 90, "the gear beside the speed")
    -- The kiosk's header is its light box; the words on the button's panel are either side of it.
    local S = 0.05
    local head = B.BikeGeo.Kiosk.header.half * 2 / S
    fits("BIKE RENTAL", "BMX.KioskTitle", head, "kiosk") fits("FREE  -  press E", "BMX.KioskLine", head, "kiosk")
    fits("PRESS", "BMX.KioskLabel", 2 * (190 - 70), "kiosk") fits("TO RIDE", "BMX.KioskLabel", 2 * (194 - 70), "kiosk")
    -- A slider's or a switch's name has the room the longest English one has.
    local room = { label = 0, choice = 0 }
    for _, r in ipairs(B.Settings.List) do
        room.label = math.max(room.label, width({ size = 13 }, r.label))
    end
    for _, r in ipairs(B.Settings.List) do
        fits(r.label, { size = 13 }, room.label, "a setting's name")
        for _, c in ipairs(r.choices or {}) do fits(r.names and r.names[c] or c, { size = 13 }, 200, "a choice") end
    end
    none(over, "too wide")
end)

T.test("lang zh-CN: the guide of every vehicle keeps to its columns and its screen, and breaks no line badly", function()
    local cl = tour("en").cl
    local B = cl.env.BMX
    speak(cl, CODE)
    local measure = function(font, text) return width(cl.fonts[font], text) end
    local bad = {}
    local ids = B.VehicleIDs()
    ids[#ids + 1] = "skates"             -- (worn, so not among those the guide steps through)
    for _, screen in ipairs({ { 1920, 1080 }, { 1280, 720 }, { 1024, 768 } }) do
        for _, id in ipairs(ids) do
            local lay = B.GuideLayout(B.GuideLines(B.Vehicles[id], { autoride = "O" }), screen[1], screen[2], measure)
            T.ok(lay.x >= 0 and lay.y >= 0 and lay.x + lay.w <= screen[1] and lay.y + lay.h <= screen[2], id .. " is on the screen")
            T.ok(#lay.pages <= 5, id .. " is " .. #lay.pages .. " pages")
            for _, page in ipairs(lay.pages) do
                for _, it in ipairs(page) do
                    if measure(it.font, it.text) > it.w then bad[#bad + 1] = id .. ": " .. it.text .. " is wider than its column" end
                    for _, c in ipairs({ "，", "。", "；", "：", "）", "、" }) do
                        if it.text:sub(1, #c) == c then bad[#bad + 1] = id .. ": a line begins with " .. it.text end
                    end
                    if it.text:find("（$") then bad[#bad + 1] = id .. ": a line ends with an opening bracket" end
                end
            end
        end
    end
    speak(cl, "en")
    none(bad, "the guide")
end)

T.test("lang: a line breaks at its spaces, and between Chinese characters", function()
    local cl = tour("en").cl
    local B = cl.env.BMX
    local function pieces(s) return table.concat((B.Lang.Pieces(s)), "|") end
    T.eq(pieces("hold SPACE,  then let go"), "hold|SPACE,|then|let|go", "English, as ever")
    T.eq(pieces("空中 Alt + W（左腿），好。"), "空|中|Alt|+|W|（左|腿），|好。", "Chinese")
    T.eq(pieces("“甲”。"), "“甲”。", "brackets and a full stop stay with their word")
    -- and nothing is lost or added
    local measure = function(_, s) return #s end
    for _, text in pairs(words(CODE)) do
        local whole = table.concat(B.WrapText(text, "f", 12, measure)):gsub("%s", "")
        T.eq(whole, (text:gsub("%s", "")), "the same characters")
    end
end)

T.test("lang zh-CN: the addon in Chinese: no error, the registries still English, names and keys kept", function()
    local t = tour(CODE)
    local cl = t.cl
    local B = cl.env.BMX
    T.eq(#cl.errors, 0, "no errors: " .. table.concat(cl.errors, " | "))
    T.eq(#t.seen, #tour("en").seen, "as many texts")
    local all = {}
    for _, s in ipairs(t.seen) do all[s.text] = true end
    for _, want in ipairs({ "镜头距离", "公路车", "四分之一管", "后空翻", "2x 后空翻", "Kickflip", "Tailwhip to Barspin",
            "Switch Kickflip", "Somebody's Own Trick", "连招成功  +5,000", "第 1 / 2 页（左 / 右方向键）     上 / 下方向键：其他车辆     /guide 关闭",
            "[BMX] 输入 /guide 查看当前车辆的操作和动作" }) do
        if not want:find("^第") then T.ok(all[want], "shown: " .. want) end
    end
    T.eq(B.Settings.Get("bmx_cam_dist").label, "Camera distance", "the setting's row")
    T.eq(B.Bikes.road.printName, "Road Bike", "the vehicle")
    T.eq(B.Tricks.backflip.name, "Backflip", "the trick")
    T.eq(B.Park.Shapes.quarterpipe.name, "Quarter pipe", "the piece")
    T.eq(B.Menu.Catalog()[1].title, "Bikes", "the catalogue")
    T.eq(B.GuideLines(B.Bikes.stock)[1].header, "Riding", "the guide's rows")
    T.eq(cl.sweps.weapon_bmx_lock.PrintName, "Bike Lock", "the weapon")
    T.ok(cl.sweps.weapon_bmx_lock.Instructions:find("^Left click"), "and its instructions")
end)

--------------------------------------------------------------------------
-- Which language, and when
--------------------------------------------------------------------------
T.test("lang: the game's language, unless the setting names one; anything unknown is English", function()
    local _, world = F.server()
    world.convars.gmod_language = nil
    local cl = F.client(world)
    local B, L = cl.env.BMX, cl.env.BMX.Lang
    T.eq(L.Code, "en", "no gmod_language to read: English")
    local game = cl.env.CreateClientConVar("gmod_language", "en")
    local function now(g, own)
        game.value = g                       -- (the engine's own: no callback may come for it)
        cl.env.GetConVar("bmx_language"):SetString(own or "auto")
        for _, t in ipairs(cl.timers) do if t.name == "BMX.Lang" then t.fn() end end
        return L.Code, B.L("Camera distance")
    end
    local function eq(g, own, code, text, msg)
        local a, b = now(g, own)
        T.eq(a, code, msg) T.eq(b, text, msg)
    end
    eq("zh-CN", nil, "zh-cn", "镜头距离", "a Chinese game")
    eq("zh-CN", "en", "en", "Camera distance", "back to English")
    eq("en", "zh-cn", "zh-cn", "镜头距离", "Chinese in an English game")
    eq("de", nil, "en", "Camera distance", "a language there is no table for")
    eq("zh-TW", nil, "en", "Camera distance", "nor is this one that table")
    eq("en", "tlh", "en", "Camera distance", "a setting that names none")
    eq("en", "", "en", "Camera distance", "an empty one")
    T.eq(B.L("Somebody else's setting"), "Somebody else's setting", "a text with no line is itself")
    local row = B.Settings.Get("bmx_language")
    T.eq(row.scope, "client", "each player's own")
    for code in pairs(L.Tables) do T.eq(B.Settings.Coerce(row, code), code, code .. " can be picked") end
    B.AddLanguage("qq", "Another", { ["Reset"] = "Qqq" })
    T.eq(B.Settings.Coerce(row, "qq"), "qq", "and one that another addon brings")
    T.eq(B.Options.ChoiceName(row, "qq"), "Another", "by its own name")
end)

T.test("lang: a change shows in the HUD at once and in the spawn menu when it is next opened", function()
    local sv, world = F.server()
    local cl = F.client(world)
    local E = cl.env
    local B = E.BMX
    cl.localPlayer = cl:player("Rider")
    local ride = cl:clientEntity("bmx_base")
    B.LocalBike = function() return ride end
    local changes = 0
    E.hook.Add("BMX_LanguageChanged", "test", function(code) changes = changes + 1 T.eq(code, "zh-cn", "told which") end)
    local built, cleared = 0, 0
    local panel = { IsValid = function() return true end, ClearControls = function() cleared = cleared + 1 end }
    local text
    B.LangPanel(panel, function() built = built + 1 text = B.L("Reset") end)
    B.TrickHUD.Landed({ { name = "Backflip", count = 1, points = 100 } })
    B.GuideShow(true, "stock")
    local function frame() cl.texts = {} E.hook.Run("HUDPaint") return " | " .. table.concat(cl.texts, " | ") .. " | " end
    local before = frame()
    T.ok(before:find("cadence", 1, true) and before:find("Backflip", 1, true) and before:find("Bunny hop", 1, true), "in English")
    E.hook.Run("OnSpawnMenuOpen")
    T.eq(built, 1, "nothing changed: not built again")
    speak(cl, CODE)
    local after = frame()
    T.ok(after:find("踏频", 1, true) and not after:find("cadence", 1, true), "the HUD's words")
    T.ok(after:find("兔跳", 1, true), "the open guide")
    B.GuideShow(false)                           -- (which has every trick's name in it too)
    after = frame()
    T.ok(not after:find("兔跳", 1, true), "shut")
    T.ok(after:find("后空翻", 1, true) and not after:find("Backflip", 1, true), "a trick already on the screen")
    T.eq(cl.phrases["tool.bmx_park.left"], words(CODE)["Place the piece (aim at another piece to snap to its nearest side)"], "the toolgun's lines")
    T.eq(built, 1, "a page is not built while it is shut") 
    E.hook.Run("OnSpawnMenuOpen")
    T.eq(built, 2, "but when the menu opens") T.eq(cleared, 1, "in place of the old one") T.eq(text, "重置", "in Chinese")
    T.eq(changes, 1, "one change, told once")
    T.eq(#cl.errors, 0, "no errors")
end)

T.test("lang: a broken translation shows the English and never raises an error", function()
    local cl = F.client((select(2, F.server())))
    local E = cl.env
    local B = E.BMX
    B.AddLanguage("bad", "Bad", {
        ["battery %d%%"] = "%d %d %s %q", ["gear %d/%d"] = "%", ["air %.2fs"] = 7, ["combo x%d"] = {}, ["cadence"] = "",
        ["%.0f rpm"] = "%z", ["stamina"] = true, ["COMBO LANDED  +%s"] = "%d", ["type %s for the controls and tricks of what you are riding"] = "nothing here",
    })
    speak(cl, "bad")
    T.eq(B.Lang.Code, "bad", "in use")
    T.eq(B.L("battery %d%%", 50), "battery 50%", "too many placeholders")
    T.eq(B.L("gear %d/%d", 1, 2), "gear 1/2", "half a placeholder")
    T.eq(B.L("air %.2fs", 1.5), "air 1.50s", "a number for a text")
    T.eq(B.L("combo x%d", 2), "combo x2", "a table for one")
    T.eq(B.L("cadence"), "cadence", "nothing at all")
    T.eq(B.L("%.0f rpm", 5), "5 rpm", "an unknown placeholder")
    T.eq(B.L("COMBO LANDED  +%s", "5,000"), "COMBO LANDED  +5,000", "the wrong kind")
    T.eq(B.L("%d of them", "many"), "%d of them", "and English given the wrong value is shown as it stands")
    cl.localPlayer = cl:player("Rider")
    local ride = cl:clientEntity("bmx_dirtbike")
    ride:SetGear(1)
    B.LocalBike = function() return ride end
    B.TrickHUD.Combo({ state = 1, n = 2, base = 10, bonus = 10, names = { "Backflip" }, at = E.CurTime() })
    B.GuideShow(true, "dirtbike")
    E.hook.Run("HUDPaint")
    T.eq(#cl.errors, 0, "a frame of it: " .. table.concat(cl.errors, " | "))
end)

T.test("lang: a look-up makes nothing", function()
    local cl = tour("en").cl
    local L = cl.env.BMX.L
    speak(cl, CODE)
    local s
    for _ = 1, 100 do s = L("cadence") s = L("no such line") end
    collectgarbage() collectgarbage("stop")
    local before = collectgarbage("count")
    -- (a string each would be 100 kB; the little there is, is LuaJIT compiling this loop)
    for _ = 1, 2000 do s = L("cadence") s = L("no such line") end
    local grew = (collectgarbage("count") - before) * 1024
    collectgarbage("restart")
    speak(cl, "en")
    T.ok(s == "no such line" and grew < 8000, "4000 look-ups, bytes made: " .. grew)
end)

T.test("lang: a word with a context has its own line, and only that one", function()
    local cl = F.client((select(2, F.server())))
    local B = cl.env.BMX
    B.AddLanguage("yy", "Y", { ["Idle"] = "plain", ["trick::Idle"] = "the trick", ["Nothing"] = "plain" })
    speak(cl, "yy")
    T.eq(B.L("Idle"), "plain", "without") T.eq(B.LC("trick", "Idle"), "the trick", "with")
    T.eq(B.LC("trick", "Nothing"), "Nothing", "no line for that meaning: English, not the other meaning")
    T.eq(B.TrickText("3x Idle"), "3x the trick", "a count before a name")
    T.eq(B.TrickText("Idle to Idle"), "Idle to Idle", "a made-up name is left alone")
    T.eq(B.TrickLookOf("Idle"), B.Tricks.uni_idle.look, "and what kind it is asks the English")
end)

T.test("lang: another addon adds its words to a language that is there", function()
    local cl = F.client((select(2, F.server())))
    local B = cl.env.BMX
    speak(cl, CODE)
    B.AddLanguage(CODE, B.Lang.Names[CODE], { ["Leave the game"] = "离开游戏" })
    T.eq(B.L("Leave the game"), "离开游戏", "its own, at once")
    T.eq(B.L("Camera distance"), "镜头距离", "and ours are still there")
end)

--------------------------------------------------------------------------
-- What the server says
--------------------------------------------------------------------------
-- A server and two players whose games use a translation. Their ChatPrint is a C function,
-- as the game's is (the shim's own is Lua: to Tell, another addon's), and `said` has what
-- went through it.
local function talk()
    local sv, world = F.server()
    local function reader(nick)
        local p = sv:player(nick)
        p.said = {}
        p.ChatPrint = coroutine.wrap(function(_, s)          -- (which hands back a C function)
            while true do p.said[#p.said + 1] = s _, s = coroutine.yield() end
        end)
        p.BMXReadsTable = true
        return p
    end
    local t = { sv = sv, world = world, B = sv.env.BMX, ann = reader("Ann"), bo = reader("Bo") }
    t.cl = F.client(world)
    t.cl.localPlayer = t.cl:player("Me")
    -- What the last message says to somebody who reads `code`; nil for one that says nothing.
    function t.read(code, msg)
        speak(t.cl, code)
        t.cl.localPlayer._chat = nil
        for i = #world.wire, 1, -1 do                -- (not what the client itself said just now)
            if not msg and world.wire[i].to ~= "server" then msg = world.wire[i] end
        end
        t.cl:deliver(msg)
        return t.cl.localPlayer._chat and t.cl.localPlayer._chat[1]
    end
    return t
end

T.test("tell: one message, each reader's own language: a pattern, names, numbers and words of ours", function()
    local t = talk()
    t.B.Tell(t.ann, "look at the ground within %d units.", 400)
    T.eq(t.world.wire[#t.world.wire].name, "bmx_tell", "over the one message")
    T.eq(t.read("en"), "[BMX] look at the ground within 400 units.", "English")
    T.eq(t.read(CODE), "[BMX] 请看向 400 单位以内的地面。", "Chinese")
    t.B.Tell(t.ann, "%s are switched off on this server (bmx_allow_%s 0).", t.B.T("bikes"), "bikes")
    T.eq(t.read("en"), "[BMX] bikes are switched off on this server (bmx_allow_bikes 0).", "a word, in English")
    T.eq(t.read(CODE), "[BMX] 本服务器已停用自行车（bmx_allow_bikes 0）。", "the word translated, the name not")
    t.B.Tell(t.ann, "locked by %s.", "stamina 100%")
    T.eq(t.read(CODE), "[BMX] 由 stamina 100% 上锁。", "a player's name is a name, whatever it says")
    t.B.Tell(t.ann, "Somebody's %s, 100%% new: %d", "thing", 3)
    T.eq(t.read(CODE), "[BMX] Somebody's thing, 100% new: 3", "a line there is no Chinese for")
end)

T.test("tell: a reason a function gave for refusing is read in Chinese too, though it was returned in English", function()
    local t = talk()
    local bike = F.bike(t.sv)
    bike.BMXOwner = t.bo
    local ok, why = t.B.Lock.CanLock(bike, t.ann)
    T.ok(not ok, "not Ann's to lock")
    T.eq(why, "it is Bo's bike", "the reason is a plain English string, as it always was")
    t.B.Tell(t.ann, "cannot lock it: %s.", t.B.T(why))
    T.eq(t.read("en"), "[BMX] cannot lock it: it is Bo's bike.", "English")
    T.eq(t.read(CODE), "[BMX] 无法上锁：这是 Bo 的车。", "Chinese all the way down")
    local S = t.B.Settings
    local _, msg = S.Request(nil, S.OP_SET, "bmx_scoring", "maybe")
    T.eq(msg, "Score tricks: not a yes or no", "a reason inside a reason")
    t.B.Tell(t.ann, msg)
    T.eq(t.read(CODE), "[BMX] 动作计分：不是“是”或“否”", "each part in Chinese")
    for i = 1, 500 do t.B.L("%d bottles", i) end
    t.B.Tell(t.ann, msg)
    T.eq(t.read(CODE), "[BMX] " .. msg, "one from long ago is only its English: what was made is not kept for ever")
end)

T.test("tell: to one, to a list, to everybody, to the console, and by another name", function()
    local t = talk()
    local wire = t.world.wire
    local function to(m) return type(m.to) == "table" and #m.to or m.to end
    t.B.Tell({ t.ann, t.bo, t.sv.env.NULL }, "unlocked.")
    T.eq(to(wire[#wire]), 2, "a list, without the one who left")
    t.B.TellAll("unlocked.")
    T.eq(to(wire[#wire]), #t.sv.env.player.GetAll(), "everybody")
    T.eq(t.read(CODE), "[BMX] 已解锁。", "and it says so")
    local n = #wire
    t.B.Tell({}, "unlocked.")
    T.eq(#wire, n, "nobody: nothing sent")
    local printed = {}
    t.sv.env.print = function(s) printed[#printed + 1] = s end
    t.B.Tell(nil, "%s is now %s", t.B.T("Score tricks"), 1)
    t.B.Tell(t.sv.env.NULL, "unlocked.")
    T.eq(table.concat(printed, "/"), "[BMX] Score tricks is now 1/[BMX] unlocked.", "the console, in English")
    T.eq(#wire, n, "and not over the net")
    t.B.TellAs("BMX SKATE", t.ann, "%d left", 2)
    T.eq(t.read("en"), "[BMX SKATE] 2 left", "a game's own tag")
end)

T.test("tell: an addon that replaced ChatPrint is handed every line, in English, and so is a bot", function()
    local t = talk()
    local got = {}
    t.ann.ChatPrint = function(_, s) got[#got + 1] = s end
    local n = #t.world.wire
    t.B.Tell(t.ann, "locked by %s.", "Bo")
    T.eq(got[1], "[BMX] locked by Bo.", "through the addon's")
    T.eq(#t.world.wire, n, "and not said twice")
    t.B.TellAll("unlocked.")
    T.eq(got[2], "[BMX] unlocked.", "in a list too")
    T.eq(#t.world.wire[#t.world.wire].to, 1, "the other over the net")
    T.eq(t.world.wire[#t.world.wire].to[1], t.bo, "who is Bo")
end)

T.test("tell: a player who reads English gets ChatPrint, and one whose game uses a table gets it once the game says so", function()
    local t = talk()
    local sv, wire, cl = t.sv, t.world.wire, F.client(t.world)
    local ann = t.ann
    ann.BMXReadsTable = nil                    -- (nobody has said anything of her yet)
    local function second() for _, x in ipairs(cl.timers) do if x.name == "BMX.Lang" then x.fn() end end end
    local function tell()
        ann.said = {}
        local n = #wire
        t.B.Tell(ann, "%s: 100%% of %d", "50% %s Bob", 3)
        t.B.TellAll("unlocked.")
        for i = n + 1, #wire do
            for _, p in ipairs(type(wire[i].to) == "table" and wire[i].to or { wire[i].to }) do
                if p == ann then return "net" end
            end
        end
        return table.concat(ann.said, " | ")
    end
    local ENGLISH = "[BMX] 50% %s Bob: 100% of 3 | [BMX] unlocked."
    local quiet = #wire
    cl.localPlayer = cl:player("Ann")
    for _ = 1, 3 do second() end
    T.eq(#wire, quiet, "an English game says nothing")
    T.eq(tell(), ENGLISH, "and she is told as she always was")

    cl.localPlayer = nil
    speak(cl, CODE) second()
    T.eq(tell(), ENGLISH, "a Chinese one that is still joining: in English, not lost")
    local n = #wire
    cl.localPlayer = cl:player("Ann")
    second() second()
    T.eq(#wire, n + 1, "there: the server is told, once")
    T.eq(wire[#wire].to, "server", "it is")
    sv.localPlayer = ann
    sv:deliver(wire[#wire])
    T.eq(tell(), "net", "and from then on it goes as a message")
    speak(cl, "en")
    sv:deliver(wire[#wire])
    T.eq(tell(), ENGLISH, "back to English")
    T.eq(#cl.errors, 0, "no errors")
end)

T.test("tell: a line the message cannot carry is said in English, not lost", function()
    local t = talk()
    local function said(pattern, ...)
        t.ann.said = {}
        local n = #t.world.wire
        t.B.Tell(t.ann, pattern, ...)
        T.eq(#t.world.wire, n, "not over the net: " .. pattern:sub(1, 30))
        return t.ann.said[1]
    end
    T.eq(said(("%s "):rep(12), 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12), "[BMX] 1 2 3 4 5 6 7 8 9 10 11 12 ", "more values than it takes")
    T.eq(said("%d bikes", "3"), "[BMX] 3 bikes", "a number that came as a text")
    T.eq(said("%5.1f%x", 1, 255), "[BMX]   1.0ff", "a placeholder it does not know")
    T.eq(said("one %s", "a", "b"), "[BMX] one a", "a value too many")
    T.eq(said(("x"):rep(600)), "[BMX] " .. ("x"):rep(600), "a very long text")
    T.eq(said(t.B.L("%x left", 255)), "[BMX] ff left", "a line L made of one")
    t.B.Tell(t.ann, "cannot lock it: %s.", t.B.T(t.B.L("%x left", 255)))
    T.eq(t.read(CODE), "[BMX] 无法上锁：ff left。", "and one as a reason inside another")
end)

T.test("tell: long and odd values are cut and cleaned on their way out", function()
    local t = talk()
    t.B.Tell(t.ann, "locked by %s.", ("好"):rep(400))
    local said = t.read("en")
    T.ok(#said <= 500, "cut: " .. #said)
    T.eq((said:gsub("好", "")), "[BMX] locked by .", "between characters, not in one")
    t.B.Tell(t.ann, "locked by %s.", "two\nlines\1")
    T.eq(t.read("en"), "[BMX] locked by two lines .", "one line stays one line")
    t.B.Tell(t.ann, "%s %s %s", nil, 0 / 0, true)
    T.ok(t.read("en"):find("^%[BMX%] nil %S*nan%S* true$"), "values that are no text")
end)

T.test("tell: a message with wrong or hostile values is refused on the client, without an error", function()
    local t = talk()
    -- items: what a hostile or a different server would write, by hand
    local function wire(tag, ...)
        local items = { { kind = "String", value = tag } }
        for _, v in ipairs({ ... }) do
            if type(v) == "string" then items[#items + 1] = { kind = "String", value = v }
            else items[#items + 1] = { kind = "UInt", bits = v[2], value = v[1] } end
        end
        return { name = "bmx_tell", items = items }
    end
    local function n(x) return { x, 4 } end
    local function k(x) return { x, 2 } end
    local function refused(what, msg)
        speak(t.cl, CODE)
        t.cl.localPlayer._chat = nil
        -- (the shim complains of a message not read to its end; the game does not mind)
        local ok, err = pcall(t.cl.deliver, t.cl, msg)
        T.ok(ok or tostring(err):find("the receiver read"), what .. ": no error: " .. tostring(err))
        T.eq(t.cl.localPlayer._chat, nil, what .. ": and nothing is said")
    end
    refused("a value too few", wire("BMX", "%s and %s", n(1), k(0), "one"))
    refused("a value too many", wire("BMX", "%s", n(2), k(0), "one", k(0), "two"))
    refused("a text for a number", wire("BMX", "%d", n(1), k(0), "many"))
    refused("a number that is none", wire("BMX", "%d", n(1), k(1), "12abc"))
    refused("an endless number", wire("BMX", "%d", n(1), k(1), "inf"))
    refused("a huge field", wire("BMX", "%99999d", n(1), k(1), "1"))
    refused("a placeholder we never write", wire("BMX", "%q", n(1), k(0), "x"))
    refused("a pattern with half of one", wire("BMX", "100% %s", n(1), k(0), "x"))
    refused("no pattern", wire("BMX", "", n(0)))
    refused("a pattern without end", wire("BMX", ("x"):rep(5000), n(0)))
    refused("a value without end", wire("BMX", "%s", n(1), k(0), ("x"):rep(5000)))
    refused("fifteen values", wire("BMX", "%s", n(15)))
    refused("a message that stops", wire("BMX", "%s", n(1)))
    refused("a tag without end", wire(("x"):rep(200), "unlocked.", n(0)))
    refused("a line in a line in a line", wire("BMX", "%s", n(1), k(3), "%s", n(1), k(3), "%s", n(1), k(3), "x", n(0)))
    T.eq(t.read("en", wire("BMX", "%s", n(1), k(3), "%s", n(1), k(0), "deep")), "[BMX] deep", "one that is right is said")
    T.eq(#t.cl.errors, 0, "no errors")
end)

T.test("tell: the doors that refuse a player say so in their language", function()
    local t = talk()
    local E = t.sv.env
    E.GetConVar("bmx_max_per_player"):SetString("1")
    local bike = F.bike(t.sv)
    bike.BMXOwner = t.ann
    T.ok(t.B.AtBikeLimit(t.ann), "at the limit")
    T.eq(t.read(CODE), "[BMX] 你已经有 1 辆车了（bmx_max_per_player 1）。请先移除一辆。", "the limit")
    T.eq(t.read("en"), "[BMX] you already have 1 bike out (bmx_max_per_player 1). Remove one first.", "as it was")
    E.GetConVar("bmx_max_per_player"):SetString("0")
    E.GetConVar("bmx_allow_bikes"):SetString("0")
    T.eq(E.hook.Run("PlayerSpawnSENT", t.ann, "bmx_base"), false, "bikes are off")
    T.eq(t.read(CODE), "[BMX] 本服务器已停用自行车（bmx_allow_bikes 0）。", "which")
    E.GetConVar("bmx_allow_bikes"):SetString("1")
    t.sv:command("bmx_spawn", t.ann, "hoverboard")
    T.ok(t.read(CODE):find("^%[BMX%] 没有这种车：hoverboard（可以试试：city, "), "no such bike: " .. t.read(CODE))
end)
