#!/usr/bin/env bash
set -Eeuo pipefail

# 在使用 sing-box 分片配置的线路机上运行。
# 作用：复制现有 VLESS REALITY 入站，创建一个新的端口，
#      只把新入口的流量转发到 Alpine 家宽。
#
# 默认值：
#   SOURCE_INBOUND_TAG=VLESS-REALITY-26574.json
#   HOME_ENTRY_PORT=20133
#   SING_BOX_CONF_DIR=/etc/sing-box/conf
#
# 运行示例：
#   HOME_UUID='你的UUID' \
#   HOME_REALITY_PUBLIC_KEY='家宽公钥' \
#   HOME_REALITY_SHORT_ID='家宽shortId' \
#   bash setup-la-sing-box-home-port-relay.sh

die() {
  echo "错误：$*" >&2
  exit 1
}

info() {
  echo "[sing-box-home-port-relay] $*"
}

if [[ "${EUID}" -ne 0 ]]; then
  die "请使用 root 运行。"
fi

HOME_HOST="${HOME_HOST:-hkt-1.ddns-go.de}"
HOME_PORT="${HOME_PORT:-20132}"
HOME_REALITY_SNI="${HOME_REALITY_SNI:-www.cloudflare.com}"
HOME_ENTRY_PORT="${HOME_ENTRY_PORT:-20133}"
SOURCE_INBOUND_TAG="${SOURCE_INBOUND_TAG:-VLESS-REALITY-26574.json}"
HOME_INBOUND_TAG="${HOME_INBOUND_TAG:-VLESS-REALITY-HOME-${HOME_ENTRY_PORT}}"
OUTBOUND_TAG="${OUTBOUND_TAG:-home-residential}"
SING_BOX_CONFIG="${SING_BOX_CONFIG:-/etc/sing-box/config.json}"
SING_BOX_CONF_DIR="${SING_BOX_CONF_DIR:-/etc/sing-box/conf}"
SING_BOX_SERVICE="${SING_BOX_SERVICE:-sing-box}"

: "${HOME_UUID:?请设置 HOME_UUID}"
: "${HOME_REALITY_PUBLIC_KEY:?请设置 HOME_REALITY_PUBLIC_KEY}"
: "${HOME_REALITY_SHORT_ID:?请设置 HOME_REALITY_SHORT_ID}"

for number_name in HOME_PORT HOME_ENTRY_PORT; do
  number_value="${!number_name}"
  [[ "${number_value}" =~ ^[0-9]+$ ]] || die "${number_name} 必须是数字。"
  (( number_value >= 1 && number_value <= 65535 )) || die "${number_name} 超出端口范围。"
done

[[ -f "${SING_BOX_CONFIG}" ]] || die "找不到 ${SING_BOX_CONFIG}。"
[[ -d "${SING_BOX_CONF_DIR}" ]] || die "找不到 sing-box 分片目录 ${SING_BOX_CONF_DIR}。"

SING_BOX_BIN="${SING_BOX_BIN:-$(command -v sing-box || true)}"
if [[ -z "${SING_BOX_BIN}" && -x /etc/sing-box/bin/sing-box ]]; then
  SING_BOX_BIN=/etc/sing-box/bin/sing-box
fi
[[ -n "${SING_BOX_BIN}" && -x "${SING_BOX_BIN}" ]] || die "找不到 sing-box。"

PYTHON_BIN="$(command -v python3 || command -v python || true)"
if [[ -z "${PYTHON_BIN}" ]]; then
  if command -v apt-get >/dev/null 2>&1; then
    info "未找到 Python，正在安装 python3..."
    apt-get update
    DEBIAN_FRONTEND=noninteractive apt-get install -y python3
  elif command -v apk >/dev/null 2>&1; then
    info "未找到 Python，正在安装 python3..."
    apk add --no-cache python3
  else
    die "找不到 Python，也无法自动安装。"
  fi
  PYTHON_BIN="$(command -v python3 || command -v python || true)"
fi
[[ -n "${PYTHON_BIN}" ]] || die "python3 安装失败。"

SING_BOX_ROUTE_ACTION=1
SING_BOX_VERSION="$("${SING_BOX_BIN}" version 2>/dev/null | awk 'NR == 1 { for (i = 1; i <= NF; i++) if ($i ~ /^[0-9]+\./) { print $i; exit } }' || true)"
if [[ "${SING_BOX_VERSION}" =~ ^1\.([0-9]+) ]] && (( BASH_REMATCH[1] < 11 )); then
  SING_BOX_ROUTE_ACTION=0
fi

export HOME_HOST HOME_PORT HOME_UUID HOME_REALITY_SNI HOME_REALITY_PUBLIC_KEY
export HOME_REALITY_SHORT_ID HOME_ENTRY_PORT SOURCE_INBOUND_TAG HOME_INBOUND_TAG
export OUTBOUND_TAG SING_BOX_CONFIG SING_BOX_CONF_DIR SING_BOX_ROUTE_ACTION

"${PYTHON_BIN}" - <<'PY'
import copy
import json
import os
import pathlib
import stat
import tempfile
from datetime import datetime

conf_dir = pathlib.Path(os.environ["SING_BOX_CONF_DIR"])
source_tag = os.environ["SOURCE_INBOUND_TAG"]
home_port = int(os.environ["HOME_ENTRY_PORT"])
home_inbound_tag = os.environ["HOME_INBOUND_TAG"]
outbound_tag = os.environ["OUTBOUND_TAG"]

json_files = sorted(conf_dir.glob("*.json"))
if not json_files:
    raise SystemExit("分片目录中没有 JSON 配置文件。")

source_inbound = None
source_path = None
all_inbounds = []

for path in json_files:
    try:
        with path.open("r", encoding="utf-8") as handle:
            data = json.load(handle)
    except Exception as exc:
        raise SystemExit(f"读取 {path} 失败：{exc}")

    for inbound in data.get("inbounds", []):
        if not isinstance(inbound, dict):
            continue
        all_inbounds.append((path, inbound))
        if inbound.get("tag") == source_tag:
            source_inbound = inbound
            source_path = path

if source_inbound is None:
    available = ", ".join(
        str(inbound.get("tag", "(无tag)"))
        for _, inbound in all_inbounds
    )
    raise SystemExit(
        f"找不到源入站 {source_tag}。当前入站：{available}"
    )

for path, inbound in all_inbounds:
    existing_port = inbound.get("listen_port")
    if existing_port == home_port and inbound.get("tag") != home_inbound_tag:
        raise SystemExit(
            f"端口 {home_port} 已被 {inbound.get('tag', '(无tag)')} 使用，请更换 HOME_ENTRY_PORT。"
        )

new_inbound = copy.deepcopy(source_inbound)
new_inbound["tag"] = home_inbound_tag
new_inbound["listen_port"] = home_port

outbound = {
    "type": "vless",
    "tag": outbound_tag,
    "server": os.environ["HOME_HOST"],
    "server_port": int(os.environ["HOME_PORT"]),
    "uuid": os.environ["HOME_UUID"],
    "flow": "xtls-rprx-vision",
    "network": "tcp",
    "tls": {
        "enabled": True,
        "server_name": os.environ["HOME_REALITY_SNI"],
        "utls": {
            "enabled": True,
            "fingerprint": "chrome",
        },
        "reality": {
            "enabled": True,
            "public_key": os.environ["HOME_REALITY_PUBLIC_KEY"],
            "short_id": os.environ["HOME_REALITY_SHORT_ID"],
        },
    },
}

route_rule = {
    "inbound": [home_inbound_tag],
    "outbound": outbound_tag,
}
if os.environ.get("SING_BOX_ROUTE_ACTION", "1") == "1":
    route_rule["action"] = "route"

fragment = {
    "inbounds": [new_inbound],
    "outbounds": [outbound],
    "route": {
        "rules": [route_rule],
    },
}

target = conf_dir / "00-home-residential.json"
if target.exists():
    stamp = datetime.now().strftime("%Y%m%d-%H%M%S")
    backup = target.with_name(target.name + ".bak." + stamp)
    backup.write_bytes(target.read_bytes())
    print(f"已备份旧分片：{backup}")

mode = stat.S_IRUSR | stat.S_IWUSR | stat.S_IRGRP | stat.S_IROTH
if target.exists():
    mode = stat.S_IMODE(target.stat().st_mode)

with tempfile.NamedTemporaryFile(
    "w",
    encoding="utf-8",
    dir=str(conf_dir),
    prefix=".00-home-residential.",
    suffix=".tmp",
    delete=False,
) as handle:
    temp_path = pathlib.Path(handle.name)
    json.dump(fragment, handle, ensure_ascii=False, indent=2)
    handle.write("\n")

os.chmod(temp_path, mode)
os.replace(temp_path, target)
print(f"源入站：{source_path} / {source_tag}")
print(f"新入站：{home_inbound_tag} / TCP {home_port}")
print(f"家宽出站：{os.environ['HOME_HOST']}:{os.environ['HOME_PORT']}")
PY

info "正在检查 sing-box 分片配置..."
"${SING_BOX_BIN}" check -c "${SING_BOX_CONFIG}" -C "${SING_BOX_CONF_DIR}"

if command -v systemctl >/dev/null 2>&1 && systemctl cat "${SING_BOX_SERVICE}.service" >/dev/null 2>&1; then
  systemctl restart "${SING_BOX_SERVICE}"
elif command -v rc-service >/dev/null 2>&1; then
  rc-service "${SING_BOX_SERVICE}" restart || rc-service "${SING_BOX_SERVICE}" start
elif command -v service >/dev/null 2>&1; then
  service "${SING_BOX_SERVICE}" restart
else
  die "配置检查通过，但没有找到服务管理器。请手动重启 sing-box。"
fi

info "配置完成。26574 入站未修改。"
info "新的客户端入口端口：${HOME_ENTRY_PORT}"
info "客户端沿用 26574 的参数，只把端口改为 ${HOME_ENTRY_PORT}。"
if command -v systemctl >/dev/null 2>&1; then
  systemctl --no-pager --full status "${SING_BOX_SERVICE}" | sed -n '1,12p' || true
elif command -v rc-service >/dev/null 2>&1; then
  rc-service "${SING_BOX_SERVICE}" status || true
fi
