import SwiftUI

/// 按类别或关键词查找官方路线，用户选择后才下载正文。
struct MapRouteRepositoryView: View {
    let session: WindowsUISession
    @State private var catalog: MapRouteRepository.Catalog?
    @State private var category = ""
    @State private var query = ""
    @State private var selection: String?
    @State private var requestedRoute: String?
    @State private var isLoading = true
    @State private var indexError: String?
    @State private var feedback: String?
    @State private var loadID = UUID()

    private var visibleEntries: [MapRouteRepository.Entry] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return (catalog?.entries ?? []).filter { entry in
            (category.isEmpty || category == entry.category) &&
                (search.isEmpty || entry.id.localizedStandardContains(search) || entry.author.localizedStandardContains(search))
        }
    }

    private var categories: [String] { Set(catalog?.entries.map(\.category) ?? []).sorted() }

    var body: some View {
        let entries = visibleEntries
        let selected = entries.first { $0.id == selection }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("类别", selection: $category) {
                    Text("全部").tag("")
                    ForEach(categories, id: \.self) { Text($0).tag($0) }
                }
                TextField("搜索路线或作者", text: $query)
                    .modifier(FluentFieldStyle())
                Button("刷新") { loadID = UUID() }.disabled(isLoading || requestedRoute != nil)
            }
            if isLoading {
                ProgressView("正在读取官方路线索引…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let indexError {
                ContentUnavailableView("无法读取路线索引", systemImage: "exclamationmark.triangle", description: Text(indexError))
            } else if entries.isEmpty {
                ContentUnavailableView("没有符合条件的路线", systemImage: "magnifyingglass")
            } else {
                List(entries, selection: $selection) { entry in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.fileName).lineLimit(1)
                        Text(entry.folder).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .tag(entry.id)
                }
                .scrollContentBackground(.hidden)
                .border(.secondary.opacity(0.25))
            }
            if let selected {
                if !selected.author.isEmpty { Text("作者 \(selected.author)").font(.caption).foregroundStyle(.secondary) }
                if !selected.description.isEmpty { Text(selected.description).font(.caption).lineLimit(3) }
            }
            if let feedback { Text(feedback).font(.caption).foregroundStyle(.secondary) }
            HStack {
                Link("在 GitHub 查看仓库", destination: MapRouteRepository.homepage)
                Spacer()
                if requestedRoute != nil { ProgressView().controlSize(.small) }
                Button("下载并导入") { requestedRoute = selected?.id }
                    .disabled(selected == nil || requestedRoute != nil || isLoading || session.model.soloTaskStartBlockReason != nil)
            }
        }
        .padding(18)
        .frame(width: 700, height: 500)
        .task(id: loadID) { await loadCatalog() }
        .task(id: requestedRoute) {
            if let requestedRoute { await importRoute(requestedRoute) }
        }
    }

    private func loadCatalog() async {
        isLoading = true
        indexError = nil
        feedback = nil
        do {
            let updated = try await MapRouteRepository.load()
            try Task.checkCancellation()
            catalog = updated
            if !categories.contains(category) { category = "" }
        } catch {
            guard !Task.isCancelled else { return }
            indexError = error.localizedDescription
            selection = nil
            catalog = nil
        }
        isLoading = false
    }

    private func importRoute(_ id: String) async {
        guard let catalog, let entry = catalog.entries.first(where: { $0.id == id }) else { return }
        defer { requestedRoute = nil }
        feedback = nil
        do {
            let route = try await MapRouteRepository.download(entry, revision: catalog.revision)
            try Task.checkCancellation()
            let imported = try MapRouteLibrary.importRoute(route, named: entry.fileName,
                                                          subdirectory: entry.folder.isEmpty ? nil : entry.folder)
            session.refreshRoutes()
            feedback = "已导入 \(imported)"
        } catch {
            if !Task.isCancelled { feedback = error.localizedDescription }
        }
    }
}
