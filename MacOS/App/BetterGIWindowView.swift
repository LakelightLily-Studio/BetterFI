import SwiftUI

/// macOS 窗口由原版主窗口的导航结构驱动。
struct BetterGIWindowView: View {
    @State private var session: WindowsUISession
    @State private var selection = "HomePage"
    @State private var window = FluentWindowBridge()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    init(model: GameProbeModel, openCapturePicker: @escaping (CaptureWindowPicker.Purpose) -> Void) {
        _session = State(initialValue: WindowsUISession(model: model, openCapturePicker: openCapturePicker))
    }

    private var model: GameProbeModel { session.model }

    var body: some View {
        let source = WindowsViews.document("View/MainWindow")
        let theme = FluentTheme(dark: colorScheme == .dark)
        let chromeTint = Color(nsColor: .windowBackgroundColor)
        let contentBackground = Color(nsColor: .windowBackgroundColor)
        @Bindable var session = session

        VStack(spacing: 0) {
            FluentTitleBar(source: source?.first("TitleBar"), bridge: window)
            HStack(spacing: 0) {
                if let navigation = WindowsViews.document("MainNavigation") {
                    FluentNavigationPane(source: navigation, selection: $selection)
                }
                WindowsPageView(name: selection, theme: theme, session: session)
                    .id(selection)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(contentBackground, in: UnevenRoundedRectangle(topLeadingRadius: 8))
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
            if reduceTransparency || contrast == .increased {
                chromeTint
            } else {
                FluentWindowMaterial()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 760, minHeight: 520)
        .task { model.refreshPermissions() }
        .sheet(item: $session.dialog, onDismiss: session.refreshRoutes) { dialog in
            WindowsDialogView(dialog: dialog, theme: theme, session: session)
        }
    }
}
