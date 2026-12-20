import SwiftUI

/// MusicPage.xaml 和演奏设置窗口共享原版控件树，仅为动态数据模板提供行绑定。
extension XamlControl {
    @ViewBuilder func instrumentList() -> some View {
        let player = session.model.instrument
        if let template = node.property("ItemTemplate")?.first("DataTemplate")?.content.first {
            ScrollViewReader { proxy in
                FluentScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(player.visible) { track in
                            InstrumentRow(track: track, template: template, presentation: presentation)
                                .id(track.id)
                        }
                    }
                }
                .onChange(of: player.selection) { proxy.scrollTo(player.selection) }
            }
        }
    }

    /// 在曲名下直接显示本次输出档案，与设置窗口共用换装开关。
    @ViewBuilder func instrumentOutputControl() -> some View {
        @Bindable var player = session.model.instrument
        Toggle("自动换装 · \(player.preference.output)", isOn: $player.autoEquip)
            .font(fluentFont(12))
            .lineLimit(1)
            .toggleStyle(FluentToggleStyle(shape: .track))
            .disabled(player.running)
            .help(player.message.isEmpty ? "在设置中选择输出乐器。关闭自动换装时，请先手动打开乐器。" : player.message)
    }

    @ViewBuilder func instrumentSettingsCombo(_ options: [String: String], style: FluentButtonStyle) -> some View {
        let player = session.model.instrument
        if XamlElement.binding(options["ItemsSource"]) == "Profiles" {
            FluentComboBox(title: "乐器档案", options: InstrumentScore.instruments, selection: player.preference.output,
                           style: style, popupCenter: session.settingsPopup) { player.preference.output = $0 }
        } else {
            FluentComboBox(title: "映射模式", options: ["MelodicOctaveFold", "Exact"],
                           selection: player.mapping.exact ? "Exact" : "MelodicOctaveFold",
                           style: style, popupCenter: session.settingsPopup) { player.mapping.exact = $0 == "Exact" }
        }
    }

    private func instrumentItem(_ template: XamlElement, _ values: [String: String]) -> some View {
        var row = presentation
        row.item = values
        return XamlControl(node: template, presentation: row)
    }

    @ViewBuilder func instrumentSettingsList(_ source: String?) -> some View {
        let player = session.model.instrument
        if let template = node.property("ItemTemplate")?.first("DataTemplate")?.content.first {
            if source == "SelectedInstrumentProfile.Mappings" {
                let keys = Array(InstrumentScore.keys)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 3), spacing: 0) {
                    ForEach(keys.indices, id: \.self) { index in
                        instrumentItem(template, ["Key": String(keys[index]), "KeyIndex": String(index)])
                    }
                }
            } else if source == "SelectedMusicItem.Tracks" {
                VStack(spacing: 0) {
                    ForEach(player.current?.channels ?? [], id: \.index) { channel in
                        instrumentItem(template, ["Name": "轨道 \(channel.index + 1)", "TrackIndex": String(channel.index),
                                                  "MinNoteNumber": String(channel.low), "MaxNoteNumber": String(channel.high),
                                                  "PlayableRatioText": String(format: "%.1f%%", channel.ratio * 100)])
                    }
                }
            }
        }
    }

    func instrumentTrackBinding(_ binding: String?) -> Binding<Bool>? {
        guard page == "MusicSettingsWindow", binding == "IsEnabled",
              let index = presentation.item["TrackIndex"].flatMap(Int.init) else { return nil }
        let player = session.model.instrument
        return Binding(get: { !player.preference.disabled.contains(index) }, set: { enabled in
            if enabled { player.preference.disabled.remove(index) }
            else if let channels = player.current?.channels,
                    channels.contains(where: { $0.index != index && $0.ratio > 0 && !player.preference.disabled.contains($0.index) }) {
                player.preference.disabled.insert(index)
            }
        })
    }

    @ViewBuilder func instrumentNumber(_ options: [String: String]) -> some View {
        @Bindable var player = session.model.instrument
        let range = (Int(options["Minimum"] ?? "") ?? 0)...(Int(options["Maximum"] ?? "") ?? 127)
        if let index = presentation.item["KeyIndex"].flatMap(Int.init), player.mapping.notes.indices.contains(index) {
            InstrumentNumber(value: $player.mapping.notes[index], range: range)
        } else if XamlElement.binding(options["Value"]) == "Transpose" {
            InstrumentNumber(value: $player.preference.transpose, range: range)
        } else {
            InstrumentNumber(value: $player.bpm, range: range)
        }
    }
}

/// 列表行使用原版 DataTemplate 里的尺寸、间距、图标和字体。
private struct InstrumentRow: View {
    let track: InstrumentPlayer.Track
    let template: XamlElement
    let presentation: XamlPresentation
    @State private var hovered = false

    var body: some View {
        let session = presentation.session
        let player = session.model.instrument
        let selected = track.id == player.selection
        let item = XamlPresentation(page: presentation.page, resources: presentation.resources, theme: presentation.theme,
                                    session: session, item: [
                                        "DisplayTitle": track.name, "Author": track.author, "FormatName": track.format,
                                        "Instrument": track.instrument, "DurationText": InstrumentPlayer.time(track.duration),
                                        "PlayableRatioText": String(format: "%.1f%%", track.ratio * 100),
                                        "IsValid": String(track.error == nil), "Error": track.error ?? track.id.path,
                                        "IsSelected": String(selected), "IsMouseOver": String(hovered)
                                    ])
        XamlControl(node: template, presentation: item)
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
            .onTapGesture(count: 2) {
                guard !player.running else { return }
                player.select(track)
                session.action("PlaySelectedCommand", page: "MusicPage")?()
            }
            .onTapGesture { player.select(track) }
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// 进度条沿用原版播放模板，拖拽、点按和键盘步进只改变当前曲目的位置。
struct InstrumentSeekBar: View {
    let player: InstrumentPlayer
    let theme: FluentTheme
    private var duration: Int { max(1, player.current?.duration ?? 0) }

    var body: some View {
        GeometryReader { proxy in
            FluentSlider(fraction: CGFloat(player.position) / CGFloat(duration), playback: true,
                         theme: theme, value: Double(player.position))
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    let fraction = min(1, max(0, (drag.location.x - 10) / max(1, proxy.size.width - 20)))
                    player.position = Int(fraction * CGFloat(duration))
                })
        }
        .frame(height: 26)
        .disabled(player.running || player.current == nil)
        .accessibilityLabel("播放进度")
        .accessibilityAdjustableAction {
            player.position = min(duration, max(0, player.position + ($0 == .increment ? 1000 : -1000)))
        }
    }
}

/// WPF NumberBox 的编辑区与上下按钮，提交或失焦时校验上下限。
private struct InstrumentNumber: View {
    @Binding var value: Int
    let range: ClosedRange<Int>
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 0) {
            TextField("", text: $draft).focused($focused).textFieldStyle(.plain).onSubmit(commit)
            ForEach([-1, 1], id: \.self) { step in
                Button {
                    value = min(range.upperBound, max(range.lowerBound, value + step))
                    draft = String(value)
                } label: { FluentIcon(symbol: step > 0 ? "ChevronUp24" : "ChevronDown24", size: 12) }
                .buttonStyle(FluentButtonStyle(appearance: .navigation, width: 26, height: 22))
                .accessibilityLabel(step > 0 ? "增加" : "减少")
            }
        }
        .modifier(FluentFieldStyle(focus: $focused))
        .onAppear { draft = String(value) }
        .onChange(of: value) { draft = String(value) }
        .onChange(of: focused) { if !focused { commit() } }
    }

    private func commit() {
        if let number = Int(draft) { value = min(range.upperBound, max(range.lowerBound, number)) }
        draft = String(value)
    }
}

/// 原版独立演奏设置窗口。下拉菜单与主窗口分开承载，避免跨窗口裁切。
struct InstrumentSettingsWindow: View {
    static let sceneID = "instrument-settings"
    @Environment(\.colorScheme) private var scheme
    @State private var bridge = FluentWindowBridge()
    @State private var session: WindowsUISession

    init(model: GameProbeModel) {
        _session = State(initialValue: WindowsUISession(model: model, openCapturePicker: { _ in }))
    }

    var body: some View {
        let theme = FluentTheme(dark: scheme == .dark)
        if let document = WindowsViews.document("View/Windows/MusicSettingsWindow"),
           let scroll = document.first("ScrollViewer") {
            let resources = XamlResources(document: document, theme: theme)
            let presentation = XamlPresentation(page: "MusicSettingsWindow", resources: resources, theme: theme, session: session)
            VStack(spacing: 0) {
                FluentTitleBar(source: document.first("TitleBar"), bridge: bridge, displayTitle: "演奏设置", useSourceIcon: true)
                XamlControl(node: scroll, presentation: presentation)
                    .disabled(session.model.instrument.running || session.model.instrument.scanning)
                    .background { FluentWindowMaterial(role: .content) }
            }
            .font(fluentFont())
            .frame(minWidth: resources.number(document["MinWidth"]), minHeight: resources.number(document["MinHeight"]))
            .background { FluentWindowMaterial() }
            .background { FluentPopupRootProbe(center: session.settingsPopup).allowsHitTesting(false) }
            .overlay(alignment: .topLeading) { FluentPopupHost(center: session.settingsPopup) }
            .ignoresSafeArea(.container, edges: .top)
            .onDisappear {
                session.settingsPopup.close()
                session.model.instrument.refresh()
            }
        }
    }
}
