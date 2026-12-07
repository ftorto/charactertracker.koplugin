local support = { tests = {}, shown = {} }

function support.test(name, callback)
    support.tests[#support.tests + 1] = { name, callback }
end

function support.eq(actual, expected, message)
    assert(actual == expected, (message or "unexpected value") .. ": expected "
        .. tostring(expected) .. ", got " .. tostring(actual))
end

function support.model()
    local ok, model = pcall(require, "model")
    assert(ok, "model API must be available")
    return model
end

function support.entity(id, name, kind)
    return { id = id, name = name, entity_type = kind or "character", aliases = {},
        notes = {}, relationships = {}, rating = 0, role = "" }
end

-- Only external KOReader dependencies are stubbed; plugin methods run unchanged.
local widget = {}
function widget:extend(value) return setmetatable(value, { __index = self }) end
function widget:new(value) return setmetatable(value or {}, { __index = self }) end
function widget:getInputText() return self.input end
function widget:getFields() return self.fields_value end
function widget:onShowKeyboard() end
function widget:getSize()
    local height = self.height or 0
    for _, child in ipairs(self) do height = height + child:getSize().h end
    return { w = self.width or 600, h = height }
end
function widget:setTitle(title) self.title = title end
function widget:generateVerticalLayout() return {} end
function widget:reinit() self.reinits = (self.reinits or 0) + 1 end
function widget:switchItemTable(title, items)
    assert(not self.closed, "cannot rebuild a closed native menu")
    self.title, self.item_table = title, items
end
function widget:onClose()
    require("ui/uimanager"):close(self)
    if self.close_callback then self.close_callback() end
end
package.preload["ui/widget/container/widgetcontainer"] = function() return widget end
for _, module in ipairs({ "ui/widget/buttondialog", "ui/widget/container/centercontainer",
    "ui/widget/confirmbox", "ui/widget/infomessage", "ui/widget/inputdialog", "ui/widget/menu",
    "ui/widget/multiinputdialog", "ui/widget/textviewer", "ui/widget/buttontable",
    "ui/widget/titlebar", "ui/widget/verticalgroup" }) do
    package.preload[module] = function() return widget end
end
package.preload["ui/widget/buttontable"] = function()
    local buttons = widget:extend{}
    function buttons:new(value)
        value.height = 48
        value.buttons_layout = value.buttons
        return widget.new(self, value)
    end
    return buttons
end
package.preload.device = function()
    return { isTouchDevice = function() return true end,
        screen = { getWidth = function() return 600 end, getHeight = function() return 800 end,
        getSize = function() return { w = 600, h = 800 } end } }
end
package.preload.datastorage = function() return { getDataDir = function() return "/unused" end } end
package.preload.docsettings = function() return {} end
package.preload.dispatcher = function() return { registerAction = function() end } end
package.preload["ui/uimanager"] = function()
    return { show = function(_, value) support.shown[#support.shown + 1] = value end,
        close = function(_, value)
            if not value then return end
            local function dispatch(w)
                for _, child in ipairs(w) do dispatch(child) end
                if w.onCloseWidget then w:onCloseWidget() end
                w.closed = true
            end
            dispatch(value)
        end, setDirty = function() end, scheduleIn = function() end, unschedule = function() end }
end
package.preload["libs/libkoreader-lfs"] = function() return {} end
package.preload.logger = function() return { warn = function() end } end
package.preload.json = function() return {} end
package.preload.gettext = function()
    return setmetatable({ current_lang = "C" }, { __call = function(_, text) return text end })
end
package.preload["ffi/util"] = function()
    return { template = function(text, ...)
        local args = { ... }
        return (text:gsub("%%(%d+)", function(index) return tostring(args[tonumber(index)]) end))
    end }
end
-- Fixture-only stand-in for KOReader's utf8proc adapter, NOT a Unicode implementation.
-- Exercise composed/decomposed accented, Greek and Cyrillic names without FFI.
package.preload["ffi/utf8proc"] = function()
    local upper = {
        ["a"] = "A", ["b"] = "B", ["c"] = "C", ["d"] = "D", ["e"] = "E",
        ["f"] = "F", ["g"] = "G", ["h"] = "H", ["i"] = "I", ["j"] = "J",
        ["k"] = "K", ["l"] = "L", ["m"] = "M", ["n"] = "N", ["o"] = "O",
        ["p"] = "P", ["q"] = "Q", ["r"] = "R", ["s"] = "S", ["t"] = "T",
        ["u"] = "U", ["v"] = "V", ["w"] = "W", ["x"] = "X", ["y"] = "Y",
        ["z"] = "Z", ["à"] = "À", ["â"] = "Â", ["ä"] = "Ä", ["ç"] = "Ç",
        ["é"] = "É", ["è"] = "È", ["ê"] = "Ê", ["ë"] = "Ë", ["î"] = "Î",
        ["ï"] = "Ï", ["ô"] = "Ô", ["ö"] = "Ö", ["ù"] = "Ù", ["û"] = "Û",
        ["ü"] = "Ü", ["œ"] = "Œ", ["æ"] = "Æ", ["α"] = "Α", ["β"] = "Β",
        ["γ"] = "Γ", ["δ"] = "Δ", ["ε"] = "Ε", ["ζ"] = "Ζ", ["η"] = "Η",
        ["θ"] = "Θ", ["ι"] = "Ι", ["κ"] = "Κ", ["λ"] = "Λ", ["μ"] = "Μ",
        ["ν"] = "Ν", ["ξ"] = "Ξ", ["ο"] = "Ο", ["π"] = "Π", ["ρ"] = "Ρ",
        ["σ"] = "Σ", ["ς"] = "Σ", ["τ"] = "Τ", ["υ"] = "Υ", ["φ"] = "Φ",
        ["χ"] = "Χ", ["ψ"] = "Ψ", ["ω"] = "Ω", ["а"] = "А", ["б"] = "Б",
        ["в"] = "В", ["г"] = "Г", ["д"] = "Д", ["е"] = "Е", ["ё"] = "Ё",
        ["ж"] = "Ж", ["з"] = "З", ["и"] = "И", ["й"] = "Й", ["к"] = "К",
        ["л"] = "Л", ["м"] = "М", ["н"] = "Н", ["о"] = "О", ["п"] = "П",
        ["р"] = "Р", ["с"] = "С", ["т"] = "Т", ["у"] = "У", ["ф"] = "Ф",
        ["х"] = "Х", ["ц"] = "Ц", ["ч"] = "Ч", ["ш"] = "Ш", ["щ"] = "Щ",
        ["ъ"] = "Ъ", ["ы"] = "Ы", ["ь"] = "Ь", ["э"] = "Э", ["ю"] = "Ю",
        ["я"] = "Я",
    }
    return {
        lowercase = function(text)
            return (text:gsub("E\204\129", "é"):gsub("e\204\129", "é")
                :gsub("É", "é"):gsub("Σ", "σ"):gsub("Ж", "ж"):lower())
        end,
        uppercase_dumb = function(text)
            return (text:gsub("[%z\1-\127\194-\244][\128-\191]*", function(char)
                return upper[char] or char
            end))
        end,
    }
end

function support.fresh(objects)
    support.shown = {}
    local tracker = require("main"):extend{ ui = { menu = { registerToMainMenu = function() end } } }
    tracker:init()
    tracker.characters = objects or {}
    tracker:invalidateIndexes()
    tracker:ensureIndexes()
    return tracker
end

function support.run()
    local passed, failed = 0, 0
    for _, test in ipairs(support.tests) do
        local ok, err = pcall(test[2])
        if ok then
            passed = passed + 1
            print("PASS " .. test[1])
        else
            failed = failed + 1
            print("FAIL " .. test[1] .. ": " .. tostring(err))
        end
    end
    return passed, failed
end

return support
