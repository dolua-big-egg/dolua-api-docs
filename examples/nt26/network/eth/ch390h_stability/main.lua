-- NT26-PRO + CH390H。1 MHz，电脑直连并自动获取 IPv4 地址。
-- CSS → PIN66，SDI → PIN67，SDO → PIN28，SCK → PIN29，INT → PIN54。
local eth = require("eth")
local gpio = require("gpio")
local rt = require("rt")

local TAG = "[CH390H STABILITY]"
local USE_INT = true
local ADDRESS = "192.168.4.1"
local SPI_HZ = 1000000
local cfg = {
    chip = "ch390h",
    spi = { id = 0, bus_hz = SPI_HZ },
    pins = { cs = 8, irq = USE_INT and 3 or nil },
    ipv4 = { method = "static", address = ADDRESS, netmask = "255.255.255.0" },
    dhcp_server = { enabled = true, first = "192.168.4.100", last = "192.168.4.115" },
}

local started, start_err = pcall(function()
    gpio.volt(gpio.NORMAL, 3.3)
    assert(math.abs(gpio.volt(gpio.NORMAL) - 3.3) <= 0.01, "NORMAL IO 未达到 3.3 V")
    assert(eth.config(cfg))
    local ok, err = eth.start()
    if not ok then
        assert(err == "ch390h initialization failed", err)
        local info, reason, details = eth.test()
        assert(info, tostring(reason) .. (details and " " .. details or ""))
        print(string.format("%s 低速自检通过 MAC=%s，重试 1 MHz", TAG, info.mac))
        assert(eth.start())
    end
end)
if not started then
    print(TAG .. " FAIL " .. tostring(start_err))
    return
end

local last_message
while true do
    local state, err = eth.status()
    local message
    if state then
        message = string.format("%s SPI0=%d Hz IP=%s MAC=%s link_up=%s rx=%s irq_seen=%s",
            TAG, SPI_HZ, state.address, state.mac or "-", tostring(state.link_up),
            state.rx_irq_active and "irq" or "poll", tostring((state.rx_irq_count or 0) > 0))
    else
        message = TAG .. " FAIL eth.status " .. tostring(err)
    end
    if message ~= last_message then
        print(message)
        last_message = message
    end
    rt.delay(1000)
end
