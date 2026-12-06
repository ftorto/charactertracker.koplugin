return {
    install = function(CharacterTracker, deps)
        local _ = deps.gettext
        local T = deps.template
        local getEntityType = deps.getEntityType
        local getEntityLabel = deps.getEntityLabel
        local notify = deps.notify
        local confirm = deps.confirm

        function CharacterTracker:showMergePicker(object, on_done)
            if not self:canEditObject(object) then return end
            local object_id = object.id
            return self:showObjectList{
                title = function()
                    local current = self:currentObject(object_id)
                    return T(_("Merge into '%1'"), current and current.name or "")
                end,
                current = function() return self:currentObject(object_id) end,
                filter = function(candidate, survivor)
                    return survivor and candidate ~= survivor
                        and getEntityType(candidate) == getEntityType(survivor)
                end,
                mandatory = function(candidate) return getEntityLabel(candidate) end,
                validate = function(absorbed, survivor)
                    return survivor and self:canEditObject(survivor)
                        and self:getCharacterIndex(absorbed)
                        and getEntityType(survivor) == getEntityType(absorbed)
                end,
                object_bound = true,
                select_nonempty = true,
                close_on_select = true,
                on_select = function(absorbed, survivor)
                    confirm{
                        text = T(_("Merge '%1' into '%2'?\n\n'%2' keeps its name, ID and nature. '%1' will be removed; its names, notes and links will be retained."), absorbed.name, survivor.name),
                        ok_text = _("Merge"),
                        ok_callback = function()
                            local previous_graph = self.characters
                            local ok, err = self:mergeObjects(survivor, absorbed, on_done)
                            if not ok and err and not self._load_error and self.characters == previous_graph then
                                notify(tostring(err))
                            end
                        end,
                    }
                end,
            }
        end

        function CharacterTracker:showObjectCandidates(candidates)
            if #candidates == 1 then return self:showCharacterDetail(candidates[1]) end
            local ids = {}
            for _, object in ipairs(candidates) do ids[object.id] = true end
            return self:showObjectPicker{
                title = _("Choose object"),
                filter = function(object) return ids[object.id] end,
                mandatory = function(object) return getEntityLabel(object) end,
                on_pick = function(object) self:showCharacterDetail(object) end,
            }
        end
    end,
}
