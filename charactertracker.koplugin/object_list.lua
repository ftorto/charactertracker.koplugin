return {
    install = function(CharacterTracker, deps)
        local _ = deps.gettext
        local T = deps.template
        local UIManager = deps.UIManager
        local InfoMessage = deps.InfoMessage
        local normalizeName = deps.normalizeName
        local getRoleLabel = deps.getRoleLabel

        local function objectListSummary(self, object)
            local badges = {}
            local rating = object.rating or 0
            if self:isDisplayOptionVisible("rating") and rating > 0 then
                badges[#badges + 1] = ("★"):rep(rating)
            end
            local role = object.role or ""
            if self:isDisplayOptionVisible("role") and role ~= "" then
                badges[#badges + 1] = getRoleLabel(role)
            end
            if object.aliases and #object.aliases > 0 then
                badges[#badges + 1] = T(_("%1 aliases"), #object.aliases)
            end
            if self:isDisplayOptionVisible("relationships") then
                local rel_count = (object.relationships and #object.relationships or 0)
                    + #self:getIncomingRelationships(object)
                if rel_count > 0 then
                    badges[#badges + 1] = T(_("%1 relations"), rel_count)
                end
            end
            if self:isDisplayOptionVisible("notes") and object.notes and #object.notes > 0 then
                badges[#badges + 1] = T(_("%1 notes"), #object.notes)
            end
            if #badges > 0 then return table.concat(badges, " · ") end
        end

        function CharacterTracker:onShowCharacterList()
            self:showCharacterList()
        end

        function CharacterTracker:showCharacterList()
            return self:showObjectList{
                title = _("Objects"),
                mandatory = function(object) return objectListSummary(self, object) end,
                on_select = function(object) self:showCharacterDetail(object) end,
                cache = true,
                show_type_in_title = true,
            }
        end

        function CharacterTracker:showObjectList(opts)
            local handle
            local function build_items()
                local current = opts.current and opts.current() or nil
                if opts.current and not current then
                    if handle then handle.close() end
                    return {}
                end
                return self:buildObjectListItems{
                    current = current,
                    get_current = opts.current,
                    filter = opts.filter,
                    mandatory = opts.mandatory,
                    text = opts.text,
                    include_aliases = opts.include_aliases,
                    validate = opts.validate,
                    on_select = opts.on_select,
                    close_on_select = opts.close_on_select,
                    close = function() if handle then handle.close() end end,
                    cache = opts.cache,
                }
            end
            handle = self:showTypedObjectMenu(
                opts.title, build_items, opts.object_bound, opts.select_nonempty, opts.show_type_in_title)
            return handle
        end

        function CharacterTracker:buildObjectListItems(opts)
            opts = opts or {}
            if opts.cache and not self._list_dirty and self.character_list_cache then
                return self.character_list_cache
            end

            self:sortCharacters()
            self:ensureIndexes()
            local current = opts.current
            local entries = {}
            for _i, object in ipairs(self.characters) do
                if not opts.filter or opts.filter(object, current) then
                    local mandatory = opts.mandatory and opts.mandatory(object, current) or nil
                    local function addEntry(name, primary)
                        entries[#entries + 1] = {
                            name = name,
                            key = normalizeName(name),
                            character = object,
                            mandatory = mandatory,
                            primary = primary,
                        }
                    end
                    addEntry(object.name, true)
                    for _, alias in ipairs(opts.include_aliases == false and {} or object.aliases or {}) do
                        addEntry(alias, false)
                    end
                end
            end
            table.sort(entries, function(a, b)
                if a.key == b.key then return a.name < b.name end
                return a.key < b.key
            end)

            local item_table = {}
            for _, entry in ipairs(entries) do
                local object = entry.character
                local text = opts.text and opts.text(object, current, entry.primary, entry.name)
                item_table[#item_table + 1] = {
                    text = text or (entry.primary and (entry.name .. " ★") or entry.name),
                    mandatory = entry.mandatory,
                    character = object,
                    callback = function()
                        if not self:getCharacterIndex(object) then return end
                        local selected_current = current
                        if opts.get_current then
                            selected_current = opts.get_current()
                            if not selected_current then return end
                        end
                        if opts.validate and not opts.validate(object, selected_current) then return end
                        if opts.close_on_select and opts.close then opts.close() end
                        if opts.on_select then opts.on_select(object, selected_current) end
                    end,
                }
            end

            if opts.cache then
                self.character_list_cache = item_table
                self._list_dirty = false
            end
            return item_table
        end

        function CharacterTracker:buildCharacterListItems()
            return self:buildObjectListItems{
                cache = true,
                mandatory = function(object) return objectListSummary(self, object) end,
                on_select = function(object) self:showCharacterDetail(object) end,
            }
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
    end,
}
