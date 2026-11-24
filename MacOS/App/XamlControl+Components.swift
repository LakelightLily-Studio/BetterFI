import SwiftUI

extension XamlControl {
    @ViewBuilder func text(_ options: [String: String]) -> some View {
        let font = typography(options)
        let justification: TextAlignment = options["TextAlignment"] == "Center" ? .center
            : options["TextAlignment"] == "Right" ? .trailing : .leading
        let alignment: Alignment = justification == .center ? .center : justification == .trailing ? .trailing : .leading
        let inline = options["Text"] == nil && !children.isEmpty
        let content = inline
            ? inlineText(children)
            : Text(verbatim: presentation.raw(options["Text"] ?? options["Content"]) ?? node.literal)
        content
            .font(font)
            .multilineTextAlignment(justification)
            .lineLimit(options["TextTrimming"] != nil ? 1 : nil)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: alignment)
            .padding(resources.insets(options["Padding"]))
    }

    private func inlineText(_ elements: [XamlElement]) -> Text {
        Text(inlineRuns(elements, inherited: [:]))
    }

    /// 保留 Hyperlink 中各 Run 的独立字库和样式，链接命令仍覆盖整个文字与图标。
    private func inlineRuns(_ elements: [XamlElement], inherited: [String: String]) -> AttributedString {
        var formatted = AttributedString()
        for child in elements {
            if child.name == "LineBreak" {
                formatted += AttributedString("\n")
                continue
            }
            let options = presentation.settings(child)
            let formatting = inherited.merging(options.filter { key, _ in
                ["FontFamily", "FontWeight", "FontSize", "Foreground", "TextDecorations"].contains(key)
            }, uniquingKeysWith: { _, direct in direct })
            var run: AttributedString
            if child.content.isEmpty {
                run = AttributedString(presentation.text(child))
                if formatting["FontWeight"] != nil || formatting["FontSize"] != nil || formatting["FontFamily"] != nil {
                    run.font = typography(formatting)
                }
                if let color = resources.color(formatting["Foreground"]) { run.foregroundColor = color }
                if formatting["TextDecorations"] == "Underline" { run.underlineStyle = .single }
            } else {
                run = inlineRuns(child.content, inherited: formatting)
            }
            if child.name == "Hyperlink" {
                if let url = URL(string: options["NavigateUri"] ?? ""), url.scheme == "https" {
                    run.link = url
                } else if let command = XamlElement.binding(options["Command"]),
                          session.action(command, page: page) != nil {
                    run.link = URL(string: "bettergi-ui://command/\(command)")
                }
                if options["TextDecorations"] != "None" { run.underlineStyle = .single }
            }
            formatted += run
        }
        return formatted
    }

    func typography(_ options: [String: String]) -> Font {
        let reference: (CGFloat, Font.Weight)
        switch options["FontTypography"] {
        case "Caption": reference = (12, .regular)
        case "BodyStrong": reference = (14, .semibold)
        case "BodyLarge": reference = (18, .regular)
        case "Subtitle": reference = (20, .semibold)
        case "Title": reference = (28, .semibold)
        case "TitleLarge": reference = (40, .semibold)
        case "Display": reference = (68, .semibold)
        default: reference = (14, .regular)
        }
        let size = resources.number(options["FontSize"]) ?? reference.0
        let weight: Font.Weight
        switch options["FontWeight"] {
        case "Thin": weight = .thin
        case "Light": weight = .light
        case "Medium": weight = .medium
        case "SemiBold": weight = .semibold
        case "Bold", "ExtraBold": weight = .bold
        default: weight = reference.1
        }
        if options["FontFamily"]?.contains("FluentSystemIcons") == true {
            return .custom("FluentSystemIcons-Regular", fixedSize: size)
        }
        if options["FontFamily"] == "Consolas" { return .system(size: size, weight: weight, design: .monospaced) }
        return fluentFont(size, weight)
    }

    @ViewBuilder func card(_ options: [String: String]) -> some View {
        let expandable = node.name == "CardExpander" || node.name == "Expander"
        let header = node.property("Header")?.content ?? []
        let cardIcon = node.property("Icon")
        let padding = options["ContentPadding"].map(resources.insets) ??
            EdgeInsets(top: 16, leading: 14, bottom: 16, trailing: 14)
        let expanded = expandable ? session.expanded(presentation.key(node),
            default: presentation.isTrue(presentation.raw(options["IsExpanded"]))) : nil
        let fill = resources.color(options["Background"] ?? "{DynamicResource CardBackground}") ?? theme.card
        let hoverFill = resources.color("{DynamicResource CardBackgroundPointerOver}") ?? fill
        let outline = resources.color(options["BorderBrush"] ?? "{DynamicResource CardBorderBrush}") ?? theme.stroke
        let lineWidth = resources.number(options["BorderThickness"]) ?? 1
        let radius = resources.number(options["CornerRadius"] ?? "{DynamicResource ControlCornerRadius}") ?? 6
        FluentCard(expanded: expanded, hasIcon: cardIcon != nil || options["Icon"] != nil,
                   contentPadding: padding, fill: fill, hoverFill: hoverFill, outline: outline,
                   lineWidth: lineWidth, cornerRadius: radius) {
            icon(options["Icon"], property: cardIcon, size: 24)
        } header: {
            if header.isEmpty {
                Text(presentation.raw(options["Header"] ?? options["Content"]) ?? "")
            } else {
                group(header)
            }
        } contents: {
            group(children)
        }
    }

    @ViewBuilder func actionButton(_ options: [String: String]) -> some View {
        let config = buttonConfiguration(options)
        let style = buttonStyle(options, prominent: config.prominent)
        let action = config.action
        Button { action?() } label: {
            HStack(spacing: 8) {
                icon(config.icon, property: node.property("Icon"), size: 16)
                if let label = config.label { Text(label) }
                if config.label == nil {
                    if children.count == 1, let child = children.first, child.name == "SymbolIcon" {
                        icon(child)
                    } else if !children.isEmpty {
                        group(children)
                    }
                }
            }
            .font(typography(options))
            .frame(maxWidth: options["HorizontalAlignment"] == "Stretch" || options["Width"] != nil ? .infinity : nil)
        }
        .buttonStyle(style)
        .disabled(action == nil)
        .help(action == nil ? "未移植" : presentation.raw(options["ToolTip"]) ?? "")
        .accessibilityLabel(config.label ?? presentation.text(node))
    }

    private func buttonStyle(_ options: [String: String], prominent: Bool = false) -> FluentButtonStyle {
        let appearance: FluentButtonStyle.Appearance
        switch options["Appearance"] {
        case "Primary", "Accent": appearance = .accent
        case "Transparent": appearance = .navigation
        case "Secondary": appearance = page == "MusicPage" ? .standard : .navigation
        default: appearance = prominent ? .accent : node.name == "HyperlinkButton" ? .navigation : .standard
        }
        let insets = options["Padding"].map(resources.insets)
        return FluentButtonStyle(appearance: appearance, insets: insets,
                                 radius: resources.number(options["CornerRadius"]),
                                 width: resources.number(options["Width"]), height: resources.number(options["Height"]),
                                 showsDisabledAccent: page == "MusicPage" || page == "OneDragonFlowPage")
    }

    private func buttonConfiguration(_ options: [String: String])
        -> (label: String?, icon: String?, prominent: Bool, action: (() -> Void)?) {
        let command = XamlElement.binding(options["Command"])
        switch node.name {
        case "TwoStateButton":
            let active = presentation.isTrue(presentation.raw(options["IsChecked"]))
            let prefix = active ? "Disable" : "Enable"
            let path = XamlElement.binding(options[prefix + "Command"])
            return (presentation.raw(options[prefix + "Content"]), options[prefix + "Icon"], false,
                    session.action(path, page: page))
        case "SoloTaskButton":
            let isMusic = XamlElement.binding(options["State"]) == "SoloTaskStates[auto_music_game]"
            let running = isMusic && session.model.isMusicPlaying
            let available = isMusic && (!session.model.isBusy || running)
            let operation: (() -> Void)? = available ? {
                if running { session.model.cancel() } else { session.model.startMusicGame() }
            } : nil
            return (running ? "停止" : "启动", running ? "{ui:SymbolIcon Dismiss24}" : "{ui:SymbolIcon Play24}",
                    false, operation)
        default:
            return (presentation.raw(options["Content"] ?? options["Header"]),
                    options["Icon"], false, session.action(command, page: page))
        }
    }

    @ViewBuilder func toggle(_ options: [String: String]) -> some View {
        let binding = XamlElement.binding(options["IsChecked"])
        let checked = presentation.isTrue(presentation.raw(options["IsChecked"]))
        let label = presentation.raw(options["Content"] ?? options["Header"])
        if options["GroupName"] == "AutoPickMode", let binding {
            let mode: PickNameFilter.Mode = binding == "IsWhitelistAutoPickMode" ? .whitelist : .blacklist
            Button { session.selectPickMode(mode) } label: {
                HStack(spacing: 14) {
                    group(children).frame(maxWidth: .infinity, alignment: .leading)
                    Circle().strokeBorder(checked ? theme.accent : theme.strongStroke, lineWidth: 1.5)
                        .frame(width: 20, height: 20)
                        .overlay {
                            if checked { Circle().fill(theme.accent).frame(width: 10, height: 10) }
                        }
                        .accessibilityHidden(true)
                }
                .frame(minHeight: max(0, (resources.number(options["MinHeight"]) ?? 112) - 32))
            }
            .buttonStyle(FluentButtonStyle(appearance: .choice, selected: checked,
                                           insets: resources.insets(options["Padding"])))
            .accessibilityAddTraits(checked ? .isSelected : [])
        } else {
            let mapped = session.toggleBinding(binding)
            let style: FluentToggleStyle.Shape = node.name == "ToggleSwitch" ? .track : node.name == "CheckBox" ? .check : .radio
            Toggle(isOn: mapped ?? .constant(checked)) {
                if let label { Text(label) }
                if label == nil, !children.isEmpty { group(children) }
            }
            .toggleStyle(FluentToggleStyle(shape: style))
            .accessibilityLabel(label ?? "开关")
            .disabled(mapped == nil || (binding == "Config.AutoPickConfig.Enabled" &&
                                        session.model.isBusy && !session.model.isAutoPicking))
            .help(mapped == nil ? "未移植" : "")
        }
    }

    @ViewBuilder func field(_ options: [String: String]) -> some View {
        let key = node.name == "NumberBox" ? "Value" : "Text"
        let binding = XamlElement.binding(options[key])
        let input = session.textBinding(binding)
        let value = input ?? .constant(presentation.raw(options[key]) ?? "")
        let placeholder = presentation.raw(options["PlaceholderText"]) ?? ""
        let multiline = options["AcceptsReturn"] == "True" || node.name == "RichTextBox"

        Group {
            if binding == "Config.TriggerInterval" {
                let interval = Binding(get: { session.model.triggerInterval }, set: { session.model.setTriggerInterval($0) })
                TextField("触发器间隔（毫秒）", value: interval, format: .number.grouping(.never))
                    .modifier(FluentFieldStyle())
            } else if node.name == "PasswordBox" {
                SecureField(placeholder, text: value)
                    .modifier(FluentFieldStyle())
            } else if multiline {
                TextEditor(text: value)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .frame(minHeight: 70)
                    .background(theme.control, in: RoundedRectangle(cornerRadius: 6))
                    .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(theme.strongStroke, lineWidth: 1) }
            } else {
                TextField(placeholder, text: value)
                    .multilineTextAlignment(options["HorizontalContentAlignment"] == "Center" ? .center : .leading)
                    .modifier(FluentFieldStyle())
            }
        }
        .font(typography(options))
        .disabled((input == nil && binding != "Config.TriggerInterval") || options["IsReadOnly"] == "True")
        .help(input == nil && binding != "Config.TriggerInterval" && options["IsReadOnly"] != "True" ? "未移植" : "")
    }

    @ViewBuilder func combo(_ options: [String: String]) -> some View {
        let list = children.filter { ["ComboBoxItem", "String"].contains($0.name) }
        let selectedBinding = XamlElement.binding(options["SelectedItem"] ?? options["SelectedValue"] ?? options["Text"])
        let selection = presentation.raw(options["SelectedItem"] ?? options["SelectedValue"] ?? options["Text"])
        let index = Int(presentation.raw(options["SelectedIndex"]) ?? "") ?? 0
        let label = selection ?? (list.indices.contains(index) ? presentation.text(list[index]) : "")
        if selectedBinding == "Config.AutoPickConfig.PickKey" {
            FluentFlyout(action: "选择拾取按键") {
                Text(session.model.autoPickKey)
            } contents: {
                ForEach(GameProbeModel.autoPickKeys, id: \.self) { key in
                    Button {
                        session.model.setAutoPickKey(key)
                    } label: {
                        HStack {
                            Text(key)
                            Spacer(minLength: 24)
                            if session.model.autoPickKey == key {
                                FluentIcon(symbol: "Checkmark16", size: 14)
                            }
                        }
                        .padding(.horizontal, 8)
                        .frame(minWidth: 76, minHeight: 32)
                    }
                    .buttonStyle(FluentButtonStyle(appearance: .navigation))
                }
            }
        } else {
            Button {} label: {
                HStack(spacing: 8) {
                    Text(label)
                    Spacer(minLength: 8)
                    FluentIcon(symbol: "ChevronDown12", size: 12)
                }
                .frame(minWidth: 62)
            }
            .buttonStyle(buttonStyle(options))
            .disabled(true)
            .help("未移植")
        }
    }

    @ViewBuilder func flyout(_ options: [String: String]) -> some View {
        let entries = node.property("Flyout")?.first("ContextMenu")?.children ?? children
        let label = presentation.raw(options["Content"] ?? options["Header"]) ?? ""
        FluentFlyout(action: label) {
            icon(options["Icon"], property: node.property("Icon"))
            if !label.isEmpty { Text(label) }
        } contents: {
            ForEach(entries, id: \.id) { entry in
                if entry.name == "Separator" {
                    Divider()
                } else {
                    XamlFlyoutEntry(element: entry, presentation: presentation)
                }
            }
        }
        .disabled(entries.isEmpty)
    }

    @ViewBuilder func slider(_ options: [String: String]) -> some View {
        let min = resources.number(options["Minimum"]) ?? 0
        let max = resources.number(options["Maximum"]) ?? 100
        let resolved = Double(presentation.raw(options["Value"]) ?? "") ?? Double(min)
        let fraction = max > min ? ((CGFloat(resolved) - min) / (max - min)).clamped(to: 0...1) : 0
        let isPlayback = XamlElement.markup(options["Style"])?.value == "PlaybackSliderStyle"
        if isPlayback {
            GeometryReader { geometry in
                let width = geometry.size.width
                let track = resources.color("{DynamicResource ScrollBarThumbFill}") ?? theme.secondary
                Capsule().fill(track.opacity(0.38)).frame(height: 4)
                    .overlay(alignment: .leading) {
                        Capsule().fill(theme.accent).frame(width: width * fraction)
                    }
                    .overlay(alignment: .leading) {
                        Circle().fill(theme.color(0x0067C0))
                            .overlay { Circle().strokeBorder(theme.text, lineWidth: 1.5) }
                            .frame(width: 12, height: 12)
                            .offset(x: width * fraction - 6)
                    }
                    .frame(height: 26)
            }
            .frame(height: 26)
            .accessibilityLabel("播放进度")
            .accessibilityValue(String(resolved))
            .help("未移植")
        } else {
            GeometryReader { geometry in
                let width = geometry.size.width
                Capsule().fill(theme.strongStroke).frame(height: 4)
                    .overlay(alignment: .leading) {
                        Capsule().fill(theme.accent.opacity(0.55)).frame(width: width * fraction)
                    }
                    .overlay(alignment: .leading) {
                        Circle().fill(theme.flyout)
                            .overlay { Circle().strokeBorder(theme.strongStroke) }
                            .frame(width: 18, height: 18)
                            .overlay { Circle().fill(theme.accent.opacity(0.55)).frame(width: 9, height: 9) }
                            .offset(x: Swift.max(0, width - 18) * fraction)
                    }
                    .frame(height: 20)
            }
            .frame(minWidth: 70, idealWidth: 140, maxWidth: 240, minHeight: 20, maxHeight: 20)
            .accessibilityLabel("滑块")
            .accessibilityValue(String(resolved))
            .help("未移植")
        }
    }

    @ViewBuilder func progress(_ options: [String: String]) -> some View {
        let value = Double(presentation.raw(options["Value"] ?? options["Progress"]) ?? "") ?? 0
        if node.name == "ProgressRing" {
            if presentation.isTrue(presentation.raw(options["IsIndeterminate"])) {
                ProgressView().controlSize(.small).tint(theme.accent)
            } else {
                Circle().trim(from: 0, to: value.clamped(to: 0...100) / 100)
                    .stroke(theme.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 22, height: 22)
            }
        } else if presentation.isTrue(presentation.raw(options["IsIndeterminate"])) {
            ProgressView().tint(theme.accent)
        } else {
            GeometryReader { geometry in
                Capsule().fill(theme.strongStroke)
                    .overlay(alignment: .leading) {
                        Capsule().fill(theme.accent).frame(width: geometry.size.width * value.clamped(to: 0...100) / 100)
                    }
            }
            .frame(height: 4)
        }
    }

    @ViewBuilder func tabs(_ options: [String: String]) -> some View {
        let items = children.filter { $0.name == "TabItem" }
        let selected = session.tab(presentation.key(node), default: Int(presentation.raw(options["SelectedIndex"]) ?? "") ?? 0)
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    let name = presentation.raw(item["Header"]) ?? item.property("Header").map(presentation.text) ?? ""
                    Button { selected.wrappedValue = index } label: {
                        Text(name)
                            .padding(.horizontal, 12)
                            .frame(height: 36)
                            .overlay(alignment: .bottom) {
                                if selected.wrappedValue == index {
                                    Capsule().fill(theme.accent).frame(width: 18, height: 3)
                                }
                            }
                    }
                    .buttonStyle(FluentButtonStyle(appearance: .navigation))
                    .accessibilityAddTraits(selected.wrappedValue == index ? .isSelected : [])
                }
                Spacer(minLength: 0)
            }
            if items.indices.contains(selected.wrappedValue) {
                group(items[selected.wrappedValue].content)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }
}

private struct XamlFlyoutEntry: View {
    let element: XamlElement
    let presentation: XamlPresentation
    @Environment(\.dismissFluentFlyout) private var dismiss

    var body: some View {
        let command = XamlElement.binding(element["Command"])
        let action = presentation.session.action(command, page: presentation.page)
        Button {
            dismiss()
            action?()
        } label: {
            HStack(spacing: 8) {
                if let icon = XamlElement.markup(element["Icon"]), icon.kind == "ui:SymbolIcon" {
                    FluentIcon(symbol: icon.value, size: 16)
                }
                Text(presentation.text(element)).font(fluentFont())
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 8)
            .frame(minWidth: 120, minHeight: 32, alignment: .leading)
        }
        .buttonStyle(FluentButtonStyle(appearance: .navigation))
        .disabled(action == nil)
        .help(action == nil ? "未移植" : "")
    }
}

private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self { min(range.upperBound, max(self, range.lowerBound)) }
}
