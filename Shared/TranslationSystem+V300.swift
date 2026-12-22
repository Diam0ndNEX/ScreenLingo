import Foundation

// 3.0.0: caption zone (Legacy reads the part of the screen where subtitles change) and reading evidence (a worse
// re-read of the same subtitle does not replace a good one). Pure policy, no UI or engine state and no reference to
// types from Shared.swift, so Tests/HotPathAB compiles and tests it. Tested on Linux with simulated screens; nothing
// here was measured on a device when it was written.
extension TranslationHotPathAB {
    /// 3.0.0 switches: (setting key, pinned key, report label). Default ON; OFF gives the 2.8.3 behaviour.
    static let v300Switches: [(setting: String, pinned: String, report: String)] = [
        ("captionZone", "captionZonePinned", "captionZoneAB"),
        ("readingEvidence", "readingEvidencePinned", "readingEvidenceAB")
    ]
    /// Legacy only, CHANGES WHAT IS READ: once subtitles have repeatedly changed in one band of the screen, OCR reads
    /// that band instead of the whole area. The whole area is still read regularly.
    static var captionZone: Bool {
        !sessionOff.contains("captionZone") && ((UserDefaults.standard.object(forKey: "captionZonePinned") as? Bool) ?? true)
    }
    /// CHANGES WHICH READING IS TRANSLATED: a re-read of the subtitle on screen that only swaps well-known words for
    /// unknown look-alikes is ignored.
    static var readingEvidence: Bool {
        !sessionOff.contains("readingEvidence") && ((UserDefaults.standard.object(forKey: "readingEvidencePinned") as? Bool) ?? true)
    }
    static let v300ReportLabels: [(key: String, label: String)] = [
        ("captionZoneAB", "caption zone (Legacy reads the subtitle band)"),
        ("readingEvidenceAB", "worse re-reads ignored")
    ]
}

/// Edit distance with an upper bound (returns `limit + 1` when it is larger). Small strings only.
enum BoundedEdit {
    static func distance(_ a: [Character], _ b: [Character], limit: Int) -> Int {
        if a == b { return 0 }
        if abs(a.count - b.count) > limit { return limit + 1 }
        if a.isEmpty || b.isEmpty { return min(limit + 1, max(a.count, b.count)) }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var diagonal = row[0]
            row[0] = i
            var best = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                let value = min(row[j] + 1, row[j - 1] + 1, diagonal + cost)
                diagonal = row[j]
                row[j] = value
                best = min(best, value)
            }
            if best > limit { return limit + 1 }
        }
        return min(limit + 1, row[b.count])
    }
}

/// Learns, from whole-area reads alone, where on the screen text keeps changing. No app, video or layout rule: text
/// that stays the same (a watermark, a title, buttons, a HUD) is background, text that appears is an event, and the
/// zone is the band that holds the last events. A page where text changes everywhere never gets a zone.
///
/// What it gives up: new text outside the zone is seen at the next whole-area read, normally within 0.55-0.75 s and
/// never later than `urgentGap`. Any new text found outside the zone counts as an event, so the zone widens or is
/// given up. Coordinates are full-screen fractions, 0 = bottom.
struct CaptionZone {
    struct Line: Equatable {
        var text: String
        var x: Double
        var y: Double
        var h: Double
    }
    struct Scan: Equatable {
        var y0: Double
        var y1: Double
        /// True when only the zone is read.
        var narrow: Bool
    }
    enum Verdict: Equatable {
        /// Use these lines (background outside a trusted zone is already removed).
        case use([Line], keep: [Int])
        /// The narrow read cannot be trusted (nothing found, or a line is cut by the edge): read the whole area next.
        case readAll
    }

    /// Whole-area reads while nothing new is expected.
    static let calmGap = 0.75
    /// While the subtitle just changed or waits for its confirmation, the whole-area read may be put off this long.
    static let urgentGap = 1.6
    static let requiredEvents = 3
    static let keptEvents = 6
    /// The zone may cover at most this share of the configured area; a larger one saves too little.
    static let maximumShare = 0.6
    /// Without a new event for this long the zone is forgotten.
    static let lifetime = 25.0
    static let paddingInLineHeights = 1.7
    static let minimumPadding = 0.04
    static let edgeMarginInLineHeights = 0.3

    private struct Known { var line: Line; var seen: Double }
    private var known: [Known] = []
    private var events: [(low: Double, high: Double, line: Double, at: Double)] = []
    private var context = ""
    private var lastWhole = -Double.infinity
    private var seeded = false
    private var mustReadAll = false
    /// The last accepted read had no text in it (between two subtitles).
    private var quiet = true
    private var area = (0.0, 1.0)
    private(set) var zone: (low: Double, high: Double)?

    /// What to read now. `urgent`: the watched subtitle just changed, or a first reading waits for confirmation.
    mutating func scan(at time: Double, y0: Double, y1: Double, context: String, urgent: Bool) -> Scan {
        if self.context != context || area.0 != y0 || area.1 != y1 {
            self = CaptionZone()
            self.context = context
            area = (y0, y1)
        }
        if let newest = events.last?.at, time - newest > Self.lifetime { events.removeAll(); zone = nil }
        if let zone, !mustReadAll, time - lastWhole < (urgent ? Self.urgentGap : Self.calmGap) {
            return Scan(y0: zone.low, y1: zone.high, narrow: true)
        }
        mustReadAll = false
        lastWhole = time
        return Scan(y0: y0, y1: y1, narrow: false)
    }

    /// Takes the result of the read `scan` asked for.
    mutating func observe(_ lines: [Line], scan: Scan, at time: Double) -> Verdict {
        if scan.narrow {
            // Text vanished from the zone: look at the whole area once. While nothing is there, short reads are enough.
            guard !lines.isEmpty else {
                if quiet { return .use([], keep: []) }
                mustReadAll = true
                return .readAll
            }
            for line in lines {
                let margin = line.h * (0.5 + Self.edgeMarginInLineHeights)
                // An edge of the zone that is also the edge of the configured area cuts nothing off.
                if (line.y - margin < scan.y0 && scan.y0 > area.0 + 0.001) ||
                    (line.y + margin > scan.y1 && scan.y1 < area.1 - 0.001) {
                    mustReadAll = true
                    return .readAll
                }
            }
            note(lines, at: time)
            quiet = false
            return .use(lines, keep: Array(lines.indices))
        }
        note(lines, at: time)
        quiet = lines.isEmpty
        guard let zone else { return .use(lines, keep: Array(lines.indices)) }
        // Everything outside a zone is background by construction: new text outside it would have moved the zone.
        let keep = lines.indices.filter { lines[$0].y >= zone.low && lines[$0].y <= zone.high }
        quiet = keep.isEmpty
        return .use(keep.map { lines[$0] }, keep: keep)
    }

    /// The same line as before: same place and nearly the same letters (OCR noise, a clock, a view counter).
    static func isKnown(_ a: Line, _ b: Line) -> Bool {
        guard abs(a.y - b.y) <= max(0.012, max(a.h, b.h) * 0.6), abs(a.x - b.x) <= 0.12 else { return false }
        if a.text == b.text { return true }
        let x = Array(a.text.lowercased().filter { $0.isLetter || $0.isNumber }.prefix(80))
        let y = Array(b.text.lowercased().filter { $0.isLetter || $0.isNumber }.prefix(80))
        let longest = max(x.count, y.count)
        guard longest > 0 else { return true }
        let limit = max(1, Int(Double(longest) * 0.4))
        return BoundedEdit.distance(x, y, limit: limit) <= limit
    }

    private mutating func note(_ lines: [Line], at time: Double) {
        known.removeAll { time - $0.seen > 12 }
        var fresh: [Line] = []
        for line in lines {
            if let index = known.firstIndex(where: { Self.isKnown($0.line, line) }) {
                known[index].line = line
                known[index].seen = time
            } else {
                fresh.append(line)
            }
        }
        for line in fresh { known.append(Known(line: line, seen: time)) }
        if known.count > 120 { known.removeFirst(known.count - 120) }
        // The first read of a screen says nothing about what changes.
        guard seeded else { if !lines.isEmpty { seeded = true }; return }
        guard !fresh.isEmpty else { return }
        let low = fresh.map { $0.y - $0.h / 2 }.min()!, high = fresh.map { $0.y + $0.h / 2 }.max()!
        events.append((low, high, fresh.map(\.h).max()!, time))
        if events.count > Self.keptEvents { events.removeFirst(events.count - Self.keptEvents) }
        rebuild()
    }

    private mutating func rebuild() {
        guard events.count >= Self.requiredEvents else { zone = nil; return }
        let low = events.map(\.low).min()!, high = events.map(\.high).max()!
        let padding = max(Self.minimumPadding, events.map(\.line).max()! * Self.paddingInLineHeights)
        // Steps of 0.02, and an existing zone that still fits is kept, so the OCR image keeps its size.
        let wanted = (low: max(area.0, ((low - padding) * 50).rounded(.down) / 50),
                      high: min(area.1, ((high + padding) * 50).rounded(.up) / 50))
        if let zone, zone.low <= wanted.low, zone.high >= wanted.high,
           (zone.high - zone.low) - (wanted.high - wanted.low) < 0.12 { return }
        zone = wanted.high - wanted.low <= (area.1 - area.0) * Self.maximumShare ? wanted : nil
    }
}

/// Which words this session has really seen. A later reading of the subtitle that is on screen is ignored when it has
/// the same words except one or two that turned from a well-known word into a never-seen look-alike: that is an OCR
/// slip, not new text. Words only, in memory, never stored or exported.
struct ReadingEvidence {
    static let requiredSightings = 3
    static let minimumLetters = 4
    static let window = 4.0
    private var counts: [String: Int] = [:]
    private var last: [String] = []

    private static func words(_ text: String) -> [String] {
        text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }
    private static func core(_ word: String) -> String {
        word.lowercased().trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
    }

    mutating func forget() { counts.removeAll(); last.removeAll() }
    func sightings(_ word: String) -> Int { counts[Self.core(word), default: 0] }

    /// A confirmed caption that goes on to be translated. Its words count once the next, different caption arrives, in
    /// the form of its last accepted reading: a caption is never evidence for itself.
    mutating func learn(_ text: String) {
        let words = Self.words(text), finished = last
        last = words
        if words.count == finished.count, !words.isEmpty,
           zip(words, finished).filter({ $0 != $1 }).count <= max(1, words.count / 3) { return }
        for word in Set(finished.map(Self.core)) where word.count >= Self.minimumLetters {
            counts[word, default: 0] += 1
        }
        if counts.count > 4000 {
            counts = counts.compactMapValues { $0 > 1 ? $0 / 2 : nil }
        }
    }

    /// True when `reading` is a worse version of `shown`, which went on screen or into translation `age` seconds ago.
    func isWorse(_ reading: String, than shown: String, age: Double) -> Bool {
        guard age >= 0, age <= Self.window else { return false }
        let new = Self.words(reading), old = Self.words(shown)
        guard new.count == old.count, new.count >= 3 else { return false }
        var differences = 0
        for (a, b) in zip(old, new) where a != b {
            let known = Self.core(a), odd = Self.core(b)
            if known == odd { continue }   // only case or punctuation: not a reason to translate again, nor to refuse alone
            differences += 1
            guard differences <= max(1, new.count / 4), differences <= 2,
                  known.count >= Self.minimumLetters, odd.count >= Self.minimumLetters,
                  !known.contains(where: \.isNumber), !odd.contains(where: \.isNumber),
                  counts[known, default: 0] >= Self.requiredSightings, counts[odd, default: 0] == 0 else { return false }
            let x = Array(known), y = Array(odd)
            guard BoundedEdit.distance(x, y, limit: 2) <= 2 else { return false }
            // Word endings carry meaning (menino/menina, fala/falam): a difference only at the end is new text.
            let prefix = zip(x, y).prefix(while: { $0 == $1 }).count
            guard prefix < min(x.count, y.count) - 1 else { return false }
        }
        return differences > 0
    }
}
