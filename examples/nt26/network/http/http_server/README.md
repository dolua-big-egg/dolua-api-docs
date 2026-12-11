# CH390H HTTP 后台

使用带 `http.server` 的 NT26-PRO 固件。打开本目录工程，将主文件、配置及内置文件一起下载。

- `admin.html` 已加入“内置文件系统”，存储位置为 **blob**，必须勾选。对应 Lua 写法为 `{ublob="admin.html"}`。
- SPI0 默认 1 MHz、软件 CS GPIO8，INT 沿用网关接线 GPIO5/PIN81。INT 若接 GPIO3/PIN54，请修改 `pins.irq`。
- CSS→PIN66、SDI→PIN67、SDO→PIN28、SCK→PIN29，3.3 V 供电并共地。
- 电脑有线直连，IPv4 和 DNS 设置自动获取，地址池为 192.168.4.100～115。
- 浏览器地址栏输入 **http://192.168.4.1/**。这是设备本地地址，不要作为搜索关键词，也不要改成 HTTPS。

页面显示网口状态，并可向 `/api/echo` 发送文本，验证浏览器与 Lua 的双向通信。后台页面只依赖设备本地文件，蜂窝未驻网时也能访问。NAT 和 TCP 9000 AT 服务同时保留。

| 地址 | 来源 |
| --- | --- |
| `/`、`/admin.html` | 内置文件 `admin.html` |
| `/hello` | Lua HTML 字符串 |
| `/api/status` | Lua 回调生成 JSON |
| `/api/echo` | POST 请求体原样返回 |

服务对象自动创建一个协程。`server:status()` 查看监听状态；`server:stop()` 仅停止 HTTP。拔线后重新插线会恢复监听，`eth.stop()` 会结束该 HTTP 服务，重新启动 ETH 后需再次创建 server。

如需使用域名，可在测试电脑 hosts 中添加 `192.168.4.1 nt26.test`，然后访问 `http://nt26.test/`；也可在自己的 DNS 中配置对应 A 记录。此例程不提供 DNS/mDNS，也不会劫持其他域名。

当前为本地 HTTP 接口示例，不含登录认证或设备参数保存。把自有页面替换为同名 `admin.html`，重新下载内置文件即可更新页面。更多配置及限制见 [http API](../../../../../docs/dolua-api/nt26/api/network/http.md)。
