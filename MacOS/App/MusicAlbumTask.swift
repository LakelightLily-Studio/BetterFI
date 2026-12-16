import AppKit
import ScreenCaptureKit
import os

/// 将主题专辑的菜单识别和单曲演奏串起来，每次点击都使用刚确认的画面。
@MainActor
enum MusicAlbumTask {
    enum Mode: String {
        case song = "SoloTaskStates[auto_music_game]"
        case album = "SoloTaskStates[auto_album]"
    }

    private static let logger = Logger(subsystem: "io.bettergi.mac.prototype", category: "MusicGame")

    static func run(_ mode: Mode, in app: NSRunningApplication, windowID: CGWindowID?,
                    difficulty: MusicAlbumSettings.Difficulty, mustCanorus: Bool,
                    controlScheme: GameControlScheme,
                    background: @MainActor () -> Bool,
                    report: @escaping @MainActor (String) -> Void) async throws {
        if controlScheme == .faritone {
            let album = mode == .album ? FaritoneRouteTelemetry.AlbumRequest(
                difficulty: difficulty.scoreIndex ?? 4, canorus: mustCanorus) : nil
            try await AutoMusicGameTask.runNative(in: app, album: album, background: background, report: report)
            return
        }
        report("等待原神窗口可截图…")
        let (window, game, image) = try await prepareWindow(in: app, preferredID: windowID)
        let ratio = Double(image.width) / Double(image.height)
        guard abs(ratio - 1.6) < 0.02 else {
            throw PlayCoverGame.failure("自动千音雅集需要 16:10 游戏画面，当前为 \(image.width) × \(image.height)。")
        }

        let vision = MusicGameVision()
        do {
            switch mode {
            case .song:
                report("正在等待千音雅集判定点…")
                try await playSong(in: app, window: window, game: game, vision: vision) {
                    report("千音雅集演奏中…")
                }
                report("千音雅集乐曲已结算。")
            case .album:
                let screen = try await vision.inspect(image)
                guard let album = screen.album else {
                    throw PlayCoverGame.failure("请先进入千音雅集中的主题专辑，再启动专辑演奏。")
                }
                let reader = MapTextReader()
                let titleRegion = CGRect(x: album.x, y: max(0, 1 - album.y - 0.07), width: 0.32, height: 0.13)
                if try await reader.find(["全部", "All Songs"], in: image, region: titleRegion) != nil {
                    throw PlayCoverGame.failure("请选用主题专辑。全部歌曲列表不支持连续演奏。")
                }
                try await playAlbum(in: app, window: window, game: game, vision: vision, difficulty: difficulty,
                                    mustCanorus: mustCanorus, report: report)
            }
        } catch {
            await vision.close()
            throw error
        }
        await vision.close()
    }

    /// 原神成为前台后，仍需等待全屏空间和游戏窗口的几何都稳定下来。
    private static func prepareWindow(in app: NSRunningApplication, preferredID: CGWindowID?) async throws
        -> (PlayCoverGame.WindowSource, MapGameSession, CGImage) {
        let deadline = ContinuousClock.now + .seconds(8)
        let processID = app.processIdentifier
        repeat {
            try Task.checkCancellation()
            if app.isTerminated { break }
            if PlayCoverGame.isForeground(app) {
                do {
                    if let window = try await PlayCoverGame.findWindow(processID: processID, preferredGameWindowID: preferredID),
                       let bounds = PlayCoverGame.windowBounds(window.windowID, processID: processID) {
                        try await Task.sleep(for: .milliseconds(350))
                        if PlayCoverGame.isForeground(app),
                           let settled = try await PlayCoverGame.findWindow(processID: processID, preferredGameWindowID: preferredID),
                           settled.windowID == window.windowID,
                           PlayCoverGame.windowBounds(settled.windowID, processID: processID) == bounds {
                            let game = MapGameSession(app: app, source: settled)
                            let image = try await game.capture()
                            if PlayCoverGame.windowBounds(settled.windowID, processID: processID) == bounds {
                                return (settled, game, image)
                            }
                        }
                    }
                } catch is MapGameSession.WindowMoved {
                } catch is PlayCoverGame.CaptureUnavailable {
                } catch let error as SCStreamError where PlayCoverGame.isTransientCaptureError(error) {
                }
            }
            try await Task.sleep(for: .milliseconds(150))
        } while ContinuousClock.now < deadline
        throw PlayCoverGame.CaptureUnavailable()
    }

    /// 每个难度从当前曲目遍历一圈，结算后返回专辑并切换下一首。
    private static func playAlbum(in app: NSRunningApplication, window: PlayCoverGame.WindowSource,
                                  game: MapGameSession, vision: MusicGameVision,
                                  difficulty: MusicAlbumSettings.Difficulty, mustCanorus: Bool,
                                  report: @escaping @MainActor (String) -> Void) async throws {
        var played = 0
        var skipped = 0
        var (screen, title) = try await waitForAlbum(game, vision)
        let firstSong = title
        let entryReader = MapTextReader()
        for level in difficulty.tracks {
            guard let scoreIndex = level.scoreIndex else { continue }
            var visited: Set<String> = []
            repeat {
                guard visited.count < 100, visited.insert(title).inserted else {
                    throw PlayCoverGame.failure("无法确认专辑是否已轮转一圈，已停止演奏。")
                }
                let label = "\(level.rawValue) · \(title)"
                let complete = mustCanorus ? screen.canorus.indices.contains(scoreIndex) && screen.canorus[scoreIndex]
                    : screen.rewardsClaimed
                if complete {
                    skipped += 1
                    report("\(label)，已完成，跳过。")
                } else {
                    report("\(label)，正在进入难度选择…")
                    try await clickControl("前往演奏", game: game) { image in
                        guard let entry = try await MusicAlbumEntry.findText(in: image, using: entryReader),
                              try await vision.albumTitle(in: image) == title else { return nil }
                        return entry
                    }
                    try await Task.sleep(for: .milliseconds(250))

                    try await clickControl("\(level.rawValue)难度", game: game) { image in
                        guard let card = try await MusicAlbumEntry.findDifficulty(level, in: image, using: entryReader),
                              try await MusicAlbumEntry.findStart(in: image, using: entryReader) != nil else { return nil }
                        return card
                    }
                    try await Task.sleep(for: .milliseconds(250))

                    try await clickControl("开始演奏", game: game) { image in
                        try await MusicAlbumEntry.findStart(in: image, using: entryReader)
                    }

                    try await playSong(in: app, window: window, game: game, vision: vision) {
                        report("\(label)，演奏中…")
                    }
                    let (result, _) = try await waitForScreen(game, vision, name: "返回列表按钮") { $0.results != nil }
                    if let button = result.results { try await game.click(button.location) }
                    played += 1
                    try await Task.sleep(for: .milliseconds(650))
                    (screen, title) = try await waitForAlbum(game, vision, returningTo: title)
                }

                try await game.click(CGPoint(x: 310.0 / 1920, y: 220.0 / 1080))
                try await Task.sleep(for: .milliseconds(450))
                (screen, title) = try await waitForAlbum(game, vision, changingFrom: title)
            } while title != firstSong
        }
        report("千音雅集专辑结束，演奏 \(played) 首，跳过 \(skipped) 首。")
        logger.notice("千音雅集专辑结束，演奏 \(played) 首，跳过 \(skipped) 首。")
    }

    /// 每一步都在新截图上定位控件，避免页面过场和窗口布局变化导致点偏。
    private static func clickControl(_ name: String, game: MapGameSession,
                                     locate: (CGImage) async throws -> MapScreenPoint?) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        repeat {
            let image = try await game.capture()
            if let point = try await locate(image) {
                try await game.click(point.location)
                logger.notice("千音雅集已点击「\(name, privacy: .public)」，画面位置 \(point.x, format: .fixed(precision: 3)), \(point.y, format: .fixed(precision: 3))。")
                return
            }
            try await Task.sleep(for: .milliseconds(180))
        } while ContinuousClock.now < deadline
        throw PlayCoverGame.failure("未识别到「\(name)」，已停止自动千音雅集。")
    }

    /// 核对曲名，适配曲目数不同的专辑并避免重复播放。
    private static func waitForAlbum(_ game: MapGameSession, _ vision: MusicGameVision,
                                     returningTo: String? = nil, changingFrom: String? = nil) async throws
        -> (MusicGameVision.Screen, String) {
        let deadline = ContinuousClock.now + .seconds(6)
        repeat {
            let image = try await game.capture()
            let screen = try await vision.inspect(image)
            if screen.album != nil, let title = try await vision.albumTitle(in: image),
               returningTo.map({ $0 == title }) != false, changingFrom != title {
                return (screen, title)
            }
            try await Task.sleep(for: .milliseconds(200))
        } while ContinuousClock.now < deadline
        throw PlayCoverGame.failure("无法确认主题专辑的当前曲目，已停止演奏。")
    }

    private static func playSong(in app: NSRunningApplication, window: PlayCoverGame.WindowSource,
                                 game: MapGameSession, vision: MusicGameVision, reportArmed: () -> Void) async throws {
        let (screen, image) = try await waitForScreen(game, vision, name: "乐曲演奏界面", timeout: .seconds(10)) {
            $0.pause != nil
        }
        guard let pause = screen.pause, let marker = MusicPlayMarker(image: image, bounds: pause.rectangle) else {
            throw PlayCoverGame.failure("无法定位千音雅集的演奏界面，已停止发键。")
        }
        try await AutoMusicGameTask.run(in: app, window: window, marker: marker, waitForResult: { output in
            let deadline = ContinuousClock.now + .seconds(600)
            var missingPlayingSince: ContinuousClock.Instant?
            while ContinuousClock.now < deadline {
                if let image = output.takeResultFrame() {
                    let screen = try await vision.inspectStreamFrame(image)
                    if screen.results != nil { return }
                    missingPlayingSince = screen.playing ? nil : (missingPlayingSince ?? .now)
                }
                if let missingPlayingSince, missingPlayingSince.duration(to: .now) > .seconds(5) { break }
                try await Task.sleep(for: .milliseconds(400))
            }
            throw PlayCoverGame.failure("未检测到乐曲结算，已停止自动演奏。")
        }, reportArmed: reportArmed)
    }

    /// 等待游戏响应和过场，超时后停止，避免向未确认的界面继续发输入。
    private static func waitForScreen(_ game: MapGameSession, _ vision: MusicGameVision, name: String,
                                      timeout: Duration = .seconds(5),
                                      matches: (MusicGameVision.Screen) -> Bool) async throws -> (MusicGameVision.Screen, CGImage) {
        let deadline = ContinuousClock.now + timeout
        repeat {
            let image = try await game.capture()
            let screen = try await vision.inspect(image)
            if matches(screen) { return (screen, image) }
            try await Task.sleep(for: .milliseconds(180))
        } while ContinuousClock.now < deadline
        throw PlayCoverGame.failure("未识别到\(name)，已停止自动千音雅集。")
    }
}
