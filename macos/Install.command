#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
unset MOBILE_RELAY
./deploy.sh host
echo '安装完成。点击 Mac 菜单栏的终端图标，选择「服务器中继」或「手机配对」。'
