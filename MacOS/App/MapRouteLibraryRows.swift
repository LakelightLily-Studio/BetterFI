import SwiftUI
import UniformTypeIdentifiers

/// 在原版地图追踪页的列表中渲染本地任务树。
struct MapRouteLibraryRows: View {
    let session: WindowsUISession
    let theme: FluentTheme
    @State private var expanded: Set<URL> = []
    @State private var importing = false
    @State private var pendingRemoval: MapRouteLibrary.Node?

    private var canModify: Bool { session.model.soloTaskStartBlockReason == nil }

    var body: some View {
        HStack {
            Button("导入路线", systemImage: "square.and.arrow.down") { importing = true }
                .disabled(!canModify)
            Button("刷新", systemImage: "arrow.clockwise", action: session.refreshRoutes)
            Spacer()
        }
        .buttonStyle(FluentButtonStyle())
        .padding(4)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json], allowsMultipleSelection: true) { result in
            do { session.importRoutes(try result.get()) } catch { session.model.showMapError(error) }
        }
        .alert("移到废纸篓？", isPresented: Binding(get: { pendingRemoval != nil }, set: {
            if !$0 { pendingRemoval = nil }
        }), presenting: pendingRemoval) { node in
            Button("移到废纸篓", role: .destructive) { session.removeRoute(node) }
            Button("取消", role: .cancel) {}
        } message: { node in
            Text(node.isDirectory ? "将「\(node.name)」及其中的文件移到废纸篓？" : "将「\(node.name)」移到废纸篓？")
        }

        if session.routeTree.isEmpty {
            Text("任务目录为空")
                .foregroundStyle(theme.secondary)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
        }

        ForEach(visibleRows(session.routeTree)) { row in
            let node = row.node
            HStack(spacing: 4) {
                if node.isDirectory {
                    Button {
                        if expanded.remove(node.url) == nil { expanded.insert(node.url) }
                    } label: {
                        FluentIcon(symbol: expanded.contains(node.url) ? "ChevronDown24" : "ChevronRight24", size: 10)
                            .frame(width: 20, height: 30)
                    }
                    .accessibilityLabel(expanded.contains(node.url) ? "收起目录" : "展开目录")
                }
                Button { session.showRouteDetail(node) } label: {
                    HStack(spacing: 8) {
                        FluentIcon(symbol: node.isDirectory ? "Folder24" : "Document24", size: 16)
                        Text(node.name).lineLimit(1)
                    }.frame(maxWidth: .infinity, minHeight: 32, alignment: .leading).contentShape(Rectangle())
                }
            }
            .padding(.leading, CGFloat(row.depth) * 15 + (node.isDirectory ? 0 : 24))
            .buttonStyle(FluentButtonStyle(appearance: .navigation, radius: 6))
            .contextMenu {
                if !node.isDirectory {
                    Button("执行任务") { session.runRoute(node.url) }.disabled(!canModify)
                    Button("编辑路线") { session.openRoute(node.url) }.disabled(!canModify)
                }
                Button("查看详情") { session.showRouteDetail(node) }
                Button("刷新", action: session.refreshRoutes)
                Divider()
                Button("移到废纸篓", role: .destructive) { pendingRemoval = node }.disabled(!canModify)
            }
        }
    }

    private struct Row: Identifiable {
        let node: MapRouteLibrary.Node
        let depth: Int
        var id: URL { node.id }
    }

    private func visibleRows(_ nodes: [MapRouteLibrary.Node], depth: Int = 0) -> [Row] {
        nodes.flatMap { node in
            let row = Row(node: node, depth: depth)
            guard expanded.contains(node.url), let children = node.children else { return [row] }
            return [row] + visibleRows(children, depth: depth + 1)
        }
    }
}
