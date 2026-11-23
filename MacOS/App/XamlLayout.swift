import SwiftUI

/// 用原版 Grid 的固定、Auto、星号定义测量列宽、行高与跨行列控件。
struct XamlGridLayout: Layout {
    struct Track {
        var value: CGFloat = 1
        var kind: Kind = .star
        var minimum: CGFloat = 0
        var maximum: CGFloat = .infinity

        enum Kind { case fixed, auto, star }

        init(_ node: XamlElement? = nil, axis: Axis) {
            let dimension = axis == .horizontal ? "Width" : "Height"
            let specification = node?[dimension] ?? "*"
            minimum = node?["Min" + dimension].flatMap(Double.init).map { CGFloat($0) } ?? 0
            maximum = node?["Max" + dimension].flatMap(Double.init).map { CGFloat($0) } ?? .infinity
            if specification == "Auto" {
                kind = .auto
            } else if specification.hasSuffix("*") {
                value = CGFloat(Double(specification.dropLast()) ?? 1)
            } else if let points = Double(specification) {
                kind = .fixed
                value = CGFloat(points)
            }
        }
    }

    struct Cell {
        var column: Int
        var row: Int
        var columnSpan: Int
        var rowSpan: Int

        init(_ node: XamlElement) {
            column = max(0, Int(node["Grid.Column"] ?? "") ?? 0)
            row = max(0, Int(node["Grid.Row"] ?? "") ?? 0)
            columnSpan = max(1, Int(node["Grid.ColumnSpan"] ?? "") ?? 1)
            rowSpan = max(1, Int(node["Grid.RowSpan"] ?? "") ?? 1)
        }

        init(column: Int, row: Int) {
            self.column = column
            self.row = row
            columnSpan = 1
            rowSpan = 1
        }

        func range(_ axis: Axis, within count: Int) -> Range<Int> {
            let start = min(axis == .horizontal ? column : row, count - 1)
            let end = min(start + (axis == .horizontal ? columnSpan : rowSpan), count)
            return start..<end
        }
    }

    let columns: [Track]
    let rows: [Track]
    let cells: [Cell]
    var horizontalSplits: [Int: CGFloat] = [:]
    var verticalSplits: [Int: CGFloat] = [:]

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let (widths, heights) = measures(proposal, subviews)
        return CGSize(width: widths.reduce(0, +), height: heights.reduce(0, +))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (widths, heights) = measures(ProposedViewSize(bounds.size), subviews)
        for index in subviews.indices {
            let cell = cells[index]
            let horizontal = cell.range(.horizontal, within: widths.count)
            let vertical = cell.range(.vertical, within: heights.count)
            let size = ProposedViewSize(width: widths[horizontal].reduce(0, +), height: heights[vertical].reduce(0, +))
            let origin = CGPoint(x: bounds.minX + widths.prefix(horizontal.lowerBound).reduce(0, +),
                                 y: bounds.minY + heights.prefix(vertical.lowerBound).reduce(0, +))
            subviews[index].place(at: origin, anchor: .topLeading, proposal: size)
        }
    }

    private func measures(_ proposal: ProposedViewSize, _ subviews: Subviews) -> ([CGFloat], [CGFloat]) {
        let columnsMeasured = measure(columns, axis: .horizontal, available: proposal.width, subviews: subviews) { index in
            subviews[index].sizeThatFits(.unspecified).width
        }
        let widths = resize(columnsMeasured, tracks: columns, offsets: horizontalSplits)
        let rowsMeasured = measure(rows, axis: .vertical, available: proposal.height, subviews: subviews) { index in
            let width = widths[cells[index].range(.horizontal, within: widths.count)].reduce(0, +)
            return subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil)).height
        }
        return (widths, resize(rowsMeasured, tracks: rows, offsets: verticalSplits))
    }

    private func resize(_ widths: [CGFloat], tracks: [Track], offsets: [Int: CGFloat]) -> [CGFloat] {
        var sizes = widths
        for splitter in offsets.keys.sorted() where splitter > 0 && splitter < tracks.count - 1 {
            let before = splitter - 1
            let after = splitter + 1
            let lower = Swift.max(tracks[before].minimum - sizes[before], sizes[after] - tracks[after].maximum)
            let upper = Swift.min(tracks[before].maximum - sizes[before], sizes[after] - tracks[after].minimum)
            let delta = Swift.min(upper, Swift.max(lower, offsets[splitter] ?? 0))
            sizes[before] += delta
            sizes[after] -= delta
        }
        return sizes
    }

    private func measure(_ tracks: [Track], axis: Axis, available: CGFloat?, subviews: Subviews,
                         natural: (Int) -> CGFloat) -> [CGFloat] {
        let span = available.flatMap { $0.isFinite ? max(0, $0) : nil }
        var result = tracks.map { track in
            min(track.maximum, max(track.minimum, track.kind == .fixed ? track.value : 0))
        }
        let intrinsic = tracks.indices.filter { tracks[$0].kind == .auto || (tracks[$0].kind == .star && span == nil) }
        if !intrinsic.isEmpty {
            for index in subviews.indices {
                let range = cells[index].range(axis, within: tracks.count)
                let flexible = intrinsic.filter(range.contains)
                guard !flexible.isEmpty,
                      span == nil || !range.contains(where: { tracks[$0].kind == .star }) else { continue }
                let extra = max(0, natural(index) - result[range].reduce(0, +)) / CGFloat(flexible.count)
                for track in flexible { result[track] = min(tracks[track].maximum, result[track] + extra) }
            }
        }
        if let span {
            var flexible = tracks.indices.filter { tracks[$0].kind == .star && tracks[$0].value > 0 }
            var remaining = max(0, span - result.reduce(0, +))
            while !flexible.isEmpty && remaining > 0.01 {
                let total = flexible.reduce(CGFloat.zero) { $0 + tracks[$1].value }
                var allocated: CGFloat = 0
                for track in flexible {
                    let increment = min(tracks[track].maximum - result[track], remaining * tracks[track].value / total)
                    result[track] += increment
                    allocated += increment
                }
                remaining -= allocated
                flexible.removeAll { result[$0] >= tracks[$0].maximum }
                if allocated < 0.01 { break }
            }
        }
        return result
    }
}
