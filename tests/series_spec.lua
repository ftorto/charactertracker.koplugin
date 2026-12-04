local s = require("support")
local test, eq, entity = s.test, s.eq, s.entity
local Model = s.model()
local codec = require("json_fixture")
local normalize = require("ffi/utf8proc").lowercase

-- Faults are injected below the real storage implementation; all paths are virtual.
local function trackerFor(series, seed, fault)
    local tracker = s.fresh({ entity("book", "Book") })
    local settings = { character_tracker_series = series }
    tracker.ui.document = { file = "/virtual/book.epub" }
    tracker.ui.doc_settings = {
        readSetting = function(_, key) return settings[key] end,
        saveSetting = function(_, key, value) settings[key] = value end,
    }
    tracker._series_dir = "/virtual/series"
    tracker.getBookDataCandidates = function() return { "/virtual/book/characters.json" } end
    local files, writes = seed or {}, {}
    require("libs/libkoreader-lfs").attributes = function(path)
        return files[path] ~= nil and "file" or nil
    end
    local fs = {
        makePath = function() return true end,
        open = function(path, mode)
            if mode == "rb" then
                if files[path] == nil then return nil, "missing", 2 end
                return { read = function() return files[path] end, close = function() return true end }
            end
            writes[#writes + 1] = path
            if fault and fault(path, "write") then return nil, "injected write failure" end
            return { write = function(_, content) files[path] = content; return true end,
                close = function() return true end }
        end,
        rename = function(from, to) files[to], files[from] = files[from], nil; return true end,
        remove = function(path)
            if fault and fault(path, "remove") then return nil, "injected remove failure" end
            if files[path] == nil then return nil, "missing", 2 end
            files[path] = nil; return true
        end,
    }
    tracker.storage = require("storage").new{ json = codec, fs = fs }
    -- Deletion's filesystem boundary is independent of the checked storage facade.
    tracker.series_fs = fs
    tracker.data_file = series and "/virtual/series/" .. series .. ".json" or "/virtual/book/characters.json"
    return tracker, settings, files, writes
end

test("import and series linking migrate detached legacy graphs before publishing", function()
    local old, child = entity("old", "Parent"), entity("child", "Child")
    old.relationships = { { target_id = "child", type = "father", page = 7 } }
    local t = trackerFor(nil)
    assert(t:mergeCharacters({ old, child }))
    eq(t:getCharacterByName("Parent").relationships[1].type, "parent of")
    eq(old.relationships[1].type, "father")

    local path = "/virtual/series/Example.json"
    local linked, _, files = trackerFor(nil, { [path] = codec.encode({ old, child }) })
    assert(linked:linkToSeries("Example", path))
    local edge = linked:getCharacterByName("Parent").relationships[1]
    eq(edge.type, "parent of"); eq(edge.page, 7)
    eq(codec.decode(files[path])[1].relationships[1].type, "parent of")
end)

test("import retains migrated duplicate edges while coalescing matches across snapshots", function()
    local old, child = entity("old", "Parent"), entity("child", "Child")
    old.relationships = { { target_id = "child", type = "father" }, { target_id = "child", type = "mother" } }
    local t = trackerFor(nil)
    assert(t:mergeCharacters({ old, child }))
    local parent = t:getCharacterByName("Parent")
    eq(#parent.relationships, 2)
    eq(parent.relationships[1].type, "parent of"); eq(parent.relationships[2].type, "parent of")
    assert(t:mergeCharacters({ old, child }))
    eq(#t:getCharacterByName("Parent").relationships, 2)
end)

test("import merges existing-object relationships, metadata and aliases without touching snapshots", function()
    local a, b = entity("a", "Éowyn"), entity("b", "Rohan", "location")
    a.notes = { "first" }; a.role = "Captain"; a.rating = 1; a.origin = "old"
    local x, y = entity("x", "ÉOWYN"), entity("a", "Rohan", "location")
    x.aliases = { "White Lady", "Éowyn" }; x.notes = { "second", { text = "first", page = 7 } }
    x.role = "Shieldmaiden"; x.rating = 5; x.origin = "new"; x.color = "white"
    x.relationships = { { target_id = "a", type = "located" } }
    y.relationships = { { target_id = "x", type = "friend" } }
    local destination, source = { a, b }, { x, y }
    local before_dst, before_src = codec.encode(destination), codec.encode(source)
    local merged, count = Model.import(destination, source, normalize)
    assert(merged, count); eq(count, 0); eq(#merged, 2)
    eq(merged[1].id, "a"); eq(merged[1].name, "Éowyn")
    eq(merged[1].aliases[1], "White Lady"); eq(#merged[1].aliases, 1)
    eq(merged[1].rating, 5); eq(merged[1].role, "Captain"); eq(merged[1].color, "white")
    local notes = codec.encode(merged[1].notes)
    assert(notes:find("second", 1, true)); assert(notes:find("Shieldmaiden", 1, true))
    assert(notes:find("new", 1, true)); assert(notes:find('"page":7', 1, true))
    eq(merged[1].relationships[1].target_id, "b")
    eq(merged[2].relationships[1].target_id, "a")
    eq(codec.encode(source), before_src); eq(codec.encode(destination), before_dst)
    merged[1].notes[1] = "detached"; eq(a.notes[1], "first")
end)

test("import remaps colliding IDs for every source edge and never matches another type", function()
    local a = entity("same", "Tower", "location")
    local x, y = entity("same", "Tower"), entity("other", "Friend")
    x.relationships = { { target_id = "other", type = "ally" } }
    y.relationships = { { target_id = "same", type = "ally" } }
    local merged, count = Model.import({ a }, { x, y }, normalize)
    assert(merged, count); eq(count, 2); eq(#merged, 3)
    assert(merged[2].id ~= "same"); eq(merged[3].relationships[1].target_id, merged[2].id)
    eq(merged[2].relationships[1].target_id, merged[3].id); eq(x.id, "same")
end)

test("import rejects ambiguous same-type identities rather than silently conflating", function()
    local a, b = entity("a", "Alex"), entity("b", "Other")
    b.aliases = { "Alex" }
    local result, err = Model.import({ a, b }, { entity("x", "Alex") }, normalize)
    eq(result, nil); assert(type(err) == "string")
    result, err = Model.import({ a }, { entity("x", "Alex"), entity("y", "Alex") }, normalize)
    eq(result, nil); assert(type(err) == "string")
end)

test("import resolves unique legacy links, retains unresolved links and deduplicates edges", function()
    local a, b = entity("a", "A"), entity("b", "B")
    a.relationships = { { target_id = "b", type = "ally" } }
    local x, y = entity("x", "A"), entity("y", "B")
    x.relationships = { { target = "B", type = "ally" }, { target = "Missing", type = "enemy" } }
    local merged = assert(Model.import({ a, b }, { x, y }, normalize))
    eq(#merged[1].relationships, 2); eq(merged[1].relationships[1].target_id, "b")
    eq(merged[1].relationships[2].target, "Missing")
end)

test("import respects typed legacy links and canonicalizes authoritative ID fallbacks", function()
    local a, b, c = entity("a", "A"), entity("b", "Rome", "location"), entity("c", "Rome", "faction")
    a.relationships = { { target_id = "b", target = "old name", type = "located" } }
    local x, y, z = entity("x", "A"), entity("y", "Rome", "location"), entity("z", "Rome", "faction")
    x.relationships = { { target_id = "y", type = "located" },
        { target = "Rome", target_type = "faction", type = "ally" },
        { target_id = "missing", target = "Rome", type = "enemy" } }
    local merged = assert(Model.import({ a, b, c }, { x, y, z }, normalize))
    eq(#merged[1].relationships, 3)
    eq(merged[1].relationships[1].target, nil)
    eq(merged[1].relationships[2].target_id, "c")
    eq(merged[1].relationships[3].target_id, "missing")
end)

test("import does not discard pre-existing source self-links when adding an unrelated object", function()
    local object = entity("a", "A")
    object.relationships = { { target_id = "a", type = "custom", detail = "intentional" } }
    local merged = assert(Model.import({}, { object }, normalize))
    eq(#merged[1].relationships, 1); eq(merged[1].relationships[1].target_id, "a")
    eq(merged[1].relationships[1].detail, "intentional")
end)

local function rejectsWithoutMutation(destination, source)
    local before_destination, before_source = codec.encode(destination), codec.encode(source)
    local merged, err = Model.import(destination, source, normalize)
    eq(merged, nil); assert(type(err) == "string" and #err > 0)
    eq(codec.encode(destination), before_destination); eq(codec.encode(source), before_source)
end

test("import rejects destination legacy links newly captured by source names", function()
    local a = entity("a", "A")
    a.relationships = { { target = "B", type = "ally", detail = "unresolved" } }
    rejectsWithoutMutation({ a }, { entity("b", "B") })
end)

test("import rejects destination legacy links newly captured by imported aliases", function()
    local a, b = entity("a", "A"), entity("b", "B")
    a.relationships = { { target = "New alias", type = "ally" } }
    local source = entity("source-b", "B"); source.aliases = { "New alias" }
    rejectsWithoutMutation({ a, b }, { source })
end)

test("import resolves destination legacy links before source names make them ambiguous", function()
    local a, b = entity("a", "A"), entity("b", "B", "location")
    a.relationships = { { target = "B", type = "ally" } }
    local destination, source = { a, b }, { entity("other-b", "B", "faction") }
    local before_destination, before_source = codec.encode(destination), codec.encode(source)
    local merged, count = Model.import(destination, source, normalize)
    assert(merged, count); eq(count, 1)
    eq(merged[1].relationships[1].target_id, "b"); eq(merged[1].relationships[1].target, nil)
    eq(codec.encode(destination), before_destination); eq(codec.encode(source), before_source)
end)

test("import rejects source legacy links newly captured by destination names", function()
    local source = entity("s", "Source")
    source.relationships = { { target = "Foreign", type = "ally" } }
    rejectsWithoutMutation({ entity("foreign", "Foreign") }, { source })
end)

test("import rejects orphan source IDs that belong to foreign destination objects", function()
    local source = entity("s", "Source")
    source.relationships = { { target_id = "foreign", type = "ally", target = "Old name" } }
    rejectsWithoutMutation({ entity("foreign", "Unrelated") }, { source })
end)

test("import rejects orphan destination IDs captured by new source objects", function()
    local destination = entity("d", "Destination")
    destination.relationships = { { target_id = "foreign", type = "ally" } }
    rejectsWithoutMutation({ destination }, { entity("foreign", "Unrelated") })
end)

test("import reserves destination orphan IDs against generated import IDs", function()
    local destination = entity("same", "Destination")
    destination.relationships = { { target_id = "ct-import-1", type = "ally" } }
    local source = entity("same", "Source")
    local merged, count = Model.import({ destination }, { source }, normalize)
    assert(merged, count); eq(count, 1); assert(merged[2].id ~= "ct-import-1")
    eq(merged[1].relationships[1].target_id, "ct-import-1")
    eq(#Model.find(merged, "Source", "character", normalize), 1)
    eq(destination.relationships[1].target_id, "ct-import-1"); eq(source.id, "same")
end)

test("import reserves source orphan IDs against generated import IDs", function()
    local destination, source = entity("same", "Destination"), entity("same", "Source")
    source.relationships = { { target_id = "ct-import-1", type = "ally" } }
    local merged, count = Model.import({ destination }, { source }, normalize)
    assert(merged, count); eq(count, 1); assert(merged[2].id ~= "ct-import-1")
    eq(#merged[2].relationships, 1); eq(merged[2].relationships[1].target_id, "ct-import-1")
    eq(source.relationships[1].target_id, "ct-import-1"); eq(source.id, "same")
end)

test("import rejects orphan IDs captured by normalization-generated object IDs", function()
    local destination, source = entity("d", "Destination"), entity(nil, "Source")
    destination.relationships = { { target_id = "ct-1", type = "ally" } }
    rejectsWithoutMutation({ destination }, { source })
end)

test("new series names never guess lossy legacy paths and spaces differ from underscores", function()
    local tracker = trackerFor()
    local lfs = require("libs/libkoreader-lfs")
    local previous = lfs.attributes
    lfs.attributes = function(path) if path == "/virtual/series/Saga.json" then return "file" end end
    local ok, err = pcall(function()
        tracker:setSeriesName("Saga!"); eq(tracker:getDataFilePath(), "/virtual/series/Saga%21.json")
        tracker:setSeriesName("A B"); eq(tracker:getDataFilePath(), "/virtual/series/A_B.json")
        tracker:setSeriesName("A_B"); eq(tracker:getDataFilePath(), "/virtual/series/A%5FB.json")
    end)
    lfs.attributes = previous
    assert(ok, err)
end)

test("link persists an explicitly discovered legacy filename across reopen", function()
    local tracker, settings, files = trackerFor(nil, { ["/virtual/series/Legacy!.json"] = "[]" })
    eq(tracker:linkToSeries("Legacy!", "/virtual/series/Legacy!.json"), true)
    eq(settings.character_tracker_series, "Legacy!")
    eq(tracker:getDataFilePath(), "/virtual/series/Legacy!.json")
    tracker.data_file = nil
    eq(tracker:getDataFilePath(), "/virtual/series/Legacy!.json")
    assert(files["/virtual/series/Legacy!.json"])
end)

test("series discovery round-trips new names and picker passes discovered paths explicitly", function()
    local tracker = trackerFor(nil, { ["/virtual/series/A_B.json"] = "[]", ["/virtual/series/A%5FB.json"] = "[]",
        ["/virtual/series/Saga!.json"] = "[]" })
    local lfs = require("libs/libkoreader-lfs")
    local previous = lfs.dir
    lfs.dir = function()
        local entries, i = { "A_B.json", "A%5FB.json", "Saga!.json" }, 0
        return function() i = i + 1; return entries[i] end
    end
    local ok, err = pcall(function()
        local available = tracker:getAvailableSeries()
        eq(available[1].name, "A B"); eq(available[2].name, "A_B")
        local items
        tracker.showMenu = function(_, _, build) items = build(); return { close = function() end } end
        tracker:showLinkSeriesDialog(); items[3].callback()
        eq(tracker:getSeriesName(), "Saga!"); eq(tracker:getDataFilePath(), "/virtual/series/Saga!.json")
    end)
    lfs.dir = previous
    assert(ok, err)
end)

test("link source save failure preserves active graph, settings, dirty state and invalidates queued save", function()
    local tracker, settings, files = trackerFor("Old", {}, function(path) return path:find("/Old.json", 1, true) end)
    local graph = tracker.characters
    tracker:markDirty(); local stale = tracker._scheduled_save
    local ok, err = tracker:linkToSeries("New")
    eq(ok, nil); assert(err); eq(tracker.characters, graph); eq(settings.character_tracker_series, "Old")
    eq(tracker.data_file, "/virtual/series/Old.json"); eq(tracker._dirty, true)
    stale(); eq(files["/virtual/series/New.json"], nil)
end)

test("link target validation or write failure restores original active graph and dirty state", function()
    for _, failure in ipairs({ "read", "write", "ambiguous" }) do
        local seed = { ["/virtual/series/New.json"] = failure == "read" and "[" or "[]" }
        if failure == "ambiguous" then
            seed["/virtual/series/New.json"] = codec.encode({ entity("a", "Book"), entity("b", "Book") })
        end
        local tracker, settings, files = trackerFor("Old", seed, function(path)
            return failure == "write" and path:find("/New.json", 1, true)
        end)
        tracker:markDirty(); local graph = tracker.characters
        local ok, err = tracker:linkToSeries("New")
        eq(ok, nil, failure); assert(err); eq(settings.character_tracker_series, "Old")
        eq(tracker.characters, graph); eq(tracker._dirty, true); eq(tracker._load_error, nil)
        eq(tracker.data_file, "/virtual/series/Old.json")
        assert(files["/virtual/series/Old.json"])
    end
end)

test("successful linking writes merged graph before committing and rejects stale source saves", function()
    local a = entity("existing", "Book"); a.notes = { "destination" }
    local tracker, settings, files, writes = trackerFor("Old", { ["/virtual/series/New.json"] = codec.encode({ a }) })
    tracker.characters[1].notes = { "source" }; tracker:markDirty()
    local stale = tracker._scheduled_save
    eq(tracker:linkToSeries("New"), true)
    eq(settings.character_tracker_series, "New"); eq(tracker.characters[1].id, "existing")
    eq(#tracker.characters[1].notes, 2); eq(tracker._dirty, false)
    eq(#assert(tracker.storage.read("/virtual/series/New.json"))[1].notes, 2)
    local count = #writes; stale(); eq(#writes, count)
    assert(files["/virtual/series/Old.json"])
end)

test("unlink validates prior book data before changing settings and keeps prior-book semantics", function()
    for _, corrupt in ipairs({ true, false }) do
        local tracker, settings = trackerFor("Old", { ["/virtual/book/characters.json"] = corrupt and "["
            or codec.encode({ entity("prior", "Prior book") }) })
        tracker:markDirty(); local graph = tracker.characters
        tracker:unlinkFromSeries(); s.shown[#s.shown].ok_callback()
        if corrupt then
            eq(settings.character_tracker_series, "Old"); eq(tracker.characters, graph); eq(tracker._dirty, true)
        else
            eq(settings.character_tracker_series, nil); eq(tracker.characters[1].name, "Prior book")
            eq(tracker:getDataFilePath(), "/virtual/book/characters.json")
        end
    end
end)

test("unlink source failure leaves the series active without a success notice", function()
    local tracker, settings = trackerFor("Old", {}, function() return true end)
    tracker:markDirty(); local graph = tracker.characters
    tracker:unlinkFromSeries(); s.shown[#s.shown].ok_callback()
    eq(settings.character_tracker_series, "Old"); eq(tracker.characters, graph); eq(tracker._dirty, true)
    assert(not s.shown[#s.shown].text:find("Unlinked", 1, true))
end)

test("unlink destination write failure leaves settings, graph and dirty state unchanged", function()
    local tracker, settings = trackerFor("Old", { ["/virtual/book/characters.json"] = "[]" },
        function(path) return path:find("/book/characters.json", 1, true) end)
    tracker:markDirty(); local graph = tracker.characters
    tracker:unlinkFromSeries()
    local ok, err = s.shown[#s.shown].ok_callback()
    eq(ok, nil); assert(err); eq(settings.character_tracker_series, "Old")
    eq(tracker.characters, graph); eq(tracker._dirty, true)
end)

test("unlink missing book database restores an empty per-book list, never the shared objects", function()
    local tracker, settings, files = trackerFor("Old")
    tracker:unlinkFromSeries()
    eq(s.shown[#s.shown].ok_callback(), true)
    eq(settings.character_tracker_series, nil); eq(#tracker.characters, 0)
    eq(files["/virtual/book/characters.json"], "[]")
    eq(assert(tracker.storage.read("/virtual/series/Old.json"))[1].name, "Book")
end)

test("link backup recovery remains visible and imports the validated recovered graph", function()
    local tracker, settings, files = trackerFor(nil, { ["/virtual/series/New.json"] = "[",
        ["/virtual/series/New.json.bak"] = codec.encode({ entity("saved", "Recovered") }) })
    eq(tracker:linkToSeries("New"), true)
    eq(settings.character_tracker_series, "New"); eq(#tracker.characters, 2)
    assert(s.shown[#s.shown - 1].text:find("Recovered", 1, true))
    eq(assert(tracker.storage.read("/virtual/series/New.json"))[2].name, "Book")
    eq(codec.decode(files["/virtual/series/New.json.bak"])[1].name, "Recovered")
end)

test("deletion failure never announces success or switches active settings", function()
    local tracker, settings, files = trackerFor("Old", { ["/virtual/series/Old.json"] = "[]" },
        function(_, operation) return operation == "remove" end)
    tracker:markDirty(); local graph = tracker.characters; local done = false
    tracker:confirmDeleteSeries({ name = "Old", path = "/virtual/series/Old.json", count = 0 }, function() done = true end)
    s.shown[#s.shown].ok_callback()
    eq(settings.character_tracker_series, "Old"); eq(tracker.characters, graph); eq(done, false)
    assert(files["/virtual/series/Old.json"]); assert(not s.shown[#s.shown].text:find("Deleted", 1, true))
end)

test("active deletion validates book target first, removes backup and invalidates queued saves", function()
    for _, corrupt in ipairs({ true, false }) do
        local path = "/virtual/series/Old.json"
        local tracker, settings, files, writes = trackerFor("Old", { [path] = "[]", [path .. ".bak"] = "[]",
            ["/virtual/book/characters.json"] = corrupt and "[" or codec.encode({ entity("prior", "Prior") }) })
        tracker:markDirty(); local stale = tracker._scheduled_save
        tracker:confirmDeleteSeries({ name = "Old", path = path, count = 0 })
        s.shown[#s.shown].ok_callback()
        if corrupt then
            eq(settings.character_tracker_series, "Old"); assert(files[path])
        else
            eq(settings.character_tracker_series, nil); eq(tracker.characters[1].name, "Prior")
            eq(files[path], nil); eq(files[path .. ".bak"], nil)
            local count = #writes; stale(); eq(#writes, count); eq(files[path], nil)
        end
    end
end)

test("active deletion aborts on source or book destination failures before removing any series file", function()
    for _, failure in ipairs({ "source", "destination" }) do
        local path = "/virtual/series/Old.json"
        local tracker, settings, files = trackerFor("Old", { [path] = "[]", [path .. ".bak"] = "[]",
            ["/virtual/book/characters.json"] = "[]" }, function(filename, operation)
            return operation == "write" and filename:find(failure == "source" and "/series/Old.json"
                or "/book/characters.json", 1, true)
        end)
        tracker:markDirty(); local graph = tracker.characters
        tracker:confirmDeleteSeries({ name = "Old", path = path, count = 0 })
        local ok, err = s.shown[#s.shown].ok_callback()
        eq(ok, nil); assert(err); eq(settings.character_tracker_series, "Old")
        eq(tracker.characters, graph); eq(tracker._dirty, true)
        assert(files[path]); assert(files[path .. ".bak"])
    end
end)

test("primary deletion failure is checked even after backup removal", function()
    local path = "/virtual/series/Old.json"
    local tracker, settings, files = trackerFor("Old", { [path] = "[]" }, function(filename, operation)
        return filename == path and operation == "remove"
    end)
    tracker:markDirty(); local graph = tracker.characters
    tracker:confirmDeleteSeries({ name = "Old", path = path, count = 0 })
    local ok, err = s.shown[#s.shown].ok_callback()
    eq(ok, nil); assert(err); eq(settings.character_tracker_series, "Old")
    eq(tracker.characters, graph); eq(tracker._dirty, true); assert(files[path])
    assert(not s.shown[#s.shown].text:find("Deleted", 1, true))
end)

test("inactive failed primary deletion retains a validated copy recovered from backup", function()
    local path = "/virtual/series/Inactive.json"
    local backup = codec.encode({ entity("saved", "Only valid copy") })
    local tracker, settings, files = trackerFor("Old", { [path] = "[", [path .. ".bak"] = backup },
        function(filename, operation) return filename == path and operation == "remove" end)
    tracker:markDirty(); local graph = tracker.characters; local done = false
    tracker:confirmDeleteSeries({ name = "Inactive", path = path, count = 1 }, function() done = true end)
    local ok, err = s.shown[#s.shown].ok_callback()
    eq(ok, nil); assert(err); eq(done, false)
    eq(settings.character_tracker_series, "Old"); eq(tracker.characters, graph); eq(tracker._dirty, true)
    assert(not s.shown[#s.shown].text:find("Deleted", 1, true))
    local recovered, status = tracker.storage.read(path)
    assert(recovered, status); eq(recovered[1].name, "Only valid copy")
    assert(files[path] ~= nil or files[path .. ".bak"] ~= nil)
end)

test("inactive deletion aborts failed recovery without deleting its only valid backup", function()
    local path = "/virtual/series/Inactive.json"
    local tracker, settings, files = trackerFor("Old", { [path] = "[", [path .. ".bak"] = "[]" },
        function(filename, operation) return filename:find("/Inactive.json", 1, true) and operation == "write" end)
    local graph = tracker.characters
    tracker:confirmDeleteSeries({ name = "Inactive", path = path, count = 0 })
    local ok, err = s.shown[#s.shown].ok_callback()
    eq(ok, nil); assert(err); eq(files[path], "["); eq(files[path .. ".bak"], "[]")
    eq(settings.character_tracker_series, "Old"); eq(tracker.characters, graph)
    assert(not s.shown[#s.shown].text:find("Deleted", 1, true))
end)

test("deleting an inactive file with the same display name never unlinks the active file", function()
    local tracker, settings, files = trackerFor("Old", { ["/virtual/series/Other.json"] = "[]" })
    local graph = tracker.characters
    tracker:confirmDeleteSeries({ name = "Old", path = "/virtual/series/Other.json", count = 0 })
    eq(s.shown[#s.shown].ok_callback(), true)
    eq(settings.character_tracker_series, "Old"); eq(tracker.characters, graph)
    eq(files["/virtual/series/Other.json"], nil)
end)

test("main import rejects ambiguity without publishing a partial graph", function()
    local tracker = s.fresh({ entity("a", "A"), entity("b", "A") })
    local graph = tracker.characters
    local count, err = tracker:mergeCharacters({ entity("new", "New"), entity("x", "A") })
    eq(count, nil); assert(err); eq(tracker.characters, graph); eq(#tracker.characters, 2)
    eq(tracker._dirty, false)
end)

test("series options accurately label switching rather than renaming", function()
    local tracker = trackerFor("Old")
    tracker:showSeriesOptions()
    eq(s.shown[#s.shown].buttons[1][1].text, "Switch series")
end)
