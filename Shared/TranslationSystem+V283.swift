import Foundation

// 2.8.3, from report 2.8.2 build 136 (iPad, 11.7 min, Legacy). Pure policy, no reference to types from Shared.swift,
// so Tests/ThreeModes compiles and tests it. Nothing here was compiled for iOS or measured on a device.
extension TranslationHotPathAB {
    /// 2.8.3 switches: (setting key, pinned key, report label). Default ON; OFF gives the 2.8.2 behaviour.
    static let v283Switches: [(setting: String, pinned: String, report: String)] = [
        ("skipTargetLanguage", "skipTargetLanguagePinned", "skipTargetLanguageAB")
    ]
    /// CHANGES WHAT IS TRANSLATED: a text block that is already in the target language (for example English YouTube
    /// titles, buttons and comments while translating Portuguese to English) is not translated or shown.
    static var skipTargetLanguage: Bool {
        !sessionOff.contains("skipTargetLanguage") && ((UserDefaults.standard.object(forKey: "skipTargetLanguagePinned") as? Bool) ?? true)
    }
    static let v283ReportLabels: [(key: String, label: String)] = [
        ("skipTargetLanguageAB", "text already in the target language is not translated")
    ]
}

/// 2.8.3: time limit of one Vision OCR call in the capture extension (SampleHandler+VisionGuard.swift).
enum VisionReadLimit {
    /// Normal reads take 0.1 to 0.5 s (build 136: OCR P99 295 ms, max 506 ms on iPad; iPhone is slower).
    static let normal = 4.0
    /// After a cancel, how long to wait before the call is left behind.
    static let cancelGrace = 0.5
    /// A limit kept between 1 s and 30 s.
    static func seconds(_ limit: Double) -> Double { limit.isFinite ? min(30, max(1, limit)) : normal }
}

/// 2.8.3: a text block already in the target language does not need translating. Decided from language-recognizer
/// probabilities, for any language pair; no word or app lists. Short text is always translated, because a few words
/// say little about their language ("LIVE", "SIR", names).
enum TargetLanguageGate {
    static let minimumLetters = 12
    static let minimumWords = 3
    static let minimumProbability = 0.9
    /// The source language may have at most this probability (a mixed line keeps being translated).
    static let maximumSourceProbability = 0.05

    static func base(_ code: String) -> String {
        String(code.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first ?? "")
    }

    /// `hypotheses`: language code → probability for this block. `source` may be "auto".
    static func isAlreadyTarget(_ text: String, hypotheses: [String: Double], target: String, source: String) -> Bool {
        let t = base(target), s = base(source)
        guard !t.isEmpty, t != s else { return false }
        guard text.reduce(0, { $0 + ($1.isLetter ? 1 : 0) }) >= minimumLetters else { return false }
        let words = text.split(whereSeparator: { !$0.isLetter }).filter { $0.count >= 2 }.count
        guard words >= minimumWords else { return false }
        var targetProbability = 0.0, sourceProbability = 0.0
        for (code, p) in hypotheses {
            let b = base(code)
            if b == t { targetProbability = max(targetProbability, p) }
            if b == s { sourceProbability = max(sourceProbability, p) }
        }
        return targetProbability >= minimumProbability && sourceProbability <= maximumSourceProbability
    }
}
