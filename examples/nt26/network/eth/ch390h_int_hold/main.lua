-- NT26-PRO / CH390H INT 诊断。小板 INT → 模组 PIN54（GPIO3），两板共地。
-- CSS → PIN66，SDI → PIN67，SDO → PIN28，SCK → PIN29。
-- 看到 READY 后插拔网线。链路变化中断保持约 3 秒，方便用一支探头测量。
local gpio = require("gpio")
local rt = require("rt")
local spi = require("spi")

local TAG = "[CH390H INT]"
local CS_GPIO, INT_GPIO = 8, 3
local BUS_HZ = 1000000
local POLL_MS, HOLD_MS, POLLS = 100, 3000, 1200
local NSR, GPR, VID = 0x01, 0x1F, 0x28
local INTCR, INTCKCR, ISR, IMR = 0x39, 0x54, 0x7E, 0x7F
local PHY_DOWN, LINK_UP, LINK_IRQ = 0x01, 0x40, 0x20
local IMR_PAR = 0x80

local cs, int_pin, dev, saved

local function transfer(command, value)
    assert(cs:set(false), "拉低 CSS 失败")
    local ok, rx, err = pcall(dev.transfer, dev, string.char(command, value))
    assert(cs:set(true), "拉高 CSS 失败")
    assert(ok, rx)
    assert(rx and #rx == 2, err or "SPI 接收长度异常")
    return rx:byte(2)
end

local function read(reg)
    return transfer(reg, 0)
end

local function write(reg, value)
    transfer(reg | 0x80, value)
end

local function report(label, pending)
    local up = (read(NSR) & LINK_UP) ~= 0
    local level, err = int_pin:get()
    assert(level ~= nil, err or "读取 GPIO3 失败")
    print(string.format("%s %s link_up=%s ISR=0x%02X GPIO%d=%d",
        TAG, label, tostring(up), pending, INT_GPIO, level))
end

local ok, err = pcall(function()
    gpio.volt(gpio.NORMAL, 3.3)
    assert(math.abs(gpio.volt(gpio.NORMAL) - 3.3) <= 0.01, "NORMAL IO 未达到 3.3 V")
    cs = assert(gpio.open(gpio.BY_GPIO, CS_GPIO))
    assert(cs:config(true, true, gpio.PULL_UP))
    dev = assert(spi.new(spi.SPI0, {
        bus_hz = BUS_HZ,
        data_bits = 8,
        lsb_first = false,
        frame_format = spi.CPOL0_CPHA0,
        work_mode = spi.WORK_MODE_FULL_DUPLEX,
    }))
    assert(cs:config(true, true, gpio.PULL_UP))
    int_pin = assert(gpio.open(gpio.BY_GPIO, INT_GPIO))
    assert(int_pin:config(false, false, gpio.PULL_DOWN))

    local id = {0x00, 0x1C, 0x51, 0x91}
    for i, expected in ipairs(id) do
        local actual = read(VID + i - 1)
        assert(actual == expected, string.format("CH390H ID 第 %d 字节实读 %02X，期望 %02X", i, actual, expected))
    end

    saved = {imr = read(IMR), intcr = read(INTCR), intckcr = read(INTCKCR), gpr = read(GPR)}
    local masked = saved.imr & IMR_PAR
    write(IMR, masked)
    write(INTCKCR, 0)
    write(INTCR, 0) -- 推挽，高电平有效。
    write(GPR, saved.gpr & ~PHY_DOWN)
    rt.delay(100)
    write(ISR, LINK_IRQ) -- 写 1 清除链路变化位。
    write(IMR, masked | LINK_IRQ)
    local imr, intcr, intckcr = read(IMR), read(INTCR), read(INTCKCR)
    print(string.format("%s 设置回读 IMR=0x%02X INTCR=0x%02X INTCKCR=0x%02X",
        TAG, imr, intcr, intckcr))
    assert(imr == (masked | LINK_IRQ) and intcr == 0 and intckcr == 0, "INT 配置回读不符")
    report("READY 请插拔网线", read(ISR))

    local events = 0
    for _ = 1, POLLS do
        rt.delay(POLL_MS)
        local pending = read(ISR)
        if (pending & LINK_IRQ) ~= 0 then
            events = events + 1
            report("HOLD 3000ms", pending)
            rt.delay(HOLD_MS)
            write(ISR, LINK_IRQ)
            report("CLEAR", read(ISR))
        end
    end
    print(string.format("%s 采集结束，检测到 %d 次链路中断", TAG, events))
end)

if saved then
    local restored, restore_err = pcall(function()
        write(IMR, saved.imr & IMR_PAR)
        write(ISR, LINK_IRQ)
        write(INTCR, saved.intcr)
        write(INTCKCR, saved.intckcr)
        write(GPR, saved.gpr)
        write(IMR, saved.imr)
    end)
    if not restored then print(TAG .. " FAIL 恢复寄存器 " .. tostring(restore_err)) end
end
if cs then cs:set(true) end
if dev then dev:deinit() end
if not ok then print(TAG .. " FAIL " .. tostring(err)) end
