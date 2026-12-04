local s = require("support")
local test, eq, entity = s.test, s.eq, s.entity

local function storage(options)
    local ok, module = pcall(require, "storage")
    assert(ok, "checked storage API must be available")
    return module.new(options)
end

-- Actual disk I/O: all generated files live under this explicitly isolated directory.
local sequence = 0
local function temp()
    sequence = sequence + 1
    local token = tostring({}):match("(%x+)$")
    local dir = "/tmp/opencode/charactertracker-storage-" .. os.time() .. "-" .. token .. "-" .. sequence
    assert(os.execute('mkdir "' .. dir .. '"') == 0)
    return dir .. "/characters.json", dir
end
local function put(path, content)
    assert(path:match("^/tmp/opencode/charactertracker%-storage%-"))
    local file = assert(io.open(path, "wb"))
    assert(file:write(content)); assert(file:close())
end
local function bytes(path)
    local file = assert(io.open(path, "rb"))
    local content = assert(file:read("*all")); assert(file:close())
    return content
end
local function codec() return require("json_fixture") end

-- Deterministic faults sit below real storage, not in tracker methods.
local function disk(seed, fault)
    local files, opens, removed = seed or {}, {}, {}
    local fs = {}
    fs.makePath = function() if fault == "mkdir" then return nil, "directory denied" end return true end
    fs.open = function(path, mode)
        opens[#opens + 1] = { path, mode }
        if fault == "permission" and path == "/db/characters.json" then return nil, "permission denied", 13 end
        if mode == "rb" then
            if not files[path] then return nil, "missing", 2 end
            return { read = function() if fault == "read" then return nil, "read error" end return files[path] end,
                close = function() if fault == "read-close" then return nil, "close error" end return true end }
        end
        if fault == "open" or (fault == "backup-open" and path:find(".bak.tmp", 1, true)) then
            return nil, "open denied", 13
        end
        files[path] = ""
        return { write = function(_, content)
            if fault == "write" or (fault == "backup-write" and path:find(".bak.tmp", 1, true)) then
                return nil, "disk full"
            end
            if fault == "throw-write" then error("disk exception") end
            files[path] = fault == "short-write" and "[" or content
            return true
        end, close = function()
            if fault == "close" or (fault == "backup-close" and path:find(".bak.tmp", 1, true)) then
                return nil, "close error"
            end
            return true
        end }
    end
    fs.rename = function(from, to)
        if fault == "rename" or (fault == "backup-rename" and to:match("%.bak$"))
            or (fault == "primary-rename" and to == "/db/characters.json") then
            return nil, "rename denied"
        end
        files[to], files[from] = files[from], nil
        return true
    end
    fs.remove = function(path) removed[#removed + 1] = path; files[path] = nil; return true end
    return fs, files, opens, removed
end
local function fake(seed, fault, json)
    local fs, files, opens, removed = disk(seed, fault)
    return storage{ json = json or codec(), fs = fs }, files, opens, removed
end

test("relationship migration and custom old keys survive actual save reload and inversion", function()
    local path = temp()
    local a, b = entity("a", "A"), entity("b", "B")
    a.relationships = { { target_id = "b", type = "father", page = 5 } }
    put(path, codec().encode({ a, b }))
    local store = storage{ json = codec(), fs = { makePath = function() return true end } }
    local t = s.fresh(); t.storage = store
    t.getDataFilePath = function() return path end
    assert(t:loadData())
    a, b = t:currentObject("a"), t:currentObject("b")
    eq(a.relationships[1].type, "parent of"); eq(a.relationships[1].page, 5)
    t:addRelationship(a, b, "father", nil, true)
    assert(t:saveData(true)); assert(t:loadData())
    a, b = t:currentObject("a"), t:currentObject("b")
    eq(a.relationships[2].type, "father")
    assert(t:invertRelationship(a, 2)); assert(t:loadData())
    eq(t:currentObject("b").relationships[1].type, "father")
    eq(require("relationships").isCustom(t:currentObject("b").relationships[1]), true)
end)

test("storage load migration save never captures an orphan ID for a legacy object", function()
    local path = temp()
    local a = entity("a", "Source")
    a.relationships = { { target_id = "ct-1", target = "Absent", type = "knows", custom = "keep" } }
    put(path, codec().encode({ a, { name = "Unrelated" } }))
    local store = storage{ json = codec(), fs = { makePath = function() return true end } }
    local read = assert(store.read(path))
    assert(read[2].id ~= "ct-1", "normalization captured orphan ct-1")
    local t = s.fresh(); t.storage = store
    t.getDataFilePath = function() return path end
    assert(t:loadData())
    local edge = t:currentObject("a").relationships[1]
    eq(t:resolveRelationshipTarget(edge), nil); eq(edge.target, "Absent")
    assert(t:saveData(true)); assert(t:loadData())
    edge = t:currentObject("a").relationships[1]
    eq(t:resolveRelationshipTarget(edge), nil); eq(edge.target_id, "ct-1")
    eq(edge.target, "Absent"); eq(edge.custom, "keep")
end)

test("storage load migration save never chooses the first duplicate ID owner", function()
    for _, reverse in ipairs({ false, true }) do
        local path = temp()
        local a, b, c = entity("dup", "First"), entity("dup", "Second"), entity("c", "Source")
        c.relationships = { { target_id = "dup", target = "First", type = "unknown", custom = 7 } }
        put(path, codec().encode(reverse and { b, a, c } or { a, b, c }))
        local store = storage{ json = codec(), fs = { makePath = function() return true end } }
        local read = assert(store.read(path))
        assert(read[1].id ~= "dup" and read[2].id ~= "dup", "arbitrary duplicate owner retained dup")
        local t = s.fresh(); t.storage = store
        t.getDataFilePath = function() return path end
        assert(t:loadData()); eq(t:currentObject("dup"), nil)
        local edge = t:currentObject("c").relationships[1]
        eq(t:resolveRelationshipTarget(edge), nil); eq(edge.target, "First")
        assert(t:saveData(true)); assert(t:loadData())
        edge = t:currentObject("c").relationships[1]
        eq(t:resolveRelationshipTarget(edge), nil); eq(edge.target_id, "dup")
        eq(edge.target, "First"); eq(edge.custom, 7)
    end
end)

test("identity mutation refusal and unique edge pinning survive checked storage round trips", function()
    for _, action in ipairs({ "rename", "delete", "edit alias", "delete alias", "add alias" }) do
        local path = temp()
        local a, b, c, d = entity("a", "Shared"), entity("b", "Shared", "location"),
            entity("c", "C"), entity("d", "Unique")
        if action:find("alias") then a.name = "A"; a.aliases = { "Shared" } end
        if action == "add alias" then b.name = "B"; a.aliases = {} end
        c.relationships = { { target = "Shared", type = "unresolved", custom = 7 },
            { target = "Unique", type = "unique" } }
        local t = s.fresh({ a, b, c, d })
        t.storage = storage{ json = codec(), fs = { makePath = function() return true end } }
        t.getDataFilePath = function() return path end
        local function submit(method, value, index)
            t[method](t, a, index)
            local dialog = s.shown[#s.shown]; dialog.input = value
            dialog.buttons[1][2].callback()
        end
        if action == "rename" then submit("showRenameDialog", "Renamed")
        elseif action == "delete" then t:deleteCharacter(a); s.shown[#s.shown].ok_callback()
        elseif action == "edit alias" then submit("showEditAliasDialog", "New", 1)
        elseif action == "delete alias" then t:confirmDeleteAlias(a, 1); s.shown[#s.shown].ok_callback()
        else submit("showAddAliasDialog", "Shared") end
        t:ensureIndexes(); eq(t:resolveRelationshipTarget(c.relationships[1]), nil, action)
        eq(t._dirty, false); eq(c.relationships[2].target_id, nil, "rejected action must be atomic")
        t:showRenameDialog(d); local dialog = s.shown[#s.shown]
        dialog.input = "Renamed unique"; dialog.buttons[1][2].callback()
        eq(c.relationships[2].target_id, "d")
        assert(t:saveData(true)); assert(t:loadData())
        local edges = t:currentObject("c").relationships
        eq(#edges, 2); eq(t:resolveRelationshipTarget(edges[1]), nil)
        eq(edges[1].target, "Shared"); eq(edges[1].custom, 7)
        eq(t:resolveRelationshipTarget(edges[2]), t:currentObject("d"))
        eq(t:getIncomingRelationships(t:currentObject("b"))[1], nil)
    end
end)

test("storage round trips actual JSON files and keeps the previous validated snapshot", function()
    local path = temp()
    local store = storage{ json = codec(), fs = { makePath = function() return true end } }
    local a = entity("a", "Éowyn")
    a.notes = { "line\nquote\"", { text = "legacy", page = 12 } }
    a.relationships = { { target = "Unknown", type = "ally" } }
    assert(store.write(path, { a }))
    local result, status = store.read(path)
    eq(status.source, "primary"); eq(result[1].name, "Éowyn")
    eq(result[1].notes[2].page, 12); eq(result[1].relationships[1].target, "Unknown")
    local original = bytes(path)
    a.name = "Changed"
    assert(store.write(path, { a }))
    eq(bytes(path .. ".bak"), original)
    eq(assert(store.read(path))[1].name, "Changed")
    assert(store.write(path, {})); eq(bytes(path), "[]")
    eq(#assert(store.read(path)), 0)
end)

test("storage save drops duplicate aliases and the primary name", function()
    local path = temp()
    local store = storage{ json = codec(), fs = { makePath = function() return true end } }
    local a = entity("a", "Arya")
    a.aliases = { "Cat", "cat", "Arya", "  CAT  ", "Arry" }
    assert(store.write(path, { a }))
    local result = assert(store.read(path))
    eq(#result[1].aliases, 2)
    eq(result[1].aliases[1], "Cat"); eq(result[1].aliases[2], "Arry")
end)

test("storage distinguishes a missing database from malformed JSON and object roots", function()
    local store = fake()
    local result, status = store.read("/db/characters.json")
    eq(#result, 0); eq(status.source, "missing")
    for _, content in ipairs({ "", "[", "{}", "{\"name\":\"A\"}", "false", "[false]", '[{"name":"A","notes":false}]' }) do
        store = fake({ ["/db/characters.json"] = content })
        local objects, err = store.read("/db/characters.json")
        eq(objects, nil, content); assert(type(err) == "string" and #err > 0)
    end
end)

test("storage recovers a validated backup without changing either file during read", function()
    local store, files = fake({ ["/db/characters.json"] = "[", ["/db/characters.json.bak"] = '[{"name":"Saved"}]' })
    local result, status = store.read("/db/characters.json")
    eq(result[1].name, "Saved"); eq(status.source, "backup"); assert(status.warning)
    eq(files["/db/characters.json"], "[")
    assert(store.write("/db/characters.json", result))
    eq(files["/db/characters.json.bak"], '[{"name":"Saved"}]')
    eq(assert(store.read("/db/characters.json"))[1].name, "Saved")
end)

test("storage recovers an orphan backup rather than creating an empty database", function()
    local store = fake({ ["/db/characters.json.bak"] = '[{"name":"Saved"}]' })
    local objects, status = store.read("/db/characters.json")
    eq(objects[1].name, "Saved"); eq(status.source, "backup")
end)

test("storage never treats permission or read and close errors as missing", function()
    for _, fault in ipairs({ "permission", "read", "read-close" }) do
        local store = fake({ ["/db/characters.json"] = "[]" }, fault)
        local objects, err = store.read("/db/characters.json")
        eq(objects, nil, fault); assert(type(err) == "string")
    end
end)

test("storage refuses to overwrite an unrecovered corrupt database", function()
    local store, files = fake({ ["/db/characters.json"] = "[" })
    local ok, err = store.write("/db/characters.json", {})
    eq(ok, nil); assert(err); eq(files["/db/characters.json"], "[")
end)

test("storage checks every I/O stage without truncating primary or deleting good copies", function()
    for _, fault in ipairs({ "mkdir", "open", "write", "throw-write", "short-write", "close", "rename",
        "backup-rename", "primary-rename", "backup-open", "backup-write", "backup-close" }) do
        local store, files, opens, removed = fake({ ["/db/characters.json"] = "[]", ["/db/characters.json.bak"] = "[]" }, fault)
        local ok, err = store.write("/db/characters.json", { entity("a", "New") })
        eq(ok, nil, fault); assert(type(err) == "string", fault)
        eq(files["/db/characters.json"], "[]", fault)
        eq(files["/db/characters.json.bak"], "[]", fault)
        for _, open in ipairs(opens) do assert(open[1] ~= "/db/characters.json" or open[2] == "rb", fault) end
        for _, path in ipairs(removed) do assert(path ~= "/db/characters.json" and path ~= "/db/characters.json.bak", fault) end
    end
end)

test("storage failed replacement after backup succeeds retains the latest good primary", function()
    local store, files = fake({ ["/db/characters.json"] = '[{"name":"Latest"}]',
        ["/db/characters.json.bak"] = '[{"name":"Older"}]' }, "primary-rename")
    eq(store.write("/db/characters.json", { entity("a", "New") }), nil)
    eq(files["/db/characters.json"], '[{"name":"Latest"}]')
    eq(files["/db/characters.json.bak"], '[{"name":"Latest"}]')
end)

test("storage failed recovery writes never replace a good backup with a corrupt primary", function()
    for _, fault in ipairs({ "mkdir", "open", "write", "close", "primary-rename" }) do
        local store, files = fake({ ["/db/characters.json"] = "[", ["/db/characters.json.bak"] = '[{"name":"Good"}]' }, fault)
        local objects = assert(store.read("/db/characters.json"))
        eq(store.write("/db/characters.json", objects), nil, fault)
        eq(files["/db/characters.json.bak"], '[{"name":"Good"}]', fault)
        eq(files["/db/characters.json"], "[", fault)
    end
end)

test("storage rejects encoding and validation failures before touching disk", function()
    for _, json in ipairs({ { encode = function() error("encode failed") end },
        { encode = function() return nil, "encode failed" end },
        { encode = function() return "garbage" end, decode = codec().decode } }) do
        local store, files = fake({}, nil, json)
        eq(store.write("/db/characters.json", {}), nil)
        eq(next(files), nil)
    end
    local store = fake()
    eq(store.write("/db/characters.json", { false }), nil)
end)

test("storage accepts an injected validator and propagates its failure", function()
    local fs = disk({ ["/db/characters.json"] = "[]" })
    local store = storage{ json = codec(), fs = fs, validate = function() return nil, "invalid model" end }
    local result, err = store.read("/db/characters.json")
    eq(result, nil); assert(err:find("invalid model", 1, true))
end)

test("storage releases validation snapshots before reading the existing primary", function()
    local model = s.model()
    local snapshots = setmetatable({}, { __mode = "v" })
    local count = 0
    local function validate(objects)
        local normalized, changed = model.normalize(objects)
        count = count + 1; snapshots[count] = normalized
        return normalized, changed
    end
    local fs = disk({ ["/db/characters.json"] = "[]" })
    local open = fs.open
    fs.open = function(path, mode)
        if path == "/db/characters.json" and mode == "rb" then
            collectgarbage("collect")
            eq(snapshots[1], nil, "initial normalized graph retained")
            eq(snapshots[2], nil, "encoded validation graph retained")
        end
        return open(path, mode)
    end
    local store = storage{ json = codec(), fs = fs, validate = validate }
    assert(store.write("/db/characters.json", { entity("a", "A") }))
end)

test("loading a validated storage snapshot does not normalize the graph twice", function()
    local model = s.model(); local original = model.normalize; local calls = 0
    model.normalize = function(objects) calls = calls + 1; return original(objects) end
    local ok, err = pcall(function()
        local t = s.fresh(); t.storage = fake({ ["/db/characters.json"] = '[{"name":"A"}]' })
        t.data_file = "/db/characters.json"
        assert(t:loadData()); eq(t.characters[1].name, "A"); eq(calls, 1)
    end)
    model.normalize = original; assert(ok, err)
end)

test("loading a custom-validator snapshot still validates before migration", function()
    local fs = disk({ ["/db/characters.json"] = '[{"name":"A"}]' })
    local store = storage{ json = codec(), fs = fs, validate = function(objects) return objects, false end }
    local t = s.fresh(); t.storage = store; t.data_file = "/db/characters.json"
    assert(t:loadData()); assert(t.characters[1].id); eq(t.characters[1].entity_type, "character")
end)

test("main corrupt load blocks core mutators and forced saves, and helper returns explicit error", function()
    local tracker = s.fresh()
    tracker.storage = fake({ ["/db/characters.json"] = "[" })
    tracker.data_file = "/db/characters.json"
    local ok, err = tracker:loadData()
    eq(ok, nil); assert(err)
    tracker:addEntity("Unsafe", nil, "character")
    eq(#tracker.characters, 0)
    eq(tracker:mergeCharacters({ entity("a", "Unsafe") }), nil)
    eq(#tracker.characters, 0)
    local a, b = entity("a", "A"), entity("b", "B")
    eq(tracker:addRelationship(a, b, "ally"), nil); eq(#a.relationships, 0)
    eq(tracker:saveData(true), nil)
    eq(tracker:loadCharactersFromFile("/db/characters.json"), nil)
    assert(#s.shown > 0)
end)

test("main validates migration failure instead of enabling a broken loaded model", function()
    local tracker = s.fresh()
    tracker.data_file = "/db/characters.json"
    tracker.storage = fake({ ["/db/characters.json"] = "[]" })
    tracker.migrateData = function() return nil, "migration rejected" end
    local ok, err = tracker:loadData()
    eq(ok, nil); assert(err:find("migration rejected", 1, true))
    tracker:addCharacter("Unsafe")
    eq(#tracker.characters, 0)
end)

test("main load cancels old saves, resets dirty state and permits a missing database", function()
    local tracker = s.fresh()
    tracker.storage = fake()
    tracker.data_file = "/db/characters.json"
    tracker:markDirty()
    local stale = tracker._scheduled_save
    eq(tracker:loadData(), true)
    eq(tracker._dirty, false); eq(tracker._save_scheduled, false)
    stale()
    eq(tracker._dirty, false)
    tracker:addCharacter("Safe")
    eq(#tracker.characters, 1)
end)

test("main failed save retains dirty state, warns, and does not sort the active collection", function()
    local tracker = s.fresh({ entity("z", "Z"), entity("a", "A") })
    tracker.storage = fake({}, "close")
    tracker.data_file = "/db/characters.json"
    tracker:markDirty()
    local ok, err = tracker:saveData()
    eq(ok, nil); assert(err); eq(tracker._dirty, true)
    eq(tracker._save_scheduled, false); eq(tracker.characters[1].id, "z")
    assert(#s.shown > 0)
end)

test("main backup recovery warns and schedules repair without destroying backup", function()
    local tracker = s.fresh()
    local store, files = fake({ ["/db/characters.json"] = "[", ["/db/characters.json.bak"] = '[{"name":"Saved"}]' })
    tracker.storage = store; tracker.data_file = "/db/characters.json"
    eq(tracker:loadData(), true)
    eq(tracker.characters[1].name, "Saved"); eq(tracker._dirty, true)
    assert(#s.shown > 0); eq(tracker:saveData(), true)
    eq(files["/db/characters.json.bak"], '[{"name":"Saved"}]')
    eq(tracker._dirty, false)
end)

test("main sidecar selection creates directories and falls back only for a new database", function()
    local docsettings = require("docsettings")
    local old_candidates, old_sidecar = docsettings.getCustomLocationCandidates, docsettings.getSidecarDir
    docsettings.getCustomLocationCandidates = function(_, path) eq(path, "/book.epub"); return { "/ro.sdr", "/fallback.sdr" } end
    docsettings.getSidecarDir = function() return "/ro.sdr" end
    local tracker = s.fresh()
    tracker.ui.document = { file = "/book.epub" }
    local fs, files = disk()
    fs.makePath = function(path) if path == "/ro.sdr" then return nil, "read only" end return true end
    tracker.storage = storage{ json = codec(), fs = fs }
    local ok, err = pcall(function()
        eq(tracker:loadData(), true)
        tracker:addCharacter("Saved")
        eq(tracker:saveData(), true)
        assert(files["/fallback.sdr/characters.json"])
        eq(tracker:getDataFilePath(), "/fallback.sdr/characters.json")
    end)
    docsettings.getCustomLocationCandidates, docsettings.getSidecarDir = old_candidates, old_sidecar
    assert(ok, err)
end)

test("main preserves reads of legacy book files and refuses silent corrupt fallback", function()
    local docsettings = require("docsettings")
    local old_candidates, old_sidecar = docsettings.getCustomLocationCandidates, docsettings.getSidecarDir
    docsettings.getCustomLocationCandidates = function() return { "/book.sdr" } end
    docsettings.getSidecarDir = function() return "/book.sdr" end
    local ok, err = pcall(function()
        local tracker = s.fresh()
        tracker.ui.document = { file = "/book.epub" }
        tracker.storage = fake({ ["/book.epub.characters.json"] = '[{"name":"Legacy"}]' })
        eq(tracker:loadData(), true); eq(tracker.characters[1].name, "Legacy")
        tracker = s.fresh(); tracker.ui.document = { file = "/book.epub" }
        tracker.storage = fake({ ["/book.sdr/characters.json"] = "[", ["/book.epub.characters.json"] = "[]" })
        eq(tracker:loadData(), nil)
    end)
    docsettings.getCustomLocationCandidates, docsettings.getSidecarDir = old_candidates, old_sidecar
    assert(ok, err)
end)

test("main stale mutation callbacks refuse editing after an unrecovered load", function()
    local a = entity("a", "A")
    local tracker = s.fresh({ a })
    tracker:showAddNoteDialog(a)
    local dialog = s.shown[#s.shown]
    dialog.input = "unsafe"
    tracker.storage = fake({ ["/db/characters.json"] = "[" }); tracker.data_file = "/db/characters.json"
    eq(tracker:loadData(), nil)
    dialog.buttons[1][2].callback()
    eq(#a.notes, 0)
end)

test("main every existing edit and delete callback checks load protection before mutation", function()
    local cases = {
        { "showEditNoteDialog", 1, "input" }, { "confirmDeleteNote", 1, "confirm" },
        { "showAddAliasDialog", nil, "input" }, { "showEditAliasDialog", 1, "input" },
        { "confirmDeleteAlias", 1, "confirm" }, { "confirmDeleteRelationship", 1, "confirm" },
        { "deleteCharacter", nil, "confirm" }, { "showRenameDialog", nil, "input" },
        { "showRatingDialog", nil, "rating" }, { "showRoleDialog", nil, "role" },
    }
    for _, case in ipairs(cases) do
        local a, b = entity("a", "A"), entity("b", "B")
        a.notes, a.aliases = { "original" }, { "Alias" }
        a.relationships = { { target_id = "b", type = "ally" } }
        local tracker = s.fresh({ a, b })
        tracker[case[1]](tracker, a, case[2])
        local dialog = s.shown[#s.shown]
        dialog.input = "Changed"
        tracker.storage = fake({ ["/db/characters.json"] = "[" }); tracker.data_file = "/db/characters.json"
        eq(tracker:loadData(), nil)
        if case[3] == "confirm" then dialog.ok_callback()
        elseif case[3] == "rating" then dialog.buttons[1][1].callback()
        elseif case[3] == "role" then dialog.buttons[2][1].callback()
        else dialog.buttons[1][2].callback() end
        eq(a.name, "A", case[1]); eq(a.notes[1], "original", case[1]); eq(#a.notes, 1, case[1])
        eq(a.aliases[1], "Alias", case[1]); eq(#a.aliases, 1, case[1])
        eq(#a.relationships, 1, case[1]); eq(a.rating, 0, case[1]); eq(a.role, "", case[1])
    end
end)

test("storage real truncated JSON recovery repairs primary while retaining the good backup", function()
    local path = temp()
    put(path, '[{"name":')
    put(path .. ".bak", '[{"name":"Good","notes":[{"text":"Legacy","page":7}],"relationships":[{"target":"Gone","type":"ally"}]}]')
    local backup = bytes(path .. ".bak")
    local store = storage{ json = codec(), fs = { makePath = function() return true end } }
    local objects, status = store.read(path)
    eq(status.source, "backup"); eq(objects[1].notes[1].page, 7)
    assert(store.write(path, objects))
    eq(bytes(path .. ".bak"), backup)
    eq(assert(store.read(path))[1].relationships[1].target, "Gone")
    put(path, "{}")
    put(path .. ".bak", "{}")
    eq(store.read(path), nil); eq(store.write(path, {}), nil)
    eq(bytes(path), "{}"); eq(bytes(path .. ".bak"), "{}")
end)

test("main existing database failure cannot silently switch sidecar location", function()
    local tracker = s.fresh({ entity("a", "A") })
    tracker.data_file = "/db/characters.json"
    tracker._data_candidates = { "/db/characters.json", "/fallback/characters.json" }
    local store, files = fake({ ["/db/characters.json"] = "[]" }, "rename")
    tracker.storage = store
    tracker:markDirty()
    eq(tracker:saveData(), nil)
    eq(files["/fallback/characters.json"], nil)
    eq(tracker.data_file, "/db/characters.json")
end)

test("main series paths never reuse the previous book fallback candidates", function()
    local tracker = s.fresh()
    tracker._data_candidates = { "/book.sdr/characters.json" }
    tracker.getSeriesName = function() return "Series" end
    tracker.getSeriesDir = function() return "/series" end
    local lfs = require("libs/libkoreader-lfs")
    local old = lfs.attributes
    lfs.attributes = function() return "file" end
    local ok, err = pcall(function()
        eq(tracker:getDataFilePath(), "/series/Series.json")
        eq(tracker._data_candidates, nil)
    end)
    lfs.attributes = old
    assert(ok, err)
end)

test("main series discovery exposes read errors instead of counting corrupt files as empty", function()
    local tracker = s.fresh()
    tracker.getSeriesDir = function() return "/db" end
    tracker.storage = fake({ ["/db/Broken.json"] = "[" })
    local lfs = require("libs/libkoreader-lfs")
    local old = lfs.dir
    lfs.dir = function()
        local yielded = false
        return function() if not yielded then yielded = true; return "Broken.json" end end
    end
    local ok, err = pcall(function()
        local series = tracker:getAvailableSeries()
        eq(#series, 1); assert(type(series[1].load_error) == "string")
        assert(series[1].count ~= 0); assert(#s.shown > 0)
    end)
    lfs.dir = old
    assert(ok, err)
end)
