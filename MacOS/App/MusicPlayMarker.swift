import CoreGraphics

/// 把演奏界面的暂停图标压成小型亮度特征，供实时流在每帧核对。
struct MusicPlayMarker: Sendable {
    private static let side = 8
    private let bounds: CGRect
    private let reference: [UInt8]
    private let sum: Int
    private let variance: Int

    init?(image: CGImage, bounds: CGRect) {
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        guard unit.contains(bounds), bounds.width > 0, bounds.height > 0 else { return nil }
        let pixels = CGRect(x: bounds.minX * CGFloat(image.width), y: bounds.minY * CGFloat(image.height),
                            width: bounds.width * CGFloat(image.width), height: bounds.height * CGFloat(image.height)).integral
        guard let crop = image.cropping(to: pixels),
              let context = CGContext(data: nil, width: Self.side, height: Self.side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let data = context.data else { return nil }
        context.interpolationQuality = .none
        context.draw(crop, in: CGRect(x: 0, y: 0, width: Self.side, height: Self.side))
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        let reference = (0..<(Self.side * Self.side)).map { index in
            bytes[index / Self.side * context.bytesPerRow + index % Self.side]
        }
        let sum = reference.reduce(0) { $0 + Int($1) }
        let variance = reference.count * reference.reduce(0) { $0 + Int($1) * Int($1) } - sum * sum
        guard variance > 0 else { return nil }
        self.bounds = bounds
        self.reference = reference
        self.sum = sum
        self.variance = variance
    }

    /// 图标形状相同才允许发键，容忍两条取帧路径之间的小幅对齐差异。
    func matches(_ bytes: UnsafePointer<UInt8>, stride: Int, columns: ClosedRange<Int>, rows: ClosedRange<Int>) -> Bool {
        let width = Double(columns.count)
        let height = Double(rows.count)
        let startX = Double(columns.lowerBound) + bounds.minX * width
        let startY = Double(rows.lowerBound) + bounds.minY * height
        let stepX = bounds.width * width / Double(Self.side)
        let stepY = bounds.height * height / Double(Self.side)

        func matchesAt(dx: Int, dy: Int) -> Bool {
            var currentSum = 0
            var squares = 0
            var product = 0
            for row in 0..<Self.side {
                let y = Int(startY + (Double(row) + 0.5) * stepY) + dy
                guard rows.contains(y) else { return false }
                for column in 0..<Self.side {
                    let x = Int(startX + (Double(column) + 0.5) * stepX) + dx
                    guard columns.contains(x) else { return false }
                    let pixel = bytes.advanced(by: y * stride + x * 4)
                    let value = (29 * Int(pixel[0]) + 150 * Int(pixel[1]) + 77 * Int(pixel[2])) >> 8
                    currentSum += value
                    squares += value * value
                    product += value * Int(reference[row * Self.side + column])
                }
            }
            let count = reference.count
            let currentVariance = count * squares - currentSum * currentSum
            // 首次截图可能仍在淡入。对比度变强时，用下面的形状相关性校验亮起后的图标。
            guard currentVariance > variance / 4,
                  currentVariance > variance || abs(currentSum - sum) <= count * 55 else { return false }
            let correlation = Double(count * product - sum * currentSum)
            return correlation >= 0.68 * (Double(variance) * Double(currentVariance)).squareRoot()
        }

        if matchesAt(dx: 0, dy: 0) { return true }
        for dy in [-2, 0, 2] {
            for dx in [-2, 0, 2] where dx != 0 || dy != 0 {
                if matchesAt(dx: dx, dy: dy) { return true }
            }
        }
        return false
    }
}
