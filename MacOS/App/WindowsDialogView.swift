import SwiftUI

/// 原版配置窗使用原版控件树，macOS 特有编辑器复用现有工具视图。
struct WindowsDialogView: View {
    let dialog: WindowsUISession.Dialog
    let theme: FluentTheme
    let session: WindowsUISession

    var body: some View {
        switch dialog {
        case .blacklist, .whitelist:
            let mode = dialog == .blacklist ? "Blacklist" : "Whitelist"
            let name = "AutoPick\(mode)ConfigWindow"
            if let document = WindowsViews.document("View/Windows/\(name)") {
                let resources = XamlResources(document: document, theme: theme)
                XamlControl(node: document, presentation: XamlPresentation(page: name, resources: resources,
                                                                          theme: theme, session: session))
                    .frame(width: resources.number(document["Width"]) ?? 700,
                           height: resources.number(document["Height"]) ?? 520)
                    .font(fluentFont())
                    .background(theme.mica)
            }
        case .captureTest, .manualCapture:
            chrome("选择捕获窗口") {
                CaptureWindowDialog(isTest: dialog == .captureTest, theme: theme, model: session.model) {
                    session.dialog = nil
                }
            }
        case .routes:
            chrome("开发者工具") {
                MapTrackingView(model: session.model)
                    .frame(width: 840, height: 600)
            }
        case .routeSettings:
            @Bindable var maps = session.model.maps
            chrome("设置") {
                MapRouteSettingsView(options: $maps.options) {
                    do { try maps.saveOptions() } catch { session.model.showMapError(error) }
                }
            }
        case .scripts:
            chrome("打开脚本目录") {
                MapScriptView(model: session.model).frame(width: 680, height: 280)
            }
        case .dispatcher:
            chrome("配置组") {
                MapDispatcherView(model: session.model).frame(width: 840, height: 520)
            }
        }
    }

    private func chrome<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(fluentFont(12))
                Spacer()
                Button { session.dialog = nil } label: {
                    FluentIcon(symbol: "Dismiss16", size: 12).frame(width: 44, height: 30)
                }
                .buttonStyle(FluentButtonStyle(appearance: .close))
                .accessibilityLabel("关闭")
                .keyboardShortcut(.cancelAction)
            }
            .padding(.leading, 16)
            .frame(height: 32)
            content()
                .buttonStyle(FluentButtonStyle())
                .toggleStyle(FluentToggleStyle())
                .textFieldStyle(.plain)
        }
        .font(fluentFont())
        .foregroundStyle(theme.text)
        .background(theme.mica)
    }
}
