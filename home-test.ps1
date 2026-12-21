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
function Step($n, $t) {
    Write-Host ""
    Write-Host "【第 $n 步】$t" -ForegroundColor Cyan
    Write-Host "------------------------------------------------"
}
function Cleanup {
    if ($script:RouteAdded -and $script:RouteVpsIp) {
        route delete $script:RouteVpsIp 2>$null | Out-Null
        $script:RouteAdded = $false
        Say "已删除临时直连路由，恢复原样。"
    }
    if ($script:TmpDir -and (Test-Path $script:TmpDir)) {
        Remove-Item -Recurse -Force $script:TmpDir -ErrorAction SilentlyContinue
        Say "已删除临时下载的 iperf3，不留文件。"
    }
}

Say ""
Say "================================================"
Say "        Pi 节点 VPS 线路测试 · 本地端"
Say "                （免安装）"
Say "================================================"
Say ""
Say "  本脚本只做只读测试，不改你的设置。"
Say "  开代理时可选择临时直连，测完自动恢复。"
Say ""
Say "  测试内容："
Say "    0  自动识别运营商和地区"
Say "       不问省市、不查公网，没有公网一样测"
Say "    1  ping 参考延迟（只参考，不作判据）"
Say "    2  去程路由：看有没有进对应精品段"
Say "    3  UDP 双向真丢包"
Say "    4  TCP 双向速率和重传率"
Say "    5  结论：适合 / 勉强 / 不适合"
Say "       附预计昨日在线率区间（估算参考）"
Say ""
Say "  iperf3 绿色版自动下载到临时目录，"
Say "  测完自动删除，不留文件。"
Say ""
Say "  前提：VPS 端已运行测试脚本"
Say "        （Linux 或 Windows 版均可）"
Say "------------------------------------------------"
Say ""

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
        Say "检测到去 VPS 的流量走隧道网卡（$iface），你可能开着代理/VPN 全隧道。"
        Say "这样测的是隧道里的路，不是宽带直连，成绩不准。"
        Say "可以给这台 VPS 加一条临时直连路由绕过代理，测完脚本自动删除恢复。"
        Say "注意：若这台 VPS 是正在跑节点的现役中转机，加直连可能晃动 frpc/hy2 连接，请确认后再加。"
        $ans = Read-Host "加临时直连测吗？Y=加（推荐） N=不加，直接回车=加"
        if ($ans -notmatch "^[Nn]") {
            $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
            $gw = $null
            $cfgs = Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway -and $_.NetAdapter.Status -eq "Up" -and $_.InterfaceAlias -notmatch "TAP|OpenVPN|WireGuard|Wintun|TUN|sing|mihomo|clash|v2ray|Tailscale|Meta|Virtual|Hyper-V|Loopback" }
            foreach ($c in $cfgs) { $gw = $c.IPv4DefaultGateway.NextHop; if ($gw) { break } }
            if (-not $isAdmin) {
                Say "加路由需要管理员权限：请右键 PowerShell 选以管理员身份运行再跑本脚本；"
                if ($gw) { Say "或手动执行：route add $VpsIp mask 255.255.255.255 $gw （测完 route delete $VpsIp）" }
                Say "本次先不加直连，成绩可能不准。"
            } elseif (-not $gw) {
                Say "没找到物理网卡网关，加不了直连。请先关代理再测，或手动加静态路由。"
            } else {
                route add $VpsIp mask 255.255.255.255 $gw 2>$null | Out-Null
                if ($LASTEXITCODE -eq 0) {
                    $script:RouteAdded = $true; $script:RouteVpsIp = $VpsIp
                    Say "已加临时直连：$VpsIp 经网关 $gw 直连，测完自动删除恢复。"
                } else {
                    Say "加直连失败（可能已有同名路由）。请先关代理再测，或手动检查 route print。"
                }
            }
        } else {
            Say "不加直连，照常测。提醒：开着代理成绩可能不准，建议关代理复测。"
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
        else { Say "出口 IP 显示在 $($info.country)（可能开了代理/VPN）。请先关代理再测，否则结果不准。" }
    }
} catch { Say "自动识别出口信息失败，改手动填写（不影响测试）。" }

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
Say "  运营商：$Isp（精品段标准：$premiumName）"
Say "  地区：$Region"
if ($exitIp) { Say "  宽带出口 IP：$exitIp" }

# ---------- 免安装：自动下载 iperf3 绿色版到临时目录 ----------
$Iperf3 = $null
$existing = Get-Command iperf3 -ErrorAction SilentlyContinue
if ($existing) {
    $Iperf3 = $existing.Source
    Say "本机已有 iperf3，直接用（测完不动它）。"
} else {
    Say "正在自动下载 iperf3 绿色版到临时目录（免安装，测完自动删除）..."
    try {
        $script:TmpDir = Join-Path $env:TEMP ("vps-line-test-" + [guid]::NewGuid().ToString("N").Substring(0,8))
        New-Item -ItemType Directory -Force $script:TmpDir | Out-Null
        $zip = Join-Path $script:TmpDir "iperf3.zip"
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -Uri "https://iperf.fr/download/windows/iperf-3.1.3-win64.zip" -OutFile $zip -TimeoutSec 60 -UseBasicParsing
        Expand-Archive -Path $zip -DestinationPath $script:TmpDir -Force
        $exe = Get-ChildItem -Recurse $script:TmpDir -Filter iperf3.exe | Select-Object -First 1
        if ($exe) { $Iperf3 = $exe.FullName; Say "iperf3 绿色版就绪。" }
    } catch { Say "自动下载失败：$($_.Exception.Message)" }
    if (-not $Iperf3) {
        Say "下载不到 iperf3，UDP/TCP 实测做不了。请检查网络后重试，或手动下载"
        Say "https://iperf.fr/iperf-download.php 的 Windows 版放到脚本同目录再运行。"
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
    Say "  ping 平均 ${avg}ms，丢包 ${loss}%"
    Say "  （只参考，ping 好看不代表线路适合）"
} else {
    Say "  ping 不通。可能 VPS 禁 ping，"
    Say "  不代表线路坏，继续往下测。"
}

# 2. 去程路由（按运营商判精品段）
Step 2 "去程路由（本地 -> VPS，按 $Isp 标准判 $premiumName）"
Say "  正在追踪路由，约 30 秒，请稍等..."
$trace = tracert -d -w 1500 -h 20 $VpsIp 2>$null | Out-String
$premium = ($trace -match $premiumPat)
if ($premium) { Say "  结果：去程命中 $premiumName" }
else {
    Say "  结果：去程未见 $premiumName（普通骨干）。"
    if ($Isp -ne "其他" -and $trace -match "218\.105\.|59\.43\.|223\.120\.") {
        Say "注意：路上见到的是别家精品段，对你家 $Isp 不算数，别被商家宣传带偏。"
    }
    Say "单次追踪可能漏看，以 UDP/TCP 实测为准。"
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
            Say "  这一项没测到（服务端忙或连接被拒），等 3 秒自动重试（第 $($try + 1) 次）..."
            Start-Sleep -Seconds 3
        } elseif ($r -and $r.error) {
            Say "  这一项测不到，iperf3 报错：$($r.error)"
        }
    }
    return $null
}

# 3. UDP 双向
Step 3 "UDP 双向真丢包（5Mbps，每向 10 秒）"
Say "  测上行（本地 -> VPS）..."
$udpUp = Run-Iperf @("-c", $VpsIp, "-p", $Port, "-u", "-b", "5M", "-t", "10")
Say "  测下行（VPS -> 本地）..."
$udpDown = Run-Iperf @("-c", $VpsIp, "-p", $Port, "-u", "-b", "5M", "-t", "10", "-R")
$udpUpLoss = $null; $udpDownLoss = $null
if ($udpUp -and $null -ne $udpUp.end.sum.lost_percent) { $udpUpLoss = [math]::Round($udpUp.end.sum.lost_percent, 2); Say "  UDP 上行丢包：$udpUpLoss%" }
if ($udpDown -and $null -ne $udpDown.end.sum.lost_percent) { $udpDownLoss = [math]::Round($udpDown.end.sum.lost_percent, 2); Say "  UDP 下行丢包：$udpDownLoss%" }
if ($null -eq $udpUpLoss -and $null -eq $udpDownLoss) {
    Say "UDP 测不通：请确认 VPS 端脚本已运行；系统防火墙脚本会自动放行，云厂商安全组若有请在控制台放行 UDP $Port。"
}

# 4. TCP 双向
Step 4 "TCP 双向重传率（限速 10Mbps，每向 10 秒）"
Say "  测上行..."
# Windows 版 iperf3 不报发送端重传数，改读系统 TCP 计数器前后差值，实测真重传
$tcpStatsBefore = [System.Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetTcpIPv4Statistics()
$tcpUp = Run-Iperf @("-c", $VpsIp, "-p", $Port, "-b", "10M", "-t", "10")
$tcpStatsAfter = [System.Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetTcpIPv4Statistics()
$script:TcpUpRetransDelta = $tcpStatsAfter.SegmentsRetransmitted - $tcpStatsBefore.SegmentsRetransmitted
Say "  测下行..."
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
    if ($null -ne $tcpUpRe) { Say "  TCP 上行：$tcpUpMbps Mbps，重传率约 $tcpUpRe%"; Say "            （系统计数器实测，重传 $script:TcpUpRetransDelta 段）" }
    else { Say "  TCP 上行：$tcpUpMbps Mbps" }
}
if ($null -ne $tcpDownMbps) {
    if ($null -ne $tcpDownRe) { Say "  TCP 下行：$tcpDownMbps Mbps，重传率约 $tcpDownRe%" }
    else { Say "  TCP 下行：$tcpDownMbps Mbps"; Say "            （下行重传不报，以速率达成判读）" }
}

# 回程命中：未传参则向导里问
if ($ReturnHits -lt 0) {
    Say ""
    Say "------------------------------------------------"
    Say "  回程命中数在 VPS 端窗口的菜单里看。"
    $rh = Read-Host "  回程 $premiumName 命中数（0-5，没测直接回车）"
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

Say ""
Say "================================================"
Say "                  【测试结论】"
Say "================================================"
Say ""
Say "  测试对象"
Say "    $Region $Isp 宽带  ->  VPS $VpsIp"
Say ""
if ($incomplete) {
    Say "  结论：未测完"
    Say "    UDP/TCP 有方向没测到，多半是："
    Say "    · 云厂商安全组没放行 TCP+UDP $Port"
    Say "    · 或 VPS 端脚本没在运行"
    Say "    先放行端口、确认 VPS 端在运行，再重测。"
    Say "    没测完的分数不作数。"
} else {
    Say "  结论：$verdictShow"
    Say "    评分 $score/9 · $periodName测"
    Say ""
    Say "  预计昨日在线率"
    Say "    约 $rateLo - $rateHi"
    Say "    （估算参考区间，非官方承诺）"
    if ($evening) { Say "    晚高峰实测估算，参考价值最高；"; Say "    真实值以第二天官方账为准。" }
    else { Say "    非晚高峰测的，估算偏乐观、区间已放宽；"; Say "    晚高峰复测才准，评分打折看。" }
}
Say ""
Say "  依据"
foreach ($r in $reasons) { Say "    · $r" }
Say ""
Say "  提醒"
Say "    · 本结论只对同地区、同运营商"
Say "      （$Region $Isp）有参考，"
Say "      换地区/换运营商要重测。"
Say "    · 晚高峰（19:00-23:00）必测；"
Say "      白天结果不能代替晚高峰，"
Say "      晚高峰过关才算真过关。"
if (-not $evening) { Say "    · 这是$periodName结果，评分与估算都打折看；"; Say "      晚高峰必须复测，两次都过才算适合。" }
else { Say "    · 这是晚高峰时段结果，参考价值最高。" }
Say ""
Say "  下一步"
if ($incomplete) { Say "    确认 VPS 端脚本在运行、云厂商安全组"; Say "    已放行 TCP+UDP $Port 后重测，"; Say "    别拿未测完的结果判断线路。" }
elseif ($verdict -eq "适合") { Say "    线路可用。先月付跑几天看晚高峰稳定性，"; Say "    别一上来年付。" }
elseif ($verdict -eq "勉强") { Say "    能用但有短板。晚高峰复测一次，再决定；"; Say "    优先换同商家其他区/其他 IP 段抽签。" }
else { Say "    不建议用这台跑节点。"; Say "    换区、换 IP 段或换商家，重新测。" }
Say "    测完回到 VPS 端菜单选 1 停用并删除"
Say "    （临时装的会自动卸载），不用再复制命令。"
if (-not $incomplete) {
    Say ""
    Say "  贴回群里（第二天补上真实值，帮大家对照）"
    Say "    地区运营商：$Region $Isp"
    Say "    脚本评分：$verdictShow $score/9（$periodName）预计在线率约 $rateLo-$rateHi"
    Say "    第二天真实在线率："
}
Say ""
Say "================================================"
} finally {
    Cleanup
}
