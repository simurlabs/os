-- Simurvan: a small JSON reader for the desktop's own data files
-- (actions.json, ADR 0196). Objects, arrays, strings (with \" \\ \/ \b
-- \f \n \r \t and \uXXXX), numbers, true, false, null. It reads files
-- Simurvan writes; anything else is an error with its position, never a
-- guess.

local M = {}

local escapes = { ['"'] = '"', ["\\"] = "\\", ["/"] = "/", b = "\b", f = "\f", n = "\n", r = "\r", t = "\t" }

local function utf8_of(cp)
    return utf8.char(cp)
end

function M.decode(s)
    local i = 1
    local function fail(what)
        error("json: " .. what .. " at byte " .. i, 0)
    end
    local function space()
        i = s:find("[^ \t\r\n]", i) or #s + 1
    end
    local value
    local function str()
        i = i + 1
        local out = {}
        while true do
            local c = s:sub(i, i)
            if c == "" then fail("unfinished string") end
            if c == '"' then i = i + 1; return table.concat(out) end
            if c == "\\" then
                local e = s:sub(i + 1, i + 1)
                if e == "u" then
                    local hex = s:sub(i + 2, i + 5)
                    if not hex:match("^%x%x%x%x$") then fail("bad \\u escape") end
                    local cp = tonumber(hex, 16)
                    i = i + 6
                    if cp >= 0xD800 and cp <= 0xDBFF and s:sub(i, i + 1) == "\\u" then
                        local lo = tonumber(s:sub(i + 2, i + 5), 16)
                        if lo and lo >= 0xDC00 and lo <= 0xDFFF then
                            cp = 0x10000 + (cp - 0xD800) * 0x400 + (lo - 0xDC00)
                            i = i + 6
                        end
                    end
                    out[#out + 1] = utf8_of(cp)
                elseif escapes[e] then
                    out[#out + 1] = escapes[e]
                    i = i + 2
                else
                    fail("bad escape")
                end
            else
                local j = s:find('["\\]', i) or #s + 1
                out[#out + 1] = s:sub(i, j - 1)
                i = j
            end
        end
    end
    function value()
        space()
        local c = s:sub(i, i)
        if c == "{" then
            i = i + 1
            local t = {}
            space()
            if s:sub(i, i) == "}" then i = i + 1; return t end
            while true do
                space()
                if s:sub(i, i) ~= '"' then fail("expected a key") end
                local k = str()
                space()
                if s:sub(i, i) ~= ":" then fail("expected ':'") end
                i = i + 1
                t[k] = value()
                space()
                local d = s:sub(i, i)
                i = i + 1
                if d == "}" then return t end
                if d ~= "," then fail("expected ',' or '}'") end
            end
        elseif c == "[" then
            i = i + 1
            local t = {}
            space()
            if s:sub(i, i) == "]" then i = i + 1; return t end
            while true do
                t[#t + 1] = value()
                space()
                local d = s:sub(i, i)
                i = i + 1
                if d == "]" then return t end
                if d ~= "," then fail("expected ',' or ']'") end
            end
        elseif c == '"' then
            return str()
        elseif s:sub(i, i + 3) == "true" then
            i = i + 4; return true
        elseif s:sub(i, i + 4) == "false" then
            i = i + 5; return false
        elseif s:sub(i, i + 3) == "null" then
            i = i + 4; return nil
        else
            local num = s:match("^-?%d+%.?%d*[eE]?[-+]?%d*", i)
            if not num or num == "" then fail("unexpected '" .. c .. "'") end
            i = i + #num
            return tonumber(num)
        end
    end
    local v = value()
    space()
    if i <= #s then fail("trailing text") end
    return v
end

-- A file, or nil and why.
function M.read(path)
    local f, err = io.open(path, "r")
    if not f then return nil, err end
    local text = f:read("a")
    f:close()
    local ok, v = pcall(M.decode, text)
    if not ok then return nil, path .. ": " .. v end
    return v
end

return M
