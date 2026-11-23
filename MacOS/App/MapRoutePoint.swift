import Foundation

/// 一个路线点的坐标使用原版游戏坐标系，编辑器的标识与文件中的 id 独立。
struct MapRoutePoint: Identifiable, Sendable {
    let id = UUID()
    private(set) var fields: [String: MapRouteValue]

    init(fields: [String: MapRouteValue]) {
        self.fields = fields
    }

    init(x: Double, y: Double, type: String = "path") {
        fields = ["x": .number(x), "y": .number(y), "type": .string(type), "move_mode": .string("walk")]
    }

    var x: Double {
        get { fields["x"]?.number ?? .nan }
        set { fields["x"] = .number(newValue) }
    }

    var y: Double {
        get { fields["y"]?.number ?? .nan }
        set { fields["y"] = .number(newValue) }
    }

    var type: String {
        get { fields["type"]?.string ?? "path" }
        set { fields["type"] = .string(newValue) }
    }

    var moveMode: String {
        get { fields["move_mode"]?.string ?? "walk" }
        set { fields["move_mode"] = .string(newValue) }
    }

    var action: String {
        get { fields["action"]?.string ?? "" }
        set { fields["action"] = .string(newValue) }
    }

    var actionParameters: String {
        get { fields["action_params"]?.string ?? "" }
        set { fields["action_params"] = .string(newValue) }
    }
}
