/// 地图名称沿用原版 JSON 中的标识。
enum MapRouteScene: String, CaseIterable, Identifiable {
    case teyvat = "Teyvat"
    case chasm = "TheChasm"
    case enkanomiya = "Enkanomiya"
    case bygoneEras = "SeaOfBygoneEras"
    case sacredMountain = "AncientSacredMountain"
    case templeOfSpace = "TempleOfSpace"
    case moonCanon = "MoonCanon"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .teyvat: "提瓦特大陆"
        case .chasm: "层岩巨渊"
        case .enkanomiya: "渊下宫"
        case .bygoneEras: "旧日之海"
        case .sacredMountain: "远古圣山"
        case .templeOfSpace: "空之神殿"
        case .moonCanon: "霜月"
        }
    }
}
