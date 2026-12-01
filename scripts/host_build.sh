#!/usr/bin/env bash
# ============ SSH 通道构建（备用）============
# 前置：sshd 已启用 + 本机免密可用（密钥登录）。
# 用法：bash scripts/host_build.sh [gradle任务...]  缺省为完整门禁链
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$(pwd)"

TASKS=("$@")
[ ${#TASKS[@]} -eq 0 ] && TASKS=(testDebugUnitTest coverageGate lintRelease verifyReleaseBudget stageRelease)

TASK_ARG="$(printf '%q ' "${TASKS[@]}")"
ROOT_Q="$(printf '%q' "$ROOT")"

exec ssh -F /dev/null \
  -o BatchMode=yes \
  -o StrictHostKeyChecking=no \
  -o UserKnownHostsFile=/dev/null \
  localhost "cd $ROOT_Q && source scripts/env.sh && bash gradlew $TASK_ARG --console=plain --no-problems-report"
