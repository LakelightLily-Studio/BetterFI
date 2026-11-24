import SwiftUI

/// 单个 XAML 控件的边距、尺寸和对齐。支持原版用于分隔线的负边距。
struct XamlBoxLayout: Layout {
    var margin = EdgeInsets()
    var width: CGFloat?
    var height: CGFloat?
    var minWidth: CGFloat = 0
    var minHeight: CGFloat = 0
    var maxWidth: CGFloat = .infinity
    var maxHeight: CGFloat = .infinity
    var horizontal: String = "Stretch"
    var vertical: String = "Stretch"

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let available = offered(proposal)
        let measured = measure(child, available)
        let size = fitted(measured, available)
        return CGSize(width: max(0, size.width + margin.leading + margin.trailing),
                      height: max(0, size.height + margin.top + margin.bottom))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        let cellWidth = proposal.width.map { $0.isFinite ? max($0, bounds.width) : bounds.width } ?? bounds.width
        let cellHeight = proposal.height.map { $0.isFinite ? max($0, bounds.height) : bounds.height } ?? bounds.height
        let available = offered(ProposedViewSize(width: cellWidth, height: cellHeight))
        let size = fitted(measure(child, available), available)
        let x = max(0, cellWidth - margin.leading - margin.trailing - size.width)
        let y = max(0, cellHeight - margin.top - margin.bottom - size.height)
        let centerX = horizontal == "Center" || (horizontal == "Stretch" && width != nil)
        let centerY = vertical == "Center" || (vertical == "Stretch" && height != nil)
        let origin = CGPoint(x: bounds.minX + margin.leading + (horizontal == "Right" ? x : centerX ? x / 2 : 0),
                             y: bounds.minY + margin.top + (vertical == "Bottom" ? y : centerY ? y / 2 : 0))
        child.place(at: origin, anchor: .topLeading, proposal: ProposedViewSize(size))
    }

    /// WPF 的 Center、Right、Bottom 先算元素所需尺寸，再放进父级给的空间。
    private func measure(_ child: LayoutSubview, _ available: ProposedViewSize) -> CGSize {
        let fillsWidth = width != nil || (horizontal == "Stretch" && available.width != nil)
        let fillsHeight = height != nil || (vertical == "Stretch" && available.height != nil)
        if fillsWidth && fillsHeight { return .zero }

        let intrinsicWidth = width == nil && (horizontal == "Center" || horizontal == "Right")
        let intrinsicHeight = height == nil && vertical != "Stretch"
        let measurement = ProposedViewSize(width: intrinsicWidth ? nil : available.width,
                                           height: intrinsicHeight ? nil : available.height)
        let ideal = child.sizeThatFits(measurement)
        let limit = min(available.width ?? .infinity, maxWidth)
        if intrinsicWidth && ideal.width > limit {
            return child.sizeThatFits(ProposedViewSize(width: limit, height: measurement.height))
        }
        return ideal
    }

    private func offered(_ proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: width ?? proposal.width.flatMap { $0.isFinite ? min(maxWidth, max(0, $0 - margin.leading - margin.trailing)) : nil },
                         height: height ?? proposal.height.flatMap { $0.isFinite ? min(maxHeight, max(0, $0 - margin.top - margin.bottom)) : nil })
    }

    private func fitted(_ measured: CGSize, _ available: ProposedViewSize) -> CGSize {
        let naturalWidth = horizontal == "Stretch" ? available.width ?? measured.width : measured.width
        let naturalHeight = vertical == "Stretch" ? available.height ?? measured.height : measured.height
        return CGSize(width: min(maxWidth, max(minWidth, width ?? naturalWidth)),
                      height: min(maxHeight, max(minHeight, height ?? naturalHeight)))
    }
}
