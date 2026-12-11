# script

**文档版本** `1.3.0`

查询当前运行的脚本副本（boot bundle）、清单和云端更新。底层按 A/B 两槽设计，**当前产品配置未启用双槽切换**（本版本可用空间偏紧；日后 8+8 / CAT4 才可能打开），见 [doLua 核心 · 运行](../../../../dolua-core/runtime.md#2-脚本副本a--b-两槽)。

```lua
local script = require("script")
```

平台预加载模块，无需额外 `.lua` 文件。

日常用 `script.info()` 读本工程的 `version` / `build` / `bundle_id`。`script.switch`、`script.rollback` 是 **预留接口，暂未部署，请不要使用**。当前版本也不要把试运行 / 切槽当成已开通的产品路径。

---

## 目录

- [1. 模块定位](#1-模块定位)
- [2. 框架结构](#2-框架结构)
- [3. 阻塞语义](#3-阻塞语义)
- [4. 常量与枚举](#4-常量与枚举)
- [5. 类型约定](#5-类型约定)
- [6. 模块函数](#6-模块函数)
  - [6.1 `script.info`](#6-1-info)
  - [6.2 `script.confirm`](#6-2-confirm)
  - [6.3 `script.switch`（预留，勿用）](#6-3-switch)
  - [6.4 `script.rollback`（预留，勿用）](#6-4-rollback)
  - [6.5 `script.boot_pull_done`](#6-5-boot-pull-done)
  - [6.6 `script.on_config_done`](#6-6-on-config-done)
  - [6.7 `script.server_version`](#6-7-server-version)
  - [6.8 `script.request_update`](#6-8-request-update)
- [7. `info` 返回表](#7-info-返回表)
- [8. trial 与确认](#8-trial-与确认)
- [9. 错误与返回约定](#9-错误与返回约定)
- [10. 资源上限与生命周期](#10-资源上限与生命周期)
- [11. 选型对照](#11-选型对照)
- [12. 完整示例](#12-完整示例)
- [修订记录](#修订记录)

---

## 1. 模块定位

脚本底层按 **A、B 两槽** 存放。开机选中并真正跑起来的那一份叫 **boot bundle**。

**当前 NT26（含 NT26 PRO）未启用双槽切换。** 内部配额不够同时留两份完整包。把设备当成一份正在跑的脚本即可；不要按「空闲槽试运行 → 确认 / 回滚」写业务。日后 **8+8** 或 **CAT4** 版本才可能打开，见 [核心 · 运行第 2 节](../../../../dolua-core/runtime.md#2-脚本副本a--b-两槽)。

| 需求 | 调用 | 当前版本 |
| --- | --- | --- |
| 当前这份脚本的版本 | `script.info()` | 可用 |
| 看某一槽清单 | `script.info("A")` / `script.info("B")` | 可查询；不要据此做切槽 |
| trial 跑通，升成正式副本 | `script.confirm()` | 切槽未启用时不要当升级路径 |
| 开机脚本拉取结束后再休眠 | `script.boot_pull_done()` | 可用 |
| 接收配置拉取结束事件 | `script.on_config_done(fn)` | 支持注册时补发 |
| 查询云端脚本的文件名和版本 | `script.server_version([imei])` | 使用单字节 Range 请求 |
| 主动拉取配置和脚本 | `script.request_update()` | 可用 |

`confirm` 只改副本状态，**不会立刻重启**。trial 由下载/AT 选槽进入；脚本侧只负责跑起来之后 `confirm`。当前配置下不要走这条路径。

`switch` / `rollback` 见 [6.3](#6-3-switch)、[6.4](#6-4-rollback)：预留，未部署，不要调用。

---

## 2. 框架结构

```
┌─────────────────────────────────────────────────────────┐
│  Lua 脚本                                                │
│  info / confirm                                          │
└────────────────────────────┬────────────────────────────┘
                             │
┌────────────────────────────▼────────────────────────────┐
│  script 模块                                             │
│  · 读 boot 或指定槽的清单                                │
│  · trial 时 confirm 写成正式副本                         │
└────────────────────────────┬────────────────────────────┘
                             │
                             ▼
┌─────────────────────────────────────────────────────────┐
│  脚本副本状态                                            │
│  槽 A · 槽 B · 当前 boot · confirmed · 模式 normal/trial │
└─────────────────────────────────────────────────────────┘
```

| 路径 | 当场做什么 | 是否让出协程 |
| --- | --- | --- |
| `info` | 读清单，返回表 | 否 |
| `confirm` | trial → normal，写入已确认槽 | 否 |
| `switch` / `rollback` | **预留，未部署，不要调用** | — |

---

## 3. 阻塞语义

`server_version` 让出调用协程，网络请求由配置加载线程处理。`request_update` 入队后立即返回。`on_config_done` 的回调在 Lua VM 线程执行，回调本身不能让出，可用 `rt.task_start` 启动需要等待的业务。

不要调用 `switch` / `rollback`。

---

## 4. 常量与枚举

模块表 **没有** 整数枚举。槽名用字符串 `"A"` / `"B"`（小写 `"a"` / `"b"` 可接受）。

`mode` 只出现在 `info` 返回表里，取值 `"normal"` 或 `"trial"`，不是模块常量。

---

## 5. 类型约定

| 名称 | 实际类型 | 说明 |
| --- | --- | --- |
| `slot` | string | `"A"` 或 `"B"` |
| `info` | table | 见 [第 7 节](#7-info-返回表) |

没有布尔开关参数。`confirm` 成功返回 `true`。

---

## 6. 模块函数

---

### 6.1 `script.info([slot])` {#6-1-info}

读副本信息。

**调用模式**

```lua
script.info()
script.info(slot)
```

| 参数 | 必填 | 说明 |
| --- | --- | --- |
| `slot` | 否 | 省略：当前 boot bundle。传入：该槽的 manifest |

成功：一张表，字段见 [第 7 节](#7-info-返回表)。

失败 **抛**：

| 文案 | 原因 |
| --- | --- |
| `script.info: bundle not ready` | 无参，且当前 boot 尚未就绪 |
| `script.info: slot invalid or manifest unavailable` | 槽名非法，或该槽没有可读清单 |

`slot` 必须是 string，否则类型检查抛错。

指定槽时：`slot` / `version` / `build` / `bundle_id` 来自 **该槽清单**；`mode` 仍是 **整机当前模式**；`first_run` 仍是 **本次启动** 脚本第一次真正跑起来的本地时间，不是那一槽的历史记录。

```lua
local cur = script.info()
log.info("version=%s build=%s", cur.version, cur.build)

local ok_a, a = pcall(script.info, "A")
local ok_b, b = pcall(script.info, "B")
```

---

### 6.2 `script.confirm()` {#6-2-confirm}

确认当前 trial 副本运行成功：模式回到 `"normal"`，该槽记为已确认。

**调用模式**

```lua
script.confirm()
```

无参数。成功：`true`。

不在 trial、trial 槽与当前 boot 不一致、或 trial 的 `bundle_id` 对不上：**抛** `script.confirm: not in trial or mismatch`。

只在 `info().mode == "trial"` 时调用。normal 下调用会抛错，请用 `pcall`。

```lua
local cur = script.info()
if cur.mode == "trial" then
    script.confirm()
end
```

---

### 6.3 `script.switch(slot)` {#6-3-switch}

**预留接口，暂未部署，请不要使用。**

名字挂在模块表上，产品路径尚未开放 A/B 切槽。调用后行为未作为对外契约保证。

---

### 6.4 `script.rollback([reason])` {#6-4-rollback}

**预留接口，暂未部署，请不要使用。**

与 `switch` 相同：未部署，不要调用。trial 失败由固件自己处理，脚本不必、也不应手动 rollback。

---

### 6.5 `script.boot_pull_done()` {#6-5-boot-pull-done}

返回本次开机的首次驻网脚本拉取是否已结束。等待驻网、排队、拉取中或固件正在等待更新复位时返回 `false`。没有新包、跳过或重试用尽后返回 `true`。关闭开机拉取时，初始化完成后直接返回 `true`。

这个值表示阶段已结束。拉取并应用更新成功时设备自动复位，此时旧脚本应继续等复位。复位后的新一轮开机重新判断。定时任务和手动请求各自运行，不重置这个值。

```lua
local script = require("script")
local rt = require("rt")

while not script.boot_pull_done() do
    rt.delay(200)
end
-- 在这里继续休眠流程
```

### 6.6 `script.on_config_done(fn)` {#6-6-on-config-done}

注册无参回调 `fn()`，返回 `true`。开机、定时或手动更新的配置阶段结束时调用。若拉取跳过或失败，只要该轮进入了配置阶段，也会回调。注册前若已结束一轮或多轮，注册调用返回前补发最近一次。新注册覆盖本 VM 的旧回调，传 `nil` 取消。

配置阶段结束后才进入脚本包阶段。业务若需要等开机脚本拉取结束，可以继续检查 `script.boot_pull_done()`。

### 6.7 `script.server_version([imei])` {#6-7-server-version}

在主脚本或可等待的 `rt` 任务中调用。成功返回 `info` 表，失败返回 `nil, err`。

省略 `imei` 或传入 `nil` 时查询本机。传入 15 位纯数字字符串时，查询 5giot 为该设备提供的脚本。参数格式错误时返回 `nil, "invalid imei"`。

| 字段 | 类型 | 来源 |
| --- | --- | --- |
| `info.filename` | string | `Content-Disposition` 中的文件名 |
| `info.version` | string | `luaVersion` 响应头 |

查询以 `luaVersion=0.0.0` 和 `Range: bytes=0-0` 请求 5giot，只接收一个字节的包体。平台未返回有效的单字节范围或缺少上述字段时，查询返回错误。

```lua
local info, err = script.server_version() -- 查询本机
-- 查询其他设备时调用 script.server_version(imei)，imei 为 15 位数字字符串。
if info then
    log.info("云端脚本 %s，版本 %s", info.filename, info.version)
end
```

### 6.8 `script.request_update()` {#6-8-request-update}

异步发起一轮云端配置和脚本更新，无视开机拉取开关和次数。仍按平台回复判断是否有更新，更新成功会复位。返回 `true` 表示已入队，`false, err` 表示当前无法入队。配置阶段结束会调用 `on_config_done` 注册的回调。

---

## 7. `info` 返回表

| 字段 | 类型 | 说明 |
| --- | --- | --- |
| `slot` | string | `"A"` 或 `"B"` |
| `version` | string | 版本串（清单里的 version，最长约 31 字符） |
| `build` | integer | 构建号 |
| `bundle_id` | string | 副本 ID（最长约 47 字符） |
| `mode` | string | `"normal"` 或 `"trial"` |
| `first_run` | string | 本次启动后脚本首次运行的本地时间 `"YYYY-MM-DD HH:MM:SS"`；未记录或时钟不可用时为 **空串** |

空槽或出厂占位清单常见 `bundle_id` 为 `factory-empty`、`version` 为 `0.0.0`、`build` 为 `0`。

`first_run` 用墙上时钟反推「脚本真正开始跑」的时刻；没授时或尚未标记时不要当有效时间用，只判断空串。

---

## 8. trial 与确认

这是 **底层设计** 的试运行路径，不是当前版本的产品路径：

```
写新包到空闲槽 →（外部）下次以 trial 启动该槽
        → 新脚本跑起来
        → 自检通过：script.confirm()  → 正式副本
        → 自检失败 / 超时 / 崩掉     → 固件回已确认槽（下次启动）
```

当前配置 **未启用双槽切换**，不要按上图做升级或回滚。打开之后的语义：

- **normal**：已确认路径，开机直接跑当前副本。
- **trial**：新副本试跑。必须 `confirm`，否则下次仍可能被策略打回旧槽。
- 不要用 Lua `switch` / `rollback` 自己切槽。

---

## 9. 错误与返回约定

读取本地副本或操作槽失败时会抛错。查询指定槽、尝试 `confirm` 可用 `pcall`。

| 接口 | 成功 | 失败 |
| --- | --- | --- |
| `info` | table | **抛** |
| `confirm` | `true` | **抛** |
| `switch` / `rollback` | 预留，不要调用；失败也 **抛** | |
| `boot_pull_done` | boolean | — |
| `on_config_done` | `true` | 回调入参非法或无 `rt` 上下文时抛错 |
| `server_version` | `info` 表 | `nil, err` |
| `request_update` | `true` | `false, err` |

**抛错摘要**

| 摘要 | 可能原因 |
| --- | --- |
| `script.info: slot invalid or manifest unavailable` | `info("A"/"B")` 槽名非法，或该槽没有可读清单 |
| `script.info: bundle not ready` | 无参 `info()` 时当前 boot 副本还没就绪 |
| `script.confirm: not in trial or mismatch` | 当前不是 trial，或确认条件不匹配 |
| `script.switch: slot invalid or incomplete` | 目标槽非法或副本不完整（预留接口，不要当业务用） |
| `script.rollback failed` | 回退失败（预留接口） |

`slot` 不是字符串：Lua 标准类型错。`rollback` 可带可选原因串，缺省为 `"script rollback"`（这是传给回退路径的说明，不是返回给脚本的 `err`）。

---

## 10. 资源上限与生命周期

| 项 | 上限 |
| --- | --- |
| 主脚本 VM | **1** |
| 副本槽 | **2**（A / B）。底层设计；**当前未启用切换**，见第 1 节 |
| 清单 JSON | 约 **8 KB** |
| `version` | 约 **31** 字符 |
| `bundle_id` | 约 **47** 字符 |
| `first_run` | `"YYYY-MM-DD HH:MM:SS"`（19 字符）或空串 |

每个主脚本 VM 可注册一个配置拉取结束回调。`confirm` 写入的是掉电仍在的副本状态。

---

## 11. 选型对照

| 需求 | 做法 |
| --- | --- |
| 日志里打工程版本 | `script.info()` |
| 看另一槽有没有包 | 可 `pcall(script.info, "B")`；当前未切槽，不要当升级依据 |
| 新包 trial 跑通 | **当前不要用。** 切槽未启用 |
| 脚本自己延时、多任务 | [`rt`](rt.md)，与本模块无关 |
| 用 Lua 切槽 / 回退 | **不要**。`switch` / `rollback` 未部署；双槽切换当前也未启用 |

本地副本示例见 [script_api](../../../../../examples/nt26/os/script/script_api)，云端拉取实机测试见 [script_pull](../../../../../examples/nt26/os/script/script_pull)。

---

## 12. 完整示例

```lua
local rt = require("rt")
local log = require("log")
local script = require("script")

local function dump(tag, info)
    log.info("%s slot=%s version=%s build=%s id=%s mode=%s first_run=%s",
             tag, info.slot, info.version, info.build,
             info.bundle_id, info.mode, info.first_run)
end

local ok, cur = pcall(script.info)
if ok then
    dump("boot", cur)
    if cur.mode == "trial" then
        local cok, err = pcall(script.confirm)
        log.info("confirm %s", cok and "ok" or tostring(err))
    end
end

for _, slot in ipairs({ "A", "B" }) do
    local sok, inf = pcall(script.info, slot)
    if sok then
        dump(slot, inf)
    else
        log.warn("info(%s) %s", slot, tostring(inf))
    end
end

while true do
    rt.delay(10000)
end
```

---

## 修订记录

| 版本 | 日期 | 说明 |
| --- | --- | --- |
| 1.0.0 | 2026-09-04 | 首版 |
| 1.0.1 | 2026-09-04 | 修正跨目录文档链接，demo 路径改为 examples/ |
| 1.1.0 | 2026-09-05 | 补全错误与返回约定：全部抛错摘要与可能原因 |
| 1.2.0 | 2026-09-12 | 标明双槽切换为底层设计、当前配置未启用；8+8 / CAT4 才可能打开 |
| 1.3.0 | 2026-12-09 | 增加开机拉取状态、配置结束回调、云端版本查询和手动更新 |
