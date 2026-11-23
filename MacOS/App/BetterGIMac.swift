import SwiftUI

@main
struct BetterGIMac: App {
    @State private var model = GameProbeModel()
    @Environment(\.openWindow) private var openWindow

    init() { FluentTheme.registerFonts() }

    var body: some Scene {
        Window("BetterGI", id: "game-probe") {
            BetterGIWindowView(model: model)
                .onDisappear(perform: model.cancel)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1050, height: 700)

        MenuBarExtra("BetterGI Mac", systemImage: model.isBusy ? "play.circle.fill" : "play.circle") {
            Button("显示 BetterGI") {
                openWindow(id: "game-probe")
                NSApp.activate()
            }
            Divider()
            Text(model.status)
            Button("停止当前任务", action: model.cancel)
                .disabled(!model.isBusy && !model.maps.isRecording)
        }
    }
}
