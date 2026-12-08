--[[
Swiss Grid look for Project: Title.

- Inter Tight replaces the fonts used by Project: Title and KOReader's menus.
- The Project: Title top bar gets a bold folder heading, the sort order,
  the number of items, and a thick rule underneath.

Needs the Inter Tight fonts in koreader/fonts/intertight/.
To undo: delete this file and restart KOReader.
--]]

local userpatch = require("userpatch")
local logger = require("logger")
local lfs = require("libs/libkoreader-lfs")
local Blitbuffer = require("ffi/blitbuffer")
local Font = require("ui/font")
local FontList = require("fontlist")
local Geom = require("ui/geometry")
local Screen = require("device").screen
local TextWidget = require("ui/widget/textwidget")
local Widget = require("ui/widget/widget")
local _ = require("gettext")

local IT = "intertight/InterTight-"

if lfs.attributes(FontList.fontdir .. "/" .. IT .. "Regular.ttf", "mode") ~= "file" then
    logger.warn("2-swiss-grid: Inter Tight not found in", FontList.fontdir .. "/intertight, skipping")
    return
end

-- KOReader menus and dialogs: Noto Sans -> Inter Tight
for k, v in pairs(Font.fontmap) do
    if v == "NotoSans-Regular.ttf" then
        Font.fontmap[k] = IT .. "Regular.ttf"
    elseif v == "NotoSans-Bold.ttf" then
        Font.fontmap[k] = IT .. "Bold.ttf"
    end
end

local SORT_LABELS = {
    access = _("Last read"),
    date = _("Last modified"),
    strcoll = _("Name"),
    natural = _("Name"),
    title = _("Title"),
    authors = _("Author"),
    series = _("Series"),
    size = _("Size"),
    type = _("Type"),
    percent_unopened_first = _("Progress"),
    percent_unopened_last = _("Progress"),
    percent_natural = _("Progress"),
}

-- "Last read" order: books with the same date fall back to their names.
-- The Kobo's storage keeps only the DATE a book was last opened, and books that
-- arrived together share one, so ties are the common case; KOReader's own
-- comparison leaves tied books in no particular order.
do
    local ok, BookList = pcall(require, "ui/widget/booklist")
    local access = ok and BookList.collates and BookList.collates.access
    if access then
        local ffiUtil = require("ffi/util")
        access.init_sort_func = function()
            return function(a, b)
                if a.attr.access == b.attr.access then
                    return ffiUtil.strcoll(a.text, b.text)
                end
                return a.attr.access > b.attr.access
            end
        end
    else
        logger.warn("2-swiss-grid: last-read sort not found, keeping KOReader's")
    end
end

-- Heading drawn under the top bar icons. Reads the current folder at paint time,
-- so it follows folder changes without being rebuilt.
local Masthead = Widget:extend{
    width = nil,
    side_margin = nil,
}

function Masthead:init()
    self.head_face = Font:getFace(IT .. "ExtraBold.ttf", 46)
    self.count_face = Font:getFace(IT .. "ExtraBold.ttf", 24)
    self.meta_face = Font:getFace(IT .. "SemiBold.ttf", 14)
    self.rule_h = Screen:scaleBySize(5)
    self.gap = Screen:scaleBySize(8)
    local probe = TextWidget:new{ text = "Books", face = self.head_face }
    self.head_h = probe:getSize().h
    self.head_baseline = probe:getBaseline()
    probe:free()
    self.height = self.head_h + self.gap + self.rule_h + Screen:scaleBySize(4)
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
end

function Masthead:getSize()
    return self.dimen
end

function Masthead:currentInfo()
    local ok, FileManager = pcall(require, "apps/filemanager/filemanager")
    local fc = ok and FileManager.instance and FileManager.instance.file_chooser
    local title, count = _("Books"), nil
    if fc and type(fc.path) == "string" then
        local path = fc.path:gsub("/+$", "")
        local name = path:match("([^/]+)$")
        if name and name ~= "onboard" then
            -- A hidden folder shows as a plain name: ".shelf" reads "Shelf".
            title = (name:gsub("^%.(%a)", function(c) return c:upper() end))
        elseif path == "/mnt/onboard" then
            title = _("Device")
        end
        if type(fc.item_table) == "table" then
            count = 0
            for __, item in ipairs(fc.item_table) do
                if not item.is_go_up then count = count + 1 end
            end
        end
    end
    local sort = SORT_LABELS[G_reader_settings:readSetting("collate") or ""] or ""
    return title, count, sort
end

function Masthead:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local title, count, sort = self:currentInfo()
    local left = x + self.side_margin
    local right = x + self.width - self.side_margin
    local base_y = y + self.head_baseline

    local count_w = 0
    if count then
        local cw = TextWidget:new{ text = tostring(count), face = self.count_face }
        count_w = cw:getSize().w
        cw:paintTo(bb, right - count_w, base_y - cw:getBaseline())
        cw:free()
    end
    local meta_w = 0
    if sort ~= "" then
        local mw = TextWidget:new{ text = sort, face = self.meta_face }
        meta_w = mw:getSize().w
        local gap = count and Screen:scaleBySize(14) or 0
        mw:paintTo(bb, right - count_w - gap - meta_w, base_y - mw:getBaseline() - Screen:scaleBySize(2))
        mw:free()
    end

    local max_head_w = self.width - 2 * self.side_margin - count_w - meta_w - Screen:scaleBySize(40)
    local hw = TextWidget:new{
        text = title,
        face = self.head_face,
        max_width = max_head_w,
        truncate_with_ellipsis = true,
    }
    hw:paintTo(bb, left, y)
    hw:free()

    bb:paintRect(left, y + self.head_h + self.gap, right - left, self.rule_h, Blitbuffer.COLOR_BLACK)
end

local function patchProjectTitle()
    local ptutil = require("ptutil")
    ptutil.good_serif = IT .. "Regular.ttf"
    ptutil.good_serif_bold = IT .. "Bold.ttf"
    ptutil.good_sans = IT .. "Regular.ttf"
    ptutil.good_sans_bold = IT .. "Bold.ttf"
    ptutil.title_serif = IT .. "Bold.ttf"
    -- Inter Tight has no italics installed; keep Project: Title's own italics.
    ptutil.good_serif_it = "source/SourceSans3-It.ttf"
    ptutil.good_serif_boldit = "source/SourceSans3-BoldIt.ttf"
    ptutil.good_sans_it = "source/SourceSans3-It.ttf"
    ptutil.good_sans_boldit = "source/SourceSans3-BoldIt.ttf"

    -- KOReader calls this every time a book is opened or closed, while the
    -- Project: Title modules stay loaded: wrap their functions only once.
    local TitleBar = require("titlebar")
    if not TitleBar._swiss_grid_patched then
        TitleBar._swiss_grid_patched = true
        local orig_init = TitleBar.init
        TitleBar.init = function(self)
            orig_init(self)
            -- Only the file browser's bar (the one with the Home button) gets the heading.
            if self.left1_icon ~= "home" then return end
            local masthead = Masthead:new{
                width = self.width,
                side_margin = self.titlebar_margin_lr + Screen:scaleBySize(8),
            }
            masthead.overlap_offset = { 0, self.titlebar_height }
            table.insert(self, masthead)
            self.titlebar_height = self.titlebar_height + masthead.height
            self.dimen.h = self.titlebar_height
            self._size = { w = self.dimen.w, h = self.dimen.h }
        end
    end

    -- Cover grid progress bars: a solid strip along the bottom edge of each
    -- cover, exactly as wide as the cover, instead of Project: Title's
    -- rounded bar spanning the whole grid cell.
    local MosaicMenu = require("mosaicmenu")
    local MosaicMenuItem = userpatch.getUpValue(MosaicMenu._updateItemsBuildUI, "MosaicMenuItem")
    if MosaicMenuItem and not MosaicMenuItem._swiss_grid_patched then
        MosaicMenuItem._swiss_grid_patched = true
        local orig_paintTo = MosaicMenuItem.paintTo
        local painting = nil -- grid item currently being painted

        local strip = {
            height = Screen:scaleBySize(11), -- Project: Title uses this for its own spacing maths
            width = 0,
            percentage = 0,
        }
        -- Cover rectangle of the grid item being painted.
        local function coverRect(item)
            local cover = item and item[1] and item[1][1] and item[1][1][1]
            if not cover or not cover.getSize then return end
            local size = cover:getSize()
            local cx = cover.dimen and cover.dimen.x or (item._sg_x + math.floor((item.width - size.w) / 2))
            local cy = cover.dimen and cover.dimen.y or (item._sg_y + math.floor((item.height - size.h) / 2))
            return cx, cy, size.w, size.h
        end

        function strip:setPercentage(p) self.percentage = p or 0 end
        -- Project: Title places its status icons (new, paused, finished) at the
        -- bar's right end, measured from the cell's left edge: report a width
        -- that ends at the cover's right edge so those icons sit on the cover.
        function strip:getSize()
            local cx, _, cw = coverRect(painting)
            if not cx then return { w = self.width, h = self.height } end
            return { w = cx + cw - painting._sg_x, h = self.height }
        end
        function strip:paintTo(bb)
            local cx, cy, cw, ch = coverRect(painting)
            if not cx then return end
            local h = Screen:scaleBySize(7)
            local gap = math.max(1, Screen:scaleBySize(1.5))
            local y = cy + ch - h
            -- white hairline above keeps the bar readable on dark covers
            bb:paintRect(cx, y - gap, cw, gap, Blitbuffer.COLOR_WHITE)
            bb:paintRect(cx, y, cw, h, Blitbuffer.COLOR_LIGHT_GRAY)
            local fill = math.floor(cw * math.max(0, math.min(1, self.percentage)) + 0.5)
            if fill > 0 then
                bb:paintRect(cx, y, fill, h, Blitbuffer.COLOR_BLACK)
            end
        end

        local _, idx = userpatch.getUpValue(orig_paintTo, "progress_widget")
        if idx and debug.getupvalue(orig_paintTo, idx) == "progress_widget" then
            userpatch.replaceUpValue(orig_paintTo, idx, strip)
            MosaicMenuItem.paintTo = function(self, bb, x, y)
                -- Covers are centred in their cell; push each one down so every
                -- cover in a row ends on the same line (badges move with it).
                local dy = 0
                local cover = self._has_cover_image and self[1] and self[1][1] and self[1][1][1]
                if cover and cover.getSize then
                    dy = math.max(0, math.floor((self.height - cover:getSize().h) / 2))
                end
                painting, self._sg_x, self._sg_y = self, x, y + dy
                orig_paintTo(self, bb, x, y + dy)
                painting = nil
                -- keep the tap area on the cell itself
                if self.dimen then self.dimen.y = y end
            end
        else
            logger.warn("2-swiss-grid: progress_widget not found, keeping Project: Title's bars")
        end
    end
end

userpatch.registerPatchPluginFunc("projecttitle", patchProjectTitle)
