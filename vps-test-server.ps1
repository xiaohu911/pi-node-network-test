# Pi节点VPS线路测试 - VPS 端（Windows 版，免安装残留）
# 用法：见 README 一行命令。启动后按顺序向导走，不用选菜单：
#       自动起测试服务 -> 去本地跑本地端 -> 填家里出口 IP 测回程 -> 保持运行。
#       测完按 Ctrl+C，或等 30 分钟自动停，临时下载的工具和防火墙规则一并清理。
param(
    [int]$Port = 15201
)
$ErrorActionPreference = "Continue"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
[Net.ServicePointManager]::SecurityProtocol = 'Tls12'

$script:TmpDir = Join-Path $env:TEMP "vps-line-test"
$script:Iperf3 = $null
$script:Downloaded = $false
$script:ServerPid = $null
$script:Cleaned = $false
$RuleTcp = "vps-line-test-$Port-tcp"
$RuleUdp = "vps-line-test-$Port-udp"

function Say($t) { Write-Host $t }
function Step($n, $t) {
    Write-Host ""
    Write-Host "【第 $n 步】$t" -ForegroundColor Cyan
    Write-Host "------------------------------------------------"
}

function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $p = New-Object Security.Principal.WindowsPrincipal($id)
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Open-Firewall {
    # 先删同名旧规则，避免上次残留叠加
    netsh advfirewall firewall delete rule name="$RuleTcp" | Out-Null
    netsh advfirewall firewall delete rule name="$RuleUdp" | Out-Null
    netsh advfirewall firewall add rule name="$RuleTcp" dir=in action=allow protocol=TCP localport=$Port | Out-Null
    netsh advfirewall firewall add rule name="$RuleUdp" dir=in action=allow protocol=UDP localport=$Port | Out-Null
    $chk = netsh advfirewall firewall show rule name="$RuleTcp"
    if ($chk -match [regex]::Escape($RuleTcp)) {
        Say "已临时放行系统防火墙 TCP+UDP $Port，测完停用时自动恢复。"
    } else {
        Say "系统防火墙未能自动放行（多半没用管理员身份运行）。若本地端测不通，请右键以管理员身份重跑，或手动放行 TCP+UDP $Port。"
    }
    Say "提醒：阿里云/腾讯云等云厂商安全组在机器外面，脚本够不着；若有安全组，请在控制台放行 TCP+UDP $Port。"
}

function Close-Firewall {
    netsh advfirewall firewall delete rule name="$RuleTcp" | Out-Null
    netsh advfirewall firewall delete rule name="$RuleUdp" | Out-Null
    Say "已删除临时防火墙规则，恢复原样。"
}

function Stop-Server {
    if ($script:ServerPid) {
        Stop-Process -Id $script:ServerPid -Force -ErrorAction SilentlyContinue
        $script:ServerPid = $null
        Say "已停止测试服务。"
    }
    Close-Firewall
}

function Cleanup-All {
    if ($script:Cleaned) { return }
    $script:Cleaned = $true
    Stop-Server
    if ($script:Downloaded -and (Test-Path $script:TmpDir)) {
        Remove-Item -Recurse -Force $script:TmpDir -ErrorAction SilentlyContinue
        Say "已删除临时下载的 iperf3。"
    } else {
        Say "iperf3 原本就有，保留不动。"
    }
    Say "清理完成，不留进程、不留自启、不留临时文件。"
}

function Ensure-Iperf3 {
    $existing = Get-Command iperf3 -ErrorAction SilentlyContinue
    if ($existing) {
        $script:Iperf3 = $existing.Source
        Say "本机已有 iperf3，直接用（测完不动它）。"
        return $true
    }
    Say "未找到 iperf3，正在临时下载绿色版（免安装，测完自动删除）..."
    try {
        if (-not (Test-Path $script:TmpDir)) { New-Item -ItemType Directory -Path $script:TmpDir | Out-Null }
        $zip = Join-Path $script:TmpDir "iperf3.zip"
        Invoke-WebRequest -Uri "https://iperf.fr/download/windows/iperf-3.1.3-win64.zip" -OutFile $zip -TimeoutSec 60 -UseBasicParsing
        Expand-Archive -Path $zip -DestinationPath $script:TmpDir -Force
        $exe = Get-ChildItem -Recurse $script:TmpDir -Filter iperf3.exe | Select-Object -First 1
        if ($exe) {
            $script:Iperf3 = $exe.FullName
            $script:Downloaded = $true
            Say "iperf3 绿色版就绪。"
            return $true
        }
    } catch {
        Say "下载失败：$($_.Exception.Message)"
    }
    Say "下载不到 iperf3，测试服务起不来。请检查网络后重试。"
    return $false
}

function Start-Server {
    $busy = Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue
    if ($busy) {
        $owner = Get-Process -Id $busy[0].OwningProcess -ErrorAction SilentlyContinue
        if ($owner -and $owner.ProcessName -like "iperf3*") {
            Say "检测到上次测试服务未停，已自动重启。"
            Stop-Process -Id $owner.Id -Force -ErrorAction SilentlyContinue
            Start-Sleep -Seconds 1
        } else {
            Say "端口 $Port 被其他程序占用，本脚本无法自动处理。"
            Say "请先停掉占用该端口的程序后重跑本脚本，或联系懂行的人帮忙。"
            return $false
        }
    }
    $proc = Start-Process -FilePath $script:Iperf3 -ArgumentList "-s", "-p", "$Port" -WindowStyle Hidden -PassThru
    Start-Sleep -Seconds 1
    if ($proc -and -not $proc.HasExited) {
        $script:ServerPid = $proc.Id
        Say "测试服务已启动，端口 $Port（30 分钟后自动停）。"
        return $true
    }
    Say "启动失败，请确认 iperf3 能正常运行后重试。"
    return $false
}

function Test-Return {
    Step 3 "测回程（可跳过）"
    Say "  回程是 VPS 往你家走的路，要填你家宽带的出口 IP。"
    Say "  不知道就直接回车跳过，本地端问命中数时也直接回车。"
    Say ""
    $homeIp = Read-Host "  你家宽带出口 IP（回车跳过）"
    if ([string]::IsNullOrWhiteSpace($homeIp)) {
        Say ""
        Say "  已跳过回程测试。"
        return
    }
    if ($homeIp -notmatch '^(\d{1,3}\.){3}\d{1,3}$') {
        Say ""
        Say "  IP 格式不对，已跳过回程测试。"
        Say "  本地端问命中数时直接回车，别填 0。"
        return
    }
    $sel = Read-Host "  你家宽带是哪家？1=联通 2=电信 3=移动（回车=三家都数）"
    switch ($sel) {
        "1" { $pat = '218\.105\.'; $name = "联通 9929" }
        "2" { $pat = '59\.43\.';   $name = "电信 CN2" }
        "3" { $pat = '223\.120\.'; $name = "移动 CMIN2" }
        default { $pat = '218\.105\.|59\.43\.|223\.120\.'; $name = "精品段（9929/CN2/CMIN2）" }
    }
    Say ""
    Say "  正在从 VPS 向你家做 5 次路由追踪，数 $name 命中，约 1 分钟..."
    $hits = 0
    for ($i = 1; $i -le 5; $i++) {
        $out = tracert -d -h 20 -w 2000 $homeIp 2>$null | Out-String
        if ($out -match $pat) {
            $hits++
            Say "    第 $i 次：命中 $name"
        } else {
            Say "    第 $i 次：未命中 $name"
        }
    }
    Say ""
    Say "================================================"
    Say "  回程 $name 命中：$hits / 5"
    Say "================================================"
    Say ""
    Say "  >>> 本地端问回程命中数时，填这个数字：$hits"
    Say ""
}

Say ""
Say "================================================"
Say "        Pi 节点 VPS 线路测试 · VPS 端"
Say "                （Windows 版）"
Say "================================================"
Say ""
Say "  不用选菜单，跟着顺序走就行："
Say "    1  自动启动测试服务"
Say "    2  去本地电脑跑本地端"
Say "    3  回这里填家里出口 IP 测回程（可跳过）"
Say "    4  保持运行，测完按 Ctrl+C 清理"
Say ""
Say "  临时下载的工具和防火墙规则，测完自动清理恢复，不留残留。"
Say "------------------------------------------------"
if (-not (Test-Admin)) {
    Say ""
    Say "  提醒：当前不是管理员身份，系统防火墙规则可能加不上。"
    Say "  建议关掉窗口，右键 PowerShell 选以管理员身份运行再粘命令。"
}

Step 1 "启动测试服务"
if (-not (Ensure-Iperf3)) { exit 1 }
Open-Firewall
if (-not (Start-Server)) { Close-Firewall; exit 1 }
# 30 分钟自动停的分离定时进程：窗口被关掉时也兜底停服务删规则
$timerCmd = "Start-Sleep -Seconds 1800; Stop-Process -Id $script:ServerPid -Force -ErrorAction SilentlyContinue; netsh advfirewall firewall delete rule name=`"$RuleTcp`" | Out-Null; netsh advfirewall firewall delete rule name=`"$RuleUdp`" | Out-Null"
Start-Process -FilePath "powershell" -ArgumentList "-NoProfile", "-WindowStyle", "Hidden", "-Command", $timerCmd -WindowStyle Hidden | Out-Null

$vpsIp = $null
try { $vpsIp = (Invoke-RestMethod -Uri "https://api4.ipify.org" -TimeoutSec 5).Trim() } catch { }
if (-not $vpsIp) {
    $vpsIp = (Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.IPAddress -notlike "169.254.*" -and $_.IPAddress -ne "127.0.0.1" } |
        Select-Object -First 1).IPAddress
}
Step 2 "去本地电脑跑本地端"
Say ""
Say "  现在去本地电脑打开 PowerShell，运行本地端脚本。"
Say ""
Say "  本地端提示输入 VPS IP 时填："
Say ""
Say "        $vpsIp"
Say ""
Say "  端口填：$Port"
Say ""

try {
    Test-Return
    Step 4 "保持运行"
    Say ""
    Say "  测试服务运行中，端口 $Port。"
    Say "  本地端测完后，回到这个窗口按 Ctrl+C，"
    Say "  脚本会自动停服务、恢复防火墙、删除临时下载的工具。"
    Say ""
    Say "  不管它也行：30 分钟后自动停并清理。"
    Say "  别开着过夜，端口对公网开放会被人蹭带宽。"
    Say ""
    # 保持运行到 30 分钟到期或用户 Ctrl+C
    $deadline = (Get-Date).AddSeconds(1800)
    while ((Get-Date) -lt $deadline) {
        $proc = Get-Process -Id $script:ServerPid -ErrorAction SilentlyContinue
        if (-not $proc) { break }
        Start-Sleep -Seconds 5
    }
    Say "  30 分钟到，自动停止并清理..."
} finally {
    Cleanup-All
}
