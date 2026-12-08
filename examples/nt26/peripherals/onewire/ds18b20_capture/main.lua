--[=[
  DS18B20 的 1-Wire 总线应答捕获与测温

  抓取由通用 capture 接口完成。每轮用 input:read({tx = ...}) 在 PIN23 上先发复位，
  再记录主机释放总线和 DS18B20 应答的边沿。read 会挂起当前协程，抓完一次性返回
  边沿和采集信息，其他 Lua 任务可继续运行。

  capture 可绑定当前固件 GPIO 表中任意可用的 IO，并占用一路 TIMER。
  需要连续采集时，可用 start 启动底层持续记录边沿，再分批回调到 Lua。
  连续采集示例见 ../../capture/ir/（红外 NEC 读码）。

  本例抓完应答会释放 PIN23，随后用硬件 onewire 读取并校验温度。
  DQ 接 PIN23，经 4.7 kΩ 上拉到 3.3 V。DS18B20 的 VDD 接 3.3 V，GND 共地。
]=]

local capture = require("capture")
local log = require("log")
local onewire = require("onewire")
local rt = require("rt")

local PIN = 23
local TIMER = 0

local function interval_us(first, last, clk_hz)
    local ticks = (last.tick - first.tick) & 0xffffffff
    return ticks * 1000000.0 / clk_hz
end

local function capture_presence()
    local input, err = capture.open(capture.INPUT_PINNO, PIN, {
        timer = TIMER,
        clk = capture.CLK_26M,
        edge = capture.EDGE_BOTH,
        queue_size = 256,
        pull = capture.PULL_NONE,
    })
    if not input then
        log.error("ds18b20 capture open PIN%d: %s", PIN, err)
        return
    end

    local points, meta = input:read({
        -- 先让总线空闲，再只主动拉低。最后由 read 启用捕获并释放总线。
        tx = {capture.RELEASE, 1000, 0, 500},
        first_edge = capture.EDGE_RISING,
        idle_ms = 2,
        max_points = 3,
        timeout_ms = 20,
    })
    input:close()
    if not points then
        log.error("ds18b20 capture read PIN%d: %s", PIN, meta)
        return
    end

    log.info("ds18b20 capture PIN%d TIMER%d: %d edges, clk=%d Hz, reason=%s",
             PIN, TIMER, #points, meta.clk_hz, meta.reason)
    for i, point in ipairs(points) do
        local edge = point.edge == capture.EDGE_RISING and "rise" or "fall"
        log.info("edge %d %s tick=%u t=%.2f us",
                 i, edge, point.tick, interval_us(points[1], point, meta.clk_hz))
    end

    -- 正常顺序为主机释放、从机拉低、从机释放。
    if #points ~= 3 or points[1].edge ~= capture.EDGE_RISING or
       points[2].edge ~= capture.EDGE_FALLING or points[3].edge ~= capture.EDGE_RISING then
        log.warn("ds18b20 presence incomplete")
        return
    end

    local wait_us = interval_us(points[1], points[2], meta.clk_hz)
    local low_us = interval_us(points[2], points[3], meta.clk_hz)
    if wait_us >= 15 and wait_us <= 60 and low_us >= 60 and low_us <= 240 then
        log.info("ds18b20 presence OK: wait=%.2f us low=%.2f us", wait_us, low_us)
    else
        log.warn("ds18b20 presence timing out of range: wait=%.2f us low=%.2f us", wait_us, low_us)
    end
end

local function crc8(data)
    local crc = 0
    for i = 1, #data do
        local b = string.byte(data, i)
        for _ = 1, 8 do
            local mix = (crc ~ b) & 1
            crc = crc >> 1
            if mix == 1 then
                crc = crc ~ 0x8C
            end
            b = b >> 1
        end
    end
    return crc
end

local function send_command(bus, command)
    local present, err = bus:reset()
    if present ~= true then
        return nil, err or "no device"
    end
    return bus:write(command)
end

local function read_temp(bus)
    local ok, err = send_command(bus, "\xCC\x44")
    if not ok then
        return nil, err
    end
    rt.delay(750)

    ok, err = send_command(bus, "\xCC\xBE")
    if not ok then
        return nil, err
    end
    local scratch
    scratch, err = bus:read(9)
    if not scratch then
        return nil, err
    end
    if crc8(scratch:sub(1, 8)) ~= string.byte(scratch, 9) then
        return nil, "crc"
    end

    local raw = string.unpack("<i2", scratch)
    return raw / 16
end

local function capture_and_read_temp()
    capture_presence()
    -- 单次捕获在应答结束后就可能返回，留出复位后的恢复时间。
    rt.delay(2)

    local bus, err = onewire.open(onewire.BY_PINNO, PIN)
    if not bus then
        log.error("ds18b20 onewire open PIN%d: %s", PIN, err)
        return
    end

    local temp
    temp, err = read_temp(bus)
    bus:close()
    if temp == nil then
        log.error("ds18b20 temp read: %s", err)
        return
    end
    log.info("ds18b20 temp=%.2f C", temp)
end

rt.task_start(function()
    while true do
        capture_and_read_temp()
        rt.delay(2000)
    end
end)
