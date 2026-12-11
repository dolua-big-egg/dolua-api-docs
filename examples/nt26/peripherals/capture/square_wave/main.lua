-- 方波信号接 PIN23（GPIO2），信号源与模块共地。
-- 示例将普通 IO 域设为 3.3 V，输入高电平应为 3.3 V。

local capture = require("capture")
local gpio = require("gpio")
local info = require("info")
local log = require("log")
local rt = require("rt")

local PIN = 23
local TIMER_ID = 0
local MAX_PULSE_US = 1000000
local SIGNAL_TIMEOUT_MS = 3000
local REPORT_MS = 1000

local frequency_hz, duty_percent, last_sample_ms

local function on_period(points, meta)
    local rising, falling, next_rising = points[1], points[2], points[3]
    local high_ticks = (falling.tick - rising.tick) & 0xffffffff
    local period_ticks = (next_rising.tick - rising.tick) & 0xffffffff
    if high_ticks == 0 or high_ticks >= period_ticks then
        return
    end
    frequency_hz = meta.clk_hz / period_ticks
    duty_percent = high_ticks / period_ticks * 100
    last_sample_ms = info.tick_ms()
end

gpio.volt(gpio.NORMAL, 3.3)

local input, err = capture.open(capture.INPUT_PINNO, PIN, {
    timer = TIMER_ID,
    clk = capture.CLK_26M,
    edge = capture.EDGE_BOTH,
    pull = capture.PULL_DOWN,
    queue_size = 512,
    trigger = {
        -- 高脉冲提供上升沿和下降沿，再收下一个上升沿。
        prefix = { { level = 1, min_us = 1, max_us = MAX_PULSE_US } },
        finish = { after_edges = 1 },
        pulse = { min_us = 1, max_us = MAX_PULSE_US },
        timeout_us = MAX_PULSE_US + 1,
    },
    cb = on_period,
})
if not input then
    log.error("capture open failed: %s", tostring(err))
    return
end

local started, start_err = input:start({ max_posts = 4 })
if not started then
    input:close()
    log.error("capture start failed: %s", tostring(start_err))
    return
end

while true do
    rt.delay(REPORT_MS)
    local now = info.tick_ms()
    if last_sample_ms and now >= last_sample_ms and now - last_sample_ms < SIGNAL_TIMEOUT_MS then
        log.info("方波频率=%.3f Hz 高电平占空比=%.2f%%", frequency_hz, duty_percent)
    else
        log.info("等待有效方波")
    end
end
