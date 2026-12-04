--[[
    Character Tracker Plugin for KOReader
    Track story objects and add notes while reading.

    Structure:
    - Characters are stored per-book in a JSON file in the book's sidecar directory.
    - Books can be linked to a "series" to share objects across multiple books.
    - Each object has: type, name, aliases, notes, relationships, rating, role.
    - Integrates with KOReader's highlight dialog via addToHighlightDialog().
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

local ENTITY_TYPES = {
    { key = "character", label = _("Character") },
    { key = "location", label = _("Location") },
    { key = "faction", label = _("Faction") },
}

local ENTITY_LABELS = {}
for _i, entity_type in ipairs(ENTITY_TYPES) do
    ENTITY_LABELS[entity_type.key] = entity_type.label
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
    self:saveData()
end

-- Flush any pending edit when the device sleeps or KOReader quits, so the
-- debounced save can never lose data.
function CharacterTracker:onSuspend()
    self:saveData()
end

function CharacterTracker:onFlushSettings()
    self:saveData()
end

function CharacterTracker:onCloseWidget()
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
        self.display_settings[option.key] = type(saved) ~= "table"
            or saved[option.key] ~= false
    end
end

function CharacterTracker:isDisplayOptionVisible(key)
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

function CharacterTracker:cycleEntityType(object, on_done)
    if not self:canMutate() then return nil, self._load_error end
    local object_index = self:getCharacterIndex(object)
    if not object_index then return nil, "Cannot change a stale object" end
    local next_type = { character = "location", location = "faction", faction = "character" }
    local new_type = next_type[getEntityType(object)] or "location"
    local proposed = Model.copy(self.characters)
    proposed[object_index].entity_type = new_type
    local ok, preflight_err = self:preflightIdentityChange(proposed)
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
-- ADD / EDIT / DELETE CHARACTERS
-- ============================================================

function CharacterTracker:addEntity(name, note, entity_type, callback)
    if not self:canMutate() then return nil, self._load_error end
    if not ENTITY_LABELS[entity_type] then
        error("Unsupported entity type: " .. tostring(entity_type))
    end
    local matches = self:getCharactersByName(name, entity_type)
    if #matches > 0 then
        self:showObjectCandidates(matches)
        return
    end

    local character = {
        id = self:newId(),
        name = name,
        entity_type = entity_type,
        aliases = {},
        notes = {},
        relationships = {},
        rating = 0,
        role = "",
        created = os.date("%Y-%m-%d %H:%M"),
    }

    local note_text = trim(note or "")
    if note_text ~= "" then
        table.insert(character.notes, capitalizeFirstLetter(note_text))
    end

    local proposed = {}
    for i, existing in ipairs(self.characters) do proposed[i] = existing end
    proposed[#proposed + 1] = character
    local ok, err = self:preflightIdentityChange(proposed)
    if not ok then
        UIManager:show(InfoMessage:new{ text = tostring(err) })
        return nil, err
    end

    self.characters[#self.characters + 1] = character
    self.characters_sorted = false
    self._positions = nil
    self:markDirty("all")

    UIManager:show(InfoMessage:new{
        text = T(_("%1 '%2' added."), getEntityLabel(character), name),
        timeout = 2,
    })

    if callback then callback(character) end
end

function CharacterTracker:addCharacter(name, note, callback)
    self:addEntity(name, note, "character", callback)
end

function CharacterTracker:showAddCharacterDialog(preselected_name, callback)
    self:showAddEntityDialog("character", preselected_name, callback)
end

function CharacterTracker:showAddEntityDialog(entity_type, preselected_name, callback)
    if not ENTITY_LABELS[entity_type] then
        error("Unsupported entity type: " .. tostring(entity_type))
    end
    local entity_label = getEntityLabel({ entity_type = entity_type })
    local dialog
    dialog = MultiInputDialog:new{
        title = T(_("Add new %1"), entity_label:lower()),
        fields = {
            {
                text = preselected_name or "",
                hint = T(_("%1 name"), entity_label),
            },
            {
                text = "",
                hint = _("Note (optional) - e.g. role, description"),
            },
        },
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
                    text = _("Add"),
                    is_enter_default = true,
                    callback = function()
                        local fields = dialog:getFields()
                        local name = fields[1]:match("^%s*(.-)%s*$") -- trim
                        local note = fields[2]:match("^%s*(.-)%s*$")
                        UIManager:close(dialog)
                        if name == "" then
                            UIManager:show(InfoMessage:new{
                                text = _("Name cannot be empty."),
                            })
                            return
                        end
                        self:addEntity(name, note, entity_type, callback)
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function CharacterTracker:showNotesManager(character, on_close)
    if not self:getCharacterIndex(character) then return end
    local object_id = character.id
    local handle
    local function buildItems()
        character = self:currentObject(object_id)
        if not character then if handle then handle.close() end; return {} end
        local items = {}
        local selected = self:itemSelection(character, "notes")
        for i, note in ipairs(character.notes or {}) do
            local note_text = getNoteText(note)
            items[#items + 1] = {
                text = note_text,
                callback = function()
                    if not selected() then return end
                    self:showNoteActionsDialog(character, i)
                end,
            }
        end

        items[#items + 1] = {
            text = _("+ Add note"),
            callback = function()
                self:showAddNoteDialog(character)
            end,
        }
        return items
    end

    handle = self:showMenu(function()
        local current = self:currentObject(object_id)
        return T(_("Notes - %1"), current and current.name or "")
    end, buildItems, on_close, true)
    return handle
end

function CharacterTracker:showNoteActionsDialog(character, note_index, on_done)
    if not self:getCharacterIndex(character) then return end
    local selected = self:itemSelection(character, "notes", note_index)
    local note = character.notes and character.notes[note_index]
    if not note then return end
    local note_text = getNoteText(note)

    local dialog
    dialog = ButtonDialog:new{
        title = note_text,
        buttons = {
            {
                {
                    text = _("Edit"),
                    callback = function()
                        UIManager:close(dialog)
                        if not selected() then return end
                        self:showEditNoteDialog(character, note_index, on_done)
                    end,
                },
                {
                    text = _("Delete"),
                    callback = function()
                        UIManager:close(dialog)
                        if not selected() then return end
                        self:confirmDeleteNote(character, note_index, on_done)
                    end,
                },
            },
            {
                {
                    text = _("Cancel"),
                    id = "close",
                    callback = function()
                        UIManager:close(dialog)
                    end,
                },
            },
        },
        tap_close_callback = function() dialog = nil end,
    }
    UIManager:show(dialog)
end

function CharacterTracker:showAddNoteDialog(character, on_done)
    if not self:getCharacterIndex(character) then return end
    local dialog
    dialog = InputDialog:new{
        title = T(_("Add note to '%1'"), character.name),
        input_hint = _("Write your note here..."),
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
                    text = _("Save"),
                    is_enter_default = true,
                    callback = function()
                        local text = dialog:getInputText():match("^%s*(.-)%s*$")
                        UIManager:close(dialog)
                        if text == "" then return end

                        if not self:canEditObject(character) then return end
                        text = capitalizeFirstLetter(text)
                        character.notes = character.notes or {}
                        character.notes[#character.notes + 1] = text
                        self:markDirty()
                        UIManager:show(InfoMessage:new{
                            text = _("Note added."),
                            timeout = 1,
                        })
                        if on_done then on_done() end
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function CharacterTracker:showEditNoteDialog(character, note_index, on_done)
    if not self:getCharacterIndex(character) then return end
    local selected = self:itemSelection(character, "notes", note_index)
    if not (character.notes and character.notes[note_index]) then return end
    local old_text = getNoteText(character.notes[note_index])

    local dialog
    dialog = InputDialog:new{
        title = _("Edit note"),
        input = old_text,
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
                    text = _("Save"),
                    is_enter_default = true,
                    callback = function()
                        local text = dialog:getInputText():match("^%s*(.-)%s*$")
                        UIManager:close(dialog)
                        if text == "" then return end

                        if not self:canEditObject(character) or not selected() then return end
                        text = capitalizeFirstLetter(text)
                        if type(character.notes[note_index]) == "table" then
                            character.notes[note_index].text = text
                        else
                            character.notes[note_index] = text
                        end
                        self:markDirty()
                        UIManager:show(InfoMessage:new{
                            text = _("Note updated."),
                            timeout = 1,
                        })
                        if on_done then on_done() end
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function CharacterTracker:confirmDeleteNote(character, note_index, on_done)
    if not self:getCharacterIndex(character) then return end
    local selected = self:itemSelection(character, "notes", note_index)
    if not (character.notes and character.notes[note_index]) then return end
    local note_text = getNoteText(character.notes[note_index])

    UIManager:show(ConfirmBox:new{
        text = T(_("Delete note?\n\n\"%1\""), note_text),
        ok_text = _("Delete"),
        ok_callback = function()
            if not self:canEditObject(character) or not selected() then return end
            table.remove(character.notes, note_index)
            self:markDirty()
            UIManager:show(InfoMessage:new{
                text = _("Note deleted."),
                timeout = 1,
            })
            if on_done then on_done() end
        end,
    })
end

function CharacterTracker:showAliasManager(character, on_close)
    if not self:canEditObject(character) then return end
    local object_id = character.id
    if not character.aliases then
        character.aliases = {}
    end

    local handle
    local function buildItems()
        character = self:currentObject(object_id)
        if not character then if handle then handle.close() end; return {} end
        local items = {}
        local selected = self:itemSelection(character, "aliases")
        for i, alias in ipairs(character.aliases) do
            items[#items + 1] = {
                text = alias,
                callback = function()
                    if not selected() then return end
                    self:showAliasActionsDialog(character, i)
                end,
            }
        end

        items[#items + 1] = {
            text = _("+ Add alias"),
            callback = function()
                self:showAddAliasDialog(character)
            end,
        }
        return items
    end

    handle = self:showMenu(function()
        local current = self:currentObject(object_id)
        return T(_("Aliases - %1"), current and current.name or "")
    end, buildItems, on_close, true)
    return handle
end

function CharacterTracker:showAliasActionsDialog(character, alias_index, on_done)
    if not self:getCharacterIndex(character) then return end
    local selected = self:itemSelection(character, "aliases", alias_index)
    local alias = character.aliases[alias_index]
    if not alias then return end

    local dialog
    dialog = ButtonDialog:new{
        title = alias,
        buttons = {
            {
                {
                    text = _("Edit"),
                    callback = function()
                        UIManager:close(dialog)
                        if not selected() then return end
                        self:showEditAliasDialog(character, alias_index, on_done)
                    end,
                },
                {
                    text = _("Delete"),
                    callback = function()
                        UIManager:close(dialog)
                        if not selected() then return end
                        self:confirmDeleteAlias(character, alias_index, on_done)
                    end,
                },
            },
            {
                {
                    text = _("Cancel"),
                    id = "close",
                    callback = function()
                        UIManager:close(dialog)
                    end,
                },
            },
        },
        tap_close_callback = function() dialog = nil end,
    }
    UIManager:show(dialog)
end

--- Check if an alias is already used by another character
function CharacterTracker:isAliasOrNameTaken(text, exclude_character)
    local entity_type = exclude_character and getEntityType(exclude_character)
    for _, taken_by in ipairs(self:getCharactersByName(text, entity_type)) do
        if taken_by ~= exclude_character then return taken_by.name end
    end
    return nil
end

function CharacterTracker:showAddAliasDialog(character, on_done)
    if not self:getCharacterIndex(character) then return end
    local dialog
    dialog = InputDialog:new{
        title = T(_("Add alias for '%1'"), character.name),
        input_hint = _("Alias (nickname, title, etc.)"),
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
                    text = _("Add"),
                    is_enter_default = true,
                    callback = function()
                        local alias = dialog:getInputText():match("^%s*(.-)%s*$")
                        UIManager:close(dialog)
                        if alias == "" then return end
                        if not self:canEditObject(character) then return end

                        local alias_key = normalizeName(alias)
                        if alias_key == cachedNameKey(character) then
                            UIManager:show(InfoMessage:new{
                                text = _("Alias cannot be the object's name."),
                            })
                            return
                        end

                        -- Check for duplicates
                        local taken_by = self:isAliasOrNameTaken(alias, character)
                        if taken_by then
                            UIManager:show(InfoMessage:new{
                                text = T(_("'%1' is already used by '%2'."), alias, taken_by),
                            })
                            return
                        end

                        -- Check if same alias already exists on this character
                        if character.aliases then
                            for _i, existing in ipairs(character.aliases) do
                                if normalizeName(existing) == alias_key then
                                    UIManager:show(InfoMessage:new{
                                        text = T(_("Alias '%1' already exists."), alias),
                                    })
                                    return
                                end
                            end
                        end

                        if not self:prepareIdentityChange(character, function(candidate)
                            candidate.aliases[#candidate.aliases + 1] = alias
                        end) then return end
                        character.aliases = character.aliases or {}
                        character.aliases[#character.aliases + 1] = alias
                        self:markDirty("names")
                        UIManager:show(InfoMessage:new{
                            text = T(_("Alias '%1' added."), alias),
                            timeout = 1,
                        })
                        if on_done then on_done() end
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function CharacterTracker:showEditAliasDialog(character, alias_index, on_done)
    if not self:getCharacterIndex(character) then return end
    local selected = self:itemSelection(character, "aliases", alias_index)
    local old_alias = character.aliases[alias_index]
    local dialog
    dialog = InputDialog:new{
        title = _("Edit alias"),
        input = old_alias,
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
                    text = _("Save"),
                    is_enter_default = true,
                    callback = function()
                        local alias = dialog:getInputText():match("^%s*(.-)%s*$")
                        UIManager:close(dialog)
                        if alias == "" then return end
                        if not self:canEditObject(character) or not selected() then return end

                        local alias_key = normalizeName(alias)
                        -- Check for duplicates (exclude current value)
                        if alias_key == cachedNameKey(character) then
                            UIManager:show(InfoMessage:new{
                                text = _("Alias cannot be the object's name."),
                            })
                            return
                        end
                        if alias_key ~= normalizeName(old_alias) then
                            local taken_by = self:isAliasOrNameTaken(alias, character)
                            if taken_by then
                                UIManager:show(InfoMessage:new{
                                    text = T(_("'%1' is already used by '%2'."), alias, taken_by),
                                })
                                return
                            end
                            -- Check within same character
                            for i, existing in ipairs(character.aliases) do
                                if i ~= alias_index and normalizeName(existing) == alias_key then
                                    UIManager:show(InfoMessage:new{
                                        text = T(_("Alias '%1' already exists."), alias),
                                    })
                                    return
                                end
                            end
                        end

                        if not self:prepareIdentityChange(character, function(candidate)
                            candidate.aliases[alias_index] = alias
                        end) then return end
                        character.aliases[alias_index] = alias
                        self:markDirty("names")
                        UIManager:show(InfoMessage:new{
                            text = T(_("Alias updated to '%1'."), alias),
                            timeout = 1,
                        })
                        if on_done then on_done() end
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function CharacterTracker:confirmDeleteAlias(character, alias_index, on_done)
    if not self:getCharacterIndex(character) then return end
    local selected = self:itemSelection(character, "aliases", alias_index)
    local alias = character.aliases[alias_index]
    if not alias then return end
    UIManager:show(ConfirmBox:new{
        text = T(_("Delete alias '%1'?"), alias),
        ok_text = _("Delete"),
        ok_callback = function()
            if not self:canEditObject(character) or not selected() then return end
            if not self:prepareIdentityChange(character, function(candidate)
                table.remove(candidate.aliases, alias_index)
            end) then return end
            table.remove(character.aliases, alias_index)
            self:markDirty("names")
            UIManager:show(InfoMessage:new{
                text = T(_("Alias '%1' deleted."), alias),
                timeout = 1,
            })
            if on_done then on_done() end
        end,
    })
end

-- ============================================================
-- RELATIONSHIPS
-- ============================================================

function CharacterTracker:showRelationshipManager(character, on_close)
    if not self:canEditObject(character) then return end
    local object_id = character.id
    if not character.relationships then
        character.relationships = {}
    end

    local handle
    local function buildItems()
        character = self:currentObject(object_id)
        if not character then if handle then handle.close() end; return {} end
        local items = {}
        local relationship_order = { faction = 1, character = 2, location = 3 }
        local relationship_items = {}
        for _i, rel in ipairs(character.relationships) do
            local label = getRelationshipLabel(rel.type, Relationships.isCustom(rel))
            local target_name = self:getRelationshipTargetName(rel)
            local display = "→ " .. target_name .. " (" .. label .. ")"
            local target = self:resolveRelationshipTarget(rel)
            local source, edge = character, rel
            relationship_items[#relationship_items + 1] = {
                order = target and relationship_order[getEntityType(target)] or 4,
                name = normalizeName(target_name),
                item = {
                    text = display,
                    mandatory = target and getEntityLabel(target),
                    callback = function()
                        local index = self:relationshipIndex(source, edge)
                        if index then self:showRelationshipActionsDialog(source, index) end
                    end,
                },
            }
        end

        for _i, rel in ipairs(self:getIncomingRelationships(character)) do
            local label = getRelationshipLabel(Relationships.inverse(rel.type, rel.is_custom), rel.is_custom)
            local source_name = self:getRelationshipSourceName(rel)
            local display = "← " .. source_name .. " (" .. label .. ")"
            local source = self.character_by_id[rel.source_id]
            local edge = source and source.relationships[rel.relationship_index]
            relationship_items[#relationship_items + 1] = {
                order = source and relationship_order[getEntityType(source)] or 4,
                name = normalizeName(source_name),
                item = {
                    text = display,
                    mandatory = source and getEntityLabel(source),
                    callback = function()
                        local index = source and self:relationshipIndex(source, edge)
                        if index then self:showRelationshipActionsDialog(source, index, nil, character) end
                    end,
                },
            }
        end

        table.sort(relationship_items, function(a, b)
            if a.order ~= b.order then return a.order < b.order end
            if a.name ~= b.name then return a.name < b.name end
            return a.item.text < b.item.text
        end)
        for _i, row in ipairs(relationship_items) do
            items[#items + 1] = row.item
        end

        items[#items + 1] = {
            text = _("+ Add relationship"),
            callback = function()
                self:showAddRelationshipPicker(character)
            end,
        }
        return items
    end

    handle = self:showMenu(function()
        local current = self:currentObject(object_id)
        return T(_("Relationships - %1"), current and current.name or "")
    end, buildItems, on_close, true)
    return handle
end

function CharacterTracker:showRelationshipActionsDialog(character, rel_index, on_done, viewed_object)
    if not self:getCharacterIndex(character) then return end
    local rel = character.relationships[rel_index]
    if not rel then return end
    self:ensureIndexes()

    local target = self:resolveRelationshipTarget(rel)
    local target_name = target and target.name or rel.target or _("Unknown")
    local label = getRelationshipLabel(rel.type, Relationships.isCustom(rel))
    -- Navigation uses the opposite endpoint; edits still use the stored source.
    local open_target = viewed_object == target and character or target

    local dialog
    local buttons = {}
    if target then
        buttons[#buttons + 1] = {
            {
                text = T(_("Open '%1'"), open_target.name),
                callback = function()
                    UIManager:close(dialog)
                    self:showCharacterDetail(open_target)
                end,
            },
        }
        buttons[#buttons + 1] = {
            {
                text = _("Invert"),
                callback = function()
                    UIManager:close(dialog)
                    local index = self:relationshipIndex(character, rel)
                    if index then self:invertRelationship(character, index, on_done) end
                end,
            },
        }
    end
    buttons[#buttons + 1] = {
        {
            text = _("Change type"),
            callback = function()
                UIManager:close(dialog)
                if not self:canEditObject(character) or not self:relationshipIndex(character, rel) then return end
                self:showRelationshipTypePicker(character, target or { name = target_name }, nil, function(rel_type, is_custom)
                    if not self:canEditObject(character) or not self:relationshipIndex(character, rel) then return end
                    if rel.type == rel_type and Relationships.isCustom(rel) == is_custom then return end
                    self:ensureIndexes()
                    local resolved = self:resolveRelationshipTarget(rel)
                    for _i, other in ipairs(character.relationships) do
                        if other ~= rel and other.type == rel_type and Relationships.isCustom(other) == is_custom then
                            local same_id = rel.target_id and other.target_id == rel.target_id
                            local same_resolved = resolved and self:resolveRelationshipTarget(other) == resolved
                            local same_legacy = rel.target and not rel.target_id and not other.target_id
                                and rel.target == other.target and rel.target_type == other.target_type
                            if same_id or same_resolved or same_legacy then
                                UIManager:show(InfoMessage:new{ text = _("Relationship already exists.") })
                                return
                            end
                        end
                    end
                    Relationships.mark(rel, is_custom)
                    rel.type = rel_type
                    self:markDirty("rels")
                    if on_done then on_done() end
                end)
            end,
        },
    }
    buttons[#buttons + 1] = {
        {
            text = _("Delete"),
            callback = function()
                UIManager:close(dialog)
                local index = self:relationshipIndex(character, rel)
                if index then self:confirmDeleteRelationship(character, index, on_done) end
            end,
        },
        {
            text = _("Cancel"),
            id = "close",
            callback = function()
                UIManager:close(dialog)
            end,
        },
    }

    dialog = ButtonDialog:new{
        title = T(_("%1 → %2 (%3)"), character.name, target_name, label),
        buttons = buttons,
        tap_close_callback = function() dialog = nil end,
    }
    UIManager:show(dialog)
end

--- Step 1: pick a compatible target object
function CharacterTracker:showAddRelationshipPicker(character, on_done)
    if not self:canEditObject(character) then return end
    local object_id = character.id
    local handle
    handle = self:showTypedObjectMenu(function()
        local current = self:currentObject(object_id)
        return T(_("Add link from '%1' to…"), current and current.name or "")
    end, function()
        character = self:currentObject(object_id)
        if not character then if handle then handle.close() end; return {} end
        self:sortCharacters()
        local others = {}
        for _i, char in ipairs(self.characters) do
            if char ~= character then
                others[#others + 1] = char
            end
        end

        local items = {}
        for _i, char in ipairs(others) do
            local source, target = character, char
            items[#items + 1] = {
                text = target.name,
                character = target,
                callback = function()
                    if not self:canEditObject(source) or not self:getCharacterIndex(target) then return end
                    handle.close()
                    self:showRelationshipTypePicker(source, target, on_done)
                end,
            }
        end
        return items
    end, true, true)
    return handle
end

--- Step 2: pick the relationship type
function CharacterTracker:showRelationshipTypePicker(character, target, on_done, on_select)
    local buttons = {}
    local row = {}

    local types = target.id and Relationships.presets(getEntityType(character), getEntityType(target)) or {}
    for _i, key in ipairs(types) do
        local relationship_key = key
        table.insert(row, {
            text = getRelationshipLabel(key),
            callback = function()
                UIManager:close(self._rel_type_picker)
                self._rel_type_picker = nil
                if on_select then on_select(relationship_key, false)
                else self:addRelationship(character, target, relationship_key, on_done, false) end
            end,
        })
        if #row >= 3 then
            table.insert(buttons, row)
            row = {}
        end
    end
    if #row > 0 then
        table.insert(buttons, row)
    end

    -- Custom type button
    table.insert(buttons, {
        {
            text = _("Custom…"),
            callback = function()
                UIManager:close(self._rel_type_picker)
                self._rel_type_picker = nil
                self:showCustomRelationshipDialog(character, target, on_done, on_select)
            end,
        },
    })

    table.insert(buttons, {
        {
            text = _("Cancel"),
            id = "close",
            callback = function()
                UIManager:close(self._rel_type_picker)
                self._rel_type_picker = nil
            end,
        },
    })

    self._rel_type_picker = ButtonDialog:new{
        title = T(_("'%1' is ___ of '%2'"), character.name, target.name),
        buttons = buttons,
        tap_close_callback = function() self._rel_type_picker = nil end,
    }
    UIManager:show(self._rel_type_picker)
end

function CharacterTracker:showCustomRelationshipDialog(character, target, on_done, on_select)
    local dialog
    dialog = InputDialog:new{
        title = T(_("Custom relationship: '%1' → '%2'"), character.name, target.name),
        input_hint = _("Relationship (e.g. squire, rival, betrothed)"),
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
                    text = on_select and _("Save") or _("Add"),
                    is_enter_default = true,
                    callback = function()
                        local rel_type = dialog:getInputText():match("^%s*(.-)%s*$")
                        UIManager:close(dialog)
                        if rel_type == "" then return end
                        if on_select then on_select(rel_type, true)
                        else self:addRelationship(character, target, rel_type, on_done, true) end
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function CharacterTracker:addRelationship(character, target, rel_type, on_done, is_custom)
    if not self:canMutate() then return nil, self._load_error end
    if not self:getCharacterIndex(character) or not self:getCharacterIndex(target) then
        return nil, "Cannot link a stale object"
    end
    if character == target then return nil, "Cannot link an object to itself" end
    is_custom = is_custom == true
    if not character.relationships then
        character.relationships = {}
    end

    -- Check for duplicate
    for _i, rel in ipairs(character.relationships) do
        if rel.target_id == target.id and rel.type == rel_type and Relationships.isCustom(rel) == is_custom then
            UIManager:show(InfoMessage:new{
                text = T(_("Relationship already exists.")),
            })
            return
        end
    end

    local edge = {
        target_id = target.id,
        type = rel_type,
    }
    Relationships.mark(edge, is_custom)
    character.relationships[#character.relationships + 1] = edge
    self:markDirty("rels")

    local label = getRelationshipLabel(rel_type, is_custom)
    UIManager:show(InfoMessage:new{
        text = T(_("Added: '%1' — %2 → '%3'"), character.name, label, target.name),
        timeout = 2,
    })
    if on_done then on_done() end
end

function CharacterTracker:invertRelationship(character, rel_index, on_done)
    if not self:canMutate() then return nil, self._load_error end
    if not self:getCharacterIndex(character) then return nil, "Cannot invert a stale object" end
    local rel = (character.relationships or {})[rel_index]
    if not rel then return nil, "Relationship no longer exists" end

    self:ensureIndexes()
    local target = self:resolveRelationshipTarget(rel)
    if not target then
        UIManager:show(InfoMessage:new{
            text = _("Cannot swap a relationship with an unknown object."),
        })
        return nil, "Relationship target is unknown or ambiguous"
    end
    if target == character then return nil, "Cannot invert a self relationship" end

    local inverse_type = Relationships.inverse(rel.type, Relationships.isCustom(rel))
    local reverse
    for _i, existing in ipairs(target.relationships or {}) do
        if existing.type == inverse_type and Relationships.isCustom(existing) == Relationships.isCustom(rel)
            and self:resolveRelationshipTarget(existing) == character then
            reverse = existing
            break
        end
    end

    if not target.relationships then
        target.relationships = {}
    end
    if not reverse then
        reverse = Model.copy(rel)
        reverse.type = inverse_type
        reverse.target_id, reverse.target, reverse.target_type = character.id, nil, nil
        target.relationships[#target.relationships + 1] = reverse
    else
        Model.mergeRelationshipMetadata(target, reverse, rel)
    end
    table.remove(character.relationships, rel_index)
    self.character_list_cache = nil
    self:markDirty("rels")
    local saved, err = self:saveData()
    if not saved then return nil, err end

    UIManager:show(InfoMessage:new{
        text = T(_("Inverted: '%1' — %2 → '%3'"), target.name,
            getRelationshipLabel(inverse_type, Relationships.isCustom(rel)), character.name),
        timeout = 2,
    })
    if on_done then on_done() end
    return true
end

function CharacterTracker:confirmDeleteRelationship(character, rel_index, on_done)
    if not self:getCharacterIndex(character) then return end
    local rel = character.relationships[rel_index]
    if not rel then return end
    local label = getRelationshipLabel(rel.type, Relationships.isCustom(rel))

    UIManager:show(ConfirmBox:new{
        text = T(_("Delete relationship?\n\n%1 → %2 (%3)"), character.name,
            self:getRelationshipTargetName(rel), label),
        ok_text = _("Delete"),
        ok_callback = function()
            if not self:canEditObject(character) then return end
            local index = self:relationshipIndex(character, rel)
            if not index then return end
            table.remove(character.relationships, index)
            self:markDirty("rels")
            UIManager:show(InfoMessage:new{
                text = _("Relationship deleted."),
                timeout = 1,
            })
            if on_done then on_done() end
        end,
    })
end

--- Get all relationships pointing TO an object (from other objects)
function CharacterTracker:getIncomingRelationships(character)
    self:ensureIndexes()
    return self.incoming_relationship_lookup[character.id] or {}
end

function CharacterTracker:deleteCharacter(character)
    if not self:getCharacterIndex(character) then return end
    UIManager:show(ConfirmBox:new{
        text = T(_("Delete %1 '%2' and all associated data?"),
            getEntityLabel(character):lower(), character.name),
        ok_text = _("Delete"),
        ok_callback = function()
            if not self:canMutate() then return end
            local idx = self:getCharacterIndex(character)
            if idx then
                if not self:prepareIdentityChange(character, function(_, proposed, index)
                    table.remove(proposed, index)
                end) then return end
                -- Also clean up relationships pointing to this character
                self:ensureIndexes()
                for _i, char in ipairs(self.characters) do
                    local rels = char.relationships
                    if rels then
                        for j = #rels, 1, -1 do
                            local rel = rels[j]
                            if self:resolveRelationshipTarget(rel) == character then
                                table.remove(rels, j)
                            end
                        end
                    end
                end
                table.remove(self.characters, idx)
                self.characters_sorted = false
                self._positions = nil
                self:markDirty("all")
                UIManager:show(InfoMessage:new{
                    text = T(_("%1 '%2' deleted."), getEntityLabel(character), character.name),
                    timeout = 2,
                })
            end
        end,
    })
end

function CharacterTracker:showRenameDialog(character, on_done)
    if not self:getCharacterIndex(character) then return end
    local dialog
    dialog = InputDialog:new{
        title = T(_("Rename '%1'"), character.name),
        input = character.name,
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
                    text = _("Rename"),
                    is_enter_default = true,
                    callback = function()
                        local new_name = dialog:getInputText():match("^%s*(.-)%s*$")
                        UIManager:close(dialog)
                        if new_name == "" or new_name == character.name then return end
                        if not self:canEditObject(character) then return end

                        -- Check if new name conflicts with existing character
                        local taken_by = self:isAliasOrNameTaken(new_name, character)
                        if taken_by then
                            UIManager:show(InfoMessage:new{
                                text = T(_("'%1' is already used by '%2'."), new_name, taken_by),
                            })
                            return
                        end
                        local new_name_key = normalizeName(new_name)
                        if character.aliases then
                            for _i, alias in ipairs(character.aliases) do
                                if normalizeName(alias) == new_name_key then
                                    UIManager:show(InfoMessage:new{
                                        text = T(_("'%1' is already used by '%2'."), new_name, character.name),
                                    })
                                    return
                                end
                            end
                        end

                        local old_name = character.name

                        if not self:prepareIdentityChange(character, function(candidate)
                            candidate.name = new_name
                        end) then return end
                        character.name = new_name
                        normalized_name_cache[character] = nil
                        self.characters_sorted = false
                        self._positions = nil
                        self:markDirty("all")

                        UIManager:show(InfoMessage:new{
                            text = T(_("Renamed '%1' → '%2'."), old_name, new_name),
                            timeout = 2,
                        })

                        if on_done then on_done() end
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

--- Pick one of the existing names as the object's primary name. Selecting an
--- alias swaps it with the current name in the stored object.
function CharacterTracker:showPrimaryNameDialog(character, on_done)
    if not self:getCharacterIndex(character) then return end
    local object_id = character.id
    local current = self:currentObject(object_id)
    if not current then return end
    local dialog
    local buttons = {}
    local function addChoice(label, alias_index, selected)
        buttons[#buttons + 1] = {
            {
                text = label,
                callback = function()
                    UIManager:close(dialog)
                    local object = self:currentObject(object_id)
                    if not object or alias_index == nil then return end
                    if selected and not selected() then return end
                    self:setPrimaryName(object, alias_index, on_done)
                end,
            },
        }
    end
    addChoice(current.name, nil)
    for index, alias in ipairs(current.aliases or {}) do
        addChoice(alias, index, self:itemSelection(current, "aliases", index))
    end
    buttons[#buttons + 1] = {
        {
            text = _("Cancel"),
            id = "close",
            callback = function()
                UIManager:close(dialog)
            end,
        },
    }
    dialog = ButtonDialog:new{
        title = T(_("Primary name of '%1'"), current.name),
        buttons = buttons,
        tap_close_callback = function() dialog = nil end,
    }
    UIManager:show(dialog)
end

function CharacterTracker:setPrimaryName(character, alias_index, on_done)
    if not self:getCharacterIndex(character) then return end
    local selected = self:itemSelection(character, "aliases", alias_index)
    local alias = character.aliases and character.aliases[alias_index]
    if not alias or normalizeName(alias) == cachedNameKey(character) then return end
    if not selected() then return end
    local old_name = character.name
    if not self:prepareIdentityChange(character, function(candidate)
        candidate.name, candidate.aliases[alias_index] = alias, candidate.name
    end) then return end
    character.name, character.aliases[alias_index] = alias, old_name
    normalized_name_cache[character] = nil
    self.characters_sorted = false
    self._positions = nil
    self:markDirty("all")
    UIManager:show(InfoMessage:new{
        text = T(_("Primary name: '%1' → '%2'."), old_name, alias),
        timeout = 2,
    })
    if on_done then on_done() end
    return true
end

-- ============================================================
-- RATING & ROLE
-- ============================================================

function CharacterTracker:showRatingDialog(character, on_done)
    if not self:getCharacterIndex(character) then return end
    local buttons = {}
    local star_row = {}
    local dialog
    for i = 1, 5 do
        table.insert(star_row, {
            text = ("★"):rep(i),
            callback = function()
                UIManager:close(dialog)
                dialog = nil
                if not self:canEditObject(character) then return end
                character.rating = i
                self:markDirty()
                if on_done then on_done() end
            end,
        })
    end
    table.insert(buttons, star_row)
    table.insert(buttons, {
        {
            text = _("Clear rating"),
            callback = function()
                UIManager:close(dialog)
                dialog = nil
                if not self:canEditObject(character) then return end
                character.rating = 0
                self:markDirty()
                if on_done then on_done() end
            end,
        },
        {
            text = _("Cancel"),
            id = "close",
            callback = function()
                UIManager:close(dialog)
                dialog = nil
            end,
        },
    })
    dialog = ButtonDialog:new{
        title = T(_("Rate '%1'"), character.name),
        buttons = buttons,
        tap_close_callback = function() dialog = nil end,
    }
    UIManager:show(dialog)
end

function CharacterTracker:showRoleDialog(character, on_done)
    if not self:getCharacterIndex(character) then return end
    local buttons = {}
    local dialog
    for _i, role_def in ipairs(ROLES) do
        table.insert(buttons, {
            {
                text = role_def.label,
                callback = function()
                    UIManager:close(dialog)
                    dialog = nil
                    if not self:canEditObject(character) then return end
                    character.role = role_def.key
                    self:markDirty()
                    if on_done then on_done() end
                end,
            },
        })
    end
    table.insert(buttons, {
        {
            text = _("Cancel"),
            id = "close",
            callback = function()
                UIManager:close(dialog)
                dialog = nil
            end,
        },
    })
    dialog = ButtonDialog:new{
        title = T(_("Role of '%1'"), character.name),
        buttons = buttons,
        tap_close_callback = function() dialog = nil end,
    }
    UIManager:show(dialog)
end

-- ============================================================
-- CHARACTER DETAIL VIEW
-- ============================================================

function CharacterTracker:buildCharacterDetailText(character)
    self:ensureIndexes()
    local parts = {}
    local sep = "────────────────"

    if self:isDisplayOptionVisible("rating") then
        parts[#parts + 1] = "  " .. _("Rating") .. ":  " .. starsString(character.rating) .. "\n"
    end
    if self:isDisplayOptionVisible("role") then
        parts[#parts + 1] = "  " .. _("Role") .. ":    " .. getRoleLabel(character.role) .. "\n"
    end

    if character.aliases and #character.aliases > 0 then
        parts[#parts + 1] = "  aka: " .. table.concat(character.aliases, ", ") .. "\n"
    end

    if self:isDisplayOptionVisible("relationships") then
        local outgoing = character.relationships or {}
        local incoming = self:getIncomingRelationships(character)
        if #outgoing > 0 or #incoming > 0 then
            parts[#parts + 1] = sep .. "\n"
            parts[#parts + 1] = "  " .. _("Relationships") .. " (" .. (#outgoing + #incoming) .. ")\n"
            local relationship_order = { faction = 1, character = 2, location = 3 }
            local relationship_rows = {}
            for _i, rel in ipairs(outgoing) do
                local target = self:resolveRelationshipTarget(rel)
                local target_nature = target and (" [" .. getEntityLabel(target) .. "]") or ""
                local name = self:getRelationshipTargetName(rel)
                relationship_rows[#relationship_rows + 1] = {
                    order = target and relationship_order[getEntityType(target)] or 4,
                    name = normalizeName(name),
                    text = "  → " .. getRelationshipLabel(rel.type, Relationships.isCustom(rel))
                        .. " ... " .. name .. target_nature .. "\n",
                }
            end
            for _i, rel in ipairs(incoming) do
                local source = self.character_by_id[rel.source_id]
                local source_nature = source and (" [" .. getEntityLabel(source) .. "]") or ""
                local name = self:getRelationshipSourceName(rel)
                relationship_rows[#relationship_rows + 1] = {
                    order = source and relationship_order[getEntityType(source)] or 4,
                    name = normalizeName(name),
                    text = "  ← " .. getRelationshipLabel(Relationships.inverse(rel.type, rel.is_custom), rel.is_custom)
                        .. " ... " .. name .. source_nature .. "\n",
                }
            end
            table.sort(relationship_rows, function(a, b)
                if a.order ~= b.order then return a.order < b.order end
                if a.name ~= b.name then return a.name < b.name end
                return a.text < b.text
            end)
            for _i, row in ipairs(relationship_rows) do
                parts[#parts + 1] = row.text
            end
        end
    end

    if self:isDisplayOptionVisible("notes") then
        if character.notes and #character.notes > 0 then
            parts[#parts + 1] = sep .. "\n"
            parts[#parts + 1] = "  " .. _("Notes") .. " (" .. #character.notes .. ")\n"
            for _i, note in ipairs(character.notes) do
                parts[#parts + 1] = "  ◆ " .. getNoteText(note) .. "\n"
            end
        else
            parts[#parts + 1] = "\n  " .. _("No notes yet.") .. "\n"
        end
    end

    return table.concat(parts)
end

function CharacterTracker:showCharacterDetail(character)
    if not self:getCharacterIndex(character) then return end
    local object_id = character.id
    local graph_generation = self._graph_generation
    local viewer
    local refresh
    local closed = false
    local function buildButtons()
        local buttons_table = {}
        local display_buttons = {}
        if self:isDisplayOptionVisible("rating") then
            display_buttons[#display_buttons + 1] = {
                text = "★ " .. _("Rate"),
                callback = function()
                    self:showRatingDialog(character)
                end,
            }
        end
        if self:isDisplayOptionVisible("role") then
            display_buttons[#display_buttons + 1] = {
                text = _("Role"),
                callback = function()
                    self:showRoleDialog(character)
                end,
            }
        end
        if self:isDisplayOptionVisible("notes") then
            display_buttons[#display_buttons + 1] = {
                text = _("Notes"),
                callback = function()
                    self:showNotesManager(character)
                end,
            }
        end
        for i = 1, #display_buttons, 2 do
            buttons_table[#buttons_table + 1] = { display_buttons[i], display_buttons[i + 1] }
        end

        local character_buttons = {
            {
                text = _("Aliases"),
                callback = function()
                    self:showAliasManager(character)
                end,
            },
        }
        if self:isDisplayOptionVisible("relationships") then
            character_buttons[#character_buttons + 1] = {
                text = _("Relations"),
                callback = function()
                    self:showRelationshipManager(character)
                end,
            }
        end
        buttons_table[#buttons_table + 1] = character_buttons

        buttons_table[#buttons_table + 1] = {
            {
                text = _("Nature"),
                callback = function()
                    local previous_type = getEntityType(character)
                    local ok, err = self:cycleEntityType(character)
                    -- Checked saves already display storage errors. Preflight
                    -- rejections must also be visible, even with earlier dirty edits.
                    if not ok and err and not self._load_error and getEntityType(character) == previous_type then
                        UIManager:show(InfoMessage:new{ text = tostring(err) })
                    end
                end,
            },
            {
                text = _("Merge"),
                callback = function()
                    self:showMergePicker(character)
                end,
            },
        }

        buttons_table[#buttons_table + 1] = {
            {
                text = _("Primary name"),
                callback = function()
                    self:showPrimaryNameDialog(character)
                end,
            },
        }

        buttons_table[#buttons_table + 1] = {
            {
                text = _("Rename"),
                callback = function()
                    self:showRenameDialog(character)
                end,
            },
            {
                text = _("Delete"),
                callback = function()
                    UIManager:close(viewer)
                    self:deleteCharacter(character)
                end,
            },
        }
        buttons_table[#buttons_table + 1] = {
            {
                text = _("Close"),
                id = "close",
                callback = function()
                    UIManager:close(viewer)
                end,
            },
        }

        for _i, row in ipairs(buttons_table) do
            for _j, button in ipairs(row) do
                local callback = button.callback
                button.callback = function()
                    if closed then return end
                    callback()
                end
            end
        end
        return buttons_table
    end

    refresh = function()
        if closed then return end
        if graph_generation ~= self._graph_generation then UIManager:close(viewer); return end
        character = self:currentObject(object_id)
        if not character then UIManager:close(viewer); return end
        viewer.title = character.name .. " (" .. getEntityLabel(character) .. ")"
        viewer.text = self:buildCharacterDetailText(character)
        viewer.buttons_table = buildButtons()
        viewer:reinit()
    end

    viewer = TextViewer:new{
        title = character.name .. " (" .. getEntityLabel(character) .. ")",
        text = self:buildCharacterDetailText(character),
        width = math.floor(Device.screen:getWidth() * 0.9),
        height = math.floor(Device.screen:getHeight() * 0.85),
        buttons_table = buildButtons(),
    }
    self:watchView(viewer, refresh, function() closed = true end)
    UIManager:show(viewer)
    return viewer
end

function CharacterTracker:showMergePicker(object, on_done)
    if not self:canEditObject(object) then return end
    local object_id = object.id
    local handle
    handle = self:showMenu(function()
        local current = self:currentObject(object_id)
        return T(_("Merge into '%1'"), current and current.name or "")
    end, function()
        object = self:currentObject(object_id)
        if not object then if handle then handle.close() end; return {} end
        local items = {}
        self:sortCharacters()
        for _i, candidate in ipairs(self.characters) do
            if object and candidate ~= object and getEntityType(candidate) == getEntityType(object) then
                local survivor, absorbed = object, candidate
                items[#items + 1] = {
                    text = candidate.name,
                    mandatory = getEntityLabel(candidate),
                    callback = function()
                        if not self:canEditObject(survivor) or not self:getCharacterIndex(absorbed)
                            or getEntityType(survivor) ~= getEntityType(absorbed) then return end
                        handle.close()
                        UIManager:show(ConfirmBox:new{
                            text = T(_("Merge '%1' into '%2'?\n\n'%2' keeps its name, ID and nature. '%1' will be removed; its names, notes and links will be retained."), absorbed.name, survivor.name),
                            ok_text = _("Merge"),
                            ok_callback = function()
                                local previous_graph = self.characters
                                local ok, err = self:mergeObjects(survivor, absorbed, on_done)
                                if not ok and err and not self._load_error and self.characters == previous_graph then
                                    UIManager:show(InfoMessage:new{ text = tostring(err) })
                                end
                            end,
                        })
                    end,
                }
            end
        end
        return items
    end, nil, true)
    return handle
end

function CharacterTracker:showObjectCandidates(candidates)
    if #candidates == 1 then return self:showCharacterDetail(candidates[1]) end
    local ids = {}
    for _, object in ipairs(candidates) do ids[object.id] = true end
    local handle
    handle = self:showTypedObjectMenu(_("Choose object"), function()
        local items = {}
        self:sortCharacters()
        for _, object in ipairs(self.characters) do
            if ids[object.id] then
                local candidate = object
                items[#items + 1] = {
                    text = candidate.name,
                    mandatory = getEntityLabel(candidate),
                    character = candidate,
                    callback = function()
                        if not self:getCharacterIndex(candidate) then return end
                        handle.close()
                        self:showCharacterDetail(candidate)
                    end,
                }
            end
        end
        return items
    end, true, true)
    return handle
end

-- ============================================================
-- CHARACTER LIST
-- ============================================================

--- Build a scrollable menu over the current page. Used for every list that can
--- grow with the number of characters, notes, aliases or series: a
--- ButtonDialog would instantiate one widget per row up front.
--- Returns a handle with refresh() and close().
-- Object-bound menus may reacquire stable IDs after a same-graph import/fusion,
-- but must close BEFORE rebuilding against a different dataset's local IDs.
function CharacterTracker:showMenu(title, build_items, on_close, object_bound, custom_title_bar)
    local menu_container
    local menu
    local closed = false
    local graph_generation = self._graph_generation
    local function getTitle() return type(title) == "function" and title() or title end

    local function close()
        if closed then return end
        UIManager:close(menu_container)
    end

    menu = Menu:new{
        title = getTitle(),
        custom_title_bar = custom_title_bar,
        item_table = build_items(),
        is_borderless = true,
        is_popout = false,
        covers_fullscreen_widget = true,
        width = Screen:getWidth(),
        height = Screen:getHeight(),
        onMenuSelect = function(_self, item)
            if item.callback then item.callback() end
        end,
        close_callback = close,
    }
    menu_container = CenterContainer:new{
        dimen = Screen:getSize(),
        menu,
    }
    menu.show_parent = menu_container
    local refresh = function()
        if closed then return end
        if object_bound and graph_generation ~= self._graph_generation then close(); return end
        local items = build_items()
        if not closed then menu:switchItemTable(getTitle(), items, 1) end
    end
    self:watchView(menu_container, refresh, function()
        closed = true
        if on_close then on_close() end
    end)
    UIManager:show(menu_container)

    return {
        menu = menu,
        refresh = refresh,
        close = close,
    }
end

function CharacterTracker:onShowCharacterList()
    self:showCharacterList()
end

-- Share the native tabbed header and filtering between multi-type object lists.
function CharacterTracker:showTypedObjectMenu(title, build_items, object_bound, select_nonempty, show_type_in_title)
    local ButtonTable = require("ui/widget/buttontable")
    local TitleBar = require("ui/widget/titlebar")
    local VerticalGroup = require("ui/widget/verticalgroup")
    local active_type = "character"
    local handle
    local closed = false
    local tab_specs = {
        { key = "character", label = _("Characters"), empty = _("No characters tracked yet."), available = _("No characters available.") },
        { key = "location", label = _("Locations"), empty = _("No locations tracked yet."), available = _("No locations available.") },
        { key = "faction", label = _("Factions"), empty = _("No factions tracked yet."), available = _("No factions available.") },
    }
    if select_nonempty then
        local items = build_items()
        for _, spec in ipairs(tab_specs) do
            local found = false
            for _, item in ipairs(items) do
                if getEntityType(item.character) == spec.key then found = true; break end
            end
            if found then active_type = spec.key; break end
        end
    end
    local row = {}
    local function getTitle()
        local current_title = type(title) == "function" and title() or title
        for _i, spec in ipairs(tab_specs) do
            if active_type == spec.key then
                return show_type_in_title and current_title .. " - " .. spec.label or current_title
            end
        end
    end
    local title_bar = TitleBar:new{
        width = Screen:getWidth(),
        fullscreen = true,
        title = getTitle(),
        close_callback = function() if handle then handle.close() end end,
    }
    for _i, spec in ipairs(tab_specs) do
        local kind = spec.key
        row[#row + 1] = {
            text = spec.label,
            enabled_func = function() return active_type ~= kind end,
            callback = function()
                if not handle or closed then return end
                active_type = kind
                handle.refresh()
            end,
        }
    end
    local tabs = ButtonTable:new{ width = Screen:getWidth(), buttons = { row } }
    -- Menu's custom header participates in both sizing and keyboard focus.
    -- Keep native title/close controls, followed by a row of text-only tabs.
    local header = VerticalGroup:new{ title_bar, tabs }
    function header:getHeight() return self:getSize().h end
    function header:setTitle(title, no_refresh) title_bar:setTitle(title, no_refresh) end
    function header:generateVerticalLayout()
        local layout = title_bar:generateVerticalLayout()
        for _i, buttons in ipairs(tabs.buttons_layout) do
            for _j, tab in ipairs(buttons) do layout[#layout + 1] = { tab } end
        end
        return layout
    end
    handle = self:showMenu(getTitle, function()
        local items = {}
        for _i, item in ipairs(build_items()) do
            if getEntityType(item.character) == active_type then items[#items + 1] = item end
        end
        if #items == 0 then
            for _i, spec in ipairs(tab_specs) do
                if active_type == spec.key then
                    items[1] = { text = select_nonempty and spec.available or spec.empty, enabled = false }
                    break
                end
            end
        end
        return items
    end, function() closed = true end, object_bound, header)
    handle.tabs = tabs
    return handle
end

function CharacterTracker:showCharacterList()
    return self:showTypedObjectMenu(_("Objects"), function()
        return self:buildCharacterListItems()
    end, false, false, true)
end

function CharacterTracker:buildCharacterListItems()
    self:sortCharacters()
    self:ensureIndexes()
    local item_table = self.character_list_cache
    if self._list_dirty or not item_table then
        item_table = {}
        local entries = {}
        for _i, char in ipairs(self.characters) do
            local badges = {}
            -- Stars
            local rating = char.rating or 0
            if self:isDisplayOptionVisible("rating") and rating > 0 then
                badges[#badges + 1] = ("★"):rep(rating)
            end
            -- Role
            local role = char.role or ""
            if self:isDisplayOptionVisible("role") and role ~= "" then
                badges[#badges + 1] = getRoleLabel(role)
            end
            -- Aliases
            if char.aliases and #char.aliases > 0 then
                badges[#badges + 1] = T(_("%1 aliases"), #char.aliases)
            end
            -- Relationships
            if self:isDisplayOptionVisible("relationships") then
                local rel_count = (char.relationships and #char.relationships or 0)
                    + #self:getIncomingRelationships(char)
                if rel_count > 0 then
                    badges[#badges + 1] = T(_("%1 relations"), rel_count)
                end
            end
            -- Counts
            if self:isDisplayOptionVisible("notes") and char.notes and #char.notes > 0 then
                badges[#badges + 1] = T(_("%1 notes"), #char.notes)
            end
            local info
            if #badges > 0 then
                info = table.concat(badges, " · ")
            end

            local function addEntry(name, primary)
                entries[#entries + 1] = {
                    name = name, key = normalizeName(name), character = char, info = info,
                    primary = primary,
                }
            end
            addEntry(char.name, true)
            for _, alias in ipairs(char.aliases or {}) do
                addEntry(alias, false)
            end
        end
        table.sort(entries, function(a, b)
            if a.key == b.key then return a.name < b.name end
            return a.key < b.key
        end)
        for _, entry in ipairs(entries) do
            local entity = entry.character
            item_table[#item_table + 1] = {
                text = entry.primary and (entry.name .. " ★") or entry.name,
                mandatory = entry.info,
                character = entity,
                callback = function()
                    self:showCharacterDetail(entity)
                end,
            }
        end
        self.character_list_cache = item_table
        self._list_dirty = false
    end

    return item_table
end

-- ============================================================
-- HIGHLIGHT INTEGRATION
-- ============================================================

function CharacterTracker:onAssignHighlightToCharacter(selected)
    if not selected then
        UIManager:show(InfoMessage:new{
            text = _("No text selected."),
        })
        return
    end

    local selected_text = selected.text or ""

    -- Check if selected text matches an existing character name or alias
    local trimmed = selected_text:match("^%s*(.-)%s*$")
    local matches = self:getCharactersByName(trimmed)
    if #matches > 0 then
        self:showObjectCandidates(matches)
        return
    end

    if trimmed == "" then
        UIManager:show(InfoMessage:new{
            text = _("No text selected."),
        })
        return
    end

    -- Create the character directly, then show its detail page.
    self:addCharacter(trimmed, nil, function(character)
        self:showCharacterDetail(character)
    end)
end

-- ============================================================
-- SERIES MANAGEMENT
-- ============================================================

function CharacterTracker:showLinkSeriesDialog()
    local available = self:getAvailableSeries()

    -- If there are existing series, show picker first
    if #available > 0 then
        local handle
        local function buildItems()
            local items = {}
            for _i, s in ipairs(available) do
                items[#items + 1] = {
                    text = T(_("%1 (%2 objects)"), s.name, s.count),
                    callback = function()
                        handle.close()
                        self:linkToSeries(s.name, s.path)
                    end,
                }
            end
            items[#items + 1] = {
                text = _("＋ New series"),
                callback = function()
                    handle.close()
                    self:showNewSeriesDialog()
                end,
            }
            items[#items + 1] = {
                text = _("Delete a series…"),
                callback = function()
                    handle.close()
                    self:showDeleteSeriesDialog()
                end,
            }
            return items
        end
        handle = self:showMenu(_("Link book to series"), buildItems)
    else
        -- No existing series, go straight to create
        self:showNewSeriesDialog()
    end
end

function CharacterTracker:showDeleteSeriesDialog()
    local handle
    local function buildItems()
        local items = {}
        for _i, s in ipairs(self:getAvailableSeries()) do
            items[#items + 1] = {
                text = T(_("%1 (%2 objects)"), s.name, s.count),
                callback = function()
                    self:confirmDeleteSeries(s, handle.refresh)
                end,
            }
        end
        if #items == 0 then
            items[#items + 1] = {
                text = _("No series to delete."),
                callback = function() handle.close() end,
            }
        end
        return items
    end
    handle = self:showMenu(_("Delete a series"), buildItems)
end

function CharacterTracker:showNewSeriesDialog()
    local dialog
    dialog = InputDialog:new{
        title = _("New series"),
        input_hint = _("Series name (e.g. A Song of Ice and Fire)"),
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
                    text = _("Create & link"),
                    is_enter_default = true,
                    callback = function()
                        local series = dialog:getInputText():match("^%s*(.-)%s*$")
                        UIManager:close(dialog)
                        if series == "" then
                            UIManager:show(InfoMessage:new{
                                text = _("Series name cannot be empty."),
                            })
                            return
                        end
                        self:linkToSeries(series)
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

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

    UIManager:show(ConfirmBox:new{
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
            if status.warning then UIManager:show(InfoMessage:new{ text = status.warning }) end
            UIManager:show(InfoMessage:new{
                text = T(_("Unlinked from series '%1'."), series),
                timeout = 2,
            })
            return true
        end,
    })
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

function CharacterTracker:confirmDeleteSeries(s, on_done)
    UIManager:show(ConfirmBox:new{
        text = T(_("Delete series '%1'?\n\nThis will permanently remove the shared object file (%2 objects). Books currently linked to this series will lose access to its objects."), s.name, s.count),
        ok_text = _("Delete"),
        ok_callback = function()
            local active = self:getSeriesName() and self:getDataFilePath() == s.path
            local restore, objects, status, path, candidates, err
            if active then
                if not self:canMutate() then return nil, self._load_error end
                restore, err = saveSeriesSource(self)
                if not restore then return nil, err end
                objects, status, path, candidates = stageBookData(self)
                if not objects then return transitionFailed(self, restore, status) end
                path, err = writeBookData(self, objects, status, path, candidates)
                if not path then return transitionFailed(self, restore, err) end
            else
                -- An inactive primary may be corrupt with its only valid graph
                -- in .bak. Repair it through checked storage before removing that
                -- backup, so a failed primary removal still leaves a valid copy.
                local recovered, checked = self:loadCharactersFromFile(s.path)
                if not recovered then return transitionFailed(self, nil, checked) end
                if checked.source == "backup" then
                    local repaired
                    repaired, err = (self.storage or Storage).write(s.path, recovered)
                    if not repaired then return transitionFailed(self, nil, err) end
                end
            end
            -- Remove the backup first: a deleted primary must not be resurrected
            -- by normal backup recovery. ENOENT is the only ignored failure.
            local remove = self.series_fs and self.series_fs.remove or os.remove
            local function checkedRemove(filename, optional)
                local ok, removed, message, code = pcall(remove, filename)
                if ok and (removed or (optional and code == 2)) then return true end
                return nil, "cannot delete " .. filename .. ": " .. tostring(ok and message or removed)
            end
            local deleted
            deleted, err = checkedRemove(s.path .. ".bak", true)
            if not deleted then return transitionFailed(self, restore, err) end
            deleted, err = checkedRemove(s.path, false)
            if not deleted then return transitionFailed(self, restore, err) end
            if active then commitSeriesTransition(self, nil, path, objects, candidates) end
            self._series_cache = nil
            UIManager:show(InfoMessage:new{
                text = T(_("Deleted series '%1'."), s.name),
                timeout = 2,
            })
            if on_done then on_done() end
            return true
        end,
    })
end

function CharacterTracker:showSeriesOptions()
    local series = self:getSeriesName()
    local buttons = {
        {
            {
                text = _("Switch series"),
                callback = function()
                    UIManager:close(self._series_dialog)
                    self._series_dialog = nil
                    self:showLinkSeriesDialog()
                end,
            },
        },
        {
            {
                text = _("Unlink from series"),
                callback = function()
                    UIManager:close(self._series_dialog)
                    self._series_dialog = nil
                    self:unlinkFromSeries()
                end,
            },
        },
        {
            {
                text = _("Close"),
                id = "close",
                callback = function()
                    UIManager:close(self._series_dialog)
                    self._series_dialog = nil
                end,
            },
        },
    }
    self._series_dialog = ButtonDialog:new{
        title = T(_("Series: %1\n%2 shared objects"), series, #self.characters),
        buttons = buttons,
    }
    UIManager:show(self._series_dialog)
end

return CharacterTracker
