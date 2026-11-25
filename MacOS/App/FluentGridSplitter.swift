import AppKit
import SwiftUI

/// 纵横分隔条修改相邻两个网格轨道，同时保留布局定义中的最小尺寸。
struct FluentGridSplitter<Content: View>: View {
    let axis: Axis
    let movement: Binding<CGFloat>
    var showsIndicator = true
    @ViewBuilder var content: Content
    @State private var start: CGFloat?
    @State private var hovered = false

    var body: some View {
        Group {
            if showsIndicator {
                content
            } else {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .contentShape(Rectangle())
        .onHover { over in
            hovered = over
            if over {
                (axis == .horizontal ? NSCursor.resizeLeftRight : .resizeUpDown).set()
            } else {
                NSCursor.arrow.set()
            }
        }
        .onDisappear { if hovered { NSCursor.arrow.set() } }
        .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { change in
                if start == nil { start = movement.wrappedValue }
                let distance = axis == .horizontal ? change.translation.width : change.translation.height
                movement.wrappedValue = (start ?? 0) + distance
            }
            .onEnded { _ in start = nil })
        .accessibilityLabel("调整分栏大小")
        .accessibilityAdjustableAction { direction in
            if direction == .increment { movement.wrappedValue += 12 }
            if direction == .decrement { movement.wrappedValue -= 12 }
        }
    }
}
