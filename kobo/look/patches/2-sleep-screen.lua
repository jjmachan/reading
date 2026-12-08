--[[
Minimal "Book status" page, used as the sleep screen (Sleep screen > Book status)
and for the in-book status page.

Layout, top to bottom:
  cover, with the book percentage set large beside it
  title, author and series
  book progress bar, then chapter name, chapter pages and a chapter bar
  days / time read / pages read
  your sleep screen message (Sleep screen > Message), drawn as part of the page

KOReader only shows "Book status" while a book is open; from the library it
falls back to the KOReader logo. This patch saves a snapshot of the page's
numbers whenever you leave a book, and shows the page for that last book
when the Kobo sleeps from the library.

Replaces Project: Title's version (no description section).
Needs the Inter Tight fonts in koreader/fonts/intertight/.
To undo: delete this file and restart KOReader.
--]]

local userpatch = require("userpatch")
local logger = require("logger")
local lfs = require("libs/libkoreader-lfs")
local Blitbuffer = require("ffi/blitbuffer")
local datetime = require("datetime")
local Font = require("ui/font")
local FontList = require("fontlist")
local Geom = require("ui/geometry")
local Screen = require("device").screen
local FileManagerBookInfo = require("apps/filemanager/filemanagerbookinfo")
local ReaderUI = require("apps/reader/readerui")
local Screensaver = require("ui/screensaver")
local BookStatusWidget = require("ui/widget/bookstatuswidget")
local FrameContainer = require("ui/widget/container/framecontainer")
local LeftContainer = require("ui/widget/container/leftcontainer")
local RightContainer = require("ui/widget/container/rightcontainer")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local ImageWidget = require("ui/widget/imagewidget")
local OverlapGroup = require("ui/widget/overlapgroup")
local ProgressWidget = require("ui/widget/progresswidget")
local RenderImage = require("ui/renderimage")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local _ = require("gettext")

local IT = "intertight/InterTight-"
local SNAPSHOT_KEY = "sleep_screen_snapshot"

if lfs.attributes(FontList.fontdir .. "/" .. IT .. "Regular.ttf", "mode") ~= "file" then
    logger.warn("2-sleep-screen: Inter Tight not found, skipping")
    return
end

local INK = Blitbuffer.COLOR_BLACK
local MUTED = Blitbuffer.COLOR_GRAY_4
local TRACK = Blitbuffer.COLOR_LIGHT_GRAY

local function face(weight, size)
    return Font:getFace(IT .. weight .. ".ttf", size)
end

local function text(str, weight, size, color, max_width)
    return TextWidget:new{
        text = str,
        face = face(weight, size),
        fgcolor = color or INK,
        max_width = max_width,
        truncate_with_ellipsis = max_width ~= nil,
    }
end

local function bar(width, height, percentage)
    return ProgressWidget:new{
        width = width,
        height = height,
        percentage = math.max(0, math.min(1, percentage or 0)),
        margin_h = 0,
        margin_v = 0,
        radius = 0,
        bordersize = 0,
        bgcolor = TRACK,
        fillcolor = INK,
    }
end

-- One row with a left and a right part, spanning `width`.
local function spread(width, left, right)
    local h = math.max(left:getSize().h, right:getSize().h)
    return OverlapGroup:new{
        dimen = Geom:new{ w = width, h = h },
        LeftContainer:new{ dimen = Geom:new{ w = width, h = h }, left },
        RightContainer:new{ dimen = Geom:new{ w = width, h = h }, right },
    }
end

local function stat(value, label, width)
    return VerticalGroup:new{
        align = "left",
        text(value, "ExtraBold", 30, INK, width),
        VerticalSpan:new{ width = Screen:scaleBySize(2) },
        text(label, "SemiBold", 11, MUTED, width),
    }
end

local function coverWidget(thumb, max_w, max_h)
    if not thumb then return end
    local w, h = thumb:getWidth(), thumb:getHeight()
    local scale = math.min(max_w / w, max_h / h)
    w, h = math.floor(w * scale), math.floor(h * scale)
    thumb = RenderImage:scaleBlitBuffer(thumb, w, h, true)
    return FrameContainer:new{
        margin = 0,
        padding = 0,
        bordersize = Screen:scaleBySize(1),
        color = Blitbuffer.COLOR_GRAY_9,
        ImageWidget:new{ image = thumb, width = w, height = h },
    }
end

local function formatDuration(seconds)
    local fmt = G_reader_settings:readSetting("duration_format", "classic")
    return datetime.secondsToClockDuration(fmt, seconds, false)
end

-- Everything the page shows, from an open book.
local function collect(ui)
    local props = ui.doc_props or {}
    local page = ui:getCurrentPage() or 1
    local toc = ui.toc
    local ch_total = toc and toc:getChapterPageCount(page)
    local stats = ui.statistics and ui.statistics:getStatsBookStatus() or {}
    local total = ui.document:getPageCount() or 1
    return {
        file = ui.document.file,
        title = props.display_title or props.title or "",
        authors = props.authors,
        series = props.series,
        series_index = props.series_index,
        page = page,
        total = total,
        chapter = toc and toc:getTocTitleByPage(page) or "",
        ch_total = ch_total,
        ch_current = ch_total and ((toc:getChapterPagesDone(page) or 0) + 1) or nil,
        days = stats.days and tostring(stats.days) or "–",
        time = stats.time and formatDuration(stats.time) or "–",
        pages = stats.pages and string.format("%s/%s", stats.pages, total) or "–",
    }
end

local function buildPage(d, thumb, width, with_message)
    local screen_h = Screen:getHeight()
    local pad = Screen:scaleBySize(34)
    local inner = width - 2 * pad
    local gap = function(px) return VerticalSpan:new{ width = Screen:scaleBySize(px) } end
    local total = math.max(1, d.total or 1)

    local content = VerticalGroup:new{ align = "left" }
    table.insert(content, gap(40))

    -- Cover with the book percentage beside it, bottom-aligned
    local cover = coverWidget(thumb, math.floor(inner * 0.58), math.floor(screen_h * 0.40))
    local pct_block = VerticalGroup:new{
        align = "left",
        text(string.format("%d%%", math.floor(d.page / total * 100 + 0.5)), "ExtraBold", 64),
        text(_("of the book"), "SemiBold", 13, MUTED),
        gap(4),
    }
    if cover then
        table.insert(content, HorizontalGroup:new{
            align = "bottom",
            cover,
            HorizontalSpan:new{ width = Screen:scaleBySize(24) },
            pct_block,
        })
    else
        table.insert(content, pct_block)
    end
    table.insert(content, gap(26))

    -- Title (without subtitle), author, series
    table.insert(content, TextBoxWidget:new{
        text = (d.title or ""):gsub("%s*:.*$", ""),
        face = face("ExtraBold", 30),
        width = inner,
        alignment = "left",
        line_height = 0,
    })
    local byline = {}
    if d.authors and d.authors ~= "" then
        table.insert(byline, (d.authors:gsub("\n", ", ")))
    end
    if d.series and d.series ~= "" then
        table.insert(byline, d.series .. (d.series_index and (" #" .. d.series_index) or ""))
    end
    if #byline > 0 then
        table.insert(content, gap(4))
        table.insert(content, text(table.concat(byline, "  ·  "), "Regular", 15, MUTED, inner))
    end
    table.insert(content, gap(18))

    -- Book progress, then chapter progress
    table.insert(content, bar(inner, Screen:scaleBySize(6), d.page / total))
    table.insert(content, gap(16))
    if (d.chapter and d.chapter ~= "") or d.ch_total then
        local ch_right = d.ch_total and string.format("%d / %d", d.ch_current, d.ch_total) or ""
        table.insert(content, spread(inner,
            text(d.chapter or "", "SemiBold", 14, INK, math.floor(inner * 0.7)),
            text(ch_right, "Medium", 14, MUTED)))
        table.insert(content, gap(6))
        if d.ch_total and d.ch_total > 0 then
            table.insert(content, bar(inner, Screen:scaleBySize(2), d.ch_current / d.ch_total))
        end
    end
    table.insert(content, gap(30))

    -- Reading statistics
    local col = math.floor(inner / 3)
    local function cell(w)
        return LeftContainer:new{ dimen = Geom:new{ w = col, h = w:getSize().h }, w }
    end
    table.insert(content, HorizontalGroup:new{
        align = "top",
        cell(stat(d.days, _("DAYS"), col)),
        cell(stat(d.time, _("TIME READ"), col)),
        cell(stat(d.pages, _("PAGES READ"), col)),
    })

    -- Sleep screen message, pinned to the bottom
    local message = with_message and G_reader_settings:readSetting("screensaver_message") or ""
    if message ~= "" then
        local msg = text(message, "Medium", 15, MUTED, inner)
        local filler = screen_h - content:getSize().h - msg:getSize().h - Screen:scaleBySize(40)
        if filler > 0 then
            table.insert(content, VerticalSpan:new{ width = filler })
            table.insert(content, msg)
            content:resetLayout() -- getSize() above cached the layout without these
        end
    end

    return HorizontalGroup:new{
        HorizontalSpan:new{ width = pad },
        content,
    }
end

-- In a book: the live page.
local function getStatusContent(self, width)
    local d = collect(self.ui)
    -- these three come from BookStatusWidget's own stats lookup
    d.days, d.time, d.pages = self:getStatDays(), self:getStatHours(), self:getStatReadPages()
    return buildPage(d, FileManagerBookInfo:getCoverImage(self.ui.document), width, self.readonly)
end

local function saveSnapshot(ui)
    if not (ui and ui.document) then return end
    local ok, d = pcall(collect, ui)
    if ok then
        G_reader_settings:saveSetting(SNAPSHOT_KEY, d)
    else
        logger.warn("2-sleep-screen: could not save snapshot:", d)
    end
end

local function usableSnapshot()
    local d = G_reader_settings:readSetting(SNAPSHOT_KEY)
    if type(d) ~= "table" or not d.file then return end
    if d.file ~= G_reader_settings:readSetting("lastfile") then return end
    if lfs.attributes(d.file, "mode") ~= "file" then return end
    return d
end

if not BookStatusWidget._sleep_screen_patched then
    BookStatusWidget._sleep_screen_patched = true

    -- Leaving a book: remember what the page showed.
    local orig_onClose = ReaderUI.onClose
    ReaderUI.onClose = function(self, ...)
        saveSnapshot(self)
        return orig_onClose(self, ...)
    end

    -- Sleeping from the library: keep "Book status" instead of the logo fallback.
    local orig_setup = Screensaver.setup
    Screensaver.setup = function(self, ...)
        local ret = orig_setup(self, ...)
        if self.ui and not self.ui.document
            and self.screensaver_type == "random_image"
            and G_reader_settings:readSetting(self.prefix .. "screensaver_type",
                G_reader_settings:readSetting("screensaver_type")) == "bookstatus"
            and usableSnapshot() then
            self.screensaver_type = "bookstatus"
        end
        return ret
    end

    -- Without an open book, build the page from the snapshot.
    local orig_init = BookStatusWidget.init
    BookStatusWidget.init = function(self)
        if self.ui and self.ui.document then
            return orig_init(self)
        end
        local d = usableSnapshot()
        local screen = Screen:getSize()
        self.covers_fullscreen = true
        self.dithered = true
        self[1] = FrameContainer:new{
            width = screen.w,
            height = screen.h,
            background = Blitbuffer.COLOR_WHITE,
            bordersize = 0,
            padding = 0,
            d and buildPage(d, FileManagerBookInfo:getCoverImage(nil, d.file), screen.w, true)
                or VerticalSpan:new{ width = 0 },
        }
    end
end

-- Project: Title installs its own book status functions whenever it loads;
-- ours are applied right after it, every time.
local function apply()
    BookStatusWidget.getStatusContent = getStatusContent
end

apply()
userpatch.registerPatchPluginFunc("projecttitle", apply)
