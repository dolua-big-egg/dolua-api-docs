-- NT26-PRO / CH390H 硬件 SPI0 自检，固定 Mode 0、1 MHz 连续读取。
-- 模组 PIN66(GPIO8) → CSS，PIN67(MOSI) → SDI，PIN29(SCLK) → SCK。
-- 小板 SDO → 模组 PIN28(MISO)。小板接 3.3 V，与 NT26 共地。
local gpio = require("gpio")
local rt = require("rt")
local spi = require("spi")

local CS_GPIO = 8
local IO_VOLTS = 3.3
local BUS_HZ = 1000000
local READ_INTERVAL_MS = 1000
local EXPECTED = "00 1C 51 91"
local TAG = string.format("[CH390H SPI0 %d Hz 连读]", BUS_HZ)

local function read_value(dev, cs, addr)
    local tx = string.char(addr, 0x00)
    assert(cs:set(false), "GPIO 片选拉低失败")

    -- CSS 持续为低，命令和占位字节一次传完。
    local ok, rx, err = pcall(dev.transfer, dev, tx)
    assert(cs:set(true), "GPIO 片选拉高失败")
    assert(ok, rx)
    assert(rx, string.format("寄存器 0x%02X 读取失败: %s", addr, tostring(err)))
    assert(#rx == 2, string.format("寄存器 0x%02X 接收长度异常: %d", addr, #rx))

    local first, value = rx:byte(1, 2)
    print(string.format("%s TX=%02X 00  RX=%02X %02X", TAG, addr, first, value))
    return value
end

local function read_chip_info(dev, cs)
    rt.delay(50)
    local round = 1
    while true do
        local id = {}
        for addr = 0x28, 0x2B do
            id[#id + 1] = read_value(dev, cs, addr)
        end
        local id_raw = string.format("%02X %02X %02X %02X", table.unpack(id))
        local vid = (id[2] << 8) | id[1]
        local pid = (id[4] << 8) | id[3]
        local rev = read_value(dev, cs, 0x2C)
        local mac = {}
        for addr = 0x10, 0x15 do
            mac[#mac + 1] = string.format("%02X", read_value(dev, cs, addr))
        end

        print(string.format("%s #%d %s ID=%s VID=0x%04X PID=0x%04X CHIPR=0x%02X MAC=%s",
            TAG, round, id_raw == EXPECTED and "PASS" or "FAIL",
            id_raw, vid, pid, rev, table.concat(mac, ":")))
        round = round + 1
        rt.delay(READ_INTERVAL_MS)
    end
end

local cs
local dev
local ok, err = pcall(function()
    -- NORMAL 是整组 IO 的电压档位，两侧外设电平要匹配。
    local before = gpio.volt(gpio.NORMAL)
    gpio.volt(gpio.NORMAL, IO_VOLTS)
    local actual = gpio.volt(gpio.NORMAL)
    print(string.format("[CH390H] NORMAL IO 设置前 %.2f V，请求 %.2f V，回读 %.2f V",
        before, IO_VOLTS, actual))
    assert(math.abs(actual - IO_VOLTS) <= 0.01, "NORMAL IO 未达到目标档位")

    cs = assert(gpio.open(gpio.BY_GPIO, CS_GPIO))
    assert(cs:config(true, true, gpio.PULL_UP), "初始化 GPIO8 软件片选失败")

    local open_err
    dev, open_err = spi.new(spi.SPI0, {
        bus_hz = BUS_HZ,
        data_bits = 8,
        lsb_first = false,
        frame_format = spi.CPOL0_CPHA0,
        work_mode = spi.WORK_MODE_FULL_DUPLEX,
    })
    assert(dev, "打开 SPI0 失败: " .. tostring(open_err))

    -- SPI 初始化后重新确认软件片选复用。
    assert(cs:config(true, true, gpio.PULL_UP), "恢复 GPIO8 软件片选失败")
    local hz, hz_err = dev:get_bus_hz()
    print(string.format("%s Mode 0, SDO=PIN28, CS=GPIO%d, 请求 %d Hz, 驱动报告 SCLK=%s, 期望 ID=%s",
        TAG, CS_GPIO, BUS_HZ, hz and (tostring(hz) .. " Hz") or tostring(hz_err), EXPECTED))
    read_chip_info(dev, cs)
end)

if cs and not cs:set(true) then print(TAG .. " FAIL 恢复 CSS 高电平") end
if dev then
    local closed, close_err = dev:deinit()
    if not closed then print(TAG .. " FAIL 关闭 SPI0: " .. tostring(close_err)) end
end
if not ok then print(TAG .. " FAIL " .. tostring(err)) end
