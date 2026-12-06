return {
    install = function(CharacterTracker, deps)
        local _ = deps.gettext
        local T = deps.template
        local getNoteText = deps.getNoteText
        local capitalizeFirstLetter = deps.capitalizeFirstLetter
        local notify = deps.notify
        local confirm = deps.confirm
        local showInputDialog = deps.showInputDialog
        local showButtonDialog = deps.showButtonDialog

        function CharacterTracker:showNotesManager(character, on_close)
            return self:showObjectMenu(character, _("Notes - %1"), function(current)
                local items = {}
                local selected = self:itemSelection(current, "notes")
                for index, note in ipairs(current.notes or {}) do
                    items[#items + 1] = {
                        text = getNoteText(note),
                        callback = function()
                            if not selected() then return end
                            self:showNoteActionsDialog(current, index)
                        end,
                    }
                end
                items[#items + 1] = {
                    text = _("+ Add note"),
                    callback = function()
                        self:showAddNoteDialog(current)
                    end,
                }
                return items
            end, on_close)
        end

        function CharacterTracker:showNoteActionsDialog(character, note_index, on_done)
            if not self:getCharacterIndex(character) then return end
            local selected = self:itemSelection(character, "notes", note_index)
            local note = character.notes and character.notes[note_index]
            if not note then return end
            local note_text = getNoteText(note)

            return showButtonDialog(note_text, function(close)
                return {
                    {
                        {
                            text = _("Edit"),
                            callback = function()
                                close()
                                if not selected() then return end
                                self:showEditNoteDialog(character, note_index, on_done)
                            end,
                        },
                        {
                            text = _("Delete"),
                            callback = function()
                                close()
                                if not selected() then return end
                                self:confirmDeleteNote(character, note_index, on_done)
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

        function CharacterTracker:showAddNoteDialog(character, on_done)
            if not self:getCharacterIndex(character) then return end
            showInputDialog{
                title = T(_("Add note to '%1'"), character.name),
                input_hint = _("Write your note here..."),
                on_submit = function(text)
                    if not self:canEditObject(character) then return end
                    text = capitalizeFirstLetter(text)
                    character.notes = character.notes or {}
                    character.notes[#character.notes + 1] = text
                    self:markDirty()
                    notify(_("Note added."), 1)
                    if on_done then on_done() end
                end,
            }
        end

        function CharacterTracker:showEditNoteDialog(character, note_index, on_done)
            if not self:getCharacterIndex(character) then return end
            local selected = self:itemSelection(character, "notes", note_index)
            if not (character.notes and character.notes[note_index]) then return end
            showInputDialog{
                title = _("Edit note"),
                input = getNoteText(character.notes[note_index]),
                on_submit = function(text)
                    if not self:canEditObject(character) or not selected() then return end
                    text = capitalizeFirstLetter(text)
                    if type(character.notes[note_index]) == "table" then
                        character.notes[note_index].text = text
                    else
                        character.notes[note_index] = text
                    end
                    self:markDirty()
                    notify(_("Note updated."), 1)
                    if on_done then on_done() end
                end,
            }
        end

        function CharacterTracker:confirmDeleteNote(character, note_index, on_done)
            if not self:getCharacterIndex(character) then return end
            local selected = self:itemSelection(character, "notes", note_index)
            if not (character.notes and character.notes[note_index]) then return end
            local note_text = getNoteText(character.notes[note_index])

            confirm{
                text = T(_("Delete note?\n\n\"%1\""), note_text),
                ok_text = _("Delete"),
                ok_callback = function()
                    if not self:canEditObject(character) or not selected() then return end
                    table.remove(character.notes, note_index)
                    self:markDirty()
                    notify(_("Note deleted."), 1)
                    if on_done then on_done() end
                end,
            }
        end
    end,
}
