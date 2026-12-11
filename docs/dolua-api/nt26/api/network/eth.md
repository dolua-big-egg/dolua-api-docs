# eth

`eth` 用于配置 NT26-PRO 上通过 SPI 连接的 CH390H，可探测硬件、接入有线局域网、提供 DHCP 和 4G IPv4 上网，并监听来自网线的 TCP 连接。

## 启用

将下面配置放入 `/rtu_config.cfg`，然后重启。外部网络接入的选择在开机时生效。见 [rtu_config.cfg](../rtu_config/rtu_config.md#282-network)。

```ini
[network]
external=eth
```

## `eth.config(cfg)`

校验并保存当前 Lua 虚拟机内的硬件与网络配置。成功返回 `true`。每次成功调用会替换整份配置，硬件在调用 `eth.test()` 或 `eth.start()` 时打开。

| 字段 | 类型 | 说明 |
| --- | --- | --- |
| `chip` | string | 必填，填 `"ch390h"` |
| `spi.id` | integer | 必填，`0` 为 SPI0，`1` 为 SPI1 |
| `spi.bus_hz` | integer | 可选，请求的 SPI 时钟，单位 Hz，范围 1～72000000，默认 5000000，实际频率由 SPI 控制器分频决定 |
| `pins.cs` | integer | 必填，低电平有效的片选 GPIO |
| `pins.irq` | integer | 可选，接 CH390H 的高有效 INT。上升沿唤醒以太网收包任务 |
| `pins.reset` | integer | 可选，低电平有效的复位 GPIO |
| `pins.power` | integer | 可选，板上供电使能 GPIO |
| `pins.power_active_low` | boolean | 可选，供电使能低电平有效时填 `true`，默认 `false` |

`pins` 内填写 GPIO 编号。可选引脚按实际接线填写，省略表示不使用对应 GPIO。SCLK、MOSI、MISO 由 `spi.id` 的硬件映射决定。初次联调可使用默认 5 MHz，调高时请按板上 CH390H 的 VDDIO 和布线核对时钟上限。使用 SPI0 时注意与 UART2 的出厂复用冲突，使用 SPI1 时注意 USIM2 复用。见 [SPI 引脚与时钟](../peripherals/spi.md) 和 [CH390 数据手册](https://www.wch.cn/downloads/CH390DS1_PDF.html)。

配置 `pins.irq` 后，收包任务响应 INT 上升沿，通过 SPI 读空接收缓冲区。约每 200 ms 的链路维护也会补查接收缓冲区。省略 `pins.irq` 时，链路建立后的空闲收包间隔约为 5 ms。

## `eth.test([link_wait_ms])`

临时打开硬件，经 SPI 验证芯片 ID 和出厂 MAC，并读取以太网 PHY 状态。测试结束后释放 SPI 和 GPIO，并关闭测试用的 PHY。调用前先完成 `eth.config()`，确保所选 SPI 和 GPIO 空闲。

`link_wait_ms` 可选，范围 0～5000 毫秒。省略或传入 `0` 时，初始化后立即读取一次链路状态。传入正数会同步等待链路协商，检测到链路或到达等待上限即返回。带等待的测试适合在独立的测试脚本中执行。

若四个芯片 ID 寄存器读取成功但内容不匹配，返回 `nil, "ch390h chip id mismatch", raw_id, stage`。`raw_id` 按寄存器 `0x28` 至 `0x2B` 的顺序显示本次 SPI 实读值，例如 `"00 00 00 00"`。CH390H 的预期值为 `"00 1C 51 91"`。`stage` 为 `"before_reset"` 或 `"after_reset"`。

MAC 初始化失败时，返回 `nil, "invalid ch390h mac", details`。`details` 显示软件复位前和尝试恢复之前的 PAR 寄存器值，例如 `MAC before=c8:17:f5:ab:55:b4 after=00:00:00:00:00:00 restore=skipped`。复位后首次无法确认地址时，驱动会等待并再次读取。如果仍无法确认，驱动尝试恢复复位前连续两次读到的合法单播地址。恢复后校验失败时，`restore_readback` 显示写入后的实际读值；复位前的地址未通过校验时显示 `restore=skipped`。其他错误返回 `nil, err`。

成功返回下列表。即使 `link_up = false`，返回表也表示芯片已通过 SPI 探测。连接已开启的交换机或路由器端口后，可用 `eth.test(3000)` 检查网线两端能否建立链路。

| 字段 | 类型 | 说明 |
| --- | --- | --- |
| `chip` | string | `"ch390h"` |
| `spi_id` | integer | 本次使用的 SPI 控制器编号 |
| `mac` | string | 芯片的出厂 MAC 地址 |
| `link_up` | boolean | 测试期间是否检测到以太网链路 |
| `speed_mbps` | integer | 协商速率，`10` 或 `100`，链路断开时为 `0` |
| `full_duplex` | boolean | 链路处于全双工时为 `true` |

## 启动网口

`eth.start()` 使用当前 Lua 虚拟机最近一次成功的配置，打开 CH390H 并注册 lwIP IPv4 网卡。可以先启动再插网线。启动脚本结束后，固件继续运行网口、DHCP 和内建 AT 服务。修改运行中网口的配置时，依次调用 `eth.stop()`、`eth.config(cfg)`、`eth.start()`。

| `eth.config` 字段 | 默认值 | 作用 |
| --- | --- | --- |
| `ipv4.method` | `"static"` | `"static"` 手动设置 IPv4。`"dhcp"` 从路由器获取地址、掩码、下一跳和 DNS，使用这种方式时省略静态参数并关闭本机 DHCP 服务端 |
| `ipv4.address`、`ipv4.netmask` | `192.168.4.1`、`255.255.255.0` | NT26 的静态有线地址和掩码，支持 /1～/30 |
| `ipv4.gateway`、`ipv4.dns` | `0.0.0.0` | NT26 经以太网访问其他子网时使用的同网段路由器，以及有线业务使用的 DNS |
| `dhcp_server.enabled` | `false` | 给有线设备分配 IPv4 地址 |
| `dhcp_server.first`、`dhcp_server.last` | 按网段推导 | 成对填写，连续 1～254 个可用地址。默认子网提供 `192.168.4.100` 至 `192.168.4.115`。地址池应避开本机、路由器和已有静态设备 |
| `dhcp_server.lease_s` | `86400` | 租期，60～604800 秒 |
| `dhcp_server.gateway` | NT26 的有线地址 | DHCP 发给下游设备的默认网关。可显式填同网段的可用路由器地址 |
| `dhcp_server.dns_source`、`dhcp_server.dns` | `dns_source="cell"` | 下游 DNS 可取所选蜂窝 PDP 的 DNS（`"cell"`）或网口 DNS（`"eth"`）。选中来源尚未提供 DNS 时，租约仍可发放。也可单独填写 `dns` 指定固定 DNS |
| `nat.enabled`、`nat.uplink`、`nat.cid` | `false`、`"cell"`、`1` | 将下游 IPv4 流量转发到指定蜂窝 PDP，并转换地址和端口。CID 范围 1～15，需要该承载已取得原生 IPv4 地址 |
| `egress.tcp`、`egress.udp`、`egress.mqtt`、`egress.http` | `"cell"` | NT26 本机各业务新连接的默认出口，分别可填 `"eth"` 或 `"cell"`。单条连接可用 `netif` 覆盖。选 ETH 时同网段直达，跨网段经 `ipv4.gateway`，域名使用 ETH 的 DNS |
| `at_server.enabled`、`at_server.port` | `false`、`9000` | 在 ETH 地址监听一个 TCP AT 服务。端口 1～65535，支持一个活动客户端。以 CR、LF 或 CRLF 结束每条命令，通过同一连接返回应用 AT 引擎的应答 |

开启 NAT 并使用蜂窝 DNS 时，如果发租约时还没有蜂窝 IPv4 DNS，DHCP 仍会分配地址，租期最多 30 秒。客户端续租时，若蜂窝 DNS 已就绪，服务器会下发 DNS 和配置的正常租期。

### 同一网口提供 4G 网关并访问有线上游

交换机连接 NT26、电脑和上游路由器，路由器地址为 `192.168.4.254`。本例由 NT26 负责该广播域的 DHCP，应关闭该网段上游路由器的 DHCP 服务，并确认示例地址与地址池可用。NT26 的有线本机地址和蜂窝 PDP 地址应使用不同的 IPv4 地址，以便协议栈按源地址区分出口。

```lua
local eth = require("eth")
assert(eth.config({
    chip = "ch390h",
    spi = { id = 0, bus_hz = 5000000 },
    pins = { cs = 8 }, -- 按板上接线修改
    ipv4 = { method = "static", address = "192.168.4.1", netmask = "255.255.255.0",
             gateway = "192.168.4.254", dns = "192.168.4.254" },
    dhcp_server = { enabled = true, first = "192.168.4.100", last = "192.168.4.199",
                    lease_s = 86400, dns_source = "cell" },
    nat = { enabled = true, uplink = "cell", cid = 1 },
    egress = { tcp = "eth", udp = "eth", mqtt = "eth", http = "eth" },
    at_server = { enabled = true, port = 9000 },
}))
assert(eth.start())
```

电脑自动获得地址，默认网关为 `192.168.4.1`，上网流量经 NT26 的 4G 连接。NT26 自己发起的 TCP、UDP、MQTT、HTTP 连接默认走网线，经 `192.168.4.254` 去外网。连接 `192.168.4.1:9000` 即可发送应用 AT 指令。此服务提供明文控制入口，适合受信任的有线局域网。

若只需接入已有路由器，设置 `ipv4 = { method = "dhcp" }` 并按业务选择出口。若只需向电脑分享 4G，启用 `dhcp_server.enabled` 和 `nat.enabled`，选一个可用的静态有线地址；使用固定 IP 的下游设备也可手动指定 NT26 为网关。

### 指定某条连接的出口

Lua 业务在创建连接时可以直接指定 `netif`。下面两次 HTTP 请求分别走网线和蜂窝。TCP 和 MQTT 的不同客户端也可以这样独立选择。

```lua
local http = require("http")
local panel = assert(http.get("http://192.168.4.20/status", { netif = "eth" }))
local cloud = assert(http.get("https://example.com/", { netif = "cell" }))
```

串口透传使用 RTU 已有通道时，在 `/rtu_config.cfg` 的 `[sock.N]`（TCP/UDP）或 `[mqtt.N]` 填 `netif=eth` 或 `netif=cell`。例如 `[sock.1]` 配成 `netif=eth` 后，开机待网口就绪再经网线连接目标。Lua 业务若依赖 `egress` 默认值，先调用 `eth.start()` 再建立连接。

### 状态与停止

`eth.status()` 返回 `running`、`mac`、`link_up`、`speed_mbps`、`full_duplex`、`address`、`netmask`、`gateway`、`dns`、`at_listening`。后台地址可以打印 `status.address`。运行时 `status.mac` 返回冒号分隔的 MAC 地址，停止时该字段为 `nil`。DHCP 客户端等待租约期间地址为 `0.0.0.0`。`at_listening` 为真时，控制端口已成功监听。

`status.rx_irq_count` 返回本次网口启动以来收到的 INT 中断次数。配置了 INT 并收到数据后，可检查计数是否递增。

`status.rx_irq_active` 为真时，链路当前由 INT 唤醒收包任务。链路接通后，固件以约 5 ms 间隔轮询，收到 GPIO 中断后切换到中断唤醒。如果定期检查发现有帧未触发中断，则恢复轮询。

`status.rx_int_high_seen` 表示本次启动后，NT26 曾收到 INT 上升沿中断或在清除中断前读到 INT 高电平。与 `rx_irq_count` 一起查看可区分 GPIO 已采到高电平但没收到中断的情形。

运行中掉链后，驱动还会检查 CH390H 的 PHY 电源状态。连续两次读到 PHY 掉电位时，会记录复位前快照并重新初始化 CH390H。PHY 保持供电的掉链由芯片继续进行链路协商。

启用 NAT 后，`status.nat` 返回当前转发统计。计数随网口重启清零。

| 字段 | 含义 |
| --- | --- |
| `wan_ip` | 所选 CID 的原生蜂窝 IPv4。找不到可用接口时为 `0.0.0.0` |
| `lan_in` | 进入 NAT 检查的外网 IPv4 单播报文数 |
| `no_wan` | 因找不到可用蜂窝 IPv4 网卡而停止转发的报文数 |
| `wan_out`、`lan_out` | 分别为蜂窝和以太网输出接口返回成功的次数 |
| `wan_errors`、`lan_errors` | 分别为蜂窝和以太网输出接口返回错误的次数 |
| `last_wan_error` | 最近一次蜂窝输出的非零 lwIP 错误码，尚未出错时为 0 |

以太网发送使用最多 16 帧的待发队列，由以太网任务执行 SPI DMA。`lan_out` 表示以太网输出接口接受了报文，可能正在等待 ARP 或排队发送，并不表示对端已经收到。队列满时返回发送错误。停止网口、检测到掉线或硬件恢复时，会释放未发出的缓冲区。

NAT 下行中可直接发送的连续缓冲区保留引用到 DMA 完成，省去再次复制整帧。其他报文复制快照后入队，避免上层修改待发内容。大块 SPI 收发等待完成中断唤醒任务，短寄存器访问仍采用快速同步等待。

网口启动时预分配 16 个接收块和 32 个转发/发送块，共约 80 KB。常规报文从池中取块，最后一个引用释放时归还复用；接收 DMA 直接写入接收块。池满时接收丢包或输出返回内存不足，不继续临时申请普通帧缓冲。大于 1536 字节的重组 IP 报文仍按需分配，供后续分片处理。停止网口后，协议栈仍持有的块会延迟到引用释放才回收。

开启 `AT+LOG=1` 后，`[ch390h] TXQ` 日志约每 5 秒给出待发帧数 `pending`、队列峰值 `peak`、累计入队数 `queued`、免整帧复制数 `direct`、复制数 `copied`、队列满次数 `full`、分配失败次数 `no_buf` 和清理丢弃数 `dropped`。`[ch390h] FRAME` 中的 `tx`、`tx_bytes`、`tx_err` 记录实际向芯片提交的结果。测速时可对比这些计数的增量。

同一周期的 `[ch390h] POOL` 给出池内存 `bytes`、当前占用 `rx_used`/`tx_used`、占用峰值 `rx_peak`/`tx_peak`、累计取块成功次数 `rx_hit`/`tx_hit`、池满次数 `rx_miss`/`tx_miss` 和大报文堆分配尝试次数 `large_heap`。接收空查询也会取块并归还，所以 `rx_hit` 不等于收到的帧数。`[eth-gw] LOOKUP` 给出出站查找次数 `out`、最近连接缓存命中数 `cache_hit`、哈希链检查次数 `chain_steps` 和回程查找次数 `in`。这些指标用于定位缓冲不足和查表开销；连接数量统计只在诊断日志采样时扫描全表。

`eth.stop()` 关闭本地服务、释放网卡及硬件，成功返回 `true`。选择 ETH 的业务在网口停止或掉线期间等待有线网络。新一轮 `eth.start()` 可重新指定业务出口。硬件探测 `eth.test()` 适合在网口停止时执行。运行期间固件保持唤醒以持续接收有线流量，停止后释放休眠投票。

## 用 Lua 监听 TCP 和提供网页

提供后台网页可直接使用 [http.server](http.md#http-server)，支持返回 HTML 字符串、`{ublob="admin.html"}` 或 Lua 回调生成的响应。先启动本模块的网口，再创建 HTTP 服务。下面的 `eth.listen` 是自行实现 TCP 协议时使用的底层接口。

`eth.listen(port[, backlog])` 在当前 ETH IPv4 地址创建监听。backlog 默认 1，范围 1～255，实际连接数受 lwIP socket 资源限制。

| 调用 | 成功结果 |
| --- | --- |
| `listener:accept()` | 返回已连接的 peer |
| `peer:recv([max])` | 返回收到的数据。max 默认 512，范围 1～16384 字节 |
| `peer:send(data[, first])` | 返回本次写出的字节数。first 从 1 开始 |
| `peer:close()`、`listener:close()` | 释放连接或监听 |

收发和 accept 均为非阻塞调用。暂时未就绪返回 `nil, "would block"`，由 Lua 协程稍后重试。链路掉线或租约地址变化后，可关闭原对象，在新地址上重新监听。

下面的脚本接在 `eth.start()` 后运行，通过浏览器访问 `http://192.168.4.1:8080/`。示例一次处理一个客户端，等待请求头和写响应都有上限。

```lua
local rt = require("rt")
local body = "<!doctype html><meta charset=utf-8><title>NT26</title><h1>NT26 Ethernet</h1>"
local response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n"
    .. "Content-Length: " .. #body .. "\r\nConnection: close\r\n\r\n" .. body

local function serve(peer)
    local request = ""
    for i = 1, 150 do
        local data, err = peer:recv(512)
        if data then request = request .. data
        elseif err ~= "would block" then return end
        if #request > 4096 then return end
        if request:find("\r\n\r\n", 1, true) then
            local first = 1
            for j = 1, 150 do
                local n, why = peer:send(response, first)
                if n then first = first + n
                elseif why ~= "would block" then return end
                if first > #response then return end
                rt.delay(20)
            end
            return
        end
        rt.delay(20)
    end
end

local listener
while true do
    if not listener then
        local state = assert(eth.status())
        if state.link_up and state.address ~= "0.0.0.0" then
            listener = eth.listen(8080)
        end
    end
    if listener then
        local peer, err = listener:accept()
        if peer then
            serve(peer)
            peer:close()
        elseif err ~= "would block" then
            listener:close()
            listener = nil
        end
    end
    rt.delay(20)
end
```

4G 共享需要已建立的原生 IPv4 蜂窝连接。IPv4 网关支持 TCP、UDP 和 ICMP Echo，最多同时维护 512 条转换记录。UDP DNS 空闲 15 秒后可回收。TCP 未完成握手或仍在关闭时保留 4 分钟空闲期，双方的 FIN 均已被对端确认后保留 15 秒，已确认 RST 的映射通常保留 4 分钟。表满时，新连接可以立即复用已确认结束的 TCP 记录，并使用另一个转换端口。被回收记录的旧 TCP 端口暂留 15 秒，用于隔离迟到的报文。DHCP 地址池和 NAT 表在启动时分配，运行中复用，停用服务后释放。NAT 出站采用哈希表并缓存最近命中的连接，回程通过转换端口索引定位；缓存命中仍检查完整连接标识、蜂窝地址和有效期，不改变连接隔离或回收规则。


## 错误与返回约定

参数类型或取值错误会抛出 Lua 错误。硬件或启用状态错误返回 `nil, err`。

| `err` | 含义 |
| --- | --- |
| `set [network] external=eth and reboot` | 开机选择的外部网络接入未设为 `eth` |
| `call eth.config first` | 当前 Lua 虚拟机还未配置硬件 |
| `ch390h already in use` | 驱动已有使用者 |
| `ch390h spi or gpio unavailable` | 无法取得所选 SPI 或 GPIO |
| `ch390h spi or gpio i/o failed` | 初始化期间 SPI 或 GPIO 操作失败 |
| `ch390h chip id mismatch` | SPI 读出的芯片 ID 不符，检查供电、片选和 SPI 接线 |
| `ch390h reset timed out` | 芯片复位超时 |
| `invalid ch390h mac` | 无法确认可用的芯片 MAC 地址，或恢复后回读不符 |
| `ch390h phy powered down` | 探测链路时确认 CH390H 的 PHY 掉电位已置位 |
| `ch390h initialization failed` | 驱动初始化失败 |
| `ch390h mac read failed` | 测试期间获取 MAC 失败 |
| `ch390h link read failed` | 测试期间读取 PHY 状态失败 |
| `ch390h cleanup failed` | 收尾时关闭硬件失败 |

## 示例

```lua
local eth = require("eth")

assert(eth.config({
    chip = "ch390h",
    spi = { id = 0, bus_hz = 5000000 },
    pins = { cs = 8 }, -- GPIO8 仅为示例，按板子接线填入
}))

local result = assert(eth.test(3000))
print(result.mac, result.link_up, result.speed_mbps, result.full_duplex)
```
