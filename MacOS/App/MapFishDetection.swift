/// 原版鱼群检测与 RodNet 抛竿建议。
struct MapFishDetection: Decodable, Sendable {
    let fish: [Fish]
    let hasRod: Bool

    struct Fish: Decodable, Sendable {
        let chineseName: String
        let bait: String?
        let confidence: Double
        let x: Double
        let y: Double
        let aim: Aim?
    }

    struct Aim: Decodable, Sendable {
        let state: Int
        let dx: Double
        let dy: Double
    }
}
