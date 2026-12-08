--[[
One sync run, from "start Syncthing" to "Syncthing stopped", as a small state
machine driven by a timer:

    api -> config -> scan -> connect -> sync -> stopping -> (done)

The run lives in this module, not in the plugin object, because KOReader
creates a new plugin object every time you move between the file browser and
a book, and a run must survive that.

"Done" means BOTH directions are settled, for every folder:
  * this device needs nothing more (local state idle, needTotalItems == 0), and
  * the other device has confirmed it holds everything this device has
    (remoteState == "valid", needItems == 0, needDeletes == 0).
The second half is what tells us the highlights really arrived.
]]
local PluginShare = require("pluginshare")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local socket = require("socket")

local Api = require("sleepsync_api")
local Config = require("sleepsync_config")
local Daemon = require("sleepsync_daemon")
local SyncLog = require("sleepsync_log")

local function now() return socket.gettime() end
local function round1(x) return x and math.floor(x * 10 + 0.5) / 10 or nil end

local Engine = {
    active = nil, -- the run in progress, if any
    last = nil,   -- the record of the last finished run (this session)
}
Engine._tick = function() Engine:tick() end

--[[ opts:
    trigger          "manual" | "sleep"
    t0               when the whole operation began (before Wi-Fi), default now
    wifi_s           seconds spent getting on Wi-Fi, if the caller did that
    deadline_s       give up after this many seconds (default 300)
    connect_s        give up if the other device is not reached in this many seconds (default 30)
    on_progress(run) called every couple of seconds while syncing
    on_done(record)  called once, after Syncthing has stopped
]]
function Engine:start(opts)
    if self.active then return false, "already running" end
    if not Daemon:available() then return false, "Syncthing program not found" end
    local run = {
        trigger = opts.trigger or "manual",
        t0 = opts.t0 or now(),
        wifi_s = opts.wifi_s,
        connect_timeout = opts.connect_s or 30,
        on_progress = opts.on_progress,
        on_done = opts.on_done,
        extra = opts.extra, -- extra fields for this run's log line
        stable = 0,
        folders = {},
    }
    run.deadline = now() + (opts.deadline_s or 300)
    self.active = run
    -- Keep the idle timer from putting the device to sleep under a long sync.
    run.prev_pause = PluginShare.pause_auto_suspend
    PluginShare.pause_auto_suspend = true

    run.started_daemon = not Daemon:isRunning()
    run.t_daemon = now()
    if run.started_daemon and not Daemon:start() then
        self:finish("daemon_failed")
        return true
    end
    run.phase = "api"
    UIManager:scheduleIn(0.5, self._tick)
    return true
end

-- Make Syncthing's folders match sleepsync_config, and find the other device.
function Engine:ensureConfig(run)
    local status, err = Api:request("GET", "/rest/system/status", nil, 5)
    if not status then return nil, "status: " .. tostring(err) end
    local devices = Api:request("GET", "/rest/config/devices", nil, 5)
    if not devices then return nil, "devices" end
    local peer, peer_cfg
    for _, d in ipairs(devices) do
        if d.deviceID ~= status.myID then peer, peer_cfg = d.deviceID, d break end
    end
    if not peer then return nil, "no other device is paired" end
    -- One connection to the other device, not several. With the default,
    -- Syncthing opens a second one a few seconds in, and that second
    -- connection makes shutdown wait a full 10 seconds.
    if peer_cfg.numConnections ~= 1 then
        Api:request("PATCH", "/rest/config/devices/" .. peer, { numConnections = 1 }, 5)
    end

    local folders = Api:request("GET", "/rest/config/folders", nil, 5)
    if not folders then return nil, "folders" end
    local have = {}
    for _, f in ipairs(folders) do have[f.id] = f end

    -- Drop every folder that is not on our list: Syncthing's own "default"
    -- one, or a share left over from an earlier setup. Each would be checked
    -- on every run, and one the other device no longer offers ends the run
    -- with folder_not_shared. This removes the folder's settings in
    -- Syncthing, never its files.
    local wanted = {}
    for _, want in ipairs(Config.folders) do wanted[want.id] = true end
    for id in pairs(have) do
        if not wanted[id] then
            if Api:request("DELETE", "/rest/config/folders/" .. id, nil, 10) then
                have[id] = nil
                run.removed = run.removed or {}
                table.insert(run.removed, id)
                logger.info("[SleepSync] dropped a share that is not on the list:", id)
            end
        end
    end

    for _, want in ipairs(Config.folders) do
        local cur = have[want.id]
        if not cur or cur.path ~= want.path or cur.type ~= want.type then
            os.execute('mkdir -p "' .. want.path .. '"')
            local body = {
                id = want.id, label = want.label, path = want.path, type = want.type,
                devices = { { deviceID = status.myID }, { deviceID = peer } },
            }
            for k, v in pairs(Config.folder_settings) do body[k] = v end
            local ok, e = Api:request("PUT", "/rest/config/folders/" .. want.id, body, 10)
            if not ok then return nil, "folder " .. want.id .. ": " .. tostring(e) end
            have[want.id] = body
        end
    end

    run.peer = peer
    run.folder_ids, run.send_ids = {}, {}
    for id, f in pairs(have) do
        if not f.paused then
            table.insert(run.folder_ids, id)
            if f.type ~= "receiveonly" then table.insert(run.send_ids, id) end
        end
    end
    table.sort(run.folder_ids)
    table.sort(run.send_ids)

    -- Retry a failed connection after 5 s, not the default 60.
    local options = Api:request("GET", "/rest/config/options", nil, 5)
    if options and options.reconnectionIntervalS ~= 5 then
        Api:request("PATCH", "/rest/config/options", { reconnectionIntervalS = 5 }, 5)
    end
    return true
end

local function folderState(id, peer)
    local st = Api:request("GET", "/rest/db/status?folder=" .. id, nil, 5)
    local comp = Api:request("GET", "/rest/db/completion?folder=" .. id .. "&device=" .. peer, nil, 5)
    if not st or not comp then return false, { error = "no answer" } end
    local info = {
        state = st.state,
        need = st.needTotalItems or 0,
        need_bytes = st.needBytes or 0,
        remote = comp.remoteState,
        remote_need = (comp.needItems or 0) + (comp.needDeletes or 0),
    }
    local done = info.state == "idle" and info.need == 0
        and info.remote == "valid" and info.remote_need == 0
    return done, info
end

function Engine:tick()
    local run = self.active
    if not run then return end
    if run.phase ~= "stopping" and now() > run.deadline then
        return self:finish("timeout")
    end
    local next_in = 0.5

    if run.phase == "api" then
        -- Wait for Syncthing to answer on its local API.
        if not run.started_daemon and not Daemon:isRunning() then
            -- It was running when this run began but has gone away: start our own.
            run.started_daemon = true
            run.t_daemon = now()
            if not Daemon:start() then return self:finish("daemon_failed") end
        end
        if not Api.key then Api:loadKey(Daemon.config_xml) end
        if Api.key and Api:request("GET", "/rest/system/ping", nil, 2) then
            run.daemon_s = now() - run.t_daemon
            run.phase = "config"
            next_in = 0.1
        elseif now() - run.t_daemon > 90 then
            return self:finish("daemon_timeout")
        end

    elseif run.phase == "config" then
        local ok, err = self:ensureConfig(run)
        if not ok then return self:finish("config_failed", err) end
        run.phase = "scan"
        next_in = 0.1

    elseif run.phase == "scan" then
        -- Ask for a scan of everything we send. The call returns when the scan
        -- is finished, so after this the new highlights are known to Syncthing
        -- and "the other side needs nothing" cannot be true by accident.
        local t_scan = now()
        for _, id in ipairs(run.send_ids) do
            Api:request("POST", "/rest/db/scan?folder=" .. id, nil, 60)
        end
        run.scan_s = now() - t_scan
        run.t_connect = now()
        run.phase = "connect"
        next_in = 0.1

    elseif run.phase == "connect" then
        local c = Api:request("GET", "/rest/system/connections", nil, 5)
        local pc = c and c.connections and c.connections[run.peer]
        if pc and pc.connected then
            run.connect_s = now() - run.t_connect
            run.t_sync = now()
            run.phase = "sync"
        elseif now() - run.t_connect > run.connect_timeout then
            return self:finish("nixbox_unreachable")
        end

    elseif run.phase == "sync" then
        local all_done, not_shared = true, nil
        for _, id in ipairs(run.folder_ids) do
            local done, info = folderState(id, run.peer)
            run.folders[id] = info
            if not done then all_done = false end
            if info.remote == "notSharing" then not_shared = id end
        end
        -- The other device does not have this folder: waiting will not help.
        run.not_shared = not_shared and (run.not_shared or 0) + 1 or 0
        if run.not_shared >= 3 then return self:finish("folder_not_shared", not_shared) end
        -- Require two quiet checks in a row: right after connecting, the other
        -- side's list of new books may not have arrived yet.
        run.stable = all_done and run.stable + 1 or 0
        if run.stable >= 2 then return self:finish("ok") end
        if run.on_progress then pcall(run.on_progress, run) end
        next_in = 2

    elseif run.phase == "stopping" then
        if not Daemon:isRunning() then return self:finalize() end
        if now() - run.t_stop > 10 then
            Daemon:kill()
            return self:finalize()
        end
    end

    UIManager:scheduleIn(next_in, self._tick)
end

-- End the run with a result, then stop Syncthing if this run started it.
function Engine:finish(result, detail)
    local run = self.active
    if not run or run.phase == "stopping" then return end
    run.result, run.detail = result, detail
    if run.t_sync and not run.sync_s then run.sync_s = now() - run.t_sync end
    if Api.key and run.peer then
        local c = Api:request("GET", "/rest/system/connections", nil, 3)
        local pc = c and c.connections and c.connections[run.peer]
        if pc then
            run.sent_bytes, run.recv_bytes = pc.outBytesTotal, pc.inBytesTotal
        end
    end
    if run.started_daemon and result ~= "daemon_failed" then
        Api:request("POST", "/rest/system/shutdown", nil, 3)
        run.phase = "stopping"
        run.t_stop = now()
        UIManager:scheduleIn(0.5, self._tick)
    else
        self:finalize()
    end
end

-- Stop right now (the device is going to sleep, or KOReader is closing).
function Engine:cancel(reason)
    local run = self.active
    if not run then return end
    UIManager:unschedule(self._tick)
    run.result = run.result or reason or "cancelled"
    if run.t_sync and not run.sync_s then run.sync_s = now() - run.t_sync end
    if run.started_daemon then Daemon:kill() end
    self:finalize()
end

function Engine:finalize()
    local run = self.active
    if not run then return end
    self.active = nil
    UIManager:unschedule(self._tick)
    PluginShare.pause_auto_suspend = run.prev_pause
    local record = {
        ts = os.date("%Y-%m-%dT%H:%M:%S"),
        trigger = run.trigger,
        result = run.result,
        detail = run.detail,
        wifi_s = round1(run.wifi_s),
        daemon_s = round1(run.daemon_s),
        scan_s = round1(run.scan_s),
        connect_s = round1(run.connect_s),
        sync_s = round1(run.sync_s),
        stop_s = round1(run.t_stop and (now() - run.t_stop)),
        total_s = round1(now() - run.t0),
        sent_bytes = run.sent_bytes,
        recv_bytes = run.recv_bytes,
        folders = run.folders,
        removed = run.removed, -- shares dropped because they are not on the list
    }
    for k, v in pairs(run.extra or {}) do record[k] = v end
    self:writeRecord(record)
    if run.on_done then pcall(run.on_done, record) end
end

-- Append a finished run to the sync log and remember it as the last result.
function Engine:writeRecord(record)
    record.ts = record.ts or os.date("%Y-%m-%dT%H:%M:%S")
    self.last = record
    SyncLog:append(record)
    -- Remembered across restarts, for the menu, the skip rule and the sleep screen.
    if G_reader_settings then -- luacheck: ignore
        G_reader_settings:saveSetting("sleepsync_last",
            { ts = record.ts, time = os.time(), result = record.result })
    end
    logger.info("[SleepSync] run finished:", record.trigger, record.result, record.detail or "")
end

-- A run that ended before Syncthing was started (no Wi-Fi, for example).
function Engine:logOutcome(fields)
    local record = {}
    for k, v in pairs(fields) do record[k] = v end
    if record.t0 then
        record.total_s = round1(now() - record.t0)
        record.t0 = nil
    end
    record.wifi_s = round1(record.wifi_s)
    self:writeRecord(record)
    return record
end

return Engine
