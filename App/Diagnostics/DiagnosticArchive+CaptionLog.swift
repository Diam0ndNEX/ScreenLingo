import Foundation

/// 2.8.2: one caption decision, with its text, for the report's caption log. Kept on this device by CaptionLogStore
/// (bounded, removed after 14 days, never in a private session) and only put into a report while the setting
/// "Include caption text in reports" (key flaggedCaptionText) is on. It lives in a DiagnosticArchive part because the
/// report writer needs it and the archive test programs compile only those parts.
struct CaptionLogEntry: Codable, Equatable {
    var date: Date
    /// "legacy" or "lowLatency".
    var mode: String
    /// CaptionLogOutcome raw value.
    var outcome: String
    /// "pt→en"
    var languages: String
    /// What OCR read (the input).
    var source: String
    /// What the translator returned for it (the output).
    var translation: String
    /// For a held caption: the translation that stayed on screen instead.
    var onScreen: String? = nil
    var totalMs: Int? = nil
    var ocrMs: Int? = nil
    var confirmMs: Int? = nil
    var queueMs: Int? = nil
    var translateMs: Int? = nil
    /// True when the translation came from memory (no model call).
    var memory: Bool? = nil
    /// 2.8.3, Legacy with diagnostics on: "fresh" (translated after confirmation), "early" (an early translation of
    /// the same text was used) or "memory". In 2.8.2 `memory` was always empty (wrong source); it now follows this.
    var path: String? = nil
    /// Lowest OCR line confidence of the reading (0...1), when the capture reported it.
    var ocrConfidence: Double? = nil
    /// Quality flags of a shown caption (CaptionFlag raw values).
    var flags: [String]? = nil
    var version: String
}

/// What happened to a translated caption.
enum CaptionLogOutcome: String, CaseIterable {
    case shown
    /// 2.8.0 stableTranslation: same translation (only copied words differ), not drawn again.
    case heldSameTranslation = "held_same_translation"
    /// 2.6.4 stableDisplay: another OCR reading of the shown caption.
    case heldOtherReading = "held_other_reading"
    /// 2.6.4 stableDisplay: flipped back to a caption shown moments ago.
    case heldFlipBack = "held_flip_back"
    /// Low Latency: the frame on screen is already identical.
    case heldIdentical = "held_identical"
    /// Legacy: a recent fragment of the shown caption.
    case droppedFragment = "dropped_fragment"
    /// The floating-window frame could not be prepared.
    case renderFailed = "render_failed"
    /// 2.8.3 skipTargetLanguage: the block was already in the target language; not translated or shown.
    case skippedTargetLanguage = "skipped_target_language"

    var title: String {
        switch self {
        case .shown: return "shown"
        case .heldSameTranslation: return "kept: same translation"
        case .heldOtherReading: return "kept: other reading"
        case .heldFlipBack: return "kept: flip back"
        case .heldIdentical: return "kept: identical frame"
        case .droppedFragment: return "dropped: fragment"
        case .renderFailed: return "frame failed"
        case .skippedTargetLanguage: return "skipped: already target language"
        }
    }
}

/// 2.8.2: report section with the caption log: input (OCR text) and output (translation) of every caption in the
/// selected runs, what happened to it, and its timing. Text appears only when the caption-text setting is on.
enum CaptionLogReport {
    /// Rows of the full log in one report; the rest is counted.
    static let maximumRows = 1500
    static let maximumCellCharacters = 220

    static func cell(_ text: String?) -> String {
        guard let text, !text.isEmpty else { return "" }
        let flat = text.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " / ")
            .replacingOccurrences(of: "|", with: "¦")
        return flat.count > maximumCellCharacters ? String(flat.prefix(maximumCellCharacters)) + "…" : flat
    }

    static func ms(_ value: Int?) -> String { value.map(String.init) ?? "" }

    static func lines(_ entries: [CaptionLogEntry]) -> [String] {
        guard !entries.isEmpty else { return [] }
        let ordered = entries.sorted { $0.date < $1.date }
        let start = ordered[0].date
        func clock(_ date: Date) -> String {
            let s = max(0, Int(date.timeIntervalSince(start)))
            return String(format: "%d:%02d", s / 60, s % 60)
        }
        var out: [String] = []
        out.append("## 10. Caption log (2.8.2)")
        out.append("")
        out.append("Every translated caption in these runs: what OCR read (input), what the translator returned (output), what the app did with it and how long it took. Times are from the first caption. \"kept\" rows were translated but not drawn; \"on screen\" is the translation that stayed. Total = first OCR sighting to frame enqueue.")
        out.append("")
        // Outcome counts.
        var counts: [String: Int] = [:]
        for entry in ordered { counts[entry.outcome, default: 0] += 1 }
        out.append("| outcome | captions |")
        out.append("|---|---|")
        for outcome in CaptionLogOutcome.allCases where counts[outcome.rawValue, default: 0] > 0 {
            out.append("| \(outcome.title) | \(counts[outcome.rawValue, default: 0]) |")
        }
        let shown = ordered.filter { $0.outcome == CaptionLogOutcome.shown.rawValue }
        let memory = shown.filter { $0.memory == true || $0.path == "memory" }.count
        let early = shown.filter { $0.path == "early" }.count
        let known = shown.filter { $0.path != nil || $0.memory != nil }.count
        let lowConfidence = ordered.filter { ($0.ocrConfidence ?? 1) <= 0.5 }
        out.append("")
        out.append(known == 0
            ? "Translation source of shown captions: not recorded (needs Diagnostics on; 2.8.2 logs never recorded it)."
            : "Shown captions: \(memory) from memory, \(early) from an early translation, \(known - memory - early) translated after confirmation (of \(known) with a recorded source).")
        out.append("Readings where Vision rated an OCR line 0.5 or lower: \(lowConfidence.count). Vision gives coarse values (about 0.3, 0.5 or 1.0), so this is a rough sign of a hard-to-read line, not a measure.")
        out.append("")
        // Slowest shown captions.
        let slowest = shown.filter { $0.totalMs != nil }.sorted { ($0.totalMs ?? 0) > ($1.totalMs ?? 0) }.prefix(10)
        if !slowest.isEmpty {
            out.append("Slowest shown captions:")
            out.append("")
            out.append("| time | mode | total ms | OCR | confirm | queue | translate | path | source | translation |")
            out.append("|---|---|---|---|---|---|---|---|---|---|")
            for e in slowest {
                out.append("| \(clock(e.date)) | \(e.mode) | \(ms(e.totalMs)) | \(ms(e.ocrMs)) | \(ms(e.confirmMs)) | \(ms(e.queueMs)) | \(ms(e.translateMs)) | \(e.path ?? (e.memory == true ? "memory" : "")) | \(cell(e.source)) | \(cell(e.translation)) |")
            }
            out.append("")
        }
        // Full log.
        out.append("Full log\(ordered.count > maximumRows ? " (first \(maximumRows) of \(ordered.count))" : ""):")
        out.append("")
        out.append("| time | mode | outcome | total ms | OCR conf | source (input) | translation (output) | on screen | flags |")
        out.append("|---|---|---|---|---|---|---|---|---|")
        for e in ordered.prefix(maximumRows) {
            let title = CaptionLogOutcome(rawValue: e.outcome)?.title ?? cell(e.outcome)
            let confidence = e.ocrConfidence.map { String(format: "%.2f", $0) } ?? ""
            out.append("| \(clock(e.date)) | \(e.mode) | \(title) | \(ms(e.totalMs)) | \(confidence) | \(cell(e.source)) | \(cell(e.translation)) | \(cell(e.onScreen)) | \((e.flags ?? []).joined(separator: ", ")) |")
        }
        out.append("")
        return out
    }
}
