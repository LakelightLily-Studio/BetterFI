import SwiftUI

/// ProgressBar 使用 4 点外框、1 像素描边和 2 点强调色指示条。
struct FluentProgressBar: View {
    let value: Double
    let indeterminate: Bool
    let height: CGFloat
    let theme: FluentTheme

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let fraction = min(1, max(0, value / 100))
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(indeterminate ? .clear : theme.sliderTrack)
                RoundedRectangle(cornerRadius: 1.5)
                    .strokeBorder(theme.controlStroke, lineWidth: 1)
                if indeterminate {
                    TimelineView(.animation) { timeline in
                        let time = timeline.date.timeIntervalSinceReferenceDate
                        let progress = (time.truncatingRemainder(dividingBy: 2)) / 2
                        RoundedRectangle(cornerRadius: 2)
                            .fill(theme.accent)
                            .frame(width: 200, height: max(0, height - 2))
                            .offset(x: -200 + (width + 200) * progress, y: 1)
                    }
                    .clipped()
                } else {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(theme.accent)
                        .frame(width: max(0, (width - 2) * fraction), height: max(0, height - 2))
                        .padding(1)
                }
            }
        }
        .frame(height: height)
        .accessibilityValue("\(Int(value))")
    }
}

/// ProgressRing 的线宽固定为直径的八分之一，弧线从顶部顺时针绘制。
struct FluentProgressRing: View {
    let progress: Double
    let indeterminate: Bool
    let theme: FluentTheme

    var body: some View {
        GeometryReader { proxy in
            let size = min(proxy.size.width, proxy.size.height)
            let thickness = max(1, size / 8)
            if indeterminate {
                TimelineView(.animation) { timeline in
                    let time = timeline.date.timeIntervalSinceReferenceDate
                    let rotation = (time.truncatingRemainder(dividingBy: 2)) / 2 * 360
                    let cycle = time.truncatingRemainder(dividingBy: 10)
                    let phase = cycle <= 5 ? cycle / 5 : (10 - cycle) / 5
                    let fraction = (100 + 220 * phase) / 360
                    Circle()
                        .trim(from: 0, to: fraction)
                        .stroke(theme.accent, style: StrokeStyle(lineWidth: thickness, lineCap: .round))
                        .rotationEffect(.degrees(rotation - 90))
                        .padding(thickness / 2)
                }
            } else {
                Circle()
                    .trim(from: 0, to: min(1, max(0, progress / 100)))
                    .stroke(theme.accent, style: StrokeStyle(lineWidth: thickness, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(thickness / 2)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityValue("\(Int(progress))")
    }
}
