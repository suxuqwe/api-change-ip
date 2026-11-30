#!/usr/bin/env bash
set -Eeuo pipefail

# api-change-ip 一键安装脚本
# 首次运行输入 API Token；Token 仅保存在本机，不上传到 GitHub。

INSTALL_PATH="/usr/local/bin/api-change-ip"
CONFIG_DIR="/etc/api-change-ip"
CONFIG_FILE="${CONFIG_DIR}/config"
STATE_DIR="/var/lib/api-change-ip"
LOG_FILE="/var/log/api-change-ip.log"
API_URL="https://ippanel.boil.network/api/v1/changeIP/"

if [[ "${EUID}" -ne 0 ]]; then
  echo "请使用 root 用户运行。"
  exit 1
fi

command -v curl >/dev/null 2>&1 || {
  if command -v apt-get >/dev/null 2>&1; then
    apt-get update
    apt-get install -y curl
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y curl
  elif command -v yum >/dev/null 2>&1; then
    yum install -y curl
  else
    echo "未找到包管理器，请先安装 curl。"
    exit 1
  fi
}

mkdir -p "$CONFIG_DIR" "$STATE_DIR"
chmod 700 "$CONFIG_DIR" "$STATE_DIR"

if [[ ! -s "$CONFIG_FILE" ]]; then
  echo "首次配置 api-change-ip"
  read -rsp "请输入 API Token（输入不显示）: " API_TOKEN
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
set -Eeuo pipefail

CONFIG_FILE="/etc/api-change-ip/config"
STATE_DIR="/var/lib/api-change-ip"
LOG_FILE="/var/log/api-change-ip.log"
API_URL="https://ippanel.boil.network/api/v1/changeIP/"

if [[ "${EUID}" -ne 0 ]]; then
  echo "请使用 root 用户运行。"
  exit 1
fi
if [[ ! -r "$CONFIG_FILE" ]]; then
  echo "配置文件不存在：$CONFIG_FILE"
  exit 1
fi
# shellcheck disable=SC1090
source "$CONFIG_FILE"
if [[ -z "${API_TOKEN:-}" ]]; then
  echo "配置文件中没有 API_TOKEN。"
  exit 1
fi

mkdir -p "$STATE_DIR"
touch "$LOG_FILE"
exec > >(tee -a "$LOG_FILE") 2>&1

get_ip() {
  curl -4 -fsS --connect-timeout 8 --max-time 15 https://ipv4.icanhazip.com | tr -d '\r\n '
}

echo "获取当前公网 IPv4..."
OLD_IP="$(get_ip)" || {
  echo "获取当前公网 IP 失败。"
  exit 1
}
if [[ -z "$OLD_IP" ]]; then
  echo "获取到的公网 IP 为空。"
  exit 1
}
echo "当前 IP：$OLD_IP"

echo "开始请求切换 IP..."
HTTP_CODE="$(curl -sS -o /tmp/api-change-ip-response.$$ -w '%{http_code}' \
  --connect-timeout 10 --max-time 30 -X POST \
  -H "Authorization: Bearer ${API_TOKEN}" \
  "$API_URL")" || {
    cat /tmp/api-change-ip-response.$$ 2>/dev/null || true
    rm -f /tmp/api-change-ip-response.$$
    echo "API 请求失败。"
    exit 1
  }
cat /tmp/api-change-ip-response.$$ 2>/dev/null || true
rm -f /tmp/api-change-ip-response.$$
if [[ ! "$HTTP_CODE" =~ ^2 ]]; then
  echo "API 返回 HTTP $HTTP_CODE，切换请求未成功。"
  exit 1
fi

echo "等待 IP 切换（最多 5 分钟）..."
for i in $(seq 1 30); do
  sleep 10
  NEW_IP="$(get_ip 2>/dev/null || true)"
  echo "第${i}次检测：${NEW_IP:-获取失败}"
  if [[ -n "$NEW_IP" && "$NEW_IP" != "$OLD_IP" ]]; then
    echo "IP 已切换：$OLD_IP -> $NEW_IP"
    exit 0
  fi
done

echo "5 分钟内 IP 未变化。"
exit 1
RUNNER

chmod 755 "$INSTALL_PATH"
echo
echo "安装完成！"
echo "执行命令：api-change-ip"
echo "查看日志：tail -f $LOG_FILE"
echo "配置文件：$CONFIG_FILE（权限 600）"
echo
echo "现在立即执行一次 IP 切换..."
exec "$INSTALL_PATH"
