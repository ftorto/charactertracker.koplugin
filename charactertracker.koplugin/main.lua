--[[
    Character Tracker Plugin for KOReader
    Track story objects and add notes while reading.

    Structure:
    - Characters are stored per-book in a JSON file in the book's sidecar directory.
    - Books can be linked to a "series" to share objects across multiple books.
    - Each object has: type, name, aliases, notes, relationships, rating, role.
    - Integrates with KOReader's highlight dialog via addToHighlightDialog().
    - Loads focused UI and action modules for object views and series dialogs.
    - Adds a menu entry under Tools for managing objects.
]]

local ButtonDialog = require("ui/widget/buttondialog")
local CenterContainer = require("ui/widget/container/centercontainer")
local Screen = require("device").screen
local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local DocSettings = require("docsettings")
local Device = require("device")
local Dispatcher = require("dispatcher")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local Menu = require("ui/widget/menu")
local MultiInputDialog = require("ui/widget/multiinputdialog")
local TextViewer = require("ui/widget/textviewer")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template
local Utf8Proc = require("ffi/utf8proc")
local Model = require("model")
local Storage = require("storage")
local Relationships = require("relationships")

local CharacterTracker = WidgetContainer:extend{
    name = "charactertracker",
    is_doc_only = true,
    characters = nil,
    data_file = nil,
    display_settings = nil,
    character_lookup = nil,
    character_by_id = nil,
    incoming_relationship_lookup = nil,
    character_list_cache = nil,
    characters_sorted = false,
    -- Lazily maintained state (see ensureIndexes / markDirty)
    _name_index_dirty = false,
    _rel_index_dirty = false,
    _list_dirty = true,
    _dirty = false,
    _save_scheduled = false,
    _scheduled_save = nil,
    _positions = nil,
    _series_dir = nil,
    _series_cache = nil,
}

local RELATIONSHIP_LABELS = {
    family = _("Family"), ["parent of"] = _("Parent of"), ["child of"] = _("Child of"),
    ["ancestor of"] = _("Ancestor of"), ["descendant of"] = _("Descendant of"),
    ["sibling of"] = _("Sibling of"), ["lover of"] = _("Lover of"),
    ["boss of"] = _("Boss of"), ["works for"] = _("Works for"),
    ["mentor of"] = _("Mentor of"), ["student of"] = _("Student of"),
    ally = _("Ally"), enemy = _("Enemy"), friend = _("Friend"),
    ["member of"] = _("Member of"), ["has member"] = _("Has member"),
    from = _("From"), ["origin of"] = _("Origin of"), ["lives in"] = _("Lives in"),
    ["home to"] = _("Home to"), ["part of"] = _("Part of"), contains = _("Contains"),
    ["based in"] = _("Based in"), ["base of"] = _("Base of"),
    ["owned by"] = _("Owned by"), owns = _("Owns"), ["used by"] = _("Used by"), uses = _("Uses"),
    ["given by"] = _("Given by"), gave = _("Gave"), ["wanted by"] = _("Wanted by"), seeks = _("Seeks"),
    ["associated with"] = _("Associated with"), ["paired with"] = _("Paired with"),
    ["stored in"] = _("Stored in"), stores = _("Stores"),
    ["found in"] = _("Found in"), ["found at"] = _("Found at"),
}

-- Plugins cannot install strings into KOReader's central gettext catalog.
-- Supply French labels locally; other languages use gettext.
local FRENCH_RELATIONSHIP_LABELS = {
    family = "Famille", ["parent of"] = "Parent de", ["child of"] = "Enfant de",
    ["ancestor of"] = "Ancêtre de", ["descendant of"] = "Descendant de",
    ["sibling of"] = "Frère ou sœur de", ["lover of"] = "En couple avec",
    ["boss of"] = "Responsable de", ["works for"] = "Travaille pour",
    ["mentor of"] = "Mentor de", ["student of"] = "Élève de",
    ally = "Allié", enemy = "Ennemi", friend = "Ami",
    ["member of"] = "Membre de", ["has member"] = "A pour membre",
    from = "Originaire de", ["origin of"] = "Origine de", ["lives in"] = "Habite à",
    ["home to"] = "Lieu de résidence de", ["part of"] = "Fait partie de", contains = "Contient",
    ["based in"] = "Basé à", ["base of"] = "Base de",
    ["owned by"] = "Possédé par", owns = "Possède", ["used by"] = "Utilisé par", uses = "Utilise",
    ["given by"] = "Donné par", gave = "A donné", ["wanted by"] = "Recherché par", seeks = "Recherche",
    ["associated with"] = "Associé à", ["paired with"] = "Associé à",
    ["stored in"] = "Entreposé dans", stores = "Entrepose",
    ["found in"] = "Trouvé dans", ["found at"] = "Lieu de découverte",
}

local function getRelationshipLabel(type_key, is_custom)
    if not is_custom and type_key and RELATIONSHIP_LABELS[type_key] then
        local lang = type(_) == "table" and _.current_lang
        if type(lang) == "string" and (lang == "fr" or lang:match("^fr[_%-]")) then
            return FRENCH_RELATIONSHIP_LABELS[type_key]
        end
        return RELATIONSHIP_LABELS[type_key]
    end
    return type_key or _("Unknown")
end

-- Single source for object types, their list labels and relationship ordering.
-- Array order is the tab order; relationship_order is the detail-list order.
local ENTITY_CATALOG = {
    {
        key = "character", label = _("Character"), plural = _("Characters"),
        empty = _("No characters tracked yet."), available = _("No characters available."),
        relationship_order = 2,
    },
    {
        key = "location", label = _("Location"), plural = _("Locations"),
        empty = _("No locations tracked yet."), available = _("No locations available."),
        relationship_order = 3,
    },
    {
        key = "faction", label = _("Faction"), plural = _("Factions"),
        empty = _("No factions tracked yet."), available = _("No factions available."),
        relationship_order = 1,
    },
    {
        key = "item", label = _("Item"), plural = _("Items"),
        empty = _("No items tracked yet."), available = _("No items available."),
        relationship_order = 4,
    },
}

local ENTITY_LABELS = {}
local ENTITY_BY_KEY = {}
local RELATIONSHIP_ORDER = {}
local NEXT_ENTITY_TYPE = {}
for index, entity_type in ipairs(ENTITY_CATALOG) do
    ENTITY_LABELS[entity_type.key] = entity_type.label
    ENTITY_BY_KEY[entity_type.key] = entity_type
    RELATIONSHIP_ORDER[entity_type.key] = entity_type.relationship_order
    NEXT_ENTITY_TYPE[entity_type.key] = ENTITY_CATALOG[index % #ENTITY_CATALOG + 1].key
end

local function getEntityType(entity)
    return entity.entity_type or "character"
end

local function getEntityLabel(entity)
    return ENTITY_LABELS[getEntityType(entity)] or ENTITY_LABELS.character
end

-- Role definitions
local ROLES = {
    { key = "",           label = _("Not set") },
    { key = "main",       label = _("Main") },
    { key = "secondary",  label = _("Secondary") },
    { key = "tertiary",   label = _("Tertiary") },
    { key = "mentioned",  label = _("Mentioned") },
    { key = "antagonist", label = _("Antagonist") },
    { key = "narrator",   label = _("Narrator") },
}

local ROLE_LABELS = {}
for _i, role in ipairs(ROLES) do
    ROLE_LABELS[role.key] = role.label
end

local function getRoleLabel(role_key)
    return ROLE_LABELS[role_key or ""] or _("Not set")
end

local DISPLAY_OPTIONS = {
    { key = "rating", label = _("Rating") },
    { key = "role", label = _("Role") },
    { key = "notes", label = _("Notes") },
    { key = "relationships", label = _("Relationships") },
    { key = "page_links", label = _("EPUB object links"), default = false },
}

--- Trim leading/trailing whitespace.
local function trim(s)
    if not s then return "" end
    return (s:gsub("^%s*(.-)%s*$", "%1"))
end

local function normalizeName(name)
    if type(name) ~= "string" then return "" end
    return Utf8Proc.lowercase(trim(name))
end

--- Get plain text from a note (supports legacy table format and current string format).
local function getNoteText(note)
    if type(note) == "table" then return note.text or "" end
    return tostring(note)
end

--- Capitalise the first character of a saved note, preserving the rest.
local function capitalizeFirstLetter(text)
    if type(text) ~= "string" then return text end
    local first = text:match("^([\1-\127\194-\244][\128-\191]*)")
    if not first then return text end
    return Utf8Proc.uppercase_dumb(first) .. text:sub(#first + 1)
end

local function notify(text, timeout)
    UIManager:show(InfoMessage:new{ text = text, timeout = timeout })
end

local function confirm(opts)
    UIManager:show(ConfirmBox:new{
        text = opts.text,
        ok_text = opts.ok_text,
        ok_callback = opts.ok_callback,
        cancel_callback = opts.cancel_callback,
    })
end

--- Shared single-field editor: trim, reject empty, then hand the value back.
local function showInputDialog(opts)
    local dialog
    dialog = InputDialog:new{
        title = opts.title,
        input = opts.input,
        input_hint = opts.input_hint,
        buttons = {
            {
                {
                    text = _("Cancel"),
                    id = "close",
                    callback = function()
                        UIManager:close(dialog)
                    end,
                },
                {
                    text = opts.action_label or _("Save"),
                    is_enter_default = true,
                    callback = function()
                        local text = trim(dialog:getInputText())
                        UIManager:close(dialog)
                        if text == "" then
                            if opts.empty_message then notify(opts.empty_message) end
                            return
                        end
                        opts.on_submit(text)
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
    return dialog
end

--- Shared ButtonDialog shell. `build_buttons` receives a close function so
--- callbacks do not each need to know the dialog variable.
local function showButtonDialog(title, build_buttons, on_close)
    local dialog
    local closed = false
    local function close()
        if closed then return end
        closed = true
        UIManager:close(dialog)
        if on_close then on_close() end
    end
    dialog = ButtonDialog:new{
        title = title,
        buttons = build_buttons(close),
        tap_close_callback = function()
            dialog = nil
            if not closed then
                closed = true
                if on_close then on_close() end
            end
        end,
    }
    UIManager:show(dialog)
    return dialog
end

-- Delay (seconds) before an edit is written to disk.
local SAVE_DELAY = 3

local id_sequence = 0

-- Precomputed star ratings: avoids two string.rep() and a concat per render.
local STAR_STRINGS = {}
do
    local no_rating = _("No rating")
    for i = 0, 5 do
        if i == 0 then
            STAR_STRINGS[0] = no_rating
        else
            STAR_STRINGS[i] = ("★"):rep(i) .. ("☆"):rep(5 - i)
        end
    end
end

local function starsString(rating)
    return STAR_STRINGS[tonumber(rating) or 0] or STAR_STRINGS[0]
end

-- Normalised names are recomputed a lot (sorting, lookups, index rebuilds).
-- Memoise them per character in a weak-keyed table: the cache follows the
-- character's lifetime and never leaks into the JSON file.
local normalized_name_cache = setmetatable({}, { __mode = "k" })

local function cachedNameKey(character)
    local key = normalized_name_cache[character]
    if key == nil then
        key = normalizeName(character.name)
        normalized_name_cache[character] = key
    end
    return key
end

-- ============================================================
-- INIT / LIFECYCLE
-- ============================================================

function CharacterTracker:init()
    self.ui.menu:registerToMainMenu(self)
    self:onDispatcherRegisterActions()
    self.characters = {}
    self.display_settings = {}
    self.character_lookup = {}
    self.character_by_id = {}
    self.incoming_relationship_lookup = {}
    self.character_list_cache = nil
    self.characters_sorted = false
    self._name_index_dirty = false
    self._rel_index_dirty = false
    self._list_dirty = true
    self._dirty = false
    self._save_scheduled = false
    self._scheduled_save = nil
    self._positions = nil
    self._series_dir = nil
    self._series_cache = nil
    self._load_error = nil
    self._data_candidates = nil
    self._new_database = false
    self._save_generation = 0
    self._view_refresh = {}
end

function CharacterTracker:onDispatcherRegisterActions()
    Dispatcher:registerAction("character_tracker_show", {
        category = "none",
        event = "ShowCharacterList",
        title = _("Character Tracker: show objects"),
        reader = true,
    })
end

function CharacterTracker:onReaderReady()
    self:loadDisplaySettings()
    self:loadData()
    self.page_links = require("page_links").new(self)
    self.page_links:attach()
    -- Register our button in the highlight dialog
    if self.ui.highlight then
        self.ui.highlight:addToHighlightDialog("charactertracker_assign", function(this)
            return {
                text = _("Character"),
                callback = function()
                    -- Capture selected text BEFORE closing (onClose clears it)
                    local selected = this.selected_text
                    this:onClose()
                    self:onAssignHighlightToCharacter(selected)
                end,
            }
        end)
    end
end

function CharacterTracker:onCloseDocument()
    if self.page_links then self.page_links:close() end
    self:saveData()
end

function CharacterTracker:onPageUpdate()
    if self.page_links then self.page_links:pageChanged() end
end

function CharacterTracker:onPosUpdate()
    if self.page_links then self.page_links:pageChanged() end
end

function CharacterTracker:onDocumentRerendered()
    if self.page_links then self.page_links:resetLayout() end
end

-- Flush any pending edit when the device sleeps or KOReader quits, so the
-- debounced save can never lose data.
function CharacterTracker:onSuspend()
    if self.page_links then self.page_links:pageChanged() end
    self:saveData()
end

function CharacterTracker:onFlushSettings()
    self:saveData()
end

function CharacterTracker:onCloseWidget()
    if self.page_links then self.page_links:close() end
    self:saveData()
end

-- ============================================================
-- DATA PERSISTENCE
-- ============================================================

--- Reversible encoding of a series name into a file name.
--- Only [A-Za-z0-9-] are kept, spaces become "_", everything else (including
--- "_" and "%") is percent-encoded. Unlike the previous sanitizer this cannot
--- map two different series names to the same file.
local function seriesFileName(series)
    local encoded = series:gsub("[^%w%-]", function(c)
        if c == " " then return "_" end
        return string.format("%%%02X", string.byte(c))
    end)
    return encoded .. ".json"
end

local function seriesNameFromFile(entry)
    local base = entry:gsub("%.json$", "")
    -- Underscores in the encoded name are always spaces (a literal "_" is
    -- stored as %5F), so this replacement is unambiguous.
    base = (base:gsub("_", " "))
    base = base:gsub("%%(%x%x)", function(hex)
        return string.char(tonumber(hex, 16))
    end)
    return base
end

function CharacterTracker:getSeriesDir()
    if self._series_dir then return self._series_dir end
    local dir = DataStorage:getDataDir() .. "/character_tracker"
    self._series_dir = dir
    return dir
end

--- Supported custom-sidecar locations, followed by older per-book locations.
--- Reading tries every location, but never skips a damaged/unreadable database.
function CharacterTracker:getBookDataCandidates()
    if not self.ui.document then return {} end
    local doc_path = self.ui.document.file
    local paths, seen = {}, {}
    local function add(dir)
        if dir and dir ~= "" then
            local path = dir .. "/characters.json"
            if not seen[path] then paths[#paths + 1] = path; seen[path] = true end
        end
    end
    for _, dir in ipairs(DocSettings:getCustomLocationCandidates(doc_path)) do add(dir) end
    add(DocSettings:getSidecarDir(doc_path))
    add(DocSettings:getSidecarDir(doc_path, "doc"))
    add(DocSettings:getSidecarDir(doc_path, "dir"))
    return paths
end

function CharacterTracker:getSeriesName()
    if not self.ui.doc_settings then return nil end
    return self.ui.doc_settings:readSetting("character_tracker_series")
end

function CharacterTracker:setSeriesName(name, explicit_path)
    if not self.ui.doc_settings then return end
    self.ui.doc_settings:saveSetting("character_tracker_series", name)
    self.ui.doc_settings:saveSetting("character_tracker_series_path", name and explicit_path or nil)
    -- Invalidate cached path so it recalculates
    self.data_file = nil
    self._series_cache = nil
end

function CharacterTracker:loadDisplaySettings()
    local saved = self.ui.doc_settings
        and self.ui.doc_settings:readSetting("character_tracker_display_options")
    self.display_settings = {}
    for _i, option in ipairs(DISPLAY_OPTIONS) do
        if option.default == false then
            self.display_settings[option.key] = type(saved) == "table" and saved[option.key] == true
        else
            self.display_settings[option.key] = type(saved) ~= "table" or saved[option.key] ~= false
        end
    end
end

function CharacterTracker:isDisplayOptionVisible(key)
    if key == "page_links" then return self.display_settings and self.display_settings[key] == true or false end
    return not self.display_settings or self.display_settings[key] ~= false
end

function CharacterTracker:saveDisplaySettings()
    if not self.ui.doc_settings then
        UIManager:show(InfoMessage:new{
            text = _("Display settings require an open book."),
        })
        return false
    end
    self.ui.doc_settings:saveSetting("character_tracker_display_options", self.display_settings)
    return true
end

function CharacterTracker:showDisplaySettings()
    local handle
    handle = self:showMenu(_("Display settings"), function()
        local items = {}
        for _i, option in ipairs(DISPLAY_OPTIONS) do
            local key = option.key
            local status = self:isDisplayOptionVisible(key) and _("Shown") or _("Hidden")
            items[#items + 1] = {
                text = T(_("%1: %2"), option.label, status),
                callback = function()
                    if not self.ui.doc_settings then
                        self:saveDisplaySettings()
                        return
                    end
                    self.display_settings[key] = not self:isDisplayOptionVisible(key)
                    if not self:saveDisplaySettings() then return end
                    if key == "page_links" and self.page_links then
                        self.page_links:invalidate()
                        UIManager:setDirty(self.ui.dialog or self.ui, "partial")
                    end
                    self.character_list_cache = nil
                    self._list_dirty = true
                    self:refreshViews()
                end,
            }
        end
        items[#items + 1] = {
            text = _("Done"),
            callback = function()
                handle.close()
            end,
        }
        return items
    end)
end

function CharacterTracker:getDataFilePath()
    if self.data_file then return self.data_file end
    local series = self:getSeriesName()
    if series and series ~= "" then
        self._data_candidates = nil
        local dir = self:getSeriesDir()
        -- Only a picker-selected legacy path may override reversible encoding.
        -- Never guess a lossy sanitized filename for an arbitrary new name.
        local path = self.ui.doc_settings and self.ui.doc_settings:readSetting("character_tracker_series_path")
            or dir .. "/" .. seriesFileName(series)
        self.data_file = path
    else
        self._data_candidates = self:getBookDataCandidates()
        self.data_file = self._data_candidates[1]
    end
    return self.data_file
end

function CharacterTracker:sortCharacters()
    if self.characters_sorted then return end
    table.sort(self.characters, function(a, b)
        local a_name = cachedNameKey(a)
        local b_name = cachedNameKey(b)
        if a_name == b_name then
            return a.name < b.name
        end
        return a_name < b_name
    end)
    self.characters_sorted = true
    self._positions = nil
end

-- ============================================================
-- INDEXES
-- ============================================================

--- Mark one or more derived caches as stale. Rebuilding is deferred to the
--- next read (ensureIndexes), so a batch of edits costs one rebuild at most.
function CharacterTracker:invalidateIndexes(kind)
    if self.page_links then
        self.page_links:invalidate()
        if self.page_links:enabled() then UIManager:setDirty(self.ui.dialog or self.ui, "partial") end
    end
    if kind == "names" then
        self._name_index_dirty = true
    elseif kind == "rels" then
        self._rel_index_dirty = true
    else
        self._name_index_dirty = true
        self._rel_index_dirty = true
    end
    self._list_dirty = true
end

function CharacterTracker:ensureIndexes()
    if self._name_index_dirty then self:rebuildNameIndex() end
    if self._rel_index_dirty then self:rebuildRelationshipIndex() end
end

local function indexCharacterNames(lookup, char)
    local seen = {}
    local function indexName(key)
        if key == "" or seen[key] then return end
        seen[key] = true
        local matches = lookup[key]
        if not matches then
            matches = {}
            lookup[key] = matches
        end
        matches[#matches + 1] = char
    end
    indexName(cachedNameKey(char))
    for _, alias in ipairs(char.aliases or {}) do
        indexName(normalizeName(alias))
    end
end

function CharacterTracker:rebuildNameIndex()
    self.character_lookup = {}
    self.character_by_id = {}
    for _i, char in ipairs(self.characters) do
        if char.id then
            self.character_by_id[char.id] = char
        end
        indexCharacterNames(self.character_lookup, char)
    end
    self._name_index_dirty = false
end

--- Resolve the object a relationship points to (id first, legacy name next).
function CharacterTracker:resolveRelationshipTarget(rel)
    if rel.target_id then
        -- An explicit but missing ID must not rebind to an unrelated namesake.
        return self.character_by_id and self.character_by_id[rel.target_id]
    end
    if rel.target and self.character_lookup then
        local matches = self.character_lookup[normalizeName(rel.target)] or {}
        local found
        for _, candidate in ipairs(matches) do
            if not rel.target_type or getEntityType(candidate) == rel.target_type then
                if found then return nil end
                found = candidate
            end
        end
        return found
    end
    return nil
end

function CharacterTracker:getRelationshipTargetName(rel)
    self:ensureIndexes()
    local target = self:resolveRelationshipTarget(rel)
    if target then return target.name end
    return rel.target or _("Unknown")
end

function CharacterTracker:getRelationshipSourceName(entry)
    self:ensureIndexes()
    if entry.source_id and self.character_by_id then
        local source = self.character_by_id[entry.source_id]
        if source then return source.name end
    end
    return entry.source or _("Unknown")
end

function CharacterTracker:rebuildRelationshipIndex()
    self.incoming_relationship_lookup = {}
    for _i, char in ipairs(self.characters) do
        local rels = char.relationships
        if rels then
            local source_id = char.id
            local source_name = char.name
            for _j = 1, #rels do
                local rel = rels[_j]
                local target = self:resolveRelationshipTarget(rel)
                if target and target ~= char then
                    local target_id = target.id
                    local incoming = self.incoming_relationship_lookup[target_id]
                    if not incoming then
                        incoming = {}
                        self.incoming_relationship_lookup[target_id] = incoming
                    end
                    incoming[#incoming + 1] = {
                        source_id = source_id,
                        source = source_name,
                        relationship_index = _j,
                        type = rel.type,
                        is_custom = Relationships.isCustom(rel),
                    }
                end
            end
        end
    end
    self._rel_index_dirty = false
end

--- Flag an edit: invalidate the right indexes and schedule a debounced write.
function CharacterTracker:markDirty(kind)
    if not self:canMutate() then return nil, self._load_error end
    self:invalidateIndexes(kind)
    self._dirty = true
    self:scheduleSave()
    self:refreshViews()
    return true
end

-- Own listeners by the widget actually shown, not by success-only save callbacks.
-- UIManager:close sends CloseWidget even when close_callback is not called.
function CharacterTracker:watchView(widget, refresh, on_close)
    self._view_refresh[widget] = refresh
    local previous = widget.onCloseWidget
    local closed = false
    widget.onCloseWidget = function(w, ...)
        if closed then return end
        closed = true
        self._view_refresh[w] = nil
        if previous then previous(w, ...) end
        if on_close then on_close() end
    end
end

function CharacterTracker:refreshViews()
    local pending = {}
    for widget, refresh in pairs(self._view_refresh) do
        pending[#pending + 1] = { widget, refresh }
    end
    for _, entry in ipairs(pending) do
        if self._view_refresh[entry[1]] then entry[2]() end
    end
end

function CharacterTracker:canEditObject(object)
    return self:canMutate() and self:getCharacterIndex(object) ~= nil
end

function CharacterTracker:currentObject(id)
    self:ensureIndexes()
    return self.character_by_id[id]
end

-- Edges are identified by reference, never by a delayed numeric row index.
function CharacterTracker:relationshipIndex(object, edge)
    if not self:getCharacterIndex(object) then return end
    for i, current in ipairs(object.relationships or {}) do
        if current == edge then return i end
    end
end

-- Notes and aliases may be strings (including duplicate legacy notes), so reject
-- a delayed selection if its collection changed rather than guess its identity.
function CharacterTracker:itemSelection(object, field, index)
    local collection, snapshot = object[field] or {}, {}
    for i, value in ipairs(collection) do snapshot[i] = value end
    return function()
        if not self:getCharacterIndex(object) or object[field] ~= collection
            or #collection ~= #snapshot then return false end
        for i, value in ipairs(snapshot) do
            if collection[i] ~= value then return false end
        end
        return index == nil or collection[index] ~= nil
    end
end

--- Guard core mutators AND delayed dialog callbacks, not merely visible buttons.
function CharacterTracker:canMutate()
    if not self._load_error then return true end
    self:showStorageError(self._load_error)
    return nil, self._load_error
end

function CharacterTracker:showStorageError(err)
    logger.warn("CharacterTracker:", err)
    UIManager:show(InfoMessage:new{
        text = T(_("Object database error:\n%1\n\nNo data was overwritten. Check storage permissions or restore a valid database, then reopen the book."), tostring(err)),
    })
end

function CharacterTracker:cancelScheduledSave()
    self._save_generation = (self._save_generation or 0) + 1
    if self._save_scheduled and self._scheduled_save then
        UIManager:unschedule(self._scheduled_save)
    end
    self._save_scheduled = false
    self._scheduled_save = nil
end

function CharacterTracker:scheduleSave()
    if self._load_error then return nil, self._load_error end
    if self._save_scheduled then return end
    local generation = self._save_generation or 0
    self._save_scheduled = true
    self._scheduled_save = function()
        if generation ~= (self._save_generation or 0) then return end
        self._save_scheduled = false
        self._scheduled_save = nil
        self:saveData()
    end
    UIManager:scheduleIn(SAVE_DELAY, self._scheduled_save)
end

function CharacterTracker:loadData()
    self:cancelScheduledSave()
    -- IDs are local to a dataset, not a global identity across books/series.
    self._graph_generation = (self._graph_generation or 0) + 1
    self._dirty = false
    self._load_error = nil
    self._new_database = false
    self.characters = {}
    self.characters_sorted = false
    self._positions = nil
    self._name_index_dirty = true
    self._rel_index_dirty = true
    self._list_dirty = true

    local path = self:getDataFilePath()
    local store = self.storage or Storage
    local objects, status
    local series = self:getSeriesName()
    local candidates = { path }
    if self._data_candidates and (not series or series == "") then
        candidates = Model.copy(self._data_candidates)
    end
    if self.ui.document and (not series or series == "") then
        candidates[#candidates + 1] = self.ui.document.file .. ".characters.json"
    end
    if not path then status = "no database path" end
    for _, candidate in ipairs(candidates) do
        objects, status = store.read(candidate)
        if not objects or status.source ~= "missing" then
            path = candidate
            break
        end
    end
    if not objects then
        self._load_error = tostring(status)
    else
        self.characters = objects
        local changed, migration_err = self:migrateData(Storage.isNormalized(status, objects))
        if changed == nil then
            self.characters = {}
            self._load_error = tostring(migration_err)
        else
            self.data_file = path
            self._new_database = status.source == "missing"
            self._dirty = changed or status.changed or status.source == "backup"
            if status.source == "backup" then
                UIManager:show(InfoMessage:new{ text = T(_("Object database recovered from backup:\n%1"), status.warning) })
            end
            if self._dirty then self:scheduleSave() end
        end
    end
    self:invalidateIndexes()
    self:sortCharacters()
    self:ensureIndexes()
    self:refreshViews()
    if self._load_error then
        self:showStorageError(self._load_error)
        return nil, self._load_error
    end
    return true
end

--- Validate and migrate a detached snapshot. Returns changed, or nil, error.
--- Unresolved/ambiguous links and user metadata are preserved, never guessed.
function CharacterTracker:migrateData(already_normalized)
    local changed = false
    if not already_normalized then
        local normalized
        normalized, changed = Model.normalize(self.characters)
        if not normalized then return nil, changed end
        if changed then
            self.characters = normalized
            self._positions = nil
        end
    end

    -- The name index is needed to resolve legacy relationships by name.
    self:rebuildNameIndex()

    for _i, char in ipairs(self.characters) do
        local rels = char.relationships
        for _j = 1, #rels do
            local rel = rels[_j]
            local target = self:resolveRelationshipTarget(rel)
            if Relationships.migrate(rel, getEntityType(char), target and getEntityType(target)) then
                changed = true
            end
            if target and target ~= char and (rel.target_id ~= target.id or rel.target ~= nil) then
                rel.target_id = target.id
                rel.target = nil
                changed = true
            end
        end
    end

    -- Snapshot replacement also invalidates relationship entries holding old references.
    self._rel_index_dirty = true
    if changed then
        self._name_index_dirty = true
        self._rel_index_dirty = true
        self._list_dirty = true
    end
    return changed
end

-- Migrate imported data against its own identity index before it is merged with
-- another dataset. The active tracker and the caller's snapshot stay untouched.
local function migrateDetached(objects)
    local snapshot = CharacterTracker:extend{ characters = Model.copy(objects) }
    local changed, err = snapshot:migrateData(false)
    if changed == nil then return nil, err end
    return snapshot.characters
end

--- Checked storage; failed writes retain dirty state and never reorder the UI model.
function CharacterTracker:saveData(force)
    self:cancelScheduledSave()
    if self._load_error then return nil, self._load_error end
    if not self._dirty and not force then return true end
    local path = self:getDataFilePath()
    local store = self.storage or Storage
    local saved, err = store.write(path, self.characters)
    -- Only a genuinely new per-book database may move to another supported
    -- sidecar. Existing unreadable/damaged files must not become shadow copies.
    if not saved and self._new_database and self._data_candidates then
        for _, candidate in ipairs(self._data_candidates) do
            if candidate ~= path then
                local existing, status = store.read(candidate)
                if not existing or status.source ~= "missing" then
                    err = "fallback database is not missing: " .. candidate
                    break
                end
                saved, err = store.write(candidate, self.characters)
                if saved then path = candidate; break end
            end
        end
    end
    if not saved then
        self._dirty = true
        self:showStorageError(err)
        return nil, err
    end
    self.data_file = path
    self._new_database = false
    self._dirty = false
    self._series_cache = nil
    return true
end

--- Load characters from a specific file path (helper for merging)
function CharacterTracker:loadCharactersFromFile(path)
    return (self.storage or Storage).read(path)
end

--- Complete, typed import; failure leaves the active graph untouched.
function CharacterTracker:mergeCharacters(source_chars)
    if not self:canMutate() then return nil, self._load_error end
    local source, err = migrateDetached(source_chars)
    if not source then return nil, err end
    local merged, count = Model.import(self.characters, source, normalizeName)
    if not merged then return nil, count end
    self.characters = merged
    self.characters_sorted = false
    self._positions = nil
    self:markDirty("all")
    return count
end

--- Explicit fusion is guarded here as well as in the picker. Snapshot replacement
--- deliberately makes every previously captured object stale.
function CharacterTracker:mergeObjects(survivor, absorbed, on_done)
    if not self:canMutate() then return nil, self._load_error end
    if not self:getCharacterIndex(survivor) or not self:getCharacterIndex(absorbed) then
        return nil, "Cannot merge a stale object"
    end
    local merged, err = Model.merge(self.characters, survivor.id, absorbed.id, normalizeName)
    if not merged then return nil, err end
    self.characters = merged
    self.characters_sorted = false
    self._positions = nil
    self.character_list_cache = nil
    self:markDirty("all")
    local saved
    saved, err = self:saveData()
    if not saved then return nil, err end
    if on_done then
        for _, object in ipairs(merged) do
            if object.id == survivor.id then on_done(object); break end
        end
    end
    return true
end

-- Validate the whole proposed name/type candidate set before touching any edge.
-- Unique legacy targets are pinned to their ORIGINAL ID; unresolved targets must
-- retain exactly their original candidates, never capture or rebind implicitly.
function CharacterTracker:preflightIdentityChange(proposed)
    local resolved = {}
    -- Preserve original graph identities before changing the typed-name lookup.
    -- Preflight the entire graph first: an unsafe unresolved/ambiguous edge must
    -- not leave earlier edges partially canonicalized when the action is rejected.
    for _, source in ipairs(self.characters) do
        for _, edge in ipairs(source.relationships or {}) do
            if not edge.target_id and edge.target then
                local before = Model.find(self.characters, edge.target, edge.target_type, normalizeName)
                if #before == 1 then
                    resolved[#resolved + 1] = { edge = edge, id = before[1].id }
                else
                    local after = Model.find(proposed, edge.target, edge.target_type, normalizeName)
                    local original_ids = {}
                    for _, candidate in ipairs(before) do original_ids[candidate.id] = true end
                    if #before ~= #after then
                        return nil, "Change would alter unresolved relationship: " .. edge.target
                    end
                    for _, candidate in ipairs(after) do
                        if not original_ids[candidate.id] then
                            return nil, "Change would alter ambiguous relationship: " .. edge.target
                        end
                    end
                end
            end
        end
    end
    for _, entry in ipairs(resolved) do
        entry.edge.target_id, entry.edge.target = entry.id, nil
    end
    return true
end

-- UI identity edits share the same atomic preflight as Nature. Rejection is
-- visible and leaves both user fields and earlier unique edges untouched.
function CharacterTracker:prepareIdentityChange(object, change)
    local index = self:getCharacterIndex(object)
    if not index then return end
    local proposed = Model.copy(self.characters)
    change(proposed[index], proposed, index)
    local ok, err = self:preflightIdentityChange(proposed)
    if not ok then UIManager:show(InfoMessage:new{ text = tostring(err) }) end
    return ok, err
end

--- Apply a preflighted identity edit to the live object and refresh indexes.
function CharacterTracker:applyIdentityChange(object, change, options)
    if not self:prepareIdentityChange(object, change) then return false end
    change(object, self.characters, self:getCharacterIndex(object))
    normalized_name_cache[object] = nil
    self.characters_sorted = false
    self._positions = nil
    self:markDirty((options and options.dirty) or "all")
    if options and options.message then
        UIManager:show(InfoMessage:new{ text = options.message, timeout = options.timeout })
    end
    if options and options.on_done then options.on_done() end
    return true
end

--- Preflight a graph-level change. Shallow copies preserve edge pinning done by
--- preflight; deep copies isolate changes that must not touch live edges.
function CharacterTracker:prepareGraphChange(change, deep, quiet)
    local proposed
    if deep then
        proposed = Model.copy(self.characters)
    else
        proposed = {}
        for index, object in ipairs(self.characters) do proposed[index] = object end
    end
    change(proposed)
    local ok, err = self:preflightIdentityChange(proposed)
    if not ok and not quiet then
        UIManager:show(InfoMessage:new{ text = tostring(err) })
    end
    return ok, err
end

function CharacterTracker:cycleEntityType(object, on_done)
    if not self:canMutate() then return nil, self._load_error end
    local object_index = self:getCharacterIndex(object)
    if not object_index then return nil, "Cannot change a stale object" end
    local new_type = NEXT_ENTITY_TYPE[getEntityType(object)] or "location"
    local ok, preflight_err = self:prepareGraphChange(function(proposed)
        proposed[object_index].entity_type = new_type
    end, true, true)
    if not ok then return nil, preflight_err end
    object.entity_type = new_type
    self.character_list_cache = nil
    self:markDirty("all")
    local saved, err = self:saveData()
    if not saved then return nil, err end
    if on_done then on_done(object) end
    return true
end

-- ============================================================
-- HELPERS
-- ============================================================

function CharacterTracker:getCharactersByName(name, entity_type)
    self:ensureIndexes()
    local matches = {}
    for _, candidate in ipairs(self.character_lookup[normalizeName(name)] or {}) do
        if not entity_type or getEntityType(candidate) == entity_type then
            matches[#matches + 1] = candidate
        end
    end
    return matches
end

function CharacterTracker:getCharacterByName(name, entity_type)
    local matches = self:getCharactersByName(name, entity_type)
    if #matches == 1 then return matches[1] end
end

--- Position in self.characters, cached in a weak-keyed map so it stays O(1)
--- between structural changes.
function CharacterTracker:getCharacterIndex(character)
    local positions = self._positions
    if not positions then
        positions = setmetatable({}, { __mode = "k" })
        for i, char in ipairs(self.characters) do
            positions[char] = i
        end
        self._positions = positions
    end
    return positions[character]
end

function CharacterTracker:newId()
    id_sequence = id_sequence + 1
    return string.format("%x-%x-%x", os.time(), id_sequence, math.random(0, 0xFFFFFF))
end

-- ============================================================
-- SERIES MANAGEMENT
-- ============================================================

-- Source persistence is allowed, but a failed transition must restore active
-- state (including dirty state). Old scheduled callbacks remain invalidated.
local function saveSeriesSource(self)
    local dirty, path, candidates = self._dirty, self.data_file, self._data_candidates
    local new_database, cache = self._new_database, self._series_cache
    local function restore()
        self._dirty, self.data_file, self._data_candidates = dirty, path, candidates
        self._new_database, self._series_cache = new_database, cache
    end
    local saved, err = self:saveData(true)
    if not saved then restore(); return nil, err end
    return restore
end

local function transitionFailed(self, restore, err)
    if restore then restore() end
    self:showStorageError(err)
    return nil, err
end

-- Validate the book's pre-link database, not a copy of the shared graph.
local function stageBookData(self)
    local candidates = self:getBookDataCandidates()
    local paths = Model.copy(candidates)
    if self.ui.document then paths[#paths + 1] = self.ui.document.file .. ".characters.json" end
    local store = self.storage or Storage
    for _, path in ipairs(paths) do
        local objects, status = store.read(path)
        if not objects then return nil, status end
        if status.source ~= "missing" then
            local normalized, err = Model.import(objects, {}, normalizeName)
            if not normalized then return nil, err end
            local migrated, migration_err = migrateDetached(normalized)
            if not migrated then return nil, migration_err end
            return migrated, status, path, candidates
        end
    end
    if not candidates[1] then return nil, "no per-book database path" end
    return {}, { source = "missing" }, candidates[1], candidates
end

local function writeBookData(self, objects, status, path, candidates)
    local store = self.storage or Storage
    local saved, err = store.write(path, objects)
    if not saved and status.source == "missing" then
        for _, candidate in ipairs(candidates) do
            if candidate ~= path then
                local existing, checked = store.read(candidate)
                if not existing or checked.source ~= "missing" then
                    return nil, "fallback database is not missing: " .. candidate
                end
                saved, err = store.write(candidate, objects)
                if saved then return candidate end
            end
        end
    end
    if not saved then return nil, err end
    return path
end

local function commitSeriesTransition(self, name, path, objects, candidates)
    self:cancelScheduledSave()
    self._graph_generation = (self._graph_generation or 0) + 1
    self:setSeriesName(name, name and path or nil)
    self.data_file, self.characters = path, objects
    self._data_candidates = candidates
    self._load_error, self._dirty, self._new_database = nil, false, false
    self.characters_sorted, self._positions = false, nil
    self:invalidateIndexes()
    self:sortCharacters()
    self:ensureIndexes()
    self:refreshViews()
end

function CharacterTracker:linkToSeries(series_name, explicit_path)
    if not self:canMutate() then return nil, self._load_error end
    if type(series_name) ~= "string" or not series_name:find("%S") then
        return transitionFailed(self, nil, "series name cannot be empty")
    end
    if not self.ui.doc_settings then return transitionFailed(self, nil, "series linking requires an open book") end
    local restore, err = saveSeriesSource(self)
    if not restore then return nil, err end
    local path = explicit_path or self:getSeriesDir() .. "/" .. seriesFileName(series_name)
    local target, status = self:loadCharactersFromFile(path)
    if not target then return transitionFailed(self, restore, status) end
    target, err = migrateDetached(target)
    if not target then return transitionFailed(self, restore, err) end
    local merged, count = Model.import(target, self.characters, normalizeName)
    if not merged then return transitionFailed(self, restore, count) end
    local saved
    saved, err = (self.storage or Storage).write(path, merged)
    if not saved then return transitionFailed(self, restore, err) end
    commitSeriesTransition(self, series_name, path, merged)
    if status.warning then UIManager:show(InfoMessage:new{ text = status.warning }) end
    UIManager:show(InfoMessage:new{
        text = T(_("Linked to series '%1'.\nMerged objects: %2 new added."), series_name, count),
    })
    return true
end

function CharacterTracker:unlinkFromSeries()
    local series = self:getSeriesName()
    if not series or series == "" then return end

    confirm{
        text = T(_("Unlink this book from series '%1'?\n\nThe shared objects will remain in the series. This book will go back to its own object list."), series),
        ok_text = _("Unlink"),
        ok_callback = function()
            if not self:canMutate() then return nil, self._load_error end
            local restore, err = saveSeriesSource(self)
            if not restore then return nil, err end
            local objects, status, path, candidates = stageBookData(self)
            if not objects then return transitionFailed(self, restore, status) end
            local written
            written, err = writeBookData(self, objects, status, path, candidates)
            if not written then return transitionFailed(self, restore, err) end
            commitSeriesTransition(self, nil, written, objects, candidates)
            if status.warning then notify(status.warning) end
            notify(T(_("Unlinked from series '%1'."), series), 2)
            return true
        end,
    }
end

--- List all available series files
function CharacterTracker:getAvailableSeries()
    if self._series_cache then return self._series_cache end

    local series = {}
    local dir = self:getSeriesDir()
    local ok, iter, dir_obj = pcall(lfs.dir, dir)
    if ok then
        for entry in iter, dir_obj do
            if entry ~= "." and entry ~= ".." and entry:match("%.json$") then
                local path = dir .. "/" .. entry
                local chars, status = self:loadCharactersFromFile(path)
                if not chars then self:showStorageError(status) end
                series[#series + 1] = {
                    name = seriesNameFromFile(entry),
                    path = path,
                    count = chars and #chars or "?",
                    load_error = not chars and status or nil,
                }
            end
        end
    end
    table.sort(series, function(a, b) return a.name < b.name end)
    self._series_cache = series
    return series
end

-- ============================================================
-- MENU REGISTRATION
-- ============================================================

function CharacterTracker:addToMainMenu(menu_items)
    menu_items.character_tracker = {
        text = _("Character Tracker"),
        sorting_hint = "tools",
        sub_item_table = {
            {
                text = _("Object list"),
                keep_menu_open = false,
                callback = function()
                    self:showCharacterList()
                end,
            },
            {
                text = _("Display settings"),
                keep_menu_open = false,
                callback = function()
                    self:showDisplaySettings()
                end,
            },
            {
                text = _("Add character"),
                keep_menu_open = false,
                callback = function()
                    self:showAddCharacterDialog()
                end,
            },
            {
                text = _("Add location"),
                keep_menu_open = false,
                callback = function()
                    self:showAddEntityDialog("location")
                end,
            },
            {
                text = _("Add faction"),
                keep_menu_open = false,
                callback = function()
                    self:showAddEntityDialog("faction")
                end,
            },
            {
                text = _("Add item"),
                keep_menu_open = false,
                callback = function()
                    self:showAddEntityDialog("item")
                end,
            },
            {
                text = _("Link to series"),
                keep_menu_open = false,
                callback = function()
                    local series = self:getSeriesName()
                    if series and series ~= "" then
                        self:showSeriesOptions()
                    else
                        self:showLinkSeriesDialog()
                    end
                end,
            },
        },
    }
end


local module_dependencies = {
    gettext = _, template = T, Model = Model, Relationships = Relationships, Storage = Storage,
    UIManager = UIManager, InfoMessage = InfoMessage, Device = Device, Screen = Screen,
    TextViewer = TextViewer, MultiInputDialog = MultiInputDialog,
    CenterContainer = CenterContainer, Menu = Menu, lfs = lfs,
    ENTITY_CATALOG = ENTITY_CATALOG, ENTITY_LABELS = ENTITY_LABELS,
    RELATIONSHIP_ORDER = RELATIONSHIP_ORDER, ROLES = ROLES,
    normalizeName = normalizeName, getEntityType = getEntityType, getEntityLabel = getEntityLabel,
    getRoleLabel = getRoleLabel, getRelationshipLabel = getRelationshipLabel,
    trim = trim, getNoteText = getNoteText, capitalizeFirstLetter = capitalizeFirstLetter,
    notify = notify, confirm = confirm, showInputDialog = showInputDialog,
    showButtonDialog = showButtonDialog, starsString = starsString,
    cachedNameKey = cachedNameKey, saveSeriesSource = saveSeriesSource,
    transitionFailed = transitionFailed, stageBookData = stageBookData,
    writeBookData = writeBookData, commitSeriesTransition = commitSeriesTransition,
}

for _, module_name in ipairs({
    "ui_components", "object_list", "object_detail", "actions_objects",
    "actions_notes", "actions_aliases", "actions_relationships", "actions_merge", "series_ui",
}) do
    require(module_name).install(CharacterTracker, module_dependencies)
end

return CharacterTracker
