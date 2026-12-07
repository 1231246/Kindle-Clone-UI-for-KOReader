local Defaults = require("kcui/defaults")
local InputDialog = require("ui/widget/inputdialog")
local Panel = require("kcui/panel")
local UIManager = require("ui/uimanager")
local filemanagerutil = require("apps/filemanager/filemanagerutil")
local util = require("util")
local _ = require("gettext")
local T = require("ffi/util").template
local Common = require("kcui/common")
local Names = Common.Names

local Quick = Panel.Quick
local MENU_ID = "kindle_clone_ui"
local BOTTOM_MENU_ID = "kcui_bottom_menu"
local MENU_ORDERS = { "ui/elements/filemanager_menu_order", "ui/elements/reader_menu_order" }

local BUTTON_NAMES = {
    collections = _("Collections"),
    bookmarks = _("Bookmarks"),
    dark_mode = _("Dark Mode"),
    wifi = _("Wi-Fi"),
    bluetooth = _("Bluetooth"),
    localsend = _("LocalSend"),
    calibre = _("Calibre wireless connection"),
    orientation = _("Rotation Lock"),
    page_turn = _("Invert page-turn buttons"),
    statistics = _("Reading statistics"),
    calendar = _("Calendar"),
    dictionary = _("Dictionary lookup"),
    wikipedia = _("Wikipedia lookup"),
    zlibrary = _("Z-Library"),
    appstore = _("App Store"),
    sleep = _("Sleep"),
    exit = _("Exit KOReader"),
}

local Settings = {}

local function indexOf(list, value)
    for index, item in ipairs(list) do
        if item == value then return index end
    end
end

local function collectionNames()
    local ReadCollection = require("readcollection")
    local names = {}
    for name in pairs(ReadCollection.coll) do
        table.insert(names, name)
    end
    table.sort(names, function(a, b)
        return (ReadCollection.coll_settings[a].order or 0) < (ReadCollection.coll_settings[b].order or 0)
    end)
    return names
end

local function full(ui)
    return #Quick.shown(ui) >= Quick.MAX
end

local function fullText(ui, text)
    return full(ui) and T(_("%1 (too many selected)"), text) or text
end

local function toggleItem(ui, id, text, explain)
    local function checked()
        return indexOf(Quick.chosen(ui), id) ~= nil
    end
    return {
        text_func = function()
            return explain and not checked() and fullText(ui, text) or text
        end,
        keep_menu_open = true,
        checked_func = checked,
        enabled_func = function()
            if checked() then return #Quick.shown(ui) > 1 end
            return not full(ui)
        end,
        callback = function(touchmenu)
            local list = Quick.chosen(ui)
            local at = indexOf(list, id)
            if at then
                table.remove(list, at)
            else
                table.insert(list, id)
            end
            Quick.save(list)
            touchmenu:updateItems()
        end,
    }
end

local function folderItems(ui)
    local items = {}
    for _i, id in ipairs(Quick.chosen(ui)) do
        if id:sub(1, #Quick.FOLDER) == Quick.FOLDER then
            local path = id:sub(#Quick.FOLDER + 1)
            table.insert(items, toggleItem(ui, id, Quick.folderName(path), true))
        end
    end
    if items[1] then
        items[#items].separator = true
    end
    table.insert(items, {
        text_func = function() return fullText(ui, _("Add folder…")) end,
        keep_menu_open = true,
        enabled_func = function() return not full(ui) end,
        callback = function(touchmenu)
            local home = G_reader_settings:readSetting("home_dir")
            filemanagerutil.showChooseDialog(_("Folder shortcut"), function(path)
                local list = Quick.chosen(ui)
                local id = Quick.FOLDER .. path
                if not indexOf(list, id) then
                    table.insert(list, id)
                    Quick.save(list)
                end
                touchmenu.item_table = folderItems(ui)
                touchmenu:updateItems()
            end, home, home)
        end,
    })
    return items
end

local function collectionItems(ui)
    local items = {}
    for _i, name in ipairs(collectionNames()) do
        table.insert(items, toggleItem(ui, Quick.COLLECTION .. name, ui.collections:getCollectionTitle(name), true))
    end
    return items
end

local function countIn(ui, prefix)
    local count = 0
    for _i, id in ipairs(Quick.chosen(ui)) do
        if id:sub(1, #prefix) == prefix then count = count + 1 end
    end
    return count
end

local function shortcutMenu(ui, title, prefix, items)
    return {
        text_func = function()
            local count = countIn(ui, prefix)
            return count > 0 and T(_("%1 (%2)"), title, count) or title
        end,
        sub_item_table_func = function() return items(ui) end,
    }
end

local function quickItems(ui)
    local items = {}
    local chosen = {}
    for _i, id in ipairs(Quick.chosen(ui)) do
        chosen[id] = true
    end
    local last = {}
    for _i, id in ipairs(Quick.LAST) do
        last[id] = true
    end
    local order = Quick.menuOrder(ui)
    local function add(keep)
        for _i, entry in ipairs(order) do
            if keep(entry.id) then
                table.insert(items, toggleItem(ui, entry.id, BUTTON_NAMES[entry.id]))
            end
        end
    end
    add(function(id) return chosen[id] and not last[id] end)
    add(function(id) return not chosen[id] and not last[id] end)
    for _i, id in ipairs(Quick.LAST) do
        add(function(entry_id) return entry_id == id end)
    end
    items[#items].separator = true
    table.insert(items, shortcutMenu(ui, _("Folder shortcuts"), Quick.FOLDER, folderItems))
    if ui.collections then
        table.insert(items, shortcutMenu(ui, _("Collection shortcuts"), Quick.COLLECTION, collectionItems))
    end
    items[#items].separator = true
    table.insert(items, {
        text = _("Restore default buttons"),
        keep_menu_open = true,
        callback = function(touchmenu)
            Quick.save(nil)
            touchmenu:updateItems()
        end,
    })
    return items
end

local function renameItem(ui)
    return {
        text_func = function()
            local name = Names.get()
            return T(_("Rename KOReader - %1"), name == "" and _("hidden") or "\"" .. name .. "\"")
        end,
        keep_menu_open = true,
        callback = function(touchmenu)
            local dialog
            local function save(value)
                G_reader_settings:saveSetting(Names.KEY, util.trim(value))
                UIManager:close(dialog)
                touchmenu:updateItems()
                if ui.file_chooser then
                    ui.file_chooser:updateItems(nil, true)
                end
            end
            dialog = InputDialog:new{
                title = _("Rename KOReader"),
                description = _("Shown above the date in the quick panel, and in the search bar as \"Search …\"."),
                input = Names.get(),
                buttons = {
                    {
                        { text = _("Hide name completely"), callback = function() save("") end },
                    },
                    {
                        { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
                        { text = _("Save"), is_enter_default = true, callback = function() save(dialog:getInputText()) end },
                    },
                },
            }
            UIManager:show(dialog)
            dialog:onShowKeyboard()
        end,
    }
end

local function menu(ui)
    return {
        text = _("Kindle Clone UI"),
        sorting_hint = "tools",
        sub_item_table_func = function()
            return {
                {
                    text = _("Quick panel buttons"),
                    sub_item_table_func = function() return quickItems(ui) end,
                },
                renameItem(ui),
                {
                    text = _("Bottom of page"),
                    sub_item_table_func = function() return Panel.progressMenu(ui) end,
                    separator = true,
                },
                {
                    text = _("Reset to Kindle-like defaults"),
                    callback = function() Defaults.confirmReset(ui) end,
                },
            }
        end,
    }
end

function Settings.install()
    for _i, name in ipairs(MENU_ORDERS) do
        local tools = require(name).tools
        if tools and tools[1] ~= MENU_ID then
            table.insert(tools, 1, MENU_ID)
        end
    end
    local typeset = require("ui/elements/reader_menu_order").typeset
    if typeset and typeset[1] ~= BOTTOM_MENU_ID then
        table.insert(typeset, 1, BOTTOM_MENU_ID)
        table.insert(typeset, 2, "----------------------------")
    end
end

function Settings.addTo(menu_items, ui)
    menu_items[MENU_ID] = menu(ui)
    if ui.document then
        menu_items[BOTTOM_MENU_ID] = {
            text = _("Bottom styles menu"),
            callback = function() require("kcui/themes").showBottomMenu(ui) end,
        }
    end
end

return Settings
