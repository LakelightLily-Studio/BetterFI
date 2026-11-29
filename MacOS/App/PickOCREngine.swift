/// 自动拾取的名称识别方式，也是识别进程请求中的选项。
enum PickOCREngine: String, CaseIterable, Sendable {
    case automatic, yap, paddle

    var label: String {
        switch self {
        case .automatic: "自动切换"
        case .yap: "Yap"
        case .paddle: "Paddle"
        }
    }

    /// 区域识别请求的高四位，需与识别进程的 PickOcrEngine 对应。
    var requestFlags: Int {
        switch self {
        case .automatic: 0
        case .yap: 0x10
        case .paddle: 0x20
        }
    }
}
