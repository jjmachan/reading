--[[
What this Kobo syncs, as data. The engine makes Syncthing match this list on
every run (creating a folder that is missing, dropping one that is not listed),
so the setup lives here and not in a hand-edited config.xml.

The other device (the nixbox) is NOT named here: it is read from Syncthing's
own config, where it was paired once. That keeps device IDs and addresses out
of this repository.
]]
local DataStorage = require("datastorage")

local base = DataStorage:getFullDataDir() -- e.g. /mnt/onboard/.adds/koreader

local Config = {
    -- The Shelf: books arrive here from the Library. The leading dot hides it
    -- from the stock Kobo software, which would otherwise import every book.
    shelf_dir = "/mnt/onboard/.shelf",
    log_dir = base .. "/settings/sleepsync",
    log_path = base .. "/settings/sleepsync/sync.log",
}

Config.folders = {
    -- Books: down only. This side never sends anything back.
    { id = "kobo-library", label = "Kobo Library", path = Config.shelf_dir, type = "receiveonly" },
    -- Highlights: up only. KOReader's central, content-matched sidecar folder
    -- ("Book metadata location: hash").
    { id = "kobo-highlights", label = "Kobo Highlights", path = base .. "/hashdocsettings", type = "sendonly" },
    -- One line per sync, so timings can be read on the nixbox.
    { id = "kobo-log", label = "Kobo Sync Log", path = Config.log_dir, type = "sendonly" },
}

-- Settings every folder above is created with.
Config.folder_settings = {
    -- Syncthing only runs for the length of a sync: no file watcher needed.
    fsWatcherEnabled = false,
    rescanIntervalS = 86400,
    -- The Kobo's storage is FAT: no permissions, 2-second timestamps.
    ignorePerms = true,
    modTimeWindowS = 2,
}

return Config
