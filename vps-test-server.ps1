# Pi节点VPS线路测试 - VPS 端（Windows 版，免安装残留）
# 用法：见 README 一行命令；启动后进入中文菜单，测完在菜单里选停用/清理。
# 免安装说明：iperf3 原本就有就直接用；原本没有、由本脚本临时下载的，
#             菜单选 1 时自动删除。系统防火墙规则临时添加，停用时自动删除恢复。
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
$script:LastResult = "尚未测回程路由"
$RuleTcp = "vps-line-test-$Port-tcp"
$RuleUdp = "vps-line-test-$Port-udp"

function Say($t) { Write-Host $t }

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
    Say "未找到 iperf3，正在临时下载绿色版（免安装，菜单选 1 时自动删除）..."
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
    $homeIp = Read-Host "输入你家宽带公网 IP（不知道就直接回车跳过）"
    if ([string]::IsNullOrWhiteSpace($homeIp)) {
        Say "已跳过回程路由测试。"
        return
    }
    $sel = Read-Host "你家宽带是哪家？1=联通 2=电信 3=移动（直接回车=三家都数）"
    switch ($sel) {
        "1" { $pat = '218\.105\.'; $name = "联通 9929" }
        "2" { $pat = '59\.43\.';   $name = "电信 CN2" }
        "3" { $pat = '223\.120\.'; $name = "移动 CMIN2" }
        default { $pat = '218\.105\.|59\.43\.|223\.120\.'; $name = "精品段（9929/CN2/CMIN2）" }
    }
    Say "正在从 VPS 向 $homeIp 做 5 次路由追踪（数 $name 命中）..."
    $hits = 0
    for ($i = 1; $i -le 5; $i++) {
        $out = tracert -d -h 20 -w 2000 $homeIp 2>$null | Out-String
        if ($out -match $pat) {
            $hits++
            Say "  第 $i 次：命中 $name"
        } else {
            Say "  第 $i 次：未命中 $name"
        }
    }
    Say "回程 $name 命中：$hits/5"
    Say "（把这个数字填到本地端脚本的提示里）"
    $script:LastResult = "回程 $name 命中：$hits/5"
}

Say "==============================================="
Say " Pi节点VPS线路测试 - 第 1 步（VPS 端，Windows 版）"
Say " 本脚本将做："
Say "  1. 检查 iperf3：有就直接用；没有就临时下载绿色版"
Say "  2. 临时放行系统防火墙 TCP+UDP $Port，启动测试服务（30 分钟自动停、规则自动恢复）"
Say "  3. 进入中文菜单：测回程、重新测试、停用清理都在菜单里选"
Say "==============================================="
if (-not (Test-Admin)) {
    Say "提醒：当前不是管理员身份，系统防火墙规则可能加不上。建议关掉窗口，右键 PowerShell 选以管理员身份运行再粘命令。"
}

if (-not (Ensure-Iperf3)) { exit 1 }
Open-Firewall
if (-not (Start-Server)) { Close-Firewall; exit 1 }

$vpsIp = $null
try { $vpsIp = (Invoke-RestMethod -Uri "https://api.ipify.org" -TimeoutSec 5).Trim() } catch { }
if (-not $vpsIp) {
    $vpsIp = (Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.IPAddress -notlike "169.254.*" -and $_.IPAddress -ne "127.0.0.1" } |
        Select-Object -First 1).IPAddress
}
Say ""
Say ">>> 现在去本地电脑打开 PowerShell，运行本地端脚本，"
Say ">>> 提示输入 VPS IP 时填：$vpsIp   端口填：$Port"
Say ">>> 系统防火墙已由脚本临时放行；云厂商安全组若有，请在控制台放行 TCP+UDP $Port。"
Say ""

while ($true) {
    Say "-----------------------------------------------"
    Say " 当前状态：测试服务端口 $Port 运行中（30 分钟自动停）"
    Say " 上次结果：$script:LastResult"
    Say " 请选择："
    Say "  1) 停用并删除脚本及测试工具（清理进程+临时下载的工具+防火墙规则）"
    Say "  2) 停用脚本保留测试工具（只停服务和规则，不删工具）"
    Say "  3) 重新测试（重跑回程路由命中）"
    Say "  4) 退出菜单保持服务运行（30 分钟自动停，测完记得回来停）"
    $choice = Read-Host "输入数字后回车"
    switch ($choice) {
        "1" { Cleanup-All; break }
        "2" { Stop-Server; Say "已停用，测试工具保留。下次运行本脚本可直接再测。"; break }
        "3" { Test-Return }
        "4" {
            Say "已退出菜单，测试服务继续运行，30 分钟后自动停、临时防火墙规则自动删除。"
            # 分离的定时清理进程：窗口关掉也照常执行
            $cmd = "Start-Sleep -Seconds 1800; Stop-Process -Id $script:ServerPid -Force -ErrorAction SilentlyContinue; netsh advfirewall firewall delete rule name=`"$RuleTcp`" | Out-Null; netsh advfirewall firewall delete rule name=`"$RuleUdp`" | Out-Null"
            Start-Process -FilePath "powershell" -ArgumentList "-NoProfile", "-WindowStyle", "Hidden", "-Command", $cmd -WindowStyle Hidden | Out-Null
            break
        }
        default { Say "没看懂，请输入 1、2、3 或 4。" }
    }
    if ($choice -in @("1", "2", "4")) { break }
}
