import SwiftUI

/// 2.8.2 engine state, one stored property on TranslatorEngine (`v282`).
struct V282EngineState {
    /// Quality flags of the caption shown last (set by noteShownSignals, read by the caption log).
    var lastShownFlags: [String] = []
}

// 2.8.2: the caption log. Every translated capture caption that reaches show() is written with its input (OCR text),
// output (translation), what happened to it (shown, kept, dropped) and its timing, so a report can show whether
// input and output were good. Typed and photo text (manual entries) are not capture work and are not logged.
extension TranslatorEngine {
    func logCaption(_ outcome: CaptionLogOutcome, _ text: String, _ result: String, timing: PresentationTiming) {
        guard CaptionLogStore.enabled, !flag("privateSession", false) else { return }
        guard let packet = timing.packet, !(packet.candidateID?.hasPrefix("manual-") ?? false) else { return }
        let source = sourceCode == "auto" ? detectedLang : sourceCode
        var entry = CaptionLogEntry(date: Date(), mode: activeTranslationSystem == .legacy ? "legacy" : "lowLatency",
                                    outcome: outcome.rawValue, languages: "\(source)→\(targetCode)",
                                    source: text, translation: result, version: AppVersion.full)
        entry.ocrConfidence = packet.lines.compactMap(\.confidence).min()
        entry.memory = timing.savedRequests > 0 ? true : nil
        if outcome == .shown {
            let l = latency.last
            entry.totalMs = Int(l.total.rounded())
            entry.ocrMs = Int(l.recognition.rounded())
            entry.confirmMs = Int(l.confirmation.rounded())
            entry.queueMs = Int(l.queue.rounded())
            entry.translateMs = Int(l.translation.rounded())
            entry.flags = v282.lastShownFlags.isEmpty ? nil : v282.lastShownFlags
        } else {
            entry.onScreen = translated
            entry.translateMs = Int(timing.processingMs.rounded())
            if timing.firstSeen > 0 { entry.totalMs = Int((max(0, Date().timeIntervalSince1970 - timing.firstSeen) * 1000).rounded()) }
        }
        CaptionLogStore.shared.add(entry)
        if diag.enabled { diag.s.captionsLogged += 1 }
    }
}
