import SwiftUI

/// 以原版点位类型、移动方式和动作字段编辑当前路径点。
struct MapRoutePointEditor: View {
    @Binding var point: MapRoutePoint

    private let pointTypes = [("path", "途径点"), ("target", "目标点"), ("teleport", "传送点"), ("orientation", "方位点")]
    private let moveModes = [("walk", "步行"), ("run", "奔跑"), ("dash", "持续冲刺"), ("climb", "攀爬"),
                             ("fly", "飞行"), ("jump", "跳跃"), ("swim", "游泳")]

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
            GridRow {
                TextField("X 坐标", value: $point.x, format: .number.precision(.fractionLength(0...6)))
                    .modifier(FluentFieldStyle())
                TextField("Y 坐标", value: $point.y, format: .number.precision(.fractionLength(0...6)))
                    .modifier(FluentFieldStyle())
            }
            GridRow {
                Picker("点位类型", selection: $point.type) {
                    if !pointTypes.contains(where: { $0.0 == point.type }) { Text(point.type).tag(point.type) }
                    ForEach(pointTypes, id: \.0) { code, title in Text(title).tag(code) }
                }
                Picker("移动方式", selection: $point.moveMode) {
                    if !moveModes.contains(where: { $0.0 == point.moveMode }) { Text(point.moveMode).tag(point.moveMode) }
                    ForEach(moveModes, id: \.0) { code, title in Text(title).tag(code) }
                }
            }
            if point.isGroundTravel && ["path","target"].contains(point.type) && point.action.isEmpty {
                GridRow {
                    Text("单种物品采集数量")
                    TextField("留空则按坐标停稳", text: Binding(get: { point.pickupCountText },
                                                           set: { point.pickupCountText = $0 }))
                        .modifier(FluentFieldStyle())
                }
            }
            GridRow {
                Picker("动作", selection: $point.action) {
                    if !MapRouteActions.supported.contains(where: { $0.code == point.action }) { Text(point.action).tag(point.action) }
                    ForEach(MapRouteActions.supported, id: \.code) { entry in Text(entry.title).tag(entry.code) }
                }
                TextField("动作参数", text: $point.actionParameters)
                    .modifier(FluentFieldStyle())
            }
        }
    }
}
