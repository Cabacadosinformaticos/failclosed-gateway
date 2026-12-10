# Test 21 client loop: once a second, ask Cloudflare which address the client leaves from and
# resolve two names nobody asked before, so no cache can answer them: one with Resolve-DnsName and
# one through the system resolver. Prints one line per round.
param([int]$Seconds = 240, [string]$Run = "x", [string]$CfIp = "104.16.123.96")

$end = (Get-Date).AddSeconds($Seconds)
$i = 0
while ((Get-Date) -lt $end) {
    $i++
    $t = Get-Date -Format HH:mm:ss
    # The Cloudflare address is pinned so the exit check does not depend on DNS.
    $trace = & curl.exe -s -m3 --resolve "www.cloudflare.com:443:$CfIp" https://www.cloudflare.com/cdn-cgi/trace 2>$null
    $ip = "none"
    foreach ($line in $trace) { if ($line -like "ip=*") { $ip = $line.Substring(3) } }
    # nip.io answers 9.9.9.9 for any name ending in 9.9.9.9.nip.io.
    $name = "t21-$Run-$i.9.9.9.9.nip.io"
    try {
        $r = Resolve-DnsName $name -Type A -DnsOnly -QuickTimeout -ErrorAction Stop
        $dns = "ok " + (($r | Where-Object IPAddress | Select-Object -First 1).IPAddress)
    } catch {
        $msg = $_.Exception.Message
        if ($msg.Length -gt 40) { $msg = $msg.Substring(0, 40) }
        $dns = "fail ($msg)"
    }
    # Second name through the system resolver, the path browsers and other applications use.
    try {
        $addr = [System.Net.Dns]::GetHostAddresses("t21-$Run-a$i.9.9.9.9.nip.io") | Select-Object -First 1
        $app = "ok $addr"
    } catch { $app = "fail" }
    Write-Output "$t exit=$ip dns=$dns app=$app"
    Start-Sleep -Milliseconds 700
}
