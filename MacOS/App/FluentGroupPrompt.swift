import AppKit
import SwiftUI

/// 配置组名称弹窗沿用原版输入框、确定/取消顺序和首次全选行为。
struct FluentGroupPrompt: View {
    let prompt: WindowsUISession.GroupPrompt
    let session: WindowsUISession
    let theme: FluentTheme

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var name: String
    @State private var errorText: String?
    @FocusState private var focused: Bool

    init(prompt: WindowsUISession.GroupPrompt, session: WindowsUISession, theme: FluentTheme) {
        self.prompt = prompt
        self.session = session
        self.theme = theme
        _name = State(initialValue: prompt.initialName)
    }

    var body: some View {
        ZStack {
            Color.black.opacity(theme.dark ? 0.24 : 0.12)
                .ignoresSafeArea()
                .accessibilityHidden(true)

            VStack(spacing: 0) {
                titleBar
                VStack(alignment: .leading, spacing: 10) {
                    Text("请输入配置组名称")
                        .font(fluentFont())
                        .foregroundStyle(theme.text)

                    TextField("", text: $name)
                        .modifier(FluentFieldStyle(focus: $focused))
                        .onSubmit(commit)
                        .onChange(of: name) { _, _ in errorText = nil }

                    if let errorText {
                        Text(errorText)
                            .font(fluentFont(12))
                            .foregroundStyle(theme.color(0xFF6B68))
                            .fixedSize(horizontal: false, vertical: true)
                            .transition(.opacity.combined(with: .offset(y: -3)))
                    }

                    Spacer(minLength: 6)
                    HStack(spacing: 10) {
                        Spacer()
                        Button("确定", action: commit)
                            .buttonStyle(FluentButtonStyle(appearance: .accent))
                            .keyboardShortcut(.defaultAction)
                            .disabled(trimmedName.isEmpty)
                        Button("取消", action: session.cancelGroupPrompt)
                            .buttonStyle(FluentButtonStyle())
                            .keyboardShortcut(.cancelAction)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 18)
            }
            .frame(width: 440, height: 214)
            .background(theme.flyout, in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(theme.strongStroke, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(theme.dark ? 0.36 : 0.20), radius: 22, y: 8)
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98)))
        }
        .onAppear {
            focused = true
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(80))
                NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: errorText)
        .accessibilityElement(children: .contain)
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var titleBar: some View {
        HStack(spacing: 0) {
            Text(prompt.title)
                .font(fluentFont(12))
                .foregroundStyle(theme.text)
            Spacer()
            Button(action: session.cancelGroupPrompt) {
                FluentIcon(symbol: "Dismiss16", size: 12)
                    .frame(width: 44, height: 30)
            }
            .buttonStyle(FluentButtonStyle(appearance: .close))
            .accessibilityLabel("关闭")
        }
        .padding(.leading, 16)
        .frame(height: 32)
        .background(theme.hover.opacity(0.24))
    }

    private func commit() {
        guard !trimmedName.isEmpty else { return }
        if let error = session.commitGroupPrompt(name) {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) {
                errorText = error
            }
        }
    }
}
