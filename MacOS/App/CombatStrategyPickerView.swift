import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 保留 Windows 策略选择位置，展开时刷新本地文件并支持键盘搜索。
struct CombatStrategyPickerView: View {
    @Binding var strategy: String
    @State private var entries: [CombatStrategyLibrary.Entry] = []
    @State private var search = ""
    @State private var expanded = false
    @State private var selectingFile = false
    @State private var error: String?
    @FocusState private var searching: Bool

    private var label: String {
        if strategy == CombatStrategyLibrary.automatic { return "按队伍匹配" }
        if strategy.hasPrefix("auto:") { return "按队伍匹配 · " + strategy.dropFirst(5) }
        if strategy.hasPrefix("keymouse:") {
            return "键鼠录制 · " + (String(strategy.dropFirst(9)) as NSString).deletingPathExtension
        }
        return strategy.hasPrefix("/") ? URL(fileURLWithPath: strategy).deletingPathExtension().lastPathComponent
            : (strategy as NSString).deletingPathExtension
    }

    var body: some View {
        Button {
            entries = CombatStrategyLibrary.entries()
            search = ""
            expanded = true
        } label: {
            HStack {
                Text(label).lineLimit(1)
                Spacer(minLength: 8)
                FluentIcon(symbol: "ChevronDown24", size: 11)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(FluentButtonStyle())
        .accessibilityLabel("选择战斗策略")
        .accessibilityValue(label)
        .popover(isPresented: $expanded) {
            VStack(alignment: .leading, spacing: 10) {
                TextField("搜索策略", text: $search)
                    .focused($searching)
                    .modifier(FluentFieldStyle())
                let filtered = entries.filter { search.isEmpty || $0.title.localizedStandardContains(search) }
                if filtered.isEmpty {
                    Text("没有匹配的策略").padding(.vertical, 8)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(filtered) { entry in
                                Button {
                                    strategy = entry.reference
                                    expanded = false
                                } label: {
                                    Label(entry.title, systemImage: strategy == entry.reference ? "checkmark.circle" : "doc.text")
                                        .lineLimit(2)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .buttonStyle(FluentButtonStyle(appearance: .navigation))
                                .accessibilityAddTraits(strategy == entry.reference ? .isSelected : [])
                            }
                        }
                    }
                    .frame(maxHeight: 220)
                }
                Divider()
                HStack {
                    Button("选择文件…") {
                        expanded = false
                        selectingFile = true
                    }
                    Button("打开策略文件夹") {
                        do {
                            let folder = CombatStrategyLibrary.directory
                            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                            NSWorkspace.shared.open(folder)
                        } catch {
                            self.error = error.localizedDescription
                        }
                    }
                }
                if let error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            }
            .padding(12)
            .frame(width: 300)
            .onAppear { searching = true }
        }
        .fileImporter(isPresented: $selectingFile, allowedContentTypes: [.plainText, .json]) { result in
            switch result {
            case .success(let file): strategy = file.path(percentEncoded: false)
            case .failure(let error):
                self.error = error.localizedDescription
                expanded = true
            }
        }
    }
}
