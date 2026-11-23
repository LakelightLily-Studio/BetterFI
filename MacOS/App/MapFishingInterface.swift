/// 钓鱼界面的鱼饵、上钩和拉条识别结果。
struct MapFishingInterface: Decodable, Sendable {
    let exit: MapScreenPoint?
    let bait: MapScreenPoint?
    let wait: MapScreenPoint?
    let lift: MapScreenPoint?
    let confirm: MapScreenPoint?
    let baitCards: [MapScreenPoint]
    let reel: Bool?
}
