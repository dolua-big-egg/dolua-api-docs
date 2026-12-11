# cloud_script_pull

在 doLua 工具中打开本目录，将工程烧录到使用新版 p027 固件的 NT26-PRO。设备需要可用的蜂窝网络，云端版本查询需要 5giot 为本机绑定脚本包。串口筛选 `[PULL]` 日志。

第一轮可打开 `AT+CLDCFG="first_net_fetch_en",1`，关闭 `AT+CLDCFG="daily_fetch_en",0`，复位后生效。先在 doLua 工程设置中让本机 demo 的软件版本与云端已绑定的版本一致，再烧录 demo，便于观察拉取跳过和重驻网。版本不一致时，开机拉取可能部署云端脚本并复位。

| 测试 | 操作和预期 |
| --- | --- |
| 云端版本 | 默认查询本机。把 `main.lua` 的 `QUERY_IMEI` 改为另一台测试设备的 15 位 IMEI 字符串，可查询该设备。将 `SERVER_INFO` 的 `filename`、`version` 与 5giot 响应头对照。无可用信息时打印 `SERVER_VERSION_ERR`。 |
| 首次驻网和重驻网 | 每次开机首次驻网拉一轮。保持本次开机，断网后恢复，串口出现新的 `NET_ATTACHED`，配置拉取日志和 `CONFIG_DONE delivery=live` 不重复出现。 |
| 回调补发 | 首次注册时，配置完成后显示 `CONFIG_DONE delivery=live`。若已完成则当场显示 `delivery=replay`。开机拉取结束后 demo 再注册一次，应看到一条 `delivery=replay` 和 `REPLAY_OK`。关闭开机拉取时会看到 `REPLAY_SKIP`。 |
| 休眠时机 | 无新包时，出现 `BOOT_DONE can_sleep=true` 后才可启动休眠流程。本 demo 只标记时机。 |
| 手动更新 | 将 `main.lua` 的 `RUN_MANUAL_UPDATE` 改为 `true` 并重新烧录。开机拉取结束后，看到 `MANUAL_QUEUED`，随后应再看到一条 `CONFIG_DONE delivery=live`。 |
| 更新复位 | 发布更新后的测试包。部署成功后观察复位。下一轮 `START` 的 `local_version` 应显示更新后的版本，前提是新包也带有本 demo。 |

掉灯问题在上述流程验证完成后单独复测。
