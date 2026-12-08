local map = {}
local RF = {}
function RF.updateFooterTextGenerator() return map end
package.preload["userpatch"] = function() return { getUpValue = function(f, n) return map end } end
package.preload["logger"] = function() return { warn = print } end
package.preload["datetime"] = function() return { secondsToHour = function() return "10:42" end } end
package.preload["device"] = function() return { screen = { scaleBySize = function(_, x) return x * 2 end, getWidth = function() return 1264 end } } end
package.preload["ui/widget/textwidget"] = function()
  local T = {}; T.__index = T
  function T:new(o) return setmetatable(o, T) end
  function T:getSize() return { w = #self.text * 20 } end
  function T:free() end
  return T
end
package.preload["apps/reader/modules/readerfooter"] = function() return RF end
G_reader_settings = { isTrue = function() return false end }
dofile("patches/2-spread-statusbar.lua")
local text = "word "
local doc = { file = "a.epub", getPageXPointer = function(_, p) return "xp" .. p end, getPageCount = function() return 300 end,
  getTextFromXPointers = function() return text:rep(250) end, getTotalPagesLeft = function() return 100 end }
local footer = {
  pageno = 87, horizontal_margin = 20, _saved_screen_width = 1264, footer_text_face = {},
  settings = { disable_progress_bar = false, progress_bar_position = "above", align = "center", progress_margin_width = 10, text_font_bold = false },
  view = { view_mode = "page" },
  ui = { rolling = true, document = doc, statistics = { avg_time = 61, settings = { is_enabled = true } },
         toc = { getChapterPagesLeft = function() return 8 end } },
  getChapterProgress = function() return "12 ⁄⁄ 31" end,
}
local out = map.chapter_progress(footer)
print("[" .. out .. "]", "len*20=" .. #out * 20, "max=" .. (1264 - 40))
footer.ui.statistics = nil
print("[" .. map.chapter_progress(footer) .. "]")
