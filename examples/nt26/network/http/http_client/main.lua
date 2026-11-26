--[=[
  http client demo — 长连接，同一条连接上连续 GET 不同参数
  ============================================================================
  对应 AT
  ============================================================================
    AT+HTTPSESS=1,"open","http://httpbin.org",1,1,60
    AT+HTTPSESS=1,"req","sync",1,"/get?seq=1"
    AT+HTTPSESS=1,"req","sync",1,"/get?seq=2"
    AT+HTTPSESS=1,"req","sync",1,"/get?seq=3"
    AT+HTTPSESS=1,"status"
    AT+HTTPSESS=1,"close"

  本 demo
  ============================================================================
    1) lp.wait_link 最多 60 秒；超时打印「网络超时，没有网络无法测试 http」后空转
    2) http.client 打开 http://httpbin.org，空闲 60 秒。这是 HTTP，不用 tls_mode
    3) 连续 c:get("/get?seq=1") 到 seq=3。每次参数不同，连接复用
    4) 每次打印 status、reused、connection_seq，再 c:status()
    5) c:close() 后空转

  httpbin.org 响应比较慢是正常的。

]=]

local rt = require("rt")
local log = require("log")
local lp = require("lp")
local http = require("http")

local ORIGIN = "http://httpbin.org"
local LINK_WAIT_MS = 60 * 1000
local SEQ_N = 3

local function dump_resp(tag, resp)
    local body = resp.body or ""
    local preview = body
    if #preview > 256 then
        preview = string.sub(preview, 1, 256) .. "..."
    end
    log.info("%s status=%s %s seq=%s reused=%s", tag,
             tostring(resp.status_code), tostring(resp.status_desc),
             tostring(resp.connection_seq), tostring(resp.reused))
    log.info("%s body_len=%s body=\n%s", tag, tostring(resp.body_len), preview)
end

local function dump_status(tag, st)
    log.info("%s connected=%s busy=%s seq=%s done=%s last_err=%s reused=%s",
             tag, tostring(st.connected), tostring(st.busy),
             tostring(st.connection_seq), tostring(st.completed_requests),
             tostring(st.last_error), tostring(st.reused))
end

log.info("wait_link %d ms", LINK_WAIT_MS)
local linked = lp.wait_link(LINK_WAIT_MS)
if not linked then
    log.warn("网络超时，没有网络无法测试 http")
    while true do
        rt.delay(10000)
    end
end
log.info("network ok, open http client")

-- open 会马上连接。origin 只取协议、主机和端口，后面的路径单独传。
local client, err, msg = http.client({
    origin = ORIGIN,
    idle_timeout = 60,
    timeout_s = 30,
    timeout_r = 30,
})
if not client then
    log.error("client open fail err=%s msg=%s", tostring(err), tostring(msg))
    while true do
        rt.delay(10000)
    end
end

local st, serr, smsg = client:status()
if not st then
    log.error("status fail err=%s msg=%s", tostring(serr), tostring(smsg))
else
    dump_status("open", st)
end

for seq = 1, SEQ_N do
    local path = "/get?seq=" .. tostring(seq)
    log.info("---- GET %s ----", path)
    local resp
    resp, err, msg = client:get(path)
    if not resp then
        log.error("seq=%d fail err=%s msg=%s", seq, tostring(err), tostring(msg))
    else
        dump_resp("seq=" .. tostring(seq), resp)
    end
    st, serr, smsg = client:status()
    if st then
        dump_status("after " .. tostring(seq), st)
    end
    rt.delay(1000)
end

client:close()
log.info("client closed")

while true do
    rt.delay(10000)
end

--[=[
  http client demo — 长连接

  http.client 对应 AT+HTTPSESS 的 open。
  c:get("/get?seq=N") 对应 AT+HTTPSESS=1,"req","sync",1,"/get?seq=N"。
  method 1 是 GET。path 必须以 / 开头，不能在这里换主机。

  第一次请求也可能 reused=true：open 已经把连接建好了。
  第 2、3 次 connection_seq 不变、reused=true，就是复用同一条连接。
  发送或收包中途断线不会自动重发这一次；下一次 c:get 才会重新建连。
  c:status() 只查本地状态，不发探活请求。
  c:close() 之后必须再 http.client 才能请求。

]=]
