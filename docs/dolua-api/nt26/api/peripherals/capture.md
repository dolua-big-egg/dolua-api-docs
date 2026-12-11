# capture

**文档版本** `1.0.5`

占用一路 TIMER 和一颗引脚，把数字信号的边沿记成时间戳。`start` 支持按缓冲分批回调或按触发规则收帧，`read` 可先输出时序，再返回一次采集的样本。协议解析留在 Lua。

```lua
local capture = require("capture")
```

平台预加载模块，无需额外 `.lua` 文件。

同一颗脚不要再 `gpio.open`，也不要再拿去做 `pwm` 的 `MODE_TIMER`。捕获只用 TIMER0～TIMER3，和硬件 PWM 抢的是同一路 TIMER。

---

## 目录

- [1. 设计理念](#1-设计理念)
- [2. 使用场景](#2-使用场景)
- [3. 用法](#3-用法)
- [4. 框架结构](#4-框架结构)
- [5. 常量与枚举](#5-常量与枚举)
- [6. 模块函数](#6-模块函数)
  - [6.1 `capture.open`](#6-1-open)
  - [6.2 `cfg.trigger`](#6-2-trigger)
- [7. 对象方法](#7-对象方法)
  - [7.1 `obj:start`](#7-1-start)
  - [7.2 `obj:stop`](#7-2-stop)
  - [7.3 `obj:close`](#7-3-close)
  - [7.4 `obj:info`](#7-4-info)
  - [7.5 `obj:read`](#7-5-read)
- [8. 回调 `cb(points, meta)`](#8-回调-cbpoints-meta)
- [9. 错误与返回约定](#9-错误与返回约定)
- [10. 资源上限与生命周期](#10-资源上限与生命周期)
- [11. 完整示例](#11-完整示例)
- [修订记录](#修订记录)

---

## 1. 设计理念

红外和 433 的解调脚上，沿间隔是几百微秒。Lua 回调跑在调度循环里：组一张表、进入虚拟机、再回到 C，一次就要远长于一个沿。边沿一来就调 Lua，调度跟不上，公共事件队列也会被打满。

所以捕获分成两段：

1. **底层录制。** 中断里只把这一次的计数值和边沿写入环形缓冲。
2. **工作线程处理。** 普通模式按 `threshold`、`idle_ms` 或 `stop` 分批。触发模式先匹配前导脉宽，再按点数或静默边界收帧。两种模式都按 `max_posts` 限速。

普通模式下，帧可能跨批，Lua 可用 `session` 和丢点字段保持解码状态。触发模式下，每批从匹配的前导开始，前导未匹配或收帧失败的边沿由工作线程丢弃。两种模式都在中断里记录原始边沿。

回调里只做投递（例如 `rt.mbox_send`），不要 `rt.delay`，也不要在回调里跑完整套解码。

---

## 2. 使用场景

接的是接收模块解调后的数字脚，不是射频，也不是红外载波。

| 场景 | 信号 | 建议 |
| --- | --- | --- |
| 红外 NEC | 接收头 DATA，空闲为高。引导低电平约 9 ms，位脉冲约 0.56 ms | `CLK_26M`，`EDGE_BOTH`，`queue_size = 512`，`threshold = 128`，`idle_ms = 15` |
| 433 / EV1527 | 接收头 DATA。短脉冲约 200～500 µs，同步低电平约 10～15 ms | `CLK_26M`，`EDGE_BOTH`，`queue_size = 512`，用 `trigger` 匹配同步头并采集 48 个后续边沿 |
| DHT11 | 单线双向，主机先发起始脉冲 | [`obj:read`](#7-5-read)，输出起始时序后，从首个下降沿开始采集 |

普通模式的 `idle_ms` 应长于协议帧内的最大边沿间隔，以免在同步间隙或引导码中间切包。触发模式可选择按点数结束，适合空闲时也一直有边沿的 433 接收头。

`CLK_40K` 一拍 25 µs，只适合脉宽更宽、容错更大的场合。红外和 EV1527 用 `CLK_26M`。

---

## 3. 用法

1. 先 `rt.task_start`，让解析协程堵在 `rt.mbox_recv` 上。
2. `capture.open(type, id, cfg)` 占用脚和指定的 TIMER，分配缓冲，登记回调。此时还没开始记边沿。
3. `obj:start({ idle_ms = ..., max_posts = ... })` 开始一轮，得到新的 `session`。
4. 回调把 `points` 和 `meta` 投进信箱。工作协程按 `tick` 差还原脉宽，用状态机拼帧。
5. `stop` 停抓并尽量送出尾巴，脚和 TIMER 仍占着，可以再 `start`。`close` 全部释放。

```lua
local rt = require("rt")
local capture = require("capture")

rt.task_start(function()
    while true do
        local ok, ev = rt.mbox_recv("cap")
        if ok and ev then
            -- 按 ev.meta.session / lost_before / lost_after 维护状态机
        end
    end
end)

local input = assert(capture.open(capture.INPUT_PINNO, 22, {
    timer = 0,
    clk = capture.CLK_26M,
    edge = capture.EDGE_BOTH,
    queue_size = 512,
    threshold = 128,
    cb = function(points, meta)
        rt.mbox_send("cap", { points = points, meta = meta })
    end,
}))

assert(input:start({ idle_ms = 15, max_posts = 16 }))
```

对象要放在会被长期持有的地方。引用丢了会走回收，这一路捕获会关掉。

---

## 4. 框架结构

```
┌──────────────────────────────────────────────────────────┐
│  Lua                                                      │
│  open 占脚和 TIMER                                        │
│  start 开始一轮                                           │
│  回调只投递 → 工作协程里的状态机解析                       │
└────────────────────────────┬─────────────────────────────┘
                             │ 每批一次，每秒最多 max_posts 次
┌────────────────────────────▼─────────────────────────────┐
│  捕获线程读取环形缓冲                                     │
│  普通模式按 threshold、idle_ms 或 stop 分批                │
│  触发模式匹配前导并按规则收完一帧                          │
│  超过每秒配额，或两个交付块都还没被取走：丢掉，不回调       │
└────────────────────────────┬─────────────────────────────┘
                             │ 每个沿写一次
┌────────────────────────────▼─────────────────────────────┐
│  TIMER0～3 输入捕获中断                                   │
│  锁存计数值和边沿                                         │
└──────────────────────────────────────────────────────────┘
```

| 路径 | 谁在工作 | 会不会占住 Lua 调度 |
| --- | --- | --- |
| 边沿中断 | 只写缓冲 | 否 |
| 组包、投递 | 捕获线程 | 否 |
| `cb` | Lua 调度循环 | 是，回调返回前别的 Lua 任务要等 |

---

## 5. 常量与枚举

### 5.1 打开类型（`open` 第一参）

| 常量 | 值 | 第二参 |
| --- | --- | --- |
| `capture.INPUT_PINNO` | `1` | 模块管脚号 |
| `capture.INPUT_PDDR` | `0` | 芯片 PAD 地址 |

脚必须在当前固件的 GPIO 表里。没有引出的编号 `open` 失败。

### 5.2 时钟（`cfg.clk`）

| 常量 | 值 | 一拍 | 说明 |
| --- | --- | --- | --- |
| `capture.CLK_40K` | `0` | 25 µs | 很低的分辨率 |
| `capture.CLK_26M` | `1` | 约 38 ns | **默认**。红外、EV1527 用这档 |
| `capture.CLK_102M` | `2` | 约 10 ns | 仅部分芯片提供，没有则 `open` 失败 |

### 5.3 边沿（`cfg.edge`）

| 常量 | 值 | 说明 |
| --- | --- | --- |
| `capture.EDGE_RISING` | `0` | 只记上升沿 |
| `capture.EDGE_FALLING` | `1` | 只记下降沿 |
| `capture.EDGE_BOTH` | `2` | **默认**。测脉宽用双边沿 |

---

## 6. 模块函数

### 6.1 `capture.open(type, id, cfg)` {#6-1-open}

占用输入脚和指定 TIMER，分配环形缓冲。提供 `cb` 时，还会登记回调并分配两个交付块。调用 `start` 或 `read` 才开始采集。

**调用模式**

```lua
capture.open(capture.INPUT_PINNO, id, cfg)
capture.open(capture.INPUT_PDDR, id, cfg)
```

`cfg`：

| 键 | 类型 | 默认 | 范围 | 说明 |
| --- | --- | --- | --- | --- |
| `timer` | integer | 无，必填 | 0～3 | 手动指定 TIMER。和 `pwm` 的 `MODE_TIMER` 互斥 |
| `queue_size` | integer | 无，必填 | 256～2048 | 环形缓冲能存多少个边沿 |
| `threshold` | integer | 普通模式使用 `start` 时必填，触发模式默认 `32` | 1～`queue_size` | 普通模式的切包阈值。触发模式中用于唤醒工作线程，帧长度由 `trigger` 决定 |
| `trigger` | table | 无 | 见 [6.2](#6-2-trigger) | 可选前导匹配和收帧规则。要求 `cb` 和 `EDGE_BOTH` |
| `cb` | function | 使用 `start` 时必填 | — | `cb(points, meta)`，见 [第 8 节](#8-回调-cbpoints-meta) |
| `clk` | integer | `CLK_26M` | 见 [5.2](#5-2-时钟cfgclk) | 计数时钟 |
| `edge` | integer | `EDGE_BOTH` | 见 [5.3](#5-3-边沿cfgedge) | 记录哪些沿 |
| `pull` | integer | `PULL_NONE` | `PULL_NONE`、`PULL_UP`、`PULL_DOWN` | PAD 的内部上下拉，包括 `RELEASE` 期间 |

成功：userdata。失败：`nil, err`。类型不对、缺必填、数字越界、`cb` 不是函数：抛错。

同一颗脚再 `open`，或这路 TIMER 已被捕获 / 硬件 PWM 占用：`nil, "timer or pin busy"` 或 `nil, "pin busy"`。四路对象都在用：`nil, "capture busy"`。

### 6.2 `cfg.trigger` {#6-2-trigger}

在 `open` 时固定规则，并按 `max_points` 预分配一个采集块和两个交付块。调用 `start` 后持续搜索前导。一次采集完成或放弃后立即继续搜索，收尾边沿可同时作为下一帧的第一个边沿。

```lua
trigger = {
    prefix = {
        { level = 1, min_us = 160, max_us = 750 },
        { level = 0, min_us = 7000, max_us = 18000 },
    },
    finish = { after_edges = 48 },
    pulse = { min_us = 140, max_us = 2000 },
    max_gap_us = 3000,
    timeout_us = 60000,
}
```

时间参数使用整微秒，正数范围为 1～20,000,000。脉宽上下限包含端点，实际以 TIMER 计数为准。

| 键 | 说明 |
| --- | --- |
| `prefix` | 1～8 个连续的完整脉冲，电平必须交替。每项给 `level`（`1` 为高、`0` 为低）、`min_us`、`max_us`。匹配 N 段需要 N+1 个边沿，前导边沿也会返回给 Lua |
| `finish.after_edges` | 匹配前导之后，再录这么多个边沿便完成，`meta.reason = "count"`。默认 `0`，关闭按点数结束 |
| `finish.idle_us` | 前导之后，连续这么久没有新边沿时尝试结束，`meta.reason = "idle"`。默认 `0`。两种结束条件至少启用一种 |
| `finish.min_edges` | 允许以静默结束所需的最少后续边沿数，默认 `0`。达到静默时间时点数未达标会放弃该帧。启用 `after_edges` 时须小于它 |
| `pulse` | 可选。用同一组 `min_us`、`max_us` 检查前导之后每一段完成的高低脉冲。静默结束时，末尾尚未结束的电平不计为脉冲 |
| `max_gap_us` | 前导之后相邻边沿的间隔达到此值时放弃该帧，默认 `0`（关闭）。启用时须大于 `finish.idle_us` |
| `timeout_us` | 必填。自前导匹配完成起计算，达到时放弃该帧。须大于 `finish.idle_us` |
| `max_points` | 单帧总边沿上限，包含前导。须能容纳启用的结束点数，且不超过 `queue_size`。启用 `after_edges` 时默认等于前导点数加 `after_edges`，否则默认为 `queue_size`。超过上限仍未满足结束条件时放弃该帧 |

同时启用两种结束条件时，按边沿时间戳判断哪个条件先到。超时与静默同时到达时，超时优先。边沿存储溢出时丢弃跨断点的候选帧，下一次成功投递会报告丢点。前导未命中的杂波和规则淘汰的候选都不消耗 `max_posts` 配额。触发规则只对 `start` 生效。

---

## 7. 对象方法

方法只在对象上。`input:start(opt)` 与 `input.start(input, opt)` 等价。`input.start(opt)` 缺对象，是错的。

### 7.1 `obj:start([opt])` {#7-1-start}

开始一轮采集。成功后 `session` 加一，上一轮还没派发出去的批次作废。

**调用模式**

```lua
obj:start()
obj:start({ idle_ms = 15, max_posts = 16 })
```

| 键 | 类型 | 默认 | 范围 | 说明 |
| --- | --- | --- | --- | --- |
| `idle_ms` | integer | `15` | 0～1000 | 普通模式下多久没有新边沿就切包，`0` 关闭。触发模式按 `trigger.finish.idle_us` 收尾 |
| `max_posts` | integer | `16` | 1～16 | 这一秒最多投递多少批。用完后新的一批丢掉，不回调 |

实例正在采集时返回 `nil, "already running"`。对象已关闭时返回 `nil, "capture already closed"`。`open` 时未提供回调则返回 `nil, "start requires cb"`。成功返回 `true`。

`start` 成功后这一路 TIMER 投票保持运行。sleep1、sleep2、hibernate 都进不去。要休眠，先 `stop` 或 `close`。只 `open`、还没 `start` 时不挡休眠。

### 7.2 `obj:stop()` {#7-2-stop}

停止记边沿。脚、TIMER 和缓冲都还在，可以再 `start`。

普通模式按当时的 `max_posts` 配额尝试投递缓冲里的剩余点，尾包的 `meta.reason` 为 `"stop"`。触发模式处理已入队的边沿，投递已经满足结束条件的帧，并丢弃未完成的候选。投递仍是异步的。

成功返回 `true, flushed`。`flushed` 表示停止时所有待投递批次都提交成功，也包括没有待投递批次的情况。已 `close` 时返回 `true, true`。

### 7.3 `obj:close()` {#7-3-close}

停掉采集，释放脚、TIMER 和缓冲。之后要重新 `open`。`__gc` 走同一条路径。

成功：`true`。

### 7.4 `obj:info()` {#7-4-info}

已关闭：`nil`。否则返回一张表：

| 字段 | 说明 |
| --- | --- |
| `running` | 是否在持续捕获或正被一次性 `read` 占用 |
| `reading` | 是否有一笔正在执行或等待取走结果的 `read` |
| `gpio` / `pin_no` / `pddr` | 这颗脚 |
| `timer` | 占用的 TIMER，0～3 |
| `clk` / `clk_hz` | 时钟档和实际频率 |
| `edge` | 边沿配置 |
| `queue_size` / `threshold` / `idle_ms` / `max_posts` | 当前参数 |
| `queued` | 缓冲里还没切出去的点数 |
| `posts` | 本轮已成功投递的批次数 |
| `dropped_posts` | 本轮因配额、交付块不足或运行时投递失败而丢掉的批次数 |
| `dropped_points` | 本轮因溢出或投递失败丢掉的点数 |
| `trigger_hits` / `trigger_rejected` | 触发模式的前导命中数和命中后因收帧失败而放弃的候选数。用于区分没匹配到前导和前导之后收不全 |
| `session` | 本轮编号。尚未 `start` 或 `read` 时为 0 |

### 7.5 `obj:read([opts])` {#7-5-read}

从 `rt.task_start` 的协程调用。先输出可选时序，再抓取一段边沿并返回 `points, meta`。其他 Lua 任务可以继续运行。只用 `read` 时，`open` 可省略 `cb` 和 `threshold`。

```lua
local capture = require("capture")
local rt = require("rt")
local input = assert(capture.open(capture.INPUT_PINNO, 22, {
    timer = 0,
    queue_size = 256,
    clk = capture.CLK_26M,
    edge = capture.EDGE_BOTH,
}))

rt.task_start(function()
    local points, meta = input:read({
        tx = {capture.RELEASE, 1000000, 0, 20000},
        first_edge = capture.EDGE_FALLING,
        idle_ms = 2,
        max_points = 128,
        timeout_ms = 20,
    })
    if points then
        -- 把原始边沿和 meta.clk_hz 交给 DHT11 解析器。
    end
end)
```

| 参数 | 默认 | 说明 |
| --- | --- | --- |
| `tx` | 无 | 平铺的 `{状态, 持续时间_us, ...}`。`0` 主动拉低，`1` 主动拉高，`RELEASE` 释放为输入。每段至少保持指定时长，实际结束受 RTOS 调度影响。最后先准备 TIMER 捕获，再释放引脚 |
| `first_edge` | 任意已启用的边沿 | 从第一个匹配的边沿开始记点。DHT11 选 `EDGE_FALLING`，跳过主机释放总线的上升沿 |
| `idle_ms` | `15` | 首点之后无新边沿的结束时间，范围 0～1000，`0` 关闭此条件 |
| `max_points` | `queue_size` | 录到指定点数即结束，范围 1～`queue_size` |
| `timeout_ms` | `20` | 从开始接收起算的总超时，不包含 `tx` 时间 |

成功返回按顺序排列的 `{tick, edge}` 记录，`meta` 包含 `clk_hz`、`session` 及结束原因 `idle` 或 `count`。没有按条件完成则返回 `nil, "timeout"`。采集占用同一实例，直到调用方取走结果。`stop` 或 `close` 可取消并释放线路，等待方收到 `nil, "cancelled"`。

---

## 8. 回调 `cb(points, meta)` {#8-回调-cbpoints-meta}

`points` 按采集顺序排列，每项：

| 字段 | 说明 |
| --- | --- |
| `tick` | 这一沿锁存的 32 位 TIMER 计数 |
| `edge` | `capture.EDGE_RISING` 或 `capture.EDGE_FALLING` |

相邻两点的间隔：

```lua
local dt = (curr.tick - prev.tick) & 0xffffffff
local us = dt * 1000000 / meta.clk_hz
```

计数会回绕，必须按无符号 32 位相减。普通模式同一 `session` 的连续批次间，可保留上一批的最后一个点继续计算。触发模式每批独立使用。

`meta`：

| 字段 | 说明 |
| --- | --- |
| `reason` | `"threshold"` 满阈值，`"idle"` 静默结束，`"stop"` 停止时的尾包，`"overflow"` 普通模式下溢出前的剩余点，`"count"` 触发模式录够后续边沿 |
| `clk_hz` | 本批使用的计数频率 |
| `session` | 本轮编号 |
| `seq` | 本轮成功投递的序号，从 1 起 |
| `lost_before` | 这一批之前丢掉的点数。非 0：先重置解码器，再处理本批 |
| `lost_after` | 紧跟这一批之后丢掉的点数。本批可以解，解完再重置 |
| `dropped` | `lost_before + lost_after` |

普通模式每批最多 `threshold` 个点，帧边界由脚本解析。触发模式每批最多 `trigger.max_points` 个点，从前导首沿开始，到最后一个采集边沿结束。

回调抛错会记录日志。如果 Lua 未能构造这批回调参数，丢点数会计入后续批次的 `lost_before`。

---

## 9. 错误与返回约定

| 接口 | 成功 | 失败 |
| --- | --- | --- |
| `open` | userdata | `nil, err`；参数形态不对则**抛** |
| `start` | `true` | `nil, err`；参数形态不对则**抛** |
| `read` | `points, meta` | `nil, err`；参数形态不对则**抛** |
| `stop` | `true, flushed` | — |
| `close` | `true` | — |
| `info` | table | `nil`（已 `close`） |
| `cb` | — | 回调抛错会记录日志 |

`open`、`start` 和 `read` 的错误返回如下。

| `err` | 可能原因 |
| --- | --- |
| `pin not found` | 脚不在当前固件 GPIO 表里 |
| `pin busy` | 这颗脚已是捕获输入，或 GPIO 占用失败 |
| `timer or pin busy` | 指定的 TIMER 已被捕获或硬件 PWM 占用，或脚已被占 |
| `capture busy` | 四路捕获对象都还没 `close` |
| `capture out of memory` | 捕获缓冲或触发状态分配失败 |
| `capture clock failed` | 时钟没配上 |
| `trigger timing outside clock resolution` | 脉宽范围内没有可表示的计数，或静默时间与放弃条件的间隔小于时钟分辨率 |
| `capture runtime unavailable` | 捕获线程或虚拟机上下文没有就绪 |
| `clk unsupported` | 这颗芯片没有 `CLK_102M` |
| `capture already closed` | 对象已 `close` 后调用 `start` 或 `read` |
| `already running` | 实例已在持续采集，或正被一笔 `read` 占用 |
| `start requires cb` | `open` 时未提供持续采集的回调 |
| `read requires a coroutine` | 当前 Lua 调用无法挂起 |
| `first_edge disabled by open` | `first_edge` 指定的边沿未在 `open` 中启用 |
| `timeout` | `read` 到达接收超时，仍未满足静默或点数条件 |
| `cancelled` | `read` 被 `stop` 或 `close` 取消 |

抛错摘要：`expect INPUT_PDDR or INPUT_PINNO`、`invalid pin id`、`timer out of range`、`queue_size out of range`、`threshold out of range`、`clk out of range`、`edge out of range`、`idle_ms out of range`、`max_posts out of range`、`cb expects a function`，以及对应键 `must be an integer`。

---

## 10. 资源上限与生命周期

| 项 | 上限 / 说明 |
| --- | --- |
| 捕获对象 | **4** 路，对应 TIMER0～TIMER3 |
| 与 PWM | 同一路 TIMER 不能同时 `MODE_TIMER` 出波 |
| `queue_size` | 256～2048 |
| 每批点数 | 普通模式最多 `threshold`，触发模式最多 `trigger.max_points` |
| 持续采集的交付块 | 每路 **2** 块。两块都还在队列里时，新的一批丢掉 |
| `max_posts` | 持续采集时每路每秒 1～16 次投递 |
| `read` 的点数 | 不超过 `max_points`，默认等于 `queue_size`。完成时一次返回 |
| `idle_ms` | 0～1000，默认 15 |
| 回调 | 使用 `start` 时在 `open` 登记一个。只使用 `read` 的实例可省略 |

`open` 占用引脚和 TIMER。每次 `start` 或 `read` 都创建新的 `session`。`stop` 停止或取消采集，保留实例资源。`read` 完成后自动停 TIMER，取走结果后可再次采集。`close`、`__gc` 和虚拟机退出时释放实例资源。

**休眠：** `start` 之后设备保持运行，sleep1、sleep2、hibernate 都进不去。要进任何休眠，必须先关掉捕获：`stop` 或 `close` 都会停掉计数器。TIMER0～4 里只要还有别的路在跑（另一路捕获，或 `pwm` 的 `MODE_TIMER`），这张票仍然在，设备还是睡不了。

---

## 11. 完整示例

[方波频率和占空比测量](../../../../../examples/nt26/peripherals/capture/square_wave)将普通 IO 域设为 3.3 V。默认由 `pwm` 用 TIMER2 在 PIN54（GPIO3）输出 240 Hz、50% 占空比的方波，用跳线接到 PIN23（GPIO2），由 TIMER0 捕获。测外部方波时，将示例中的 `PWM_ENABLED` 设为 `false`，将外部信号接到 PIN23 并共地。

回环模式下，UART1 用 115200 8N1、无流控，收包回调处理 `PWM <整数频率>`。每次发送一条命令，末尾可带回车换行。例如发送 `PWM 1000`，成功返回 `OK PWM 1000 Hz`。输出保持 50% 占空比，参数范围为 1～13,000,000 Hz。示例运行时关闭 DTU 上下行透传。

每次调频先停捕获，再设置 PWM。设置超过 1 kHz 时，PWM 继续输出，串口正常应答，回环捕获保持暂停，以限制捕获中断负载。设置回 1 kHz 或以下时自动恢复测量。

触发规则每次交付一个完整周期的三个边沿，Lua 回调更新频率和高电平占空比，主协程每秒打印一次。默认接受 1 µs～1 s 的高、低脉冲，连续 3 秒没有有效周期时显示等待信号。

红外接收头解 NEC：[`examples/nt26/peripherals/capture/ir`](../../../../../examples/nt26/peripherals/capture/ir)。DATA 接 PIN22，TIMER0，26 MHz 双边沿。回调只投递，状态机在工作协程里。

[`examples/nt26/peripherals/capture/ev1527`](../../../../../examples/nt26/peripherals/capture/ev1527) 从 433 接收头的 DATA 解出 20 位码号和 4 位按键。示例将普通 IO 域设置为 3.3 V，DATA 接 PIN23（GPIO2），使用内部下拉、TIMER0 和 26 MHz 双边沿捕获。使用时需确认 PIN23 未被 UART1 硬件流控或其他外设占用。C 层先匹配同步头，检查帧内脉宽，录到 48 个后续沿才交给 Lua 检查位编码。

EV1527 示例在 Lua 层默认启用 200 ms 防抖。同一码号、同一按键的相邻有效帧间隔小于 200 ms 时，重复帧不会打印。换键或换遥控器会立即报告。将示例中的 `DEBOUNCE_MS` 设为 `0` 可关闭。

[DS18B20 应答捕获和温度读取](../../../../../examples/nt26/peripherals/onewire/ds18b20_capture)用 `read` 在 PIN23 上先发复位、再记录主机释放和传感器应答的三个边沿。接线沿用外供电和 4.7 kΩ 上拉。`capture` 关闭并释放引脚后，硬件 `onewire` 在同一脚完成温度转换和读取，校验通过后打印温度。每轮结束后等待 2 秒再抓取。`tx` 的段结束受 RTOS 调度影响，适合这里的复位脉冲。

---

## 修订记录

| 版本 | 日期 | 说明 |
| --- | --- | --- |
| 1.0.0 | 2026-11-24 | 按当前实现重写：设计理念、红外与 EV1527 场景、分批回调和 API |
| 1.0.1 | 2026-11-24 | 写明 `start` 之后无法休眠，要休眠需 `stop` 或 `close` |
| 1.0.2 | 2026-11-24 | 更正：启动后所有休眠态都进不去，不只是 sleep1 |
| 1.0.3 | 2026-11-26 | 补全一次性 `read`、DHT11 调用示例、输入上下拉、错误返回和资源生命周期 |
| 1.0.4 | 2026-11-30 | 完整示例补上 433 / EV1527 读码 |
| 1.0.5 | 2026-12-11 | 增加可选触发采集规则，EV1527 示例启用前导过滤和按点数收帧 |
