--[[--------------------------------------------------------------------------
    tests/lib/board.lua

    The skateboard's fixtures, shared by the board test files: a board resting on
    the plant, a scripted rider on it, and the input a scripted rider writes.
----------------------------------------------------------------------------]]

local F = require("lib.fixture")

local M = {}

-- A board resting on the plant, upright, facing +X. Four wheels carry the
-- weight, so the static sag is m g / 4 / k.
function M.board(sv, at, yaw)
    local B = sv.env.BMX
    local cfg = B.ConfigFor(B.Vehicles.skateboard)
    local sag = cfg.Chassis.mass * sv.world.gravity / 4 / cfg.Wheel.spring
    local e = sv.env.ents.Create("bmx_skateboard")
    e:SetPos(at or sv.env.Vector(0, 0, sv.world.groundZ + cfg.Wheel.radius - sag))
    e:SetAngles(sv.env.Angle(0, yaw or 0, 0))
    e:Spawn()
    e:Activate()
    return e
end

-- A server with a board and a scripted rider on it, settled.
function M.ridden(opts)
    local sv = F.server(opts)
    local e = M.board(sv)
    F.scripted(sv, e)
    sv:run(0.6)
    return sv, e
end

-- Write the standard input and the board record, the way a scripted rider (the
-- bot, the headless harness) does. Anything omitted is neutral. `fwd` is the W / S
-- axis (W is +1) and `side` the raw A / D (D is +1); `w` and `s` say which of the
-- two forward keys are down where they differ from the axis (W with S).
function M.press(e, t)
    t = t or {}
    F.input(e, { throttle = t.throttle, brakeRear = t.brake, lean = t.lean })
    local b = e.input.board or {}
    e.input.board = b
    b.fwd, b.side = t.fwd or 0, t.side or 0
    b.w = t.w ~= nil and t.w or (b.fwd > 0)
    b.s = t.s ~= nil and t.s or (b.fwd < 0)
    b.jump, b.alt, b.grab, b.duck, b.swap = t.jump or false, t.alt or false,
        t.grab or false, t.duck or false, t.swap or false
    b.flickF, b.flickS = 0, 0
end

-- A RIDE THROUGH THE REAL DECODER: a player on the board, a usercmd every tick, as
-- the game sends them. M.press writes the key record directly and skips the
-- decoder, so it cannot spin the body, grab, or see what the decoder decides
-- (the flipshot run 37 misses: 2026-11-20). `steps` is { seconds, keys } after the
-- pop, keys from w s a d, c (CTRL), g (RMB); `nollie` holds ALT through it.
-- Returns the landed trick names joined with ", " (a bail as "BAIL:<reason>").
local function usercmd(buttons, fwd, side)
    local c = { buttons = buttons, fwd = fwd, side = side }
    function c:GetButtons() return self.buttons end
    function c:SetButtons(b) self.buttons = b end
    function c:GetForwardMove() return self.fwd end
    function c:GetSideMove() return self.side end
    function c:GetMouseX() return 0 end
    function c:GetMouseY() return 0 end
    function c:SetForwardMove(v) self.fwd = v end
    function c:SetSideMove(v) self.side = v end
    function c:SetUpMove() end
    return c
end

function M.keyRide(steps, nollie, opts)
    local IN = require("lib.gmod").IN
    local KEY = { w = IN.FORWARD, s = IN.BACK, a = IN.MOVELEFT, d = IN.MOVERIGHT, c = IN.DUCK,
                  g = IN.ATTACK2, n = IN.WALK, j = IN.JUMP }
    local sv = F.server(opts)
    local e = M.board(sv)
    local ply = F.rider(sv, e, { name = "Skater" })
    sv:run(0.6)
    local landed = {}
    sv.env.hook.Add("BMX_TrickLanded", "keyRide", function(_, t) landed[#landed + 1] = t.name end)
    sv.env.hook.Add("BMX_Crashed", "keyRide", function(_, _, r) landed[#landed + 1] = "BAIL:" .. tostring(r) end)
    local function hold(keys, dur)
        local bt, f, sd = 0, 0, 0
        for c in keys:gmatch(".") do bt = bt + KEY[c] end
        if keys:find("w") then f = f + 10000 end
        if keys:find("s") then f = f - 10000 end
        if keys:find("d") then sd = sd + 10000 end
        if keys:find("a") then sd = sd - 10000 end
        sv:run(dur, function() sv.env.hook.Run("StartCommand", ply, usercmd(bt, f, sd)); return false end)
    end
    local n = nollie and "n" or ""
    hold("w", 2.6); hold("", 0.4); hold(n .. "j", 0.45)
    for _, st in ipairs(steps) do hold(n .. st[2], st[1]) end
    hold("", 2)
    return table.concat(landed, ", "), sv, e
end

return M
