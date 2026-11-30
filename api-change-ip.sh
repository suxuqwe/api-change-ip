#!/usr/bin/env bash
set -euo pipefail

INSTALL_PATH="/usr/local/bin/api-change-ip"
CONFIG_DIR="/etc/api-change-ip"
CONFIG_FILE="${CONFIG_DIR}/config"
STATE_DIR="/var/lib/api-change-ip"
LOG_FILE="/var/log/api-change-ip.log"
API_URL="https://ippanel.boil.network/api/v1/changeIP/"

if [[ "$EUID" -ne 0 ]]; then
  echo "请使用 root 用户运行。"
  exit 1
fi

if ! command -v curl >/dev/null 2>&1; then
  if command -v apt-get >/dev/null 2>&1; then
    apt-get update && apt-get install -y curl
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y curl
  elif command -v yum >/dev/null 2>&1; then
    yum install -y curl
  else
    echo "请先安装 curl。"
    exit 1
  fi
fi

mkdir -p "$CONFIG_DIR" "$STATE_DIR"
chmod 700 "$CONFIG_DIR" "$STATE_DIR"

if [[ ! -s "$CONFIG_FILE" ]]; then
  echo "首次配置 api-change-ip"
  read -r -s -p "请输入 API Token（输入不显示）: " API_TOKEN
  echo
  if [[ -z "$API_TOKEN" ]]; then
    echo "Token 不能为空。"
    exit 1
  fi
  printf 'API_TOKEN=%q\n' "$API_TOKEN" > "$CONFIG_FILE"
  chmod 600 "$CONFIG_FILE"
fi

cat > "$INSTALL_PATH" <<'RUNNER'
#!/usr/bin/env bash
set -euo pipefail
CONFIG_FILE="/etc/api-change-ip/config"
LOG_FILE="/var/log/api-change-ip.log"
API_URL="https://ippanel.boil.network/api/v1/changeIP/"
TIMER_FILE="/etc/systemd/system/api-change-ip.timer"
SERVICE_FILE="/etc/systemd/system/api-change-ip-scheduled.service"
SCHEDULED_ONCE=0

if [[ "$EUID" -ne 0 ]]; then echo "请使用 root 用户运行。"; exit 1; fi

write_timer() {
  local calendar="$1"
  local description="$2"
  local run_mode="$3"
  command -v systemctl >/dev/null 2>&1 || { echo "系统不支持 systemd，无法使用定时功能。"; exit 1; }
  cat > "$SERVICE_FILE" <<'SERVICE'
[Unit]
Description=api-change-ip scheduled execution
[Service]
Type=oneshot
ExecStart=/usr/local/bin/api-change-ip $run_mode
SERVICE
  cat > "$TIMER_FILE" <<TIMER
[Unit]
Description=$description
[Timer]
OnCalendar=$calendar
Persistent=true
Unit=api-change-ip-scheduled.service
[Install]
WantedBy=timers.target
TIMER
  systemd-analyze calendar "$calendar" >/dev/null || { rm -f "$TIMER_FILE" "$SERVICE_FILE"; echo "定时规则无效。"; exit 1; }
  systemctl disable --now api-change-ip.timer >/dev/null 2>&1 || true
  systemctl daemon-reload
  systemctl enable --now api-change-ip.timer
  echo "定时任务设置成功：$calendar"
}

if [[ "${1:-}" == "schedule" ]]; then
  echo "请选择定时方式："
  echo "1) 指定日期执行一次"
  echo "2) 每天执行"
  echo "3) 每周执行"
  echo "4) 每月执行"
  read -r -p "请输入选项 [1-4]：" TYPE
  read -r -p "请输入执行时间（HH:MM，例如 23:30）：" RUN_TIME
  if [[ ! "$RUN_TIME" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]]; then echo "时间格式错误。"; exit 1; fi
  case "$TYPE" in
    1)
      read -r -p "请输入执行日期（YYYY-MM-DD）：" RUN_DATE
      RUN_AT="$(date -d "$RUN_DATE $RUN_TIME" '+%Y-%m-%d %H:%M:00' 2>/dev/null)" || { echo "日期格式错误。"; exit 1; }
      [[ "$(date -d "$RUN_AT" +%s)" -gt "$(date +%s)" ]] || { echo "执行时间必须晚于当前时间。"; exit 1; }
      write_timer "$RUN_AT" "One-time api-change-ip execution" "--scheduled-once"
      ;;
    2)
      write_timer "*-*-* $RUN_TIME:00" "Daily api-change-ip execution" "--scheduled"
      ;;
    3)
      echo "星期：1)周一 2)周二 3)周三 4)周四 5)周五 6)周六 7)周日"
      read -r -p "请选择星期 [1-7]：" WEEKDAY
      DAYS=(Mon Tue Wed Thu Fri Sat Sun)
      [[ "$WEEKDAY" =~ ^[1-7]$ ]] || { echo "星期选项错误。"; exit 1; }
      write_timer "${DAYS[$((WEEKDAY-1))]} *-*-* $RUN_TIME:00" "Weekly api-change-ip execution" "--scheduled"
      ;;
    4)
      read -r -p "请输入每月几号 [1-31]：" MONTHDAY
      [[ "$MONTHDAY" =~ ^([1-9]|[12][0-9]|3[01])$ ]] || { echo "日期必须是 1 到 31。"; exit 1; }
      write_timer "*-*-$MONTHDAY $RUN_TIME:00" "Monthly api-change-ip execution" "--scheduled"
      ;;
    *)
      echo "无效选项。"
      exit 1
      ;;
  esac
  echo "查看任务：api-change-ip schedule-list"
  echo "取消任务：api-change-ip schedule-cancel"
  exit 0
fi

if [[ "${1:-}" == "schedule-list" ]]; then
  systemctl list-timers --all api-change-ip.timer
  exit 0
fi

if [[ "${1:-}" == "schedule-cancel" ]]; then
  systemctl disable --now api-change-ip.timer >/dev/null 2>&1 || true
  rm -f "$TIMER_FILE" "$SERVICE_FILE"
  systemctl daemon-reload
  echo "定时任务已取消。"
  exit 0
fi

if [[ "${1:-}" == "--scheduled-once" ]]; then SCHEDULED_ONCE=1; fi
if [[ ! -r "$CONFIG_FILE" ]]; then echo "配置文件不存在：$CONFIG_FILE"; exit 1; fi
source "$CONFIG_FILE"
if [[ -z "${API_TOKEN:-}" ]]; then echo "配置文件中没有 API_TOKEN。"; exit 1; fi
mkdir -p /var/lib/api-change-ip
touch "$LOG_FILE"
exec >> "$LOG_FILE" 2>&1

if [[ "$SCHEDULED_ONCE" == "1" ]]; then
  trap 'systemctl disable --now api-change-ip.timer >/dev/null 2>&1 || true; rm -f "$TIMER_FILE" "$SERVICE_FILE"; systemctl daemon-reload >/dev/null 2>&1 || true' EXIT
  echo "执行一次性定时 IP 切换：$(date '+%F %T')"
fi

get_ip() {
  curl -4 -fsS --connect-timeout 8 --max-time 15 https://ipv4.icanhazip.com | tr -d '\r\n '
}
echo "获取当前公网 IPv4..."
OLD_IP="$(get_ip)" || { echo "获取当前公网 IP 失败。"; exit 1; }
if [[ -z "$OLD_IP" ]]; then echo "获取到的公网 IP 为空。"; exit 1; fi
echo "当前 IP：$OLD_IP"
echo "开始请求切换 IP..."
RESPONSE_FILE="/tmp/api-change-ip-response.$$"
HTTP_CODE="$(curl -sS -o "$RESPONSE_FILE" -w '%{http_code}' --connect-timeout 10 --max-time 30 -X POST -H "Authorization: Bearer ${API_TOKEN}" "$API_URL")" || {
  cat "$RESPONSE_FILE" 2>/dev/null || true
  rm -f "$RESPONSE_FILE"
  echo "API 请求失败。"
  exit 1
}
cat "$RESPONSE_FILE" 2>/dev/null || true
rm -f "$RESPONSE_FILE"
if [[ ! "$HTTP_CODE" =~ ^2 ]]; then echo "API 返回 HTTP $HTTP_CODE，切换请求未成功。"; exit 1; fi
echo "等待 IP 切换（最多 5 分钟）..."
for i in $(seq 1 30); do
  sleep 10
  NEW_IP="$(get_ip 2>/dev/null || true)"
  echo "第${i}次检测：${NEW_IP:-获取失败}"
  if [[ -n "$NEW_IP" && "$NEW_IP" != "$OLD_IP" ]]; then echo "IP 已切换：$OLD_IP -> $NEW_IP"; exit 0; fi
done
echo "5 分钟内 IP 未变化。"
exit 1

RUNNER

chmod 755 "$INSTALL_PATH"
bash -n "$INSTALL_PATH"
echo "安装完成，已保留原有 Token 配置。"
echo "执行命令：api-change-ip"
echo "查看日志：tail -f $LOG_FILE"
echo "设置定时任务（一次/每天/每周/每月）：api-change-ip schedule"
echo "查看定时任务：api-change-ip schedule-list"
echo "取消定时任务：api-change-ip schedule-cancel"
echo "现在立即执行一次 IP 切换..."
exec "$INSTALL_PATH"
