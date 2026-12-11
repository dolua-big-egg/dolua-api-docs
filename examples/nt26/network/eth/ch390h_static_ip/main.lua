-- NT26-PRO + CH390H DHCP 服务端测试。电脑直连并设为自动获取 IPv4 地址。
-- CSS → PIN66 (GPIO8)，SDI → PIN67 (MOSI)，SDO → PIN28 (MISO)，SCK → PIN29。
-- INT → PIN54 (GPIO3)。需要对照轮询时将 USE_INT 设为 false。
-- CH390H 小板使用 3.3 V 供电，并与 NT26 共地。
local eth = require("eth")
local gpio = require("gpio")
local rt = require("rt")

local TAG = "[CH390H DHCP]"
local IO_VOLTS = 3.3
local SPI_SPEEDS = {24000000, 5000000, 1000000}
local USE_INT = true
local STATUS_INTERVAL_MS = 1000
local cfg = {
    chip = "ch390h",
    spi = { id = 0, bus_hz = SPI_SPEEDS[1] },
    pins = { cs = 8, irq = USE_INT and 3 or nil },
    ipv4 = {
        method = "static",
        address = "192.168.4.1",
        netmask = "255.255.255.0",
    },
    dhcp_server = {
        enabled = true,
        first = "192.168.4.100",
        last = "192.168.4.115",
    },
}

local function probe()
    local info, reason, details = eth.test()
    if info then
        return info
    end
    if details and reason == "ch390h chip id mismatch" then
        details = "ID=" .. details
    end
    return nil, tostring(reason) .. (details and " " .. details or "")
end

local function start_once(speed)
    local ok, err = eth.start()
    if ok then
        return true
    end
    if err ~= "ch390h initialization failed" then
        error(err, 0)
    end
    print(string.format("%s SPI%d 请求 %d Hz 失败: %s",
        TAG, cfg.spi.id, speed, err))
    return false
end

local function try_start()
    for _, speed in ipairs(SPI_SPEEDS) do
        cfg.spi.bus_hz = speed
        assert(eth.config(cfg))
        if start_once(speed) then
            return true
        end
        if speed == SPI_SPEEDS[1] then
            local info, reason = probe()
            if info then
                print(string.format("%s 请求 %d Hz 自检通过，MAC=%s，重试启动", TAG, speed, info.mac))
                if start_once(speed) then
                    return true
                end
            else
                print(string.format("%s 请求 %d Hz 自检失败: %s", TAG, speed, reason))
            end
        end
    end
    return false
end

local started, start_err = pcall(function()
    gpio.volt(gpio.NORMAL, IO_VOLTS)
    local volts = gpio.volt(gpio.NORMAL)
    assert(math.abs(volts - IO_VOLTS) <= 0.01, "NORMAL IO 未达到 3.3 V")

    if try_start() then
        return
    end

    -- 网口启动失败后 SPI 和引脚已释放。自检可返回芯片 ID 或 MAC 的具体错误。
    local info, reason = probe()
    if not info then
        error(reason, 0)
    end
    print(string.format("%s 低速自检通过，MAC=%s，从 %d Hz 重试启动", TAG, info.mac, SPI_SPEEDS[1]))
    assert(try_start(), "低速自检通过后，各 SPI 档位仍无法启动")
end)
if not started then
    print(string.format("%s FAIL SPI%d 请求 %d Hz 启动网口: %s",
        TAG, cfg.spi.id, cfg.spi.bus_hz, tostring(start_err)))
    return
end

print(string.format("%s DHCP server IP=%s 池=%s～%s SPI%d 请求 %d Hz INT=%s",
    TAG, cfg.ipv4.address, cfg.dhcp_server.first, cfg.dhcp_server.last,
    cfg.spi.id, cfg.spi.bus_hz, USE_INT and "GPIO3" or "off"))

local last_message
while true do
    local state, status_err = eth.status()
    local message
    if state then
        message = string.format("%s running=%s link_up=%s speed_mbps=%d full_duplex=%s IP=%s MAC=%s rx=%s irq_seen=%s int_high_seen=%s",
            TAG, tostring(state.running), tostring(state.link_up), state.speed_mbps,
            tostring(state.full_duplex), state.address, state.mac or "-",
            state.rx_irq_active and "irq" or "poll", tostring((state.rx_irq_count or 0) > 0),
            tostring(state.rx_int_high_seen == true))
    else
        message = TAG .. " FAIL 读取网口状态: " .. tostring(status_err)
    end

    if message ~= last_message then
        print(message)
        last_message = message
    end
    rt.delay(STATUS_INTERVAL_MS)
end
