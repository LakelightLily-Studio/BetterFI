import SwiftUI

/// 可用键盘和鼠标编辑选中的路径点及其顺序。
struct MapRoutePointList: View {
    @Bindable var workspace: MapWorkspace

    private var index: Int? { workspace.route.points.firstIndex { $0.id == workspace.selectedPoint } }

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                if !workspace.route.points.isEmpty {
                    Picker("编辑路径点", selection: $workspace.selectedPoint) {
                        Text("未选择").tag(nil as UUID?)
                        ForEach(Array(workspace.route.points.enumerated()), id: \.element.id) { row, point in
                            Text("\(row + 1) · \(point.type) · \(point.x.formatted(.number.precision(.fractionLength(1)))), \(point.y.formatted(.number.precision(.fractionLength(1))))")
                                .tag(Optional(point.id))
                        }
                    }
                }
                if let index {
                    MapRoutePointEditor(point: $workspace.route.points[index])
                    HStack {
                        Button("上移", systemImage: "arrow.up") { move(by: -1) }.disabled(index == 0)
                        Button("下移", systemImage: "arrow.down") { move(by: 1) }
                            .disabled(index + 1 == workspace.route.points.count)
                        Button("删除路径点", systemImage: "trash", action: remove)
                    }
                }
                Button("添加路径点", systemImage: "plus", action: add)
            }
            .padding(8)
        } label: {
            Text("路径点（\(workspace.route.points.count)）")
        }
    }

    private func add() {
        let point = workspace.route.points.last
        workspace.addPoint(x: point?.x ?? workspace.mapPosition?.x ?? 0,
                           y: point?.y ?? workspace.mapPosition?.y ?? 0)
    }

    private func move(by offset: Int) {
        guard let index, workspace.route.points.indices.contains(index + offset) else { return }
        workspace.route.points.swapAt(index, index + offset)
    }

    private func remove() {
        guard let index else { return }
        workspace.route.points.remove(at: index)
        workspace.selectedPoint = workspace.route.points.dropFirst(index).first?.id ?? workspace.route.points.last?.id
    }
}
