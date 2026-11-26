import CoreGraphics

/// 将同一套游戏世界坐标投影到大地图和左上角小地图。
enum MapMaskProjection {
    static func miniViewport(centerX: Double, centerY: Double, imageSize: CGSize) -> (MapScreenBounds, CGRect) {
        // 原版小地图视口以 2048 底图计量。路线坐标一单位对应两个底图像素。
        let halfSpan = 212.0 / 3 * 10 / 4
        let world = MapScreenBounds(left: centerX + halfSpan, right: centerX - halfSpan,
                                    top: centerY + halfSpan, bottom: centerY - halfSpan)
        let widthScale = imageSize.width / 1920
        let area = CGRect(x: 62 * widthScale / imageSize.width, y: 19 * widthScale / imageSize.height,
                          width: 212 * widthScale / imageSize.width, height: 212 * widthScale / imageSize.height)
        return (world, area)
    }

    static func location(x: Double, y: Double, in viewport: MapScreenBounds, drawingArea: CGRect,
                         circle: Bool) -> CGPoint? {
        guard let position = viewport.project(x: x, y: y),
              (0...1).contains(position.x), (0...1).contains(position.y) else { return nil }
        if circle, hypot(position.x - 0.5, position.y - 0.5) > 0.47 { return nil }
        return CGPoint(x: drawingArea.minX + position.x * drawingArea.width,
                       y: drawingArea.minY + position.y * drawingArea.height)
    }
}
