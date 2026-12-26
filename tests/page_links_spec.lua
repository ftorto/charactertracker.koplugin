local support = require("support")
local test, eq = support.test, support.eq

test("recognizes a name split across visible inline nodes without changing selection", function()
    local positions = {
        "/p/span/text().0", "/p/span/text().1", "/p/span/text().2",
        "/p/em/text().0", "/p/em/text().1", "/p/em/text().2", "/p/em/text().3",
    }
    local document = {}
    function document:getCurrentPage() return 1 end
    function document:getPageXPointer() return positions[1] end
    function document:isXPointerInCurrentPage(xp) return xp ~= nil end
    function document:getNextVisibleChar(xp)
        for i, position in ipairs(positions) do
            if position == xp then return positions[i + 1] end
        end
    end
    function document:getTextFromXPointer(xp)
        if xp:find("span", 1, true) then return "Al" end
        return "ice"
    end
    function document:getHTMLFromXPointers()
        return '<p ~F><span ~i>Al</span><em ~i>ice</em></p>'
    end
    function document:getScreenBoxesFromPositions(first, last)
        eq(first, "/p/span/text().0")
        eq(last, "/p/em/text().3")
        return { { x = 10, y = 10, w = 40, h = 20 } }
    end
    for _, method in ipairs({ "getTextFromXPointers", "getTextFromPositions", "findText", "findAllText" }) do
        document[method] = function() error("selection/search API used: " .. method) end
    end
    local ok, PageLinks = pcall(require, "page_links")
    assert(ok, "page links module must be available")
    local overlay = PageLinks.new({ ui = { document = document },
        characters = { support.entity("1", "Alice") } })
    local scan = overlay:beginScan()
    local done, occurrences
    repeat done, occurrences = scan:step(2) until done
    eq(#occurrences, 1)
    eq(occurrences[1].start, "/p/span/text().0")
    eq(occurrences[1].finish, "/p/em/text().3")
end)

test("uses character offsets rather than UTF-8 byte offsets for accented names", function()
    local positions = { "/p/text().0", "/p/text().1", "/p/text().2", "/p/text().3", "/p/text().4" }
    local document = {}
    function document:getCurrentPage() return 1 end
    function document:getPageXPointer() return positions[1] end
    function document:isXPointerInCurrentPage(xp) return xp ~= nil end
    function document:getNextVisibleChar(xp)
        for i, position in ipairs(positions) do
            if position == xp then return positions[i + 1] end
        end
    end
    function document:getTextFromXPointer() return "Élo!" end
    function document:getScreenBoxesFromPositions(first, last)
        eq(first, "/p/text().0")
        eq(last, "/p/text().3")
        return { { x = 10, y = 10, w = 40, h = 20 } }
    end
    local overlay = require("page_links").new({ ui = { document = document },
        characters = { support.entity("1", "Élo") } })
    local scan = overlay:beginScan()
    local done, occurrences
    repeat done, occurrences = scan:step(2) until done
    eq(#occurrences, 1)
    eq(occurrences[1].finish, "/p/text().3")
end)

test("does not form a name by joining two separate paragraphs", function()
    local positions = {
        "/p[1]/text().0", "/p[1]/text().1", "/p[1]/text().2",
        "/p[2]/text().0", "/p[2]/text().1", "/p[2]/text().2", "/p[2]/text().3",
    }
    local document = {}
    function document:getCurrentPage() return 1 end
    function document:getPageXPointer() return positions[1] end
    function document:isXPointerInCurrentPage(xp) return xp ~= nil end
    function document:getNextVisibleChar(xp)
        for i, position in ipairs(positions) do
            if position == xp then return positions[i + 1] end
        end
    end
    function document:getTextFromXPointer(xp)
        if xp:find("p[1]", 1, true) then return "Al" end
        return "ice"
    end
    function document:getHTMLFromXPointers()
        return "<body ~B><p ~F>Al</p><p ~F>ice</p></body>"
    end
    function document:getScreenBoxesFromPositions()
        return { { x = 10, y = 10, w = 20, h = 20 }, { x = 10, y = 30, w = 30, h = 20 } }
    end
    local overlay = require("page_links").new({ ui = { document = document },
        characters = { support.entity("1", "Alice") } })
    local scan = overlay:beginScan()
    local done, occurrences
    repeat done, occurrences = scan:step(2) until done
    eq(#occurrences, 0)
end)

-- These hand-checked render-method fixtures come from native CRengine v2026.07.1.
-- Removing rendered-boundary validation must fail the negative cases, while
-- using source tag names instead of render methods must fail css-inline.
local function scanRenderedRange(html)
    local positions = { '/a/text().0', '/a/text().1', '/a/text().2',
        '/b/text().0', '/b/text().1', '/b/text().2', '/b/text().3' }
    local document = {}
    function document:getCurrentPage() return 1 end
    function document:getPageXPointer() return positions[1] end
    function document:isXPointerInCurrentPage(xp) return xp ~= nil end
    function document:getNextVisibleChar(xp)
        for i, position in ipairs(positions) do
            if xp == position then return positions[i + 1] end
        end
    end
    function document:getTextFromXPointer(xp)
        return xp:find('/a/', 1, true) and 'Al' or 'ice'
    end
    function document:getHTMLFromXPointers(first, last, flags)
        eq(first, '/a/text().0')
        eq(last, '/b/text().3')
        eq(flags, 0x0400)
        return html
    end
    function document:getScreenBoxesFromPositions()
        return { { x = 10, y = 10, w = 40, h = 20 } }
    end
    for _, method in ipairs({ 'getTextFromXPointers', 'getTextFromPositions', 'findText', 'findAllText' }) do
        document[method] = function() error('selection/search API used: ' .. method) end
    end
    local scan = require('page_links').new({ ui = { document = document },
        characters = { support.entity('1', 'Alice') } }):beginScan()
    local done, occurrences
    repeat done, occurrences = scan:step(2) until done
    return #occurrences
end

local fixture = require('page_links_fixture')
test('scan reads each text node once, not once per visible character', function()
    local doc = fixture.document('Alice ' .. string.rep('x ', 200))
    local results = fixture.scan(doc)
    eq(#results, 1)
    eq(doc.reads, 1)
end)
test('scroll scanning starts at the current viewport rather than the paged origin', function()
    local doc = fixture.document('Before Alice after', 7, 12)
    local results = fixture.scan(doc)
    eq(#results, 1)
    eq(results[1].start, '/p/text().7')
end)
test('partial first and last nodes never turn word fragments into names', function()
    eq(#fixture.scan(fixture.document('Malice', 1, 6)), 0)
    eq(#fixture.scan(fixture.document('Alicette', 0, 5)), 0)
end)
test('scan missing traversal APIs returns no occurrences without throwing', function()
    local results = fixture.scan({})
    eq(#results, 0)
end)
test('a cancelled scan does not request geometry or return stale names', function()
    local doc = fixture.document('Alice Alice')
    local overlay = require('page_links').new(fixture.tracker(doc))
    local scan = overlay:beginScan()
    scan:step(2)
    overlay:invalidate()
    local done, results = scan:step(100)
    eq(done, true)
    eq(#results, 0)
    eq(doc.geometry, 0)
end)
test('two visible columns retain both repeated occurrences and their boxes', function()
    local doc = fixture.document('Alice Alice')
    function doc:getScreenBoxesFromPositions(a)
        return { { x = self:offset(a) == 0 and 10 or 310, y = 10, w = 50, h = 20 } }
    end
    local results = fixture.scan(doc)
    eq(#results, 2)
    eq(results[2].boxes[1].x, 310)
end)
test('word boundaries distinguish Alice from Malice Alicette and Alice2', function()
    local results = fixture.scan(fixture.document('Malice Alicette Alice2 (Alice), Alice!'))
    eq(#results, 2)
end)
test('names aliases and all object types share an ambiguity-preserving index', function()
    local a = support.entity('1', 'Alice'); a.aliases = { 'Ali' }
    local b = support.entity('2', 'Town', 'location'); b.aliases = { 'Ali' }
    local c = support.entity('3', 'Guild', 'faction')
    local d = support.entity('4', 'Blade', 'item')
    local results = fixture.scan(fixture.document('Ali Town Guild Blade'), { a, b, c, d })
    eq(#results, 4)
    eq(#results[1].ids, 2)
    eq(results[2].ids[1], '2')
    eq(results[3].ids[1], '3')
    eq(results[4].ids[1], '4')
end)
test('Unicode casefold and decomposed accents keep exact original character offsets', function()
    local results = fixture.scan(fixture.document('E\204\129lo ÉLO Σ Ж'), {
        support.entity('1', 'Élo'), support.entity('2', 'σ'), support.entity('3', 'ж') })
    eq(#results, 4)
    eq(results[1].start, '/p/text().0')
    eq(results[1].finish, '/p/text().4')
end)
test('longest overlapping names win without losing subsequent short occurrences', function()
    local results = fixture.scan(fixture.document('Alice Smith Alice'), {
        support.entity('1', 'Alice'), support.entity('2', 'Alice Smith') })
    eq(#results, 2)
    eq(results[1].ids[1], '2')
    eq(results[2].ids[1], '1')
end)
test('empty names are ignored and large indexes do not duplicate matches', function()
    local objects = { support.entity('empty', '') }
    for i = 1, 1000 do objects[#objects + 1] = support.entity(tostring(i), 'Person' .. i) end
    local results = fixture.scan(fixture.document('Person999'), objects)
    eq(#results, 1)
    eq(results[1].ids[1], '999')
end)

local function withScheduler(callback)
    local manager = require('ui/uimanager')
    local schedule, unschedule, dirty = manager.scheduleIn, manager.unschedule, manager.setDirty
    local queue, refreshes = {}, 0
    manager.scheduleIn = function(_, _, task) queue[#queue + 1] = task end
    manager.unschedule = function() end -- keep stale references to exercise token checks
    manager.setDirty = function() refreshes = refreshes + 1 end
    local function pump()
        local count = 0
        while #queue > 0 do
            local task = table.remove(queue, 1); task(); count = count + 1
            assert(count < 20000, 'scheduler did not terminate')
        end
    end
    local ok, err = pcall(callback, pump, queue, function() return refreshes end)
    manager.scheduleIn, manager.unschedule, manager.setDirty = schedule, unschedule, dirty
    assert(ok, err)
end
local function canvas()
    return { lines = {}, paintRect = function(self, x, y, w, h)
        self.lines[#self.lines + 1] = { x = x, y = y, w = w, h = h }
    end }
end
test('initial painting schedules work without synchronously scanning the page', function()
    withScheduler(function(pump, queue, refreshes)
        local doc = fixture.document('Alice')
        local tracker = fixture.tracker(doc)
        local overlay = require('page_links').new(tracker)
        overlay:attach()
        local bb = canvas()
        overlay:paintTo(bb, 0, 0)
        eq(doc.reads, 0); eq(#queue, 1); eq(#bb.lines, 0)
        pump(); eq(#overlay.occurrences, 1); assert(refreshes() > 0)
        overlay:paintTo(bb, 0, 0); eq(#bb.lines, 1)
    end)
end)
test('pending scans and taps cannot bind a reused ID in another dataset', function()
    withScheduler(function(pump)
        local doc = fixture.document('Alice')
        local tracker = fixture.tracker(doc)
        local overlay = require('page_links').new(tracker)
        overlay:paintTo(canvas(), 0, 0)
        tracker.characters = { support.entity('1', 'Replacement') }
        tracker._graph_generation = (tracker._graph_generation or 0) + 1
        overlay:invalidate(); pump(); eq(#overlay.occurrences, 0)
        eq(overlay:onTap({ pos = { x = 10, y = 20 } }), nil)
    end)
end)
test('rapid navigation and reflow discard obsolete callbacks and painted boxes', function()
    withScheduler(function(pump)
        local doc = fixture.document('Alice')
        local overlay = require('page_links').new(fixture.tracker(doc))
        overlay:paintTo(canvas(), 0, 0)
        doc.page = 2; overlay:pageChanged(); pump(); eq(#overlay.occurrences, 0)
        overlay:paintTo(canvas(), 0, 0); overlay:resetLayout(); pump()
        eq(#overlay.occurrences, 0)
    end)
end)
test('bounded view cache reuses prior geometry but data edits force a fresh scan', function()
    withScheduler(function(pump)
        local doc = fixture.document('Alice')
        local tracker = fixture.tracker(doc)
        local overlay = require('page_links').new(tracker)
        for page = 1, 12 do doc.page = page; overlay:paintTo(canvas(), 0, 0); pump() end
        assert(#overlay.cache_order <= 8)
        local geometry = doc.geometry
        doc.page = 11; overlay:paintTo(canvas(), 0, 0); pump(); eq(doc.geometry, geometry)
        tracker.characters[1].name = 'Bob'; overlay:invalidate()
        overlay:paintTo(canvas(), 0, 0); pump(); eq(#overlay.occurrences, 0)
    end)
end)
test('taps open current records but preserve hyperlinks selection and unrelated gestures', function()
    withScheduler(function(pump)
        local doc = fixture.document('Alice')
        local tracker = fixture.tracker(doc)
        local opened
        tracker.showCharacterDetail = function(_, object) opened = object end
        local overlay = require('page_links').new(tracker)
        overlay:paintTo(canvas(), 0, 0); pump(); overlay:paintTo(canvas(), 0, 0)
        eq(overlay:onTap({ pos = { x = 500, y = 500 } }), nil)
        eq(overlay:onTap({ ges = 'hold', pos = { x = 10, y = 20 } }), nil)
        doc.getLinkFromPosition = function() return 'epub-link' end
        eq(overlay:onTap({ pos = { x = 10, y = 20 } }), nil)
        doc.getLinkFromPosition = nil
        tracker.ui.highlight = { selected_text = { text = 'Alice' } }
        eq(overlay:onTap({ pos = { x = 10, y = 20 } }), nil)
        tracker.ui.highlight = nil
        eq(overlay:onTap({ pos = { x = 10, y = 20 } }), true)
        eq(opened, tracker.characters[1])
    end)
end)
test('ambiguous tap offers candidates and its stale picker never opens a replacement', function()
    withScheduler(function(pump)
        local a, b = support.entity('1', 'Alice'), support.entity('2', 'Town', 'location')
        b.aliases = { 'Alice' }
        local tracker = fixture.tracker(fixture.document('Alice'), { a, b })
        local options, opened
        tracker.showObjectPicker = function(_, value) options = value end
        tracker.showCharacterDetail = function(_, value) opened = value end
        local overlay = require('page_links').new(tracker)
        overlay:paintTo(canvas(), 0, 0); pump(); overlay:paintTo(canvas(), 0, 0)
        eq(overlay:onTap({ pos = { x = 10, y = 20 } }), true)
        eq(#options.current(), 2)
        options.on_pick(b); eq(opened, b)
        opened = nil
        tracker.characters = { support.entity('2', 'Replacement') }
        tracker._graph_generation = (tracker._graph_generation or 0) + 1
        overlay:invalidate(); options.on_pick(tracker.characters[1]); eq(opened, nil)
    end)
end)
test('the real ambiguity picker excludes unrelated database objects', function()
    withScheduler(function(pump)
        local a, b = support.entity('1', 'Alice'), support.entity('2', 'Bob')
        b.aliases = { 'Alice' }
        local tracker = fixture.tracker(fixture.document('Alice'), { a, b, support.entity('3', 'Unrelated') })
        local overlay = require('page_links').new(tracker)
        overlay:paintTo(canvas(), 0, 0); pump(); overlay:paintTo(canvas(), 0, 0)
        overlay:onTap({ pos = { x = 10, y = 20 } })
        for _, shown in ipairs(support.shown) do
            local menu = shown[1]
            if menu and menu.item_table then
                for _, item in ipairs(menu.item_table) do
                    assert(not item.character or item.character.id ~= '3', 'unrelated candidate shown')
                end
            end
        end
    end)
end)
test('non EPUB and fixed-layout documents do not schedule extraction', function()
    withScheduler(function(_, queue)
        local doc = fixture.document('Alice'); doc.file = 'book.fb2'
        local overlay = require('page_links').new(fixture.tracker(doc))
        overlay:paintTo(canvas(), 0, 0); eq(#queue, 0)
        doc.file = 'book.epub'; doc.info = { has_pages = true }
        overlay:paintTo(canvas(), 0, 0); eq(#queue, 0)
    end)
end)
test('block boundaries around a name are word boundaries rather than adjacent letters', function()
    local doc = fixture.document('Alice')
    function doc:getPrevVisibleChar(xp)
        if xp == '/p/text().0' then return '/before/text().2' end
    end
    function doc:getNextVisibleChar(xp)
        local offset = self:offset(xp)
        if offset < 5 then return self:xp(offset + 1) end
        if xp == '/p/text().5' then return '/after/text().0' end
    end
    function doc:isXPointerInCurrentPage(xp) return xp:match('^/p/') ~= nil end
    function doc:getTextFromXPointer(xp)
        if xp:match('^/before/') then return 'Bob' end
        if xp:match('^/after/') then return 'Cat' end
        return 'Alice'
    end
    function doc:getHTMLFromXPointers(a)
        if a:match('^/before/') then return '<p ~F>b</p><p ~F>A</p>' end
        return '<p ~F>e</p><p ~F>C</p>'
    end
    eq(#fixture.scan(doc), 1)
end)
test('cross-node word context includes characters on both sides of a zero-length boundary', function()
    local doc = fixture.document('Alice')
    function doc:getNextVisibleChar(xp)
        if xp == '/p/text().5' then return '/suffix/text().0' end
        if xp:match('^/suffix/') then return nil end
        return self:xp(self:offset(xp) + 1)
    end
    function doc:isXPointerInCurrentPage(xp) return xp:match('^/p/') ~= nil end
    function doc:getTextFromXPointer(xp) return xp:match('^/suffix/') and 'tte' or 'Alice' end
    function doc:getHTMLFromXPointers(a, b)
        if a == '/p/text().4' and b == '/suffix/text().1' then
            return '<p ~F><span ~i>e</span><span ~i>t</span></p>'
        end
        return '<p ~F><span ~i></span><span ~i></span></p>'
    end
    eq(#fixture.scan(doc), 0)
end)
test('disable and close cancel work clear drawings and detach owned handlers', function()
    withScheduler(function(pump)
        local tracker = fixture.tracker(fixture.document('Alice'))
        local registered, unregistered
        tracker.ui.registerTouchZones = function(_, zones) registered = zones end
        tracker.ui.unRegisterTouchZones = function(_, zones) unregistered = zones end
        local overlay = require('page_links').new(tracker)
        overlay:attach(); assert(registered and registered[1].ges == 'tap')
        overlay:paintTo(canvas(), 0, 0)
        tracker.display_settings.page_links = false; overlay:invalidate(); pump()
        eq(#overlay.occurrences, 0)
        overlay:close(); eq(tracker.ui.view.view_modules.charactertracker_links, nil)
        eq(unregistered, registered)
    end)
end)

for _, case in ipairs({
    { 'does not join CSS block spans', '<p ~B><span style="display:block" ~F>Al</span><span style="display:block" ~F>ice</span></p>', 0 },
    { 'joins CSS inline paragraphs', '<div ~F><p style="display:inline" ~i>Al</p><p style="display:inline" ~i>ice</p></div>', 1 },
    { 'does not join across a visible br', '<p ~F>Al<br ~i/>ice</p>', 0 },
    { 'ignores hidden text between visible name fragments', '<p ~F>Al<span style="display:none" ~X>XYZ</span>ice</p>', 1 },
    { 'ignores a br inside an invisible ancestor', '<p ~F>Al<span style="display:none" ~X><br ~i/></span>ice</p>', 1 },
    { 'joins inline boxes in their enclosing inline flow', '<p ~F><inlineBox ~i><span style="display:inline-block" ~F>Al</span></inlineBox><inlineBox ~i><span style="display:inline-block" ~F>ice</span></inlineBox></p>', 1 },
    { 'handles greater-than characters inside quoted attributes', '<p title="a > b" ~F><span ~i>Al</span><em ~i>ice</em></p>', 1 },
    { 'rejects unannotated HTML rather than guessing block semantics', '<p><span>Al</span><em>ice</em></p>', 0 },
    { 'rejects unsupported range extraction', nil, 0 },
}) do
    test(case[1], function() eq(scanRenderedRange(case[2]), case[3]) end)
end
