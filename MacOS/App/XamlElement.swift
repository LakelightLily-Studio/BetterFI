import Foundation

/// 从应用包读取原版 XAML，保留控件树、属性、标记扩展和文档顺序。
final class XamlElement {
    let id: Int
    let name: String
    let qualifiedName: String
    let attributes: [String: String]
    fileprivate(set) var children: [XamlElement] = []
    fileprivate(set) var text = ""

    init(id: Int, name: String, attributes: [String: String]) {
        self.id = id
        qualifiedName = name
        self.name = name.split(separator: ":").last.map(String.init) ?? name
        self.attributes = attributes
    }

    subscript(_ name: String) -> String? { attributes[name] }

    /// 不把模板、事件和属性元素作为普通子控件呈现。
    var content: [XamlElement] {
        children.filter { !$0.name.contains(".") && $0.name != "ContextMenu" }
    }

    func property(_ name: String) -> XamlElement? {
        children.first { $0.name == "\(self.name).\(name)" } ??
            children.first { $0.name.hasSuffix(".\(name)") }
    }

    func first(_ name: String) -> XamlElement? {
        if self.name == name { return self }
        for child in children {
            if let match = child.first(name) { return match }
        }
        return nil
    }

    var literal: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    static func markup(_ input: String?) -> (kind: String, value: String)? {
        guard let input, input.hasPrefix("{"), input.hasSuffix("}"),
              let space = input.firstIndex(of: " ") else { return nil }
        return (String(input[input.index(after: input.startIndex)..<space]),
                String(input[input.index(after: space)..<input.index(before: input.endIndex)]))
    }

    static func display(_ input: String?) -> String? {
        guard let input else { return nil }
        if input.hasPrefix("{}") { return String(input.dropFirst(2)) }
        guard input.hasPrefix("{") else { return input }
        guard let markup = markup(input), markup.kind == "i18n:T" else { return nil }
        return markup.value
    }

    static func binding(_ input: String?) -> String? {
        guard let markup = markup(input), markup.kind == "Binding" else { return nil }
        let first = markup.value.split(separator: ",", maxSplits: 1).first.map(String.init) ?? ""
        if first.hasPrefix("Path=") { return String(first.dropFirst(5)) }
        return first.contains("=") ? nil : first
    }
}

/// 为 XML 节点分配文档内稳定标识，供展开状态与导航动画使用。
final class XamlDocumentParser: NSObject, XMLParserDelegate {
    private var stack: [XamlElement] = []
    private var nextID = 0
    private var root: XamlElement?

    static func read(_ url: URL) -> XamlElement? {
        guard let parser = XMLParser(contentsOf: url) else { return nil }
        let delegate = XamlDocumentParser()
        parser.delegate = delegate
        return parser.parse() ? delegate.root : nil
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName: String?, attributes attributeDict: [String: String]) {
        let node = XamlElement(id: nextID, name: qualifiedName ?? elementName, attributes: attributeDict)
        nextID += 1
        if let parent = stack.last { parent.children.append(node) } else { root = node }
        stack.append(node)
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        stack.last?.text += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        _ = stack.popLast()
    }
}

/// 同一份 XAML 在导航、页面和弹窗中按需加载并缓存。
@MainActor
enum WindowsViews {
    private static let controls: [String: String] = {
        guard let root = Bundle.main.resourceURL?.appendingPathComponent("WindowsUI"),
              let files = FileManager.default.enumerator(at: root.appendingPathComponent("View"),
                                                        includingPropertiesForKeys: nil) else { return [:] }
        var index: [String: String] = [:]
        for case let url as URL in files where url.pathExtension == "xaml" {
            let relative = String(url.deletingPathExtension().path.dropFirst(root.path.count + 1))
            index[url.deletingPathExtension().lastPathComponent.lowercased()] = relative
        }
        return index
    }()

    static func controlPath(_ name: String) -> String? { controls[name.lowercased()] }

    private static var documents: [String: XamlElement] = [:]

    static func document(_ path: String) -> XamlElement? {
        if let document = documents[path] { return document }
        guard let directory = Bundle.main.resourceURL?.appendingPathComponent("WindowsUI"),
              let document = XamlDocumentParser.read(directory.appendingPathComponent(path + ".xaml")) else { return nil }
        documents[path] = document
        return document
    }
}
