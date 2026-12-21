#!/usr/bin/env bash
# Pi节点VPS线路测试 - VPS 端（Ubuntu / Debian 通用，免安装残留）
# 用法：见 README 一行命令。启动后按顺序向导走，不用选菜单：
#       自动起测试服务 -> 去本地跑本地端 -> 填家里出口 IP 测回程 -> 保持运行。
#       测完按 Ctrl+C，或等 30 分钟自动停，临时装的工具和防火墙规则一并清理。
set -u
PORT="${PORT:-15201}"
PIDFILE="/tmp/vps-line-test-iperf3.pid"
MARKER="/tmp/vps-line-test-installed-by-script"
TR_MARKER="/tmp/vps-line-test-traceroute-by-script"
LOG="/tmp/vps-line-test-iperf3.log"
FW_MARKER="/tmp/vps-line-test-fw-by-script"
CLEANED=0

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

# 全部清理：停服务、恢复防火墙、卸载临时装的工具（只跑一次）
cleanup_all() {
  [ "$CLEANED" -eq 1 ] && return 0
  CLEANED=1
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

if [ "${1:-}" = "stop" ]; then cleanup_all; exit 0; fi

ensure_iperf3() {
  if ! command -v iperf3 >/dev/null 2>&1; then
    echo "未找到 iperf3，正在临时安装（需要 root 或 sudo，测完自动卸载）..."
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
  echo ""
  echo "【第 3 步】测回程（可跳过）"
  echo "------------------------------------------------"
  echo "  回程是 VPS 往你家走的路，要填你家宽带的出口 IP。"
  echo "  不知道就直接回车跳过，本地端问命中数时也直接回车。"
  echo ""
  if ! read -r -p "  你家宽带出口 IP（回车跳过）: " HOME_IP; then
    HOME_IP=""
  fi
  if [ -z "${HOME_IP:-}" ]; then
    echo ""
    echo "  已跳过回程测试。"
    return
  fi
  if ! echo "$HOME_IP" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}$'; then
    echo ""
    echo "  IP 格式不对，已跳过回程测试。"
    echo "  本地端问命中数时直接回车，别填 0。"
    return
  fi
  if ! read -r -p "  你家宽带是哪家？1=联通 2=电信 3=移动（回车=三家都数）: " ISP_SEL; then
    ISP_SEL=""
  fi
  case "${ISP_SEL:-}" in
    1) PAT='(^| )218\.105\.'; NAME="联通 9929" ;;
    2) PAT='(^| )59\.43\.';   NAME="电信 CN2" ;;
    3) PAT='(^| )223\.120\.'; NAME="移动 CMIN2" ;;
    *) PAT='(^| )218\.105\.|(^| )59\.43\.|(^| )223\.120\.'; NAME="精品段（9929/CN2/CMIN2）" ;;
  esac
  if ! command -v traceroute >/dev/null 2>&1 && ! command -v tracepath >/dev/null 2>&1; then
    echo ""
    echo "  系统没装路由追踪工具，正在临时安装 traceroute（测完自动卸载）..."
    if sudo_cmd env DEBIAN_FRONTEND=noninteractive apt-get update -qq && sudo_cmd env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq traceroute; then
      touch "$TR_MARKER"
    fi
  fi
  if ! command -v traceroute >/dev/null 2>&1 && ! command -v tracepath >/dev/null 2>&1; then
    echo ""
    echo "  回程路由：未测（traceroute 装不上）。"
    echo "  本地端问命中数时直接回车跳过，别填 0。"
    return
  fi
  echo ""
  echo "  正在从 VPS 向你家做 5 次路由追踪，数 $NAME 命中，约 1 分钟..."
  HITS=0
  for i in 1 2 3 4 5; do
    OUT="$(traceroute -n -w 2 -q 1 -m 20 "$HOME_IP" 2>/dev/null || tracepath -n -m 20 "$HOME_IP" 2>/dev/null)"
    if echo "$OUT" | grep -Eq "$PAT"; then
      HITS=$((HITS+1)); echo "    第 $i 次：命中 $NAME"
    else
      echo "    第 $i 次：未命中 $NAME"
    fi
  done
  echo ""
  echo "================================================"
  echo "  回程 $NAME 命中：$HITS / 5"
  echo "================================================"
  echo ""
  echo "  >>> 本地端问回程命中数时，填这个数字：$HITS"
  echo ""
}

echo ""
echo "================================================"
echo "        Pi 节点 VPS 线路测试 · VPS 端"
echo "          （Ubuntu / Debian 通用）"
echo "================================================"
echo ""
echo "  不用选菜单，跟着顺序走就行："
echo "    1  自动启动测试服务"
echo "    2  去本地电脑跑本地端"
echo "    3  回这里填家里出口 IP 测回程（可跳过）"
echo "    4  保持运行，测完按 Ctrl+C 清理"
echo ""
echo "  临时装的工具和防火墙规则，测完自动清理恢复，不留残留。"
echo "------------------------------------------------"
echo ""
echo "【第 1 步】启动测试服务"
echo "------------------------------------------------"
ensure_iperf3
open_firewall
if ! start_server; then close_firewall; exit 1; fi

# Ctrl+C / 关窗口 / 被终止：连服务带清理一起做
trap 'echo ""; echo "  收到停止，正在清理..."; cleanup_all; exit 0' HUP INT TERM

VPS_IP="$(curl -4 -s -m 5 https://api.ipify.org || hostname -I | awk '{print $1}')"
echo ""
echo "【第 2 步】去本地电脑跑本地端"
echo "------------------------------------------------"
echo ""
echo "  现在去本地电脑打开 PowerShell，运行本地端脚本。"
echo ""
echo "  本地端提示输入 VPS IP 时填："
echo ""
echo "        $VPS_IP"
echo ""
echo "  端口填：$PORT"
echo ""

test_return

echo ""
echo "【第 4 步】保持运行"
echo "------------------------------------------------"
echo ""
echo "  测试服务运行中，端口 $PORT。"
echo "  本地端测完后，回到这个窗口按 Ctrl+C，"
echo "  脚本会自动停服务、恢复防火墙、卸载临时装的工具。"
echo ""
echo "  不管它也行：30 分钟后自动停并清理。"
echo "  别开着过夜，端口对公网开放会被人蹭带宽。"
echo ""

# 保持运行到 iperf3 超时退出（30 分钟）或用户 Ctrl+C
while [ -f "$PIDFILE" ] && kill -0 "$(cat "$PIDFILE")" 2>/dev/null; do
  sleep 5
done

echo "  30 分钟到，自动停止并清理..."
cleanup_all
