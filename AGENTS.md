# BetterFI 本地协作约定

本文用于本机 BetterFI 工作树的开发、排查和交接。用户当前指令优先。本文的本地版留在工作树中，业务提交显式指定文件，推送前确认待推送提交没有带入本地版 `AGENTS.md`。

## 与用户协作

- 始终用简体中文。保留用户对症状、操作路径和验收标准的原意。如代码或日志显示前提有误，指出具体证据。
- 动手前判断目标和范围是否清楚。读代码、比历史和说明现状属于只读工作。用户明确要求创建、修改或修复时，完成必要改动。遇到关键目标不明、范围变化或具有破坏性的决定时先澄清。日常实现细节和可逆选择自行处理。
- 默认用户仍在使用电脑。除非明确授权，避免启动游戏、切换焦点、模拟键鼠或接管正在使用的窗口。用户自行完成 PlayCover 游戏内验收。用独立提问框给出要打开的构建、入口、预期画面和需要回报的异常。重复复现时可先开后台定向日志，用任务时间、曲目、模式和轨道关联观察。
- 用户要求参照原版时，先读实现、相关 Git 提交和资源。WPF 页面查 XAML、控件模板、资源字典和绑定，截图用于核对实机结果。分析已获授权的应用时，优先检查源码或可读构建产物，投入明显超出原范围时先说明。
- 独立业务子任务完成并验证后单独提交。只有获得本次任务的明确授权才推送。推送、发 PR 和发布 Release 分别按用户要求的范围执行。提交 PR 前读目标项目的贡献规则。需要从服务器下载单个超过 1 GB 的文件时，先向用户索取。
- 分别记录源码核对、离线自检或回放、构建、签名及 PlayCover 实机验收的结果。用户确认后才将对应模式和完整流程列为「全量验证」。

## 工作树和证据

- 本机主工作树位于 `/Users/functy/Desktop/better-genshin-impact`，Codex 会话目录可能是临时目录。开始先用 `git status --short --branch`、`git log -1 --oneline` 和 `git worktree list` 核对目标，涉及推送时再核对远端和跟踪分支。
- `origin` 指向 BetterFI fork，`upstream` 指向 babalae 的 BetterGI 原版，地址以 `git remote -v` 为准。`main`、`fix1124`、Fluent 实验分支和调度器工作树曾使用不同提交与产物。比较行为时同时确认分支、提交和实际打开的 App 路径。默认使用当前合适的工作树。
- 以当前源码、构建脚本和实际入口确认行为。公开验收状态以 [项目 README](README.md) 与 [macOS 功能说明](MacOS/README.md) 为准。历史对话和 Git 用于恢复用户决定、实现原因及失败过的办法；可用 `git log -- <路径>`、`git show <提交>:<路径>` 和实际差异验证。实验结论只归属于其验证过的分支和构建。
- 移植旧提交前检查它涉及的页面、共享组件和输入行为。仅需恢复规则窗口页签时，从实际调用点和组件样式提取改动，避免带入同一提交中的标题栏或其他交互。保留来源不明的本地修改和其他工作树。
- `AGENTS.md` 已有一个受 Git 跟踪的上游版本。提交业务改动时暂存指定路径，避免 `git add -A` 将本地工作习惯一起暂存。推送前核对 `git diff --cached --name-only` 和 `git log @{upstream}..HEAD -- AGENTS.md`。

## 目录与模块职责

| 位置 | 维护内容 |
| --- | --- |
| [MacOS/App](MacOS/App) | SwiftUI/AppKit 应用，含渲染、截图、输入、任务状态机和持久化。 |
| [MacOS/Recognition](MacOS/Recognition) | `BetterFI.Mac.Recognition` 识别子进程，使用 OpenCvSharp、ONNX 及直接链接的部分 Windows 源码。 |
| [MacOS/Tools](MacOS/Tools) | JavaScriptCore 路线子进程入口 `MapScriptWorker.swift`，以及手动校准工具 `MusicPointCalibrator.swift`。 |
| [MacOS/Fluent](MacOS/Fluent) | 导航 XAML、亮暗主题字典、字体图标和许可证。 |
| [MacOS/Tests](MacOS/Tests) | 无需启动 BetterFI 或原神的 Swift 离线检查。 |
| [MacOS/Branding](MacOS/Branding) | `BetterFI.icns` 用于 Finder 和 Dock，`logo.png` 用于应用内徽章。 |
| [BetterGenshinImpact](BetterGenshinImpact) | BetterGI 的 Windows/WPF 原版，也是 macOS 打包所需的 XAML、资源和部分识别源码的来源。 |
| [Docs](Docs) | 上游文档、项目历史和公开展示图。按主题和适用版本核对。 |

- macOS 面向 Apple Silicon、macOS 14.0 或更新版本，使用 Swift 6 构建。SwiftUI 承载界面，AppKit 处理窗口、系统材质和事件，ScreenCaptureKit 捕获画面，Quartz 提交游戏输入。使用较新 API 时同时检查编译 SDK 和运行时版本。
- `BetterFI.swift` 管理应用和场景，`GameProbeModel.swift` 统筹权限、选窗、任务互斥和恢复，`PlayCoverGame.swift` 管理应用身份、窗口和基础输入，路线输入走 `MapGameSession.swift`。
- 界面状态沿用 `@MainActor` 与 Observation，保留现有 AppKit 和 Combine 桥接。较重的识别、模型载入和计算留在已有 actor、工作进程或采集队列。跨队列数据明确 `Sendable` 或沿用已有锁保护。
- 取消、原神退出、窗口重建和辅助进程超时应有明确清理路径。旧会话的回调不能覆盖新会话状态。设置和路线的读写保留原有文件名、旧数据默认值与原子写入方式。

## macOS 构建、签名与验证

从实际仓库根目录执行。当前脚本编译 Swift 应用，发布自包含 `osx-arm64` 的 .NET 识别子进程，并打包同一工作树的 Windows XAML、主题、模板和资源。识别用的 `BetterGI.Assets.*` 版本来自 [BetterGenshinImpact.csproj](BetterGenshinImpact/BetterGenshinImpact.csproj)。

```zsh
zsh MacOS/build.sh
zsh MacOS/benchmark.sh
codesign --verify --strict MacOS/bin/BetterFI.app
```

- 构建依赖 .NET 10 SDK、支持 Swift 6 的 Xcode 和 macOS 签名工具。可用 `BETTERGI_DOTNET` 指定现有 SDK。本机曾使用 `BETTERGI_DOTNET=/tmp/dotnet/dotnet zsh MacOS/build.sh`，先确认路径可执行。构建在暂存目录运行剧情、千音雅集、拾取、地图与鱼类模型自检，在签名校验通过后替换 `MacOS/bin/BetterFI.app`。
- `benchmark.sh` 引用已建 App 内的资源和脚本 helper。涉及资源、模型及 helper 时先构建目标版本。识别与时序检查在 `RecognitionBenchmark.swift`，路线与脚本接口检查在 `MapRouteChecks.swift`。仅文档改动时核对来源、链接及 `git diff --check`。
- 开发构建优先沿用 `BetterGI Local Development` 和 `io.bettergi.mac.prototype`，以尽量保留已有的屏幕录制及辅助功能授权。首次固定签名走 `MacOS/setup-signing.sh`，常规重建复用已有配置。图标的 `cp -X` 避免 Finder 扩展属性影响签名。用户实测时退出旧进程并打开本次构建，以免测到仍在内存中的旧版本。
- `BetterFIPaths.swift` 为新安装选择 `~/Library/Application Support/BetterFI`。仅在新目录不存在且旧 `BetterGI Mac` 目录存在时沿用旧目录。保留这个回退，保持名单、路线和调度器配置可读。应用更名与 Windows 程序集名、Bundle ID、签名和现有用户数据路径分别处理。
- App 版本在 [Info.plist](MacOS/App/Info.plist)，构建从 Windows 项目写入 `BetterFIWindowsVersion`。本地签名、分发签名、架构、包内 helper、压缩包、SHA-256、公证、发布各有独立证据。只在用户明确要求发布时制作和上传相应产物。

排查「刚改过但界面或行为没变」时，先比对当前分支、App 路径、可执行文件时间和运行中的进程，再核对包内资源。主程序、识别 helper 和脚本 helper 分别在 `Contents/MacOS/BetterFI`、`Contents/Resources/Recognition/BetterFI.Mac.Recognition` 和 `Contents/Resources/BetterFI.MapScript`。XAML 与主题位于同一包的 `Contents/Resources/WindowsUI`。主窗口正常出现只能证明一部分资源可用，错用旧工作树生成的包会影响后续判断。

## macOS 界面与 Windows 对齐

- 先定位 Windows XAML、绑定和资源字典，再找 macOS 适配点。`XamlElement.swift`、`XamlResources.swift`、`XamlControl*.swift` 和布局文件负责解析和渲染。`WindowsUISession.swift` 把命令和配置路径接到真实模型及状态。未接入的命令沿用禁用和提示机制。
- `MacOS/Fluent/MainNavigation.xaml` 保存核对过的导航顺序、图标和文案，历史来源为合并提交 `841443d6` 的 main 父提交。页面 XAML 则来自本次构建。变更导航或功能入口时同时检查静态定义、适配层与命令是否可用。
- 优先复用 `Fluent*` 文件和现有页面布局。`FluentWindowMaterial.swift` 为标题栏和侧栏用 AppKit `.sidebar/.behindWindow`，内容使用 `.contentBackground/.withinWindow`。减少透明度或提高对比度时使用系统实色。保留窗口阴影、焦点状态和外观响应。
- 调度器组和路线使用原生 `.contextMenu`，见 `ScriptGroupSidebarList.swift`、`XamlControl.swift`、`XamlControl+Lists.swift`。主线已移除自绘全局右键菜单。下拉和 flyout 仍使用窗口级 `FluentPopupHost` 避免滚动区域裁切。改动后分别验收右键、Control 点击、Esc、外部点击和窗口边缘拖拽。事件监视器仅读取当前类型支持的字段。
- 拾取规则页调用 `FluentTabBar` 的 `.original` 样式，调用点在 `XamlControl+Components.swift`。窗口缩放时保留底部操作区和可滚动内容。调度器拖宽、组命名、列表身份与菜单操作都是独立交互，按实际入口验收。
- 长列表保持稳定项目标识和惰性创建，避免画面状态刷新触发整页重新解析、重建菜单或反复布局。根据改动涉及的范围检查最小尺寸、长内容、亮暗主题、键盘操作、失焦和降低动态效果。把窗口专属状态保留在所属场景。

## 截图、输入与实时任务

- PlayCover 的键鼠插件启用 iOS 版原神内置的 PC 键鼠输入与 UI。游戏内按键和操作逻辑按 BetterGI 的 PC 实现核对，疾跑等动作沿用对应的 PC 绑定。小地图、HUD 与贴图识别以 PlayCover 的原生截图标定，兼顾移动端渲染和截图质量。
- 选窗和预览从 `CaptureWindowPicker.swift`、`CapturePreviewWindow.swift`、`PlayCoverGame.swift` 和 `GameProbeModel.swift` 追踪。核对目标 PID、CGWindowID 和窗口几何，保留手动选窗优先关系。游戏重启、全屏切换、缩放及缩略画面可能使旧来源失效，需要重新定位。
- 区分 AppKit 屏幕点、捕获像素、有效游戏区域、归一化坐标和地图坐标。关注 Retina、16:9／16:10、透明留边与窗口移动。地图复用 `MapCaptureContent.crop` 等转换，千音雅集使用 1920×1200 标准坐标。点按前确认坐标从识别层到输入层的换算。
- 使用单调时钟和画面显示时间检查帧龄，过期帧或上一会话的回调不能驱动输入。连续帧按场景保留有限缓冲，复用帧和持久 helper。操作后留出游戏与截图响应时间，优先等待可观测的状态转变。
- 游戏输入先检查目标、权限、前台、会话和取消。保持现有的合成事件标记，确保失焦、异常、取消、结算和退出都会释放已按住的键或鼠标。Quartz 事件成功提交的意义是发给系统，游戏响应以画面或实测观察为准。
- `GameProbeModel.runRealtime` 让自动拾取与自动剧情共享窗口流。剧情占用帧时避开拾取。独立任务使用统一任务槽，在结束后按原开关和当前窗口状态恢复。用户想启用的状态与当前是否运行分别维护。

## 自动拾取

- 主链路为 `GameProbeModel.swift` → `PickFrameStream.swift` → `PickPromptRecognizer.swift` → `ItemNameRecognizer.swift` / `PickNameFilter.swift` → `PickFrameRunner.swift` 等输入控制。`PickFrameRunner` 也提供离线可调用的单帧判断。资源复用原版 F／E／G 模板和同版本的三份内置规则。
- 窗口流请求最多 60 fps，实时优先处理最新帧。不可用时回退到有时限的单次截图，识别进程复用 `--region-stream` 灰度 ROI 管道。现有纯拾取实时帧龄上限 150 ms，管道操作时限 3 秒。剧情共用帧时由调度层给出相应预算。
- `ItemNameRecognizer.swift` 优先调用原版 Paddle 单行识别，对低置信度或相关失败回退至 Vision。保留 Vision 中文模型的预热、名称区裁切和缓存。旧文档提到 Vision 时，要对照当前实际调用链和 UI 绑定。
- 保持一帧最多一次交互，以及对话和设置图标排除、物品名称过滤、显式允许项与硬排除优先级。列表动画暂缓由 `PickFrameRunner` 根据上次输入时间判断，已有 250 ms 窗口。配置升级中保留旧规则和设置文件。
- 回归覆盖普通物品、对话／设置提示、过滤命中、重启保留及失焦暂停。性能检查分别测截图、转换、IPC、匹配和 OCR。F 图标复查仅表示提示仍出现与否，实机是否拾取以游戏为准。

## 千音雅集

- 单曲和主题专辑从 `GameProbeModel.startMusicGame` 与 `MusicAlbumTask.swift` 进入，共用 `AutoMusicGameTask.swift`。开场需识别演奏页并等待 16:10 全屏窗口稳定。专辑按画面选择曲目、难度、开始和返回；菜单可识别和专辑完整流程实机可用是不同的验证项。
- `MusicFrameOutput.swift`、`MusicPlayMarker.swift`、`MusicNoteDetector.swift` 组成快路径。窗口流取 1920×1200 BGRA，请求 120 fps，实际帧率由游戏和系统决定；当前丢弃帧龄达到 70 ms 的样本。逐帧核对暂停图标，低频结算识别复用同一画面流。
- 已验证配置为 16:10、垂落模式、「疏影引蝶映梅红」、背景效果 1.0、关闭自动推荐谱面主题，键位为 `A S D J K L`。中心和上下距离采样基于有效画面位置。需要校准时由用户运行 `MacOS/Tools/MusicPointCalibrator.swift` 在目标环境取点。
- 每轨维护基准、上下遮挡、是否已按下和长音状态。高速跨线补判要求中心变暗；上一键的亮光消退造成同步变暗时抑制误按。长音头部后可能亮几帧，目前有最多 110 ms 的主体等待窗口，主体到达后按连续亮帧确认尾部。修改判据时，用可复现的帧一起检查真实短音、和弦、接续长音与松键。
- 先看同一帧号及相邻帧的轨道蓝值、信号、基准、阈值、帧龄、跳帧、预期、实际投递和已按住的键。重点区分 `同步变暗`、`等长音主体`、`跨线`、焦点和演奏标记丢失。演奏标记连续丢失会清理已按住的键。实机曾有标记丢失后就绪超时的记录，原因未确认；如果复现，先核对是否手动暂停或离开谱面。
- 复现前开系统统一日志。离线回放输入记录的原始读数和时间，复用判定器，无需启动游戏或提交真实按键。

```zsh
/usr/bin/log stream --level debug --style compact \
  --predicate 'subsystem == "io.bettergi.mac.prototype" AND category == "MusicGame"' \
  | tee /tmp/betterfi-music.log
```

- 排查历史可看 `2bab6507`（逐帧日志）、`3398fcd1`（跨线误按）、`fb3a7be3`（演奏标记淡入）、`b8313d05`（键效消退）和 `679ebabf`（长音提前松键）。

## 自动剧情与音频

- `AutoStoryTrigger.swift` 负责剧情、选项和邀约状态转换，`AutoStorySettings.swift` 负责设置和原版绑定适配，Swift 与 C# 的 `AutoStoryVision` 配合做图像识别。用画面与实际文本确认推进、奖励、凯瑟琳选项和邀约分支，留意未完成服务项及竞争提示。
- 选项确认、快速推进和语音等待沿用当前任务状态。`AutoStoryAudio.swift` 和 Silero VAD 用于判断游戏语音活动。macOS 14.2 起使用 Core Audio process tap，14.0–14.1 使用 ScreenCaptureKit 应用音频。保留目标 PID 和权限检查以及取消时释放采集对象的路径。
- macOS 实验性自动配音已在 `0b85977a` 移除。当前音频路径用于语音等待和诊断，Windows 原版的 `QuestVoice` 与 macOS 已禁用的后台选项各有独立范围。

## 地图追踪、调度器与 JS

- `MapRoute.swift`、`MapRoutePoint.swift`、`MapRouteValue.swift` 处理原版 snake_case 路线，支持 JSON5 读取，编辑后保留未知字段并校验有限坐标。保持 `info`、`positions`、`config` 与点位扩展字段的往返。工作区和文件分别看 `MapWorkspace.swift`、`MapRouteLibrary.swift`，执行看 `MapRouteExecutor.swift`。
- `MapRecognitionWorker.swift` 使用 .NET helper 和原版 SIFT、分层模板。定位、传送、选队、战斗、钓鱼各有独立入口。先核对地图坐标和窗口坐标，再排查输入。录制时用户可在原神前台使用 Control–Option–R 追加点。
- 调度器可组织路线和部分路线 JS，已有启用、重复和从选中项开始。配置与记录包括 `MapRouteOptions.json`、`MapDispatchGroups.json`、`MapRouteRuns.json`。路线冷却使用正文指纹、用户指定账号标记和成功记录。按实际入口检查编辑、取消、重复、冷却、执行结果及任务恢复。
- `MapScriptWorker.swift`、`MapScriptProcess.swift`、`MapScriptGameAPI.swift` 实现脚本助手与宿主桥接。核对 `pathingScript.run`、`runFile`、`runFileFromUser` 等方法的路径解析和失败语义。脚本包相对路径和用户路线目录各有来源。Windows 通用 JS 接口、模块导入、完整战斗策略、条件队伍和全流程实机验证仍有缺口。

## 实机验收状态

以下为 2026-11-26 的主线与用户实测记录。后续状态变化时同步公开 README 和 macOS 功能说明。

| 功能 | 当前验收范围 |
| --- | --- |
| 自动拾取 | PlayCover 实机全量验证。具体拾取规则和识别路径以当前代码为准。 |
| 千音雅集单曲 | PlayCover 实机全量验证。用户确认修复后可演奏整首并结算。 |
| 千音雅集专辑 | 已接入主题专辑自动演奏，实机可用性未知。 |
| 地图追踪、调度器与 JS | 已有实现和离线验证，完整实机流程与 Windows 兼容范围仍待验证。 |
| 钓鱼和自动剧情 | 已有部分流程和相应离线检查，验收报告按实际入口记录覆盖范围。 |

在需要游戏内回归的任务里，验收请求尽量具体。只选择此次改动涉及的项目：

| 改动 | 交给用户操作的验收点 |
| --- | --- |
| 选窗、截图器、游戏进程恢复 | 从「启动」页选择原神，验证预览显示正确画面和像素尺寸；切换窗口状态或重开游戏后检查来源能否恢复。 |
| 拾取及其配置 | 看普通拾取、对话／设置排除、用户过滤和失焦暂停；涉及持久化时重开新版检查开关与名单。 |
| 千音雅集单曲 | 用同一曲目与难度对比开场、空拍、同轨接续、长音尾部和结算。记录异常发生在第几秒、哪条轨道，随后对照逐帧日志。 |
| 千音雅集专辑 | 从一个主题专辑开始，分开观察选曲、难度、奖励／评级筛选、结算返回和切换下一首，至少跨过一次曲目切换。 |
| Fluent 窗口或调度器交互 | 在受影响的窗口检查拖拽缩放、底部操作区、列表滚动、下拉层或右键。记录实测的窗口状态及主题。 |
| 地图与调度 | 验证位置读数、录制或导入、实际路线动作及执行记录。遇到失败时记录场景、动作和点位，保留原路线以便复现。 |

## 常用历史锚点

这些提交用于定位设计取舍。先在当前工作树核实对应实现，再决定是否复用。

| 提交 | 查找内容 |
| --- | --- |
| `c20c0eea`、`6abf4dc0` | Windows XAML 渲染入口和 AppKit 窗口材质。 |
| `3f8c7ccc`、`b5a0fdc4` | 滚动布局开销和事件字段读取导致的输入回归。 |
| `cfbdcaec`、`e06c0e5b` | 移除自绘全局右键菜单、调度器原生组菜单与拖宽。 |
| `756bc47a`、`9389a88d` | 拾取规则页签与窗口底部固定按钮。 |
| `da06198d`、`ceb02f53` | 手动选窗恢复、Paddle 单行识别与持续取帧。 |
| `75e0fed4`、`ee196edf`、`dd8e5647` | 原版路线格式、地图资源复用和离线检查范围。 |
| `4c5bdd69`、`7078d67f` | BetterFI 更名、旧数据兼容及图标签名。 |
| `0cc2a23c` | 单曲实机验收和专辑未知的公开标记。 |

## Windows 原版及共用 C# 约定

- Windows/WPF 完整解决方案使用 Windows 环境验证。macOS 移植部分按前面的构建、离线检查和手动验收约定执行。
- C# 文件必须使用 UTF-8 无 BOM 编码，避免乱码。
- 保留已有注释，可修改或补充，不要随意删除。
- 在无冲突情况下请不要对类使用全路径。

### 设计原则

- 设计时先明确各层职责、边界和依赖方向，保持分层清晰，避免跨层耦合。
- 核心代码保持简洁易懂，直接表达业务意图，避免不必要的抽象和复杂度。
- 首次实现聚焦主流程和已明确的需求，不为细微边界问题过度设计；暂不处理的场景可用注释记录。
- UI 层可为交互体验承载必要的复杂度，同时遵守 MVVM 和分层边界；整体 UI/UX 应直观易用，符合用户操作直觉。

### 代码规范

- 新增类、属性、字段和方法必须有注释；核心逻辑、执行步骤及逻辑分块也需说明。
- 重要 C# 文件原则上只放一个类；枚举或用途单一的小类可合并存放。
- 可为 null 的类型使用 `?` 标注。
- 私有字段使用 `_camelCase`，公共属性使用 `PascalCase`。
- 禁止新增 `BetterGenshinImpact/Assets` 目录。资源由 `BetterGI.Assets.*` 外部包提供，新增资源需人工修改对应 NuGet 包。

### 框架与 MVVM

当前主要依赖为 WPF-UI 4.3.0、gong-wpf-dragdrop 3.2.1、CommunityToolkit.Mvvm 8.2.2、Microsoft.Xaml.Behaviors.Wpf 1.1.122。升级或跨分支对照时以目标工作树的 `BetterGenshinImpact.csproj` 为准。

- ViewModel 必须直接或间接继承 `ObservableObject`；项目的 `ViewModel` 基类已满足此要求。
- 使用 `[ObservableProperty]` 生成属性，使用 `[RelayCommand]` 生成命令；异步命令返回 `Task`。
- View 通过构造函数注入 ViewModel，沿用所在页面的 `DataContext` 约定；XAML 绑定路径须与其一致，避免复杂逻辑。
- XAML 绑定只读属性、计算属性或纯展示文本时，必须显式指定 `Mode=OneWay`，不要依赖目标依赖属性的默认绑定模式。尤其 `Run.Text` 默认双向绑定，绑定只读属性会在加载 XAML 时抛出异常。示例：`<Run Text="{Binding TriggerDirectory, Mode=OneWay}" />`。
- 只有需要将用户输入回写到可写属性的绑定才使用 `Mode=TwoWay`；新增或修改含 `Run.Text` 的视图时，必须检查所有展示用绑定的方向。
- 子视图构造时尚未加入父控件资源树，`StaticResource` 必须能在本视图或明确合并的字典中解析；禁止依赖稍后才挂接的父视图资源。新增类别模板须验证实际实例化及布局，不能只以编译通过作为 XAML 可用的依据。
- 控件局部样式应通过 `BasedOn` 继承对应 WPF-UI 默认样式；承载类别视图的 `ContentControl` 须明确内容拉伸，避免覆盖主题状态或出现内容挤缩。
- 交互优先使用 Behaviors，避免在代码后置中编写不符合 MVVM 的交互逻辑。
- 在 `App.xaml.cs` 中注册依赖：页面使用 `services.AddView<ExamplePage, ExampleViewModel>()`，单例服务使用 `services.AddSingleton<IExampleService, ExampleService>()`。
- 新增窗口必须启用主题背景；简单对话框优先使用 `ThemedMessageBox`，不要使用 WPF 自带的 `MessageBox`。
- JSON 序列化优先使用 Newtonsoft.Json；模型若已由 System.Text.Json 序列化，则使用 System.Text.Json 反序列化。

### 识别与模拟操作

- 键鼠操作后再识图，必须适当延时：游戏响应通常有 30～60 ms 延迟，截图来源也有延迟。
- 键鼠操作之间也需合理间隔，避免在 30 fps 游戏中因操作过快而丢失输入。

### Windows 编译验证

禁止直接运行主程序进行测试或截图（包括启动 exe、`dotnet run` 或通过 IDE 启动）。主程序要求管理员权限，harness 无法通过启动 exe 完成模拟测试和截图感知，因此不要将启动主程序作为验证步骤。

在仓库根目录执行以下命令，仅输出错误；退出码 0 表示成功，非 0 表示失败。编译通过即可，无需运行程序；若程序占用导致失败，停止验证并说明即可，无需继续尝试。

```powershell
dotnet msbuild BetterGenshinImpact.sln -restore -p:Configuration=Debug -nologo -tl:off -clp:ErrorsOnly
```

## 代码审查

仅在执行代码审查时，读取并遵循 [.agents/code-review.md](.agents/code-review.md)。

## Codex 运行控制授权

- 用户已明确授权 Codex 自行启动和退出当前 PlayCover 原神与 BetterFI，用于安装、构建和验收本工作树的改动。
- 操作前仍需确认目标 App 路径和进程，避免误操作其他同名进程。验收完成后按任务要求保持或退出对应 App。
