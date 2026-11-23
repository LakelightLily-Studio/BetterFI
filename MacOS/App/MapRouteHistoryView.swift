import SwiftUI

/// 显示决定路线冷却的本地运行结果。
struct MapRouteHistoryView: View {
    let records: [MapRouteRunRecord]

    var body: some View {
        BetterGIPageLayout(title: "执行记录") {
            if records.isEmpty {
                ContentUnavailableView("尚无地图追踪记录", systemImage: "clock.arrow.circlepath")
            } else {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(records) { record in
                        GroupBox {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Label(record.succeeded ? "成功" : "失败",
                                          systemImage: record.succeeded ? "checkmark.circle" : "exclamationmark.circle")
                                        .foregroundStyle(record.succeeded ? Color.green : .orange)
                                    Spacer()
                                    Text(record.endedAt, format: .dateTime.year().month().day().hour().minute())
                                    if !record.account.isEmpty { Text(record.account) }
                                }
                                Text(record.detail).textSelection(.enabled)
                            }
                        } label: {
                            Text(record.route)
                        }
                    }
                }
            }
        }
    }
}
