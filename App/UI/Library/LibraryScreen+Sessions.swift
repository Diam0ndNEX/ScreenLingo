// ScreenLingo – App – Library: sessions, activity and transcripts (3.0.0)
import SwiftUI
import Charts

/// Where a session row leads (a type of its own, so it never mixes with the item ids on the same path).
struct SessionLink: Hashable { let id: UUID }

/// Fourteen days at a glance, then three plain numbers.
struct ActivityCard: View {
    let activity: LibraryActivity

    var body: some View {
        VStack(alignment: .leading, spacing: KitSpace.row) {
            HStack(alignment: .firstTextBaseline) {
                Text("Last 14 days").font(.headline)
                Spacer()
                if activity.streak > 1 {
                    Label("\(activity.streak) days in a row", systemImage: "flame.fill")
                        .font(.footnote.weight(.semibold)).foregroundStyle(KitColor.warning)
                }
            }
            Chart(activity.days) { day in
                BarMark(x: .value("Day", day.day, unit: .day), y: .value("Translations", day.count))
                    .foregroundStyle(Color.accentColor.gradient)
                    .cornerRadius(4)
            }
            .chartXAxis { AxisMarks(values: .stride(by: .day, count: 3)) { _ in AxisValueLabel(format: .dateTime.day().month(.abbreviated)) } }
            .chartYAxis { AxisMarks(values: .automatic(desiredCount: 3)) }
            .frame(height: 110)
            .accessibilityLabel("Translations per day, last 14 days")
            Text("\(activity.total.formatted()) translations in the Library · \(activity.starred.formatted()) saved")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .padding(.vertical, KitSpace.unit)
    }
}

struct SessionRow: View {
    let session: SessionSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(session.title).font(.body.weight(.semibold)).lineLimit(1)
                Spacer(minLength: KitSpace.tight)
                Text(session.start.formatted(date: .omitted, time: .shortened)).font(.footnote).foregroundStyle(.secondary)
            }
            Text(session.preview).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            Text(facts).font(.caption).foregroundStyle(.tertiary)
        }
        .accessibilityElement(children: .combine)
    }

    private var facts: String {
        var parts = ["\(session.count) lines", "\(session.minutes) min"]
        if let s = session.source, let t = session.target { parts.append("\(s.uppercased()) → \(t.uppercased())") }
        return parts.joined(separator: " · ")
    }
}

/// The transcript of one session: read, search, listen, copy, export as subtitles or text.
struct SessionDetail: View {
    let engine: TranslatorEngine
    let summary: SessionSummary
    let items: [HistoryItem]
    @EnvironmentObject private var feedback: FeedbackCenter
    @AppStorage("transcriptOriginal") private var showOriginal = true
    @State private var query = ""
    @State private var lines: [HistoryItem] = []

    private var shown: [HistoryItem] {
        query.isEmpty ? lines : lines.filter {
            $0.translated.localizedCaseInsensitiveContains(query) || $0.original.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(summary.start.formatted(date: .complete, time: .shortened)).font(.subheadline)
                    Text("\(lines.count) lines · \(summary.minutes) min" + pair).font(.footnote).foregroundStyle(.secondary)
                }
                Toggle("Show original text", isOn: $showOriginal)
            } footer: {
                if lines.count < items.count {
                    Text("\(items.count - lines.count) repeated or growing lines are shown once.")
                }
            }
            Section("Transcript") {
                ForEach(shown) { item in row(item) }
                if shown.isEmpty, !query.isEmpty { ContentUnavailableView.search(text: query) }
            }
        }
        .kitPage()
        .listStyle(.insetGrouped)
        .searchable(text: $query, prompt: "Search this session")
        .navigationTitle(summary.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        UIPasteboard.general.string = Transcript.render(lines, as: .text)
                        feedback.show("Transcript copied", severity: .success)
                    } label: { Label("Copy translation", systemImage: "doc.on.doc") }
                    Section("Export") {
                        ForEach(TranscriptFormat.allCases) { format in
                            Button(format.title) { export(format) }
                        }
                    }
                } label: { Label("Export", systemImage: "square.and.arrow.up") }
                .disabled(lines.isEmpty)
            }
        }
        .task(id: LibraryIndex.Revision(items)) { lines = Transcript.cleaned(items) }
    }

    private var pair: String {
        guard let s = summary.source, let t = summary.target else { return "" }
        return " · \(s.uppercased()) → \(t.uppercased())"
    }

    private func row(_ item: HistoryItem) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: KitSpace.row) {
            Text(PhaseHeader.clock(item.date.timeIntervalSince(summary.start)))
                .font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.translated).font(.body)
                if showOriginal { Text(item.original).font(.footnote).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
            if item.starred { Image(systemName: "star.fill").font(.footnote).foregroundStyle(.yellow).accessibilityLabel("Saved") }
        }
        .accessibilityElement(children: .combine)
        .swipeActions(edge: .leading) {
            Button { engine.toggleStar(item.id) } label: { Label(item.starred ? "Unsave" : "Save", systemImage: item.starred ? "star.slash" : "star") }
                .tint(.yellow)
        }
        .contextMenu {
            Button { engine.toggleStar(item.id) } label: { Label(item.starred ? "Unsave" : "Save", systemImage: item.starred ? "star.slash" : "star") }
            Button { UIPasteboard.general.string = item.translated } label: { Label("Copy translation", systemImage: "doc.on.doc") }
            Button { UIPasteboard.general.string = item.original } label: { Label("Copy original", systemImage: "doc.on.doc") }
            Button { engine.speak(item.translated) } label: { Label("Listen", systemImage: "speaker.wave.2") }
        }
    }

    private func export(_ format: TranscriptFormat) {
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd HH-mm"
        Sharer.shareFile(text: Transcript.render(lines, as: format, title: summary.title),
                         name: "ScreenLingo \(stamp.string(from: summary.start)).\(format.fileExtension)")
    }
}
