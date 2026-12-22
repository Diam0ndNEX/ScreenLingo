// ScreenLingo – App – Translate: the stage (3.0.0)
// One tinted card holds the most important thing of the moment: the pair and Start while idle, the live caption and
// its actions during a session. Everything else on the screen is quieter than this card.
import SwiftUI

/// The tinted surface of the stage. No border and no shadow (R3); depth comes from the accent colour.
struct StageSurface: ViewModifier {
    var active = false
    @Environment(\.accessibilityReduceTransparency) private var plain
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: KitRadius.large, style: .continuous) }

    func body(content: Content) -> some View {
        content
            .padding(KitSpace.margin)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                ZStack {
                    Color(.secondarySystemGroupedBackground)
                    if !plain {
                        LinearGradient(colors: [Color.accentColor.opacity(active ? 0.30 : 0.22), Color.accentColor.opacity(0.04)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                    }
                }
                .clipShape(shape)
            }
    }
}

/// One action under the live caption: a round symbol with its word below. Equal widths, 44 pt or more to tap.
struct StageAction: View {
    let title: String
    let symbol: String
    var on = false
    var enabled = true
    let run: () -> Void

    var body: some View {
        Button { Feedback.tap(); run() } label: {
            VStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.body.weight(.semibold))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 48, height: 48)
                    .foregroundStyle(on ? Color.white : Color.accentColor)
                    .background(on ? Color.accentColor : Color.accentColor.opacity(0.14), in: Circle())
                Text(title).font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
        .accessibilityLabel(title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The label of one setup menu: what it is, and what it is set to.
struct SetupTile: View {
    let title: String
    let value: String
    let symbol: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: KitSpace.unit) {
                Image(systemName: symbol).foregroundStyle(Color.accentColor).accessibilityHidden(true)
                Text(title).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .font(.caption)
            .lineLimit(1)
            Text(value).font(.subheadline.weight(.semibold)).foregroundStyle(Color.primary).lineLimit(1).minimumScaleFactor(0.75)
        }
        .padding(KitSpace.row)
        .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: KitRadius.small + 4, style: .continuous))
        .contentShape(Rectangle())
    }
}

/// Preparation in one line. The full card opens by itself when something needs attention, and on tap.
struct PrepLine: View {
    let prep: PrepFacts
    let phase: SessionPhase
    @State private var open = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var symbol: String {
        switch prep.phase {
        case .ready: return "checkmark.circle.fill"
        case .attention: return "exclamationmark.triangle.fill"
        case .working: return "circle.dotted"
        case .waiting: return "moon.zzz.fill"
        }
    }
    private var tone: Color {
        switch prep.phase {
        case .ready: return KitColor.success
        case .attention: return KitColor.warning
        case .working: return .accentColor
        case .waiting: return .secondary
        }
    }

    var body: some View {
        if prep.phase == .attention {
            ReadinessCard(prep: prep, phase: phase)
        } else {
            VStack(alignment: .leading, spacing: KitSpace.tight) {
                Button { withAnimation(KitMotion.state(reduceMotion)) { open.toggle() } } label: {
                    HStack(spacing: KitSpace.tight) {
                        Image(systemName: symbol).foregroundStyle(tone)
                            .symbolEffect(.pulse, options: .repeating, isActive: prep.phase == .working && !reduceMotion)
                            .accessibilityHidden(true)
                        Text(prep.title).font(.footnote).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.down").font(.caption).foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(open ? 180 : 0)).accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(open ? "Hides the preparation details" : "Shows the preparation details")
                if open { ReadinessCard(prep: prep, phase: phase) }
            }
        }
    }
}
