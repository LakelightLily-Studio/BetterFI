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

> [!IMPORTANT]
> 当前版本的公开实机测试仅在 PlayCover 的 **16:10** 游戏窗口比例下进行，16:9 和其他比例尚未完成同等验证。部分功能仍会受分辨率、界面缩放、背景、角色站位和 OCR 影响，出现漏识、点位误差、响应延迟或短暂消失；下方“已验证”只代表对应已记录场景通过实机确认。

## PlayCover 版原神功能状态

### 已实机验证

- **自动拾取**，支持 F／E／G 拾取键、黑白名单、自定义过滤和对话／设置图标排除。
- **千音雅集 · 单曲演奏**，已在 PlayCover 实机验证从开始演奏到整首结算。当前验证配置为 16:10、垂落模式、「疏影引蝶映梅红」、背景效果 1.0、关闭自动推荐谱面主题和默认 `A S D J K L` 键位。

### 部分实机验证

- **自动演奏**，Faritone 前台已在吉他上实测通过内置试音及外部原琴 JSON《湖畔回声》（16 秒）整曲播放。后台演奏已实测通过。已实测风物之诗琴和老旧的诗琴双向换装。顺序播放时，《东南苦行山》（33 秒 MIDI）结束后可自动换成老旧的诗琴并开始演奏《湖畔回声》。其他乐器的自动换装和暂停恢复仍待验证。引导式跟弹已在老旧的诗琴上实测，游戏内琴键会亮起原生提示光效，玩家按对后继续。
- **地图遮罩**，16:10 下的大地图互动点位和小地图投影在已测场景大体对齐；小地图仍可能漏识、短暂消失，或从大地图返回后延迟恢复，准确率与稳定性仍在改进。
- **自动剧情**，已接入剧情推进、选项、凯瑟琳服务、邀约和语音等待。部分剧情推进和服务选项已在实机确认，语音等待、邀约分支及长流程仍需复测。

### 待实机验证与未完成

| 功能 | 当前进度 |
| --- | --- |
| 快速传送 | 已接入大地图直接传送、重叠点位候选列表及按住快捷键触发。已通过离线自检，并在实机观察到点位选择与 F 键提交；传送面板、加载完成及不同点位仍待完整验证。 |
| 冷却提示 | 已接入单人四角色元素战技倒计时、备用冷却规则和浮层样式。实机中已观察过切人浮层，但快速连续切人、闪烁和最终稳定性仍待复测。 |
| 自动吃药 | 已接入红血和复活图标检测，并按原版间隔使用小道具，已通过离线检查，待 PlayCover 实机验证。 |
| 千音雅集 · 专辑演奏 | Faritone 实验方案已接入中文主题专辑、分难度评级筛选和连续演奏，单曲与专辑均不限制窗口比例。原版识图仍需 16:10；新版完整流程待实机验收。 |
| 地图追踪 | 已接入官方路线下载、目录管理、定位、录制、分段重试、条件配队与采集动作。国服 7.3 已实测传送、移动与沿途拾取。路线战斗待实测。 |
| 自动战斗 | 原版识图与 Faritone 无图方案均待实测。Faritone 已接入单次动作与策略循环，当前插件无法确认交战、目标和清场，详见 [macOS 说明](MacOS/README.md#自动战斗)。 |
| 调度器与 JS 脚本 | 已支持路线和部分原版脚本接口。需要补齐通用接口并验证任务组合。 |
| 钓鱼 | 已接入路线中的钓鱼识别与操作。完整流程待实机验证。 |
| 其他 Windows 功能 | 自动秘境、七圣召唤、一条龙及部分辅助操控仍待移植。 |

## 快速开始

需要 **Apple Silicon Mac、macOS 14 或更新版本**，以及通过 PlayCover 安装的原神。发行包内含识别运行时。

1. 在 [Releases](https://github.com/LakelightLily-Studio/BetterFI/releases) 下载 `BetterFI-*-macOS-arm64.zip`，解压，将 `BetterFI.app` 放进「应用程序」。
2. 打开 BetterFI，在「系统设置 → 隐私与安全性」授予屏幕录制和辅助功能权限。当前预览包未经过 Apple 公证。如果系统阻止打开，请在同一页面查看「仍要打开」选项。
3. 打开 PlayCover 里的原神，启用键鼠界面，使用 16:10 窗口模式。16:9 仍保留部分适配，但尚未完成实机验证。在 BetterFI 的「启动」页启动截图器，必要时手动选择原神窗口。
4. 到「实时触发 → 自动拾取」打开开关，切回游戏前台。切出游戏会暂停拾取。

### Faritone 原生方案

Faritone 是可选的 PlayCover 原生插件。它与 BetterFI 分开发布，BetterFI 通过本机 JSONL 中继通信，不把 Faritone 的实现编译进主程序。

1. 下载与当前 BetterFI 预览版配套的 Faritone 压缩包。确认原神已完全退出，在 Faritone 文件夹内双击「安装.command」。安装程序会把 `Faritone.dylib` 写入当前 PlayCover 原神的插件目录，并把 `FaritoneRelay` 安装到 `~/Library/Application Support/Faritone/FaritoneRelay`。不要使用 `sudo`。
2. 打开 BetterFI，在「设置 → 软件设置 → 通用功能设置 → 控制游戏方案」选择 `Faritone[实验性]`。BetterFI 会自动启动 `FaritoneRelay --watch`，无需手动双击「启动中继.command」。
3. 启动 PlayCover 原神，进入单人大世界并保持键鼠界面。BetterFI 会等待插件接入，Faritone 状态就绪后即可使用原生拾取、路线、剧情、千音雅集等已接入功能。
4. 更新 Faritone 或更换原神版本前，先退出原神，再重新运行一次「安装.command」。原神更新后请确认 Faritone 与 Desktop 插件版本匹配。

Faritone 当前适配国服 `7.3.0+1277` 搭配 Desktop B62，以及 `7.2.0+1257` 搭配 F59/F60。Faritone 模式不使用截图识别，缺少原生能力时不会回退到识图方案。使用第三方插件和自动化可能违反游戏规则并导致账号受限，请自行判断风险。更多路线设置和限制见[地图追踪与 Faritone 使用说明](MacOS/PathingGuide.md)。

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
