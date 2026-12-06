import NaturalLanguage

// 2.8.3 (switch skipTargetLanguage, default on). Report 2.8.2 build 136: while the person browsed YouTube, English
// titles, view counts, buttons and comments were read and "translated" from Portuguese to English; 53 of 232 shown
// captions came back unchanged. A block already in the target language is now dropped before translation, in every
// mode. Decided by TargetLanguageGate from the language recognizer, for any pair. Unverified on a device.
extension TranslatorEngine {
    func withoutTargetLanguage(_ texts: [String], packet p: Packet) -> [String] {
        guard TranslationHotPathAB.skipTargetLanguage, !texts.isEmpty else { return texts }
        let source = sourceCode, target = targetCode
        var kept: [String] = []
        kept.reserveCapacity(texts.count)
        for text in texts {
            let (_, hypotheses) = languageEvidence(text, limit: 3)
            let byCode = Dictionary(hypotheses.map { ($0.key.rawValue, $0.value) }, uniquingKeysWith: max)
            if TargetLanguageGate.isAlreadyTarget(text, hypotheses: byCode, target: target, source: source) {
                if p.stable != false {
                    if diag.enabled { diag.s.targetLanguageSkipped += 1 }
                    logSkippedTargetLanguage(text, packet: p)
                }
                continue
            }
            kept.append(text)
        }
        return kept
    }
}
