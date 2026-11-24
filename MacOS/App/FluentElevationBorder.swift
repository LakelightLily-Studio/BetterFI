import SwiftUI

/// 按 WPF-UI 的高程边框画刷绘制 1 像素描边：上沿使用高光色，三像素内过渡到常规描边。
struct FluentElevationBorder<Shape: InsettableShape>: View {
    let shape: Shape
    let top: Color
    let bottom: Color
    var lineWidth: CGFloat = 1
    var gradientHeight: CGFloat = 3

    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            let path = shape.inset(by: lineWidth / 2).path(in: rect)
            context.stroke(path, with: .color(bottom), lineWidth: lineWidth)

            var clipped = context
            clipped.clip(to: Path(CGRect(x: 0, y: 0, width: size.width, height: gradientHeight)))
            clipped.stroke(
                path,
                with: .linearGradient(
                    Gradient(colors: [top, bottom]),
                    startPoint: .zero,
                    endPoint: CGPoint(x: 0, y: gradientHeight)
                ),
                lineWidth: lineWidth
            )
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 焦点视觉沿用 ReversibleFrame，聚焦时在控件内部绘制强调色描边。
struct FluentFocusBorder<Shape: InsettableShape>: View {
    let shape: Shape
    let color: Color
    var lineWidth: CGFloat = 2

    var body: some View {
        shape.strokeBorder(color, lineWidth: lineWidth)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// 只绘制圆角矩形的底边，厚度变化不会挤压输入框内容，也不需要手动裁掉两侧圆角。
struct FluentBottomBorder<Shape: InsettableShape>: View {
    let shape: Shape
    let color: Color
    let thickness: CGFloat

    var body: some View {
        Canvas { context, size in
            var clipped = context
            clipped.clip(to: Path(CGRect(x: 0, y: size.height - thickness,
                                         width: size.width, height: thickness)))
            let rect = CGRect(origin: .zero, size: size)
            clipped.stroke(shape.inset(by: thickness / 2).path(in: rect),
                           with: .color(color), lineWidth: thickness)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
