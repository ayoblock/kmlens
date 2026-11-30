# Kmlens 环境变量（Windows PowerShell 版，与 env.sh 等值）
$env:ANDROID_HOME = 'D:\Android\Sdk'
$env:JAVA_HOME = 'D:\Dev\jdk-21'
$env:GRADLE_USER_HOME = 'D:\Dev\.gradle-kmlens'
$env:ANDROID_SERIAL = '192.168.159.245:5555'
$env:Path = "$env:JAVA_HOME\bin;$env:ANDROID_HOME\platform-tools;$env:Path"
