local s = require("support")
local test, eq, entity = s.test, s.eq, s.entity
local Model = s.model()
local codec = require("json_fixture")
local normalize = require("ffi/utf8proc").lowercase

local function rejects(graph, survivor, absorbed)
    local before = codec.encode(graph)
    local result, err = Model.merge(graph, survivor, absorbed, normalize)
    eq(result, nil); assert(type(err) == "string" and err ~= "")
    eq(codec.encode(graph), before)
end

test("fusion retains a custom and a predefined relation with identical text", function()
    local a, b, target = entity("a", "A"), entity("b", "B"), entity("c", "C")
    a.relationships = { { target_id = "c", type = "parent of", _charactertracker_relation_v1 = "charactertracker:preset:v1" } }
    b.relationships = { { target_id = "c", type = "parent of", _charactertracker_relation_v1 = "charactertracker:custom:v1" } }
    local result = assert(Model.merge({ a, b, target }, "a", "b"))
    eq(#result[1].relationships, 2)
    eq(result[1].relationships[1]._charactertracker_relation_v1, "charactertracker:preset:v1")
    eq(result[1].relationships[2]._charactertracker_relation_v1, "charactertracker:custom:v1")
end)

-- Missing same-type/identity guards must fail without modifying caller data.
test("fusion rejects cross-type, missing, identical and duplicate identities", function()
    rejects({ entity("a", "A"), entity("b", "B", "location") }, "a", "b")
    rejects({ entity("a", "A"), entity("b", "B") }, "a", "missing")
    rejects({ entity("a", "A"), entity("b", "B") }, "a", "a")
    rejects({ entity("a", "A"), entity("a", "B") }, "a", "a")
    rejects({ entity("a", "A"), entity("b", "B"), entity("b", "C") }, "a", "b")
end)

test("fusion preserves survivor identity and combines aliases notes and conflicting metadata", function()
    local a, b = entity("a", "Éowyn"), entity("b", "White Lady")
    a.aliases = { "Shieldmaiden" }; a.notes = { "first" }; a.rating = 1
    a.role = "Captain"; a.origin = { book = 1 }
    b.aliases = { "ÉOWYN", "shieldmaiden", "Dernhelm" }
    b.notes = { "first", "second", { text = "context", page = 7 } }
    b.rating = 5; b.role = "Rider"; b.origin = { book = 2 }; b.color = "white"
    local graph = { a, b }; local before = codec.encode(graph)
    local result = assert(Model.merge(graph, "a", "b", normalize))
    eq(#result, 1); eq(result[1].id, "a"); eq(result[1].name, "Éowyn")
    eq(result[1].entity_type, "character"); eq(result[1].rating, 5); eq(result[1].role, "Captain")
    eq(table.concat(result[1].aliases, ","), "Shieldmaiden,White Lady,Dernhelm")
    eq(result[1].notes[1], "first"); eq(result[1].notes[2], "second")
    eq(result[1].notes[3].page, 7); eq(result[1].color, "white")
    local notes = codec.encode(result[1].notes)
    assert(notes:find("Rider", 1, true)); assert(notes:find("book", 1, true))
    eq(result[1].origin.book, 1); eq(codec.encode(graph), before)
    result[1].origin.book = 8; eq(a.origin.book, 1)
end)

test("fusion fills empty roles and supports every same-type pair", function()
    for _, kind in ipairs({ "character", "location", "faction" }) do
        local a, b = entity("a", "A", kind), entity("b", "B", kind)
        b.role = "leader"
        local result = assert(Model.merge({ a, b }, "a", "b"))
        eq(result[1].role, "leader"); eq(result[1].entity_type, kind)
    end
end)

test("fusion deduplicates pre-existing survivor aliases and notes including its own name", function()
    local a, b = entity("a", "Éowyn"), entity("b", "B")
    a.aliases = { "ÉOWYN", "Shieldmaiden", "shieldmaiden", "" }
    a.notes = { "same", "same", { text = "context", page = 2 }, { text = "context", page = 2 } }
    local result = assert(Model.merge({ a, b }, "a", "b", normalize))
    eq(table.concat(result[1].aliases, ","), "Shieldmaiden,B")
    eq(#result[1].notes, 2); eq(result[1].notes[2].page, 2)
    eq(#a.aliases, 4); eq(#a.notes, 4)
end)

test("fusion rejects ID repair that could capture orphan links", function()
    local a, b, c = entity("a", "A"), entity("b", "B"), entity("", "C")
    a.relationships = { { target_id = "ct-1", type = "unresolved" } }
    rejects({ a, b, c }, "a", "b")
end)

test("fusion keeps pre-existing self-links and documents duplicate edge metadata conflicts", function()
    local a, b, c = entity("a", "A"), entity("b", "B"), entity("c", "C")
    a.relationships = { { target_id = "a", type = "self" },
        { target_id = "c", type = "ally", detail = "first" } }
    b.relationships = { { target_id = "c", type = "ally", detail = "second", page = 7 } }
    local result = assert(Model.merge({ a, b, c }, "a", "b"))
    eq(#result[1].relationships, 2); eq(result[1].relationships[1].target_id, "a")
    eq(result[1].relationships[2].detail, "first"); eq(result[1].relationships[2].page, 7)
    assert(codec.encode(result[1].notes):find("second", 1, true))
end)

test("fusion redirects ID legacy and cyclic edges deduplicates and removes created self-links", function()
    local a, b, c = entity("a", "A"), entity("b", "B"), entity("c", "C", "location")
    b.aliases = { "Bee" }
    a.relationships = { { target_id = "b", type = "ally" }, { target_id = "c", type = "visits" } }
    b.relationships = { { target = "A", type = "ally" }, { target = "C", type = "visits" },
        { target = "Absent", type = "mystery" }, { target_id = "orphan", target = "B", type = "lost" } }
    c.relationships = { { target = "Bee", type = "knows" }, { target_id = "b", target = "old", type = "knows" },
        { target_id = "a", type = "knows" } }
    local result = assert(Model.merge({ a, b, c }, "a", "b"))
    eq(#result, 2); eq(#result[1].relationships, 3)
    eq(result[1].relationships[1].target_id, "c")
    eq(result[1].relationships[2].target, "Absent")
    eq(result[1].relationships[3].target_id, "orphan")
    eq(result[1].relationships[3].target, "B")
    eq(#result[2].relationships, 1); eq(result[2].relationships[1].target_id, "a")
    eq(result[2].relationships[1].target, nil)
end)

test("fusion resolves original snapshot before aliases change another identity", function()
    local a, b, c, d = entity("a", "A"), entity("b", "B"), entity("c", "C"), entity("d", "D")
    b.aliases = { "C" }
    d.relationships = { { target = "B", type = "knows" } }
    local result = assert(Model.merge({ a, b, c, d }, "a", "b"))
    eq(result[3].relationships[1].target_id, "a")
    eq(result[3].relationships[1].target, nil)
end)

test("fusion rejects ambiguous legacy identity even when removal would make it unique", function()
    local a, b, c = entity("a", "A"), entity("b", "Shared"), entity("c", "Shared")
    a.relationships = { { target = "Shared", type = "knows" } }
    rejects({ a, b, c }, "a", "b")
end)

test("fusion canonicalizes typed legacy identity without conflating cross-type names", function()
    local a, b, c = entity("a", "A"), entity("b", "Shared"), entity("c", "Shared", "location")
    a.relationships = { { target = "Shared", target_type = "location", type = "visits" } }
    local result = assert(Model.merge({ a, b, c }, "a", "b"))
    eq(result[1].relationships[1].target_id, "c")
end)

local function actionTracker(graph, fail)
    local tracker = s.fresh(graph)
    tracker.data_file = "/virtual/actions.json"
    tracker.storage = { write = function(path, objects)
        eq(path, "/virtual/actions.json")
        if fail then return nil, "injected action write failure" end
        tracker.saved = Model.copy(objects)
        return true
    end }
    return tracker
end

test("mergeObjects rejects stale tables cross-type and blocked databases in core", function()
    local a, b = entity("a", "A"), entity("b", "B")
    local tracker = actionTracker({ a, b })
    for _, pair in ipairs({ { Model.copy(a), b }, { a, Model.copy(b) }, { a, a } }) do
        local ok, err = tracker:mergeObjects(pair[1], pair[2])
        eq(ok, nil); assert(err); eq(tracker.characters[1], a); eq(tracker._dirty, false)
    end
    b.entity_type = "location"
    eq(tracker:mergeObjects(a, b), nil); eq(#tracker.characters, 2)
    b.entity_type = "character"; tracker._load_error = "blocked"
    eq(tracker:mergeObjects(a, b), nil); eq(#tracker.characters, 2)
end)

test("mergeObjects persists detached graph invalidates caches and returns current survivor", function()
    local a, b, c = entity("a", "A"), entity("b", "B"), entity("c", "C")
    c.relationships = { { target_id = "b", type = "ally" } }
    local tracker = actionTracker({ a, b, c }); tracker:getCharacterIndex(b)
    local callback_object
    eq(tracker:mergeObjects(a, b, function(object) callback_object = object end), true)
    eq(#tracker.saved, 2); eq(tracker._dirty, false)
    eq(tracker:getCharacterIndex(b), nil); eq(tracker:getCharacterIndex(a), nil)
    tracker:ensureIndexes()
    eq(tracker.character_by_id.b, nil); eq(callback_object, tracker.character_by_id.a)
    eq(tracker:getCharacterByName("B"), callback_object)
    eq(tracker.incoming_relationship_lookup.a[1].source_id, "c")
    eq(tracker:mergeObjects(a, c), nil)
end)

test("nature cycles all types preserving identity metadata and relationships", function()
    local a, b = entity("a", "A"), entity("b", "B")
    a.notes = { "note" }; a.role = "leader"; a.rating = 4
    a.relationships = { { target_id = "b", type = "ally" } }
    local tracker = actionTracker({ a, b }); local callbacks = 0
    for _, kind in ipairs({ "location", "faction", "character" }) do
        eq(tracker:cycleEntityType(a, function(object) eq(object, a); callbacks = callbacks + 1 end), true)
        eq(a.entity_type, kind); eq(tracker.saved[1].entity_type, kind)
        eq(a.id, "a"); eq(a.name, "A"); eq(a.notes[1], "note")
        eq(a.rating, 4); eq(a.role, "leader"); eq(a.relationships[1].target_id, "b")
        eq(tracker._dirty, false)
    end
    eq(callbacks, 3); eq(tracker:cycleEntityType(Model.copy(a)), nil)
    tracker._load_error = "blocked"; eq(tracker:cycleEntityType(a), nil)
    eq(a.entity_type, "character")
end)

test("nature preserves incoming typed legacy identity across the complete cycle", function()
    local a, b = entity("a", "A"), entity("b", "B")
    local edge = { target = "A", target_type = "character", type = "knows", page = 7 }
    b.relationships = { edge }
    local tracker = actionTracker({ a, b })
    eq(tracker:resolveRelationshipTarget(edge), a)
    for _, kind in ipairs({ "location", "faction", "character" }) do
        eq(tracker:cycleEntityType(a), true)
        tracker:ensureIndexes()
        eq(tracker:resolveRelationshipTarget(edge), a)
        eq(edge.target_id, "a"); eq(edge.target, nil); eq(edge.page, 7); eq(edge.type, "knows")
        eq(a.entity_type, kind); eq(tracker.saved[2].relationships[1].target_id, "a")
        eq(tracker.incoming_relationship_lookup.a[1].source_id, "b")
    end
end)

test("nature pins original unique legacy target before a namesake joins its type", function()
    local a, b, c = entity("a", "A"), entity("b", "B"), entity("c", "A", "location")
    local edge = { target = "A", target_type = "location", type = "visits" }
    b.relationships = { edge }
    local tracker = actionTracker({ a, b, c })
    eq(tracker:resolveRelationshipTarget(edge), c)
    eq(tracker:cycleEntityType(a), true)
    tracker:ensureIndexes()
    eq(tracker:resolveRelationshipTarget(edge), c)
    eq(edge.target_id, "c"); eq(tracker.saved[2].relationships[1].target_id, "c")
end)

test("nature rejects newly captured unresolved typed legacy links without any mutation", function()
    local a, b = entity("a", "A"), entity("b", "B")
    -- This valid edge must not be partially canonicalized when the later edge rejects the change.
    b.relationships = { { target = "A", target_type = "character", type = "knows" },
        { target = "A", target_type = "location", type = "unresolved" } }
    local tracker = actionTracker({ a, b }); local before = codec.encode(tracker.characters)
    local called = false
    local ok, err = tracker:cycleEntityType(a, function() called = true end)
    eq(ok, nil); assert(type(err) == "string" and #err > 0)
    eq(codec.encode(tracker.characters), before); eq(tracker._dirty, false)
    eq(tracker.saved, nil); eq(called, false)
end)

test("nature rejects ambiguous typed legacy links becoming uniquely rebound", function()
    local a, b, c = entity("a", "A"), entity("b", "B"), entity("c", "A")
    b.relationships = { { target = "A", target_type = "character", type = "knows" } }
    local tracker = actionTracker({ a, b, c }); local before = codec.encode(tracker.characters)
    eq(tracker:resolveRelationshipTarget(b.relationships[1]), nil)
    local ok, err = tracker:cycleEntityType(a)
    eq(ok, nil); assert(type(err) == "string" and #err > 0)
    eq(codec.encode(tracker.characters), before); eq(tracker.saved, nil)
    eq(tracker._dirty, false)
end)

test("nature leaves unaffected unresolved ambiguous and authoritative orphan edges intact", function()
    local a, b, c, d = entity("a", "A"), entity("b", "B"),
        entity("c", "Shared", "location"), entity("d", "Shared", "location")
    b.relationships = { { target = "Missing", target_type = "faction", type = "unknown" },
        { target = "Shared", target_type = "location", type = "ambiguous" },
        { target_id = "orphan", target = "A", target_type = "location", type = "orphan" } }
    local tracker = actionTracker({ a, b, c, d }); local before = codec.encode(b.relationships)
    eq(tracker:cycleEntityType(a), true)
    tracker:ensureIndexes()
    eq(codec.encode(b.relationships), before)
    eq(#tracker.saved[2].relationships, 3)
    for index, edge in ipairs(b.relationships) do
        local saved = tracker.saved[2].relationships[index]
        for key, value in pairs(edge) do eq(saved[key], value) end
        for key, value in pairs(saved) do eq(edge[key], value) end
    end
    for _, edge in ipairs(b.relationships) do eq(tracker:resolveRelationshipTarget(edge), nil) end
end)

test("nature save failure retains pinned legacy identity and dirty state", function()
    local a, b = entity("a", "A"), entity("b", "B")
    local edge = { target = "A", target_type = "character", type = "knows" }
    b.relationships = { edge }
    local tracker = actionTracker({ a, b }, true); local called = false
    local ok, err = tracker:cycleEntityType(a, function() called = true end)
    eq(ok, nil); eq(err, "injected action write failure")
    tracker:ensureIndexes()
    eq(tracker:resolveRelationshipTarget(edge), a); eq(edge.target_id, "a")
    eq(a.entity_type, "location"); eq(tracker._dirty, true); eq(called, false)
end)

test("inversion works across types retaining label and relationship metadata", function()
    local a, b = entity("a", "A"), entity("b", "B", "location")
    a.relationships = { { target = "B", type = "custom label", detail = "context" } }
    local tracker = actionTracker({ a, b }); local called = false
    eq(tracker:invertRelationship(a, 1, function() called = true end), true)
    eq(#a.relationships, 0); eq(#b.relationships, 1)
    eq(b.relationships[1].target_id, "a"); eq(b.relationships[1].target, nil)
    eq(b.relationships[1].type, "custom label"); eq(b.relationships[1].detail, "context")
    eq(#tracker.saved[1].relationships, 0); eq(called, true)
    tracker:ensureIndexes(); eq(tracker.incoming_relationship_lookup.a[1].source_id, "b")
end)

test("inversion coalesces an existing legacy reverse edge and removes original", function()
    local a, b = entity("a", "A"), entity("b", "B", "faction")
    a.relationships = { { target_id = "b", type = "ally" } }
    b.relationships = { { target = "A", type = "ally", detail = "keep" } }
    local tracker = actionTracker({ a, b })
    eq(tracker:invertRelationship(a, 1), true)
    eq(#a.relationships, 0); eq(#b.relationships, 1)
    eq(b.relationships[1].detail, "keep"); eq(#tracker.saved[1].relationships, 0)
end)

test("inversion coalesces only matching inverse presets while preserving custom twins and metadata", function()
    local a, b = entity("a", "A"), entity("b", "B")
    a.relationships = { { target_id = "b", type = "parent of", page = 42,
        _charactertracker_relation_v1 = "charactertracker:preset:v1" } }
    b.relationships = {
        { target_id = "a", type = "child of", extra = "keep", _charactertracker_relation_v1 = "charactertracker:preset:v1" },
        { target_id = "a", type = "child of", _charactertracker_relation_v1 = "charactertracker:custom:v1" },
    }
    local t = actionTracker({ a, b }, true)
    local ok, err = t:invertRelationship(a, 1)
    eq(ok, nil); eq(err, "injected action write failure"); eq(t._dirty, true)
    eq(#a.relationships, 0); eq(#b.relationships, 2)
    eq(b.relationships[1].page, 42); eq(b.relationships[1].extra, "keep")
    eq(b.relationships[2]._charactertracker_relation_v1, "charactertracker:custom:v1")
end)

test("inversion preserves unique and conflicting metadata on a reverse edge", function()
    local a, b = entity("a", "A"), entity("b", "B")
    a.relationships = { { target_id = "b", type = "ally", page = 42,
        detail = { book = 2 }, source_note = "valuable" } }
    b.relationships = { { target = "A", target_type = "character", type = "ally",
        detail = { book = 1 }, reverse_note = "keep" } }
    local tracker = actionTracker({ a, b })
    eq(tracker:invertRelationship(a, 1), true)
    local edge = b.relationships[1]
    eq(edge.target, "A"); eq(edge.target_id, nil); eq(edge.target_type, "character")
    eq(edge.page, 42); eq(edge.source_note, "valuable"); eq(edge.reverse_note, "keep")
    eq(edge.detail.book, 1); assert(codec.encode(b.notes):find('book', 1, true))
    assert(codec.encode(b.notes):find('2', 1, true))
    eq(tracker.saved[2].relationships[1].source_note, "valuable")
end)

test("inversion retains coalesced metadata and conflict notes after a write failure", function()
    local a, b = entity("a", "A"), entity("b", "B")
    a.relationships = { { target_id = "b", type = "ally", detail = "source", page = 8 } }
    b.relationships = { { target_id = "a", type = "ally", detail = "reverse" } }
    local tracker = actionTracker({ a, b }, true); local called = false
    local ok, err = tracker:invertRelationship(a, 1, function() called = true end)
    eq(ok, nil); eq(err, "injected action write failure"); eq(tracker._dirty, true)
    eq(called, false); eq(#a.relationships, 0); eq(b.relationships[1].page, 8)
    eq(b.relationships[1].detail, "reverse")
    assert(codec.encode(b.notes):find("source", 1, true))
end)

test("inversion rejects stale missing ambiguous and self targets without mutation", function()
    local a, b, c = entity("a", "A"), entity("b", "B"), entity("c", "B")
    a.relationships = { { target = "B", type = "ally" }, { target_id = "missing", target = "B", type = "lost" },
        { target_id = "a", type = "self" } }
    local tracker = actionTracker({ a, b, c }); local before = codec.encode(tracker.characters)
    for _, index in ipairs({ 1, 2, 3, 99 }) do
        local ok, err = tracker:invertRelationship(a, index)
        eq(ok, nil); assert(type(err) == "string")
    end
    eq(tracker:invertRelationship(Model.copy(a), 1), nil)
    eq(codec.encode(tracker.characters), before); eq(tracker._dirty, false)
end)

test("all object actions propagate save errors retain dirty edits and suppress success callbacks", function()
    for _, action in ipairs({ "merge", "cycle", "invert" }) do
        local a, b = entity("a", "A"), entity("b", "B")
        a.relationships = { { target_id = "b", type = "ally" } }
        local tracker = actionTracker({ a, b }, true); local called = false
        local callback = function() called = true end
        local ok, err
        if action == "merge" then ok, err = tracker:mergeObjects(a, b, callback)
        elseif action == "cycle" then ok, err = tracker:cycleEntityType(a, callback)
        else ok, err = tracker:invertRelationship(a, 1, callback) end
        eq(ok, nil); eq(err, "injected action write failure")
        eq(tracker._dirty, true); eq(called, false); eq(tracker._save_scheduled, false)
        assert(#s.shown > 0)
    end
end)
