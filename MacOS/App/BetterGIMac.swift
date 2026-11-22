import SwiftUI

@main
struct BetterGIMac: App {
    @State private var model = GameProbeModel()

    var body: some Scene {
        Window("BetterGI Mac", id: "game-probe") {
            GameProbeView(model: model)
                .onDisappear(perform: model.cancel)
        }
        .defaultSize(width: 850, height: 560)
    }
}
