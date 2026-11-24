import SwiftUI

/// 独立显示测试窗口的实时画面，关闭时由 SwiftUI 取消捕获任务。
struct CapturePreviewWindow: View {
    static let sceneID = "capture-preview"
    let target: PlayCoverGame.WindowTarget

    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.colorScheme) private var colorScheme
    @State private var window = FluentWindowBridge()
    @State private var frame: CGImage?
    @State private var errorMessage: String?

    private var theme: FluentTheme { FluentTheme(dark: colorScheme == .dark) }

    var body: some View {
        VStack(spacing: 0) {
            FluentTitleBar(source: nil, bridge: window, displayTitle: "测试图像捕获")
            VStack(alignment: .leading, spacing: 12) {
                Text(target.title.isEmpty ? target.applicationName : target.title)
                    .font(fluentFont(16, .semibold))
                    .lineLimit(1)
                ZStack {
                    RoundedRectangle(cornerRadius: 6).fill(theme.control)
                    if let frame {
                        Image(decorative: frame, scale: 1)
                            .resizable().scaledToFit()
                            .clipShape(.rect(cornerRadius: 6))
                            .accessibilityLabel("所选窗口的捕获画面")
                    } else if errorMessage == nil {
                        ProgressView("正在捕获画面…")
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(theme.secondary)
                }
                HStack {
                    if let frame { Text("\(frame.width) × \(frame.height) 像素").foregroundStyle(theme.secondary) }
                    Spacer()
                    Button("重新选窗") {
                        openWindow(id: CaptureWindowPicker.sceneID, value: CaptureWindowPicker.Purpose.test)
                    }
                    Button("关闭") { dismissWindow(id: Self.sceneID) }
                        .keyboardShortcut(.cancelAction)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 460, minHeight: 340)
        .font(fluentFont())
        .foregroundStyle(theme.text)
        .buttonStyle(FluentButtonStyle())
        .background {
            FluentWindowMaterial()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .ignoresSafeArea(.container, edges: .top)
        .task { await capturePreview() }
    }

    private func capturePreview() async {
        do {
            guard let source = try await PlayCoverGame.findWindow(processID: target.processID, windowID: target.id) else {
                throw PlayCoverGame.failure("所选窗口已不可用，请还原窗口或重新选择。")
            }
            while true {
                try Task.checkCancellation()
                let image = try await source.screenshot()
                try Task.checkCancellation()
                frame = image
                try await Task.sleep(for: .milliseconds(100))
            }
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = "捕获已停止。\(error.localizedDescription)"
        }
    }
}
