#!/bin/sh
# ============ Kmlens 桌面版一键安装（Linux deb） ============
# 用法：
#   curl -fsSL https://raw.githubusercontent.com/ayoblock/kmlens/main/install.sh | bash
#   （本文件为实现，入口为仓库根 install.sh，亦可直接用本路径）
# 可选环境变量：
#   KMLENS_VERSION=0.31.4        指定版本（默认取最新 desktop-v* release）
#   GH_PROXY=https://mirror.ghproxy.com   GitHub 加速镜像（前缀式，需同时支持 github.com 与 api.github.com）
# 产物：/usr/bin/kmlens + /usr/share/kmlens/（内核资产）；应用菜单「Kmlens」或命令行 kmlens 启动

set -eu

REPO=ayoblock/kmlens
GH="https://github.com"
API="https://api.github.com"

# 镜像前缀（形如 https://mirror.ghproxy.com，拼在完整 URL 前）
if [ -n "${GH_PROXY:-}" ]; then
    GH="${GH_PROXY}/https://github.com"
    API="${GH_PROXY}/https://api.github.com"
fi

# 下载器：curl 优先，wget 兜底
fetch() {
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL "$1" -o "$2"
    elif command -v wget >/dev/null 2>&1; then
        wget -qO "$2" "$1"
    else
        echo "错误：需要 curl 或 wget 之一" >&2
        exit 1
    fi
}

# root 直接装，否则走 sudo（密码经 /dev/tty 输入，curl | sh 亦可交互）
SUDO=""
if [ "$(id -u)" -ne 0 ]; then
    if command -v sudo >/dev/null 2>&1; then
        SUDO="sudo"
    else
        echo "错误：非 root 且无 sudo，无法安装" >&2
        exit 1
    fi
fi

# 非 deb 系统提示手动下载
if ! command -v dpkg >/dev/null 2>&1; then
    echo "错误：未检测到 dpkg（仅支持 Debian/Ubuntu 系）。手动下载：" >&2
    echo "  $GH/$REPO/releases" >&2
    exit 1
fi

TMP=$(mktemp -d /tmp/kmlens-install.XXXXXX)
trap 'rm -rf "$TMP"' EXIT

# 版本：环境变量优先，否则查 releases 里最新的 desktop-v* 标签
ver="${KMLENS_VERSION:-}"
if [ -z "$ver" ]; then
    echo "==> 查询最新桌面版…"
    ver=$(fetch "$API/repos/$REPO/releases?per_page=100" "$TMP/rel.json" && \
        grep -o '"tag_name": *"desktop-v[0-9][0-9.]*"' "$TMP/rel.json" | head -1 | \
        sed 's/.*desktop-v//;s/"//') || true
    if [ -z "$ver" ]; then
        echo "错误：未找到桌面版 release（标签形如 desktop-v0.22.2）" >&2
        exit 1
    fi
fi

arch=$(dpkg --print-architecture)
deb="kmlens_${ver}_${arch}.deb"
url="$GH/$REPO/releases/download/desktop-v$ver/$deb"

echo "==> 下载 $deb …"
fetch "$url" "$TMP/$deb" || {
    echo "错误：下载失败（$url）" >&2
    echo "  可手动下载后：sudo apt install ./$deb" >&2
    exit 1
}

echo "==> 安装 $deb …"
if command -v apt-get >/dev/null 2>&1; then
    $SUDO apt-get install -y "$TMP/$deb" 2>/dev/null || {
        $SUDO dpkg -i "$TMP/$deb" || { $SUDO apt-get -f install -y; $SUDO dpkg -i "$TMP/$deb"; }
    }
else
    $SUDO dpkg -i "$TMP/$deb"
fi

echo "==> 完成（Kmlens Desktop $ver）"
echo "    应用菜单启动「Kmlens」，或命令行：kmlens"
