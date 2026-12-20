import SwiftUI

/// 直接渲染所选 Windows 页面，并用导航模板同样的 200 毫秒滑入过渡。
struct WindowsPageView: View {
    let name: String
    let theme: FluentTheme
    let session: WindowsUISession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openWindow) private var openWindow
    @State private var entered = false

    var body: some View {
        if let document = WindowsViews.document(WindowsViews.controlPath(name) ?? "View/Pages/\(name)") {
            let presentation = XamlPresentation(page: name, resources: XamlResources(document: document, theme: theme),
                                                theme: theme, session: session, item: WindowsPageDefaults.values(for: name))
            Group {
                if name == "MusicPage" {
                    // 原版工具栏有多列固定宽度。窄窗口保留全部操作，不压缩到侧栏外。
                    GeometryReader { geometry in
                        if geometry.size.width < 740 {
                            FluentScrollView(axes: .horizontal) {
                                XamlControl(node: document, presentation: presentation)
                                    .frame(width: 740, height: geometry.size.height)
                            }
                        } else {
                            XamlControl(node: document, presentation: presentation)
                        }
                    }
                    .onAppear {
                        session.openInstrumentSettings = { [openWindow] in openWindow(id: InstrumentSettingsWindow.sceneID) }
                        session.model.instrument.loadOnce()
                    }
                } else if name == "HotKeyPage" {
                    FluentScrollView {
                        AutoStoryShortcutPage(shortcuts: session.model.storyShortcuts, theme: theme)
                    }
                } else if document.name == "Page" {
                    FluentScrollView {
                        pageContent(document, presentation: presentation)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                } else {
                    XamlControl(node: document, presentation: presentation)
                }
            }
            .overlay(alignment: .trailing) {
                if name == "MapPathingPage", let detail = session.routeDetail {
                    Color.black.opacity(0.2).onTapGesture { session.routeDetail = nil }
                    VStack(alignment: .leading, spacing: 20) {
                        Text(detail.node.name).font(fluentFont(20, .bold)).lineLimit(2)
                        FluentScrollView {
                            if detail.markdown, let text = try? AttributedString(markdown: detail.text,
                                options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
                                Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            } else {
                                Text(detail.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .padding(20).frame(width: detail.markdown ? 450 : 350)
                    .frame(maxHeight: .infinity, alignment: .topLeading)
                    .background(theme.mica).shadow(color: .black.opacity(0.18), radius: 12)
                    .transition(.move(edge: .trailing))
                    .onExitCommand { session.routeDetail = nil }
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: session.routeDetail?.node.id)
            .onDisappear { if name == "MapPathingPage" { session.routeDetail = nil } }
            .environment(\.openURL, OpenURLAction { url in
                guard url.scheme == "betterfi-ui" else { return .systemAction }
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

    /// 长设置页的根 StackPanel 直接交给滚动容器按需创建子控件。
    @ViewBuilder private func pageContent(_ document: XamlElement, presentation: XamlPresentation) -> some View {
        if document.content.count == 1, let panel = document.content.first,
           panel.name == "StackPanel", panel.attributes.keys.allSatisfy({ $0 == "Margin" || $0 == "x:Name" }),
           panel.property("Style") == nil, panel.property("Background") == nil {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(panel.content.filter { presentation.shows($0) }, id: \.id) { element in
                    XamlControl(node: element, presentation: presentation)
                }
            }
            .padding(presentation.resources.insets(panel["Margin"]))
            .padding(presentation.resources.insets(document["Padding"]))
            .foregroundStyle(presentation.resources.color(document["Foreground"]) ?? theme.text)
        } else {
            XamlControl(node: document, presentation: presentation)
        }
    }
}
