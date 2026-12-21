import AppKit
import SwiftUI

/// Each auxiliary window owns its own popup coordinates and focus state.
@MainActor
final class MapRouteWindows: NSObject, NSWindowDelegate {
    enum Page: String {
        case settings = "地图追踪设置", repository = "脚本仓库", tools = "地图追踪开发者工具"
        case viewer = "地图", editor = "地图路径点编辑器", library = "Genshin Copilot Scripts | BetterGI 脚本本地中央仓库"
        var size: CGSize {
            switch self {
            case .settings: .init(width: 1120, height: 500)
            case .repository: .init(width: 410, height: 374)
            case .tools: .init(width: 320, height: 260)
            case .viewer: .init(width: 512, height: 512)
            case .editor: .init(width: 1366, height: 768)
            case .library: .init(width: 1280, height: 800)
            }
        }
    }

    private var windows: [Page: NSWindow] = [:]
    weak var session: WindowsUISession?

    /// 编辑器可能仍在载入，完成后按点击顺序交付，关闭时丢弃旧请求。
    private var pendingRoutes: [(String, String)] = []
    var openInEditor: ((String, String) -> Void)? {
        didSet {
            if let openInEditor {
                for (json, path) in pendingRoutes { openInEditor(json, path) }
            }
            pendingRoutes.removeAll()
        }
    }

    /// 传递规范化 JSON 和库内相对路径，保留网页编辑器的保存目录。
    func edit(_ route: MapRoute, in session: WindowsUISession) throws {
        guard !route.libraryPath.isEmpty else { throw MapRouteError("请先将路线导入任务目录") }
        let json = String(decoding: try route.encoded(), as: UTF8.self)
        let path = route.libraryPath.joined(separator: "/")
        show(.editor, in: session)
        if let openInEditor { openInEditor(json, path) }
        else { pendingRoutes.append((json, path)) }
    }

    func show(_ page: Page, in session: WindowsUISession) {
        self.session = session
        if let existing = windows[page] {
            if existing.isMiniaturized { existing.deminiaturize(nil) }
            existing.makeKeyAndOrderFront(nil)
            return
        }
        let screen = NSApp.keyWindow?.screen ?? NSScreen.main
        let bounds = screen?.visibleFrame ?? CGRect(origin: .zero, size: page.size)
        let maximized = page == .editor || (page == .library && (bounds.width <= 1600 || bounds.height <= 900))
        let rect = maximized ? bounds : CGRect(origin: .zero, size: page.size).intersection(CGRect(origin: .zero, size: bounds.size))
        let window = NSWindow(contentRect: rect, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = page.rawValue
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.isRestorable = false
        window.minSize = switch page {
        case .repository: NSSize(width: 400, height: 50)
        case .tools: page.size
        case .settings: NSSize(width: 1000, height: 420)
        case .viewer: NSSize(width: 300, height: 300)
        default: NSSize(width: 640, height: 380)
        }
        if page == .viewer { window.level = .floating }
        // 提前绑定自绘标题栏，让首次布局也能调整所属窗口。
        let bridge = FluentWindowBridge()
        bridge.attach(window)
        window.collectionBehavior.insert(.fullScreenPrimary)
        let host = NSHostingView(rootView: MapWindowContent(page: page, session: session, bridge: bridge))
        host.sizingOptions = []
        window.contentView = host
        windows[page] = window
        if maximized { window.setFrame(bounds, display: false) } else { window.center() }
        if page == .library { window.setFrameAutosaveName("MapLocalRepository") }
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              let page = windows.first(where: { $0.value === window })?.key else { return }
        window.makeFirstResponder(nil)
        windows[page] = nil
        window.contentView = nil
        if page == .settings {
            do { try session?.model.maps.saveOptions() } catch { session?.model.showMapError(error) }
        }
        if page == .editor { openInEditor = nil }
        if page == .editor, session?.model.maps.isRecording == true { session?.model.stopRouteRecording() }
        if page == .editor || page == .library { session?.refreshRoutes() }
    }
}

private struct MapWindowContent: View {
    let page: MapRouteWindows.Page
    let session: WindowsUISession
    let bridge: FluentWindowBridge
    @State private var repositoryHeight: CGFloat = 0
    @StateObject private var popup = FluentPopupCenter()
    @Environment(\.colorScheme) private var scheme
    @AppStorage("MapPathing.RecordMapName") private var scene = MapRouteScene.teyvat.rawValue

    var body: some View {
        let theme = FluentTheme(dark: scheme == .dark)
        VStack(spacing: 0) {
            FluentTitleBar(source: nil, bridge: bridge, displayTitle: page.rawValue)
            Group {
                switch page {
                case .tools:
                    VStack(alignment: .leading, spacing: 8) {
                        Text("(下方地图选择会影响路径录制所在的独立地图)").lineLimit(1).minimumScaleFactor(0.83)
                        Text("请选择地图：")
                        FluentComboBox(title: "地图", options: MapRouteScene.allCases.map(\.title),
                            selection: MapRouteScene(rawValue: scene)?.title ?? "", style: FluentButtonStyle(), popupCenter: popup) { title in
                            if let match = MapRouteScene.allCases.first(where: { $0.title == title }) { scene = match.rawValue }
                        }
                        Button("查看实时追踪地图") { session.routeWindows.show(.viewer, in: session) }
                        Button("录制编辑器") { session.routeWindows.show(.editor, in: session) }
                    }.padding(17)
                case .settings: PathingSettingsPanel(workspace: session.model.maps, theme: theme, popup: popup, scheme: session.model.gameControlScheme)
                case .repository: ScriptRepositoryPanel(session: session, theme: theme, popup: popup, close: bridge.close)
                case .viewer: MapLiveViewer(model: session.model, scene: MapRouteScene(rawValue: scene) ?? .teyvat)
                case .editor, .library: RouteWebPage(session: session, editor: page == .editor, scene: $scene)
                }
            }.frame(maxWidth: .infinity, maxHeight: page == .repository ? nil : .infinity, alignment: .topLeading)
        }
        // 对应原版 SizeToContent=Height，测量标题栏、页签、反馈及底部按钮的总高度。
        .fixedSize(horizontal: false, vertical: page == .repository)
        .onGeometryChange(for: CGFloat.self) { geometry in
            page == .repository ? ceil(geometry.size.height) : 0
        } action: { height in
            repositoryHeight = height
            fitRepository(height)
        }
        .onChange(of: bridge.isZoomed) { if !bridge.isZoomed { fitRepository(repositoryHeight) } }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .font(fluentFont()).foregroundStyle(theme.text)
        .buttonStyle(FluentButtonStyle()).toggleStyle(FluentToggleStyle())
        .background { FluentWindowMaterial() }
        .ignoresSafeArea(.container, edges: .top)
        .background { FluentPopupRootProbe(center: popup).allowsHitTesting(false) }
        .overlay(alignment: .topLeading) { FluentPopupHost(center: popup) }
        .onExitCommand { if popup.presentation != nil { popup.close() } else { bridge.close() } }
    }

    /// 保持窗口顶边稳定，切换页签时不移动标题栏，也不打断手动最大化。
    private func fitRepository(_ height: CGFloat) {
        guard page == .repository, height > 0, !bridge.isZoomed,
              let window = bridge.window, !window.styleMask.contains(.fullScreen) else { return }
        var frame = window.frame
        guard abs(frame.height - height) >= 1 else { return }
        frame.origin.y = frame.maxY - height
        frame.size.height = height
        if let screen = window.screen { frame.origin.y = max(frame.minY, screen.visibleFrame.minY) }
        window.setFrame(frame, display: true)
    }
}

private struct MapLiveViewer: View {
    let model: GameProbeModel
    let scene: MapRouteScene
    @State private var position: MapPlayerPosition?
    @State private var backdrop: MapRoutePlot.Backdrop?
    var body: some View {
        Canvas { context, size in
            guard let backdrop else { return }
            let x = position?.x ?? 512, y = position?.y ?? 512
            let center = CGPoint(x: size.width/2, y: size.height/2)
            let scale = min(size.width, size.height)/512
            func xy(_ x0: Double, _ y0: Double) -> CGPoint {
                CGPoint(x: center.x + (x - x0) * scale, y: center.y + (y - y0) * scale)
            }
            let start = xy(backdrop.left, backdrop.top)
            let end = xy(backdrop.right, backdrop.bottom)
            context.draw(Image(decorative: backdrop.image, scale: 1),
                         in: CGRect(origin: start, size: CGSize(width: end.x-start.x, height: end.y-start.y)))
            var last: CGPoint?
            let route = model.maps.runningRoute ?? model.maps.route
            if route.mapName == scene.rawValue {
                for point in route.points {
                    let p = xy(point.x, point.y)
                    if let last, point.type != "teleport" {
                        context.stroke(Path { $0.move(to: last); $0.addLine(to: p) }, with: .color(.orange), lineWidth: 1.5)
                    }
                    context.fill(Path(ellipseIn: CGRect(x:p.x-3,y:p.y-3,width:6,height:6)), with: .color(.red))
                    last = p
                }
            }
            if position != nil {
                context.fill(Path(ellipseIn: CGRect(x:center.x-4,y:center.y-4,width:8,height:8)), with: .color(.green))
            }
        }
        .overlay {
            if backdrop == nil { Text("当前地图缺少预览资源") }
            else if position == nil { Text("等待定位…").padding(8).background(.regularMaterial, in: Capsule()) }
        }
        .task(id: scene.rawValue + model.gameControlScheme.rawValue) {
            position = nil
            backdrop = await Task.detached { MapRoutePlot.Backdrop.load(scene) }.value
            while !Task.isCancelled {
                if model.gameControlScheme == .faritone, scene == .teyvat, let app = PlayCoverGame.running {
                    let stream = FaritoneRouteTelemetry()
                    do {
                        try await stream.start(expectedPID: app.processIdentifier)
                        while !Task.isCancelled && !app.isTerminated && model.gameControlScheme == .faritone {
                            position = try await stream.latest()?.position
                            try await Task.sleep(for: .milliseconds(100))
                        }
                    } catch { position = nil }
                    await stream.close()
                } else if model.gameControlScheme == .betterGI, let app = PlayCoverGame.running,
                          PlayCoverGame.isForeground(app), CGPreflightScreenCaptureAccess() {
                    let worker = MapRecognitionWorker(scene: scene, method: model.maps.route.matchingMethod)
                    do {
                        let game = try await MapGameSession(app: app)
                        while !Task.isCancelled && game.isFocused && model.gameControlScheme == .betterGI {
                            let image = try await game.capture()
                            guard !Task.isCancelled, model.gameControlScheme == .betterGI else { break }
                            position = try await worker.recognize(MapPlayerPosition?.self, command: .locate, image: image)
                            try await Task.sleep(for: .milliseconds(300))
                        }
                    } catch { position = nil }
                    await worker.close()
                } else {
                    position = model.maps.route.mapName == scene.rawValue ? model.maps.mapPosition : nil
                }
                try? await Task.sleep(for: .milliseconds(350))
            }
        }
    }
}
