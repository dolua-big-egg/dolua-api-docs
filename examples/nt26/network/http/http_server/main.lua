-- NT26-PRO + CH390H HTTP 后台。内置文件系统须勾选 admin.html，位置选 blob。
-- SPI0: CSS=GPIO8/PIN66, SDI=PIN67, SDO=PIN28, SCK=PIN29。
-- INT 沿用当前网关接线 GPIO5/PIN81；若接 GPIO3/PIN54，修改 pins.irq。
local eth = require("eth")
local gpio = require("gpio")
local http = require("http")
local info = require("info")
local json = require("json")
local rt = require("rt")
local sys = require("sys")
local SPI_HZ = 1000000
local SAMPLE_INTERVAL_MS = 10000

-- 协议栈查询是同步的；放在采样协程中，并在每项之后让出调度。
-- HTTP 回调只序列化最近完整的一轮结果，不随浏览器数量重复查询。
local firmware = sys.version()
local device, cellular, query_errors = {}, {}, {}
local sampled_at, collecting
local function query(errors, name, ...)
    local ok, value, extra = pcall(info[name], ...)
    rt.delay(10)
    if not ok or value == nil then
        errors[name] = "unavailable"
        return nil
    end
    return value, extra
end

local function collect()
    collecting = true
    local errors, d, c = {}, {}, {}
    d.imei = query(errors, "imei")
    d.iccid = query(errors, "iccid")
    d.imsi = query(errors, "imsi")
    c.registration = query(errors, "cereg")
    c.attach = query(errors, "attach")
    c.pdp = query(errors, "islink")
    local ok, cfun = query(errors, "cfun", info.CFUN_GET)
    if ok then c.cfun = cfun else errors.cfun = "unavailable" end
    local signal = query(errors, "signal")
    if signal then
        c.signal = {
            csq=signal.csq, snr_db=signal.snr,
            rsrp_raw=signal.rsrp, rsrq_raw=signal.rsrq,
        }
    end
    -- 服务小区查询不扫描邻区。MCC/MNC 字符串保留前导零。
    c.serving_cell = query(errors, "serv_cell")
    local apn = query(errors, "getapn")
    if apn then c.apn = apn.apn end -- 不输出 APN 鉴权用户名/密码。
    -- 整轮替换；掉卡/查询失败时不保留上一张卡或上一小区的旧数据。
    device, cellular, query_errors = d, c, errors
    sampled_at = info.tick_ms()
    collecting = false
end

local function status_json()
    local s = assert(eth.status())
    local now = info.tick_ms()
    local age = sampled_at and now - sampled_at
    if age and age < 0 then age = nil end -- 系统计数回卷时标记过期。
    device.firmware, device.uptime_ms = firmware, now
    s.device, s.cellular = device, cellular
    s.sample = {
        ready=sampled_at ~= nil, busy=collecting == true,
        age_ms=age, interval_ms=SAMPLE_INTERVAL_MS,
        stale=age == nil or age > 3 * SAMPLE_INTERVAL_MS,
        errors=query_errors,
    }
    return assert(json.encode(s))
end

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
                body=status_json(),
                headers={["Cache-Control"]="no-store"},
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
assert(rt.task_start(function()
    while server:status().running do
        collect()
        rt.delay(SAMPLE_INTERVAL_MS)
    end
end))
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
