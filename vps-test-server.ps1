# Pi节点VPS线路测试 - VPS 端（Windows 版，免安装残留）
# 用法：见 README 一行命令。启动后按顺序向导走，不用选菜单：
#       自动起测试服务 -> 去本地跑本地端 -> 自动拿来源 IP 测回程 -> 保持运行。
#       本地测完自动弹工具去留选项（默认保留免重下），也可按 Ctrl+C，或等 30 分钟自动停；防火墙规则一并恢复。
param(
    [int]$Port = 47101,
    [string]$Edition = "intl"  # domestic=国内版只打印国内版本地命令，intl=国际版
)
$ErrorActionPreference = "Continue"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
[Net.ServicePointManager]::SecurityProtocol = 'Tls12'

$script:TmpDir = Join-Path $env:TEMP "vps-line-test"
$script:Iperf3 = $null
$script:Downloaded = $false
$script:ServerPid = $null
$script:ServerLog = Join-Path $env:TEMP "vps-line-test-iperf3.log"
$script:Cleaned = $false
$script:PeerFile = Join-Path $env:TEMP "vps-line-test-peer.txt"
$script:HitsFile = Join-Path $env:TEMP "vps-line-test-hits.txt"
$script:HitsJob = $null
$HitsPort = $Port + 1
# 本地端命令固定指向本版发布提交，防 raw main 缓存下到旧版与 VPS 端端口不匹配。
# 发版流程：先推脚本拿到提交号，再把此处与 README 同步成该提交号后二次推送（home-test 两次之间不变）。
$ReleaseCommit = "f13d64df4573603a893c4cc6f9967069acae7a62"
$RuleTcp = "vps-line-test-$Port-tcp"
$RuleHits = "vps-line-test-$HitsPort-tcp"
$RuleUdp = "vps-line-test-$Port-udp"

function Say($t) { Write-Host $t }
function Step($n, $t) { Write-Host "[$n] $t" -ForegroundColor Cyan }

function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $p = New-Object Security.Principal.WindowsPrincipal($id)
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Open-Firewall {
    # 先删同名旧规则，避免上次残留叠加
    netsh advfirewall firewall delete rule name="$RuleTcp" | Out-Null
    netsh advfirewall firewall delete rule name="$RuleUdp" | Out-Null
    netsh advfirewall firewall delete rule name="$RuleHits" | Out-Null
    netsh advfirewall firewall add rule name="$RuleHits" dir=in action=allow protocol=TCP localport=$HitsPort | Out-Null
    netsh advfirewall firewall add rule name="$RuleTcp" dir=in action=allow protocol=TCP localport=$Port | Out-Null
    netsh advfirewall firewall add rule name="$RuleUdp" dir=in action=allow protocol=UDP localport=$Port | Out-Null
    $chk = netsh advfirewall firewall show rule name="$RuleTcp"
    if ($chk -match [regex]::Escape($RuleTcp)) {
        Say "防火墙已临时放行 $Port"
    } else {
        Say "防火墙未自动放行，请管理员重跑或手动放行 TCP+UDP $Port"
    }
    Say "云安全组若有，控制台放行 TCP+UDP $Port 与 TCP $HitsPort（来源 0.0.0.0/0）"
}

function Close-Firewall {
    netsh advfirewall firewall delete rule name="$RuleTcp" | Out-Null
    netsh advfirewall firewall delete rule name="$RuleUdp" | Out-Null
    netsh advfirewall firewall delete rule name="$RuleHits" | Out-Null
    
}

function Stop-Server {
    if ($script:ServerPid) {
        Stop-Process -Id $script:ServerPid -Force -ErrorAction SilentlyContinue
        $script:ServerPid = $null
$script:ServerLog = Join-Path $env:TEMP "vps-line-test-iperf3.log"
        Say "已停止。"
    }
    Close-Firewall
}

function Cleanup-All {
    if ($script:Cleaned) { return }
    $script:Cleaned = $true
    if ($script:HitsJob) { Stop-Job $script:HitsJob -ErrorAction SilentlyContinue; Remove-Job $script:HitsJob -Force -ErrorAction SilentlyContinue; $script:HitsJob = $null }
    Remove-Item $script:PeerFile, $script:HitsFile -ErrorAction SilentlyContinue
    Stop-Server
    $choice = Read-Host "工具去留？1) 保留工具并停止（下次免下载，回车默认） 2) 删除工具并停止"
    if ($choice -eq "2" -and $script:Downloaded -and (Test-Path $script:TmpDir)) {
        Remove-Item -Recurse -Force $script:TmpDir -ErrorAction SilentlyContinue
        Say "工具已删除。"
    } elseif ($choice -eq "2") { Say "工具是系统原有，不卸载。" }
    else { Say "工具保留，下次免下载。" }
    Say "清理完成。"
}

function Ensure-Iperf3 {
    $existing = Get-Command iperf3 -ErrorAction SilentlyContinue
    if ($existing) {
        $script:Iperf3 = $existing.Source
        return $true
    }
    $cachedExe = $null
    if (Test-Path $script:TmpDir) { $cachedExe = Get-ChildItem -Recurse $script:TmpDir -Filter iperf3.exe -ErrorAction SilentlyContinue | Select-Object -First 1 }
    if ($cachedExe) {
        $script:Iperf3 = $cachedExe.FullName; $script:Downloaded = $true
        Say "复用已下载iperf3，免下载。"
        return $true
    }
    Say "临时下载iperf3..."
    try {
        if (-not (Test-Path $script:TmpDir)) { New-Item -ItemType Directory -Path $script:TmpDir | Out-Null }
        $zip = Join-Path $script:TmpDir "iperf3.zip"
        try { Invoke-WebRequest -Uri "https://iperf.fr/download/windows/iperf-3.1.3-win64.zip" -OutFile $zip -TimeoutSec 60 -UseBasicParsing }
        catch { & curl.exe -L --retry 2 --max-time 90 -o $zip "https://iperf.fr/download/windows/iperf-3.1.3-win64.zip" 2>$null; if (-not (Test-Path $zip)) { throw } }
        Expand-Archive -Path $zip -DestinationPath $script:TmpDir -Force
        $exe = Get-ChildItem -Recurse $script:TmpDir -Filter iperf3.exe | Select-Object -First 1
        if ($exe) {
            $script:Iperf3 = $exe.FullName
            $script:Downloaded = $true
            
            return $true
        }
    } catch {
        Say "下载失败：$($_.Exception.Message)"
    }
    Say "下载iperf3失败，检查网络后重试。"
    return $false
}

function Start-Server {
    $busy = Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue
    if ($busy) {
        $owner = Get-Process -Id $busy[0].OwningProcess -ErrorAction SilentlyContinue
        if ($owner -and $owner.ProcessName -like "iperf3*") {
            Say "重启上次测试服务..."
            Stop-Process -Id $owner.Id -Force -ErrorAction SilentlyContinue
            Start-Sleep -Seconds 1
        } else {
            Say "端口 $Port 被占用，停掉占用程序后重跑。"
            return $false
        }
    }
    Remove-Item $script:ServerLog -ErrorAction SilentlyContinue
    $proc = Start-Process -FilePath $script:Iperf3 -ArgumentList "-s", "-p", "$Port" -WindowStyle Hidden -PassThru -RedirectStandardOutput $script:ServerLog -RedirectStandardError "$script:ServerLog.err"
    for ($i = 0; $i -lt 10; $i++) {
        if ($proc.HasExited) { break }
        if (@(Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue).Count -gt 0) {
            $script:ServerPid = $proc.Id
            Say "测试服务已启动：$Port（30分钟自动停）"
            return $true
        }
        Start-Sleep -Milliseconds 500
    }
    Say "启动失败。"
    return $false
}

function Get-PeerIp {
    if (Test-Path $script:PeerFile) { $v = (Get-Content $script:PeerFile -Raw -ErrorAction SilentlyContinue).Trim(); if ($v) { return $v } }
    # iperf3 日志里有连接来源 IP；没有再看当前已建立连接
    if ($script:ServerLog -and (Test-Path $script:ServerLog)) {
        $m = Select-String -Path $script:ServerLog -Pattern 'Accepted connection from ([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)' -ErrorAction SilentlyContinue | Select-Object -Last 1
        if ($m) { return $m.Matches[0].Groups[1].Value }
    }
    $c = Get-NetTCPConnection -LocalPort $Port -State Established -ErrorAction SilentlyContinue |
        Where-Object { $_.RemoteAddress -notlike "127.*" -and $_.RemoteAddress -notlike "*:*" } | Select-Object -First 1
    if ($c) { return $c.RemoteAddress }
    return $null
}

function Get-NextTrace {
    $dir = Join-Path $env:TEMP "vps-line-test"; $exe = Join-Path $dir "nexttrace.exe"
    if (Test-Path $exe) { return $exe }
    $cmd = Get-Command nexttrace -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    try {
        New-Item -ItemType Directory -Force $dir | Out-Null
        $arch = if ($env:PROCESSOR_ARCHITECTURE -match "ARM64") { "arm64" } else { "amd64" }
        & curl.exe -sL --retry 1 --max-time 10 -o $exe "https://github.com/nxtrace/NTrace-core/releases/latest/download/nexttrace_windows_$arch.exe" 2>$null
        if ((Test-Path $exe) -and (Get-Item $exe).Length -gt 100000) { return $exe }
    } catch { }
    return $null
}
function Test-ReturnAuto($homeIp) {
    Say "已获取家里出口IP，测回程3次..."
    $h9929 = 0; $hCn2 = 0; $hCmin2 = 0; $visible = 0
    $nt = Get-NextTrace
    # Windows上nexttrace的TCP/UDP模式需要WinDivert，先初始化一次（官方--init自动配置），否则那几轮静默失败
    if ($nt) { try { & $nt --init 2>$null | Out-Null } catch { } }
    $premiumAny = '218\.105\.|210\.51\.|59\.43\.|223\.120\.|AS4809|AS9929|AS10099|AS58807|CN2|CMIN2'
    # 3轮并行测，串行太慢本地等不到
    $jobs = @()
    for ($i = 1; $i -le 3; $i++) {
        $jobs += Start-Job -ScriptBlock {
            param($i, $nt, $homeIp, $premiumAny)
            $out = ""
            if ($nt) {
                $proto = @(switch ($i) { 2 { @("--tcp","--port","443") } 3 { @("--udp") } default { @() } })
                try { $out = & $nt --table --no-rdns -m 30 @proto $homeIp 2>$null | Out-String } catch { }
            }
            if ($out -notmatch $premiumAny) { $out += "`n" + (tracert -d -h 30 -w 500 $homeIp 2>$null | Out-String) }
            $out
        } -ArgumentList $i, $nt, $homeIp, $premiumAny
    }
    $null = Wait-Job $jobs -Timeout 35
    foreach ($job in $jobs) {
        $out = (Receive-Job $job -ErrorAction SilentlyContinue | Out-String)
        Remove-Job $job -Force -ErrorAction SilentlyContinue
        if ($out -match '218\.105\.|210\.51\.|AS9929|AS10099') { $h9929++ }
        if ($out -match '59\.43\.|AS4809|CN2') { $hCn2++ }
        if ($out -match '223\.120\.|AS58807|CMIN2') { $hCmin2++ }
        $visible += @([regex]::Matches($out, "\d+\.\d+\.\d+\.\d+") | ForEach-Object { $_.Value } | Select-Object -Unique).Count
    }
    # 哪家精品段命中最多就是哪家线路，自动识别运营商
    $hits = $h9929; $name = "联通 9929"
    if ($hCn2 -gt $hits) { $hits = $hCn2; $name = "电信 CN2" }
    if ($hCmin2 -gt $hits) { $hits = $hCmin2; $name = "移动 CMIN2" }
    if ($hits -eq 0) { $name = "精品段" }
    Say "================================================"
    $hc = if ($hits -ge 2) { "Green" } elseif ($hits -ge 1) { "Yellow" } else { "Red" }
    if ($hits -eq 0 -and $visible -lt 15) { Set-Content -Path $script:HitsFile -Value "x" -Encoding ASCII; Say "回程未测到（跳点隐藏，已自动传回本地端）"; Say "================================================"; return }
    Set-Content -Path $script:HitsFile -Value "$h9929 $hCn2 $hCmin2" -Encoding ASCII
    Write-Host "回程 $name 命中：" -NoNewline; Write-Host "$hits/3" -ForegroundColor $hc -NoNewline; Write-Host "（已自动传回本地端）"
    Say "================================================"
}

function Start-HitsListener {
    Remove-Item $script:PeerFile, $script:HitsFile -ErrorAction SilentlyContinue
    $script:HitsJob = Start-Job -ScriptBlock {
        param($Port, $PeerFile, $HitsFile)
        try {
            $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Any, $Port)
            $listener.Start()
            $deadline = (Get-Date).AddSeconds(1800)
            # 循环接待：本地超时断开后可重连取结果
            while ((Get-Date) -lt $deadline) {
                $accept = $listener.AcceptTcpClientAsync()
                if (-not $accept.Wait(1800000)) { break }
                $client = $accept.Result
                try {
                    $cs = $client.GetStream(); $cs.ReadTimeout = 5000
                    $buf = New-Object byte[] 64; $n = $cs.Read($buf, 0, $buf.Length)
                    $hello = [System.Text.Encoding]::ASCII.GetString($buf, 0, $n)
                    if (-not $hello.StartsWith("HITS")) { $client.Close(); continue }
                } catch { $client.Close(); continue }
                $peer = $client.Client.RemoteEndPoint.Address.ToString()
                Set-Content -Path $PeerFile -Value $peer -Encoding ASCII
                $hits = $null; $end = (Get-Date).AddSeconds(180)
                while ((Get-Date) -lt $end) {
                    if (Test-Path $HitsFile) { $v = (Get-Content $HitsFile -Raw -ErrorAction SilentlyContinue); if ($v -and $v.Trim()) { $hits = $v.Trim(); break } }
                    Start-Sleep -Milliseconds 500
                }
                if (-not $hits) { $hits = "x" }
                try { $bytes = [System.Text.Encoding]::ASCII.GetBytes("HITS $hits`n"); $cs.Write($bytes, 0, $bytes.Length) } catch { }
                $client.Close()
            }
            $listener.Stop()
        } catch { }
    } -ArgumentList $HitsPort, $script:PeerFile, $script:HitsFile
    # 确认真在监听再报就绪，任务活着不等于端口开着
    for ($i = 0; $i -lt 10; $i++) {
        if (-not $script:HitsJob -or $script:HitsJob.State -ne "Running") { return $false }
        if (@(Get-NetTCPConnection -LocalPort $HitsPort -State Listen -ErrorAction SilentlyContinue).Count -gt 0) { return $true }
        Start-Sleep -Milliseconds 500
    }
    return $false
}

Write-Host "Pi节点VPS线路测试 · VPS端（Windows）" -ForegroundColor Cyan
if (-not (Test-Admin)) {
    Say "提醒：非管理员，防火墙可能加不上，建议管理员重跑。"
}

if (-not (Ensure-Iperf3)) { exit 1 }
Open-Firewall
if (-not (Start-Server)) { Close-Firewall; exit 1 }
$script:HitsMode = Start-HitsListener

$vpsIp = $null
try { $vpsIp = (Invoke-RestMethod -Uri "https://api4.ipify.org" -TimeoutSec 5).Trim() } catch { }
if (-not $vpsIp) {
    $vpsIp = (Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.IPAddress -notlike "169.254.*" -and $_.IPAddress -notlike "10.*" -and $_.IPAddress -notlike "192.168.*" -and $_.IPAddress -notmatch "^172\.(1[6-9]|2[0-9]|3[01])\." -and $_.IPAddress -ne "127.0.0.1" } |
        Select-Object -First 1).IPAddress
    if (-not $vpsIp) { Say "没识别到公网IP，下面命令里的IP请换成商家面板的公网IP。"; $vpsIp = "你的VPS公网IP" }
}
try {
    Say "等本地端连接，自动测回程...（测完自动弹选项，30分钟自动停）"
    if ($Edition -eq "domestic") {
        Say "本地电脑 PowerShell 粘贴运行（国内版，不开代理，零输入，只看结果）："
        Write-Host "curl.exe -s -o home-test.ps1 https://gh-proxy.com/https://raw.githubusercontent.com/xiaohu911/pi-node-network-test/$ReleaseCommit/home-test.ps1; powershell -ExecutionPolicy Bypass -File .\home-test.ps1 -VpsIp $vpsIp" -ForegroundColor Green
    } else {
        Say "本地电脑 PowerShell 粘贴运行（国际版，开代理，零输入，只看结果）："
        Write-Host "curl.exe -s -o home-test.ps1 https://cdn.jsdelivr.net/gh/xiaohu911/pi-node-network-test@$ReleaseCommit/home-test.ps1; powershell -ExecutionPolicy Bypass -File .\home-test.ps1 -VpsIp $vpsIp" -ForegroundColor Green
    }
    $deadline = (Get-Date).AddSeconds(1800)
    $returnDone = $false
    # 测完识别：测速连接出现过且已结束，连续 15 秒无连接/日志活动才弹。
    # 回程后本地还要跑前置步骤，没见测速连接绝不按空闲退出；一直没等到测速则回程后 10 分钟才弹。
    $seenPeer = $false
    $seenSpeed = $false
    $returnAt = $null
    $lastActive = Get-Date
    $lastLogSize = 0
    $autoDone = $false
    while ((Get-Date) -lt $deadline) {
        $proc = Get-Process -Id $script:ServerPid -ErrorAction SilentlyContinue
        if (-not $proc) { break }
        $logSize = 0
        if (Test-Path $script:ServerLog) { $logSize = (Get-Item $script:ServerLog).Length }
        $estab = @(Get-NetTCPConnection -LocalPort $Port -State Established -ErrorAction SilentlyContinue).Count
        if ($estab -gt 0 -or $logSize -ne $lastLogSize) {
            $lastActive = Get-Date
            $lastLogSize = $logSize
            if ($estab -gt 0) { $seenSpeed = $true }
        }
        if (-not $returnDone) {
            $peer = Get-PeerIp
            if ($peer -match '^(\d{1,3}\.){3}\d{1,3}$') {
                $returnDone = $true
                $seenPeer = $true
                Say "运行中，测完自动弹选项（30分钟自动停）。"
                Test-ReturnAuto $peer
                $lastActive = Get-Date
                $returnAt = $lastActive
                if (Test-Path $script:ServerLog) { $lastLogSize = (Get-Item $script:ServerLog).Length }
            }
        } elseif ($seenSpeed -and ((Get-Date) - $lastActive).TotalSeconds -ge 15) {
            Say "本地测完，自动停止。"
            $autoDone = $true
            break
        }
        if ($returnDone -and -not $seenSpeed -and $returnAt -and ((Get-Date) - $returnAt).TotalSeconds -ge 600) {
            Say "等不到本地测速，自动停止。"
            $autoDone = $true
            break
        }
        Start-Sleep -Seconds 1
    }
    if (-not $autoDone) { Say "30分钟到，自动清理..." }
} finally {
    Cleanup-All
}
