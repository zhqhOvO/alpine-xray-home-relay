#!/usr/bin/env bash
set -Eeuo pipefail

# 在洛杉矶线路机上运行。
# 作用：为现有 Xray 增加 VLESS + REALITY 家宽出站，并把客户端入站路由到该出站。
#
# 示例：
#   HOME_UUID='你的UUID' \
#   HOME_REALITY_PUBLIC_KEY='家宽公钥' \
#   HOME_REALITY_SHORT_ID='家宽shortId' \
#   bash setup-la-xray-home-relay.sh
#
# 可选变量：
#   HOME_HOST            家宽 DDNS 域名，默认 hkt-1.ddns-go.de
#   HOME_PORT            家宽端口，默认 20132
#   HOME_REALITY_SNI     REALITY SNI，默认 www.cloudflare.com
#   CLIENT_INBOUND_TAG   客户端入站 tag。只有多个入站时需要填写
#   XRAY_CONFIG          Xray JSON 配置路径
#   XRAY_SERVICE         服务名，默认 xray

die() {
  echo "错误：$*" >&2
  exit 1
}

info() {
  echo "[xray-home-relay] $*"
}

if [[ "${EUID}" -ne 0 ]]; then
  die "请使用 root 运行。"
fi

HOME_HOST="${HOME_HOST:-hkt-1.ddns-go.de}"
HOME_PORT="${HOME_PORT:-20132}"
HOME_REALITY_SNI="${HOME_REALITY_SNI:-www.cloudflare.com}"
OUTBOUND_TAG="${OUTBOUND_TAG:-home-residential}"
XRAY_SERVICE="${XRAY_SERVICE:-xray}"

: "${HOME_UUID:?请设置 HOME_UUID}"
: "${HOME_REALITY_PUBLIC_KEY:?请设置 HOME_REALITY_PUBLIC_KEY}"
: "${HOME_REALITY_SHORT_ID:?请设置 HOME_REALITY_SHORT_ID}"

[[ "${HOME_PORT}" =~ ^[0-9]+$ ]] || die "HOME_PORT 必须是数字。"
(( HOME_PORT >= 1 && HOME_PORT <= 65535 )) || die "HOME_PORT 必须在 1 到 65535 之间。"

XRAY_BIN="${XRAY_BIN:-$(command -v xray || true)}"
[[ -n "${XRAY_BIN}" && -x "${XRAY_BIN}" ]] || die "找不到 xray，请先安装线路机的 Xray。"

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
    die "找不到 Python，也无法自动安装。请先安装 python3。"
  fi
  PYTHON_BIN="$(command -v python3 || command -v python || true)"
fi
[[ -n "${PYTHON_BIN}" ]] || die "python3 安装失败。"

if [[ -z "${XRAY_CONFIG:-}" ]]; then
  for candidate in \
    /usr/local/etc/xray/config.json \
    /etc/xray/config.json \
    /usr/local/etc/xray/config.jsonc \
    /etc/xray/config.jsonc
  do
    if [[ -f "${candidate}" ]]; then
      XRAY_CONFIG="${candidate}"
      break
    fi
  done
fi

[[ -n "${XRAY_CONFIG:-}" && -f "${XRAY_CONFIG}" ]] || {
  die "没有找到 Xray 单文件配置。请用 XRAY_CONFIG=/path/to/config.json 指定。3x-ui 请在面板的 Xray 配置中添加。"
}

case "${XRAY_CONFIG}" in
  *.jsonc)
    die "检测到 JSONC 配置。请在 3x-ui/Xray 面板中添加，或先导出为纯 JSON 后使用本脚本。"
    ;;
esac

STAMP="$(date +%Y%m%d-%H%M%S)"
BACKUP="${XRAY_CONFIG}.bak.${STAMP}"
cp -p "${XRAY_CONFIG}" "${BACKUP}"
info "已备份配置：${BACKUP}"

export HOME_HOST HOME_PORT HOME_UUID HOME_REALITY_SNI HOME_REALITY_PUBLIC_KEY
export HOME_REALITY_SHORT_ID OUTBOUND_TAG CLIENT_INBOUND_TAG="${CLIENT_INBOUND_TAG:-}"

"${PYTHON_BIN}" - "${XRAY_CONFIG}" <<'PY'
import json
import os
import pathlib
import stat
import sys
import tempfile

path = pathlib.Path(sys.argv[1])
with path.open("r", encoding="utf-8") as handle:
    data = json.load(handle)

if not isinstance(data, dict):
    raise SystemExit("Xray 配置顶层必须是 JSON 对象。")

inbounds = data.get("inbounds")
if not isinstance(inbounds, list):
    raise SystemExit("配置中没有 inbounds 数组。")

tag_text = os.environ.get("CLIENT_INBOUND_TAG", "").strip()
if tag_text:
    inbound_tags = [item.strip() for item in tag_text.split(",") if item.strip()]
else:
    tags = []
    for inbound in inbounds:
        if isinstance(inbound, dict) and inbound.get("tag"):
            tag = str(inbound["tag"])
            lowered = tag.lower()
            if not any(word in lowered for word in ("api", "metric", "stats", "control")):
                tags.append(tag)
    if len(tags) == 1:
        inbound_tags = tags
    elif len(inbounds) == 1 and isinstance(inbounds[0], dict):
        inbounds[0].setdefault("tag", "client-in")
        inbound_tags = [str(inbounds[0]["tag"])]
    else:
        available = [str(item.get("tag", "(无tag)")) for item in inbounds if isinstance(item, dict)]
        raise SystemExit(
            "无法自动确定客户端入站 tag。请设置 CLIENT_INBOUND_TAG。当前入站："
            + ", ".join(available)
        )

outbound_tag = os.environ["OUTBOUND_TAG"]
outbound = {
    "tag": outbound_tag,
    "protocol": "vless",
    "settings": {
        "address": os.environ["HOME_HOST"],
        "port": int(os.environ["HOME_PORT"]),
        "id": os.environ["HOME_UUID"],
        "encryption": "none",
        "flow": "xtls-rprx-vision",
    },
    "streamSettings": {
        "network": "tcp",
        "security": "reality",
        "realitySettings": {
            "fingerprint": "chrome",
            "serverName": os.environ["HOME_REALITY_SNI"],
            "publicKey": os.environ["HOME_REALITY_PUBLIC_KEY"],
            "shortId": os.environ["HOME_REALITY_SHORT_ID"],
            "spiderX": "/",
        },
    },
}

outbounds = data.setdefault("outbounds", [])
if not isinstance(outbounds, list):
    raise SystemExit("配置中的 outbounds 必须是数组。")
data["outbounds"] = [
    item for item in outbounds
    if not (isinstance(item, dict) and item.get("tag") == outbound_tag)
]
data["outbounds"].append(outbound)

routing = data.setdefault("routing", {})
if not isinstance(routing, dict):
    raise SystemExit("配置中的 routing 必须是对象。")
rules = routing.setdefault("rules", [])
if not isinstance(rules, list):
    raise SystemExit("配置中的 routing.rules 必须是数组。")
routing["rules"] = [
    item for item in rules
    if not (isinstance(item, dict) and item.get("outboundTag") == outbound_tag)
]
routing["rules"].insert(0, {
    "type": "field",
    "inboundTag": inbound_tags,
    "outboundTag": outbound_tag,
})

original = path.stat()
with tempfile.NamedTemporaryFile(
    "w",
    encoding="utf-8",
    dir=str(path.parent),
    prefix=f".{path.name}.",
    suffix=".tmp",
    delete=False,
) as handle:
    temp_name = pathlib.Path(handle.name)
    json.dump(data, handle, ensure_ascii=False, indent=2)
    handle.write("\n")

os.chmod(temp_name, stat.S_IMODE(original.st_mode))
try:
    os.chown(temp_name, original.st_uid, original.st_gid)
except (AttributeError, PermissionError, OSError):
    pass
os.replace(temp_name, path)
print("已写入出站和路由。客户端入站 tag：" + ", ".join(inbound_tags))
PY

info "正在检查 Xray 配置..."
"${XRAY_BIN}" run -test -config "${XRAY_CONFIG}"

restart_done=0
if command -v systemctl >/dev/null 2>&1 && systemctl cat "${XRAY_SERVICE}.service" >/dev/null 2>&1; then
  systemctl restart "${XRAY_SERVICE}"
  restart_done=1
elif command -v rc-service >/dev/null 2>&1; then
  rc-service "${XRAY_SERVICE}" restart || rc-service "${XRAY_SERVICE}" start
  restart_done=1
elif command -v service >/dev/null 2>&1; then
  service "${XRAY_SERVICE}" restart
  restart_done=1
fi

(( restart_done == 1 )) || die "配置检查通过，但没有找到服务管理器。请手动重启 Xray。"

info "线路机配置完成。"
info "家宽目标：${HOME_HOST}:${HOME_PORT}"
info "服务状态："
if command -v systemctl >/dev/null 2>&1; then
  systemctl --no-pager --full status "${XRAY_SERVICE}" | sed -n '1,12p' || true
elif command -v rc-service >/dev/null 2>&1; then
  rc-service "${XRAY_SERVICE}" status || true
fi
