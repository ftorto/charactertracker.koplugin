return {
    install = function(CharacterTracker, deps)
        local _ = deps.gettext
        local T = deps.template
        local normalizeName = deps.normalizeName
        local getEntityType = deps.getEntityType
        local cachedNameKey = deps.cachedNameKey
        local notify = deps.notify
        local confirm = deps.confirm
        local showInputDialog = deps.showInputDialog
        local showButtonDialog = deps.showButtonDialog

        function CharacterTracker:showAliasManager(character, on_close)
            if character.aliases == nil then character.aliases = {} end
            return self:showObjectMenu(character, _("Aliases - %1"), function(current)
                local items = {}
                local selected = self:itemSelection(current, "aliases")
                for index, alias in ipairs(current.aliases) do
                    items[#items + 1] = {
                        text = alias,
                        callback = function()
                            if not selected() then return end
                            self:showAliasActionsDialog(current, index)
                        end,
                    }
                end
                items[#items + 1] = {
                    text = _("+ Add alias"),
                    callback = function()
                        self:showAddAliasDialog(current)
                    end,
                }
                return items
            end, on_close, true)
        end

        function CharacterTracker:showAliasActionsDialog(character, alias_index, on_done)
            if not self:getCharacterIndex(character) then return end
            local selected = self:itemSelection(character, "aliases", alias_index)
            local alias = character.aliases[alias_index]
            if not alias then return end

            return showButtonDialog(alias, function(close)
                return {
                    {
                        {
                            text = _("Edit"),
                            callback = function()
                                close()
                                if not selected() then return end
                                self:showEditAliasDialog(character, alias_index, on_done)
                            end,
                        },
                        {
                            text = _("Delete"),
                            callback = function()
                                close()
                                if not selected() then return end
                                self:confirmDeleteAlias(character, alias_index, on_done)
                            end,
                        },
                    },
                    {
                        {
                            text = _("Cancel"),
                            id = "close",
                            callback = close,
                        },
                    },
                }
            end)
        end

        --- Check if an alias is already used by another character
        function CharacterTracker:isAliasOrNameTaken(text, exclude_character)
            local entity_type = exclude_character and getEntityType(exclude_character)
            for _, taken_by in ipairs(self:getCharactersByName(text, entity_type)) do
                if taken_by ~= exclude_character then return taken_by.name end
            end
            return nil
        end

        --- Validate an alias edit against the primary name, other objects and the same
        --- object. Editing an alias without changing its normalized spelling keeps the
        --- legacy behaviour of accepting case/spacing-only changes.
        function CharacterTracker:validateAlias(character, alias, alias_index, old_alias)
            local alias_key = normalizeName(alias)
            if alias_key == cachedNameKey(character) then
                return _("Alias cannot be the object's name.")
            end
            if old_alias and alias_key == normalizeName(old_alias) then return nil end
            local taken_by = self:isAliasOrNameTaken(alias, character)
            if taken_by then
                return T(_("'%1' is already used by '%2'."), alias, taken_by)
            end
            for index, existing in ipairs(character.aliases or {}) do
                if index ~= alias_index and normalizeName(existing) == alias_key then
                    return T(_("Alias '%1' already exists."), alias)
                end
            end
        end

        --- Validate a primary-name edit against other objects and this object's aliases.
        function CharacterTracker:validatePrimaryName(character, name)
            local taken_by = self:isAliasOrNameTaken(name, character)
            if taken_by then
                return T(_("'%1' is already used by '%2'."), name, taken_by)
            end
            local name_key = normalizeName(name)
            for _, alias in ipairs(character.aliases or {}) do
                if normalizeName(alias) == name_key then
                    return T(_("'%1' is already used by '%2'."), name, character.name)
                end
            end
        end

        function CharacterTracker:showAddAliasDialog(character, on_done)
            if not self:getCharacterIndex(character) then return end
            showInputDialog{
                title = T(_("Add alias for '%1'"), character.name),
                input_hint = _("Alias (nickname, title, etc.)"),
                action_label = _("Add"),
                on_submit = function(alias)
                    if not self:canEditObject(character) then return end
                    local err = self:validateAlias(character, alias)
                    if err then notify(err); return end
                    character.aliases = character.aliases or {}
                    self:applyIdentityChange(character, function(candidate)
                        candidate.aliases[#candidate.aliases + 1] = alias
                    end, {
                        dirty = "names",
                        message = T(_("Alias '%1' added."), alias),
                        timeout = 1,
                        on_done = on_done,
                    })
                end,
            }
        end

        function CharacterTracker:showEditAliasDialog(character, alias_index, on_done)
            if not self:getCharacterIndex(character) then return end
            local selected = self:itemSelection(character, "aliases", alias_index)
            local old_alias = character.aliases[alias_index]
            showInputDialog{
                title = _("Edit alias"),
                input = old_alias,
                on_submit = function(alias)
                    if not self:canEditObject(character) or not selected() then return end
                    local err = self:validateAlias(character, alias, alias_index, old_alias)
                    if err then notify(err); return end
                    self:applyIdentityChange(character, function(candidate)
                        candidate.aliases[alias_index] = alias
                    end, {
                        dirty = "names",
                        message = T(_("Alias updated to '%1'."), alias),
                        timeout = 1,
                        on_done = on_done,
                    })
                end,
            }
        end

        function CharacterTracker:confirmDeleteAlias(character, alias_index, on_done)
            if not self:getCharacterIndex(character) then return end
            local selected = self:itemSelection(character, "aliases", alias_index)
            local alias = character.aliases[alias_index]
            if not alias then return end
            confirm{
                text = T(_("Delete alias '%1'?"), alias),
                ok_text = _("Delete"),
                ok_callback = function()
                    if not self:canEditObject(character) or not selected() then return end
                    self:applyIdentityChange(character, function(candidate)
                        table.remove(candidate.aliases, alias_index)
                    end, {
                        dirty = "names",
                        message = T(_("Alias '%1' deleted."), alias),
                        timeout = 1,
                        on_done = on_done,
                    })
                end,
            }
        end

        function CharacterTracker:showPrimaryNameDialog(character, on_done)
            if not self:getCharacterIndex(character) then return end
            local object_id = character.id
            local current = self:currentObject(object_id)
            if not current then return end
            return showButtonDialog(T(_("Primary name of '%1'"), current.name), function(close)
                local buttons = {}
                local function addChoice(label, alias_index, selected)
                    buttons[#buttons + 1] = {
                        {
                            text = label,
                            callback = function()
                                close()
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
                        callback = close,
                    },
                }
                return buttons
            end)
        end

        function CharacterTracker:setPrimaryName(character, alias_index, on_done)
            if not self:getCharacterIndex(character) then return end
            local selected = self:itemSelection(character, "aliases", alias_index)
            local alias = character.aliases and character.aliases[alias_index]
            if not alias or normalizeName(alias) == cachedNameKey(character) then return end
            if not selected() then return end
            local old_name = character.name
            return self:applyIdentityChange(character, function(candidate)
                candidate.name, candidate.aliases[alias_index] = alias, candidate.name
            end, {
                dirty = "all",
                message = T(_("Primary name: '%1' → '%2'."), old_name, alias),
                timeout = 2,
                on_done = on_done,
            })
        end
    end,
}
