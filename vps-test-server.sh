#!/usr/bin/env bash
# Pi节点VPS线路测试 - VPS 端（Ubuntu / Debian 通用，免安装残留）
# 用法：见 README 一行命令。启动后按顺序向导走，不用选菜单：
#       自动起测试服务 -> 去本地跑本地端 -> 自动拿来源 IP 测回程 -> 保持运行。
#       本地测完自动弹工具去留选项（默认保留免重装），也可按 Ctrl+C，或等 30 分钟自动停；防火墙规则一并恢复。
set -u
PORT="${PORT:-47101}"
EDITION="${1:-intl}"  # domestic=国内版只打印国内版本地命令，intl=国际版
# 本地端命令固定指向本版发布提交，防 raw main 缓存下到旧版与 VPS 端端口不匹配。
# 发版流程：先推脚本拿到提交号，再把此处与 README 同步成该提交号后二次推送（home-test 两次之间不变）。
RELEASE_COMMIT="d6a739d2975123dc034e0131d1c394ee6dd2ed3d"
HITS_PORT=$((PORT+1))
PIDFILE="/tmp/vps-line-test-iperf3.pid"
MARKER="/tmp/vps-line-test-installed-by-script"
TR_MARKER="/tmp/vps-line-test-traceroute-by-script"
NT_BIN="/tmp/vps-line-test-nexttrace"
NT_MARKER="/tmp/vps-line-test-nexttrace-by-script"
LOG="/tmp/vps-line-test-iperf3.log"
FW_MARKER="/tmp/vps-line-test-fw-by-script"
PEERFILE="/tmp/vps-line-test-peer"
HITSFILE="/tmp/vps-line-test-hits"
HITS_PID=""
HITS_PIDFILE="/tmp/vps-line-test-hits.pid"
CLEANED=0
# 颜色：只在真终端且未设 NO_COLOR 时用，重定向/不支持时纯文本不乱码
C_TITLE=""; C_IP=""; C_Y=""; C_R=""; C_OFF=""
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ] && [ "${TERM:-}" != "dumb" ]; then
  C_TITLE="$(printf '\033[1;36m')"; C_IP="$(printf '\033[1;32m')"; C_Y="$(printf '\033[1;33m')"; C_R="$(printf '\033[1;31m')"; C_OFF="$(printf '\033[0m')"
fi

sudo_cmd() { if [ "$(id -u)" -eq 0 ]; then "$@"; else sudo "$@"; fi; }


# 临时放行系统防火墙端口（只加带标记的规则，停用时只删自己加的，恢复原样）
# 云厂商安全组/云防火墙在机器外面，脚本够不着，仍需用户在控制台放行。
open_firewall() {
  # 上次残留的规则先清掉再开，避免重复叠加
  [ -f "$FW_MARKER" ] && close_firewall
  local method=""
  if command -v ufw >/dev/null 2>&1 && sudo_cmd ufw status 2>/dev/null | grep -qi "Status: active"; then
    if sudo_cmd ufw allow "$PORT/tcp" comment vps-line-test >/dev/null 2>&1 && sudo_cmd ufw allow "$HITS_PORT/tcp" comment vps-line-test >/dev/null 2>&1 && \
       sudo_cmd ufw allow "$PORT/udp" comment vps-line-test >/dev/null 2>&1; then
      method="ufw"
    fi
  elif command -v firewall-cmd >/dev/null 2>&1 && sudo_cmd firewall-cmd --state >/dev/null 2>&1; then
    # firewalld 的 --timeout 到期自动删规则，双保险
    if sudo_cmd firewall-cmd --add-port="$PORT/tcp" --timeout=1800 >/dev/null 2>&1 && sudo_cmd firewall-cmd --add-port="$HITS_PORT/tcp" --timeout=1800 >/dev/null 2>&1 && \
       sudo_cmd firewall-cmd --add-port="$PORT/udp" --timeout=1800 >/dev/null 2>&1; then
      method="firewalld"
    fi
  elif command -v iptables >/dev/null 2>&1; then
    if sudo_cmd iptables -I INPUT -p tcp --dport "$PORT" -m comment --comment vps-line-test -j ACCEPT 2>/dev/null && sudo_cmd iptables -I INPUT -p tcp --dport "$HITS_PORT" -m comment --comment vps-line-test -j ACCEPT 2>/dev/null && \
       sudo_cmd iptables -I INPUT -p udp --dport "$PORT" -m comment --comment vps-line-test -j ACCEPT 2>/dev/null; then
      method="iptables"
    fi
  fi
  if [ -n "$method" ]; then
    echo "$method $$" > "$FW_MARKER"
    echo "防火墙已临时放行 $PORT（$method）"
  else
    echo "防火墙未自动放行，测不通请手动放行 TCP+UDP $PORT 与 TCP $HITS_PORT"
  fi
  echo "云安全组若有，控制台放行 TCP+UDP $PORT 与 TCP $HITS_PORT（来源 0.0.0.0/0）"
}

close_firewall() {
  [ -f "$FW_MARKER" ] || return 0
  local method
  method="$(awk '{print $1}' "$FW_MARKER" 2>/dev/null)"
  case "$method" in
    ufw)
      sudo_cmd ufw delete allow "$PORT/tcp" >/dev/null 2>&1
      sudo_cmd ufw delete allow "$HITS_PORT/tcp" >/dev/null 2>&1
      sudo_cmd ufw delete allow "$PORT/udp" >/dev/null 2>&1
      ;;
    firewalld)
      sudo_cmd firewall-cmd --remove-port="$PORT/tcp" >/dev/null 2>&1
      sudo_cmd firewall-cmd --remove-port="$HITS_PORT/tcp" >/dev/null 2>&1
      sudo_cmd firewall-cmd --remove-port="$PORT/udp" >/dev/null 2>&1
      ;;
    iptables)
      while sudo_cmd iptables -D INPUT -p tcp --dport "$PORT" -m comment --comment vps-line-test -j ACCEPT 2>/dev/null; do :; done
      while sudo_cmd iptables -D INPUT -p tcp --dport "$HITS_PORT" -m comment --comment vps-line-test -j ACCEPT 2>/dev/null; do :; done
      while sudo_cmd iptables -D INPUT -p udp --dport "$PORT" -m comment --comment vps-line-test -j ACCEPT 2>/dev/null; do :; done
      ;;
  esac
  rm -f "$FW_MARKER"
  
}


# 停掉旧测试 iperf3：不依赖 pgrep/pkill（精简系统可能没装 procps），直接扫 /proc
kill_old_iperf() {
  local d pid cmd
  for d in /proc/[0-9]*; do
    pid="${d#/proc/}"
    [ "$pid" = "$$" ] && continue
    [ -r "$d/cmdline" ] || continue
    cmd="$(tr '\0' ' ' 2>/dev/null < "$d/cmdline")"
    case "$cmd" in
      *iperf3*" -s "*" -p $PORT "*|*iperf3*" -s "*" -p $PORT")
        kill "$pid" 2>/dev/null ;;
    esac
  done
  # 等端口释放，最多约 5 秒；还没释放就强杀
  local i
  for i in 1 2 3 4 5 6 7 8 9 10; do
    ss -lnt 2>/dev/null | grep -q ":$PORT " || return 0
    sleep 0.5
  done
  for d in /proc/[0-9]*; do
    pid="${d#/proc/}"
    [ "$pid" = "$$" ] && continue
    [ -r "$d/cmdline" ] || continue
    cmd="$(tr '\0' ' ' 2>/dev/null < "$d/cmdline")"
    case "$cmd" in
      *iperf3*" -s "*" -p $PORT "*|*iperf3*" -s "*" -p $PORT")
        kill -9 "$pid" 2>/dev/null ;;
    esac
  done
  sleep 1
  ss -lnt 2>/dev/null | grep -q ":$PORT " && return 1 || return 0
}
port_busy() { ss -lnt 2>/dev/null | grep -q ":$PORT "; }

stop_service() {
  if [ -f "$PIDFILE" ]; then
    kill "$(cat "$PIDFILE")" 2>/dev/null
    sleep 1
    kill_old_iperf
    echo "已停止。"
    rm -f "$PIDFILE"
  else
    kill_old_iperf && echo "已停止。" || true
  fi
  close_firewall
}

# 全部清理：停服务、恢复防火墙；工具去留由用户选（$1=ask 问，默认保留免重装）
cleanup_all() {
  [ "$CLEANED" -eq 1 ] && return 0
  CLEANED=1
  [ -n "$HITS_PID" ] && kill "$HITS_PID" 2>/dev/null
  rm -f "$PEERFILE" "$HITSFILE" "$HITS_PIDFILE"
  stop_service
  local choice="1"
  if [ "${1:-}" = "ask" ] && [ -r /dev/tty ]; then
    printf "工具去留？1) 保留工具并停止（下次免下载，回车默认） 2) 删除工具并停止: " > /dev/tty 2>/dev/null
    read -r choice < /dev/tty 2>/dev/null || choice="1"
  fi
  if [ "$choice" = "2" ]; then
    if [ -f "$MARKER" ]; then
      echo "卸载临时iperf3..."
      pkg_remove iperf3 || echo "卸载失败，手动卸载 iperf3"
      rm -f "$MARKER"
    fi
    if [ -f "$TR_MARKER" ]; then
      pkg_remove traceroute
      rm -f "$TR_MARKER"
    fi
    if [ -f "$NT_MARKER" ]; then rm -f "$NT_BIN" "$NT_MARKER"; fi
    echo "工具已删除。"
  elif [ -f "$MARKER" ] || [ -f "$TR_MARKER" ] || [ -f "$NT_MARKER" ]; then
    echo "工具保留，下次免下载。"
  elif [ "$choice" = "2" ]; then
    echo "工具是系统原有，不卸载。"
  fi
  rm -f "$LOG"
  echo "清理完成。"
}

if [ "${1:-}" = "stop" ]; then cleanup_all ask; exit 0; fi

PKG_REFRESHED=0
# 装任何工具前先更新软件列表（只更新一次）：新机器列表常是空的，
# 不 update 直接装会报 Unable to locate package。坏源报错忽略，其余源照常更新。
pkg_refresh() {
  [ "$PKG_REFRESHED" -eq 1 ] && return 0
  PKG_REFRESHED=1
  echo "更新软件列表..."
  if command -v apt-get >/dev/null 2>&1; then
    sudo_cmd dpkg --configure -a >/dev/null 2>&1 || true
    sudo_cmd env DEBIAN_FRONTEND=noninteractive apt-get update -qq \
      -o DPkg::Lock::Timeout=120 -o Acquire::Check-Valid-Until=false \
      --allow-releaseinfo-change 2>/tmp/vps-line-test-apt.err || true
  elif command -v dnf >/dev/null 2>&1; then sudo_cmd dnf makecache -q >/dev/null 2>&1 || true
  elif command -v yum >/dev/null 2>&1; then sudo_cmd yum makecache -q >/dev/null 2>&1 || true
  elif command -v apk >/dev/null 2>&1; then sudo_cmd apk update -q >/dev/null 2>&1 || true
  fi
}
# apt 兜底源：原源全坏/为空/只有 https 但缺证书时，临时加官方 http 源装完即删
apt_fallback_source() {
  local id="" codename=""
  [ -r /etc/os-release ] && . /etc/os-release && id="${ID:-}" && codename="${VERSION_CODENAME:-}"
  [ -n "$codename" ] || return 1
  case "$id" in
    debian) printf 'deb http://deb.debian.org/debian %s main
deb http://deb.debian.org/debian-security %s-security main
' "$codename" "$codename" ;;
    ubuntu) printf 'deb http://archive.ubuntu.com/ubuntu %s main universe
deb http://archive.ubuntu.com/ubuntu %s-updates main universe
deb http://security.ubuntu.com/ubuntu %s-security main universe
' "$codename" "$codename" "$codename" ;;
    *) return 1 ;;
  esac | sudo_cmd tee /etc/apt/sources.list.d/vps-line-test-fallback.list >/dev/null 2>&1
}
pkg_install() {
  # 全国各地 VPS 系统不一：Debian/Ubuntu、CentOS/Rocky/Alma、Alpine 都覆盖
  pkg_refresh
  if command -v apt-get >/dev/null 2>&1; then
    if sudo_cmd env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq \
        -o DPkg::Lock::Timeout=120 "$@"; then return 0; fi
    # 还装不上：多半原源坏了，加官方兜底源再更新再装，装完删兜底源
    if apt_fallback_source; then
      sudo_cmd env DEBIAN_FRONTEND=noninteractive apt-get update -qq \
        -o DPkg::Lock::Timeout=120 -o Acquire::Check-Valid-Until=false \
        --allow-releaseinfo-change 2>/tmp/vps-line-test-apt.err || true
      if sudo_cmd env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq \
          -o DPkg::Lock::Timeout=120 "$@"; then
        sudo_cmd rm -f /etc/apt/sources.list.d/vps-line-test-fallback.list
        return 0
      fi
      sudo_cmd rm -f /etc/apt/sources.list.d/vps-line-test-fallback.list
    fi
    echo "安装失败。常见原因：系统里有失效的第三方软件源拖累。可先删掉报错的源文件（/etc/apt/sources.list.d/ 下对应文件）再重跑。"
    grep -m1 -E "^E:" /tmp/vps-line-test-apt.err 2>/dev/null || true
    return 1
  elif command -v dnf >/dev/null 2>&1; then
    sudo_cmd dnf install -y -q "$@" && return 0
    # iperf3 等包在部分 RHEL 系要 EPEL 源
    sudo_cmd dnf install -y -q epel-release >/dev/null 2>&1 || true
    sudo_cmd dnf install -y -q "$@"
  elif command -v yum >/dev/null 2>&1; then
    sudo_cmd yum install -y -q "$@" && return 0
    sudo_cmd yum install -y -q epel-release >/dev/null 2>&1 || true
    sudo_cmd yum install -y -q "$@"
  elif command -v apk >/dev/null 2>&1; then
    sudo_cmd apk add --no-cache -q "$@" && return 0
    # iperf3/traceroute 在 Alpine community 仓，没启用就补上再装
    local ver; ver="$(cut -d. -f1,2 /etc/alpine-release 2>/dev/null)"
    if [ -n "$ver" ] && ! grep -q "v$ver/community" /etc/apk/repositories 2>/dev/null; then
      echo "https://dl-cdn.alpinelinux.org/alpine/v$ver/community" | sudo_cmd tee -a /etc/apk/repositories >/dev/null 2>&1
      sudo_cmd apk update -q >/dev/null 2>&1 || true
    fi
    sudo_cmd apk add --no-cache -q "$@"
  else return 1; fi
}
pkg_remove() {
  if command -v apt-get >/dev/null 2>&1; then sudo_cmd apt-get remove -y -qq "$@" >/dev/null 2>&1
  elif command -v dnf >/dev/null 2>&1; then sudo_cmd dnf remove -y -q "$@" >/dev/null 2>&1
  elif command -v yum >/dev/null 2>&1; then sudo_cmd yum remove -y -q "$@" >/dev/null 2>&1
  elif command -v apk >/dev/null 2>&1; then sudo_cmd apk del -q "$@" >/dev/null 2>&1
  else return 1; fi
}
# 依赖一次查齐、一次装齐：iperf3 测速、python3 传回程结果、ss 查端口、
# curl 拿公网IP/下nexttrace、traceroute 测回程、timeout 限时、ca证书 https 下载。
# 缺哪个装哪个；整批装失败再逐个装，一个坏包不拖死 iperf3。
ensure_iperf3() {
  if [ "$(id -u)" -ne 0 ] && ! command -v sudo >/dev/null 2>&1; then
    echo "需要 root 或 sudo 才能装工具，请用 root 登录重跑。"; exit 1
  fi
  local missing="" had_iperf=1 had_tr=1
  command -v iperf3 >/dev/null 2>&1 || { missing="$missing iperf3"; had_iperf=0; }
  command -v python3 >/dev/null 2>&1 || missing="$missing python3"
  if ! command -v ss >/dev/null 2>&1; then
    if command -v apt-get >/dev/null 2>&1 || command -v apk >/dev/null 2>&1; then missing="$missing iproute2"
    else missing="$missing iproute"; fi
  fi
  command -v curl >/dev/null 2>&1 || missing="$missing curl"
  [ -f /etc/ssl/certs/ca-certificates.crt ] || missing="$missing ca-certificates"
  if ! command -v traceroute >/dev/null 2>&1 && ! command -v tracepath >/dev/null 2>&1; then
    missing="$missing traceroute"; had_tr=0
  fi
  command -v timeout >/dev/null 2>&1 || missing="$missing coreutils"
  if [ -n "$missing" ]; then
    echo "临时安装缺失工具:$missing"
    # shellcheck disable=SC2086
    if ! pkg_install $missing; then
      local p
      for p in $missing; do pkg_install "$p" >/dev/null 2>&1 || true; done
    fi
  fi
  [ "$had_iperf" -eq 0 ] && command -v iperf3 >/dev/null 2>&1 && touch "$MARKER"
  [ "$had_tr" -eq 0 ] && command -v traceroute >/dev/null 2>&1 && touch "$TR_MARKER"
  if ! command -v iperf3 >/dev/null 2>&1; then
    echo "iperf3 安装失败，确认系统与网络后重试（支持 Debian/Ubuntu/CentOS/Rocky/Alma/Alpine）。"
    exit 1
  fi
}

start_server() {
  if port_busy; then
    echo "重启上次测试服务..."
    if kill_old_iperf; then
      rm -f "$PIDFILE"
    else
      echo "端口 $PORT 被其他程序占用，停掉占用程序后重跑。"
      return 1
    fi
  fi
  # 测试端口对公网开放、无口令，30 分钟自动停，防止忘了关被人蹭带宽
  # 常驻监听接多项测试；不要用-1单次模式， 杂连接会消耗实例、重启间隙端口关闭
  nohup timeout 1800 iperf3 -s -p $PORT >>$LOG 2>&1 &
  echo $! > "$PIDFILE"
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    kill -0 "$(cat "$PIDFILE")" 2>/dev/null || break
    if command -v ss >/dev/null 2>&1; then
      ss -lnt 2>/dev/null | grep -q ":$PORT " && { echo "测试服务已启动：$PORT（30分钟自动停）"; return 0; }
    else
      sleep 1; echo "测试服务已启动：$PORT（30分钟自动停）"; return 0
    fi
    sleep 0.5
  done
  echo "启动失败，看日志：cat $LOG"
  return 1
}

# 回程路由：本地端连进来后自动拿来源 IP，自动数三家精品段命中，不用填 IP/选运营商
peer_ip() {
  local ip=""
  ip="$(grep -aoE 'Accepted connection from [0-9]+\.[0-9]+\.[0-9]+\.[0-9]+' "$LOG" 2>/dev/null | tail -1 | awk '{print $4}')"
  if [ -z "$ip" ] && command -v ss >/dev/null 2>&1; then
    ip="$(ss -tnH state established 2>/dev/null | awk -v p=":$PORT" '$3 ~ p"$" {print $4}' | grep -oE '([0-9]+\.){3}[0-9]+' | grep -Ev '^127\.' | head -1)"
  fi
  echo "$ip"
}

ensure_nexttrace() {
  command -v nexttrace >/dev/null 2>&1 && { echo nexttrace; return; }
  [ -x "$NT_BIN" ] && { echo "$NT_BIN"; return; }
  local arch=""
  case "$(uname -m)" in x86_64|amd64) arch=amd64;; aarch64|arm64) arch=arm64;; *) return;; esac
  if curl -fsSL --retry 1 -m 10 -o "$NT_BIN" "https://github.com/nxtrace/NTrace-core/releases/latest/download/nexttrace_linux_$arch" 2>/dev/null && [ -s "$NT_BIN" ]; then
    chmod +x "$NT_BIN"; touch "$NT_MARKER"; echo "$NT_BIN"
  else rm -f "$NT_BIN"; fi
}

test_return_auto() {
  local HOME_IP="$1"
  if ! command -v traceroute >/dev/null 2>&1 && ! command -v tracepath >/dev/null 2>&1; then
    echo "临时安装traceroute..."
    if pkg_install traceroute; then touch "$TR_MARKER"; fi
  fi
  if ! command -v traceroute >/dev/null 2>&1 && ! command -v tracepath >/dev/null 2>&1; then
    echo "回程未测。"
    printf "x\n" > "$HITSFILE.tmp"; mv "$HITSFILE.tmp" "$HITSFILE"
    return
  fi
  echo "已获取家里出口IP，测回程3次..."
  local H9929=0 HCN2=0 HCMIN2=0 OUT i NT
  local VISIBLE=0
  NT="$(ensure_nexttrace)"
  # 3轮并行测，串行太慢本地等不到
  local RTDIR; RTDIR="$(mktemp -d)"
  local RTPIDS=""
  for i in 1 2 3; do
    (
      OUT=""
      if [ -n "$NT" ]; then
        case $i in
          1) OUT="$(timeout 10 "$NT" --table --no-rdns -m 30 "$HOME_IP" 2>/dev/null)" ;;
          2) OUT="$(timeout 10 "$NT" --table --no-rdns -m 30 --tcp --port 443 "$HOME_IP" 2>/dev/null)" ;;
          3) OUT="$(timeout 10 "$NT" --table --no-rdns -m 30 --udp "$HOME_IP" 2>/dev/null)" ;;
        esac
      fi
      if ! echo "$OUT" | grep -Eq '218\.105\.|210\.51\.|59\.43\.|223\.120\.|AS4809|AS9929|AS10099|AS58807|CN2|CMIN2'; then
        OUT2=""
        case $i in
          1) OUT2="$(timeout 8 traceroute -I -n -w 1 -q 1 -m 30 "$HOME_IP" 2>/dev/null)" ;;
          2) OUT2="$(timeout 8 traceroute -n -w 1 -q 1 -m 30 "$HOME_IP" 2>/dev/null)" ;;
          3) OUT2="$(timeout 8 traceroute -T -p 443 -n -w 1 -q 1 -m 30 "$HOME_IP" 2>/dev/null)" ;;
        esac
        if [ -z "$OUT2" ] && ! command -v traceroute >/dev/null 2>&1; then OUT2="$(timeout 8 tracepath -n -m 30 "$HOME_IP" 2>/dev/null)"; fi
        OUT="$OUT
$OUT2"
      fi
      printf '%s' "$OUT" > "$RTDIR/$i"
    ) &
    RTPIDS="$RTPIDS $!"
  done
  # 只等这3轮：裸wait会把iperf3和回程监听两个常驻后台也一起等，结果永远写不出来
  for i in $RTPIDS; do wait "$i" 2>/dev/null; done
  for i in 1 2 3; do
    OUT="$(cat "$RTDIR/$i" 2>/dev/null)"
    VISIBLE=$((VISIBLE + $(echo "$OUT" | grep -oE '([0-9]+\.){3}[0-9]+' | sort -u | wc -l)))
    echo "$OUT" | grep -Eq '218\.105\.|210\.51\.|AS9929|AS10099' && H9929=$((H9929+1))
    echo "$OUT" | grep -Eq '59\.43\.|AS4809|CN2' && HCN2=$((HCN2+1))
    echo "$OUT" | grep -Eq '223\.120\.|AS58807|CMIN2' && HCMIN2=$((HCMIN2+1))
  done
  rm -rf "$RTDIR"
  # 哪家精品段命中最多就是哪家线路，自动识别运营商
  local HITS=$H9929 NAME="联通 9929"
  if [ "$HCN2" -gt "$HITS" ]; then HITS=$HCN2; NAME="电信 CN2"; fi
  if [ "$HCMIN2" -gt "$HITS" ]; then HITS=$HCMIN2; NAME="移动 CMIN2"; fi
  if [ "$HITS" -eq 0 ]; then NAME="精品段"; fi
  echo "================================================"
  if [ "$HITS" -ge 2 ]; then HC="$C_IP"; elif [ "$HITS" -ge 1 ]; then HC="$C_Y"; else HC="$C_R"; fi
  # 可见跳点太少且零命中=测不到，传x不扣分
  if [ "$HITS" -eq 0 ] && [ "$VISIBLE" -lt 15 ]; then printf "x\n" > "$HITSFILE.tmp"; mv "$HITSFILE.tmp" "$HITSFILE"; echo "回程未测到（跳点隐藏，已自动传回本地端）"; echo "================================================"; return; fi
  printf "%s %s %s\n" "$H9929" "$HCN2" "$HCMIN2" > "$HITSFILE.tmp"; mv "$HITSFILE.tmp" "$HITSFILE"
  echo "回程 $NAME 命中：${HC}$HITS/3${C_OFF}（已自动传回本地端）"
  echo "================================================"
}

# 回程命中自动传回：iperf3 先在测试端口监听，命中通道走下一个端口并行，不阻塞测速。
# 没 python3 就跳过，本地端超时后回退手填，不卡死。
start_hits_listener() {
  command -v python3 >/dev/null 2>&1 || return 1
  rm -f "$PEERFILE" "$HITSFILE" "$HITS_PIDFILE"
  PORT="$HITS_PORT" PEERFILE="$PEERFILE" HITSFILE="$HITSFILE" nohup python3 - >"$LOG.hits" 2>&1 <<'PYEOF' &
import os,socket,time,threading
port=int(os.environ["PORT"]); peerf=os.environ["PEERFILE"]; hitsf=os.environ["HITSFILE"]
srv=socket.socket(); srv.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEADDR,1)
srv.bind(("0.0.0.0",port)); srv.listen(5); srv.settimeout(1800)
deadline=time.time()+1800
def handle(conn,addr):
    conn.settimeout(5)
    try: data=conn.recv(64)
    except Exception: data=b""
    if not data.startswith(b"HITS"):
        conn.close(); return
    open(peerf,"w").write(addr[0])
    hits=None
    while time.time()<deadline:
        if os.path.exists(hitsf):
            v=open(hitsf).read().strip()
            if v: hits=v; break
        time.sleep(0.5)
    if hits is None: hits="x"
    try: conn.sendall(("HITS %s\n"%hits).encode())
    except Exception: pass
    conn.close()
while time.time()<deadline:
    try: conn,addr=srv.accept()
    except Exception: break
    threading.Thread(target=handle,args=(conn,addr),daemon=True).start()
srv.close()
PYEOF
  HITS_PID=$!
  echo "$HITS_PID" > "$HITS_PIDFILE"
  # 确认真在监听再报就绪，进程活着不等于端口开着
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    kill -0 "$HITS_PID" 2>/dev/null || return 1
    if command -v ss >/dev/null 2>&1; then
      ss -lnt 2>/dev/null | grep -q ":$HITS_PORT " && return 0
    else
      sleep 1; kill -0 "$HITS_PID" 2>/dev/null && return 0
    fi
    sleep 0.5
  done
  kill "$HITS_PID" 2>/dev/null; HITS_PID=""
  return 1
}

printf "%sPi节点VPS线路测试 · VPS端%s\n" "$C_TITLE" "$C_OFF"
ensure_iperf3
open_firewall
trap 'cleanup_all ask; exit 0' HUP INT TERM
VPS_IP=""
for u in https://api4.ipify.org https://api.ipify.org https://ifconfig.me/ip; do
  VPS_IP="$({ curl -4 -s -m 5 "$u" 2>/dev/null || wget -qO- -T 5 "$u" 2>/dev/null; } | tr -d ' \n\r')"
  echo "$VPS_IP" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}$' && break || VPS_IP=""
done
if [ -z "$VPS_IP" ]; then
  VPS_IP="$(hostname -I 2>/dev/null | awk '{print $1}')"
  case "$VPS_IP" in 10.*|192.168.*|172.1[6-9].*|172.2[0-9].*|172.3[01].*|"") echo "没识别到公网IP，下面命令里的IP请换成商家面板的公网IP。";; esac
fi
# 上次没停干净的旧测速/旧监听先清，免得占着端口新脚本假就绪
[ -f "$HITS_PIDFILE" ] && kill "$(cat "$HITS_PIDFILE" 2>/dev/null)" 2>/dev/null
kill_old_iperf
sleep 1
start_server || { close_firewall; exit 1; }
HITS_MODE=0
start_hits_listener && HITS_MODE=1
echo "等本地端连接，自动测回程...（测完自动弹选项，30分钟自动停）"
if [ "$EDITION" = "domestic" ]; then
  echo "本地电脑 PowerShell 粘贴运行（国内版，不开代理，零输入，只看结果）："
  printf "%scurl.exe -s -o home-test.ps1 https://gh-proxy.com/https://raw.githubusercontent.com/xiaohu911/pi-node-network-test/$RELEASE_COMMIT/home-test.ps1; powershell -ExecutionPolicy Bypass -File .\\home-test.ps1 -VpsIp %s%s\n" "$C_IP" "$VPS_IP" "$C_OFF"
else
  echo "本地电脑 PowerShell 粘贴运行（国际版，开代理，零输入，只看结果）："
  printf "%scurl.exe -s -o home-test.ps1 https://cdn.jsdelivr.net/gh/xiaohu911/pi-node-network-test@$RELEASE_COMMIT/home-test.ps1; powershell -ExecutionPolicy Bypass -File .\\home-test.ps1 -VpsIp %s%s\n" "$C_IP" "$VPS_IP" "$C_OFF"
fi

# 等本地端连进来，自动拿来源 IP 测回程；本地测完自动弹工具去留选项
# 测完识别：测速连接出现过且已结束，连续 15 秒无已建立连接、iperf3 日志无新活动才弹。
# 回程测完本地还要跑识别/ping/下载工具等前置步骤，没见测速连接绝不按空闲退出；
# 一直没等到测速则回程后 10 分钟才弹（30 分钟总上限不变）。
RETURN_DONE=0
SEEN_PEER=0
SEEN_SPEED=0
RETURN_AT=0
LAST_ACTIVE=$(date +%s)
LAST_LOG_SIZE=0
DEADLINE=$(( $(date +%s) + 1800 ))
while [ "$(date +%s)" -lt "$DEADLINE" ]; do
  # iperf3 阶段进程没了 = 30分钟到/被停，退出清理；回程阶段还没起 iperf3 不算
  if { [ ! -f "$PIDFILE" ] || ! kill -0 "$(cat "$PIDFILE" 2>/dev/null)" 2>/dev/null; }; then break; fi
  NOW=$(date +%s)
  LOG_SIZE=$(stat -c%s "$LOG" 2>/dev/null || wc -c < "$LOG" 2>/dev/null || echo 0)
  ESTAB=0
  if command -v ss >/dev/null 2>&1; then
    ESTAB=$(ss -tnH state established 2>/dev/null | awk -v p=":$PORT" '$3 ~ p"$"' | wc -l)
  fi
  if [ "$ESTAB" -gt 0 ] || [ "$LOG_SIZE" != "$LAST_LOG_SIZE" ]; then
    LAST_ACTIVE=$NOW
    LAST_LOG_SIZE=$LOG_SIZE
    [ "$ESTAB" -gt 0 ] && SEEN_SPEED=1
  fi
  if [ "$RETURN_DONE" -eq 0 ]; then
    PEER=""
    [ -f "$PEERFILE" ] && PEER="$(cat "$PEERFILE" 2>/dev/null)"
    [ -z "$PEER" ] && PEER="$(peer_ip)"
    if echo "$PEER" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}$'; then
      RETURN_DONE=1
      SEEN_PEER=1
      echo "运行中，测完自动弹选项（30分钟自动停）。"
      test_return_auto "$PEER"
      LAST_ACTIVE=$(date +%s)
      RETURN_AT=$LAST_ACTIVE
      LAST_LOG_SIZE=$(stat -c%s "$LOG" 2>/dev/null || wc -c < "$LOG" 2>/dev/null || echo 0)
    fi
  elif [ "$SEEN_SPEED" -eq 1 ] && [ $((NOW - LAST_ACTIVE)) -ge 15 ]; then
    echo "本地测完，自动停止。"
    cleanup_all ask
    exit 0
  fi
  if [ "$RETURN_DONE" -eq 1 ] && [ "$SEEN_SPEED" -eq 0 ] && [ "$RETURN_AT" -gt 0 ] && [ $((NOW - RETURN_AT)) -ge 600 ]; then
    echo "等不到本地测速，自动停止。"
    cleanup_all ask
    exit 0
  fi
  sleep 1
done

echo "30分钟到，自动清理..."
cleanup_all
