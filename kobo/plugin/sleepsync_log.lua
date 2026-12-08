--[[
One JSON line per sync, appended to a file that itself syncs up to the nixbox.
The line is written after Syncthing has stopped, so it travels with the NEXT
sync.
]]
local JSON = require("json")
local Config = require("sleepsync_config")

local SyncLog = { max_bytes = 512 * 1024 }

function SyncLog:append(record)
    os.execute('mkdir -p "' .. Config.log_dir .. '"')
    local ok, line = pcall(JSON.encode, record)
    if not ok then return false end
    local f = io.open(Config.log_path, "a")
    if not f then return false end
    f:write(line, "\n")
    local size = f:seek("end")
    f:close()
    if size and size > self.max_bytes then
        os.rename(Config.log_path, Config.log_path .. ".1")
    end
    return true
end

return SyncLog
