# CH390H 网关功能测试

用网线直连电脑与 NT26，电脑有线网卡设为自动获取 IPv4。下载 Lua 工程后，等待串口显示 `link_up=true`、`at_listening=true`，并确认蜂窝已联网。网口 AT 服务用于这根直连测试线。

CH390H 初始化失败时，例程会打印每次自检结果，并间隔 750 ms 重试，最多尝试 6 次。串口显示网关服务未启动时，可从前面的自检行确认 ID 或 MAC 的读值。

在工程目录执行：

```powershell
pwsh -NoProfile -File .\pc_check.ps1
```

运行电脑脚本前，先断开 NetAssist 等已经连到 9000 的客户端。网口 AT 服务一次处理一个连接。

| 测试 | 通过条件 |
| --- | --- |
| DHCP | 电脑拿到 `192.168.4.100～115` 中的地址，DHCP 服务器和默认网关均为 `192.168.4.1` |
| LAN ICMP | 电脑收到 NT26 网关的 Ping 应答 |
| LAN TCP AT | 直连 `192.168.4.1:9000`，发送 `AT` 并收到 `OK` |
| 4G CID 1 | 通过同一 AT 入口查询 `AT+CGACT`，收到 `+CGACT: 1,1` |
| Wired UDP DNS | 电脑从有线网卡向该网卡配置的 IPv4 DNS 发送 UDP 查询并收到应答 |
| 4G NAT HTTPS | 电脑解析 `www.baidu.com` 的 IPv4，再将 HTTPS 连接绑定到有线网卡，经 NT26 网关收到 HTTP 200 |

功能例程固定使用 SPI0 1 MHz、GPIO3 INT 和蜂窝 IPv4 PDP CID 1。UDP DNS 阶段直接查询有线网卡配置的 DNS，HTTPS 阶段将连接绑定到有线接口。若有线端在蜂窝 DNS 就绪前取租约，服务器会先提供最多 30 秒的租约，蜂窝 DNS 就绪后将在续租时发放。需要立即验证时，可用 `ipconfig /renew "以太网 16"` 更新有线租约，名称按电脑上的网卡名称填写。

新固件在 UART1 记录 NAT 计数。通过 `wan_ip` 查看 CID 1 的原生 IPv4，通过 `lan_in` 看请求是否进入 NAT，通过 `wan_out` 和 `lan_out` 对照发往蜂窝和返给电脑的次数。具体字段见 [eth.status](../../../../../docs/dolua-api/nt26/api/network/eth.md#状态与停止)。
