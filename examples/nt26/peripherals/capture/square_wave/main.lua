-- 用一根跳线连接 PIN54（GPIO3，PWM 输出）和 PIN23（GPIO2，capture 输入）。
-- UART1 使用 115200 8N1，无流控。发送 PWM 1000 可将 PWM 改为 1000 Hz。
-- 高频 PWM 继续输出，回环捕获只在设定频率不超过 1 kHz 时运行。
-- 测外部方波时设 PWM_ENABLED = false，外部信号接 PIN23，信号源与模块共地。
-- 示例将普通 IO 域设为 3.3 V。

local capture = require("capture")
local gpio = require("gpio")
local info = require("info")
local log = require("log")
local pwm = require("pwm")
local rt = require("rt")
local rtu = require("rtu")
local uart = require("uart")

local CAPTURE_PIN = 23
local CAPTURE_TIMER = 0
local PWM_ENABLED = true
local PWM_PIN = 54  -- TIMER2
local PWM_HZ = 240
local PWM_DUTY = 50
local PWM_MAX_HZ = 13000000  -- 26 MHz、50% 占空比时每周期至少两个 tick
local CAPTURE_MAX_PWM_HZ = 1000
local UART_ID = uart.UART1
local MAX_PULSE_US = 1000000
local SIGNAL_TIMEOUT_MS = 3000
local REPORT_MS = 1000

local frequency_hz, duty_percent, last_sample_ms
local capture_running = false

local function on_period(points, meta)
    if not capture_running then
        return
    end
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

if PWM_ENABLED then
    local ok, uart_err = uart.config(UART_ID, {
        baudrate = 115200,
        data_bits = 8,
        stop_bits = 1,
        parity = 0,
        flow_control = 0,
    })
    if not ok then
        log.error("UART1 配置失败 %s", tostring(uart_err))
        return
    end
end

local input, err = capture.open(capture.INPUT_PINNO, CAPTURE_PIN, {
    timer = CAPTURE_TIMER,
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

local function start_capture()
    local started, start_err = input:start({ max_posts = 4 })
    capture_running = started == true
    return started, start_err
end

if not PWM_ENABLED or PWM_HZ <= CAPTURE_MAX_PWM_HZ then
    local started, start_err = start_capture()
    if not started then
        input:close()
        log.error("capture start failed: %s", tostring(start_err))
        return
    end
end

local output
if PWM_ENABLED then
    local ok, pwm_err = pcall(function()
        output = pwm.open(pwm.INPUT_PINNO, PWM_PIN)
        output:start({
            mode = pwm.MODE_TIMER,
            clk = pwm.CLK_26M,
            freq = PWM_HZ,
            duty = PWM_DUTY,
        })
        uart.reg(UART_ID, function(id, data)
            if not data:find("%S") then
                return
            end
            local hz = tonumber(data:match("^%s*[Pp][Ww][Mm][ \t]+(%d+)%s*$"))
            if not hz or hz < 1 or hz > PWM_MAX_HZ then
                uart.write(id, ("ERR send PWM <1-%d Hz>\r\n"):format(PWM_MAX_HZ))
                return
            end

            -- 先关捕获中断，再改输出频率。重新采集时从新周期开始。
            if capture_running then
                capture_running = false
                input:stop()
            end
            last_sample_ms = nil
            if not output:set_freq(hz) then
                uart.write(id, "ERR PWM set_freq failed\r\n")
                return
            end
            if hz <= CAPTURE_MAX_PWM_HZ then
                local started, start_err = start_capture()
                if not started then
                    uart.write(id, ("ERR PWM %d Hz set, capture start failed: %s\r\n")
                        :format(hz, tostring(start_err)))
                    return
                end
            end
            uart.write(id, ("OK PWM %d Hz\r\n"):format(hz))
        end)
    end)
    if not ok then
        if output then
            output:close()
        end
        input:close()
        log.error("PWM 回环初始化失败 %s", tostring(pwm_err))
        return
    end
    rtu.option("pass_up", false)
    rtu.option("pass_down", false)
    log.info("回环 PIN%d -> PIN%d，PWM %d Hz，设定占空比 %d%%",
             PWM_PIN, CAPTURE_PIN, PWM_HZ, PWM_DUTY)
    log.info("UART1 115200 8N1，发送 PWM 1000 可设置频率")
end

while true do
    rt.delay(REPORT_MS)
    local now = info.tick_ms()
    if not capture_running then
        log.info("回环捕获已暂停")
    elseif last_sample_ms and now >= last_sample_ms and now - last_sample_ms < SIGNAL_TIMEOUT_MS then
        log.info("方波频率=%.3f Hz 高电平占空比=%.2f%%", frequency_hz, duty_percent)
    else
        log.info("等待有效方波")
    end
end
