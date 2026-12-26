--[[--------------------------------------------------------------------------
    tests/lib/hud.lua

    A SCREEN FOR THE HUD, WITHOUT A GAME. The shim (gmod.lua) records every 2D draw
    call when R.draws is set; this gives a client realm a screen size and text widths
    that are a real font's, so a test can say "nothing is off the screen, no column
    runs into the next", and tools/hud can paint the same calls to a picture.

    THE WIDTHS are Liberation Sans's (Arial's metrics), per letter in thousandths of
    the em, regular and bold. The game draws Roboto, which is a little narrower, so
    what fits here fits there. A Source font's size is its line height: the em is
    about 1/1.17 of it.
----------------------------------------------------------------------------]]

local H = {}

local REGULAR = {        -- from the space (32) to ~ (126)
    278, 278, 355, 556, 556, 889, 667, 191, 333, 333, 389, 584, 278, 333, 278, 278, 556, 556, 556,
    556, 556, 556, 556, 556, 556, 556, 278, 278, 584, 584, 584, 556, 1015, 667, 667, 722, 722, 667,
    611, 778, 722, 278, 500, 667, 556, 833, 722, 778, 667, 778, 722, 667, 611, 722, 667, 944, 667,
    667, 611, 278, 278, 278, 469, 556, 333, 556, 556, 500, 556, 556, 278, 556, 556, 222, 222, 500,
    222, 833, 556, 556, 556, 556, 333, 500, 278, 556, 500, 722, 500, 500, 500, 334, 260, 334, 584,
}

local BOLD = {        -- from the space (32) to ~ (126)
    278, 333, 474, 556, 556, 889, 722, 238, 333, 333, 389, 584, 278, 333, 278, 278, 556, 556, 556,
    556, 556, 556, 556, 556, 556, 556, 333, 333, 584, 584, 584, 611, 975, 722, 722, 722, 722, 667,
    611, 778, 722, 278, 556, 722, 611, 833, 722, 778, 667, 778, 722, 667, 611, 722, 667, 944, 667,
    667, 611, 333, 278, 333, 584, 556, 333, 556, 611, 556, 611, 556, 333, 611, 611, 278, 278, 556,
    278, 889, 611, 611, 611, 611, 389, 556, 333, 611, 556, 778, 556, 556, 500, 389, 280, 389, 584,
}


H.EM = 1 / 1.17

-- The width and height of `text` in a font as surface.CreateFont was given it.
function H.TextSize(spec, text)
    local size = spec and spec.size or 13
    local t = spec and (spec.weight or 500) >= 600 and BOLD or REGULAR
    local w = 0
    for i = 1, #text do w = w + (t[text:byte(i) - 31] or 556) end
    return math.ceil(w / 1000 * size * H.EM), size
end

-- Give a client realm a screen of sw x sh, real text widths and an empty recording.
function H.Screen(cl, sw, sh)
    cl.env.ScrW = function() return sw end
    cl.env.ScrH = function() return sh end
    cl.textSize = function(font, text) return H.TextSize(cl.fonts[font], text) end
    cl.env.hook.Run("OnScreenSizeChanged")
    cl.draws = {}
end

-- The bounds of one recorded call: x0, y0, x1, y1.
function H.Bounds(d)
    if d.op == "poly" then
        local x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge
        for _, p in ipairs(d.v) do
            x0, y0, x1, y1 = math.min(x0, p[1]), math.min(y0, p[2]), math.max(x1, p[1]), math.max(y1, p[2])
        end
        return x0, y0, x1, y1
    end
    return d.x, d.y, d.x + d.w, d.y + d.h
end

-- Draw one frame of the HUD and return what was drawn.
function H.Frame(cl)
    cl.draws = {}
    cl.env.hook.Run("HUDPaint")
    return cl.draws
end

return H
