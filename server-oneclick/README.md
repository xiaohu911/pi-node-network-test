# 服务端一键

VPS 上 root 运行，跑完自动装好并启动。换协议 = 重新运行脚本选另一个，旧端口自动回收。

## 一键复制（在 VPS 上粘贴运行）

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/xiaohu911/pi-node-network-test/main/server-oneclick/server.sh)
```

GitHub 直连慢时可用镜像源：

```bash
bash <(curl -fsSL https://cdn.jsdelivr.net/gh/xiaohu911/pi-node-network-test@main/server-oneclick/server.sh)
```

只装 OpenVPN 的轻量版：

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/xiaohu911/pi-node-network-test/main/server-oneclick/openvpn.sh)
```

## 合并脚本 server.sh

一个脚本全装完，顺序固定，不用分步拼：

1. **先装 OpenVPN**，装完提示复制客户端配置文件 `/root/pi.ovpn`（存档地址打印在屏幕上，
   IP/端口/协议已写好），复制好按回车继续；
2. **再装 frp**，打印本地 `frpc.toml` 完整全文（无注释，IP/端口/token/协议已填好），整段复制覆盖本地 `C:\frpc\frpc.toml` 就能直接用，不用改任何地方；
3. **最后系统优化**（BBR + fq、缓冲 64MiB、MTU 探测、Fast Open、连接队列等，
   写入 `/etc/sysctl.d/99-server-oneclick.conf`，立即生效一部分）；
4. **不自动重启**：先看完打印的 frpc.toml 配置、复制好 `/root/pi.ovpn`，确认没问题后
   自己手动输入 `reboot` 重启，系统优化重启后全部生效。两个服务都已设开机自启，重启后自动回来。

- **三项各自可跳过**：开头逐项问「装 OpenVPN 吗 / 装 frp 吗 / 装系统优化吗」，
  直接回车 = 装，输入 `n` = 跳过。跳过的不会动它原来的服务和配置；
  只跳系统优化时不用重启；三项全跳直接退出。也可以用环境变量跳过：
  `SKIP_OPENVPN=1`、`SKIP_FRP=1`、`SKIP_SYSOPT=1`。
- **先检测已有安装**：开头自动查 OpenVPN/frp 的运行进程路径、systemd 服务、配置文件
  （含装在 `/opt`、`/usr/local`、`/root` 等其他路径的旧版）。本脚本自己装的直接重跑换协议；
  检测到其他位置的旧装（真在跑或开机自启）会先问你：`1`/回车 = 跳过保留原来的（默认，完全不动），
  `2` = 替换（停掉并禁用旧服务/进程，配置先备份到 `/root/server-oneclick-backup-时间/`，程序文件不删）。
  只剩旧文件残留、没在跑没自启的不拦人，只提示保留不动。
  无人值守可用 `EXISTING_OPENVPN=skip|replace`、`EXISTING_FRP=skip|replace`。
- 开头选协议：`1 = TCP`（OpenVPN TCP + frp TCP），`2 = UDP/QUIC`（OpenVPN UDP + frp QUIC）。
  只装系统优化时不问协议和端口。
- 端口和 token：直接回车 = 随机高位端口 / 随机 token，也可以手动填自己的。

## openvpn.sh

只装 OpenVPN 的轻量版。选协议 `1 = TCP`、`2 = UDP`，端口回车随机或手动填，
跑完简短提醒客户端文件存档地址 `/root/pi.ovpn`。不需要 frp 时用这个；同样先检测已有 OpenVPN，其他路径旧装问跳过/替换（默认跳过）。

## 规则

- 随机端口：20000–59999 高位，避开 31400–31409 和已占用端口；手动端口 1024–65535，同样避开映射口。
- token：回车随机生成，只在运行结果打印；手动填至少 8 位，只用字母、数字和 `. _ -`。
- frp 版本钉住 0.72.1，不追最新，避免更新翻车。
- frp 只放行映射 3389、31400–31409；云安全组如有，手动放行打印的端口（另加 TCP 3389、31400–31409）。
- 换协议重跑后，OpenVPN 客户端文件会重新生成，要重新复制；frpc.toml 按新打印的整段复制覆盖。
- 脚本不含任何人的 IP、token 或密码，token 运行时在你自己的 VPS 上随机生成。
