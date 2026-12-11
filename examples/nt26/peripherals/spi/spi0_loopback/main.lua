-- NT26-PRO SPI0 外部回环。断电拔下 CH390H，再用短线连接 PIN67 和 PIN28。
-- 只将 MOSI 接到 MISO，SPI0 每次发两个字节并校验两个字节的回读。
local gpio = require("gpio")
local spi = require("spi")

local TAG = "[SPI0 LOOPBACK]"
local IO_VOLTS = 3.3
local BUS_HZ = 1000000
local ROUNDS = 3
local FIRST_BYTE = 0x16
local PATTERNS = {0x55, 0x80, 0x91, 0xAA, 0xC0, 0xC8, 0xF5}

gpio.volt(gpio.NORMAL, IO_VOLTS)
local volts = gpio.volt(gpio.NORMAL)
if math.abs(volts - IO_VOLTS) > 0.01 then
    print(string.format("%s FAIL NORMAL IO 回读 %.2f V，期望 %.2f V", TAG, volts, IO_VOLTS))
    return
end

local dev, open_err = spi.new(spi.SPI0, {
    bus_hz = BUS_HZ,
    data_bits = 8,
    lsb_first = false,
    frame_format = spi.CPOL0_CPHA0,
    work_mode = spi.WORK_MODE_FULL_DUPLEX,
})
if not dev then
    print(TAG .. " FAIL 打开 SPI0: " .. tostring(open_err))
    return
end

local function run()
    local hz, hz_err = dev:get_bus_hz()
    assert(hz, "读取 SPI0 时钟失败: " .. tostring(hz_err))
    print(string.format("%s PIN67(MOSI) → PIN28(MISO)，Mode 0，NORMAL IO=%.2f V，实际 SCLK=%d Hz",
        TAG, volts, hz))

    local passed = 0
    for _, pattern in ipairs(PATTERNS) do
        local tx = string.char(FIRST_BYTE, pattern)
        for round = 1, ROUNDS do
            local rx, err = dev:transfer(tx)
            assert(rx, string.format("TX=%02X %02X 传输失败: %s", FIRST_BYTE, pattern, tostring(err)))
            assert(#rx == #tx, string.format("TX=%02X %02X 回读长度 %d，期望 %d",
                FIRST_BYTE, pattern, #rx, #tx))
            local first, second = rx:byte(1, 2)
            local matched = rx == tx
            if matched then passed = passed + 1 end
            print(string.format("%s #%d/%d TX=%02X %02X RX=%02X %02X %s", TAG, round, ROUNDS,
                FIRST_BYTE, pattern, first, second, matched and "PASS" or "FAIL"))
        end
    end
    return passed
end

local ok, result = pcall(run)
local closed, close_err = dev:deinit()
if not closed then print(TAG .. " FAIL 释放 SPI0: " .. tostring(close_err)) end
if not ok then
    print(TAG .. " FAIL " .. tostring(result))
    return
end
print(string.format("%s 回环通过 %d/%d", TAG, result, #PATTERNS * ROUNDS))
