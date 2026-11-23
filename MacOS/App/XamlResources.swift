import SwiftUI

/// 解析页面局部样式、App.xaml 资源与原版 WPF-UI 主题字典。
@MainActor
struct XamlResources {
    private var named: [String: XamlElement] = [:]
    private let theme: FluentTheme
    private var mergedPaths: Set<String> = []

    init(document: XamlElement, theme: FluentTheme) {
        self.theme = theme
        for path in [theme.dark ? "Dark" : "Light", "App", "View/Controls/WpfUi/FaFontIconStyle"] {
            if let source = WindowsViews.document(path) { collect(in: source) }
        }
        if let resources = document.property("Resources") { collect(in: resources) }
    }

    private mutating func collect(in node: XamlElement) {
        for merge in node.children where merge.name == "ResourceDictionary.MergedDictionaries" {
            for dictionary in merge.content where dictionary.name == "ResourceDictionary" {
                if let source = dictionary["Source"], let path = resourcePath(source) {
                    if mergedPaths.insert(path).inserted, let document = WindowsViews.document(path) { collect(in: document) }
                } else {
                    collect(in: dictionary)
                }
            }
        }
        for child in node.children {
            if let key = child["x:Key"] {
                named[key] = child
            } else if child.name == "ResourceDictionary" || child.name.hasSuffix(".Resources") {
                collect(in: child)
            }
        }
    }

    private func resourcePath(_ source: String) -> String? {
        guard source.hasSuffix(".xaml") else { return nil }
        if let location = source.range(of: "/View/") {
            return String(source[location.lowerBound...].dropFirst().dropLast(5))
        }
        let name = (source as NSString).lastPathComponent
        return WindowsViews.controlPath(String(name.dropLast(5)))
    }

    func value(_ input: String?, depth: Int = 0) -> String? {
        guard let input, depth < 10 else { return nil }
        if let text = XamlElement.display(input) { return text }
        guard let reference = XamlElement.markup(input),
              ["StaticResource", "DynamicResource", "ui:ThemeResource"].contains(reference.kind),
              let node = named[reference.value] else { return nil }
        return value(node["Color"] ?? node["Value"] ?? node.literal, depth: depth + 1)
    }

    func style(_ reference: String?, depth: Int = 0) -> [XamlElement] {
        guard depth < 10, let key = XamlElement.markup(reference)?.value, let style = named[key] else { return [] }
        return self.style(style["BasedOn"], depth: depth + 1) + style.children
    }

    func color(_ input: String?) -> Color? {
        guard let input else { return nil }
        if let resource = XamlElement.markup(input)?.value {
            switch resource {
            case "SystemAccentColor", "SystemAccentColorPrimary", "SystemAccentColorPrimaryBrush", "AccentFillColorDefaultBrush":
                return theme.accent
            default: break
            }
        }
        guard let literal = value(input) else { return nil }
        if literal.hasPrefix("#"), let raw = UInt32(literal.dropFirst(), radix: 16) {
            if literal.count == 7 { return theme.color(raw) }
            if literal.count == 9 { return theme.color(raw & 0xFFFFFF).opacity(Double(raw >> 24) / 255) }
        }
        switch literal.lowercased() {
        case "transparent": return .clear
        case "white": return .white
        case "black": return .black
        case "red": return .red
        case "green": return .green
        case "yellow", "gold": return .yellow
        case "blue": return .blue
        case "orange", "orangerd", "orangered": return .orange
        case "gray", "grey": return .gray
        default: return nil
        }
    }

    func number(_ input: String?) -> CGFloat? {
        guard let value = value(input), let number = Double(value), number.isFinite else { return nil }
        return CGFloat(number)
    }

    func insets(_ input: String?) -> EdgeInsets {
        let parts = value(input)?.split(separator: ",").compactMap {
            Double($0.trimmingCharacters(in: .whitespaces))
        } ?? []
        switch parts.count {
        case 1: return EdgeInsets(top: parts[0], leading: parts[0], bottom: parts[0], trailing: parts[0])
        case 2: return EdgeInsets(top: parts[1], leading: parts[0], bottom: parts[1], trailing: parts[0])
        case 4: return EdgeInsets(top: parts[1], leading: parts[0], bottom: parts[3], trailing: parts[2])
        default: return EdgeInsets()
        }
    }
}
