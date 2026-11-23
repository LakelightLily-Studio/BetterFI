import SwiftUI

/// 主窗口沿用原版左侧入口、右侧页面和全局任务状态。
struct BetterGIWindowView: View {
    let model: GameProbeModel
    @State private var selection: BetterGISection? = .launch
    @State private var showsAutomation = false

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(BetterGISection.primary, id: \.self, content: sidebarItem)
                DisclosureGroup(isExpanded: $showsAutomation) {
                    ForEach(BetterGISection.automation, id: \.self, content: sidebarItem)
                } label: {
                    Label("全自动", systemImage: "gearshape.2")
                }
                ForEach(BetterGISection.tools, id: \.self, content: sidebarItem)
                Section {
                    ForEach(BetterGISection.footer, id: \.self, content: sidebarItem)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 156, ideal: 174, max: 220)
        } detail: {
            VStack(spacing: 0) {
                switch selection ?? .launch {
                case .launch:
                    LaunchView(model: model)
                case .triggers:
                    TriggerSettingsView(model: model)
                case .soloTasks:
                    SoloTasksView(model: model)
                case .tracking:
                    MapTrackingView(model: model)
                case .dispatcher:
                    MapDispatcherView(model: model)
                case .scripts:
                    MapScriptView(model: model)
                case .history:
                    MapRouteHistoryView(records: model.maps.records)
                case let page:
                    BetterGIPageLayout(title: page.rawValue) {
                        UnportedFeatureRow(title: page.rawValue, symbol: page.symbol)
                    }
                }

                Divider()
                HStack(spacing: 12) {
                    Label(model.hasGame ? "原神已连接" : "未连接原神", systemImage: model.hasGame ? "checkmark.circle" : "circle.dashed")
                        .fixedSize()
                    Divider().frame(height: 14)
                    Text(model.status)
                        .textSelection(.enabled)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .foregroundStyle(.secondary)
                    Button("停止当前任务", systemImage: "stop.fill", action: model.cancel)
                        .keyboardShortcut(.cancelAction)
                        .disabled(!model.isBusy && !model.maps.isRecording)
                }
                .font(.callout)
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .background(.bar)
            }
        }
        .frame(minWidth: 760, minHeight: 520)
        .task { model.refreshPermissions() }
    }

    private func sidebarItem(_ page: BetterGISection) -> some View {
        Label(page.rawValue, systemImage: page.symbol)
            .tag(page)
    }
}
