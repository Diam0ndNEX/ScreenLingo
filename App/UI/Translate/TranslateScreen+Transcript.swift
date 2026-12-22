// ScreenLingo – App – Translate: live transcript, last session and recent lines (3.0.0)
import SwiftUI

/// What the "Last session" card shows. Read from the history without copying it.
struct LastSessionFacts: Equatable {
    var id: UUID
    var count: Int
    var start: Date
    var end: Date

    /// The newest sitting: lines with no pause longer than `LibrarySessions.gap` between them. `items` is newest first.
    static func read(_ items: [HistoryItem], limit: Int = 2000) -> LastSessionFacts? {
        guard let newest = items.first else { return nil }
        var oldest = newest, count = 0
        for item in items.prefix(limit) {
            if oldest.date.timeIntervalSince(item.date) > LibrarySessions.gap { break }
            oldest = item
            count += 1
        }
        return LastSessionFacts(id: oldest.id, count: count, start: oldest.date, end: newest.date)
    }

    var minutes: Int { max(1, Int((end.timeIntervalSince(start) / 60).rounded())) }
}

struct LastSessionCard: View {
    let facts: LastSessionFacts
    var open: () -> Void

    var body: some View {
        Button { Feedback.tap(); open() } label: {
            HStack(spacing: KitSpace.row) {
                IconTile(symbol: "text.line.first.and.arrowtriangle.forward", tint: .accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Last session").font(.subheadline.weight(.semibold))
                    Text("\(facts.end.formatted(.relative(presentation: .named))) · \(facts.count) lines · \(facts.minutes) min")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: KitSpace.tight)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .kitSurface()
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the transcript")
    }
}

/// Lines under each other: this session's lines while capture runs, otherwise the newest ones.
struct LineList: View {
    let title: String
    let lines: [RecentLine]
    var actionTitle: String
    var action: () -> Void
    var open: (UUID) -> Void

    var body: some View {
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(title).font(.headline)
                    Spacer()
                    Button(actionTitle, action: action).font(.subheadline).frame(minHeight: 44)
                }
                ForEach(lines) { line in
                    Divider()
                    row(line)
                }
            }
            .kitSurface()
        }
    }

    private func row(_ line: RecentLine) -> some View {
        Button { open(line.id) } label: {
            HStack(alignment: .firstTextBaseline, spacing: KitSpace.row) {
                Text(line.date.formatted(date: .omitted, time: .shortened))
                    .font(.caption).foregroundStyle(.tertiary).monospacedDigit()
                VStack(alignment: .leading, spacing: 2) {
                    Text(line.translated).font(.body).foregroundStyle(.primary).lineLimit(3)
                    Text(line.original).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, KitSpace.tight)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .contextMenu {
            Button { UIPasteboard.general.string = line.translated } label: { Label("Copy translation", systemImage: "doc.on.doc") }
            Button { UIPasteboard.general.string = line.original } label: { Label("Copy original", systemImage: "doc.on.doc") }
            Button { open(line.id) } label: { Label("Open in Library", systemImage: "books.vertical") }
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens it in the Library")
    }
}
