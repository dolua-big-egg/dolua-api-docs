--[=[
  EV1527 读码。433 接收头 DATA 接 PIN23（GPIO2），GND 共地，DATA 高电平须为 3.3 V。
  TIMER0 由 capture 使用。请释放 PIN23 上的 UART1 硬件流控及其他复用功能。

  C 层找高 1T、低 31T 的同步头，接着抓 24 位所需的 48 个边沿。
  Lua 检查每位的高低脉宽比例，并输出高 20 位码号和低 4 位按键。
  同一码号、同一按键的相邻帧间隔不足 DEBOUNCE_MS 时，只上报第一帧。
  将 DEBOUNCE_MS 设为 0 可查看每一帧。
]=]

local rt = require("rt")
local log = require("log")
local capture = require("capture")
local gpio = require("gpio")
local info = require("info")

local PIN = 23
local TIMER_ID = 0
local DEBOUNCE_MS = 200  -- 设为 0 关闭防抖
local BITS = 24
local BODY_EDGES = BITS * 2
local FRAME_POINTS = 3 + BODY_EDGES
local io_volts = gpio.volt(gpio.NORMAL, 3.3)

local function pulse_us(first, last, clk_hz)
    return ((last.tick - first.tick) & 0xffffffff) * 1000000 / clk_hz
end

local function decode(points, clk_hz)
    if #points ~= FRAME_POINTS then
        return nil
    end
    local unit = pulse_us(points[2], points[3], clk_hz) / 31
    local code = 0
    for i = 3, FRAME_POINTS - 2, 2 do
        local high = pulse_us(points[i], points[i + 1], clk_hz)
        local low = pulse_us(points[i + 1], points[i + 2], clk_hz)
        local short = math.min(high, low)
        local long = math.max(high, low)
        if short < unit * 0.5 or short > unit * 1.7 or
           long < short * 2 or long > short * 5 or
           long < unit * 1.8 or long > unit * 4.5 then
            return nil
        end
        code = code * 2 + (high > low and 1 or 0)
    end
    return code >> 4, code & 0xf
end

rt.task_start(function()
    local last_addr, last_key, last_ms
    while true do
        local ok, ev = rt.mbox_recv("ev1527")
        if ok and ev then
            local addr, key = decode(ev.points, ev.clk_hz)
            if addr then
                local now = ev.received_ms
                local repeated = DEBOUNCE_MS > 0 and addr == last_addr and key == last_key
                    and now >= last_ms and now - last_ms < DEBOUNCE_MS
                last_addr, last_key, last_ms = addr, key, now
                if not repeated then
                    log.info("EV1527 码号=0x%05X(%d) 按键=%d", addr, addr, key)
                end
            end
        end
    end
end)

local input, err = capture.open(capture.INPUT_PINNO, PIN, {
    timer = TIMER_ID,
    clk = capture.CLK_26M,
    edge = capture.EDGE_BOTH,
    pull = capture.PULL_DOWN,
    queue_size = 512,
    trigger = {
        prefix = {
            { level = 1, min_us = 160, max_us = 750 },
            { level = 0, min_us = 7000, max_us = 18000 },
        },
        finish = { after_edges = BODY_EDGES },
        pulse = { min_us = 140, max_us = 2000 },
        max_gap_us = 3000,
        timeout_us = 60000,
    },
    cb = function(points, meta)
        rt.mbox_send("ev1527", {
            points = points,
            clk_hz = meta.clk_hz,
            received_ms = info.tick_ms(),
        })
    end,
})
if not input then
    log.error("capture open failed: %s", tostring(err))
else
    local started, start_err = input:start({ max_posts = 16 })
    if not started then
        log.error("capture start failed: %s", tostring(start_err))
    else
        local status = input:info()
        log.info("433 capture pin=%s timer=%s clk_hz=%s io_v=%.2f pull=down",
                 tostring(PIN), tostring(status.timer), tostring(status.clk_hz), io_volts)
        log.info("等待 EV1527 遥控器")
    end
end

while true do
    rt.delay(10000)
end
