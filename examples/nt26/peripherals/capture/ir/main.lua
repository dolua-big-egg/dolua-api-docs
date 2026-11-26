--[=[
  红外 NEC 读码
  ============================================================================
  红外接收头（如 VS1838，解调后空闲为高）DATA 接 PIN22，VCC 接 3.3V，GND 共地。
  不要再 gpio.open 同一颗脚。TIMER 用 0，避开仍要做 PWM 的那一路。

  接口以当前固件 capture 为准：
    open(type, id, cfg)  占用脚和 TIMER，cfg 里给 timer / queue_size / threshold / cb
    start({ idle_ms, max_posts })  开始这一轮
    回调 cb(points, meta)
      points[i].tick   32 位计数
      points[i].edge   capture.EDGE_RISING / EDGE_FALLING
      meta.session     本轮编号，变了就重新对齐
      meta.clk_hz      计数时钟
      meta.lost_before 本批之前丢掉的点数，非 0 先丢掉半帧
      meta.lost_after  本批之后丢掉的点数，处理完本批再丢掉半帧
      meta.reason      threshold / idle / stop / overflow

  回调里只投递。解 NEC 在工作协程里做。
]=]

local rt = require("rt")
local log = require("log")
local capture = require("capture")

local PIN = 22
local TIMER_ID = 0

local function u32sub(a, b)
    local d = a - b
    if d < 0 then
        d = d + 4294967296
    end
    return d
end

local function take8(bits, from)
    local value = 0
    local mul = 1
    for i = from, from + 7 do
        if bits[i] == 1 then
            value = value + mul
        end
        mul = mul * 2
    end
    return value
end

local session
local prev_tick
local state = "idle"
local bits = {}
local nbits = 0
local last_addr
local last_cmd

local function reset_decoder()
    state = "idle"
    nbits = 0
    bits = {}
end

local function emit_frame()
    local addr = take8(bits, 1)
    local addr_inv = take8(bits, 9)
    local cmd = take8(bits, 17)
    local cmd_inv = take8(bits, 25)
    local addr_ok = (addr + addr_inv) == 255
    local cmd_ok = (cmd + cmd_inv) == 255
    last_addr = addr
    last_cmd = cmd
    log.info("NEC addr=0x%02X cmd=0x%02X addr_ok=%s cmd_ok=%s",
             addr, cmd, tostring(addr_ok), tostring(cmd_ok))
    reset_decoder()
end

local function feed(is_low, us)
    if state == "idle" then
        if is_low and us >= 7000 and us <= 11000 then
            state = "leader"
        end
        return
    end

    if state == "leader" then
        if (not is_low) and us >= 3500 and us <= 6000 then
            state = "bits"
            nbits = 0
            bits = {}
        elseif (not is_low) and us >= 1500 and us <= 3000 then
            if last_addr ~= nil then
                log.info("NEC repeat addr=0x%02X cmd=0x%02X", last_addr, last_cmd)
            else
                log.info("NEC repeat")
            end
            reset_decoder()
        else
            reset_decoder()
            if is_low and us >= 7000 and us <= 11000 then
                state = "leader"
            end
        end
        return
    end

    if is_low then
        if us < 300 or us > 900 then
            reset_decoder()
        end
        return
    end

    local bit = nil
    if us >= 300 and us <= 900 then
        bit = 0
    elseif us >= 1100 and us <= 2300 then
        bit = 1
    end
    if bit == nil then
        reset_decoder()
        return
    end
    nbits = nbits + 1
    bits[nbits] = bit
    if nbits == 32 then
        emit_frame()
    end
end

local function on_edge(tick, edge, clk_hz)
    if prev_tick ~= nil then
        local us = u32sub(tick, prev_tick) * 1000000 / clk_hz
        -- 接收头空闲为高。上升沿结束的是低电平（载波段）。
        feed(edge == capture.EDGE_RISING, us)
    end
    prev_tick = tick
end

rt.task_start(function()
    while true do
        local ok, ev = rt.mbox_recv("ir")
        if ok and ev then
            if ev.session ~= session or (ev.lost_before or 0) ~= 0 then
                reset_decoder()
                prev_tick = nil
            end
            session = ev.session
            local points = ev.points or {}
            for i = 1, #points do
                local point = points[i]
                on_edge(point.tick, point.edge, ev.clk_hz)
            end
            if (ev.lost_after or 0) ~= 0 then
                reset_decoder()
                prev_tick = nil
            end
        end
    end
end)

local input, err = capture.open(capture.INPUT_PINNO, PIN, {
    timer = TIMER_ID,
    clk = capture.CLK_26M,
    edge = capture.EDGE_BOTH,
    queue_size = 512,
    threshold = 128,
    cb = function(points, meta)
        rt.mbox_send("ir", {
            points = points,
            session = meta.session,
            clk_hz = meta.clk_hz,
            lost_before = meta.lost_before,
            lost_after = meta.lost_after,
            reason = meta.reason,
            seq = meta.seq,
        })
    end,
})
if not input then
    log.error("capture open failed: %s", tostring(err))
else
    local started, start_err = input:start({ idle_ms = 15, max_posts = 16 })
    if not started then
        log.error("capture start failed: %s", tostring(start_err))
    else
        local info = input:info()
        log.info("ir capture pin=%s timer=%s clk_hz=%s",
                 tostring(PIN), tostring(info.timer), tostring(info.clk_hz))
        log.info("press an NEC remote")
    end
end

while true do
    rt.delay(10000)
end
