import SwiftUI

/// 每份文档的绑定范围和主题。数据项范围用于本地数据填充的列表。
@MainActor
struct XamlPresentation {
    let page: String
    let resources: XamlResources
    let theme: FluentTheme
    let session: WindowsUISession
    var item: [String: String] = [:]

    func raw(_ input: String?) -> String? {
        if let binding = XamlElement.binding(input) {
            let resolved = item[binding] ?? session.value(binding, page: page)
            if input?.contains("NotNullConverter") == true { return String(resolved != nil) }
            if input?.contains("InverseBooleanConverter") == true { return String(!isTrue(resolved)) }
            return resolved
        }
        return resources.value(input)
    }

    func isTrue(_ value: String?) -> Bool { value?.lowercased() == "true" }

    func visibility(_ input: String?) -> String {
        guard let input else { return "Visible" }
        if input.hasPrefix("{Binding"), input.contains("Converter"), input.contains("Visibility") {
            let positive = isTrue(raw(input))
            let reversed = input.contains("Revert") || input.contains("Inverse")
            return positive == reversed ? "Collapsed" : "Visible"
        }
        return raw(input) ?? "Visible"
    }

    func settings(_ node: XamlElement) -> [String: String] {
        var state: [String: String] = [:]
        let localStyle = node.property("Style")?.content.first?.children ?? []
        let style = resources.style(node["Style"]) + localStyle
        for setter in style where setter.name == "Setter" {
            if let key = setter["Property"], let value = setter["Value"] { state[key] = value }
        }
        state.merge(node.attributes, uniquingKeysWith: { _, direct in direct })
        for triggers in style where triggers.name == "Style.Triggers" {
            for trigger in triggers.content where trigger.name == "DataTrigger" {
                let expected = raw(trigger["Value"])?.lowercased()
                let result = raw(trigger["Binding"])?.lowercased()
                let matchesNull = trigger["Value"] == "{x:Null}" && result == nil
                guard matchesNull || (expected != nil && result == expected) || (result == nil && expected == "false") else { continue }
                for setter in trigger.content where setter.name == "Setter" {
                    if let key = setter["Property"], let value = setter["Value"], node[key] == nil { state[key] = value }
                }
            }
        }
        return state
    }

    func shows(_ node: XamlElement) -> Bool { visibility(settings(node)["Visibility"]) != "Collapsed" }

    func text(_ node: XamlElement) -> String {
        raw(node["Text"] ?? node["Content"] ?? node["Header"]) ??
            (node.literal.isEmpty ? node.content.map(text).joined() : node.literal)
    }

    func key(_ node: XamlElement) -> String { "\(page)/\(node.id)" }
}
