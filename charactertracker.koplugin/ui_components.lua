return {
    install = function(CharacterTracker, deps)
        local _ = deps.gettext
        local T = deps.template
        local UIManager = deps.UIManager
        local Screen = deps.Screen
        local CenterContainer = deps.CenterContainer
        local Menu = deps.Menu
        local ENTITY_CATALOG = deps.ENTITY_CATALOG
        local getEntityType = deps.getEntityType

        function CharacterTracker:showObjectMenu(character, title, build_items, on_close, require_edit)
            if require_edit and not self:canEditObject(character) then return end
            if not self:getCharacterIndex(character) then return end
            local object_id = character.id
            local handle
            handle = self:showMenu(function()
                local current = self:currentObject(object_id)
                return T(title, current and current.name or "")
            end, function()
                local current = self:currentObject(object_id)
                if not current then if handle then handle.close() end; return {} end
                return build_items(current, handle)
            end, on_close, true)
            return handle
        end

        --- Build a scrollable menu over the current page. Used for every list that can
        --- grow with the number of characters, notes, aliases or series: a
        --- ButtonDialog would instantiate one widget per row up front.
        --- Returns a handle with refresh() and close().
        -- Object-bound menus may reacquire stable IDs after a same-graph import/fusion,
        -- but must close BEFORE rebuilding against a different dataset's local IDs.
        function CharacterTracker:showMenu(title, build_items, on_close, object_bound, custom_title_bar)
            local menu_container
            local menu
            local closed = false
            local graph_generation = self._graph_generation
            local function getTitle() return type(title) == "function" and title() or title end

            local function close()
                if closed then return end
                UIManager:close(menu_container)
            end

            menu = Menu:new{
                title = getTitle(),
                custom_title_bar = custom_title_bar,
                item_table = build_items(),
                is_borderless = true,
                is_popout = false,
                covers_fullscreen_widget = true,
                width = Screen:getWidth(),
                height = Screen:getHeight(),
                onMenuSelect = function(_self, item)
                    if item.callback then item.callback() end
                end,
                close_callback = close,
            }
            menu_container = CenterContainer:new{
                dimen = Screen:getSize(),
                menu,
            }
            menu.show_parent = menu_container
            local refresh = function()
                if closed then return end
                if object_bound and graph_generation ~= self._graph_generation then close(); return end
                local items = build_items()
                if not closed then menu:switchItemTable(getTitle(), items, 1) end
            end
            self:watchView(menu_container, refresh, function()
                closed = true
                if on_close then on_close() end
            end)
            UIManager:show(menu_container)

            return {
                menu = menu,
                refresh = refresh,
                close = close,
            }
        end

        -- Share the native tabbed header and filtering between multi-type object lists.
        function CharacterTracker:showTypedObjectMenu(title, build_items, object_bound, select_nonempty, show_type_in_title)
            local ButtonTable = require("ui/widget/buttontable")
            local TitleBar = require("ui/widget/titlebar")
            local VerticalGroup = require("ui/widget/verticalgroup")
            local active_type = "character"
            local handle
            local closed = false
            local tab_specs = {}
            for _, entity_type in ipairs(ENTITY_CATALOG) do
                tab_specs[#tab_specs + 1] = {
                    key = entity_type.key,
                    label = entity_type.plural,
                    empty = entity_type.empty,
                    available = entity_type.available,
                }
            end
            if select_nonempty then
                local items = build_items()
                for _, spec in ipairs(tab_specs) do
                    local found = false
                    for _, item in ipairs(items) do
                        if getEntityType(item.character) == spec.key then found = true; break end
                    end
                    if found then active_type = spec.key; break end
                end
            end
            local row = {}
            local function getTitle()
                local current_title = type(title) == "function" and title() or title
                for _i, spec in ipairs(tab_specs) do
                    if active_type == spec.key then
                        return show_type_in_title and current_title .. " - " .. spec.label or current_title
                    end
                end
            end
            local title_bar = TitleBar:new{
                width = Screen:getWidth(),
                fullscreen = true,
                title = getTitle(),
                close_callback = function() if handle then handle.close() end end,
            }
            for _i, spec in ipairs(tab_specs) do
                local kind = spec.key
                row[#row + 1] = {
                    text = spec.label,
                    enabled_func = function() return active_type ~= kind end,
                    callback = function()
                        if not handle or closed then return end
                        active_type = kind
                        handle.refresh()
                    end,
                }
            end
            local tabs = ButtonTable:new{ width = Screen:getWidth(), buttons = { row } }
            -- Menu's custom header participates in both sizing and keyboard focus.
            -- Keep native title/close controls, followed by a row of text-only tabs.
            local header = VerticalGroup:new{ title_bar, tabs }
            function header:getHeight() return self:getSize().h end
            function header:setTitle(title, no_refresh) title_bar:setTitle(title, no_refresh) end
            function header:generateVerticalLayout()
                local layout = title_bar:generateVerticalLayout()
                for _i, buttons in ipairs(tabs.buttons_layout) do
                    for _j, tab in ipairs(buttons) do layout[#layout + 1] = { tab } end
                end
                return layout
            end
            handle = self:showMenu(getTitle, function()
                local items = {}
                for _i, item in ipairs(build_items()) do
                    if getEntityType(item.character) == active_type then items[#items + 1] = item end
                end
                if #items == 0 then
                    for _i, spec in ipairs(tab_specs) do
                        if active_type == spec.key then
                            items[1] = { text = select_nonempty and spec.available or spec.empty, enabled = false }
                            break
                        end
                    end
                end
                return items
            end, function() closed = true end, object_bound, header)
            handle.tabs = tabs
            return handle
        end

        --- Show a tabbed object picker. `opts.current` reacquires the owning object
        --- after a dataset switch; `opts.filter` and `opts.on_pick` receive it.
        function CharacterTracker:showObjectPicker(opts)
            return self:showObjectList{
                title = opts.title,
                current = opts.current,
                filter = opts.filter,
                mandatory = opts.mandatory,
                text = opts.text,
                include_aliases = opts.include_aliases,
                validate = opts.validate,
                on_select = opts.on_pick,
                object_bound = true,
                select_nonempty = true,
                close_on_select = true,
            }
        end
    end,
}
