import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ScriptRepositoryPanel: View {
    let session: WindowsUISession
    let theme: FluentTheme
    let popup: FluentPopupCenter
    let bridge: FluentWindowBridge
    @AppStorage("ScriptRepo.Channel") private var channel = "CNB"
    @AppStorage("ScriptRepo.Custom") private var custom = ""
    @State private var username = ""
    @State private var token = ""
    @State private var tab = 0
    @State private var busy = false
    @State private var feedback = ""
    private let store = RouteRepositoryStore.shared

    private var address: String {
        switch channel {
        case "CNB": "https://cnb.cool/bettergi/bettergi-scripts-list"
        case "GitHub": "https://github.com/babalae/bettergi-scripts-list"
        default: custom
        }
    }

    var body: some View {
        VStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 12) {
                FluentTabBar(titles: ["Git一键更新","手动导入"], selectedIndex: tab, theme: theme, style: .original) { tab = $0 }
                if tab == 0 {
                    Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                        GridRow {
                            Text("更新渠道：")
                            FluentComboBox(title: "更新渠道", options: ["CNB","GitHub","自定义"], selection: channel,
                                style: FluentButtonStyle(), popupCenter: popup) {
                                if channel != $0 { token = ""; username = ""; channel = $0 }
                            }
                        }
                        GridRow {
                            Text("仓库地址：")
                            if channel == "自定义" {
                                TextField("https://", text: $custom).modifier(FluentFieldStyle())
                                    .onChange(of: custom) { token = "" }
                            } else {
                                Text(address).lineLimit(2).font(fluentFont(12)).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(6)
                                    .background(theme.controlDisabled, in: .rect(cornerRadius: 4))
                            }
                        }
                        GridRow { Text("用户名称："); TextField("", text: $username).modifier(FluentFieldStyle()) }
                        GridRow { Text("访问令牌："); SecureField("", text: $token).modifier(FluentFieldStyle()) }
                    }
                    HStack {
                        Button("更新仓库") { update() }.buttonStyle(FluentButtonStyle(appearance: .accent))
                        Button("重置仓库") {
                            if confirm("确定要重置脚本仓库吗？", "本地仓库将移入废纸篓，保留已导入的脚本。", "重置仓库") {
                                perform("正在重置仓库…") { try await store.reset(); return "脚本仓库已重置，请重新更新。" }
                            }
                        }
                    }
                } else {
                    Text("从本地zip文件导入脚本仓库，适用于离线环境或网络不稳定的情况。")
                    Text("请选择包含脚本仓库内容的zip压缩包文件进行导入。").foregroundStyle(theme.tertiary)
                    HStack {
                        Text("可以从这里获取zip：")
                        Link("脚本仓库文档", destination: URL(string: "https://www.bettergi.com/feats/autos/srepo.html")!)
                    }
                    Button { chooseArchive() } label: { Label("选择zip文件导入", systemImage: "doc.zipper") }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(12)
            .background { FluentCardBackground(theme: theme).clipShape(.rect(cornerRadius: 8)) }
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(theme.stroke) }
            if !feedback.isEmpty { Text(feedback).font(fluentFont(12)).lineLimit(2).help(feedback).foregroundStyle(theme.secondary) }
            if busy { ProgressView().progressViewStyle(.linear) }
            HStack(spacing: 8) {
                Button {
                    Task {
                        if let days = await store.age(), days > 30 {
                            let result = prompt("脚本仓库已经 \(days) 天未更新", "是否立即更新？", ["立即更新","直接打开","取消"])
                            if result == .alertFirstButtonReturn { update(); return }
                            if result != .alertSecondButtonReturn { return }
                        }
                        bridge.close()
                        DispatchQueue.main.async { session.routeWindows.show(.library, in: session) }
                    }
                } label: { button("BookStar24", "打开仓库") }.buttonStyle(FluentButtonStyle(appearance: .accent))
                Button {
                    if confirm("一键更新订阅", "将使用本地仓库覆盖已订阅的脚本，并先备份变更文件。", "更新") {
                        perform("正在更新订阅…") {
                            let n = try await store.install(store.subscriptions())
                            session.refreshRoutes()
                            return "已更新 \(n) 个文件。"
                        }
                    }
                } label: { button("ArrowDownload24","一键更新订阅") }
            }
        }.padding([.horizontal,.bottom],12).disabled(busy)
    }

    private func button(_ symbol: String, _ title: String) -> some View {
        HStack { FluentIcon(symbol: symbol, size: 16); Text(title) }.frame(maxWidth: .infinity)
    }
    private func prompt(_ title: String, _ text: String, _ choices: [String]) -> NSApplication.ModalResponse {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        for choice in choices { alert.addButton(withTitle: choice) }
        return alert.runModal()
    }
    private func confirm(_ title: String, _ text: String, _ action: String) -> Bool {
        prompt(title, text, [action,"取消"]) == .alertFirstButtonReturn
    }
    private func perform(_ description: String, operation: @escaping @MainActor () async throws -> String) {
        guard !busy else { return }
        busy = true
        feedback = description
        Task {
            defer { busy = false }
            do { feedback = try await operation() } catch { feedback = error.localizedDescription }
        }
    }
    private func update() {
        perform("正在更新脚本仓库…") {
            try await store.refresh(url: address, user: username, token: token)
            return "脚本仓库更新成功。"
        }
    }
    private func chooseArchive() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.zip]
        panel.title = "选择脚本仓库压缩包"
        if panel.runModal() == .OK, let archive = panel.url {
            perform("正在导入脚本仓库…") {
                try await store.refresh(url: "", user: "", token: "", archive: archive)
                return "脚本仓库导入成功。"
            }
        }
    }
}
