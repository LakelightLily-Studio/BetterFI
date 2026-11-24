import Accessibility
import SwiftUI

/// macOS 窗口由原版主窗口的导航结构驱动。
struct BetterGIWindowView: View {
    @State private var session: WindowsUISession
    @State private var selection = "HomePage"
    @State private var window = FluentWindowBridge()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    init(model: GameProbeModel, openCapturePicker: @escaping (CaptureWindowPicker.Purpose) -> Void,
         openPickRules: @escaping (PickNameFilter.Mode) -> Void) {
        _session = State(initialValue: WindowsUISession(
            model: model,
            openCapturePicker: openCapturePicker,
            openPickRules: openPickRules
        ))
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
        .background {
            FluentContextMenuRootProbe()
                .allowsHitTesting(false)
        }
        .overlay(alignment: .bottomTrailing) {
            if let toast = model.toast {
                FluentToast(message: toast.message, theme: theme) {
                    model.dismissToast()
                }
                .padding(16)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: model.toast?.id)
        .overlay {
            if model.showsFluentMenuTester {
                FluentContextMenuTester(theme: theme) {
                    model.showsFluentMenuTester = false
                }
                .zIndex(250)
            }
        }
        .overlay(alignment: .topLeading) {
            FluentPopupHost()
                .zIndex(290)
        }
        .overlay(alignment: .topLeading) {
            FluentContextMenuHost(theme: theme)
                .zIndex(300)
        }
        .task { model.refreshPermissions() }
        .task(id: model.toast?.id) { await dismissToastAfterDelay() }
        .sheet(item: $session.dialog, onDismiss: session.refreshRoutes) { dialog in
            WindowsDialogView(dialog: dialog, theme: theme, session: session)
        }
    }

    /// 通知旁白并关闭对应 Toast，避免连续点击时旧计时器关掉新的提示。
    private func dismissToastAfterDelay() async {
        guard let toast = model.toast else { return }
        AccessibilityNotification.Announcement(toast.message).post()
        try? await Task.sleep(for: .seconds(5))
        if !Task.isCancelled, model.toast?.id == toast.id {
            model.dismissToast()
        }
    }
}
