import AppKit
import SwiftUI

/// 标题栏与侧栏共用系统侧栏材质，由 AppKit 根据窗口状态和系统外观绘制。
struct FluentWindowMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}
