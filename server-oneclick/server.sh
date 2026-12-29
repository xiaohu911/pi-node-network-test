#!/bin/bash
# 服务端一键（合并版）：OpenVPN 先装 → frp → 系统优化 → 倒计时重启（三项各自可跳过）
# 用法：VPS 上 root 运行  bash server.sh
# 换协议：重新运行本脚本，选另一个协议即可，旧端口自动回收
# 测试用：NO_REBOOT=1 bash server.sh   （只装不重启）
# 跳过某项：开头逐项询问，回车=装，输入 n=跳过；也可 SKIP_OPENVPN=1 / SKIP_FRP=1 / SKIP_SYSOPT=1
set -e
[ "$(id -u)" = 0 ] || { echo "请用 root 运行"; exit 1; }

pick_port() {  # 随机高位端口：20000-59999，避开 31400-31409 和已占用
  while :; do
    p=$((20000 + RANDOM % 40000))
    if [ "$p" -ge 31400 ] && [ "$p" -le 31409 ]; then continue; fi
    if [ "$p" = "${1:-}" ]; then continue; fi
    if ss -tuln 2>/dev/null | grep -q ":$p "; then continue; fi
    echo "$p"; return
  done
}
check_port() {  # 手动端口校验：1024-65535，不能是 3389 和 31400-31409
  case "$1" in ''|*[!0-9]*) echo "端口必须是数字"; exit 1;; esac
  if [ "$1" -lt 1024 ] || [ "$1" -gt 65535 ]; then echo "端口要在 1024-65535 之间"; exit 1; fi
  if [ "$1" = 3389 ]; then echo "3389 是远程桌面映射口，不能用"; exit 1; fi
  if [ "$1" -ge 31400 ] && [ "$1" -le 31409 ]; then echo "31400-31409 是节点映射口，不能用"; exit 1; fi
}
open_fw() {  # 放行一个端口：$1=协议 $2=端口
  if command -v ufw >/dev/null && ufw status 2>/dev/null | grep -qw active; then ufw allow "$2/$1" >/dev/null; fi
  if command -v firewall-cmd >/dev/null && firewall-cmd --state >/dev/null 2>&1; then
    firewall-cmd --permanent --add-port="$2/$1" >/dev/null; firewall-cmd --reload >/dev/null
  fi
  if command -v iptables >/dev/null; then
    iptables -C INPUT -p "$1" --dport "$2" -j ACCEPT 2>/dev/null || iptables -I INPUT -p "$1" --dport "$2" -j ACCEPT
  fi
}
save_fw() {
  command -v netfilter-persistent >/dev/null && netfilter-persistent save >/dev/null 2>&1 || true
  if [ -d /etc/iptables ] && command -v iptables-save >/dev/null; then
    # OpenVPN 的链/规则由 iptables-openvpn 服务开机自己重建，不能存进 rules.v4：
    # 存了的话重启恢复时链已存在，服务会报 already exists 起不来（东京实锤）
    iptables-save 2>/dev/null | grep -vE 'OPENVPN_INSTALL_FORWARD|10\.8\.0\.0/24' > /etc/iptables/rules.v4 2>/dev/null || true
  fi
}
cleanup_ovpn_fw() {  # 清旧 OpenVPN 防火墙残留：链还在时安装器会直接失败退出
  command -v iptables >/dev/null || return 0
  systemctl stop iptables-openvpn >/dev/null 2>&1 || true
  if [ -x /etc/iptables/rm-openvpn-rules.sh ]; then /etc/iptables/rm-openvpn-rules.sh >/dev/null 2>&1 || true; fi
  # 旧版卸载没清干净、rules.v4 恢复等残留：逐条删引用残留链/10.8 网段的规则，删到没有为止
  local t c line
  for t in filter nat; do
    for c in INPUT FORWARD POSTROUTING; do
      while line=$(iptables -t "$t" -S "$c" 2>/dev/null | grep -E 'OPENVPN_INSTALL_FORWARD|10\.8\.0\.0/24' | head -1); [ -n "$line" ]; do
        eval "iptables -t $t ${line/#-A/-D}" >/dev/null 2>&1 || break
      done
    done
  done
  iptables -F OPENVPN_INSTALL_FORWARD >/dev/null 2>&1 || true
  iptables -X OPENVPN_INSTALL_FORWARD >/dev/null 2>&1 || true
}
ensure_tools() {  # Ubuntu/Debian 常规系统：缺 curl/ss/tar 就用 apt 补（最小化镜像常见）
  local miss=""
  for x in curl ss tar; do command -v "$x" >/dev/null || miss="$miss $x"; done
  [ -z "$miss" ] && return 0
  if command -v apt-get >/dev/null; then
    echo "缺工具$miss，用 apt 安装…"
    DEBIAN_FRONTEND=noninteractive apt-get update -qq >/dev/null 2>&1 || true
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq curl iproute2 tar ca-certificates >/dev/null 2>&1 || true
  fi
  for x in curl ss tar; do command -v "$x" >/dev/null || { echo "缺 $x 且装不上，请先手动安装再跑（Ubuntu/Debian：apt install curl iproute2 tar）"; exit 1; }; done
}

ask_install() {  # $1=名称 $2=跳过环境变量名；回车=装，n=跳过
  if [ -n "${!2:-}" ]; then echo "跳过 $1（$2 已设置）"; return 1; fi
  read -r -p "装 $1 吗？直接回车 = 装，输入 n = 跳过：" ans
  case "$ans" in n|N|no|NO) echo "跳过 $1"; return 1;; *) return 0;; esac
}

echo "========== 服务端一键（OpenVPN + frp + 系统优化）=========="
echo "顺序：先装 OpenVPN 并提示复制配置，再装 frp，最后系统优化并倒计时重启"
echo "不想装哪项就在下面输入 n 跳过，跳过的不会动它原来的服务和配置"
DO_OVPN=0; DO_FRP=0; DO_SYSOPT=0
if ask_install "OpenVPN" SKIP_OPENVPN; then DO_OVPN=1; fi
if ask_install "frp" SKIP_FRP; then DO_FRP=1; fi
if ask_install "系统优化" SKIP_SYSOPT; then DO_SYSOPT=1; fi
if [ "$DO_OVPN" = 0 ] && [ "$DO_FRP" = 0 ] && [ "$DO_SYSOPT" = 0 ]; then
  echo "三项都跳过了，没什么可装，退出"; exit 0
fi
OVPN_PROTO=""; FRP_PROTO=""; FRP_FW=""; OVPN_PORT=""; FRP_PORT=""; TOKEN=""
if [ "$DO_OVPN" = 1 ] || [ "$DO_FRP" = 1 ]; then
  echo "选协议：1 = TCP（OpenVPN 走 TCP，frp 走 TCP）"
  echo "        2 = UDP/QUIC（OpenVPN 走 UDP，frp 走 QUIC）"
  read -r -p "输入 1 或 2，直接回车默认 1：" CHOICE
  CHOICE=${CHOICE:-1}
  case "$CHOICE" in
    1) OVPN_PROTO=tcp; FRP_PROTO=tcp;  FRP_FW=tcp ;;
    2) OVPN_PROTO=udp; FRP_PROTO=quic; FRP_FW=udp ;;
    *) echo "只能输入 1 或 2"; exit 1 ;;
  esac
fi
if [ "$DO_OVPN" = 1 ]; then
  read -r -p "OpenVPN 端口（直接回车 = 随机高位）：" OVPN_PORT
  if [ -n "$OVPN_PORT" ]; then check_port "$OVPN_PORT"; else OVPN_PORT=$(pick_port); fi
fi
if [ "$DO_FRP" = 1 ]; then
  read -r -p "frp 端口（直接回车 = 随机高位）：" FRP_PORT
  if [ -n "$FRP_PORT" ]; then check_port "$FRP_PORT"; else FRP_PORT=$(pick_port "$OVPN_PORT"); fi
  if [ -n "$OVPN_PORT" ] && [ "$FRP_PORT" = "$OVPN_PORT" ]; then echo "两个端口不能相同"; exit 1; fi
  read -r -p "frp token 密码（直接回车 = 随机生成）：" TOKEN
  if [ -z "$TOKEN" ]; then
    TOKEN=$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')
  else
    case "$TOKEN" in *[!A-Za-z0-9._-]*) echo "token 只能用字母、数字和 . _ -"; exit 1;; esac
    if [ "${#TOKEN}" -lt 8 ]; then echo "token 至少 8 位"; exit 1; fi
  fi
fi
echo "本次设置：OpenVPN=$([ "$DO_OVPN" = 1 ] && echo "$OVPN_PROTO:$OVPN_PORT" || echo 跳过) / frp=$([ "$DO_FRP" = 1 ] && echo "$FRP_PROTO:$FRP_PORT" || echo 跳过) / 系统优化=$([ "$DO_SYSOPT" = 1 ] && echo 装 || echo 跳过)"
if [ "$DO_OVPN" = 1 ] || [ "$DO_FRP" = 1 ]; then ensure_tools; fi
PUBIP=$(curl -4 -fsS -m 3 https://ip.sb 2>/dev/null || echo "改成你的VPS公网IP")

# 回收上次旧端口，停旧服务（换协议靠重跑）
STATE=/etc/server-oneclick.state
OLD_FRP_PORT=""; OLD_FRP_FW=""; OLD_OVPN_PORT=""; OLD_OVPN_PROTO=""
if [ -f "$STATE" ]; then . "$STATE"; fi
if command -v iptables >/dev/null; then
  if [ "$DO_FRP" = 1 ] && [ -n "${OLD_FRP_PORT:-}" ]; then iptables -D INPUT -p "$OLD_FRP_FW" --dport "$OLD_FRP_PORT" -j ACCEPT 2>/dev/null || true; fi
  if [ "$DO_OVPN" = 1 ] && [ -n "${OLD_OVPN_PORT:-}" ]; then iptables -D INPUT -p "$OLD_OVPN_PROTO" --dport "$OLD_OVPN_PORT" -j ACCEPT 2>/dev/null || true; fi
fi
if [ "$DO_OVPN" = 1 ]; then systemctl stop openvpn-server@server 2>/dev/null || true; fi
if [ "$DO_FRP" = 1 ]; then systemctl stop frps 2>/dev/null || true; fi
for p in "$OVPN_PORT" "$FRP_PORT"; do
  [ -n "$p" ] || continue
  if ss -tuln 2>/dev/null | grep -q ":$p "; then echo "端口 $p 已被别的程序占用，换一个再跑"; exit 1; fi
done
save_state() {  # 只更新本次装了的，跳过的保留旧记录
  if [ "$DO_FRP" = 1 ]; then OLD_FRP_PORT=$FRP_PORT; OLD_FRP_FW=$FRP_FW; fi
  if [ "$DO_OVPN" = 1 ]; then OLD_OVPN_PORT=$OVPN_PORT; OLD_OVPN_PROTO=$OVPN_PROTO; fi
  printf 'OLD_FRP_PORT=%s\nOLD_FRP_FW=%s\nOLD_OVPN_PORT=%s\nOLD_OVPN_PROTO=%s\n' \
    "$OLD_FRP_PORT" "$OLD_FRP_FW" "$OLD_OVPN_PORT" "$OLD_OVPN_PROTO" > "$STATE"
}

# ---------- 第一步：OpenVPN 先装（单用户，客户端文件 /root/pi.ovpn）----------
if [ "$DO_OVPN" = 1 ]; then
echo
echo "----- 第一步：安装 OpenVPN -----"
curl -fsSL https://raw.githubusercontent.com/angristan/openvpn-install/master/openvpn-install.sh -o /tmp/openvpn-install.sh
cleanup_ovpn_fw
if [ -e /etc/openvpn/server/server.conf ]; then bash /tmp/openvpn-install.sh uninstall --force >/tmp/openvpn-uninstall.log 2>&1 || true; fi
cleanup_ovpn_fw
rm -f /root/pi.ovpn
bash /tmp/openvpn-install.sh install --port "$OVPN_PORT" --protocol "$OVPN_PROTO" --tls-sig crypt --cipher AES-128-GCM --client pi >/tmp/openvpn-install.log 2>&1 || { tail -20 /tmp/openvpn-install.log; echo "详细日志：/root/openvpn-install.log"; exit 1; }
# 优化参数：小包不延迟、MTU 对齐、缓冲加大（TCP 版多一条 tcp-nodelay）
sed -i -E '/^(tcp-nodelay|tun-mtu|mssfix|sndbuf|rcvbuf|txqueuelen|explicit-exit-notify)( |$)/d' /etc/openvpn/server/server.conf
{
  if [ "$OVPN_PROTO" = tcp ]; then echo "tcp-nodelay"; fi
  echo "tun-mtu 1400"; echo "mssfix 1360"
  echo "sndbuf 1048576"; echo "rcvbuf 1048576"; echo "txqueuelen 1000"
  if [ "$OVPN_PROTO" = udp ]; then echo "explicit-exit-notify 1"; fi
} >> /etc/openvpn/server/server.conf
for f in /root/pi.ovpn /etc/openvpn/server/client-template.txt; do
  [ -f "$f" ] || continue
  sed -i -E '/^(tcp-nodelay|tun-mtu|mssfix|sndbuf|rcvbuf)( |$)/d' "$f"
  {
    if [ "$OVPN_PROTO" = tcp ]; then echo "tcp-nodelay"; fi
    echo "tun-mtu 1400"; echo "mssfix 1360"
    echo "sndbuf 1048576"; echo "rcvbuf 1048576"
  } >> "$f"
done
systemctl enable --now openvpn-server@server >/dev/null 2>&1 || systemctl restart openvpn-server@server
open_fw "$OVPN_PROTO" "$OVPN_PORT"; save_fw
sleep 1
echo "OpenVPN 装好了：$OVPN_PROTO，端口 $OVPN_PORT，状态 $(systemctl is-active openvpn-server@server)"
echo "★ 客户端配置文件存档地址：/root/pi.ovpn"
echo "★ 请先把这个文件复制/下载到本地电脑，导入 OpenVPN 就能连（IP/端口/协议已写好）"
grep -E '^remote ' /root/pi.ovpn || true
echo "提醒：云安全组如有，放行 $OVPN_PROTO $OVPN_PORT"
if [ -t 0 ] && [ -z "${SKIP_PAUSE:-}" ] && { [ "$DO_FRP" = 1 ] || [ "$DO_SYSOPT" = 1 ]; }; then
  read -r -p "复制好后按回车，继续下一步（还没复制就先复制，别急）：" _ || true
fi
save_state
else
echo
echo "----- 第一步：OpenVPN 已跳过，原来的不动 -----"
fi

# ---------- 第二步：frp（版本钉住 0.72.1，不追最新防翻车）----------
if [ "$DO_FRP" = 1 ]; then
echo
echo "----- 第二步：安装 frp -----"
arch=$(uname -m); case $arch in x86_64) a=amd64;; aarch64|arm64) a=arm64;; *) echo "不支持架构 $arch"; exit 1;; esac
mkdir -p /usr/local/frp /etc/frp
curl -fsSL "https://github.com/fatedier/frp/releases/download/v0.72.1/frp_0.72.1_linux_${a}.tar.gz" -o /tmp/frp.tar.gz
tar -xzf /tmp/frp.tar.gz -C /tmp
install -m 755 "/tmp/frp_0.72.1_linux_${a}/frps" /usr/local/frp/frps
{
  echo 'bindAddr = "0.0.0.0"'
  echo "bindPort = $FRP_PORT"
  if [ "$FRP_PROTO" = quic ]; then echo "quicBindPort = $FRP_PORT"; fi
  echo 'auth.method = "token"'
  echo "auth.token = \"$TOKEN\""
  if [ "$FRP_PROTO" = tcp ]; then echo 'transport.tls.force = true'; fi
  echo 'allowPorts = [ { single = 3389 }, { start = 31400, end = 31409 } ]'
  echo 'maxPortsPerClient = 11'
  if [ "$FRP_PROTO" = quic ]; then
    echo 'transport.quic.keepalivePeriod = 10'
    echo 'transport.quic.maxIdleTimeout = 180'
    echo 'transport.quic.maxIncomingStreams = 10000'
  fi
  echo 'log.to = "/var/log/frps.log"'
  echo 'log.level = "info"'
  echo 'log.maxDays = 3'
  echo 'log.disablePrintColor = true'
} > /etc/frp/frps.toml
chmod 600 /etc/frp/frps.toml
cat > /etc/systemd/system/frps.service <<'EOF'
[Unit]
Description=frps
After=network.target
[Service]
ExecStart=/usr/local/frp/frps -c /etc/frp/frps.toml
Restart=always
RestartSec=3
[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
/usr/local/frp/frps verify -c /etc/frp/frps.toml
systemctl enable --now frps
open_fw "$FRP_FW" "$FRP_PORT"; open_fw tcp 3389; open_fw tcp 31400:31409; save_fw
save_state
echo "frp 装好了：$FRP_PROTO，端口 $FRP_PORT，状态 $(systemctl is-active frps)"
echo "提醒：云安全组如有，放行 $FRP_FW $FRP_PORT、TCP 3389、TCP 31400-31409"
echo
echo "----- 本地 frpc.toml 全文（复制到本地 C:\\frpc\\frpc.toml）-----"
cat <<EOF
# ↓↓↓ 只核对这 4 处，和服务端打印的一模一样才能连 ↓↓↓
serverAddr = "$PUBIP"        # ← 改这里：你的 VPS 公网 IP
serverPort = $FRP_PORT       # ← 改这里：frp 端口，要和服务端一致
auth.method = "token"        # 固定写法，不用改
auth.token = "$TOKEN"        # ← 改这里：token 密码，要和服务端一致
transport.protocol = "$FRP_PROTO"   # ← 改这里：协议，1=TCP 时写 tcp，2=QUIC 时写 quic
EOF
if [ "$FRP_PROTO" = tcp ]; then
  echo 'transport.tls.enable = true   # TCP 版加密，固定写法，不用改'
else
  cat <<'EOF'
transport.quic.keepalivePeriod = 10      # QUIC 保活，固定写法，不用改
transport.quic.maxIdleTimeout = 180      # QUIC 超时，固定写法，不用改
transport.quic.maxIncomingStreams = 10000 # QUIC 连接数，固定写法，不用改
EOF
fi
for p in 3389 31400 31401 31402 31403 31404 31405 31406 31407 31408 31409; do
cat <<EOF

[[proxies]]              # 下面是端口映射，整段不用改
name = "tcp-$p"
type = "tcp"
localIP = "127.0.0.1"
localPort = $p
remotePort = $p
EOF
done

else
echo
echo "----- 第二步：frp 已跳过，原来的不动 -----"
fi

# ---------- 第三步：系统优化（最后装，重启后全部生效）----------
if [ "$DO_SYSOPT" = 1 ]; then
echo
echo "----- 第三步：系统优化 -----"
modprobe tcp_bbr 2>/dev/null || true
cat > /etc/sysctl.d/99-server-oneclick.conf <<'EOF'
# BBR 拥塞控制 + fq 队列：跨境丢包时吞吐和延迟都更好
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
# 空闲后不重新慢启动，长连接恢复更快
net.ipv4.tcp_slow_start_after_idle = 0
# 自动探测路径 MTU，避免黑洞
net.ipv4.tcp_mtu_probing = 1
# TCP Fast Open：少一次握手往返
net.ipv4.tcp_fastopen = 3
# 收发缓冲上限加大到 64MiB，高延迟大带宽才跑得满
net.core.rmem_max = 67108864
net.core.wmem_max = 67108864
net.ipv4.tcp_rmem = 4096 87380 67108864
net.ipv4.tcp_wmem = 4096 65536 67108864
net.ipv4.udp_rmem_min = 8192
net.ipv4.udp_wmem_min = 8192
# 连接队列和网卡积压加大，握手突发不丢
net.core.somaxconn = 8192
net.core.netdev_max_backlog = 8192
net.ipv4.tcp_max_syn_backlog = 8192
# TIME_WAIT 快速回收，短连接多时不占端口
net.ipv4.tcp_tw_reuse = 1
net.ipv4.tcp_fin_timeout = 15
# 保活探活，死连接早发现
net.ipv4.tcp_keepalive_time = 600
net.ipv4.tcp_keepalive_intvl = 30
net.ipv4.tcp_keepalive_probes = 5
EOF
sysctl -p /etc/sysctl.d/99-server-oneclick.conf >/dev/null 2>&1 || true
echo "系统优化已写入并立即生效一部分（BBR=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo 未知)），重启后全部生效"
else
echo
echo "----- 第三步：系统优化已跳过 -----"
fi

# ---------- 完成 + 5 秒倒计时重启（可取消）----------
echo
echo "================ 全部装好了 ================"
if [ "$DO_OVPN" = 1 ]; then echo "OpenVPN：$OVPN_PROTO $OVPN_PORT，状态 $(systemctl is-active openvpn-server@server)，客户端文件 /root/pi.ovpn"; else echo "OpenVPN：已跳过（原来的不动）"; fi
if [ "$DO_FRP" = 1 ]; then echo "frp：$FRP_PROTO $FRP_PORT，状态 $(systemctl is-active frps)，本地 frpc.toml 按上面打印的对齐 4 处"; else echo "frp：已跳过（原来的不动）"; fi
if [ "$DO_SYSOPT" = 1 ]; then echo "系统优化：已写入，重启后全部生效；装好的服务都已设开机自启，重启后自动回来"; else echo "系统优化：已跳过，不需要重启"; fi
echo "换协议：重新运行本脚本选另一个，旧端口自动回收；OpenVPN 客户端文件会重新生成，要重新复制"
echo "=============================================="
if [ "$DO_SYSOPT" = 0 ]; then
  echo "没装系统优化，不用重启，装好的已经在跑了"
  exit 0
fi
if [ -n "${NO_REBOOT:-}" ]; then
  echo "NO_REBOOT 已设置：不重启。手动重启命令：reboot"
  exit 0
fi
echo
echo "5 秒后自动重启完成优化。想取消：按 c 或 n，或按 Ctrl+C"
for i in 5 4 3 2 1; do
  printf '\r%d 秒后重启…（按 c 取消）' "$i"
  key=""
  if [ -t 0 ]; then read -r -t 1 -n 1 key 2>/dev/null || true; else sleep 1; fi
  case "$key" in
    c|C|n|N) echo; echo "已取消重启。优化已写入，下次手动重启（reboot）后全部生效"; exit 0 ;;
  esac
done
echo
echo "现在重启…"
systemctl reboot || reboot
