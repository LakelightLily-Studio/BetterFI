import SwiftUI

struct PathingSettingsPanel: View {
    @Bindable var workspace: MapWorkspace
    let theme: FluentTheme
    let popup: FluentPopupCenter
    /// 禁用仅能通过识图确认的路线动作，保留用户原版配置。
    let scheme: GameControlScheme
    private let roles = ["循环短E", "循环长E", "作为主要行走角色"]
    private let timings = ["任何路径点", "只在传送点", "不回复"]
    private let actions = ["纳西妲采集", "水元素采集", "雷元素采集", "风元素采集", "火元素采集"]
    private static let materials: [String] = {
        guard let url = Bundle.main.resourceURL, let rules = try? PickNameRules(resources: url) else { return ["全部"] }
        return ["全部"] + rules.whitelist.sorted()
    }()

    var body: some View {
        FluentScrollView(axes: [.vertical, .horizontal]) {
            VStack(alignment: .leading, spacing: 10) {
                Text("地图追踪设置（相关配置优先级从高到低）").font(fluentFont(16, .semibold)).padding(.leading, 10)
                card {
                    Text("队伍切换设置（路径中存在符合条件的动作、采集物的情况下，自动切换至对应队伍）").font(fluentFont(14, .semibold))
                    ForEach($workspace.options.partyRules) { $rule in
                        HStack(spacing: 10) {
                            grip(rule.id)
                            select("条件", ["采集物","动作"], rule.subject == .action ? "动作" : "采集物", 100) {
                                rule.subject = $0 == "动作" ? .action : .material
                                rule.matches = ""
                            }
                            select("匹配", ["包含"], "包含", 80) { _ in }
                            MultipleNames(value: $rule.matches, choices: rule.subject == .action ? actions : Self.materials, theme: theme)
                            Text("则切换到队伍").foregroundStyle(theme.tertiary)
                            TextField("队伍名称", text: $rule.team).modifier(FluentFieldStyle()).frame(minWidth: 160)
                            Button("删除") { workspace.options.partyRules.removeAll { $0.id == rule.id } }
                        }.dropDestination(for: String.self) { ids, _ in reorder(ids, before: rule.id, in: &workspace.options.partyRules) }
                    }
                    Button("+ 添加条件") { workspace.options.partyRules.append(.init(subject: .material)) }
                }
                card {
                    Text("角色设置（存在多个符合条件的角色情况下，优先使用游戏内编队编号更小的）").font(fluentFont(14, .semibold))
                    ForEach($workspace.options.avatarRules) { $rule in
                        HStack(spacing: 10) {
                            grip(rule.id)
                            select("条件", ["队伍中角色"], "队伍中角色", 145) { _ in }
                            select("匹配", ["包含"], "包含", 80) { _ in }
                            MultipleNames(value: $rule.names, choices: CombatStrategyLibrary.routeAvatarNames, theme: theme)
                            Text("则角色执行").foregroundStyle(theme.tertiary)
                            select("执行方式", roles, roles[rule.role == .tap ? 0 : rule.role == .hold ? 1 : 2], 172) {
                                rule.role = $0 == roles[0] ? .tap : $0 == roles[1] ? .hold : .walking
                            }
                            Spacer(minLength: 0)
                            Button("删除") { workspace.options.avatarRules.removeAll { $0.id == rule.id } }
                        }.dropDestination(for: String.self) { ids, _ in reorder(ids, before: rule.id, in: &workspace.options.avatarRules) }
                    }
                    Button("+ 添加条件") { workspace.options.avatarRules.append(.init()) }
                }
                setting("BoxToolbox24", "使用小道具的间隔时间（毫秒）", "在移动期间自动使用小道具，填0为不使用") {
                    TextField("0", value: $workspace.options.gadgetIntervalMs, format: .number.grouping(.never))
                        .modifier(FluentFieldStyle()).frame(width: 110)
                }
                setting("Food24", "开启自动吃药", scheme == .faritone ? "Faritone 暂不能确认营养袋，路线会跳过自动吃药" : "检测到红血状态时自动使用便携营养袋") {
                    Toggle("", isOn: Binding(get: { scheme == .betterGI && workspace.options.routeAutoEat == true },
                                              set: { workspace.options.routeAutoEat = $0 })).labelsHidden().accessibilityLabel("开启自动吃药")
                        .disabled(scheme == .faritone)
                }
                setting("HeartPulse24", "低血量回复时机", "选择低血量时的回复策略：任何路径点/只在传送点/不回复") {
                    select("低血量回复时机", timings, timings[!workspace.options.recoverAtStatue ? 2 : workspace.options.healOnlyAtTeleport ? 1 : 0], 144) {
                        workspace.options.recoverAtStatue = $0 != timings[2]
                        workspace.options.healOnlyAtTeleport = $0 == timings[1]
                    }
                }
                card {
                    DisclosureGroup("macOS 路线运行选项") {
                        MapRouteSettingsView(options: $workspace.options, embedded: true) {}
                    }
                }
            }
            .frame(minWidth: 940).padding(.horizontal, 12).padding(.vertical, 8)
            .onChange(of: workspace.options.partyRules) { workspace.options.conditionsEnabled = true }
            .onChange(of: workspace.options.avatarRules) { workspace.options.conditionsEnabled = true }
        }
    }

    private func grip(_ id: UUID) -> some View {
        FluentIcon(symbol: "ReOrderDotsVertical24", size: 20).frame(width: 24, height: 32)
            .contentShape(Rectangle()).draggable(id.uuidString).help("拖动调整优先级")
    }
    private func reorder<T: Identifiable>(_ ids: [String], before id: UUID, in array: inout [T]) -> Bool where T.ID == UUID {
        guard let source = array.firstIndex(where: { $0.id.uuidString == ids.first }),
              let target = array.firstIndex(where: { $0.id == id }), source != target else { return false }
        let item = array.remove(at: source)
        array.insert(item, at: target)
        return true
    }
    private func select(_ title: String, _ values: [String], _ selection: String, _ width: CGFloat,
                        change: @escaping (String) -> Void) -> some View {
        FluentComboBox(title: title, options: values, selection: selection, style: FluentButtonStyle(),
                       popupCenter: popup, select: change).frame(width: width)
    }
    private func card<C: View>(@ViewBuilder _ contents: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10, content: contents)
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background { FluentCardBackground(theme: theme).clipShape(.rect(cornerRadius: 8)) }
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(theme.stroke) }
    }
    private func setting<C: View>(_ symbol: String, _ title: String, _ description: String, @ViewBuilder control: () -> C) -> some View {
        card {
            HStack(spacing: 14) {
                FluentIcon(symbol: symbol, size: 24)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                    Text(description).foregroundStyle(theme.tertiary)
                }
                Spacer()
                control().padding(.trailing, 36)
            }
        }
    }
}

private struct MultipleNames: View {
    @Binding var value: String
    let choices: [String]
    let theme: FluentTheme
    @State private var search = ""
    @State private var open = false
    private var selected: [String] {
        value.split { "、,，".contains($0) }.map { $0.trimmingCharacters(in: .whitespaces) }
    }
    var body: some View {
        Button {
            search = ""
            open.toggle()
        } label: {
            HStack {
            Text(value.isEmpty ? "请选择" : value)
                .lineLimit(1).minimumScaleFactor(0.72).truncationMode(.tail)
                Spacer()
                FluentIcon(symbol: "ChevronDown24", size: 11)
            }
        }.frame(width: 300).help(value.isEmpty ? "请选择" : value)
        .popover(isPresented: $open) {
            VStack {
                TextField("搜索", text: $search).modifier(FluentFieldStyle())
                FluentScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(Set(choices + selected)).sorted().filter { search.isEmpty || $0.localizedStandardContains(search) }, id: \.self) { name in
                            Button {
                                value = (selected.contains(name) ? selected.filter { $0 != name } : selected + [name]).joined(separator: "、")
                            } label: {
                                HStack {
                                    FluentIcon(symbol: selected.contains(name) ? "CheckboxChecked24" : "CheckboxUnchecked24", size: 18)
                                    Text(name)
                                    Spacer()
                                }.frame(height: 30)
                            }.buttonStyle(FluentButtonStyle(appearance: .navigation, selected: selected.contains(name)))
                        }
                    }
                }
            }.padding(8).frame(width: 300, height: 300).background(theme.flyout)
        }
    }
}
