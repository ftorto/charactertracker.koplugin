local s = require("support")
local test, eq, entity = s.test, s.eq, s.entity
local Relationships = require("relationships")

test("known preset is limited to characters and legacy known stays custom", function()
    local function contains(values, wanted)
        for _, value in ipairs(values) do if value == wanted then return true end end
        return false
    end
    assert(contains(Relationships.presets("character", "character"), "known"))
    assert(not contains(Relationships.presets("character", "location"), "known"))
    assert(not contains(Relationships.presets("character", "faction"), "known"))
    eq(Relationships.inverse("known", false), "known")
    local legacy = { target = "Bob", type = "known" }
    Relationships.migrate(legacy, "character", "character")
    eq(legacy.type, "known"); eq(Relationships.isCustom(legacy), true)
end)

test("relationship edge helpers compare endpoints types and custom state", function()
    local edge = { target_id = "b", type = "ally" }
    Relationships.mark(edge, false)
    eq(Relationships.sameTarget(edge, { target_id = "b" }), true)
    eq(Relationships.sameTarget(edge, { target_id = "c" }), false)
    eq(Relationships.sameTarget({ target = "B", target_type = "character" },
        { target = "B", target_type = "character" }), true)
    eq(Relationships.sameTarget({ target = "B", target_type = "character" },
        { target = "B", target_type = "faction" }), false)

    local same = { target_id = "b", type = "ally" }
    Relationships.mark(same, false)
    eq(Relationships.sameEdge(edge, same), true)
    eq(Relationships.sameEdge(edge, { target_id = "b", type = "enemy" }), false)

    local custom = { target_id = "b", type = "ally" }
    Relationships.mark(custom, true)
    eq(Relationships.sameEdge(edge, custom), false)

    local edges = { edge, custom }
    eq(Relationships.findEdge(edges, { id = "b" }, "ally", false), edge)
    eq(Relationships.findEdge(edges, { id = "b" }, "ally", true), custom)
    eq(Relationships.findEdge(edges, { id = "c" }, "ally", false), nil)
end)

test("relationship migration converts approved legacy values without losing metadata", function()
    local cases = {
        { "father", "parent of" }, { "mother", "parent of" },
        { "son", "child of" }, { "daughter", "child of" },
        { "brother", "sibling of" }, { "sister", "sibling of" },
        { "spouse", "lover of" }, { "lover", "lover of" },
        { "servant", "works for" }, { "master", "boss of" }, { "mentor", "mentor of" },
    }
    local a, b = entity("a", "A"), entity("b", "B")
    for _, case in ipairs(cases) do
        a.relationships[#a.relationships + 1] = { target_id = "b", type = case[1], page = 42 }
    end
    local t = s.fresh({ a, b })
    eq(t:migrateData(true), true)
    for i, case in ipairs(cases) do
        eq(a.relationships[i].type, case[2], case[1]); eq(a.relationships[i].page, 42)
        eq(a.relationships[i].target_id, "b")
    end
    eq(#a.relationships, #cases)
    eq(t:migrateData(true), false)
end)

test("relationship migration respects endpoint types and preserves unmatched values", function()
    local a, l, f, f2, l2 = entity("a", "A"), entity("l", "L", "location"),
        entity("f", "F", "faction"), entity("f2", "F2", "faction"), entity("l2", "L2", "location")
    a.relationships = { { target_id = "l", type = "from_location" },
        { target_id = "f", type = "belongs_to_faction" },
        { target_id = "l", type = "father" }, { target_id = "absent", type = "father" },
        { target_id = "absent", type = "located" }, { target_id = "f", type = "unknown custom" } }
    f.relationships = { { target_id = "f2", type = "inside_faction" },
        { target_id = "l", type = "present_in" } }
    l.relationships = { { target_id = "l2", type = "inside_location" } }
    local t = s.fresh({ a, l, f, f2, l2 })
    eq(t:migrateData(true), true)
    local expected = { "from", "member of", "father", "father", "part of", "unknown custom" }
    for i, wanted in ipairs(expected) do eq(a.relationships[i].type, wanted) end
    eq(a.relationships[4].target_id, "absent"); eq(a.relationships[5].target_id, "absent")
    eq(f.relationships[1].type, "part of"); eq(f.relationships[2].type, "present_in")
    eq(l.relationships[1].type, "part of")
    eq(t:migrateData(true), false)
end)

test("relationship custom and occupied metadata survive migration", function()
    local a, b = entity("a", "A"), entity("b", "B")
    a.relationships = {
        { target_id = "b", type = "father", _charactertracker_relation_v1 = "charactertracker:custom:v1" },
        { target_id = "b", type = "father", _charactertracker_relation_v1 = { user = "data" } },
        { target_id = "b", type = "parent of" },
        { target_id = "missing", type = "located", _charactertracker_relation_v1 = "user value",
            _charactertracker_relation_v1_1 = "also user data" },
    }
    local t = s.fresh({ a, b })
    t:migrateData(true)
    eq(a.relationships[1].type, "father")
    eq(a.relationships[2].type, "parent of"); eq(a.relationships[2]._charactertracker_relation_v1.user, "data")
    local relation = require("relationships")
    eq(relation.inverse(a.relationships[3].type, relation.isCustom(a.relationships[3])), "parent of")
    eq(a.relationships[4].type, "part of"); eq(a.relationships[4].target_id, "missing")
    eq(a.relationships[4]._charactertracker_relation_v1, "user value")
    eq(a.relationships[4]._charactertracker_relation_v1_1, "also user data")
    eq(relation.isCustom(a.relationships[4]), false)
    eq(t:migrateData(true), false)
end)

test("normalize rejects malformed roots instead of producing an empty database", function()
    local model = s.model()
    for _, value in ipairs({ false, 3, "bad", { name = "not an array" }, { [2] = {} }, { false } }) do
        local objects, err = model.normalize(value)
        eq(objects, nil)
        assert(type(err) == "string" and err ~= "")
    end
    eq(model.normalize(nil), nil)
    eq(#assert(model.normalize({})), 0)
end)

test("normalize rejects malformed collections without changing input", function()
    local model = s.model()
    for _, field in ipairs({ "aliases", "notes", "relationships" }) do
        for _, malformed in ipairs({ "bad", false, { key = "hidden" }, { [2] = "sparse" } }) do
            local object = entity("a", "Arya")
            object[field] = malformed
            local objects, err = model.normalize({ object })
            eq(objects, nil)
            assert(type(err) == "string")
            eq(object[field], malformed)
        end
    end
end)

test("normalization never drops malformed entries silently", function()
    local model = s.model()
    for _, field in ipairs({ "aliases", "notes", "relationships" }) do
        local object = entity("a", "Arya")
        object[field] = { false }
        eq(model.normalize({ object }), nil)
    end
end)

test("legacy fields normalize while notes and user metadata survive", function()
    local source = { { name = "Arya", notes = { { text = "needle" }, "winter",
        { text = "context", page = 12 } }, custom = { source = "book" } } }
    local objects, changed = s.model().normalize(source)
    assert(objects and changed)
    local object = objects[1]
    eq(object.entity_type, "character")
    eq(object.notes[1], "needle")
    eq(object.notes[2], "winter")
    eq(object.notes[3].text, "context")
    eq(object.notes[3].page, 12)
    eq(object.custom.source, "book")
    eq(object.role, "")
    eq(object.rating, 0)
    eq(#object.aliases, 0)
    eq(#object.relationships, 0)
    eq(source[1].id, nil)
end)

test("normalize deduplicates aliases and drops the primary name", function()
    local object = entity("a", "Arya")
    object.aliases = { "Arya", "Cat", "cat", "  CAT  ", "ARYA" }
    local objects, changed = s.model().normalize({ object })
    assert(objects and changed)
    eq(#objects[1].aliases, 1)
    eq(objects[1].aliases[1], "Cat")
    eq(object.aliases[1], "Arya")
    local again, changed_again = s.model().normalize(objects)
    eq(changed_again, false)
    eq(again[1].aliases[1], "Cat")
end)

test("ratings become integers in 0 through 5 including nonfinite inputs", function()
    local ratings = { -9, 2.9, "4", 12, "bad", 0/0, math.huge, -math.huge }
    local expected = { 0, 2, 4, 5, 0, 0, 5, 0 }
    for index, rating in ipairs(ratings) do
        local object = entity("a", "Arya")
        object.rating = rating
        eq(assert(s.model().normalize({ object }))[1].rating, expected[index])
    end
end)

test("IDs remain unique without stealing later valid IDs", function()
    local objects, changed = s.model().normalize({ entity("same", "A"), entity("same", "B"),
        entity("", "C"), entity("ct-1", "D") })
    assert(objects and changed)
    assert(objects[1].id ~= "same" and objects[2].id ~= "same",
        "no duplicate owner may inherit the ambiguous identity")
    eq(objects[4].id, "ct-1")
    local seen = {}
    for _, object in ipairs(objects) do
        assert(type(object.id) == "string" and object.id ~= "" and not seen[object.id])
        seen[object.id] = true
    end
    local again, changed_again = s.model().normalize(objects)
    eq(changed_again, false)
    eq(again[2].id, objects[2].id)
end)

test("copy detaches nested metadata and handles shared references", function()
    local child = { text = "kept" }
    local source = { a = child, b = child }
    source.self = source
    local copy = s.model().copy(source)
    copy.a.text = "edited"
    eq(child.text, "kept")
    eq(copy.a, copy.b)
    eq(copy.self, copy)
    eq(s.model().copy("plain"), "plain")
end)

test("find returns all typed candidates once per object", function()
    local a, b, c = entity("a", "Rome", "location"), entity("b", "Rome", "faction"), entity("c", "Other")
    a.aliases = { "ROME", "Rome" }
    c.aliases = { "rome" }
    local objects = { a, b, c }
    eq(#s.model().find(objects, " Rome "), 3)
    local matches = s.model().find(objects, "ROME", "location")
    eq(#matches, 1)
    eq(matches[1], a)
    eq(#s.model().find(objects, "", "character"), 0)
    eq(#s.model().find(objects, nil), 0)
end)

test("find uses the supplied Unicode normalizer", function()
    local lower = require("ffi/utf8proc").lowercase
    local a = entity("a", "Éowyn")
    eq(s.model().find({ a }, "éowyn", "character", lower)[1], a)
end)

test("import keeps identity indexes current without quadratic name normalization", function()
    local source, calls = {}, 0
    for i = 1, 500 do source[i] = entity("id-" .. i, "Name " .. i) end
    local function normalize(name)
        calls = calls + 1
        return name:lower()
    end
    local result, added = s.model().import({}, source, normalize)
    eq(added, 500); eq(#result, 500); eq(result[500].name, "Name 500")
    assert(calls < 10000, "name normalization calls grew quadratically: " .. calls)
end)

test("import tracks added aliases and rejects collisions without mutating inputs", function()
    local model = s.model(); local codec = require("json_fixture")
    local dest = { entity("a", "A") }
    local first, second = entity("x", "A"), entity("y", "New Alias")
    first.aliases = { "New Alias", "new alias" }
    local source = { first, second }; local before_d, before_s = codec.encode(dest), codec.encode(source)
    local result, err = model.import(dest, source)
    eq(result, nil); assert(err:find("Ambiguous", 1, true))
    eq(codec.encode(dest), before_d); eq(codec.encode(source), before_s)
end)

test("import preserves typed and ambiguous legacy links and nested metadata", function()
    local model = s.model(); local codec = require("json_fixture")
    local a, b, c = entity("a", "Shared"), entity("b", "Shared", "location"), entity("c", "Source")
    c.relationships = { { target = "Shared", type = "ambiguous", info = { page = 3 } },
        { target = "Shared", target_type = "location", type = "visit" } }
    local imported = entity("a", "New")
    imported.relationships = { { target = "Missing", type = "unknown", info = { page = 3 } },
        { target = "Missing", type = "unknown", info = { page = 3 } } }
    local dest, source = { a, b, c }, { imported }
    local before_d, before_s = codec.encode(dest), codec.encode(source)
    local result, added = model.import(dest, source)
    eq(added, 1); eq(result[4].id, "ct-import-1")
    eq(result[3].relationships[1].target, "Shared"); eq(result[3].relationships[1].info.page, 3)
    eq(result[3].relationships[2].target_id, "b")
    eq(#result[4].relationships, 2); eq(result[4].relationships[1].target, "Missing")
    eq(result[4].relationships[2].target, "Missing")
    eq(result[4].relationships[2].info.page, 3)
    eq(result[4].relationships[1].info.page, 3)
    eq(codec.encode(dest), before_d); eq(codec.encode(source), before_s)
end)

test("main typed lookup distinguishes same-name types and untyped lookup stays ambiguous", function()
    local a, b = entity("a", "Rome", "location"), entity("b", "Rome", "faction")
    local tracker = s.fresh({ a, b })
    eq(tracker:getCharacterByName("rome"), nil)
    eq(tracker:getCharacterByName("rome", "location"), a)
    eq(tracker:getCharacterByName("rome", "faction"), b)
    eq(#tracker:getCharactersByName("rome"), 2)
end)

test("main ambiguous aliases never select an arbitrary object", function()
    local a, b = entity("a", "A"), entity("b", "B")
    a.aliases, b.aliases = { "Shared", "SHARED" }, { "shared" }
    local tracker = s.fresh({ a, b })
    eq(tracker:getCharacterByName("shared", "character"), nil)
    eq(#tracker:getCharactersByName("shared", "character"), 2)
    eq(tracker:resolveRelationshipTarget({ target = "Shared" }), nil)
end)

test("main normalizes Unicode names aliases and surrounding whitespace", function()
    local a = entity("a", "Éowyn")
    a.aliases = { "Σhadow", "Жanna" }
    local tracker = s.fresh({ a })
    for _, name in ipairs({ "éOWYN", " E\204\129owyn ", " σhadow ", "жanna" }) do
        eq(tracker:getCharacterByName(name), a)
    end
end)

test("normal addEntity permits same-name objects of different types", function()
    local tracker = s.fresh({ entity("a", "Rome", "location") })
    tracker:addEntity("Rome", "faction note", "faction")
    eq(#tracker.characters, 2)
    local added = tracker:getCharacterByName("rome", "faction")
    assert(added)
    eq(added.notes[1], "Faction note")
end)

test("migration preserves ambiguous and dangling legacy links and their metadata", function()
    local a, b, c = entity("a", "A"), entity("b", "Shared"), entity("c", "Shared", "location")
    a.relationships = { { target = "Shared", type = "ally", custom = "keep" },
        { target = "Gone", type = "friend" }, { target_id = "missing", type = "enemy" } }
    local tracker = s.fresh({ a, b, c })
    tracker:migrateData()
    local links = tracker.characters[1].relationships
    eq(#links, 3)
    eq(links[1].target, "Shared")
    eq(links[1].target_id, nil)
    eq(links[1].custom, "keep")
    eq(links[2].target, "Gone")
    eq(links[3].target_id, "missing")
end)

test("migration resolves unique aliases by ID without losing relationship metadata", function()
    local a, b = entity("a", "A"), entity("b", "B")
    b.aliases = { "Bee" }
    a.relationships = { { target = "Bee", type = "friend", custom = 7 } }
    local tracker = s.fresh({ a, b })
    eq(tracker:migrateData(), true)
    local link = tracker.characters[1].relationships[1]
    eq(link.target_id, "b")
    eq(link.custom, 7)
    eq(tracker:resolveRelationshipTarget(link), tracker.characters[2])
    eq(tracker:migrateData(), false)
end)

test("failed migration leaves the active objects intact and returns an error", function()
    local objects = { entity("a", "A") }
    local tracker = s.fresh(objects)
    objects[1].notes = "malformed"
    local changed, err = tracker:migrateData()
    eq(changed, nil)
    assert(type(err) == "string")
    eq(tracker.characters, objects)
    eq(objects[1].notes, "malformed")
end)

test("editing an alias rejects the object's Unicode-equivalent primary name", function()
    local a = entity("a", "Éowyn")
    a.aliases = { "Shieldmaiden" }
    local tracker = s.fresh({ a })
    tracker:showEditAliasDialog(a, 1)
    local dialog = s.shown[#s.shown]
    dialog.input = "éOWYN"
    dialog.buttons[1][2].callback()
    eq(a.aliases[1], "Shieldmaiden")
    eq(tracker._dirty, false)
end)

test("alias collision checking ignores other types but catches every same-type match", function()
    local a, b, c = entity("a", "A"), entity("b", "B"), entity("c", "C", "location")
    a.aliases, b.aliases, c.aliases = { "shared" }, { "shared" }, { "place" }
    local tracker = s.fresh({ a, b, c })
    eq(tracker:isAliasOrNameTaken("place", a), nil)
    eq(tracker:isAliasOrNameTaken("shared", a), "B")
end)

test("ID targets remain authoritative even when their fallback name is reused", function()
    local a = entity("a", "Namesake")
    local tracker = s.fresh({ a })
    eq(tracker:resolveRelationshipTarget({ target_id = "gone", target = "Namesake" }), nil)
    eq(tracker:resolveRelationshipTarget({ target_id = "a", target = "Wrong name" }), a)
end)

test("typed legacy links disambiguate names without guessing untyped links", function()
    local a, b = entity("a", "Rome", "location"), entity("b", "Rome", "faction")
    local tracker = s.fresh({ a, b })
    eq(tracker:resolveRelationshipTarget({ target = "Rome", target_type = "faction" }), b)
    eq(tracker:resolveRelationshipTarget({ target = "Rome", target_type = "character" }), nil)
end)

test("name matches returned to callers cannot corrupt the lookup index", function()
    local a = entity("a", "A")
    local tracker = s.fresh({ a })
    local matches = tracker:getCharactersByName("A")
    matches[1] = nil
    eq(tracker:getCharacterByName("A"), a)
end)

test("alias editing still accepts valid changes and rejects another own alias", function()
    local a = entity("a", "A")
    a.aliases = { "First", "Other" }
    local tracker = s.fresh({ a })
    tracker:showEditAliasDialog(a, 1)
    local dialog = s.shown[#s.shown]
    dialog.input = "OTHER"
    dialog.buttons[1][2].callback()
    eq(a.aliases[1], "First")
    tracker:showEditAliasDialog(a, 1)
    dialog = s.shown[#s.shown]
    dialog.input = " New "
    dialog.buttons[1][2].callback()
    eq(a.aliases[1], "New")
    eq(tracker:getCharacterByName("new"), a)
    eq(tracker:getCharacterByName("first"), nil)
end)

test("adding an already-known typed name opens that object without duplicating it", function()
    local a = entity("a", "Éowyn")
    local tracker = s.fresh({ a })
    local opened
    tracker.showCharacterDetail = function(_, object) opened = object end
    tracker:addEntity("éowyn", nil, "character")
    eq(#tracker.characters, 1)
    eq(opened, a)
end)

test("existing series importer keeps lookup buckets valid for added objects", function()
    local tracker = s.fresh({ entity("a", "A") })
    local b = entity("b", "B")
    b.aliases = { "Bee" }
    eq(tracker:mergeCharacters({ b, entity("c", "C") }), 2)
    eq(tracker:getCharacterByName("bee").id, "b")
    assert(tracker:getCharacterByName("bee") ~= b) -- Imports now publish detached snapshots.
    eq(tracker:getCharacterByName("C").id, "c")
end)

test("an unchanged migration preserves object identity for existing callers", function()
    local a = entity("a", "A")
    local tracker = s.fresh({ a })
    eq(tracker:migrateData(), false)
    eq(tracker:getCharacterByName("A"), a)
end)
