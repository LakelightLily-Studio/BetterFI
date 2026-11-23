import SwiftUI

/// 直接渲染所选 Windows 页面，并用导航模板同样的 200 毫秒滑入过渡。
struct WindowsPageView: View {
    let name: String
    let theme: FluentTheme
    let session: WindowsUISession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var entered = false

    var body: some View {
        if let document = WindowsViews.document(WindowsViews.controlPath(name) ?? "View/Pages/\(name)") {
            let presentation = XamlPresentation(page: name, resources: XamlResources(document: document, theme: theme),
                                                theme: theme, session: session, item: WindowsPageDefaults.values(for: name))
            Group {
                if document.name == "Page" {
                    FluentScrollView {
                        XamlControl(node: document, presentation: presentation)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                } else {
                    XamlControl(node: document, presentation: presentation)
                }
            }
            .environment(\.openURL, OpenURLAction { url in
                guard url.scheme == "bettergi-ui" else { return .systemAction }
                guard let command = session.action(url.lastPathComponent, page: name) else { return .discarded }
                command()
                return .handled
            })
            .offset(y: entered || reduceMotion ? 0 : 18)
            .opacity(entered || reduceMotion ? 1 : 0)
            .onAppear {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.20)) { entered = true }
            }
            .task {
                if name == "MapPathingPage" { session.refreshRoutes() }
            }
        } else {
            ContentUnavailableView("无法读取界面", systemImage: "exclamationmark.triangle")
        }
    }
}
