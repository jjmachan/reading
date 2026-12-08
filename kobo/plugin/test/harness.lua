--[[
Runs the plugin's modules outside KOReader, against a local Syncthing.

KOReader's own modules are replaced with small stand-ins, HTTP goes through
curl, and "the Syncthing on the Kobo" is a local instance that engine-test.sh
sets up. Used by run_engine.lua and run_sleep.lua:

    local H = dofile(os.getenv("PLUGIN") .. "/test/harness.lua")
]]
local T, PLUGIN = os.getenv("T"), os.getenv("PLUGIN")
package.path = PLUGIN .. "/?.lua;" .. package.path

local H = { T = T }

function H.clock()
    local p = io.popen("perl -MTime::HiRes=time -e 'printf \"%.2f\", time'")
    local v = tonumber(p:read("*a"))
    p:close()
    return v
end
local clock = H.clock

-- A minimal JSON codec, enough for Syncthing's replies and our log lines.
local JSON = {}
do
    local function skip(s, i) return s:find("%S", i) or #s + 1 end
    local parse
    local function parse_string(s, i)
        local out, j = {}, i + 1
        while true do
            local c = s:sub(j, j)
            if c == "" then error("unterminated string") end
            if c == '"' then return table.concat(out), j + 1 end
            if c == "\\" then
                local e = s:sub(j + 1, j + 1)
                local map = { n = "\n", t = "\t", r = "\r", b = "\b", f = "\f" }
                if e == "u" then out[#out + 1] = "?" j = j + 6
                else out[#out + 1] = map[e] or e j = j + 2 end
            else out[#out + 1] = c j = j + 1 end
        end
    end
    parse = function(s, i)
        i = skip(s, i)
        local c = s:sub(i, i)
        if c == "{" then
            local obj = {}
            i = skip(s, i + 1)
            if s:sub(i, i) == "}" then return obj, i + 1 end
            while true do
                local key
                key, i = parse_string(s, skip(s, i))
                i = skip(s, i)
                obj[key], i = parse(s, i + 1) -- skips the colon
                i = skip(s, i)
                if s:sub(i, i) == "}" then return obj, i + 1 end
                i = i + 1 -- comma
            end
        elseif c == "[" then
            local arr = {}
            i = skip(s, i + 1)
            if s:sub(i, i) == "]" then return arr, i + 1 end
            while true do
                arr[#arr + 1], i = parse(s, i)
                i = skip(s, i)
                if s:sub(i, i) == "]" then return arr, i + 1 end
                i = i + 1
            end
        elseif c == '"' then return parse_string(s, i)
        elseif s:sub(i, i + 3) == "true" then return true, i + 4
        elseif s:sub(i, i + 4) == "false" then return false, i + 5
        elseif s:sub(i, i + 3) == "null" then return nil, i + 4
        else
            local num = s:match("^-?[%d%.eE+-]+", i)
            return tonumber(num), i + #num
        end
    end
    function JSON.decode(s) return (parse(s, 1)) end
    function JSON.encode(v)
        local t = type(v)
        if t == "table" then
            local parts = {}
            if #v > 0 then
                for _, x in ipairs(v) do parts[#parts + 1] = JSON.encode(x) end
                return "[" .. table.concat(parts, ",") .. "]"
            end
            local keys = {}
            for k in pairs(v) do keys[#keys + 1] = k end
            table.sort(keys)
            for _, k in ipairs(keys) do parts[#parts + 1] = string.format("%q:%s", k, JSON.encode(v[k])) end
            return "{" .. table.concat(parts, ",") .. "}"
        elseif t == "string" then return '"' .. v:gsub('[\\"]', "\\%0"):gsub("\n", "\\n") .. '"'
        elseif t == "nil" then return "null"
        else return tostring(v) end
    end
end
H.JSON = JSON

-- KOReader's timer loop.
local UIManager = { tasks = {}, standby_locks = 0 }
function UIManager:scheduleIn(s, fn, ...)
    local args = { ... }
    table.insert(self.tasks, { at = clock() + s, fn = fn, args = args })
end
function UIManager:nextTick(fn) self:scheduleIn(0, fn) end
function UIManager:unschedule(fn)
    local removed = false
    for i = #self.tasks, 1, -1 do
        if self.tasks[i].fn == fn then table.remove(self.tasks, i) removed = true end
    end
    return removed
end
function UIManager:isScheduled(fn)
    for _, task in ipairs(self.tasks) do if task.fn == fn then return true end end
    return false
end
function UIManager:preventStandby() self.standby_locks = self.standby_locks + 1 end
function UIManager:allowStandby() self.standby_locks = self.standby_locks - 1 end
function UIManager:runUntil(pred)
    while not pred() do
        local t, due = clock(), {}
        for i = #self.tasks, 1, -1 do
            if self.tasks[i].at <= t then table.insert(due, table.remove(self.tasks, i)) end
        end
        for _, task in ipairs(due) do task.fn(unpack(task.args)) end
        if #due == 0 then os.execute("sleep 0.1") end
    end
end
H.UIManager = UIManager

-- KOReader's settings store.
local settings = {}
G_reader_settings = { -- luacheck: ignore
    readSetting = function(_, k) return settings[k] end,
    saveSetting = function(_, k, v) settings[k] = v end,
    delSetting = function(_, k) settings[k] = nil end,
    isTrue = function(_, k) return settings[k] == true end,
}
H.settings = settings

local function log(...)
    local parts = {}
    for _, v in ipairs({ ... }) do parts[#parts + 1] = tostring(v) end
    io.stderr:write("   [log] ", table.concat(parts, " "), "\n")
end
package.preload["json"] = function() return JSON end
package.preload["socket"] = function() return { gettime = clock } end
package.preload["ui/uimanager"] = function() return UIManager end
package.preload["logger"] = function() return { info = log, warn = log, err = log, dbg = function() end } end
package.preload["pluginshare"] = function() return {} end
package.preload["datastorage"] = function() return { getFullDataDir = function() return T .. "/kobo" end } end
package.preload["util"] = function()
    return { pathExists = function(p) local f = io.open(p) if f then f:close() return true end return false end }
end

function H.ok(a, _, c)
    if type(a) == "number" then return a == 0 end
    return a == true and (c == nil or c == 0)
end

-- Point the plugin at the test folders and the local "Kobo" Syncthing.
local Config = require("sleepsync_config")
Config.folders[1].path = T .. "/data/A-shelf"
Config.folders[2].path = T .. "/data/A-hl"
Config.folders[3].path = T .. "/data/A-log"
Config.log_dir = T .. "/data/A-log"
Config.log_path = T .. "/data/A-log/sync.log"
-- Syncthing stops a folder when its disk is under 1 % free. The test must not
-- depend on how full this computer is.
Config.folder_settings.minDiskFree = { value = 0, unit = "%" }

local Daemon = require("sleepsync_daemon")
Daemon.home = T .. "/A"
Daemon.config_xml = T .. "/A/config.xml"
Daemon.available = function() return true end
Daemon.isRunning = function() return H.ok(os.execute("kill -0 $(cat " .. T .. "/A.pid 2>/dev/null) 2>/dev/null")) end
Daemon.start = function() return H.ok(os.execute(T .. "/startA.sh")) end
Daemon.kill = function() os.execute("kill $(cat " .. T .. "/A.pid) 2>/dev/null") end
H.Daemon = Daemon

local Api = require("sleepsync_api")
Api._http = function(self, method, url, payload, timeout)
    local cmd = string.format("curl -s -m %d -o %s/resp.txt -w '%%{http_code}' -X %s -H 'X-API-Key: %s' ",
        timeout, T, method, self.key)
    if payload then
        local f = io.open(T .. "/req.json", "w")
        f:write(payload)
        f:close()
        cmd = cmd .. "-H 'Content-Type: application/json' --data-binary @" .. T .. "/req.json "
    end
    os.remove(T .. "/resp.txt")
    local p = io.popen(cmd .. "'" .. url .. "'")
    local code = tonumber(p:read("*a"))
    p:close()
    local f = io.open(T .. "/resp.txt")
    local text = f and f:read("*a") or ""
    if f then f:close() end
    if not code or code == 0 then return nil, "connect failed" end
    return code, text
end

return H
