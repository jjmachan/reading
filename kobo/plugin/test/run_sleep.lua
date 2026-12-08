--[[
The sleep-time flow (sleepsync_sleep.lua) with a pretend Kobo around it:
a Device whose real sleep is a timer entry, and a Wi-Fi that comes up after a
delay, or never, or drops out. Syncthing is real.

    T=<work dir> PLUGIN=<repo dir> luajit run_sleep.lua <scenario>

Scenarios: sync, skip, wake, no_wifi, wifi_lost, unreachable
Prints PASS or FAIL with what was checked.
]]
local H = dofile(os.getenv("PLUGIN") .. "/test/harness.lua")
local UIManager, clock, settings = H.UIManager, H.clock, H.settings
local scenario = arg[1]

-- The Kobo: asleep on the sleep screen, real sleep scheduled 15 s out.
local Device = { screen_saver_mode = true, slept = false }
function Device.suspend(self) self.slept = true end
function Device:rescheduleSuspend(timeout)
    UIManager:unschedule(self.suspend)
    UIManager:scheduleIn(timeout or 15, self.suspend, self)
    self.rescheduled_with = timeout or 15
end
package.preload["device"] = function() return Device end

-- Wi-Fi: off (KOReader switches it off before telling plugins about sleep).
local NetworkMgr = { on = false, wifi_was_on = false, restoring = false }
function NetworkMgr:isWifiOn() return self.on end
function NetworkMgr:restoreWifiAsync() self.restoring = true end
function NetworkMgr:scheduleConnectivityCheck(callback)
    if scenario == "no_wifi" then return end -- never connects
    UIManager:scheduleIn(1, function()
        if not self.restoring then return end
        self.on, self.wifi_was_on = true, true
        settings.wifi_was_on = true
        callback()
    end)
end
function NetworkMgr:disableWifi() self.on, self.restoring = false, false end
package.preload["ui/network/manager"] = function() return NetworkMgr end

local ReaderUI = { instance = nil }
package.preload["apps/reader/readerui"] = function() return ReaderUI end

local Sleep = require("sleepsync_sleep")
local Engine = require("sleepsync_engine")
settings.sleepsync_at_sleep = true
Sleep.WIFI_TIMEOUT = 4
Sleep.CONNECT_TIMEOUT = 6
Sleep.SYNC_DEADLINE = 120

if scenario == "skip" then
    -- A good sync ten minutes ago and no book opened since.
    settings.sleepsync_last = { result = "ok", time = os.time() - 600, ts = "earlier" }
    Sleep.dirty = false
end

-- What KOReader does around the Suspend event: tell plugins, THEN schedule the real sleep.
Sleep:onSuspend()
Device:rescheduleSuspend()
Device.rescheduled_with = nil

local t0 = clock()
local function elapsed() return clock() - t0 end
if scenario == "wake" then
    UIManager:runUntil(function() return elapsed() > 3 end)
    -- Power button: KOReader cancels the sleep, leaves the sleep screen, tells plugins.
    UIManager:unschedule(Device.suspend)
    Device.screen_saver_mode = false
    Sleep:onResume()
elseif scenario == "wifi_lost" then
    UIManager:runUntil(function() return elapsed() > 3 end)
    NetworkMgr.on = false
end
UIManager:runUntil(function() return Sleep.active == nil and Engine.active == nil end)
local finished_after = elapsed()
local held_until_done = not Device.slept
UIManager:runUntil(function() return Device.slept or elapsed() > finished_after + 4 end)

local last = Engine.last or {}
local checks = {}
local function check(name, cond) checks[#checks + 1] = { name, cond and true or false } end
local expected = ({
    sync = "ok", wake = "cancelled", no_wifi = "no_wifi", wifi_lost = "wifi_lost", unreachable = "nixbox_unreachable",
})[scenario]

if scenario == "skip" then
    check("no run was started", Engine.last == nil)
    check("skip was counted", Sleep.skipped == 1)
    check("Wi-Fi stayed off", not NetworkMgr.on and not NetworkMgr.restoring)
    check("sleep was left on KOReader's own timer", UIManager:isScheduled(Device.suspend) or Device.slept)
else
    check("result is " .. expected, last.result == expected)
    check("logged as a sleep run", last.trigger == "sleep")
    check("the device stayed awake until the run ended", held_until_done)
    check("Wi-Fi is off afterwards", not NetworkMgr.on and not NetworkMgr.restoring)
    check("'Wi-Fi was on' is put back", NetworkMgr.wifi_was_on == false and settings.wifi_was_on == nil)
    check("standby lock released", UIManager.standby_locks == 0)
    check("Syncthing is stopped", not H.Daemon.isRunning())
    if scenario == "wake" then
        check("the device was not put back to sleep", not Device.slept and Device.rescheduled_with == nil)
    else
        check("the device went to sleep right after", Device.slept and Device.rescheduled_with == Sleep.RESLEEP_DELAY)
    end
end

local failed = 0
for _, c in ipairs(checks) do
    if not c[2] then failed = failed + 1 end
    print(string.format("      %s %s", c[2] and "ok  " or "FAIL", c[1]))
end
print(string.format("   %s (%s, %.1f s)", failed == 0 and "PASS" or "FAIL", tostring(last.result or "no run"), finished_after))
os.exit(failed == 0 and 0 or 1)
