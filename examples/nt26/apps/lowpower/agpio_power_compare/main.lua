-- AGPIO 休眠功耗对比：MODE_LOW_POWER_2 当前对应 CFUN=0 + Sleep1。
-- TEST_CASE=0 自动跑 A/B/C；1/2/3 只测对应一组。窗口内不打印、不周期喂狗。
-- 需要包含 lp.io_hold / lp.agpio_sleep_power 的新版固件。
local rt = require("rt")
local log = require("log")
local lp = require("lp")

local TEST_CASE = 0
local WINDOW_MS = 120000
local START_DELAY_MS = 15000 -- 留出拔掉 USB/VBUS 的时间

assert(type(lp.io_hold) == "function", "firmware missing lp.io_hold")
assert(type(lp.agpio_sleep_power) == "function", "firmware missing lp.agpio_sleep_power")
assert(TEST_CASE >= 0 and TEST_CASE <= 3 and TEST_CASE % 1 == 0, "TEST_CASE must be 0..3")

local cases = {
    {name = "A: hold ON, AGPIO power ON", hold = true, power = true},
    {name = "B: hold OFF, AGPIO power ON", hold = false, power = true},
    {name = "C: hold OFF, AGPIO power OFF", hold = false, power = false},
}

local previous = {
    hold = lp.io_hold(),
    power = lp.agpio_sleep_power(),
    mode = lp.get_mode(),
}
local wake_count = 0
local last_wake = -1

-- 只收集结果，禁止在每次唤醒时打印，把测量窗口保持安静。
lp.reg_netcb(function(state, extra)
    if state == lp.WAKE then
        wake_count = wake_count + 1
        last_wake = extra
    end
end)

local function run_case(index)
    local item = cases[index]
    lp.io_hold(item.hold)
    lp.agpio_sleep_power(item.power)
    wake_count = 0
    last_wake = -1
    log.info("[agpio] %s, window=%d ms; measure stable floor after UART settles",
        item.name, WINDOW_MS)
    assert(lp.io_hold() == item.hold and lp.agpio_sleep_power() == item.power,
        "sleep IO policy readback failed")

    rt.delay(WINDOW_MS)

    -- 开始/结束打印会产生电流尖峰；记录两者之间的稳定平台值。
    log.info("[agpio] end %d: last_slp=%d sleep_ms=%d wake_events=%d wake_src=%s",
        index, lp.last_slp(), lp.sleep_ms(), wake_count, tostring(last_wake))
end

local ok, err = pcall(function()
    log.info("[agpio] unplug USB/VBUS; starting in %d ms", START_DELAY_MS)
    -- 测试全程使用同一个离网档；切组不切回常电，避免重复驻网干扰。
    lp.set_mode(lp.MODE_LOW_POWER_2)
    rt.delay(START_DELAY_MS)
    if TEST_CASE == 0 then
        for index = 1, #cases do
            run_case(index)
        end
    else
        run_case(TEST_CASE)
    end
end)

-- 正常完成或脚本报错，均恢复运行本例前的供电/保持策略及目标模式。
lp.agpio_sleep_power(previous.power)
lp.io_hold(previous.hold)
lp.set_mode(previous.mode)
log.info("[agpio] restored: hold=%s sleep_power=%s mode=%d",
    tostring(lp.io_hold()), tostring(lp.agpio_sleep_power()), lp.get_mode())
if not ok then
    log.error("[agpio] test failed: %s", tostring(err))
end
rt.delay(-1)
