return {
    install = function(CharacterTracker, deps)
        local _ = deps.gettext
        local T = deps.template
        local UIManager = deps.UIManager
        local InfoMessage = deps.InfoMessage
        local MultiInputDialog = deps.MultiInputDialog
        local ENTITY_LABELS = deps.ENTITY_LABELS
        local ROLES = deps.ROLES
        local getEntityLabel = deps.getEntityLabel
        local trim = deps.trim
        local capitalizeFirstLetter = deps.capitalizeFirstLetter
        local notify = deps.notify
        local confirm = deps.confirm
        local showInputDialog = deps.showInputDialog
        local showButtonDialog = deps.showButtonDialog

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

            local ok, err = self:prepareGraphChange(function(proposed)
                proposed[#proposed + 1] = character
            end)
            if not ok then return nil, err end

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

        --- Common object-bound list: reacquire the object by ID and close on dataset
        --- changes. build_items receives the current object and the menu handle.

        function CharacterTracker:deleteCharacter(character)
            if not self:getCharacterIndex(character) then return end
            confirm{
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
                        notify(T(_("%1 '%2' deleted."), getEntityLabel(character), character.name), 2)
                    end
                end,
            }
        end

        function CharacterTracker:showRenameDialog(character, on_done)
            if not self:getCharacterIndex(character) then return end
            local old_name = character.name
            showInputDialog{
                title = T(_("Rename '%1'"), old_name),
                input = old_name,
                action_label = _("Rename"),
                on_submit = function(new_name)
                    if new_name == old_name or not self:canEditObject(character) then return end
                    local err = self:validatePrimaryName(character, new_name)
                    if err then notify(err); return end
                    self:applyIdentityChange(character, function(candidate)
                        candidate.name = new_name
                    end, {
                        dirty = "all",
                        message = T(_("Renamed '%1' → '%2'."), old_name, new_name),
                        timeout = 2,
                        on_done = on_done,
                    })
                end,
            }
        end

        --- Pick one of the existing names as the object's primary name. Selecting an
        --- alias swaps it with the current name in the stored object.

        function CharacterTracker:showRatingDialog(character, on_done)
            if not self:getCharacterIndex(character) then return end
            return showButtonDialog(T(_("Rate '%1'"), character.name), function(close)
                local buttons = {}
                local star_row = {}
                for i = 1, 5 do
                    table.insert(star_row, {
                        text = ("★"):rep(i),
                        callback = function()
                            close()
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
                            close()
                            if not self:canEditObject(character) then return end
                            character.rating = 0
                            self:markDirty()
                            if on_done then on_done() end
                        end,
                    },
                    {
                        text = _("Cancel"),
                        id = "close",
                        callback = close,
                    },
                })
                return buttons
            end)
        end

        function CharacterTracker:showRoleDialog(character, on_done)
            if not self:getCharacterIndex(character) then return end
            return showButtonDialog(T(_("Role of '%1'"), character.name), function(close)
                local buttons = {}
                for _i, role_def in ipairs(ROLES) do
                    table.insert(buttons, {
                        {
                            text = role_def.label,
                            callback = function()
                                close()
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
                        callback = close,
                    },
                })
                return buttons
            end)
        end
    end,
}
