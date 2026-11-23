import SwiftUI

/// macOS 窗口由原版主窗口的导航结构驱动。
struct BetterGIWindowView: View {
    let model: GameProbeModel
    @State private var selection = "HomePage"
    @State private var window = FluentWindowBridge()
    @AppStorage("WindowsColorScheme") private var dark = true

    var body: some View {
        let source = WindowsViews.document("View/MainWindow")
        let theme = FluentTheme(dark: dark)

        VStack(spacing: 0) {
            FluentTitleBar(source: source?.first("TitleBar"), bridge: window, command: titleCommand)
            HStack(spacing: 0) {
                if let navigation = source?.first("NavigationView") {
                    FluentNavigationPane(source: navigation, selection: $selection)
                }
                page
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(theme.page, in: UnevenRoundedRectangle(topLeadingRadius: 8))
                    .overlay {
                        UnevenRoundedRectangle(topLeadingRadius: 8)
                            .strokeBorder(theme.stroke, lineWidth: 1)
                            .allowsHitTesting(false)
                    }
            }
        }
        .font(fluentFont())
        .foregroundStyle(theme.text)
        .background(theme.mica)
        .environment(\.colorScheme, dark ? .dark : .light)
        .preferredColorScheme(dark ? .dark : .light)
        .frame(minWidth: 760, minHeight: 520)
        .task { model.refreshPermissions() }
        .background {
            Button("停止当前任务", action: model.cancel)
                .keyboardShortcut(.cancelAction)
                .disabled(!model.isBusy && !model.maps.isRecording)
                .hidden()
        }
    }

    @ViewBuilder private var page: some View {
        switch selection {
        case "HomePage": LaunchView(model: model)
        case "TriggerSettingsPage": TriggerSettingsView(model: model)
        case "TaskSettingsPage": SoloTasksView(model: model)
        case "MapPathingPage": MapTrackingView(model: model)
        case "ScriptControlPage": MapDispatcherView(model: model)
        case "JsListPage": MapScriptView(model: model)
        case "PuloniaTaskHistoryPage": MapRouteHistoryView(records: model.maps.records)
        default: EmptyView()
        }
    }

    private func titleCommand(_ command: String) {
        switch command {
        case "SwitchBackdropCommand": dark.toggle()
        case "HideCommand": window.window?.orderOut(nil)
        default: break
        }
    }
}
