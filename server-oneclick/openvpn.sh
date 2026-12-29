#!/bin/bash
# OpenVPN 服务端一键：一个脚本，协议二选一
# 用法：VPS 上 root 运行  bash openvpn.sh
# 换协议：重新运行本脚本选另一个，旧端口自动回收
set -e
[ "$(id -u)" = 0 ] || { echo "请用 root 运行"; exit 1; }

pick_port() {  # 随机高位端口：20000-59999，避开 31400-31409 和已占用
  while :; do
    p=$((20000 + RANDOM % 40000))
    if [ "$p" -ge 31400 ] && [ "$p" -le 31409 ]; then continue; fi
    if ss -tuln 2>/dev/null | grep -q ":$p "; then continue; fi
    echo "$p"; return
  done
}


cleanup_ovpn_fw() {  # 清旧 OpenVPN 防火墙残留：链还在时安装器会直接失败退出
  command -v iptables >/dev/null || return 0
  systemctl stop iptables-openvpn >/dev/null 2>&1 || true
  if [ -x /etc/iptables/rm-openvpn-rules.sh ]; then /etc/iptables/rm-openvpn-rules.sh >/dev/null 2>&1 || true; fi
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
ensure_tools() {  # Ubuntu/Debian：缺 curl/ss 就用 apt 补
  local miss=""
  for x in curl ss; do command -v "$x" >/dev/null || miss="$miss $x"; done
  [ -z "$miss" ] && return 0
  if command -v apt-get >/dev/null; then
    DEBIAN_FRONTEND=noninteractive apt-get update -qq >/dev/null 2>&1 || true
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq curl iproute2 ca-certificates >/dev/null 2>&1 || true
  fi
  for x in curl ss; do command -v "$x" >/dev/null || { echo "缺 $x 且装不上，请先 apt install curl iproute2 再跑"; exit 1; }; done
}

echo "========== OpenVPN 服务端一键 =========="
echo "选协议：1 = TCP    2 = UDP"
read -r -p "输入 1 或 2，直接回车默认 1：" CHOICE
CHOICE=${CHOICE:-1}
case "$CHOICE" in
  1) PROTO=tcp ;;
  2) PROTO=udp ;;
  *) echo "只能输入 1 或 2"; exit 1 ;;
esac
read -r -p "端口（直接回车 = 随机高位）：" PORT
if [ -n "$PORT" ]; then
  case "$PORT" in *[!0-9]*) echo "端口必须是数字"; exit 1;; esac
  if [ "$PORT" -lt 1024 ] || [ "$PORT" -gt 65535 ]; then echo "端口要在 1024-65535 之间"; exit 1; fi
  if [ "$PORT" -ge 31400 ] && [ "$PORT" -le 31409 ]; then echo "31400-31409 是节点映射口，不能用"; exit 1; fi
else
  PORT=$(pick_port)
fi
echo "本次设置：OpenVPN $PROTO，端口 $PORT"
ensure_tools

# 回收上次旧端口，停旧服务（和合并脚本 server.sh 共用状态文件，只动 OpenVPN 部分）
STATE=/etc/server-oneclick.state
OLD_FRP_PORT=""; OLD_FRP_FW=""
if [ -f "$STATE" ]; then
  . "$STATE"
  if [ -n "${OLD_OVPN_PORT:-}" ] && command -v iptables >/dev/null; then
    iptables -D INPUT -p "$OLD_OVPN_PROTO" --dport "$OLD_OVPN_PORT" -j ACCEPT 2>/dev/null || true
  fi
fi
systemctl stop openvpn-server@server 2>/dev/null || true
if ss -tuln 2>/dev/null | grep -q ":$PORT "; then echo "端口 $PORT 已被别的程序占用，换一个再跑"; exit 1; fi

curl -fsSL https://raw.githubusercontent.com/angristan/openvpn-install/master/openvpn-install.sh -o /tmp/openvpn-install.sh
cleanup_ovpn_fw
if [ -e /etc/openvpn/server/server.conf ]; then bash /tmp/openvpn-install.sh uninstall --force >/tmp/openvpn-uninstall.log 2>&1 || true; fi
cleanup_ovpn_fw
rm -f /root/pi.ovpn
bash /tmp/openvpn-install.sh install --port "$PORT" --protocol "$PROTO" --tls-sig crypt --cipher AES-128-GCM --client pi >/tmp/openvpn-install.log 2>&1 || { tail -20 /tmp/openvpn-install.log; exit 1; }

# 优化参数：小包不延迟、MTU 对齐、缓冲加大（TCP 版多一条 tcp-nodelay）
sed -i -E '/^(tcp-nodelay|tun-mtu|mssfix|sndbuf|rcvbuf|txqueuelen|explicit-exit-notify)( |$)/d' /etc/openvpn/server/server.conf
{
  if [ "$PROTO" = tcp ]; then echo "tcp-nodelay"; fi
  echo "tun-mtu 1400"; echo "mssfix 1360"
  echo "sndbuf 1048576"; echo "rcvbuf 1048576"; echo "txqueuelen 1000"
  if [ "$PROTO" = udp ]; then echo "explicit-exit-notify 1"; fi
} >> /etc/openvpn/server/server.conf
for f in /root/pi.ovpn /etc/openvpn/server/client-template.txt; do
  [ -f "$f" ] || continue
  sed -i -E '/^(tcp-nodelay|tun-mtu|mssfix|sndbuf|rcvbuf)( |$)/d' "$f"
  {
    if [ "$PROTO" = tcp ]; then echo "tcp-nodelay"; fi
    echo "tun-mtu 1400"; echo "mssfix 1360"
    echo "sndbuf 1048576"; echo "rcvbuf 1048576"
  } >> "$f"
done

# TCP 优化：BBR + fq
modprobe tcp_bbr 2>/dev/null || true
cat > /etc/sysctl.d/99-server-oneclick.conf <<'EOF'
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
net.ipv4.tcp_fastopen = 3
net.ipv4.tcp_mtu_probing = 1
net.core.rmem_max = 16777216
net.core.wmem_max = 16777216
net.ipv4.tcp_rmem = 4096 87380 16777216
net.ipv4.tcp_wmem = 4096 65536 16777216
EOF
sysctl -p /etc/sysctl.d/99-server-oneclick.conf >/dev/null 2>&1 || true
systemctl restart openvpn-server@server
sleep 1

# 放行防火墙
if command -v ufw >/dev/null && ufw status 2>/dev/null | grep -qw active; then ufw allow "$PORT/$PROTO"; fi
if command -v firewall-cmd >/dev/null && firewall-cmd --state >/dev/null 2>&1; then
  firewall-cmd --permanent --add-port="$PORT/$PROTO"; firewall-cmd --reload
fi
if command -v iptables >/dev/null; then
  iptables -C INPUT -p "$PROTO" --dport "$PORT" -j ACCEPT 2>/dev/null || iptables -I INPUT -p "$PROTO" --dport "$PORT" -j ACCEPT
fi
command -v netfilter-persistent >/dev/null && netfilter-persistent save >/dev/null 2>&1 || true
if [ -d /etc/iptables ] && command -v iptables-save >/dev/null; then iptables-save 2>/dev/null | grep -vE 'OPENVPN_INSTALL_FORWARD|10\.8\.0\.0/24' > /etc/iptables/rules.v4 2>/dev/null || true; fi  # OpenVPN 链由服务开机重建，存进去重启会撞 already exists
printf 'OLD_FRP_PORT=%s\nOLD_FRP_FW=%s\nOLD_OVPN_PORT=%s\nOLD_OVPN_PROTO=%s\n' \
  "$OLD_FRP_PORT" "$OLD_FRP_FW" "$PORT" "$PROTO" > "$STATE"

PUBIP=$(curl -4 -fsS -m 3 https://ip.sb 2>/dev/null || echo "你的VPS公网IP")
echo
echo "装好了：OpenVPN $PROTO，端口 $PORT，状态 $(systemctl is-active openvpn-server@server)"
echo "客户端文件存档地址：/root/pi.ovpn（下载导入即可，IP/端口/协议已写好：$PUBIP $PORT $PROTO）"
echo "提醒：云安全组如有，放行 $PROTO $PORT；换协议重跑本脚本，客户端文件会重新生成，要重新下载"
