import AppKit
import SwiftUI

@main
struct BetterGIMac: App {
    @State private var model = GameProbeModel()
    @State private var capturePreview: (id: UUID, target: PlayCoverGame.WindowTarget)?
    @Environment(\.openWindow) private var openWindow

    init() {
        FluentTheme.registerFonts()
        FluentFocusMonitor.install()
        FluentContextMenuCenter.shared.installMonitor()
    }

    var body: some Scene {
        let mainWindow = WindowsViews.document("View/MainWindow")
        Window(FluentTitleBar.applicationTitle, id: "game-probe") {
            BetterGIWindowView(
                model: model,
                openCapturePicker: { purpose in
                    openWindow(id: CaptureWindowPicker.sceneID, value: purpose)
                },
                openPickRules: { mode in
                    let purpose: PickRuleWindow.Purpose = mode == .blacklist ? .blacklist : .whitelist
                    openWindow(id: PickRuleWindow.sceneID, value: purpose)
                }
            )
            .onDisappear(perform: model.stopCapture)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: CGFloat(Double(mainWindow?["Width"] ?? "") ?? 1050),
                     height: CGFloat(Double(mainWindow?["Height"] ?? "") ?? 700))
        .commands {
            CommandMenu("任务") {
                Button("停止当前任务", action: model.cancel)
                    .keyboardShortcut(.cancelAction)
                    .disabled(!model.isBusy && !model.maps.isRecording)
            }
        }

        Window("拾取过滤设置", id: "pick-filter") {
            PickFilterSettingsView(model: model)
                .toggleStyle(FluentToggleStyle())
                .font(fluentFont())
        }
        .windowResizability(.contentSize)

        WindowGroup("选择捕获窗口", id: CaptureWindowPicker.sceneID, for: CaptureWindowPicker.Purpose.self) { $purpose in
            if let purpose {
                CaptureWindowPicker(purpose: purpose, model: model) { target in
                    capturePreview = (UUID(), target)
                    openWindow(id: CapturePreviewWindow.sceneID)
                }
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 620, height: 410)
        .commandsRemoved()

        WindowGroup("配置规则", id: PickRuleWindow.sceneID, for: PickRuleWindow.Purpose.self) { $purpose in
            if let purpose {
                PickRuleWindow(purpose: purpose, model: model)
            }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultSize(width: 820, height: 640)
        .commandsRemoved()

        Window("测试图像捕获", id: CapturePreviewWindow.sceneID) {
            if let capturePreview {
                CapturePreviewWindow(target: capturePreview.target).id(capturePreview.id)
            } else {
                ContentUnavailableView("尚未选择窗口", systemImage: "macwindow")
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 700, height: 450)
        .commandsRemoved()

        MenuBarExtra("BetterGI Mac", systemImage: model.isBusy ? "play.circle.fill" : "play.circle") {
            Button("显示 BetterGI") {
                openWindow(id: "game-probe")
                NSApp.activate()
            }
            Divider()
            Text(model.status)
            Button("检查权限", action: model.refreshPermissions)
            Button("测试地图键 M", action: model.testMapKey).disabled(model.isBusy)
            Button("识别 \(model.autoPickKey) 提示", action: model.inspectPrompt).disabled(model.isBusy)
            Button("尝试拾取一次", action: model.pickOnce).disabled(model.isBusy)
            Button("拾取过滤设置") {
                openWindow(id: "pick-filter")
                NSApp.activate()
            }
            Button("测试 Fluent 右键菜单") {
                model.showsFluentMenuTester = true
                openWindow(id: "game-probe")
                NSApp.activate()
            }
            Divider()
            Button("停止当前任务", action: model.cancel)
                .disabled(!model.isBusy && !model.maps.isRecording)
        }
    }
}
