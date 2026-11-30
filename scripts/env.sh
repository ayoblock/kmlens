# Kmlens 环境变量（R1 实测回填，工程文档 §6）
# bash 用户：source scripts/env.sh
# PowerShell 用户：. scripts/env.ps1
export ANDROID_HOME=/d/Android/Sdk
export JAVA_HOME=/d/Dev/jdk-21
export GRADLE_USER_HOME=/d/Dev/.gradle-kmlens
export ANDROID_SERIAL=192.168.159.245:5555
export PATH="$JAVA_HOME/bin:$ANDROID_HOME/platform-tools:$PATH"
