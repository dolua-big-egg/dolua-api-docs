-- NT26 脚本拉取实机测试。
-- 可先关闭每日定时拉取，便于区分开机和手动触发。
-- 改成 true 后，demo 会在开机拉取结束且驻网时额外发起一轮手动更新。
local RUN_MANUAL_UPDATE = false
local MANUAL_DELAY_MS = 5000
-- 留 nil 查本机。要查其他设备时，填该设备的 15 位 IMEI 字符串。
local QUERY_IMEI = nil

local script = require("script")
local rt = require("rt")
local lp = require("lp")
local log = require("log")

-- 计数包括实时通知和注册时补发，串口用 delivery 字段区分。
local config_events = 0
local registering = false

local function on_config_done()
    config_events = config_events + 1
    log.info("[PULL] CONFIG_DONE count=%d delivery=%s", config_events,
             registering and "replay" or "live")
end

local function register_config_callback()
    -- 配置已拉完时，回调会在注册调用返回前同步执行。
    registering = true
    script.on_config_done(on_config_done)
    registering = false
end

local function query_server()
    -- 查询只取一个字节的包体，两项信息都来自 HTTP 响应头。
    local info, err = script.server_version(QUERY_IMEI)
    if info == nil then
        log.warn("[PULL] SERVER_VERSION_ERR %s", tostring(err))
        return
    end
    -- 确认固件返回的表只包含文件名和版本，且两项都是字符串。
    if type(info) ~= "table" or type(info.filename) ~= "string" or type(info.version) ~= "string" then
        log.warn("[PULL] SERVER_INFO_INVALID")
        return
    end
    for key in pairs(info) do
        if key ~= "filename" and key ~= "version" then
            log.warn("[PULL] SERVER_INFO_EXTRA_FIELD %s", tostring(key))
            return
        end
    end
    log.info("[PULL] SERVER_INFO filename=%s version=%s", info.filename, info.version)
end

local ok, local_info = pcall(script.info)
log.info("[PULL] START local_version=%s boot_pull_done=%s",
         ok and local_info.version or "unknown", tostring(script.boot_pull_done()))

-- 尽早注册配置回调，并记录驻网变化，方便对照重新驻网时是否触发了拉取。
register_config_callback()
lp.reg_netcb(function(state)
    if state == lp.NET_ATTACHED then
        log.info("[PULL] NET_ATTACHED boot_pull_done=%s", tostring(script.boot_pull_done()))
    elseif state == lp.NET_DETACHED then
        log.info("[PULL] NET_DETACHED")
    end
end)

-- 配置回调之后可能还在拉脚本。等 BOOT_DONE 再进入休眠流程。
-- 如果部署了新包，系统会自动复位。demo 在这里仅记录可休眠的时机。
while not script.boot_pull_done() do
    rt.delay(250)
end
log.info("[PULL] BOOT_DONE can_sleep=true")

-- 再注册一次，验证已完成的配置事件在注册返回前补发一次。
local before = config_events
register_config_callback()
local replayed = config_events - before
if replayed == 1 then
    log.info("[PULL] REPLAY_OK")
elseif before == 0 and replayed == 0 then
    -- 关闭开机拉取时，可能没有可补发的配置完成事件。
    log.info("[PULL] REPLAY_SKIP no_config_event")
else
    log.warn("[PULL] REPLAY_FAIL count=%d", replayed)
end

-- 开机拉取关闭时，BOOT_DONE 可能先于驻网。查云端版本前单独等待驻网。
if not lp.wait_attach(120000) then
    log.warn("[PULL] NET_TIMEOUT")
    return
end
query_server()

if RUN_MANUAL_UPDATE then
    rt.delay(MANUAL_DELAY_MS)
    if not lp.wait_attach(120000) then
        log.warn("[PULL] MANUAL_NET_TIMEOUT")
        return
    end
    -- 入队成功后，继续看 CONFIG_DONE 和固件日志判断本轮更新结果。
    local queued, err = script.request_update()
    if queued then
        log.info("[PULL] MANUAL_QUEUED")
    else
        log.warn("[PULL] MANUAL_ERR %s", tostring(err))
    end
end
