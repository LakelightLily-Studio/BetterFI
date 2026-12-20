import SwiftUI
import UniformTypeIdentifiers
@preconcurrency import WebKit

/// Host the pinned Windows single-file pages. Only the packaged main document
/// gets a bridge, and it never has navigation access to other local files.
struct RouteWebPage: NSViewRepresentable {
    let session: WindowsUISession
    let editor: Bool
    @Binding var scene: String

    func makeCoordinator() -> Bridge { Bridge(self) }
    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let bridge = context.coordinator
        config.userContentController.addScriptMessageHandler(bridge, contentWorld: .page, name: "route")
        config.userContentController.addUserScript(WKUserScript(source: Bridge.script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = bridge
        view.uiDelegate = bridge
        bridge.web = view
        let directory = editor ? "Pathing/Editor" : "Pathing/ScriptRepo"
        if let page = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: directory) {
            var url = page
            if editor { url.append(queryItems: [URLQueryItem(name: "map", value: scene)]) }
            bridge.document = page
            view.loadFileURL(url, allowingReadAccessTo: page.deletingLastPathComponent())
            if editor {
                DispatchQueue.main.async { [weak view] in
                    guard let view, view.window != nil else { return }
                    session.model.maps.onRecorded = { [weak view] point in
                    guard point.x.isFinite && point.y.isFinite else { return }
                    view?.evaluateJavaScript("window.addNewPoint?.(\(point.x),\(point.y))")
                    }
                }
            }
        } else { view.loadHTMLString("缺少原版页面资源，请重新构建 BetterFI。", baseURL: nil) }
        return view
    }
    func updateNSView(_ view: WKWebView, context: Context) {}
    static func dismantleNSView(_ view: WKWebView, coordinator: Bridge) {
        if coordinator.parent.editor { coordinator.parent.session.model.maps.onRecorded = nil }
        view.configuration.userContentController.removeScriptMessageHandler(forName: "route", contentWorld: .page)
        view.stopLoading()
    }

    @MainActor final class Bridge: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandlerWithReply {
        var parent: RouteWebPage
        weak var web: WKWebView?
        var document: URL?
        private let store = RouteRepositoryStore.shared
        init(_ parent: RouteWebPage) { self.parent = parent }
        static let script = """
        (() => {
          const call = (method, ...args) => window.webkit.messageHandlers.route.postMessage({method,args});
          const expose = list => Object.fromEntries(list.map(k => [k,(...args)=>call(k,...args)]));
          window.chrome ??= {};
          window.chrome.webview = {hostObjects:{
            mapEditorWebBridge: expose(['ChangeMapName','RunPathing']),
            fileAccessBridge: expose(['ListItems','ReadFile','WriteFile','FileExists','DirectoryExists']),
            repoWebBridge: expose(['GetRepoJson','GetFile','ImportUri','GetGuideStatus','SetGuideStatus',
                                   'GetSubscribedScriptPaths','UpdateSubscribed','ClearUpdate'])
          }};
        })();
        """

        /// 等页面脚本安装后再导入，参数通过 WebKit 传递，文件内容不拼入脚本。
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard parent.editor, webView.window != nil, webView.url?.path == document?.path else { return }
            parent.session.routeWindows.openInEditor = { [weak webView] json, path in
                guard let webView else { return }
                webView.callAsyncJavaScript("await window.betterFIOpen(JSON.parse(json), path);",
                    arguments: ["json": json, "path": path], in: nil, in: .page) { [weak webView] result in
                    if case .failure(let error) = result, let window = webView?.window {
                        let alert = NSAlert(error: error)
                        alert.messageText = "无法打开路线「\(path)」"
                        alert.beginSheetModal(for: window)
                    }
                }
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            guard let url = action.request.url else { decisionHandler(.cancel); return }
            if url.isFileURL && url.path == document?.path && action.targetFrame?.isMainFrame == true {
                decisionHandler(.allow)
            } else if action.targetFrame?.isMainFrame == false && url.scheme == "https" {
                decisionHandler(.allow)
            } else {
                if ["https","http"].contains(url.scheme) && (action.navigationType == .linkActivated || action.targetFrame == nil) {
                    NSWorkspace.shared.open(url)
                }
                decisionHandler(.cancel)
            }
        }

        func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo,
                     completionHandler: @escaping @MainActor ([URL]?) -> Void) {
            guard frame.isMainFrame && parent.editor else { completionHandler(nil); return }
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.json]
            panel.allowsMultipleSelection = parameters.allowsMultipleSelection
            panel.directoryURL = MapRouteLibrary.routes
            completionHandler(panel.runModal() == .OK ? panel.urls : nil)
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                                   replyHandler: @escaping @MainActor (Any?, String?) -> Void) {
            guard message.frameInfo.isMainFrame, let document, message.webView === web, web?.url?.isFileURL == true,
                  web?.url?.path == document.path, let body = message.body as? [String:Any],
                  let method = body["method"] as? String, let args = body["args"] as? [Any] else {
                replyHandler(nil, "不支持的页面请求"); return
            }
            let path = args.first as? String ?? ""
            Task { @MainActor in
                do {
                    let result: Any
                    if parent.editor {
                        result = try editor(method, path: path, args: args)
                    } else {
                        result = try await repository(method, path: path, args: args)
                    }
                    replyHandler(result, nil)
                } catch {
                    replyHandler(nil, error.localizedDescription)
                    let alert = NSAlert(error: error)
                    if let window = web?.window { _ = await alert.beginSheetModal(for: window) }
                }
            }
        }

        private func editor(_ method: String, path: String, args: [Any]) throws -> Any {
            let model = parent.session.model
            if method == "ChangeMapName" {
                guard MapRouteScene(rawValue: path) != nil else { throw MapRouteError("未知地图") }
                parent.scene = path
                return true
            }
            if method == "RunPathing" {
                model.startRoute(try MapRoute(data: Data(path.utf8)))
                return true
            }
            let base = MapRouteLibrary.routes
            let file = try MapRouteLibrary.resolve(path, under: base)
            let fm = FileManager.default
            switch method {
            case "ListItems":
                try fm.createDirectory(at: base, withIntermediateDirectories: true)
                let items = try fm.contentsOfDirectory(at: file, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
                var rows: [[String:Any]] = []
                for item in items.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
                    let info = try item.resourceValues(forKeys: [.isDirectoryKey,.isSymbolicLinkKey,.fileSizeKey,.contentModificationDateKey])
                    guard info.isSymbolicLink != true, info.isDirectory == true || item.pathExtension.lowercased() == "json" else { continue }
                    let relative = String(item.path.dropFirst(base.resolvingSymlinksInPath().path.count + 1))
                    rows.append(["Name": item.lastPathComponent, "RelativePath": relative, "IsDirectory": info.isDirectory == true,
                                 "Size": info.fileSize ?? 0, "LastModified": (info.contentModificationDate ?? .now).ISO8601Format()])
                }
                return String(decoding: try JSONSerialization.data(withJSONObject: rows), as: UTF8.self)
            case "ReadFile" where file.pathExtension.lowercased() == "json":
                return String(decoding: try MapRouteLibrary.read(file).encoded(), as: UTF8.self)
            case "WriteFile" where file.pathExtension.lowercased() == "json":
                guard let content = args.dropFirst().first as? String else { throw MapRouteError("缺少路线内容") }
                try MapRouteLibrary.save(MapRoute(data: Data(content.utf8)), to: file)
                parent.session.refreshRoutes()
                return true
            case "FileExists": return fm.fileExists(atPath: file.path)
            case "DirectoryExists": return (try? file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            default: throw MapRouteError("仅支持读写任务目录中的路线 JSON。")
            }
        }

        private func repository(_ method: String, path: String, args: [Any]) async throws -> Any {
            switch method {
            case "GetRepoJson": return try await store.index()
            case "GetSubscribedScriptPaths": return String(decoding: try await JSONEncoder().encode(store.subscriptions()), as: UTF8.self)
            case "GetGuideStatus": return UserDefaults.standard.bool(forKey: "ScriptRepo.Guide")
            case "SetGuideStatus": UserDefaults.standard.set(args.first as? Bool ?? true, forKey: "ScriptRepo.Guide"); return true
            case "GetFile": return (try? await store.read(path)) ?? "404"
            case "UpdateSubscribed": try await store.clearUpdates(path); return true
            case "ClearUpdate": try await store.clearUpdates(""); return true
            case "ImportUri":
                let paths = try RouteRepositoryStore.paths(path)
                let alert = NSAlert()
                alert.messageText = "脚本订阅"
                alert.informativeText = "是否导入并覆盖以下脚本？\n" + paths.joined(separator: "\n")
                alert.addButton(withTitle: "确认导入")
                alert.addButton(withTitle: "关闭")
                guard alert.runModal() == .alertFirstButtonReturn else { return false }
                _ = try await store.install(paths)
                parent.session.refreshRoutes()
                return true
            default: throw MapRouteError("未知仓库操作")
            }
        }
    }
}
