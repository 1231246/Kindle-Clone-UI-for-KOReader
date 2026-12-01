local Blitbuffer = require("ffi/blitbuffer")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local ReaderHighlight = require("apps/reader/modules/readerhighlight")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local Widget = require("ui/widget/widget")
local _ = require("gettext")
local T = require("ffi/util").template
local Common = require("kcui/common")
local GoTo = require("kcui/goto")
local Library = require("kcui/library")
local Panel = require("kcui/panel")
local Toolbar = require("kcui/toolbar")
local Screen = require("device").screen
local Gray = Common.Gray
local U = Common.U

local Notes = GoTo.Notes
local BLACK = Blitbuffer.COLOR_BLACK

local Marks = {}

local function browser()
    return require("ui/widget/bookmarkbrowser")
end

local function annotation(item)
    return {
        text = item.text_orig,
        note = item.note,
        chapter = item.chapter,
        pageref = item.mandatory,
        datetime = item.datetime,
        color = item.color,
        drawer = item.drawer,
    }
end

local function style()
    local note_face = U.face("cfont", 14)
    return {
        pad = U(21.27),
        pad_v = U(12),
        line = U.ceil(1),
        note_face = note_face,
        line_h = Notes.lineHeight(note_face),
        title_face = U.face("cfont", 17),
        count_face = U.face("cfont", 14),
        ribbon_w = U(13),
        ribbon_h = U(19),
        ribbon_gap = U(14),
    }
end

local function textRow(s, text, right, bold, width)
    local count = TextWidget:new{ text = right or "", face = s.count_face, fgcolor = Gray.secondary }
    local title = TextWidget:new{
        text = text,
        face = s.title_face,
        bold = bold,
        max_width = width - count:getSize().w - U(12),
    }
    local text_h = math.max(title:getSize().h, count:getSize().h)
    return { kind = "book", title = title, count = count, text_h = text_h, height = 2 * s.pad_v + text_h + s.line }
end

local function buildBlock(owner, item, width, quote_lines, note_lines)
    local s = owner._kcui_style
    if owner._kcui_list then
        return textRow(s, item.text, item.mandatory, item.bold, width)
    end
    if item.file then
        return textRow(s, item.text, item.mandatory, true, width)
    end
    if item.drawer then
        local block = Notes.block(owner._kcui_ui.highlight, annotation(item), width, s.note_face, s.line_h, s.line, quote_lines, note_lines)
        block.kind = "note"
        return block
    end
    local header, date = GoTo.headerWidgets(annotation(item), width - s.ribbon_w - s.ribbon_gap)
    local text_h = header:getSize().h + (date and date:getSize().h + U(2) or 0)
    return { kind = "bookmark", header = header, date = date, text_h = text_h, height = 2 * s.pad_v + text_h + s.line }
end

local function freeBlock(block)
    if block.kind == "note" then
        Notes.free(block)
        return
    end
    for _i, key in ipairs({ "title", "count", "header", "date" }) do
        if block[key] then
            block[key]:free()
        end
    end
end

local function paintBlock(bb, owner, block, x, y, w)
    local s = owner._kcui_style
    local left = x + s.pad
    if block.kind == "book" then
        local top = y + s.pad_v
        block.title:paintTo(bb, left, top + math.floor((block.text_h - block.title:getSize().h) / 2))
        local count = block.count:getSize()
        block.count:paintTo(bb, x + w - s.pad - count.w, top + math.floor((block.text_h - count.h) / 2))
    elseif block.kind == "note" then
        local ui = owner._kcui_ui
        Notes.paint(bb, block, left, y, ui.view, ui.highlight)
    else
        local top = y + s.pad_v
        GoTo.paintRibbon(bb, left, top + math.floor((block.text_h - s.ribbon_h) / 2), s.ribbon_w, s.ribbon_h)
        local text_x = left + s.ribbon_w + s.ribbon_gap
        block.header:paintTo(bb, text_x, top)
        if block.date then
            block.date:paintTo(bb, text_x, top + block.header:getSize().h + U(2))
        end
    end
    bb:paintRect(x, y + block.height - s.line, w, s.line, BLACK)
end

local Row = InputContainer:extend{
    menu = nil,
    entry = nil,
    block = nil,
}

function Row:init()
    self.ges_events = {
        TapSelect = { GestureRange:new{ ges = "tap", range = function() return self.dimen end } },
        HoldSelect = { GestureRange:new{ ges = "hold", range = function() return self.dimen end } },
    }
end

function Row:getSize()
    return Geom:new{ w = self.dimen.w, h = self.dimen.h }
end

function Row:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    paintBlock(bb, self.menu, self.block, x, y, self.dimen.w)
end

function Row:onTapSelect()
    self.menu:onMenuSelect(self.entry)
    return true
end

function Row:onHoldSelect()
    if self.menu.onMenuHold then
        self.menu:onMenuHold(self.entry)
    end
    return true
end

local function paginate(menu, width, available)
    local heights = {}
    for index, item in ipairs(menu.item_table) do
        local block = buildBlock(menu, item, width)
        heights[index] = block.height
        freeBlock(block)
    end
    local pages, start, used = {}, 1, 0
    for index, height in ipairs(heights) do
        if index > start and used + height > available then
            local cut = index
            if not menu._kcui_list and menu.item_table[index - 1].file and index - 1 > start then
                cut = index - 1
            end
            table.insert(pages, start)
            start, used = cut, 0
            for k = cut, index - 1 do
                used = used + heights[k]
            end
        end
        used = used + height
    end
    if #heights > 0 then
        table.insert(pages, start)
    end
    menu._kcui_pages = pages
end

local function getPageNumber(menu, item_number)
    local pages = menu._kcui_pages or {}
    local page = 1
    for index, first in ipairs(pages) do
        if first <= (item_number or 1) then
            page = index
        end
    end
    return page
end

local function recalculateDimen(menu)
    local available = menu.inner_dimen.h - Library.pagerHeight()
    local width = menu.inner_dimen.w
    if menu._kcui_layout_for ~= menu.item_table or menu._kcui_layout_w ~= width or menu._kcui_layout_h ~= available then
        paginate(menu, width - 2 * menu._kcui_style.pad, available)
        menu._kcui_layout_for, menu._kcui_layout_w, menu._kcui_layout_h = menu.item_table, width, available
    end
    menu.available_height = available
    menu.item_dimen = Geom:new{ x = 0, y = 0, w = width, h = available }
    menu.page_num = math.max(1, #menu._kcui_pages)
    if menu.page > menu.page_num then
        menu.page = menu.page_num
    end
end

local function releaseBlocks(menu)
    for _i, block in ipairs(menu._kcui_blocks or {}) do
        freeBlock(block)
    end
    menu._kcui_blocks = {}
end

local function updateItems(menu, select_number)
    local old_dimen = menu.dimen and menu.dimen:copy()
    menu.layout = {}
    releaseBlocks(menu)
    menu.item_group:clear()
    menu.page_info:resetLayout()
    menu.return_button:resetLayout()
    menu.content_group:resetLayout()
    menu:_recalculateDimen()
    local w = menu.inner_dimen.w
    local width = w - 2 * menu._kcui_style.pad
    local first = menu._kcui_pages[menu.page] or 1
    local last = (menu._kcui_pages[menu.page + 1] or #menu.item_table + 1) - 1
    for index = first, last do
        local item = menu.item_table[index]
        item.idx = index
        local block = buildBlock(menu, item, width)
        table.insert(menu._kcui_blocks, block)
        local row = Row:new{ menu = menu, entry = item, block = block, dimen = Geom:new{ x = 0, y = 0, w = w, h = block.height } }
        table.insert(menu.item_group, row)
        table.insert(menu.layout, { row })
    end
    menu:updatePageInfo(select_number)
    if menu.page_return_arrow then
        menu.page_return_arrow:hide()
    end
    Library.updatePager(menu)
    if menu._kcui_refresh_header then
        menu._kcui_refresh_header()
    end
    UIManager:setDirty(menu.show_parent, function()
        return "ui", old_dimen and old_dimen:combine(menu.dimen) or menu.dimen
    end)
end

local DetailBody = Widget:extend{
    owner = nil,
    width = nil,
    height = nil,
}

function DetailBody:getSize()
    return Geom:new{ w = self.width, h = self.height }
end

function DetailBody:paintTo(bb, x, y)
    local owner = self.owner
    local s = owner._kcui_style
    local top = y + s.pad_v
    owner.book_title:paintTo(bb, x + s.pad, top)
    top = top + owner.book_title:getSize().h
    if owner.book_author then
        owner.book_author:paintTo(bb, x + s.pad, top + U(2))
        top = top + U(2) + owner.book_author:getSize().h
    end
    top = top + s.pad_v
    bb:paintRect(x, top, self.width, s.line, BLACK)
    paintBlock(bb, owner, owner.block, x, top + s.line, self.width)
end

local Details = InputContainer:extend{
    browser = nil,
    item = nil,
    covers_fullscreen = true,
}

function Details:neighbour(step)
    local items = self.browser.bm_list.item_table
    local index = self.item.idx + step
    if items[index] and items[index].file then
        index = index + step
    end
    local item = items[index]
    return item and not item.file and index or nil
end

function Details:init()
    local w, h = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = w, h = h }
    local browser_ui = self.browser.ui
    local items = self.browser.bm_list.item_table
    local book = items[self.item.book_idx]
    self.book = book
    self._kcui_style = style()
    self._kcui_ui = browser_ui
    local s = self._kcui_style
    local width = w - 2 * s.pad
    local top = Panel.TopBar.new(browser_ui, function() return self end)
    local header = Toolbar.titleHeader(w, T(_("%1 of %2"), self.item.bookmark_idx, book.bookmarks_nb), nil, function() self:close() end)
    self.previous, self.next = self:neighbour(-1), self:neighbour(1)
    local function step(index, icon)
        return {
            compact = true,
            disabled = index == nil,
            icon = index and "../" .. icon .. ".svg" or icon .. "-off.svg",
            callback = function() self:show(index) end,
        }
    end
    local actions = { step(self.previous, "chevron-left"), step(self.next, "chevron-right") }
    if not book.is_deleted then
        table.insert(actions, { icon = "book-white.svg", text = _("View in book"), primary = true, callback = function() self:viewInBook() end })
    end
    local bar = Toolbar.actionBar(w, actions)
    local props = book.doc_props or {}
    self.book_title = TextWidget:new{ text = props.display_title or book.text or "", face = s.title_face, bold = true, max_width = width }
    if props.authors then
        self.book_author = TextWidget:new{ text = (props.authors:gsub("\n", ", ")), face = s.count_face, fgcolor = Gray.secondary, max_width = width }
    end
    local body_h = h - top.dimen.h - header.dimen.h - bar.dimen.h
    local book_h = 2 * s.pad_v + self.book_title:getSize().h + (self.book_author and U(2) + self.book_author:getSize().h or 0) + s.line
    local lines = math.max(3, math.floor((body_h - book_h - 2 * s.pad_v - U(80)) / s.line_h))
    local note_lines = self.item.note and math.max(2, math.floor(lines * 0.4)) or nil
    self.block = buildBlock(self, self.item, width, lines - (note_lines or 0), note_lines)
    local group = VerticalGroup:new{ align = "left", top, header, DetailBody:new{ owner = self, width = w, height = body_h }, bar }
    self[1] = FrameContainer:new{ bordersize = 0, padding = 0, background = Blitbuffer.COLOR_WHITE, group }
    self.ges_events = {
        SwipeDetails = { GestureRange:new{ ges = "swipe", range = self.dimen } },
    }
end

function Details:show(index)
    if not index then return end
    local browser_widget = self.browser
    UIManager:close(self)
    browser_widget:updateBookmarkList(index)
    browser_widget:showBookmarkDetails(browser_widget.bm_list.item_table[index])
end

function Details:close()
    UIManager:close(self)
end

function Details:viewInBook()
    local browser_widget, book, item = self.browser, self.book, self.item
    local ui = browser_widget.ui
    UIManager:close(self)
    browser_widget.bm_list:onClose()
    local function jump(reader)
        reader.link:addCurrentLocationToStack()
        reader.bookmark:gotoBookmark(item.page, item.pos0)
    end
    if ui.document then
        if book.is_current_file then
            jump(ui)
        else
            ui:switchDocument(book.file, nil, jump)
        end
    else
        ui:openFile(book.file, nil, nil, nil, jump)
    end
end

function Details:onSwipeDetails(_ev, ges)
    if ges.direction == "west" then
        self:show(self.next)
    elseif ges.direction == "east" then
        self:show(self.previous)
    elseif ges.direction == "south" then
        self:close()
    end
    return true
end

function Details:onShow()
    UIManager:setDirty(self, "ui")
end

function Details:onCloseWidget()
    freeBlock(self.block)
    self.book_title:free()
    if self.book_author then
        self.book_author:free()
    end
end

function Marks.building()
    return browser()._kcui_building ~= nil
end

function Marks.ui()
    return browser().ui
end

function Marks.attach(menu)
    menu._kcui_style = style()
    menu._kcui_ui = browser().ui
    menu._kcui_list = browser()._kcui_building == "list"
    menu._kcui_blocks = {}
    menu._kcui_pages = {}
    menu._recalculateDimen = recalculateDimen
    menu.updateItems = updateItems
    menu.getPageNumber = getPageNumber
    local onCloseWidget = menu.onCloseWidget
    menu.onCloseWidget = function(self, ...)
        releaseBlocks(self)
        return onCloseWidget(self, ...)
    end
end

local function subtitle(menu)
    local bar = menu.title_bar
    local text = bar and bar.subtitle_widget and bar.subtitle_widget.text or menu.subtitle
    return text ~= "" and text or nil
end

local function capitalized(text)
    return (text:gsub("^%l", string.upper))
end

local function resetFilters(self)
    for _i, book in ipairs(self.books) do
        book.enabled = true
    end
    self.filter_table = { enabled_books_nb = #self.books }
    self:updateBookmarkList()
end

local function filterSections(self)
    local filters = self.filter_table
    if not filters then return {} end
    local function choices(key, values)
        local chips = { {
            text = _("All"),
            selected = filters[key] == nil,
            action = function()
                filters[key] = nil
                self:updateBookmarkList()
            end,
        } }
        for _i, value in ipairs(values) do
            table.insert(chips, {
                text = value[1],
                selected = filters[key] == value[2],
                action = function()
                    filters[key] = value[2]
                    self:updateBookmarkList()
                end,
            })
        end
        return chips
    end
    local types = {}
    for _i, key in ipairs({ "highlight", "note", "bookmark" }) do
        table.insert(types, { capitalized(self.display_type[key]), key })
    end
    local colors = {}
    for _i, color in ipairs(ReaderHighlight.highlight_colors) do
        table.insert(colors, { ReaderHighlight:getHighlightColorString(color[2]), color[2] })
    end
    local total, enabled = #self.books, filters.enabled_books_nb
    local search = filters.search_string
    local general = {
        {
            text = enabled < total and T(_("Books: %1 / %2"), enabled, total) or _("Books"),
            selected = enabled < total,
            closes = true,
            action = function() self:showBookList(true) end,
        },
        {
            text = search and T(_("Search: %1"), search) or _("Search"),
            selected = search ~= nil,
            closes = search == nil,
            toggle = true,
            action = function()
                if search then
                    filters.search_string = nil
                    filters.search_case_sensitive = nil
                    self:updateBookmarkList()
                else
                    self:showSearchDialog()
                end
            end,
        },
    }
    if self:getFiltersNumber() > 0 then
        table.insert(general, { text = _("Reset"), action = function() resetFilters(self) end })
    end
    return {
        { key = "general", title = _("Filters"), max_lines = 2, rows = { general } },
        { key = "type", title = _("Type"), max_lines = 2, rows = { choices("type", types) } },
        { key = "style", title = _("Style"), max_lines = 2, rows = { choices("style", ReaderHighlight.getHighlightStyles()) } },
        { key = "color", title = _("Color"), max_lines = 2, rows = { choices("color", colors) } },
    }
end

local function showMore(self, anchor)
    UIManager:show(Toolbar.Dropdown:new{
        buttons = {
            { {
                text = _("Book list"),
                enabled = (self.visible_books_nb or 0) > 0,
                callback = function() self:showBookList() end,
            } },
            { {
                text = _("Book source"),
                callback = function() self:showSourceDialog(self.ui, true) end,
            } },
        },
        anchor_right = anchor.right,
        anchor_top = anchor.top,
        close_first = true,
    })
end

function Marks.header(menu)
    local label = subtitle(menu)
    label = label and "(" .. label .. ")"
    local on_filter = menu.title_bar_left_icon and function() menu:onLeftButtonTap() end
    local function back() menu:onClose() end
    if menu._kcui_list then
        return Toolbar.titleHeader(Screen:getWidth(), menu.title or "", label, back, nil, on_filter, "adjust.svg")
    end
    if not label then
        label = 0
        for _i, item in ipairs(menu.item_table or {}) do
            if not item.file then label = label + 1 end
        end
    end
    return Toolbar.titleHeader(Screen:getWidth(), _("Bookmarks"), label, back, on_filter,
        function(anchor) showMore(browser(), anchor) end, nil, "adjust.svg")
end

local function building(mode, fn)
    return function(self, ...)
        local previous = self._kcui_building
        self._kcui_building = mode
        local ok, err = pcall(fn, self, ...)
        self._kcui_building = previous
        if not ok then
            error(err, 0)
        end
    end
end

function Marks.install()
    local BookmarkBrowser = browser()
    if BookmarkBrowser._kcui_marks then return end
    BookmarkBrowser._kcui_marks = true
    BookmarkBrowser.show = building("browser", BookmarkBrowser.show)
    BookmarkBrowser.showBookList = building("list", BookmarkBrowser.showBookList)
    BookmarkBrowser.showPropValueList = building("list", BookmarkBrowser.showPropValueList)
    BookmarkBrowser.showBookmarkDetails = function(self, item)
        UIManager:show(Details:new{ browser = self, item = item })
    end
    BookmarkBrowser.showBookmarkListMenu = function(self)
        Library.showSheet(self, filterSections)
    end
end

return Marks
