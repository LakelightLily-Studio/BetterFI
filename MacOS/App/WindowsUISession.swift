import AppKit
import Observation
import SwiftUI

/// 只把 macOS 已有功能绑定到 Windows UI 命令，其他命令保留禁用占位。
@MainActor
@Observable
final class WindowsUISession {
    enum Dialog: String, Identifiable {
        case routes, routeSettings, scripts, dispatcher
        var id: String { rawValue }
    }

    let model: GameProbeModel
    private let openCapturePicker: (CaptureWindowPicker.Purpose) -> Void
    private let openPickRules: (PickNameFilter.Mode) -> Void
    var closePickRules: (() -> Void)?
    var dialog: Dialog?
    var banner: URL?
    var selectedGroupID: UUID?
    var selectedEntryID: UUID?
    var selectedRouteFile: URL?
    var selectedRecordID: UUID?
    private(set) var routeFiles: [URL] = []

    var selectedGroup: MapDispatchGroup? {
        model.maps.groups.first { $0.id == selectedGroupID } ?? model.maps.groups.first
    }

    private var selectedRecord: MapRouteRunRecord? {
        model.maps.records.first { $0.id == selectedRecordID }
    }
    private var pageChoices: [String: Bool] = [:]
    private var tabChoices: [String: Int] = [:]
    private var pickDraft = PickDraft()
    private var pickRuleMode: PickNameFilter.Mode?

    init(model: GameProbeModel, openCapturePicker: @escaping (CaptureWindowPicker.Purpose) -> Void,
         openPickRules: @escaping (PickNameFilter.Mode) -> Void = { _ in }) {
        self.model = model
        self.openCapturePicker = openCapturePicker
        self.openPickRules = openPickRules
    }

    func expanded(_ key: String, default initial: Bool) -> Binding<Bool> {
        Binding(get: { self.pageChoices[key] ?? initial }, set: { self.pageChoices[key] = $0 })
    }

    func tab(_ key: String, default initial: Int) -> Binding<Int> {
        Binding(get: { self.tabChoices[key] ?? initial }, set: { self.tabChoices[key] = $0 })
    }

    func value(_ binding: String?, page: String) -> String? {
        guard let binding else { return nil }
        switch binding {
        case "IsTriggerButtonChecked", "TaskDispatcherEnabled": return String(model.captureStarted)
        case "CanManuallyAttachCapture": return String(!model.captureStarted && !model.isBusy)
        case "Config.AutoPickConfig.Enabled": return String(model.autoPickEnabled)
        case "Config.AutoPickConfig.OcrEngine": return "PaddleOCR"
        case "InferenceRuntimeStatusText": return "Apple Vision"
        case "Config.CaptureMode", "Config.GameCaptureConfig.CaptureMode": return "ScreenCaptureKit"
        case "Config.AutoPickConfig.PickKey": return model.autoPickKey
        case "GameAvailabilityText": return model.gameAvailabilityText
        case "Config.TriggerInterval": return String(model.triggerInterval)
        case "Config.GenshinStartConfig.LinkedStartEnabled": return String(model.linkedStartEnabled)
        case "GenshinInstallStatusText": return model.genshinInstallStatusText
        case "ShowGenshinDetectButton": return String(model.showsGenshinDetectButton)
        case "IsBlacklistAutoPickMode": return String(model.pickFilterMode == .blacklist)
        case "IsWhitelistAutoPickMode": return String(model.pickFilterMode == .whitelist)
        case "IsChildSessionEntryVisible", "IsPrimary", "IsRoot": return "true"
        case "IsWebViewInstance", "IsCloudWebEntryVisible", "IsDrawerOpen", "DrawerVm.IsDrawerOpen": return "false"
        case "SelectedScriptGroup", "SelectedScriptGroup.Name": return selectedGroup?.name
        case "HasSelectedRun": return String(selectedRecord != nil)
        case "HasRuns", "HasAnyRuns": return String(!model.maps.records.isEmpty)
        case "Runs.Count": return String(model.maps.records.count)
        case "EmptyText": return model.maps.records.isEmpty ? "暂无执行记录" : ""
        case "DataContext.ShowPlanTitle": return "true"
        case "SubtitleText": return selectedRecord.map {
            [$0.account, $0.endedAt.formatted(date: .numeric, time: .standard)].filter { !$0.isEmpty }.joined(separator: " · ")
        }
        case "StatusIcon": return selectedRecord.map { $0.succeeded ? "CheckmarkCircle24" : "ErrorCircle24" }
        case "StatusKind": return selectedRecord.map { $0.succeeded ? "succeeded" : "failed" }
        case "DetailMessage": return selectedRecord?.detail
        case "PlanName", "RunName": return page == "PuloniaTaskHistoryPage" ? selectedRecord?.route : nil
        case "StatusText" where page == "PuloniaTaskHistoryPage": return selectedRecord.map { $0.succeeded ? "成功" : "失败" }
        case "SummaryText", "ResultSummary": return page == "PuloniaTaskHistoryPage" ? selectedRecord?.detail : nil
        case "HasNoAccounts" where page == "AccountRecordsPage": return "true"
        case "HasScriptGroups": return String(!model.maps.groups.isEmpty)
        case "PickText": return pickDraft.pick
        case "DoNotPickText": return pickDraft.exclude
        case "FuzzyDoNotPickText": return pickDraft.fuzzy
        case "PickEnabled": return String(pickDraft.pickEnabled)
        case "DoNotPickEnabled": return String(pickDraft.excludeEnabled)
        case "StatusText" where page == "HomePage": return model.status
        default: return nil
        }
    }

    func textBinding(_ path: String?) -> Binding<String>? {
        switch path {
        case "PickText": return Binding(get: { self.pickDraft.pick }, set: { self.pickDraft.pick = $0 })
        case "DoNotPickText": return Binding(get: { self.pickDraft.exclude }, set: { self.pickDraft.exclude = $0 })
        case "FuzzyDoNotPickText": return Binding(get: { self.pickDraft.fuzzy }, set: { self.pickDraft.fuzzy = $0 })
        default: return nil
        }
    }

    func toggleBinding(_ path: String?) -> Binding<Bool>? {
        switch path {
        case "Config.GenshinStartConfig.LinkedStartEnabled":
            return Binding(get: { self.model.linkedStartEnabled }, set: { self.model.linkedStartEnabled = $0 })
        case "Config.AutoPickConfig.Enabled":
            return Binding(get: { self.model.autoPickEnabled }, set: { self.model.setAutoPickEnabled($0) })
        case "PickEnabled": return Binding(get: { self.pickDraft.pickEnabled }, set: { self.pickDraft.pickEnabled = $0 })
        case "DoNotPickEnabled": return Binding(get: { self.pickDraft.excludeEnabled }, set: { self.pickDraft.excludeEnabled = $0 })
        default: return nil
        }
    }

    func action(_ name: String?, page: String) -> (() -> Void)? {
        guard let name else { return nil }
        if let url = Self.documentation[name] { return { NSWorkspace.shared.open(url) } }
        switch name {
        case "StartTriggerCommand" where !model.isBusy:
            return model.startCapture
        case "StopTriggerCommand":
            return model.stopCapture
        case "StartCaptureTestCommand":
            return { self.openCapturePicker(.test) }
        case "ManualPickWindowCommand":
            return { self.openCapturePicker(.manual) }
        case "SelectInstallPathCommand":
            return model.selectGenshinInstallPath
        case "DetectGenshinInstallPathCommand":
            return model.detectGenshinInstallPath
        case "OpenBlacklistModeConfigCommand":
            return { self.openPickRules(.blacklist) }
        case "OpenWhitelistModeConfigCommand":
            return { self.openPickRules(.whitelist) }
        case "SaveCommand" where page.hasPrefix("AutoPick"):
            return savePickRules
        case "CancelCommand" where page.hasPrefix("AutoPick"):
            return { self.closePickRules?() }
        case "OpenDevToolsCommand" where page == "MapPathingPage":
            return { self.dialog = .routes }
        case "OpenSettingsCommand" where page == "MapPathingPage":
            return { self.dialog = .routeSettings }
        case "OpenScriptsFolderCommand" where page == "MapPathingPage":
            return openRoutesFolder
        case "OpenScriptsFolderCommand" where page == "JsListPage":
            return { self.dialog = .scripts }
        case "AddScriptGroupCommand" where !model.isBusy:
            return addGroup
        case "StartScriptGroupCommand" where !model.isBusy && !model.maps.isRecording:
            guard let group = selectedGroup, group.entries.contains(where: \.enabled) else { return nil }
            return { self.model.startMapGroup(group) }
        case "OpenScriptGroupSettingsCommand", "AddJsScriptCommand", "AddPathingCommand",
             "RenameScriptGroupCommand", "CopyScriptGroupCommand", "DeleteScriptGroupCommand":
            return { self.dialog = .dispatcher }
        case "ChangeBannerImageCommand":
            return changeBanner
        case "ResetBannerImageCommand":
            return { self.banner = nil }
        default: return nil
        }
    }

    func refreshRoutes() {
        guard let files = FileManager.default.enumerator(at: MapRouteLibrary.routes,
                                                        includingPropertiesForKeys: [.isRegularFileKey],
                                                        options: [.skipsHiddenFiles]) else {
            routeFiles = []
            return
        }
        routeFiles = files.compactMap { $0 as? URL }.filter {
            $0.pathExtension.lowercased() == "json" &&
                (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    func openRoute(_ file: URL) {
        do {
            try model.maps.open(file)
            dialog = .routes
        } catch { model.showMapError(error) }
    }

    func runRoute(_ file: URL) {
        do { model.startRoute(try MapRouteLibrary.read(file)) } catch { model.showMapError(error) }
    }

    func entryEnabled(_ id: UUID) -> Binding<Bool> {
        Binding(get: {
            self.selectedGroup?.entries.first { $0.id == id }?.enabled ?? false
        }, set: { value in
            let maps = self.model.maps
            guard let group = maps.groups.firstIndex(where: { $0.id == self.selectedGroup?.id }),
                  let entry = maps.groups[group].entries.firstIndex(where: { $0.id == id }) else { return }
            maps.groups[group].entries[entry].enabled = value
            self.saveGroups()
        })
    }

    private func addGroup() {
        let maps = model.maps
        let group = MapDispatchGroup(name: "路线配置组 \(maps.groups.count + 1)")
        maps.groups.append(group)
        selectedGroupID = group.id
        saveGroups()
    }

    private func saveGroups() {
        do { try model.maps.saveGroups() } catch { model.showMapError(error) }
    }

    func selectPickMode(_ mode: PickNameFilter.Mode) {
        model.pickFilterMode = mode
        model.nameFilterEnabled = true
    }

    func preparePickRules(_ mode: PickNameFilter.Mode) {
        pickRuleMode = mode
        switch mode {
        case .blacklist:
            pickDraft = PickDraft(pick: model.blacklistAllowedNames, exclude: model.blacklistExcludedNames,
                                  fuzzy: model.blacklistFuzzyNames, pickEnabled: model.blacklistAllowedEnabled)
        case .whitelist:
            pickDraft = PickDraft(pick: model.whitelistAllowedNames, exclude: model.whitelistExcludedNames,
                                  excludeEnabled: model.whitelistExcludedEnabled)
        }
    }

    private func savePickRules() {
        switch pickRuleMode {
        case .blacklist:
            model.blacklistAllowedNames = pickDraft.pick
            model.blacklistExcludedNames = pickDraft.exclude
            model.blacklistFuzzyNames = pickDraft.fuzzy
            model.blacklistAllowedEnabled = pickDraft.pickEnabled
        case .whitelist:
            model.whitelistAllowedNames = pickDraft.pick
            model.whitelistExcludedNames = pickDraft.exclude
            model.whitelistExcludedEnabled = pickDraft.excludeEnabled
        default: return
        }
        closePickRules?()
    }

    private func openRoutesFolder() {
        do {
            try FileManager.default.createDirectory(at: MapRouteLibrary.routes, withIntermediateDirectories: true)
            NSWorkspace.shared.activateFileViewerSelecting([MapRouteLibrary.routes])
        } catch { model.showMapError(error) }
    }

    private func changeBanner() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.begin { response in if response == .OK { self.banner = panel.url } }
    }

    private struct PickDraft {
        var pick = ""
        var exclude = ""
        var fuzzy = ""
        var pickEnabled = false
        var excludeEnabled = false
    }

    private static let documentation = [
        "GoToWikiUrlCommand": "doc.html",
        "GoToAutoMusicGameUrlCommand": "feats/task/music.html",
        "GoToPathingUrlCommand": "feats/autos/pathing.html",
        "GoToJsScriptUrlCommand": "feats/autos/jsscript.html",
        "GoToScriptGroupUrlCommand": "feats/autos/dispatcher.html"
    ].compactMapValues { URL(string: "https://www.bettergi.com/" + $0) }
}
