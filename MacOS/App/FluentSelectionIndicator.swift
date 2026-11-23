import SwiftUI

/// 复用原版指示条的距离加时、拉伸关键帧以及跨层级过冲。
struct FluentSelectionIndicator: View {
    struct Target: Equatable {
        let id: Int
        let center: CGPoint
        let footer: Bool
    }

    let target: Target?
    let accent: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var motion: Motion?

    var body: some View {
        TimelineView(.animation(paused: motion == nil || reduceMotion)) { timeline in
            if let target {
                let frame = motion?.frame(at: timeline.date) ?? Frame(center: target.center)
                RoundedRectangle(cornerRadius: 2)
                    .fill(accent)
                    .frame(width: 3, height: frame.height)
                    .position(frame.center)
            }
        }
        .onChange(of: target) { old, new in
            guard !reduceMotion, let old, let new, old.id != new.id else {
                motion = nil
                return
            }
            let now = Date.now
            let departure = motion?.frame(at: now) ?? Frame(center: old.center)
            motion = Motion(departure: departure, destination: new.center, started: now,
                            detached: old.footer || new.footer || abs(departure.center.x - new.center.x) >= 0.5)
        }
        .onChange(of: reduceMotion) { _, reduced in if reduced { motion = nil } }
        .task(id: motion?.started) {
            guard let current = motion else { return }
            do { try await Task.sleep(for: .seconds(current.duration)) } catch { return }
            if motion?.started == current.started { motion = nil }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private struct Frame {
        let center: CGPoint
        var height: CGFloat = 16
    }

    private struct Motion {
        let departure: Frame
        let destination: CGPoint
        let started: Date
        let detached: Bool

        var duration: TimeInterval {
            0.28 + min(0.10, abs(departure.center.y - destination.y) * 0.00016)
        }

        func frame(at date: Date) -> Frame {
            let phase = min(1, max(0, date.timeIntervalSince(started) / duration))
            let start = departure.center
            if detached {
                let back = phase - 1
                let position = 1 + 1.12 * back * back * back + 0.12 * back * back
                let height: CGFloat
                switch phase {
                case ..<0.32: height = blend(departure.height, 16 * 0.78, ease(phase / 0.32))
                case ..<0.72: height = blend(16 * 0.78, 16 * 1.08, ease((phase - 0.32) / 0.40))
                default: height = blend(16 * 1.08, 16, ease((phase - 0.72) / 0.28))
                }
                return Frame(center: CGPoint(x: blend(start.x, destination.x, position),
                                             y: blend(start.y, destination.y, position)), height: height)
            }

            let top = min(start.y - departure.height / 2, destination.y - 8)
            let bottom = max(start.y + departure.height / 2, destination.y + 8)
            let middle = (top + bottom) / 2
            let height: CGFloat
            let y: CGFloat
            if phase < 0.52 {
                let progress = ease(phase / 0.52)
                y = blend(start.y, middle, progress)
                height = blend(departure.height, bottom - top, progress)
            } else {
                let progress = ease((phase - 0.52) / 0.48)
                y = blend(middle, destination.y, progress)
                height = blend(bottom - top, 16, progress)
            }
            return Frame(center: CGPoint(x: destination.x, y: y), height: height)
        }

        /// WPF KeySpline(0.25, 0, 0.35, 1) 的 x 反解。
        private func ease(_ time: Double) -> CGFloat {
            var low = 0.0
            var high = 1.0
            for _ in 0..<12 {
                let t = (low + high) / 2
                let u = 1 - t
                let x = 3 * u * u * t * 0.25 + 3 * u * t * t * 0.35 + t * t * t
                if x < time { low = t } else { high = t }
            }
            let t = (low + high) / 2
            return 3 * (1 - t) * t * t + t * t * t
        }

        private func blend(_ start: CGFloat, _ end: CGFloat, _ progress: CGFloat) -> CGFloat {
            start + (end - start) * progress
        }
    }
}
