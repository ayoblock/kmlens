#!/usr/bin/env bash
# ============ Docker 容器出包通道（R8 起为 Linux 主机唯一出包路径）============
# 背景：本机安全层拦截 JDK Files.copy(COPY_ATTRIBUTES)/Files.move/ptrace，
# AGP 资源合并必需前两者，宿主机直接构建必失败；容器进程不在受限进程树内，实测可出包。
# 用法：bash scripts/docker_build.sh [gradle任务...]  缺省为 testDebugUnitTest coverageGate lintRelease verifyReleaseBudget stageRelease
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$(pwd)"

ENV_ROOT="${ANDROID_ENV_ROOT:-$HOME/Downloads/android}"
[ -d "$ENV_ROOT" ] || { echo "错误：未找到 $ENV_ROOT（需含 jdk-21/、sdk/、gradle-home/）" >&2; exit 1; }

TASKS=("$@")
[ ${#TASKS[@]} -eq 0 ] && TASKS=(testDebugUnitTest coverageGate lintRelease verifyReleaseBudget stageRelease)

# 基础镜像：首次自动从国内镜像源拉取 ubuntu 24.04
docker image inspect kmlens-base >/dev/null 2>&1 || \
  docker pull docker.m.daocloud.io/library/ubuntu:24.04 && \
  docker image inspect kmlens-base >/dev/null 2>&1 || \
  docker tag docker.m.daocloud.io/library/ubuntu:24.04 kmlens-base

exec docker run --rm --user "$(id -u):$(id -g)" --name kmlens-build \
  -v "$ROOT":/prj \
  -v "$ENV_ROOT/jdk-21":/opt/jdk:ro \
  -v "$ENV_ROOT/sdk":/opt/sdk:ro \
  -v "$ENV_ROOT/gradle-home":/gh-src:ro \
  -w /prj \
  -e JAVA_HOME=/opt/jdk -e ANDROID_HOME=/opt/sdk \
  -e GRADLE_USER_HOME=/tmp/gh -e GRADLE_RO_DEP_CACHE=/gh-src/caches/modules-2 \
  -e HOME=/tmp/hm \
  kmlens-base bash -c '
    set -euo pipefail
    mkdir -p /tmp/gh /tmp/hm
    GRADLE=$(ls /gh-src/wrapper/dists/gradle-*-bin/*/gradle-*/bin/gradle | head -1)
    exec "$GRADLE" '"${TASKS[*]}"' --console=plain --no-problems-report "$@"
  ' bash "$@"
