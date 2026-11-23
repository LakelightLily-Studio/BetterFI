import SwiftUI

/// StackPanel 在堆叠轴上按内容测量，在交叉轴上使用父级空间。
struct XamlStackLayout: Layout {
    let axis: Axis

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(childProposal(proposal)) }
        if axis == .horizontal {
            return CGSize(width: sizes.reduce(0) { $0 + $1.width }, height: sizes.map(\.height).max() ?? 0)
        }
        return CGSize(width: sizes.map(\.width).max() ?? 0, height: sizes.reduce(0) { $0 + $1.height })
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let available = childProposal(ProposedViewSize(bounds.size))
        var origin = bounds.origin
        for view in subviews {
            let size = view.sizeThatFits(available)
            let fitted = axis == .horizontal
                ? ProposedViewSize(width: size.width, height: available.height)
                : ProposedViewSize(width: available.width, height: size.height)
            view.place(at: origin, anchor: .topLeading, proposal: fitted)
            if axis == .horizontal { origin.x += size.width } else { origin.y += size.height }
        }
    }

    private func childProposal(_ proposal: ProposedViewSize) -> ProposedViewSize {
        axis == .horizontal ? ProposedViewSize(width: nil, height: proposal.height)
            : ProposedViewSize(width: proposal.width, height: nil)
    }
}
