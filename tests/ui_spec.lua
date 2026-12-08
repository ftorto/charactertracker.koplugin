local s = require("support")
local test, eq, entity = s.test, s.eq, s.entity
local UIManager = require("ui/uimanager")

local function tracker(objects, fail)
    local t = s.fresh(objects)
    t.data_file = "/virtual/ui.json"
    t.storage = { write = function()
        if fail then return nil, "injected UI write failure" end
        return true
    end }
    return t
end
local function last() return s.shown[#s.shown] end
local function menu() return last()[1] end
local function button(w, text)
    for _, row in ipairs(w.buttons_table or w.buttons or {}) do
        for _, b in ipairs(row) do
            if b.text == text or b.text:find(text, 1, true) == 1 then return b.callback end
        end
    end
    error("missing button: " .. text)
end
local function input(t, method, object, value, action, index)
    if index then t[method](t, object, index) else t[method](t, object) end
    local d = last(); d.input = value
    return button(d, action or "Save")
end
local function count(t)
    local n = 0
    for _ in pairs(t._view_refresh or {}) do n = n + 1 end
    return n
end

test('EPUB links default off while existing display options retain their defaults', function()
    local t = tracker({ entity('1', 'Alice') })
    t.ui.doc_settings = { readSetting = function() return { notes = false } end }
    t:loadDisplaySettings()
    eq(t:isDisplayOptionVisible('page_links'), false)
    eq(t:isDisplayOptionVisible('rating'), true)
    eq(t:isDisplayOptionVisible('notes'), false)
end)
test('display menu persists EPUB link toggle and cancels pending overlay on disable', function()
    local t = tracker({ entity('1', 'Alice') })
    local saved, invalidations = nil, 0
    t.ui.doc_settings = { readSetting = function() return { page_links = true } end,
        saveSetting = function(_, key, value) saved = value end }
    t.page_links = { invalidate = function() invalidations = invalidations + 1 end }
    t:loadDisplaySettings(); eq(t:isDisplayOptionVisible('page_links'), true)
    t:showDisplaySettings()
    local toggle
    for _, item in ipairs(menu().item_table) do
        if item.text:find('EPUB object links', 1, true) then toggle = item.callback end
    end
    assert(toggle, 'EPUB links missing from display settings')
    toggle(); eq(saved.page_links, false); eq(invalidations, 1)
end)
test('reader startup attaches links and page position reflow edits and closing invalidate them', function()
    local fixture = require('page_links_fixture')
    local t = fixture.tracker(fixture.document('Alice'))
    t.loadData = function() end
    t:onReaderReady()
    assert(t.page_links, 'reader overlay absent')
    eq(t.ui.view.view_modules.charactertracker_links, t.page_links)
    t.page_links.result_key = 'old'; t:onPageUpdate(); eq(t.page_links.result_key, nil)
    t.page_links.result_key = 'old'; t:onPosUpdate(); eq(t.page_links.result_key, nil)
    local layout = t.page_links.layout
    t:onDocumentRerendered(); assert(t.page_links.layout > layout)
    local generation = t.page_links.generation
    t:invalidateIndexes('names'); assert(t.page_links.generation > generation)
    t:onCloseDocument(); eq(t.page_links.closed, true)
end)

test("UI presents directional presets after choosing any target type", function()
    local cases = {
        { "character", "character", "Parent of", "parent of" },
        { "character", "location", "From", "from" },
        { "character", "faction", "Member of", "member of" },
        { "location", "character", "Origin of", "origin of" },
        { "location", "faction", "Base of", "base of" },
        { "location", "location", "Part of", "part of" },
        { "faction", "character", "Has member", "has member" },
        { "faction", "location", "Based in", "based in" },
        { "faction", "faction", "Contains", "contains" },
    }
    for _, case in ipairs(cases) do
        local a, b = entity("a", "A", case[1]), entity("b", "B", case[2])
        local t = tracker({ a, b })
        local picker = t:showAddRelationshipPicker(a)
        local tab = case[2] == "character" and 1 or case[2] == "location" and 2 or 3
        picker.tabs.buttons[1][tab].callback()
        eq(picker.menu.item_table[1].text, "B ★")
        picker.menu.item_table[1].callback()
        eq(#a.relationships, 0)
        local dialog = last(); assert(button(dialog, "Custom")); button(dialog, case[3])()
        eq(a.relationships[1].type, case[4]); eq(a.relationships[1].target_id, "b")
    end
end)

test("UI incoming labels and inversion use reciprocals but custom labels remain literal", function()
    for _, case in ipairs({ { "parent of", "child of", false }, { "member of", "has member", false },
        { "part of", "contains", false }, { "ally", "ally", false }, { "parent of", "parent of", true } }) do
        local a, b = entity("a", "A"), entity("b", "B")
        local t = tracker({ a, b })
        t:addRelationship(a, b, case[1], nil, case[3])
        local row = t:showRelationshipManager(b).menu.item_table[1].text
        assert(row:lower():find(case[2], 1, true), row)
        t:showCharacterDetail(b)
        assert(last().text:lower():find(case[2], 1, true))
        assert(t:invertRelationship(a, 1))
        eq(b.relationships[1].type, case[2]); eq(b.relationships[1].target_id, "a")
        t:migrateData(true)
        eq(b.relationships[1].type, case[2])
        if case[3] then
            eq(require("relationships").isCustom(b.relationships[1]), true)
        end
    end
end)

test("UI custom old preset string stays literal after reload and inversion", function()
    local a, b = entity("a", "A"), entity("b", "B")
    local t = tracker({ a, b })
    t:showRelationshipTypePicker(a, b); button(last(), "Custom")()
    local d = last(); d.input = "father"; button(d, "Add")()
    t:migrateData(true)
    eq(a.relationships[1].type, "father")
    assert(t:invertRelationship(a, 1)); eq(b.relationships[1].type, "father")
end)

test("UI translates presets to French without translating custom text", function()
    local gettext = require("gettext")
    gettext.current_lang = "fr_FR"
    local ok, err = pcall(function()
        local a, b = entity("a", "A"), entity("b", "B")
        local t = tracker({ a, b })
        t:showRelationshipTypePicker(a, b); button(last(), "Parent de")()
        assert(t:showRelationshipManager(b).menu.item_table[1].text:find("Enfant de", 1, true))
        t:addRelationship(a, b, "parent of", nil, true)
        assert(t:showRelationshipManager(a).menu.item_table[2].text:find("parent of", 1, true))
    end)
    gettext.current_lang = "C"
    assert(ok, err)
end)

test("UI known preset is reciprocal between characters and preserves custom known labels", function()
    local gettext = require("gettext")
    gettext.current_lang = "fr_FR"
    local ok, err = pcall(function()
        local a, b = entity("a", "Alice"), entity("b", "Bob")
        local t = tracker({ a, b })
        t:showRelationshipTypePicker(a, b); button(last(), "Connaît")()
        eq(a.relationships[1].type, "known")
        eq(t:showRelationshipManager(a).menu.item_table[1].text, "→ Connaît ... Bob")
        eq(t:showRelationshipManager(b).menu.item_table[1].text, "← Connaît ... Alice")
        assert(t:invertRelationship(a, 1))
        eq(b.relationships[1].type, "known")
        eq(t:showRelationshipManager(a).menu.item_table[1].text, "← Connaît ... Bob")
        t:addRelationship(a, b, "known", nil, true)
        t:migrateData(true)
        eq(t:showRelationshipManager(a).menu.item_table[2].text, "→ known ... Bob")
    end)
    gettext.current_lang = "C"
    assert(ok, err)
end)

test("UI known preset uses English label by default", function()
    local a, b = entity("a", "Alice"), entity("b", "Bob")
    local t = tracker({ a, b })
    t:showRelationshipTypePicker(a, b); button(last(), "Known")()
    eq(t:showRelationshipManager(b).menu.item_table[1].text, "← Known ... Alice")
end)

test("UI adding an object rejects capture without partially pinning legacy links", function()
    local a, b = entity("a", "Alice"), entity("b", "Source")
    b.relationships = { { target = "Alice", type = "known" },
        { target = "Bob", target_type = "character", type = "missing" } }
    local t = tracker({ a, b }); local called = false
    t:addEntity("Bob", nil, "character", function() called = true end)
    eq(#t.characters, 2); eq(b.relationships[1].target, "Alice")
    eq(b.relationships[1].target_id, nil); eq(b.relationships[2].target, "Bob")
    eq(t._dirty, false); eq(called, false)
    assert(last().text:find("Bob", 1, true))
end)

test("UI editing legacy and string notes preserves their representation and metadata", function()
    local a = entity("a", "Alice"); a.notes = { { text = "old", page = 42 }, "old string" }
    local t = tracker({ a })
    input(t, "showEditNoteDialog", a, "new", "Save", 1)()
    eq(type(a.notes[1]), "table"); eq(a.notes[1].text, "New"); eq(a.notes[1].page, 42)
    input(t, "showEditNoteDialog", a, "new string", "Save", 2)()
    eq(a.notes[2], "New string")
end)

test("UI saving a note capitalises only its first character", function()
    local a = entity("a", "Alice")
    local t = tracker({ a })
    input(t, "showAddNoteDialog", a, "  new note  ", "Save")()
    eq(a.notes[1], "New note")
    input(t, "showAddNoteDialog", a, "éowyn rides", "Save")()
    eq(a.notes[2], "Éowyn rides")
    eq(t._dirty, true)
end)

test("UI primary name selection swaps an alias with the current name", function()
    local a = entity("a", "Arya")
    a.aliases = { "Cat", "Arry" }
    local t = tracker({ a })
    t:showPrimaryNameDialog(a)
    eq(last().title, "Primary name of 'Arya'")
    button(last(), "Cat")()
    eq(a.name, "Cat"); eq(a.aliases[1], "Arya"); eq(a.aliases[2], "Arry")
    eq(t:getCharacterByName("Cat"), a); eq(t:getCharacterByName("Arya"), a)
    eq(t._dirty, true)
    t:showPrimaryNameDialog(a)
    button(last(), "Cat")()
    eq(a.name, "Cat"); eq(a.aliases[1], "Arya")
end)

test("UI primary name selection rejects a shifted alias index", function()
    local a = entity("a", "Arya")
    a.aliases = { "Cat", "Arry" }
    local t = tracker({ a })
    t:showPrimaryNameDialog(a)
    local choose = button(last(), "Cat")
    table.remove(a.aliases, 1)
    choose()
    eq(a.name, "Arya"); eq(a.aliases[1], "Arry"); eq(#a.aliases, 1)
end)

test("UI adding a namesake pins a previously unique untyped relationship", function()
    local location, source = entity("l", "Bob", "location"), entity("s", "Source")
    local edge = { target = "Bob", type = "visits" }; source.relationships = { edge }
    local t = tracker({ location, source }); local added
    t:addEntity("Bob", nil, "character", function(object) added = object end)
    assert(added); eq(#t.characters, 3); eq(edge.target_id, "l"); eq(edge.target, nil)
    t:ensureIndexes(); eq(t:resolveRelationshipTarget(edge), location)
end)

test("UI adding a namesake rejects changing an ambiguous legacy candidate set", function()
    local a, b = entity("a", "Bob"), entity("b", "Bob", "location")
    local source = entity("s", "Source")
    source.relationships = { { target = "Bob", type = "ambiguous" } }
    local t = tracker({ a, b, source }); local called = false
    t:addEntity("Bob", nil, "faction", function() called = true end)
    eq(#t.characters, 3); eq(source.relationships[1].target, "Bob")
    eq(source.relationships[1].target_id, nil); eq(t._dirty, false); eq(called, false)
    assert(last().text:find("Bob", 1, true))
end)

-- Missing registry notifications leave already-open real lists/sheets stale.
test("UI object list has three text tabs with sorted type-only rows", function()
    local a, z = entity("a", "Alpha"), entity("z", "Zulu")
    local l, f = entity("l", "Castle", "location"), entity("f", "Guild", "faction")
    local t = tracker({ z, f, l, a })
    local handle = t:showCharacterList()
    local tabs = handle.tabs.buttons[1]
    eq(#tabs, 3)
    eq(tabs[1].text, "Characters"); eq(tabs[2].text, "Locations"); eq(tabs[3].text, "Factions")
    eq(handle.menu.custom_title_bar[2], handle.tabs)
    assert(handle.menu.custom_title_bar:getHeight() >= handle.tabs:getSize().h)
    eq(#handle.menu.custom_title_bar:generateVerticalLayout(), 3)
    eq(#handle.menu.item_table, 2)
    eq(handle.menu.item_table[1].character, a); eq(handle.menu.item_table[2].character, z)
    for i, object in ipairs({ a, l, f }) do
        tabs[i].callback()
        eq(tabs[i].enabled_func(), false)
        if i > 1 then eq(#handle.menu.item_table, 1); eq(handle.menu.item_table[1].character, object) end
    end
    handle.menu.item_table[1].callback(); eq(last().title, "Guild (Faction)")
    tabs[1].callback(); eq(#handle.menu.item_table, 2)
    eq(#t.characters, 4)
end)

test("UI main list interleaves aliases with names and opens their owning object", function()
    local a, z = entity("a", "Alpha"), entity("z", "Zulu")
    local l, f = entity("l", "Castle", "location"), entity("f", "Guild", "faction")
    z.aliases = { "beta", "Aaron" }; l.aliases = { "Abbey" }; f.aliases = { "Order" }
    local t = tracker({ z, f, l, a })
    local handle = t:showCharacterList()
    local cases = {
        { names = { "Aaron", "Alpha ★", "beta", "Zulu ★" }, objects = { z, a, z, z }, label = "Character" },
        { names = { "Abbey", "Castle ★" }, objects = { l, l }, label = "Location" },
        { names = { "Guild ★", "Order" }, objects = { f, f }, label = "Faction" },
    }
    for tab, case in ipairs(cases) do
        handle.tabs.buttons[1][tab].callback()
        eq(#handle.menu.item_table, #case.names)
        for i, name in ipairs(case.names) do
            local row, object = handle.menu.item_table[i], case.objects[i]
            eq(row.text, name)
            assert(not row.text:find("aka", 1, true))
            assert(not row.text:find("\n", 1, true))
            eq(row.mandatory, #object.aliases > 0 and (#object.aliases .. " aliases") or nil)
            eq(row.character, object)
            row.callback(); eq(last().title, object.name .. " (" .. case.label .. ")")
        end
    end
    eq(#t.characters, 4)
end)

test("UI main list keeps names on the left and metadata on the right", function()
    local a, b = entity("a", "Alice"), entity("b", "Bob")
    a.aliases = { "Al" }; a.rating = 2; a.role = "main"; a.notes = { "note" }
    a.relationships = { { target_id = "b", type = "friend" } }
    b.relationships = { { target_id = "a", type = "friend" } }
    local t = tracker({ a, b }); local handle = t:showCharacterList()
    for i, name in ipairs({ "Al", "Alice ★" }) do
        local row = handle.menu.item_table[i]
        eq(row.text, name)
        eq(row.mandatory, "★★ · Main · 1 aliases · 2 relations · 1 notes")
        eq(row.character, a)
        row.callback(); eq(last().title, "Alice (Character)")
    end
    eq(handle.menu.item_table[3].text, "Bob ★")
    eq(handle.menu.item_table[3].mandatory, "2 relations")
end)

test("UI global, merge and relationship lists share alias rows and dispatch actions", function()
    local keeper, absorbed = entity("keeper", "Keeper"), entity("absorbed", "Zulu")
    absorbed.aliases = { "Alias" }
    local source, target = entity("source", "Source"), entity("target", "Castle", "location")
    target.aliases = { "Citadel" }
    local t = tracker({ keeper, absorbed, source, target })

    local global = t:showCharacterList()
    local function findItem(handle, text)
        for _, item in ipairs(handle.menu.item_table) do
            if item.text == text then return item end
        end
    end
    local global_alias = findItem(global, "Alias")
    assert(global_alias); eq(global_alias.character, absorbed)

    local merge = t:showMergePicker(keeper)
    local merge_alias = findItem(merge, "Alias")
    assert(merge_alias); eq(merge_alias.character, absorbed)
    merge_alias.callback()
    local confirmation = last()
    confirmation.ok_callback()
    local merged_aliases = t:getCharacterByName("Keeper").aliases
    local retained_alias = false
    for _, alias in ipairs(merged_aliases) do
        if alias == "Alias" then retained_alias = true end
    end
    assert(retained_alias)

    source = t:currentObject("source")
    local relationships = t:showAddRelationshipPicker(source)
    relationships.tabs.buttons[1][2].callback()
    local relation_alias = findItem(relationships, "Citadel")
    assert(relation_alias); eq(relation_alias.character.id, "target")
    relation_alias.callback()
    button(last(), "From")()
    eq(source.relationships[1].target_id, "target")
end)

test("UI main list refreshes alias rows after adding editing and deleting an alias", function()
    local a = entity("a", "Middle"); local t = tracker({ a })
    local handle = t:showCharacterList()
    input(t, "showAddAliasDialog", a, "Zulu", "Add")()
    eq(#handle.menu.item_table, 2)
    assert(handle.menu.item_table[2].text:find("Zulu", 1, true) == 1)
    input(t, "showEditAliasDialog", a, "Alpha", "Save", 1)()
    eq(#handle.menu.item_table, 2)
    assert(handle.menu.item_table[1].text:find("Alpha", 1, true) == 1)
    handle.menu.item_table[1].callback(); eq(last().title, "Middle (Character)")
    t:confirmDeleteAlias(a, 1); last().ok_callback()
    eq(#handle.menu.item_table, 1); eq(handle.menu.item_table[1].text, "Middle ★")
end)

test("UI empty object tabs stay selectable and refresh after additions", function()
    local t = tracker({})
    local handle = t:showCharacterList()
    for _, tab in ipairs(handle.tabs.buttons[1]) do
        tab.callback()
        eq(#handle.menu.item_table, 1)
        eq(handle.menu.item_table[1].enabled, false)
        eq(handle.menu.item_table[1].callback, nil)
        assert(handle.menu.item_table[1].text:find("No ", 1, true))
    end
    t:addEntity("Guild", nil, "faction")
    eq(handle.menu.item_table[1].character.name, "Guild")
    handle.close()
    local title = handle.menu.title
    handle.tabs.buttons[1][1].callback()
    eq(handle.menu.title, title); eq(count(t), 0)
end)

test("UI object tabs retain independent selections across open lists", function()
    local t = tracker({ entity("a", "A"), entity("l", "L", "location") })
    local first, second = t:showCharacterList(), t:showCharacterList()
    first.tabs.buttons[1][2].callback()
    eq(first.menu.item_table[1].character.id, "l")
    eq(second.menu.item_table[1].character.id, "a")
    eq(count(t), 2)
    first.close(); second.close(); eq(count(t), 0)
end)

test("UI relationship picker filters types and selects a location", function()
    local a, b = entity("a", "Alice"), entity("b", "Bob")
    local l, f = entity("l", "Castle", "location"), entity("f", "Guild", "faction")
    local t = tracker({ f, a, l, b })
    local handle = t:showAddRelationshipPicker(a)
    local tabs = handle.tabs and handle.tabs.buttons[1]
    assert(tabs, "relationship picker must provide type tabs")
    eq(#handle.menu.item_table, 1); eq(handle.menu.item_table[1].text, "Bob ★")
    tabs[3].callback(); eq(handle.menu.item_table[1].text, "Guild ★")
    tabs[2].callback(); eq(handle.menu.item_table[1].text, "Castle ★")
    handle.menu.item_table[1].callback()
    button(last(), "From")()
    eq(handle.menu.closed, true); eq(a.relationships[1].target_id, "l")
    eq(a.relationships[1].type, "from")
end)

test("UI relationship picker offers all target types without the source itself", function()
    local l, other = entity("l", "Castle", "location"), entity("o", "Village", "location")
    local t = tracker({ l, other, entity("a", "Alice"), entity("f", "Guild", "faction") })
    local handle = t:showAddRelationshipPicker(l)
    local tabs = handle.tabs and handle.tabs.buttons[1]
    assert(tabs, "relationship picker must provide type tabs")
    tabs[1].callback(); eq(handle.menu.item_table[1].text, "Alice ★")
    tabs[3].callback(); eq(handle.menu.item_table[1].text, "Guild ★")
    tabs[2].callback(); handle.menu.item_table[1].callback()
    button(last(), "Part of")()
    eq(l.relationships[1].target_id, "o"); eq(l.relationships[1].type, "part of")
end)

test("UI relationship picker refreshes the selected tab and closes with its source", function()
    local a, l = entity("a", "Alice"), entity("l", "Castle", "location")
    local t = tracker({ a, l })
    local handle = t:showAddRelationshipPicker(a)
    local tabs = handle.tabs.buttons[1]
    eq(handle.menu.item_table[1].text, "Castle ★")
    tabs[3].callback(); eq(handle.menu.item_table[1].enabled, false)
    t:addEntity("Guild", nil, "faction")
    eq(handle.menu.item_table[1].text, "Guild ★")
    eq(tabs[3].enabled_func(), false)
    t:deleteCharacter(a); last().ok_callback()
    eq(handle.menu.closed, true); eq(count(t), 0)
    tabs[2].callback(); eq(handle.menu.closed, true)
end)

test("UI faction relationship picker offers same-type and location targets", function()
    local f, other = entity("f", "Guild", "faction"), entity("o", "Order", "faction")
    local t = tracker({ f, other, entity("a", "Alice"), entity("l", "Castle", "location") })
    local handle = t:showAddRelationshipPicker(f)
    local tabs = handle.tabs.buttons[1]
    tabs[1].callback(); eq(handle.menu.item_table[1].text, "Alice ★")
    tabs[2].callback(); eq(handle.menu.item_table[1].text, "Castle ★")
    tabs[3].callback(); handle.menu.item_table[1].callback()
    button(last(), "Part of")()
    eq(f.relationships[1].target_id, "o"); eq(f.relationships[1].type, "part of")
end)

test("UI faction relationship picker adds a based-in link to a location", function()
    local faction, location = entity("f", "Guild", "faction"), entity("l", "Castle", "location")
    local t = tracker({ faction, location })
    local handle = t:showAddRelationshipPicker(faction)
    local tabs = handle.tabs.buttons[1]

    tabs[2].callback()
    eq(handle.menu.item_table[1].text, "Castle ★")
    handle.menu.item_table[1].callback()
    button(last(), "Based in")()

    eq(faction.relationships[1].target_id, "l")
    eq(faction.relationships[1].type, "based in")
end)

test("UI ambiguous picker filters candidates with independently refreshed tabs", function()
    local a, l = entity("a", "Shared"), entity("l", "Shared", "location")
    local t = tracker({ a, l, entity("f", "Other", "faction") })
    local first, second = t:showObjectCandidates({ a, l }), t:showObjectCandidates({ a, l })
    local tabs = first.tabs and first.tabs.buttons[1]
    assert(tabs, "candidate picker must provide type tabs")
    eq(first.menu.item_table[1].mandatory, "Character")
    tabs[3].callback(); eq(first.menu.item_table[1].enabled, false)
    tabs[2].callback(); eq(first.menu.item_table[1].mandatory, "Location")
    eq(second.menu.item_table[1].mandatory, "Character")
    input(t, "showRenameDialog", l, "Renamed", "Rename")()
    eq(first.menu.item_table[1].text, "Renamed ★")
    first.menu.item_table[1].callback(); eq(last().title, "Renamed (Location)")
    eq(first.menu.closed, true); second.close()
end)

test("UI object nature uses text in sheets lists relationships and pickers", function()
    local a, b, c = entity("a", "Alice"), entity("b", "Castle", "location"),
        entity("c", "Guild", "faction")
    a.relationships = { { target_id = "b", type = "from_location" } }
    c.relationships = { { target_id = "a", type = "knows" } }
    local t = tracker({ a, b, c })
    local labels = { a = "Character", b = "Location", c = "Faction" }
    t:showCharacterList()
    for _, row in ipairs(menu().item_table) do
        eq(row.text, "Alice ★"); eq(row.mandatory, "2 relations"); eq(row.shortcut, nil)
    end
    for _, object in ipairs({ a, b, c }) do
        t:showCharacterDetail(object)
        eq(last().title, object.name .. " (" .. labels[object.id] .. ")")
    end
    local detail = t:buildCharacterDetailText(a)
    assert(detail:find("from_location ... Castle [Location]", 1, true))
    assert(detail:find("knows ... Guild [Faction]", 1, true))
    t:showRelationshipManager(a)
    eq(menu().item_table[1].mandatory, "Faction")
    eq(menu().item_table[2].mandatory, "Location")
    eq(menu().item_table[1].shortcut, nil); eq(menu().item_table[2].shortcut, nil)
    t:showAddRelationshipPicker(a)
    for _, row in ipairs(menu().item_table) do
        eq(row.mandatory, nil)
        eq(row.shortcut, nil)
    end
    t:showObjectCandidates({ a, b, c })
    for _, row in ipairs(menu().item_table) do
        assert(row.mandatory == "Character" or row.mandatory == "Location" or row.mandatory == "Faction")
        eq(row.shortcut, nil)
    end
end)

test("UI detail relationship heading counts incoming and outgoing links like notes", function()
    local a, b, c, empty = entity("a", "Alice"), entity("b", "Bob"),
        entity("c", "Castle", "location"), entity("e", "Empty")
    a.relationships = { { target_id = "b", type = "friend" } }
    c.relationships = { { target_id = "a", type = "known" } }
    a.notes = { "note" }
    local t = tracker({ a, b, c, empty })
    t:showCharacterDetail(a)
    assert(last().text:find("Relationships (2)\n", 1, true))
    assert(last().text:find("Notes (1)\n", 1, true))
    assert(last().text:find("Notes (1)", 1, true) < last().text:find("Relationships (2)", 1, true))
    for _, object in ipairs({ b, c }) do
        t:showCharacterDetail(object)
        assert(last().text:find("Relationships (1)\n", 1, true))
    end
    t:showCharacterDetail(empty)
    assert(not last().text:find("Relationships", 1, true))
    t.display_settings = { relationships = false }
    t:showCharacterDetail(a)
    assert(not last().text:find("Relationships", 1, true))
end)

test("UI relationship manager displays direction then label and opposite object", function()
    local a, b = entity("a", "Alice"), entity("b", "Bob")
    local t = tracker({ a, b })
    t:addRelationship(a, b, "parent of", nil, false)
    eq(t:showRelationshipManager(a).menu.item_table[1].text, "→ Parent of ... Bob")
    eq(t:showRelationshipManager(b).menu.item_table[1].text, "← Child of ... Alice")
end)

test("UI detail relationships group factions characters and locations alphabetically", function()
    local pivot = entity("pivot", "Pivot")
    local outgoing = {
        { target_id = "loc-z", type = "located" },
        { target_id = "char-z", type = "friend" },
        { target_id = "fac-z", type = "ally" },
        { target_id = "loc-a", type = "located" },
        { target_id = "char-a", type = "friend" },
        { target_id = "fac-a", type = "ally" },
    }
    pivot.relationships = outgoing
    local faction_z, faction_a = entity("fac-z", "Zulu", "faction"), entity("fac-a", "Amber", "faction")
    local character_z, character_a = entity("char-z", "Zed"), entity("char-a", "Alice")
    local location_z, location_a = entity("loc-z", "Zenith", "location"), entity("loc-a", "Abbey", "location")
    local incoming_faction = entity("in-fac", "Birch", "faction")
    local incoming_character = entity("in-char", "Mira")
    local incoming_location = entity("in-loc", "Delta", "location")
    incoming_faction.relationships = { { target_id = "pivot", type = "ally" } }
    incoming_character.relationships = { { target_id = "pivot", type = "friend" } }
    incoming_location.relationships = { { target_id = "pivot", type = "located" } }
    local t = tracker({ pivot, faction_z, character_z, location_z, faction_a, character_a, location_a,
        incoming_faction, incoming_character, incoming_location })

    local lines = {}
    for line in t:buildCharacterDetailText(pivot):gmatch("[^\n]+") do
        if line:find("→", 1, true) or line:find("←", 1, true) then
            lines[#lines + 1] = line
        end
    end

    eq(#lines, 9)
    local names = { "Amber", "Birch", "Zulu", "Alice", "Mira", "Zed", "Abbey", "Delta", "Zenith" }
    for i, name in ipairs(names) do
        assert(lines[i]:find(name, 1, true), "relationship " .. i .. " should contain " .. name .. ", got " .. lines[i])
    end
end)

test("UI relationship manager groups incoming and outgoing rows by type and name", function()
    local pivot = entity("pivot", "Pivot")
    pivot.relationships = {
        { target_id = "loc-z", type = "located" },
        { target_id = "char-z", type = "friend" },
        { target_id = "fac-z", type = "ally" },
        { target_id = "loc-a", type = "located" },
        { target_id = "char-a", type = "friend" },
        { target_id = "fac-a", type = "ally" },
    }
    local entities = {
        entity("fac-z", "Zulu", "faction"), entity("fac-a", "Amber", "faction"),
        entity("char-z", "Zed"), entity("char-a", "Alice"),
        entity("loc-z", "Zenith", "location"), entity("loc-a", "Abbey", "location"),
        entity("in-fac", "Birch", "faction"), entity("in-char", "Mira"),
        entity("in-loc", "Delta", "location"),
    }
    entities[7].relationships = { { target_id = "pivot", type = "ally" } }
    entities[8].relationships = { { target_id = "pivot", type = "friend" } }
    entities[9].relationships = { { target_id = "pivot", type = "located" } }
    local objects = { pivot }
    for _, object in ipairs(entities) do objects[#objects + 1] = object end
    local t = tracker(objects)

    t:showRelationshipManager(pivot)
    local rows = menu().item_table
    local names = { "Amber", "Birch", "Zulu", "Alice", "Mira", "Zed", "Abbey", "Delta", "Zenith" }
    eq(#rows, #names + 1)
    for i, name in ipairs(names) do
        assert(rows[i].text:find(name, 1, true), "relationship " .. i .. " should contain " .. name .. ", got " .. rows[i].text)
    end
    eq(rows[#rows].text, "+ Add relationship")
end)

test("UI rating rename and deletion refresh every open list and sheet", function()
    local a, z = entity("a", "Alpha"), entity("z", "Zulu")
    local t = tracker({ z, a })
    t:showCharacterList(); local list = menu()
    eq(list.item_table[1].character.id, "a")
    t:showCharacterDetail(a); local sheet = last()
    button(sheet, "★ Rate")(); button(last(), "★★★")()
    eq(list.item_table[1].text, "Alpha ★")
    assert(list.item_table[1].mandatory:find("★★★", 1, true))
    assert(sheet.text:find("★★★", 1, true))
    input(t, "showRenameDialog", a, "Zzz", "Rename")()
    eq(list.item_table[2].character.id, "a"); assert(sheet.title:find("Zzz", 1, true))
    local old_row = list.item_table[2]
    t:deleteCharacter(a); last().ok_callback()
    eq(#list.item_table, 1); eq(sheet.closed, true)
    local shown = #s.shown; old_row.callback(); eq(#s.shown, shown)
end)

test("UI rating refreshes each open sheet only once even when saving fails", function()
    local a, b = entity("a", "Alpha"), entity("b", "Beta")
    local t = tracker({ a, b }, true)
    local first, second = t:showCharacterDetail(a), t:showCharacterDetail(b)
    button(first, "★ Rate")(); button(last(), "★★★")()
    eq(first.reinits, 1); eq(second.reinits, 1)
    assert(first.text:find("★★★", 1, true)); eq(t:saveData(), nil); eq(t._dirty, true)
    eq(first.reinits, 1); eq(second.reinits, 1)
end)

test("UI note manager refreshes once and preserves explicit completion callbacks", function()
    local a = entity("a", "Alpha"); local t = tracker({ a })
    local sheet = t:showCharacterDetail(a)
    button(sheet, "Notes")(); local manager = menu()
    local original, calls = manager.switchItemTable, 0
    manager.switchItemTable = function(self, ...) calls = calls + 1; return original(self, ...) end
    manager.item_table[1].callback(); local d = last(); d.input = "new note"; button(d, "Save")()
    eq(calls, 1); eq(sheet.reinits, 1); eq(a.notes[1], "New note")
    local called = 0
    t:showRatingDialog(a, function() called = called + 1 end); button(last(), "★★★★★")()
    eq(called, 1)
end)

test("UI Nature cycles in one tap and refreshes despite failed save", function()
    local a = entity("a", "Alpha")
    local t = tracker({ a }, true)
    local handle = t:showCharacterList(); local list = menu()
    t:showCharacterDetail(a); local sheet = last()
    for _, kind in ipairs({ "location", "faction", "character" }) do
        button(sheet, "Nature")()
        eq(a.entity_type, kind)
        eq(list.item_table[1].character, nil)
        local tab_index = kind == "location" and 2 or kind == "faction" and 3 or 1
        handle.tabs.buttons[1][tab_index].callback()
        eq(list.item_table[1].character.entity_type, kind)
        local label = kind == "location" and "Location" or kind == "faction" and "Faction" or "Character"
        eq(sheet.title, "Alpha (" .. label .. ")")
        eq(list.item_table[1].mandatory, nil)
        eq(list.item_table[1].shortcut, nil)
    end
    eq(t._dirty, true)
end)

test("UI Merge picker filters sorts confirms and refreshes detached dirty graph", function()
    local a, b, c, x = entity("a", "Keeper"), entity("b", "Zulu"),
        entity("c", "Alpha"), entity("x", "Elsewhere", "location")
    local t = tracker({ b, a, x, c }, true)
    t:showCharacterList(); local list = menu()
    t:showCharacterDetail(b); local absorbed_sheet = last()
    t:showCharacterDetail(a); local sheet = last()
    button(sheet, "Merge")(); local picker = menu()
    eq(#picker.item_table, 2); eq(picker.item_table[1].text, "Alpha ★")
    eq(picker.item_table[2].text, "Zulu ★"); picker.item_table[2].callback()
    local confirm = last(); assert(confirm.text:find("Keeper", 1, true)); assert(confirm.text:find("Zulu", 1, true))
    eq(#t.characters, 4); confirm.ok_callback()
    eq(#t.characters, 3); eq(#list.item_table, 3); eq(absorbed_sheet.closed, true)
    eq(list.item_table[3].character, t:getCharacterByName("Keeper"))
    list.item_table[3].callback(); eq(last().title, "Keeper (Character)")
    assert(sheet.text:find("Zulu", 1, true)); eq(t._dirty, true)
    button(sheet, "★ Rate")(); button(last(), "★★★★★")()
    eq(t:getCharacterByName("Keeper").rating, 5); eq(a.rating, 0)
end)

test("UI Invert from incoming or outgoing rows supports cross-type and failed saves", function()
    for _, incoming in ipairs({ false, true }) do
        local a, b = entity("a", "A"), entity("b", "B", "location")
        a.relationships = { { target_id = "b", type = "exact custom label" } }
        local t = tracker({ a, b }, true)
        t:showCharacterDetail(a); local sheet = last()
        t:showRelationshipManager(incoming and b or a); local list = menu()
        list.item_table[1].callback(); button(last(), "Invert")()
        eq(#a.relationships, 0); eq(b.relationships[1].target_id, "a")
        eq(b.relationships[1].type, "exact custom label")
        assert(sheet.text:find("←", 1, true)); eq(#list.item_table, 2)
        assert(list.item_table[1].text:find(incoming and "→" or "←", 1, true))
    end
end)

test("UI changes relationship type from either endpoint without losing metadata", function()
    for _, incoming in ipairs({ false, true }) do
        local a, b = entity("a", "A"), entity("b", "B", "location")
        local edge = { target_id = "b", type = "from_location", custom = "preserved" }
        a.relationships = { edge }
        local t = tracker({ a, b })
        t:showCharacterDetail(a); local sheet = last()
        t:showRelationshipManager(incoming and b or a); local list = menu()
        list.item_table[1].callback(); button(last(), "Change type")()
        button(last(), "Lives in")()
        eq(#a.relationships, 1); eq(a.relationships[1], edge)
        eq(edge.target_id, "b"); eq(edge.type, "lives in"); eq(edge.custom, "preserved")
        assert(list.item_table[1].text:find(incoming and "Home to" or "Lives in", 1, true))
        assert(sheet.text:find("Lives in", 1, true)); eq(t._dirty, true)
    end
end)

test("UI changes a relationship to a custom type and back to a special type", function()
    local a, b = entity("a", "A"), entity("b", "B", "location")
    a.relationships = { { target_id = "b", type = "from_location" } }
    local t = tracker({ a, b })
    local list = t:showRelationshipManager(a).menu
    list.item_table[1].callback(); button(last(), "Change type")(); button(last(), "Custom")()
    local dialog = last(); dialog.input = "  rival  "; button(dialog, "Save")()
    eq(a.relationships[1].type, "rival")
    list.item_table[1].callback(); button(last(), "Change type")(); button(last(), "From")()
    eq(a.relationships[1].type, "from")
end)

test("UI changes a faction-to-location relationship to a custom present in", function()
    local faction, location = entity("f", "Guild", "faction"), entity("l", "Castle", "location")
    faction.relationships = { { target_id = "l", type = "custom" } }
    local t = tracker({ faction, location })

    t:showRelationshipManager(faction).menu.item_table[1].callback()
    button(last(), "Change type")()
    button(last(), "Custom")()
    local dialog = last(); dialog.input = "present_in"; button(dialog, "Save")()

    eq(faction.relationships[1].type, "present_in")
end)

test("UI type editing cannot mutate deleted or shifted relationships", function()
    local a, b, c = entity("a", "A"), entity("b", "B"), entity("c", "C")
    local first, second = { target_id = "b", type = "friend" }, { target_id = "c", type = "ally" }
    a.relationships = { first, second }
    local t = tracker({ a, b, c })
    t:showRelationshipActionsDialog(a, 2); button(last(), "Change type")()
    local choose = button(last(), "Enemy")
    table.remove(a.relationships, 1); choose()
    eq(second.type, "enemy")
    t:showRelationshipActionsDialog(a, 1); button(last(), "Change type")()
    choose = button(last(), "Friend")
    table.remove(a.relationships, 1); choose()
    eq(#a.relationships, 0); eq(second.type, "enemy")
end)

test("UI type editing leaves unresolved links intact", function()
    local a = entity("a", "A")
    local edge = { target = "Unknown person", type = "friend", extra = "keep" }
    a.relationships = { edge }
    local t = tracker({ a })
    local list = t:showRelationshipManager(a).menu
    list.item_table[1].callback(); button(last(), "Change type")(); button(last(), "Custom")()
    local dialog = last(); dialog.input = "ally"; button(dialog, "Save")()
    eq(edge.type, "ally"); eq(edge.target, "Unknown person"); eq(edge.extra, "keep")
end)

test("UI type editing rejects an existing relationship to the same target", function()
    local a, b = entity("a", "A"), entity("b", "B")
    a.relationships = { { target_id = "b", type = "friend" }, { target_id = "b", type = "enemy" } }
    local t = tracker({ a, b })
    t:migrateData(true)
    t:showRelationshipActionsDialog(a, 1); button(last(), "Change type")(); button(last(), "Enemy")()
    eq(a.relationships[1].type, "friend"); eq(#a.relationships, 2)
    assert(last().text:find("already exists", 1, true))
end)

test("UI custom type editing rejects empty input and stale or protected edges", function()
    local a, b = entity("a", "A"), entity("b", "B")
    local edge = { target_id = "b", type = "friend" }; a.relationships = { edge }
    local t = tracker({ a, b })
    t:showRelationshipActionsDialog(a, 1); button(last(), "Change type")(); button(last(), "Custom")()
    local dialog = last(); dialog.input = "   "; button(dialog, "Save")()
    eq(edge.type, "friend"); eq(t._dirty, false)
    t:showRelationshipActionsDialog(a, 1); button(last(), "Change type")(); button(last(), "Custom")()
    dialog = last(); dialog.input = "rival"; local save = button(dialog, "Save")
    t._load_error = "protected"; save(); eq(edge.type, "friend")
    t._load_error = nil
    t:showRelationshipActionsDialog(a, 1); button(last(), "Change type")(); button(last(), "Custom")()
    dialog = last(); dialog.input = "rival"; save = button(dialog, "Save")
    table.remove(a.relationships, 1); save(); eq(edge.type, "friend")
end)

test("UI registry cleans on native menu sheet and external container closure", function()
    local a = entity("a", "A"); local t = tracker({ a })
    t:showCharacterList(); local container = last(); local list = menu()
    t:showCharacterDetail(a); local sheet = last()
    eq(count(t), 2); sheet:onClose(); eq(count(t), 1)
    list:onClose(); eq(count(t), 0)
    local closes = 0
    local h = t:showMenu("Test", function() return {} end, function() closes = closes + 1 end)
    UIManager:close(last()); eq(count(t), 0); h.close(); eq(closes, 1)
    eq(container.closed, true)
end)

test("UI ambiguous highlights and typed additions select candidates without duplicates", function()
    local a, b, c = entity("a", "Shared"), entity("b", "Shared", "location"), entity("c", "Shared")
    local t = tracker({ a, b, c })
    t:onAssignHighlightToCharacter({ text = "Shared" }); local picker = menu()
    eq(#t.characters, 3); eq(#picker.item_table, 2)
    eq(picker.item_table[1].mandatory, "Character")
    picker.custom_title_bar[2].buttons[1][2].callback()
    eq(picker.item_table[1].mandatory, "Location")
    picker.item_table[1].callback(); assert(last().title:find("(Location)", 1, true))
    t:addCharacter("Shared"); eq(#t.characters, 3); eq(#menu().item_table, 2)
end)

test("UI highlight immediately creates a default character without storing an anchor", function()
    local t = tracker({})
    local selection = { text = "  Éowyn  ", pos0 = "start", pos1 = "end", page = 42 }
    t:onAssignHighlightToCharacter(selection)
    eq(#t.characters, 1)
    local object = t.characters[1]
    eq(object.name, "Éowyn"); eq(object.entity_type, "character")
    eq(#object.notes, 0); eq(#object.relationships, 0)
    eq(object.pos0, nil); eq(object.pos1, nil); eq(object.page, nil)
    eq(object.highlight, nil); eq(object.anchor, nil)
    assert(last().title:find("Éowyn", 1, true)); assert(last().text)
    eq(selection.text, "  Éowyn  ")
    object.aliases = { "White Lady" }; t:invalidateIndexes()
    t:onAssignHighlightToCharacter({ text = "White Lady" })
    eq(#t.characters, 1); assert(last().title:find("Éowyn", 1, true))
end)

test("UI relationship rows open the other endpoint from either direction", function()
    local a, b = entity("a", "A"), entity("b", "B", "location")
    a.relationships = { { target_id = "b", type = "located" } }
    local t = tracker({ a, b })
    for _, case in ipairs({
        { object = a, open = "Open 'B'", title = "B (Location)" },
        { object = b, open = "Open 'A'", title = "A (Character)" },
    }) do
        t:showRelationshipManager(case.object)
        menu().item_table[1].callback()
        local actions = last()
        eq(actions.title, "A ... located ... B")
        button(actions, case.open)()
        eq(last().title, case.title); assert(last().text)
    end
end)

test("UI stale legacy editors cannot mutate detached or removed objects", function()
    for _, edit in ipairs({
        { "showAddNoteDialog", "note", "Save" }, { "showAddAliasDialog", "alias", "Add" },
        { "showRenameDialog", "Changed", "Rename" }, { "showEditNoteDialog", "new", "Save", 1 },
        { "showEditAliasDialog", "new", "Save", 1 },
    }) do
        local a, b = entity("a", "A"), entity("b", "B")
        a.notes = { "original" }; a.aliases = { "Original" }
        local t = tracker({ a, b })
        local callback = input(t, edit[1], a, edit[2], edit[3], edit[4])
        assert(t:mergeObjects(a, b)); callback()
        eq(a.name, "A"); eq(a.notes[1], "original"); eq(#a.notes, 1); eq(a.aliases[1], "Original"); eq(#a.aliases, 1)
        eq(t:getCharacterByName("A").name, "A")
    end
end)

test("UI stale rating role relation and delete confirmations cannot affect replacements", function()
    local a, b, c = entity("a", "A"), entity("b", "B"), entity("c", "C")
    a.relationships = { { target_id = "c", type = "friend" } }
    local t = tracker({ a, b, c })
    t:showRatingDialog(a); local rate = button(last(), "★★★★★")
    t:showRoleDialog(a); local role = button(last(), "Main")
    t:showCustomRelationshipDialog(a, c); local d = last(); d.input = "new"; local add = button(d, "Add")
    t:confirmDeleteRelationship(a, 1); local del_rel = last().ok_callback
    t:deleteCharacter(a); local del = last().ok_callback
    assert(t:mergeObjects(a, b)); rate(); role(); add(); del_rel(); del()
    eq(a.rating, 0); eq(a.role, ""); eq(#a.relationships, 1)
    eq(#t.characters, 2); eq(t:getCharacterByName("A").rating, 0)
end)

test("UI shifted relationship indices never invert or delete the wrong edge", function()
    for _, action in ipairs({ "Invert", "Delete" }) do
        local a, b, c = entity("a", "A"), entity("b", "B"), entity("c", "C")
        a.relationships = { { target_id = "b", type = "first" }, { target_id = "c", type = "second" } }
        local t = tracker({ a, b, c })
        t:showRelationshipActionsDialog(a, 2); local callback = button(last(), action)
        table.remove(a.relationships, 1); t:markDirty("rels"); callback()
        if action == "Delete" then last().ok_callback() end
        eq(#a.relationships, 0)
        if action == "Invert" then eq(c.relationships[1].type, "second"); eq(#b.relationships, 0) end
    end
end)

test("UI shifted note alias selections reject stale edits and confirmations", function()
    for _, field in ipairs({ "notes", "aliases" }) do
        for _, deleting in ipairs({ false, true }) do
            local a = entity("a", "A"); a[field] = { "first", "second", "third" }
            local t = tracker({ a }); local callback
            if deleting then
                t[field == "notes" and "confirmDeleteNote" or "confirmDeleteAlias"](t, a, 2)
                callback = last().ok_callback
            else
                callback = input(t, field == "notes" and "showEditNoteDialog" or "showEditAliasDialog", a, "changed", "Save", 2)
            end
            table.remove(a[field], 1); callback()
            eq(table.concat(a[field], ","), "second,third")
        end
    end
end)

test("UI Unicode labels retain complete text in native scrollable managers", function()
    local a, b = entity("a", "A"), entity("b", ("Ж"):rep(35))
    local text = ("É"):rep(40)
    a.notes = { text }; a.aliases = { text }; a.relationships = { { target_id = "b", type = "friend" } }
    local t = tracker({ a, b })
    t:showNotesManager(a); eq(menu().item_table[1].text, text)
    t:showAliasManager(a); eq(menu().item_table[1].text, text)
    t:showRelationshipManager(a); assert(menu().item_table[1].text:find(b.name, 1, true))
end)

test("UI object managers follow current IDs after import and close when removed", function()
    local a, b = entity("a", "A"), entity("b", "B")
    a.notes = { "first" }; a.aliases = { "Alias" }
    local t = tracker({ a, b })
    local notes = t:showNotesManager(a)
    local aliases = t:showAliasManager(a)
    local relations = t:showRelationshipManager(a)
    t:showCharacterDetail(a); local sheet = last()
    local imported = entity("external", "A")
    imported.notes = { "imported" }; imported.aliases = { "New alias" }
    imported.rating = 4
    imported.relationships = { { target_id = "other", type = "ally" } }
    assert(t:mergeCharacters({ imported, entity("other", "Other") }))
    eq(notes.menu.item_table[2].text, "imported"); eq(aliases.menu.item_table[2].text, "New alias")
    eq(#relations.menu.item_table, 2); assert(sheet.text:find("★★★★", 1, true))
    notes.menu.item_table[#notes.menu.item_table].callback()
    local d = last(); d.input = "live"; button(d, "Save")()
    eq(t:currentObject("a").notes[3], "Live"); eq(#a.notes, 1)
    local current = t:currentObject("a"); t:deleteCharacter(current); last().ok_callback()
    eq(notes.menu.closed, true); eq(aliases.menu.closed, true); eq(relations.menu.closed, true)
    eq(sheet.closed, true); eq(count(t), 0)
end)

test("UI graph-switch refreshes lists but closes old object sheets", function()
    local a = entity("a", "A"); local t = tracker({ a })
    local settings = {}
    t.ui.doc_settings = { readSetting = function(_, k) return settings[k] end,
        saveSetting = function(_, k, v) settings[k] = v end }
    t.storage.read = function() return { entity("a", "A") }, { source = "primary" } end
    t:showCharacterList(); local list = menu()
    t:showCharacterDetail(a); local sheet = last()
    assert(t:linkToSeries("Saga")); eq(list.item_table[1].character, t:currentObject("a"))
    eq(sheet.closed, true)
    button(sheet, "Nature")()
    eq(t:currentObject("a").entity_type, "character"); eq(a.rating, 0)
end)

test("UI removed edge callbacks cannot delete or invert its successor", function()
    for _, action in ipairs({ "Invert", "Delete" }) do
        local a, b, c = entity("a", "A"), entity("b", "B"), entity("c", "C")
        a.relationships = { { target_id = "b", type = "first" }, { target_id = "c", type = "second" } }
        local t = tracker({ a, b, c })
        t:showRelationshipActionsDialog(a, 1); local d = last(); local callback = button(d, action)
        table.remove(a.relationships, 1); t:markDirty("rels"); callback()
        eq(#a.relationships, 1); eq(a.relationships[1].type, "second"); eq(#c.relationships, 0)
        eq(last(), d)
    end
end)

test("UI pending relationship deletion locates edge after unrelated removal", function()
    local a, b, c = entity("a", "A"), entity("b", "B"), entity("c", "C")
    a.relationships = { { target_id = "b", type = "first" }, { target_id = "c", type = "second" } }
    local t = tracker({ a, b, c })
    t:confirmDeleteRelationship(a, 2); local callback = last().ok_callback
    table.remove(a.relationships, 1); t:markDirty("rels"); callback()
    eq(#a.relationships, 0)
end)

test("UI merge confirmation rechecks changed type and displays rejection even when dirty", function()
    local a, b = entity("a", "A"), entity("b", "B")
    local t = tracker({ a, b })
    t:showMergePicker(a); menu().item_table[1].callback(); local confirm = last()
    b.entity_type = "location"; t:markDirty("all")
    confirm.ok_callback(); eq(#t.characters, 2)
    assert(last() ~= confirm and last().text and last().text ~= "")
end)

test("UI Nature preflight errors remain visible when unrelated edits are dirty", function()
    local a, b = entity("a", "A"), entity("b", "B")
    b.relationships = { { target = "A", target_type = "location", type = "unresolved" } }
    local t = tracker({ a, b }); t:showCharacterDetail(a); local sheet = last()
    t:markDirty(); button(sheet, "Nature")()
    eq(a.entity_type, "character"); assert(last() ~= sheet and last().text ~= "")
end)

test("UI display toggles update already open sheets and lists", function()
    local a = entity("a", "A"); a.rating = 5
    local t = tracker({ a })
    t.ui.doc_settings = { saveSetting = function() end }
    t:showCharacterList(); local list = menu()
    t:showCharacterDetail(a); local sheet = last()
    eq(list.item_table[1].text, "A ★"); eq(list.item_table[1].mandatory, "★★★★★")
    t:showDisplaySettings(); menu().item_table[1].callback()
    assert(not sheet.text:find("Rating", 1, true))
    eq(list.item_table[1].text, "A ★"); eq(list.item_table[1].mandatory, nil)
    for _, row in ipairs(sheet.buttons_table) do
        for _, b in ipairs(row) do assert(b.text ~= "★ Rate") end
    end
end)

test("UI deletion preserves typed namesake and authoritative orphan relationships", function()
    local a, b, c = entity("a", "Shared"), entity("b", "Shared", "location"), entity("c", "C")
    c.relationships = { { target = "Shared", target_type = "location", type = "visit" },
        { target_id = "orphan", target = "Shared", type = "lost" },
        { target_id = "a", type = "remove" } }
    local t = tracker({ a, b, c }); t:deleteCharacter(a); last().ok_callback()
    eq(#c.relationships, 2); eq(c.relationships[1].target_type, "location")
    eq(c.relationships[2].target_id, "orphan"); eq(t:resolveRelationshipTarget(c.relationships[1]), b)
end)

for _, action in ipairs({ "rename", "delete", "edit alias", "delete alias", "add alias" }) do
    test("UI identity preflight prevents unresolved capture on " .. action, function()
        local a, b, c = entity("a", "Shared"), entity("b", "Shared", "location"), entity("c", "C")
        if action:find("alias") then a.name = "A"; a.aliases = { "Shared" } end
        if action == "add alias" then b.name = "B"; a.aliases = {} end
        c.relationships = { { target = "Shared", type = "unknown", custom = 9 } }
        local t = tracker({ a, b, c }); local edge = c.relationships[1]
        eq(t:resolveRelationshipTarget(edge), nil)
        if action == "rename" then input(t, "showRenameDialog", a, "Renamed", "Rename")()
        elseif action == "delete" then t:deleteCharacter(a); last().ok_callback()
        elseif action == "edit alias" then input(t, "showEditAliasDialog", a, "New", "Save", 1)()
        elseif action == "delete alias" then t:confirmDeleteAlias(a, 1); last().ok_callback()
        else input(t, "showAddAliasDialog", a, "Shared", "Add")() end
        t:ensureIndexes()
        eq(t:resolveRelationshipTarget(edge), nil); eq(#c.relationships, 1)
        eq(edge.target, "Shared"); eq(edge.custom, 9)
        eq(t._dirty, false); assert(last().text and last().text ~= "")
    end)
end

for _, scenario in ipairs({ "collision", "same name different ID", "unlink" }) do
    test("UI dataset transition closes all object views for " .. scenario, function()
        local a, other = entity("ct-1", "Alice"), entity("other", "Other")
        local t = tracker({ a, other }); local settings = {}
        t.ui.doc_settings = { readSetting = function(_, k) return settings[k] end,
            saveSetting = function(_, k, v) settings[k] = v end }
        t.getBookDataCandidates = function() return { "/virtual/book.json" } end
        if scenario == "unlink" then t:setSeriesName("Saga") end
        local target = scenario == "same name different ID" and entity("new", "Alice") or entity("ct-1", "Bob")
        t.storage.read = function() return { target }, { source = "primary" } end
        t:showCharacterList(); local list = menu()
        local notes, aliases, relations = t:showNotesManager(a), t:showAliasManager(a), t:showRelationshipManager(a)
        local picker = t:showMergePicker(a)
        local add_link = t:showAddRelationshipPicker(a)
        local choices = t:showObjectCandidates({ a, other })
        local sheet = t:showCharacterDetail(a); local nature = button(sheet, "Nature")
        if scenario == "unlink" then t:unlinkFromSeries(); assert(last().ok_callback())
        else assert(t:linkToSeries("Target")) end
        eq(sheet.closed, true); eq(notes.menu.closed, true); eq(aliases.menu.closed, true)
        eq(relations.menu.closed, true); eq(picker.menu.closed, true)
        eq(add_link.menu.closed, true); eq(choices.menu.closed, true)
        nature()
        for _, object in ipairs(t.characters) do eq(object.entity_type, "character") end
        eq(list.closed, nil); eq(#list.item_table, #t.characters)
        if scenario == "collision" then
            eq(t:currentObject("ct-1").name, "Bob")
            assert(t:getCharacterByName("Alice").id ~= "ct-1")
        elseif scenario == "same name different ID" then eq(t:getCharacterByName("Alice").id, "new")
        else eq(t:getCharacterByName("Alice"), nil); eq(t:currentObject("ct-1").name, "Bob") end
    end)
end

test("UI book reload closes old object views even when IDs collide", function()
    local a = entity("a", "Alice"); local t = tracker({ a })
    t.storage.read = function() return { entity("a", "Bob") }, { source = "primary" } end
    local notes = t:showNotesManager(a)
    local sheet = t:showCharacterDetail(a); local nature = button(sheet, "Nature")
    assert(t:loadData()); eq(sheet.closed, true); eq(notes.menu.closed, true)
    nature(); eq(t:currentObject("a").name, "Bob")
    eq(t:currentObject("a").entity_type, "character")
end)

for _, action in ipairs({ "rename", "edit alias", "delete alias", "add alias" }) do
    test("UI identity preflight pins originally unique edges on " .. action, function()
        local a, c = entity("a", "Shared"), entity("c", "C")
        if action:find("alias") then a.name = "A"; a.aliases = { "Shared" } end
        c.relationships = { { target = "Shared", type = "known", custom = "keep" } }
        local t = tracker({ a, c }); local edge = c.relationships[1]
        eq(t:resolveRelationshipTarget(edge), a)
        if action == "rename" then input(t, "showRenameDialog", a, "Renamed", "Rename")()
        elseif action == "edit alias" then input(t, "showEditAliasDialog", a, "New", "Save", 1)()
        elseif action == "delete alias" then t:confirmDeleteAlias(a, 1); last().ok_callback()
        else input(t, "showAddAliasDialog", a, "New", "Add")() end
        t:ensureIndexes(); eq(t:resolveRelationshipTarget(edge), a)
        eq(edge.target_id, "a"); eq(edge.target, nil); eq(edge.custom, "keep")
        eq(t:getIncomingRelationships(a)[1].source_id, "c")
    end)
end

test("UI merge picker title follows rename and closes when survivor disappears", function()
    local a, b = entity("a", "A"), entity("b", "B")
    local t = tracker({ a, b }); local h = t:showMergePicker(a)
    input(t, "showRenameDialog", a, "Renamed", "Rename")()
    assert(h.menu.title:find("Renamed", 1, true))
    t:deleteCharacter(a); last().ok_callback(); eq(h.menu.closed, true); eq(count(t), 0)
end)
