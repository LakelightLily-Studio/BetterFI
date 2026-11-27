import SwiftUI

/// 地图遮罩的资源筛选和数据源设置，列表可用键盘搜索与选择。
struct MapMaskSettingsView: View {
    let model: MapMaskModel
    let theme: FluentTheme
    @State private var query = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Picker("数据源", selection: Binding(get: { model.source }, set: { model.setSource($0) })) {
                    ForEach(MapMaskAPI.Source.allCases) { source in Text(source.rawValue).tag(source) }
                }
                if model.source == .hoyolab {
                    Picker("语言", selection: Binding(get: { model.language }, set: { model.setLanguage($0) })) {
                        ForEach(MapMaskAPI.Language.allCases) { language in Text(language.title).tag(language) }
                    }
                }
                Spacer()
                if model.loading {
                    ProgressView().controlSize(.small).accessibilityLabel("正在加载地图数据")
                }
            }
            TextField("搜索点位类型", text: $query)
                .modifier(FluentFieldStyle())
            HStack {
                Text("已选 \(model.selected.count) 类 · \(model.points.count) 个点位")
                    .foregroundStyle(theme.secondary)
                Spacer()
                Button("恢复隐藏点位（\(model.hidden.count)）", action: model.showHidden)
                    .disabled(model.hidden.isEmpty)
            }
            if let issue = model.issue {
                HStack {
                    Text(issue).foregroundStyle(theme.secondary)
                    Spacer()
                    Button("重试", action: model.reload)
                }
            } else if model.selected.isEmpty {
                Text("勾选至少一种点位，地图上才会出现标记。")
                    .foregroundStyle(theme.secondary)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(model.categories) { category in
                        let items = category.orderedChildren.filter {
                            query.isEmpty || category.name.localizedStandardContains(query)
                                || $0.name.localizedStandardContains(query)
                        }
                        if !items.isEmpty {
                            Section {
                                ForEach(items) { label in
                                    Toggle(isOn: Binding(get: { model.selected.contains(label.id) },
                                                         set: { model.setSelected($0, label: label.id) })) {
                                        Text(label.name)
                                        if let count = label.pointCount, count > 0 {
                                            Text(count.formatted()).foregroundStyle(theme.secondary)
                                        }
                                    }
                                    .toggleStyle(.checkbox)
                                    .padding(.vertical, 3)
                                }
                            } header: {
                                Text(category.name).fontWeight(.semibold).padding(.top, 8)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
            .background(theme.mica, in: .rect(cornerRadius: 7))
            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(theme.stroke).allowsHitTesting(false) }
            Text("切回原神时显示点位。大地图上按住 Option 查看或隐藏标记。")
                .foregroundStyle(theme.secondary)
        }
        .padding(18)
        .onAppear { model.loadIfNeeded(includeCatalog: true) }
    }
}
