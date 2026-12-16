import Foundation

/// 读取原版文本策略目录并按当前队伍匹配，保留用户文件、子目录和内置示例的优先级。
enum CombatStrategyLibrary {
    static let automatic = "根据队伍自动选择"
    static let autoCombo = "自动连招（实验）"
    static let directory = BetterFIPaths.applicationSupport.appending(path: "AutoFight", directoryHint: .isDirectory)
    static let recordingsDirectory = BetterFIPaths.applicationSupport.appending(path: "KeyMouseScript", directoryHint: .isDirectory)
    private static var bundled: URL? { Bundle.main.resourceURL?.appending(path: "CombatStrategies", directoryHint: .isDirectory) }

    static func isAutomatic(_ reference: String) -> Bool {
        reference == automatic || reference.hasPrefix("auto:")
    }

    struct Strategy: Sendable {
        let title: String
        let commands: [MapCombatCommands.Command]
        let conditional: ConditionalCombatStrategy?
        let recording: Bool
        let combo: AutoComboPlan?

        init(title: String, commands: [MapCombatCommands.Command], conditional: ConditionalCombatStrategy? = nil,
             recording: Bool = false, combo: AutoComboPlan? = nil) {
            self.title = title
            self.commands = commands
            self.conditional = conditional
            self.recording = recording
            self.combo = combo
        }

        var names: Set<String> {
            Set(commands.compactMap {
                guard case .avatar(let name) = $0.target else { return nil }
                return name
            })
        }
    }

    struct Entry: Identifiable {
        let reference: String
        let title: String
        var id: String { reference }
    }

    static func entries() -> [Entry] {
        let files = catalog()
        let scopes = Set(files.keys.filter { $0.lowercased().hasSuffix(".txt") }.flatMap { name in
            let components = name.split(separator: "/").dropLast()
            return components.indices.map { components[...$0].joined(separator: "/") }
        })
        return [Entry(reference: automatic, title: "按队伍匹配"), Entry(reference: autoCombo, title: autoCombo)]
            + scopes.sorted().map { Entry(reference: "auto:" + $0, title: "按队伍匹配 · " + $0) }
            + files.keys.sorted().map { key in
                let path = (key as NSString).deletingPathExtension
                let title = key.hasPrefix("keymouse:") ? "键鼠录制 · " + path.dropFirst(9) : path
                return Entry(reference: key, title: title)
            }
    }

    /// 按原版规则先比匹配人数，再优先涉及角色较少的文件。同分保留目录排序的首项。
    static func select(_ strategies: [Strategy], for party: Set<String>) throws -> Strategy {
        let scores = strategies.map { party.intersection($0.names).count }
        guard let first = strategies.indices.filter({ scores[$0] > 0 }).max(by: { lhs, rhs in
            if scores[lhs] != scores[rhs] { return scores[lhs] < scores[rhs] }
            return strategies[lhs].names.count > strategies[rhs].names.count
        }) else {
            throw MapRouteError("没有找到与当前队伍匹配的文本战斗策略。")
        }
        return strategies[first]
    }

    static func candidates(for reference: String, combo: AutoComboPlan? = nil) throws -> [Strategy] {
        if reference == autoCombo {
            guard let combo else { throw MapRouteError("尚未构建行为树。请先在「自动连招（实验）」卡片启动建树。") }
            return [Strategy(title: autoCombo, commands: [], combo: combo)]
        }
        let files = catalog()
        let key = reference.replacingOccurrences(of: "\\", with: "/")
        if key == automatic || key.hasPrefix("auto:") {
            let scope = key == automatic ? "" : String(key.dropFirst(5)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let candidates = files.keys.sorted().filter {
                $0.lowercased().hasSuffix(".txt") && (scope.isEmpty || $0.hasPrefix(scope + "/"))
            }.compactMap { name in
                files[name].flatMap { try? load($0) }
            }
            guard !candidates.isEmpty else { throw MapRouteError("指定位置没有可用的文本战斗策略。") }
            return candidates
        }
        if key.hasPrefix("/") { return [try load(URL(fileURLWithPath: key))] }
        guard let file = files[key] ?? files[key + ".json"] ?? files[key + ".txt"] else {
            throw MapRouteError("找不到战斗策略「\(reference)」。")
        }
        return [try load(file)]
    }

    private static func load(_ file: URL) throws -> Strategy {
        if file.pathExtension.lowercased() == "json" {
            let title = file.deletingPathExtension().lastPathComponent
            let data = try Data(contentsOf: file)
            let decoder = JSONDecoder()
            decoder.allowsJSON5 = true
            if (try decoder.decode(StrategyKind.self, from: data)).isRecording {
                let recording = try decoder.decode(CombatRecording.self, from: data)
                return Strategy(title: recording.info?.name.flatMap { $0.isEmpty ? nil : $0 } ?? title,
                                commands: try recording.commands(), recording: true)
            }
            let conditional = try ConditionalCombatStrategy(data: data, fallbackTitle: title)
            return Strategy(title: conditional.title, commands: [], conditional: conditional)
        }
        guard file.pathExtension.lowercased() == "txt" else { throw MapRouteError("请选择文本战斗策略。") }
        return Strategy(title: file.deletingPathExtension().lastPathComponent,
                        commands: try normalized(MapCombatCommands.parse(String(contentsOf: file, encoding: .utf8))))
    }

    private struct StrategyKind: Decodable {
        let isRecording: Bool

        private enum CodingKeys: String, CodingKey { case macroEvents }

        init(from decoder: Decoder) throws {
            isRecording = try decoder.container(keyedBy: CodingKeys.self).contains(.macroEvents)
        }
    }

    static func normalized(_ commands: [MapCombatCommands.Command]) throws -> [MapCombatCommands.Command] {
        try commands.map { command in
            guard case .avatar(let name) = command.target else { return command }
            guard let avatar = avatar(named: name) else { throw MapRouteError("未知战斗角色「\(name)」。") }
            return .init(target: .avatar(avatar.name), action: command.action, rounds: command.rounds)
        }
    }

    struct Avatar: Decodable, Sendable {
        let name: String
        let nameEn: String
        let alias: [String]?
        let skillCD: Double?
        let skillHoldCD: Double?
        let elementalType: String?
        let normalAttack: Bool?
        let elementalSkill: Bool?
    }

    static func avatar(named name: String) -> Avatar? {
        avatarsByName[name.lowercased()]
    }

    static func avatar(recognizedName text: String) -> Avatar? {
        let simplified = text.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? text
        let key = hudName(simplified)
        if let avatar = avatarsByHUDName[key] { return avatar }
        // 原版角色表用部分英文名作别名，例如琴的模型名称 Qin 与游戏名称 Jean 不同。
        guard key.count >= 3, key.allSatisfy(\.isASCII),
              let alternate = avatarsByName[key], alternate.nameEn != "Unknown" else { return nil }
        return alternate
    }

    private static func hudName(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber }
    }

    private static let avatarsByHUDName: [String: Avatar] = {
        var names: [String: Avatar] = [:]
        for avatar in avatarsByName.values where avatar.nameEn != "Unknown" {
            names[hudName(avatar.name)] = avatar
            names[hudName(avatar.nameEn)] = avatar
        }
        return names
    }()

    static var routeAvatarNames: [String] { Set(avatarsByName.values.map(\.name)).sorted() }

    private static let avatarsByName: [String: Avatar] = {
        guard let file = Bundle.main.resourceURL?.appending(path: "SkillCooldown/combat_avatar.json"),
              let data = try? Data(contentsOf: file),
              let avatars = try? JSONDecoder().decode([Avatar].self, from: data) else { return [:] }
        var names: [String: Avatar] = [:]
        for avatar in avatars {
            for key in [avatar.name, avatar.nameEn] + (avatar.alias ?? []) {
                names[key.lowercased()] = avatar
            }
        }
        return names
    }()

    private static func catalog() -> [String: URL] {
        var files: [String: URL] = [:]
        for root in [bundled, directory, recordingsDirectory].compactMap({ $0 }) {
            let base = root.path(percentEncoded: false)
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
            guard let children = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                                               options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let file as URL in children {
                guard ["txt", "json"].contains(file.pathExtension.lowercased()),
                      let attributes = try? file.resourceValues(forKeys: keys), attributes.isRegularFile == true,
                      attributes.isSymbolicLink != true else { continue }
                var relative = String(file.path(percentEncoded: false).dropFirst(base.count + 1))
                if root == recordingsDirectory {
                    guard file.pathExtension.lowercased() == "json" else { continue }
                    relative = "keymouse:" + relative
                }
                files[relative] = file
            }
        }
        return files
    }
}
