// ScreenLingo – Shared – Library logic (3.0.0): sessions, transcripts, words, review cards, activity
// Pure Foundation. Works on any language: no word lists, no app or video rules. Tested in Tests/main.swift.
import Foundation

/// What the Library logic needs to know about one saved translation.
protocol LibraryEntry {
    var id: UUID { get }
    var original: String { get }
    var translated: String { get }
    var date: Date { get }
    var starred: Bool { get }
    var sourceLanguage: String? { get }
    var targetLanguage: String? { get }
}

// MARK: - Sessions

/// One sitting: translations with no pause longer than `LibrarySessions.gap` between them. Oldest line first.
struct LibrarySession<Entry: LibraryEntry>: Identifiable {
    let entries: [Entry]
    var id: UUID { entries[0].id }
    var start: Date { entries[0].date }
    var end: Date { entries[entries.count - 1].date }
    var duration: TimeInterval { end.timeIntervalSince(start) }

    /// The most common language pair, for example "pt>en".
    var pair: (source: String, target: String)? {
        var counts: [String: Int] = [:]
        for e in entries { if let s = e.sourceLanguage, let t = e.targetLanguage { counts["\(s)>\(t)", default: 0] += 1 } }
        guard let best = counts.max(by: { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key })?.key else { return nil }
        let parts = best.split(separator: ">", maxSplits: 1).map(String.init)
        return parts.count == 2 ? (parts[0], parts[1]) : nil
    }
}

enum LibrarySessions {
    static let gap: TimeInterval = 15 * 60

    /// Newest session first. `entries` may be in any order.
    static func group<E: LibraryEntry>(_ entries: [E], gap: TimeInterval = gap) -> [LibrarySession<E>] {
        let ordered = entries.sorted { $0.date < $1.date }
        var out: [LibrarySession<E>] = []
        var current: [E] = []
        for entry in ordered {
            if let last = current.last, entry.date.timeIntervalSince(last.date) > gap {
                out.append(LibrarySession(entries: current))
                current = []
            }
            current.append(entry)
        }
        if !current.isEmpty { out.append(LibrarySession(entries: current)) }
        return out.reversed()
    }

    /// Names that keep coming back tell sessions apart better than a date ("Drex, Zeus"). A name is a word that is
    /// written with a capital inside sentences, at least `minimum` times, and never in lower case.
    static func names<E: LibraryEntry>(in session: LibrarySession<E>, minimum: Int = 3, limit: Int = 3) -> [String] {
        var upper: [String: Int] = [:], lower = Set<String>()
        for entry in session.entries {
            for line in entry.translated.split(whereSeparator: \.isNewline) {
                var sentenceStart = true
                for raw in line.split(whereSeparator: \.isWhitespace) {
                    let label = raw.hasSuffix(":")
                    let word = raw.trimmingCharacters(in: CharacterSet.letters.inverted)
                    defer { sentenceStart = raw.last.map { ".!?…:".contains($0) } ?? false }
                    guard word.count >= 3, let first = word.first, first.isLetter, first.isUppercase || first.isLowercase else { continue }
                    if first.isLowercase { lower.insert(word.lowercased()); continue }
                    // SHOUTED text says nothing about names; a sentence start only counts for a speaker label.
                    guard word.dropFirst().contains(where: \.isLowercase), !sentenceStart || label else { continue }
                    upper[word, default: 0] += 1
                }
            }
        }
        return upper.filter { $0.value >= minimum && !lower.contains($0.key.lowercased()) }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(limit).map(\.key)
    }
}

// MARK: - Transcripts

enum TranscriptFormat: String, CaseIterable, Identifiable {
    case srt, vtt, text, bilingual, markdown
    var id: String { rawValue }
    var title: String {
        switch self {
        case .srt: "Subtitles (SRT)"
        case .vtt: "Subtitles (WebVTT)"
        case .text: "Translation only"
        case .bilingual: "Original and translation"
        case .markdown: "Markdown"
        }
    }
    var fileExtension: String {
        switch self { case .srt: "srt"; case .vtt: "vtt"; case .text, .bilingual: "txt"; case .markdown: "md" }
    }
}

enum Transcript {
    /// One subtitle often reaches the Library more than once (read again, or while it was still growing). Only the
    /// last state of such a chain is kept.
    static func cleaned<E: LibraryEntry>(_ entries: [E], window: TimeInterval = 6) -> [E] {
        var out: [E] = []
        for entry in entries.sorted(by: { $0.date < $1.date }) {
            if let last = out.last, entry.date.timeIntervalSince(last.date) <= window,
               continues(last.original, entry.original) || continues(last.translated, entry.translated) {
                out[out.count - 1] = entry
            } else {
                out.append(entry)
            }
        }
        return out
    }

    private static func continues(_ old: String, _ new: String) -> Bool {
        let a = TextSim.norm(old), b = TextSim.norm(new)
        guard a.count >= 4, b.count >= 4 else { return a == b && !a.isEmpty }
        return b.hasPrefix(a) || TextSim.similar(old, new, 0.8)
    }

    /// Lines are shown from the moment they were translated until the next one, at most `longest` seconds.
    static func render<E: LibraryEntry>(_ entries: [E], as format: TranscriptFormat, title: String = "",
                                        longest: TimeInterval = 7) -> String {
        let lines = cleaned(entries)
        guard let start = lines.first?.date else { return "" }
        switch format {
        case .srt, .vtt:
            var blocks: [String] = []
            for (i, line) in lines.enumerated() {
                let from = line.date.timeIntervalSince(start)
                let next = i + 1 < lines.count ? lines[i + 1].date.timeIntervalSince(start) - 0.05 : from + longest
                let to = max(from + 0.5, min(next, from + longest))
                let body = line.translated.split(whereSeparator: \.isNewline).joined(separator: "\n")
                let time = "\(clock(from, format)) --> \(clock(to, format))"
                blocks.append(format == .srt ? "\(i + 1)\n\(time)\n\(body)" : "\(time)\n\(body)")
            }
            return (format == .vtt ? "WEBVTT\n\n" : "") + blocks.joined(separator: "\n\n") + "\n"
        case .text:
            return lines.map(\.translated).joined(separator: "\n") + "\n"
        case .bilingual:
            return lines.map { "\($0.original)\n→ \($0.translated)" }.joined(separator: "\n\n") + "\n"
        case .markdown:
            var out = title.isEmpty ? [] : ["# \(title)", ""]
            out += lines.map { "**\(inline($0.translated))**  \n\(inline($0.original))\n" }
            return out.joined(separator: "\n") + "\n"
        }
    }

    private static func inline(_ s: String) -> String { s.split(whereSeparator: \.isNewline).joined(separator: " ") }

    static func clock(_ seconds: TimeInterval, _ format: TranscriptFormat) -> String {
        let ms = Int((max(0, seconds) * 1000).rounded())
        let text = String(format: "%02d:%02d:%02d.%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
        return format == .srt ? text.replacingOccurrences(of: ".", with: ",") : text
    }
}

// MARK: - Words

struct LibraryWord: Identifiable, Equatable {
    /// Lower-case form, unique per source language.
    let key: String
    /// The form seen most often.
    let word: String
    let language: String
    /// Number of different captions with this word.
    let count: Int
    let lastSeen: Date
    /// The newest caption with it.
    let example: String
    let exampleTranslation: String
    var id: String { language + "|" + key }
}

enum LibraryWords {
    private struct Stat { var forms: [String: Int] = [:]; var count = 0; var capital = 0; var newest: Int }

    /// Words worth learning, most useful first. Words in a large share of all captions are grammar ("que", "de"), words
    /// that are nearly always capitalised are names; both are found from the text itself, without lists.
    static func rank<E: LibraryEntry>(_ entries: [E], language: String, minimumCount: Int = 2, limit: Int = 200,
                                      tokenize: (String) -> [String]) -> [LibraryWord] {
        let lines = Transcript.cleaned(entries.filter { $0.sourceLanguage.map(base) == base(language) })
        guard !lines.isEmpty else { return [] }
        var stats: [String: Stat] = [:]
        for (index, line) in lines.enumerated() {
            var seen = Set<String>()
            for token in tokenize(line.original) {
                guard let first = token.first, first.isLetter, !token.contains(where: \.isNumber) else { continue }
                // One letter is a word only in scripts without letter case (猫).
                let cased = first.isUppercase || first.isLowercase
                guard token.count >= (cased ? 3 : 1) else { continue }
                let key = token.lowercased()
                guard seen.insert(key).inserted else { continue }
                var stat = stats[key] ?? Stat(newest: index)
                stat.forms[token, default: 0] += 1
                stat.count += 1
                if first.isUppercase { stat.capital += 1 }
                stat.newest = index   // lines are oldest first
                stats[key] = stat
            }
        }
        let ceiling = max(4, Int((Double(lines.count) * 0.05).rounded(.up)))
        return stats.compactMap { key, stat -> LibraryWord? in
            guard stat.count >= minimumCount, stat.count <= ceiling,
                  Double(stat.capital) < Double(stat.count) * 0.8 else { return nil }
            let word = stat.forms.max { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }?.key ?? key
            let newest = lines[stat.newest]
            return LibraryWord(key: key, word: word, language: base(language), count: stat.count, lastSeen: newest.date,
                               example: newest.original, exampleTranslation: newest.translated)
        }
        .sorted { $0.count != $1.count ? $0.count > $1.count : ($0.lastSeen != $1.lastSeen ? $0.lastSeen > $1.lastSeen : $0.key < $1.key) }
        .prefix(limit).map { $0 }
    }

    static func base(_ code: String) -> String {
        String(code.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first ?? "")
    }
}

// MARK: - Review cards

/// A word the person is learning. The next date follows from the answers (a small spaced-repetition rule).
struct ReviewCard: Codable, Equatable, Identifiable {
    enum Answer: String, CaseIterable { case again, hard, good, easy }

    let key: String
    let language: String
    var word: String
    var meaning: String
    var example: String
    var exampleTranslation: String
    var added: Date
    var due: Date
    var intervalDays = 0.0
    var ease = 2.3
    var correctInARow = 0
    var reviews = 0
    var id: String { language + "|" + key }
    /// Known well: not due again for three weeks or more.
    var isKnown: Bool { intervalDays >= 21 }

    init(word: LibraryWord, meaning: String, now: Date) {
        key = word.key; language = word.language; self.word = word.word; self.meaning = meaning
        example = word.example; exampleTranslation = word.exampleTranslation
        added = now; due = now
    }

    mutating func answer(_ answer: Answer, now: Date) {
        reviews += 1
        switch answer {
        case .again:
            correctInARow = 0; ease = max(1.3, ease - 0.2); intervalDays = 0
            due = now.addingTimeInterval(5 * 60)
            return
        case .hard:
            ease = max(1.3, ease - 0.1)
            intervalDays = max(1, intervalDays * 1.2)
        case .good:
            intervalDays = correctInARow == 0 ? 1 : (correctInARow == 1 ? 3 : intervalDays * ease)
        case .easy:
            ease = min(3, ease + 0.1)
            intervalDays = correctInARow == 0 ? 4 : max(7, intervalDays * ease * 1.3)
        }
        intervalDays = min(365, intervalDays)
        correctInARow += 1
        due = now.addingTimeInterval(intervalDays * 86400)
    }
}

enum ReviewDeck {
    /// Cards due now, the longest overdue first.
    static func due(_ cards: [ReviewCard], now: Date) -> [ReviewCard] {
        cards.filter { $0.due <= now }.sorted { $0.due != $1.due ? $0.due < $1.due : $0.id < $1.id }
    }
}

// MARK: - Activity

struct LibraryActivity: Equatable {
    struct Day: Equatable, Identifiable { let day: Date; let count: Int; var id: Date { day } }
    var days: [Day] = []
    var total = 0
    var starred = 0
    /// Days in a row with at least one translation, up to today (or yesterday, when today is still empty).
    var streak = 0

    static func summarize<E: LibraryEntry>(_ entries: [E], now: Date, days span: Int = 14, calendar: Calendar = .current) -> LibraryActivity {
        var counts: [Date: Int] = [:]
        var out = LibraryActivity()
        for entry in entries {
            counts[calendar.startOfDay(for: entry.date), default: 0] += 1
            out.total += 1
            if entry.starred { out.starred += 1 }
        }
        let today = calendar.startOfDay(for: now)
        for back in stride(from: span - 1, through: 0, by: -1) {
            guard let day = calendar.date(byAdding: .day, value: -back, to: today) else { continue }
            out.days.append(Day(day: day, count: counts[day, default: 0]))
        }
        var cursor = counts[today] != nil ? today : calendar.date(byAdding: .day, value: -1, to: today) ?? today
        while counts[cursor] != nil {
            out.streak += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = previous
        }
        return out
    }
}

// MARK: - File store

/// Keeps one Codable value in a file. Encoding and writing happen on their own queue, the newest value wins, each write
/// is atomic, and the copy from the start of the app session stays beside it in case the file is ever unreadable.
final class JSONFileStore<Value: Codable>: @unchecked Sendable {
    let url: URL
    private let backup: URL
    private let queue = DispatchQueue(label: "screenlingo.filestore", qos: .utility)
    private let lock = NSLock()
    private var waiting: Value?
    private var backedUp = false
    private var failures = 0
    var writeFailures: Int { lock.lock(); defer { lock.unlock() }; return failures }

    init(url: URL) {
        self.url = url
        backup = url.appendingPathExtension("bak")
    }

    static func inApplicationSupport(_ name: String) -> JSONFileStore {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return JSONFileStore(url: folder.appendingPathComponent(name))
    }

    /// The stored value, or the backup when the file cannot be read.
    func load() -> Value? {
        for source in [url, backup] {
            if let data = try? Data(contentsOf: source), let value = try? JSONDecoder().decode(Value.self, from: data) { return value }
        }
        return nil
    }

    func save(_ value: Value) {
        lock.lock()
        let scheduled = waiting != nil
        waiting = value
        lock.unlock()
        if !scheduled { queue.async { self.writeWaiting() } }
    }

    /// Returns when everything saved so far is on disk (the app is about to be suspended).
    func flush() { queue.sync { writeWaiting() } }

    func erase() {
        lock.lock(); waiting = nil; lock.unlock()
        queue.sync {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: backup)
        }
    }

    private func writeWaiting() {
        lock.lock(); let value = waiting; waiting = nil; lock.unlock()
        guard let value else { return }
        do {
            let data = try JSONEncoder().encode(value)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !backedUp, FileManager.default.fileExists(atPath: url.path) {
                try? FileManager.default.removeItem(at: backup)
                try? FileManager.default.copyItem(at: url, to: backup)
            }
            backedUp = true
            try data.write(to: url, options: .atomic)
        } catch {
            lock.lock(); failures += 1; lock.unlock()
        }
    }
}
