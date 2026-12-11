-- NT26-PRO / CH390H，使用同一个 MAR0 寄存器对照 GPIO 和 SPI0 Mode 0/3。
-- CSS → PIN66，SDI → PIN67，SDO → PIN28，SCK → PIN29。小板接 3.3 V 并共地。
-- 独立运行本例程。MAR0 是运行时组播过滤寄存器，测试结束恢复原值。
local gpio = require("gpio")
local rt = require("rt")
local spi = require("spi")

local TAG = "[CH390H MAR0]"
local MAR0 = 0x16
local SPI_WRITE = 0x80
local IO_VOLTS = 3.3
local BUS_HZ = 1000000
local EXPECTED_ID = {0x00, 0x1C, 0x51, 0x91}
local PATTERNS = {0x55, 0x80, 0x91, 0xAA, 0xC0, 0xC8, 0xF5}

local cs, sck, mosi, miso
local spi_device
local saved_mar0
local mar0_changed = false

local function configure_gpio_bus()
    assert(cs:config(true, true, gpio.PULL_UP), "配置 GPIO8 片选失败")
    assert(sck:config(true, false), "配置 GPIO11 时钟失败")
    assert(mosi:config(true, false), "配置 GPIO9 输出失败")
    assert(miso:config(false, false, gpio.PULL_UP), "配置 GPIO10 输入失败")
end

local function transfer_gpio(tx)
    local rx = {}
    for i = 1, #tx do
        local outgoing = tx:byte(i)
        local incoming = 0
        for bit = 7, 0, -1 do
            assert(mosi:set(((outgoing >> bit) & 1) == 1), "设置 SDI 失败")
            rt.delay(1)
            assert(sck:set(true), "拉高 SCK 失败")
            rt.delay(1)
            local level = assert(miso:get(), "读取 SDO 失败")
            incoming = (incoming << 1) | level
            assert(sck:set(false), "拉低 SCK 失败")
        end
        rx[i] = incoming
    end
    return string.char(table.unpack(rx))
end

local function exchange(transfer, command, value)
    assert(cs:set(false), "拉低 CSS 失败")
    local ok, rx, err = pcall(transfer, string.char(command, value))
    assert(cs:set(true), "恢复 CSS 高电平失败")
    if not ok then error(rx, 0) end
    assert(rx, err or "SPI 传输失败")
    assert(#rx == 2, "SPI 响应长度不是两个字节")
    return rx:byte(2), rx:byte(1)
end

local function close_spi()
    if not spi_device then return end
    local ok, err = spi_device:deinit()
    assert(ok, "释放 SPI0 失败: " .. tostring(err))
    spi_device = nil
end

local function read_spi0(mode, frame_format)
    local err
    spi_device, err = spi.new(spi.SPI0, {
        bus_hz = BUS_HZ,
        data_bits = 8,
        lsb_first = false,
        frame_format = frame_format,
        work_mode = spi.WORK_MODE_FULL_DUPLEX,
    })
    assert(spi_device, string.format("打开 SPI0 Mode %d 失败: %s", mode, tostring(err)))
    -- BSP 初始化会重设焊盘复用，打开 SPI0 后恢复软件片选。
    assert(cs:config(true, true, gpio.PULL_UP), "恢复 GPIO8 软件片选失败")
    local hz, hz_err = spi_device:get_bus_hz()
    assert(hz, "读取 SPI0 时钟失败: " .. tostring(hz_err))

    local function transfer(tx)
        local rx, transfer_err = spi_device:transfer(tx)
        if not rx then
            return nil, string.format("SPI0 Mode %d 传输失败: %s", mode, tostring(transfer_err))
        end
        return rx
    end

    local values = {}
    for i = 1, 3 do
        values[i] = exchange(transfer, MAR0, 0x00)
    end
    close_spi()
    return values, hz
end

local function all_match(values, expected)
    return values[1] == expected and values[2] == expected and values[3] == expected
end

local function probe()
    gpio.volt(gpio.NORMAL, IO_VOLTS)
    local actual = gpio.volt(gpio.NORMAL)
    assert(math.abs(actual - IO_VOLTS) <= 0.01, "NORMAL IO 档位与 3.3 V 不符")
    print(string.format("%s NORMAL IO=%.2f V，SDO=PIN28，测试寄存器=0x%02X", TAG, actual, MAR0))

    cs = gpio.open(gpio.BY_GPIO, 8)
    sck = gpio.open(gpio.BY_GPIO, 11)
    mosi = gpio.open(gpio.BY_GPIO, 9)
    miso = gpio.open(gpio.BY_GPIO, 10)
    configure_gpio_bus()
    rt.delay(50)

    local id_matches, mosi_echo = true, true
    for i, expected in ipairs(EXPECTED_ID) do
        local addr = 0x27 + i
        local value, first = exchange(transfer_gpio, addr, 0x00)
        print(string.format("%s GPIO ID[%02X] TX=%02X 00 RX=%02X %02X，期望=%02X",
            TAG, addr, addr, first, value, expected))
        id_matches = id_matches and value == expected
        mosi_echo = mosi_echo and first == addr and value == 0x00
    end
    if not id_matches then
        if mosi_echo then
            print(TAG .. " 四笔 RX 均与 TX 一致，请断电检查 PIN67 与 PIN28 之间的回环短线")
        end
        error("GPIO 芯片 ID 不匹配，结束自检", 0)
    end
    saved_mar0 = exchange(transfer_gpio, MAR0, 0x00)
    assert(saved_mar0 == exchange(transfer_gpio, MAR0, 0x00), "MAR0 原值两次读取不一致")
    print(string.format("%s MAR0 原值=%02X", TAG, saved_mar0))

    local passed_mode0, passed_mode3 = 0, 0
    for _, pattern in ipairs(PATTERNS) do
        mar0_changed = true
        exchange(transfer_gpio, MAR0 | SPI_WRITE, pattern)
        local gpio_before = exchange(transfer_gpio, MAR0, 0x00)
        local mode0, hz0 = read_spi0(0, spi.CPOL0_CPHA0)
        local mode3, hz3 = read_spi0(3, spi.CPOL1_CPHA1)
        configure_gpio_bus()
        local gpio_after = exchange(transfer_gpio, MAR0, 0x00)

        local gpio_match = gpio_before == pattern and gpio_after == pattern
        local mode0_match = gpio_match and all_match(mode0, pattern)
        local mode3_match = gpio_match and all_match(mode3, pattern)
        if mode0_match then passed_mode0 = passed_mode0 + 1 end
        if mode3_match then passed_mode3 = passed_mode3 + 1 end
        print(string.format("%s 写入=%02X GPIO=%02X M0=%02X/%02X/%02X M3=%02X/%02X/%02X GPIO复读=%02X"
                .. " SCLK=%d/%d Hz %s M0=%s M3=%s",
            TAG, pattern, gpio_before, mode0[1], mode0[2], mode0[3], mode3[1], mode3[2], mode3[3],
            gpio_after, hz0, hz3, gpio_match and "GPIO_OK" or "GPIO_MISMATCH",
            mode0_match and "PASS" or "FAIL", mode3_match and "PASS" or "FAIL"))
    end
    return passed_mode0, passed_mode3
end

local ok, result_mode0, result_mode3 = pcall(probe)
if not ok then print(TAG .. " FAIL " .. tostring(result_mode0)) end

if mar0_changed then
    local restored, restore_err = pcall(function()
        close_spi()
        configure_gpio_bus()
        exchange(transfer_gpio, MAR0 | SPI_WRITE, saved_mar0)
        local verified = exchange(transfer_gpio, MAR0, 0x00)
        assert(verified == saved_mar0,
            string.format("MAR0 恢复后实读 %02X，原值 %02X", verified, saved_mar0))
    end)
    if not restored then
        print(TAG .. " FAIL 恢复 MAR0: " .. tostring(restore_err))
        return
    end
    print(string.format("%s MAR0 原值 %02X 已恢复并回读确认", TAG, saved_mar0))
end
if ok then
    print(string.format("%s Mode 0 通过 %d/%d，Mode 3 通过 %d/%d",
        TAG, result_mode0, #PATTERNS, result_mode3, #PATTERNS))
end
