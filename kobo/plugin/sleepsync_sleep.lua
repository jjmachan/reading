--[[
Sleep sync: run a sync when the Kobo is put to sleep, before it really sleeps.

What KOReader does on its own when you press the power button (v2026.07.1,
frontend/device/generic/device.lua, Device:onPowerEvent):

    1. shows the sleep screen
    2. turns Wi-Fi off
    3. saves settings, then sends the "Suspend" event to plugins   <- we are here
    4. schedules the real sleep (Device.suspend) 15 seconds later

Step 4 happens AFTER our handler returns, so the handler only takes a note and
the work starts on the next turn of KOReader's loop. There we take the scheduled
sleep off the timer, do the sync, and put it back when we are done.

KOReader has no official "wait, not yet" for sleep. Taking Device.suspend off
the timer is what KOReader itself does when you wake the device, so it is the
gentlest lever available, but it is an internal one.

Rules this file keeps:
  * Wi-Fi is off again before the real sleep is rescheduled. Kobos can hang if
    they go to sleep with Wi-Fi up.
  * Whatever goes wrong, a watchdog lets the device sleep.
  * Waking the device stops everything at once.
]]
local Device = require("device")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local socket = require("socket")

local Engine = require("sleepsync_engine")

local function now() return socket.gettime() end

local Sleep = {
    WIFI_TIMEOUT = 30,    -- seconds to get onto a known Wi-Fi network
    CONNECT_TIMEOUT = 30, -- seconds for the nixbox to answer after that
    SYNC_DEADLINE = 300,  -- seconds the sync itself may take
    SKIP_WINDOW = 3600,   -- no new sync if the last one was this recent and nothing changed
    RESLEEP_DELAY = 2,    -- seconds between "done" and the real sleep

    active = nil,   -- the sleep-time run in progress
    dirty = true,   -- something may have changed on this device since the last good sync
    skipped = 0,    -- sleeps skipped since the last run, for the log
}

function Sleep:enabled()
    return G_reader_settings:isTrue("sleepsync_at_sleep")
end

-- A book that is open, or was opened since the last good sync, means there is
-- a reading position (and maybe highlights) to send.
function Sleep:hasChanges()
    if self.dirty then return true end
    local ok, ReaderUI = pcall(require, "apps/reader/readerui")
    return ok and ReaderUI.instance ~= nil
end

function Sleep:shouldSkip()
    local last = G_reader_settings:readSetting("sleepsync_last")
    if not last or last.result ~= "ok" or not last.time then return false end
    if self:hasChanges() then return false end
    return os.time() - last.time < self.SKIP_WINDOW
end

-- Called from the plugin's Suspend handler.
function Sleep:onSuspend()
    -- A "Sync now" that is still running is stopped; if sleep sync is on, the
    -- run below picks its transfers up again.
    if Engine.active and not self.active then Engine:cancel("suspended") end
    if not self:enabled() or self.active then return end
    if self:shouldSkip() then
        self.skipped = self.skipped + 1
        logger.info("[SleepSync] skipped: synced recently and nothing changed")
        return
    end
    local run = { t0 = now(), phase = "waiting" }
    self.active = run
    UIManager:nextTick(function() self:begin(run) end)
end

function Sleep:begin(run)
    if self.active ~= run then return end
    if not Device.screen_saver_mode then
        -- Woken again before we even started.
        self.active = nil
        return
    end
    logger.info("[SleepSync] holding sleep back for a sync")
    UIManager:unschedule(Device.suspend)
    UIManager:preventStandby()
    run.held = true

    -- Turning Wi-Fi on makes KOReader remember "Wi-Fi was on"; keep the old
    -- answer so it can be put back.
    run.prev_wifi_was_on = NetworkMgr.wifi_was_on
    run.prev_wifi_setting = G_reader_settings:readSetting("wifi_was_on")

    run.watchdog = function()
        logger.warn("[SleepSync] watchdog fired")
        self:finish(run, "watchdog")
    end
    UIManager:scheduleIn(self.WIFI_TIMEOUT + self.SYNC_DEADLINE + 30, run.watchdog)

    -- KOReader's own quiet way of bringing Wi-Fi back (the one it uses after
    -- waking up): no pop-ups, known networks only.
    run.phase = "wifi"
    run.t_wifi = now()
    run.wifi_started = true
    NetworkMgr:restoreWifiAsync()
    NetworkMgr:scheduleConnectivityCheck(function() self:wifiUp(run) end)
    run.wifi_timeout = function()
        if self.active == run and run.phase == "wifi" then self:finish(run, "no_wifi") end
    end
    UIManager:scheduleIn(self.WIFI_TIMEOUT, run.wifi_timeout)
end

function Sleep:wifiUp(run)
    if self.active ~= run or run.phase ~= "wifi" then return end
    UIManager:unschedule(run.wifi_timeout)
    run.wifi_s = now() - run.t_wifi
    run.phase = "sync"

    -- If Wi-Fi goes away under us (closing the cover after pressing the button
    -- makes KOReader switch it off again), stop instead of waiting for a timeout.
    run.watch = function()
        if self.active ~= run then return end
        if not NetworkMgr:isWifiOn() then
            return self:finish(run, "wifi_lost")
        end
        UIManager:scheduleIn(1, run.watch)
    end
    UIManager:scheduleIn(1, run.watch)

    local started, err = Engine:start{
        trigger = "sleep",
        t0 = run.t0,
        wifi_s = run.wifi_s,
        deadline_s = self.SYNC_DEADLINE,
        connect_s = self.CONNECT_TIMEOUT,
        extra = { skipped_before = self.skipped },
        on_done = function(record) self:finish(run, record.result, true) end,
    }
    if not started then self:finish(run, "engine_failed", false, err) end
end

-- Called from the plugin's Resume handler: the device was woken.
function Sleep:onResume()
    local run = self.active
    if not run then return end
    run.resumed = true
    self:finish(run, "cancelled")
end

-- Every way out goes through here: stop the sync, Wi-Fi off, let the device sleep.
function Sleep:finish(run, result, logged, detail)
    if self.active ~= run then return end
    self.active = nil
    logger.info("[SleepSync] sleep-time run ends:", result)
    for _, task in ipairs({ run.watchdog, run.wifi_timeout, run.watch }) do
        if task then UIManager:unschedule(task) end
    end

    if Engine.active then
        Engine:cancel(result) -- stops Syncthing now and writes the log line
        logged = true
    end

    if run.wifi_started then
        -- Also ends a Wi-Fi restore that is still trying.
        NetworkMgr:disableWifi()
        NetworkMgr.wifi_was_on = run.prev_wifi_was_on
        if run.prev_wifi_setting == nil then
            G_reader_settings:delSetting("wifi_was_on")
        else
            G_reader_settings:saveSetting("wifi_was_on", run.prev_wifi_setting)
        end
    end

    if not logged then
        Engine:logOutcome{
            trigger = "sleep", result = result, detail = detail,
            t0 = run.t0, wifi_s = run.wifi_s or (run.t_wifi and now() - run.t_wifi),
            skipped_before = self.skipped,
        }
    end
    self.skipped = 0
    if result == "ok" then self.dirty = false end

    if run.held then
        UIManager:allowStandby()
        -- Put the real sleep back, unless the device was woken meanwhile.
        if Device.screen_saver_mode and not run.resumed then
            Device:rescheduleSuspend(self.RESLEEP_DELAY)
        end
    end
end

return Sleep
