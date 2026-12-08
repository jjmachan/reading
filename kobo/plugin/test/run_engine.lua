--[[
One run of the sync engine, as "Sync now" would start it.

    T=<work dir> PLUGIN=<repo dir> luajit run_engine.lua <name> [deadline_s] [connect_s] [cancel]
]]
local H = dofile(os.getenv("PLUGIN") .. "/test/harness.lua")
local UIManager, clock = H.UIManager, H.clock

local Engine = require("sleepsync_engine")
local done
local started, err = Engine:start{
    trigger = "test-" .. arg[1],
    deadline_s = tonumber(arg[2]) or 60,
    connect_s = tonumber(arg[3]) or 8,
    on_done = function(record) done = record end,
}
if not started then
    print("START FAILED", err)
    os.exit(1)
end
if arg[4] == "cancel" then
    local t = clock()
    UIManager:runUntil(function() return done ~= nil or clock() - t > 2 end)
    Engine:cancel("cancelled")
end
UIManager:runUntil(function() return done ~= nil end)
print("   " .. H.JSON.encode(done))
