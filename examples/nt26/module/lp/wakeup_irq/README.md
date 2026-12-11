# WAKEUP 引脚中断测试

使用支持 `lp.wkpad()` 第七个参数的 p027 固件。把按键接在 WAKEUP0（NT26 模组的 PIN 87）和 GND 之间，松开时由模组内部上拉。示例只配置这一根唤醒脚。

## 对比 AT 和 Lua 的波形

1. 停止脚本，发送 `AT+LP="normal"`，等 `AT+LP?` 返回 `"normal"`，再发送 `AT+WKPAD=0,1,0,1,1,0`。保留接线和探头位置，观察命令响应结束后的 WAKEUP0 波形。
2. 把 `TEST_MODE` 设为 `"config_only"` 运行脚本。它用同样的边沿和上下拉配置 WAKEUP0，关闭本脚本的引脚回调。观察 `READY` 之后的波形。
3. 把 `TEST_MODE` 设为 `"quiet"`（默认）。收到 `READY` 后先保持按键松开。Demo 在 10 秒内只计数，在窗口结束时打印一条 `SUMMARY`。松开时预期 `count=0 last_level=-1`。也可以重跑并在 10 秒内按一次，预期 `count=1 last_level=0`。机械按键抖动可能让计数增加多次。
4. 如要对比逐次打印，把 `TEST_MODE` 设为 `"trace"`。每次下降沿都会打印 `IRQ count=… pad=0 level=…`。用示波器同时测 WAKEUP0 和 UART1 TX，可以对照脉冲与串口发包的时序。

## 验证 Sleep1 唤醒

运行 `"trace"` 档之后，发送 `AT+LP="low_power"`。确认模组进入 Sleep1 后再按下按键。如果唤醒源是引脚，UART1 应打印 `[WKPAD] WAKE src=2 last_slp=2`。测试结束后用 `AT+LP="normal"` 切回常电。

`IRQ` 记录引脚中断和采样电平。`WAKE` 记录休眠恢复和唤醒来源。
