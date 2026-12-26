--[[--------------------------------------------------------------------------
    bmx/sh_lang.lua

    THE PLAYER'S OWN LANGUAGE. The English text is the key, as in gettext: it stays
    in the code where it is, and a translation is a table from it to the other text.

        BMX.L("Seat height")                the player's language, or the same English
        BMX.L("Bike %s is locked", name)    looked up first, then filled in
        BMX.LC("trick", "Idle")             a word that means two things: `context::word`
        BMX.T(def.printName)                a VALUE that is itself to be translated
        BMX.Tell(ply, "%d bikes out", 3)    a chat line, in each reader's own language

    So English is what it always was, a translation that is missing or whose English
    has changed since shows the English, and another addon's vehicle, trick or setting
    needs nothing from us to work.

    WHERE IT IS ASKED. When text is drawn or handed to a panel, never in the data: the
    registries (settings, vehicles, tricks, park pieces) stay English, since the server,
    the saves, the gamemode and other addons read those. On the server BMX.L is English
    always (it has no reader), and remembers what it filled in, so a function that
    returns "it is Bob's bike" for a reason can still be read out in Chinese (BMX.Tell).

    WHY A LUA TABLE and not the game's own resource/localization/<lang>/*.properties. The
    game reads those from the player's disk. A server that runs this addon from a folder
    or its own copy sends each player its Lua, and nothing else unless it is told to
    (sv_icons.lua does that for the pictures), and a language file that arrives with the
    downloads is after the game has read them. Lua always arrives. What the engine itself
    looks up (the toolgun's lines, the names in the Options list) still goes through
    language.Add: BMX.LangPhrase.

    A LANGUAGE is one client file, bmx/lang/<code>.lua, that calls BMX.AddLanguage. Its
    code is the game's gmod_language, in lower case. Any addon may add one.
----------------------------------------------------------------------------]]

BMX = BMX or {}
BMX.Lang = BMX.Lang or {}
local Lang = BMX.Lang

Lang.Tables  = Lang.Tables  or {}      -- code -> { [English] = translation }
Lang.Names   = Lang.Names   or {}      -- code -> the language's own name
Lang.Phrases = Lang.Phrases or {}      -- the engine's key -> English
Lang.Code    = Lang.Code    or "en"
Lang.Gen     = Lang.Gen     or 0       -- goes up when the language changes: for what caches text

local format, select, type, pcall, getmetatable = string.format, select, type, pcall, getmetatable

local active                           -- the table in use, or nil for English

--------------------------------------------------------------------------
-- LOOKING UP. Called from paint hooks: nothing is made here but the text itself.
--------------------------------------------------------------------------
local function lookup(text)
    local t = active and active[text]
    if type(t) == "string" and t ~= "" then return t end
    return text
end

-- A value that is a word of ours, not a name or a number.
local Mark = {}
Mark.__index = Mark
Mark.__tostring = function(m) return m.text end
function BMX.T(text) return setmetatable({ text = tostring(text) }, Mark) end
local function isMark(v) return type(v) == "table" and getmetatable(v) == Mark end

-- WHAT THE SERVER FILLED IN LATELY: the English line -> what it was made of. BMX.Tell
-- sends that instead of the line, so its reader's own language can fill it in again.
local KEEP = 64
local made, ring, at = {}, {}, 0
local function remember(line, pattern, n, ...)
    if not made[line] then
        at = at % KEEP + 1
        if ring[at] then made[ring[at]] = nil end
        ring[at] = line
    end
    made[line] = { pattern = pattern, n = n, ... }
end

local function resolve(n, v, ...)
    if n == 0 then return end
    if isMark(v) then v = lookup(v.text) end
    return v, resolve(n - 1, ...)
end

-- A translation whose placeholders do not fit its values is a broken translation: the
-- English is shown. English that does not fit is shown as it stands. Never an error: this
-- is inside every paint hook there is.
local function fill(text, english, ...)
    local ok, line = pcall(format, text, ...)
    if ok then return line end
    if text ~= english then
        ok, line = pcall(format, english, ...)
        if ok then return line end
    end
    return english
end

function BMX.L(text, ...)
    local n = select("#", ...)
    if n == 0 then return lookup(text) end
    local line = fill(lookup(text), text, resolve(n, ...))
    if SERVER then remember(line, text, n, ...) end
    return line
end

-- The same word with two meanings. A language gives it under "context::word"; the plain
-- word's translation is NOT used for it, that being the reason for a context.
function BMX.LC(context, text, ...)
    local t = active and active[context .. "::" .. text]
    if type(t) ~= "string" or t == "" then t = text end
    local n = select("#", ...)
    if n == 0 then return t end
    return fill(t, text, resolve(n, ...))
end

-- A TRICK'S NAME AS IT IS SHOWN. The name on the wire and in the scores is the English
-- one, and stays so: SKATE uses it as an id and the bot looks for words in it. Only a
-- whole name is translated, and one with a count before it ("2x Backflip"); a made-up one
-- ("Tailwhip to Barspin", "Switch Kickflip") is left as it came.
function BMX.TrickText(name)
    name = tostring(name)
    if not active then return name end
    local whole = active["trick::" .. name]
    if type(whole) == "string" and whole ~= "" then return whole end
    local count, rest = name:match("^(%d+x )(.+)$")
    if count then return count .. BMX.LC("trick", rest) end
    return name
end

--------------------------------------------------------------------------
-- THE PLACEHOLDERS of a pattern, in order ({ "s", "d", "f" }), or nil when it has one we
-- never write. A message whose pattern has any other is refused; and the tests hold every
-- translation to its English's list.
--------------------------------------------------------------------------
function Lang.Placeholders(text)
    local out, i = {}, 1
    while true do
        local a = text:find("%", i, true)
        if not a then return out end
        if text:sub(a + 1, a + 1) == "%" then
            i = a + 2
        else
            local _, b, kind = text:find("^%%[%+%-]?%d?%d?%.?%d?([sdf])", a)
            if not b then return nil end
            out[#out + 1] = kind
            i = b + 1
        end
    end
end

--------------------------------------------------------------------------
-- WHERE A LINE MAY BREAK. English breaks at its spaces. Chinese has none: it may break
-- after any character, but no line begins with a comma or a closing bracket, nor ends
-- with an opening one. Returns the pieces, and what goes between each and the one before
-- it (" " or "").
--------------------------------------------------------------------------
local CLOSING = {}
for _, c in ipairs({ "\239\188\140", "\227\128\130", "\227\128\129", "\239\188\155", "\239\188\154", "\239\188\159",
        "\239\188\129", "\239\188\137", "\227\128\141", "\227\128\143", "\227\128\139", "\226\128\157", "\226\128\153",
        "\227\128\145", ",", ".", ";", ":", "?", "!", ")", "%" }) do CLOSING[c] = true end   -- ，。、；：？！）」』》”’】
local OPENING = {}
for _, c in ipairs({ "\239\188\136", "\227\128\140", "\227\128\142", "\227\128\138", "\226\128\156", "\226\128\152",
        "\227\128\144", "(" }) do OPENING[c] = true end                                     -- （「『《“‘【

-- From U+2E80 up: the Chinese, Japanese and Korean blocks and their punctuation.
local function wide(char)
    local a, b = char:byte(1, 2)
    return a >= 0xE3 or (a == 0xE2 and b >= 0xBA)
end

function Lang.Pieces(text)
    local pieces, gaps = {}, {}
    local function add(piece, gap) pieces[#pieces + 1] = piece gaps[#pieces] = gap end
    for word in tostring(text):gmatch("%S+") do
        if not word:find("[\226-\239]") then
            add(word, " ")
        else
            -- `run` is held until the next character says whether it belongs to it.
            local gap, run, open, broad = " ", "", false, false
            local function flush()
                if run ~= "" then add(run, gap) gap, run = "", "" end
            end
            for char in word:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
                if CLOSING[char] then
                    broad = broad or #char > 1
                elseif OPENING[char] then
                    if not open and (broad or #char > 1) then flush() end
                    open, broad = true, false
                elseif wide(char) then
                    if not open then flush() end
                    open, broad = false, true
                else
                    if not open and broad then flush() end
                    open, broad = false, false
                end
                run = run .. char
            end
            flush()
        end
    end
    return pieces, gaps
end

--------------------------------------------------------------------------
-- WHICH LANGUAGE. The game's own, unless the player's bmx_language names one. The game's
-- names are "en", "zh-CN", "pt-BR"; one we have no table for is English.
--------------------------------------------------------------------------
function Lang.Wanted()
    local cv = GetConVar("bmx_language")
    local want = cv and string.lower(cv:GetString()) or "auto"
    if want ~= "auto" and want ~= "" then return want end
    local game = GetConVar("gmod_language")
    return game and string.lower(game:GetString()) or "en"
end

-- Use the language that is wanted now. True when that is a change.
function Lang.Refresh()
    if not CLIENT then return false end
    local code = Lang.Wanted()
    local use = Lang.Tables[code]
    if not use then code = "en" end
    if use == active and code == Lang.Code then return false end
    active, Lang.Code, Lang.Gen = use, code, Lang.Gen + 1
    Lang.Report()
    for key, english in pairs(Lang.Phrases) do language.Add(key, BMX.L(english)) end
    hook.Run("BMX_LanguageChanged", code)
    return true
end

-- A language: its gmod_language in lower case, its own name for itself, and its table.
function BMX.AddLanguage(code, name, words)
    assert(type(code) == "string" and code:match("^[%l%d%-]+$"), "BMX.AddLanguage: code, as gmod_language in lower case")
    assert(type(name) == "string" and type(words) == "table", "BMX.AddLanguage: name and table")
    -- WORDS ARE ADDED to a language that is there already, so the gamemode or another addon
    -- can bring its own for the same one. (A table with a metatable is used as it is.)
    local have = Lang.Tables[code]
    if have and not getmetatable(words) and not getmetatable(have) then
        for key, text in pairs(words) do have[key] = text end
        words = have
    end
    Lang.Tables[code], Lang.Names[code] = words, name
    -- In the setting's list too, for one that another addon brings.
    local row = BMX.Settings and BMX.Settings.Get and BMX.Settings.Get("bmx_language")
    if row then
        local listed = false
        for _, c in ipairs(row.choices) do if c == code then listed = true end end
        if not listed then row.choices[#row.choices + 1] = code end
        row.names = row.names or {}
        row.names[code] = name
    end
    -- (`active` may be this language's table from before a reload)
    if Lang.Code == code then active = nil end
    Lang.Refresh()
end

-- Text the ENGINE looks up by a key of its own ("#tool.bmx_park.left").
function BMX.LangPhrase(key, english)
    if not (CLIENT and language and language.Add) then return end
    Lang.Phrases[key] = english
    language.Add(key, BMX.L(english))
end

--------------------------------------------------------------------------
-- A CHAT LINE.
--
--     BMX.Tell(ply, pattern, ...)            "[BMX] ..." to one player or a list of them;
--                                            nil (or a player who is not there: the server
--                                            console) prints it in English
--     BMX.TellAll(pattern, ...)              to everybody
--     BMX.TellAs(tag, ply, pattern, ...)     "[tag] ..." in place of "[BMX] ..."
--
-- WHO READS ENGLISH GETS ply:ChatPrint, as before there were languages: nothing about
-- their chat is new. Only a player whose game has said that it uses one of our tables
-- (Lang.Report: so it is in the game, its Lua runs and it hears this message) is sent the
-- pattern, in English, with its values, and fills in its own language. A value that is a
-- word of ours goes as BMX.T(word). A line BMX.L made a moment ago (the reason a function
-- gave for refusing) goes as what it was made of. A line the message cannot carry, or that
-- the client would refuse, is the English one for them too.
--
-- ANOTHER ADDON'S ChatPrint. One that replaces Player:ChatPrint on the server (to style,
-- log or mute what is said) is handed the line, in English, as it always was: going past
-- it would undo what it is there for.
--------------------------------------------------------------------------
local NET = "bmx_tell"
local MAX_VALUES, MAX_TEXT, MAX_DEPTH = 8, 480, 2
local PLAIN, NUMBER, WORD, LINE = 0, 1, 2, 3           -- what a value is, on the wire

if SERVER then
    util.AddNetworkString(NET)

    -- All a client can say with it: whether it has a table of ours in use.
    net.Receive(NET, function(_, ply)
        if IsValid(ply) then ply.BMXReadsTable = net.ReadBool() end
    end)

    -- At most `n` bytes, not cut in the middle of a character.
    local function cut(s, n)
        if #s <= n then return s end
        s = s:sub(1, n)
        while #s > 0 and s:byte(-1) >= 0x80 and s:byte(-1) < 0xC0 do s = s:sub(1, -2) end
        return (s:gsub("[\192-\255]$", ""))
    end

    local function finite(v) return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge end

    -- Would the client show it? (The same rules as readLine's, below.)
    local function sendable(pattern, n, ...)
        if pattern == "" or #pattern > MAX_TEXT or n > MAX_VALUES then return false end
        if n == 0 then return true end
        local holes = Lang.Placeholders(pattern)
        if not holes or #holes ~= n then return false end
        for i = 1, n do
            if holes[i] ~= "s" and not finite((select(i, ...))) then return false end
        end
        return true
    end

    local writeLine
    local function writeValue(v, depth)
        local kind = PLAIN
        if isMark(v) then
            local parts = made[v.text]
            if parts and depth < MAX_DEPTH and sendable(parts.pattern, parts.n, unpack(parts, 1, parts.n)) then
                net.WriteUInt(LINE, 2)
                return writeLine(parts.pattern, depth + 1, parts.n, unpack(parts, 1, parts.n))
            end
            kind, v = parts and PLAIN or WORD, v.text
        elseif finite(v) then
            kind, v = NUMBER, format("%.14g", v)
        end
        net.WriteUInt(kind, 2)
        net.WriteString(cut(tostring(v), MAX_TEXT))
    end
    function writeLine(pattern, depth, n, ...)
        net.WriteString(pattern)
        net.WriteUInt(n, 4)
        for i = 1, n do writeValue((select(i, ...)), depth) end
    end

    -- Is this the game's own ChatPrint? It is a C function, and an addon's is not.
    local function untouched(ply)
        local info = debug and debug.getinfo and debug.getinfo(ply.ChatPrint, "S")
        return info ~= nil and info.what == "C"
    end

    function BMX.TellAs(tag, ply, pattern, ...)
        pattern = tostring(pattern)
        local n = select("#", ...)
        local parts = n == 0 and made[pattern] or nil
        local english = "[" .. tag .. "] " .. (n == 0 and pattern or fill(pattern, pattern, resolve(n, ...)))
        local readers = {}
        if IsValid(ply) then
            readers[1] = ply
        elseif type(ply) == "table" and ply ~= NULL then
            for _, p in ipairs(ply) do if IsValid(p) then readers[#readers + 1] = p end end
        else
            print(english)
            return
        end
        local fits
        if parts then fits = sendable(parts.pattern, parts.n, unpack(parts, 1, parts.n))
        else fits = sendable(pattern, n, ...) end
        local over = {}
        for _, p in ipairs(readers) do
            if p.BMXReadsTable and fits and untouched(p) then over[#over + 1] = p else p:ChatPrint(english) end
        end
        if #over == 0 then return end
        net.Start(NET)
        net.WriteString(cut(tag, 60))
        if parts then writeLine(parts.pattern, 0, parts.n, unpack(parts, 1, parts.n))
        else writeLine(pattern, 0, n, ...) end
        net.Send(over)
    end

    function BMX.Tell(ply, pattern, ...) return BMX.TellAs("BMX", ply, pattern, ...) end
    function BMX.TellAll(pattern, ...) return BMX.TellAs("BMX", player.GetAll(), pattern, ...) end
    return
end

--------------------------------------------------------------------------
-- The client's half from here on.
--------------------------------------------------------------------------

-- One line off the wire, in this player's language; or nil for one that is not what a
-- Tell of ours writes (another version's, another addon's on our name). Nothing in it is
-- trusted: how many, how long, what kind, and that the values fit the pattern.
local function readLine(depth)
    local pattern, n = net.ReadString(), net.ReadUInt(4)
    if pattern == "" or #pattern > MAX_TEXT or n > MAX_VALUES then return nil end
    local values = {}
    for i = 1, n do
        local kind, v = net.ReadUInt(2), nil
        if kind == LINE then
            if depth >= MAX_DEPTH then return nil end
            v = readLine(depth + 1)
        else
            v = net.ReadString()
            if #v > MAX_TEXT then return nil end
            if kind == WORD then v = lookup(v)
            elseif kind == NUMBER then
                v = tonumber(v)
                if not v or v ~= v or v == math.huge or v == -math.huge then return nil end
            end
        end
        if v == nil then return nil end
        values[i] = v
    end
    if n == 0 then return lookup(pattern) end
    local holes = Lang.Placeholders(pattern)
    if not holes or #holes ~= n then return nil end
    for i, hole in ipairs(holes) do
        if hole ~= "s" and type(values[i]) ~= "number" then return nil end
    end
    return fill(lookup(pattern), pattern, unpack(values, 1, n))
end

-- TELLS THE SERVER whether this player reads a table of ours, when that changes. Not before
-- there is a player: until then the server does not hear it, and says it in English. A
-- player who never leaves English says nothing.
function Lang.Report()
    local own = active ~= nil
    if own == (Lang.Reported or false) or not IsValid(LocalPlayer()) then return end
    Lang.Reported = own
    net.Start(NET)
    net.WriteBool(own)
    net.SendToServer()
end

net.Receive(NET, function()
    local ok, tag, line = pcall(function() return net.ReadString(), readLine(0) end)
    if not ok or not line or #tag > 60 then return end
    line = ("[" .. tag .. "] " .. line):gsub("%c", " ")
    -- (so that it looks like the lines the server prints itself)
    local ply = LocalPlayer()
    if IsValid(ply) and ply.ChatPrint then ply:ChatPrint(line) elseif chat and chat.AddText then chat.AddText(line) end
end)

--------------------------------------------------------------------------
-- A PANEL THE SPAWN MENU KEEPS (the Options pages, the park tool's): built once and kept
-- for the session, so it is built again the first time the menu is opened after the
-- language changed.
--------------------------------------------------------------------------
local panels = setmetatable({}, { __mode = "k" })
function BMX.LangPanel(panel, build)
    panels[panel] = { gen = Lang.Gen, build = build }
    build(panel)
end
function Lang.RebuildPanels()
    for panel, p in pairs(panels) do
        if p.gen ~= Lang.Gen and IsValid(panel) then
            p.gen = Lang.Gen
            panel:ClearControls()
            p.build(panel)
        end
    end
end
hook.Add("OnSpawnMenuOpen", "BMX.Lang", Lang.RebuildPanels)
hook.Add("OnContextMenuOpen", "BMX.Lang", Lang.RebuildPanels)

CreateClientConVar("bmx_language", "auto", true, false,
    "BMX: the language of its menus, HUD and messages: auto = the game's own, en = English, or a language it has (zh-cn).")
cvars.AddChangeCallback("bmx_language", Lang.Refresh, "BMX.Lang")
-- The game's own setting: its callback may not come for a convar of the engine's, so it
-- is looked at once a second as well. (And the server is told once there is a player.)
cvars.AddChangeCallback("gmod_language", Lang.Refresh, "BMX.Lang")
timer.Create("BMX.Lang", 1, 0, function() Lang.Refresh() Lang.Report() end)
Lang.Refresh()
