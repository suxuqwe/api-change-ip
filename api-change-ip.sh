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
SCHEDULED=0
if [[ "$EUID" -ne 0 ]]; then echo "请使用 root 用户运行。"; exit 1; fi
if [[ "\${1:-}" == "schedule" ]]; then
  command -v systemctl >/dev/null 2>&1 || { echo "系统不支持 systemd。"; exit 1; }
  read -r -p "请输入执行日期（YYYY-MM-DD，例如 2026-12-15）: " RUN_DATE
  read -r -p "请输入执行时间（HH:MM，例如 23:30）: " RUN_TIME
  RUN_AT="$(date -d "\${RUN_DATE} \${RUN_TIME}" '+%Y-%m-%d %H:%M:%S' 2>/dev/null)" || { echo "日期或时间格式不正确。"; exit 1; }
  [[ "$(date -d "$RUN_AT" +%s)" -gt "$(date +%s)" ]] || { echo "执行时间必须晚于当前时间。"; exit 1; }
  cat > "$SERVICE_FILE" <<'SERVICE'
[Unit]
Description=Run api-change-ip once at scheduled time
[Service]
Type=oneshot
ExecStart=/usr/local/bin/api-change-ip --scheduled
SERVICE
  cat > "$TIMER_FILE" <<TIMER
[Unit]
Description=One-time scheduled api-change-ip execution
[Timer]
OnCalendar=$RUN_AT
Persistent=true
Unit=api-change-ip-scheduled.service
[Install]
WantedBy=timers.target
TIMER
  systemctl daemon-reload
  systemctl enable --now api-change-ip.timer
  echo "定时任务已设置：$RUN_AT"
  echo "查看：api-change-ip schedule-list；取消：api-change-ip schedule-cancel"
  exit 0
fi
if [[ "\${1:-}" == "schedule-list" ]]; then systemctl list-timers --all api-change-ip.timer; exit 0; fi
if [[ "\${1:-}" == "schedule-cancel" ]]; then
  systemctl disable --now api-change-ip.timer 2>/dev/null || true
  rm -f "$TIMER_FILE" "$SERVICE_FILE"
  systemctl daemon-reload
  echo "定时任务已取消。"
  exit 0
fi
[[ "\${1:-}" == "--scheduled" ]] && SCHEDULED=1
if [[ ! -r "$CONFIG_FILE" ]]; then echo "配置文件不存在：$CONFIG_FILE"; exit 1; fi
source "$CONFIG_FILE"
if [[ -z "\${API_TOKEN:-}" ]]; then echo "配置文件中没有 API_TOKEN。"; exit 1; fi
mkdir -p /var/lib/api-change-ip
touch "$LOG_FILE"
exec >> "$LOG_FILE" 2>&1
if [[ "$SCHEDULED" == "1" ]]; then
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
HTTP_CODE="$(curl -sS -o "$RESPONSE_FILE" -w '%{http_code}' --connect-timeout 10 --max-time 30 -X POST -H "Authorization: Bearer \${API_TOKEN}" "$API_URL")" || {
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
  echo "第\${i}次检测：\${NEW_IP:-获取失败}"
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
echo "设置一次性定时：api-change-ip schedule"
echo "查看定时任务：api-change-ip schedule-list"
echo "取消定时任务：api-change-ip schedule-cancel"
echo "现在立即执行一次 IP 切换..."
exec "$INSTALL_PATH"
