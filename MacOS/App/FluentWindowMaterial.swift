import AppKit
import SwiftUI

/// 标题栏和侧栏采样窗口后方，内容材质再从窗口内合成，继承底层的系统壁纸色调。
struct FluentWindowMaterial: View {
    enum Role { case chrome, content }

    var role: Role = .chrome

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Group {
            if reduceTransparency || contrast == .increased {
                Color(nsColor: role == .chrome ? .windowBackgroundColor : .controlBackgroundColor)
            } else {
                FluentVisualEffect(role: role)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 使用公开的 AppKit 材质，随窗口状态、系统外观和桌面背景重绘。
private struct FluentVisualEffect: NSViewRepresentable {
    let role: FluentWindowMaterial.Role

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = role == .chrome ? .sidebar : .contentBackground
        view.blendingMode = role == .chrome ? .behindWindow : .withinWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}
