import Foundation

/// 从应用包读取原版 XAML，保留控件树、属性、标记扩展和文档顺序。
final class XamlElement {
    let id: Int
    let name: String
    let qualifiedName: String
    fileprivate(set) var attributes: [String: String]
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
        first { $0.name == name }
    }

    /// 深度优先定位具有指定结构或绑定的控件。
    fileprivate func first(where matches: (XamlElement) -> Bool) -> XamlElement? {
        if matches(self) { return self }
        for child in children {
            if let match = child.first(where: matches) { return match }
        }
        return nil
    }

    /// 在不改动 Windows XAML 的情况下替换 macOS 展示所用的属性。
    fileprivate func updating(_ overrides: [String: String]) -> XamlElement {
        let element = XamlElement(id: id, name: qualifiedName, attributes: attributes.merging(overrides) { _, new in new })
        element.children = children
        element.text = text
        return element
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
        if path == "View/Pages/HomePage" {
            adaptHomeCaptureSettings(in: document)
            adaptHomeStartSettings(in: document)
            appendBackgroundSetting(to: document)
        } else if path == "View/Pages/CommonSettingsPage" {
            adaptCommonSettings(in: document)
        } else if path == "View/Pages/ScriptControlPage" {
            adaptScriptControlSidebar(in: document)
        } else if path == "View/Pages/TriggerSettingsPage" {
            adaptTriggerSettings(in: document)
        } else if path == "View/Pages/TaskSettingsPage" {
            adaptMusicGameSettings(in: document)
            adaptAutoComboSettings(in: document)
        } else if path.hasPrefix("View/Windows/AutoPick") && path.hasSuffix("ConfigWindow") {
            adaptPickRuleWindow(in: document)
        }
        applyProductName(to: document)
        documents[path] = document
        return document
    }

    private static func appendBackgroundSetting(to document: XamlElement) {
        guard let home = document.first(where: { $0["x:Name"] == "HomeContent" }) else { return }
        let card = XamlElement(id: -530, name: "ui:CardControl", attributes: [
            "Margin": "0,0,0,12", "Icon": "{ui:SymbolIcon DesktopPulse24}"
        ])
        let header = XamlElement(id: -531, name: "ui:CardControl.Header", attributes: [:])
        let labels = XamlElement(id: -532, name: "StackPanel", attributes: [:])
        labels.children = [
            XamlElement(id: -533, name: "ui:TextBlock", attributes: ["Text": "后台运行", "FontTypography": "Body"]),
            XamlElement(id: -534, name: "ui:TextBlock", attributes: [
                "Text": "使用 Faritone 时，切换到其他应用后仍可演奏千音雅集、推进剧情和邀约。",
                "Foreground": "{ui:ThemeResource TextFillColorTertiaryBrush}", "TextWrapping": "Wrap"
            ])
        ]
        header.children = [labels]
        card.children = [header, XamlElement(id: -535, name: "ui:ToggleSwitch", attributes: [
            "Margin": "12,0,36,0", "VerticalAlignment": "Center", "IsChecked": "{Binding BackgroundRunningEnabled, Mode=TwoWay}"
        ])]
        home.children.append(card)
    }

    private static func adaptCommonSettings(in document: XamlElement) {
        if let description = document.first(where: {
            XamlElement.display($0["Text"]) == "在游戏窗口上方显示日志、状态、识别结果等信息。需要重启生效。"
        }) {
            description.attributes["Text"] = "在原神窗口左下角显示运行日志，开关即时生效。"
        }
        let section = "通用功能设置"
        guard let container = document.first(where: { node in
            node.content.contains { XamlElement.display($0["Text"]) == section }
        }), let heading = container.children.firstIndex(where: { XamlElement.display($0["Text"]) == section }) else { return }

        let card = XamlElement(id: -520, name: "ui:CardControl", attributes: [
            "Margin": "0,0,0,12", "Icon": "{ui:SymbolIcon KeyboardMouse16}"
        ])
        let header = XamlElement(id: -521, name: "ui:CardControl.Header", attributes: [:])
        let row = XamlElement(id: -522, name: "Grid", attributes: ["ColumnDefinitions": "*,Auto"])
        row.children = [
            XamlElement(id: -523, name: "ui:TextBlock", attributes: [
                "Text": GameControlScheme.settingTitle, "VerticalAlignment": "Center", "TextWrapping": "Wrap"
            ]),
            XamlElement(id: -524, name: "ComboBox", attributes: [
                "Grid.Column": "1", "Width": "242", "Margin": "12,0,36,0",
                "SelectedValue": "{Binding GameControlScheme, Mode=TwoWay}"
            ])
        ]
        header.children = [row]
        card.children = [header]
        container.children.insert(card, at: heading + 1)
    }

    private static func adaptAutoComboSettings(in document: XamlElement) {
        guard let stack = document.first(where: { node in
            node.name == "StackPanel" && node.content.contains { XamlElement.binding($0["ItemsSource"])
                == "Config.AutoComboBuildConfig.AvatarDescriptionOverrides" }
        }) else { return }
        if let grid = stack.first(where: { node in
            node.name == "Grid" && node.content.contains { XamlElement.binding($0["Command"]) == "AddAvatarDescriptionOverrideCommand" }
        }) {
            grid.children.removeAll { XamlElement.binding($0["Command"]) == "AddAvatarDescriptionOverrideCommand" }
        }
        stack.children.append(XamlElement(id: -412, name: "AutoComboTreePreview", attributes: ["Margin": "16,0,16,12"]))
    }

    /// 界面资源仍来自上游 XAML，只替换 macOS 展示给用户的品牌文本。
    private static func applyProductName(to node: XamlElement) {
        let keys = ["Text", "Title", "Header", "Content", "ToolTip"]
        for key in keys {
            guard let value = node[key], XamlElement.display(value) != nil else { continue }
            node.attributes[key] = productText(value)
        }
        if node.children.isEmpty { node.text = productText(node.text) }
        for child in node.children { applyProductName(to: child) }
    }

    private static func productText(_ value: String) -> String {
        value.replacingOccurrences(of: "BetterGI 更好的原神", with: "BetterFI")
            .replacingOccurrences(of: "更好的原神，免费且开源", with: "原神工具 · macOS 版")
            .replacingOccurrences(of: #"(?<![A-Za-z0-9_])BetterGI(?![A-Za-z0-9_])"#,
                                  with: "BetterFI", options: .regularExpression)
    }

    /// 调度器改用不可见拖拽热区，隐藏原版中点和整条分割线装饰。
    private static func adaptScriptControlSidebar(in document: XamlElement) {
        guard let grid = document.first(where: { element in
            element.name == "Grid" && element.content.contains {
                $0.name == "GridSplitter" && $0["Grid.Column"] == "1"
            }
        }) else { return }

        for index in grid.children.indices {
            let child = grid.children[index]
            guard child["Grid.Column"] == "1" else { continue }
            if child.name == "GridSplitter" {
                grid.children[index] = child.updating([
                    "Width": "16",
                    "macOS.SplitterAppearance": "Hidden"
                ])
            } else if child.name == "FontIcon" || child.name == "Rectangle" {
                grid.children[index] = child.updating(["Visibility": "Collapsed"])
            }
        }
    }

    /// 启动卡片沿用原版布局，只替换平台相关的捕获设置。
    private static func adaptHomeCaptureSettings(in document: XamlElement) {
        let captureCard = document.first(where: { element in
            element.name == "CardExpander" && element.first(where: {
                XamlElement.binding($0["SelectedValue"]) == "Config.CaptureMode"
            }) != nil
        })
        guard let settings = document.first(where: { panel in
            panel.name == "StackPanel" && panel.content.contains { row in
                row.name == "Grid" && row.content.contains { XamlElement.binding($0["SelectedValue"]) == "Config.CaptureMode" }
            }
        }) else { return }

        if let header = captureCard?.property("Header")?.first("Grid"),
           let buttonStack = header.first(where: { element in
               element.name == "StackPanel" && element.first(where: {
                   XamlElement.binding($0["EnableCommand"]) == "StartTriggerCommand"
               }) != nil
           }) {
            buttonStack.attributes["Grid.RowSpan"] = "1"
            header.children.append(XamlElement(id: -102, name: "ui:TextBlock", attributes: [
                "Grid.Row": "1",
                "Grid.Column": "1",
                "Margin": "0,0,24,0",
                "HorizontalAlignment": "Right",
                "VerticalAlignment": "Center",
                "FontSize": "11",
                "Foreground": "{ui:ThemeResource TextFillColorTertiaryBrush}",
                "Text": "{Binding GameAvailabilityText, Mode=OneWay}"
            ]))
        }

        if let index = settings.children.firstIndex(where: { row in
            row.content.contains { XamlElement.binding($0["IsChecked"]) == "Config.AutoFixWin11BitBlt" }
        }) {
            settings.children.remove(at: index)
            if index > 0, settings.children[index - 1].name == "Separator" {
                settings.children.remove(at: index - 1)
            }
        }

        for row in settings.content where row.name == "Grid" {
            for (index, control) in row.children.enumerated() {
                if XamlElement.binding(control["SelectedValue"]) == "Config.CaptureMode" {
                    var layout = control.attributes.filter { $0.key.hasPrefix("Grid.") || $0.key == "Margin" }
                    layout["Text"] = "{Binding Config.CaptureMode, Mode=OneWay}"
                    layout["VerticalAlignment"] = "Center"
                    row.children[index] = XamlElement(id: control.id, name: "TextBlock", attributes: layout)
                } else if XamlElement.binding(control["Command"]) == "ManualPickWindowCommand" {
                    row.children[index] = control.updating(["IsEnabled": "{Binding CanManuallyAttachCapture}"])
                } else if let text = XamlElement.display(control["Text"]) {
                    switch text {
                    case "推荐选择 BitBlt，问题较少":
                        row.children[index] = control.updating(["Text": "使用 macOS 的窗口捕获接口"])
                    case "默认50ms，普通用户不建议调整这个值，具体调整方式见文档":
                        row.children[index] = control.updating(["Text": "默认 50 毫秒，用于实时触发检查画面的间隔"])
                    case "测试功能，测试几种截图模式的效果":
                        row.children[index] = control.updating(["Text": "选择窗口，预览 ScreenCaptureKit 捕获的画面"])
                    default:
                        break
                    }
                }
            }
        }
    }

    /// 启动卡片保留 macOS 可使用的同时启动、应用选择、自动检测和自动进入游戏。
    private static func adaptHomeStartSettings(in document: XamlElement) {
        guard let card = document.first(where: { element in
            element.name == "CardExpander" && element.first(where: {
                XamlElement.binding($0["IsChecked"]) == "Config.GenshinStartConfig.LinkedStartEnabled"
            }) != nil
        }), let settings = card.content.first(where: { $0.name == "StackPanel" }) else { return }

        for row in settings.content {
            for (index, control) in row.children.enumerated() {
                if XamlElement.display(control["Text"]) == "原神安装位置（不支持云原神的联动启动）" {
                    row.children[index] = control.updating(["Text": "{i18n:T 原神安装位置}"])
                } else if XamlElement.binding(control["Text"]) == "Config.GenshinStartConfig.InstallPath" {
                    row.children[index] = control.updating([
                        "Text": "{Binding GenshinInstallStatusText, Mode=OneWay}"
                    ])
                }
            }
            addGenshinDetectionButton(to: row)
        }

        removeStartRows(
            in: settings,
            toggleBindings: [
                "Config.GenshinStartConfig.AutoDisableGenshinHdrEnabled",
                "Config.GenshinStartConfig.StartGameWithCmd",
                "Config.GenshinStartConfig.RecordGameTimeEnabled"
            ],
            elementBindings: ["Config.GenshinStartConfig.GenshinStartArgs"]
        )
    }

    /// 删除整行时同步移除其前置分隔线，避免卡片末尾残留空行。
    private static func removeStartRows(in settings: XamlElement, toggleBindings: Set<String>,
                                        elementBindings: Set<String> = []) {
        let rows = settings.children.indices.filter { index in
            settings.children[index].content.contains { control in
                if XamlElement.binding(control["IsChecked"]).map(toggleBindings.contains) == true {
                    return true
                }
                return ["Text", "Content", "Value"].contains { property in
                    XamlElement.binding(control[property]).map(elementBindings.contains) == true
                }
            }
        }
        for index in rows.reversed() {
            settings.children.remove(at: index)
            if index > 0, settings.children[index - 1].name == "Separator" {
                settings.children.remove(at: index - 1)
            }
        }
    }

    /// 在原版浏览按钮左侧插入按状态显示的检测按钮。
    private static func addGenshinDetectionButton(to row: XamlElement) {
        guard row.name == "Grid",
              let browseIndex = row.children.firstIndex(where: {
                  XamlElement.binding($0["Command"]) == "SelectInstallPathCommand"
              }) else { return }
        if let columns = row.property("ColumnDefinitions") {
            columns.children.insert(XamlElement(id: -100, name: "ColumnDefinition", attributes: ["Width": "Auto"]), at: 1)
        }
        row.children[browseIndex] = row.children[browseIndex].updating(["Grid.Column": "2"])
        let detect = XamlElement(id: -101, name: "ui:Button", attributes: [
            "Grid.Row": "0",
            "Grid.RowSpan": "2",
            "Grid.Column": "1",
            "Margin": "0,0,10,0",
            "Command": "{Binding DetectGenshinInstallPathCommand}",
            "Content": "{i18n:T 检测}",
            "Visibility": "{Binding ShowGenshinDetectButton, Converter={StaticResource BooleanToVisibilityConverter}}"
        ])
        row.children.insert(detect, at: browseIndex)
    }

    /// 移除未提供的触发入口，适配地图遮罩、传送和拾取的设置。
    private static func adaptTriggerSettings(in document: XamlElement) {
        if let story = document.first(where: { node in
            node.name == "StackPanel" && node.children.first?.content.contains(where: {
                XamlElement.binding($0["IsChecked"]) == "Config.AutoSkipConfig.RunBackgroundEnabled"
            }) == true
        }) {
            story.children.removeFirst()
            if story.children.first?.name == "Separator" { story.children.removeFirst() }
        }
        if let container = document.first(where: { $0.children.contains(where: { $0.name == "QuestVoiceCard" }) }) {
            container.children.removeAll { $0.name == "QuestVoiceCard" }
        }
        let maskEnabled = "Config.MapMaskConfig.Enabled"
        if let maskSettings = document.first(where: {
            $0.name == "StackPanel" && XamlElement.binding($0["IsEnabled"]) == maskEnabled
        }) {
            maskSettings.attributes.removeValue(forKey: "IsEnabled")
            maskSettings.children.append(XamlElement(id: maskSettings.id * -1, name: "ui:Button", attributes: [
                "Content": "{i18n:T 地图点位设置}",
                "Command": "{Binding OpenMapMaskSettingsCommand}",
                "Margin": "16,0,16,16",
                "HorizontalAlignment": "Left"
            ]))
        }
        if let modeStack = document.first(where: {
            $0.name == "StackPanel" && $0.children.contains(where: {
                $0["Visibility"]?.contains("IsWhitelistAutoPickMode") == true
            })
        }), let whitelistIndex = modeStack.children.firstIndex(where: {
            $0["Visibility"]?.contains("IsWhitelistAutoPickMode") == true
        }) {
            let visualSettings = "{Binding ShowVisualPickSettings, Converter={StaticResource BooleanToVisibilityConverter}}"
            let visualBindings: Set<String> = ["Config.AutoPickConfig.OcrEngine", "Config.AutoPickConfig.PickKey"]
            for row in modeStack.children where row.name == "Grid" {
                if row.content.compactMap({ XamlElement.binding($0["SelectedItem"]) }).contains(where: visualBindings.contains) {
                    row.attributes["Visibility"] = visualSettings
                }
            }
            modeStack.children.insert(XamlElement(
                id: -103,
                name: "macOS:PickFrameRateControl",
                attributes: ["Margin": "16", "Visibility": visualSettings]
            ), at: whitelistIndex + 1)
        }
        let fishingBinding = "Config.AutoFishingConfig.Enabled"
        let isHalfAutoFishing: (XamlElement) -> Bool = { card in
            card.name == "CardExpander" && card.property("Header")?.first(where: {
                XamlElement.binding($0["IsChecked"]) == fishingBinding
            }) != nil
        }
        if let container = document.first(where: { $0.children.contains(where: isHalfAutoFishing) }) {
            container.children.removeAll(where: isHalfAutoFishing)
        }
        updateDescendants(in: document) { element in
            if XamlElement.display(element["Text"]) == "根据选择的名单模式，自动按下 F 拾取/交互" {
                return element.updating(["Text": "{Binding AutoPickDescription}"])
            }
            if XamlElement.binding(element["IsChecked"]) == "Config.MapMaskConfig.MiniMapMaskEnabled" {
                return element.updating(["IsEnabled": "{Binding \(maskEnabled)}"])
            }
            if XamlElement.display(element["Text"]) == "在遮罩窗口中显示大地图位置与标点信息" {
                return element.updating(["Text": "{Binding MapMaskStatusText}"])
            }
            if XamlElement.display(element["Text"]) == "检测角色红血状态，自动使用便携营养袋回复生命值" {
                return element.updating(["Text": "{i18n:T 装备便携营养袋并将快捷使用小道具设为 Z，可自动恢复生命值或复活。}"])
            }
            if element.name == "TextBlock", let shortcut = element.content.first(where: {
                $0.name == "Hyperlink" && XamlElement.binding($0["Command"]) == "GoToHotKeyPageCommand"
            }) {
                return XamlElement(id: element.id, name: "ui:HyperlinkButton", attributes: [
                    "Grid.Row": element["Grid.Row"] ?? "0",
                    "Grid.Column": element["Grid.Column"] ?? "0",
                    "Padding": "0,2,8,2",
                    "Command": shortcut["Command"] ?? "",
                    "Content": "{Binding QuickTeleportHoldShortcutText}"
                ])
            }
            if element.name == "ComboBox",
               XamlElement.binding(element["SelectedItem"]) == "Config.AutoPickConfig.OcrEngine" {
                return element.updating(["Width": "132"])
            }
            if let text = XamlElement.display(element["Text"]),
               text == "Paddle可识别所有文字，速度慢，消耗少；Yap可识别部分文字，快且准，消耗大" {
                return element.updating([
                    "Text": "{i18n:T 自动切换优先尝试 Yap，再用 Paddle 或 Apple Vision 补判。手动选择时只使用所选引擎。}"
                ])
            }
            return nil
        }
    }

    /// macOS 始终使用原生截图流，移除 Windows 专用的管线开关整行。
    private static func adaptMusicGameSettings(in document: XamlElement) {
        let binding = "Config.AutoMusicGameConfig.UseCapturePipeline"
        guard let container = document.first(where: { $0.name == "StackPanel" && $0.children.contains(where: { row in
            row.name == "Grid" && row.children.contains(where: { XamlElement.binding($0["IsChecked"]) == binding })
        }) }) else { return }
        removeStartRows(in: container, toggleBindings: [binding], elementBindings: [])
    }

    /// 独立规则窗口使用自绘标题栏，并把底部按钮固定为原版尺寸。
    private static func adaptPickRuleWindow(in document: XamlElement) {
        updateDescendants(in: document) { element in
            if element.name == "TitleBar" {
                return element.updating(["Visibility": "Collapsed"])
            }
            guard element.name == "Button",
                  ["SaveCommand", "CancelCommand"].contains(XamlElement.binding(element["Command"])) else {
                return nil
            }
            return element.updating([
                "MinWidth": "88",
                "MinHeight": "32",
                "Height": "32",
                "VerticalAlignment": "Center"
            ])
        }
    }

    /// 把规则编辑区和操作行交给窗口分别布局，操作行始终占用底部的自然高度。
    static func pickRuleLayout(in document: XamlElement) -> (editor: XamlElement, footer: XamlElement?)? {
        guard let grid = document.content.first else { return nil }
        guard let footer = grid.content.first(where: { row in
            row["Grid.Row"] == "3" && row.first { XamlElement.binding($0["Command"]) == "SaveCommand" } != nil
        }) else { return (grid, nil) }

        let editor = grid.updating([:])
        editor.children.removeAll { $0 === footer }
        return (editor, footer)
    }

    /// 原地替换符合条件的后代；返回 nil 时继续向下查找。
    private static func updateDescendants(in node: XamlElement,
                                          transform: (XamlElement) -> XamlElement?) {
        for index in node.children.indices {
            if let replacement = transform(node.children[index]) {
                node.children[index] = replacement
            } else {
                updateDescendants(in: node.children[index], transform: transform)
            }
        }
    }
}
