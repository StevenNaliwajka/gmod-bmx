--[[--------------------------------------------------------------------------
    The headless suite's own bookkeeping (sv_test.lua / sv_test_cases.lua).

    The cases themselves only mean anything on a real server. What can be
    checked here is that the suite is put together the way it claims: every
    shipped bike has its variants, a variant runs the same body on the bike it
    names, and nothing in it is spelled wrong.
----------------------------------------------------------------------------]]

local F = require("lib.fixture")

local function suite()
    local sv = F.server()
    return sv.env.BMX.Test, sv
end

local RIDING = { "rest", "parked_on_stand", "fallen_is_picked_up", "accelerate",
                 "brake_locks", "lean_steers", "lean_tracks_target", "bunny_hop",
                 "wheelie", "stoppie", "air_mode", "crash_ejects", "grind_pipe",
                 "grind_ledge" }

T.test("headless: every riding case also runs on the other bikes", function()
    local S = suite()
    for _, bike in ipairs({ "cruiser", "mini", "road", "fixie", "city", "trail", "dh", "twinlink", "fourbar", "highpivot" }) do
        for _, name in ipairs(RIDING) do
            local v = S.cases[name .. "@" .. bike]
            T.ok(v, name .. "@" .. bike .. " exists")
            if v then
                T.eq(v.bike, bike, name .. "@" .. bike .. " rides the " .. bike)
                T.ok(v.fn == S.cases[name].fn, name .. "@" .. bike .. " is the same case body")
                T.eq(v.rider, S.cases[name].rider, name .. "@" .. bike .. " seats a rider the same way")
                T.ok(v.desc:find(bike, 1, true), name .. "@" .. bike .. " says which bike")
            end
        end
    end
end)

T.test("headless: the original cases still ride the stock bike", function()
    local S = suite()
    for _, name in ipairs(S.order) do
        if not name:find("@", 1, true) then
            T.eq(S.cases[name].bike, "stock", name .. " is a stock-bike case")
        end
    end
end)

T.test("headless: every case's bike is a real, registered bike", function()
    local S, sv = suite()
    for _, name in ipairs(S.order) do
        T.ok(sv.env.BMX.ClassFor(S.cases[name].bike), name .. " -> " .. S.cases[name].bike)
    end
end)

T.test("headless: the run order lists each case once, and only cases that exist", function()
    local S = suite()
    local seen = {}
    for _, name in ipairs(S.order) do
        T.ok(not seen[name], name .. " is listed once")
        T.ok(S.cases[name], name .. " exists")
        seen[name] = true
    end
    local n = 0
    for _ in pairs(S.cases) do n = n + 1 end
    T.eq(n, #S.order, "every case is in the run order")
end)

T.test("headless: a variant of a case that does not exist is a loud error", function()
    local S = suite()
    T.errors(function() S.Variant("no_such_case", "mini") end, "no case", "rejected")
end)

T.test("headless: a variant keeps the base case's timeout unless given one", function()
    local S = suite()
    S.Variant("rest", "mini", { timeout = 99 })
    T.eq(S.cases["rest@mini"].timeout, 99, "an explicit timeout")
    S.Variant("rest", "mini")
    T.eq(S.cases["rest@mini"].timeout, S.cases.rest.timeout, "the base case's timeout")
end)

T.test("headless: no case reads the stock bike's config where it means its own bike's", function()
    -- The cases that run on other bikes have to measure THAT bike against ITS
    -- numbers. BMX.Config in a case body is the stock bike's; only the
    -- per_bike_physics case, which is about the base on purpose, may use it.
    local f = io.open("lua/bmx/sv_test_cases.lua")
    local src = f:read("*a")
    f:close()
    local current, bad = nil, {}
    for line in src:gmatch("[^\n]+") do
        local name = line:match('^T%.Case%("([%w_]+)"')
        if name then current = name end
        if current and current ~= "per_bike_physics" and line:find("BMX%.Config[^%w]")
           and not line:match("^%s*%-%-") then
            bad[#bad + 1] = current .. ": " .. line
        end
    end
    T.eq(#bad, 0, "BMX.Config in a bike case: " .. table.concat(bad, " | "))
end)

T.test("headless: the crowd case exists and rides the stock bike among all three kinds", function()
    local S = suite()
    T.ok(S.cases.crowd, "crowd is a case")
    T.eq(S.cases.crowd.bike, "stock", "its ridden bike is the stock one")
    T.ok(S.cases.crowd.rider, "with the bot aboard")
end)

T.test("headless: bmx_test takes a prefix with a *, and runs just those", function()
    local S = suite()
    local ok = S.Run("grind_*")
    T.ok(ok, "accepted")
    S.Abort = S.Abort or function() end
    local sv = F.server()
    local S2 = sv.env.BMX.Test
    T.eq(select(2, S2.Run("nothing_like_this_*")), "no such case: nothing_like_this_*", "an empty prefix is refused")
end)

-- The flat-ground cases need nothing of the engine the plant here does not have, so the
-- bikes whose cases have not been on a real server yet are put through them now: the real
-- runner, bot and case bodies. (The cases with a wall, a slope or a rail cannot run here:
-- their solids are the engine's.) This is what found that the downhill bikes could not
-- wheelie.
T.test("headless: the newer bikes pass the flat-ground cases on the offline plant", function()
    local names = {}
    for _, bike in ipairs({ "trail", "dh", "twinlink", "fourbar", "highpivot" }) do
        for _, case in ipairs({ "rest", "lean_steers", "bunny_hop", "wheelie", "stoppie" }) do names[#names + 1] = case .. "@" .. bike end
        if bike ~= "trail" and bike ~= "dh" then names[#names + 1] = "dh_soaks_drop@" .. bike end
    end
    for _, name in ipairs({ "dh_soaks_drop", "dh_lands_drop", "dh_lands_drop@highpivot" }) do names[#names + 1] = name end
    -- ...and the drop is a test of the suspension: a BMX, which has a BMX's, fails it.
    local FAILS = { ["dh_soaks_drop@stock"] = "peak compression" }
    names[#names + 1] = "dh_soaks_drop@stock"
    for _, name in ipairs(names) do
        local S, sv = suite()
        if FAILS[name] then S.Variant("dh_soaks_drop", "stock") end
        local said, total = {}, nil
        sv.env.MsgN = function(l)
            said[#said + 1] = tostring(l)
            if said[#said]:find("%d+ passed, %d+ failed") then total = said[#said] end
        end
        T.ok(S.Run(name), name .. " starts")
        sv:run(60, function() return total ~= nil end)
        local all = total and table.concat(said, "\n") or "never finished"
        if FAILS[name] then
            T.ok(total and total:find("^0 passed, 1 failed") and all:find(FAILS[name], 1, true), name .. " fails on its suspension: " .. all)
        else
            T.ok(total and total:find("^1 passed, 0 failed"), name .. ": " .. all)
        end
    end
end)

-- THE TEST GROUND ENDS, and the plant's does not, which is why only a real server showed it: the
-- high pivot, slow to get up to speed, reached the edge in its second sweep, runUntil let go of
-- the lean there, and 44 degrees of a turn were read as a bike that steers badly to the left.
-- gm_flatgrass has 400 units to the left of the start (+y) and over 1,000 to the right.
T.test("headless: the turning case stays on the ground there is, and says when a sweep was cut short", function()
    local function ride(left, right)
        local S, sv = suite()
        local env = sv.env
        local real, from = env.util.TraceLine, nil
        env.util.TraceLine = function(t)
            local r = real(t)
            -- Only the look ahead of the bike: from 32 up to 400 down (Ctx:runUntil).
            if t.start and t.endpos and math.abs((t.start.z - t.endpos.z) - 432) < 0.01 then
                from = from or t.start
                local y = t.start.y - from.y
                if y > left or y < -right then r.Hit = false end
            end
            return r
        end
        local said, total = {}, nil
        env.MsgN = function(l)
            said[#said + 1] = tostring(l)
            if said[#said]:find("%d+ passed, %d+ failed") then total = said[#said] end
        end
        T.ok(S.Run("lean_steers@highpivot"), "starts")
        sv:run(90, function() return total ~= nil end)
        return total or "never finished", table.concat(said, "\n")
    end
    local total, all = ride(300, 1000)
    T.ok(total:find("^1 passed, 0 failed"), "it turns both ways without the ground to the left: " .. all)
    total, all = ride(1000, 300)
    T.ok(total:find("^0 passed, 1 failed"), "300 units to the right are not enough: " .. all)
    T.ok(all:find("the ground ran out", 1, true), "and it says so: " .. all)
    T.ok(not all:find("FAIL left/right turn symmetry", 1, true), "and does not call that a weak turn: " .. all)
end)
