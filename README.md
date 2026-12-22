# Pi节点VPS线路测试：退款期内测出这台机器合不合格

买了 VPS 先别急着搭。退款期内测一下，合格再留，不合格退。

## 怎么测

### 第一步：先在 VPS 上运行

VPS 是 Linux 系统，登录 VPS 后粘贴这一条：

```bash
bash <(curl -fsSL https://cdn.jsdelivr.net/gh/xiaohu911/pi-node-network-test@f17c808d3f5f0749ce95a978847d54e30258e4ea/vps-test-server.sh)
```

VPS 是 Windows 系统，在 VPS 上右键 PowerShell，选以管理员身份运行，再粘贴这一条（这条是 VPS 端的，不是家里电脑的）：

```powershell
curl.exe -s -o vps-test-server.ps1 https://cdn.jsdelivr.net/gh/xiaohu911/pi-node-network-test@f17c808d3f5f0749ce95a978847d54e30258e4ea/vps-test-server.ps1; powershell -ExecutionPolicy Bypass -File .\vps-test-server.ps1
```

如果云平台有安全组，去控制台放行 TCP+UDP 47101 和 TCP 47102 端口，来源填 0.0.0.0/0（全国各地都能连，测完自动停）。

### 第二步：复制 VPS运行窗口显示的本地命令

复制 VPS运行窗口显示的本地命令。家里电脑右键 PowerShell，选以管理员身份运行，再粘贴运行。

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
