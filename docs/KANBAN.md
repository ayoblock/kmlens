# Kmlens 权威看板

> **唯一逐轮变更记录**。其余文档只留版本戳并指向本文件。产物不入 git，sha256 留痕于此。

| 轮次 | 版本对 | 干了什么 | 门禁数据 | 验证边界 | 产物 sha256 |
|---|---|---|---|---|---|
| R0 | — / — | 2026-11-29 立项：可行性评估定稿（WebView 路线，裁掉 Cesium）；命名查重定稿 Kmlens；建立工作空间布局（docs/dist/scripts/legacy，原型 HTML 迁入 legacy/）；产出立项书/工程/实现/决策文档；编写发版安装脚本 install_latest.sh；初始化本地 git 仓 | 不适用（无代码产物） | 文档与布局未经工程验证，R1 骨架落地时复核；git 身份为仓库本地配置 | — |
| R1 | — / 0.1.0(1) | 2026-11-30 工程骨架落地：`:app`+`:domain` 双模块（AGP 9.0.0 / Gradle 9.9.1 / JDK 21，见 D11）；WebView 壳（WebViewAssetLoader，`https://appassets.androidplatform.net`）；内核资产本地化（leaflet 1.9.4、noUiSlider 15.7.0，`scripts/build_webview.ps1` 从 legacy 模板回灌生成 index.html）；内置示例 data/sample.kml；JS 桥先落 `openExternalError`；domain 五纯函数 + 18 个单测；coverageGate/verifyReleaseBudget/stageRelease 门禁任务；gradle wrapper；仪器冒烟 SmokeTest（轮询内核就绪并断言 5 要素挂载）；内核模板补丁两处：①默认数据解析推迟到 L 就绪（本地资产加载快于 CDN 时 L 未定义竞态）②初始年份 `Math.floor(hi)`（原 max-1 落在外扩轴端导致初始 0 要素可见） | testDebugUnitTest 18/18 通过；coverageGate 87.9%（552/628 ≥70%）；lintRelease 0 error；verifyReleaseBudget 2.57MB/8MB；connectedDebugAndroidTest 1/1 通过（ANDROID_SERIAL=192.168.159.245:5555）；stageRelease 产物命名合规 | 真机实机冒烟通过（截图 docs/r1-smoke.png）：底图/图层树/时间轴/要素渲染正常，内置示例 2/5 常显（其余要素在其 TimeSpan 之外，拖动时间轴可见）；真机为 USB 网络调试（192.168.159.245:5555）；Maven Central TLS 握手失败，依赖走阿里云镜像 | C255A388366EC0D6F2260BF825EB53B8123C70DB2A7D148EBE1B24F3C28DEBCC |
