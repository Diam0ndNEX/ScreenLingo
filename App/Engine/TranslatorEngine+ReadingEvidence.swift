import Foundation

// 3.0.0 (switch readingEvidence, default on). Reports 2.7.1 b132 and 2.8.2 b136: one subtitle was read several ways
// ("Tia Cassipsi" / "Tia Cassiosm") and each variant was a new translation; good readings were replaced by misread
// ones. The policy is ReadingEvidence (Shared/TranslationSystem+V300.swift). Unverified on a device.
extension TranslatorEngine {
    /// True when this confirmed reading is a worse version of the subtitle on screen. Otherwise its words are learned.
    func ignoresWorseReading(_ texts: [String], packet: Packet, now: Date) -> Bool {
        guard TranslationHotPathAB.readingEvidence, !texts.isEmpty else { return false }
        let reading = texts.joined(separator: "\n")
        if showing, !original.isEmpty {
            let age = now.timeIntervalSince(lastShowDate)
            if readingEvidence.isWorse(reading, than: original, age: age) {
                diag.noteV250(counter: "worseReadingsIgnored")
                diag.notePipelineDecision(candidate: packet.candidateID, frameIndex: packet.frames,
                    stage: "duplicate_detection", reason: "worse_reading_ignored")
                lastTextDate = now
                clearTask?.cancel(); clearTask = nil   // the subtitle is still on screen
                return true
            }
            // The subtitle on screen was the misread one: the steady-display rules must not hold its correction back.
            if readingEvidence.isWorse(original, than: reading, age: age) {
                displayStability.forget()
                translationStability.forget()
            }
        }
        readingEvidence.learn(reading)
        return false
    }
}
