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

# ---------- 检测已有安装（包括装在其他路径的）----------
# 本脚本标准位置：OpenVPN=/etc/openvpn/server/server.conf + openvpn-server@server 服务
#                 frp=/usr/local/frp/frps + /etc/frp/frps.toml + frps 服务
# 其他路径的旧进程/服务/配置会抢端口、开机自启打架：检测到先让用户选跳过还是替换
# 无人值守可用 EXISTING_OPENVPN=skip|replace
proc_paths() {  # $1=进程名：打印正在运行的程序完整路径
  local p exe list d
  if command -v pgrep >/dev/null; then list=$(pgrep -x "$1" 2>/dev/null || true)
  else list=""; for d in /proc/[0-9]*; do [ "$(cat "$d/comm" 2>/dev/null)" = "$1" ] && list="$list ${d#/proc/}"; done; fi
  for p in $list; do
    exe=$(readlink "/proc/$p/exe" 2>/dev/null || true)
    [ -n "$exe" ] && echo "$exe (PID $p)"
  done
}
unit_names() {  # $1=匹配模式：打印相关 systemd 服务名（文件+实例，去重）
  { systemctl list-unit-files --no-legend "$1" 2>/dev/null | awk '{print $1}'
    systemctl list-units --all --no-legend "$1" 2>/dev/null | awk '{print $1}'
  } | sort -u
}
find_other_files() {  # 在常见位置找文件（排除本脚本的备份目录）：$@=文件名
  local n
  for n in "$@"; do
    find /opt /usr/local /root /home -maxdepth 4 -name "$n" -type f 2>/dev/null | grep -vE 'server-oneclick-backup|/root/backup-' || true
  done
}
ask_replace() {  # $1=名称 $2=检测说明 $3=环境变量名；选替换返回0，跳过返回1（默认跳过，保安全）
  echo "⚠ 检测到这台机器已有 $1，不是本脚本装的（或装在其他位置）："
  printf '%s\n' "$2" | sed '/^$/d; s/^/    /'
  echo "    跳过 = 保留原来的，完全不动它"
  echo "    替换 = 停掉并禁用原来的（配置先备份，程序文件不删），再装本脚本的"
  if [ -n "${!3:-}" ]; then
    case "${!3}" in replace) echo "    按 $3=replace：替换"; return 0;; *) echo "    按 $3：跳过"; return 1;; esac
  fi
  read -r -p "输入 1 = 跳过保留原来的（直接回车默认），2 = 替换掉原来的：" ans
  case "$ans" in 2) echo "选择替换 $1"; return 0;; *) echo "选择跳过 $1，保留原来的"; return 1;; esac
}
backup_old() {  # $1=标签，其余=要备份的文件/目录；打印备份目录
  local bk="/root/server-oneclick-backup-$(date +%Y%m%d-%H%M%S)-$1" f
  mkdir -p "$bk"
  for f in "${@:2}"; do [ -e "$f" ] && cp -a --parents "$f" "$bk/" 2>/dev/null || true; done
  echo "$bk"
}
detect_ovpn() {
  OVPN_OWN=0; OVPN_OTHER=""; OVPN_OTHER_UNITS=""; OVPN_OTHER_FILES=""; OVPN_LEFTOVER=""; local files=""
  [ -e /etc/openvpn/server/server.conf ] && OVPN_OWN=1
  local line u f
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    case "$line" in /usr/sbin/openvpn*|/usr/bin/openvpn*) ;; *) OVPN_OTHER="$OVPN_OTHER
正在运行的程序：$line";; esac
  done <<EOF
$(proc_paths openvpn)
EOF
  for u in $(unit_names '*openvpn*.service'); do
    case "$u" in openvpn-server@.service|openvpn-server@server.service|openvpn@.service|openvpn-client@.service|openvpn.service|iptables-openvpn.service) ;;
      *) if [ "$(systemctl is-enabled "$u" 2>/dev/null)" = enabled ] || [ "$(systemctl is-active "$u" 2>/dev/null)" = active ]; then
           OVPN_OTHER_UNITS="$OVPN_OTHER_UNITS $u"; OVPN_OTHER="$OVPN_OTHER
systemd 服务：$u（开机自启/正在运行）"
         fi;; esac
  done
  for f in $(find /etc/openvpn -maxdepth 2 -name '*.conf' 2>/dev/null | grep -v '^/etc/openvpn/server/' || true) \
           $(find_other_files 'openvpn*.conf' 'server.conf' | grep -iE 'openvpn|ovpn' || true); do
    OVPN_OTHER_FILES="$OVPN_OTHER_FILES $f"; files="$files
配置文件：$f"
  done
  for f in $(find_other_files openvpn | grep -vE '^/usr/(s?bin)/openvpn$' || true); do
    files="$files
程序文件：$f"
  done
  if [ -n "$OVPN_OTHER" ]; then OVPN_OTHER="$OVPN_OTHER$files"; elif [ -n "$files" ]; then OVPN_LEFTOVER="$files"; OVPN_OTHER_FILES=""; fi
}
replace_ovpn() {  # 停掉并禁用旧 OpenVPN（配置先备份，程序文件不删）
  local bk u
  bk=$(backup_old openvpn /etc/openvpn $OVPN_OTHER_FILES)
  echo "替换旧 OpenVPN：配置已备份到 $bk，正在停旧服务/进程…"
  for u in $OVPN_OTHER_UNITS; do systemctl disable --now "$u" >/dev/null 2>&1 || true; done
  systemctl stop 'openvpn@*' >/dev/null 2>&1 || true
  pkill -x openvpn >/dev/null 2>&1 || true; sleep 1; pkill -9 -x openvpn >/dev/null 2>&1 || true
  cleanup_ovpn_fw
  echo "旧 OpenVPN 已停（程序文件保留未删，开机不会再自启）"
}

echo "========== OpenVPN 服务端一键 =========="
detect_ovpn
echo "检测已有安装：OpenVPN=$([ "$OVPN_OWN" = 1 ] && echo 本脚本装的 || echo 无)$([ -n "$OVPN_OTHER" ] && echo +其他位置旧装)"
if [ -n "$OVPN_LEFTOVER" ]; then echo "发现 OpenVPN 旧文件残留（没在跑、没开机自启，不影响安装，保留不动）：$(echo "$OVPN_LEFTOVER" | tr '\n' ' ')"; fi
REPLACE_OVPN=0
if [ -n "$OVPN_OTHER" ]; then
  if ask_replace "OpenVPN" "$OVPN_OTHER" EXISTING_OPENVPN; then REPLACE_OVPN=1
  else echo "已跳过：保留原来的 OpenVPN，不动它，退出"; exit 0; fi
fi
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
if [ "$REPLACE_OVPN" = 1 ]; then replace_ovpn; fi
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
