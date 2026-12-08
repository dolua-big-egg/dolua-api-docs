# onewire

**文档版本** `1.0.4`

硬件 1-Wire 主机，标准速率。占芯片里那一路 1-Wire 控制器和一颗能复用成 `ONEW` 的脚。`open` 返回总线对象，方法在对象上。全机同时只能有一个对象，第二路 `open` 得到 `onewire busy`。协议留在脚本里：复位、发字节、收字节。这是 DS18B20、DS2431 那套 Dallas 单总线，不是 DHT11。

```lua
local onewire = require("onewire")
```

平台预加载模块，无需额外 `.lua` 文件。

同一颗脚不要再 `gpio.open`，也不要拿去 `capture` 或 `pwm`。

---

## 目录

- [1. 模块定位](#1-模块定位)
- [2. 引脚](#2-引脚)
- [3. 模块函数](#3-模块函数)
  - [3.1 `onewire.open`](#3-1-open)
- [4. 对象方法](#4-对象方法)
  - [4.1 `obj:reset`](#4-1-reset)
  - [4.2 `obj:write`](#4-2-write)
  - [4.3 `obj:read`](#4-3-read)
  - [4.4 `obj:write_bit`](#4-4-write_bit)
  - [4.5 `obj:close`](#4-5-close)
- [5. 错误与返回约定](#5-错误与返回约定)
- [6. 资源与阻塞](#6-资源与阻塞)
- [7. 示例](#7-示例)
- [修订记录](#修订记录)

---

## 1. 模块定位

典型用法：

1. `onewire.open(onewire.BY_PINNO, pin)` 占住控制器和脚，得到总线对象。
2. `reset` 拉复位脉冲。返回 `true` 表示有器件把存在脉冲拉下来了。
3. `write` 发出命令和数据，`read` 把后面的字节读回来。
4. 总线上只有一个器件时，先发 `0xCC`（Skip ROM）再发器件命令。
5. 不用时 `close`。对象回收和虚拟机退出也会放开。

字节按 1-Wire 的低位先发。一次 `write` / `read` 在调用里把每个时隙做完才返回，中间不让出协程。不要放进 UART、MQTT 这类回调。

转换温度这类毫秒级等待放在脚本里，用 `rt.delay`。库不会替你等转换结束。

总线要有上拉。打开时会打开这颗焊盘的内部上拉；DS18B20 这类器件仍应在数据线到电源之间外接 4.7 kΩ。

---

## 2. 引脚

`ONEW` 复用是功能 4。只有下表里的脚能 `open`。

| 模块脚 | PIN | PDDR | 说明 |
| --- | ---: | ---: | --- |
| MAIN_CTS | 23 | 17 | GPIO2 |
| CAM_MCLK | 54 | 18 | GPIO3 |
| CAM_SPI_DATA1 | 56 | 22 | GPIO7 |
| AGPIO8 | 74 | 53 | 只有焊出这颗脚的封装才有。E 系列模块上没有 |

```lua
onewire.open(onewire.BY_PINNO, 23)
onewire.open(onewire.BY_PDDR, 17)
```

| 常量 | 值 | 第二参 |
| --- | ---: | --- |
| `onewire.BY_PINNO` | `1` | 模块管脚号 |
| `onewire.BY_PDDR` | `0` | 芯片 PAD 地址 |

---

## 3. 模块函数

### 3.1 `onewire.open(type, id)` {#3-1-open}

占用 1-Wire 控制器和指定脚。成功后控制器按标准速率备好，线被上拉，还没有发复位。

**调用模式**

```lua
onewire.open(onewire.BY_PINNO, id)
onewire.open(onewire.BY_PDDR, id)
```

成功：userdata。失败：`nil, err`。`type` 不是这两种、`id` 超出 0～255：抛错。

| `err` | 可能原因 |
| --- | --- |
| `pin not found` | 脚不在当前固件 GPIO 表里 |
| `pin has no onewire` | 这颗脚没有 `ONEW` 复用 |
| `pin busy` | 脚已被 GPIO 或捕获占用 |
| `onewire busy` | 已经有一个对象开着 |
| `onewire clock failed` | APB 时钟读不到，或分频超出控制器能写的范围 |
| `onewire runtime unavailable` | 虚拟机上下文或互斥量没有就绪 |

对象要留在模块级 `local` 里。引用丢了会回收，这一路跟着关掉。

---

## 4. 对象方法

方法只在对象上。`bus:reset()` 与 `bus.reset(bus)` 等价。

### 4.1 `obj:reset()` {#4-1-reset}

发复位脉冲并检测存在脉冲。包含复位时序修复的固件会等完整复位时序结束再返回，随后可以发送 ROM 命令。

- `true`：有器件应答
- `false`：控制器做完了这一拍，存在位是 0
- `nil, err`：这一拍没有做完，或对象已经 `close`

总线上没有器件时就是 `false`，不是错误。

### 4.2 `obj:write(data)` {#4-2-write}

把数据按低位先发写到总线上。

**调用模式**

```lua
bus:write(0xCC)          -- 一个字节，整数 0～255
bus:write("\xCC\x44")    -- 一串字节，长度 1～128
```

成功：`true`。失败：`nil, err`。类型不对、空串、长度或字节越界：抛错。

中途超时的话，前面的字节可能已经发出去了。

### 4.3 `obj:read(n)` {#4-3-read}

连续读 `n` 个字节，`n` 为 1～128。

成功：字符串，长度就是 `n`。失败：`nil, err`。`n` 类型不对或越界：抛错。

### 4.4 `obj:write_bit(bit)` {#4-4-write_bit}

发一个位时隙。`bit` 只能是整数 `0` 或 `1`。

- `write_bit(0)` 写 0，成功时返回 `0`
- `write_bit(1)` 发出读时隙，返回线上读到的 `0` 或 `1`

搜索 ROM 用这个：连续两次 `write_bit(1)` 读到该位和它的反码，再 `write_bit` 选定方向。单器件不必用它，`write(0xCC)` 就可以。

成功：整数 `0` 或 `1`。失败：`nil, err`。`bit` 不是 `0` 或 `1`：抛错。

### 4.5 `obj:close()` {#4-5-close}

关掉控制器，放开脚。之后这个对象的 `reset` / `write` / `read` / `write_bit` 得到 `nil, "onewire already closed"`。可以再 `open`。

成功：`true`。重复 `close` 也是 `true`。

---

## 5. 错误与返回约定

| 接口 | 成功 | 失败 |
| --- | --- | --- |
| `open` | userdata | `nil, err`；参数形态不对则**抛** |
| `reset` | `true` 或 `false` | `nil, err` |
| `write` | `true` | `nil, err`；参数形态不对则**抛** |
| `read` | string | `nil, err`；参数形态不对则**抛** |
| `write_bit` | `0` 或 `1` | `nil, err`；参数形态不对则**抛** |
| `close` | `true` | — |

操作进行中的 `err`：

| `err` | 可能原因 |
| --- | --- |
| `onewire already closed` | 对象已经 `close` |
| `timeout` | 一个时隙超过 20 ms 还没有完成 |
| `onewire clock failed` | 这一拍开始前时钟没有配上 |

抛错摘要：`expect BY_PDDR or BY_PINNO`、`invalid pin id`、`write expects string or integer`、`write expects data`、`byte out of range`、`length out of range`、`bit out of range`。

---

## 6. 资源与阻塞

| 项 | 说明 |
| --- | --- |
| 控制器 | **1** 路。第二个对象 `open` 得到 `onewire busy` |
| 速率 | 标准速率，位时隙约 70 µs。包含复位时序修复的固件，复位拉低和释放后等待均约 500 µs |
| 一次字节数 | 1～128 |
| 一个时隙超时 | 20 ms |
| 阻塞 | 调用返回前不让出协程。`read(9)` 是几毫秒；不要放进回调 |

`open` 之后脚一直占着。两次调用之间机器可以睡，下一次 `reset` / `write` / `read` 会重新配控制器。

---

## 7. 示例

完整例程：[`examples/nt26/peripherals/onewire/ds18b20`](../../../../../examples/nt26/peripherals/onewire/ds18b20)。一根 DS18B20 接 PIN 23，每 2 秒读一次，校验通过再换算温度。

[DS18B20 应答捕获和温度读取](../../../../../examples/nt26/peripherals/onewire/ds18b20_capture)使用相同接线。每轮先通过 `capture` 发复位并打印应答边沿，释放 PIN23 后再用 `onewire` 转换、读取并校验温度。每轮结束后等待 2 秒再开始下一轮。

示例的温度读取已在包含上述复位时序修复的 NT26-PRO 固件上验证。

下面是同一次读取的骨架。总线上只有这一个器件，所以用 Skip ROM。`0x44` 是开始转换，`0xBE` 是读暂存器。12 位转换要等够 750 ms。

```lua
local rt = require("rt")
local log = require("log")
local onewire = require("onewire")

local bus, open_err = onewire.open(onewire.BY_PINNO, 23)
if not bus then
    log.error("onewire open failed: %s", tostring(open_err))
    return
end

local function read_temp()
    local present, err = bus:reset()
    if present == nil then
        return nil, err
    end
    if not present then
        return nil, "no device"
    end
    local ok
    ok, err = bus:write("\xCC\x44")
    if not ok then
        return nil, err
    end
    rt.delay(750)
    present, err = bus:reset()
    if present ~= true then
        return nil, err or "no device"
    end
    ok, err = bus:write("\xCC\xBE")
    if not ok then
        return nil, err
    end
    local scratch
    scratch, err = bus:read(9)
    if not scratch then
        return nil, err
    end
    local lo = string.byte(scratch, 1)
    local hi = string.byte(scratch, 2)
    local raw = lo + hi * 256
    if raw >= 32768 then
        raw = raw - 65536
    end
    return raw / 16
end

local temp, err = read_temp()
if temp then
    log.info("temp=%.2f", temp)
else
    log.error("ds18b20: %s", tostring(err))
end
```

校验和、多器件搜索 ROM 由脚本自己做。搜索时用 `write_bit`。

---

## 修订记录

| 版本 | 日期 | 说明 |
| --- | --- | --- |
| 1.0.0 | 2026-11-25 | 开放硬件 1-Wire：`open` 返回对象，方法为 `reset` / `write` / `read` / `write_bit` / `close` |
| 1.0.2 | 2026-11-25 | 写明全机同时只有一个对象。接口仍是对象，不是模块函数 |
| 1.0.3 | 2026-12-01 | 补上 DS18B20 例程 |
| 1.0.4 | 2026-12-07 | `reset` 等复位时序结束后才返回 |
