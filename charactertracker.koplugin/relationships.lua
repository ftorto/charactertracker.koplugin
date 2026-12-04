-- Directional relationship vocabulary and the bounded legacy conversion.
local relationships = {}
local marker = "_charactertracker_relation_v1"
local preset_marker, custom_marker = "charactertracker:preset:v1", "charactertracker:custom:v1"

local inverses = {
    family = "family", ["parent of"] = "child of", ["child of"] = "parent of",
    ["ancestor of"] = "descendant of", ["descendant of"] = "ancestor of",
    ["sibling of"] = "sibling of", ["lover of"] = "lover of",
    ["boss of"] = "works for", ["works for"] = "boss of",
    ["mentor of"] = "student of", ["student of"] = "mentor of",
    ally = "ally", enemy = "enemy", friend = "friend",
    ["member of"] = "has member", ["has member"] = "member of",
    from = "origin of", ["origin of"] = "from", ["lives in"] = "home to", ["home to"] = "lives in",
    ["part of"] = "contains", contains = "part of", ["based in"] = "base of", ["base of"] = "based in",
}

local pair_types = {
    ["character:character"] = { "family", "parent of", "child of", "ancestor of", "descendant of",
        "sibling of", "lover of", "boss of", "works for", "mentor of", "student of", "ally", "enemy", "friend" },
    ["character:faction"] = { "member of", "ally", "enemy" },
    ["faction:character"] = { "has member", "ally", "enemy" },
    ["character:location"] = { "from", "lives in" },
    ["location:character"] = { "origin of", "home to" },
    ["faction:faction"] = { "ally", "enemy", "part of", "contains" },
    ["faction:location"] = { "based in" },
    ["location:faction"] = { "base of" },
    ["location:location"] = { "part of", "contains" },
}

function relationships.presets(source_type, target_type)
    local result = {}
    for _, key in ipairs(pair_types[(source_type or "") .. ":" .. (target_type or "")] or {}) do
        result[#result + 1] = key
    end
    return result
end

local function markerSlot(edge)
    local index = 0
    while true do
        local key = index == 0 and marker or marker .. "_" .. index
        local value = edge[key]
        if value == nil or value == preset_marker or value == custom_marker then return key, value end
        index = index + 1
    end
end

function relationships.isCustom(edge)
    local _, value = markerSlot(edge)
    return value ~= preset_marker
end

function relationships.mark(edge, is_custom)
    local key = markerSlot(edge)
    edge[key] = is_custom and custom_marker or preset_marker
    return true
end

function relationships.inverse(type_key, is_custom)
    if is_custom then return type_key end
    return inverses[type_key] or type_key
end

local character_legacy = {
    father = "parent of", mother = "parent of", son = "child of", daughter = "child of",
    brother = "sibling of", sister = "sibling of", spouse = "lover of", lover = "lover of",
    servant = "works for", master = "boss of", mentor = "mentor of",
    family = "family", friend = "friend", ally = "ally", enemy = "enemy",
}
local legacy = { from_location = "from", belongs_to_faction = "member of",
    inside_location = "part of", inside_faction = "part of" }

function relationships.migrate(edge, source_type, target_type)
    -- Never overwrite another author's metadata or reinterpret an already processed edge.
    local _, state = markerSlot(edge)
    if state then return false end
    local old, mapped = edge.type, nil
    if old == "located" then
        mapped = "part of"
    elseif source_type == "character" and target_type == "character" then
        mapped = character_legacy[old]
    elseif source_type == "character" and target_type == "location" and old == "from_location" then
        mapped = legacy[old]
    elseif source_type == "character" and target_type == "faction" and old == "belongs_to_faction" then
        mapped = legacy[old]
    elseif source_type == "location" and target_type == "location" and old == "inside_location" then
        mapped = legacy[old]
    elseif source_type == "faction" and target_type == "faction" and old == "inside_faction" then
        mapped = legacy[old]
    elseif (source_type == "character" and target_type == "faction")
        or (source_type == "faction" and (target_type == "character" or target_type == "faction")) then
        if old == "ally" or old == "enemy" then mapped = old end
    end
    if mapped then
        edge.type = mapped
        relationships.mark(edge, false)
        return true
    end
    -- Mark only potentially meaningful strings: unknown labels already behave as custom.
    if character_legacy[old] or legacy[old] or inverses[old] then
        relationships.mark(edge, true)
        return true
    end
    return false
end

return relationships
