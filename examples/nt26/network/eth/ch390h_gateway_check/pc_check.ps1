[CmdletBinding()]
param(
    [ValidateRange(1000, 30000)] [int] $TimeoutMs = 8000
)

$ErrorActionPreference = 'Stop'
$device = [System.Net.IPAddress]::Parse('192.168.4.1')
$wanHost = 'www.baidu.com'
$ascii = [System.Text.Encoding]::ASCII

$interfaces = @(
    foreach ($adapter in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
        if ($adapter.OperationalStatus -ne 'Up') { continue }
        $net = $adapter.GetIPProperties()
        foreach ($address in $net.UnicastAddresses.Address) {
            if ($address.ToString() -match '^192\.168\.4\.(10[0-9]|11[0-5])$') {
                [pscustomobject]@{ Address = $address; Network = $net; Name = $adapter.Name }
            }
        }
    }
)
if ($interfaces.Count -ne 1) {
    throw 'Connect the NT26 directly and wait for a single IPv4 lease in 192.168.4.100-115.'
}
$wired = $interfaces[0]
$ipv4 = $wired.Network.GetIPv4Properties()
$hasGateway = $wired.Network.GatewayAddresses.Address -contains $device
$dnsServers = @($wired.Network.DnsAddresses | Where-Object AddressFamily -eq InterNetwork)

function Test-Feature([string] $Name, [scriptblock] $Check) {
    try {
        $detail = & $Check
        Write-Host ('PASS {0} {1}' -f $Name, $detail)
        return $true
    } catch {
        Write-Host ('FAIL {0} {1}' -f $Name, $_.Exception.GetBaseException().Message)
        return $false
    }
}

function Bind-WiredSocket([System.Net.Sockets.Socket] $Socket) {
    # Windows IP_UNICAST_IF takes the interface index in network byte order.
    $unicastInterface = [System.Net.Sockets.SocketOptionName]31
    $index = [System.Net.IPAddress]::HostToNetworkOrder([int]$ipv4.Index)
    $Socket.SetSocketOption([System.Net.Sockets.SocketOptionLevel]::IP, $unicastInterface, $index)
    $Socket.Bind([System.Net.IPEndPoint]::new($wired.Address, 0))
}

function Open-WiredTcp([System.Net.IPAddress] $Target, [int] $Port) {
    $client = [System.Net.Sockets.TcpClient]::new([System.Net.Sockets.AddressFamily]::InterNetwork)
    try {
        Bind-WiredSocket $client.Client
        if (-not $client.ConnectAsync($Target, $Port).Wait($TimeoutMs)) {
            throw "Connect timeout to ${Target}:$Port."
        }
        $client.ReceiveTimeout = $TimeoutMs
        $client.SendTimeout = $TimeoutMs
        return $client
    } catch {
        $client.Dispose()
        throw
    }
}

function Invoke-WiredAt([string] $Command) {
    $client = Open-WiredTcp $device 9000
    try {
        $stream = $client.GetStream()
        $request = $ascii.GetBytes("$Command`r`n")
        $stream.Write($request, 0, $request.Length)
        $reader = [System.IO.StreamReader]::new($stream, $ascii)
        $lines = [System.Collections.Generic.List[string]]::new()
        for ($i = 0; $i -lt 16; $i++) {
            $line = $reader.ReadLine()
            if ($null -eq $line -or $line.Trim() -eq 'ERROR') { break }
            if ($line.Trim() -eq 'OK') { return ($lines -join "`n") }
            $lines.Add($line.Trim())
        }
        throw "$Command returned no OK."
    } finally {
        $client.Dispose()
    }
}

function Test-WiredDns([System.Net.IPAddress] $Server) {
    $socket = [System.Net.Sockets.Socket]::new(
        [System.Net.Sockets.AddressFamily]::InterNetwork,
        [System.Net.Sockets.SocketType]::Dgram,
        [System.Net.Sockets.ProtocolType]::Udp
    )
    try {
        Bind-WiredSocket $socket
        $socket.ReceiveTimeout = $TimeoutMs
        $socket.Connect([System.Net.IPEndPoint]::new($Server, 53))
        # DNS query for example.com, type A, class IN.
        $query = [byte[]] (@(0,0,1,0,0,1,0,0,0,0,0,0,7) + $ascii.GetBytes('example') +
            @(3) + $ascii.GetBytes('com') + @(0,0,1,0,1))
        $id = Get-Random -Minimum 1 -Maximum 65536
        $query[0] = [byte]($id -shr 8)
        $query[1] = [byte]($id -band 255)
        [void]$socket.Send($query)
        $reply = [byte[]]::new(512)
        $length = $socket.Receive($reply)
        if ($length -lt 12 -or $reply[0] -ne $query[0] -or $reply[1] -ne $query[1] -or
            ($reply[2] -band 128) -eq 0) {
            throw 'Invalid DNS response.'
        }
        $rcode = $reply[3] -band 15
        $answers = ([int]$reply[6] -shl 8) -bor [int]$reply[7]
        if ($rcode -ne 0 -or $answers -eq 0) { throw "DNS rcode=$rcode answers=$answers." }
        "server=$Server answers=$answers"
    } finally {
        $socket.Dispose()
    }
}

$passed = @(
    Test-Feature 'DHCP' {
        if (-not $ipv4.IsDhcpEnabled -or $wired.Network.DhcpServerAddresses -notcontains $device) {
            throw 'Expected a DHCP lease from 192.168.4.1.'
        }
        if (-not $hasGateway) { throw 'Expected the wired default gateway 192.168.4.1.' }
        "IP=$($wired.Address) gateway=$device DNS=$($dnsServers -join ',')"
    }
    Test-Feature 'LAN ICMP' {
        $ping = [System.Net.NetworkInformation.Ping]::new()
        try {
            $reply = $ping.Send($device, $TimeoutMs)
            if ($reply.Status -ne 'Success') { throw $reply.Status.ToString() }
            "RTT=$($reply.RoundtripTime) ms"
        } finally {
            $ping.Dispose()
        }
    }
    Test-Feature 'LAN TCP AT' {
        [void](Invoke-WiredAt 'AT')
        'AT -> OK'
    }
    Test-Feature '4G CID 1' {
        $state = Invoke-WiredAt 'AT+CGACT'
        if ($state -notmatch '(?m)^\+CGACT:[ \t]*1,[ \t]*1$') {
            throw "Expected +CGACT: 1,1. Received: $($state.Trim())"
        }
        '+CGACT: 1,1'
    }
    Test-Feature 'Wired UDP DNS' {
        if (-not $hasGateway) { throw 'The wired gateway is not 192.168.4.1.' }
        if ($dnsServers.Count -eq 0) { throw 'The wired adapter has no IPv4 DNS server.' }
        Test-WiredDns $dnsServers[0]
    }
    Test-Feature '4G NAT HTTPS' {
        if (-not $hasGateway) { throw 'The wired gateway is not 192.168.4.1.' }
        $wan = [System.Net.Dns]::GetHostAddresses($wanHost) |
            Where-Object AddressFamily -eq InterNetwork | Select-Object -First 1
        if (-not $wan) { throw "No IPv4 address for $wanHost." }
        $client = Open-WiredTcp $wan 443
        $tls = $null
        try {
            $tls = [System.Net.Security.SslStream]::new($client.GetStream())
            $tls.AuthenticateAsClient($wanHost)
            $request = $ascii.GetBytes("GET / HTTP/1.1`r`nHost: $wanHost`r`nConnection: close`r`n`r`n")
            $tls.Write($request, 0, $request.Length)
            $reader = [System.IO.StreamReader]::new($tls, $ascii)
            $status = $reader.ReadLine()
            if ($status -notmatch '^HTTP/1\.[01] 200(?:\s|$)') {
                throw "Unexpected HTTPS status: $status"
            }
            "$status host=$wanHost remote=$wan via $($wired.Address) gateway=$device"
        } finally {
            if ($null -ne $tls) { $tls.Dispose() }
            $client.Dispose()
        }
    }
)

$ok = @($passed | Where-Object { $_ }).Count
Write-Host "SUMMARY pass=$ok/$($passed.Count) interface=$($wired.Name)"
if ($ok -ne $passed.Count) { exit 1 }
