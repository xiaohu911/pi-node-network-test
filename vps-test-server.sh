#!/usr/bin/env bash
# Pi节点VPS线路测试 - VPS 端（Ubuntu / Debian 通用，免安装残留）
# 用法：见 README 一行命令；启动后进入中文菜单，测完在菜单里选停用/清理，
#       不用再复制带 stop 的命令（stop 参数仍兼容）。
# 免安装说明：iperf3 原本就有就直接用；原本没有、由本脚本 apt 装的，
#             菜单选 1 时自动 apt remove 卸载，不留软件、不留进程、不留自启。
set -u
PORT="${PORT:-15201}"
PIDFILE="/tmp/vps-line-test-iperf3.pid"
MARKER="/tmp/vps-line-test-installed-by-script"
TR_MARKER="/tmp/vps-line-test-traceroute-by-script"
LOG="/tmp/vps-line-test-iperf3.log"
FW_MARKER="/tmp/vps-line-test-fw-by-script"
LAST_RESULT="尚未测回程路由"

sudo_cmd() { if [ "$(id -u)" -eq 0 ]; then "$@"; else sudo "$@"; fi; }


# 临时放行系统防火墙端口（只加带标记的规则，停用时只删自己加的，恢复原样）
# 云厂商安全组/云防火墙在机器外面，脚本够不着，仍需用户在控制台放行。
open_firewall() {
  # 上次残留的规则先清掉再开，避免重复叠加
  [ -f "$FW_MARKER" ] && close_firewall
  local method=""
  if command -v ufw >/dev/null 2>&1 && sudo_cmd ufw status 2>/dev/null | grep -qi "Status: active"; then
    if sudo_cmd ufw allow "$PORT/tcp" comment vps-line-test >/dev/null 2>&1 && \
       sudo_cmd ufw allow "$PORT/udp" comment vps-line-test >/dev/null 2>&1; then
      method="ufw"
    fi
  elif command -v firewall-cmd >/dev/null 2>&1 && sudo_cmd firewall-cmd --state >/dev/null 2>&1; then
    # firewalld 的 --timeout 到期自动删规则，双保险
    if sudo_cmd firewall-cmd --add-port="$PORT/tcp" --timeout=1800 >/dev/null 2>&1 && \
       sudo_cmd firewall-cmd --add-port="$PORT/udp" --timeout=1800 >/dev/null 2>&1; then
      method="firewalld"
    fi
  elif command -v iptables >/dev/null 2>&1; then
    if sudo_cmd iptables -I INPUT -p tcp --dport "$PORT" -m comment --comment vps-line-test -j ACCEPT 2>/dev/null && \
       sudo_cmd iptables -I INPUT -p udp --dport "$PORT" -m comment --comment vps-line-test -j ACCEPT 2>/dev/null; then
      method="iptables"
    fi
  fi
  if [ -n "$method" ]; then
    echo "$method $$" > "$FW_MARKER"
    echo "已临时放行系统防火墙 TCP+UDP $PORT（$method），测完停用时自动恢复。"
  else
    echo "系统防火墙未能自动放行（无权限或非常规防火墙）。若本地端测不通，请手动放行 TCP+UDP $PORT。"
  fi
  echo "提醒：阿里云/腾讯云等云厂商安全组在机器外面，脚本够不着；若有安全组，请在控制台放行 TCP+UDP $PORT。"
}

close_firewall() {
  [ -f "$FW_MARKER" ] || return 0
  local method
  method="$(awk '{print $1}' "$FW_MARKER" 2>/dev/null)"
  case "$method" in
    ufw)
      sudo_cmd ufw delete allow "$PORT/tcp" >/dev/null 2>&1
      sudo_cmd ufw delete allow "$PORT/udp" >/dev/null 2>&1
      ;;
    firewalld)
      sudo_cmd firewall-cmd --remove-port="$PORT/tcp" >/dev/null 2>&1
      sudo_cmd firewall-cmd --remove-port="$PORT/udp" >/dev/null 2>&1
      ;;
    iptables)
      while sudo_cmd iptables -D INPUT -p tcp --dport "$PORT" -m comment --comment vps-line-test -j ACCEPT 2>/dev/null; do :; done
      while sudo_cmd iptables -D INPUT -p udp --dport "$PORT" -m comment --comment vps-line-test -j ACCEPT 2>/dev/null; do :; done
      ;;
  esac
  rm -f "$FW_MARKER"
  echo "已删除临时防火墙规则，恢复原样。"
}

stop_service() {
  if [ -f "$PIDFILE" ]; then
    kill "$(cat "$PIDFILE")" 2>/dev/null
    sleep 1
    pkill -f "iperf3 -s -p $PORT" 2>/dev/null
    echo "已停止测试服务。"
    rm -f "$PIDFILE"
  else
    pkill -f "iperf3 -s -p $PORT" 2>/dev/null && echo "已停止测试服务。" || echo "没有正在运行的测试服务。"
  fi
  close_firewall
}

# 菜单 1：停用并删除脚本及测试工具
cleanup_all() {
  stop_service
  if [ -f "$MARKER" ]; then
    echo "iperf3 是本脚本临时安装的，正在自动卸载..."
    sudo_cmd apt-get remove -y -qq iperf3 >/dev/null 2>&1 && echo "已卸载 iperf3。" || echo "卸载失败，可手动执行：apt remove iperf3"
    rm -f "$MARKER"
  else
    echo "iperf3 原本就有，保留不动。"
  fi
  if [ -f "$TR_MARKER" ]; then
    sudo_cmd apt-get remove -y -qq traceroute >/dev/null 2>&1 && echo "已卸载临时安装的 traceroute。"
    rm -f "$TR_MARKER"
  fi
  rm -f "$LOG"
  echo "清理完成，不留进程、不留自启、不留临时文件。"
}

# 菜单 2：停用脚本保留测试工具
stop_keep_tools() {
  stop_service
  rm -f "$LOG"
  echo "已停用，测试工具保留。下次运行本脚本可直接再测。"
}

if [ "${1:-}" = "stop" ]; then cleanup_all; exit 0; fi

ensure_iperf3() {
  if ! command -v iperf3 >/dev/null 2>&1; then
    echo "未找到 iperf3，正在临时安装（需要 root 或 sudo，菜单选 1 时自动卸载）..."
    if sudo_cmd env DEBIAN_FRONTEND=noninteractive apt-get update -qq && sudo_cmd env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq iperf3; then
      touch "$MARKER"
    else
      echo "安装失败：请确认系统是 Ubuntu/Debian 且网络正常后重试。"
      exit 1
    fi
  fi
  echo "iperf3 就绪：$(iperf3 --version | head -1)"
}

start_server() {
  if ss -lnt 2>/dev/null | grep -q ":$PORT "; then
    # 占用者是 iperf3（上次测试服务没停）：自动停旧启新，小白不用手动处理
    if pgrep -f "iperf3 -s -p $PORT" >/dev/null 2>&1; then
      echo "检测到上次测试服务未停，已自动重启。"
      pkill -f "iperf3 -s -p $PORT" 2>/dev/null
      # 等端口真正释放（最多约 5 秒）
      for _ in 1 2 3 4 5 6 7 8 9 10; do
        ss -lnt 2>/dev/null | grep -q ":$PORT " || break
        sleep 0.5
      done
      rm -f "$PIDFILE"
    else
      echo "端口 $PORT 被其他程序占用，本脚本无法自动处理。"
      echo "请先停掉占用该端口的程序后重跑本脚本，或联系懂行的人帮忙。"
      return 1
    fi
  fi
  # 测试端口对公网开放、无口令，30 分钟自动停，防止忘了关被人蹭带宽
  if command -v timeout >/dev/null 2>&1; then
    nohup timeout 1800 iperf3 -s -p "$PORT" >"$LOG" 2>&1 &
  else
    nohup iperf3 -s -p "$PORT" >"$LOG" 2>&1 &
  fi
  echo $! > "$PIDFILE"
  sleep 1
  if kill -0 "$(cat "$PIDFILE")" 2>/dev/null; then
    echo "测试服务已启动，端口 $PORT（30 分钟后自动停）。"
  else
    echo "启动失败，看日志：cat $LOG"
    return 1
  fi
}

# 回程路由：按本地运营商数对应精品段
test_return() {
  read -r -p "输入你家宽带公网 IP（不知道就直接回车跳过）: " HOME_IP
  if [ -z "${HOME_IP:-}" ]; then
    echo "已跳过回程路由测试。"
    return
  fi
  read -r -p "你家宽带是哪家？1=联通 2=电信 3=移动（直接回车=三家都数）: " ISP_SEL
  case "${ISP_SEL:-}" in
    1) PAT='(^| )218\.105\.'; NAME="联通 9929" ;;
    2) PAT='(^| )59\.43\.';   NAME="电信 CN2" ;;
    3) PAT='(^| )223\.120\.'; NAME="移动 CMIN2" ;;
    *) PAT='(^| )218\.105\.|(^| )59\.43\.|(^| )223\.120\.'; NAME="精品段（9929/CN2/CMIN2）" ;;
  esac
  # 精简镜像常没装 traceroute：没有就临时装（菜单选 1 自动卸载），装不上就明说未测，绝不报 0/5 误判
  if ! command -v traceroute >/dev/null 2>&1 && ! command -v tracepath >/dev/null 2>&1; then
    echo "系统没装路由追踪工具，正在临时安装 traceroute（菜单选 1 时自动卸载）..."
    if sudo_cmd env DEBIAN_FRONTEND=noninteractive apt-get update -qq && sudo_cmd env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq traceroute; then
      touch "$TR_MARKER"
    fi
  fi
  if ! command -v traceroute >/dev/null 2>&1 && ! command -v tracepath >/dev/null 2>&1; then
    echo "回程路由：未测（traceroute 装不上）。本地端问命中数时直接回车跳过，别填 0。"
    LAST_RESULT="回程路由未测（traceroute 装不上）"
    return
  fi
  echo "正在从 VPS 向 $HOME_IP 做 5 次路由追踪（数 $NAME 命中）..."
  HITS=0
  for i in 1 2 3 4 5; do
    OUT="$(traceroute -n -w 2 -q 1 -m 20 "$HOME_IP" 2>/dev/null || tracepath -n -m 20 "$HOME_IP" 2>/dev/null)"
    if echo "$OUT" | grep -Eq "$PAT"; then
      HITS=$((HITS+1)); echo "  第 $i 次：命中 $NAME"
    else
      echo "  第 $i 次：未命中 $NAME"
    fi
  done
  echo "回程 $NAME 命中：$HITS/5"
  echo "（把这个数字填到本地端脚本的提示里）"
  LAST_RESULT="回程 $NAME 命中：$HITS/5"
}

echo "==============================================="
echo " Pi节点VPS线路测试 - 第 1 步（VPS 端，Ubuntu/Debian 通用）"
echo " 本脚本将做："
echo "  1. 检查 iperf3：有就直接用；没有就临时 apt 安装"
echo "  2. 临时放行系统防火墙 TCP+UDP $PORT，启动测试服务（30 分钟自动停、规则自动恢复）"
echo "  3. 进入中文菜单：测回程、重新测试、停用清理都在菜单里选"
echo "==============================================="

ensure_iperf3
open_firewall
if ! start_server; then close_firewall; exit 1; fi

VPS_IP="$(curl -4 -s -m 5 https://api.ipify.org || hostname -I | awk '{print $1}')"
echo ""
echo ">>> 现在去本地电脑打开 PowerShell，运行本地端脚本，"
echo ">>> 提示输入 VPS IP 时填：$VPS_IP   端口填：$PORT"
echo ">>> 系统防火墙已由脚本临时放行；云厂商安全组若有，请在控制台放行 TCP+UDP $PORT。"
echo ""

# 还在菜单里就关窗口/Ctrl+C：连测试服务一起停，端口随窗口关闭。
# 选 4 是明确要求保持运行，脚本正常退出、不触发这里，服务继续跑满 30 分钟。
trap 'echo ""; stop_service; exit 0' HUP INT TERM

while true; do
  echo "-----------------------------------------------"
  echo " 当前状态：测试服务端口 $PORT 运行中（30 分钟自动停）"
  echo " 上次结果：$LAST_RESULT"
  echo " 请选择："
  echo "  1) 停用并删除脚本及测试工具（清理进程+临时装的工具）"
  echo "  2) 停用脚本保留测试工具（只停服务，不卸载）"
  echo "  3) 重新测试（重跑回程路由命中）"
  echo "  4) 退出菜单保持服务运行（30 分钟自动停，测完记得回来停）"
  if ! read -r -p "输入数字后回车: " CHOICE; then
    echo ""
    echo "窗口已关闭，正在停测试服务..."
    stop_service
    break
  fi
  case "${CHOICE:-}" in
    1) cleanup_all; break ;;
    2) stop_keep_tools; break ;;
    3) test_return ;;
    4) echo "已退出菜单，测试服务继续运行，30 分钟后自动停、临时防火墙规则自动删除。"
       if [ -f "$FW_MARKER" ]; then
         FW_TOKEN="$(cat "$FW_MARKER")"
         ( sleep 1800; [ "$(cat "$FW_MARKER" 2>/dev/null)" = "$FW_TOKEN" ] && close_firewall ) >/dev/null 2>&1 &
         disown 2>/dev/null
       fi
       break ;;
    *) echo "没看懂，请输入 1、2、3 或 4。" ;;
  esac
done
