-- Checked, non-destructive JSON persistence for KOReader (Lua 5.1/LuaJIT).
-- No primary or backup is ever opened for writing or removed as a fallback.
local Storage = {}
local sequence = 0
local validated_snapshots = setmetatable({}, { __mode = "k" })

function Storage.isNormalized(status, objects)
    return validated_snapshots[status] == objects and objects ~= nil
end

local function call(fn, ...)
    local ok, value, err, code = pcall(fn, ...)
    if not ok then return nil, tostring(value) end
    return value, err, code
end

function Storage.new(options)
    options = options or {}
    local json = options.json or require("json")
    local validate = options.validate or require("model").normalize
    local standard_validation = options.validate == nil
    local adapter = options.fs or {}
    local fs = {
        open = adapter.open or io.open,
        rename = adapter.rename or os.rename,
        remove = adapter.remove or os.remove,
        makePath = adapter.makePath or function(dir) return require("util").makePath(dir) end,
    }
    local store = {}

    local function decode(content)
        -- Empty Lua tables do not distinguish JSON {} and []; check at the boundary.
        if type(content) ~= "string" or not content:match("^%s*%[") then
            return nil, "expected a JSON array"
        end
        local objects, err = call(json.decode, content)
        if objects == nil then return nil, "JSON decode failed: " .. tostring(err) end
        local normalized, changed = call(validate, objects)
        if not normalized then return nil, "model validation failed: " .. tostring(changed) end
        return normalized, changed
    end

    local function readFile(path)
        local file, err, code = call(fs.open, path, "rb")
        if not file then
            -- Lua io.open's numeric errno, not translated error-message matching.
            if code == 2 then return {}, { source = "missing" } end
            return nil, "cannot open " .. path .. ": " .. tostring(err)
        end
        local content, read_err = call(file.read, file, "*all")
        local closed, close_err = call(file.close, file)
        if not content then return nil, "cannot read " .. path .. ": " .. tostring(read_err) end
        if not closed then return nil, "cannot close " .. path .. ": " .. tostring(close_err) end
        local objects, changed = decode(content)
        if not objects then return nil, path .. ": " .. tostring(changed) end
        return objects, { source = "primary", changed = changed, content = content }
    end

    function store.read(path)
        if type(path) ~= "string" or path == "" then return nil, "no database path" end
        local objects, status = readFile(path)
        if objects and status.source ~= "missing" then
            if standard_validation then validated_snapshots[status] = objects end
            return objects, status
        end
        local backup, backup_status = readFile(path .. ".bak")
        if backup and backup_status.source ~= "missing" then
            local recovered = { source = "backup", changed = backup_status.changed,
                warning = "Recovered " .. path .. " from validated backup: " .. (objects and "primary missing" or status) }
            if standard_validation then validated_snapshots[recovered] = backup end
            return backup, recovered
        end
        if objects and backup and status.source == "missing" and backup_status.source == "missing" then
            local empty, missing = {}, { source = "missing", changed = false }
            if standard_validation then validated_snapshots[missing] = empty end
            return empty, missing
        end
        return nil, (objects and "primary missing: " .. path or status)
            .. "; backup unavailable: " .. tostring(backup and backup_status.source or backup_status)
    end

    local function temporary(path, content)
        sequence = sequence + 1
        local tmp = path .. ".tmp-" .. os.time() .. "-" .. sequence
        local file, err = call(fs.open, tmp, "wb")
        if not file then return nil, "cannot create " .. tmp .. ": " .. tostring(err) end
        local written, write_err = call(file.write, file, content)
        local closed, close_err = call(file.close, file)
        if not written or not closed then
            call(fs.remove, tmp)
            return nil, "cannot write/close " .. tmp .. ": " .. tostring(write_err or close_err)
        end
        -- Detect short writes even on adapters reporting success; also validate actual bytes.
        local checked, status = readFile(tmp)
        if not checked or status.content ~= content then
            call(fs.remove, tmp)
            return nil, "temporary file verification failed: " .. tmp
        end
        return tmp
    end

    local function replace(tmp, path)
        local ok, err = call(fs.rename, tmp, path)
        if not ok then
            call(fs.remove, tmp)
            return nil, "cannot replace " .. path .. ": " .. tostring(err)
        end
        return true
    end

    function store.write(path, objects)
        if type(path) ~= "string" or path == "" then return nil, "no database path" end
        local normalized, err = call(validate, objects)
        if not normalized then return nil, "model validation failed: " .. tostring(err) end
        local content, encode_err = call(json.encode, normalized)
        if not content then return nil, "JSON encode failed: " .. tostring(encode_err) end
        -- KOReader JSON implementations may encode an untyped empty table as {}.
        if next(normalized) == nil and type(content) == "string" and content:match("^%s*{%s*}%s*$") then
            content = "[]"
        end
        normalized = nil
        local encoded, decode_err = decode(content)
        if not encoded then return nil, "invalid encoded database: " .. tostring(decode_err) end
        encoded = nil

        local primary, status = readFile(path)
        if not primary or status.source == "missing" then
            local backup, backup_status = readFile(path .. ".bak")
            if not backup or (not primary and backup_status.source == "missing") then
                return nil, "refusing to overwrite unrecovered database: " .. tostring(status)
            end
            -- A recovered primary must never overwrite its last-good backup.
        end
        local have_primary = primary and status.source ~= "missing"
        primary = nil
        local dir = path:match("^(.*)/[^/]+$") or "."
        if dir == "" then dir = "/" end
        local made, mkdir_err = call(fs.makePath, dir)
        if not made then return nil, "cannot create directory " .. dir .. ": " .. tostring(mkdir_err) end
        local tmp, tmp_err = temporary(path, content)
        if not tmp then return nil, tmp_err end
        if have_primary then
            local backup_tmp, backup_err = temporary(path .. ".bak", status.content)
            if not backup_tmp then call(fs.remove, tmp); return nil, backup_err end
            local backed, replace_err = replace(backup_tmp, path .. ".bak")
            if not backed then call(fs.remove, tmp); return nil, replace_err end
        end
        return replace(tmp, path)
    end
    return store
end

-- The default facade is lazy so pure tests can supply all adapters without KOReader.
local default
function Storage.read(path)
    default = default or Storage.new()
    return default.read(path)
end
function Storage.write(path, objects)
    default = default or Storage.new()
    return default.write(path, objects)
end
return Storage
