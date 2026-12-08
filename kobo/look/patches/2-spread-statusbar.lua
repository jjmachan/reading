--[[
"Spread" status bar for the reader.

Replaces the "Current page in chapter" status bar item with one line laid out as:

    (12/31)          8 min left · 248 wpm          10:42

- left:   page in the current chapter / pages in the chapter
- middle: time to finish the chapter and your reading speed (words per minute).
          Both come from the Reading statistics plugin's average time per page,
          so they appear once it has some reading history for the book.
          Words per minute = average words per page (counted on the pages you
          turn) / average seconds per page * 60. Reflowable books only (EPUB etc.).
- right:  the clock

Turn on only "Current page in chapter" in the status bar items; this item
draws everything else itself.
To undo: delete this file and restart KOReader.
--]]

local userpatch = require("userpatch")
local logger = require("logger")
local datetime = require("datetime")
local Screen = require("device").screen
local TextWidget = require("ui/widget/textwidget")
local ReaderFooter = require("apps/reader/modules/readerfooter")

local map = userpatch.getUpValue(ReaderFooter.updateFooterTextGenerator, "footerTextGeneratorMap")
if type(map) ~= "table" then
    logger.warn("2-spread-statusbar: footerTextGeneratorMap not found, skipping")
    return
end

local SEP = " · "

local function avgSecondsPerPage(footer)
    local stats = footer.ui.statistics
    local avg = stats and stats.settings and stats.settings.is_enabled and stats.avg_time
    if avg and avg == avg and avg > 0 then -- avg == avg filters out NaN
        return avg
    end
end

local function chapterPages(footer)
    local ok, s = pcall(footer.getChapterProgress, footer)
    if not ok or type(s) ~= "string" then return nil end
    local current, total = s:match("(%d+)%D+(%d+)")
    if not current then return nil end
    return "(" .. current .. "/" .. total .. ")"
end

local function timeLeftInChapter(footer)
    local avg = avgSecondsPerPage(footer)
    if not avg then return nil end
    local left = footer.ui.toc:getChapterPagesLeft(footer.pageno, true)
        or footer.ui.document:getTotalPagesLeft(footer.pageno)
    if not left then return nil end
    if left <= 0 then return "last page" end
    local mins = math.ceil(left * avg / 60)
    if mins < 60 then
        return mins .. " min left"
    end
    return string.format("%d h %d min left", math.floor(mins / 60), mins % 60)
end

-- Words per page, counted once per page and averaged over the pages seen in this book.
local words = { file = nil, pages = {}, sum = 0, n = 0 }

local function countWordsOnPage(footer, pageno)
    local doc = footer.ui.document
    if not footer.ui.rolling or not doc.getPageXPointer then return end
    if footer.view and footer.view.view_mode ~= "page" then return end
    if words.file ~= doc.file then
        words = { file = doc.file, pages = {}, sum = 0, n = 0 }
    end
    if words.pages[pageno] then return end
    local ok, count = pcall(function()
        if pageno >= doc:getPageCount() then return nil end
        local xp0 = doc:getPageXPointer(pageno)
        local xp1 = doc:getPageXPointer(pageno + 1)
        if not xp0 or not xp1 then return nil end
        local res = doc:getTextFromXPointers(xp0, xp1)
        local text = type(res) == "table" and res.text or res
        if type(text) ~= "string" then return nil end
        local n = 0
        for _ in text:gmatch("%S+") do n = n + 1 end
        return n
    end)
    if ok and count and count > 20 then -- skip near-empty pages (titles, images)
        words.pages[pageno] = count
        words.sum = words.sum + count
        words.n = words.n + 1
    end
end

local function wordsPerMinute(footer)
    local avg = avgSecondsPerPage(footer)
    if not avg then return nil end
    countWordsOnPage(footer, footer.pageno)
    if words.n == 0 then return nil end
    local wpm = math.floor((words.sum / words.n) / avg * 60 + 0.5)
    if wpm <= 0 then return nil end
    return wpm .. " wpm"
end

local function textWidth(footer, text)
    if text == "" then return 0 end
    local tw = TextWidget:new{
        text = text,
        face = footer.footer_text_face,
        bold = footer.settings.text_font_bold,
    }
    local w = tw:getSize().w
    tw:free()
    return w
end

map.chapter_progress = function(footer)
    local left = chapterPages(footer) or ""
    local middle_parts = {}
    local t = timeLeftInChapter(footer)
    if t then table.insert(middle_parts, t) end
    local w = wordsPerMinute(footer)
    if w then table.insert(middle_parts, w) end
    local middle = table.concat(middle_parts, SEP)
    local right = datetime.secondsToHour(os.time(), G_reader_settings:isTrue("twelve_hour_clock"))

    -- Same usable width as KOReader's own dynamic filler.
    local margin = footer.horizontal_margin
    if not footer.settings.disable_progress_bar
        and footer.settings.progress_bar_position ~= "alongside"
        and footer.settings.align == "center" then
        margin = Screen:scaleBySize(footer.settings.progress_margin_width)
    end
    local max_w = math.floor((footer._saved_screen_width or Screen:getWidth()) - 2 * margin)

    local wl, wm, wr = textWidth(footer, left), textWidth(footer, middle), textWidth(footer, right)
    local ws = textWidth(footer, " ")
    local free = max_w - wl - wm - wr
    if ws <= 0 or free < 4 * ws then
        local parts = {}
        for _, p in ipairs({ left, middle, right }) do
            if p ~= "" then table.insert(parts, p) end
        end
        return table.concat(parts, SEP)
    end
    local total_spaces = math.floor(free / ws)
    -- Centre the middle block on the screen, as far as the left block allows.
    local gap1 = math.floor((max_w / 2 - wm / 2 - wl) / ws)
    gap1 = math.max(1, math.min(gap1, total_spaces - 1))
    local gap2 = total_spaces - gap1
    return left .. (" "):rep(gap1) .. middle .. (" "):rep(gap2) .. right
end
