--[[--------------------------------------------------------------------------
    bmx/cl_tricks.lua

    THE GUIDE: the controls and the tricks of the vehicle you are on, in game.

        /guide             in chat (or the Controls button in the /bike window)
        bmx_guide [id]     the same from the console; with a vehicle's id, that one's
        bmx_tricks         toggle it
        +bmx_tricks        show it while held (bind a key: bind F4 +bmx_tricks)
        bmx_flip_doubletap 1   double-tap W or S in the air for a flip (off)
        bmx_air_invert_flip / _roll / _spin 1   reverse that axis in the air (off)

    WHY AN OVERLAY. The competitor puts its tricks in a README table, and a
    player who is mid-session will not go and read one. With the modifier keys
    (Alt for poses, LMB / R for whips and bars) there are enough chords that a
    rider needs them on screen. WHAT IT SAYS is sh_guide.lua's (BMX.GuideLines, one
    vehicle's own controls and tricks); this file picks the vehicle, lays the lines out
    in columns and pages that fit the screen (BMX.GuideLayout, pure but for the text
    widths it is handed), and draws them. The layout is made once per vehicle and
    screen size, so a frame with the guide up only draws it.
----------------------------------------------------------------------------]]

BMX = BMX or {}

-- Userinfo (the fourth argument), so sv_input.lua reads each rider's own
-- with GetInfoNum rather than one setting for the whole server.
CreateClientConVar("bmx_flip_doubletap", "0", true, true,
    "BMX: 1 = a double-tap of W or S in the air is a flip (stops itself near a full turn); 0 = hold to rotate.")

-- Reversed air controls, one per axis, each rider's own (sv_input.lua).
CreateClientConVar("bmx_air_invert_flip", "0", true, true,
    "BMX: 1 = W and S are reversed in the air (W a back flip, S a front flip).")
CreateClientConVar("bmx_air_invert_roll", "0", true, true,
    "BMX: 1 = A and D roll the other way in the air.")
CreateClientConVar("bmx_air_invert_spin", "0", true, true,
    "BMX: 1 = RMB + A / D spin the other way in the air, and A / D turn the other way off a vert ramp.")

-- What LMB does (G02): "brake" (the front brake; with Ctrl, brake and lean
-- forward) or "lean" (lean forward; with Ctrl, lean and brake). Userinfo, like
-- the one above: sv_input.lua reads each rider's own.
CreateClientConVar("bmx_lmb_mode", "brake", true, true,
    "BMX: what left mouse does on the ground: brake = the front brake (with Ctrl, also lean forward); lean = lean forward (with Ctrl, also brake).")

local shown = false     -- toggled by bmx_tricks, /guide and the window's button
local held  = false     -- +bmx_tricks
local page  = 1
local picked            -- a vehicle id chosen with Up / Down or bmx_guide <id>
local lastRidden        -- the id of the last thing this player was on

function BMX.TricksOverlayVisible() return shown or held end

local laid               -- the layout on screen (below)
function BMX.GuideShow(on, id)
    shown = on and true or false
    laid = nil           -- opened: said afresh, a key may have been bound to something else
    page = 1
    picked = on and id and (BMX.Bikes[id] and id) or nil
end

concommand.Add("bmx_tricks", function() BMX.GuideShow(not shown) end)
concommand.Add("bmx_guide", function(_, _, args)
    local id = args and args[1] and string.lower(args[1]) or nil
    BMX.GuideShow(id ~= nil or not shown, id)
end)
concommand.Add("+bmx_tricks", function() held = true end)
concommand.Add("-bmx_tricks", function() held = false end)

--------------------------------------------------------------------------
-- WHOSE GUIDE. What you are on; else what you look at from close by; else what you were
-- last on; else the BMX. Up / Down step through the others.
--------------------------------------------------------------------------
local function idOn(ply)
    local bike = BMX.LocalBike(ply)
    if bike and bike.Bike then return bike:Bike().id end
    local worn = ply.GetNWString and ply:GetNWString("BMXWorn", "") or ""
    return BMX.Bikes[worn] and worn or nil
end

function BMX.GuideVehicle()
    if picked and BMX.Bikes[picked] then return BMX.Bikes[picked] end
    local ply = LocalPlayer()
    local id
    if IsValid(ply) then
        id = idOn(ply)
        if not id and ply.GetEyeTrace then
            local tr = ply:GetEyeTrace()
            local ent = tr and tr.Entity
            if IsValid(ent) and ent.IsBMX and ent.Bike and ent:GetPos():Distance(ply:GetPos()) < 200 then
                id = ent:Bike().id
            end
        end
    end
    return BMX.Bikes[id or lastRidden or "stock"] or BMX.Bikes.stock
end

-- The guide of a vehicle (the one above when none is named) as rows; what the
-- suite reads.
function BMX.TrickOverlayLines(def)
    local auto = BMX.AutoRide and BMX.AutoRide.Available and BMX.AutoRide.Available()
        and (BMX.AutoRide.KeyName() or true) or nil
    return BMX.GuideLines(def or BMX.GuideVehicle(), { autoride = auto })
end

--------------------------------------------------------------------------
-- THE LAYOUT.
--
-- BMX.GuideLayout(lines, sw, sh, measure) puts the rows in up to three columns, as many
-- as fit side by side, and on as many pages as that takes. `measure(font, text)` is a
-- text's width. A name and its keys each wrap inside their half of the column, so
-- nothing is cut and nothing runs into its neighbour. Returns
--     { x, y, w, h, scale, pages = { { { text, font, x, y, header } ... } ... } }
-- in screen pixels: a page is a flat list to draw.
--------------------------------------------------------------------------
local FONT_NAME, FONT_KEYS, FONT_HEAD, FONT_TITLE = "BMX.GuideName", "BMX.GuideKeys", "BMX.GuideHead", "BMX.GuideTitle"

-- The text is a share of the screen's height, but never smaller than can be read.
local function px(sh, size, least) return math.max(least, math.floor(size * sh / 1080 + 0.5)) end

-- (It breaks at the spaces, and in a language that has none where that one may break:
-- BMX.Lang.Pieces.)
function BMX.WrapText(text, font, w, measure)
    local out, line = {}, ""
    local pieces, gaps = BMX.Lang.Pieces(text)
    for i, word in ipairs(pieces) do
        local try = line == "" and word or (line .. gaps[i] .. word)
        if line ~= "" and measure(font, try) > w then
            out[#out + 1] = line
            line = word
        else
            line = try
        end
    end
    if line ~= "" or #out == 0 then out[#out + 1] = line end
    return out
end

local COLUMN = 350          -- the narrowest a column may be, px
local MAX_COLUMNS = 3

-- Rows into columns of at most `room` pixels. Returns the columns.
local function flow(rows, room)
    local cols, cur, used = {}, {}, 0
    for i, r in ipairs(rows) do
        -- A heading stays with its first row.
        local need = r.h + (r.header and rows[i + 1] and rows[i + 1].h or 0)
        if used > 0 and used + need > room then
            cols[#cols + 1] = cur
            cur, used = {}, 0
        end
        r.at = used
        cur[#cur + 1] = r
        used = used + r.h
    end
    if #cur > 0 then cols[#cols + 1] = cur end
    return cols
end

function BMX.GuideLayout(lines, sw, sh, measure)
    local margin = px(sh, 40, 16)
    local pad, gap = px(sh, 24, 14), px(sh, 28, 16)
    local w = math.min(sw - margin * 2, math.floor(sh * 1.65))
    local inner = w - pad * 2
    local n = math.max(1, math.min(MAX_COLUMNS, math.floor((inner + gap) / (COLUMN + gap))))
    local colW = math.floor((inner - gap * (n - 1)) / n)
    local nameW = math.floor(colW * 0.37)
    local keysX = nameW + 10
    local lh, headH = px(sh, 22, 17), px(sh, 38, 28)
    local top, foot = px(sh, 66, 46), px(sh, 40, 28)

    local rows = {}
    for _, l in ipairs(lines) do
        if l.header then
            rows[#rows + 1] = { header = BMX.GuideText(l), h = headH }
        else
            local text, input = BMX.GuideText(l)
            local a = BMX.WrapText(text, FONT_NAME, nameW, measure)
            local b = BMX.WrapText(input, FONT_KEYS, colW - keysX, measure)
            rows[#rows + 1] = { name = a, keys = b, h = math.max(#a, #b) * lh + 4 }
        end
    end

    local room = sh - margin * 2 - top - foot
    local cols = flow(rows, room)
    -- As few pages as the screen allows, then no taller than those pages need, so the
    -- columns come out even and the last page is not one lonely column.
    local most = math.ceil(#cols / n) * n
    local lo, hi = headH + lh, room
    while hi - lo > 4 do
        local mid = math.floor((lo + hi) / 2)
        if #flow(rows, mid) <= most then hi = mid else lo = mid end
    end
    room = hi
    cols = flow(rows, room)
    local h = top + room + foot
    local out = { w = w, h = h, x = math.floor((sw - w) / 2), y = math.floor((sh - h) / 2),
                  pad = pad, columns = n, colW = colW, pages = {} }
    for c, col in ipairs(cols) do
        local p = math.floor((c - 1) / n) + 1
        local items = out.pages[p] or {}
        out.pages[p] = items
        local cx = out.x + pad + ((c - 1) % n) * (colW + gap)
        for _, r in ipairs(col) do
            local y = out.y + top + r.at
            if r.header then
                items[#items + 1] = { text = r.header, font = FONT_HEAD, x = cx, y = y + headH - lh - 6,
                                      header = true, w = colW, line = y + headH - 4 }
            else
                for i, s in ipairs(r.name) do
                    items[#items + 1] = { text = s, font = FONT_NAME, x = cx, y = y + (i - 1) * lh, w = nameW }
                end
                for i, s in ipairs(r.keys) do
                    items[#items + 1] = { text = s, font = FONT_KEYS, x = cx + keysX, y = y + (i - 1) * lh,
                                          keys = true, w = colW - keysX }
                end
            end
        end
    end
    return out
end

--------------------------------------------------------------------------
-- DRAWING IT.
--------------------------------------------------------------------------
BMX.ScaledFont(FONT_NAME,  { font = "Roboto", weight = 600 }, 20, 15)
BMX.ScaledFont(FONT_KEYS,  { font = "Roboto", weight = 400 }, 20, 15)
BMX.ScaledFont(FONT_HEAD,  { font = "Roboto", weight = 800 }, 22, 17)
BMX.ScaledFont(FONT_TITLE, { font = "Roboto", weight = 800 }, 34, 24)

local COL_BACK, COL_LINE = Color(16, 18, 22, 235), Color(240, 185, 90, 90)
local COL_NAME, COL_KEYS = Color(236, 238, 242), Color(158, 170, 186)
local COL_HEAD = Color(240, 185, 90)

local function measure(font, text)
    surface.SetFont(font)
    return (surface.GetTextSize(text))
end

-- The layout on screen, made again only when what it depends on changed.
local laidFor, laidW, laidH, laidTricks, laidAuto, laidGen

local function layout(def)
    local sw, sh = ScrW(), ScrH()
    local auto = BMX.AutoRide and BMX.AutoRide.Available and BMX.AutoRide.Available() or false
    if not laid or laidFor ~= def or laidW ~= sw or laidH ~= sh or laidTricks ~= #BMX.TrickOrder or laidAuto ~= auto
        or laidGen ~= BMX.Lang.Gen then
        laid = BMX.GuideLayout(BMX.TrickOverlayLines(def), sw, sh, measure)
        laid.title = BMX.L("%s: controls and tricks", BMX.T(def.printName or def.id))
        laid.foot = {}
        for p = 1, #laid.pages do
            laid.foot[p] = (#laid.pages > 1 and BMX.L("Page %d of %d (Left / Right)", p, #laid.pages) .. "     " or "")
                .. BMX.L("Up / Down: another vehicle") .. "     " .. BMX.L("/guide closes")
        end
        laidFor, laidW, laidH, laidTricks, laidAuto, laidGen = def, sw, sh, #BMX.TrickOrder, auto, BMX.Lang.Gen
    end
    return laid
end
BMX.GuideCurrentLayout = function() return layout(BMX.GuideVehicle()) end

hook.Add("HUDPaint", "BMX.TrickList", function()
    if not (shown or held) then return end
    local L = layout(BMX.GuideVehicle())
    page = math.max(1, math.min(page, #L.pages))
    local titleY = L.y + L.pad * 0.6
    draw.RoundedBox(8, L.x, L.y, L.w, L.h, COL_BACK)
    draw.SimpleText(L.title, FONT_TITLE, L.x + L.pad, titleY, COL_NAME, TEXT_ALIGN_LEFT, TEXT_ALIGN_TOP)
    for _, it in ipairs(L.pages[page]) do
        draw.SimpleText(it.text, it.font, it.x, it.y, it.header and COL_HEAD or it.keys and COL_KEYS or COL_NAME,
            TEXT_ALIGN_LEFT, TEXT_ALIGN_TOP)
        if it.header then
            surface.SetDrawColor(COL_LINE)
            surface.DrawRect(it.x, it.line, it.w, 1)
        end
    end
    draw.SimpleText(L.foot[page], FONT_KEYS, L.x + L.w * 0.5, L.y + L.h - 10, COL_KEYS,
        TEXT_ALIGN_CENTER, TEXT_ALIGN_BOTTOM)
end)

-- The arrows turn the pages and change the vehicle while the guide is up. (Codes, for a
-- build that lacks a name: 88 up, 89 left, 90 down, 91 right.)
local K_UP, K_LEFT, K_DOWN, K_RIGHT = KEY_UP or 88, KEY_LEFT or 89, KEY_DOWN or 90, KEY_RIGHT or 91
BMX.ClientButton("BMX.GuideKeys", function(_, button)
    if not (shown or held) then return end
    if button == K_RIGHT or button == K_LEFT then
        local n = #layout(BMX.GuideVehicle()).pages
        page = (page - 1 + (button == K_RIGHT and 1 or -1)) % n + 1
    elseif button == K_UP or button == K_DOWN then
        local ids, now, at = BMX.GettableIDs(), BMX.GuideVehicle(), 0
        for i, id in ipairs(ids) do if BMX.Bikes[id] == now then at = i end end
        picked = ids[(at - 1 + (button == K_DOWN and 1 or -1)) % #ids + 1]
        page = 1
    end
end)

--------------------------------------------------------------------------
-- ONCE A SECOND: what you are on, so the guide still means it after you got off; and the
-- first time ever somebody rides, one line in chat that says where the guide is.
--------------------------------------------------------------------------
local hinted
timer.Create("BMX.GuideWatch", 1, 0, function()
    local ply = LocalPlayer()
    local id = IsValid(ply) and idOn(ply)
    if not id then return end
    if id ~= lastRidden then
        lastRidden = id
        if not held then picked = nil end      -- on something else: the guide is that one's
    end
    if hinted or not (cookie and chat and chat.AddText) then return end
    hinted = true
    if cookie.GetString("bmx_guide_hint", "") == "1" then return end
    cookie.Set("bmx_guide_hint", "1")
    -- (one sentence, the command in its own colour wherever a language puts it)
    local line = BMX.L("type %s for the controls and tricks of what you are riding")
    local before, after = line:match("^(.-)%%s(.*)$")
    chat.AddText(Color(255, 214, 90), "[BMX] ", color_white, before or line, Color(255, 214, 90), "/guide",
        color_white, after or "")
end)
