import AppKit
import ImageIO
import SwiftUI

/// 在路线坐标上绘制地图、路径点和当前位置，双击可在地图上添加途径点。
struct MapRoutePlot: View {
    let workspace: MapWorkspace
    @State private var zoom: Double = 1
    @State private var showsWholeMap = false
    @State private var backdrop: Backdrop?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Toggle("全图", isOn: $showsWholeMap)
                    .toggleStyle(.checkbox)
                    .disabled(backdrop == nil)
                Spacer()
                Button("缩小", systemImage: "minus.magnifyingglass") { zoom = max(1, zoom / 1.6) }
                Button("放大", systemImage: "plus.magnifyingglass") { zoom = min(12, zoom * 1.6) }
            }
            GeometryReader { proxy in
                let space = plotSpace(proxy.size)
                Canvas { context, _ in
                    if let backdrop {
                        let start = space.imagePosition(x: backdrop.left, y: backdrop.top)
                        let finish = space.imagePosition(x: backdrop.right, y: backdrop.bottom)
                        context.draw(Image(decorative: backdrop.image, scale: 1),
                                     in: CGRect(origin: start, size: CGSize(width: finish.x - start.x, height: finish.y - start.y)))
                    }
                    var path = Path()
                    for (index, point) in workspace.route.points.enumerated() {
                        let location = space.imagePosition(x: point.x, y: point.y)
                        if index == 0 { path.move(to: location) }
                        else { path.addLine(to: location) }
                    }
                    context.stroke(path, with: .color(.accentColor), lineWidth: 2.6)
                    for (index, point) in workspace.route.points.enumerated() {
                        let location = space.imagePosition(x: point.x, y: point.y)
                        let selected = point.id == workspace.selectedPoint
                        let rect = CGRect(x: location.x - 9, y: location.y - 9, width: 18, height: 18)
                        context.fill(Path(ellipseIn: rect), with: .color(selected ? .accentColor : Color(nsColor: .windowBackgroundColor)))
                        context.stroke(Path(ellipseIn: rect), with: .color(.accentColor), lineWidth: 1.4)
                        context.draw(Text("\(index + 1)").font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(selected ? Color.white : .primary), at: location)
                    }
                    if let position = workspace.mapPosition {
                        let dot = space.imagePosition(x: position.x, y: position.y)
                        let dotRect = CGRect(x: dot.x - 4, y: dot.y - 4, width: 8, height: 8)
                        context.fill(Path(ellipseIn: dotRect), with: .color(.green))
                        context.stroke(Path(ellipseIn: dotRect), with: .color(.white), lineWidth: 1)
                    }
                }
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture(count: 2).onEnded { event in
                    let point = space.gamePosition(event.location)
                    workspace.addPoint(x: point.x, y: point.y)
                }.exclusively(before: SpatialTapGesture().onEnded { event in
                    select(at: event.location, in: space)
                }))
                .accessibilityLabel("路线地图")
                .accessibilityHint("可在下方路径点表中添加或编辑坐标")
            }
            .frame(height: 285)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .task(id: workspace.route.mapName) {
            let scene = MapRouteScene(rawValue: workspace.route.mapName)
            backdrop = await Task.detached { scene.flatMap(Backdrop.load) }.value
            zoom = 1
            showsWholeMap = workspace.route.points.isEmpty && backdrop != nil
        }
    }

    private func select(at location: CGPoint, in space: PlotSpace) {
        let nearest = workspace.route.points.map { point in
            let image = space.imagePosition(x: point.x, y: point.y)
            return (point.id, hypot(location.x - image.x, location.y - image.y))
        }.min { $0.1 < $1.1 }
        if let nearest, nearest.1 <= 20 { workspace.selectedPoint = nearest.0 }
    }

    private func plotSpace(_ size: CGSize) -> PlotSpace {
        let xs = workspace.route.points.map(\.x).filter(\.isFinite)
        let ys = workspace.route.points.map(\.y).filter(\.isFinite)
        let xLimits: (Double, Double)
        let yLimits: (Double, Double)
        if let backdrop, showsWholeMap || xs.isEmpty {
            xLimits = (backdrop.right, backdrop.left)
            yLimits = (backdrop.bottom, backdrop.top)
        } else {
            xLimits = (xs.min() ?? -150, xs.max() ?? 150)
            yLimits = (ys.min() ?? -150, ys.max() ?? 150)
        }
        let gameCenter = CGPoint(x: (xLimits.0 + xLimits.1) / 2, y: (yLimits.0 + yLimits.1) / 2)
        let center: CGPoint
        if zoom > 1, let id = workspace.selectedPoint, let point = workspace.route.points.first(where: { $0.id == id }),
           point.x.isFinite, point.y.isFinite {
            center = CGPoint(x: point.x, y: point.y)
        } else {
            center = gameCenter
        }
        let scale = min(max(size.width - 45, 1) / max(xLimits.1 - xLimits.0, 80),
                        max(size.height - 45, 1) / max(yLimits.1 - yLimits.0, 80)) * zoom
        return PlotSpace(size: size, center: center, scale: scale)
    }

    /// 路线游戏坐标原点和轴向，同定位器保持一致。
    private struct PlotSpace {
        let size: CGSize
        let center: CGPoint
        let scale: Double

        func imagePosition(x: Double, y: Double) -> CGPoint {
            CGPoint(x: size.width / 2 + (center.x - x) * scale, y: size.height / 2 + (center.y - y) * scale)
        }

        func gamePosition(_ position: CGPoint) -> CGPoint {
            CGPoint(x: center.x - (position.x - size.width / 2) / scale,
                    y: center.y - (position.y - size.height / 2) / scale)
        }
    }

    /// 在低分辨率资源上绘制预览，避免解码一整张高分辨率导航贴图。
    struct Backdrop: Sendable {
        let image: CGImage
        let left: Double
        let right: Double
        let top: Double
        let bottom: Double

        static func load(_ scene: MapRouteScene) -> Self? {
            let file: String
            let origin: CGPoint
            let scale: Double
            switch scene {
            case .teyvat: (file, origin, scale) = ("Teyvat_0_256", CGPoint(x: 16384, y: 12288), 0.25)
            case .chasm, .enkanomiya, .sacredMountain, .templeOfSpace:
                (file, origin, scale) = (scene.rawValue + "_0_1024", CGPoint(x: 2048, y: 2048), 1)
            case .bygoneEras: (file, origin, scale) = ("SeaOfBygoneEras_0_1024", CGPoint(x: 6144, y: 3072), 1)
            case .moonCanon: (file, origin, scale) = ("MoonCanon_0_1024_SIFT.mat", CGPoint(x: 11264, y: 4096), 1)
            }
            guard let root = Bundle.main.resourceURL,
                  let source = CGImageSourceCreateWithURL(root.appending(path: "Recognition/MapAssets/\(scene.rawValue)/\(file).png") as CFURL, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Double,
                  let height = properties[kCGImagePropertyPixelHeight] as? Double,
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                      kCGImageSourceThumbnailMaxPixelSize: 2100, kCGImageSourceCreateThumbnailFromImageAlways: true
                  ] as CFDictionary) else { return nil }
            return Backdrop(image: image, left: origin.x, right: origin.x - width / scale,
                            top: origin.y, bottom: origin.y - height / scale)
        }
    }
}
