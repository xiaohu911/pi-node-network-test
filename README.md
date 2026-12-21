# Pi节点VPS线路测试一键脚本：退款期内测出这台机器合不合格

刚买了 VPS、还在可退期内？先测再决定留不留。双向实测这台机器适不适合你家宽带、合不合格，不用等结算了才发现选错机。不看商家宣传、不看 ping。
全程免安装、零输入：VPS 端粘一条命令，它会显示带 IP 的本地端命令，本地粘上只看结果，测完自动清理。

## 怎么用（两个动作）

### 1. VPS 端（按 VPS 系统选一条）

Linux（Ubuntu/Debian）：SSH 登录 VPS，粘贴运行：

```bash
bash <(curl -fsSL https://cdn.jsdelivr.net/gh/xiaohu911/pi-node-network-test@8c84e3a2fdcc4855f8c7ca47a38851290e6b5ee2/vps-test-server.sh)
```

Windows：远程桌面登录 VPS，右键 PowerShell 选以管理员身份运行，粘贴运行：

```powershell
curl.exe -s -o vps-test-server.ps1 https://cdn.jsdelivr.net/gh/xiaohu911/pi-node-network-test@8c84e3a2fdcc4855f8c7ca47a38851290e6b5ee2/vps-test-server.ps1; powershell -ExecutionPolicy Bypass -File .\vps-test-server.ps1
```

iperf3 原本有就直接用；没有就临时安装/下载，测完自动卸载/删除。
VPS 系统防火墙由脚本自动临时放行 TCP+UDP 15201，测完自动恢复；阿里云/腾讯云等云厂商安全组在机器外面脚本够不着，若有安全组请在控制台放行 TCP+UDP 15201。

不用选菜单，脚本按顺序向导走：

1. 显示带本机 IP 的本地端一条命令，复制到本地电脑 PowerShell 粘贴运行
2. 本地连进来后 VPS 自动测回程，命中数自动传回本地，不用填 IP、不用填命中数
3. 本地显示「测试中，请稍后，预计1-2分钟...」，测完直接出结论
4. 本地测完 VPS 窗口自动弹选项：保留工具并停止 / 删除工具并停止，选完自动停服务、恢复防火墙

测试端口对公网开放、无口令，脚本设了 30 分钟自动停并清理；本地测完会自动弹选项停掉，也可按 Ctrl+C 停，别开着过夜被人蹭带宽。

### 2. 本地端（Windows）

打开 PowerShell，粘贴运行：

```powershell
curl.exe -s -o home-test.ps1 https://cdn.jsdelivr.net/gh/xiaohu911/pi-node-network-test@8c84e3a2fdcc4855f8c7ca47a38851290e6b5ee2/home-test.ps1; powershell -ExecutionPolicy Bypass -File .\home-test.ps1
```

iperf3 绿色版自动下载到临时目录、测完自动删除，不用自备、不用安装。
VPS 端显示的命令已带 IP，粘贴运行后零输入，只看结果。开着代理/VPN 全隧道时脚本会检测并询问：选加临时直连（需管理员 PowerShell）就绕过代理真测、测完自动删除恢复；选不加则照常测但成绩可能不准。

> 上面用的是 jsDelivr CDN，国内一般能打开。若下载失败，把链接里的
> `cdn.jsdelivr.net/gh/xiaohu911/pi-node-network-test@main`
> 换成 `raw.githubusercontent.com/xiaohu911/pi-node-network-test/main` 再试。

## 测什么

- **运营商/地区分类**：自动识别本地是联通/电信/移动及省市，不手动问省市；识别不了只选运营商。
  精品段标准按运营商分开看：联通看 9929 `218.105.*`、电信看 CN2 `59.43.*`、移动看 CMIN2 `223.120.*`；
  路上见到别家精品段不算数。结论只对同地区、同运营商有参考。
- 去程路由精品段识别（按上面运营商标准）
- 回程 5 次 traceroute 精品命中率（VPS 自动测、命中数自动传回本地；混合池按流抽签，测一次会看错）
- UDP 双向真丢包（5Mbps × 10 秒/向）
- TCP 双向速率达成 + 重传率（限速 10Mbps × 10 秒/向；上行重传读 Windows 系统计数器实测）
- ping 只作参考，不作依据

## 怎么看结果

评分 /9：去程精品 2 分、回程命中 2 分、UDP 丢包 3 分、TCP 速率达成与重传 2 分。
≥7 适合，4–6 勉强，<4 不适合。
报告附**预计昨日在线率区间**（估算参考，非官方承诺）：干净日基础扣约21-24分钟为台账观察猜想，
再按 UDP 丢包、TCP 速率/重传、精品命中、ping 档位加扣，给区间不给单点。
**时段感知**：晚高峰（19:00–23:00）测的才准；平常时段/深夜同样数据评分打折、
适合降为勉强待复测、估算区间放宽偏乐观，必须晚高峰复测。

报告里固定提醒：分时段测试、晚高峰必测，白天结果不能代替晚高峰。

## 群里互换数据（可选）

测完报告末尾会自动生成三行，地区运营商和脚本评分已填好。愿意的话贴回群里，
第二天把官方昨日在线率补上就行，不用手填一堆数值。评分对真实攒够样本，大家心里更有数，
同地区同运营商的群友也能直接参考。

## 已知局限

- 精品段识别靠特征 IP 段，商家路由多变，识别不到不等于一定没有，以 UDP/TCP 实测为准。
- 运营商/地区自动识别走出口 IP 查询（ip-api.com），开代理/VPN 时会识别错，脚本会提醒关代理或手动填。
- 代理/TUN 全隧道下可选临时静态直连测（用户自己决定，测完自动恢复）；现役中转机加直连可能晃动连接，脚本里有警告确认。
- TCP 上行重传读 Windows 系统计数器差值（含测试窗口内本机其他流量，约数）；下行重传由 VPS 端统计，Windows 版 VPS 不报时以速率达成看。
- 单次测试是快照；线路按时段波动，晚高峰复测不可省。

## 交流群

Pi 节点技术分享群：https://t.me/pinode0
