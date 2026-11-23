import SwiftUI

/// macOS 窗口由原版主窗口的导航结构驱动。
struct BetterGIWindowView: View {
    @State private var session: WindowsUISession
    @State private var selection = "HomePage"
    @State private var window = FluentWindowBridge()
    @AppStorage("WindowsUIBackdrop") private var backdrop: Backdrop = .darkMica
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    init(model: GameProbeModel) {
        _session = State(initialValue: WindowsUISession(model: model))
    }

    private var model: GameProbeModel { session.model }
    private var dark: Bool { backdrop == .darkMica || backdrop == .darkAcrylic }

    var body: some View {
        let source = WindowsViews.document("View/MainWindow")
        let theme = FluentTheme(dark: dark)
        @Bindable var session = session

        VStack(spacing: 0) {
            FluentTitleBar(source: source?.first("TitleBar"), bridge: window, command: titleCommand)
            HStack(spacing: 0) {
                if let navigation = source?.first("NavigationView") {
                    FluentNavigationPane(source: navigation, selection: $selection)
                }
                WindowsPageView(name: selection, theme: theme, session: session)
                    .id(selection)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(theme.page, in: UnevenRoundedRectangle(topLeadingRadius: 8))
                    .clipShape(UnevenRoundedRectangle(topLeadingRadius: 8))
                    .overlay {
                        UnevenRoundedRectangle(topLeadingRadius: 8)
                            .strokeBorder(theme.stroke, lineWidth: 1)
                            .allowsHitTesting(false)
                    }
            }
        }
        .font(fluentFont())
        .foregroundStyle(theme.text)
        .background {
            if (backdrop == .darkAcrylic || backdrop == .lightAcrylic) && !reduceTransparency {
                Rectangle().fill(.regularMaterial).background(theme.mica)
            } else {
                theme.mica
            }
        }
        .environment(\.colorScheme, dark ? .dark : .light)
        .preferredColorScheme(dark ? .dark : .light)
        .frame(minWidth: 760, minHeight: 520)
        .task { model.refreshPermissions() }
        .sheet(item: $session.dialog, onDismiss: session.refreshRoutes) { dialog in
            WindowsDialogView(dialog: dialog, theme: theme, session: session)
        }
    }

    private func titleCommand(_ command: String) -> (() -> Void)? {
        switch command {
        case "SwitchBackdropCommand": return { backdrop = backdrop.next }
        case "HideCommand": return { window.window?.orderOut(nil) }
        default: return nil
        }
    }

    private enum Backdrop: String {
        case darkMica, darkAcrylic, lightMica, lightAcrylic

        var next: Self {
            switch self {
            case .darkMica: .darkAcrylic
            case .darkAcrylic: .lightMica
            case .lightMica: .lightAcrylic
            case .lightAcrylic: .darkMica
            }
        }
    }
}
