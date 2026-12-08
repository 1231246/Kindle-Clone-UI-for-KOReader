local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local IconWidget = require("ui/widget/iconwidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local UIManager = require("ui/uimanager")
local time = require("ui/time")
local Common = require("kcui/common")
local Screen = Device.screen
local Gray = Common.Gray
local Paint = Common.Paint
local U = Common.U

local Rotation = {}

local UPRIGHT = Screen.DEVICE_ROTATED_UPRIGHT
local CLOCKWISE = Screen.DEVICE_ROTATED_CLOCKWISE
local COUNTER_CLOCKWISE = Screen.DEVICE_ROTATED_COUNTER_CLOCKWISE
local UPSIDE_DOWN = Screen.DEVICE_ROTATED_UPSIDE_DOWN

local MODES = { UPRIGHT, CLOCKWISE, COUNTER_CLOCKWISE, UPSIDE_DOWN }

local ICONS = {
    [UPRIGHT] = { [UPRIGHT] = "rotation.P.0UR", [CLOCKWISE] = "rotation.P.90CW", [COUNTER_CLOCKWISE] = "rotation.P.90CCW", [UPSIDE_DOWN] = "rotation.P.180UD" },
    [UPSIDE_DOWN] = { [UPRIGHT] = "rotation.P.180UD", [CLOCKWISE] = "rotation.P.90CCW", [COUNTER_CLOCKWISE] = "rotation.P.90CW", [UPSIDE_DOWN] = "rotation.P.0UR" },
    [CLOCKWISE] = { [UPRIGHT] = "rotation.L.0UR", [CLOCKWISE] = "rotation.L.90CW", [COUNTER_CLOCKWISE] = "rotation.L.90CCW", [UPSIDE_DOWN] = "rotation.L.180UD" },
    [COUNTER_CLOCKWISE] = { [UPRIGHT] = "rotation.L.180UD", [CLOCKWISE] = "rotation.L.90CCW", [COUNTER_CLOCKWISE] = "rotation.L.90CW", [UPSIDE_DOWN] = "rotation.L.0UR" },
}

local SENSOR_MODELS = { KindleOasis = true, KindleOasis2 = true, KindleOasis3 = true }
local SENSOR_UP = { U = UPRIGHT, R = CLOCKWISE, D = UPSIDE_DOWN, L = COUNTER_CLOCKWISE }
local SENSOR_BUDGET = 300

local sensor_handle
local sensor_shared
local sensor_off

local function landscape(mode)
    return mode == CLOCKWISE or mode == COUNTER_CLOCKWISE
end

local function sensorHandle()
    if sensor_off then return end
    if sensor_handle then return sensor_handle end
    local powerd = Device.powerd
    if powerd and powerd.lipc_handle then
        sensor_handle = powerd.lipc_handle
        sensor_shared = true
        return sensor_handle
    end
    local ok, lipc = pcall(require, "liblipclua")
    if not ok or type(lipc) ~= "table" then
        sensor_off = true
        return
    end
    local handle
    if lipc.open_no_name then
        local opened, nameless = pcall(lipc.open_no_name)
        handle = opened and nameless or nil
    end
    if not handle then
        local opened, named = pcall(lipc.init, "com.github.koreader.kcui.rotation")
        handle = opened and named or nil
    end
    if not handle then
        sensor_off = true
        return
    end
    sensor_handle = handle
    sensor_shared = false
    return sensor_handle
end

local function dropSensor()
    if sensor_handle and not sensor_shared then
        pcall(sensor_handle.close, sensor_handle)
    end
    sensor_handle = nil
    sensor_off = true
end

local function physicallyUp()
    if not SENSOR_MODELS[Device.model] then return end
    local handle = sensorHandle()
    if not handle then return end
    local start = time.now()
    local read, code = pcall(handle.get_string_property, handle, "com.lab126.winmgr", "accelerometer")
    if not read or time.to_ms(time.since(start)) > SENSOR_BUDGET then
        dropSensor()
    end
    return read and SENSOR_UP[code] or nil
end

local function portraitRotation()
    local reader = require("apps/reader/readerui").instance
    local in_book = reader ~= nil and reader.document ~= nil
    local key = not in_book and "fm_rotation_mode" or reader.paging and "kopt_rotation_mode" or "copt_rotation_mode"
    local default = G_reader_settings:readSetting(key) or UPRIGHT
    if landscape(default) then
        default = UPRIGHT
    end
    local up = Device:hasGSensor() and physicallyUp()
    if up and not landscape(up) then
        return up
    end
    return default
end

local function settle(before)
    local mode = portraitRotation()
    if mode and mode ~= Screen:getRotationMode() then
        if before then before() end
        UIManager:broadcastEvent(Event:new("SetRotationMode", mode))
    end
end

function Rotation.locked()
    if Device:hasGSensor() then
        return G_reader_settings:isTrue("input_ignore_gsensor")
    end
    return G_reader_settings:isTrue("lock_rotation")
end

function Rotation.setLocked(on)
    G_reader_settings:saveSetting("lock_rotation", on)
    if Device:hasGSensor() then
        G_reader_settings:saveSetting("input_ignore_gsensor", on)
        Device:toggleGSensor(not on)
    end
end

function Rotation.enterView(in_book)
    if Device:hasGSensor() then
        Device:lockGSensor(not in_book or G_reader_settings:isTrue("input_lock_gsensor"))
    end
end

function Rotation.unlock(before)
    Rotation.setLocked(false)
    UIManager:tickAfterNext(function() settle(before) end)
end

function Rotation.leaveBook()
    if Rotation.locked() and landscape(Screen:getRotationMode()) then
        Rotation.setLocked(false)
        UIManager:nextTick(settle)
    end
end

local Menu = InputContainer:extend{
    anchor = nil,
    is_button = nil,
    portrait_only = false,
    on_pick = nil,
    on_button = nil,
}

function Menu:init()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }
    self.border = U.ceil(1.5)
    self.radius = U(10)
    self.notch = U(Paint.NOTCH)
    self.pad = U(8)
    self.row_h = U(58)
    self.inset = U(16)
    self.icon_size = U(38)
    self.check_size = U(26)
    self.modes = {}
    for _i, mode in ipairs(MODES) do
        if not (self.portrait_only and landscape(mode)) then
            table.insert(self.modes, mode)
        end
    end
    local margin, gap = U(10), U(6)
    local w = U(122)
    local h = 2 * self.pad + #self.modes * self.row_h
    local anchor = self.anchor
    local cy = anchor.y + math.floor(anchor.h / 2)
    local x = anchor.x + anchor.w + gap + self.notch
    self.notch_left = x + w <= sw - margin
    if not self.notch_left then
        x = anchor.x - gap - self.notch - w
    end
    local y = math.max(margin, math.min(sh - margin - h, cy - self.pad - math.floor(self.row_h / 2)))
    self.notch_y = math.max(y + self.radius + self.notch, math.min(y + h - self.radius - self.notch, cy))
    self.frame = Geom:new{ x = x, y = y, w = w, h = h }
    local icons = ICONS[Screen:getRotationMode()]
    self.icons = {}
    for i, mode in ipairs(self.modes) do
        self.icons[i] = IconWidget:new{ icon = icons[mode], width = self.icon_size, height = self.icon_size, alpha = true }
    end
    self.check = IconWidget:new{ icon = "check", width = self.check_size, height = self.check_size, alpha = true }
    self.ges_events = {
        TapRotation = { GestureRange:new{ ges = "tap", range = self.dimen } },
        HoldRotation = { GestureRange:new{ ges = "hold", range = self.dimen } },
        SwipeRotation = { GestureRange:new{ ges = "swipe", range = self.dimen } },
    }
end

function Menu:region()
    local f = self.frame
    return Geom:new{ x = f.x - self.notch, y = f.y, w = f.w + 2 * self.notch, h = f.h }
end

function Menu:paintTo(bb)
    local f = self.frame
    bb:paintRoundedRect(f.x, f.y, f.w, f.h, Blitbuffer.COLOR_WHITE, self.radius)
    local current = Screen:getRotationMode()
    for i, mode in ipairs(self.modes) do
        local row_y = f.y + self.pad + (i - 1) * self.row_h
        if mode == current then
            bb:paintRoundedRect(f.x + self.pad, row_y, f.w - 2 * self.pad, self.row_h, Gray.selected, U(6))
            self.check:paintTo(bb, f.x + f.w - self.pad - self.inset - self.check_size, row_y + math.floor((self.row_h - self.check_size) / 2))
        end
        self.icons[i]:paintTo(bb, f.x + self.pad + self.inset, row_y + math.floor((self.row_h - self.icon_size) / 2))
    end
    bb:paintBorder(f.x, f.y, f.w, f.h, self.border, Blitbuffer.COLOR_BLACK, self.radius)
    local edge = self.notch_left and f.x + self.border - 1 or f.x + f.w - self.border
    Paint.sideNotch(bb, edge, self.notch_y, self.notch_left, self.notch, self.border)
end

function Menu:dismiss()
    UIManager:close(self, "ui", self:region())
end

function Menu:onTapRotation(_ev, ges)
    local f, pos = self.frame, ges.pos
    self:dismiss()
    if f:contains(pos) then
        local mode = pos.y >= f.y + self.pad and self.modes[math.floor((pos.y - f.y - self.pad) / self.row_h) + 1]
        if mode and mode ~= Screen:getRotationMode() then
            self.on_pick(mode)
        end
    elseif self.is_button and self.is_button(pos) then
        self.on_button()
    end
    return true
end

function Menu:onHoldRotation()
    self:dismiss()
    return true
end

Menu.onSwipeRotation = Menu.onHoldRotation

function Rotation.showMenu(options)
    local menu = Menu:new(options)
    UIManager:show(menu, "ui", menu:region())
    return menu
end

return Rotation
