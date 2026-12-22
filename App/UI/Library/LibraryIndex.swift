// ScreenLingo – App – Library: sessions, activity and words, worked out away from the main thread (3.0.0)
import SwiftUI
import NaturalLanguage

/// One session in the list. The lines themselves are looked up in the history when the session is opened.
struct SessionSummary: Identifiable, Equatable {
    let id: UUID
    let start: Date
    let end: Date
    let count: Int
    let source: String?
    let target: String?
    let names: [String]
    let preview: String

    var minutes: Int { max(1, Int((end.timeIntervalSince(start) / 60).rounded())) }
    /// Recurring names say what was watched; without them, the time of day.
    var title: String {
        if !names.isEmpty { return names.formatted(.list(type: .and, width: .narrow)) }
        switch Calendar.current.component(.hour, from: start) {
        case 5..<12: return "Morning session"
        case 12..<17: return "Afternoon session"
        case 17..<22: return "Evening session"
        default: return "Night session"
        }
    }
}

/// Recomputes only while a page that shows it is open, and only when the history changed.
@MainActor
final class LibraryIndex: ObservableObject {
    @Published private(set) var sessions: [SessionSummary] = []
    @Published private(set) var activity = LibraryActivity()
    @Published private(set) var words: [String: [LibraryWord]] = [:]
    @Published private(set) var languages: [String] = []
    @Published private(set) var ready = false
    private var done: Revision?

    struct Revision: Equatable {
        var count: Int
        var newest: UUID?
        var starred: Int
        init(_ items: [HistoryItem]) {
            count = items.count
            newest = items.first?.id
            starred = items.reduce(0) { $0 + ($1.starred ? 1 : 0) }
        }
    }

    func refresh(_ items: [HistoryItem]) async {
        let revision = Revision(items)
        guard revision != done else { return }
        // While capture runs a new line arrives every second or two: wait for a short pause first.
        if ready { try? await Task.sleep(for: .milliseconds(700)) }
        guard !Task.isCancelled else { return }
        let result = await Task.detached(priority: .userInitiated) { LibraryIndex.compute(items) }.value
        guard !Task.isCancelled else { return }
        sessions = result.sessions
        activity = result.activity
        words = result.words
        languages = result.languages
        ready = true
        done = revision
    }

    private struct Result: @unchecked Sendable {
        var sessions: [SessionSummary]
        var activity: LibraryActivity
        var words: [String: [LibraryWord]]
        var languages: [String]
    }

    nonisolated private static func compute(_ items: [HistoryItem]) -> Result {
        let sessions = LibrarySessions.group(items).map { session -> SessionSummary in
            let pair = session.pair
            return SessionSummary(id: session.id, start: session.start, end: session.end, count: session.entries.count,
                                  source: pair?.source, target: pair?.target, names: LibrarySessions.names(in: session),
                                  preview: session.entries.last?.translated ?? "")
        }
        var perLanguage: [String: Int] = [:]
        for item in items { if let code = item.sourceLanguage, code != "–" { perLanguage[LibraryWords.base(code), default: 0] += 1 } }
        let languages = perLanguage.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
        var words: [String: [LibraryWord]] = [:]
        for language in languages.prefix(4) {
            words[language] = LibraryWords.rank(items, language: language) { tokens($0, language: language) }
        }
        return Result(sessions: sessions, activity: LibraryActivity.summarize(items, now: Date()), words: words, languages: languages)
    }

    /// Words as the system sees them, so languages without spaces work too.
    nonisolated private static func tokens(_ text: String, language: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        tokenizer.setLanguage(NLLanguage(rawValue: language))
        var out: [String] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            out.append(String(text[range]))
            return true
        }
        return out
    }
}

/// The words the person keeps, in their own file. Nothing is added without a tap.
@MainActor
final class WordDeck: ObservableObject {
    static let shared = WordDeck()
    struct Contents: Codable, Equatable {
        var cards: [ReviewCard] = []
        /// Words marked "I know this", so the list does not offer them again.
        var hidden: Set<String> = []
    }
    @Published private(set) var contents: Contents
    private let file: JSONFileStore<Contents>

    private init() {
        let store = JSONFileStore<Contents>.inApplicationSupport("words.json")
        file = store
        contents = store.load() ?? Contents()
    }

    func card(_ id: String) -> ReviewCard? { contents.cards.first { $0.id == id } }
    func isHidden(_ id: String) -> Bool { contents.hidden.contains(id) }
    var due: [ReviewCard] { ReviewDeck.due(contents.cards, now: Date()) }

    func add(_ word: LibraryWord, meaning: String) {
        guard card(word.id) == nil else { return }
        contents.cards.append(ReviewCard(word: word, meaning: meaning, now: Date()))
        contents.hidden.remove(word.id)
        save()
    }
    func remove(_ id: String) { contents.cards.removeAll { $0.id == id }; save() }
    func hide(_ id: String) { contents.cards.removeAll { $0.id == id }; contents.hidden.insert(id); save() }
    func unhide(_ id: String) { contents.hidden.remove(id); save() }
    func answer(_ id: String, _ answer: ReviewCard.Answer) {
        guard let index = contents.cards.firstIndex(where: { $0.id == id }) else { return }
        contents.cards[index].answer(answer, now: Date())
        save()
    }
    func eraseAll() { contents = Contents(); file.erase() }
    func flush() { file.flush() }
    private func save() { file.save(contents) }
}
