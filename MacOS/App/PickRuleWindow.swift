import SwiftUI

/// 黑名单和白名单规则使用原版 XAML 内容，但作为独立 Fluent 窗口显示。
struct PickRuleWindow: View {
    enum Purpose: String, Codable, Hashable {
        case blacklist
        case whitelist

        var mode: PickNameFilter.Mode {
            self == .blacklist ? .blacklist : .whitelist
        }

        var title: String {
            self == .blacklist ? "黑名单模式配置" : "白名单模式配置"
        }

        var documentName: String {
            self == .blacklist ? "AutoPickBlacklistConfigWindow" : "AutoPickWhitelistConfigWindow"
        }
    }

    static let sceneID = "pick-rule-window"

    let purpose: Purpose
    let model: GameProbeModel

    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.colorScheme) private var colorScheme
    @State private var window = FluentWindowBridge()
    @State private var session: WindowsUISession

    init(purpose: Purpose, model: GameProbeModel) {
        self.purpose = purpose
        self.model = model
        let session = WindowsUISession(model: model, openCapturePicker: { _ in })
        session.preparePickRules(purpose.mode)
        _session = State(initialValue: session)
    }

    var body: some View {
        let theme = FluentTheme(dark: colorScheme == .dark)
        let path = "View/Windows/\(purpose.documentName)"
        if let document = WindowsViews.document(path) {
            let resources = XamlResources(document: document, theme: theme)
            let width: CGFloat = purpose == .blacklist ? 820 : 500
            let height: CGFloat = 640
            VStack(spacing: 0) {
                FluentTitleBar(source: nil, bridge: window, displayTitle: purpose.title)
                ZStack(alignment: .topLeading) {
                    theme.mica
                    XamlControl(node: document, presentation: XamlPresentation(
                        page: purpose.documentName,
                        resources: resources,
                        theme: theme,
                        session: session
                    ))
                }
                .frame(width: width, height: max(320, height - 48))
                .clipped()
            }
            .frame(width: width, height: height)
            .font(fluentFont())
            .foregroundStyle(theme.text)
            .buttonStyle(FluentButtonStyle())
            .toggleStyle(FluentToggleStyle())
            .textFieldStyle(.plain)
            .background {
                FluentWindowMaterial()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .ignoresSafeArea(.container, edges: .top)
            .onAppear {
                session.closePickRules = {
                    dismissWindow(id: Self.sceneID, value: purpose)
                }
            }
        } else {
            ContentUnavailableView("无法读取配置窗口", systemImage: "exclamationmark.triangle")
        }
    }
}
