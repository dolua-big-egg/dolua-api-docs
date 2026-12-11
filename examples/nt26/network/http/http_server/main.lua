-- NT26-PRO + CH390H HTTP 后台。内置文件系统须勾选 admin.html，位置选 blob。
-- SPI0: CSS=GPIO8/PIN66, SDI=PIN67, SDO=PIN28, SCK=PIN29。
-- INT 沿用当前网关接线 GPIO5/PIN81；若接 GPIO3/PIN54，修改 pins.irq。
local eth = require("eth")
local gpio = require("gpio")
local http = require("http")
local json = require("json")
local rt = require("rt")
local SPI_HZ = 1000000

gpio.volt(gpio.NORMAL, 3.3)
assert(eth.config {
    chip = "ch390h",
    spi = {id=0, bus_hz=SPI_HZ},
    pins = {cs=8, irq=5},
    ipv4 = {method="static", address="192.168.4.1", netmask="255.255.255.0"},
    dhcp_server = {
        enabled=true, first="192.168.4.100", last="192.168.4.115", dns_source="cell",
    },
    nat = {enabled=true, uplink="cell", cid=1},
    at_server = {enabled=true, port=9000},
})
local started, err
for attempt=1,6 do
    started, err = eth.start()
    if started then break end
    print("[HTTP server] eth.start " .. attempt .. "/6: " .. tostring(err))
    rt.delay(750)
end
assert(started, err)

local server = assert(http.server {
    netif = "eth",
    port = 80,
    max_clients = 4,
    routes = {
        ["/"] = {ublob="admin.html"},
        ["/admin.html"] = {ublob="admin.html"},
        ["/hello"] = "<!doctype html><meta charset=utf-8><h1>来自 Lua 的网页</h1>",
        ["/api/status"] = function(req)
            if req.method ~= "GET" and req.method ~= "HEAD" then
                return {status=405, body="GET only", headers={Allow="GET, HEAD"}}
            end
            return {
                content_type="application/json; charset=utf-8",
                body=assert(json.encode(assert(eth.status()))),
            }
        end,
        ["/api/echo"] = function(req)
            if req.method ~= "POST" then
                return {status=405, body="POST only", headers={Allow="POST"}}
            end
            return {content_type="text/plain; charset=utf-8", body=req.body}
        end,
    },
})
print("[HTTP server] 网页文件: admin.html (ublob)，地址 http://192.168.4.1/")
print("[HTTP server] Lua 字符串网页: http://192.168.4.1/hello")
local previous
while true do
    local s = server:status()
    local message = string.format("[HTTP server] running=%s listening=%s IP=%s port=%d clients=%d requests=%d errors=%d last=%s",
        tostring(s.running), tostring(s.listening), s.address, s.port, s.clients,
        s.requests, s.errors, tostring(s.last_error))
    if message ~= previous then print(message); previous=message end
    if not s.running then break end
    rt.delay(1000)
end
-- 按需关闭：server:stop()。停止 HTTP 不会停止 ETH / DHCP / NAT / AT。
