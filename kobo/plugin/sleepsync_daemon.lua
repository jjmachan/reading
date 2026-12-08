--[[
Starting and stopping the Syncthing program itself.

Syncthing has no "run in the background and write a pidfile" mode, so it is
launched through BusyBox's start-stop-daemon, as the original plugin did.
]]
local DataStorage = require("datastorage")
local util = require("util")

local base = DataStorage:getFullDataDir()

local Daemon = {
    bin = base .. "/plugins/syncthing.koplugin/syncthing",
    home = base .. "/settings/syncthing",
    pidfile = "/tmp/syncthing_koreader.pid",
}
Daemon.log = Daemon.home .. "/syncthing.log"
Daemon.config_xml = Daemon.home .. "/config.xml"

-- os.execute returns a number on Lua 5.1 and (true|nil, "exit", code) on 5.2.
local function run(cmd)
    local a, _, c = os.execute(cmd)
    if type(a) == "number" then return a == 0 end
    return a == true and (c == nil or c == 0)
end

function Daemon:available()
    return util.pathExists(self.bin)
end

function Daemon:isRunning()
    return run(string.format(
        "start-stop-daemon --pidfile %s --exec %s -K --test >/dev/null 2>&1",
        self.pidfile, self.bin))
end

function Daemon:start()
    -- Kobo does not bind 127.0.0.1 to the loopback interface by default, and
    -- the REST API listens there.
    if not run("ifconfig lo | grep -q 127.0.0.1") then
        run("ifconfig lo 127.0.0.1")
    end
    run('mkdir -p "' .. self.home .. '"')
    -- Settings go in as environment variables (same meaning as the flags).
    -- STNOUPGRADE: never replace the pinned binary. GOMAXPROCS/GOMEMLIMIT keep
    -- Syncthing small on an e-reader.
    local env = table.concat({
        "HOME=" .. self.home,
        "STHOMEDIR=" .. self.home,
        "STNOBROWSER=1",
        "STNOUPGRADE=1",
        "STLOGFILE=" .. self.log,
        "STLOGMAXSIZE=1048576",
        "STLOGMAXOLDFILES=1",
        "GOMAXPROCS=1",
        "GOMEMLIMIT=128MiB",
    }, " ")
    return run(string.format(
        "%s start-stop-daemon --make-pidfile --pidfile %s -S --oknodo --background --exec %s -- serve",
        env, self.pidfile, self.bin))
end

-- Immediate stop (SIGTERM; Syncthing shuts down cleanly on it).
function Daemon:kill()
    run(string.format(
        "start-stop-daemon --pidfile %s --exec %s --oknodo -K >/dev/null 2>&1",
        self.pidfile, self.bin))
    os.remove(self.pidfile)
end

return Daemon
