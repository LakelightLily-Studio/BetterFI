import Foundation

/// 使用用户在任务卡片中选择的模型构建主树和兜底树，网络响应只进入本地行为树校验。
enum AutoComboPlanner {
    enum Provider: String, CaseIterable {
        case openAI = "openai"
        case anthropic = "anthropic"
        case fishRelief = "fishrelief"

        var title: String {
            switch self {
            case .openAI: "OpenAI 兼容"
            case .anthropic: "Anthropic"
            case .fishRelief: "发鱼站"
            }
        }
    }

    struct Profiles: Decodable, Sendable {
        let profiles: [String: String]
        let reactions: [String]
        let main: String?
        let fallback: String?
        let endpoint: String
    }

    struct Settings: Sendable {
        let provider: Provider
        let endpoint: String
        let model: String
        let apiKey: String
        let mainPrompt: String
        let fallbackPrompt: String
        let extraPrompt: String
        let avatarDescriptions: [String: String]
    }

    static func build(party: [String], profiles: Profiles, using settings: Settings) async throws -> AutoComboPlan {
        guard !settings.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MapRouteError("请先在自动连招设置中选择模型。")
        }
        let base = try baseURL(settings, gateway: profiles.endpoint)
        if settings.provider == .fishRelief {
            return try await buildAtGateway(party: party, profiles: profiles, using: settings, base: base)
        }
        let url = base.appending(path: settings.provider == .anthropic ? "messages" : "chat/completions")
        let prompt = makePrompt(party: party, profiles: profiles, settings: settings)
        let payload: [String: Any]
        if settings.provider == .anthropic {
            payload = ["model": settings.model, "max_tokens": 6000, "system": systemPrompt,
                       "messages": [["role": "user", "content": prompt]]]
        } else {
            payload = ["model": settings.model, "messages": [["role": "system", "content": systemPrompt],
                        ["role": "user", "content": prompt]]]
        }
        var request = try authenticatedRequest(url, settings: settings)
        request.httpMethod = "POST"
        request.timeoutInterval = 180
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let data = try await send(request)
        let plan = try planData(in: data, provider: settings.provider)
        return try AutoComboPlan(data: plan, party: party)
    }

    static func models(using settings: Settings, gateway: String? = nil) async throws -> [String] {
        let base = try baseURL(settings, gateway: gateway)
        let decoder = JSONDecoder()
        struct Page: Decodable {
            struct Entry: Decodable { let id: String }
            let data: [Entry]
            let has_more: Bool?
            let last_id: String?
        }
        var ids = Set<String>()
        var next: String?
        for _ in 0..<5 {
            var components = URLComponents(url: base.appending(path: "models"), resolvingAgainstBaseURL: false)
            if let next { components?.queryItems = [URLQueryItem(name: "after_id", value: next)] }
            guard let url = components?.url else { throw MapRouteError("无效的模型列表地址。") }
            let data = try await send(authenticatedRequest(url, settings: settings))
            let result = try decoder.decode(Page.self, from: data)
            ids.formUnion(result.data.map(\.id))
            if result.has_more != true { return ids.sorted() }
            guard let cursor = result.last_id, cursor != next else { throw MapRouteError("模型列表无法继续分页。") }
            next = cursor
        }
        throw MapRouteError("模型列表分页超出上限。")
    }

    private static func baseURL(_ settings: Settings, gateway: String?) throws -> URL {
        if settings.provider == .fishRelief {
            guard let gateway, let url = URL(string: gateway) else { throw MapRouteError("缺少发鱼站服务地址。") }
            return url
        }
        let text = settings.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = settings.provider == .anthropic ? "https://api.anthropic.com/v1" : ""
        guard let components = URLComponents(string: text.isEmpty ? fallback : text),
              let host = components.host, let scheme = components.scheme?.lowercased(),
              components.user == nil, components.password == nil, components.query == nil, components.fragment == nil,
              let url = components.url else { throw MapRouteError("请填写有效的 LLM 服务地址。") }
        guard scheme == "https" || (scheme == "http" && isLoopback(host)) else {
            throw MapRouteError("LLM 服务地址需要使用 HTTPS，本机回环地址可以使用 HTTP。")
        }
        if settings.provider == .anthropic && url.lastPathComponent != "v1" { return url.appending(path: "v1") }
        return url
    }

    private static func isLoopback(_ host: String) -> Bool {
        ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host.lowercased())
    }

    private static func authenticatedRequest(_ url: URL, settings: Settings) throws -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 20)
        if settings.provider == .fishRelief {
            return request
        }
        let apiKey = settings.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if apiKey.isEmpty && url.host.map(isLoopback) != true { throw MapRouteError("请填写所选 LLM 服务的密钥。") }
        if settings.provider == .anthropic {
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            if !apiKey.isEmpty { request.setValue(apiKey, forHTTPHeaderField: "x-api-key") }
        } else if !apiKey.isEmpty {
            request.setValue("Bearer " + apiKey, forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private static func send(_ request: URLRequest) async throws -> Data {
        let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw MapRouteError("连招模型服务返回 HTTP \(code)。")
        }
        guard data.count <= 2_000_000 else { throw MapRouteError("连招模型响应过大。") }
        return data
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    static func planData(in data: Data, provider: Provider) throws -> Data {
        struct TextItem: Decodable { let text: String? }
        struct Anthropic: Decodable { let content: [TextItem] }
        struct OpenAI: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable { let content: String? }
                let message: Message
            }
            let choices: [Choice]
        }
        let decoder = JSONDecoder()
        let result: String?
        if provider == .anthropic {
            result = try decoder.decode(Anthropic.self, from: data).content.compactMap(\.text).joined(separator: "\n")
        } else {
            result = try decoder.decode(OpenAI.self, from: data).choices.first?.message.content
        }
        guard let result, let start = result.firstIndex(of: "{"), let end = result.lastIndex(of: "}"), start < end else {
            throw MapRouteError("连招模型响应缺少完整行为树 JSON。")
        }
        return Data(result[start...end].utf8)
    }

    private static func makePrompt(party: [String], profiles: Profiles, settings: Settings) -> String {
        let team = party.map { name in
            let fallback = profiles.profiles[name] ?? ""
            let details = settings.avatarDescriptions[name] ?? fallback
            return details.isEmpty ? name : "\(name)（\(details)）"
        }.joined(separator: "、")
        return "队伍（按键位排序）\n\(team)\n元素反应\n\(profiles.reactions.joined(separator: "\n"))\n主树要求\n\(settings.mainPrompt)\n" +
            "兜底树要求\n\(settings.fallbackPrompt)\n补充要求\n\(settings.extraPrompt)"
    }

    private static func buildAtGateway(party: [String], profiles: Profiles, using settings: Settings, base: URL) async throws -> AutoComboPlan {
        guard let mainEnvelope = profiles.main, let fallbackEnvelope = profiles.fallback else {
            throw MapRouteError("发鱼站缺少当前队伍的角色档案，请使用其他服务商。")
        }
        let url = base.appending(path: "chat/completions")
        let main = try await gatewayTree(party: party, envelope: mainEnvelope, model: settings.model, url: url, fallback: false)
        guard let mainRoot = main.root else { throw MapRouteError("发鱼站没有生成主树。") }
        let fallbackRoot: [String: Any]
        do {
            let fallback = try await gatewayTree(party: party, envelope: fallbackEnvelope, model: settings.model, url: url, fallback: true)
            fallbackRoot = fallback.root ?? ["type": "attack", "avatar": party[0]]
        } catch {
            try Task.checkCancellation()
            fallbackRoot = ["type": "attack", "avatar": party[0]]
        }
        let bytes = try JSONSerialization.data(withJSONObject: [
            "main": mainRoot, "fallback": fallbackRoot, "manualCooldowns": main.cooldowns])
        return try AutoComboPlan(data: bytes, party: party)
    }

    private static func gatewayTree(party: [String], envelope: String, model: String, url: URL,
                                    fallback: Bool) async throws -> AutoComboGatewayTree {
        var tree = AutoComboGatewayTree(party: party, fallback: fallback)
        var history: [[String: Any]] = [
            ["role": "system", "content": envelope],
            ["role": "user", "content": fallback ? "请为当前队伍构建兜底攻击行为树" : "请为当前队伍构建战斗策略行为树"]
        ]
        let tools = AutoComboGatewayTree.tools(fallback: fallback)
        for _ in 0..<24 {
            var request = URLRequest(url: url, timeoutInterval: 180)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["model": model, "messages": history, "tools": tools])
            let response = try await send(request)
            let value = try JSONSerialization.jsonObject(with: response) as? [String: Any]
            guard let choices = value?["choices"] as? [[String: Any]],
                  let message = choices.first?["message"] as? [String: Any],
                  let calls = message["tool_calls"] as? [[String: Any]], !calls.isEmpty else {
                throw MapRouteError("发鱼站返回的建树调用不完整。")
            }
            var assistant: [String: Any] = ["role": "assistant", "tool_calls": calls]
            if let content = message["content"] as? String, !content.isEmpty { assistant["content"] = content }
            history.append(assistant)
            for call in calls {
                guard let function = call["function"] as? [String: Any], let name = function["name"] as? String,
                      let id = call["id"] as? String else { continue }
                let result: String
                do {
                    let text = function["arguments"] as? String ?? "{}"
                    let args = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] ?? [:]
                    result = try tree.call(name, arguments: args)
                } catch {
                    result = "错误：" + error.localizedDescription
                }
                let data = try JSONSerialization.data(withJSONObject: ["message": result])
                history.append(["role": "tool", "tool_call_id": id, "content": String(decoding: data, as: UTF8.self)])
            }
            if tree.completed { return tree }
        }
        throw MapRouteError("发鱼站建树达到轮数上限。")
    }

    private static let systemPrompt = """
        为 BetterFI 在原神中的当前队伍生成自动连招。返回一个 JSON 对象，三个字段为 main（主树），
        fallback（主树所有分支失败时使用的兜底树），manualCooldowns（可选，角色名到手动 E 冷却秒数的映射）。
        每个节点都有 type。sequence、selector、parallelAll、parallelOne 使用 children 数组。
        其余节点必须填写队伍中的 avatar 中文全名。isSkillReady、isBurstReady 是条件。
        useSkill、useSkillIfReady 可填 hold；useBurst、useBurstIfReady 是爆发。
        skillThenActions、burstThenActions 需要 children 和 seconds 或 count，能释放时再循环子动作。
        普通动作 attack、charge、walk、dash、jump 可填 seconds，walk 另填 direction（w/a/s/d）。
        主树优先安排就绪的战技、爆发和合理的站场时间。兜底树使用普攻、重击和短时移动。
        不得输出外部代码、任意按键、额外字段或解说。每个树的节点总数不超过 64。
        """
}
