# 用交互式问答安装 Codex Mobile

解压安装资料包，把本文件交给**自己 Mac 上的 AI**，发送下面这段话。

> 请用交互式问答帮我一次装好 Codex Mobile。先问我需要哪些端、服务器在哪里、用哪种 SSH 登录，以及安装到哪台 iPhone。拿到授权后，替我完成环境检查、安装、部署、配对和验收。密码和验证码我只在本机安全提示中输入。遇到需要我操作的系统弹窗，请告诉我具体点哪里，完成后继续。

## 0. AI 先问再执行

**先向机主说明可以自动完成哪些事。** 下面的话可作为第一轮问答的开场。

> 选好服务器的 SSH 登录方式并完成登录后，我可以在你的服务器部署中继，自动为这台 Mac 配好同一条线路。iPhone 已连接、信任这台 Mac，且 Xcode 个人签名可用时，我还可以把客户端装到你选的手机上，直接导入这台 Mac 的配对和中继，无需再扫码或填写服务器地址。首次登录 Apple 账户、信任设备和开启开发者模式需要你本人操作。

使用当前 AI 的交互式问答组件。没有组件时分轮提问。每轮只问尚未确定的项目，提供选项和自由输入。已知信息直接沿用。不要让机主自己拼接命令。

| 轮次 | 直接向机主提问 | 根据回答执行 |
| --- | --- | --- |
| 1 | 这次要安装哪些端？① 服务器、这台 Mac 和 iPhone 一次装好（推荐） ② 仅局域网的 Mac 和 iPhone ③ 只部署或切换中继 | 选②跳过服务器问题和第 3 节。选③复用已验签的 Mac 安装，不重装手机 |
| 2 | 服务器的 IP 或 SSH 别名是什么？登录用户名、端口（默认 22）、中继域名分别是什么？域名已解析到该服务器吗？ | 标明 SSH 管理地址和公网中继域名。只有 IP 时可先安装 Mac 并预检服务器，等域名和 DNS 就绪再启用公网中继 |
| 3 | SSH 怎么登录？① 已配置的 SSH 别名或 ssh-agent ② 本机密钥文件 ③ SSH 用户证书和配套密钥 ④ 密码登录 | ②③只问本机文件路径。④提示稍后在 Mac 终端的 SSH 密码提示中输入。首次连接还需从云控制台核对主机指纹 |
| 4 | 允许在这台服务器上安装缺失的依赖和启动本项目容器吗？80、443 已有反向代理吗？ | 只读检查可用权限和端口。不确定时先查。已有代理时只启动 relay，并在授权范围内单独接入站点 |
| 5 | 手机选哪台？① 个人签名安装并自动配对（推荐） ② 已有客户端，自己扫码 ③ 暂不安装或仅模拟器 | 先列出本机检测到的设备名称，多个同名时仅附标识末四位。①确认机主授权安装、重启此 App、导入本机配对，并确定自己的 Personal Team |

**执行顺序**为第 1、2 节准备环境并验签安装 Mac → 第 3 节通过 SSH 部署并测试保存中继 → 第 4 节安装 iOS 并导入最终线路。开始前简短复述目标、权限范围和配对方式。只操作获授权的设备，不默认使用 root，不自动更改 DNS、开放无关端口或覆盖已有服务。登录或签名卡住时继续其他独立步骤，记录断点，恢复后从未通过的步骤继续。

不要把密码、验证码、私钥正文、密钥口令、配对文件或二维码填入聊天、问答框、命令行、环境变量、项目文件或日志。不要让 AI 代输或截取密码。SSH 只负责服务器访问。Mac 需要本机用户权限，手机安装需要自己的 Apple 账户和设备授权。

## 1. 先确定能装哪些部分

| 目标 | 需要准备 |
| --- | --- |
| Mac 主机和菜单栏 | Apple Silicon，macOS 14+，本人已登录的 Codex 桌面版，至少打开过一个项目。使用预签名包，无需 Apple 开发者会员或发布私钥 |
| iPhone 真机 | iOS 17+，兼容手机系统的完整 Xcode，普通 Apple 账户即可走 Personal Team。也可以使用已获授权并能在本机安装的客户端 |
| 完全没有 Apple 账户 | 可安装 Mac 和中继。如果已安装 Xcode 和 iOS 模拟器运行时，可验证模拟器。无法自行签名安装到真机 |
| 外网访问 | 自己控制的独立域名、可登录的 SSH 账号、Linux amd64/arm64 服务器。Mac 能主动连公网 443，无需 VPN |

苹果允许免费个人团队在自己的设备上测试。描述文件签发后 **7 天**到期，到期后要重新构建并安装。账户最多注册 10 个 App ID 和 3 台设备，每台设备最多装 3 个此类 App。主应用、分享扩展和控制中心扩展各需一个标识。[Apple 账户与个人测试限制](https://developer.apple.com/help/account/basics/about-your-developer-account)

从可信发布者取得 `CodexMobile-Setup.zip` 并解压，或按需取得下列文件，放进同一个私有目录。Mac 程序的证书可显示签名者身份。每台 Mac 只使用自己生成的配对信息和中继部署包。没有仓库权限也可以安装。

- Mac 必需 `CodexMobile-Mac.zip`、`CodexMobile-Mac.zip.sig` 和 `release.pub`。
- 自行安装 iOS 时另取**同一提交**的 `CodexMobile-iOS-source.zip` 和 `CodexMobile-iOS-source.zip.sig`。仅向获准查看源码的人提供。发布者自己的开发版 IPA 受设备描述文件限制。

让机主通过独立渠道核对下文公钥指纹。禁止索要发布私钥、修改原仓库签名设置、绕过验签或关闭系统安全检查。只从已验签的安装包运行下方命令。仓库的 `./deploy.sh relay` 用于另一种部署方式，安装独立中继时请按第 3 节操作。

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

安装包使用 Apple Development 签名，未经公证。若 macOS 拒绝运行，保留错误提示并请发布者提供受支持的分发版本。已有相同提交时，跳过安装命令，继续核对签名和服务。自动配置中继需 Mac 1.47.2 或更新版本。升级前等任务和队列清空，记录 `readlink "$D/current"`、当前权限和自定义参数。不要删除旧目录。

安装脚本会查找 ChatGPT 或 Codex 内置的 codex 可执行文件。自定义路径时设置 `MOBILE_DESKTOP_BIN` 为桌面内置程序的绝对路径。首次安装推荐 `workspace-write`，允许修改工作区，限制网络和 Git 写入。脚本默认的 `danger-full-access` 可操作项目外文件，两种模式均不会逐条请求审批。只有机主明确需要时才选择完整访问。

```bash
unset MOBILE_RELAY MOBILE_HOME
(cd "$KIT" && MOBILE_SANDBOX=workspace-write ./deploy.sh host)
test "$(cat "$D/current/COMMIT")" = "$REV"
codesign --verify --strict -R "$KIT/scripts/host.req" "$D/host"
cmp "$KIT/dist/macos-arm64/host" "$D/host"
codesign --verify --strict -R='identifier "cc.raoqu.codex-mobile.menu" and certificate leaf = H"F819C0842C0FAC385565783C2CE60FB902D8F241"' "$D/current/CodexMobileMenu.app"
launchctl print "gui/$(id -u)/cc.raoqu.codex-mobile.host" | grep -F "program = $D/host"
launchctl print "gui/$(id -u)/cc.raoqu.codex-mobile.menu" | grep -F 'state = running'
"$D/host" probe 127.0.0.1:8765 "$REV"
```

应出现菜单栏终端图标和 `HTTPS + SSE OK`。示例使用默认监听地址。多网卡选错时，在安装命令前指定 `PAIR_ADDRESS` 为手机能访问的 Mac 局域网 IPv4。升级时沿用原有权限、监听和桌面参数，保持 `MOBILE_RELAY` 未设置，以保留已有中继模式。

## 3. 登录服务器并自动配置 Mac 中继

### 3.1 建立临时 SSH 会话

AI 将回答作为数据传入 Bash，逐项验证，禁止 `eval`。`RELAY_SSH` 使用机主指定的 SSH 别名或 `用户名@IP`，`RELAY_PORT` 为数字端口，使用别名已有端口时留空。`RELAY_DOMAIN` 填小写独立域名，不含协议、端口和路径。SSH 可以连 IP，公网中继需要可签发 HTTPS 证书的域名。`SSH_AUTH` 按选择取 `agent`、`key`、`cert` 或 `password`。`SSH_KEY` 和 `SSH_CERT` 仅在相应模式下填写本机绝对路径。

首次连接时使用下方的 `ask`，已核实并记录过指纹时改用 `StrictHostKeyChecking=yes`。首次连接时由机主对照云控制台提供的 SSH 主机公钥指纹，匹配才接受。指纹变化或来源不明时停止连接并核实。密码、密钥口令或二次验证由机主在本机终端直接输入，禁止使用 `sshpass`、关闭主机校验或转发本机代理。[OpenSSH 主机身份验证](https://man.openbsd.org/ssh) [密钥、用户证书与连接复用](https://man.openbsd.org/ssh_config)

在同一 Mac 用户下建立短时复用连接。若 AI 的终端无法让机主私密输入，AI 先创建私有目录，生成填好非敏感参数的登录命令，让机主在自己的「终端」执行登录这一步。AI 只需保留套接字路径和目标，再执行连接检查及后续命令。禁止把套接字交给他人。无交互能力且无法核对新主机时，先请机主完成首次信任。

```bash
set -euo pipefail
umask 077
: "${RELAY_SSH:?需指定服务器}" "${SSH_AUTH:?需指定登录方式}"
[[ "$RELAY_SSH" != -* && "$RELAY_SSH" != *[[:space:]]* ]]
SSH_DIR="$(mktemp -d /tmp/codex-mobile.XXXXXX)"
SOCK="$SSH_DIR/control"
opts=(-o ForwardAgent=no -o ForwardX11=no -o ClearAllForwardings=yes)
if [[ -n "${RELAY_PORT:-}" ]]; then
  [[ "$RELAY_PORT" =~ ^[1-9][0-9]{0,4}$ && "$RELAY_PORT" -le 65535 ]]
  opts+=(-p "$RELAY_PORT")
fi
case "$SSH_AUTH" in
  agent) ;;
  key|cert)
    test -f "${SSH_KEY:?需要密钥路径}"
    opts+=(-o IdentitiesOnly=yes -i "$SSH_KEY")
    if [[ "$SSH_AUTH" == cert ]]; then
      test -f "${SSH_CERT:?需要用户证书路径}"
      opts+=(-o "CertificateFile=$SSH_CERT")
    fi ;;
  password) opts+=(-o PreferredAuthentications=keyboard-interactive,password) ;;
  *) echo "登录方式无效" >&2; exit 2 ;;
esac
ssh -M -S "$SOCK" -o ControlPersist=10m -o StrictHostKeyChecking=ask \
  "${opts[@]}" -fN -- "$RELAY_SSH"
```

以下命令由 AI 在本机继续。仅复用这次授权的连接，失效时重新登录，不尝试其他凭据。后续 SSH 命令都通过 `relay_ssh` 执行。推荐在同一个持续的 Bash 会话完成 3.1 至 3.4。若工具每次执行后会退出 shell，分次调用时省去中间的 EXIT 陷阱，恢复变量并重新定义两个函数。完成或终止部署时必须执行 `close_relay_ssh`。

```bash
ssh -S "$SOCK" -O check -- "$RELAY_SSH"
relay_ssh() {
  test -S "$SOCK" || return 1
  ssh -S "$SOCK" -o BatchMode=yes -o StrictHostKeyChecking=yes \
    -o ProxyCommand=false -- "$RELAY_SSH" "$@"
}
close_relay_ssh() {
  ssh -S "$SOCK" -O exit -- "$RELAY_SSH" || true
  rmdir "$SSH_DIR" 2>/dev/null || true
}
trap close_relay_ssh EXIT
relay_ssh 'id -un; uname -m; cat /etc/os-release; openssl version; docker version; docker compose version; docker compose ls -a; ss -lnt'
```

如果需要安装依赖且 `sudo` 要求密码，由机主在受信终端输入。已授权的 SSH 账号仍需具备相应权限，禁止擅自提权。若无服务器权限，第 3 节标为待完成，机主选择仅直连时再按局域网流程继续。

### 3.2 预检与导出

1. 确认机主指定的登录地址和域名。检查域名的 A 记录是否指向服务器，有 AAAA 记录时也要能通过 IPv6 访问。确认域名由该服务器直接提供 HTTPS。不要使用示例域名、其他人的服务器或默认 SSH 目标。
2. 确认前面的预检结果。需要 Docker Engine、Buildx、Compose v2 命令、tar、sha256sum 和 OpenSSL。缺少 Docker 时按[对应发行版安装说明](https://docs.docker.com/engine/install/)配置软件源。例如新装 Ubuntu 配好官方 apt 源后，执行 `sudo apt install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin`。[Docker 的 Ubuntu 安装步骤](https://docs.docker.com/engine/install/ubuntu/)
3. 仅为中继向公网放行 TCP 80、443，保留原有管理通道。Mac 的 8765 和服务器的 8766 都不对公网开放。确认服务器 127.0.0.1:8766 可用。80、443 已有服务时按下方「已有 HTTPS 代理」处理。不得停用其他服务或覆盖已有 Compose 项目。
4. Mac 已装本版时，AI 使用下方命令按域名导出，无需打开菜单栏。旧版可在「服务器中继 → 自建服务器」输入同一域名，点「导出服务器部署包…」。包内含中继、签名清单、部署文件和本机认证摘要，只传到机主自己的服务器。

```bash
: "${RELAY_DOMAIN:?需要中继域名}"
D="$HOME/Library/Application Support/codex-mobile"
MENU="$D/current/CodexMobileMenu.app/Contents/MacOS/CodexMobileMenu"
RELAY_STAGE="$(mktemp -d "$WORK/relay.XXXXXX")"
ARCHIVE="$RELAY_STAGE/codex-relay.tar.gz"
"$MENU" --export-relay "$RELAY_DOMAIN" "$ARCHIVE"
```

### 3.3 上传、验签和启动

首次安装使用独立的新目录。远端已有该目录时，先检查归属和部署状态。已运行且域名和主机身份匹配的实例直接进入 3.4 验证，升级见第 5 节。`PROXY_MODE` 由 AI 根据预检结果填 `dedicated`（80、443 空闲，使用随包 Caddy）或 `existing`（已有 HTTPS 代理）。常规 Docker 使用 SSH 账号的 UID 和 GID，rootless 环境先核对映射身份。

```bash
case "${PROXY_MODE:?请先检查代理和端口}" in dedicated|existing) ;; *) exit 2 ;; esac
SUM="$(shasum -a 256 "$ARCHIVE" | awk '{print $1}')"
relay_ssh 'umask 077 && mkdir "$HOME/codex-mobile-relay" &&
  cat > "$HOME/codex-mobile-relay/codex-relay.tar.gz"' < "$ARCHIVE"
relay_ssh bash -s -- "$SUM" "$PROXY_MODE" <<'REMOTE'
set -euo pipefail
umask 077
cd "$HOME/codex-mobile-relay"
printf '%s  codex-relay.tar.gz\n' "$1" | sha256sum -c -
tar -xzf codex-relay.tar.gz
cd codex-relay
printf '%s  release.pub\n' 2f88ec81588050dc85c4527cce3d0e6f376b1f8a5aefa0ebae2c1167b45e8c98 | sha256sum -c -
sh verify.sh
chmod 600 routes.json
export RELAY_USER="$(id -u):$(id -g)"
docker compose config -q
case "$2" in
  dedicated) docker compose up -d --build ;;
  existing) docker compose up -d --build relay ;;
  *) exit 2 ;;
esac
docker compose ps
REMOTE
```

- 独立服务器由 Caddy 申请证书。确认中继和 Caddy 容器均正常运行。若未就绪，检查 DNS、防火墙和 `docker compose logs --tail=30 caddy`，不要把完整日志发到聊天里。
- 已有 HTTPS 代理时只启动 relay。在现有代理单独新增这个域名的站点，使用受信任证书，将 `/v1/tunnel` 原路径转发到 `127.0.0.1:8766`，保留 WebSocket 升级和 Authorization 头。不要重定向、缓存或记录认证头。先验证配置再平滑重载。这个地址要求代理能访问宿主机回环接口。

### 3.4 测试后自动写入 Mac

由 AI 在 Mac 执行。先等证书生效，未认证请求应返回 401。只有通过实际隧道的主机身份、版本、认证和事件流检查后才保存。首次配置失败会保留 Mac 上原来的线路。

```bash
status="$(curl --max-time 15 -sS -o /dev/null -w '%{http_code}' "https://$RELAY_DOMAIN/v1/tunnel")"
test "$status" = 401
"$MENU" --enable-relay "$RELAY_DOMAIN"
sleep 3
"$D/host" probe "wss://$RELAY_DOMAIN/v1/tunnel" "$(cat "$D/current/COMMIT")"
close_relay_ssh
trap - EXIT
```

看到 `HTTPS + SSE OK` 和当前提交后，Mac 已自动保存中继并更新配对码。旧版用菜单栏「自建服务器 → 测试并保存」。直接进入第 4 节，无需再问一次服务器地址。若无法连接，先核对证书、代理路径、容器和 Mac 出站网络。中继未通过验收时不要把外网功能报为已完成。

## 4. 在自己的 iPhone 上安装和配对

### 4.1 准备个人工程

iPhone 上安装后的名称是「二狗子」，图标是斜吐舌头的卡通狗头。已有兼容客户端时直接按 4.3 扫码。自行构建时先用 `xcodebuild -version` 和 `xcrun simctl list runtimes` 确认 Xcode 和 iOS 运行时。下面的命令只改动新解压的 iOS 副本，不修改 Mac 主机或发布工程。

首次运行生成唯一的应用标识。保存输出的工程路径和标识。以后升级源码时先 `export IOS_APP_ID=上次的标识`，再用新安装包重复第 2 节验签和下方命令。避免每周换标识。

```bash
cd "$WORK"
SRC=CodexMobile-iOS-source.zip
openssl dgst -sha256 -verify release.pub -signature "$SRC.sig" "$SRC"
test "$(unzip -z "$SRC" | tail -1)" = "$REV"
PERSONAL="$(mktemp -d "$WORK/personal.XXXXXX")"
ditto -x -k "$SRC" "$PERSONAL"
python3 - "$PERSONAL/ios" <<'PY'
import os, pathlib, plistlib, re, sys, uuid
root = pathlib.Path(sys.argv[1])
app = os.getenv("IOS_APP_ID") or "local.cm" + uuid.uuid4().hex[:12] + ".mobile"
if not re.fullmatch(r"local\.cm[0-9a-f]{12}\.mobile", app):
    raise SystemExit("请沿用首次生成的 IOS_APP_ID")
for name in ("CodexMobile.xcodeproj/project.pbxproj", "project.yml",
             "Controls.entitlements", "Controls/Info.plist",
             "App.entitlements", "Share.entitlements", "Info.plist", "Share/Info.plist",
             "Sources/Pair.swift", "Sources/ShareDestination.swift"):
    path = root / name
    text = path.read_text().replace("cc.raoqu.codex-mobile", app)
    text = text.replace("4KWT6HL672", '""').replace("bundleIdPrefix: cc.raoqu", "bundleIdPrefix: " + app.rsplit(".", 1)[0])
    if name == "project.yml":
        text = text.replace("        aps-environment: development\n", "")
    if name == "App.entitlements":
        rights = plistlib.loads(text.encode())
        rights.pop("aps-environment", None)
        text = plistlib.dumps(rights).decode()
    path.write_text(text)
print("IOS_APP_ID=" + app, root, sep="\n")
PY
open "$PERSONAL/ios/CodexMobile.xcodeproj"
```

个人工程沿用本地完成通知。上述脚本移除维护者团队专用的 APNs 权限，个人安装不上传设备令牌。

1. 在 Xcode 选方案 `CodexMobile`。只验证模拟器时选已安装的 iPhone 模拟器，按 ⌘R，确认能打开配对页。模拟器启动不能证明真机已签名。[Apple 运行与调试指南](https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices)
2. 真机由机主在 Xcode → Settings → Accounts 登录自己的 Apple 账户。选中工程，在 `CodexMobile`、`Share` 和 `Controls` 三个目标的 Signing & Capabilities 中启用自动签名，选择同一个 Personal Team。运行 UI 测试时再为 `MobileUITests` 选相同团队。
3. 检查分享扩展的 Bundle ID 为主标识加 `.Share`。主应用与分享扩展的 `ShareAccessGroup` 和钥匙串共享组均应为 `$(AppIdentifierPrefix)主标识.sharing`。保留主程序首个私有组。控制中心扩展使用主标识加 `.Controls`，其 `ControlAccessGroup` 与钥匙串组为 `$(AppIdentifierPrefix)主标识.control-hosts`，只与主应用共享。主应用和分享扩展的 App Groups 和 ShareContainer 应均为 `group.主标识.sharing`，首次签发时由 Xcode 配置对应的个人共享容器。核对签名权限。[Apple 能力清单](https://developer.apple.com/help/account/reference/supported-capabilities-ios)
4. 连接并解锁 iPhone，由机主确认信任和配对，按提示在「设置 → 隐私与安全性 → 开发者模式」启用并重启确认。[Apple 开发者模式](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)

### 4.2 由 AI 构建、安装并自动配对

已授权个人安装且 Xcode 登录、信任和签名条件齐备时，AI 自动执行以下步骤。自动导入会重启这台 iPhone 上的个人客户端，保留其他已配对主机并选中本机。在这一步之前先确认没有待保存的手机草稿。机主只选扫码时跳到 4.3。

1. 用 `xcodebuild -project "$PERSONAL/ios/CodexMobile.xcodeproj" -scheme CodexMobile -showdestinations` 列出真机。只用机主选择的 iOS 真机 UDID 设置 `IOS_DEVICE_ID`。不要取模拟器、占位设备或猜测第一台设备。
2. 用 Xcode 里机主选择的 Personal Team 的 10 位标识设置 `IOS_TEAM_ID`。可从个人工程 `xcodebuild -showBuildSettings` 的 `DEVELOPMENT_TEAM` 确认。只在个人副本中允许 Xcode 自动注册所选设备并更新个人描述文件。团队不明确时请机主选择，不借用维护者账号。
3. 以下命令会使用本机 Xcode 签名。随 Mac 签名包附带的脚本检查个人应用标识、主应用及扩展签名和团队，安装成功才向同一设备的应用沙箱写入临时配对文件。配对内容不进入命令参数、聊天或服务器。

```bash
: "${IOS_DEVICE_ID:?需选择真机}" "${IOS_TEAM_ID:?需选择自己的 Personal Team}"
[[ "$IOS_TEAM_ID" =~ ^[A-Z0-9]{10}$ ]]
[[ "$IOS_DEVICE_ID" =~ ^[0-9A-Fa-f-]{24,40}$ ]]
export IOS_DEVICE_ID IOS_TEAM_ID
xcodebuild -quiet -project "$PERSONAL/ios/CodexMobile.xcodeproj" \
  -scheme CodexMobile -configuration Debug -sdk iphoneos \
  -destination "platform=iOS,id=$IOS_DEVICE_ID" -derivedDataPath "$PERSONAL/DerivedData" \
  -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
  DEVELOPMENT_TEAM="$IOS_TEAM_ID" CODE_SIGN_STYLE=Automatic build
APP="$PERSONAL/DerivedData/Build/Products/Debug-iphoneos/CodexMobile.app"
"$KIT/scripts/pair-device.sh" --install-personal "$APP" "$D/pair.json"
APP_ID="$(plutil -extract CFBundleIdentifier raw -o - "$APP/Info.plist")"
xcrun devicectl device info apps --device "$IOS_DEVICE_ID" --bundle-id "$APP_ID" | grep -F "$APP_ID"
```

应用启动后会校验配对内容、存入本机钥匙串，随后清理临时文件。安装成功或进程启动只证明该步骤完成。请机主确认已出现自己的主机和项目列表。若启动中断，解锁手机后重新执行导入步骤，确认应用完成读取清理。签名失败时检查两个目标的团队、标识、信任和免费配额。可由机主在 Xcode 选中手机按 ⌘R 完成首次授权，再恢复自动安装或走扫码路径。7 天到期后使用同一工程、团队和应用标识重新构建安装即可，已保存配对正常时无需重新导入或部署服务器。

### 4.3 扫码备选与验收

**自动导入成功后跳过扫码。** 使用已有客户端、设备未连接到 Mac 或无法自动导入时，由机主在 Mac 菜单栏选「手机配对 → 显示配对码」，在 iPhone 点「扫描配对码」，允许相机和本地网络权限。只需扫一次即可同时添加直连和已保存的中继。不要截图或把配对信息发给 AI。

先在同一局域网刷新，确认显示自己的主机和项目列表。已启用公网中继时，再由机主关闭手机 Wi-Fi，用蜂窝网络刷新并核对「当前通过中继连接」。已配对手机更换中继后先在局域网重连一次即可更新。Mac 要保持登录、联网且不休眠。验收无需发送模型请求。

## 5. 修改中继、升级与回退

随时从 Mac 菜单栏进入「服务器中继」。每台 Mac 同时保存一个中继。编辑或导出不会立即切换线路。

| 需要修改的内容 | 操作 |
| --- | --- |
| 换域名或 Mac 主机身份 | 选「自建服务器」，填新域名并重新导出。按第 3 节部署后点「测试并保存」。同一台服务器更新时按下方升级步骤操作。换身份需重新扫码 |
| 域名不变，迁移服务器 | 在新机部署同一台 Mac 为此域名导出的包。切换 DNS，等证书可用，复测并保存。验收通过前保留旧机和 DNS 记录值 |
| 已有支持本项目认证协议、能访问 Mac 私网的转发服务 | 选「已有中继」，填写 `wss://域名/v1/tunnel` 或 `https://私网IPv4:端口` 后测试并保存。自建出站隧道始终用「自建服务器」 |
| 停用中继 | 选「仅直连 → 保存」，手机在局域网重新连接，确认直连后在中继目录执行 `docker compose down`。自管代理只移除本项目站点 |

自建模式支持域名或标准 `wss://域名/v1/tunnel`，公网入口固定 443。不要直接修改 `pair.json`、`routes.json` 或只改 Caddyfile。认证摘要绑定域名和主机。显式设置 `MOBILE_RELAY` 会切换到已有转发模式。改地址后若手机仍显示旧值，回到局域网刷新或重新扫码。

- **同机升级中继**。在新的私有目录上传和验签，保留旧包及其配置。等任务结束，在旧目录执行 `docker compose down`，保留证书卷。用新目录替换同路径的 `codex-relay`，重新设置 `RELAY_USER`，按原代理模式启动。按第 3.4 节复测。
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

**给机主的验收结果**应列出 Mac 提交和主机权限、菜单状态、局域网探测、中继域名与容器状态、401 和认证探测、iPhone 安装和实际配对结果、续签提醒、SSH 会话是否已关闭、蜂窝网络实测情况。未执行的项目标注原因。不要附上二维码、令牌、身份文件、聊天记录或项目名称。
