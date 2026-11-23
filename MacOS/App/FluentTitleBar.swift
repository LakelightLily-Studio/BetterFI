import AppKit
import SwiftUI

/// 将原版 TitleBar 的操作顺序、按钮尺寸和标题字体绘制到 macOS 窗口。
struct FluentTitleBar: View {
    static var applicationTitle: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "BetterGIWindowsVersion") as? String
        return ["BetterGI", "更好的原神", version].compactMap { $0 }.joined(separator: " · ")
    }

    let source: XamlElement?
    let bridge: FluentWindowBridge
    var command: (String) -> (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            HStack(spacing: 8) {
                if let icon = Bundle.main.url(forResource: "logo", withExtension: "png", subdirectory: "WindowsUI/Images"),
                   let image = NSImage(contentsOf: icon) {
                    Image(nsImage: image).resizable().scaledToFit().frame(width: 16, height: 16)
                        .accessibilityHidden(true)
                }
                Text(Self.applicationTitle).font(fluentFont(12)).lineLimit(1)
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 16)
            .frame(maxHeight: .infinity)
            .background { FluentWindowDragRegion(bridge: bridge) }
            .allowsHitTesting(true)

            if let buttons = source?.property("TrailingContent")?.content.first?.content {
                ForEach(buttons.filter { $0.name == "Button" }, id: \.id) { button in
                    let icon = XamlElement.markup(button["Icon"])?.value ?? ""
                    let tooltip = XamlElement.display(button["ToolTip"]) ?? ""
                    if let action = XamlElement.binding(button["Command"]) {
                        chromeButton(icon, tooltip, width: CGFloat(Double(button["Width"] ?? "") ?? 40),
                                     height: CGFloat(Double(button["Height"] ?? "") ?? 32), action: command(action))
                    }
                }
            }

            captionButton(.minimize, "最小化") { bridge.window?.miniaturize(nil) }
            captionButton(bridge.isZoomed ? .restore : .maximize, bridge.isZoomed ? "还原" : "最大化",
                          action: bridge.toggleZoom)
            captionButton(.close, "关闭") { bridge.window?.performClose(nil) }
        }
        .frame(height: CGFloat(Double(source?["Height"] ?? "") ?? 48))
    }

    private func chromeButton(_ icon: String, _ title: String, width: CGFloat, height: CGFloat,
                              action: (() -> Void)?) -> some View {
        Button { action?() } label: { FluentIcon(symbol: icon, size: 16).frame(width: width, height: height) }
            .buttonStyle(FluentButtonStyle(appearance: .chrome))
            .accessibilityLabel(title)
            .help(title)
    }

    private func captionButton(_ glyph: CaptionGlyph, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { glyph.stroke(lineWidth: 1).frame(width: 10, height: 10).frame(width: 44, height: 30) }
            .buttonStyle(FluentButtonStyle(appearance: glyph == .close ? .close : .chrome))
            .accessibilityLabel(title)
            .help(title)
    }

    private enum CaptionGlyph: Shape {
        case minimize, maximize, restore, close

        func path(in rect: CGRect) -> Path {
            Path { path in
                switch self {
                case .minimize:
                    path.move(to: CGPoint(x: 0, y: 5))
                    path.addLine(to: CGPoint(x: 10, y: 5))
                case .maximize:
                    path.addRect(rect.insetBy(dx: 0.5, dy: 0.5))
                case .restore:
                    path.addRect(CGRect(x: 0.5, y: 2.5, width: 7, height: 7))
                    path.move(to: CGPoint(x: 2.5, y: 2.5))
                    path.addLines([CGPoint(x: 2.5, y: 0.5), CGPoint(x: 9.5, y: 0.5),
                                   CGPoint(x: 9.5, y: 7.5), CGPoint(x: 7.5, y: 7.5)])
                case .close:
                    path.move(to: CGPoint(x: 0, y: 0))
                    path.addLine(to: CGPoint(x: 10, y: 10))
                    path.move(to: CGPoint(x: 10, y: 0))
                    path.addLine(to: CGPoint(x: 0, y: 10))
                }
            }
        }
    }
}
