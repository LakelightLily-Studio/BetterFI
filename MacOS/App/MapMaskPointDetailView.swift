import SwiftUI

/// 只在主动点选标记后请求单个点位的说明。
struct MapMaskPointDetailView: View {
    let model: MapMaskModel
    let id: Int
    let name: String
    let close: () -> Void
    @State private var detail: MapMaskAPI.Detail?
    @State private var issue: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(name).font(.headline)
                Spacer()
                Button(action: close) { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("关闭点位详情")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if let detail {
                        let content = detail.content?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        Text(content.isEmpty ? "暂无描述" : content)
                            .textSelection(.enabled)
                        if let image = detail.imageURL {
                            Link("打开点位图片", destination: image)
                        }
                        ForEach(Array((detail.urlList ?? []).enumerated()), id: \.offset) { item in
                            if let url = item.element.destination {
                                Link(item.element.text.flatMap { $0.isEmpty ? nil : $0 } ?? "查看攻略", destination: url)
                            }
                        }
                    } else if let issue {
                        Text(issue).foregroundStyle(.secondary)
                    } else {
                        ProgressView("正在加载点位详情…")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button("隐藏此点位") { model.hide(id); close() }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.regularMaterial, in: .rect(cornerRadius: 10))
        .task {
            do { detail = try await model.detail(for: id) }
            catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }
}
