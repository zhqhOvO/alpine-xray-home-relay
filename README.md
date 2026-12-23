# 洛杉矶线路机通过 Alpine 家宽落地

这套脚本把洛杉矶线路机的部分流量转发到有公网地址的家宽住宅网络。当前推荐方案是：

```text
客户端
  ├─ 原节点：洛杉矶线路机 TCP/26574，保持不变
  └─ 家宽节点：洛杉矶线路机 TCP/20133
                   │
                   └─ sing-box VLESS + REALITY 出站
                         │
                         └─ DDNS：hkt-1.ddns-go.de:20132
                               │
                               └─ 路由器转发到 Alpine Xray TCP/20132
```

家宽的入站地址是固定的，出站地址动态变化时也不影响这个方案。线路机连接的是 DDNS 域名，家宽出站 IP 变化后只要 DDNS 记录正常，线路机配置无需重复修改。

仓库地址：[zhqhOvO/alpine-xray-home-relay](https://github.com/zhqhOvO/alpine-xray-home-relay)

## 端口和参数

| 位置 | 用途 | 默认值 |
| --- | --- | --- |
| Alpine 家宽 Xray | 接收线路机连接 | TCP/20132 |
| 家宽路由器 | 公网端口转发 | 公网 TCP/20132 → Alpine TCP/20132 |
| 洛杉矶线路机 sing-box | 家宽专用客户端入口 | TCP/20133 |
| 洛杉矶线路机原节点 | 原有业务 | TCP/26574，不修改 |
| 家宽地址 | 动态 DNS | `hkt-1.ddns-go.de` |
| REALITY SNI | 家宽入站和线路机出站必须一致 | `www.cloudflare.com` |

下面的命令都需要在对应服务器的 root shell 中执行。命令中的 `家宽UUID`、`家宽REALITY_PUBLIC_KEY` 和 `家宽REALITY_SHORT_ID` 使用 Alpine 脚本输出的真实值。不要把真实参数写入公开仓库、工单或聊天记录。

## 一、在 Alpine 家宽落地机安装 Xray

首次安装需要 Alpine 的本地终端、串口、VNC 或商家 Web 控制台。没有 SSH 端口也可以，SSH 不是这套转发的必要条件。

```sh
apk add --no-cache curl ca-certificates
HOME_PORT=20132 ash -c "$(curl -fsSL https://raw.githubusercontent.com/zhqhOvO/alpine-xray-home-relay/main/setup-home-xray-reality-alpine.sh)"
```

脚本会安装 Xray、生成 UUID 和 REALITY 密钥，检查配置并启动 OpenRC 服务。完成后请保存屏幕上显示的内容，也可以再次查看：

```sh
cat /root/xray-home-credentials.txt
rc-service xray status
ss -lntp | grep ':20132'
```

凭据文件默认是 `600` 权限。REALITY 私钥只保留在 Alpine 上，不需要复制到线路机。

### 路由器端口转发

在家宽路由器中创建一条 TCP 转发：

```text
公网 TCP/20132 → Alpine 主机内网 IP 的 TCP/20132
```

如果 Alpine 主机还有本机防火墙，也要允许 TCP/20132。只需开放这个转发端口，不需要开放 SSH 端口。若可以确定洛杉矶线路机的公网 IP，建议把来源限制为该 IP。

在洛杉矶线路机测试端口：

```bash
nc -vz hkt-1.ddns-go.de 20132
```

显示 `succeeded` 或 `open` 才继续下一步。若失败，先检查 DDNS、路由器端口转发、家宽运营商入站限制和 Alpine 监听状态。

## 二、在 sing-box 分片配置中新增 20133 入口

这个步骤适用于当前线路机服务：

```text
/etc/sing-box/bin/sing-box run -c /etc/sing-box/config.json -C /etc/sing-box/conf
```

脚本会复制 `/etc/sing-box/conf/VLESS-REALITY-26574.json` 的入站参数，创建 `/etc/sing-box/conf/00-home-residential.json`，并且只把新入口 TCP/20133 的流量送往家宽。原来的 26574 文件不会修改。

在线路机执行：

```bash
HOME_UUID='家宽UUID' \
HOME_REALITY_PUBLIC_KEY='家宽REALITY_PUBLIC_KEY' \
HOME_REALITY_SHORT_ID='家宽REALITY_SHORT_ID' \
HOME_ENTRY_PORT='20133' \
bash -c "$(curl -fsSL https://raw.githubusercontent.com/zhqhOvO/alpine-xray-home-relay/main/setup-la-sing-box-home-port-relay.sh)"
```

脚本默认使用：

```text
HOME_HOST=hkt-1.ddns-go.de
HOME_PORT=20132
HOME_REALITY_SNI=www.cloudflare.com
SOURCE_INBOUND_TAG=VLESS-REALITY-26574.json
```

参数不同时可以覆盖：

```bash
HOME_HOST='你的DDNS域名' \
HOME_PORT='20132' \
SOURCE_INBOUND_TAG='你的源入站tag' \
HOME_ENTRY_PORT='20133' \
HOME_UUID='家宽UUID' \
HOME_REALITY_PUBLIC_KEY='家宽REALITY_PUBLIC_KEY' \
HOME_REALITY_SHORT_ID='家宽REALITY_SHORT_ID' \
bash -c "$(curl -fsSL https://raw.githubusercontent.com/zhqhOvO/alpine-xray-home-relay/main/setup-la-sing-box-home-port-relay.sh)"
```

脚本会先备份已有的 `00-home-residential.json`，执行 `sing-box check`，然后重启 `sing-box`。云厂商安全组、UFW 或其他入口防火墙还需要放行线路机的 TCP/20133。例如使用 UFW 时：

```bash
ufw allow 20133/tcp
ufw reload
```

验证服务和监听端口：

```bash
sing-box check -c /etc/sing-box/config.json -C /etc/sing-box/conf
systemctl status sing-box --no-pager
ss -lntp | grep ':20133'
journalctl -u sing-box -n 50 --no-pager
```

## 三、导出家宽落地节点链接

导出脚本会从现有的 `VLESS-REALITY-26574.json` 中提取 UUID、SNI、short ID 和 REALITY 公钥，生成一个端口为 20133 的 `vless://` 链接。默认会用 `api.ipify.org` 获取线路机 IPv4，并把链接保存到 `/root/sing-box-home-20133-vless.txt`。

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/zhqhOvO/alpine-xray-home-relay/main/export-sing-box-home-port-link.sh)"
```

如果线路机使用域名或多出口，明确指定客户端应连接的地址：

```bash
PUBLIC_HOST='线路机IP或域名' \
HOME_ENTRY_PORT='20133' \
bash -c "$(curl -fsSL https://raw.githubusercontent.com/zhqhOvO/alpine-xray-home-relay/main/export-sing-box-home-port-link.sh)"
```

查看链接：

```bash
cat /root/sing-box-home-20133-vless.txt
```

把这个链接导入客户端。若不使用导出脚本，也可以复制原来的 26574 节点，只把端口改为 20133。UUID、SNI、REALITY 公钥、short ID、传输方式和指纹都保持原值。

链接包含 UUID 和 REALITY 公钥，属于敏感配置。导入客户端后不要把完整链接公开。

## 四、确认出口确实经过家宽

1. 客户端连接新的 20133 节点。
2. 访问 IP 查询页面，确认显示的是家宽住宅出口。
3. 连接原来的 26574 节点，确认原节点仍按原配置工作。

在线路机也可以先验证家宽目标连通：

```bash
getent hosts hkt-1.ddns-go.de
nc -vz hkt-1.ddns-go.de 20132
```

## 五、回滚

### 只停用家宽 20133，保留 26574

```bash
cd /etc/sing-box/conf
mv 00-home-residential.json "00-home-residential.json.disabled.$(date +%Y%m%d-%H%M%S)"
sing-box check -c /etc/sing-box/config.json -C /etc/sing-box/conf
systemctl restart sing-box
```

如果需要恢复脚本覆盖前的分片，选择对应的 `.bak.时间戳` 文件复制回 `00-home-residential.json`，然后再次执行检查和重启。

### Xray 单文件配置回滚

脚本会在修改前创建 `config.json.bak.时间戳`。恢复后执行：

```bash
cp /etc/xray/config.json.bak.时间戳 /etc/xray/config.json
xray run -test -config /etc/xray/config.json
systemctl restart xray
```

Alpine 家宽脚本修改的是 `/usr/local/etc/xray/05_inbounds.json` 和 `/usr/local/etc/xray/06_outbounds.json`，对应备份文件恢复后重启：

```sh
cp /usr/local/etc/xray/05_inbounds.json.bak.时间戳 /usr/local/etc/xray/05_inbounds.json
cp /usr/local/etc/xray/06_outbounds.json.bak.时间戳 /usr/local/etc/xray/06_outbounds.json
xray run -test -confdir /usr/local/etc/xray
rc-service xray restart
```

## 六、常见问题

### `找不到 xray，请先安装线路机的 Xray`

线路机使用的是 sing-box。请使用 `setup-la-sing-box-home-port-relay.sh`，不要使用 Xray 线路机脚本。

### `配置中没有 inbounds 数组`

这是把单文件脚本用于只有 `outbounds` 的主配置时常见的提示。当前分片方案请使用 `setup-la-sing-box-home-relay.sh` 或本 README 的 20133 独立入口脚本。

### 20133 连接超时

按顺序检查：

```bash
ss -lntp | grep ':20133'
systemctl status sing-box --no-pager
nc -vz hkt-1.ddns-go.de 20132
getent hosts hkt-1.ddns-go.de
```

同时检查线路机安全组、UFW、家宽路由器 TCP/20132 转发和 Alpine 的 Xray 状态。

### `sing-box check` 失败

先查看错误位置：

```bash
sing-box check -c /etc/sing-box/config.json -C /etc/sing-box/conf
journalctl -u sing-box -n 100 --no-pager
```

确认当前 sing-box 版本、配置目录和 `SOURCE_INBOUND_TAG`。不要删除原来的 26574 配置文件。

## 七、其他兼容脚本

| 文件 | 用途 |
| --- | --- |
| `setup-home-xray-reality-alpine.sh` | Alpine 家宽端安装 Xray、生成 REALITY 凭据并启动服务 |
| `setup-la-sing-box-home-port-relay.sh` | **推荐**，分片 sing-box 中保留 26574，新增家宽 20133 |
| `export-sing-box-home-port-link.sh` | 从 26574 配置生成 20133 节点链接 |
| `setup-la-sing-box-home-relay.sh` | 单文件 sing-box 配置，把指定客户端入站整体路由到家宽 |
| `setup-la-xray-home-relay.sh` | 单文件 Xray 配置，把指定客户端入站整体路由到家宽 |

单文件 sing-box 方案：

```bash
HOME_UUID='家宽UUID' \
HOME_REALITY_PUBLIC_KEY='家宽REALITY_PUBLIC_KEY' \
HOME_REALITY_SHORT_ID='家宽REALITY_SHORT_ID' \
bash -c "$(curl -fsSL https://raw.githubusercontent.com/zhqhOvO/alpine-xray-home-relay/main/setup-la-sing-box-home-relay.sh)"
```

这个脚本会修改单个 `config.json`，适合没有 `-C /etc/sing-box/conf` 分片目录的线路机。当前使用分片配置的线路机应优先使用 20133 独立入口脚本。

## 安全提醒

- 不要把 `/root/xray-home-credentials.txt`、完整 `vless://` 链接、UUID 或 REALITY 私钥提交到 GitHub。
- 家宽 REALITY 私钥只在 Alpine 入站配置中保存，线路机只需要公钥、UUID 和 short ID。
- 仓库脚本只包含占位符和默认参数。真实参数通过环境变量临时传入。
- 使用公开仓库的 raw 脚本前，建议固定提交版本或先查看脚本内容。
