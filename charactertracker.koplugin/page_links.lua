local PageLinks = {}
PageLinks.__index = PageLinks
local Text = require('page_links_text')
local UIManager = require('ui/uimanager')
local Device = require('device')
local gettext = require('gettext')

-- Inspect CRengine's rendered DOM, not EPUB tag defaults. SHOW_REND_METHOD
-- (0x0400) annotates elements with ~F (final), ~B (block), ~i (inline), etc.
-- Range HTML does not change the document's native selection. Request it only
-- for candidate names crossing text nodes, never once per traversed character.
local function continuousRange(document, first, last)
    if not document.getHTMLFromXPointers then return false end
    local ok, html = pcall(document.getHTMLFromXPointers, document, first, last, 0x0400)
    if not ok or type(html) ~= 'string' or html == '' then return false end
    local stack, hidden, inline_boxes = {}, 0, 0
    local seen_text, boundary, annotated = false, false, false
    local position = 1
    while position <= #html do
        local opening = html:find('<', position, true) or (#html + 1)
        if opening > position and hidden == 0 then
            if boundary then return false end
            seen_text = true
        end
        if opening > #html then break end
        -- Attribute values may contain >: a plain <[^>]+> pattern is unsafe.
        local closing, quote = opening + 1, nil
        while closing <= #html do
            local char = html:sub(closing, closing)
            if quote then
                if char == quote then quote = nil end
            elseif char == '"' or char == "'" then
                quote = char
            elseif char == '>' then
                break
            end
            closing = closing + 1
        end
        if closing > #html then return false end
        local tag = html:sub(opening + 1, closing - 1)
        local end_name = tag:match('^/([%w_:%-]+)$')
        if end_name then
            local frame = stack[#stack]
            if not frame or frame.name ~= end_name then return false end
            if frame.hidden then hidden = hidden - 1 end
            if frame.inline_box then inline_boxes = inline_boxes - 1 end
            if hidden == 0 and inline_boxes == 0 and frame.block then
                boundary = seen_text
            end
            stack[#stack] = nil
        else
            local name = tag:match('^([%w_:%-]+)')
            local method = tag:match(' ~([%w?]+)/*$')
            if not name or not method then return false end
            annotated = true
            local invisible = method == 'X' or method == 'K'
            local inline_box = name == 'inlineBox' and method == 'i'
            local block = method ~= 'i' and not invisible
            if hidden == 0 and not invisible then
                if method == '?' then return false end
                if name == 'br' or name == 'img' or name == 'hr'
                        or (block and inline_boxes == 0 and #stack > 0) then
                    boundary = seen_text
                end
            end
            local empty = tag:sub(-1) == '/'
            if not empty then
                stack[#stack + 1] = { name = name, hidden = invisible,
                    inline_box = inline_box, block = block }
                if invisible then hidden = hidden + 1 end
                if inline_box then inline_boxes = inline_boxes + 1 end
            end
        end
        position = closing + 1
    end
    return annotated and seen_text and #stack == 0
end

function PageLinks.new(tracker)
    return setmetatable({ tracker = tracker, generation = 0, layout = 0,
        cache = {}, cache_order = {}, occurrences = {} }, PageLinks)
end

local function location(document)
    return tostring(document.getCurrentPage and document:getCurrentPage() or '') .. ':'
        .. tostring(document.getCurrentPos and document:getCurrentPos() or '')
end

function PageLinks:invalidate()
    self.generation = self.generation + 1
    self.index = nil
    self.cache, self.cache_order = {}, {}
    self:cancel()
    self.occurrences = {}
    self.painted_key = nil
end

function PageLinks:cancel()
    if self.pending then UIManager:unschedule(self.pending) end
    self.pending = nil
end

function PageLinks:beginScan()
    local overlay, tracker = self, self.tracker
    local doc = tracker.ui and tracker.ui.document
    local scan = { document = doc, characters = tracker.characters, generation = self.generation,
        graph = tracker._graph_generation, layout = self.layout, raw = {},
        nodes = {}, parts = {}, starts = {}, ends = {}, firsts = {}, lasts = {},
        byte_count = 0, phase = 'index', object = 1, alias = 0, trie = {}, ids = {},
        occurrences = {}, index_count = 0 }
    function scan:current()
        return not overlay.closed and self.generation == overlay.generation
            and self.layout == overlay.layout and tracker.ui.document == self.document
            and tracker.characters == self.characters and tracker._graph_generation == self.graph
            and self.location == location(self.document)
    end
    if not doc or not doc.getNextVisibleChar or not doc.getTextFromXPointer
        or not doc.isXPointerInCurrentPage or not doc.getScreenBoxesFromPositions then
        scan.failed = true
        scan.location = ''
    else
        scan.location = location(doc)
        scan.position = doc.getXPointer and doc:getXPointer()
            or (doc.getPageXPointer and doc:getPageXPointer(doc:getCurrentPage()))
    end
    if self.index then scan.trie = self.index; scan.phase = 'collect' end

    function scan:node(xp)
        local path, offset = xp:match('^(.*)%.(%d+)$')
        if not path then return nil end
        if not self.nodes[path] then
            local text = self.document:getTextFromXPointer(xp) or ''
            -- A pathological single node must not cause unbounded work on a
            -- low-power reader. Fail the view, do not publish a partial scan.
            if #text > 65536 then self.failed = true; return nil end
            self.nodes[path] = Text.chars(text)
        end
        return path, tonumber(offset), self.nodes[path]
    end
    function scan:neighbor(xp, direction)
        local path, offset, chars = self:node(xp)
        if not path then return nil end
        local char
        if direction < 0 then char = chars[offset] else char = chars[offset + 1] end
        if char then return char end
        local method
        if direction < 0 then method = self.document.getPrevVisibleChar
        else method = self.document.getNextVisibleChar end
        if not method then return nil end
        local next_xp = method(self.document, xp)
        if not next_xp then return nil end
        local next_path, next_offset, next_chars = self:node(next_xp)
        if not next_chars then return nil end
        local neighbor_char = next_chars[next_offset + 1]
        if direction < 0 and not neighbor_char and next_offset > 0 then
            next_offset = next_offset - 1
            next_xp = next_path .. '.' .. next_offset
            neighbor_char = next_chars[next_offset + 1]
        end
        if next_path ~= path then
            -- Include one character on *both* sides. The range from a node's
            -- end sentinel to the next node's .0 contains no text and cannot
            -- distinguish inline continuation from a rendered block boundary.
            local first = path .. '.' .. math.max(0, offset - 1)
            local last = next_path .. '.' .. (next_offset + 1)
            if direction < 0 then first, last = next_xp, path .. '.' .. (offset + 1) end
            if not continuousRange(self.document, first, last) then return nil end
        end
        return neighbor_char
    end
    function scan:indexStep()
        local object = self.characters[self.object]
        if not object then
            overlay.index = self.trie
            self.phase = 'collect'
            return
        end
        local name = self.alias == 0 and object.name or (object.aliases or {})[self.alias]
        if type(name) == 'string' and type(object.id) == 'string' then
            local folded = Text.fold(name):match('^%s*(.-)%s*$')
            if #folded > 512 then self.failed = true; return end
            if folded ~= '' then
                self.index_count = self.index_count + 1
                if self.index_count > 20000 then self.failed = true; return end
                local node = self.trie
                for i = 1, #folded do
                    local byte = folded:sub(i, i)
                    node[byte] = node[byte] or {}
                    node = node[byte]
                end
                node.ids = node.ids or {}
                if not node.ids[object.id] then node.ids[object.id] = true end
            end
        end
        self.alias = self.alias + 1
        if self.alias > #(object.aliases or {}) then self.object = self.object + 1; self.alias = 0 end
    end
    function scan:collectStep()
        local xp = self.position
        if not xp or not self.document:isXPointerInCurrentPage(xp) then
            self.phase, self.cursor = 'fold', 1
            return
        end
        self.visited = (self.visited or 0) + 1
        if self.visited > 12000 then self.failed = true; return end
        local path, offset, chars = self:node(xp)
        if not path then self.failed = true; return end
        local next_xp = self.document:getNextVisibleChar(xp)
        if next_xp == xp then self.failed = true; return end
        local char = chars[offset + 1]
        if char then
            self.raw[#self.raw + 1] = { char = char, start = xp,
                finish = path .. '.' .. (offset + 1), path = path }
        end
        self.position = next_xp
    end
    function scan:foldStep()
        local first = self.raw[self.cursor]
        if not first then
            self.text = table.concat(self.parts)
            self.phase, self.cursor = 'match', 1
            return
        end
        local cluster, last = first.char, first
        self.cursor = self.cursor + 1
        while self.raw[self.cursor] and Text.isMark(self.raw[self.cursor].char) do
            last = self.raw[self.cursor]
            cluster = cluster .. last.char
            self.cursor = self.cursor + 1
            if #cluster > 512 then self.failed = true; return end
        end
        if Text.isSpace(first.char) then
            while self.raw[self.cursor] and Text.isSpace(self.raw[self.cursor].char) do
                last = self.raw[self.cursor]; self.cursor = self.cursor + 1
            end
        end
        local folded = Text.fold(cluster)
        if folded == '' then return end
        self.parts[#self.parts + 1] = folded
        local start_byte = self.byte_count + 1
        for byte = 1, #folded do
            self.starts[self.byte_count + byte] = first.start
            self.ends[self.byte_count + byte] = last.finish
        end
        self.firsts[start_byte] = first.char
        self.lasts[self.byte_count + #folded] = last.char
        self.byte_count = self.byte_count + #folded
    end
    function scan:matchStep()
        if self.cursor > #self.text then self.phase = 'done'; return end
        if not self.search then
            local first_char = self.firsts[self.cursor]
            if not first_char then self.cursor = self.cursor + 1; return end
            local before = self:neighbor(self.starts[self.cursor], -1)
            if Text.isWord(first_char) and Text.isWord(before) then self.cursor = self.cursor + 1; return end
            self.search = { node = self.trie, cursor = self.cursor }
        end
        local search = self.search
        search.node = search.node[self.text:sub(search.cursor, search.cursor)]
        if search.node then
            local last_char = self.lasts[search.cursor]
            if search.node.ids and last_char then
                local start, finish = self.starts[self.cursor], self.ends[search.cursor]
                local after = self:neighbor(finish, 1)
                if not (Text.isWord(last_char) and Text.isWord(after)) then
                    local a, b = start:match('^(.*)%.%d+$'), finish:match('^(.*)%.%d+$')
                    if a == b or continuousRange(self.document, start, finish) then
                        search.best = { start = start, finish = finish, ids = search.node.ids,
                            last = search.cursor, generation = self.generation, graph = self.graph }
                    end
                end
            end
            search.cursor = search.cursor + 1
            if search.cursor <= #self.text then return end
        end
        if search.best then
            local record = search.best
            record.ids = (function()
                local ids = {}; for id in pairs(record.ids) do ids[#ids + 1] = id end
                table.sort(ids); return ids
            end)()
            local boxes = self.document:getScreenBoxesFromPositions(record.start, record.finish, true)
            record.boxes = {}
            local width, height = Device.screen:getWidth(), Device.screen:getHeight()
            for _, box in ipairs(boxes or {}) do
                local x, y = math.max(0, box.x), math.max(0, box.y)
                local right, bottom = math.min(width, box.x + box.w), math.min(height, box.y + box.h)
                if right > x and bottom > y then
                    record.boxes[#record.boxes + 1] = { x = x, y = y, w = right - x, h = bottom - y }
                end
            end
            if #record.boxes > 0 then self.occurrences[#self.occurrences + 1] = record end
            self.cursor = record.last + 1
        else
            self.cursor = self.cursor + 1
        end
        self.search = nil
    end
    function scan:step(budget)
        if self.failed or not self:current() then return true, {} end
        local deadline = os.clock() + 0.002
        for _ = 1, math.max(1, budget or 64) do
            if self.failed or not self:current() then return true, {} end
            if self.phase == 'done' then return true, self.occurrences end
            if self.phase == 'index' then self:indexStep()
            elseif self.phase == 'collect' then self:collectStep()
            elseif self.phase == 'fold' then self:foldStep()
            elseif self.phase == 'match' then self:matchStep() end
            if os.clock() >= deadline then break end
        end
        return false
    end
    return scan
end

function PageLinks:enabled()
    local tracker = self.tracker
    local doc = tracker.ui and tracker.ui.document
    if doc and ((doc.file and not doc.file:lower():match('%.epub$'))
        or (doc.info and doc.info.has_pages)) then return false end
    return not self.closed and tracker.display_settings and tracker.display_settings.page_links == true
        and tracker.ui and tracker.ui.document and tracker.ui.view
end

function PageLinks:key()
    local ui = self.tracker.ui
    if not ui or not ui.document then return nil end
    return table.concat({ tostring(ui.document), location(ui.document), tostring(self.generation),
        tostring(self.layout), tostring(self.tracker.characters), tostring(self.tracker._graph_generation),
        tostring(ui.view and ui.view.view_mode), tostring(Device.screen:getWidth()),
        tostring(Device.screen:getHeight()) }, '|')
end

function PageLinks:pageChanged()
    self:cancel()
    self.occurrences, self.result_key, self.painted_key = {}, nil, nil
end

function PageLinks:resetLayout()
    self.layout = self.layout + 1
    self.cache, self.cache_order = {}, {}
    self:pageChanged()
end

function PageLinks:schedule()
    if not self:enabled() then return end
    local key = self:key()
    if self.pending_key == key and self.pending then return end
    self:cancel()
    local scan = self:beginScan()
    local task
    task = function()
        if self.pending ~= task or not self:enabled() or key ~= self:key() then return end
        local ok, done, results = pcall(scan.step, scan, 64)
        if not ok then
            require('logger').warn('CharacterTracker: EPUB links scan failed', done)
            done, results = true, {}
        end
        if self.pending ~= task or key ~= self:key() then return end
        if not done then UIManager:scheduleIn(0.01, task); return end
        self.pending, self.pending_key = nil, nil
        self.occurrences, self.result_key = results, key
        self.cache[key] = results
        self.cache_order[#self.cache_order + 1] = key
        if #self.cache_order > 8 then self.cache[table.remove(self.cache_order, 1)] = nil end
        UIManager:setDirty(self.tracker.ui.dialog or self.tracker.ui, 'partial')
    end
    self.pending, self.pending_key = task, key
    -- Called from paintTo: never scan or load nodes on the navigation path.
    UIManager:scheduleIn(0.05, task)
end

function PageLinks:paintTo(bb, x, y)
    if not self:enabled() then self:pageChanged(); return end
    if self.tracker.ui.view.currently_scrolling then self:pageChanged(); return end
    local key = self:key()
    if self.result_key ~= key then
        self.occurrences, self.painted_key = {}, nil
        if self.cache[key] then
            self:cancel()
            self.occurrences, self.result_key = self.cache[key], key
        else self:schedule(); return end
    end
    local screen = Device.screen
    local thickness = screen.scaleBySize and screen:scaleBySize(1) or 1
    for _, record in ipairs(self.occurrences) do
        for _, box in ipairs(record.boxes) do
            bb:paintRect((x or 0) + box.x, (y or 0) + box.y + box.h - thickness,
                box.w, thickness)
        end
    end
    self.painted_key = key
end

function PageLinks:onTap(ges)
    if not self:enabled() or (ges.ges and ges.ges ~= 'tap') or not ges.pos
        or self.painted_key ~= self:key() then return end
    local tracker, ui = self.tracker, self.tracker.ui
    if ui.highlight and (ui.highlight.selected_text or ui.highlight.select_mode) then return end
    if ui.document.getLinkFromPosition then
        local ok, link = pcall(ui.document.getLinkFromPosition, ui.document, ges.pos)
        if not ok or link then return end
    end
    for _, record in ipairs(self.occurrences) do
        for _, box in ipairs(record.boxes) do
            if ges.pos.x >= box.x and ges.pos.x < box.x + box.w
                and ges.pos.y >= box.y and ges.pos.y < box.y + box.h then
                local generation, graph, characters = self.generation, tracker._graph_generation, tracker.characters
                local allowed = {}; for _, id in ipairs(record.ids) do allowed[id] = true end
                local function current()
                    if not self:enabled() or self.generation ~= generation
                        or tracker._graph_generation ~= graph or tracker.characters ~= characters then return {} end
                    local objects = {}
                    for _, object in ipairs(tracker.characters) do
                        if allowed[object.id] then objects[#objects + 1] = object end
                    end
                    return objects
                end
                local function valid(object)
                    for _, candidate in ipairs(current()) do if candidate == object then return true end end
                    return false
                end
                local function open(object)
                    if valid(object) then tracker:showCharacterDetail(object) end
                end
                local candidates = current()
                if #candidates == 1 then open(candidates[1]); return true end
                if #candidates > 1 then
                    tracker:showObjectPicker({ title = gettext('Choose an object'), current = current,
                        filter = valid, include_aliases = false, validate = valid, on_pick = open })
                    return true
                end
                return
            end
        end
    end
end

function PageLinks:attach()
    local ui = self.tracker.ui
    if not ui or not ui.view or not ui.view.registerViewModule then return end
    ui.view:registerViewModule('charactertracker_links', self)
    if ui.registerTouchZones and Device:isTouchDevice() then
        self.touch_zones = { { id = 'charactertracker_object_tap', ges = 'tap',
            screen_zone = { ratio_x = 0, ratio_y = 0, ratio_w = 1, ratio_h = 1 },
            -- Do not override tap_link or readerhighlight_tap. Their existing
            -- priority remains intact; ordinary unmatched taps fall through.
            overrides = { 'tap_forward', 'tap_backward' },
            handler = function(ges) return self:onTap(ges) end } }
        ui:registerTouchZones(self.touch_zones)
    end
end

function PageLinks:close()
    self.closed = true
    self:invalidate()
    local ui = self.tracker.ui
    if ui and ui.view and ui.view.view_modules
        and ui.view.view_modules.charactertracker_links == self then
        ui.view.view_modules.charactertracker_links = nil
    end
    if self.touch_zones and ui.unRegisterTouchZones then ui:unRegisterTouchZones(self.touch_zones) end
    self.touch_zones = nil
end

return PageLinks
