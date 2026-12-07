local Utf8Proc = require('ffi/utf8proc')
local Text = {}
Text.pattern = '[%z\1-\127\194-\244][\128-\191]*'

function Text.chars(text)
    local result = {}
    for char in text:gmatch(Text.pattern) do result[#result + 1] = char end
    return result
end

function Text.codepoint(char)
    local a, b, c, d = char:byte(1, 4)
    if not b then return a end
    if not c then return (a - 192) * 64 + b - 128 end
    if not d then return (a - 224) * 4096 + (b - 128) * 64 + c - 128 end
    return (a - 240) * 262144 + (b - 128) * 4096 + (c - 128) * 64 + d - 128
end

-- KOReader has already declared utf8proc's ABI via ffi/utf8proc. Native
-- categories cover letters, marks and numbers without ASCII-only boundaries.
-- The conservative fallback also lets the pure-Lua regression harness load.
local ok, category = pcall(function()
    local ffi = require('ffi')
    ffi.cdef('int utf8proc_category(utf8proc_int32_t codepoint);')
    local lib = ffi.loadlib('utf8proc', '3')
    local classify = lib.utf8proc_category
    return function(cp) return tonumber(classify(cp)) end
end)
if not ok then category = nil end

function Text.isSpace(char)
    if not char then return false end
    local cp = Text.codepoint(char)
    return cp == 32 or (cp >= 9 and cp <= 13) or cp == 0x85 or cp == 0xA0
        or cp == 0x1680 or (cp >= 0x2000 and cp <= 0x200A) or cp == 0x2028
        or cp == 0x2029 or cp == 0x202F or cp == 0x205F or cp == 0x3000
end

function Text.isMark(char)
    local cp = Text.codepoint(char)
    if category then local kind = category(cp); return kind >= 6 and kind <= 8 end
    return (cp >= 0x300 and cp <= 0x36F) or (cp >= 0x1AB0 and cp <= 0x1AFF)
        or (cp >= 0x1DC0 and cp <= 0x1DFF) or (cp >= 0xFE20 and cp <= 0xFE2F)
end

function Text.isWord(char)
    if not char then return false end
    local cp = Text.codepoint(char)
    if category then local kind = category(cp); return kind >= 1 and kind <= 12 end
    if cp < 128 then return char:match('[%w_]') ~= nil end
    if Text.isSpace(char) or (cp >= 0x2000 and cp <= 0x206F)
        or cp == 0xAB or cp == 0xBB or (cp >= 0x3000 and cp <= 0x303F)
        or (cp >= 0x1F000 and cp <= 0x1FAFF) then return false end
    return true
end

function Text.fold(text)
    local parts, space = {}, false
    for _, char in ipairs(Text.chars(Utf8Proc.lowercase(text))) do
        if Text.isSpace(char) then
            if not space then parts[#parts + 1] = ' ' end
            space = true
        else
            parts[#parts + 1] = char
            space = false
        end
    end
    return table.concat(parts)
end

return Text
