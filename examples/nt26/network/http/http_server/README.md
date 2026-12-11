# CH390H HTTP 后台

使用带 `http.server`、`info.attach` 及 `info.serv_cell().mcc_text/mnc_text` 的 NT26-PRO 固件。打开本目录工程，将主文件、配置及内置文件一起下载。本例程 1.1.0 增加蜂窝信息；从初版升级需更新固件，并重新下载 `main.lua` 和 `admin.html`。

- `admin.html` 已加入“内置文件系统”，存储位置为 **blob**，必须勾选。对应 Lua 写法为 `{ublob="admin.html"}`。
- SPI0 默认 1 MHz、软件 CS GPIO8，INT 沿用网关接线 GPIO5/PIN81。INT 若接 GPIO3/PIN54，请修改 `pins.irq`。
- CSS→PIN66、SDI→PIN67、SDO→PIN28、SCK→PIN29，3.3 V 供电并共地。
- 电脑有线直连，IPv4 和 DNS 设置自动获取，地址池为 192.168.4.100～115。
- 浏览器地址栏输入 **http://192.168.4.1/**。这是设备本地地址，不要作为搜索关键词，也不要改成 HTTPS。

页面显示网口、IMEI、ICCID、IMSI、固件/SDK 版本、运行时间、射频功能、EPS 注册、分组域附着、CID 1 PDP、APN 配置、CSQ/SNR/RSRP/RSRQ，以及服务小区 MCC/MNC/TAC/ECI。可向 `/api/echo` 发送文本，验证浏览器与 Lua 的双向通信。后台页面只依赖设备本地文件，蜂窝未驻网时也能访问。NAT 和 TCP 9000 AT 服务同时保留。

| 地址 | 来源 |
| --- | --- |
| `/`、`/admin.html` | 内置文件 `admin.html` |
| `/hello` | Lua HTML 字符串 |
| `/api/status` | Lua 回调生成 JSON |
| `/api/echo` | POST 请求体原样返回 |

`GET /api/status` 保留原 `eth.status()` 顶层字段，新增：

| 字段 | 内容 |
| --- | --- |
| `device` | `imei/iccid/imsi` 为字符串，避免数字精度丢失；`firmware` 来自 `sys.version()`；`uptime_ms` 为系统运行计数 |
| `cellular` | `registration`（CEREG）、`attach`（CGATT）、`pdp`（CID 1）、`cfun`、`apn` |
| `cellular.signal` | `csq`、`snr_db`（dB）、`rsrp_raw/rsrq_raw`（协议栈档位，**不是 dBm/dB**） |
| `cellular.serving_cell` | `mcc_text/mnc_text` 为保留前导零的 PLMN 字符串；`tac/cell_id` 为整数，其余字段见 `info.serv_cell` |
| `sample` | `ready/busy/stale`、`age_ms`、`interval_ms`、`errors`（未获得结果的查询名） |

设备完成一轮采样后等待 10 秒再采样，网页在可见时每 5 秒读取缓存，也可手动刷新。HTTP 回调不触发蜂窝查询；采样协程每查完一项让出调度，但单项 `info.*` 查询本身仍是同步阻塞。没有启用较慢的邻区扫描。停止 HTTP 后采样协程退出。

未就绪/失败字段可能缺省；状态查询失败为 `-1`，CSQ 的 `99`、RSRP/RSRQ 的 `127` 在页面显示“未知”。每轮整体替换缓存，不把上轮的卡号/小区当成本轮结果。`sample.stale` 在未完成首轮、采样超过 30 秒或系统计数回卷时为 true。注册、附着、PDP 激活单独显示，PDP 激活不保证公网可达。APN 只显示配置的名称，不返回鉴权用户名或密码。

服务对象自动创建一个协程。`server:status()` 查看监听状态；`server:stop()` 仅停止 HTTP。拔线后重新插线会恢复监听，`eth.stop()` 会结束该 HTTP 服务，重新启动 ETH 后需再次创建 server。

如需使用域名，可在测试电脑 hosts 中添加 `192.168.4.1 nt26.test`，然后访问 `http://nt26.test/`；也可在自己的 DNS 中配置对应 A 记录。此例程不提供 DNS/mDNS，也不会劫持其他域名。

当前为本地 HTTP 接口示例，不含登录认证或设备参数保存。把自有页面替换为同名 `admin.html`，重新下载内置文件即可更新页面。更多配置及限制见 [http API](../../../../../docs/dolua-api/nt26/api/network/http.md)。
