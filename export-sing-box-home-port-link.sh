#!/usr/bin/env bash
set -Eeuo pipefail

# 从线路机现有的 26574 VLESS REALITY 配置导出新 20133 入口的节点链接。
# 新入口由 setup-la-sing-box-home-port-relay.sh 复制 26574 创建。
#
# 可选变量：
#   PUBLIC_HOST       线路机 IP 或域名，默认通过 api.ipify.org 获取 IPv4
#   HOME_ENTRY_PORT   新入口端口，默认 20133
#   SOURCE_CONFIG     源入站配置，默认 /etc/sing-box/conf/VLESS-REALITY-26574.json
#   OUTPUT_FILE       输出文件，默认 /root/sing-box-home-20133-vless.txt

die() {
  echo "错误：$*" >&2
  exit 1
}

SOURCE_CONFIG="${SOURCE_CONFIG:-/etc/sing-box/conf/VLESS-REALITY-26574.json}"
HOME_ENTRY_PORT="${HOME_ENTRY_PORT:-20133}"
OUTPUT_FILE="${OUTPUT_FILE:-/root/sing-box-home-${HOME_ENTRY_PORT}-vless.txt}"
PUBLIC_HOST="${PUBLIC_HOST:-}"

[[ -f "${SOURCE_CONFIG}" ]] || die "找不到源配置：${SOURCE_CONFIG}"
[[ "${HOME_ENTRY_PORT}" =~ ^[0-9]+$ ]] || die "HOME_ENTRY_PORT 必须是数字。"
(( HOME_ENTRY_PORT >= 1 && HOME_ENTRY_PORT <= 65535 )) || die "HOME_ENTRY_PORT 超出端口范围。"

PYTHON_BIN="${PYTHON_BIN:-$(command -v python3 || command -v python || true)}"
[[ -n "${PYTHON_BIN}" ]] || die "找不到 python3 或 python。"

if [[ -z "${PUBLIC_HOST}" ]]; then
  command -v curl >/dev/null 2>&1 || die "未设置 PUBLIC_HOST，且找不到 curl。"
  PUBLIC_HOST="$(curl -4fsSL https://api.ipify.org)"
fi

export SOURCE_CONFIG HOME_ENTRY_PORT OUTPUT_FILE PUBLIC_HOST

"${PYTHON_BIN}" - <<'PY'
import json
import os
from pathlib import Path
from urllib.parse import urlencode

path = Path(os.environ["SOURCE_CONFIG"])
with path.open("r", encoding="utf-8") as handle:
    config = json.load(handle)

inbound = config.get("inbounds", [{}])[0]
users = inbound.get("users", [])
user = users[0] if users else {}
tls = inbound.get("tls", {})
reality = tls.get("reality", {})

uuid = user.get("uuid") or user.get("id")
server_name = tls.get("server_name", "")
short_id = reality.get("short_id", "")
if isinstance(short_id, list):
    short_id = short_id[0] if short_id else ""

public_key = ""
for outbound in config.get("outbounds", []):
    tag = str(outbound.get("tag", ""))
    if tag.startswith("public_key_"):
        public_key = tag[len("public_key_"):]
        break

if not uuid:
    raise SystemExit("源配置中没有 VLESS UUID。")
if not server_name:
    raise SystemExit("源配置中没有 REALITY server_name。")
if not short_id:
    raise SystemExit("源配置中没有 REALITY short_id。")
if not public_key:
    raise SystemExit("源配置的 outbounds 中没有 public_key_ 开头的公钥标签。")

host = os.environ["PUBLIC_HOST"].strip()
host = host.replace("https://", "").replace("http://", "").rstrip("/")
if ":" in host and not host.startswith("["):
    host = f"[{host}]"

query = urlencode({
    "encryption": "none",
    "flow": "xtls-rprx-vision",
    "security": "reality",
    "sni": server_name,
    "fp": "chrome",
    "pbk": public_key,
    "sid": short_id,
    "type": "tcp",
})
link = f"vless://{uuid}@{host}:{os.environ['HOME_ENTRY_PORT']}?{query}#home-{os.environ['HOME_ENTRY_PORT']}"

output = Path(os.environ["OUTPUT_FILE"])
output.write_text(link + "\n", encoding="utf-8")
try:
    output.chmod(0o600)
except OSError:
    pass

print(link)
print(f"已保存到：{output}")
PY
