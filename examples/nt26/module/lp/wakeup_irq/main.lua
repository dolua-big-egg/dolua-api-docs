local lp = require("lp")
local log = require("log")
local rt = require("rt")

-- config_only 只配置引脚，quiet 静默计数，trace 每次中断打印。
local TEST_MODE = "quiet"
local OBSERVE_MS = 10000
local PAD = 0
local irq_count = 0
local last_level = -1

assert(TEST_MODE == "config_only" or TEST_MODE == "quiet" or TEST_MODE == "trace",
    "invalid wakeup IRQ test mode")

if TEST_MODE ~= "trace" then
    assert(lp.get_mode() == lp.MODE_NORMAL, 'run AT+LP="normal" before the comparison test')
end

local function log_ready()
    log.info("[WKPAD] READY mode=normal pad=%d test=%s", PAD, TEST_MODE)
end

local function on_wkpad_irq(pad, level)
    irq_count = irq_count + 1
    last_level = level
    if TEST_MODE == "trace" then
        log.info("[WKPAD] IRQ count=%d pad=%d level=%d", irq_count, pad, level)
    end
end

-- 两个对照档使用同一组唤醒参数。
local callback
if TEST_MODE ~= "config_only" then
    callback = on_wkpad_irq
end
lp.wkpad(PAD, true, false, true, true, false, callback)

local cfg = lp.wkpad(PAD)
assert(cfg.enable and cfg.neg and not cfg.pos and cfg.pull_up and not cfg.pull_down,
    "WAKEUP0 configuration readback mismatch")

if TEST_MODE ~= "trace" then
    log_ready()
    if TEST_MODE == "quiet" then
        rt.delay(OBSERVE_MS)
        log.info("[WKPAD] SUMMARY count=%d last_level=%d", irq_count, last_level)
    end
    rt.delay(-1)
    return
end

lp.reg_netcb(function(event, value)
    if event == lp.WAKE then
        log.info("[WKPAD] WAKE src=%d last_slp=%d", value, lp.last_slp())
    elseif event == lp.MODE_CHANGE then
        if value == lp.MODE_NORMAL then
            log_ready()
        else
            log.info("[WKPAD] MODE mode=%d", value)
        end
    end
end)

if lp.get_mode() == lp.MODE_NORMAL then
    log_ready()
else
    lp.set_mode(lp.MODE_NORMAL)
end

rt.delay(-1)
