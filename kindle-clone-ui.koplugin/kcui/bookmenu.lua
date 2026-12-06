local BookList = require("ui/widget/booklist")
local FileManagerCollection = require("apps/filemanager/filemanagercollection")
local filemanagerutil = require("apps/filemanager/filemanagerutil")
local _ = require("gettext")

local BookMenu = {
    METRICS = { pad_x = 22, sep_h = 10.5, row_h = 34, check = 23, lead = 26, trail_gap = 28 },
    STATUS_FONT = 20,
}

local STATUSES = { "reading", "abandoned", "complete" }

local ITEMS = {
    collections = { icon = "series.svg", lead_size = 20, text = _("Edit collections for this book"), chevron = true },
    info = { icon = "info-outlined.svg" },
    description = { icon = "reflowable-text.svg" },
    cover = { icon = "image.svg" },
    open_with = { icon = "external-link.svg" },
    export = { icon = "share.svg" },
    bookmarks = { icon = "reader/bookmarks.svg" },
    reset = { icon = "sync.svg", text = _("Reset book") },
}

local GROUP = { "info", "description", "cover", "open_with", "export", "bookmarks" }

function BookMenu.item(role, button)
    local style = ITEMS[role]
    button.text = style.text or button.text
    button.lead_icon = style.icon
    button.lead_size = style.lead_size
    button.chevron = style.chevron
    return button
end

function BookMenu.statusRows(row, on_current, font_size)
    local rows = { { { text = _("Reading status"), heading = true, row_h = 26 } } }
    for i, button in ipairs(row) do
        local current = button.enabled == false
        table.insert(rows, { {
            text = BookList.getBookStatusString(STATUSES[i], false, true),
            mark = "radio",
            font_size = font_size,
            checked_func = function() return current end,
            callback = current and on_current or button.callback,
        } })
    end
    return rows
end

local function roleOf(button)
    return button.kcui_role or button.text == _("Open with…") and "open_with" or nil
end

function BookMenu.arrange(rows)
    local status, before, after, roles = nil, {}, {}, {}
    for _i, row in ipairs(rows) do
        if row[1] and row[1].kcui_status then
            status = row
        else
            for _j, button in ipairs(row) do
                local role = roleOf(button)
                if role then
                    roles[role] = button
                else
                    table.insert(status and after or before, button)
                end
            end
        end
    end
    if not status then
        return rows
    end
    local arranged = {}
    local function section(buttons)
        if #buttons == 0 then return end
        if arranged[1] then
            table.insert(arranged, {})
        end
        for _i, button in ipairs(buttons) do
            table.insert(arranged, { button })
        end
    end
    section(before)
    section(roles.collections and { BookMenu.item("collections", roles.collections) } or {})
    local group = {}
    for _i, role in ipairs(GROUP) do
        if roles[role] then
            table.insert(group, BookMenu.item(role, roles[role]))
        end
    end
    if roles.reset then
        table.insert(group, BookMenu.item("reset", roles.reset))
    end
    section(group)
    section(after)
    table.insert(arranged, {})
    local status_rows = BookMenu.statusRows(status, function() end)
    table.move(status_rows, 1, #status_rows, #arranged + 1, arranged)
    return arranged, BookMenu.METRICS
end

local function tag(owner, name, role)
    local generate = owner[name]
    owner[name] = function(...)
        local button = generate(...)
        button.kcui_role = role
        return button
    end
end

function BookMenu.install()
    if BookMenu.installed then return end
    BookMenu.installed = true
    tag(filemanagerutil, "genResetSettingsButton", "reset")
    tag(filemanagerutil, "genBookInformationButton", "info")
    tag(filemanagerutil, "genBookCoverButton", "cover")
    tag(filemanagerutil, "genBookDescriptionButton", "description")
    tag(FileManagerCollection, "genAddToCollectionButton", "collections")
    tag(FileManagerCollection, "genExportHighlightsButton", "export")
    tag(FileManagerCollection, "genBookmarkBrowserButton", "bookmarks")
    local statusRow = filemanagerutil.genStatusButtonsRow
    filemanagerutil.genStatusButtonsRow = function(...)
        local row = statusRow(...)
        for i, button in ipairs(row) do
            button.kcui_status = STATUSES[i]
        end
        return row
    end
end

return BookMenu
