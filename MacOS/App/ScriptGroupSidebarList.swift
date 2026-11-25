import SwiftUI

/// 调度器左侧配置组列表，右键使用系统原生菜单。
struct ScriptGroupSidebarList: View {
    let session: WindowsUISession
    let theme: FluentTheme

    var body: some View {
        FluentScrollView {
            LazyVStack(spacing: 0) {
                ForEach(session.model.maps.groups) { group in
                    row(group)
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 28)
    }

    private func row(_ group: MapDispatchGroup) -> some View {
        let selected = session.selectedGroup?.id == group.id
        let isNext = session.nextGroupID == group.id
        return Button {
            session.selectedGroupID = group.id
        } label: {
            Text(group.name)
                .font(fluentFont())
                .foregroundStyle(isNext ? .green : theme.text)
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                .padding(.horizontal, 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(FluentButtonStyle(appearance: .navigation, selected: selected, radius: 6))
        .overlay(alignment: .leading) {
            if selected {
                RoundedRectangle(cornerRadius: 2)
                    .fill(theme.accent)
                    .frame(width: 3, height: 18)
            }
        }
        .padding(.bottom, 2)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityValue(isNext ? "连续任务从此开始" : "")
        .contextMenu {
            Button("新增组") {
                session.presentCreateScriptGroupPrompt()
            }
            Divider()
            Button("删除组") {
                session.deleteScriptGroup(group.id)
            }
            Button("重命名") {
                session.presentRenameScriptGroupPrompt(group.id)
            }
            Button("复制组") {
                session.presentCopyScriptGroupPrompt(group.id)
            }
            Button("连续任务从此开始执行") {
                session.setNextScriptGroup(group.id)
            }
        }
    }
}
