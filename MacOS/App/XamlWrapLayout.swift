import SwiftUI

/// WrapPanel 先按原版子控件的所需尺寸排版，到边界后再换行或换列。
struct XamlWrapLayout: Layout {
    var axis: Axis = .horizontal
    var itemWidth: CGFloat?
    var itemHeight: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arranged(proposal, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = arranged(ProposedViewSize(bounds.size), subviews)
        for (subview, frame) in zip(subviews, layout.frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }

    private func arranged(_ proposal: ProposedViewSize, _ subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        let horizontal = axis == .horizontal
        let limit = (horizontal ? proposal.width : proposal.height) ?? .infinity
        var primary: CGFloat = 0
        var cross: CGFloat = 0
        var line: CGFloat = 0
        var widest: CGFloat = 0
        var frames: [CGRect] = []
        for subview in subviews {
            let ideal = subview.sizeThatFits(ProposedViewSize(width: itemWidth, height: itemHeight))
            let width = itemWidth ?? ideal.width
            let height = itemHeight ?? ideal.height
            let advance = horizontal ? width : height
            let thickness = horizontal ? height : width
            if primary > 0 && primary + advance > limit {
                cross += line
                primary = 0
                line = 0
            }
            frames.append(CGRect(x: horizontal ? primary : cross, y: horizontal ? cross : primary,
                                 width: width, height: height))
            primary += advance
            line = max(line, thickness)
            widest = max(widest, primary)
        }
        return (horizontal ? CGSize(width: widest, height: cross + line) : CGSize(width: cross + line, height: widest),
                frames)
    }
}
