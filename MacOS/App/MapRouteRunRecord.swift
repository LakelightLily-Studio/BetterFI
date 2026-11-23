import Foundation

/// 保存一次路线成功或失败结果。只有成功记录参与同账号的路线冷却。
struct MapRouteRunRecord: Codable, Identifiable, Sendable {
    var id = UUID()
    let fingerprint: String
    let route: String
    let account: String
    let endedAt: Date
    let succeeded: Bool
    let detail: String
}
