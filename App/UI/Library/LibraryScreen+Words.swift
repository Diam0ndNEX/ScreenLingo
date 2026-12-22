// ScreenLingo – App – Library: words from what you watched, and reviewing them (3.0.0)
// The list is found in the saved lines (LibraryWords), meanings come from Apple's on-device translation of the single
// word, and only while its language pack is installed and capture is not running, so it never competes with captions.
import SwiftUI
import Translation
import AVFoundation

/// Speaks a word in its own language (the engine's voice speaks the target language).
@MainActor
final class WordVoice {
    static let shared = WordVoice()
    private let speech = AVSpeechSynthesizer()
    func say(_ text: String, language: String) {
        speech.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: text)
        let voices = AVSpeechSynthesisVoice.speechVoices()
        utterance.voice = AVSpeechSynthesisVoice(language: language) ?? voices.first { LibraryWords.base($0.language) == language }
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.9
        speech.speak(utterance)
    }
}

struct WordFacts: Equatable {
    var target: String
    var capturing: Bool
    @MainActor static func read(_ e: TranslatorEngine) -> WordFacts { WordFacts(target: e.targetCode, capturing: e.captureAlive) }
}

/// Review button, the person's cards, then suggestions. `header` is the Library's segment switch.
struct WordsPage<Header: View>: View {
    @ObservedObject var index: LibraryIndex
    @ObservedObject var deck: WordDeck
    @ViewBuilder var header: Header
    @EngineFacts(WordFacts.read) private var facts
    @EnvironmentObject private var feedback: FeedbackCenter
    @AppStorage("wordsLanguage") private var chosen = ""
    @State private var meanings: [String: String] = [:]
    @State private var request: TranslationSession.Configuration?
    @State private var packMissing = false
    @State private var reviewing = false
    @State private var confirmErase = false

    private var language: String { index.languages.contains(chosen) ? chosen : (index.languages.first ?? "") }
    private var suggestions: [LibraryWord] {
        (index.words[language] ?? []).filter { deck.card($0.id) == nil && !deck.isHidden($0.id) }
    }
    private var cards: [ReviewCard] {
        deck.contents.cards.sorted { $0.due != $1.due ? $0.due < $1.due : $0.id < $1.id }
    }
    private func name(_ code: String) -> String { Locale.current.localizedString(forLanguageCode: code) ?? code.uppercased() }
    /// Changes when other words need a meaning, or when a meaning may now be fetched.
    private var lookupKey: String { "\(language)>\(facts.target)|\(facts.capturing)|\(suggestions.prefix(60).map(\.key).joined(separator: ","))" }

    var body: some View {
        List {
            header
            reviewSection
            if !cards.isEmpty { cardSection }
            suggestionSection
        }
        .kitPage()
        .listStyle(.insetGrouped)
        .navigationTitle("Library")
        .navigationBarTitleDisplayMode(.large)
        // On the page, not on a section: a section hands its modifiers to every row.
        .translationTask(request) { session in await lookUp(session) }
        .task(id: lookupKey) { await prepareLookup() }
        .fullScreenCover(isPresented: $reviewing) { ReviewView(deck: deck) }
    }

    private var reviewSection: some View {
        let due = deck.due.count
        return Section {
            Button { Feedback.tap(); reviewing = true } label: {
                HStack(spacing: KitSpace.row) {
                    IconTile(symbol: "rectangle.on.rectangle.angled", tint: .accentColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(due == 0 ? "Nothing to review" : "Review \(due) word\(due == 1 ? "" : "s")").font(.body.weight(.semibold))
                        Text(cards.isEmpty ? "Add words below, then review them here." : "\(cards.count) in your list · \(cards.filter(\.isKnown).count) known well")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .disabled(due == 0)
        }
    }

    private var cardSection: some View {
        Section {
            ForEach(cards) { card in cardRow(card) }
            Button("Remove all words", role: .destructive) { confirmErase = true }
                .confirmDestructive("Remove all your words?", message: "The Library itself stays.", isPresented: $confirmErase, button: "Remove") {
                    deck.eraseAll()
                }
        } header: { Text("Your words") }
    }

    private var suggestionSection: some View {
        Section {
            if index.languages.count > 1 {
                Picker("Language", selection: Binding(get: { language }, set: { chosen = $0 })) {
                    ForEach(index.languages.prefix(4), id: \.self) { Text(name($0)).tag($0) }
                }
            }
            if suggestions.isEmpty {
                Text(index.ready ? "Words that come back in several lines appear here after you have watched something." : "Looking through your Library…")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(suggestions.prefix(60)) { word in suggestionRow(word) }
        } header: { Text("From what you watched") } footer: {
            if packMissing {
                Text("Meanings need the \(name(language)) language pack. Download it under Languages.")
            } else if facts.capturing {
                Text("New meanings are looked up when capture is off, so captions keep priority.")
            } else if !suggestions.isEmpty {
                Text("Very common words and names are left out. Swipe left on a word you already know.")
            }
        }
    }

    private func suggestionRow(_ word: LibraryWord) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: KitSpace.row) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: KitSpace.tight) {
                    Text(word.word).font(.body.weight(.semibold))
                    if let meaning = meanings[word.id] { Text(meaning).foregroundStyle(.secondary) }
                }
                Text(word.example).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                Text("\(word.count) lines").font(.caption).foregroundStyle(.tertiary)
            }
            Spacer(minLength: KitSpace.tight)
            Button { add(word) } label: {
                Image(systemName: "plus.circle.fill").font(.title2).frame(width: 44, height: 44)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Learn \(word.word)")
        }
        .swipeActions {
            Button { deck.hide(word.id) } label: { Label("I know this", systemImage: "checkmark") }.tint(.green)
        }
        .contextMenu {
            Button { WordVoice.shared.say(word.word, language: word.language) } label: { Label("Listen", systemImage: "speaker.wave.2") }
            Button { UIPasteboard.general.string = word.word } label: { Label("Copy", systemImage: "doc.on.doc") }
            Button { deck.hide(word.id) } label: { Label("I know this", systemImage: "checkmark") }
        }
    }

    private func cardRow(_ card: ReviewCard) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(card.word).font(.body.weight(.semibold))
                Text(card.meaning.isEmpty ? card.exampleTranslation : card.meaning).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: KitSpace.tight)
            Text(card.due <= Date() ? "Due" : card.due.formatted(.relative(presentation: .named)))
                .font(.footnote).foregroundStyle(card.due <= Date() ? Color.accentColor : Color.secondary)
        }
        .accessibilityElement(children: .combine)
        .swipeActions {
            Button(role: .destructive) { deck.remove(card.id) } label: { Label("Remove", systemImage: "trash") }
        }
        .contextMenu {
            Button { WordVoice.shared.say(card.word, language: card.language) } label: { Label("Listen", systemImage: "speaker.wave.2") }
            Button(role: .destructive) { deck.remove(card.id) } label: { Label("Remove", systemImage: "trash") }
        }
    }

    private func add(_ word: LibraryWord) {
        deck.add(word, meaning: meanings[word.id] ?? "")
        feedback.show("\(word.word) added", severity: .success, actionTitle: "Undo") { [deck] in deck.remove(word.id) }
    }

    /// Asks for meanings only when the pack is installed, so no system download sheet appears by itself.
    private func prepareLookup() async {
        guard !language.isEmpty, !facts.capturing, language != LibraryWords.base(facts.target),
              suggestions.prefix(60).contains(where: { meanings[$0.id] == nil }) else { return }
        let source = Locale.Language(identifier: language), target = Locale.Language(identifier: facts.target)
        let status = await LanguageAvailability().status(from: source, to: target)
        guard !Task.isCancelled else { return }
        packMissing = status == .supported
        guard status == .installed else { return }
        if request?.source == source, request?.target == target { request?.invalidate() }
        else { request = TranslationSession.Configuration(source: source, target: target) }
    }

    private func lookUp(_ session: TranslationSession) async {
        let wanted = suggestions.prefix(60).filter { meanings[$0.id] == nil }
        guard !wanted.isEmpty else { return }
        let requests = wanted.map { TranslationSession.Request(sourceText: $0.word, clientIdentifier: $0.id) }
        guard let answers = try? await session.translations(from: requests) else { return }
        for answer in answers {
            if let id = answer.clientIdentifier { meanings[id] = answer.targetText.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
    }
}

/// One card at a time: the word and the line it came from, then the meaning, then how well it went.
struct ReviewView: View {
    @ObservedObject var deck: WordDeck
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var queue: [String] = []
    @State private var total = 0
    @State private var revealed = false

    private var card: ReviewCard? { queue.first.flatMap { deck.card($0) } }

    var body: some View {
        NavigationStack {
            Group {
                if let card { page(card) } else {
                    ContentUnavailableView {
                        Label("Done for now", systemImage: "checkmark.seal.fill")
                    } description: {
                        Text(total == 0 ? "No words are due." : "\(total) reviewed. The next ones come back when it is time.")
                    } actions: {
                        Button("Close") { dismiss() }.buttonStyle(.borderedProminent)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ambientGlow()
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Review")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
        .onAppear { if queue.isEmpty { queue = deck.due.map(\.id) } }
    }

    private func page(_ card: ReviewCard) -> some View {
        VStack(spacing: KitSpace.group) {
            Text("\(queue.count) left").font(.footnote).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: KitSpace.gap) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(card.word).font(.largeTitle.bold()).minimumScaleFactor(0.6)
                        Spacer(minLength: KitSpace.tight)
                        Button { WordVoice.shared.say(card.word, language: card.language) } label: {
                            Image(systemName: "speaker.wave.2.fill").font(.title3).frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("Listen")
                    }
                    Text(card.example).font(.title3).foregroundStyle(.secondary)
                    if revealed {
                        Divider()
                        if !card.meaning.isEmpty { Text(card.meaning).font(.title.weight(.semibold)).foregroundStyle(Color.accentColor) }
                        Text(card.exampleTranslation).font(.title3)
                    }
                }
                .kitSurface(padding: KitSpace.margin)
            }
            if revealed {
                HStack(spacing: KitSpace.tight) {
                    answer("Again", .again, .red)
                    answer("Hard", .hard, .orange)
                    answer("Good", .good, .accentColor)
                    answer("Easy", .easy, .green)
                }
            } else {
                PrimaryButton(title: "Show meaning") { withAnimation(KitMotion.state(reduceMotion)) { revealed = true } }
                    .keyboardShortcut(.space, modifiers: [])
            }
        }
        .padding(KitSpace.margin)
        .frame(maxWidth: 640)
    }

    private func answer(_ title: String, _ value: ReviewCard.Answer, _ tint: Color) -> some View {
        Button {
            Feedback.tap()
            guard let id = queue.first else { return }
            deck.answer(id, value)
            total += 1
            withAnimation(KitMotion.state(reduceMotion)) {
                queue.removeFirst()
                // A forgotten word comes back once more in this round.
                if value == .again { queue.append(id) }
                revealed = false
            }
        } label: {
            Text(title).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
        .tint(tint)
    }
}
