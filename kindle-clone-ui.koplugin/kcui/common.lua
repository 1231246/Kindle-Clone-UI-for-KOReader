local Blitbuffer = require("ffi/blitbuffer")
local CreDocument = require("document/credocument")
local DataStorage = require("datastorage")
local Font = require("ui/font")
local FontList = require("fontlist")
local LuaSettings = require("luasettings")
local Freetype = require("ffi/freetype")
local UIManager = require("ui/uimanager")
local bit = require("bit")
local datetime = require("datetime")
local ffi = require("ffi")
local filemanagerutil = require("apps/filemanager/filemanagerutil")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local sha2 = require("ffi/sha2")
local C_ = require("kcui/i18n").pgettext
local Device = require("device")
local Screen = Device.screen

local ROOT = debug.getinfo(1, "S").source:match("^@(.*)/kcui/common%.lua$")

local REFERENCE_SCALE = math.ceil(1264 / 600 * 10000) / 10000
local REFERENCE_DPI = 300

local MIN_SHORT = 400
local MIN_SHORT_LANDSCAPE = 460
local MAX_SHORT = 640

local Units = {}

local cache_key, cache_scale

local override = 1

local function scale()
    local dpi, w, h = Screen:getDPI(), Screen:getWidth(), Screen:getHeight()
    local key = dpi * 1e8 + w * 1e4 + h + override * 1e-3
    if key == cache_key then return cache_scale end
    local short = math.min(w, h)
    local physical = dpi * REFERENCE_SCALE / REFERENCE_DPI
    local min_short = w > h and MIN_SHORT_LANDSCAPE or MIN_SHORT
    local result = math.max(short / MAX_SHORT, math.min(physical, short / min_short)) * override
    cache_key, cache_scale = key, result
    return result
end

local function restored(previous, ok, ...)
    override = previous
    if not ok then error((...), 0) end
    return ...
end

function Units.withScale(factor, fn, ...)
    local previous = override
    override = factor
    return restored(previous, pcall(fn, ...))
end

function Units.scale()
    return scale()
end

function Units.ceil(units)
    return math.ceil(units * scale())
end

function Units.face(name, size)
    return Font:getFace(name, size * scale() * 10000 / Screen:scaleBySize(10000))
end

function Units.fit()
    return math.min(1, Screen:getWidth() / math.floor(600 * scale() + 0.5))
end

function Units.fitText(opts)
    local TextWidget = require("ui/widget/textwidget")
    local name = opts.name or "cfont"
    local function make(text, size, max_width)
        return TextWidget:new{
            text = text,
            face = Units.face(name, size),
            bold = opts.bold,
            fgcolor = opts.fgcolor,
            max_width = max_width,
        }
    end
    local max_w = opts.max_width
    if not max_w then return make(opts.text, opts.size) end
    local min_ratio = opts.min_ratio or require("kcui/i18n").minRatio()
    local candidates = { opts.text }
    for _i, alt in ipairs(opts.fallbacks or {}) do
        if type(alt) == "string" and alt ~= "" and alt ~= opts.text then candidates[#candidates + 1] = alt end
    end
    for index, text in ipairs(candidates) do
        local widget = make(text, opts.size)
        local natural = widget:getSize().w
        if natural <= max_w then return widget end
        widget:free()
        local size = math.max(opts.size * min_ratio, opts.size * max_w / natural * 0.97)
        if natural * size / opts.size <= max_w * 1.02 or index == #candidates then
            return make(text, size, max_w)
        end
    end
end

function Units.textWidth(text, name, size, bold)
    local TextWidget = require("ui/widget/textwidget")
    local widget = TextWidget:new{ text = text, face = Units.face(name or "cfont", size), bold = bold }
    local w = widget:getSize().w
    widget:free()
    return w
end

function Units.canvas()
    local k = scale()
    return Screen:getWidth() / k, Screen:getHeight() / k
end

function Units.rowScale()
    local _, h = Units.canvas()
    return math.max(0.7, math.min(1, h / 560))
end

function Units.compact()
    return (Screen:getWidth() / scale()) < 520
end

function Units.wide()
    return (Screen:getWidth() / scale()) > 760
end

setmetatable(Units, {
    __call = function(_self, units)
        return math.floor(units * scale() + 0.5)
    end,
})

local Paint = {
    NOTCH = 9,
}

function Paint.fill(bb, x, y, w, h, color)
    if Blitbuffer.isColor8(color) then
        bb:paintRect(x, y, w, h, color)
    else
        bb:paintRectRGB32(x, y, w, h, Screen.night_mode and color:invert() or color)
    end
end

function Paint.disc(bb, cx, cy, r, color)
    bb:paintCircle(cx, cy, r, color)
    bb:paintCircle(cx, cy, r, Blitbuffer.COLOR_DARK_GRAY, Units.ceil(1))
end

function Paint.notch(bb, cx, edge_y, above, size, border)
    for i = 0, size do
        local half = size - i
        local y = above and edge_y + i or edge_y - i
        bb:paintRect(cx - half, y, 2 * half + 1, 1, Blitbuffer.COLOR_BLACK)
        if half > border then
            bb:paintRect(cx - half + border, y, 2 * (half - border) + 1, 1, Blitbuffer.COLOR_WHITE)
        end
    end
end

local KindleFonts = {
    UI_FAMILY = "Amazon Ember",
    BOOK_FAMILY = "Bookerly",
    DIR = ROOT .. "/fonts",
    found = {},
}

local function addPluginFonts()
    FontList:getFontList()
    local mark = {}
    FontList:_readList(KindleFonts.DIR, mark)
    local cre = CreDocument:engineInit()
    for path in pairs(mark) do
        if path ~= "cache_dirty" then
            for _i, info in ipairs(FontList.fontinfo[path] or {}) do
                local names = FontList.fontnames[info.name] or {}
                FontList.fontnames[info.name] = names
                table.insert(names, info)
            end
            pcall(cre.registerFont, path)
        end
    end
    table.sort(FontList.fontlist)
end

local function styleName(path, index)
    local ok, ftsize = pcall(Freetype.newFaceSize, path, 12, index)
    if not ok then return end
    local style = ffi.string(ftsize.face.style_name)
    ftsize:done()
    return style
end

local function findFace(family, bold, style, strict, italic)
    local wanted_style = style or (bold and "Bold" or "Regular")
    local fallback
    for _i, path in ipairs(FontList:getFontList()) do
        for _i, info in ipairs(FontList.fontinfo[path] or {}) do
            if info.name == family and (info.italic or false) == (italic or false) and info.bold == bold then
                if styleName(path, info.index) == wanted_style then
                    return path
                end
                fallback = fallback or path
            end
        end
    end
    if not strict then return fallback end
end

local function retarget(face, path)
    local ok, ftsize = pcall(Freetype.newFaceSize, path, face.size)
    if not ok then
        logger.warn("KindleFonts: cannot load", path, ftsize)
        return
    end
    local old_hash = face.hash
    face.ftsize = ftsize
    face.realname = path
    face.is_real_bold = Font:isRealBoldFont(path)
    face.embolden_half_strength = nil
    face._hb_font_data = nil
    face.fallbacks = nil
    face.hash = path .. face.size
    Font.faces[face.hash] = face
    if old_hash and old_hash ~= face.hash and Font.faces[old_hash] == face then
        Font.faces[old_hash] = nil
    end
end

local function fontHasSafeCoverage(path)
    local ok, ftsize = pcall(Freetype.newFaceSize, path, 16)
    if not ok or not ftsize then
        return false
    end

    local test_chars = {
        0x0041, 0x0061, 0x0042, 0x0062,
        0x0045, 0x0065,
        0x0410, 0x0430,
        0x0411, 0x0431,
        0x0412, 0x0432,
        0x0414, 0x0434,
        0x0415, 0x0435,
        0x0416, 0x0436,
        0x0418, 0x0438,
        0x041A, 0x043A,
        0x041C, 0x043C,
        0x041D, 0x043D,
        0x041E, 0x043E,
        0x041F, 0x043F,
        0x0420, 0x0440,
        0x0421, 0x0441,
        0x0422, 0x0442,
        0x0423, 0x0443,
        0x0427, 0x0447,
        0x042F, 0x044F,
        0x00AB, 0x00BB,
        0x2013, 0x2014,
        0x2026,
    }

    local missing = 0
    local total = #test_chars

    if type(ftsize.hasGlyph) == "function" then
        for _i, code in ipairs(test_chars) do
            local ok_glyph, present = pcall(ftsize.hasGlyph, ftsize, code)
            if not ok_glyph or not present then
                missing = missing + 1
            end
        end
    else
        local face = ftsize.face
        local ft2 = package.loaded["ffi/freetype"] and package.loaded["ffi/freetype"].ft2
        if face and ft2 and ft2.FT_Get_Char_Index then
            for _i, code in ipairs(test_chars) do
                local idx = 0
                pcall(function()
                    idx = ft2.FT_Get_Char_Index(face, code)
                end)
                if idx == 0 then
                    missing = missing + 1
                end
            end
        else
            ftsize:done()
            return false
        end
    end

    ftsize:done()

    local ratio = missing / total
    if ratio > 0.15 then
        logger.warn("KindleFonts: poor glyph coverage in", path,
            string.format("(missing %d/%d = %.0f%%)", missing, total, ratio * 100))
        return false
    end
    return true
end

local function applyUIFont()
    local regular = findFace(KindleFonts.UI_FAMILY, false)
    if not regular then return end
    local bold = findFace(KindleFonts.UI_FAMILY, true)
    KindleFonts.found.ui_regular, KindleFonts.found.ui_bold = regular, bold
    KindleFonts.found.ui_medium = findFace(KindleFonts.UI_FAMILY, false, "Medium", true)
    KindleFonts.found.ui_heavy = findFace(KindleFonts.UI_FAMILY, true, "Heavy", true)
        or findFace(KindleFonts.UI_FAMILY, false, "Heavy", true)
    KindleFonts.found.ui_light = findFace(KindleFonts.UI_FAMILY, false, "Light", true)
    KindleFonts.found.ui_heavy = findFace(KindleFonts.UI_FAMILY, false, "Heavy", true)
    KindleFonts.found.ui_italic = findFace(KindleFonts.UI_FAMILY, false, "Italic", true, true)

    if bold then
        Font.bold_font_variant[regular] = bold
        Font.regular_font_variant[bold] = regular
    end

    if G_reader_settings:isFalse("kcui_override_system_fonts") then
        logger.info("KindleFonts: system font override disabled by setting")
        return
    end

    if not fontHasSafeCoverage(regular) then
        logger.warn("KindleFonts: system font override skipped for this start (unsafe coverage)")
        return
    end

    local replacement = {
        ["NotoSans-Regular.ttf"] = regular,
        ["NotoSans-Bold.ttf"] = bold or regular,
    }

    for name, file in pairs(Font.fontmap) do
        if replacement[file] then
            Font.fontmap[name] = replacement[file]
        end
    end
    local faces = {}
    for _i, face in pairs(Font.faces) do
        if replacement[face.realname] then
            faces[face] = true
        end
    end
    for face in pairs(faces) do
        retarget(face, replacement[face.realname])
    end
    CreDocument.header_font = KindleFonts.UI_FAMILY
end

local function applyBookFont()
    local path = findFace(KindleFonts.BOOK_FAMILY, false)
    if not path then return end
    KindleFonts.found.book = path
    KindleFonts.found.book_bold = findFace(KindleFonts.BOOK_FAMILY, true)
    CreDocument.default_font = KindleFonts.BOOK_FAMILY
end

function KindleFonts.apply()
    if KindleFonts.applied then return end
    KindleFonts.applied = true
    addPluginFonts()
    applyUIFont()
    applyBookFont()
    logger.info("KindleFonts: UI =", KindleFonts.found.ui_regular or "default",
        "| bold =", KindleFonts.found.ui_bold or "default",
        "| book =", KindleFonts.found.book or "default")
end

local GRAYS = {
    light = { secondary = 0x77, inactive = 0x77, outline = 0x99, divider = 0xBB, selected = 0xDD },
    dark = { secondary = 0x77, inactive = 0x77, outline = 0x88, divider = 0x99, selected = 0xBB },
}

local Progress = {
    FILL = Blitbuffer.Color8(0x40),
    TRACK = Blitbuffer.Color8(0xCC),
}

local Gray = setmetatable({}, {
    __index = function(_gray, name)
        local value = GRAYS[Screen.night_mode and "dark" or "light"][name]
        return value and Blitbuffer.Color8(value)
    end,
})

local Divider = {
    height = Units(1.75),
}

function Divider.paint(bb, x, y, w)
    bb:paintRect(x, y, w, Divider.height, Gray.divider)
end

local Dates = {}

function Dates.day(seconds, full)
    return require("kcui/i18n").date(seconds, not full)
end

function Dates.time(seconds)
    return datetime.secondsToHour(seconds, G_reader_settings:isTrue("twelve_hour_clock"))
end

function Dates.history(seconds)
    if G_reader_settings:isTrue("history_datetime_short") then
        return os.date(C_("Date string", "%y-%m-%d"), seconds)
    end
    return Dates.day(seconds) .. " · " .. Dates.time(seconds)
end

function Dates.fromStamp(stamp)
    local year, month, day, hour, min, sec = (stamp or ""):match("^(%d+)-(%d+)-(%d+) (%d+):(%d+):(%d+)$")
    if not year then return end
    return os.time{ year = tonumber(year), month = tonumber(month), day = tonumber(day), hour = tonumber(hour), min = tonumber(min), sec = tonumber(sec) }
end

function Dates.stamp(stamp)
    local seconds = Dates.fromStamp(stamp)
    return seconds and Dates.history(seconds) or stamp
end

local Airplane = {}

function Airplane.isOn()
    local utils = package.loaded["utils/flight_utilities"]
    if type(utils) ~= "table" or not utils.getFlightStatus then return false end
    local ok, on = pcall(utils.getFlightStatus, utils)
    return ok and on == true
end

local Navigation = {}

function Navigation.home()
    if filemanagerutil.getHomeFolder then
        return filemanagerutil.getHomeFolder()
    end
    return G_reader_settings:readSetting("home_dir") or Device.home_dir or "."
end

function Navigation.toLibrary(ui, after)
    local home = Navigation.home()
    UIManager:nextTick(function()
        ui:onClose()
        ui:showFileManager(home .. "/")
        local fm = require("apps/filemanager/filemanager").instance
        if fm then
            fm.file_chooser:onGotoPage(1)
            if after then
                after(fm)
            end
        end
    end)
end

function Navigation.toBrowser(ui)
    local file = ui.document and ui.document.file
    UIManager:nextTick(function()
        ui:onClose()
        ui:showFileManager(file)
    end)
end

local Highlights = {}

function Highlights.colors(highlight)
    local colors = {}
    for i, color in ipairs(highlight:getHighlightColorList()) do
        if type(color) == "table" then
            table.insert(colors, color)
        else
            local named = highlight.highlight_colors and highlight.highlight_colors[i]
            if named then
                table.insert(colors, { named[1], named[2], color })
            end
        end
    end
    return colors
end

local Rotation = {}

local last_portrait

local function isPortrait(mode)
    return mode % 2 == 0
end

function Rotation.portrait()
    local current = Screen:getRotationMode()
    if isPortrait(current) then
        return current
    end
    return last_portrait or Screen.DEVICE_ROTATED_UPRIGHT
end

function Rotation.install()
    if Rotation.installed then return end
    Rotation.installed = true
    local FileManager = require("apps/filemanager/filemanager")
    local setRotationMode = FileManager.setRotationMode
    FileManager.setRotationMode = function(fm)
        local preferred = G_reader_settings:readSetting("fm_rotation_mode")
        if G_reader_settings:isTrue("lock_rotation") or (preferred and not isPortrait(preferred)) then
            return setRotationMode(fm)
        end
        local current = Screen:getRotationMode()
        if isPortrait(current) then
            last_portrait = current
        else
            fm:onSetRotationMode(last_portrait or preferred or Screen.DEVICE_ROTATED_UPRIGHT)
        end
    end
    local ReaderView = require("apps/reader/modules/readerview")
    local onReadSettings = ReaderView.onReadSettings
    ReaderView.onReadSettings = function(view, config)
        local current = Screen:getRotationMode()
        if isPortrait(current) then
            last_portrait = current
        end
        if last_portrait and G_reader_settings:nilOrFalse("lock_rotation") then
            local name = view.ui.paging and "kopt_rotation_mode" or "copt_rotation_mode"
            local saved = config:readSetting(name) or G_reader_settings:readSetting(name)
                or Screen.DEVICE_ROTATED_UPRIGHT
            if isPortrait(saved) and saved ~= last_portrait then
                config:saveSetting(name, last_portrait)
            end
        end
        return onReadSettings(view, config)
    end
end

local State = {}

local SEAL = "kcui/9d41f7c2"
local CHECK = 8

local function noBackup()
    return false
end

function State.open(path)
    local settings = LuaSettings:open(path)
    settings.backup = noBackup
    return settings
end

local function statePaths()
    if os.getenv("KCUI_HOME") then
        local dir = DataStorage:getDataDir()
        return dir .. "/kcui.bin", dir .. "/kcui-state.lua"
    end
    return ROOT .. "/data/kcui.bin", ROOT .. "/state.lua"
end

local function scramble(text)
    local out, block, index = {}, "", 0
    for i = 1, #text do
        local offset = (i - 1) % 16
        if offset == 0 then
            block = sha2.hex_to_bin(sha2.md5(SEAL .. index))
            index = index + 1
        end
        out[i] = string.char(bit.bxor(text:byte(i), block:byte(offset + 1)))
    end
    return table.concat(out)
end

local function encode(applied)
    local keys = {}
    for key, value in pairs(applied) do
        if value == true or type(value) == "number" then
            table.insert(keys, key)
        end
    end
    table.sort(keys)
    local lines = {}
    for i, key in ipairs(keys) do
        lines[i] = applied[key] == true and key or key .. "=" .. applied[key]
    end
    local text = table.concat(lines, "\n")
    return sha2.bin_to_base64(scramble(sha2.md5(text):sub(1, CHECK) .. text))
end

local function decode(blob)
    local ok, raw = pcall(sha2.base64_to_bin, blob or "")
    if not (ok and raw and #raw >= CHECK) then return end
    local plain = scramble(raw)
    local text = plain:sub(CHECK + 1)
    if sha2.md5(text):sub(1, CHECK) ~= plain:sub(1, CHECK) then return end
    local applied = {}
    for line in text:gmatch("[^\n]+") do
        local key, value = line:match("^(.-)=(.*)$")
        if key then
            applied[key] = tonumber(value)
        else
            applied[line] = true
        end
    end
    return applied
end

local function writeState(path, applied)
    local temp = path .. ".tmp"
    local file = io.open(temp, "wb")
    if not file then
        logger.warn("State: cannot write", path)
        return false
    end
    file:write(encode(applied))
    file:close()
    return os.rename(temp, path)
end

local function readState()
    local path, legacy = statePaths()
    local file = io.open(path, "rb")
    if file then
        local applied = decode(file:read("*a"))
        file:close()
        return applied or {}
    end
    if lfs.attributes(legacy, "mode") ~= "file" then
        return {}
    end
    local applied = LuaSettings:open(legacy):readSetting("applied") or {}
    if writeState(path, applied) then
        os.remove(legacy)
    end
    return applied
end

local applied_cache

function State.applied()
    applied_cache = applied_cache or readState()
    return applied_cache
end

function State.saveApplied(applied)
    applied_cache = applied
    writeState((statePaths()), applied)
end

local Mirror = {}

local TextWidget = require("ui/widget/textwidget")
local TextBoxWidget = require("ui/widget/textboxwidget")
local ImageWidget = require("ui/widget/imagewidget")

function Mirror.active()
    local ok, BD = pcall(require, "ui/bidi")
    return ok and BD.mirroredUILayout() or false
end

local function flipsWithLayout(widget)
    local file = widget.file
    return type(file) == "string" and (file:find("chevron", 1, true) or file:find("arrow", 1, true)) ~= nil
end

function Mirror.paint(bb, paint, rect)
    local w, h = bb:getWidth(), bb:getHeight()
    local rx, ry = rect and rect.x or 0, rect and rect.y or 0
    local rw, rh = rect and rect.w or w, rect and rect.h or h
    rx, ry = math.max(0, rx), math.max(0, ry)
    rw, rh = math.min(rw, w - rx), math.min(rh, h - ry)
    local off = Blitbuffer.new(w, h, bb:getType())
    off:blitFrom(bb, 0, 0, 0, 0, w, h)
    local recorded = {}
    local original = {
        text = TextWidget.paintTo,
        box = TextBoxWidget.paintTo,
        image = ImageWidget.paintTo,
    }
    local function recording(paint_original, always)
        return function(widget, target, x, y)
            if target == off and (always or not flipsWithLayout(widget)) then
                table.insert(recorded, { widget = widget, x = x, y = y, paint = paint_original })
                return
            end
            return paint_original(widget, target, x, y)
        end
    end
    TextWidget.paintTo = recording(original.text, true)
    TextBoxWidget.paintTo = recording(original.box, true)
    ImageWidget.paintTo = recording(original.image, false)
    local ok, err = pcall(paint, off)
    TextWidget.paintTo, TextBoxWidget.paintTo, ImageWidget.paintTo = original.text, original.box, original.image
    if not ok then
        off:free()
        error(err, 0)
    end
    local copy = Blitbuffer.new(rw, rh, bb:getType())
    copy:blitFrom(off, 0, 0, rx, ry, rw, rh)
    for x = 0, rw - 1 do
        bb:blitFrom(copy, rx + rw - 1 - x, ry, x, 0, 1, rh)
    end
    copy:free()
    off:free()
    for _i, item in ipairs(recorded) do
        local size = item.widget:getSize()
        item.paint(item.widget, bb, rx + rw - (item.x - rx) - size.w, item.y)
    end
end

local Column = {}

local COLUMN_MAX_UNITS = 800

function Column.span(max_units)
    local sw = Screen:getWidth()
    local cw = math.min(sw, Units(max_units or COLUMN_MAX_UNITS))
    return math.floor((sw - cw) / 2), cw
end

local function shifted(self, ges, mirror)
    local x0, cw = self.x0 or 0, self.cw
    local flip = mirror and Mirror.active()
    if not (ges and ges.pos) or (x0 <= 0 and not flip) then return ges end
    local copy = {}
    for k, v in pairs(ges) do copy[k] = v end
    local pos = ges.pos
    local outside = pos.x < x0 or pos.x >= x0 + cw
    copy.pos = pos:copy()
    copy.pos.x = pos.x - x0
    if flip then
        local rect = self.mirrorRect and self:mirrorRect()
        local rx, rw = rect and rect.x or 0, rect and rect.w or cw
        copy.pos.x = rx + rw - 1 - (copy.pos.x - rx)
    end
    if outside then
        copy.pos.x = -1
        copy.pos.y = -1
    end
    return copy
end

function Column.install(class, handlers, mirror)
    local paint = class.paintTo
    class.paintTo = function(self, bb, x, y)
        local x0 = self.x0 or 0
        local target = x0 > 0 and bb:viewport(x0, 0, math.min(self.cw + 1, bb:getWidth() - x0), bb:getHeight()) or bb
        local px, py = x0 > 0 and 0 or x, x0 > 0 and 0 or y
        if mirror and Mirror.active() then
            local rect = self.mirrorRect and self:mirrorRect()
            return Mirror.paint(target, function(off) return paint(self, off, px, py) end, rect)
        end
        return paint(self, target, px, py)
    end
    for _i, name in ipairs(handlers) do
        local handler = class[name]
        if handler then
            class[name] = function(self, ev, ges)
                return handler(self, ev, shifted(self, ges, mirror))
            end
        end
    end
end

local Resize = {}

local function sizeKey()
    return Screen:getWidth() .. "x" .. Screen:getHeight()
end

local function oncePerSize(class, action)
    local init = class.init
    class.init = function(self, ...)
        self._kcui_size = sizeKey()
        return init(self, ...)
    end
    local function handler(self)
        local key = sizeKey()
        if self._kcui_size == key then return end
        self._kcui_size = key
        action(self)
    end
    class.onSetDimensions = handler
    class.onScreenResize = handler
end

function Resize.rebuild(class, rebuild)
    oncePerSize(class, function(self)
        local ok, err = pcall(rebuild, self)
        if not ok then
            logger.warn("KindleCloneUI: rebuild after resize failed:", err)
            UIManager:nextTick(function() UIManager:close(self) end)
        end
        UIManager:setDirty("all", "ui")
    end)
end

function Resize.close(class)
    oncePerSize(class, function(self)
        UIManager:nextTick(function() UIManager:close(self) end)
        UIManager:setDirty("all", "ui")
    end)
end

return {
    Resize = Resize,
    Column = Column,
    Mirror = Mirror,
    State = State,
    U = Units,
    Paint = Paint,
    Fonts = KindleFonts,
    Divider = Divider,
    Gray = Gray,
    Progress = Progress,
    Dates = Dates,
    Airplane = Airplane,
    Navigation = Navigation,
    Rotation = Rotation,
    Highlights = Highlights,
}
