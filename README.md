# Pi节点VPS线路测试一键脚本：退款期内测出这台机器合不合格

退款期内先测再决定留不留。双向实测，不看商家宣传、不看 ping。
零输入：VPS 端粘一条命令，窗口会显示带 IP 的本地命令；本地复制粘贴，只看结果。

## 怎么用

### 1. VPS 端（二选一）

Linux（Ubuntu/Debian），SSH 登录后粘贴：

```bash
bash <(curl -fsSL https://cdn.jsdelivr.net/gh/xiaohu911/pi-node-network-test@ac5c8d748a64da3fbb39f126cb0a285f3cbe1f96/vps-test-server.sh)
```

Windows，右键 PowerShell 以管理员身份运行后粘贴：

```powershell
curl.exe -s -o vps-test-server.ps1 https://cdn.jsdelivr.net/gh/xiaohu911/pi-node-network-test@ac5c8d748a64da3fbb39f126cb0a285f3cbe1f96/vps-test-server.ps1; powershell -ExecutionPolicy Bypass -File .\vps-test-server.ps1
```

云安全组若有，控制台放行 TCP+UDP 15201。系统防火墙脚本自动临时放行，测完恢复。

### 2. 本地端（Windows）

复制 VPS 窗口显示的本地命令，粘到 PowerShell 运行。命令已带 IP，不用填任何东西。
显示「测试中，请稍后，预计1-2分钟...」等结果即可。回程命中自动传回，不用手填。

开着代理/VPN 时，脚本会问是否加临时直连：加了绕过代理真测，测完自动清理；不加成绩可能不准。

### 3. 测完

两端都会弹选项：

1. 保留工具并停止（下次免下载，回车默认）
2. 删除工具并停止

临时静态直连、防火墙规则不管选哪个都自动清理。30 分钟没测完自动停。

## 测什么

- 运营商与地区自动识别：联通看 9929、电信看 CN2、移动看 CMIN2
- 去程、回程精品段命中（回程测 5 次）
- UDP 双向丢包、TCP 双向速率与重传
- ping 只作参考

## 怎么看结果

评分 /9：去程 2 分、回程 2 分、UDP 3 分、TCP 2 分，每项得分扣分写在行尾。
≥7 适合，4–6 勉强，<4 不适合。预计在线率是估算区间，非官方承诺。
晚高峰（19:00–23:00）测的才准；其他时段偏乐观，必须晚高峰复测。

## 说明

- 单次测试是快照，线路按时段波动。
- 精品段靠特征 IP 识别，以 UDP/TCP 实测为准。
- 下载失败时，把命令里的 jsDelivr 链接换成 GitHub raw 链接再试。

## 交流群

Pi 节点技术分享群：https://t.me/pinode0
