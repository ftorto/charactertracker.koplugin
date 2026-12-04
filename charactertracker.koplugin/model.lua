-- Pure Lua 5.1 data helpers. No KOReader, filesystem or UI dependencies.
local Relationships = require("relationships")
local model = {}
local entity_types = { character = true, location = true, faction = true }

function model.copy(value, seen)
    if type(value) ~= "table" then return value end
    seen = seen or {}
    if seen[value] then return seen[value] end
    local result = {}
    seen[value] = result
    for key, child in pairs(value) do
        result[model.copy(key, seen)] = model.copy(child, seen)
    end
    return result
end

local function isArray(value)
    if type(value) ~= "table" then return false end
    local count = 0
    for key in pairs(value) do
        if type(key) ~= "number" or key < 1 or key % 1 ~= 0 then return false end
        count = count + 1
    end
    -- Counting keys, not #value alone, detects holes on both Lua 5.1 and LuaJIT.
    for index = 1, count do
        if value[index] == nil then return false end
    end
    return true
end

local function nonemptyString(value)
    return type(value) == "string" and value:find("%S") ~= nil
end

local function defaultNormalize(name)
    if type(name) ~= "string" then return "" end
    return (name:gsub("^%s*(.-)%s*$", "%1")):lower()
end

--- Validate a decoded array and return a detached normalized snapshot.
--- Invalid data returns nil, error; it is never silently replaced or filtered.
--- Missing legacy collections default to arrays; malformed present ones fail.
function model.normalize(objects)
    if not isArray(objects) then return nil, "Objects must be a dense array" end
    local reserved, id_counts = {}, {}
    for index, object in ipairs(objects) do
        if type(object) ~= "table" or not nonemptyString(object.name) then
            return nil, "Invalid object at index " .. index
        end
        if nonemptyString(object.id) then
            reserved[object.id] = true
            id_counts[object.id] = (id_counts[object.id] or 0) + 1
        end
        for _, field in ipairs({ "aliases", "notes", "relationships" }) do
            local collection = object[field]
            if collection ~= nil and not isArray(collection) then
                return nil, "Invalid " .. field .. " collection at object " .. index
            end
            for entry_index, entry in ipairs(collection or {}) do
                local valid
                if field == "aliases" then
                    valid = type(entry) == "string"
                elseif field == "notes" then
                    valid = type(entry) == "string"
                        or (type(entry) == "table" and type(entry.text) == "string")
                else
                    valid = type(entry) == "table" and type(entry.type) == "string"
                        and (nonemptyString(entry.target_id) or nonemptyString(entry.target))
                end
                if not valid then
                    return nil, "Invalid " .. field .. " entry " .. entry_index .. " at object " .. index
                end
                if field == "relationships" and nonemptyString(entry.target_id) then
                    -- A dangling target is an absent identity, never an available ID.
                    reserved[entry.target_id] = true
                end
            end
        end
    end

    local result, changed = model.copy(objects), false
    local sequence = 0
    for _, object in ipairs(result) do
        local function set(field, value)
            if object[field] ~= value then object[field], changed = value, true end
        end
        -- Reassign ALL duplicate owners, leaving the old ID unresolved. Keeping
        -- the first owner would guess the meaning of every reference to that ID.
        if not nonemptyString(object.id) or id_counts[object.id] > 1 then
            local id
            repeat
                sequence = sequence + 1
                id = "ct-" .. sequence
            until not reserved[id]
            reserved[id] = true
            set("id", id)
        end
        if not entity_types[object.entity_type] then set("entity_type", "character") end
        for _, field in ipairs({ "aliases", "notes", "relationships" }) do
            if object[field] == nil then set(field, {}) end
        end
        -- Persisted aliases are a set of alternate names: drop repetitions and
        -- the primary name itself, keeping the first spelling of each alias.
        local aliases, seen = {}, {}
        local name_key = defaultNormalize(object.name)
        for _, alias in ipairs(object.aliases) do
            local key = defaultNormalize(alias)
            if key ~= name_key and not seen[key] then
                seen[key] = true
                aliases[#aliases + 1] = alias
            end
        end
        if #aliases ~= #object.aliases then
            object.aliases, changed = aliases, true
        end
        for index, note in ipairs(object.notes) do
            if type(note) == "table" then
                local has_metadata = false
                for key in pairs(note) do
                    if key ~= "text" then has_metadata = true end
                end
                -- Older notes can carry page/location metadata: keep it intact.
                if not has_metadata then object.notes[index], changed = note.text, true end
            end
        end
        local rating = tonumber(object.rating) or 0
        if rating ~= rating then rating = 0 end -- NaN cannot index a rating table.
        rating = math.floor(math.max(0, math.min(5, rating)))
        set("rating", rating)
        if object.role == nil then set("role", "") end
    end
    return result, changed
end

--- Return every matching object once, optionally restricted to its type.
--- Inject KOReader's Unicode normalizer at the application boundary.
function model.find(objects, name, entity_type, normalize_name)
    local normalize = normalize_name or defaultNormalize
    local matches = {}
    if type(name) ~= "string" then return matches end
    local key = normalize(name)
    if key == "" then return matches end
    for _, object in ipairs(objects) do
        if not entity_type or (object.entity_type or "character") == entity_type then
            local matched = normalize(object.name) == key
            if not matched then
                for _, alias in ipairs(object.aliases or {}) do
                    if normalize(alias) == key then matched = true; break end
                end
            end
            if matched then matches[#matches + 1] = object end
        end
    end
    return matches
end

-- Stable, lossless text for conflicting JSON metadata (including legacy note metadata).
local function describe(value)
    if type(value) == "string" then return string.format("%q", value) end
    if type(value) ~= "table" then return tostring(value) end
    local keys, parts = {}, {}
    for key in pairs(value) do keys[#keys + 1] = key end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    for _, key in ipairs(keys) do
        parts[#parts + 1] = "[" .. describe(key) .. "]=" .. describe(value[key])
    end
    return "{" .. table.concat(parts, ",") .. "}"
end

local function distinctKeys(collection)
    local keys = {}
    for _, existing in ipairs(collection) do keys[describe(existing)] = true end
    return keys
end

local function appendDistinct(collection, value, keys)
    local key = describe(value)
    keys = keys or distinctKeys(collection)
    if keys[key] then return end
    collection[#collection + 1] = model.copy(value)
    keys[key] = true
end

-- Preserve both sides when two already-equivalent relationships are coalesced.
function model.mergeRelationshipMetadata(owner, destination, source)
    for key, value in pairs(source) do
        if key ~= "target" and key ~= "target_id" and key ~= "target_type" and key ~= "type" then
            if destination[key] == nil then
                destination[key] = model.copy(value)
            elseif describe(destination[key]) ~= describe(value) then
                owner.notes = owner.notes or {}
                appendDistinct(owner.notes, "Merged relationship " .. tostring(key) .. ": " .. describe(value))
            end
        end
    end
end

local core_fields = { id = true, name = true, entity_type = true, aliases = true,
    notes = true, relationships = true, rating = true, role = true }

local function mergeMetadata(destination, source, normalize)
    local names = { [normalize(destination.name)] = true }
    for _, alias in ipairs(destination.aliases) do names[normalize(alias)] = true end
    local function alias(name)
        local key = normalize(name)
        if key ~= "" and not names[key] then
            destination.aliases[#destination.aliases + 1] = name
            names[key] = true
        end
    end
    alias(source.name)
    for _, name in ipairs(source.aliases) do alias(name) end
    local note_keys = distinctKeys(destination.notes)
    for _, note in ipairs(source.notes) do appendDistinct(destination.notes, note, note_keys) end
    destination.rating = math.max(destination.rating, source.rating)
    if destination.role == "" then
        destination.role = model.copy(source.role)
    end
    -- Conflicting metadata is not turned into synthetic notes: timestamps and
    -- other bookkeeping fields are noise, and the survivor value is kept.
    for key, value in pairs(source) do
        if not core_fields[key] and destination[key] == nil then
            destination[key] = model.copy(value)
        end
    end
end

-- Retain every candidate, including cross-type and alias collisions.
local function nameIndex(objects, normalize)
    local all, typed = {}, {}
    local function add(object)
        local names = { object.name }
        for _, alias in ipairs(object.aliases or {}) do names[#names + 1] = alias end
        for _, name in ipairs(names) do
            local key = normalize(name)
            if key ~= "" then
                local kind = object.entity_type or "character"
                all[key] = all[key] or {}
                typed[kind] = typed[kind] or {}
                typed[kind][key] = typed[kind][key] or {}
                all[key][object] = true
                typed[kind][key][object] = true
            end
        end
    end
    local function find(name, kind)
        if type(name) ~= "string" then return {} end
        local key = normalize(name)
        if key == "" then return {} end
        local bucket = kind and (typed[kind] or {})[key] or (not kind and all[key])
        local matches = {}
        for object in pairs(bucket or {}) do matches[#matches + 1] = object end
        return matches
    end
    for _, object in ipairs(objects) do add(object) end
    return add, find
end

--- Import into a detached graph, or reject ambiguous identities without mutation.
--- Every source object participates in ID mapping, including existing matches.
function model.import(destination, source, normalize_name)
    local result, err = model.normalize(destination)
    if not result then return nil, err end
    local incoming
    incoming, err = model.normalize(source)
    if not incoming then return nil, err end
    local normalize = normalize_name or defaultNormalize
    local reserved, id_map, targets, claimed = {}, {}, {}, {}
    -- Dangling references are identities of absent objects, not free IDs.
    local orphan_ids, unresolved_names = {}, {}
    local function collectOrphans(graph)
        local ids = {}
        for _, object in ipairs(graph) do
            if nonemptyString(object.id) then ids[object.id] = true end
        end
        for _, object in ipairs(graph) do
            for _, edge in ipairs(object.relationships or {}) do
                if nonemptyString(edge.target_id) and not ids[edge.target_id] then
                    orphan_ids[edge.target_id] = true
                    reserved[edge.target_id] = true
                end
            end
        end
    end
    -- Use original IDs so normalization itself cannot capture an orphan via ct-N.
    collectOrphans(destination)
    collectOrphans(source)
    for _, graph in ipairs({ result, incoming }) do
        for _, object in ipairs(graph) do
            if orphan_ids[object.id] then
                return nil, "Import would capture unresolved ID: " .. object.id
            end
            reserved[object.id] = true
        end
    end

    -- Resolve against each original snapshot BEFORE adding names or aliases.
    local function canonicalize(graph)
        local ids = {}
        for _, object in ipairs(graph) do ids[object.id] = true end
        local _, find = nameIndex(graph, normalize)
        for _, object in ipairs(graph) do
            for _, edge in ipairs(object.relationships) do
                if edge.target_id then
                    if ids[edge.target_id] then edge.target = nil end
                elseif edge.target then
                    local matches = find(edge.target, edge.target_type)
                    if #matches == 1 then
                        edge.target_id, edge.target = matches[1].id, nil
                    else
                        unresolved_names[#unresolved_names + 1] = edge
                    end
                end
            end
        end
    end
    canonicalize(result)
    canonicalize(incoming)
    local indexObject, find = nameIndex(result, normalize)
    local occupied = {}
    for _, object in ipairs(result) do occupied[object.id] = true end
    local added, sequence = 0, 0
    for index, object in ipairs(incoming) do
        local matches, seen = {}, {}
        local function match(name)
            for _, candidate in ipairs(find(name, object.entity_type)) do
                if not seen[candidate] then
                    matches[#matches + 1], seen[candidate] = candidate, true
                end
            end
        end
        match(object.name)
        for _, name in ipairs(object.aliases) do match(name) end
        if #matches > 1 or (#matches == 1 and claimed[matches[1]]) then
            return nil, "Ambiguous import identity: " .. object.name
        end
        local target = matches[1]
        if target then
            mergeMetadata(target, object, normalize)
        else
            target = model.copy(object)
            -- IDs reserved by incoming objects must not be used for generated IDs.
            if occupied[target.id] then
                repeat sequence = sequence + 1 until not reserved["ct-import-" .. sequence]
                target.id = "ct-import-" .. sequence
                reserved[target.id] = true
            end
            occupied[target.id] = true
            target.relationships = {}
            result[#result + 1] = target
            added = added + 1
        end
        indexObject(target)
        claimed[target] = true
        targets[index], id_map[object.id] = target, target.id
    end

    for _, edge in ipairs(unresolved_names) do
        if #find(edge.target, edge.target_type) == 1 then
            return nil, "Import would capture unresolved name: " .. edge.target
        end
    end
    for index, object in ipairs(incoming) do
        local target = targets[index]
        -- Reuse at most one destination occurrence per incoming occurrence.
        -- This retains duplicates already present in either snapshot, including
        -- legacy types that became identical during migration.
        local remaining = {}
        for _, edge in ipairs(target.relationships) do
            local key = describe(edge)
            remaining[key] = (remaining[key] or 0) + 1
        end
        for _, relationship in ipairs(object.relationships) do
            local edge = model.copy(relationship)
            local was_self = edge.target_id == object.id
            if edge.target_id and id_map[edge.target_id] then edge.target_id = id_map[edge.target_id] end
            -- Only remove self-links created by remapping; preserve prior user data.
            if was_self or edge.target_id ~= target.id then
                local key = describe(edge)
                if (remaining[key] or 0) > 0 then
                    remaining[key] = remaining[key] - 1
                else
                    target.relationships[#target.relationships + 1] = edge
                end
            end
        end
    end
    return result, added
end

--- Explicit same-type fusion in a detached snapshot. Resolve legacy identities
--- before adding aliases/removing objects; ambiguous names are never redirected.
function model.merge(objects, survivor_id, absorbed_id, normalize_name)
    local result, err = model.normalize(objects)
    if not result then return nil, err end
    local ids = {}
    -- Unlike migration, an action must not repair IDs and then act on a different
    -- object (or assign a generated ID that used to be an orphan reference).
    for _, object in ipairs(objects) do
        if not nonemptyString(object.id) or ids[object.id] then
            return nil, "Fusion requires unique existing object IDs"
        end
        ids[object.id] = true
    end
    local survivor, absorbed
    for _, object in ipairs(result) do
        if object.id == survivor_id then survivor = object end
        if object.id == absorbed_id then absorbed = object end
    end
    if not survivor or not absorbed or survivor == absorbed then
        return nil, "Fusion requires two different current objects"
    end
    if survivor.entity_type ~= absorbed.entity_type then
        return nil, "Only objects of the same type can be merged"
    end
    local normalize = normalize_name or defaultNormalize
    for _, object in ipairs(result) do
        for _, edge in ipairs(object.relationships) do
            if edge.target_id then
                if ids[edge.target_id] then edge.target = nil end
            else
                local matches = model.find(result, edge.target, edge.target_type, normalize)
                if #matches > 1 then return nil, "Ambiguous relationship identity: " .. edge.target end
                if #matches == 1 then edge.target_id, edge.target = matches[1].id, nil end
            end
        end
    end
    local aliases, names, notes = {}, { [normalize(survivor.name)] = true }, {}
    for _, alias in ipairs(survivor.aliases) do
        local key = normalize(alias)
        if key ~= "" and not names[key] then
            aliases[#aliases + 1], names[key] = alias, true
        end
    end
    for _, note in ipairs(survivor.notes) do appendDistinct(notes, note) end
    survivor.aliases, survivor.notes = aliases, notes
    mergeMetadata(survivor, absorbed, normalize)
    local merged = {}
    for _, object in ipairs(result) do
        local owner = object == absorbed and survivor or object
        local edges = {}
        for _, relationship in ipairs(object.relationships) do
            local edge = model.copy(relationship)
            local was_self = edge.target_id == object.id
            if edge.target_id == absorbed_id then edge.target_id = survivor_id end
            if was_self or edge.target_id ~= owner.id then edges[#edges + 1] = edge end
        end
        object.relationships = edges
        if object ~= absorbed then merged[#merged + 1] = object end
    end
    for _, edge in ipairs(absorbed.relationships) do
        survivor.relationships[#survivor.relationships + 1] = edge
    end
    -- Coalesce equivalent graph edges even if their legacy spelling/metadata
    -- differed. Preserve conflicting user metadata in notes, not by dropping it.
    for _, object in ipairs(merged) do
        local edges = {}
        for _, edge in ipairs(object.relationships) do
            local duplicate
            for _, existing in ipairs(edges) do
                local same_target = edge.target_id and edge.target_id == existing.target_id
                    or (not edge.target_id and not existing.target_id and edge.target == existing.target
                        and edge.target_type == existing.target_type)
                if same_target and edge.type == existing.type
                    and Relationships.isCustom(edge) == Relationships.isCustom(existing) then
                    duplicate = existing; break
                end
            end
            if duplicate then
                for key, value in pairs(edge) do
                    if duplicate[key] == nil then duplicate[key] = model.copy(value)
                    elseif describe(duplicate[key]) ~= describe(value) then
                        appendDistinct(object.notes, "Merged relationship " .. tostring(key) .. ": " .. describe(value))
                    end
                end
            else
                edges[#edges + 1] = edge
            end
        end
        object.relationships = edges
    end
    return merged
end

return model
