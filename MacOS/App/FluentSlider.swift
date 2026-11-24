import SwiftUI

/// WPF-UI Slider 与 BetterGI 播放进度条的共用绘制。
struct FluentSlider: View {
    let fraction: CGFloat
    let playback: Bool
    let theme: FluentTheme
    let value: Double

    @State private var hovered = false

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            if playback {
                playbackTrack(width: width)
            } else {
                standardTrack(width: width)
            }
        }
        .frame(height: playback ? 26 : 21)
        .onHover { hovered = $0 }
        .accessibilityValue(String(value))
    }

    /// 默认模板的轨道始终使用同一强填充色，强调色只出现在 12 点内圆。
    private func standardTrack(width: CGFloat) -> some View {
        let clamped = min(1, max(0, fraction))
        let center = 10 + (width - 20) * clamped
        return ZStack(alignment: .topLeading) {
            Capsule()
                .fill(theme.sliderTrack)
                .frame(width: width, height: 4)
                .offset(y: 8.5)
            RoundedRectangle(cornerRadius: 16)
                .fill(theme.sliderOuterThumb)
                .overlay {
                    FluentElevationBorder(shape: RoundedRectangle(cornerRadius: 16),
                                          top: theme.elevationTop, bottom: theme.elevationBottom)
                }
                .overlay {
                    Circle()
                        .fill(hovered ? theme.accentHover : theme.accent)
                        .frame(width: 12, height: 12)
                }
                .frame(width: 20, height: 20)
                .position(x: center, y: 10.5)
        }
    }

    /// 播放条沿用页面自定义模板：38% 强填充底轨、强调色渐变和带光晕的 12 点滑块。
    private func playbackTrack(width: CGFloat) -> some View {
        let clamped = min(1, max(0, fraction))
        let center = 10 + max(0, width - 20) * clamped
        let surface: CGFloat = hovered ? 14 : 12
        return ZStack(alignment: .topLeading) {
            Capsule()
                .fill(theme.sliderTrack.opacity(0.38))
                .frame(width: width, height: 4)
                .offset(y: 11)
            Capsule()
                .fill(LinearGradient(colors: [theme.accent.opacity(0.72), theme.accent],
                                     startPoint: .leading, endPoint: .trailing))
                .frame(width: width * clamped, height: 4)
                .offset(y: 11)
            Circle()
                .fill(theme.accent.opacity(hovered ? 0.14 : 0))
                .frame(width: 20, height: 20)
                .position(x: center, y: 13)
            Circle()
                .fill(theme.accent)
                .overlay { Circle().strokeBorder(theme.color(0xF8FBFF), lineWidth: 1.5) }
                .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
                .frame(width: surface, height: surface)
                .position(x: center, y: 13)
        }
    }
}
