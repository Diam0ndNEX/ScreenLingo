import Foundation

// 2.8.1: three additions to 2.8.0's ownWindowCapture (no new switch; switch off gives the 2.7.2 behaviour).
// Pure policy, no reference to types from Shared.swift, so Tests/ThreeModes compiles and tests it.
// Nothing here was compiled for iOS or measured on a device when it was written.
extension OwnWindowCapture {
    /// The window can be cut out of a frame only when the frame has the screen's shape (landscape or portrait after
    /// the ReplayKit orientation). Otherwise the window could be anywhere in it, so the whole frame is paused.
    /// A square frame says nothing and is accepted; an unknown screen shape (older app) keeps the 2.8.0 rule.
    static func frameMatchesScreen(frameWidth: Double, frameHeight: Double, screenLandscape: Bool?) -> Bool {
        guard let screenLandscape else { return true }
        guard frameWidth > 0, frameHeight > 0 else { return false }
        if abs(frameWidth - frameHeight) < 1 { return true }
        return (frameWidth > frameHeight) == screenLandscape
    }
}

/// 2.8.1: how long a pause because ScreenLingo fills the screen lasts before the status line says so.
enum OwnWindowPauseNotice {
    static let delay = 3.0
}

/// 2.8.1 (under ownWindowCapture), second guard next to the 2.8.0 read-busy heartbeat. Frames arrive but none are read: something in the extension is stuck or every
/// frame is skipped. Pauses (by the person or for ScreenLingo's own window) are not counted as stuck.
struct CaptureReadingWatch {
    static let minimumFrames = 10
    static let minimumSeconds = 8.0
    struct Mark: Equatable { let frames: Int; let passes: Int; let paused: Int; let at: Double }
    private(set) var mark: Mark?
    private(set) var reported = false

    /// Feed the latest counters from the extension. Returns true once per stuck stretch, when it starts.
    mutating func observe(frames: Int, passes: Int, paused: Int, intervalSeconds: Double, at now: Double) -> Bool {
        guard let m = mark, frames >= m.frames, passes >= m.passes, paused >= m.paused else {
            mark = Mark(frames: frames, passes: passes, paused: paused, at: now); reported = false; return false
        }
        if passes > m.passes || paused > m.paused {
            mark = Mark(frames: frames, passes: passes, paused: paused, at: now); reported = false; return false
        }
        let limit = max(Self.minimumSeconds, 3 * max(0, intervalSeconds))
        guard !reported, frames - m.frames >= Self.minimumFrames, now - m.at >= limit else { return false }
        reported = true
        return true
    }

    var stuck: Bool { reported }
    mutating func clear() { mark = nil; reported = false }
}
