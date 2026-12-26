# 在自己的 Mac、iPhone 和服务器上安装 Codex Mobile

把这份文件交给运行在**自己 Mac 上**的 AI。每个人使用自己的 Codex 登录、项目、主机身份和中继。只用局域网时跳过第 4 节。已经装好客户端、只想换服务器时直接看第 5 节。

> **给 AI 的任务**
>
> 请按本文检查我的环境，安装缺失的依赖和签名包，配置我的中继并逐项验收。只操作我指定的 Mac、iPhone 和服务器。需要我登录、信任设备、扫码或操作系统弹窗时，告诉我具体点哪里。不要在聊天中收集密码、验证码、密钥、配对码或完整日志。最后列出通过、未验证和需我处理的事项。

## 1. 先确定能装哪些部分

| 目标 | 需要准备 |
| --- | --- |
| Mac 主机和菜单栏 | Apple Silicon，macOS 14+，本人已登录的 Codex 桌面版，至少打开过一个项目。使用预签名包，无需 Apple 开发者会员或发布私钥 |
| iPhone 真机 | iOS 17+，兼容手机系统的完整 Xcode，普通 Apple 账户即可走 Personal Team。也可以使用已获授权并能在本机安装的客户端 |
| 完全没有 Apple 账户 | 可安装 Mac 和中继。如果已安装 Xcode 和 iOS 模拟器运行时，可验证模拟器。无法自行签名安装到真机 |
| 外网访问 | 自己控制的独立域名、已核实主机密钥的 SSH 别名、Linux amd64/arm64 服务器。Mac 能主动连公网 443，无需 VPN |

苹果允许免费个人团队在自己的设备上测试。描述文件签发后 **7 天**到期，到期后要重新构建并安装。账户最多注册 10 个 App ID 和 3 台设备，每台设备最多装 3 个此类 App。主应用和分享扩展各需一个标识。[Apple 账户与个人测试限制](https://developer.apple.com/help/account/basics/about-your-developer-account)

从可信发布者取得下列文件，放进同一个私有目录。没有仓库权限也可以安装。

- Mac 必需 `CodexMobile-Mac.zip`、`CodexMobile-Mac.zip.sig` 和 `release.pub`。
- 自行安装 iOS 时另取**同一提交**的 `CodexMobile-iOS-source.zip` 和 `CodexMobile-iOS-source.zip.sig`。仅向获准查看源码的人提供。发布者自己的开发版 IPA 受设备描述文件限制。

让机主通过独立渠道核对下文公钥指纹。禁止索要发布私钥、修改原仓库签名设置、绕过验签或关闭系统安全检查。不要运行仓库根目录的发布流程，特别是 `./deploy.sh relay`，其默认目标属于维护者。

## 2. 安装 Mac 主机

以登录桌面并使用 Codex 的普通用户操作。若尚未安装，从[官方下载页](https://developers.openai.com/codex/app/)获取桌面版，由本人登录并打开一个可信项目。禁止复制其他人的 Codex 登录目录。

先执行 `uname -m`、`sw_vers -productVersion` 和 `xcode-select -p`。缺少命令行工具时执行 `xcode-select --install`，等机主完成安装。[Apple 命令行工具安装说明](https://developer.apple.com/documentation/xcode/installing-the-command-line-tools/) 需要 iOS 的可直接安装完整 [Xcode](https://developer.apple.com/xcode/resources/)，首次打开完成组件安装，按需在当前终端设置 `export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`。

以下 Mac 命令使用 Bash，在存放安装包的目录开始，沿用同一会话。AI 若分次运行命令，请记录并恢复目录变量。任一步失败即停下排查。若缺少 Python 3.9+，安装适用于 Apple Silicon 的 Python 3 后再继续。

```bash
set -euo pipefail
umask 077
WORK="$(pwd -P)"
test "$(uname -m)" = arm64
xcrun swift --version
python3 -c 'import sys; assert sys.version_info >= (3, 9)'
for tool in openssl shasum realpath ditto; do command -v "$tool"; done
printf '%s  release.pub\n' 2f88ec81588050dc85c4527cce3d0e6f376b1f8a5aefa0ebae2c1167b45e8c98 | shasum -a 256 -c -
openssl dgst -sha256 -verify release.pub -signature CodexMobile-Mac.zip.sig CodexMobile-Mac.zip
STAGE="$(mktemp -d "$WORK/install.XXXXXX")"
ditto -x -k CodexMobile-Mac.zip "$STAGE"
KIT="$STAGE/CodexMobile"
(cd "$KIT/dist" && openssl dgst -sha256 -verify release.pub -signature SHA256SUMS.sig SHA256SUMS && shasum -a 256 -c SHA256SUMS)
D="$HOME/Library/Application Support/codex-mobile"
REV="$(cat "$KIT/dist/COMMIT")"
printf '已验签 %s\n' "$REV"
```

安装包使用 Apple Development 签名，未经公证。若 macOS 拒绝运行，保留错误提示并请发布者提供受支持的分发版本。若已有安装，等任务和队列清空，记录 `readlink "$D/current"`、当前权限和自定义参数。不要删除旧目录。

安装脚本会查找 ChatGPT 或 Codex 内置的 codex 可执行文件。自定义路径时设置 `MOBILE_DESKTOP_BIN` 为桌面内置程序的绝对路径。首次安装推荐 `workspace-write`，允许修改工作区，限制网络和 Git 写入。脚本默认的 `danger-full-access` 可操作项目外文件，两种模式均不会逐条请求审批。只有机主明确需要时才选择完整访问。

```bash
unset MOBILE_RELAY MOBILE_HOME
(cd "$KIT" && MOBILE_SANDBOX=workspace-write ./deploy.sh host)
test "$(cat "$D/current/COMMIT")" = "$REV"
codesign --verify --strict -R "$KIT/scripts/host.req" "$D/host"
cmp "$KIT/dist/macos-arm64/host" "$D/host"
launchctl print "gui/$(id -u)/cc.raoqu.codex-mobile.host" | grep -F "program = $D/host"
launchctl print "gui/$(id -u)/cc.raoqu.codex-mobile.menu" | grep -F 'state = running'
"$D/host" probe 127.0.0.1:8765 "$REV"
```

应出现菜单栏终端图标和 `HTTPS + SSE OK`。示例使用默认监听地址。多网卡选错时，在安装命令前指定 `PAIR_ADDRESS` 为手机能访问的 Mac 局域网 IPv4。升级时沿用原有权限、监听和桌面参数，保持 `MOBILE_RELAY` 未设置，以保留已有中继模式。

## 3. 在自己的 iPhone 上安装和配对

已有兼容客户端时直接扫码。自行构建时先用 `xcodebuild -version` 和 `xcrun simctl list runtimes` 确认 Xcode 和 iOS 运行时。下面的命令只改动新解压的 iOS 副本，不修改 Mac 主机或发布工程。

首次运行生成唯一的应用标识。保存输出的工程路径和标识。以后升级源码时先 `export IOS_APP_ID=上次的标识`，再用新安装包重复第 2 节验签和下方命令。避免每周换标识。

```bash
cd "$WORK"
SRC=CodexMobile-iOS-source.zip
openssl dgst -sha256 -verify release.pub -signature "$SRC.sig" "$SRC"
test "$(unzip -z "$SRC" | tail -1)" = "$REV"
PERSONAL="$(mktemp -d "$WORK/personal.XXXXXX")"
ditto -x -k "$SRC" "$PERSONAL"
python3 - "$PERSONAL/ios" <<'PY'
import os, pathlib, re, sys, uuid
root = pathlib.Path(sys.argv[1])
app = os.getenv("IOS_APP_ID") or "local.cm" + uuid.uuid4().hex[:12] + ".mobile"
if not re.fullmatch(r"local\.cm[0-9a-f]{12}\.mobile", app):
    raise SystemExit("请沿用首次生成的 IOS_APP_ID")
for name in ("CodexMobile.xcodeproj/project.pbxproj", "project.yml",
             "App.entitlements", "Share.entitlements", "Info.plist", "Share/Info.plist",
             "Sources/Client.swift", "Sources/ShareDestination.swift"):
    path = root / name
    text = path.read_text().replace("cc.raoqu.codex-mobile", app)
    text = text.replace("4KWT6HL672", '""').replace("bundleIdPrefix: cc.raoqu", "bundleIdPrefix: " + app.rsplit(".", 1)[0])
    path.write_text(text)
print("IOS_APP_ID=" + app, root, sep="\n")
PY
open "$PERSONAL/ios/CodexMobile.xcodeproj"
```

1. 在 Xcode 选方案 `CodexMobile`。只验证模拟器时选已安装的 iPhone 模拟器，按 ⌘R，确认能打开配对页。模拟器启动不能证明真机已签名。[Apple 运行与调试指南](https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices)
2. 真机由机主在 Xcode → Settings → Accounts 登录自己的 Apple 账户。选中工程，在 `CodexMobile` 和 `Share` 两个目标的 Signing & Capabilities 中启用自动签名，选择同一个 Personal Team。运行 UI 测试时再为 `MobileUITests` 选相同团队。
3. 检查分享扩展的 Bundle ID 为主标识加 `.Share`。两个目标的 `ShareAccessGroup` 和钥匙串共享组均应为 `$(AppIdentifierPrefix)主标识.sharing`。保留主程序首个私有组。免费账户支持 Keychain Sharing。[Apple 能力清单](https://developer.apple.com/help/account/reference/supported-capabilities-ios)
4. 连接并解锁 iPhone，由机主确认信任和配对，按提示在「设置 → 隐私与安全性 → 开发者模式」启用并重启确认。选这台 iPhone，按 ⌘R。若签名失败，检查两个目标的团队、标识、设备和免费配额。7 天后打开**同一份工程**重新运行即可续装，无需重装 Mac 或中继。[Apple 开发者模式](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)

**扫码由机主亲自完成。** 如果需要外网访问，先完成第 4 节并保存中继，手机扫码一次就能同时添加直连和中继地址，无需再配置服务器。仅直连时先让手机与 Mac 连接同一局域网。在 Mac 菜单栏点「手机配对 → 显示配对码」，在 iPhone 点「扫描配对码」，允许相机和本地网络权限。确认显示自己的主机和项目列表。二维码等同访问凭据，不要让 AI 截图、读取或发送给他人。

## 4. 部署自己的公网中继

### 4.1 准备服务器并导出配置

1. 确认机主指定的 SSH 别名和域名。设置域名的 A 记录指向服务器，有 AAAA 记录时也要能通过 IPv6 访问。确认域名由该服务器直接提供 HTTPS。不要使用示例域名、其他人的服务器或默认 SSH 目标。
2. 在服务器检查 `uname -m`、`cat /etc/os-release`、`openssl version`、`docker version`、`docker compose version`、`docker compose ls -a` 和 `ss -lntp`。需要 Docker Engine、Buildx、Compose v2 命令、tar、sha256sum 和 OpenSSL。缺少 Docker 时按[对应发行版安装说明](https://docs.docker.com/engine/install/)配置软件源。例如新装 Ubuntu 配好官方 apt 源后，执行 `sudo apt install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin`。[Docker 的 Ubuntu 安装步骤](https://docs.docker.com/engine/install/ubuntu/)
3. 仅为中继向公网放行 TCP 80、443，保留原有管理通道。Mac 的 8765 和服务器的 8766 都不对公网开放。确认服务器 127.0.0.1:8766 可用。80、443 已有服务时按下方「已有 HTTPS 代理」处理。不得停用其他服务或覆盖已有 Compose 项目。
4. 在 Mac 菜单栏选「服务器中继 → 自建服务器」，输入独立域名，点「导出服务器部署包…」，将 `codex-relay.tar.gz` 存到 `$WORK`。这里只导出，稍后再保存。包内包含两个架构的中继、签名清单、部署文件及本机认证摘要，按私密文件处理。

### 4.2 传输并启动

在 Mac 当前 Bash 会话用 `export RELAY_SSH=你的SSH别名` 和 `export RELAY_DOMAIN=你的域名` 赋值。域名使用小写，不带协议或路径。以下命令适用于首次安装，远端目录必须不存在。SSH 主机指纹须已核实。只传刚导出的包，不传配对文件、Codex 数据或签名材料。

```bash
cd "$WORK"
: "${RELAY_SSH:?需要已核实的 SSH 别名}" "${RELAY_DOMAIN:?需要自己的域名}"
chmod 600 codex-relay.tar.gz
SUM="$(shasum -a 256 codex-relay.tar.gz | awk '{print $1}')"
ssh -o StrictHostKeyChecking=yes "$RELAY_SSH" 'umask 077 && mkdir "$HOME/codex-mobile-relay"'
scp -o StrictHostKeyChecking=yes codex-relay.tar.gz "$RELAY_SSH:codex-mobile-relay/"
ssh -o StrictHostKeyChecking=yes "$RELAY_SSH" bash -s -- "$SUM" <<'REMOTE'
set -euo pipefail
umask 077
cd "$HOME/codex-mobile-relay"
printf '%s  codex-relay.tar.gz\n' "$1" | sha256sum -c -
tar -xzf codex-relay.tar.gz
cd codex-relay
printf '%s  release.pub\n' 2f88ec81588050dc85c4527cce3d0e6f376b1f8a5aefa0ebae2c1167b45e8c98 | sha256sum -c -
sh verify.sh
chmod 600 routes.json
REMOTE
```

确认两端压缩包摘要一致、公钥指纹正确、签名和两个中继文件校验通过。以下命令在 **Linux** 执行。示例使用常规 Docker，当前 SSH 用户能运行 Docker 命令。rootless 环境需按映射后的用户核对凭据读取权限。**已有 HTTPS 代理时，只启动 relay**，把下面的启动行换成 `docker compose up -d --build relay`。

```bash
set -euo pipefail
cd "$HOME/codex-mobile-relay/codex-relay"
export RELAY_USER="$(id -u):$(id -g)"
docker compose config -q
docker compose up -d --build
docker compose ps
```

- **独立服务器**按上面完整执行。Caddy 会申请证书。若未就绪，检查 DNS、防火墙和 `docker compose logs --tail=30 caddy`，不要把完整日志发到聊天里。
- **已有 HTTPS 代理**时，在现有代理单独新增这个域名的站点，使用受信任证书，将 `/v1/tunnel` 原路径转发到 `127.0.0.1:8766`，保留 WebSocket 升级和 Authorization 头。不要重定向、缓存或记录认证头。先验证配置再平滑重载。这个地址要求代理能访问宿主机回环接口。

### 4.3 保存并验收

在 Mac 上先执行下方命令。应返回 **401**，表示未携带凭据的请求被拒绝。若证书报错或返回其他状态，先检查 DNS、证书、代理路径和容器状态。

```bash
curl --max-time 15 -sS -o /dev/null -w '%{http_code}\n' "https://$RELAY_DOMAIN/v1/tunnel"
```

回到「自建服务器」，确认域名，点「测试并保存」。Mac 主动建立 WSS 隧道并验证主机。成功后配对码自动更新，失败时保留之前保存的配置。等几秒后在 Mac 验证实际隧道。

```bash
D="$HOME/Library/Application Support/codex-mobile"
"$D/host" probe "wss://$RELAY_DOMAIN/v1/tunnel" "$(cat "$D/current/COMMIT")"
```

应返回 `HTTPS + SSE OK` 和当前提交。该命令会验证主机 TLS 身份、健康接口版本及认证后的事件流。按第 3 节扫码，已配对的手机先在局域网重新连接一次，再关闭 Wi-Fi 用蜂窝网络下拉刷新，确认主机页出现「当前通过中继连接」。Mac 要保持登录、联网且不休眠。无需发送模型请求。

## 5. 修改中继、升级与回退

随时从 Mac 菜单栏进入「服务器中继」。每台 Mac 同时保存一个中继。编辑或导出不会立即切换线路。

| 需要修改的内容 | 操作 |
| --- | --- |
| 换域名或 Mac 主机身份 | 选「自建服务器」，填新域名并重新导出。按第 4 节部署后点「测试并保存」。同一台服务器更新时按下方升级步骤操作。换身份需重新扫码 |
| 域名不变，迁移服务器 | 在新机部署同一台 Mac 为此域名导出的包。切换 DNS，等证书可用，复测并保存。验收通过前保留旧机和 DNS 记录值 |
| 已有支持本项目认证协议、能访问 Mac 私网的转发服务 | 选「已有中继」，填写 `wss://域名/v1/tunnel` 或 `https://私网IPv4:端口` 后测试并保存。自建出站隧道始终用「自建服务器」 |
| 停用中继 | 选「仅直连 → 保存」，手机在局域网重新连接，确认直连后在中继目录执行 `docker compose down`。自管代理只移除本项目站点 |

自建模式支持域名或标准 `wss://域名/v1/tunnel`，公网入口固定 443。不要直接修改 `pair.json`、`routes.json` 或只改 Caddyfile。认证摘要绑定域名和主机。显式设置 `MOBILE_RELAY` 会切换到已有转发模式。改地址后若手机仍显示旧值，回到局域网刷新或重新扫码。

- **同机升级中继**。在新的私有目录上传和验签，保留旧包及其配置。等任务结束，在旧目录执行 `docker compose down`，保留证书卷。用新目录替换同路径的 `codex-relay`，重新设置 `RELAY_USER`，按原代理模式启动。按第 4.3 节复测。
- **切换失败**。新域名未保存时继续用旧配置。已经切换时先恢复旧服务器目录、DNS 或代理配置，按原模式启动，在 Mac 选回旧地址并测试保存。确认直连和旧隧道健康后再清理。
- **Mac 回滚**。从已验签的 `$KIT` 运行 `./deploy.sh rollback 旧版本目录名`，目标取自先前记录的 `releases/` 后半段。重新核对固定主机路径、旧提交、签名与探测结果。没有旧版本时保留现场并报告失败。

## 6. 可选的源码开发环境

只安装和改配置可跳过。取得完整仓库权限后，先读 `AGENTS.md`、`docs/ARCH.md` 和 `docs/DEPLOY.md`。用 Xcode 命令行工具中的 Git 检出获准版本。按 [Go 官方安装指南](https://go.dev/doc/install) 安装适用于 macOS arm64 的 Go 1.24.4 或兼容新版本。iOS 已带工程，只有修改 `ios/project.yml` 需要 XcodeGen（项目使用 2.44.1）。若独立 Codex CLI 依赖 Node，按其安装方式准备 Node。

在仓库根目录使用本地测试夹具验证 Go 依赖、协议与网络，禁止拿生产项目或真实模型试跑。

```bash
set -euo pipefail
git status --short
go version
go mod download
go mod verify
go vet ./...
go test -count=1 -timeout 75s -race ./...
```

完整的 `./dev.sh check` 会签名测试用的 Mac 主机和菜单程序。`./dev.sh` 和 `./build.sh` 也依赖维护者签名条件。缺少证书时记录阻塞，交由具备原签名身份的维护者完成正式验证和发布。个人团队仅用于上面的 iOS 副本。

**给机主的验收结果**应列出 Mac 提交和主机权限、菜单状态、局域网探测、中继域名与容器状态、401 和认证探测、iPhone 安装方式与到期提醒、蜂窝网络实测情况。未执行的项目标注原因。不要附上二维码、令牌、身份文件、聊天记录或项目名称。
