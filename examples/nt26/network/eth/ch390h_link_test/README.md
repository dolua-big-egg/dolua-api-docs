# CH390H 网口双向长测

配套 Windows 上位机在本工作区的 [tools/ch390h_link_test](../../../../../../tools/ch390h_link_test)。测试使用 p027 的 `eth.listen()`，SPI0 固定请求 24 MHz，启动失败时会报错。

1. 停止原来的 DHCP 示例，运行本工程。首次切换到 ETH 时要应用 `rtu_config.conf` 并重启。CH390H 供电和接线沿用已有测试，CS 为 GPIO8，INT 为 GPIO3。
2. 电脑网线直连 CH390H，以太网设为自动获取 IPv4。确认拿到 `192.168.4.100`～`192.168.4.115`，UART1 出现 `等待上位机 192.168.4.1:3901`。
3. 打开 Windows 上位机，保留目标 `192.168.4.1:3901`。本机 IPv4 可留空。如果电脑有多个网卡或路由冲突，填入这块以太网获得的地址。
4. 设置测试时长并开始。断线后上位机自动重连，CSV 保留整个测试的累计值。退出前点停止，可以从上位机打开 CSV 目录。

错帧率根据接收端统计的「校验或序号异常帧数 ÷ 已接收帧数」计算。接收端校验帧头、序号和全部测试负载。连接结束时仍未得到模组接收报告的帧单独计入未确认。TCP 的底层重传由协议栈处理，因此这里统计的是应用层完整性和连接稳定性，不能据此推算物理层误码率。界面速率包含测试帧头。

上位机显示 SPI 请求值。驱动回报的分频频率在固件启动日志的 `[hal_spi] bus request=... actual=... Hz`。如果要获得线上 SCK 频率，直接测 SPI0 SCK。

## 掉链现场日志

本工程的 `rtu_config.conf` 将系统日志和 Lua `print` 都输出到 UART1。沿用已烧录的配置时，发 `AT+LOG=1` 将系统日志切到 UART1。开始计时前确认 UART1 能看到固件的 `[ch390h] heartbeat`。新固件在网口启动、PHY 状态变化和故障恢复前以 `[ch390h]` 输出寄存器快照，每 60 秒输出一条 `heartbeat`。

Lua 也会通过 `print` 记录观测到的 `PHY link=up/down`，包括空载等待上位机时。状态来自驱动约每 200 ms 刷新的结果。要捕捉更短的跌压，使用示波器在 CH390H 电源处触发，并同步观察 `RESET_N`。若 NT26 整机重启，串口会重新出现开机提示，此时可用 `AT+RSTREASON` 查询上次复位原因。

| 日志字段 | 含义 |
| --- | --- |
| `NSR`、`GPR`、`NCR` | 链路、PHY 供电和控制状态。快照完整时，`NSR & 0x40` 为链路位，`GPR & 0x01` 为 PHY 掉电位 |
| `ISR`、`IMR`、`RCR`、`TCR`、`int` | 中断状态、屏蔽、收发控制和 INT 脚采样值 |
| `read`、`spi_ret`、`ID` | 成功读取的寄存器数、首次读取错误、芯片 ID。完整快照为 `read=11/11`，CH390H 的 ID 为 `001C5191` |
| `recovery requested`、`before-recovery`、`recovery done/failed` | 触发恢复的来源、复位前快照和恢复结果 |
| `lwip post/callback pending >=2s` | 网口线程等待消息投递或 lwIP 回调执行超过 2 秒 |

掉链时连续两次读到 `GPR` 的 PHY 掉电位会打印 `recovery requested src=phy-power-down ret=-11`，并在 `before-recovery` 快照后重新初始化 CH390H。自动回连后，上位机的断线次数和 CSV 仍记录这一轮故障。

复现时保留掉灯前后的 UART1 日志和上位机 CSV，再复位板子。
