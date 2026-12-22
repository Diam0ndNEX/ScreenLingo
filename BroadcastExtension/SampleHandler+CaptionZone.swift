import CoreGraphics
import Foundation

// 3.0.0 (switch captionZone, Legacy only): reads the band where subtitles change instead of the whole area
// (CaptionZone in Shared/TranslationSystem+V300.swift). Until 2.8.3 only Low Latency ever read less than the whole
// area, so every Legacy read paid for the full screen. Unverified on a device: nothing was compiled for iOS here.
extension SampleHandler {
    /// The part of the screen to read now, or nil when the zone is not in use.
    func planCaptionZone(_ cfg: Config, y0: Double, y1: Double, context: String) -> CaptionZone.Scan? {
        guard cfg.captionZone == true, cfg.focusedCaptionOCR != true else { return nil }
        let scan = captionZone.scan(at: readStartedMonotonic, y0: y0, y1: y1, context: context, urgent: zoneUrgent)
        if scan.narrow { zoneReads += 1 } else { zoneWholeReads += 1 }
        return scan
    }

    /// Applies the zone to the lines of one read. False: the narrow read is not usable, read the whole area next.
    func applyCaptionZone(_ lines: inout [OCRLine], _ scan: CaptionZone.Scan) -> Bool {
        let bounds = lines.map { CaptionZone.Line(text: $0.t, x: $0.x, y: $0.y, h: $0.h) }
        switch captionZone.observe(bounds, scan: scan, at: readStartedMonotonic) {
        case .use(_, let keep):
            if keep.count != lines.count { lines = keep.map { lines[$0] } }
            return true
        case .readAll:
            zoneRejected += 1
            return false
        }
    }

    /// The longest side the whole area would have. A narrow read uses the same scale as a whole read, so both see
    /// the text at the same size (the same letters come out) and the narrow image really has fewer pixels.
    func zoneReferenceEdge(_ extent: CGRect, y0: Double, y1: Double) -> CGFloat {
        max(extent.width, extent.height * CGFloat(y1 - y0))
    }
}
