return {
    install = function(CharacterTracker, deps)
        local _ = deps.gettext
        local T = deps.template
        local Storage = deps.Storage
        local notify = deps.notify
        local confirm = deps.confirm
        local showInputDialog = deps.showInputDialog
        local showButtonDialog = deps.showButtonDialog
        local saveSeriesSource = deps.saveSeriesSource
        local transitionFailed = deps.transitionFailed
        local stageBookData = deps.stageBookData
        local writeBookData = deps.writeBookData
        local commitSeriesTransition = deps.commitSeriesTransition

        --- Build the shared series picker rows. The caller owns closing its menu.
        function CharacterTracker:buildSeriesItems(series, on_pick)
            local items = {}
            for _i, s in ipairs(series) do
                items[#items + 1] = {
                    text = T(_("%1 (%2 objects)"), s.name, s.count),
                    callback = function()
                        on_pick(s)
                    end,
                }
            end
            return items
        end

        function CharacterTracker:showLinkSeriesDialog()
            local available = self:getAvailableSeries()

            -- If there are existing series, show picker first
            if #available > 0 then
                local handle
                local function buildItems()
                    local items = self:buildSeriesItems(available, function(s)
                        handle.close()
                        self:linkToSeries(s.name, s.path)
                    end)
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
                local items = self:buildSeriesItems(self:getAvailableSeries(), function(s)
                    self:confirmDeleteSeries(s, handle.refresh)
                end)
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
            showInputDialog{
                title = _("New series"),
                input_hint = _("Series name (e.g. A Song of Ice and Fire)"),
                action_label = _("Create & link"),
                empty_message = _("Series name cannot be empty."),
                on_submit = function(series)
                    self:linkToSeries(series)
                end,
            }
        end

        function CharacterTracker:confirmDeleteSeries(s, on_done)
            confirm{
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
                    notify(T(_("Deleted series '%1'."), s.name), 2)
                    if on_done then on_done() end
                    return true
                end,
            }
        end

        function CharacterTracker:showSeriesOptions()
            local series = self:getSeriesName()
            self._series_dialog = showButtonDialog(
                T(_("Series: %1\n%2 shared objects"), series, #self.characters),
                function(close)
                    return {
                        {
                            {
                                text = _("Switch series"),
                                callback = function()
                                    close()
                                    self:showLinkSeriesDialog()
                                end,
                            },
                        },
                        {
                            {
                                text = _("Unlink from series"),
                                callback = function()
                                    close()
                                    self:unlinkFromSeries()
                                end,
                            },
                        },
                        {
                            {
                                text = _("Close"),
                                id = "close",
                                callback = close,
                            },
                        },
                    }
                end,
                function() self._series_dialog = nil end
            )
        end
    end,
}
