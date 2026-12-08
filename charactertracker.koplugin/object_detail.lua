return {
    install = function(CharacterTracker, deps)
        local _ = deps.gettext
        local UIManager = deps.UIManager
        local InfoMessage = deps.InfoMessage
        local Device = deps.Device
        local TextViewer = deps.TextViewer
        local getEntityLabel = deps.getEntityLabel
        local getEntityType = deps.getEntityType
        local getRoleLabel = deps.getRoleLabel
        local getNoteText = deps.getNoteText
        local starsString = deps.starsString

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

            if self:isDisplayOptionVisible("relationships") then
                local outgoing = character.relationships or {}
                local incoming = self:getIncomingRelationships(character)
                if #outgoing > 0 or #incoming > 0 then
                    parts[#parts + 1] = sep .. "\n"
                    parts[#parts + 1] = "  " .. _("Relationships") .. " (" .. (#outgoing + #incoming) .. ")\n"
                    local rows = self:relationshipRows(character, function(row)
                        local nature = row.nature and (" [" .. row.nature .. "]") or ""
                        return (row.incoming and "  ← " or "  → ") .. row.label
                            .. " ... " .. row.display_name .. nature .. "\n"
                    end)
                    for _i, row in ipairs(rows) do
                        parts[#parts + 1] = row.text
                    end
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
    end,
}
