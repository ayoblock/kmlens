# Kmlens 环境变量（双平台实测回填）
# bash/zsh 用户：source scripts/env.sh
# PowerShell 用户：. scripts/env.ps1
#
# 探测优先级：本机 Linux Android 环境（~/Downloads/android）→ Windows D 盘路径
# Linux 侧使用隔离 GRADLE_USER_HOME：避开宿主全局 init.gradle 与工程
# FAIL_ON_PROJECT_REPOS 的仓库注入冲突（实测 Gradle 9.9.1，见 docs/KANBAN.md）

if [ -d "$HOME/Downloads/android/sdk" ]; then
    ANDROID_ENV_ROOT="$HOME/Downloads/android"
    export ANDROID_HOME="$ANDROID_ENV_ROOT/sdk"
    export ANDROID_SDK_ROOT="$ANDROID_HOME"
    export ANDROID_AVD_HOME="$ANDROID_ENV_ROOT/avd"
    # :domain 锁定 Java 21 工具链（D11）；宿主 Android Studio 自带 JBR 25 不满足
    export JAVA_HOME="$ANDROID_ENV_ROOT/jdk-21"

    # 隔离缓存：软链宿主 wrapper/caches/native，仅本工程Gradle状态独立
    KMLENS_GRADLE_HOME="$ANDROID_ENV_ROOT/gradle-home-kmlens"
    if [ ! -d "$KMLENS_GRADLE_HOME" ]; then
        mkdir -p "$KMLENS_GRADLE_HOME"
        for d in wrapper caches native; do
            [ -e "$ANDROID_ENV_ROOT/gradle-home/$d" ] && \
                ln -s "$ANDROID_ENV_ROOT/gradle-home/$d" "$KMLENS_GRADLE_HOME/$d"
        done
    fi
    export GRADLE_USER_HOME="$KMLENS_GRADLE_HOME"

    export PATH="$JAVA_HOME/bin:$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:$PATH"
else
    export ANDROID_HOME=/d/Android/Sdk
    export JAVA_HOME=/d/Dev/jdk-21
    export GRADLE_USER_HOME=/d/Dev/.gradle-kmlens
    export PATH="$JAVA_HOME/bin:$ANDROID_HOME/platform-tools:$PATH"
fi

export ANDROID_SERIAL=192.168.159.245:5555

# Gradle 9 在受限环境写 problems-report.html 会因 Files.move 被拦截而失败；
# 关闭报告生成不影响构建产物（实测 Gradle 9.9.1 / AGP 9.0.0）
export GRADLE_OPTS="$GRADLE_OPTS -Dorg.gradle.problems.report=false"
