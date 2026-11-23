import SwiftUI

/// macOS 窗口由原版主窗口的导航结构驱动。
struct BetterGIWindowView: View {
    @State private var session: WindowsUISession
    @State private var selection = "HomePage"
    @State private var window = FluentWindowBridge()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    init(model: GameProbeModel) {
        _session = State(initialValue: WindowsUISession(model: model))
    }

    private var model: GameProbeModel { session.model }

    var body: some View {
        let source = WindowsViews.document("View/MainWindow")
        let chromeTheme = FluentTheme(dark: colorScheme == .dark)
        let contentTheme = FluentTheme(dark: true)
        let chromeTint = Color(nsColor: .windowBackgroundColor)
        let contentBackground = contentTheme.color(0x292A2C)
        @Bindable var session = session

        VStack(spacing: 0) {
            FluentTitleBar(source: source?.first("TitleBar"), bridge: window)
            HStack(spacing: 0) {
                if let navigation = WindowsViews.document("MainNavigation") {
                    FluentNavigationPane(source: navigation, selection: $selection)
                }
                WindowsPageView(name: selection, theme: contentTheme, session: session)
                    .id(selection)
                    .environment(\.colorScheme, .dark)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(contentBackground, in: UnevenRoundedRectangle(topLeadingRadius: 8))
                    .clipShape(UnevenRoundedRectangle(topLeadingRadius: 8))
                    .overlay {
                        UnevenRoundedRectangle(topLeadingRadius: 8)
                            .strokeBorder(contentTheme.stroke, lineWidth: 1)
                            .allowsHitTesting(false)
                    }
            }
        }
        .font(fluentFont())
        .foregroundStyle(chromeTheme.text)
        .background {
            if reduceTransparency || contrast == .increased {
                chromeTint
            } else {
                FluentWindowMaterial()
                    .overlay { chromeTint.opacity(0.65) }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 760, minHeight: 520)
        .task { model.refreshPermissions() }
        .sheet(item: $session.dialog, onDismiss: session.refreshRoutes) { dialog in
            WindowsDialogView(dialog: dialog, theme: chromeTheme, session: session)
        }
    }
}
