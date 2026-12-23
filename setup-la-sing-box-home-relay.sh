#!/usr/bin/env bash
set -Eeuo pipefail

# 在使用 sing-box 的洛杉矶线路机上运行。
# 作用：增加 VLESS + REALITY 家宽出站，并把客户端入站路由到该出站。
#
# 示例：
#   HOME_UUID='你的UUID' \
#   HOME_REALITY_PUBLIC_KEY='家宽公钥' \
#   HOME_REALITY_SHORT_ID='家宽shortId' \
#   bash setup-la-sing-box-home-relay.sh
#
# 可选变量：
#   HOME_HOST            家宽 DDNS 域名，默认 hkt-1.ddns-go.de
#   HOME_PORT            家宽端口，默认 20132
#   HOME_REALITY_SNI     REALITY SNI，默认 www.cloudflare.com
#   CLIENT_INBOUND_TAG   客户端入站 tag。只有多个入站时需要填写
#   SING_BOX_CONFIG      sing-box JSON 配置路径
#   SING_BOX_SERVICE     服务名，默认 sing-box

die() {
  echo "错误：$*" >&2
  exit 1
}

info() {
  echo "[sing-box-home-relay] $*"
}

if [[ "${EUID}" -ne 0 ]]; then
  die "请使用 root 运行。"
fi

HOME_HOST="${HOME_HOST:-hkt-1.ddns-go.de}"
HOME_PORT="${HOME_PORT:-20132}"
HOME_REALITY_SNI="${HOME_REALITY_SNI:-www.cloudflare.com}"
OUTBOUND_TAG="${OUTBOUND_TAG:-home-residential}"
SING_BOX_SERVICE="${SING_BOX_SERVICE:-sing-box}"

: "${HOME_UUID:?请设置 HOME_UUID}"
: "${HOME_REALITY_PUBLIC_KEY:?请设置 HOME_REALITY_PUBLIC_KEY}"
: "${HOME_REALITY_SHORT_ID:?请设置 HOME_REALITY_SHORT_ID}"

[[ "${HOME_PORT}" =~ ^[0-9]+$ ]] || die "HOME_PORT 必须是数字。"
(( HOME_PORT >= 1 && HOME_PORT <= 65535 )) || die "HOME_PORT 必须在 1 到 65535 之间。"

SING_BOX_BIN="${SING_BOX_BIN:-$(command -v sing-box || true)}"
[[ -n "${SING_BOX_BIN}" && -x "${SING_BOX_BIN}" ]] || die "找不到 sing-box，请确认线路机已经安装 sing-box。"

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

if [[ -z "${SING_BOX_CONFIG:-}" ]]; then
  for candidate in \
    /etc/sing-box/config.json \
    /usr/local/etc/sing-box/config.json \
    /etc/sing-box/config.jsonc \
    /usr/local/etc/sing-box/config.jsonc
  do
    if [[ -f "${candidate}" ]]; then
      SING_BOX_CONFIG="${candidate}"
      break
    fi
  done
fi

[[ -n "${SING_BOX_CONFIG:-}" && -f "${SING_BOX_CONFIG}" ]] || {
  die "没有找到 sing-box 配置。请用 SING_BOX_CONFIG=/path/to/config.json 指定。"
}

case "${SING_BOX_CONFIG}" in
  *.jsonc)
    die "检测到 JSONC 配置。请先导出为普通 JSON，或在面板中添加出站和路由。"
    ;;
esac

STAMP="$(date +%Y%m%d-%H%M%S)"
BACKUP="${SING_BOX_CONFIG}.bak.${STAMP}"
cp -p "${SING_BOX_CONFIG}" "${BACKUP}"
info "已备份配置：${BACKUP}"

export HOME_HOST HOME_PORT HOME_UUID HOME_REALITY_SNI HOME_REALITY_PUBLIC_KEY
export HOME_REALITY_SHORT_ID OUTBOUND_TAG CLIENT_INBOUND_TAG="${CLIENT_INBOUND_TAG:-}"

SING_BOX_ROUTE_ACTION=1
SING_BOX_VERSION="$("${SING_BOX_BIN}" version 2>/dev/null | awk 'NR == 1 { for (i = 1; i <= NF; i++) if ($i ~ /^[0-9]+\./) { print $i; exit } }' || true)"
if [[ "${SING_BOX_VERSION}" =~ ^1\.([0-9]+) ]] && (( BASH_REMATCH[1] < 11 )); then
  SING_BOX_ROUTE_ACTION=0
fi
export SING_BOX_ROUTE_ACTION

"${PYTHON_BIN}" - "${SING_BOX_CONFIG}" <<'PY'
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
    raise SystemExit("sing-box 配置顶层必须是 JSON 对象。")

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

outbounds = data.setdefault("outbounds", [])
if not isinstance(outbounds, list):
    raise SystemExit("配置中的 outbounds 必须是数组。")
data["outbounds"] = [
    item for item in outbounds
    if not (isinstance(item, dict) and item.get("tag") == outbound_tag)
]
data["outbounds"].append(outbound)

route = data.setdefault("route", {})
if not isinstance(route, dict):
    raise SystemExit("配置中的 route 必须是对象。")
rules = route.setdefault("rules", [])
if not isinstance(rules, list):
    raise SystemExit("配置中的 route.rules 必须是数组。")
route["rules"] = [
    item for item in rules
    if not (
        isinstance(item, dict)
        and (
            item.get("outbound") == outbound_tag
            or (
                item.get("action") == "route"
                and item.get("outbound") == outbound_tag
            )
        )
    )
]
route_rule = {
    "inbound": inbound_tags,
    "outbound": outbound_tag,
}
if os.environ.get("SING_BOX_ROUTE_ACTION", "1") == "1":
    route_rule["action"] = "route"
route["rules"].insert(0, route_rule)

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

info "正在检查 sing-box 配置..."
"${SING_BOX_BIN}" check -c "${SING_BOX_CONFIG}"

restart_done=0
if command -v systemctl >/dev/null 2>&1 && systemctl cat "${SING_BOX_SERVICE}.service" >/dev/null 2>&1; then
  systemctl restart "${SING_BOX_SERVICE}"
  restart_done=1
elif command -v rc-service >/dev/null 2>&1; then
  rc-service "${SING_BOX_SERVICE}" restart || rc-service "${SING_BOX_SERVICE}" start
  restart_done=1
elif command -v service >/dev/null 2>&1; then
  service "${SING_BOX_SERVICE}" restart
  restart_done=1
fi

(( restart_done == 1 )) || die "配置检查通过，但没有找到服务管理器。请手动重启 sing-box。"

info "线路机配置完成。"
info "家宽目标：${HOME_HOST}:${HOME_PORT}"
if command -v systemctl >/dev/null 2>&1; then
  systemctl --no-pager --full status "${SING_BOX_SERVICE}" | sed -n '1,12p' || true
elif command -v rc-service >/dev/null 2>&1; then
  rc-service "${SING_BOX_SERVICE}" status || true
fi
