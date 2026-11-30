-- Test-only, portable JSON codec. Derived from rxi/json.lua 0.1.2
-- https://github.com/rxi/json.lua (MIT), compacted for the isolated Lua harness.
-- Copyright (c) 2020 rxi
-- Permission is hereby granted, free of charge, to any person obtaining a copy
-- of this software and associated documentation files (the "Software"), to deal
-- in the Software without restriction, including without limitation the rights
-- to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
-- copies of the Software, and to permit persons to whom the Software is
-- furnished to do so, subject to the following conditions:
-- The above copyright notice and this permission notice shall be included in
-- all copies or substantial portions of the Software.
-- THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
-- IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
-- FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
-- AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
-- LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
-- OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
-- THE SOFTWARE.
local json = {}
-- Keep null entries so malformed collections cannot disappear in the decoder.
local null = {}
local escapes = { ['"'] = '\\"', ['\\'] = '\\\\', ['\b'] = '\\b', ['\f'] = '\\f',
    ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t' }
local function encode(value, stack)
    local kind = type(value)
    if kind == "nil" or value == null then return "null" end
    if kind == "string" then return '"' .. value:gsub('[%z\1-\31\\"]', function(c)
        return escapes[c] or string.format("\\u%04x", c:byte()) end) .. '"' end
    if kind == "boolean" then return tostring(value) end
    if kind == "number" then
        assert(value == value and value > -math.huge and value < math.huge, "nonfinite number")
        return string.format("%.14g", value)
    end
    assert(kind == "table" and not stack[value], "invalid JSON value or cycle")
    stack[value] = true
    local result, array = {}, rawget(value, 1) ~= nil or next(value) == nil
    if array then
        local count = 0
        for key in pairs(value) do assert(type(key) == "number", "mixed keys"); count = count + 1 end
        assert(count == #value, "sparse array")
        for _, item in ipairs(value) do result[#result + 1] = encode(item, stack) end
    else
        for key, item in pairs(value) do
            assert(type(key) == "string", "non-string key")
            result[#result + 1] = encode(key, stack) .. ":" .. encode(item, stack)
        end
    end
    stack[value] = nil
    return (array and "[" or "{") .. table.concat(result, ",") .. (array and "]" or "}")
end
function json.encode(value) return encode(value, {}) end
function json.decode(text)
    local i, parse = 1
    local function skip() i = text:find("%S", i) or (#text + 1) end
    local function string_value()
        i = i + 1
        local result = {}
        while i <= #text do
            local c = text:sub(i, i); i = i + 1
            if c == '"' then return table.concat(result) end
            if c == "\\" then
                local escape = text:sub(i, i); i = i + 1
                local decoded = { ['"'] = '"', ['\\'] = '\\', ['/'] = '/', b = '\b', f = '\f', n = '\n', r = '\r', t = '\t' }
                if escape == "u" then
                    local hex = text:sub(i, i + 3); assert(hex:match("^%x%x%x%x$"), "bad unicode escape")
                    i = i + 4; local n = tonumber(hex, 16)
                    if n < 128 then c = string.char(n)
                    elseif n < 2048 then c = string.char(math.floor(n / 64) + 192, n % 64 + 128)
                    else c = string.char(math.floor(n / 4096) + 224, math.floor(n % 4096 / 64) + 128, n % 64 + 128) end
                else c = assert(decoded[escape], "bad escape") end
            else assert(c:byte() >= 32, "control character") end
            result[#result + 1] = c
        end
        error("unterminated string")
    end
    parse = function()
        skip(); local c = text:sub(i, i)
        if c == '"' then return string_value() end
        if c == "[" or c == "{" then
            local object, result = c == "{", {}
            local ending = object and "}" or "]"
            i = i + 1; skip()
            if text:sub(i, i) == ending then i = i + 1; return result end
            repeat
                local key
                if object then
                    skip(); assert(text:sub(i, i) == '"', "object key required")
                    key = string_value(); skip(); assert(text:sub(i, i) == ":", "colon required"); i = i + 1
                else key = #result + 1 end
                result[key] = parse(); skip(); c = text:sub(i, i); i = i + 1
                if c == ending then return result end
                assert(c == ",", "closing delimiter required")
            until false
        end
        for word, value in pairs({ ["true"] = true, ["false"] = false, ["null"] = null }) do
            if text:sub(i, i + #word - 1) == word then i = i + #word; return value end
        end
        local token = text:match("^%-?%d+%.?%d*[eE]?[+-]?%d*", i)
        assert(token, "invalid JSON token")
        i = i + #token; return assert(tonumber(token), "invalid number")
    end
    local value = parse(); skip(); assert(i > #text, "trailing garbage")
    return value
end
return json
