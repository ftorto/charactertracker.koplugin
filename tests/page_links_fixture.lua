local support = require('support')
local fixture = {}
function fixture.document(text, first, last)
    local chars = {}
    for char in text:gmatch('[%z\1-\127\194-\244][\128-\191]*') do chars[#chars + 1] = char end
    local doc = { reads = 0, traversals = 0, geometry = 0, page = 1, pos = 0,
        first = first or 0, last = last or #chars, text = text, chars = chars }
    function doc:xp(offset) return '/p/text().' .. offset end
    function doc:offset(xp) return tonumber(xp:match('%.(%d+)$')) end
    function doc:getCurrentPage() return self.page end
    function doc:getCurrentPos() return self.pos end
    function doc:getPageXPointer() return self:xp(0) end
    function doc:getXPointer() return self:xp(self.first) end
    function doc:isXPointerInCurrentPage(xp)
        local offset = self:offset(xp)
        return offset >= self.first and offset <= self.last
    end
    function doc:getNextVisibleChar(xp)
        self.traversals = self.traversals + 1
        local offset = self:offset(xp)
        if offset < #self.chars then return self:xp(offset + 1) end
    end
    function doc:getPrevVisibleChar(xp)
        local offset = self:offset(xp)
        if offset > 0 then return self:xp(offset - 1) end
    end
    function doc:getTextFromXPointer() self.reads = self.reads + 1; return self.text end
    function doc:getScreenBoxesFromPositions(a, b)
        self.geometry = self.geometry + 1
        return { { x = self:offset(a) * 10, y = 10, w = (self:offset(b) - self:offset(a)) * 10, h = 20 } }
    end
    function doc:getHTMLFromXPointers() return '<p ~F>' .. self.text .. '</p>' end
    for _, method in ipairs({ 'getTextFromXPointers', 'getTextFromPositions', 'findText', 'findAllText' }) do
        doc[method] = function() error('selection API called: ' .. method) end
    end
    return doc
end
function fixture.tracker(doc, objects)
    local tracker = support.fresh(objects or { support.entity('1', 'Alice') })
    tracker.ui.document = doc
    tracker.ui.view = { view_modules = {}, view_mode = 'page',
        registerViewModule = function(self, name, value) self.view_modules[name] = value end }
    tracker.ui.doc_settings = { readSetting = function() end, saveSetting = function() end }
    tracker.display_settings.page_links = true
    return tracker
end
function fixture.scan(doc, objects, budget)
    local overlay = require('page_links').new(fixture.tracker(doc, objects))
    local scan = overlay:beginScan()
    local done, occurrences
    local steps = 0
    repeat
        done, occurrences = scan:step(budget or 3)
        steps = steps + 1
        assert(steps < 20000, 'scan did not terminate')
    until done
    return occurrences, overlay, scan
end
return fixture
