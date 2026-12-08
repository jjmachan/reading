--[[
Emulator only (never copy this to the Kobo).

Drives KOReader through a fixed scenario and saves a PNG of the screen at each step:
library -> open the test book -> next page -> back to the library -> open and close again.
Screenshots go to $KO_SHOTS (default /out), then KOReader quits.
--]]

local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local Screen = require("device").screen
local logger = require("logger")

-- The Kobo's settings say the statistics database exists, but the emulator starts
-- without one: let the Reading statistics plugin create a fresh database.
local lfs = require("libs/libkoreader-lfs")
local DataStorage = require("datastorage")
local stats = G_reader_settings:readSetting("statistics")
if type(stats) == "table" and lfs.attributes(DataStorage:getSettingsDir() .. "/statistics.sqlite3", "mode") ~= "file" then
    stats.convert_to_db = nil
end

local OUT = os.getenv("KO_SHOTS") or "/out"
local BOOK = os.getenv("KO_TEST_BOOK") or "/mnt/onboard/Books/Walden.epub"

local function shot(name)
    Screen:shot(OUT .. "/" .. name .. ".png")
    logger.info("emu-driver: saved", name)
end

-- Same path as the power button: Screensaver:setup() then :show()
local function sleep()
    local Screensaver = require("ui/screensaver")
    Screensaver:setup()
    Screensaver:show()
end

local function wake()
    require("ui/screensaver"):close()
end

local function reader()
    return require("apps/reader/readerui").instance
end

local function openBook()
    require("apps/reader/readerui"):showReader(BOOK)
end

local function backToLibrary()
    local r = reader()
    if r then r:onHome() end
end

-- Demo library only: a few days of believable reading history for the open book,
-- so the status bar and sleep screen show real-looking numbers.
local function seedReadingHistory()
    local r = reader()
    local st = r and r.statistics
    if not (st and st.id_curr_book) then
        logger.warn("emu-driver: no statistics for the open book")
        return
    end
    local SQ3 = require("lua-ljsqlite3/init")
    local conn = SQ3.open(DataStorage:getSettingsDir() .. "/statistics.sqlite3")
    -- every page before the current one, read over the previous four days
    local total = r.document:getPageCount()
    local read = r:getCurrentPage() - 1
    local per_day = math.ceil(read / 4)
    local stmt = conn:prepare("INSERT OR IGNORE INTO page_stat_data VALUES (?, ?, ?, ?, ?);")
    local now = os.time()
    for page = 1, read do
        local day = 4 - math.floor((page - 1) / per_day)
        stmt:reset():bind(st.id_curr_book, page, now - day * 86400 + page * 70, 62, total):step()
    end
    stmt:close()
    conn:close()
    st.avg_time = 62
end

local function gotoChapter(title)
    local r = reader()
    r.toc:fillToc()
    for _, entry in ipairs(r.toc.toc or {}) do
        if entry.title == title then
            r:handleEvent(Event:new("GotoPage", entry.page))
            return
        end
    end
    logger.warn("emu-driver: chapter not found:", title)
end

-- KO_SCENARIO=readme: the three README screenshots from the demo library.
local readme_steps = {
    -- Project: Title extracts covers in the background on first view
    { 20, function() require("apps/filemanager/filemanager").instance:onRefresh() end },
    { 4, openBook },
    { 6, function() gotoChapter("Where I Lived, and What I Lived For") end },
    { 2, seedReadingHistory },
    { 1, function() reader():handleEvent(Event:new("UpdateFooter", true, true)) end },
    { 4, function() shot("readme-reading") end },
    { 1, sleep },
    { 4, function() shot("readme-sleep") end },
    { 1, wake },
    -- back in the library, Walden now shows its progress too
    { 1, backToLibrary },
    { 8, function() shot("readme-library") end },
    { 1, function() UIManager:quit() end },
}

local steps = {
    { 4, function() shot("01-library") end },
    { 1, openBook },
    { 6, function() shot("02-reading") end },
    { 1, function() reader():handleEvent(Event:new("GotoViewRel", 1)) end },
    { 3, function() shot("03-reading-next-page") end },
    { 1, sleep },
    { 3, function() shot("03b-sleep-screen-in-book") end },
    { 1, wake },
    { 1, backToLibrary },
    { 5, function() shot("04-library-after-1-round-trip") end },
    { 1, sleep },
    { 3, function() shot("04b-sleep-screen-in-library") end },
    { 1, wake },
    { 1, openBook },
    { 5, backToLibrary },
    { 5, function() shot("05-library-after-2-round-trips") end },
    { 1, function() UIManager:quit() end },
}

-- KO_SCENARIO=shelf: a flat Shelf of real books, most recently read first.
local function fileManager()
    return require("apps/filemanager/filemanager").instance
end
local shelf_steps = {
    -- Project: Title extracts covers in the background on first view
    { 30, function() fileManager():onRefresh() end },
    { 5, function() shot("shelf-1-first-page") end },
    { 1, function() fileManager().file_chooser:onNextPage() end },
    { 12, function() fileManager():onRefresh() end },
    { 4, function() shot("shelf-2-second-page") end },
    -- open one book and come back: it should now lead the first page
    { 1, openBook },
    { 8, backToLibrary },
    { 6, function() shot("shelf-3-after-reading-a-book") end },
    { 1, function() UIManager:quit() end },
}

if os.getenv("KO_SCENARIO") == "readme" then
    steps = readme_steps
elseif os.getenv("KO_SCENARIO") == "shelf" then
    steps = shelf_steps
end

local function run(i)
    local step = steps[i]
    if not step then return end
    UIManager:scheduleIn(step[1], function()
        local ok, err = pcall(step[2])
        if not ok then logger.warn("emu-driver: step", i, "failed:", err) end
        run(i + 1)
    end)
end

run(1)
