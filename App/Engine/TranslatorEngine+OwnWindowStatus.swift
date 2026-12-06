import UIKit

/// 2.8.1 engine state, one stored property on TranslatorEngine (`v281`).
struct V281EngineState {
    /// The screen shape sent with the window (2.8.1 frame-shape check). Nil when no window is sent.
    var sentScreenLandscape: Bool?
    /// Since when the capture has been paused because ScreenLingo fills the screen; whether the status line said so.
    var ownPauseSince: Date?
    var ownPauseAnnounced = false
    /// Frames arrive but no OCR pass runs and nothing is paused (CaptureReadingWatch).
    var readWatch = CaptureReadingWatch()
    var notReadingAnnounced = false
    /// 2.8.3: the stuck read now running was already counted as inside Vision.
    var stuckInVisionCounted = false
}

// 2.8.1 additions to 2.8.0's ownWindowCapture: the screen shape for the extension's frame check, a status line when
// capture pauses because ScreenLingo fills the screen, and a status line when frames arrive but none are read (the
// 2.8.0 heartbeat only sees a single read that runs for long). Unverified on a device; nothing compiled for iOS here.
extension TranslatorEngine {
    /// Whether the foreground ScreenLingo scene's screen is wider than tall, in the orientation the person sees.
    func currentScreenLandscape() -> Bool? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive })
                ?? scenes.first(where: { $0.activationState == .foregroundInactive }) else { return nil }
        let bounds = scene.screen.coordinateSpace.bounds
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        return bounds.width > bounds.height
    }

    /// Once a second from `tick()`, after `refreshOwnWindow()`: screen shape changes and the pause status line.
    func ownWindowStatusTick() {
        let landscape = (appInterfaceVisible && sentOwnWindow != nil) ? currentScreenLandscape() : nil
        if landscape != v281.sentScreenLandscape {
            v281.sentScreenLandscape = landscape
            syncConfig()
        }
        guard TranslationHotPathAB.ownWindowCapture else { return }
        if captureAlive && !paused && !manualMode && ownInterfaceBlocksCapture {
            let since = v281.ownPauseSince ?? Date()
            v281.ownPauseSince = since
            if !v281.ownPauseAnnounced, Date().timeIntervalSince(since) > OwnWindowPauseNotice.delay {
                v281.ownPauseAnnounced = true
                status = "Paused while ScreenLingo is on screen. Switch to your video to translate."
            }
        } else {
            if v281.ownPauseAnnounced, captureAlive { status = "Capture is reading the screen again" }
            v281.ownPauseSince = nil
            v281.ownPauseAnnounced = false
        }
    }

    /// Every packet: frames received against OCR passes and paused frames.
    func noteCaptureFrames(_ p: Packet, connected: Bool) {
        if connected { v281.readWatch.clear(); v281.notReadingAnnounced = false }
        // 2.8.3: Vision time limit in the extension (SampleHandler+VisionGuard.swift).
        if (p.readBusyMs ?? 0) >= 5000, p.readBusyInVision == true {
            if !v281.stuckInVisionCounted, diag.enabled { diag.s.captureReadStuckInVision += 1 }
            v281.stuckInVisionCounted = true
        } else if p.kind == "ping" { v281.stuckInVisionCounted = false }
        if diag.enabled {
            if let n = p.visionCancelled { diag.s.visionCancelled = n }
            if let n = p.visionAbandoned { diag.s.visionAbandoned = n }
        }
        if diag.enabled { // 2.8.2: extension totals for the report
            if let n = p.ownWindowLinesDropped { diag.s.ownWindowLinesDropped = n }
            if let n = p.ownWindowShapePaused { diag.s.ownWindowShapePaused = n }
        }
        guard TranslationHotPathAB.ownWindowCapture, let passes = p.passes else { return }
        let stuck = v281.readWatch.observe(frames: p.frames, passes: passes, paused: p.pausedSkipped ?? 0,
                                           intervalSeconds: (p.effectiveOCRIntervalMs ?? 0) / 1000,
                                           at: ProcessInfo.processInfo.systemUptime)
        if stuck {
            v281.notReadingAnnounced = true
            status = "Capture is receiving the screen but not reading it. If this lasts, stop and start the broadcast."
            diag.log("Capture frames arrive but no OCR pass ran")
            diag.noteRuntimeState("capture_not_reading")
            if diag.enabled { diag.s.captureNotReading += 1 }
        } else if v281.notReadingAnnounced, !v281.readWatch.stuck {
            v281.notReadingAnnounced = false
            status = "Capture is reading the screen again"
        }
    }
}
