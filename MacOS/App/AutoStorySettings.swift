import Foundation
import Observation

/// 自动剧情的本地配置及原版邀约分支、选项规则。
@MainActor
@Observable
final class AutoStorySettings {
    enum Key: String {
        case enabled = "Enabled"
        case quick = "QuicklySkipConversationsEnabled"
        case custom = "CustomPriorityOptionsEnabled"
        case priorities = "CustomPriorityOptions"
        case choice = "ClickChatOption"
        case optionDelay = "AfterChooseOptionSleepDelay"
        case waitForVoice = "AutoWaitDialogueOptionVoiceEnabled"
        case diagnostics = "DialogueOptionVoiceVadDiagnosticEnabled"
        case voiceTimeout = "DialogueOptionVoiceMaxWaitSeconds"
        case confirmDelay = "BeforeClickConfirmDelay"
        case submit = "SubmitGoodsEnabled"
        case closePopups = "ClosePopupPagedEnabled"
        case daily = "AutoGetDailyRewardsEnabled"
        case expedition = "AutoReExploreEnabled"
        case hangout = "AutoHangoutEventEnabled"
        case hangoutSkip = "AutoHangoutPressSkipEnabled"
        case character = "AutoHangoutCharacterChoose"
        case ending = "AutoHangoutEndChoose"
        case hangoutDelay = "AutoHangoutChooseOptionSleepDelay"

        init?(binding: String?) {
            let prefix = "Config.AutoSkipConfig."
            if binding == "HangoutCharacter" { self = .character; return }
            guard let binding, binding.hasPrefix(prefix) else { return nil }
            self.init(rawValue: String(binding.dropFirst(prefix.count)))
        }
    }

    /// P1 暂留后台能力及画中画来源，禁用这些设置所在的整行。
    static let deferredBindings: Set<String> = [
        "Config.AutoSkipConfig.RunBackgroundEnabled",
        "Config.AutoSkipConfig.BringGameToFrontAfterBackgroundDialogEnabled",
        "Config.AutoSkipConfig.PictureInPictureEnabled",
        "Config.AutoSkipConfig.PictureInPictureSourceType"
    ]

    enum Choice: String, CaseIterable {
        case first = "优先选择第一个选项"
        case random = "随机选择选项"
        case last = "优先选择最后一个选项"
        case manual = "不选择选项"
    }

    private static let storageKey = "AutoStorySettings"
    private static let defaults: [Key: String] = [
        .enabled: "true", .quick: "true", .submit: "true", .closePopups: "true",
        .daily: "true", .expedition: "true", .hangoutSkip: "true", .choice: Choice.first.rawValue,
        .optionDelay: "0", .voiceTimeout: "30", .confirmDelay: "0", .hangoutDelay: "0"
    ]
    private var values = UserDefaults.standard.dictionary(forKey: storageKey) as? [String: String] ?? [:]

    let catalog = AutoStoryRules()
    var choice: Choice { Choice(rawValue: self[.choice]) ?? .first }
    var endings: [String] { catalog.endings(for: self[.character]) }

    init() {
        // 旧配置可能保留了已移除的结局。让下拉框和运行逻辑使用同一个有效分支。
        if !endings.contains(self[.ending]) { self[.ending] = endings.first ?? "" }
    }
    var customRules: [String] {
        guard enabled(.custom) else { return [] }
        return self[.priorities].split(whereSeparator: { "\r\n;；".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    subscript(_ key: Key) -> String {
        get { values[key.rawValue] ?? Self.defaults[key] ?? "" }
        set {
            guard self[key] != newValue else { return }
            values[key.rawValue] = newValue
            if key == .character, !endings.contains(self[.ending]) {
                values[Key.ending.rawValue] = endings.first ?? ""
            }
            UserDefaults.standard.set(values, forKey: Self.storageKey)
        }
    }

    func enabled(_ key: Key) -> Bool { self[key] == "true" }
    func duration(_ key: Key) -> Duration {
        let value = Int(self[key]) ?? Int(Self.defaults[key] ?? "") ?? 0
        return key == .voiceTimeout ? .seconds(min(max(value, 0), 600))
            : .milliseconds(min(max(value, 0), Int(Int32.max)))
    }
}

/// 从随应用打包的原版数据读取邀约与对话关键词。
struct AutoStoryRules {
    private let hangouts: [String: [String: [String]]] = Self.load("hangout", fallback: [:])
    let select: [String] = Self.load("select_options", fallback: [])
    let pause: [String] = Self.load("pause_options", fallback: [])
    let defaultPause: [String] = Self.load("default_pause_options", fallback: [])

    var characters: [String] { hangouts.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
    func endings(for character: String) -> [String] {
        hangouts[character]?.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending } ?? []
    }
    func keywords(character: String, ending: String) -> [String] { hangouts[character]?[ending] ?? [] }

    private static func load<T: Decodable>(_ name: String, fallback: T) -> T {
        guard let url = Bundle.main.resourceURL?.appending(path: "AutoStory/\(name).json"),
              var content = try? String(contentsOf: url, encoding: .utf8) else { return fallback }
        // 原版关键词文件允许整行注释和尾随逗号。
        if name != "hangout" {
            content = content.components(separatedBy: .newlines)
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
                .replacingOccurrences(of: ",\\s*]", with: "]", options: .regularExpression)
        }
        return (try? JSONDecoder().decode(T.self, from: Data(content.utf8))) ?? fallback
    }
}
