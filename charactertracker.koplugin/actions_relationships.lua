return {
    install = function(CharacterTracker, deps)
        local _ = deps.gettext
        local T = deps.template
        local Model = deps.Model
        local Relationships = deps.Relationships
        local UIManager = deps.UIManager
        local InfoMessage = deps.InfoMessage
        local RELATIONSHIP_ORDER = deps.RELATIONSHIP_ORDER
        local normalizeName = deps.normalizeName
        local getEntityType = deps.getEntityType
        local getEntityLabel = deps.getEntityLabel
        local getRelationshipLabel = deps.getRelationshipLabel
        local notify = deps.notify
        local confirm = deps.confirm
        local showInputDialog = deps.showInputDialog
        local showButtonDialog = deps.showButtonDialog

        -- ============================================================
        -- RELATIONSHIPS
        -- ============================================================

        --- Build relationship rows for both the manager and the detail sheet. The
        --- formatter decides presentation; traversal, resolution and ordering stay here.
        function CharacterTracker:relationshipRows(character, format)
            self:ensureIndexes()
            local rows = {}
            for _, rel in ipairs(character.relationships or {}) do
                local target = self:resolveRelationshipTarget(rel)
                local name = self:getRelationshipTargetName(rel)
                local row = {
                    order = target and RELATIONSHIP_ORDER[getEntityType(target)] or 4,
                    name = normalizeName(name),
                    incoming = false,
                    rel = rel,
                    owner = character,
                    edge = rel,
                    target = target,
                    display_name = name,
                    label = getRelationshipLabel(rel.type, Relationships.isCustom(rel)),
                    nature = target and getEntityLabel(target) or nil,
                }
                row.text = format(row)
                rows[#rows + 1] = row
            end
            for _, rel in ipairs(self:getIncomingRelationships(character)) do
                local source = self.character_by_id[rel.source_id]
                local name = self:getRelationshipSourceName(rel)
                local row = {
                    order = source and RELATIONSHIP_ORDER[getEntityType(source)] or 4,
                    name = normalizeName(name),
                    incoming = true,
                    rel = rel,
                    owner = source,
                    edge = source and source.relationships[rel.relationship_index],
                    target = source,
                    display_name = name,
                    label = getRelationshipLabel(Relationships.inverse(rel.type, rel.is_custom), rel.is_custom),
                    nature = source and getEntityLabel(source) or nil,
                }
                row.text = format(row)
                rows[#rows + 1] = row
            end
            table.sort(rows, function(a, b)
                if a.order ~= b.order then return a.order < b.order end
                if a.name ~= b.name then return a.name < b.name end
                return a.text < b.text
            end)
            return rows
        end

        function CharacterTracker:showRelationshipManager(character, on_close)
            if character.relationships == nil then character.relationships = {} end
            return self:showObjectMenu(character, _("Relationships - %1"), function(current)
                local items = {}
                local rows = self:relationshipRows(current, function(row)
                    return (row.incoming and "← " or "→ ") .. row.label .. " ... " .. row.display_name
                end)
                for _, row in ipairs(rows) do
                    local row_data = row
                    items[#items + 1] = {
                        text = row_data.text,
                        mandatory = row_data.nature,
                        callback = function()
                            local index = row_data.owner
                                and self:relationshipIndex(row_data.owner, row_data.edge)
                            if index then
                                self:showRelationshipActionsDialog(row_data.owner, index, nil,
                                    row_data.incoming and current or nil)
                            end
                        end,
                    }
                end
                items[#items + 1] = {
                    text = _("+ Add relationship"),
                    callback = function()
                        self:showAddRelationshipPicker(current)
                    end,
                }
                return items
            end, on_close, true)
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

            return showButtonDialog(T(_("%1 ... %2 ... %3"), character.name, label, target_name), function(close)
                local buttons = {}
                if target then
                    buttons[#buttons + 1] = {
                        {
                            text = T(_("Open '%1'"), open_target.name),
                            callback = function()
                                close()
                                self:showCharacterDetail(open_target)
                            end,
                        },
                    }
                    buttons[#buttons + 1] = {
                        {
                            text = _("Invert"),
                            callback = function()
                                close()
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
                            close()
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
                                            notify(_("Relationship already exists."))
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
                            close()
                            local index = self:relationshipIndex(character, rel)
                            if index then self:confirmDeleteRelationship(character, index, on_done) end
                        end,
                    },
                    {
                        text = _("Cancel"),
                        id = "close",
                        callback = close,
                    },
                }
                return buttons
            end)
        end

        --- Step 1: pick a compatible target object
        function CharacterTracker:showAddRelationshipPicker(character, on_done)
            if not self:canEditObject(character) then return end
            local object_id = character.id
            return self:showObjectPicker{
                title = function()
                    local current = self:currentObject(object_id)
                    return T(_("Add link from '%1' to…"), current and current.name or "")
                end,
                current = function() return self:currentObject(object_id) end,
                filter = function(object, current) return object ~= current end,
                validate = function(_object, current) return self:canEditObject(current) end,
                on_pick = function(target, current)
                    self:showRelationshipTypePicker(current, target, on_done)
                end,
            }
        end

        --- Step 2: pick the relationship type
        function CharacterTracker:showRelationshipTypePicker(character, target, on_done, on_select)
            self._rel_type_picker = showButtonDialog(
                T(_("'%1' is ___ of '%2'"), character.name, target.name),
                function(close)
                    local buttons = {}
                    local row = {}
                    local types = target.id and Relationships.presets(getEntityType(character), getEntityType(target)) or {}
                    for _i, key in ipairs(types) do
                        local relationship_key = key
                        table.insert(row, {
                            text = getRelationshipLabel(key),
                            callback = function()
                                close()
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
                                close()
                                self:showCustomRelationshipDialog(character, target, on_done, on_select)
                            end,
                        },
                    })

                    table.insert(buttons, {
                        {
                            text = _("Cancel"),
                            id = "close",
                            callback = close,
                        },
                    })
                    return buttons
                end,
                function() self._rel_type_picker = nil end
            )
        end

        function CharacterTracker:showCustomRelationshipDialog(character, target, on_done, on_select)
            showInputDialog{
                title = T(_("Custom relationship: '%1' → '%2'"), character.name, target.name),
                input_hint = _("Relationship (e.g. squire, rival, betrothed)"),
                action_label = on_select and _("Save") or _("Add"),
                on_submit = function(rel_type)
                    if on_select then on_select(rel_type, true)
                    else self:addRelationship(character, target, rel_type, on_done, true) end
                end,
            }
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

            if Relationships.findEdge(character.relationships, target, rel_type, is_custom) then
                UIManager:show(InfoMessage:new{
                    text = T(_("Relationship already exists.")),
                })
                return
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

            confirm{
                text = T(_("Delete relationship?\n\n%1 → %2 (%3)"), character.name,
                    self:getRelationshipTargetName(rel), label),
                ok_text = _("Delete"),
                ok_callback = function()
                    if not self:canEditObject(character) then return end
                    local index = self:relationshipIndex(character, rel)
                    if not index then return end
                    table.remove(character.relationships, index)
                    self:markDirty("rels")
                    notify(_("Relationship deleted."), 1)
                    if on_done then on_done() end
                end,
            }
        end

        --- Get all relationships pointing TO an object (from other objects)
        function CharacterTracker:getIncomingRelationships(character)
            self:ensureIndexes()
            return self.incoming_relationship_lookup[character.id] or {}
        end
    end,
}
