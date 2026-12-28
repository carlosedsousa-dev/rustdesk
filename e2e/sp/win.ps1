# win.ps1: transfers between this Windows runner (controller only) and hosts on another machine. Downloads come from hosts
# with either send path to the released 1.5.5, the new build and the new build with a larger socket receive buffer. Uploads go to
# 1.5.5 and the new build there, timed on that machine. Prints times, transports and counts only.
$ErrorActionPreference = 'Stop'
$s = Get-Content "$env:RUNNER_TEMP\s\secret.txt" | ForEach-Object { $_.Trim() } | Where-Object { $_ }
$ip = $s[0]; $key = $s[1]; $pw = $s[2]; $ids = @{ r155 = $s[3]; sp0 = $s[4]; sp1 = $s[5]; sb1 = $s[6] }
$tag = $env:RD_TAG; $rounds = [int]$env:WROUNDS; if (-not $rounds) { $rounds = 8 }
$out = "$env:RUNNER_TEMP\out"; New-Item -ItemType Directory -Force $out, C:\rd-dst, C:\rd-src | Out-Null
$utf8 = New-Object System.Text.UTF8Encoding($false)
foreach ($h in 'rs-ny', 'rs-sg', 'rs-cn', 'rs-ph', 'api', 'admin') { Add-Content -Path C:\Windows\System32\drivers\etc\hosts -Value "127.0.0.1 $h.rustdesk.com" }
$root = "$env:APPDATA\RustDesk"; New-Item -ItemType Directory -Force "$root\config\peers" | Out-Null
[IO.File]::WriteAllText("$root\config\RustDesk2.toml", "rendezvous_server = ''`nnat_type = 0`nserial = 0`n`n[options]`ncustom-rendezvous-server = '${ip}:48116'`nrelay-server = '${ip}:48117'`nkey = '$key'`nenable-lan-discovery = 'N'`nenable-check-update = 'N'`n", $utf8)
[IO.File]::WriteAllText("$root\config\RustDesk_local.toml", "[options]`nenable-webrtc = 'Y'`nenable-udp-punch = 'N'`nenable-ipv6-punch = 'N'`nenable-tcp-punch = 'N'`n", $utf8)
$p = Start-Process msiexec.exe -ArgumentList '/a', "`"$env:RUNNER_TEMP\old.msi`"", '/qn', 'TARGETDIR=C:\rd-old' -Wait -PassThru
if ($p.ExitCode -ne 0) { throw "msiexec $($p.ExitCode)" }
$old = (Get-ChildItem C:\rd-old -Recurse -Filter rustdesk.exe | Select-Object -First 1).FullName
$new = (Get-ChildItem "$env:RUNNER_TEMP\new" -Recurse -Filter rustdesk.exe | Select-Object -First 1).FullName
if (-not $old -or -not $new) { throw 'a build is missing' }
Copy-Item "$env:RUNNER_TEMP\dll\librustdesk.dll" (Join-Path (Split-Path $new) 'librustdesk.dll') -Force
$rng = [Security.Cryptography.RandomNumberGenerator]::Create(); $buf = New-Object byte[] (16MB)
$fs = [IO.File]::Create('C:\rd-src\up.bin'); for ($i = 0; $i -lt 8; $i++) { $rng.GetBytes($buf); $fs.Write($buf, 0, $buf.Length) }; $fs.Close()
$upsha = (Get-FileHash C:\rd-src\up.bin -Algorithm SHA256).Hash.Substring(0, 16).ToLower()
$rtt = 9999; for ($i = 0; $i -lt 7; $i++) { $c = New-Object Net.Sockets.TcpClient; $w = [Diagnostics.Stopwatch]::StartNew(); $c.Connect($ip, 48117); $ms = $w.Elapsed.TotalMilliseconds; $c.Close(); if ($ms -lt $rtt) { $rtt = $ms } }
$line0 = "$tag cpu=$((Get-CimInstance Win32_Processor | Select-Object -First 1).Name) cpus=$env:NUMBER_OF_PROCESSORS tcp_connect_ms=$([math]::Round($rtt, 1)) source=$upsha"
function Out-Line { process { Write-Output $_; [IO.File]::AppendAllText("$out\xfer.txt", "$_`n", $utf8) } }
$line0 | Out-Line
$nic = [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() | Where-Object { $_.OperationalStatus -eq 'Up' -and $_.NetworkInterfaceType -ne 'Loopback' } | Sort-Object { $_.GetIPStatistics().BytesReceived } -Descending | Select-Object -First 1
function Sent { $nic.GetIPStatistics().BytesSent }
function UdpErr { $g = [Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetUdpIPv4Statistics(); $g.IncomingDatagramsWithErrors + $g.IncomingDatagramsDiscarded }
function UdpIn { [Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetUdpIPv4Statistics().DatagramsReceived }
function Stop-All { Get-Process rustdesk -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue; Start-Sleep 2 }
function Logs($pat) { @(Get-ChildItem "$root\log" -Recurse -File -Filter *.log -ErrorAction SilentlyContinue | Select-String -Pattern $pat -ErrorAction SilentlyContinue) }
$env:RUST_LOG = 'debug,reqwest=warn,hyper_util=warn,rustls=warn,webrtc=warn,webrtc_dtls=debug'
function Xfer($name, $hostName, $dir, $app, $mode, $buffer) {
    Stop-All; Remove-Item "$root\log" -Recurse -Force -ErrorAction SilentlyContinue
    $id = $ids[$hostName]; $n = "$tag-$name"; $dst = "C:\rd-dst\$n.bin"; Remove-Item C:\rd-dst\* -Force -ErrorAction SilentlyContinue
    if ($dir -eq 'down') { $jobs = 'write_jobs'; $rem = '/work/data/f128.bin'; $loc = $dst; $isr = 'true' } else { $jobs = 'read_jobs'; $rem = "/home/ubuntu/recv/$n.bin"; $loc = 'C:\rd-src\up.bin'; $isr = 'false' }
    $job = '{"id":1,"remote":"' + $rem + '","to":"' + $loc.Replace('\', '\\') + '","show_hidden":false,"file_num":0,"is_remote":' + $isr + ',"auto_start":true}'
    [IO.File]::WriteAllText("$root\config\peers\$id.toml", "[info]`nusername = 'ubuntu'`nhostname = 'host'`nplatform = 'Linux'`n`n[transfer]`n$jobs = ['$job']`n", $utf8)
    $env:RD_SP = $mode; if ($buffer) { $env:RD_SP_RCVBUF = $buffer } else { Remove-Item Env:RD_SP_RCVBUF -ErrorAction SilentlyContinue }
    $exe = if ($app -eq 'r155') { $old } else { $new }
    $e0 = UdpErr; $i0 = UdpIn; $x0 = Sent; $a = $x0
    Start-Process $exe -ArgumentList '--file-transfer', $id, '--password', $pw -WorkingDirectory (Split-Path $exe) | Out-Null
    $w = [Diagnostics.Stopwatch]::StartNew(); $t0 = $null; $secs = 'none'; $sha = '-'
    if ($dir -eq 'down') {
        while ($w.Elapsed.TotalSeconds -lt 300) {
            if ($null -eq $t0 -and ((Test-Path "$dst.download") -or (Test-Path $dst))) { $t0 = $w.Elapsed.TotalSeconds }
            if (Test-Path $dst) { $secs = [math]::Round($w.Elapsed.TotalSeconds - $t0, 2); break }
            Start-Sleep -Milliseconds 20
        }
        $e1 = UdpErr; $i1 = UdpIn; Start-Sleep 1
        if (Test-Path $dst) { $sha = (Get-FileHash $dst -Algorithm SHA256).Hash.Substring(0, 16).ToLower() }
    } else {
        $q = 0; $a = Sent
        while ($w.Elapsed.TotalSeconds -lt 300) { Start-Sleep 1; $b = Sent; if (($b - $x0) -gt 128MB -and ($b - $a) -lt 30000) { $q++ } else { $q = 0 }; $a = $b; if ($q -ge 4) { break } }
        $e1 = UdpErr; $i1 = UdpIn
    }
    Stop-All
    if (@(Logs 'rendezvous server:').Count -eq 0 -or @(Logs 'rendezvous server:.*rustdesk\.com').Count -gt 0) { throw 'configuration not in effect' }
    $tr = Logs 'used to establish [A-Za-z0-9/ ]* connection' | Select-Object -Last 1; $tr = if ($tr -and $tr.Line -match 'used to establish ([A-Za-z0-9/ ]*) connection') { $Matches[1].Replace(' ', '_') } else { 'none' }
    $sb = Logs 'SPBUF' | Select-Object -Last 1; $sb = if ($sb -and $sb.Line -match 'SPBUF (.*)$') { $Matches[1].Trim().Replace(' ', ',') } else { '-' }
    $disc = @(Logs 'discarded duplicated packet').Count
    $sp = Logs 'SPSTAT' | Select-Object -Last 1; $sp = if ($sp -and $sp.Line -match '(fr=\d+ t3=\d+ dup=\d+ srtt=\d+)') { $Matches[1] } else { '' }
    "xfer name=$n host=$hostName dir=$dir send=$mode ctl=$app$(if ($buffer) {'+buf'}) transport=$tr secs=$secs sha=$sha udperr=$($e1 - $e0) udpin=$($i1 - $i0) discarded_here=$disc buf=$sb sent_mib=$([math]::Round(($a - $x0) / 1MB)) $sp" | Out-Line
}
for ($r = 1; $r -le $rounds; $r++) {
    $k = @('r155', 'new', 'buf'); $m = @('0', '1'); if ($r % 2 -eq 0) { [array]::Reverse($k); [array]::Reverse($m) }
    foreach ($app0 in $k) { foreach ($v in $m) { switch ($app0) { 'r155' { Xfer "down-r155-$v-$r" "sp$v" 'down' 'r155' $v $null } 'new' { Xfer "down-new-$v-$r" "sp$v" 'down' 'sp' '1' $null } 'buf' { Xfer "down-buf-$v-$r" "sp$v" 'down' 'sp' '1' '4194304' } } } }
    foreach ($h in 'r155', 'sb1') { foreach ($v in $m) { Xfer "up-$h-$v-$r" $h 'up' 'sp' $v $null } }
}
"transfers: $(@(Select-String -Path "$out\xfer.txt" -Pattern '^xfer').Count), over WebRTC: $(@(Select-String -Path "$out\xfer.txt" -Pattern 'transport=WebRTC').Count)"
