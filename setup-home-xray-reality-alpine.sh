#!/bin/ash
set -eu

# 在 Alpine 家宽落地机的本地终端、串口或 Web 控制台执行。
# 默认使用公网 TCP/20132。
#
# 示例：
#   HOME_PORT=20132 sh setup-home-xray-reality-alpine.sh
#
# 可选变量：
#   HOME_PORT       公网端口，默认 20132
#   REALITY_TARGET  REALITY 目标，默认 www.cloudflare.com:443
#   REALITY_SNI     REALITY serverName，默认 www.cloudflare.com
#   LA_PUBLIC_IP    如果启用 pf/iptables，请自行限制为洛杉矶公网 IP

if [ "$(id -u)" -ne 0 ]; then
  echo "请用 root 运行。"
  exit 1
fi

HOME_PORT="${HOME_PORT:-20132}"
REALITY_TARGET="${REALITY_TARGET:-www.cloudflare.com:443}"
REALITY_SNI="${REALITY_SNI:-www.cloudflare.com}"
XRAY_DIR="/usr/local/etc/xray"
INBOUND_FILE="${XRAY_DIR}/05_inbounds.json"
OUTBOUND_FILE="${XRAY_DIR}/06_outbounds.json"
STAMP="$(date +%Y%m%d-%H%M%S)"

case "$HOME_PORT" in
  ''|*[!0-9]*) echo "HOME_PORT 必须是数字。"; exit 1 ;;
esac
if [ "$HOME_PORT" -lt 1 ] || [ "$HOME_PORT" -gt 65535 ]; then
  echo "HOME_PORT 必须在 1 到 65535 之间。"
  exit 1
fi

echo "[1/6] 安装依赖并安装 Alpine 版 Xray..."
apk add --no-cache curl unzip ca-certificates
INSTALLER="$(mktemp)"
curl -fsSL \
  https://github.com/XTLS/Xray-install/raw/main/alpinelinux/install-release.sh \
  -o "$INSTALLER"
ash "$INSTALLER" install
rm -f "$INSTALLER"

XRAY="/usr/local/bin/xray"
if [ ! -x "$XRAY" ]; then
  echo "找不到 $XRAY"
  exit 1
fi

echo "[2/6] 生成 UUID 和 REALITY 密钥..."
UUID="$("$XRAY" uuid)"
KEYS="$("$XRAY" x25519)"
PRIVATE_KEY="$(printf '%s\n' "$KEYS" | awk -F': ' '/^(Private key|PrivateKey):/ {print $2; exit}')"
PUBLIC_KEY="$(printf '%s\n' "$KEYS" | awk -F': ' '/^(Public key|Password|Password \(PublicKey\)):/ {print $2; exit}')"
SHORT_ID="$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"

if [ -z "$PRIVATE_KEY" ] || [ -z "$PUBLIC_KEY" ]; then
  echo "REALITY 密钥生成失败。"
  exit 1
fi

mkdir -p "$XRAY_DIR"
if [ -f "$INBOUND_FILE" ]; then
  cp -p "$INBOUND_FILE" "${INBOUND_FILE}.bak.${STAMP}"
fi
if [ -f "$OUTBOUND_FILE" ]; then
  cp -p "$OUTBOUND_FILE" "${OUTBOUND_FILE}.bak.${STAMP}"
fi

echo "[3/6] 写入 Alpine 配置分片..."
cat >"$INBOUND_FILE" <<JSON
{
  "inbounds": [
    {
      "tag": "from-la",
      "listen": "0.0.0.0",
      "port": ${HOME_PORT},
      "protocol": "vless",
      "settings": {
        "clients": [
          {
            "id": "${UUID}",
            "flow": "xtls-rprx-vision"
          }
        ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "tcp",
        "security": "reality",
        "realitySettings": {
          "show": false,
          "dest": "${REALITY_TARGET}",
          "xver": 0,
          "serverNames": [
            "${REALITY_SNI}"
          ],
          "privateKey": "${PRIVATE_KEY}",
          "shortIds": [
            "${SHORT_ID}"
          ]
        }
      },
      "sniffing": {
        "enabled": true,
        "destOverride": [
          "http",
          "tls",
          "quic"
        ],
        "routeOnly": true
      }
    }
  ]
}
JSON

cat >"$OUTBOUND_FILE" <<'JSON'
{
  "outbounds": [
    {
      "tag": "direct",
      "protocol": "freedom"
    },
    {
      "tag": "block",
      "protocol": "blackhole"
    }
  ]
}
JSON

chown root:xray "$INBOUND_FILE" "$OUTBOUND_FILE" 2>/dev/null || true
chmod 640 "$INBOUND_FILE" "$OUTBOUND_FILE"

echo "[4/6] 检查配置..."
"$XRAY" run -test -confdir "$XRAY_DIR"

echo "[5/6] 启用并重启 OpenRC 服务..."
rc-update add xray default >/dev/null 2>&1 || true
rc-service xray restart || rc-service xray start
if ! rc-service xray status >/dev/null 2>&1; then
  echo "Xray 启动失败，最近日志："
  tail -n 50 /var/log/xray/*.log 2>/dev/null || true
  exit 1
fi

CREDENTIALS="/root/xray-home-credentials.txt"
cat >"$CREDENTIALS" <<EOF
HOME_PORT=${HOME_PORT}
REALITY_TARGET=${REALITY_TARGET}
REALITY_SNI=${REALITY_SNI}
UUID=${UUID}
REALITY_PUBLIC_KEY=${PUBLIC_KEY}
REALITY_SHORT_ID=${SHORT_ID}
EOF
chmod 600 "$CREDENTIALS"

echo "[6/6] 完成。"
echo
cat "$CREDENTIALS"
echo
echo "路由器请转发公网 TCP/${HOME_PORT} 到此 Alpine 主机的 TCP/${HOME_PORT}。"
echo "参数已保存到 ${CREDENTIALS}。"


