/// 原版界面模板识别结果，供路线附属动作检查界面状态。
struct MapActionInterface: Decodable, Sendable {
    let main: MapScreenPoint?
    let menu: MapScreenPoint?
    let close: MapScreenPoint?
    let exitConfirm: MapScreenPoint?
    let enterGame: MapScreenPoint?
    let wonderland: MapScreenPoint?
    let confirm: MapScreenPoint?
    let backToTeyvat: MapScreenPoint?
    let partyChoose: MapScreenPoint?
    let partyList: MapScreenPoint?
    let partyListConfirm: MapScreenPoint?
    let partyApply: MapScreenPoint?
    let lowHealth: Bool
}
