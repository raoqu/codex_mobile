# Codex Mobile 独立中继

本包用于你自己的 Linux 服务器（amd64 或 arm64，Docker Compose v2）。
将 Caddyfile 中的域名解析到服务器，允许公网访问 TCP 80 和 443。
请先确认 80、443 和本机 8766 端口空闲。不要公开 8766 或 Mac 的 8765。
通过可信连接上传压缩包，在单独的目录解压，进入 codex-relay 后运行

```bash
export RELAY_USER="$(id -u):$(id -g)"
sh verify.sh && chmod 600 routes.json && docker compose up -d --build
docker compose ps
docker compose logs --tail=30 caddy
```

每次启动前都要设置上面的 RELAY_USER，并通过验签。若 Docker 为 rootless 模式，请用容器内的映射身份。
如已有 HTTPS 反向代理，请将启动命令换为 `docker compose up -d --build relay`。
将该域名的 /v1/tunnel 反向代理到 127.0.0.1:8766，保留 WebSocket 升级和 Authorization 请求头。
不要记录认证头。使用受信任证书，禁止重定向。不要覆盖其他站点。

证书生效后，在 Mac 菜单栏点击「测试并保存」，再用自己的手机扫码。
Mac 通过出站 WSS 连接，无需公网入站或 VPN。每份配置绑定一台 Mac 和一个域名，
更换任一项请重新导出。routes.json 只包含两端的认证摘要，不要公开。
不要向服务器上传 pair.json、二维码、identity.json、Codex 登录信息或签名私钥。

升级前保留旧包。切换前运行 `docker compose down`，用同一目录名解压新包后重新启动。
如需回滚，停止新容器后恢复旧包并启动。停止使用时先在 Mac 选择「仅直连」并保存，
再在服务器运行 `docker compose down`。保留证书卷。
