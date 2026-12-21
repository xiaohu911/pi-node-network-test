# Pi节点VPS线路测试 - 本地端（Windows PowerShell，免安装）
# 用法：打开 PowerShell，粘贴运行本脚本，按中文提示一步步来。
# 免安装：iperf3 绿色版自动下载到临时目录，测完自动删除；不改设置、不装自启。
param(
    [string]$VpsIp = "",
    [int]$Port = 15201,
    [int]$ReturnHits = -1,   # 回程命中数 0-5，-1 表示未测
    [string]$Isp = "",       # 联通/电信/移动，留空自动识别
    [string]$Region = ""     # 省市，留空自动识别（不再手动问）
)
$ErrorActionPreference = "Continue"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$script:TmpDir = $null
$script:RouteAdded = $false
$script:RouteVpsIp = ""

function Say($t) { Write-Host $t }
function Step($n, $t) { Write-Host "[$n] $t" -ForegroundColor Cyan }
function Cleanup {
    if ($script:RouteAdded -and $script:RouteVpsIp) {
        route delete $script:RouteVpsIp 2>$null | Out-Null
        $script:RouteAdded = $false
        
    }
    if ($script:TmpDir -and (Test-Path $script:TmpDir)) {
        Remove-Item -Recurse -Force $script:TmpDir -ErrorAction SilentlyContinue
        
    }
}

Say "Pi节点VPS线路测试 · 本地端（免安装，测完自动清理）"
Say "前提：VPS端已运行测试脚本。"

function Test-Ipv4($ip) {
    if ($ip -notmatch "^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$") { return $false }
    foreach ($o in $Matches[1..4]) { if ([int]$o -gt 255) { return $false } }
    return $true
}
while (-not (Test-Ipv4 $VpsIp)) {
    if ($VpsIp) { Say "VPS 公网 IP 格式不对：$VpsIp，请重新输入（例：1.2.3.4）。" }
    $VpsIp = Read-Host "请输入 VPS 的公网 IP 地址（商家面板里看，手动填）"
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
            $gw = $null
            $cfgs = Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway -and $_.NetAdapter.Status -eq "Up" -and $_.InterfaceAlias -notmatch "TAP|OpenVPN|WireGuard|Wintun|TUN|sing|mihomo|clash|v2ray|Tailscale|Meta|Virtual|Hyper-V|Loopback" }
            foreach ($c in $cfgs) { $gw = $c.IPv4DefaultGateway.NextHop; if ($gw) { break } }
            if (-not $isAdmin) {
                Say "需管理员PowerShell重跑；"
                if ($gw) { Say "或手动执行：route add $VpsIp mask 255.255.255.255 $gw （测完 route delete $VpsIp）" }
                Say "本次不加，成绩可能不准。"
            } elseif (-not $gw) {
                Say "没找到网关，加不了直连，请关代理再测。"
            } else {
                route add $VpsIp mask 255.255.255.255 $gw 2>$null | Out-Null
                if ($LASTEXITCODE -eq 0) {
                    $script:RouteAdded = $true; $script:RouteVpsIp = $VpsIp
                    Say "已加临时直连（网关 $gw），测完自动删。"
                } else {
                    Say "加直连失败，请关代理再测。"
                }
            }
        } else {
            Say "不加直连，成绩可能不准。"
        }
    }
} catch { }

# ---------- 第 0 步：运营商/地区/公网检测 ----------
Step 0 "自动识别运营商与地区"
$exitIp = $null; $detectedIsp = ""; $detectedRegion = ""; $exitReliable = $false
try {
    $info = Invoke-RestMethod -Uri "http://ip-api.com/json/?lang=zh-CN" -TimeoutSec 8
    if ($info.status -eq "success") {
        $exitIp = $info.query
        $blob = "$($info.isp) $($info.org) $($info.as)"
        if ($blob -match "Unicom|China169|联通") { $detectedIsp = "联通" }
        elseif ($blob -match "Telecom|Chinanet|电信") { $detectedIsp = "电信" }
        elseif ($blob -match "Mobile|CMCC|移动") { $detectedIsp = "移动" }
        if ($info.countryCode -eq "CN") { $detectedRegion = "$($info.regionName) $($info.city)".Trim(); $exitReliable = $true }
        else { Say "出口在$($info.country)，可能开着代理，成绩不准。" }
    }
} catch { }

if (-not $Isp) { $Isp = $detectedIsp }
if (-not $Isp) {
    $sel = Read-Host "你家宽带是哪家？1=联通 2=电信 3=移动 4=其他"
    $Isp = switch ($sel) { "1" {"联通"} "2" {"电信"} "3" {"移动"} default {"其他"} }
}
if (-not $Region) { $Region = $detectedRegion }
if (-not $Region) { $Region = "本地" }  # 自动定位不到就不问，运营商从出口/路由判
# 按运营商定精品段标准
$premiumName, $premiumPat = switch ($Isp) {
    "联通" { "联通 9929", "218\.105\." }
    "电信" { "电信 CN2", "59\.43\." }
    "移动" { "移动 CMIN2", "223\.120\." }
    default { "精品段（9929/CN2/CMIN2）", "218\.105\.|59\.43\.|223\.120\." }
}
Say "  $Region $Isp · 标准 $premiumName"

# ---------- 免安装：自动下载 iperf3 绿色版到临时目录 ----------
$Iperf3 = $null
$existing = Get-Command iperf3 -ErrorAction SilentlyContinue
if ($existing) {
    $Iperf3 = $existing.Source
    
} else {
    Say "下载iperf3..."
    try {
        $script:TmpDir = Join-Path $env:TEMP ("vps-line-test-" + [guid]::NewGuid().ToString("N").Substring(0,8))
        New-Item -ItemType Directory -Force $script:TmpDir | Out-Null
        $zip = Join-Path $script:TmpDir "iperf3.zip"
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -Uri "https://iperf.fr/download/windows/iperf-3.1.3-win64.zip" -OutFile $zip -TimeoutSec 60 -UseBasicParsing
        Expand-Archive -Path $zip -DestinationPath $script:TmpDir -Force
        $exe = Get-ChildItem -Recurse $script:TmpDir -Filter iperf3.exe | Select-Object -First 1
        if ($exe) { $Iperf3 = $exe.FullName }
    } catch { Say "自动下载失败：$($_.Exception.Message)" }
    if (-not $Iperf3) {
        Say "下载iperf3失败，检查网络后重试。"
        Cleanup; exit 1
    }
}

try {
# 1. ping（参考）
Step 1 "ping 参考延迟"
$pingAvg = $null
$ping = Test-Connection -ComputerName $VpsIp -Count 10 -ErrorAction SilentlyContinue
if ($ping) {
    $avg = [math]::Round(($ping | Measure-Object ResponseTime -Average).Average); $pingAvg = $avg
    $loss = 100 - $ping.Count * 10
    Say "  平均 ${avg}ms，丢包 ${loss}%（仅参考）"
} else {
    Say "  ping不通（可能禁ping），继续。"
}

# 2. 去程路由（按运营商判精品段）
Step 2 "去程路由（判 $premiumName，约30秒）"
$trace = tracert -d -w 1500 -h 20 $VpsIp 2>$null | Out-String
$premium = ($trace -match $premiumPat)
if ($premium) { Say "  命中 $premiumName" }
else {
    Say "  未见 $premiumName（普通骨干）"
    if ($Isp -ne "其他" -and $trace -match "218\.105\.|59\.43\.|223\.120\.") {
        Say "  路上是别家精品段，对$Isp不算数。"
    }
    
}

function Run-Iperf($argsList) {
    # iperf3 服务端一次只接一项测试，上一项没释放干净时下一项会撞忙碌；
    # 自动等几秒重试，最多 3 次，不用用户手动重跑整套。
    for ($try = 1; $try -le 3; $try++) {
        $out = & $Iperf3 @argsList -J 2>$null | Out-String
        $r = $null
        try { $r = $out | ConvertFrom-Json } catch { }
        if ($r -and $r.end -and -not $r.error) { return $r }
        if ($try -lt 3) {
            Say "  没测到，3秒后重试..."
            Start-Sleep -Seconds 3
        } elseif ($r -and $r.error) {
            Say "  测不到：$($r.error)"
        }
    }
    return $null
}

# 3. UDP 双向
Step 3 "UDP丢包（5Mbps×10秒）上行..."
$udpUp = Run-Iperf @("-c", $VpsIp, "-p", $Port, "-u", "-b", "5M", "-t", "10")
Say "  下行..."
$udpDown = Run-Iperf @("-c", $VpsIp, "-p", $Port, "-u", "-b", "5M", "-t", "10", "-R")
$udpUpLoss = $null; $udpDownLoss = $null
if ($udpUp -and $null -ne $udpUp.end.sum.lost_percent) { $udpUpLoss = [math]::Round($udpUp.end.sum.lost_percent, 2); Say "  UDP 上行丢包：$udpUpLoss%" }
if ($udpDown -and $null -ne $udpDown.end.sum.lost_percent) { $udpDownLoss = [math]::Round($udpDown.end.sum.lost_percent, 2); Say "  UDP 下行丢包：$udpDownLoss%" }
if ($null -eq $udpUpLoss -and $null -eq $udpDownLoss) {
    Say "  UDP测不通：确认VPS端在运行、安全组放行UDP $Port。"
}

# 4. TCP 双向
Step 4 "TCP速率/重传（10Mbps×10秒）上行..."
# Windows 版 iperf3 不报发送端重传数，改读系统 TCP 计数器前后差值，实测真重传
$tcpStatsBefore = [System.Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetTcpIPv4Statistics()
$tcpUp = Run-Iperf @("-c", $VpsIp, "-p", $Port, "-b", "10M", "-t", "10")
$tcpStatsAfter = [System.Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetTcpIPv4Statistics()
$script:TcpUpRetransDelta = $tcpStatsAfter.SegmentsRetransmitted - $tcpStatsBefore.SegmentsRetransmitted
Say "  下行..."
$tcpDown = Run-Iperf @("-c", $VpsIp, "-p", $Port, "-b", "10M", "-t", "10", "-R")
function RetransRate($r) {
    if (-not $r) { return $null }
    $sent = $r.end.sum_sent; if (-not $sent) { return $null }
    # Windows 版 iperf3 不报发送端重传数，字段缺失时返回空，绝不拿 0 冒充
    if ($null -eq $sent.retransmits) { return $null }
    $pkts = [math]::Max(1, $sent.bytes / 1460)
    return [math]::Round(100 * $sent.retransmits / $pkts, 2)
}
function TcpMbps($r) {
    if (-not $r -or -not $r.end.sum_received) { return $null }
    return [math]::Round($r.end.sum_received.bits_per_second / 1000000, 1)
}
$tcpUpRe = RetransRate $tcpUp; $tcpDownRe = RetransRate $tcpDown
if ($null -eq $tcpUpRe -and $tcpUp -and $tcpUp.end.sum_sent.bytes -gt 0) {
    $estPkts = [math]::Max(1, $tcpUp.end.sum_sent.bytes / 1460)
    $tcpUpRe = [math]::Round(100 * $script:TcpUpRetransDelta / $estPkts, 2)
}
$tcpUpMbps = TcpMbps $tcpUp; $tcpDownMbps = TcpMbps $tcpDown
if ($null -ne $tcpUpMbps) {
    if ($null -ne $tcpUpRe) { Say "  TCP上行 $tcpUpMbps Mbps，重传约$tcpUpRe%（实测$script:TcpUpRetransDelta段）" }
    else { Say "  TCP上行 $tcpUpMbps Mbps" }
}
if ($null -ne $tcpDownMbps) {
    if ($null -ne $tcpDownRe) { Say "  TCP下行 $tcpDownMbps Mbps，重传约$tcpDownRe%" }
    else { Say "  TCP下行 $tcpDownMbps Mbps" }
}

# 回程命中：未传参则向导里问
if ($ReturnHits -lt 0) {
    $rh = Read-Host "回程命中数（VPS端窗口看，0-5，没测回车）"
    if ($rh -match "^[0-5]$") { $ReturnHits = [int]$rh }
}

# 5. 判读
Step 5 "结论"
$score = 0; $reasons = @()
if ($premium) { $score += 2; $reasons += "去程进 $premiumName" } else { $reasons += "去程未见 $premiumName" }
if ($ReturnHits -ge 0) {
    if ($ReturnHits -ge 3) { $score += 2; $reasons += "回程 $premiumName 命中 $ReturnHits/5" }
    elseif ($ReturnHits -ge 1) { $score += 1; $reasons += "回程 $premiumName 命中仅 $ReturnHits/5（混合池抽签）" }
    else { $reasons += "回程 0/5 未进 $premiumName" }
} else { $reasons += "回程未测（VPS 端脚本里可测）" }
$worstUdp = @($udpUpLoss, $udpDownLoss) | Where-Object { $null -ne $_ } | Measure-Object -Maximum | Select-Object -ExpandProperty Maximum
if ($null -ne $worstUdp) {
    if ($worstUdp -le 1) { $score += 3; $reasons += "UDP 双向丢包均 ≤1%（实测上行$udpUpLoss% 下行$udpDownLoss%）" }
    elseif ($worstUdp -le 5) { $score += 1; $reasons += "UDP 丢包偏高（实测上行$udpUpLoss% 下行$udpDownLoss%）" }
    else { $reasons += "UDP 丢包太高（实测上行$udpUpLoss% 下行$udpDownLoss%）" }
}
if ($null -ne $tcpUpMbps -and $null -ne $tcpDownMbps) {
    $reOk = (($null -eq $tcpUpRe -or $tcpUpRe -le 1) -and ($null -eq $tcpDownRe -or $tcpDownRe -le 1))
    $reBad = (($null -ne $tcpUpRe -and $tcpUpRe -gt 5) -or ($null -ne $tcpDownRe -and $tcpDownRe -gt 5))
    if ($reOk -and $tcpUpMbps -ge 8 -and $tcpDownMbps -ge 8) {
        $score += 2; $reasons += "TCP 双向速率达成（上行 $tcpUpMbps Mbps、下行 $tcpDownMbps Mbps，目标 10 Mbps）"
    } elseif (-not $reBad -and $tcpUpMbps -ge 5 -and $tcpDownMbps -ge 5) {
        $score += 1; $reasons += "TCP 速率打折（上行 $tcpUpMbps Mbps、下行 $tcpDownMbps Mbps，目标 10 Mbps）"
    } else {
        $reasons += "TCP 速率太低或重传太高（上行 $tcpUpMbps Mbps、下行 $tcpDownMbps Mbps）"
    }
}
$hour = (Get-Date).Hour
$evening = ($hour -ge 19 -and $hour -lt 23)
$periodName = if ($evening) { "晚高峰" } elseif ($hour -ge 23 -or $hour -lt 6) { "深夜" } else { "平常时段" }
# UDP/TCP 任一方向没测到 = 没测完（多半防火墙没放行），不许给适合/勉强/不适合结论
$incomplete = ($null -eq $udpUpLoss -or $null -eq $udpDownLoss -or $null -eq $tcpUpMbps -or $null -eq $tcpDownMbps)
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
elseif ($ReturnHits -ge 1 -and $ReturnHits -lt 3) { $dedLo += 3; $dedHi += 8 }
if ($null -ne $pingAvg -and $pingAvg -gt 250) { $dedLo += 5; $dedHi += 12 }
elseif ($null -ne $pingAvg -and $pingAvg -gt 200) { $dedLo += 2; $dedHi += 6 }
if (-not $evening) { $dedHi += 15 }  # 非晚高峰偏乐观，下限放宽
$rateHi = [math]::Round(100 - $dedLo / 14.4, 2)
$rateLo = [math]::Round(100 - $dedHi / 14.4, 2)
if ($rateLo -lt 0) { $rateLo = 0 }
# 时段感知：非晚高峰不给满格结论，适合降为勉强（待晚高峰复测）
$verdictShow = $verdict
if (-not $evening -and $verdict -eq "适合") { $verdictShow = "勉强（非晚高峰，待复测）" }

Say "================================================"
Say "结论：$verdictShow $score/9（$periodName）· $Region $Isp -> $VpsIp"
if ($incomplete) {
    Say "未测完：确认VPS端在运行、安全组放行TCP+UDP $Port后重测。"
} else {
    Say "预计昨日在线率：约 $rateLo-$rateHi（估算，非官方）"
    if (-not $evening) { Say "非晚高峰，估算偏乐观，晚高峰必复测。" }
}
foreach ($r in $reasons) { Say "· $r" }
if (-not $incomplete) {
    if ($verdict -eq "适合") { Say "下一步：可用，先月付看晚高峰稳定性。" }
    elseif ($verdict -eq "勉强") { Say "下一步：晚高峰复测，或换区/换IP段抽签。" }
    else { Say "下一步：不建议，换区/换IP段/换商家重测。" }
    Say "贴回群里："
    Say "地区运营商：$Region $Isp"
    Say "脚本评分：$verdictShow $score/9（$periodName）预计在线率约 $rateLo-$rateHi"
    Say "第二天真实在线率："
}
Say "测完回VPS端按Ctrl+C清理。"
Say "================================================"
} finally {
    Cleanup
}
