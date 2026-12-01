#!/usr/bin/env bash
# Kmlens 发版安装脚本（决策 D5）：安装 dist/ 内最新 release APK 到已连接测试真机。
# 用法：bash scripts/install_latest.sh
#   ANDROID_SERIAL=<设备序列号> bash scripts/install_latest.sh  # 多设备时限定单设备
set -euo pipefail

DIST="$(cd "$(dirname "$0")/../dist" && pwd)"

APK="$(ls -t "$DIST"/kmlens-*-release-*.apk 2>/dev/null | head -n 1 || true)"
if [ -z "${APK}" ]; then
  echo "错误：dist/ 下无 kmlens-*-release-*.apk，先执行 stageRelease。" >&2
  exit 1
fi

if ! adb get-state >/dev/null 2>&1; then
  echo "错误：无已连接设备（或 adb 不可用）。本轮记「验证边界」，勿跳过安装。" >&2
  exit 1
fi

echo "安装最新包：${APK}"
adb install -r "${APK}"

PKG="io.github.kmlens"   # applicationId，随决策 D16 同步
echo "版本核验："
adb shell dumpsys package "${PKG}" | grep -m1 versionName || true
echo "完成。"
