--[=[
  DS18B20 读温度
  ============================================================================
  数据脚接 PIN23（MAIN_CTS，ONEW）。VCC 接 3.3V，GND 共地。
  数据线到 VCC 之间外接 4.7kΩ 上拉。总线上只有这一颗传感器，用 Skip ROM。

  接口：
    onewire.open(onewire.BY_PINNO, pin) -> bus | nil, err
    bus:reset()     true 有器件，false 无器件，nil, err 这一拍没做完
    bus:write(data) 一个字节（0～255）或一串字节
    bus:read(n)     读回 n 个字节

  12 位转换要等 750 ms。等待用 rt.delay，不要放进回调。
]=]

local rt = require("rt")
local log = require("log")
local onewire = require("onewire")

local PIN = 23

local function crc8(data)
    local crc = 0
    for i = 1, #data do
        local b = string.byte(data, i)
        for _ = 1, 8 do
            local mix = (crc ~ b) & 1
            crc = crc >> 1
            if mix == 1 then
                crc = crc ~ 0x8C
            end
            b = b >> 1
        end
    end
    return crc
end

local function read_temp(bus)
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
    if crc8(scratch:sub(1, 8)) ~= string.byte(scratch, 9) then
        return nil, "crc"
    end

    local raw = string.byte(scratch, 1) + string.byte(scratch, 2) * 256
    if raw >= 32768 then
        raw = raw - 65536
    end
    return raw / 16
end

local bus, err = onewire.open(onewire.BY_PINNO, PIN)
if not bus then
    log.error("onewire open failed: %s", tostring(err))
else
    log.info("ds18b20 pin=%d", PIN)
end

while true do
    if bus then
        local temp, rerr = read_temp(bus)
        if temp then
            log.info("temp=%.2f", temp)
        else
            log.error("ds18b20: %s", tostring(rerr))
        end
        rt.delay(2000)
    else
        rt.delay(10000)
    end
end
