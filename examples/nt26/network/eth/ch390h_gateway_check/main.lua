--[[
Author: BURIBURI ZAEMON 59598825+liam-so-sad@users.noreply.github.com
Date: 2026-12-09 17:11:01
LastEditors: BURIBURI ZAEMON 59598825+liam-so-sad@users.noreply.github.com
LastEditTime: 2026-12-10 14:07:05
FilePath: \ecsdk\migration-work\p027\PLAT\dolua\examples\nt26\network\eth\ch390h_gateway_check\main.lua
Description: 这是默认设置,请设置`customMade`, 打开koroFileHeader查看配置 进行设置: https://github.com/OBKoro1/koro1FileHeader/wiki/%E9%85%8D%E7%BD%AE
--]]
-- NT26-PRO + CH390H。电脑有线直连并自动获取 IPv4。
-- CSS → PIN66，SDI → PIN67，SDO → PIN28，SCK → PIN29，INT → PIN54。
local eth = require("eth")
local gpio = require("gpio")
local rt = require("rt")

local TAG = "[CH390H GW]"
local SPI_HZ = 53000000
local AT_PORT = 9000
local START_ATTEMPTS = 6
local START_RETRY_MS = 750
local cfg = {
    chip = "ch390h",
    spi = { id = 0, bus_hz = SPI_HZ },
    pins = { cs = 8, irq = 5 },
    ipv4 = { method = "static", address = "192.168.4.1", netmask = "255.255.255.0" },
    dhcp_server = {
        enabled = true,
        first = "192.168.4.100",
        last = "192.168.4.115",
        dns_source = "cell",
    },
    nat = { enabled = true, uplink = "cell", cid = 1 },
    at_server = { enabled = true, port = AT_PORT },
}

local function probe_result()
    local info, reason, details, stage = eth.test()
    if info then
        return "自检通过 MAC=" .. info.mac
    end
    return tostring(reason) .. (details and " " .. details or "") .. (stage and " stage=" .. stage or "")
end

local started, start_err = pcall(function()
    gpio.volt(gpio.NORMAL, 3.3)
    assert(math.abs(gpio.volt(gpio.NORMAL) - 3.3) <= 0.01, "NORMAL IO 未达到 3.3 V")
    assert(eth.config(cfg))
    for attempt = 1, START_ATTEMPTS do
        local ok, err = eth.start()
        if ok then
            return
        end
        assert(err == "ch390h initialization failed", err)
        print(string.format("%s 1 MHz 启动失败 %d/%d，%s", TAG, attempt, START_ATTEMPTS, probe_result()))
        if attempt < START_ATTEMPTS then
            rt.delay(START_RETRY_MS)
        end
    end
    error("多次初始化失败，网关服务未启动", 0)
end)
if not started then
    print(TAG .. " FAIL " .. tostring(start_err))
    return
end

print(string.format("%s SPI0=%d Hz，DHCP 已启动，NAT 上游=cell CID=1，AT TCP=%d",
    TAG, SPI_HZ, AT_PORT))
local last_message
while true do
    local state, err = eth.status()
    local message
    if state then
        message = string.format("%s IP=%s MAC=%s link_up=%s rx=%s at_listening=%s",
            TAG, state.address, state.mac or "-", tostring(state.link_up),
            state.rx_irq_active and "irq" or "poll", tostring(state.at_listening))
        local nat = state.nat
        if nat then
            message = message .. string.format(
                " NAT wan_ip=%s lan_in=%d no_wan=%d wan_out=%d lan_out=%d wan_errors=%d last_wan_error=%d lan_errors=%d",
                nat.wan_ip, nat.lan_in, nat.no_wan, nat.wan_out, nat.lan_out,
                nat.wan_errors, nat.last_wan_error, nat.lan_errors)
        end
    else
        message = TAG .. " FAIL eth.status " .. tostring(err)
    end
    if message ~= last_message then
        print(message)
        last_message = message
    end
    rt.delay(1000)
end
