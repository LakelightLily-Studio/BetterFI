import AppKit
import SwiftUI

@main
struct BetterGIMac: App {
    @State private var model = GameProbeModel()
    @Environment(\.openWindow) private var openWindow

    init() { FluentTheme.registerFonts() }

    var body: some Scene {
        let mainWindow = WindowsViews.document("View/MainWindow")
        Window(FluentTitleBar.applicationTitle, id: "game-probe") {
            BetterGIWindowView(model: model)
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

        MenuBarExtra("BetterGI Mac", systemImage: model.isBusy ? "play.circle.fill" : "play.circle") {
            Button("显示 BetterGI") {
                openWindow(id: "game-probe")
                NSApp.activate()
            }
            Divider()
            Text(model.status)
            Button("检查权限", action: model.refreshPermissions)
            Button("测试地图键 M", action: model.testMapKey).disabled(model.isBusy)
            Button("识别 F 提示", action: model.inspectPrompt).disabled(model.isBusy)
            Button("尝试拾取一次", action: model.pickOnce).disabled(model.isBusy)
            Button("拾取过滤设置") {
                openWindow(id: "pick-filter")
                NSApp.activate()
            }
            Divider()
            Button("停止当前任务", action: model.cancel)
                .disabled(!model.isBusy && !model.maps.isRecording)
        }
    }
}
