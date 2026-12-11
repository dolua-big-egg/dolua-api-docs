# lp

**文档版本** `1.3.0`

低功耗与驻网模块。用来设定休眠**目标**、等驻网、收网络/唤醒事件，以及用投票在“有业务要保活”和“允许睡”之间切换。本模块还提供本地 SIM 配置读写和运行时切卡。

```lua
local lp = require("lp")
```

平台预加载模块，无需额外 `.lua` 文件。主脚本虚拟机启动时还会放入全局 `_G.lp`；推荐仍写 `local lp = require("lp")`。

---

## 目录

- [1. 模块定位](#1-模块定位)
- [2. 框架结构](#2-框架结构)
- [3. 低功耗机制](#3-低功耗机制)
- [4. 对象模型](#4-对象模型)
- [5. 常量与枚举](#5-常量与枚举)
- [6. 类型约定](#6-类型约定)
- [7. 模块函数](#7-模块函数)
  - [7.1 `lp.set_mode`](#7-1-set-mode)
  - [7.2 `lp.get_mode`](#7-2-get-mode)
  - [7.3 `lp.islink`](#7-3-islink)
  - [7.4 `lp.wait_link` / `lp.wait_attach`](#7-4-wait-link)
  - [7.5 `lp.reg_netcb`](#7-5-reg-netcb)
  - [`lp.reg_cellcb`](#reg-cellcb)
  - [7.6 `lp.vote_create`](#7-6-vote-create)
  - [7.7 `lp.config`](#7-7-config)
  - [7.8 `lp.simslot`](#7-8-simslot)
  - [7.9 `lp.wkpad`](#7-9-wkpad)
  - [7.10 `lp.wake_src`](#7-10-wake-src)
  - [7.11 `lp.last_slp`](#7-11-last-slp)
  - [7.12 `lp.chg_pin`](#7-12-chg-pin)
  - [7.13 `lp.pwrkey`](#7-13-pwrkey)
  - [7.14 `lp.sleep_limit`](#7-14-sleep-limit)
  - [7.15 `lp.sleep_ms`](#7-15-sleep-ms)
  - [7.16 `lp.sleep_est`](#7-16-sleep-est)
  - [7.17 `lp.dstmr`](#7-17-dstmr)
  - [7.18 `lp.dstmr_stop`](#7-18-dstmr-stop)
  - [7.19 `lp.dstmr_on`](#7-19-dstmr-on)
  - [7.20 `lp.dstmr_left`](#7-20-dstmr-left)
  - [7.21 `lp.flag`](#7-21-flag)
  - [7.22 `lp.time_ok`](#7-22-time-ok)
  - [7.23 `lp.io_hold`](#7-23-io-hold)
  - [7.24 `lp.agpio_sleep_power`](#7-24-agpio-sleep-power)
- [8. 对象方法（vote）](#8-对象方法vote)
  - [8.1 `obj:acquire`](#8-1-acquire)
  - [8.2 `obj:release`](#8-2-release)
  - [8.3 `obj:vote`](#8-3-vote)
  - [8.4 `obj:clear`](#8-4-clear)
  - [8.5 `obj:status`](#8-5-status)
- [9. 网络与唤醒回调](#9-网络与唤醒回调)
- [10. 投票语义](#10-投票语义)
- [11. 错误与返回约定](#11-错误与返回约定)
- [12. 资源上限与生命周期](#12-资源上限与生命周期)
- [13. 选型对照](#13-选型对照)
- [14. 完整示例](#14-完整示例)
- [修订记录](#修订记录)

---

## 1. 模块定位

`lp` 管两件相关的事：

1. **休眠目标**：告诉设备“空闲时希望睡到哪一档”，而不是“现在立刻睡着”。
2. **驻网与卡**：查是否已 PDP 驻网、阻塞等待驻网、收驻网/掉网/插拔卡/模式变化/唤醒事件；读写本地 SIM 策略、运行时切卡。

业务脚本的典型顺序：

```lua
lp.reg_netcb(on_net)
lp.wait_link(-1)                 -- 需要网络时
lp.set_mode(lp.MODE_LOW_POWER)   -- 设目标：空闲后 Sleep1、保持在网
-- 之后用 rt.delay / mbox_recv 让出，系统才可能真睡
```

投票实例（`lp.vote_create`）给多任务场景用：有人 `acquire` 就拉回常电；票全部释放并过了延迟，再把目标设回约定的休眠档。

---

## 2. 框架结构

```
┌─────────────────────────────────────────────────────────┐
│  Lua 脚本                                                │
│  set_mode / wait_link / reg_netcb / vote_* / config     │
└────────────────────────────┬────────────────────────────┘
                             │
        ┌────────────────────┼────────────────────┐
        ▼                    ▼                    ▼
┌───────────────┐  ┌─────────────────┐  ┌─────────────────┐
│ 目标模式       │  │ 驻网与卡         │  │ 投票实例         │
│ 当前档 / 目标档 │  │ 等待驻网         │  │ acquire 保活     │
│ 不立刻入睡     │  │ 事件投递到调度   │  │ 全释放后延迟切档  │
└───────┬───────┘  └────────┬────────┘  └────────┬────────┘
        │                   │                    │
        └───────────────────┼────────────────────┘
                            ▼
┌─────────────────────────────────────────────────────────┐
│  休眠门控                                                │
│  目标允许睡 且 整机所有线程都空闲 → 才进入对应休眠        │
│  任一任务在跑、在打日志、在忙等 → 保持清醒                │
└─────────────────────────────────────────────────────────┘
```

| 路径 | 调用当场做什么 | 是否马上睡着 | 典型用途 |
| --- | --- | --- | --- |
| `set_mode` | 更新目标档，网络侧按档切射频/驻网策略 | 否 | 选定 Sleep1 / 飞行休眠 / 常电 |
| `vote` 保活 | 有票则目标拉到常电 | 否 | 多任务：干活时不准睡 |
| `wait_link` / `mbox_recv` / `rt.delay` | 当前 Lua 任务让出 | 让出后**有机会**睡 | 空闲等待 |
| `reg_netcb` | 登记回调 | 否 | 看驻网、切档、唤醒源 |

---

## 3. 低功耗机制

### 3.1 目标，不是开关

`lp.set_mode(mode)` 以及投票在“全票释放”后切回去的档，都是 **目标休眠等级**：

- 表示：当整机真正空闲时，**允许**进入哪一档。
- **不表示**：函数返回的那一瞬间设备已经睡着。

`lp.get_mode()` 读到的是网络管理当前采用的目标档，同样不能当成“此刻 CPU 已经停钟”。电流表上看到入睡，一定还要满足下面的空闲条件。

### 3.2 必须全体空闲

休眠是整机行为。Lua 只是其中一条（或几条）任务，协议栈、定时器、串口、其它 OS 线程同样参与门控。

**会进入空闲、从而给休眠开门的写法：**

| 写法 | 为何算空闲 |
| --- | --- |
| `rt.delay(ms)` | 当前任务挂起，到期前不占 CPU |
| `rt.delay(-1)` | 一直让出，直到被事件唤醒 |
| `rt.mbox_recv(topic)` / 带超时的 recv | 阻塞在邮箱上 |
| `lp.wait_link` / `lp.wait_attach` | 阻塞等驻网（内部同样是让出） |
| 所有已启动的 `rt.task` 都处于上述状态 | 没有人在跑脚本 |

**会挡住休眠的写法：**

| 写法 | 为何睡不着 |
| --- | --- |
| `while true do end` 空转 | 任务永远 busy |
| 主循环里不 `delay`、不 `mbox_recv` | 入口协程一直占着调度 |
| 长时间 `log.*` / `print` | 串口输出把系统拉在工作态，电流波形会被打印脉冲抬高 |
| `gpio` 的 `seq` 等同步占住 Lua 线程的接口 | 调用返回前整条 Lua 线程不空闲 |
| 硬件忙等（微秒级空转） | CPU 不让出 |

一条任务在 `delay`，另一条还在 `while true` 里转，**整机不能睡**。必须全体空闲。

测电流时：业务回调和 `log` 都先关掉或降到极少，否则串口会把休眠电流画成一串尖峰。

### 3.3 醒来之后

空闲入睡后，下列情况会把设备拉起来，然后再根据**当时的目标档**决定能不能睡回去：

- `rt.delay` / cron 到期（常见唤醒源是 RTC）
- 邮箱来了数据、`wait_link` 等到驻网
- 串口有数据、引脚、USB、电源键、充电
- Sleep1 在网时协议栈自己的寻呼/测量（见 [3.6](#36-sleep1在网一秒一次扫站是正常现象)）

唤醒会通过 `lp.WAKE` 回调通知（见 [第 9 节](#9-网络与唤醒回调)）。脚本不必、也不应该在回调里再调一次 `set_mode` 来“恢复睡眠”——目标档还在，空闲后会再睡。

### 3.4 工作模式

| 符号 | 值 | 射频 / 网络 | 空闲后的休眠 | 说明 |
| --- | --- | --- | --- | --- |
| `lp.MODE_NORMAL` | `0` | 开，保持驻网 | 不主动进休眠 | 常电，CPU 保持工作 |
| `lp.MODE_LOW_POWER` | `1` | 开，**保持在网** | Sleep1 | 低功耗 1。见 3.6 |
| `lp.MODE_LOW_POWER_2` | `2` | 关 | Sleep1 | 低功耗 2，`islink` 固定为 `0` |
| `lp.MODE_PSM_PLUS` | `3` | 关 | 深睡 | 唤醒按复位路径恢复，脚本会重新跑。一般产品流程慎用 |
| `lp.MODE_FLIGHT` | `4` | 关 | 保持活动 | 飞行模式，Lua、串口等本地业务继续运行 |
| `lp.MODE_FLIGHT_IDLE` | `5` | 关 | Idle | 空闲时等待中断并允许动态降频，任务就绪后继续执行 |

`MODE_LOW_POWER_2`、`MODE_PSM_PLUS`、`MODE_FLIGHT` 和 `MODE_FLIGHT_IDLE` 下，`lp.islink()` 返回 `0`。切回 `MODE_NORMAL` 或 `MODE_LOW_POWER` 后重新开射频、驻网。

### 3.5 网络协议会跟着目标档自动挂起

平台上的网络协议（TCP socket、MQTT 等）已经按低功耗目标做过适配。

切到 `MODE_LOW_POWER_2`、`MODE_PSM_PLUS`、`MODE_FLIGHT` 或 `MODE_FLIGHT_IDLE` 时：

- 协议自己感应休眠目标，把连接和协议线程 **自动挂起**。
- **不必**先手动 `close` / 断开 MQTT / 拆 socket。先关连接再 `set_mode` 是多余的，也容易把业务状态机写乱。
- 脚本侧对象还可以留着；射频关掉期间它们不再占着会话。

切回在网档（`MODE_NORMAL` / `MODE_LOW_POWER`）后，这些协议会按自身的重连 / 恢复逻辑继续跑，同样不需要为了“配合休眠”先拆再建。

`MODE_LOW_POWER`（Sleep1）保持在网，协议会话继续有效，只是空闲时整机可以 Sleep1。

### 3.6 Sleep1：在网，一秒一次扫站是正常现象

`MODE_LOW_POWER` 的目标是 **Sleep1 且保持驻网**。

设备并没有离开蜂窝网。空闲入睡后，协议栈仍要维持小区：大约 **每秒一次** 的寻呼监听 / 测基站脉冲。电流表上会看到周期性尖峰，这是 Sleep1 的正常行为，不是漏睡、也不是脚本把系统反复打醒。

不要为了“削平这一秒一跳”去改 Lua 逻辑。若业务允许长时间离网，应把目标改成 `MODE_LOW_POWER_2`（关射频），脉冲才会消失，但同时没有网络。

Sleep1 周期醒来时，`reg_netcb` 里有时会看到 `WAKE` + `WAKE_RTC`，往往一闪而过。不必对每一次 RTC 都做重业务。

### 3.7 和脚本节奏的关系

推荐结构：

```lua
lp.set_mode(lp.MODE_LOW_POWER)   -- 只设目标
while true do
    -- 短业务
    rt.delay(60000)              -- 让出 60s：这段空闲才可能 Sleep1
end
```

入口若不再干活，用 `rt.delay(-1)`，避免自己用短周期 `delay` 把休眠打成“定时闹钟”。投票 demo 就是这种写法：干活的 task 自己 `delay`，入口 `delay(-1)`。

---

## 4. 对象模型

模块函数直接挂在 `lp` 表上。另外 `lp.vote_create` 返回 **vote userdata**：

```lua
local vote, err = lp.vote_create({
    sleep_mode = lp.MODE_LOW_POWER_2,
    max_keys = 8,
    sleep_delay_ms = 3000,
})
vote:acquire("task_a")
```

方法必须通过该对象调用：

```lua
vote:acquire("k")            -- 推荐
vote.acquire(vote, "k")      -- 等价
vote.acquire("k")            -- 错误
lp.acquire(vote, "k")        -- 错误：模块表上没有实例方法
```

对象被回收后实例拆除。仍在投票的脚本必须持有引用。

本模块其它接口都不是对象方法。

---

## 5. 常量与枚举

全部挂在 `lp` 表上，值为整数。

### 5.1 休眠目标 `mode`

用于 `lp.set_mode` / `lp.get_mode`、`vote_create` 的 `sleep_mode`、`MODE_CHANGE` 的第二参。

| 符号 | 值 | 用在哪个参数 |
| --- | --- | --- |
| `lp.MODE_NORMAL` | `0` | 目标档；**不能**作为 `vote_create` 的 `sleep_mode` |
| `lp.MODE_LOW_POWER` | `1` | 目标档 / 投票入睡档 |
| `lp.MODE_LOW_POWER_2` | `2` | 同上，投票默认档 |
| `lp.MODE_PSM_PLUS` | `3` | 目标档 / 投票入睡档 |
| `lp.MODE_FLIGHT` | `4` | 通过 `lp.set_mode` 设置，CPU 保持活动 |
| `lp.MODE_FLIGHT_IDLE` | `5` | 通过 `lp.set_mode` 设置，空闲时允许 WFI 动态降频 |

模式见 [3.4](#34-工作模式)。`set_mode` 收到无效值时抛错，`vote_create` 收到不支持的休眠档时返回 `nil, err`。

### 5.2 网络回调 `state`

`reg_netcb` 回调第一参。

| 符号 | 值 | 含义 | 第二参 `extra` |
| --- | --- | --- | --- |
| `lp.NET_DETACHED` | `0` | 未驻网 | 无（不要读） |
| `lp.NET_ATTACHED` | `1` | 已驻网 | 无 |
| `lp.SIM_REMOVED` | `2` | SIM 拔出/不可用 | 无 |
| `lp.SIM_READY` | `3` | SIM 就绪 | 无 |
| `lp.MODE_CHANGE` | `4` | 工作模式已切换 | 切换后的 `mode` |
| `lp.WAKE` | `5` | 从休眠唤醒恢复 | 唤醒源 `WAKE_*` |

### 5.3 唤醒源

仅当 `state == lp.WAKE` 时，第二参为下列之一。

| 符号 | 值 | 含义 |
| --- | --- | --- |
| `lp.WAKE_POR` | `0` | 上电 / 复位 |
| `lp.WAKE_RTC` | `1` | RTC（含 delay/cron 到期、Sleep1 周期醒） |
| `lp.WAKE_PAD` | `2` | 引脚 |
| `lp.WAKE_UART` | `3` | 串口 |
| `lp.WAKE_USB` | `4` | USB |
| `lp.WAKE_PWRKEY` | `5` | 电源键 |
| `lp.WAKE_CHARG` | `6` | 充电 |

`lp.wake_src()` 的返回值也是这组整数。

### 5.4 实际睡眠档 `SLP_*` {#5-4-slp}

用于 `lp.last_slp()`。这是上次实际进入的档，**不是** `MODE_*` 目标档。

| 符号 | 值 | 含义 |
| --- | --- | --- |
| `lp.SLP_ACTIVE` | `0` | 醒着 |
| `lp.SLP_IDLE` | `1` | 空闲 |
| `lp.SLP_SLEEP1` | `2` | Sleep1，醒来后脚本还在 |
| `lp.SLP_SLEEP2` | `3` | Sleep2 |
| `lp.SLP_HIB` | `4` | Hibernate |

### 5.5 唤醒脚编号 {#5-5-wkpad}

用于 `lp.wkpad` 的第一参。只有 `0`～`5`。

| 编号 | NT26 对应脚 |
| --- | --- |
| `0` | WAKEUP0，模块 PIN 87 |
| `1` | USB_VBUS，模块 PIN 61 |
| `2` | USIM_DET，模块 PIN 79 |
| `3`～`5` | 可关掉唤醒、改回常电脚。`0`～`2` 不能关 |

---

## 6. 类型约定

| 名称 | 实际类型 | 取值 |
| --- | --- | --- |
| `mode` | integer | `MODE_NORMAL` / `MODE_LOW_POWER` / `MODE_LOW_POWER_2` / `MODE_PSM_PLUS` / `MODE_FLIGHT` / `MODE_FLIGHT_IDLE` |
| `VoteObj` | userdata | `vote_create` 成功返回值 |
| `key` | string | 非空，最长 31 字节 |
| `timeout_ms` | integer | `-1` 或省略=无限等；`>=0` 为毫秒 |
| `sim_id` | integer | `0` 翻转，`1` / `2` 指定卡槽 |
| `pdp` | integer | `0` 未驻网，`1` 已驻网（**不是 boolean**） |
| `SLP_*` | integer | `last_slp` 的返回，不是 `MODE_*` |
| 开关布尔 | boolean 或 `0`/`1` | `wkpad` 写入、`sleep_limit`、`flag`。其它数字非法 |

`lp.islink()` 返回整数 `0`/`1`。在 Lua 里 `0` 仍为真，不要写 `if lp.islink() then`，应写 `if lp.islink() == 1 then`。

`wait_link` 返回的才是 boolean。

---

## 7. 模块函数

---

### 7.1 `lp.set_mode(mode)` {#7-1-set-mode}

设定休眠**目标**。不阻塞，不等待入睡。

**调用模式**

```lua
lp.set_mode(mode)
```

| 参数 | 类型 | 必填 | 说明 |
| --- | --- | --- | --- |
| `mode` | `mode` | 是 | 上表中的 `MODE_*` 值 |

**返回**

无返回值。模式切换由 LP 线程异步完成。传入无效的模式值时抛出 `invalid lp mode: <n>`。

```lua
lp.set_mode(lp.MODE_NORMAL)
lp.set_mode(lp.MODE_LOW_POWER)
lp.set_mode(lp.MODE_LOW_POWER_2)
lp.set_mode(lp.MODE_PSM_PLUS)
lp.set_mode(lp.MODE_FLIGHT)
lp.set_mode(lp.MODE_FLIGHT_IDLE)
```

切到无网络模式会关闭蜂窝射频，随后可收到相应的掉网及 SIM 状态回调。TCP、UDP、MQTT 自动挂起，切回在网档后按自身逻辑重连。两个飞行模式下，休眠投票只更新投票状态，切换工作模式用 `lp.set_mode`。

`MODE_FLIGHT_IDLE` 在运行时选择 WFI 动态降频，睡眠深度上限为 Idle。退出该模式后恢复平台配置中的 WFI 策略。

收到飞行空闲模式的切换回调后，可以读取当前模式和联网状态。

```lua
local lp = require("lp")
local log = require("log")

lp.reg_netcb(function(state, mode)
    if state == lp.MODE_CHANGE and mode == lp.MODE_FLIGHT_IDLE then
        log.info("mode=%d link=%d", lp.get_mode(), lp.islink()) -- mode=5 link=0
    end
end)
lp.set_mode(lp.MODE_FLIGHT_IDLE)
```

结束飞行空闲模式时，调用 `lp.set_mode(lp.MODE_NORMAL)` 恢复联网。

---

### 7.2 `lp.get_mode()` {#7-2-get-mode}

读 LP 线程已应用的工作模式。

**调用模式**

```lua
lp.get_mode()
```

无参数。

**返回**

整数，对应工作模式表中的 `MODE_*` 值。

```lua
local m = lp.get_mode()
```

---

### 7.3 `lp.islink()` {#7-3-islink}

读缓存的 PDP 驻网状态。

**调用模式**

```lua
lp.islink()
```

无参数。

**返回**

- `1`：已驻网
- `0`：未驻网

在 `MODE_LOW_POWER_2`、`MODE_PSM_PLUS`、`MODE_FLIGHT` 和 `MODE_FLIGHT_IDLE` 下返回 `0`。

```lua
if lp.islink() == 1 then
    -- 已驻网
end
```

---

### 7.4 `lp.wait_link([timeout_ms])` / `lp.wait_attach([timeout_ms])` {#7-4-wait-link}

阻塞当前任务，直到驻网或超时。`wait_attach` 是同一函数的别名。

已驻网则立即返回 `true`，不等待。

必须跑在 Lua 任务 / 协程里（与 `rt.delay` 相同）。在非法上下文会抛 `wait must run in coroutine/task` 或 `rt context not found`。

**调用模式**

```lua
lp.wait_link()
```

```lua
lp.wait_link(nil)
```

```lua
lp.wait_link(-1)
```

```lua
lp.wait_link(timeout_ms)
```

```lua
lp.wait_attach()
```

```lua
lp.wait_attach(timeout_ms)
```

| 参数 | 类型 | 必填 | 默认 | 说明 |
| --- | --- | --- | --- | --- |
| `timeout_ms` | integer | 否 | `-1`（无限等） | `nil`、省略、小于 `-1` 都按无限等；`0` 及以上为毫秒 |

**返回**

boolean：`true` 等到驻网（或调用时已经驻网）；`false` 超时。

等待期间当前任务空闲，**有利于**整机在目标档下入睡；驻网事件到来会唤醒该任务。

```lua
local ok = lp.wait_link(60000)
local ok2 = lp.wait_link(-1)
```

在 `MODE_LOW_POWER_2` 下射频是关的，会一直等不到驻网，不要用无限等待。

---

### 7.5 `lp.reg_netcb(cb)` {#7-5-reg-netcb}

登记网络 / 模式 / 唤醒回调。同一虚拟机重复登记会覆盖旧回调。

不允许在快捷回调上下文调用，否则抛 `reg_netcb not allowed in quick callback`。

登记成功后会 **立刻补一次** 当前驻网状态（`NET_ATTACHED` 或 `NET_DETACHED`），避免“先驻网后注册”丢首事件。

**调用模式**

```lua
lp.reg_netcb(cb)
```

| 参数 | 类型 | 必填 | 说明 |
| --- | --- | --- | --- |
| `cb` | function | 是 | 见 [第 9 节](#9-网络与唤醒回调) |

**返回**

- 成功：`true`
- 失败：抛错（`main vm not found` / `register rt topic failed` / 类型错误）

网管优先处理业务承载（CID 1）的上下线通知，并保留周期查询兜底。已有 `NET_ATTACHED` / `NET_DETACHED` 回调也会收到这些变化。

驻网后，`MODE_NORMAL` 默认每 30 秒复查，`MODE_LOW_POWER` 默认每 60 秒复查。未驻网时默认每 5 秒查一次，自动切卡计时期间会加快检查。底层通知到达时立即处理或唤醒复查。查询失败时等待 500 ms 重查一次，日志会记录失败与重查结果。稳定驻网时省略成功查询日志。

### `lp.reg_cellcb(cb)` {#reg-cellcb}

登记蜂窝异常回调。每个 VM 可以登记一个函数，重复登记会覆盖，`lp.reg_cellcb(nil)` 取消登记。成功返回 `true`。回调在本 VM 的事件循环执行，只接收登记后的事件。队列繁忙时，部分诊断事件可能省略，以给上下线通知预留空间。

```lua
local lp = require("lp")

lp.reg_cellcb(function(ev)
    print("cellular", ev.source, ev.event, ev.cause, ev.sim_slot, ev.cid)
end)
```

| 字段 | 说明 |
| --- | --- |
| `source` | `nas`、`rrc`、`esm`、`cereg` 或 `netif` |
| `event` | 该来源的原始事件号，各来源独立编号 |
| `cause` | 原因码。协议栈未提供时为 `nil` |
| `cause_type` | `cereg` 的原因码类型 |
| `sim_slot` | SIM 槽位，从 1 开始 |
| `cid` | 涉及的承载。无承载信息时为 `nil` |
| `pci`、`earfcn` | `nas` 提供有效无线信息时返回 |
| `tac`、`cell_id` | `cereg` 提供小区位置时返回 |

`nas` 的事件号 0～1 表示注册或 TAU 期间 RRC 释放，2～5 表示注册、TAU、服务请求或离网请求无响应，6～8 表示注册、TAU 或服务请求被拒，9 表示网络侧离网，10 表示检测到异常小区，11 表示无服务。`rrc` 的建连失败事件号为 2，原因码 1 为 T300 超时，2 为网络拒绝，3 为接入限制，4 为小区重选中止。`esm` 事件号 0 表示网络发起承载释放，1 表示终端发起。`cereg` 返回注册状态，`netif` 返回网卡状态变化原因。


---

### 7.6 `lp.vote_create(...)` {#7-6-vote-create}

创建投票实例。成功返回 userdata；失败返回 `nil, err`（**不抛错**）。

默认：入睡档 `MODE_LOW_POWER_2`，最多 8 个 key，全释放后延迟 **10000 ms** 再切档。

创建时 active 票数为 0，会马上启动入睡倒计时（与“全释放”相同）。若你紧接着 `acquire`，倒计时会被取消并拉回常电。

`sleep_mode` **不能** 是 `MODE_NORMAL`。

**调用模式（表）**

```lua
lp.vote_create()
```

```lua
lp.vote_create({})
```

```lua
lp.vote_create({sleep_mode = lp.MODE_LOW_POWER_2})
```

```lua
lp.vote_create({mode = lp.MODE_LOW_POWER})
```

```lua
lp.vote_create({target_mode = lp.MODE_LOW_POWER_2})
```

```lua
lp.vote_create({sleep_mode = lp.MODE_LOW_POWER_2, max_keys = 8})
```

```lua
lp.vote_create({sleep_mode = lp.MODE_LOW_POWER_2, max_key_depth = 8})
```

```lua
lp.vote_create({sleep_mode = lp.MODE_LOW_POWER_2, sleep_delay_ms = 3000})
```

```lua
lp.vote_create({sleep_mode = lp.MODE_LOW_POWER_2, delay_ms = 3000})
```

```lua
lp.vote_create({
    sleep_mode = lp.MODE_LOW_POWER_2,
    max_keys = 8,
    sleep_delay_ms = 3000,
})
```

表字段别名（后写的覆盖先写的）：

| 字段 | 别名 | 默认 | 约束 |
| --- | --- | --- | --- |
| `sleep_mode` | `mode`，`target_mode` | `MODE_LOW_POWER_2` | 可选 `MODE_LOW_POWER`、`MODE_LOW_POWER_2` 或 `MODE_PSM_PLUS` |
| `max_keys` | `max_key_depth` | `8` | `1..32` |
| `sleep_delay_ms` | `delay_ms` | `10000` | `>= 0`；`0` 表示全释放后立刻切档 |

**调用模式（位置参）**

```lua
lp.vote_create(sleep_mode)
```

```lua
lp.vote_create(sleep_mode, max_keys)
```

```lua
lp.vote_create(sleep_mode, max_keys, sleep_delay_ms)
```

第一参必须是数字（模式）。不是 table 也不是数字时，三个参数都走默认值。

**返回**

- 成功：`VoteObj`
- 失败：`nil, err`，`err` 为下列之一：`invalid sleep mode` / `invalid max_keys` / `invalid sleep_delay_ms` / `vote instance limit reached` / `out of memory`

```lua
local vote, err = lp.vote_create({
    sleep_mode = lp.MODE_LOW_POWER_2,
    max_keys = 8,
    sleep_delay_ms = 3000,
})
if not vote then
    log.error("%s", err)
    return
end
```

---

### 7.7 `lp.config([tbl])` {#7-7-config}

读写 **本地 KV 里的 SIM / 驻网策略**（与 `AT+SIMCFG` 同类，不是当前瞬时射频状态）。改完下次按配置生效；运行时立刻切卡请用 `simslot`。

**调用模式**

```lua
lp.config()
```

```lua
lp.config(nil)
```

```lua
lp.config({slot = 1})
```

```lua
lp.config({
    slot = 1,
    sw_auto = 1,
    ready_time = 3,
    attach_time = 60,
    sw_num = 8,
    sw_silent = 600,
    remember = 0,
    slot2_disable = 0,
})
```

无参或 `nil`：只读，返回完整表。有表：只改出现的字段，未出现的字段保持原值。

| 字段 | 类型 | 合法取值 | 含义 |
| --- | --- | --- | --- |
| `slot` | integer | `1` 或 `2` | 默认卡槽（对外编号） |
| `sw_auto` | integer | `0` / `1` | 双卡自动切换 |
| `ready_time` | integer | `> 0` | 卡就绪超时（秒） |
| `attach_time` | integer | `> 0` | 驻网超时（秒） |
| `sw_num` | integer | `1..255` | 连续自动切卡上限 |
| `sw_silent` | integer | `> 0` | 达上限后的静默秒数 |
| `remember` | integer | `0` / `1` | 是否记忆上次驻网成功的卡槽 |
| `slot2_disable` | integer | `0` / `1` | `1`：禁用外部卡槽 2，调度不再切过去 |

这些开关是 **整数 0/1**，不是 Lua boolean。`sw_auto = true` 会当成非法。

**返回**

- 成功：完整配置 table（含未改的字段）
- 失败：`nil, err`（`read failed` / `invalid param` / `write failed`）

自动切卡监测只在 `MODE_NORMAL` / `MODE_LOW_POWER`（在网档）下进行。

---

### 7.8 `lp.simslot([sim_id])` {#7-8-simslot}

查询或请求 **运行时** 切卡。始终返回当前生效卡槽（对外编号 `1` / `2`）。

**调用模式**

```lua
lp.simslot()
```

```lua
lp.simslot(nil)
```

```lua
lp.simslot(0)
```

```lua
lp.simslot(1)
```

```lua
lp.simslot(2)
```

| 参数 | 含义 |
| --- | --- |
| 省略 / `nil` | 只查询 |
| `0` | 在 `1` ↔ `2` 之间翻转后请求切换 |
| `1` | 请求切到卡槽 1 |
| `2` | 请求切到卡槽 2 |

切换是异步请求。函数返回的是 **此刻读到的槽位**，可能仍是切换前的值。非法参数或读槽失败抛错：`invalid sim_id (0|1|2)` / `get sim slot failed` / `invalid current sim slot`。

不写本地 KV；与 `config().slot` 不是同一层。

---

### 7.9 `lp.wkpad(...)` {#7-9-wkpad}

读取或配置唤醒脚的功能、触发边沿和上下拉。配置时可以一并登记该脚的 Lua 中断回调。

**调用模式**

```lua
lp.wkpad(pad)
```

```lua
lp.wkpad(pad, enable, pos, neg, pull_up, pull_down [, cb])
```

| 参数 | 类型 | 必填 | 说明 |
| --- | --- | --- | --- |
| `pad` | integer | 是 | `0`～`5`，见 [5.5](#5-5-wkpad) |
| `enable` | boolean 或 `0`/`1` | 写入时必填 | `true` 当唤醒脚。`false` 只允许 `pad` 为 `3`～`5` |
| `pos` | boolean 或 `0`/`1` | 写入时必填 | 上升沿 |
| `neg` | boolean 或 `0`/`1` | 写入时必填 | 下降沿 |
| `pull_up` | boolean 或 `0`/`1` | 写入时必填 | 内部上拉 |
| `pull_down` | boolean 或 `0`/`1` | 写入时必填 | 内部下拉 |
| `cb` | function 或 nil | 否 | `cb(pad, level)` 接收引脚中断。显式传 `nil` 取消本虚拟机的该脚回调，省略则沿用已有回调 |

布尔只接受 `true`/`false` 或整数 `0`/`1`。数字 `0` 是假。其它数字抛错。

上升沿和下降沿都为假时，这根脚不会唤醒，跟 `enable` 是否为真无关。上拉和下拉不能同时为真。

登记回调时，`enable` 必须为真，并启用至少一种边沿。模组清醒时，符合配置的 WAKEUP 引脚中断会投递到 Lua 调度循环。`pad` 是 `0`～`5`，`level` 是中断时采样的电平，低为 `0`，高为 `1`。

每个虚拟机、每根唤醒脚各登记一个回调，重复登记会替换。引脚的硬件配置由各虚拟机共享。回调应尽快返回，耗时操作放到任务中。输入没有软件去抖，事件队列繁忙时可能丢弃边沿。虚拟机重启后要重新登记。

`lp.WAKE` 仍通过 [网络与唤醒回调](#9-网络与唤醒回调) 通知休眠恢复。唤醒脚中断回调以底层是否派发引脚中断为准。

**返回**

- 只传 `pad`：表 `{ enable, pos, neg, pull_up, pull_down }`，字段都是 boolean
- 写入：无返回
- 失败：抛错

```lua
local lp = require("lp")
local log = require("log")

-- WAKEUP0 上拉，下降沿触发。清醒时可以收到引脚中断。
lp.wkpad(0, true, false, true, true, false, function(pad, level)
    log.info("WAKEUP%d level=%d", pad, level)
end)

local cfg = lp.wkpad(0)
```

不让出协程。不写配置，下次上电按固件默认。AT 侧是 `AT+WKPAD`，见 [链路手册](../../at/manual/link.md#6-atwkpad)。

---

### 7.10 `lp.wake_src()` {#7-10-wake-src}

读这次醒来的原因，取值见 [5.3](#53-唤醒源)。

```lua
lp.wake_src()
```

无参数。返回 `lp.WAKE_POR` 等整数。不抛错。

和 `reg_netcb` 里 `WAKE` 的第二参是同一组数。上电后、还没睡过时，读到的是上电。

---

### 7.11 `lp.last_slp()` {#7-11-last-slp}

上次实际进入的睡眠档，取值见 [5.4](#5-4-slp)。

```lua
lp.last_slp()
```

返回 `lp.SLP_*`。不抛错。还没睡过时是 `lp.SLP_ACTIVE`。

---

### 7.12 `lp.chg_pin()` {#7-12-chg-pin}

读充电检测脚电平。

```lua
lp.chg_pin()
```

- `true`：悬空或高
- `false`：低

不抛错。这是脚电平，不是 [charge](../peripherals/charge.md) 的充电状态。

---

### 7.13 `lp.pwrkey()` {#7-13-pwrkey}

读电源键电平。模块 PIN 7，脚本 GPIO 打不开这根脚。

```lua
lp.pwrkey()
```

- `true`：悬空或高
- `false`：低

不抛错。

---

### 7.14 `lp.sleep_limit(enable [, ms])` {#7-14-sleep-limit}

限制单次最长睡眠，单位毫秒。

```lua
lp.sleep_limit(true, 60000)
```

```lua
lp.sleep_limit(false)
```

```lua
lp.sleep_limit(false, 0)
```

| 参数 | 类型 | 必填 | 说明 |
| --- | --- | --- | --- |
| `enable` | boolean 或 `0`/`1` | 是 | 是否限制 |
| `ms` | integer | `enable` 为真时建议给出 | `0`～`4294967295`。省略当作 `0` |

无返回。`ms` 越界抛 `invalid sleep limit ms`。

只在射频关闭时，到点一定会醒回脚本。在网时，协议栈的寻呼时间更短的话，可能停在寻呼流程里，不会按这个上限醒回应用。

---

### 7.15 `lp.sleep_ms()` {#7-15-sleep-ms}

读刚刚这次实际睡了多少毫秒。

```lua
lp.sleep_ms()
```

返回整数。不抛错。

Sleep1 真正睡下去再醒之后，这个数才是这一次的时长。这次没睡成（进睡眠失败）时，读到的仍是上一次成功睡眠的毫秒。Sleep2 / Hibernate 成功后脚本会重新启动，不要在旧回调里等这个数。

---

### 7.16 `lp.sleep_est()` {#7-16-sleep-est}

读即将入睡时估计的睡眠毫秒。实际往往会短一点，不到 100 ms。

```lua
lp.sleep_est()
```

返回整数。不抛错。

平时调用读到的是上一次估计，不是「如果现在睡会睡多久」。要这次实际睡了多久，用 `lp.sleep_ms()`。

---

### 7.17 `lp.dstmr(id, ms)` {#7-17-dstmr}

启动一个深睡定时器。睡眠过程中也会走时，到期把模组唤醒。

```lua
lp.dstmr(id, ms)
```

| 参数 | 类型 | 必填 | 说明 |
| --- | --- | --- | --- |
| `id` | integer | 是 | `0`～`6`。`0` 和 `1` 不写 Flash，最长约 2.5 小时。`2`～`6` 写入 Flash，最长约 740 小时 |
| `ms` | integer | 是 | 大于 `0`，且不超过 `4294967295` |

无返回。`id` 非法抛 `invalid dstmr id, expect 0~6`。`ms` 非法抛 `invalid dstmr ms`。

`7`～`9` 不开放。没有单独的到期回调；醒来后用 `lp.reg_netcb` 的 `WAKE`，或再读 `lp.dstmr_on`。`0`/`1` 与 `2`～`6` 都能在 Hibernate 里唤醒。

不让出协程。AT 侧是 `AT+DSTMR`（第二参 `0` 即 `dstmr_stop`），见 [链路手册](../../at/manual/link.md#7-atdstmr)。

---

### 7.18 `lp.dstmr_stop(id)` {#7-18-dstmr-stop}

停掉一个深睡定时器。

```lua
lp.dstmr_stop(id)
```

`id` 为 `0`～`6`。无返回。非法 `id` 抛 `invalid dstmr id, expect 0~6`。

---

### 7.19 `lp.dstmr_on(id)` {#7-19-dstmr-on}

这个深睡定时器是否还在跑。

```lua
lp.dstmr_on(id)
```

返回 boolean。非法 `id` 抛 `invalid dstmr id, expect 0~6`。

---

### 7.20 `lp.dstmr_left(id)` {#7-20-dstmr-left}

离到期还有多少毫秒。

```lua
lp.dstmr_left(id)
```

返回整数。非法 `id` 抛 `invalid dstmr id, expect 0~6`。已停掉的定时器不要把返回值当成剩余时间。

---

### 7.21 `lp.flag([v])` {#7-21-flag}

读写 1 个比特。Sleep1、Sleep2、Hibernate 醒来后都还在。

```lua
lp.flag()
```

```lua
lp.flag(nil)
```

```lua
lp.flag(true)
```

```lua
lp.flag(false)
```

```lua
lp.flag(0)
```

```lua
lp.flag(1)
```

省略或 `nil` 只读。写入接受 `true`/`false` 或 `0`/`1`。

**返回**

- 成功：boolean，即当前值（写入时就是刚写进去的值）
- 失败：抛 `invalid bool, expect true/false or 0/1`

只有这 1 比特，不够存计数。

---

### 7.22 `lp.time_ok()` {#7-22-time-ok}

系统时间是否已经和网络对齐。

```lua
lp.time_ok()
```

- `true`：已对齐
- `false`：还没有

不抛错。未驻网时为 `false`。

---

### 7.23 `lp.io_hold([enable])` {#7-23-io-hold}

控制统一休眠回调中的自动 AGPIO 输出保持和 AON 锁存。默认 `true`。

```lua
lp.io_hold(false)  -- 后续休眠不自动钉住 AGPIO 输出、不使能 AON latch
lp.io_hold(true)   -- 恢复自动保持
local enabled = lp.io_hold() -- 或 lp.io_hold(nil)，只查询
```

写入接受 boolean 或整数 `0`/`1`，返回设置后的 boolean。关闭时也跳过 NET 灯的 `sleep_keep` 写入；Sleep1 的 GPIO 数字核方向/输出/中断备份恢复、软 I2C 休眠释放/恢复继续工作。此接口不把 AGPIO 切为高阻、不关闭 AGPIO LDO，也不停止 APWM。

### 7.24 `lp.agpio_sleep_power([enable])` {#7-24-agpio-sleep-power}

设置 **休眠期间** AGPIO LDO 是否供电，默认 `true`。不改变电压档位。

```lua
lp.agpio_sleep_power(false) -- 进睡准备的最后一步关闭 AGPIO LDO
lp.agpio_sleep_power(true)  -- 后续休眠保留 AGPIO 供电
local enabled = lp.agpio_sleep_power() -- 或传 nil，只查询策略
```

写入接受 boolean 或整数 `0`/`1`，返回设置后的 boolean。它设置供电策略，**不会在 Lua 调用当场断电**，查询值也不是实时电源测量结果。休眠前 GPIO/NET 灯处理完成后再断电，避免后面的保持代码重新上电。

| `io_hold` | `agpio_sleep_power` | 休眠准备行为 |
| --- | --- | --- |
| true | true | 保留原有自动输出保持/锁存和供电 |
| false | true | 保留 AGPIO 供电，停用自动保持/锁存 |
| true 或 false | false | 关闭自动锁存并关闭 AGPIO LDO，供电关闭优先 |

断电影响整组 AGPIO，原有高电平保持会消失，AGPIO 负载、APWM、复用唤醒脚需要按硬件连接验证。此接口不关闭整个 AON 域，不修改 RTC/深睡定时器或唤醒脚的检测配置。

Sleep1 唤醒和任何档位入睡失败时，在应用线程恢复前重新上电并恢复配置；成功进入 Sleep2/Hibernate 则走正常开机初始化。本次开机的两个策略不写 Flash：Sleep1 唤醒继续保留，重启或成功进入 Sleep2/Hibernate 后恢复默认 `true`，脚本应重新设置。

两个策略对全设备生效，不是单个 Lua 对象/虚拟机私有；关闭或重载脚本不会自动还原策略。需要还原时显式调用两个接口，示例会在测试完成和脚本报错后恢复原值。

完整测试工程：[AGPIO 休眠供电对比](../../../../../examples/nt26/apps/lowpower/agpio_power_compare/README.md)。该工程使用 `MODE_LOW_POWER_2`，当前实现实际为 `CFUN=0 + Sleep1`，不是硬件 Sleep2。

---

## 8. 对象方法（vote）

`key`：非空字符串，最长 31 字节。同一 key 重复 `acquire` 视为成功（幂等）。`release` 一个未持有的 key 失败。

有任一 key 处于 acquire：取消入睡倒计时，并把目标拉到 `MODE_NORMAL`。  
票数降到 0：启动 `sleep_delay_ms` 倒计时，到期且期间没有新的 acquire，才把目标设为创建时的 `sleep_mode`。这仍然只是改目标，真正入睡还要整机空闲。

失败风格：多数返回 `false, err`；`status` 在实例无效时抛错。

---

### 8.1 `obj:acquire(key)` {#8-1-acquire}

本 key 投票保活。从 0 票到 1 票时拉到常电。

**调用模式**

```lua
obj:acquire(key)
```

| 参数 | 类型 | 必填 | 说明 |
| --- | --- | --- | --- |
| `key` | string | 是 | 业务名，如 `"mqtt"`、`"task_a"` |

**返回**

- 成功：`true`（含重复 acquire 同一 key）
- 失败：`false, err`（`invalid vote instance` / `invalid key` / `key table full`）

---

### 8.2 `obj:release(key)` {#8-2-release}

本 key 允许睡。最后一张票释放后启动入睡倒计时。

**调用模式**

```lua
obj:release(key)
```

**返回**

- 成功：`true`
- 失败：`false, err`（`invalid vote instance` / `invalid key` / `key not active` / `schedule sleep failed`）

---

### 8.3 `obj:vote(key, active)` {#8-3-vote}

按第二参在 acquire / release 之间选择。第二参的“真假”**不是**纯 Lua boolean：

| 第二参 | 视为保活（acquire） | 视为释放（release） |
| --- | --- | --- |
| boolean | `true` | `false` |
| integer | **非 0**（此处 `0` 为释放） | `0` |
| string | `"1"` / `"on"` / `"active"` | 其它字符串 |
| 其它 / 省略 | — | 释放 |

多传的第三参不参与判定。业务 key 请用 `acquire` / `release`，避免和上述字符串规则搅在一起。

**调用模式**

```lua
obj:vote(key, true)
```

```lua
obj:vote(key, false)
```

```lua
obj:vote(key, 1)
```

```lua
obj:vote(key, 0)
```

```lua
obj:vote("on")
```

```lua
obj:vote("active")
```

```lua
obj:vote("1")
```

**返回**

与 `acquire` / `release` 相同。

---

### 8.4 `obj:clear()` {#8-4-clear}

清空全部 key，票数归零，启动入睡倒计时。

**调用模式**

```lua
obj:clear()
```

无参数。

**返回**

- 成功：`true`
- 失败：`false, err`

---

### 8.5 `obj:status()` {#8-5-status}

查询实例状态。

**调用模式**

```lua
obj:status()
```

无参数。

**返回** table：

| 字段 | 类型 | 含义 |
| --- | --- | --- |
| `active_count` | integer | 当前保活票数 |
| `sleep_mode` | integer | 全释放后要回到的目标档 |
| `sleep_delay_ms` | integer | 倒计时毫秒 |
| `max_keys` | integer | 槽位数 |
| `keys` | string 数组 | 当前仍 acquire 的 key，从下标 1 起 |

实例已回收时抛 `invalid vote instance`。

---

## 9. 网络与唤醒回调

```lua
function cb(state, extra)
```

| 参数 | 何时有意义 |
| --- | --- |
| `state` | 每次都有，见 [5.2](#52-网络回调-state) |
| `extra` | 仅 `MODE_CHANGE`（新 `mode`）和 `WAKE`（`WAKE_*`） |

跑在 Lua **调度循环**里，不是硬件中断、也不是独立 task：

- 立刻返回。不要 `rt.delay`、不要 `uart` 阻塞、不要长 log。
- 打印和业务放到 `rt.task_start` 的任务里，用邮箱接力。

`WAKE` 的队列有限（16 个唤醒源）。极端连续唤醒时旧源会被挤掉；对不齐时退回 `WAKE_POR`。

回调内部抛错会被吞掉并记日志，不影响调度继续。

---

## 10. 投票语义

```
acquire ─(票 0→1)─→ 目标 = MODE_NORMAL（保活）
release ─(票 →0)─→ 等 sleep_delay_ms ──→ 目标 = 创建时的 sleep_mode
```

倒计时期间再次 `acquire`：取消定时器，继续常电。

`sleep_delay_ms == 0`：最后一张票释放后立刻改目标。

多实例互相独立，但它们改的是 **同一份整机目标档**。两套 vote 同时用时，后一次 `set_mode` 会覆盖前一次，容易打架。通常全机一个 vote 实例。

真正入睡仍要 [第 3 节](#3-低功耗机制) 的全体空闲。投票只负责“准不准睡这档”，不负责把其它 task 挂起。

---

## 11. 错误与返回约定

| 接口 | 成功 | 失败 |
| --- | --- | --- |
| `set_mode` | 无返回 | **抛** |
| `get_mode` | integer | — |
| `islink` | `0` 或 `1` | — |
| `wait_link` / `wait_attach` | boolean | 超时 `false`；不在协程里 **抛**（与 `rt.delay` 同类） |
| `reg_netcb` | `true` | **抛** |
| `vote_create` | userdata | `nil, err` |
| `config` | table | `nil, err` |
| `simslot` | integer 槽位 | **抛** |
| `wkpad` 读取 | 配置表 | **抛** |
| `wkpad` 写入 / `sleep_limit` / `dstmr` / `dstmr_stop` | 无返回 | **抛** |
| `wake_src` / `last_slp` / `sleep_ms` / `sleep_est` | integer | — |
| `dstmr_left` | integer | 非法 `id` **抛** |
| `chg_pin` / `pwrkey` / `time_ok` | boolean | — |
| `dstmr_on` | boolean | 非法 `id` **抛** |
| `flag` | boolean | 写入非法时 **抛** |
| `io_hold` / `agpio_sleep_power` | boolean 策略值 | 非法布尔参数 **抛** |
| `acquire` / `release` / `vote` / `clear` | `true` | `false, err` |
| `status` | table | **抛** |

缺参、类型错走 Lua 标准 `bad argument #n`。`wait_link` 不在任务协程里时，抛错摘要与 `rt` 等待相同（如 `wait must run in coroutine/task`）。

**返回的 `err`**

| `err` | 可能原因 |
| --- | --- |
| `invalid sleep mode` | `vote_create` 的 `sleep_mode` 不是合法休眠档 |
| `invalid max_keys` | `max_keys` 不在 1～32 |
| `invalid sleep_delay_ms` | `sleep_delay_ms < 0` |
| `vote instance limit reached` | 已有 8 个 vote 实例 |
| `out of memory` | 分配 key 表失败 |
| `invalid vote instance` | 对象已回收 / 不是本模块 vote |
| `invalid key` | key 为空或超过 31 字节 |
| `key table full` | 该实例活跃 key 已满（`max_keys`） |
| `key not active` | `release` 的 key 当前没在投 |
| `schedule sleep failed` | 最后一把 key 放开后，安排休眠失败 |
| `read failed` | `config` 读本地配置失败 |
| `invalid param` | `config` 表字段取值非法（如 `remember` 不是 0/1） |
| `write failed` | `config` 写回失败 |

**抛错摘要**

| 摘要 | 可能原因 |
| --- | --- |
| `invalid lp mode: N` | `set_mode` 传入了无效的模式编号 `N` |
| `reg_netcb not allowed in quick callback` | 在快捷回调里登记网络回调 |
| `main vm not found` | 当前没有主脚本虚拟机 |
| `register rt topic failed` | 内部网络事件 topic 登记失败 |
| `invalid vote instance` | `status` 时对象已失效 |
| `get sim slot failed` | 读当前卡槽失败 |
| `invalid current sim slot` | `simslot(0)` 翻转时当前槽不是 1/2 |
| `invalid sim_id (0\|1\|2)` | `simslot` 参数不在 0/1/2 |
| `invalid sim_id` | 槽号无法映射到硬件 |
| `invalid bool, expect true/false or 0/1` | 布尔参数不是 `true`/`false`，也不是整数 `0`/`1` |
| `invalid wakeup pad, expect 0~5` | `wkpad` 的编号不在 0～5 |
| `wakeup pad 0~2 cannot disable` | 对 WAKEUP0/1/2 传入 `enable=false`。这三根不能改回普通脚 |
| `pull up and pull down together` | 上拉和下拉同时为真 |
| `wkpad callback requires an enabled wakeup edge` | 登记回调时，唤醒功能关闭或没有启用边沿 |
| `wkpad callback requires a Lua runtime` | 在没有 Lua 调度器的上下文登记或取消回调 |
| `invalid sleep limit ms` | `sleep_limit` 的毫秒小于 0 或超过 32 位无符号上限 |
| `invalid dstmr id, expect 0~6` | 深睡定时器编号不是 0～6 |
| `invalid dstmr ms` | `dstmr` 的毫秒不是正数，或超过 32 位无符号上限 |

---

## 12. 资源上限与生命周期

| 资源 | 上限 | 说明 |
| --- | --- | --- |
| vote 实例 | 8 | 超出 `vote instance limit reached` |
| 每实例 key 槽 | 1..32 | 默认 8 |
| key 长度 | 31 字节 | 空串非法 |
| 唤醒源排队 | 16 | 过密时丢最旧的 |
| 网络回调 | 每 VM 一条 | 重复 `reg_netcb` 覆盖 |
| 唤醒脚 | `0`～`5` | `0`～`2` 不能关闭唤醒 |
| 深睡定时器 | `0`～`6` | `0`/`1` 约 2.5 小时且不写 Flash；`2`～`6` 约 740 小时，写入 Flash |
| 跨睡眠标志 | 1 比特 | `lp.flag` |

vote 对象 `__gc` 拆除实例（停倒计时、释放槽）。虚拟机退出后回调登记失效。没有“关闭 lp 模块”的接口。

`wait_link` / `delay` / `mbox_recv` 会让出当前任务，这是休眠能发生的前提，不是泄漏。

---

## 13. 选型对照

| 需求 | 用法 |
| --- | --- |
| 在网、可接受一秒一跳的寻呼电流 | `set_mode(MODE_LOW_POWER)` + 全体 `delay`/`recv` |
| 长期离网、要压电流 | `set_mode(MODE_LOW_POWER_2)`；socket / MQTT 会自动挂起，不必先 close |
| 常电调试 | `MODE_NORMAL` |
| 多任务有人干活、有人歇 | 一个 `vote_create` + `acquire`/`release` |
| 等能上网再发 MQTT | `wait_link(timeout)` 且当时必须是在网档 |
| 看从哪醒的 | `reg_netcb` 判断 `WAKE` |
| 改默认卡槽策略 | `config` |
| 立刻切另一张卡 | `simslot(1\|2)` |
| 配唤醒脚 | `wkpad(...)`，AT 为 `AT+WKPAD` |
| 看这次为什么醒、上次睡了哪档、睡了多久 | `wake_src` / `last_slp` / `sleep_ms` |
| 睡眠中也要到点醒 | `dstmr(id, ms)`，AT 为 `AT+DSTMR` |
| 跨睡眠留一个布尔 | `flag(true)` |

`set_mode` 和 `vote` 不要各管各的互相覆盖。常用：vote 的 `sleep_mode` 与产品休眠档一致；干活 `acquire`，干完 `release`。

---

## 14. 完整示例

### 14.1 设定目标后让出（Sleep1 在网）

```lua
local rt = require("rt")
local log = require("log")
local lp = require("lp")

lp.reg_netcb(function(state, extra)
    if state == lp.WAKE then
        log.info("WAKE src=%s", tostring(extra))
    elseif state == lp.MODE_CHANGE then
        log.info("MODE_CHANGE %s", tostring(extra))
    end
end)

lp.set_mode(lp.MODE_LOW_POWER)
while true do
    rt.delay(120000)   -- 让出：空闲才 Sleep1；一秒一跳扫站正常
end
```

### 14.2 投票保活

与 [examples/nt26/module/lp/lowpower_vote](../../../../../examples/nt26/module/lp/lowpower_vote) 一致：干活 `acquire`，结束 `release`，入口 `delay(-1)`。

```lua
local rt = require("rt")
local log = require("log")
local lp = require("lp")

lp.set_mode(lp.MODE_LOW_POWER_2)
local vote, err = lp.vote_create({
    sleep_mode = lp.MODE_LOW_POWER_2,
    max_keys = 8,
    sleep_delay_ms = 3000,
})
if not vote then
    log.error("%s", err)
    return
end

rt.task_start(function()
    while true do
        vote:acquire("task_a")
        rt.delay(8000)          -- 模拟业务；此时目标是常电
        vote:release("task_a")
        rt.delay(22000)         -- 让出：全票释放并过了 3s 后才允许低功耗 2
    end
end)

rt.delay(-1)
```

### 14.3 等驻网

```lua
local linked = lp.wait_link(60000)
if not linked then
    log.warn("网络超时")
    return
end
```

---

## 附录 A. 方法速查

| 调用 | 参数模式 | 返回 |
| --- | --- | --- |
| `lp.set_mode(mode)` | 1 个必填 | 无 / 抛错 |
| `lp.get_mode()` | 无 | integer |
| `lp.islink()` | 无 | `0\|1` |
| `lp.wait_link()` | 无限等 | boolean |
| `lp.wait_link(ms)` | 超时毫秒 | boolean |
| `lp.wait_attach(...)` | 与 `wait_link` 相同 | boolean |
| `lp.reg_netcb(cb)` | 1 个函数 | `true` / 抛错 |
| `lp.reg_cellcb(cb)` | 函数或 `nil` | `true` / 抛错 |
| `lp.vote_create()` | 全默认 | userdata 或 `nil, err` |
| `lp.vote_create({...})` | 表，字段均可选 | 同上 |
| `lp.vote_create(mode[, keys[, delay]])` | 位置参 | 同上 |
| `lp.config()` | 只读 | table 或 `nil, err` |
| `lp.config(tbl)` | 局部写 | 同上 |
| `lp.simslot()` | 查询 | `1\|2` |
| `lp.simslot(0\|1\|2)` | 翻转或指定 | `1\|2` / 抛错 |
| `lp.wkpad(pad)` | 只读 | 配置表 / 抛错 |
| `lp.wkpad(pad, enable, pos, neg, pull_up, pull_down [, cb])` | 写入，可登记引脚中断回调 | 无 / 抛错 |
| `lp.wake_src()` | 无 | `WAKE_*` |
| `lp.last_slp()` | 无 | `SLP_*` |
| `lp.chg_pin()` | 无 | boolean |
| `lp.pwrkey()` | 无 | boolean |
| `lp.sleep_limit(enable [, ms])` | 见 7.14 | 无 / 抛错 |
| `lp.sleep_ms()` | 无 | 毫秒 |
| `lp.sleep_est()` | 无 | 毫秒 |
| `lp.dstmr(id, ms)` | `id` 0～6 | 无 / 抛错 |
| `lp.dstmr_stop(id)` | `id` 0～6 | 无 / 抛错 |
| `lp.dstmr_on(id)` | `id` 0～6 | boolean / 抛错 |
| `lp.dstmr_left(id)` | `id` 0～6 | 毫秒 / 抛错 |
| `lp.flag()` | 只读 | boolean |
| `lp.flag(v)` | `true`/`false` 或 `0`/`1` | boolean / 抛错 |
| `lp.time_ok()` | 无 | boolean |
| `lp.io_hold([enable])` | boolean 或整数 `0`/`1`；省略/nil 查询 | boolean 策略值 |
| `lp.agpio_sleep_power([enable])` | boolean 或整数 `0`/`1`；省略/nil 查询 | boolean 策略值 |
| `obj:acquire(key)` | 1 个字符串 | `true` 或 `false, err` |
| `obj:release(key)` | 1 个字符串 | 同上 |
| `obj:vote(key, active)` | 见 8.3 | 同上 |
| `obj:clear()` | 无 | 同上 |
| `obj:status()` | 无 | table / 抛错 |

## 附录 B. 枚举值一览

| 符号 | 值 |
| --- | --- |
| `lp.MODE_NORMAL` | 0 |
| `lp.MODE_LOW_POWER` | 1 |
| `lp.MODE_LOW_POWER_2` | 2 |
| `lp.MODE_PSM_PLUS` | 3 |
| `lp.MODE_FLIGHT` | 4 |
| `lp.MODE_FLIGHT_IDLE` | 5 |
| `lp.NET_DETACHED` | 0 |
| `lp.NET_ATTACHED` | 1 |
| `lp.SIM_REMOVED` | 2 |
| `lp.SIM_READY` | 3 |
| `lp.MODE_CHANGE` | 4 |
| `lp.WAKE` | 5 |
| `lp.WAKE_POR` | 0 |
| `lp.WAKE_RTC` | 1 |
| `lp.WAKE_PAD` | 2 |
| `lp.WAKE_UART` | 3 |
| `lp.WAKE_USB` | 4 |
| `lp.WAKE_PWRKEY` | 5 |
| `lp.WAKE_CHARG` | 6 |
| `lp.SLP_ACTIVE` | 0 |
| `lp.SLP_IDLE` | 1 |
| `lp.SLP_SLEEP1` | 2 |
| `lp.SLP_SLEEP2` | 3 |
| `lp.SLP_HIB` | 4 |

---

## 修订记录

| 版本 | 日期 | 说明 |
| --- | --- | --- |
| 1.0.0 | 2026-09-04 | 首版 |
| 1.0.1 | 2026-09-04 | 修正跨目录文档链接，demo 路径改为 examples/ |
| 1.1.0 | 2026-09-05 | 补全错误与返回约定：全部 `err` 文本、抛错摘要与可能原因 |
| 1.2.0 | 2026-10-07 | 新增唤醒脚 `wkpad`、唤醒源与睡眠档查询、充电脚/电源键电平、`doze`、睡眠上限与提前醒、`sleep_ms`/`sleep_est`、深睡定时器、跨睡眠 `flag`、`time_ok` |
| 1.2.1 | 2026-10-07 | `sleep_trim`、`doze`、`can_slp` 暂不开放 |
| 1.2.2 | 2026-10-27 | `wkpad`、`dstmr` 补 AT 对照：`AT+WKPAD`、`AT+DSTMR` |
| 1.3.0 | 2026-11-10 | 增加 `io_hold`、`agpio_sleep_power`，支持休眠保持/锁存及 AGPIO LDO 供电对比测试 |
