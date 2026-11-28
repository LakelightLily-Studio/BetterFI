import AppKit
import Observation

/// 保存资源筛选，并在设置与游戏浮窗之间提供同一套点位。
@MainActor
@Observable
final class MapMaskModel {
    private static let prefix = "MapMask."
    private let api = MapMaskAPI()
    private let defaults = UserDefaults.standard

    var enabled = UserDefaults.standard.bool(forKey: "MapMask.Enabled") {
        didSet { defaults.set(enabled, forKey: Self.prefix + "Enabled") }
    }
    var miniMapEnabled = UserDefaults.standard.bool(forKey: "MapMask.MiniMapEnabled") {
        didSet { defaults.set(miniMapEnabled, forKey: Self.prefix + "MiniMapEnabled") }
    }
    private(set) var source = MapMaskAPI.Source(rawValue: UserDefaults.standard.string(forKey: "MapMask.Source") ?? "") ?? .miyoushe
    private(set) var language = MapMaskAPI.Language(rawValue: UserDefaults.standard.string(forKey: "MapMask.Language") ?? "") ?? .english

    private(set) var categories: [MapMaskAPI.Label] = []
    private(set) var selected = Set<Int>()
    private(set) var hidden = Set<Int>()
    private(set) var points: [MapMaskAPI.Point] = []
    private(set) var waypointCorrections: [Int: MapTeleportCatalog.Destination] = [:]
    private(set) var labels: [Int: MapMaskAPI.Label] = [:]
    private(set) var icons: [Int: NSImage] = [:]
    private(set) var loading = false
    private(set) var issue: String?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var iconTask: Task<Void, Never>?

    var dataset: MapMaskAPI.Dataset { .init(source: source, language: language) }

    init() { restoreSelection() }

    func setSource(_ value: MapMaskAPI.Source) {
        guard value != source else { return }
        source = value
        defaults.set(value.rawValue, forKey: Self.prefix + "Source")
        resetDataset()
    }

    func setLanguage(_ value: MapMaskAPI.Language) {
        guard value != language else { return }
        language = value
        defaults.set(value.rawValue, forKey: Self.prefix + "Language")
        if source == .hoyolab { resetDataset() }
    }

    func loadIfNeeded(includeCatalog: Bool = false) {
        guard loadTask == nil, categories.isEmpty || issue != nil,
              includeCatalog || !selected.isEmpty else { return }
        reload()
    }

    func setSelected(_ value: Bool, label: Int) {
        if value { selected.insert(label) }
        else { selected.remove(label) }
        defaults.set(selected.sorted(), forKey: key("Selected"))
        points.removeAll { !selected.contains($0.labelId) }
        reload()
    }

    func hide(_ id: Int) {
        hidden.insert(id)
        defaults.set(hidden.sorted(), forKey: key("Hidden"))
    }

    func showHidden() {
        hidden.removeAll()
        defaults.removeObject(forKey: key("Hidden"))
    }

    func detail(for point: Int) async throws -> MapMaskAPI.Detail {
        try await api.detail(for: dataset, point: point)
    }

    func reload() {
        loadTask?.cancel()
        let dataset = dataset
        let selection = selected
        loading = true
        issue = nil
        loadTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if !Task.isCancelled {
                    loading = false
                    loadTask = nil
                }
            }
            do {
                let tree = try await api.labels(for: dataset)
                try Task.checkCancellation()
                categories = tree
                let groups = tree.filter { $0.orderedChildren.contains(where: { selection.contains($0.id) }) }
                var pointByID: [Int: MapMaskAPI.Point] = [:]
                var labelByID: [Int: MapMaskAPI.Label] = [:]
                for parent in groups {
                    for label in parent.orderedChildren where selection.contains(label.id) {
                        labelByID[label.id] = label
                    }
                    let result = try await api.points(for: dataset, parent: parent.id)
                    try Task.checkCancellation()
                    for point in result where selection.contains(point.labelId) {
                        pointByID[point.id] = point
                    }
                }
                let loaded = pointByID.values.sorted { $0.id < $1.id }
                let corrections = await api.waypointCorrections(for: loaded)
                try Task.checkCancellation()
                waypointCorrections = corrections
                points = loaded
                labels = labelByID
                loadIcons(labelByID)
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
        }
    }

    private func loadIcons(_ labels: [Int: MapMaskAPI.Label]) {
        iconTask?.cancel()
        let missing = labels.values.filter { icons[$0.id] == nil }
        iconTask = Task { [weak self, api] in
            for label in missing {
                guard !Task.isCancelled else { return }
                guard let url = label.iconURL, let data = await api.icon(url), !Task.isCancelled else { continue }
                self?.icons[label.id] = NSImage(data: data)
            }
        }
    }

    private func resetDataset() {
        iconTask?.cancel()
        categories = []
        points = []
        waypointCorrections = [:]
        labels = [:]
        icons = [:]
        restoreSelection()
        reload()
    }

    private func key(_ suffix: String) -> String { Self.prefix + dataset.storageKey + "." + suffix }

    private func restoreSelection() {
        selected = Set(defaults.array(forKey: key("Selected")) as? [Int] ?? [MapMaskAPI.Point.waypointLabelID])
        hidden = Set(defaults.array(forKey: key("Hidden")) as? [Int] ?? [])
    }
}
