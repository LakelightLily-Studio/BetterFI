import SwiftUI

/// 测试捕获与手动连接共用的独立选窗界面。
struct CaptureWindowPicker: View {
    enum Purpose: String, Codable {
        case test, manual
    }

    static let sceneID = "capture-window-picker"
    let purpose: Purpose
    let model: GameProbeModel
    let openPreview: (PlayCoverGame.WindowTarget) -> Void

    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.colorScheme) private var colorScheme
    @State private var window = FluentWindowBridge()
    @State private var windows: [PlayCoverGame.WindowTarget] = []
    @State private var selection: CGWindowID?
    @State private var target: PlayCoverGame.WindowTarget?
    @State private var confirmsOtherApplication = false
    @State private var refreshCount = 0
    @State private var loading = true
    @State private var errorMessage: String?

    private var isTest: Bool { purpose == .test }
    private var theme: FluentTheme { FluentTheme(dark: colorScheme == .dark) }

    private var selectedWindow: PlayCoverGame.WindowTarget? {
        windows.first { $0.id == selection }
    }

    var body: some View {
        VStack(spacing: 0) {
            FluentTitleBar(source: nil, bridge: window, displayTitle: "选择捕获窗口")
            VStack(alignment: .leading, spacing: 12) {
                windowPicker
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
        .task(id: refreshCount) { await loadWindows() }
        .task(id: target?.id) {
            guard let target else { return }
            await attach(to: target)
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
            if !isTest, model.captureStarted || model.isBusy, target == nil {
                Text("请先停止当前截图器或任务，再连接所选窗口。")
                    .foregroundStyle(theme.secondary)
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
                    .keyboardShortcut(.cancelAction)
                Button(isTest ? "测试捕获" : "连接窗口", action: confirmSelection)
                    .buttonStyle(FluentButtonStyle(appearance: .accent))
                    .keyboardShortcut(.defaultAction)
                    .disabled(selectedWindow == nil || loading || target != nil || !canConfirm)
            }
        }
    }

    /// 主窗口在选窗期间仍可操作，提交时以截图器和任务的当前状态为准。
    private var canConfirm: Bool {
        isTest || (!model.captureStarted && !model.isBusy)
    }

    private func dismiss() {
        dismissWindow(id: Self.sceneID, value: purpose)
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
        guard canConfirm, !loading, target == nil, let selectedWindow else { return }
        if isTest {
            openPreview(selectedWindow)
            dismiss()
        } else if selectedWindow.isGame {
            select(selectedWindow)
        } else {
            confirmsOtherApplication = true
        }
    }

    private func select(_ window: PlayCoverGame.WindowTarget) {
        guard canConfirm else { return }
        errorMessage = nil
        target = window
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
