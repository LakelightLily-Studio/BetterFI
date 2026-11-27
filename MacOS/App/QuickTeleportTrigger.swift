import AppKit
import Carbon.HIToolbox
import CoreGraphics
import os

/// 从实时帧判断传送状态，在发送输入前重新截取同一窗口并复核。
@MainActor
final class QuickTeleportTrigger {
    private struct Interface: Decodable, Sendable {
        let inMap: Bool
        let teleport: MapScreenPoint?
        let labels: [Label]
    }

    private struct Label: Decodable, Sendable {
        let x: Double
        let y: Double
        let width: Double
        let height: Double

        var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    }

    private struct Candidate {
        let region: CGRect
        let text: String

        func matches(_ other: Self) -> Bool {
            text == other.text && region.intersects(other.region) && abs(region.midY - other.region.midY) < 0.01
        }
    }

    private enum Selection {
        case candidate(Candidate, readyAt: ContinuousClock.Instant)
        case waitingForPanel(readyAt: ContinuousClock.Instant, retryAt: ContinuousClock.Instant)
    }

    private struct Confirmation {
        let point: MapScreenPoint
        let clicked: Bool

        func matches(_ other: MapScreenPoint) -> Bool {
            abs(other.x - point.x) < 0.02 && abs(other.y - point.y) < 0.02
        }
    }

    private let worker = MapRecognitionWorker(scene: .teyvat, method: "SIFT")
    private let textReader = MapTextReader()
    private let settings: QuickTeleportSettings
    private let logger = Logger(subsystem: "io.bettergi.mac.prototype", category: "QuickTeleport")
    private var selection: Selection?
    private var confirmation: Confirmation?
    private var nextProbeAt = ContinuousClock.now
    private var inMap = false

    init(settings: QuickTeleportSettings) { self.settings = settings }

    func reset(retryAfter delay: Duration = .zero) {
        selection = nil
        confirmation = nil
        nextProbeAt = ContinuousClock.now + delay
        inMap = false
    }

    func close() async { await worker.close() }

    /// 返回当前是否独占地图帧，避免拾取或剧情在同一帧同时输入。
    func process(_ image: CGImage, displayedAt: ContinuousClock.Instant, maxAge: Duration,
                 game: MapGameSession, app: NSRunningApplication,
                 isCurrent: @MainActor () -> Bool, windowSizeIsCurrent: @MainActor () -> Bool,
                 report: @MainActor (String) -> Void) async throws -> Bool {
        guard isCurrent() else { reset(); return false }
        let now = ContinuousClock.now
        guard now >= nextProbeAt, now - displayedAt <= maxAge else { return inMap }
        nextProbeAt = now + .milliseconds(300)
        let content = MapCaptureContent.crop(image).image
        let view = try await recognize(content)
        guard isCurrent() else { reset(); return false }
        inMap = view.inMap
        if view.teleport == nil { confirmation = nil }
        guard inMap else { selection = nil; return false }

        if case let .waitingForPanel(readyAt, retryAt) = selection {
            if now < readyAt {
                nextProbeAt = readyAt
                return true
            }
            if view.teleport == nil && now < retryAt {
                nextProbeAt = now + .milliseconds(100)
                return true
            }
            selection = nil
        }

        if let point = view.teleport {
            selection = nil
            let previous = confirmation.flatMap { $0.matches(point) ? $0 : nil }
            if previous?.clicked == true { return true }
            let started = ContinuousClock.now
            let latest = try await recognize(game.capture())
            guard isCurrent(), windowSizeIsCurrent(), ContinuousClock.now - started <= .milliseconds(350),
                  let confirmed = latest.teleport,
                  abs(confirmed.x - point.x) < 0.02, abs(confirmed.y - point.y) < 0.02 else { return true }
            // F 可能已被用户按住，也可能没有让 PlayCover 确认。只在按钮仍可见时补点一次。
            let click = previous != nil || CGEventSource.keyState(.hidSystemState, key: CGKeyCode(kVK_ANSI_F))
            if click {
                try await game.click(confirmed.location)
            } else {
                try await PlayCoverGame.tap(kVK_ANSI_F, in: app, holdDuration: .milliseconds(60))
            }
            confirmation = Confirmation(point: confirmed, clicked: click)
            nextProbeAt = .now + .milliseconds(550)
            let message = click ? "快速传送已点击「传送」。" : "快速传送已发送 F 键。"
            logger.notice("\(message, privacy: .public)")
            report(message)
            return true
        }

        guard !view.labels.isEmpty else { selection = nil; return true }
        if case let .candidate(candidate, readyAt) = selection {
            if now < readyAt {
                nextProbeAt = readyAt
                return true
            }
            selection = nil
            let started = ContinuousClock.now
            let latest = try await game.capture()
            let confirmedView = try await recognize(latest)
            guard let confirmed = try await firstCandidate(in: latest, view: confirmedView),
                  candidate.matches(confirmed), isCurrent(), windowSizeIsCurrent(),
                  ContinuousClock.now - started <= .milliseconds(350) else { return true }
            try await game.click(CGPoint(x: confirmed.region.midX, y: confirmed.region.midY))
            let ready = ContinuousClock.now + .milliseconds(settings[.panel])
            selection = .waitingForPanel(readyAt: ready, retryAt: ready + .seconds(1))
            nextProbeAt = ready
            let message = "快速传送已选择「\(confirmed.text)」。"
            logger.notice("\(message, privacy: .public)")
            report(message)
        } else if let candidate = try await firstCandidate(in: content, view: view),
                  isCurrent() {
            let ready = ContinuousClock.now + .milliseconds(settings[.list])
            selection = .candidate(candidate, readyAt: ready)
            nextProbeAt = ready
        }
        return true
    }

    private func recognize(_ image: CGImage) async throws -> Interface {
        try await worker.recognize(Interface.self, command: .quickTeleport, image: image)
    }

    private func firstCandidate(in image: CGImage, view: Interface) async throws -> Candidate? {
        guard !view.labels.isEmpty,
              let label = try await textReader.firstTeleportLabel(in: image, regions: view.labels.map(\.rect)) else {
            return nil
        }
        return Candidate(region: label.region, text: label.text)
    }
}
