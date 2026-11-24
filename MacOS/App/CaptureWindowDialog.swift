import SwiftUI

/// 共用的模态选窗。测试在弹窗内预览，手动选择成功后返回启动页。
struct CaptureWindowDialog: View {
    let isTest: Bool
    let theme: FluentTheme
    let model: GameProbeModel
    let dismiss: () -> Void

    @State private var windows: [PlayCoverGame.WindowTarget] = []
    @State private var selection: CGWindowID?
    @State private var target: PlayCoverGame.WindowTarget?
    @State private var confirmsOtherApplication = false
    @State private var refreshCount = 0
    @State private var loading = true
    @State private var errorMessage: String?
    @State private var frame: CGImage?

    private var selectedWindow: PlayCoverGame.WindowTarget? {
        windows.first { $0.id == selection }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if isTest, let target {
                preview(of: target)
            } else {
                windowPicker
            }
        }
        .padding(16)
        .frame(width: 620, height: 410)
        .task(id: refreshCount) { await loadWindows() }
        .task(id: target?.id) {
            guard let target else { return }
            if isTest {
                await capturePreview(of: target)
            } else {
                await attach(to: target)
            }
        }
        .alert("确认选择", isPresented: $confirmsOtherApplication, presenting: selectedWindow) { window in
            Button("连接此窗口") { select(window) }
            Button("取消", role: .cancel) {}
        } message: { window in
            Text("这看起来不像是原神窗口。确定要连接「\(window.title)」吗？")
        }
    }

    private var windowPicker: some View {
        Group {
            Text(isTest ? "选择一个窗口，查看实时捕获画面。" : "选择要连接的游戏窗口。")
                .foregroundStyle(theme.secondary)
            if loading {
                ProgressView("正在读取窗口…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage, windows.isEmpty {
                ContentUnavailableView("无法读取窗口", systemImage: "exclamationmark.triangle",
                                       description: Text(errorMessage))
                    .frame(maxHeight: .infinity)
            } else if windows.isEmpty {
                ContentUnavailableView("没有可捕获的窗口", systemImage: "macwindow",
                                       description: Text("请还原当前桌面上的窗口，然后刷新列表。"))
                    .frame(maxHeight: .infinity)
            } else {
                List(windows, selection: $selection) { window in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(window.title.isEmpty ? window.applicationName : window.title)
                            .lineLimit(1)
                        Text(window.applicationName)
                            .font(fluentFont(12))
                            .lineLimit(1)
                    }
                    .padding(.vertical, 4)
                    .tag(window.id)
                }
                .listStyle(.inset)
                .accessibilityLabel("可捕获窗口")
                .contextMenu(forSelectionType: CGWindowID.self) { _ in
                } primaryAction: { selectedIDs in
                    guard let id = selectedIDs.first else { return }
                    selection = id
                    confirmSelection()
                }
                .disabled(target != nil)
            }
            if let errorMessage, !windows.isEmpty {
                Text(errorMessage).foregroundStyle(theme.secondary)
            }
            HStack {
                Button("刷新窗口") { refreshCount += 1 }
                    .disabled(loading || target != nil)
                if target != nil {
                    ProgressView("正在连接…").controlSize(.small)
                }
                Spacer()
                Button("取消", action: dismiss)
                Button(isTest ? "测试捕获" : "连接窗口", action: confirmSelection)
                    .buttonStyle(FluentButtonStyle(appearance: .accent))
                    .keyboardShortcut(.defaultAction)
                    .disabled(selectedWindow == nil || loading || target != nil)
            }
        }
    }

    private func preview(of target: PlayCoverGame.WindowTarget) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("测试图像捕获").font(fluentFont(16, .semibold))
                Text(target.title.isEmpty ? target.applicationName : target.title)
                    .foregroundStyle(theme.secondary)
                    .lineLimit(1)
            }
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
            if let errorMessage {
                Text(errorMessage).foregroundStyle(theme.secondary)
            }
            HStack {
                if let frame { Text("\(frame.width) × \(frame.height) 像素").foregroundStyle(theme.secondary) }
                Spacer()
                Button("重新选窗") {
                    self.target = nil
                    frame = nil
                    errorMessage = nil
                    refreshCount += 1
                }
                Button("关闭", action: dismiss)
            }
        }
    }

    private func loadWindows() async {
        loading = true
        errorMessage = nil
        do {
            let available = try await PlayCoverGame.availableWindows()
            try Task.checkCancellation()
            windows = available
            if !available.contains(where: { $0.id == selection }) { selection = nil }
            loading = false
        } catch {
            guard !Task.isCancelled else { return }
            windows = []
            selection = nil
            errorMessage = error.localizedDescription
            loading = false
        }
    }

    private func confirmSelection() {
        guard !loading, target == nil, let selectedWindow else { return }
        if isTest || selectedWindow.isGame {
            select(selectedWindow)
        } else {
            confirmsOtherApplication = true
        }
    }

    private func select(_ window: PlayCoverGame.WindowTarget) {
        errorMessage = nil
        target = window
    }

    private func capturePreview(of target: PlayCoverGame.WindowTarget) async {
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

    private func attach(to target: PlayCoverGame.WindowTarget) async {
        do {
            try await model.startCapture(in: target)
            dismiss()
        } catch {
            guard !Task.isCancelled else { return }
            self.target = nil
            errorMessage = error.localizedDescription
        }
    }
}
