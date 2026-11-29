<div align="center">
  <img src="Docs/images/betterfi-icon.png" alt="BetterFI 应用图标" width="112" height="112">
  <h1>BetterFI</h1>
  <p>面向 Apple Silicon 的原神辅助工具，从 BetterGI 移植到 macOS。</p>
  <a href="https://github.com/LakelightLily-Studio/BetterFI/releases">下载预览版</a> ·
  <a href="MacOS/README.md">构建与功能说明</a> ·
  <a href="https://github.com/LakelightLily-Studio/BetterFI/issues">反馈问题</a>
</div>

## 主界面

![BetterFI 的 macOS 主界面和截图器设置](Docs/images/betterfi-main.png)

## PlayCover 版原神实机验证

### 已全量验证

- **自动拾取**，支持 F／E／G 拾取键、黑白名单、自定义过滤和对话／设置图标排除。
- **千音雅集 · 单曲演奏**，已在 PlayCover 实机验证从开始演奏到整首结算。
- **地图遮罩**，已全量验证但稍有误差，在财力因素下临时无法继续优化。

### 未完成

| 功能 | 当前进度 |
| --- | --- |
| 快速传送 | 已接入大地图直接传送、重叠点位候选列表及按住快捷键触发，已通过识别自检，待 PlayCover 实机验证。 |
| 冷却提示 | 已接入单人四角色元素战技倒计时、备用冷却规则和浮层样式，已通过识别自检，待 PlayCover 实机验证。 |
| 自动吃药 | 已接入红血和复活图标检测，并按原版间隔使用小道具，已通过离线检查，待 PlayCover 实机验证。 |
| 千音雅集 · 专辑演奏 | 已接入主题专辑自动演奏，PlayCover 实机可用性未知。 |
| 地图追踪 | 已接入定位、路线录制与执行。传送、选队、战斗和沿路线采集仍需完整实机验证。 |
| 调度器与 JS 脚本 | 已支持路线和部分原版脚本接口。需要补齐通用接口并验证任务组合。 |
| 钓鱼 | 已接入路线中的钓鱼识别与操作。完整流程待实机验证。 |
| 其他 Windows 功能 | 自动剧情、自动秘境、七圣召唤、一条龙及部分辅助操控仍待移植。 |

## 快速开始

需要 **Apple Silicon Mac、macOS 14 或更新版本**，以及通过 PlayCover 安装的原神。发行包内含识别运行时。

1. 在 [Releases](https://github.com/LakelightLily-Studio/BetterFI/releases) 下载 `BetterFI-*-macOS-arm64.zip`，解压，将 `BetterFI.app` 放进「应用程序」。
2. 打开 BetterFI，在「系统设置 → 隐私与安全性」授予屏幕录制和辅助功能权限。当前预览包未经过 Apple 公证。如果系统阻止打开，请在同一页面查看「仍要打开」选项。
3. 打开 PlayCover 里的原神，启用键鼠界面，使用 16:9 或 16:10 窗口模式。在 BetterFI 的「启动」页启动截图器，必要时手动选择原神窗口。
4. 到「实时触发 → 自动拾取」打开开关，切回游戏前台。切出游戏会暂停拾取。

## 仓库结构

| 路径 | 内容 |
| --- | --- |
| [`MacOS/App`](MacOS/App) | SwiftUI 界面、窗口捕获、输入和任务逻辑 |
| [`MacOS/Recognition`](MacOS/Recognition) | .NET 识别子进程 |
| [`MacOS/Tools`](MacOS/Tools) 与 [`MacOS/Tests`](MacOS/Tests) | 本地工具、性能基准与离线回归 |
| [`MacOS/Branding`](MacOS/Branding) 与 [`MacOS/Fluent`](MacOS/Fluent) | 应用图标、应用内徽章与界面资源 |
| [`BetterGenshinImpact`](BetterGenshinImpact) | 上游 Windows 源码。macOS 构建复用其中的 XAML、识别代码和资源。 |
| [`Docs`](Docs) | 文档及图片 |

本地构建需要支持 Swift 6 的 Xcode 和 .NET 10 SDK。构建命令、签名说明与开发验证见 [macOS 文档](MacOS/README.md)。

## 来源与许可

BetterFI 由 LakeLight Lily Studio 维护，源自 [BetterGI](https://github.com/babalae/better-genshin-impact)。仓库按 [GPL-3.0](LICENSE) 分发。
