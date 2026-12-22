# Pi节点VPS线路测试：退款期内测出这台机器合不合格

买了 VPS 先别急着搭。退款期内测一下，合格再留，不合格退。

## 怎么测

先选版本：

- **国内版**：家里电脑不开代理，用这个。命令走国内镜像下载。
- **国际版**：家里电脑开着代理，或国内版下载失败，用这个。

### 第一步：先在 VPS 上运行

#### 国内版（不开代理）

VPS 是 Linux 系统，登录 VPS 后粘贴这一条：

```bash
bash <(curl -fsSL https://gh-proxy.com/https://raw.githubusercontent.com/xiaohu911/pi-node-network-test/main/vps-test-server.sh) domestic
```

VPS 是 Windows 系统，在 VPS 上右键 PowerShell，选以管理员身份运行，再粘贴这一条（这条是 VPS 端的，不是家里电脑的）：

```powershell
curl.exe -s -o vps-test-server.ps1 https://gh-proxy.com/https://raw.githubusercontent.com/xiaohu911/pi-node-network-test/main/vps-test-server.ps1; powershell -ExecutionPolicy Bypass -File .\vps-test-server.ps1 -Edition domestic
```

#### 国际版（开代理）

VPS 是 Linux 系统，登录 VPS 后粘贴这一条：

```bash
bash <(curl -fsSL https://cdn.jsdelivr.net/gh/xiaohu911/pi-node-network-test@f13d64df4573603a893c4cc6f9967069acae7a62/vps-test-server.sh) intl
```

VPS 是 Windows 系统，在 VPS 上右键 PowerShell，选以管理员身份运行，再粘贴这一条（这条是 VPS 端的，不是家里电脑的）：

```powershell
curl.exe -s -o vps-test-server.ps1 https://cdn.jsdelivr.net/gh/xiaohu911/pi-node-network-test@f13d64df4573603a893c4cc6f9967069acae7a62/vps-test-server.ps1; powershell -ExecutionPolicy Bypass -File .\vps-test-server.ps1 -Edition intl
```

如果云平台有安全组，去控制台放行 TCP+UDP 47101 和 TCP 47102 端口，来源填 0.0.0.0/0（全国各地都能连，测完自动停）。

### 第二步：本地端运行

家里电脑右键 PowerShell，选以管理员身份运行。

#### 国内版（不开代理）

复制 VPS 运行窗口显示的国内版本地命令，粘贴运行。也可以把下面命令里的 VPS地址 换成你的 VPS 公网 IP：

```powershell
curl.exe -s -o home-test.ps1 https://gh-proxy.com/https://raw.githubusercontent.com/xiaohu911/pi-node-network-test/main/home-test.ps1; powershell -ExecutionPolicy Bypass -File .\home-test.ps1 -VpsIp VPS地址
```

#### 国际版（开代理）

复制 VPS 运行窗口显示的国际版本地命令，粘贴运行。也可以把下面命令里的 VPS地址 换成你的 VPS 公网 IP：

```powershell
curl.exe -s -o home-test.ps1 https://cdn.jsdelivr.net/gh/xiaohu911/pi-node-network-test@f13d64df4573603a893c4cc6f9967069acae7a62/home-test.ps1; powershell -ExecutionPolicy Bypass -File .\home-test.ps1 -VpsIp VPS地址
```

什么都不用填，等 1-2 分钟看结果。

开着代理时，脚本会问要不要临时直连。选加，测得准，测完自动恢复。

### 第三步：测完选一下

1. 保留工具并停止（下次不用再下载，直接回车）
2. 删除工具并停止

临时改的东西测完都会自动恢复，不用管。

## 怎么看结果

总分 9 分：去程 2 分、回程 2 分、UDP 丢包 3 分、TCP 速率 2 分。每项得几分、扣几分都写在结果里。

- 7 分以上：适合，可以留
- 4-6 分：勉强，能跑但不稳
- 4 分以下：不适合，退款换一家

预计在线率只是估算，不是保证。

**一定要在晚高峰测（晚上 7 点到 11 点）。** 白天测得再好也不算数。

## 说明

- 线路每个时段不一样，多测几次，晚高峰为准。
- 命令粘贴没反应或下载失败，换个时间再试，或到交流群问。

## 交流群

Pi 节点技术分享群：https://t.me/pinode0
