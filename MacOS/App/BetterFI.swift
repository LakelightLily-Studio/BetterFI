import AppKit
import SwiftUI

@main
struct BetterFI: App {
    // 避开旧 game-probe 窗口的恢复记录，同时保留应用身份与用户设置。
    private static let mainWindowSceneID = "betterfi-main-window"

    @NSApplicationDelegateAdaptor(BetterFIApplicationDelegate.self) private var appDelegate
    @State private var model = GameProbeModel()
    @State private var capturePreview: (id: UUID, target: PlayCoverGame.WindowTarget)?
    @Environment(\.openWindow) private var openWindow

    init() {
        FluentTheme.registerFonts()
        FluentFocusMonitor.install()
    }

    var body: some Scene {
        let mainWindow = WindowsViews.document("View/MainWindow")
        Window(FluentTitleBar.applicationTitle, id: Self.mainWindowSceneID) {
            BetterFIWindowView(
                model: model,
                openCapturePicker: { purpose in
                    openWindow(id: CaptureWindowPicker.sceneID, value: purpose)
                },
                openPickRules: { mode in
                    let purpose: PickRuleWindow.Purpose = mode == .blacklist ? .blacklist : .whitelist
                    openWindow(id: purpose.sceneID)
                },
                openMapMaskSettings: { openWindow(id: MapMaskSettingsView.sceneID) },
                openSkillCooldownRules: { openWindow(id: SkillCooldownRuleWindow.sceneID) },
                onAttachWindow: { appDelegate.mainWindow = $0 }
            )
            .onAppear { appDelegate.shutdown = model.shutdown }
            .onDisappear(perform: model.stopCapture)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: CGFloat(Double(mainWindow?["Width"] ?? "") ?? 1050),
                     height: CGFloat(Double(mainWindow?["Height"] ?? "") ?? 700))
        .commands {
            CommandMenu("任务") {
                if model.maps.onRecorded != nil {
                    Button(model.maps.isRecording ? "结束路径录制" : "开始路径录制") {
                        if model.maps.isRecording { model.stopRouteRecording() }
                        else { model.beginRouteRecording() }
                    }.disabled(model.isSoloTaskRunning)
                    Divider()
                }
                Button("停止当前任务", action: model.cancel)
                    .keyboardShortcut(.cancelAction)
                    .disabled(!model.canStopTask)
            }
        }

        WindowGroup("选择捕获窗口", id: CaptureWindowPicker.sceneID, for: CaptureWindowPicker.Purpose.self) { $purpose in
            if let purpose, model.gameControlScheme == .betterGI {
                CaptureWindowPicker(purpose: purpose, model: model) { target in
                    capturePreview = (UUID(), target)
                    openWindow(id: CapturePreviewWindow.sceneID)
                }
            }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 620, height: 410)
        .commandsRemoved()

        Window("演奏设置", id: InstrumentSettingsWindow.sceneID) {
            InstrumentSettingsWindow(model: model)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 720, height: 760)
        .commandsRemoved()

        pickRuleScene(.blacklist)
        pickRuleScene(.whitelist)

        Window(MapMaskSettingsView.title, id: MapMaskSettingsView.sceneID) {
            MapMaskSettingsView(model: model.mapMask)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 620, height: 560)
        .commandsRemoved()

        Window(SkillCooldownRuleWindow.title, id: SkillCooldownRuleWindow.sceneID) {
            SkillCooldownRuleWindow(settings: model.skillCooldownSettings)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 560, height: 420)
        .commandsRemoved()

        Window("测试图像捕获", id: CapturePreviewWindow.sceneID) {
            if let capturePreview, model.gameControlScheme == .betterGI {
                CapturePreviewWindow(target: capturePreview.target).id(capturePreview.id)
            } else {
                ContentUnavailableView("尚未选择窗口", systemImage: "macwindow")
            }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 700, height: 450)
        .commandsRemoved()

        MenuBarExtra("BetterFI", systemImage: model.canStopTask ? "play.circle.fill" : "play.circle") {
            Button("显示 BetterFI") {
                if !appDelegate.showMainWindow() { openWindow(id: Self.mainWindowSceneID) }
                NSApp.activate()
            }
            Divider()
            Text(model.status)
            Button("检查权限", action: model.refreshPermissions)
            Button("测试地图键 M", action: model.testMapKey).disabled(model.isBusy)
            if model.gameControlScheme == .betterGI {
                Button("识别 \(model.autoPickKey) 提示", action: model.inspectPrompt).disabled(model.isBusy)
            }
            Button("尝试拾取一次", action: model.pickOnce).disabled(model.isBusy)
            Divider()
            Button("停止当前任务", action: model.cancel)
                .disabled(!model.canStopTask)
        }
    }

    /// 配置窗口各自记住初次打开的尺寸和调整后的大小。
    private func pickRuleScene(_ purpose: PickRuleWindow.Purpose) -> some Scene {
        Window(purpose.title, id: purpose.sceneID) {
            PickRuleWindow(purpose: purpose, model: model)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: purpose.width, height: purpose.height)
        .commandsRemoved()
    }
}
