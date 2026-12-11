-- NT26-PRO PIN54（GPIO3）。doEVK-Lierda-NT26 开发板对应 P73 的第 4 脚。
-- 先拔掉 CH390H INT 线。看到 READY 后，将该脚接 GND 半秒再松开。
-- 输入使用内部上拉，松开时为高电平。
local gpio = require("gpio")
local rt = require("rt")

local PIN_NO, GPIO_ID = 54, 3
local DEBOUNCE_MS, SAMPLE_MS = 10, 100
local TAG = "[GPIO3 IRQ]"

local input = assert(gpio.open(gpio.BY_PINNO, PIN_NO))
local gpio_id, pin_no = input:pins()
assert(gpio_id == GPIO_ID and pin_no == PIN_NO, "PIN54 与 GPIO3 的映射不符")
assert(input:config(false, false, gpio.PULL_UP), "配置 GPIO3 上拉输入失败")
rt.delay(DEBOUNCE_MS)

local rising, falling = 0, 0
local last_edge = "-"
local function on_edge(_, _, level)
    if level == 1 then
        rising = rising + 1
        last_edge = "rising"
    else
        falling = falling + 1
        last_edge = "falling"
    end
end
assert(input:reg(gpio.IRQ_BOTH, DEBOUNCE_MS, on_edge), "注册 GPIO3 双边沿回调失败")

local last_level = assert(input:get(), "读取 GPIO3 电平失败")
local last_count = 0
print(string.format("%s READY gpio=%d pin=%d level=%d debounce=%dms",
    TAG, gpio_id, pin_no, last_level, DEBOUNCE_MS))

while true do
    rt.delay(SAMPLE_MS)
    local level = assert(input:get(), "读取 GPIO3 电平失败")
    local count = rising + falling
    if level ~= last_level or count ~= last_count then
        print(string.format("%s level=%d callbacks=%d rising=%d falling=%d last=%s",
            TAG, level, count, rising, falling, last_edge))
        last_level, last_count = level, count
    end
end
