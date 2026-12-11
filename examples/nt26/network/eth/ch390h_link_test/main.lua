local eth = require("eth")
local gpio = require("gpio")
local rt = require("rt")

local SPI_REQUEST_HZ = 24000000
local TEST_PORT = 3901
local FRAME_SIZE = 1024
local HEADER_SIZE = 36
local BURST = 8
local TAG = "[CH390H 长测]"
local HEADER = ">c4I4I4I4I4I4I4I4"
local MAGIC = "C391"

local last_link_up
local patterns = {}
for variation = 0, 15 do
    local chars = {}
    for i = 0, FRAME_SIZE - HEADER_SIZE - 1 do
        chars[i + 1] = string.char((i * 29 + (i // 256) * 11 + variation * 17) & 255)
    end
    patterns[variation] = table.concat(chars)
end

local function hash(input, first)
    local value = 2166136261
    for i = first, first + HEADER_SIZE - 5 do
        value = ((value ~ input:byte(i)) * 16777619) & 0xffffffff
    end
    return value
end

local function link_flags(state)
    return state.speed_mbps
        | (state.full_duplex and (1 << 16) or 0)
        | (state.rx_irq_active and (1 << 17) or 0)
end

local function read_link_status()
    local state, err = eth.status()
    if state and state.link_up ~= last_link_up then
        last_link_up = state.link_up
        print(string.format("%s PHY link=%s speed=%d rx=%s irq=%d", TAG,
            state.link_up and "up" or "down", state.speed_mbps,
            state.rx_irq_active and "irq" or "poll", state.rx_irq_count or 0))
    end
    return state, err
end

local function serve(peer, state)
    local seen, errors, sequence_errors, sent = 0, 0, 0, 0
    local input, tx, cursor = "", nil, 1
    local active, rounds, idle_rounds = false, 0, 0

    while true do
        local progressed = false
        local bytes, why = peer:recv(FRAME_SIZE * BURST)
        if bytes then
            idle_rounds = 0
            progressed = true
            input = input .. bytes
            local first = 1
            while #input - first + 1 >= FRAME_SIZE do
                local magic, sequence = string.unpack(HEADER, input, first)
                local checksum = string.unpack(">I4", input, first + HEADER_SIZE - 4)
                seen = seen + 1
                if magic ~= MAGIC or checksum ~= hash(input, first) then
                    errors = errors + 1
                else
                    active = true
                    local wrong_sequence = sequence ~= seen
                    if wrong_sequence then
                        sequence_errors = sequence_errors + 1
                    end
                    local payload = input:sub(first + HEADER_SIZE, first + FRAME_SIZE - 1)
                    if wrong_sequence or payload ~= patterns[sequence & 15] then
                        errors = errors + 1
                    end
                end
                first = first + FRAME_SIZE
            end
            input = input:sub(first)
        elseif why ~= "would block" then
            return why
        else
            idle_rounds = idle_rounds + 1
            if idle_rounds >= 5000 then
                return "接收超时"
            end
        end

        if active then
            for _ = 1, BURST do
                if not tx then
                    if sent == 0x7fffffff then
                        return "会话序号已满"
                    end
                    local sequence = sent + 1
                    local header = string.pack(HEADER, MAGIC, sequence, seen, errors, sequence_errors,
                        SPI_REQUEST_HZ, link_flags(state), state.rx_irq_count or 0)
                    tx = header .. string.pack(">I4", hash(header, 1)) .. patterns[sequence & 15]
                    cursor = 1
                end
                local written, err = peer:send(tx, cursor)
                if not written then
                    if err ~= "would block" then
                        return err
                    end
                    break
                end
                progressed = true
                cursor = cursor + written
                if cursor > #tx then
                    tx = nil
                    sent = sent + 1
                end
            end
        end

        rounds = rounds + 1
        if rounds == 64 then
            rounds = 0
            state = read_link_status()
            if not state or not state.link_up then
                return "网线链路断开"
            end
        end
        rt.delay(progressed and 1 or 10)
    end
end

gpio.volt(gpio.NORMAL, 3.3)
assert(math.abs(gpio.volt(gpio.NORMAL) - 3.3) < 0.02, "NORMAL IO 未达到 3.3 V")
assert(eth.config({
    chip = "ch390h",
    spi = { id = 0, bus_hz = SPI_REQUEST_HZ },
    pins = { cs = 8, irq = 3 },
    ipv4 = { method = "static", address = "192.168.4.1", netmask = "255.255.255.0" },
    dhcp_server = { enabled = true, first = "192.168.4.100", last = "192.168.4.115" },
}))
assert(eth.start())
print(string.format("%s 网口已启动 SPI0 请求 %d Hz", TAG, SPI_REQUEST_HZ))

local listener
while true do
    local state = assert(read_link_status())
    if not state.link_up then
        if listener then
            listener:close()
            listener = nil
        end
    else
        if not listener then
            local err
            listener, err = eth.listen(TEST_PORT)
            if listener then
                print(string.format("%s 等待上位机 %s:%d", TAG, state.address, TEST_PORT))
            else
                print(TAG, "监听失败", err)
                rt.delay(1000)
            end
        end
        if listener then
            local peer, err = listener:accept()
            if peer then
                print(TAG, "上位机已连接")
                local ok, reason = pcall(serve, peer, state)
                peer:close()
                print(TAG, ok and "会话结束" or "会话异常", reason or "")
            elseif err ~= "would block" then
                listener:close()
                listener = nil
                print(TAG, "接受连接失败", err)
            end
        end
    end
    rt.delay(50)
end
