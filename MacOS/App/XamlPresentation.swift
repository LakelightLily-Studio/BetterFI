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
        for setter in activeSetters(node) {
            if let key = setter["Property"], let value = setter["Value"] { state[key] = value }
        }
        state.merge(node.attributes, uniquingKeysWith: { _, direct in direct })
        // WPF 的列表模板按名称将触发器投递到子控件，状态由当前行独立提供。
        if page == "MusicPage", let name = node["x:Name"] {
            switch name {
            case "TrackCard":
                if isTrue(item["IsSelected"]) {
                    state["Background"] = "{DynamicResource ControlFillColorSecondaryBrush}"
                    state["BorderBrush"] = "{DynamicResource SystemAccentColorPrimaryBrush}"
                } else if isTrue(item["IsMouseOver"]) {
                    state["Background"] = "{DynamicResource ControlFillColorDefaultBrush}"
                }
            case "TrackArtwork": state["Visibility"] = "Collapsed"
            case "TrackIcon": state["Visibility"] = "Visible"
            case "TrackStatusText" where item["IsValid"] == "false":
                state["Foreground"] = "{DynamicResource SystemFillColorCautionBrush}"
                state["Text"] = "解析失败"
            default: break
            }
        }
        if page == "TaskSettingsPage", session.model.gameControlScheme == .faritone {
            switch XamlElement.display(state["Text"]) {
            case "全自动钓鱼（单个鱼塘）": state["Text"] = "钓鱼（Faritone 原生辅助）"
            case "昼夜策略": state["Text"] = "目标鱼饵"
            case "钓全天的鱼、还是只钓白天或夜晚的鱼、亦或不调整时间": state["Text"] = "按游戏材料 ID 选饵，沿用当前鱼饵时跳过自动换饵。"
            case "超过这个时间将自动提竿，并重新识别并选择鱼饵进行抛竿": state["Text"] = "从读到等待上钩状态开始计时，超时停止辅助。"
            default: break
            }
        }
        if page == "TriggerSettingsPage", session.model.gameControlScheme == .faritone,
           XamlElement.display(state["Text"]) == "检测角色红血状态，自动使用便携营养袋回复生命值" {
            state["Text"] = "Faritone 暂不能确认营养袋，已暂停自动吃药。原版设置保留。"
        }
        if (page == "AutoPickWhitelistConfigWindow" || page == "AutoPickBlacklistConfigWindow"),
           session.model.gameControlScheme == .faritone {
            if let placeholder = XamlElement.display(state["PlaceholderText"]), placeholder.contains("OCR 文本") {
                state["PlaceholderText"] = placeholder.replacingOccurrences(of: "OCR 文本", with: "物品名称")
            }
            if let text = XamlElement.display(state["Text"]) {
                if text.hasPrefix("最终拾取列表为") {
                    state["Text"] = "Faritone 只拾取默认名单或用户名单中的物品。不拾取规则和内置硬排除规则优先。"
                } else if text.hasPrefix("“拾取”规则优先级最高") {
                    state["Text"] = "每行填写一个游戏内的完整物品名称。精确放行可以覆盖黑名单和关键词排除，内置硬排除规则始终生效。"
                } else if text.hasPrefix("精确命中后直接拾取") {
                    state["Text"] = "精确命中时，优先于黑名单和关键词排除。"
                }
            }
        }
        if page == "TriggerSettingsPage", node.name == "Grid", node.content.contains(where: { child in
            [child["IsChecked"], child["SelectedValue"]].compactMap(XamlElement.binding)
                .contains(where: AutoStorySettings.deferredBindings.contains)
        }) {
            state["IsEnabled"] = "False"
            state["Opacity"] = "0.65"
            state["ToolTip"] = "P1 待实现"
        }
        return state
    }

    /// 读取 WPF 样式提供的内容树，例如一条龙任务列表的空状态模板。
    func styledContent(_ node: XamlElement) -> [XamlElement] {
        let setters = activeSetters(node)
        if let template = setters.last(where: { $0["Property"] == "ContentTemplate" })?
            .property("Value")?.content.first(where: { $0.name == "DataTemplate" }) {
            return template.content
        }
        return setters.last(where: { $0["Property"] == "Content" })?.property("Value")?.content ?? []
    }

    private func activeSetters(_ node: XamlElement) -> [XamlElement] {
        let localStyle = node.property("Style")?.content.first?.children ?? []
        let style = resources.style(node["Style"]) + localStyle
        var setters = style.filter { $0.name == "Setter" }
        for triggers in style where triggers.name == "Style.Triggers" {
            for trigger in triggers.content where trigger.name == "DataTrigger" {
                let expected = raw(trigger["Value"])?.lowercased()
                let result = raw(trigger["Binding"])?.lowercased()
                let matchesNull = trigger["Value"] == "{x:Null}" && result == nil
                guard matchesNull || (expected != nil && result == expected) || (result == nil && expected == "false") else { continue }
                setters += trigger.content.filter { $0.name == "Setter" }
            }
        }
        return setters
    }

    func shows(_ node: XamlElement) -> Bool { visibility(settings(node)["Visibility"]) != "Collapsed" }

    func text(_ node: XamlElement) -> String {
        raw(node["Text"] ?? node["Content"] ?? node["Header"]) ??
            (node.literal.isEmpty ? node.content.map(text).joined() : node.literal)
    }

    func key(_ node: XamlElement) -> String { "\(page)/\(node.id)" }
}
