#!/bin/sh
# ============ Kmlens 桌面版一键安装（入口） ============
# 用法：
#   curl -fsSL https://raw.githubusercontent.com/ayoblock/kmlens/main/install.sh | bash
# 实现：转发到仓库内 scripts/install.sh（自动查最新 desktop-v* release、下载 deb 并安装）。
# 可选环境变量（透传给实现脚本）：
#   KMLENS_VERSION=0.31.4              指定版本
#   GH_PROXY=https://mirror.ghproxy.com  GitHub 加速镜像（需支持 raw.githubusercontent.com / github.com / api.github.com）
set -eu

URL="https://raw.githubusercontent.com/ayoblock/kmlens/main/scripts/install.sh"
if [ -n "${GH_PROXY:-}" ]; then
    URL="${GH_PROXY}/https://raw.githubusercontent.com/ayoblock/kmlens/main/scripts/install.sh"
fi

if command -v curl >/dev/null 2>&1; then
    curl -fsSL "$URL" | sh
elif command -v wget >/dev/null 2>&1; then
    wget -qO- "$URL" | sh
else
    echo "错误：需要 curl 或 wget 之一" >&2
    exit 1
fi
