import ReplayKit
import CoreMedia
import CoreVideo
import ImageIO

// 2.8.1 additions to 2.8.0's ownWindowCapture. Unverified on a device: nothing was compiled for iOS here.
extension SampleHandler {
    /// True when ScreenLingo's window was sent but this frame does not have the screen's shape (portrait against
    /// landscape after the ReplayKit orientation): the window could be anywhere in it, so the frame is paused.
    func ownWindowShapeMismatch(_ sampleBuffer: CMSampleBuffer, _ cfg: Config) -> Bool {
        guard cfg.appInterfaceVisible == true, OwnWindowCapture.valid(cfg.ownWindow) != nil,
              cfg.screenLandscape != nil else { return false }
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return true }
        var width = Double(CVPixelBufferGetWidth(pb)), height = Double(CVPixelBufferGetHeight(pb))
        if let n = CMGetAttachment(sampleBuffer, key: RPVideoSampleOrientationKey as CFString,
                                   attachmentModeOut: nil) as? NSNumber,
           let o = CGImagePropertyOrientation(rawValue: n.uint32Value),
           o == .left || o == .right || o == .leftMirrored || o == .rightMirrored {
            swap(&width, &height)
        }
        return !OwnWindowCapture.frameMatchesScreen(frameWidth: width, frameHeight: height, screenLandscape: cfg.screenLandscape)
    }

    /// Drops OCR lines inside ScreenLingo's own window (2.8.0 rule), for the normal read and, since 2.8.1, the quick
    /// first read too.
    func ownWindowFiltered(_ lines: [OCRLine], _ cfg: Config) -> [OCRLine] {
        guard cfg.appInterfaceVisible == true, let own = OwnWindowCapture.valid(cfg.ownWindow), !lines.isEmpty else { return lines }
        let kept = lines.filter { !OwnWindowCapture.excludes(x: $0.x, yFromBottom: $0.y, window: own) }
        ownWindowLinesDropped += lines.count - kept.count // 2.8.2
        return kept
    }
}
