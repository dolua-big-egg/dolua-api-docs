-- NT26-PRO + CH390H，固定以 SPI0 1 MHz 读取芯片信息并检测网线链路。
-- 小板 CSS → 模组 PIN66 (GPIO8)，SDI → PIN67 (MOSI)，SDO → PIN28 (MISO)，SCK → PIN29。
-- 小板接 3.3 V，与 NT26 共地。两侧 SPI 电平需匹配。
-- 先把网线另一端接到已开启的交换机或路由器，再运行例程。
local TAG = "[CH390H eth]"
local EXPECTED_ID = "00 1C 51 91"
local IO_VOLTS = 3.3
local BUS_HZ = 1000000
local LINK_WAIT_MS = 3000

local cfg = {
    chip = "ch390h",
    spi = { id = 0, bus_hz = BUS_HZ },
    pins = {
        cs = 8, -- 软件片选
        -- reset = ..., -- 低有效复位 GPIO
        -- power = ..., -- 供电使能 GPIO，默认高有效
        -- power_active_low = true,
    },
}

local loaded, eth = pcall(require, "eth")
if not loaded then
    print(TAG .. " FAIL 加载 eth: " .. tostring(eth))
    return
end

local gpio = require("gpio")
local ok, volts = pcall(function()
    gpio.volt(gpio.NORMAL, IO_VOLTS)
    return gpio.volt(gpio.NORMAL)
end)
if not ok then
    print(TAG .. " FAIL 设置 NORMAL IO: " .. tostring(volts))
    return
end
if math.abs(volts - IO_VOLTS) > 0.01 then
    print(string.format("%s FAIL NORMAL IO 请求 %.2f V，回读 %.2f V", TAG, IO_VOLTS, volts))
    return
end

local called, configured, err = pcall(eth.config, cfg)
if not called or not configured then
    print(TAG .. " FAIL 配置: " .. tostring(called and err or configured))
    return
end

print(string.format("%s SPI%d Mode 0, 请求 %d Hz, 软件 CS=GPIO%d, NORMAL IO=%.2f V, 等待链路最多 %d ms",
    TAG, cfg.spi.id, BUS_HZ, cfg.pins.cs, volts, LINK_WAIT_MS))
local chip, reason, details, stage = eth.test(LINK_WAIT_MS)
if not chip then
    if reason == "ch390h chip id mismatch" then
        print(string.format("%s FAIL ID 实读 %s，期望 %s%s", TAG,
            details or "固件未返回原始值", EXPECTED_ID, stage and " stage=" .. stage or ""))
    else
        print(TAG .. " FAIL 自检: " .. tostring(reason) .. (details and " " .. details or ""))
    end
    return
end

print(string.format("%s PASS ID 匹配 %s, MAC=%s", TAG, EXPECTED_ID, chip.mac))
print(string.format("%s %s 链路 link_up=%s, speed_mbps=%s, full_duplex=%s",
    TAG, chip.link_up and "PASS" or "FAIL", tostring(chip.link_up),
    tostring(chip.speed_mbps), tostring(chip.full_duplex)))
