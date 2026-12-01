--[=[
  433 EV1527 读码
  ============================================================================
  433 接收头（超外差，有载波时 DATA 为高）DATA 接 PIN22，VCC 按模块供电，GND 共地。
  DATA 高电平须是 3.3V。不要再 gpio.open 同一颗脚。TIMER 用 0，避开仍要做 PWM 的那一路。

  接口和红外 demo 相同，参数按 EV1527：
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

  短脉冲约 200～500 µs，同步低电平约 10～15 ms。idle_ms 要比同步低更长，否则一帧会从同步间隙切开。
  一帧 24 位，先发高位：高 20 位是码号，低 4 位是按键。
    同步：高 1T + 低 31T
    0：高 1T + 低 3T
    1：高 3T + 低 1T
  按住不放会把同一帧再发出来，每解出一帧打一行。

  回调里只投递。解码在工作协程里做。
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

local function is_short(us)
    return us >= 120 and us <= 900
end

local function is_sync_low(us)
    return us >= 6000 and us <= 20000
end

-- 0：短高 + 约 3 倍低。1：约 3 倍高 + 短低。比值容错，不把绝对脉宽写死。
local function classify(high_us, low_us)
    if is_short(high_us) and low_us >= high_us * 2 and low_us <= high_us * 5 then
        return 0
    end
    if is_short(low_us) and high_us >= low_us * 2 and high_us <= low_us * 5 then
        return 1
    end
    return nil
end

local session
local prev_tick
local state = "idle"
local nbits = 0
local bits = {}
local bit_high = nil
local last_high = nil

local function reset_decoder()
    state = "idle"
    nbits = 0
    bits = {}
    bit_high = nil
end

local function start_frame()
    state = "bits"
    nbits = 0
    bits = {}
    bit_high = nil
end

local function emit_frame()
    local code = 0
    for i = 1, 24 do
        code = code * 2
        if bits[i] == 1 then
            code = code + 1
        end
    end
    local addr = math.floor(code / 16)
    local key = code % 16
    log.info("EV1527 码号=0x%05X(%d) 按键=%d", addr, addr, key)
    reset_decoder()
end

local function feed(is_low, us)
    if not is_low then
        last_high = us
        if state == "bits" then
            bit_high = us
        end
        return
    end

    if last_high and is_short(last_high) and is_sync_low(us) then
        start_frame()
        return
    end

    if state ~= "bits" or not bit_high then
        if state == "bits" then
            reset_decoder()
        end
        return
    end

    local bit = classify(bit_high, us)
    bit_high = nil
    if bit == nil then
        reset_decoder()
        return
    end
    nbits = nbits + 1
    bits[nbits] = bit
    if nbits == 24 then
        emit_frame()
    end
end

local function on_edge(tick, edge, clk_hz)
    if prev_tick ~= nil and clk_hz and clk_hz > 0 then
        local us = u32sub(tick, prev_tick) * 1000000 / clk_hz
        -- 接收头有载波为高。上升沿结束的是低电平。
        feed(edge == capture.EDGE_RISING, us)
    end
    prev_tick = tick
end

rt.task_start(function()
    while true do
        local ok, ev = rt.mbox_recv("ev1527")
        if ok and ev then
            if ev.session ~= session or (ev.lost_before or 0) ~= 0 then
                reset_decoder()
                prev_tick = nil
                last_high = nil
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
                last_high = nil
            end
        end
    end
end)

local input, err = capture.open(capture.INPUT_PINNO, PIN, {
    timer = TIMER_ID,
    clk = capture.CLK_26M,
    edge = capture.EDGE_BOTH,
    queue_size = 512,
    threshold = 64,
    cb = function(points, meta)
        rt.mbox_send("ev1527", {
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
    local started, start_err = input:start({ idle_ms = 30, max_posts = 16 })
    if not started then
        log.error("capture start failed: %s", tostring(start_err))
    else
        local info = input:info()
        log.info("433 capture pin=%s timer=%s clk_hz=%s",
                 tostring(PIN), tostring(info.timer), tostring(info.clk_hz))
        log.info("press an EV1527 remote")
    end
end

while true do
    rt.delay(10000)
end
