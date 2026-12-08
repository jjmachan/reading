--[[
Sleep sync: keeps this Kobo in step with a home server through Syncthing.

Books come down into the Shelf, highlights go up. This file is only the part
you see (menu, messages, Wi-Fi). The sync itself is in sleepsync_engine.lua.

"Sync now" runs a sync from the menu. With "Sync when the Kobo goes to sleep"
switched on, one also runs each time the device is put to sleep
(sleepsync_sleep.lua).
]]
local ConfirmBox = require("ui/widget/confirmbox")
local Dispatcher = require("dispatcher")
local InfoMessage = require("ui/widget/infomessage")
local NetworkMgr = require("ui/network/manager")
local Notification = require("ui/widget/notification")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local socket = require("socket")
local util = require("util")
local _ = require("gettext")
local T = require("ffi/util").template

local Config = require("sleepsync_config")
local Daemon = require("sleepsync_daemon")
local Engine = require("sleepsync_engine")
local Sleep = require("sleepsync_sleep")

if not Daemon:available() then
    return { disabled = true }
end

local RESULTS = {
    ok = _("Synced with the nixbox."),
    nixbox_unreachable = _("The nixbox did not answer."),
    folder_not_shared = _("The nixbox is not sharing one of the folders."),
    timeout = _("The sync ran out of time. It continues next time."),
    cancelled = _("Sync cancelled."),
    daemon_failed = _("Syncthing could not start."),
    daemon_timeout = _("Syncthing did not start in time."),
    config_failed = _("Syncthing's setup could not be applied."),
}

local function describe(record)
    local text = RESULTS[record.result] or T(_("Sync failed: %1"), tostring(record.result))
    if record.detail then text = text .. "\n" .. tostring(record.detail) end
    if record.result == "ok" then
        text = text .. "\n" .. T(_("Sent %1, received %2, in %3 s."),
            util.getFriendlySize(record.sent_bytes or 0),
            util.getFriendlySize(record.recv_bytes or 0),
            record.total_s or "?")
    end
    return text
end

local SleepSync = WidgetContainer:extend{
    name = "syncthing",
    is_doc_only = false,
}

function SleepSync:init()
    self.ui.menu:registerToMainMenu(self)
    self:onDispatcherRegisterActions()
end

function SleepSync:onDispatcherRegisterActions()
    Dispatcher:registerAction("sleepsync_sync_now", {
        category = "none", event = "SleepSyncNow", title = _("Sleep sync: sync now"), general = true,
    })
end

function SleepSync:onSleepSyncNow()
    self:syncNow()
end

function SleepSync:syncNow()
    if Engine.active then
        UIManager:show(InfoMessage:new{ text = _("A sync is already running."), timeout = 2 })
        return
    end
    -- Remember how Wi-Fi was, so it can be put back afterwards.
    local wifi_was_on = NetworkMgr:isWifiOn()
    local wifi_was_on_setting = G_reader_settings:readSetting("wifi_was_on")
    local t0 = socket.gettime()

    -- runWhenOnline turns Wi-Fi on first if needed (asking, if KOReader is set to ask).
    NetworkMgr:runWhenOnline(function()
        UIManager:show(Notification:new{ text = _("Syncing with the nixbox…") })
        local last_note = socket.gettime()
        local started, err = Engine:start{
            trigger = "manual",
            t0 = t0,
            wifi_s = socket.gettime() - t0,
            deadline_s = 30 * 60, -- generous: the first load is about 1.1 GB
            connect_s = 30,
            on_progress = function(run)
                if socket.gettime() - last_note < 30 then return end
                last_note = socket.gettime()
                local items, bytes = 0, 0
                for _, info in pairs(run.folders) do
                    items = items + (info.need or 0) + (info.remote_need or 0)
                    bytes = bytes + (info.need_bytes or 0)
                end
                UIManager:show(Notification:new{
                    text = T(_("Syncing… %1 items left (%2)"), items, util.getFriendlySize(bytes)),
                })
            end,
            on_done = function(record)
                if record.result == "suspended" then return end -- the device is going to sleep
                if record.result == "ok" then Sleep.dirty = false end
                if not wifi_was_on then
                    NetworkMgr:disableWifi()
                    -- Turning Wi-Fi on made KOReader remember "Wi-Fi was on". Put that back too.
                    NetworkMgr.wifi_was_on = wifi_was_on_setting
                    G_reader_settings:saveSetting("wifi_was_on", wifi_was_on_setting or false)
                end
                UIManager:show(InfoMessage:new{
                    text = describe(record),
                    timeout = record.result == "ok" and 5 or nil,
                })
            end,
        }
        if not started then
            UIManager:show(InfoMessage:new{ text = T(_("Could not start the sync: %1"), tostring(err)) })
        end
    end)
end

-- The device is being put to sleep / was woken: see sleepsync_sleep.lua.
function SleepSync:onSuspend()
    Sleep:onSuspend()
end

function SleepSync:onResume()
    Sleep:onResume()
end

-- A book was opened: there will be a reading position to send.
function SleepSync:onReaderReady()
    Sleep.dirty = true
end

local function stopForExit()
    if Engine.active then Engine:cancel("cancelled") end
end
SleepSync.onExit = stopForExit
SleepSync.onPowerOff = stopForExit
SleepSync.onReboot = stopForExit

function SleepSync:lastText()
    local last = G_reader_settings:readSetting("sleepsync_last")
    if not last then return _("Last sync: never") end
    local when = tostring(last.ts or "?"):gsub("T", " "):sub(1, 16)
    if last.result == "ok" then return T(_("Last sync: %1"), when) end
    return T(_("Last sync failed: %1 (%2)"), when, tostring(last.result))
end

function SleepSync:setupHighlights()
    if G_reader_settings:readSetting("document_metadata_folder") == "hash" then
        UIManager:show(InfoMessage:new{
            text = _("Highlights are already kept in one central place. To change this, use KOReader's own setting: Settings → Document → Book metadata location."),
        })
        return
    end
    UIManager:show(ConfirmBox:new{
        text = _("Keep highlights and reading positions in one central place, matched to each book by its contents?\n\nSleep sync sends that place to the nixbox. Existing highlights move over the next time each book is opened."),
        ok_text = _("Switch"),
        ok_callback = function()
            G_reader_settings:saveSetting("document_metadata_folder", "hash")
            UIManager:show(InfoMessage:new{ text = _("Done. Highlights are now kept centrally."), timeout = 3 })
        end,
    })
end

function SleepSync:setupShelf()
    if G_reader_settings:readSetting("home_dir") == Config.shelf_dir then
        local previous = G_reader_settings:readSetting("sleepsync_previous_home_dir") or "/mnt/onboard"
        G_reader_settings:saveSetting("home_dir", previous)
        UIManager:show(InfoMessage:new{ text = T(_("Home folder set back to %1."), previous), timeout = 3 })
        return
    end
    os.execute('mkdir -p "' .. Config.shelf_dir .. '"')
    G_reader_settings:saveSetting("sleepsync_previous_home_dir", G_reader_settings:readSetting("home_dir"))
    G_reader_settings:saveSetting("home_dir", Config.shelf_dir)
    UIManager:show(InfoMessage:new{
        text = T(_("The Shelf (%1) is now the home folder. Tap the home icon in the file browser to go there."), Config.shelf_dir),
    })
end

function SleepSync:addToMainMenu(menu_items)
    menu_items.syncthing = {
        text = _("Sleep sync"),
        sorting_hint = "network",
        sub_item_table = {
            {
                text_func = function() return Engine.active and _("Syncing…") or _("Sync now") end,
                enabled_func = function() return Engine.active == nil end,
                callback = function() self:syncNow() end,
            },
            {
                text_func = function() return self:lastText() end,
                enabled_func = function() return false end,
            },
            {
                text = _("Sync when the Kobo goes to sleep"),
                checked_func = function() return Sleep:enabled() end,
                callback = function()
                    G_reader_settings:saveSetting("sleepsync_at_sleep", not Sleep:enabled())
                end,
                separator = true,
            },
            {
                text = _("Keep highlights in one central place"),
                checked_func = function()
                    return G_reader_settings:readSetting("document_metadata_folder") == "hash"
                end,
                callback = function() self:setupHighlights() end,
            },
            {
                text = _("Use the Shelf as the home folder"),
                checked_func = function()
                    return G_reader_settings:readSetting("home_dir") == Config.shelf_dir
                end,
                callback = function() self:setupShelf() end,
            },
        },
    }
end

return SleepSync
