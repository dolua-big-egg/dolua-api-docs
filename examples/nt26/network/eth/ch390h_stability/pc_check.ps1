[CmdletBinding()]
param(
    [System.Net.IPAddress] $Target = '192.168.4.1',
    [ValidateRange(1, 10000000)] [int] $Count = 3000,
    [ValidateRange(0, 60000)] [int] $IntervalMs = 100,
    [ValidateRange(1, 60000)] [int] $TimeoutMs = 750,
    [ValidateRange(1, 10000000)] [int] $ReportEvery = 100,
    [ValidateRange(8, 1472)] [int[]] $Sizes = @(32, 512, 1200)
)

$ErrorActionPreference = 'Stop'
if ($Target.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) {
    throw 'Target must be an IPv4 address.'
}
if ($Sizes.Count -eq 0) { throw 'Specify at least one payload size.' }
if ($Target.Equals([System.Net.IPAddress]::Parse('192.168.4.1'))) {
    $testAddress = [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() |
        Where-Object OperationalStatus -eq Up |
        ForEach-Object { $_.GetIPProperties().UnicastAddresses } |
        Where-Object { $_.Address.ToString() -match '^192\.168\.4\.(?!1$)(?:[1-9]\d{0,2})$' } |
        Select-Object -First 1
    if (-not $testAddress) {
        throw 'No active interface has a test address in 192.168.4.0/24. Connect the NT26 and wait for DHCP.'
    }
}

$stats = [ordered]@{
    Sent = 0; Ok = 0; Timeout = 0; NetworkError = 0
    WrongSequence = 0; BadPayload = 0
    SumMs = [long]0; MinMs = [long]::MaxValue; MaxMs = [long]0
}

function Show-ProgressLine([string] $Label, [System.Collections.IDictionary] $Stats) {
    $rtt = '-'
    if ($Stats.Ok -gt 0) {
        $rtt = '{0}/{1:F2}/{2}' -f $Stats.MinMs, ($Stats.SumMs / $Stats.Ok), $Stats.MaxMs
    }
    Write-Host ('{0} sent={1} ok={2} timeout={3} network_error={4} wrong_seq={5} bad_payload={6} rtt_min/avg/max_ms={7}' -f
        $Label, $Stats.Sent, $Stats.Ok, $Stats.Timeout, $Stats.NetworkError, $Stats.WrongSequence, $Stats.BadPayload, $rtt)
}

$pingClient = [System.Net.NetworkInformation.Ping]::new()
$pingOptions = [System.Net.NetworkInformation.PingOptions]::new(64, $true)
$random = [System.Random]::new()
$byteComparer = [System.Collections.StructuralComparisons]::StructuralEqualityComparer
$timer = [System.Diagnostics.Stopwatch]::new()
$firstFailure = $true

Write-Host ('START target={0} count={1} sizes={2} bytes interval_ms={3} timeout_ms={4}' -f
    $Target, $Count, ($Sizes -join ','), $IntervalMs, $TimeoutMs)
try {
    for ($seq = 1; $seq -le $Count; $seq++) {
        $timer.Restart()
        $size = $Sizes[($seq - 1) % $Sizes.Count]
        $payload = [byte[]]::new($size)
        $random.NextBytes($payload)
        [System.BitConverter]::GetBytes([uint32]$seq).CopyTo($payload, 0)
        $failure = $null
        $reply = $null
        $stats.Sent++

        try {
            $reply = $pingClient.Send($Target, $TimeoutMs, $payload, $pingOptions)
        } catch [System.Net.NetworkInformation.PingException] {
            $stats.NetworkError++
            $failure = $_.Exception.GetBaseException().Message
        }

        if ($null -ne $reply) {
            $echo = $reply.Buffer
            if ($reply.Status -eq [System.Net.NetworkInformation.IPStatus]::TimedOut) {
                $stats.Timeout++
                $failure = 'timeout'
            } elseif ($reply.Status -ne [System.Net.NetworkInformation.IPStatus]::Success) {
                $stats.NetworkError++
                $failure = $reply.Status.ToString()
            } elseif ($echo.Length -ne $size) {
                $stats.BadPayload++
                $failure = "wrong echo length $($echo.Length)"
            } elseif ([System.BitConverter]::ToUInt32($echo, 0) -ne $seq) {
                $stats.WrongSequence++
                $failure = "wrong echo sequence $([System.BitConverter]::ToUInt32($echo, 0))"
            } elseif (-not $byteComparer.Equals($payload, $echo)) {
                $stats.BadPayload++
                $failure = 'echo bytes differ'
            } else {
                $stats.Ok++
                $stats.SumMs += $reply.RoundtripTime
                $stats.MinMs = [Math]::Min($stats.MinMs, $reply.RoundtripTime)
                $stats.MaxMs = [Math]::Max($stats.MaxMs, $reply.RoundtripTime)
            }
        }
        if ($firstFailure -and $failure) {
            Write-Host "FIRST_ERROR seq=$seq size=$size $failure"
            $firstFailure = $false
        }
        if (($seq % $ReportEvery) -eq 0 -and $seq -lt $Count) {
            Show-ProgressLine 'PROGRESS' $stats
        }
        $wait = $IntervalMs - $timer.ElapsedMilliseconds
        if ($wait -gt 0 -and $seq -lt $Count) { Start-Sleep -Milliseconds $wait }
    }
} finally {
    $pingClient.Dispose()
    Show-ProgressLine 'SUMMARY' $stats
}
if ($stats.Ok -ne $stats.Sent) { exit 1 }
