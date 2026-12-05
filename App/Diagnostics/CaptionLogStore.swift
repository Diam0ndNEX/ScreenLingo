import Foundation

/// 2.8.2: every caption decision with its text (CaptionLogEntry), kept on this device for the report's caption log.
/// One JSON line per entry, appended on a background queue so the capture path never waits for the disk. Bounded:
/// entries older than 14 days and anything beyond the newest 10 000 are dropped when the app starts and when a report
/// reads the file. Never written in a private session or while "Include caption text in reports" is off.
@MainActor
final class CaptionLogStore {
    static let shared = CaptionLogStore()
    static let keepDays = 14.0
    static let maximumEntries = 10_000
    static let maximumCharacters = 600

    private let queue = DispatchQueue(label: "screenlingo.captionlog", qos: .utility)
    private var pruned = false

    nonisolated static var url: URL? {
        guard let base = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                      appropriateFor: nil, create: true) else { return nil }
        return base.appendingPathComponent("CaptionLog.jsonl")
    }

    static var enabled: Bool { FlaggedCaptionStore.includeInReports }

    func add(_ entry: CaptionLogEntry) {
        var entry = entry
        func cut(_ s: String) -> String { String(s.prefix(Self.maximumCharacters)) }
        entry.source = cut(entry.source)
        entry.translation = cut(entry.translation)
        entry.onScreen = entry.onScreen.map(cut)
        let first = !pruned
        pruned = true
        queue.async {
            if first { Self.prune() }
            guard let url = Self.url, var line = try? Self.encoder.encode(entry) else { return }
            line.append(0x0A)
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: line)
            } else {
                try? line.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
            }
        }
    }

    /// Entries between two dates (with 5 s on each side), read on the background queue.
    func entries(from start: Date, to end: Date) async -> [CaptionLogEntry] {
        await withCheckedContinuation { continuation in
            queue.async {
                Self.prune()
                let all = Self.readAll()
                continuation.resume(returning: all.filter { $0.date >= start.addingTimeInterval(-5) && $0.date <= end.addingTimeInterval(5) })
            }
        }
    }

    func deleteAll() {
        queue.async { if let url = Self.url { try? FileManager.default.removeItem(at: url) } }
    }

    // MARK: background queue only

    nonisolated private static var encoder: JSONEncoder {
        let e = JSONEncoder(); e.dateEncodingStrategy = .millisecondsSince1970; return e
    }
    nonisolated private static var decoder: JSONDecoder {
        let d = JSONDecoder(); d.dateDecodingStrategy = .millisecondsSince1970; return d
    }

    nonisolated private static func readAll() -> [CaptionLogEntry] {
        guard let url, let data = try? Data(contentsOf: url) else { return [] }
        let decoder = Self.decoder
        return data.split(separator: 0x0A).compactMap { try? decoder.decode(CaptionLogEntry.self, from: Data($0)) }
    }

    /// Drops old entries and keeps the newest `maximumEntries`; rewrites the file only when something was dropped.
    nonisolated private static func prune(now: Date = Date()) {
        guard let url else { return }
        let all = readAll()
        var kept = all.filter { now.timeIntervalSince($0.date) <= keepDays * 86_400 }
        if kept.count > maximumEntries { kept.removeFirst(kept.count - maximumEntries) }
        guard kept.count != all.count else { return }
        var data = Data()
        let encoder = Self.encoder
        for entry in kept { if let line = try? encoder.encode(entry) { data.append(line); data.append(0x0A) } }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
    }
}
