import SwiftUI

/// 黑名单和白名单规则使用原版 XAML 内容，但作为独立 Fluent 窗口显示。
struct PickRuleWindow: View {
    @MainActor
    enum Purpose: String {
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

        var sceneID: String { "pick-rule-\(rawValue)" }

        var document: XamlElement? { WindowsViews.document("View/Windows/\(documentName)") }

        var width: CGFloat { CGFloat(Double(document?["Width"] ?? "") ?? 500) }

        var height: CGFloat { CGFloat(Double(document?["Height"] ?? "") ?? 640) }
    }

    let purpose: Purpose
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.colorScheme) private var colorScheme
    @State private var window = FluentWindowBridge()
    @State private var session: WindowsUISession

    init(purpose: Purpose, model: GameProbeModel) {
        self.purpose = purpose
        _session = State(initialValue: WindowsUISession(model: model, openCapturePicker: { _ in }))
    }

    var body: some View {
        let theme = FluentTheme(dark: colorScheme == .dark)
        if let document = purpose.document, let body = document.content.first {
            let resources = XamlResources(document: document, theme: theme)
            VStack(spacing: 0) {
                FluentTitleBar(source: nil, bridge: window, displayTitle: purpose.title)
                XamlControl(node: body, presentation: XamlPresentation(
                    page: purpose.documentName,
                    resources: resources,
                    theme: theme,
                    session: session
                ))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(theme.mica)
            }
            .frame(minWidth: resources.number(document["MinWidth"]) ?? 400,
                   minHeight: resources.number(document["MinHeight"]) ?? 400)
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
                session.preparePickRules(purpose.mode)
                let dismiss = dismissWindow
                let sceneID = purpose.sceneID
                session.closePickRules = {
                    dismiss(id: sceneID)
                }
            }
        } else {
            ContentUnavailableView("无法读取配置窗口", systemImage: "exclamationmark.triangle")
        }
    }
}
