# Kmlens — 本地 KML/KMZ 快速查看器

> 版本戳：R0（2026-11-29）· 逐轮变更记录见 [docs/KANBAN.md](docs/KANBAN.md)

轻量 Android 应用，用于在手机上**点开即看**本地 KML/KMZ 文件：从文件管理器经"打开方式"直达，无 CDN 等待，图层树 + 全要素渲染 + 轨迹回放动画。

## 文档索引

| 文档 | 内容 |
|---|---|
| [docs/00-立项书.md](docs/00-立项书.md) | 目标、范围、里程碑、验收标准 |
| [docs/01-工程文档.md](docs/01-工程文档.md) | 文件布局规范、门禁计划、发版流程、产物表 |
| [docs/02-实现文档.md](docs/02-实现文档.md) | 模块结构、SAF 链路细节、JS 桥规范 |
| [docs/03-决策文档.md](docs/03-决策文档.md) | 技术选型与关键决策及理由 |
| [docs/KANBAN.md](docs/KANBAN.md) | **权威看板**：逐轮变更记录（唯一流水账） |

## 布局速览

```
localkml/
├── README.md        # 本文件
├── docs/            # 文档与测试记录（仅文档，不入发行包）
├── legacy/          # 原型 HTML（Kmlens 的功能来源，只读参考）
├── scripts/         # 开发/发版辅助脚本
├── dist/            # 发行物唯一出口（git 忽略，逐轮哈希记录在看板）
└── app/  ...        # Android 工程骨架（R1 起建立）
```

## 构建（R1 起可用）

Windows（PowerShell）：
```
. scripts/env.ps1
pwsh scripts/build_webview.ps1        # 从 legacy 模板重建 assets/kmlens/index.html
gradle stageRelease                   # 门禁 + 出包到 dist/
adb install -r dist/kmlens-universal-release-<version>.apk
```
Linux/macOS：`ANDROID_HOME=<SDK> GRADLE_USER_HOME=<缓存> bash gradlew stageRelease`
```
bash scripts/install_latest.sh   # 安装 dist/ 最新包到已连接真机
```
