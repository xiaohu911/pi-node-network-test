# Pi节点VPS线路测试 - 本地端（Windows PowerShell，免安装）
# 用法：打开 PowerShell，粘贴运行本脚本，按中文提示一步步来。
# 免安装：iperf3 绿色版下载到临时目录复用，测完可选删除/保留；不改设置、不装自启。
param(
    [string]$VpsIp = "",
    [int]$Port = 47101,
    [int]$ReturnHits = -1,   # 回程命中数 0-3，-1 表示未测
    [string]$Isp = "",       # 联通/电信/移动，留空自动识别
    [string]$Region = ""     # 省市，留空自动识别（不再手动问）
)
$ErrorActionPreference = "Continue"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$script:TmpDir = Join-Path $env:TEMP "vps-line-test"
$script:ToolCached = $false
$script:ToolChoiceAsked = $false
$script:RouteAdded = $false
$script:RouteVpsIp = ""
$script:RouteGateway = ""
$script:RouteLocalIp = ""
$script:ExitRouteIps = @()
$script:ExitRouteGateway = ""

function Say($t) { Write-Host $t }
function GoodColor($v,$g,$y) { if ($null -eq $v) { "Gray" } elseif ($v -ge $g) { "Green" } elseif ($v -ge $y) { "Yellow" } else { "Red" } }
function BadColor($v,$g,$y) { if ($null -eq $v) { "Gray" } elseif ($v -le $g) { "Green" } elseif ($v -le $y) { "Yellow" } else { "Red" } }
function SaySeg($segs) {
    foreach ($seg in $segs) {
        if ($seg -is [string]) { Write-Host $seg -NoNewline; continue }
        $color = "White"
        try { $color = [System.ConsoleColor][string]$seg[1] } catch { }
        Write-Host ([string]$seg[0]) -ForegroundColor $color -NoNewline
    }
    Write-Host ""
}
function Step($n, $t) { Write-Host "[$n] $t" -ForegroundColor Cyan }
function Cleanup([bool]$RemoveTool = $false) {
    foreach ($ip in @($script:ExitRouteIps)) {
        if ($ip -and $script:ExitRouteGateway) { route delete $ip mask 255.255.255.255 $script:ExitRouteGateway 2>$null | Out-Null }
        elseif ($ip) { route delete $ip 2>$null | Out-Null }
    }
    $script:ExitRouteIps = @(); $script:ExitRouteGateway = ""
    if ($script:RouteAdded -and $script:RouteVpsIp) {
        Remove-NetRoute -DestinationPrefix "$($script:RouteVpsIp)/32" -Confirm:$false -ErrorAction SilentlyContinue
        $script:RouteAdded = $false
        
    }
    if ($RemoveTool -and $script:ToolCached -and $script:TmpDir -and (Test-Path $script:TmpDir)) {
        Remove-Item -Recurse -Force $script:TmpDir -ErrorAction SilentlyContinue
        Say "工具已删除。"
    }
}

Write-Host "Pi节点VPS线路测试 · 本地端（免安装）" -ForegroundColor Cyan

function Test-Ipv4($ip) {
    if ($ip -notmatch "^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$") { return $false }
    foreach ($o in $Matches[1..4]) { if ([int]$o -gt 255) { return $false } }
    return $true
}
while (-not (Test-Ipv4 $VpsIp)) {
    if ($VpsIp) { Say "VPS 公网 IP 格式不对：$VpsIp，请重新输入（例：1.2.3.4）。" }
    $VpsIp = Read-Host "VPS 端窗口显示的 IP 填这里"
    if (-not $VpsIp) { Say "没输入 IP，已退出。"; exit 1 }
    $VpsIp = $VpsIp.Trim()
}


# ---------- 代理/TUN 检测：可选临时静态直连，测完自动恢复 ----------
try {
    $routeInfo = Find-NetRoute -RemoteIPAddress $VpsIp -ErrorAction Stop | Select-Object -First 1
    $iface = "$($routeInfo.InterfaceAlias)"
    $nextHop = "$($routeInfo.NextHop)"
    $suspect = ($iface -match "TAP|OpenVPN|WireGuard|Wintun|TUN|sing|mihomo|clash|v2ray|Tailscale|Meta")
    if ($suspect) {
        Say ""
        Say "检测到代理全隧道（$iface），成绩不准。可加临时直连绕过，测完自动删。现役中转机加直连可能晃连接。"
        $ans = Read-Host "加临时直连测吗？Y=加（推荐） N=不加，直接回车=加"
        if ($ans -notmatch "^[Nn]") {
            $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
            $gw = $null; $phys = $null
            $cfgs = Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway -and $_.NetAdapter.Status -eq "Up" -and $_.InterfaceAlias -notmatch "TAP|OpenVPN|WireGuard|Wintun|TUN|sing|mihomo|clash|v2ray|Tailscale|Meta|Virtual|Hyper-V|Loopback" }
            foreach ($c in ($cfgs | Sort-Object { $_.IPv4Interface.InterfaceMetric })) { $gw = $c.IPv4DefaultGateway.NextHop; if ($gw) { $phys = $c; break } }
            if (-not $isAdmin) {
                Say "需管理员PowerShell重跑；"
                if ($gw) { Say "或手动执行：route add $VpsIp mask 255.255.255.255 $gw （测完 route delete $VpsIp）" }
                Say "本次不加，成绩可能不准。"
            } elseif (-not $gw) {
                Say "没找到网关，加不了直连，请关代理再测。"
            } else {
                # 明确绑物理网卡加/32路由，添加后验证实际出口网卡，不靠猜
                Remove-NetRoute -DestinationPrefix "$VpsIp/32" -Confirm:$false -ErrorAction SilentlyContinue
                New-NetRoute -DestinationPrefix "$VpsIp/32" -InterfaceIndex $phys.InterfaceIndex -NextHop $gw -RouteMetric 1 -ErrorAction SilentlyContinue | Out-Null
                $check = Find-NetRoute -RemoteIPAddress $VpsIp -ErrorAction SilentlyContinue | Select-Object -First 1
                if ($check -and $check.InterfaceIndex -eq $phys.InterfaceIndex) {
                    $script:RouteAdded = $true; $script:RouteVpsIp = $VpsIp; $script:RouteGateway = $gw
                    $script:RouteLocalIp = "$(@($phys.IPv4Address)[0].IPAddress)"
                    Say "已加临时直连（网关 $gw），测完自动删。"
                } else {
                    Remove-NetRoute -DestinationPrefix "$VpsIp/32" -Confirm:$false -ErrorAction SilentlyContinue
                    Say "加直连失败，请关代理再测。"
                }
            }
        } else {
            Say "不加直连，成绩可能不准。"
        }
    }
} catch { }

# 零输入：先连回程通道触发 VPS 测回程，不在这里干等；其他项测完再取结果。
$HitsPort = $Port + 1
$triggerTcp = $null
$script:HitsPending = $false
$script:ReturnHitsUnknown = $false
function Read-HitsReply($tcp, $waitSec) {
    if (-not $tcp) { return $null }
    try {
        $stream = $tcp.GetStream(); $buf = New-Object byte[] 64; $reply = ""; $waited = 0
        while ($waited -lt $waitSec) {
            if ($stream.DataAvailable) {
                $n = $stream.Read($buf, 0, $buf.Length)
                if ($n -gt 0) { $reply += [System.Text.Encoding]::ASCII.GetString($buf, 0, $n); if ($reply -match "`n") { break } }
                elseif ($reply) { break }
            }
            Start-Sleep -Milliseconds 500; $waited += 0.5
        }
        # 最后一刻到达的数据也读掉，防等满超时正好错过
        while ($stream.DataAvailable) {
            $n = $stream.Read($buf, 0, $buf.Length)
            if ($n -le 0) { break }
            $reply += [System.Text.Encoding]::ASCII.GetString($buf, 0, $n)
        }
        if ($reply) { return $reply }
    } catch { }
    return $null
}
function Apply-HitsReply($reply) {
    if ($reply -match "HITS\s+x\b") { $script:ReturnHitsUnknown = $true; return $true }
    if ($reply -match "HITS\s+([0-3])\s+([0-3])\s+([0-3])") { $script:ReturnHitsByIsp = @{ "联通"=[int]$Matches[1]; "电信"=[int]$Matches[2]; "移动"=[int]$Matches[3] }; return $true }
    if ($reply -match "HITS\s+([0-3])") { $script:ReturnHits = [int]$Matches[1]; return $true }
    return $false
}
if ($ReturnHits -lt 0) {
    $connected = $false
    for ($tryN = 1; $tryN -le 5; $tryN++) {
        try {
            $triggerTcp = New-Object System.Net.Sockets.TcpClient
            $iar = $triggerTcp.BeginConnect($VpsIp, $HitsPort, $null, $null)
            if ($iar.AsyncWaitHandle.WaitOne(1000) -and $triggerTcp.Connected) { $connected = $true; break }
        } catch { }
        if ($triggerTcp) { $triggerTcp.Close(); $triggerTcp = $null }
        if ($tryN -lt 5) { Write-Host ("等 VPS 端就绪... 还剩 {0} 秒" -f ((5 - $tryN) * 3)); Start-Sleep -Seconds 2 }
    }
    if (-not $connected) {
        Say "连不上 VPS 测试端口：先在 VPS 上运行 VPS 端脚本，安全组放行 TCP+UDP $Port 与 TCP $HitsPort（来源 0.0.0.0/0），再回来测。"
        Cleanup; exit 1
    }
    Say "测试中，请稍后，预计1-2分钟..."
    try {
        $stream = $triggerTcp.GetStream()
        $hello = [System.Text.Encoding]::ASCII.GetBytes("HITS`n")
        $stream.Write($hello, 0, $hello.Length)
        $script:HitsPending = $true
    } catch { }
}

# ---------- 第 0 步：运营商/地区/公网检测 ----------
Step 1 "自动识别运营商与地区（约30秒）"
$exitIp = $null; $detectedIsp = ""; $detectedRegion = ""; $exitReliable = $false
function Get-PhysicalGateway {
    try {
        $cfgs = Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway -and $_.NetAdapter.Status -eq "Up" -and $_.InterfaceAlias -notmatch "TAP|OpenVPN|WireGuard|Wintun|TUN|sing|mihomo|clash|v2ray|Tailscale|Meta|Virtual|Hyper-V|Loopback" }
        foreach ($c in ($cfgs | Sort-Object { $_.IPv4Interface.InterfaceMetric })) { $gw = $c.IPv4DefaultGateway.NextHop; if ($gw) { return $gw } }
    } catch { }
    return $null
}
try {
    # 查询出口前临时给查询地址加静态直连，绕开 OV/代理；查完立刻删。
    # 非管理员或加不了就回退普通查询，识别不到地区只显示运营商。
    $exitGateway = $script:RouteGateway
    if (-not $exitGateway) { $exitGateway = Get-PhysicalGateway }
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    $dnsIps = @()
    if ($isAdmin -and $exitGateway) {
        try {
            $dnsIps = [System.Net.Dns]::GetHostAddresses("ip-api.com") | Where-Object { $_.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork } | ForEach-Object { $_.IPAddressToString } | Select-Object -Unique
            foreach ($ip in @($dnsIps)) {
                if (-not $ip -or $ip -eq $VpsIp) { continue }
                $existing = @(Get-NetRoute -DestinationPrefix "$ip/32" -ErrorAction SilentlyContinue)
                if ($existing | Where-Object { $_.NextHop -eq $exitGateway }) { continue }
                route add $ip mask 255.255.255.255 $exitGateway metric 1 2>$null | Out-Null
                if ($LASTEXITCODE -eq 0) { $script:ExitRouteIps += $ip; $script:ExitRouteGateway = $exitGateway }
            }
        } catch { }
    }
    try {
        $info = $null
        # 固定用已加直连的查询 IP，避免 curl 重新解析到没加路由的地址又走代理。
        foreach ($ip in @($dnsIps)) {
            try {
                $raw = & curl.exe -s --noproxy "*" --resolve "ip-api.com:80:$ip" --max-time 8 "http://ip-api.com/json/?lang=zh-CN" 2>$null | Out-String
                if ($raw) { $cand = $raw | ConvertFrom-Json; if ($cand.status -eq "success") { $info = $cand; if ($cand.countryCode -eq "CN") { break } } }
            } catch { }
        }
        if (-not $info -or $info.countryCode -ne "CN") {
            try {
                $raw = & curl.exe -s --noproxy "*" --max-time 8 "http://ip-api.com/json/?lang=zh-CN" 2>$null | Out-String
                if ($raw) { $cand = $raw | ConvertFrom-Json; if ($cand.status -eq "success" -and $cand.countryCode -eq "CN") { $info = $cand } elseif (-not $info -and $cand.status -eq "success") { $info = $cand } }
            } catch { }
        }
        if (-not $info) { $info = Invoke-RestMethod -Uri "http://ip-api.com/json/?lang=zh-CN" -TimeoutSec 8 }
        if ($info.status -eq "success") {
            $exitIp = $info.query
            $blob = "$($info.isp) $($info.org) $($info.as)"
            if ($info.countryCode -eq "CN") {
                if ($blob -match "Unicom|China169|AS4837|AS9929|AS10099|AS17621|AS17622|AS17623|AS17624|联通") { $detectedIsp = "联通" }
                elseif ($blob -match "Telecom|Chinanet|AS4134|AS4809|AS4812|AS4814|AS4816|AS4847|电信") { $detectedIsp = "电信" }
                elseif ($blob -match "Mobile|CMCC|CMNET|AS9808|AS56040|AS56048|AS24400|AS58453|AS58807|移动") { $detectedIsp = "移动" }
                elseif ($blob -match "Broadnet|Broadcast|CERNET|Great Wall|Dr\.Peng|广电|教育网|长城宽带|鹏博士") { $detectedIsp = "其他" }
                $cityZh = ("$($info.city)" -replace "市","").Trim()
                if ($cityZh -match "[\u4e00-\u9fff]") { $script:DetectedCity = $cityZh; $detectedRegion = $cityZh }
                $exitReliable = $true
            }
        }
    } finally {
        foreach ($ip in @($script:ExitRouteIps)) {
            if ($ip -and $script:ExitRouteGateway) { route delete $ip mask 255.255.255.255 $script:ExitRouteGateway 2>$null | Out-Null }
            elseif ($ip) { route delete $ip 2>$null | Out-Null }
        }
        $script:ExitRouteIps = @(); $script:ExitRouteGateway = ""
    }
} catch { }

if (-not $Isp) { $Isp = $detectedIsp }
# 去程精品双判：nexttrace三协议轮换（段表+ASN），任一命中即算；没命中再tracert多轮兜底
$script:TraceOut = ""
$premiumAny = "59\.43\.|218\.105\.|210\.51\.|223\.120\.|AS4809|AS9929|AS10099|AS58807|CN2|CMIN2"
function Get-NextTrace {
    $exe = Join-Path $script:TmpDir "nexttrace.exe"
    if (Test-Path $exe) { $script:ToolCached = $true; return $exe }
    $cmd = Get-Command nexttrace -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    try {
        New-Item -ItemType Directory -Force $script:TmpDir | Out-Null
        $arch = if ($env:PROCESSOR_ARCHITECTURE -match "ARM64") { "arm64" } else { "amd64" }
        & curl.exe -sL --retry 2 --max-time 60 -o $exe "https://github.com/nxtrace/NTrace-core/releases/latest/download/nexttrace_windows_$arch.exe" 2>$null
        if ((Test-Path $exe) -and (Get-Item $exe).Length -gt 100000) { $script:ToolCached = $true; return $exe }
    } catch { }
    return $null
}
$nt = Get-NextTrace
if ($nt) {
    # Windows上nexttrace的TCP/UDP模式需要WinDivert，先初始化一次（官方--init自动配置），否则那两轮静默失败
    try { & $nt --init 2>$null | Out-Null } catch { }
    foreach ($proto in @(@(), @("--tcp","--port","443"), @("--udp"))) {
        try { $script:TraceOut += (& $nt --table --no-rdns -m 30 @proto $VpsIp 2>$null | Out-String) + "`n" } catch { }
        if ($script:TraceOut -match $premiumAny) { break }
    }
}
if ($script:TraceOut -notmatch $premiumAny) {
    for ($ti = 1; $ti -le 3; $ti++) {
        $script:TraceOut += (tracert -d -w 1200 -h 30 $VpsIp 2>$null | Out-String) + "`n"
        if ($script:TraceOut -match $premiumAny) { break }
    }
}
$routeCands = @(
    @{ Pat = "59\.43\.|AS4809|CN2"; Isp = "电信" }, @{ Pat = "218\.105\.|210\.51\.|AS9929|AS10099"; Isp = "联通" },
    @{ Pat = "223\.120\.|AS58807|CMIN2"; Isp = "移动" }, @{ Pat = "202\.97\."; Isp = "电信" },
    @{ Pat = "219\.158\."; Isp = "联通" }
)
$routeIsp = ""; $bestIdx = -1
foreach ($c in $routeCands) {
    $m = [regex]::Match($script:TraceOut, $c.Pat)
    if ($m.Success -and ($bestIdx -lt 0 -or $m.Index -lt $bestIdx)) { $bestIdx = $m.Index; $routeIsp = $c.Isp }
}
# 出口识别为准，路由段只作兜底：全国各地跨网转接常见，路由段不能覆盖出口运营商
if ($routeIsp -and -not $Isp) { $Isp = $routeIsp }
if (-not $Isp) {
    $sel = Read-Host "你家宽带是哪家？1=联通 2=电信 3=移动 4=其他"
    $Isp = switch ($sel) { "1" {"联通"} "2" {"电信"} "3" {"移动"} default {"其他"} }
}
if (-not $Region) { $Region = $detectedRegion }
if (-not $Region) { $Region = "本地" }  # 自动定位不到就不问，运营商从出口/路由识别
if ($script:ReturnHitsByIsp) {
    if ($script:ReturnHitsByIsp.ContainsKey($Isp)) { $ReturnHits = $script:ReturnHitsByIsp[$Isp] }
    else { $ReturnHits = ($script:ReturnHitsByIsp.Values | Measure-Object -Maximum).Maximum }
}
# 按运营商定精品段标准
$premiumName, $premiumPat = switch ($Isp) {
    "联通" { "联通 9929", "218\.105\.|210\.51\.|AS9929|AS10099" }
    "电信" { "电信 CN2", "59\.43\.|AS4809|CN2" }
    "移动" { "移动 CMIN2", "223\.120\.|AS58807|CMIN2" }
    default { "精品段（9929/CN2/CMIN2）", "218\.105\.|210\.51\.|59\.43\.|223\.120\.|AS4809|AS9929|AS10099|AS58807|CN2|CMIN2" }
}
$ispFull = switch ($Isp) { "电信" {"中国电信"} "联通" {"中国联通"} "移动" {"中国移动"} default {$Isp} }
$premiumFull = switch ($Isp) { "电信" {"中国电信 CN2"} "联通" {"中国联通 9929"} "移动" {"中国移动 CMIN2"} default {$premiumName} }
$premium = ($script:TraceOut -match $premiumPat)
# 可见跳点太少=测不到，不扣分；跳点够多还没精品段才算未见
$hopIps = @([regex]::Matches($script:TraceOut, "\d+\.\d+\.\d+\.\d+") | ForEach-Object { $_.Value } | Select-Object -Unique)
$routeKnown = ($premium -or $hopIps.Count -ge 8)
$ispShow = if ($script:DetectedCity) { "$($script:DetectedCity)$Isp" } else { $Isp }
$routeShow = if (-not $routeKnown) { "未测到" } elseif ($premium) { $premiumFull } else { "未见$premiumName" }
SaySeg @(@("  运营商 ","White"),@($ispShow,"Green"),@("                路由去程  ","White"),@($routeShow,$(if ($premium) {"Green"} elseif ($routeKnown) {"Red"} else {"Gray"})))

# ---------- 免安装：自动下载 iperf3 绿色版到临时目录 ----------
$Iperf3 = $null
$existing = Get-Command iperf3 -ErrorAction SilentlyContinue
$cachedExe = $null
if (Test-Path $script:TmpDir) { $cachedExe = Get-ChildItem -Recurse $script:TmpDir -Filter iperf3.exe -ErrorAction SilentlyContinue | Select-Object -First 1 }
if ($existing) {
    $Iperf3 = $existing.Source
} elseif ($cachedExe) {
    $Iperf3 = $cachedExe.FullName; $script:ToolCached = $true
} else {
    try {
        New-Item -ItemType Directory -Force $script:TmpDir | Out-Null
        $zip = Join-Path $script:TmpDir "iperf3.zip"
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        try { Invoke-WebRequest -Uri "https://iperf.fr/download/windows/iperf-3.1.3-win64.zip" -OutFile $zip -TimeoutSec 60 -UseBasicParsing }
        catch { & curl.exe -L --retry 2 --max-time 90 -o $zip "https://iperf.fr/download/windows/iperf-3.1.3-win64.zip" 2>$null; if (-not (Test-Path $zip)) { throw } }
        Expand-Archive -Path $zip -DestinationPath $script:TmpDir -Force
        $exe = Get-ChildItem -Recurse $script:TmpDir -Filter iperf3.exe | Select-Object -First 1
        if ($exe) { $Iperf3 = $exe.FullName; $script:ToolCached = $true }
    } catch { Say "自动下载失败：$($_.Exception.Message)" }
    if (-not $Iperf3) {
        Say "下载iperf3失败，检查网络后重试。"
        Cleanup; exit 1
    }
}

try {
# 1. ping（参考）
Step 2 "ping 参考延迟"
$pingAvg = $null
$ping = Test-Connection -ComputerName $VpsIp -Count 10 -ErrorAction SilentlyContinue
if ($ping) {
    $vals = @($ping | ForEach-Object { if ($null -ne $_.ResponseTime) { $_.ResponseTime } elseif ($null -ne $_.Latency) { $_.Latency } })
    $avg = [math]::Round(($vals | Measure-Object -Average).Average); $pingAvg = $avg
    $loss = 100 - $ping.Count * 10
    SaySeg @(@("  平均 ","White"),@("${avg}ms",(BadColor $avg 200 300)),@("，丢包 ","White"),@("${loss}%",(BadColor $loss 0 5)),@("（仅参考）","White"))
} else {
    Say "  ping不通（可能禁ping），继续。"
}

function Run-Iperf($argsList) {
    # 本地iperf3是3.1.3，不支持--connect-timeout（3.2才有），加了每项直接被拒。
    # 加了临时直连就绑物理网卡源地址，确保测速真走直连不进隧道。
    if ($script:RouteLocalIp) { $argsList = @($argsList) + @("-B", $script:RouteLocalIp) }
    for ($try = 1; $try -le 2; $try++) {
        $out = & $Iperf3 @argsList -J 2>&1 | Out-String
        $r = $null
        # UDP乱序警告行会污染JSON，只截JSON主体解析，警告丢弃
        $jsonStart = $out.IndexOf("{"); $jsonEnd = $out.LastIndexOf("}")
        if ($jsonStart -ge 0 -and $jsonEnd -gt $jsonStart) {
            try { $r = $out.Substring($jsonStart, $jsonEnd - $jsonStart + 1) | ConvertFrom-Json } catch { }
        }
        if ($r -and $r.end -and (-not $r.error -or "$($r.error)" -match "OUT OF ORDER")) { return $r }
        if ($try -lt 2) {
            Start-Sleep -Seconds 3
        } elseif (-not $script:IperfFailShown) {
            $script:IperfFailShown = $true
            $errLine = ""
            if ($r -and $r.error) { $errLine = "$($r.error)" }
            else { $errLine = (($out -split "`n") | Where-Object { $_.Trim() } | Select-Object -First 1) }
            Say "  测速连接失败：$errLine"
        }
    }
    return $null
}

# 3. UDP/TCP 双向
Step 3 "UDP/TCP双向测速（约40秒）..."
function UdpLoss($r) {
    if (-not $r -or -not $r.end) { return $null }
    # 不同 iperf3 版本/方向字段位置不一：下行(-R)常在 sum_received 或 streams.udp，
    # 只看 end.sum 会把真测到的下行误报未测到。逐个候选找，包数为0的假结果跳过。
    $cands = @($r.end.sum, $r.end.sum_received)
    if ($r.end.streams) { foreach ($st in @($r.end.streams)) { $cands += $st.udp; $cands += $st.receiver } }
    foreach ($c in $cands) {
        if (-not $c) { continue }
        $pkts = $c.packets
        if (-not $pkts -or $pkts -le 0) { continue }
        if ($null -ne $c.lost_percent) { return [math]::Round($c.lost_percent, 2) }
        if ($null -ne $c.lost_packets) { return [math]::Round(100 * $c.lost_packets / $pkts, 2) }
    }
    return $null
}
function UdpMbps($r) {
    if (-not $r -or -not $r.end) { return $null }
    # UDP 实测到达速率取接收端 bits_per_second，不是 -b 限速设定值；拿不到标未测到不造数
    $cands = @($r.end.sum_received, $r.end.sum)
    if ($r.end.streams) { foreach ($st in @($r.end.streams)) { $cands += $st.receiver; $cands += $st.udp } }
    foreach ($c in $cands) {
        if (-not $c) { continue }
        if ($c.packets -and $c.packets -le 0) { continue }
        if ($c.bits_per_second -and $c.bits_per_second -gt 0) { return [math]::Round($c.bits_per_second / 1000000, 2) }
    }
    return $null
}
function Run-Udp($reverse) {
    # 下行UDP偶发整轮无结果，自动重试最多2轮；
    # 包长1200避免大包分片被各地网络丢弃误判。
    for ($attempt = 1; $attempt -le 2; $attempt++) {
        $argsList = @("-c", $VpsIp, "-p", $Port, "-u", "-b", "5M", "-l", "1200", "-t", "10")
        if ($reverse) { $argsList += "-R" }
        $udpRes = Run-Iperf $argsList
        $loss = UdpLoss $udpRes
        if ($null -ne $loss) {
            if ($reverse) { $script:UdpDownMbps = UdpMbps $udpRes } else { $script:UdpUpMbps = UdpMbps $udpRes }
            return $loss
        }
        if ($attempt -lt 2) {
            Say "  UDP$(if ($reverse) { '下行' } else { '上行' })未测到，自动重试..."
            Start-Sleep -Seconds 3
        }
    }
    return $null
}
$script:UdpUpMbps = $null; $script:UdpDownMbps = $null
$udpUpLoss = Run-Udp $false
Start-Sleep -Seconds 2; $udpDownLoss = Run-Udp $true

# 4. TCP 双向（与UDP合并显示）
# Windows 版 iperf3 不报发送端重传数，改读系统 TCP 计数器前后差值，实测真重传
$tcpStatsBefore = [System.Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetTcpIPv4Statistics()
Start-Sleep -Seconds 2; $tcpUp = Run-Iperf @("-c", $VpsIp, "-p", $Port, "-b", "10M", "-t", "10", "-O", "2")
$tcpStatsAfter = [System.Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetTcpIPv4Statistics()
$script:TcpUpRetransDelta = $tcpStatsAfter.SegmentsRetransmitted - $tcpStatsBefore.SegmentsRetransmitted
 Start-Sleep -Seconds 2; $tcpDown = Run-Iperf @("-c", $VpsIp, "-p", $Port, "-b", "10M", "-t", "10", "-O", "2", "-R")
function RetransRate($r) {
    if (-not $r) { return $null }
    $sent = $r.end.sum_sent; if (-not $sent) { return $null }
    # Windows 版 iperf3 不报发送端重传数，字段缺失时返回空，绝不拿 0 冒充
    if ($null -eq $sent.retransmits) { return $null }
    $pkts = [math]::Max(1, $sent.bytes / 1460)
    return [math]::Round(100 * $sent.retransmits / $pkts, 2)
}
function TcpMbps($r) {
    if (-not $r -or -not $r.end -or -not $r.end.sum_received) { return $null }
    if (-not $r.end.sum_received.bytes -or $r.end.sum_received.bytes -le 0) { return $null }
    if (-not $r.end.sum_received.bits_per_second -or $r.end.sum_received.bits_per_second -le 0) { return $null }
    return [math]::Round($r.end.sum_received.bits_per_second / 1000000, 1)
}
$tcpUpRe = RetransRate $tcpUp; $tcpDownRe = RetransRate $tcpDown
if ($null -eq $tcpUpRe -and $tcpUp -and $tcpUp.end.sum_sent.bytes -gt 0) {
    $estPkts = [math]::Max(1, $tcpUp.end.sum_sent.bytes / 1460)
    $tcpUpRe = [math]::Round(100 * $script:TcpUpRetransDelta / $estPkts, 2)
}
$tcpUpMbps = TcpMbps $tcpUp; $tcpDownMbps = TcpMbps $tcpDown
# 极低值复测一次防单次抖动误判（全国各地晚高峰/瞬时拥塞常见），取较好一次并明说
if ($null -ne $tcpDownMbps -and $tcpDownMbps -lt 1) {
    Say "  TCP下行异常低，复测一次确认..."
    Start-Sleep -Seconds 2; $tcpDown2 = Run-Iperf @("-c", $VpsIp, "-p", $Port, "-b", "10M", "-t", "10", "-O", "2", "-R")
    $m2 = TcpMbps $tcpDown2; if ($null -ne $m2 -and $m2 -gt $tcpDownMbps) { $tcpDown = $tcpDown2; $tcpDownMbps = $m2; $tcpDownRe = RetransRate $tcpDown }
}
if ($null -ne $tcpUpMbps -and $tcpUpMbps -lt 1) {
    Say "  TCP上行异常低，复测一次确认..."
    Start-Sleep -Seconds 2; $tcpUp2 = Run-Iperf @("-c", $VpsIp, "-p", $Port, "-b", "10M", "-t", "10", "-O", "2")
    $m2 = TcpMbps $tcpUp2; if ($null -ne $m2 -and $m2 -gt $tcpUpMbps) { $tcpUp = $tcpUp2; $tcpUpMbps = $m2 }
}
function FmtVal($v, $unit) { if ($null -eq $v) { "未测到" } else { "$v$unit" } }
SaySeg @(@("  UDP速率 上行","White"),@((FmtVal $script:UdpUpMbps " Mbps"),(GoodColor $script:UdpUpMbps 4.5 3)),@(" 下行","White"),@((FmtVal $script:UdpDownMbps " Mbps"),(GoodColor $script:UdpDownMbps 4.5 3)),@(" · UDP丢包 上行","White"),@((FmtVal $udpUpLoss "%"),(BadColor $udpUpLoss 1 5)),@(" 下行","White"),@((FmtVal $udpDownLoss "%"),(BadColor $udpDownLoss 1 5)),@("（限速5M，UDP丢包越小越好，速率接近5M说明跑得满）","White"))
SaySeg @(@("  TCP速率 上行","White"),@((FmtVal $tcpUpMbps " Mbps"),(GoodColor $tcpUpMbps 8 5)),@(" 下行","White"),@((FmtVal $tcpDownMbps " Mbps"),(GoodColor $tcpDownMbps 8 5)),@(" · TCP重传 上行","White"),@((FmtVal $tcpUpRe "%"),(BadColor $tcpUpRe 1 5)),@("/下行","White"),@((FmtVal $tcpDownRe "%"),(BadColor $tcpDownRe 1 5)),@("（限速10M，TCP丢包看重传，越小越好，速率接近10M说明跑得满）","White"))

# 其他项测完再取回程结果：这时 VPS 早测完了，基本秒回；原连接断了就重连取
if ($script:HitsPending -and -not $script:ReturnHitsByIsp -and $ReturnHits -lt 0 -and -not $script:ReturnHitsUnknown) {
    $reply = Read-HitsReply $triggerTcp 30
    if (-not (Apply-HitsReply $reply)) {
        if ($triggerTcp) { $triggerTcp.Close(); $triggerTcp = $null }
        for ($retryN = 1; $retryN -le 4 -and -not $script:ReturnHitsByIsp -and $ReturnHits -lt 0 -and -not $script:ReturnHitsUnknown; $retryN++) {
            try {
                $retryTcp = New-Object System.Net.Sockets.TcpClient
                $iar = $retryTcp.BeginConnect($VpsIp, $HitsPort, $null, $null)
                if ($iar.AsyncWaitHandle.WaitOne(3000) -and $retryTcp.Connected) {
                    $rs = $retryTcp.GetStream(); $hello = [System.Text.Encoding]::ASCII.GetBytes("HITS`n")
                    $rs.Write($hello, 0, $hello.Length)
                    $reply = Read-HitsReply $retryTcp 20
                    $null = Apply-HitsReply $reply
                }
                $retryTcp.Close()
            } catch { }
        }
    }
    if ($script:ReturnHitsByIsp) {
        if ($script:ReturnHitsByIsp.ContainsKey($Isp)) { $ReturnHits = $script:ReturnHitsByIsp[$Isp] }
        else { $ReturnHits = ($script:ReturnHitsByIsp.Values | Measure-Object -Maximum).Maximum }
    }
    if ($ReturnHits -lt 0) {
        $script:ReturnHitsUnknown = $true
        Say "  回程未测到（跳点隐藏，不扣分）"
    }
}
if ($triggerTcp) { $triggerTcp.Close(); $triggerTcp = $null }

# 结论
Say ""
# 任一项没测到 = 未测完，不评分，失败项标未测到，绝不拿空值给分
$worstUdp = @($udpUpLoss, $udpDownLoss) | Where-Object { $null -ne $_ } | Measure-Object -Maximum | Select-Object -ExpandProperty Maximum
$incomplete = (-not $routeKnown -or $null -eq $udpUpLoss -or $null -eq $udpDownLoss -or $null -eq $tcpUpMbps -or $null -eq $tcpDownMbps)
$score = 0; $reasons = @()
if ($incomplete) {
    if (-not $routeKnown) { $reasons += "去程未测到（不计分）" }
    elseif ($premium) { $reasons += "去程进 $premiumName" }
    else { $reasons += "去程未见 $premiumName" }
    if ($ReturnHits -lt 0) { $reasons += "回程未测到（跳点隐藏，不扣分）" }
    else { $reasons += "回程 $premiumName 命中 $ReturnHits/3" }
    $reasons += "UDP 速率（上行 $(FmtVal $script:UdpUpMbps ' Mbps')、下行 $(FmtVal $script:UdpDownMbps ' Mbps')）· UDP丢包率（上行$(FmtVal $udpUpLoss '%') 下行$(FmtVal $udpDownLoss '%')）$(if ($null -eq $udpUpLoss -or $null -eq $udpDownLoss) { '（未测到，不计分）' })"
    $reasons += "TCP 传输速率（上行 $(FmtVal $tcpUpMbps ' Mbps')、下行 $(FmtVal $tcpDownMbps ' Mbps')）· TCP重传 上行$(FmtVal $tcpUpRe '%')/下行$(FmtVal $tcpDownRe '%')（TCP丢包看重传）$(if ($null -eq $tcpUpMbps -or $null -eq $tcpDownMbps) { '（未测到，不计分）' })"
} else {
if ($premium) { $score += 2; $reasons += "去程进 $premiumName（+2分）" } else { $reasons += "去程未见 $premiumName（0分，扣2分）" }
if ($ReturnHits -ge 0) {
    if ($ReturnHits -ge 2) { $score += 2; $reasons += "回程 $premiumName 命中 $ReturnHits/3（+2分）" }
    elseif ($ReturnHits -ge 1) { $score += 1; $reasons += "回程 $premiumName 命中仅 $ReturnHits/3（混合池抽签）（+1分，扣1分）" }
    else { $reasons += "回程 0/3 未进 $premiumName（0分，扣2分）" }
} else { $reasons += "回程未测到（跳点隐藏，不扣分）" }
if ($null -ne $worstUdp) {
    if ($worstUdp -le 1) { $score += 3; $reasons += "UDP 速率（上行 $(FmtVal $script:UdpUpMbps ' Mbps')、下行 $(FmtVal $script:UdpDownMbps ' Mbps')）· UDP丢包率（实测上行$udpUpLoss% 下行$udpDownLoss%）（+3分）" }
    elseif ($worstUdp -le 5) { $score += 1; $reasons += "UDP 速率（上行 $(FmtVal $script:UdpUpMbps ' Mbps')、下行 $(FmtVal $script:UdpDownMbps ' Mbps')）· UDP丢包率（实测上行$udpUpLoss% 下行$udpDownLoss%）（+1分，扣2分）" }
    else { $reasons += "UDP 速率（上行 $(FmtVal $script:UdpUpMbps ' Mbps')、下行 $(FmtVal $script:UdpDownMbps ' Mbps')）· UDP丢包率（实测上行$udpUpLoss% 下行$udpDownLoss%）（0分，扣3分）" }
}
if ($null -ne $tcpUpMbps -and $null -ne $tcpDownMbps) {
    $reOk = (($null -eq $tcpUpRe -or $tcpUpRe -le 1) -and ($null -eq $tcpDownRe -or $tcpDownRe -le 1))
    $reBad = (($null -ne $tcpUpRe -and $tcpUpRe -gt 5) -or ($null -ne $tcpDownRe -and $tcpDownRe -gt 5))
    $tcpReText = "TCP重传 上行$(FmtVal $tcpUpRe '%')/下行$(FmtVal $tcpDownRe '%')（限速10M，TCP丢包看重传，越小越好，速率接近10M说明跑得满）"
    if ($reOk -and $tcpUpMbps -ge 8 -and $tcpDownMbps -ge 8) {
        $score += 2; $reasons += "TCP 传输速率（上行 $tcpUpMbps Mbps、下行 $tcpDownMbps Mbps）· $tcpReText（+2分）"
    } elseif (-not $reBad -and $tcpUpMbps -ge 5 -and $tcpDownMbps -ge 5) {
        $reWhy = if (-not $reOk) { "，TCP重传超过1%扣1分" } else { "，TCP速率未到8Mbps扣1分" }
        $score += 1; $reasons += "TCP 传输速率（上行 $tcpUpMbps Mbps、下行 $tcpDownMbps Mbps）· $tcpReText$reWhy（+1分，扣1分）"
    } else {
        $reWhy = if ($reBad) { "，TCP重传超过5%扣光" } else { "，TCP速率低于5Mbps扣光" }
        $reasons += "TCP 传输速率（上行 $tcpUpMbps Mbps、下行 $tcpDownMbps Mbps）· $tcpReText$reWhy（0分，扣2分）"
    }
}
}
$hour = (Get-Date).Hour
$evening = ($hour -ge 19 -and $hour -lt 23)
$periodName = if ($evening) { "晚高峰" } elseif ($hour -ge 23 -or $hour -lt 6) { "深夜" } else { "平常时段" }
if ($incomplete) { $verdict = "未测完" }
elseif ($score -ge 7) { $verdict = "适合" }
elseif ($score -ge 4) { $verdict = "勉强" }
else { $verdict = "不适合" }


# ---------- 在线率估算（参考区间，非官方） ----------
# 依据：干净日实测基础扣约21-24分钟（台账观察，属猜想成分，故只给区间）；
# UDP丢包伤隧道/心跳、TCP速率打折与重传伤同步、精品未命中伤去程/回程，
# 按档位加扣分钟；ping只作小修正。非晚高峰测得偏乐观，区间放宽并下调。
$dedLo = 21; $dedHi = 24
if ($null -ne $worstUdp) {
    if ($worstUdp -le 1) { $dedHi += 3 }
    elseif ($worstUdp -le 5) { $dedLo += 5; $dedHi += 15 }
    elseif ($worstUdp -le 10) { $dedLo += 15; $dedHi += 35 }
    elseif ($worstUdp -le 30) { $dedLo += 40; $dedHi += 90 }
    else { $dedLo += 90; $dedHi += 200 }
}
if ($null -ne $tcpUpMbps -and $null -ne $tcpDownMbps) {
    $minTcp = [math]::Min($tcpUpMbps, $tcpDownMbps)
    if ($minTcp -lt 5) { $dedLo += 15; $dedHi += 40 }
    elseif ($minTcp -lt 8) { $dedLo += 3; $dedHi += 10 }
    $worstRe = @($tcpUpRe, $tcpDownRe) | Where-Object { $null -ne $_ } | Measure-Object -Maximum | Select-Object -ExpandProperty Maximum
    if ($null -ne $worstRe -and $worstRe -gt 5) { $dedLo += 15; $dedHi += 40 }
    elseif ($null -ne $worstRe -and $worstRe -gt 1) { $dedLo += 3; $dedHi += 12 }
}
if (-not $premium) { $dedLo += 10; $dedHi += 25 }
if ($ReturnHits -eq 0) { $dedLo += 5; $dedHi += 15 }
elseif ($ReturnHits -eq 1) { $dedLo += 3; $dedHi += 8 }
if ($null -ne $pingAvg -and $pingAvg -gt 250) { $dedLo += 5; $dedHi += 12 }
elseif ($null -ne $pingAvg -and $pingAvg -gt 200) { $dedLo += 2; $dedHi += 6 }
if (-not $evening) { $dedHi += 15 }  # 非晚高峰偏乐观，下限放宽
$rateHi = [math]::Round(100 - $dedLo / 14.4, 2)
$rateLo = [math]::Round(100 - $dedHi / 14.4, 2)
if ($rateLo -lt 0) { $rateLo = 0 }
# 时段感知：非晚高峰保留适合结论，标注待晚高峰复测
$verdictShow = $verdict
if (-not $evening -and $verdict -eq "适合") { $verdictShow = "适合（非晚高峰，待复测）" }

Say "================================================"
if ($incomplete) {
    SaySeg @(@("脚本评分：","White"),@("未测完，不评分","Red"),@("（$periodName）","White"))
    Say "未测完：确认VPS端在运行、安全组放行TCP+UDP $Port（来源 0.0.0.0/0）后重测。"
} else {
    SaySeg @(@("脚本评分：","White"),@("$verdictShow $score/9",(GoodColor $score 7 4)),@("（$periodName）                 预计在线率约 ","White"),@("$rateLo-$rateHi",(GoodColor $rateLo 97.5 95)),@("（估算值）","White"))
    if (-not $evening) { Say "非晚高峰，估算偏乐观，晚高峰必复测。" }
}
foreach ($r in $reasons) {
    if ($r -match '^(.*)（(\+\d+分|0分)(?:，(扣\d+分))?）$') {
        $segs = @(,@("· $($Matches[1])（","White"))
        $segs += ,@($Matches[2], $(if ($Matches[2] -eq "0分") { "Red" } else { "Green" }))
        if ($Matches[3]) { $segs += ,@("，","White"); $segs += ,@($Matches[3], $(if ($Matches[2] -eq "0分") { "Red" } else { "Yellow" })) }
        $segs += ,@("）","White")
        SaySeg $segs
    } else { Say "· $r" }
}
Say "================================================"
} finally {
    $removeTool = $false
    if ($script:ToolCached -and -not $script:ToolChoiceAsked) {
        $script:ToolChoiceAsked = $true
        $choice = Read-Host "工具去留？1) 保留工具并停止（下次免下载，回车默认） 2) 删除工具并停止"
        if ($choice -eq "2") { $removeTool = $true }
    }
    Cleanup $removeTool
}
