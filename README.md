# 洛杉矶线路机转 Alpine 家宽落地机
## 直接远程执行

确认你已经进入 Alpine 主机的 root shell 后，可以直接执行：

```sh
apk add --no-cache curl ca-certificates && curl -fsSL "https://raw.githubusercontent.com/zhqhOvO/alpine-xray-home-relay/main/setup-home-xray-reality-alpine.sh?$(date +%s)" | HOME_PORT=20132 ash
```

脚本默认监听 TCP/20132。执行前请确认端口转发和当前配置允许覆盖对应的 Xray 配置分片。

## 1. 在 Alpine 落地机运行脚本

使用 Alpine 专用脚本，默认公网端口是 `20132`。

```sh
chmod +x setup-home-xray-reality-alpine.sh
HOME_PORT=20132 sh setup-home-xray-reality-alpine.sh
```

脚本会安装 Xray、生成 UUID 和 REALITY 密钥，并通过 OpenRC 启动服务。参数会保存到：

```text
/root/xray-home-credentials.txt
```

路由器需要转发：

```text
公网 TCP/20132 → Alpine 主机 TCP/20132
```

## 2. 洛杉矶线路机添加出站

你的动态公网地址通过 DDNS 域名访问，所以 `address` 填：

```text
hkt-1.ddns-go.de
```

把下面对象加入线路机现有配置的 `outbounds` 数组。占位符替换成脚本输出的值。

```json
{
  "tag": "home-residential",
  "protocol": "vless",
  "settings": {
    "address": "hkt-1.ddns-go.de",
    "port": 20132,
    "id": "家宽UUID",
    "encryption": "none",
    "flow": "xtls-rprx-vision"
  },
  "streamSettings": {
    "network": "tcp",
    "security": "reality",
    "realitySettings": {
      "fingerprint": "chrome",
      "serverName": "脚本输出的REALITY_SNI",
      "publicKey": "脚本输出的REALITY_PUBLIC_KEY",
      "shortId": "脚本输出的REALITY_SHORT_ID",
      "spiderX": "/"
    }
  }
}
```

## 3. 把客户端流量路由到家宽

把规则放在线路机 `routing.rules` 的前面。`client-in` 改成线路机实际的客户端入站 `tag`。

```json
{
  "type": "field",
  "inboundTag": [
    "client-in"
  ],
  "outboundTag": "home-residential"
}
```

如果线路机由 3x-ui 管理，应在面板的出站和路由页面添加，不要直接改面板会覆盖的配置文件。

## 4. 检查线路

在洛杉矶线路机执行：

```bash
nc -vz hkt-1.ddns-go.de 20132
xray run -test -config /usr/local/etc/xray/config.json
systemctl restart xray
journalctl -u xray -n 50 --no-pager
```

最后从客户端访问 IP 查询网站，确认出口显示的是家宽当前公网 IP。

## 5. 洛杉矶线路机一键配置

线路机已经安装 Xray，并且使用普通 JSON 配置时，可以直接拉取脚本。脚本会先备份配置，写入家宽 VLESS 出站和客户端入站路由，检查配置后重启 Xray。

如果线路机只有一个客户端入站，通常不需要填写 `CLIENT_INBOUND_TAG`：

```bash
HOME_UUID='家宽UUID' \
HOME_REALITY_PUBLIC_KEY='家宽REALITY_PUBLIC_KEY' \
HOME_REALITY_SHORT_ID='家宽REALITY_SHORT_ID' \
bash -c "$(curl -fsSL https://raw.githubusercontent.com/zhqhOvO/alpine-xray-home-relay/main/setup-la-xray-home-relay.sh)"
```

如果线路机有多个客户端入站，先查看入站 tag，然后补上变量：

```bash
CLIENT_INBOUND_TAG='你的客户端入站tag' \
HOME_UUID='家宽UUID' \
HOME_REALITY_PUBLIC_KEY='家宽REALITY_PUBLIC_KEY' \
HOME_REALITY_SHORT_ID='家宽REALITY_SHORT_ID' \
bash -c "$(curl -fsSL https://raw.githubusercontent.com/zhqhOvO/alpine-xray-home-relay/main/setup-la-xray-home-relay.sh)"
```

配置路径不是常见路径时，可以指定：

```bash
XRAY_CONFIG='/你的/xray/config.json' XRAY_SERVICE='xray' \
HOME_UUID='家宽UUID' HOME_REALITY_PUBLIC_KEY='家宽REALITY_PUBLIC_KEY' HOME_REALITY_SHORT_ID='家宽REALITY_SHORT_ID' \
bash -c "$(curl -fsSL https://raw.githubusercontent.com/zhqhOvO/alpine-xray-home-relay/main/setup-la-xray-home-relay.sh)"
```

3x-ui 管理的配置可能会被面板重新生成。此时请在 3x-ui 的 Xray 配置编辑器中添加出站和路由，或者先导出为普通 JSON 再运行脚本。

## 6. 线路机使用 sing-box

如果洛杉矶线路机使用的是 sing-box，请使用单独的脚本。它会写入 sing-box 的 `vless` 出站、REALITY TLS 配置和 `route.rules`。

```bash
HOME_UUID='家宽UUID' \
HOME_REALITY_PUBLIC_KEY='家宽REALITY_PUBLIC_KEY' \
HOME_REALITY_SHORT_ID='家宽REALITY_SHORT_ID' \
bash -c "$(curl -fsSL https://raw.githubusercontent.com/zhqhOvO/alpine-xray-home-relay/main/setup-la-sing-box-home-relay.sh)"
```

脚本默认寻找：

```text
/etc/sing-box/config.json
/usr/local/etc/sing-box/config.json
```

如果线路机有多个客户端入站，需要增加 `CLIENT_INBOUND_TAG='你的客户端入站tag'`。脚本会先备份配置，执行 `sing-box check`，然后重启 `sing-box` 服务。

## 7. 保留 26574，新增独立家宽入口

如果不想改动现有 `VLESS-REALITY-26574.json`，可以复制它创建新的入口。下面脚本默认新建线路机 TCP/20133，只把这个新入口转发到家宽，26574 保持原样。

```bash
HOME_UUID='家宽UUID' \
HOME_REALITY_PUBLIC_KEY='家宽REALITY_PUBLIC_KEY' \
HOME_REALITY_SHORT_ID='家宽REALITY_SHORT_ID' \
bash -c "$(curl -fsSL https://raw.githubusercontent.com/zhqhOvO/alpine-xray-home-relay/main/setup-la-sing-box-home-port-relay.sh)"
```

新入口沿用 26574 的 VLESS REALITY 参数。客户端配置只需要把端口从 `26574` 改成 `20133`。如需其他端口，可增加 `HOME_ENTRY_PORT='端口'`。

## 前提

脚本需要 Alpine 主机的本地终端、串口或 Web 控制台，并且有 root 权限。只有一个商家代理端口、没有系统控制台时，不能安装 Xray，只能使用商家提供的 SOCKS5、HTTP 或 Shadowsocks 参数。


