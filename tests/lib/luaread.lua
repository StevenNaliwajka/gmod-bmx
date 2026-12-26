--[[--------------------------------------------------------------------------
    tests/lib/luaread.lua

    LUA SOURCE, READ AS LUA: its tokens, and its calls with their arguments apart. For the
    tests that ask what a call is given and must not be fooled by a comment, a string with
    a bracket in it, or an argument that runs over three lines.

        local tokens = Read.Tokens(source)       { kind = "name" | "string" | "number" | "op", v, line }
        for _, c in ipairs(Read.Calls(tokens))   { name = "BMX.Tell", last = "Tell", line, args = { { from, to } } }
        Read.Strings(tokens, from, to, skip)     the strings of an argument, "a" .. "b" as one
----------------------------------------------------------------------------]]

local Read = {}

local ESC = { n = "\n", t = "\t", r = "\r", a = "\a", b = "\b", f = "\f", v = "\v" }

function Read.Tokens(src)
    local out, i, line, n = {}, 1, 1, #src
    local function push(kind, v) out[#out + 1] = { kind = kind, v = v, line = line } end
    local function count(s) for _ in s:gmatch("\n") do line = line + 1 end end
    while i <= n do
        local c = src:sub(i, i)
        local a, b, eq = src:find("^%[(=*)%[", i)
        local ca, cb, ceq = src:find("^%-%-%[(=*)%[", i)
        if ca or a then
            local _, e = src:find("]" .. (ceq or eq) .. "]", (cb or b) + 1, true)
            e = e or n
            local body = src:sub((cb or b) + 1, e - #(ceq or eq) - 2)
            if not ca then push("string", (body:gsub("^\n", ""))) end
            count(src:sub(i, e))
            i = e + 1
        elseif src:find("^%-%-", i) then
            i = src:find("\n", i, true) or n + 1
        elseif c == "\n" then line, i = line + 1, i + 1
        elseif c:match("%s") then i = i + 1
        elseif c == '"' or c == "'" then
            local s, j = {}, i + 1
            while true do
                local ch = src:sub(j, j)
                if ch == c or ch == "" then break end
                if ch == "\\" then
                    local d = src:match("^%d%d?%d?", j + 1)
                    if d then s[#s + 1] = string.char(tonumber(d)) j = j + 1 + #d
                    else
                        local e = src:sub(j + 1, j + 1)
                        s[#s + 1] = ESC[e] or e
                        j = j + 2
                    end
                else s[#s + 1] = ch j = j + 1 end
            end
            push("string", table.concat(s))
            i = j + 1
        elseif c:match("[%a_]") then
            local w = src:match("^[%w_]+", i)
            push("name", w)
            i = i + #w
        elseif c:match("%d") or src:find("^%.%d", i) then
            local w = src:match("^0[xX]%x+", i) or src:match("^[%d%.]+[eE][%+%-]?%d+", i) or src:match("^[%d%.]+", i)
            push("number", w)
            i = i + #w
        else
            local op = src:match("^%.%.%.", i) or src:match("^%.%.", i) or src:match("^[=~<>]=", i) or c
            push("op", op)
            i = i + #op
        end
    end
    return out
end

local OPEN  = { ["("] = true, ["{"] = true, ["["] = true, ["function"] = true, ["do"] = true, ["if"] = true, ["repeat"] = true }
local CLOSE = { [")"] = true, ["}"] = true, ["]"] = true, ["end"] = true, ["until"] = true }

function Read.Calls(t)
    local calls = {}
    for i = 1, #t - 1 do
        local tok = t[i]
        if tok.kind == "name" and (t[i + 1].v == "(" and t[i + 1].kind == "op")
            and not (t[i - 1] and t[i - 1].v == "function") then
            -- The name back to its start: BMX.Tell, self:GetOwner
            local name, k = tok.v, i - 1
            while k > 1 and t[k].kind == "op" and (t[k].v == "." or t[k].v == ":") and t[k - 1].kind == "name" do
                name = t[k - 1].v .. t[k].v .. name
                k = k - 2
            end
            local defined = t[k] and t[k].v == "function"
            local call = { name = name, last = tok.v, line = tok.line, at = i, args = {}, defined = defined }
            local depth, from, j = 1, i + 2, i + 2
            while t[j] and depth > 0 do
                local v = t[j].kind ~= "string" and t[j].v or nil
                if OPEN[v] then depth = depth + 1
                elseif CLOSE[v] then
                    depth = depth - 1
                    if depth == 0 and j > from then call.args[#call.args + 1] = { from, j - 1 } end
                elseif v == "," and depth == 1 then
                    call.args[#call.args + 1] = { from, j - 1 }
                    from = j + 1
                end
                j = j + 1
            end
            call.stop = j - 1
            if not defined then calls[#calls + 1] = call end
        end
    end
    return calls
end

-- The strings from token `from` to token `to`, each { v, line }; strings joined by ..
-- are one. `skip(name)` true: not those inside a call of that name.
function Read.Strings(t, from, to, skip)
    local out, i = {}, from
    while i <= to do
        local tok = t[i]
        if tok.kind == "name" and skip and skip(tok.v) and t[i + 1] and t[i + 1].v == "(" and t[i + 1].kind == "op" then
            local depth = 0
            i = i + 1
            repeat
                if t[i].kind == "op" and t[i].v == "(" then depth = depth + 1
                elseif t[i].kind == "op" and t[i].v == ")" then depth = depth - 1 end
                i = i + 1
            until depth == 0 or i > to
        elseif tok.kind == "string" then
            local v = tok.v
            while t[i + 1] and t[i + 1].kind == "op" and t[i + 1].v == ".." and i + 2 <= to and t[i + 2].kind == "string" do
                v = v .. t[i + 2].v
                i = i + 2
            end
            out[#out + 1] = { v = v, line = tok.line }
            i = i + 1
        else i = i + 1 end
    end
    return out
end

return Read
