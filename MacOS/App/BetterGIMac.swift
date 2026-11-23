import SwiftUI

@main
struct BetterGIMac: App {
    @State private var model = GameProbeModel()

    var body: some Scene {
        Window("BetterGI Mac", id: "game-probe") {
            BetterGIWindowView(model: model)
                .onDisappear(perform: model.cancel)
        }
        .defaultSize(width: 1000, height: 720)

        MenuBarExtra("BetterGI Mac", systemImage: model.isBusy ? "play.circle.fill" : "play.circle") {
            Text(model.status)
            Button("停止当前任务", action: model.cancel)
                .disabled(!model.isBusy && !model.maps.isRecording)
        }
    }
}
