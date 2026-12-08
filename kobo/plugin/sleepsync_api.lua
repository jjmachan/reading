--[[
A very small client for Syncthing's REST API on this device (127.0.0.1).
Every call blocks, so every call has a short timeout.
]]
local JSON = require("json")

local Api = {
    base = "http://127.0.0.1:8384",
    key = nil,
}

-- Read the API key and GUI port from Syncthing's config.xml.
function Api:loadKey(config_xml_path)
    local f = io.open(config_xml_path, "r")
    if not f then return false end
    local xml = f:read("*a")
    f:close()
    self.key = xml:match("<apikey>([^<]+)</apikey>")
    local gui = xml:match("<gui.-</gui>")
    local port = gui and gui:match("<address>[^<]*:(%d+)</address>")
    if port then self.base = "http://127.0.0.1:" .. port end
    return self.key ~= nil
end

-- The transport, separate so tests can replace it. Returns status code, body.
function Api:_http(method, url, payload, timeout)
    local http = require("socket.http")
    local ltn12 = require("ltn12")
    local socket = require("socket")
    local socketutil = require("socketutil")
    local sink = {}
    local req = {
        url = url,
        method = method,
        sink = ltn12.sink.table(sink),
        headers = { ["X-API-Key"] = self.key },
    }
    if payload then
        req.headers["Content-Type"] = "application/json"
        req.headers["Content-Length"] = tostring(#payload)
        req.source = ltn12.source.string(payload)
    end
    socketutil:set_timeout(timeout, timeout)
    local ok, code = pcall(function() return socket.skip(1, http.request(req)) end)
    socketutil:reset_timeout()
    if not ok then return nil, tostring(code) end
    return code, table.concat(sink)
end

-- Returns the decoded JSON reply (or {} for an empty one), or nil and an error.
function Api:request(method, path, body, timeout)
    if not self.key then return nil, "no api key" end
    local payload = body and JSON.encode(body) or nil
    local code, text = self:_http(method, self.base .. path, payload, timeout or 2)
    if type(code) ~= "number" then return nil, tostring(text or code) end
    if code < 200 or code >= 300 then
        return nil, "http " .. code .. " " .. tostring(text):sub(1, 200)
    end
    if not text or text == "" then return {} end
    local ok, data = pcall(JSON.decode, text)
    if ok and type(data) == "table" then return data end
    return {}
end

return Api
