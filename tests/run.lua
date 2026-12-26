--[[--------------------------------------------------------------------------
    tests/run.lua

    The offline suite. Runs the real addon files in a stock Lua 5.1 against the
    GMod shim in tests/lib/gmod.lua. No game, no server, no client.

        lua5.1 tests/run.lua                 every test
        lua5.1 tests/run.lua balance         only tests whose name or file matches

    tools/run-tests.sh finds a Lua for you (or uses Docker). Exit status is the
    number of failures, capped at 1, so CI can gate on it.

    What this covers and the headless suite (lua/bmx/sv_test.lua) does not: the
    client half, the usercmd decode, the wire format between them, and the
    config's own derivations, executed. What it does NOT replace: VPhysics. The
    plant here is a rigid body that is right in kind; the headless suite on a
    real server remains the authority on how the bike actually rides.
----------------------------------------------------------------------------]]

local here = (arg and arg[0] or "tests/run.lua"):match("^(.*)/[^/]*$") or "."
package.path = here .. "/?.lua;" .. package.path

local gmod = require("lib.gmod")
gmod.ROOT = here .. "/.."

-- ANOTHER REPO'S SUITE ON THIS HARNESS. The BMX (Mode) gamemode and the
-- petopia_bmx_fall map have no shim of their own: their tests/run.lua sets
-- these and runs this file, so their tests boot the real addon with their own
-- files on top (gmod.EXTRA_ROOTS / EXTRA_BOOT) and run from their own folder.
local suite = rawget(_G, "BMX_SUITE")
if suite then
    for _, root in ipairs(suite.roots or {}) do gmod.EXTRA_ROOTS[#gmod.EXTRA_ROOTS + 1] = root end
    for _, fn in ipairs(suite.boot or {}) do gmod.EXTRA_BOOT[#gmod.EXTRA_BOOT + 1] = fn end
end
local testDir = suite and suite.tests or here

local T = require("lib.t")
_G.T = T

local filter = arg and arg[1]
-- The random sequence every case starts from (see the case loop). Every seed
-- passes (the board's "unattended the meter is lost" cases once failed on half
-- of them: a meter started at 0 could sit near true for 14 s on some wobble
-- phases; sh_board.lua's B.MeterStart fixed that). 4 is the default so a failure
-- reproduces; BMX_TEST_SEED=n runs another.
local SEED = tonumber(os.getenv("BMX_TEST_SEED") or "") or 4

-- Discover test files. A fixed glob rather than a list, so a new test file can
-- never be written and then silently not run.
local files = {}
local p = io.popen('ls "' .. testDir .. '"/test_*.lua 2>/dev/null')
for line in p:lines() do files[#files + 1] = line end
p:close()
table.sort(files)
if #files == 0 then
    io.stderr:write("no tests found under " .. testDir .. "\n")
    os.exit(2)
end

-- ONE FILE OF THE SUITE (BMX_TEST_FILE=test_x, set by tools/run-tests.sh, which gives every
-- file a process of its own): the other files are not even loaded. It says which case it is
-- on ("  run  ..."), line by line, so a case that never ends is named when it is stopped.
local ONE = os.getenv("BMX_TEST_FILE")
if ONE == "" then ONE = nil end
if ONE then
    io.stdout:setvbuf("line")
    local keep = {}
    for _, f in ipairs(files) do
        if f:match("([^/]+)%.lua$") == ONE then keep[1] = f end
    end
    if not keep[1] then io.stderr:write("no test file " .. ONE .. "\n") os.exit(2) end
    files = keep
end

for _, f in ipairs(files) do
    T.current = f:match("([^/]+)%.lua$")
    local chunk, err = loadfile(f)
    if not chunk then
        io.stderr:write("could not load " .. f .. ": " .. tostring(err) .. "\n")
        os.exit(2)
    end
    chunk()
end

-- ONE SHARD OF THE SUITE (BMX_TEST_SHARD=i/n, set by tools/run-tests.sh when it runs n
-- Lua processes side by side: the suite is one thread, so a CI job's other CPUs sat idle).
-- A test FILE is the unit: its cases share the file's locals (test_bikemodel's cases use what
-- an earlier one built), so a file's cases always run together, in order. Files go to the
-- shard with the fewest matching cases so far, biggest file first: the same split every run.
local SHARD_I, SHARD_N = (os.getenv("BMX_TEST_SHARD") or ""):match("^(%d+)/(%d+)$")
SHARD_I, SHARD_N = tonumber(SHARD_I), tonumber(SHARD_N)
if SHARD_N and (SHARD_N < 1 or SHARD_I < 1 or SHARD_I > SHARD_N) then
    io.stderr:write("BMX_TEST_SHARD must be i/n with 1 <= i <= n\n")
    os.exit(2)
end
local function matches(c) return not filter or (c.file .. ": " .. c.name):find(filter, 1, true) end

-- BMX_TEST_LIST=1: only the names of the files that have a matching case, for the same script.
if os.getenv("BMX_TEST_LIST") == "1" then
    local seen = {}
    for _, c in ipairs(T.cases) do
        if matches(c) and not seen[c.file] then seen[c.file] = true; print(c.file) end
    end
    os.exit(next(seen) and 0 or 2)
end
local shardOf = {}
if SHARD_N then
    local count, files = {}, {}
    for _, c in ipairs(T.cases) do
        if matches(c) then
            if not count[c.file] then count[c.file] = 0; files[#files + 1] = c.file end
            count[c.file] = count[c.file] + 1
        end
    end
    table.sort(files, function(a, b) if count[a] ~= count[b] then return count[a] > count[b] end return a < b end)
    local load = {}
    for i = 1, SHARD_N do load[i] = 0 end
    for _, f in ipairs(files) do
        local best = 1
        for i = 2, SHARD_N do if load[i] < load[best] then best = i end end
        shardOf[f] = best; load[best] = load[best] + count[f]
    end
end

local passed, failed, ran, matched = 0, 0, 0, 0
local failures = {}
local t0 = os.clock()

for _, c in ipairs(T.cases) do
    local label = c.file .. ": " .. c.name
    local mine = matches(c)
    if mine then
        matched = matched + 1
        if SHARD_N then mine = shardOf[c.file] == SHARD_I end
    end
    if mine then
        ran = ran + 1
        -- EVERY CASE FROM THE SAME RANDOM SEQUENCE. The addon draws on
        -- math.random (a grind's or a manual's meter starts at a random
        -- phase, a sound at a random pitch), and unseeded each case got
        -- whatever the cases before it had left: a commit that added a
        -- random sound pitch to the bikes moved the board manual's phase
        -- and failed "unattended the meter is lost" in the full run while
        -- it passed on its own. Seeded per case, a case is what it is
        -- whichever cases ran first, or whether any did. BMX_TEST_SEED runs
        -- the suite on another sequence.
        if ONE then print("  run  " .. label) end
        math.randomseed(SEED)
        local ok, err = xpcall(c.fn, function(e)
            if type(e) == "table" and e.bmx_test_failure then return e.msg end
            return debug.traceback(tostring(e), 2)
        end)
        if ok then
            passed = passed + 1
            print("  ok   " .. label)
        else
            failed = failed + 1
            print("  FAIL " .. label)
            failures[#failures + 1] = { label = label, err = err }
        end
    end
    -- A CASE LET GO ONCE IT HAS RUN. Its closure holds its file's locals: the
    -- worlds and the built models (a finished model's vertex records, b.v, are
    -- made from its flat arrays when first read and kept). Held to the end, the
    -- geometry files alone kept 1.3 GB live, and the collector, pacing itself
    -- by that, let the heap reach twice it: 4.3 GB, and the CI box (4.9 GB)
    -- killed the run (2026-10-19, pipeline 1299). Let go, a file's data goes
    -- when its last case has run.
    c.fn = nil
end

if #failures > 0 then
    print("")
    for _, f in ipairs(failures) do
        print("FAIL " .. f.label)
        for line in tostring(f.err):gmatch("[^\n]+") do print("     " .. line) end
        print("")
    end
end

print(string.format("\n%d passed, %d failed, %d run (%.1fs)", passed, failed, ran,
    os.clock() - t0))

if matched == 0 then
    print("nothing matched " .. tostring(filter))
    os.exit(2)
end
os.exit(failed > 0 and 1 or 0)
