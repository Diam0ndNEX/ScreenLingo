// ScreenLingo – App – Translate tab (3.0.0: stage card, setup tiles, live transcript; parts in TranslateScreen+*.swift)
// Idle, starting, live, paused and attention are states of this one screen. It observes one snapshot,
// so it redraws only when what it shows changes.
import SwiftUI

struct TranslateScreen: View {
    let engine: TranslatorEngine
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var feedback: FeedbackCenter
    @StateObject private var slice: EngineSlice<TranslateSnapshot>
    @StateObject private var test: ObjectSlice<Diagnostics, TestSnapshot>
    @AppStorage("mode") private var mode = TranslateMode.movie.rawValue
    @AppStorage("speed") private var speed = SpeedPreset.balanced.rawValue
    @AppStorage("translationSystem") private var translationSystem = TranslationSystem.legacy.rawValue
    @AppStorage("area") private var area = OCRArea.smart.rawValue
    @AppStorage("setupState") private var setupState = ""
    @AppStorage("onboarded") private var onboarded = true
    @AppStorage("showOriginal") private var showOriginal = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var focus = false
    @State private var width: CGFloat = 0
    /// 2.7.1: two-column state, changed only by `measured(_:)` (with a 60 pt gap between switching on and off).
    @State private var wide = false
    @State private var composing = false
    // 2.5.0: the question before Start when Low Latency has no language pack, and the one-time notice for people
    // whose saved mode was Hybrid Recovery.
    @State private var askingForPack = false
    @AppStorage(TranslationSystem.hybridNoticePendingKey) private var hybridNoticePending = false
    @Namespace private var morph

    init(engine: TranslatorEngine) {
        self.engine = engine
        _slice = StateObject(wrappedValue: EngineSlice(engine) { TranslateSnapshot.read($0) })
        _test = StateObject(wrappedValue: ObjectSlice(engine.diag) { TestSnapshot.read($0) })
    }

    private var snap: TranslateSnapshot {
        #if SCREENLINGO_FIXTURES
        if let fixture = UIFixture.translateFixture { return fixture }
        #endif
        return slice.value
    }

    /// 2.7.0: two columns when the screen is wide enough (iPad, large iPhones in landscape): the language pair, the
    /// live caption and its controls on the left, preparation, mode, scenes and recent lines on the right.
    /// 2.7.1: the width is measured on the NavigationStack, whose size comes from the tab container and never from
    /// this page's content. In 2.7.0 it was measured on the ScrollView, whose size inside the compose-bar inset depends
    /// on the content; the two layouts then flipped each other every pass and froze the app (watchdog 0x8BADF00D, iPad).
    private func measured(_ value: CGFloat) {
        let next = value.rounded()
        if next != width { width = next }
        let enter: CGFloat = typeSize.isAccessibilitySize ? 1000 : 760
        let goWide = wide ? next >= enter - 60 : next >= enter
        if goWide != wide { wide = goWide }
    }
    private var sideWidth: CGFloat { min(440, max(340, width * 0.36)) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: KitSpace.group) {
                    header
                    if setupState == "skipped" { finishSetupRow }
                    if wide {
                        HStack(alignment: .top, spacing: KitSpace.group + KitSpace.tight) {
                            VStack(alignment: .leading, spacing: KitSpace.group) {
                                stage
                                if snap.phase.isSession { controlTiles; lines }
                            }
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                            VStack(alignment: .leading, spacing: KitSpace.group) {
                                readinessBlock
                                controls
                                ScenesStrip(store: engine.presets)
                                if !snap.phase.isSession { lastSession; lines }
                            }
                            .frame(width: sideWidth, alignment: .topLeading)
                        }
                    } else {
                        stage
                        if snap.phase.isSession { controlTiles; lines }
                        readinessBlock
                        controls
                        ScenesStrip(store: engine.presets)
                        if !snap.phase.isSession { lastSession; lines }
                    }
                }
                .padding(.horizontal, KitSpace.margin)
                .padding(.top, KitSpace.tight)
                .padding(.bottom, KitSpace.group)
                .modifier(ReadableColumn(maxWidth: wide ? 1240 : 640))
                .animation(KitMotion.state(reduceMotion), value: snap.phase)
            }
            .scrollBounceBehavior(.basedOnSize)
            .ambientGlow()
            .background(Color(.systemGroupedBackground))
            .safeAreaInset(edge: .bottom) {
                if !typeSize.isAccessibilitySize {
                    ComposeBar(engine: engine, composing: $composing).frame(maxWidth: wide ? 760 : .infinity)
                }
            }
            .navigationTitle("Translate")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
            .modifier(AllowsLandscape())
            .fullScreenCover(isPresented: $focus) { FocusMode(engine: engine) }
            .alert(LowLatencyPackGate.title, isPresented: $askingForPack) {
                if snap.packGate == .askForPack(canDownload: true) {
                    Button("Download") { engine.download(snap.gateSource) }
                }
                Button("Use Legacy") {
                    translationSystem = TranslationSystem.legacy.rawValue
                    feedback.show("Legacy is selected. Tap Start capture again.", severity: .success)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(LowLatencyPackGate.message(source: snap.gateSourceName, target: snap.targetName,
                                                canDownload: snap.packGate == .askForPack(canDownload: true)))
            }
            .onChange(of: area) { _, _ in engine.syncConfig() }
            // 2.2.1 (E5): Speed and Content reach the extension now, not on the next ping, and stale work is dropped.
            .onChange(of: speed) { _, _ in engine.syncConfig() }
            .onChange(of: mode) { _, _ in engine.pipelineSettingsChanged() }
            // The engine ends typing mode when the app goes to the background (U2); leave the compose view with it.
            .onChange(of: snap.manual) { _, manual in if !manual && composing { composing = false } }
            .onChange(of: snap.phase) { old, new in
                if case .attention = new, old != new { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
                if new == .live, old == .starting { UINotificationFeedbackGenerator().notificationOccurred(.success) }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { measured($0) }
    }

    /// 3.0.0: the one big object of the screen. Idle: the language pair and Start. During a session: the caption and
    /// its actions, with the pair above it. While typing: the typed result.
    @ViewBuilder private var stage: some View {
        if composing {
            // 2.2.1 (U2): capture is paused while typing; say so instead of showing nothing about the session.
            pairTitle
            if snap.phase == .typing { PhaseHeader(phase: snap.phase, mode: snap.modeName) }
            ComposeResult(engine: engine, translated: snap.translated, original: snap.original) { endCompose() }
        } else if snap.phase.isSession {
            VStack(alignment: .leading, spacing: KitSpace.gap) { sessionHero }
                .modifier(StageSurface(active: snap.phase == .live))
        } else {
            VStack(alignment: .leading, spacing: KitSpace.tight) {
                pairTitle
                idleHero
            }
            .modifier(StageSurface())
        }
    }

    /// This session's lines while capture runs, otherwise the newest ones.
    private var lines: some View {
        let live = snap.phase.isSession
        return LineList(title: live ? "This session" : "Recent", lines: Array(snap.recent.prefix(live ? (wide ? 30 : 12) : 5)),
                        actionTitle: live ? "Transcript" : "See all",
                        action: { if live, let session = snap.lastSession { router.openSession(session.id) } else { router.go(.library) } },
                        open: { router.openLibraryItem($0) })
    }

    @ViewBuilder private var lastSession: some View {
        if let facts = snap.lastSession, facts.count >= 3 {
            LastSessionCard(facts: facts) { router.openSession(facts.id) }
        }
    }

    /// Preparation status, then (at accessibility text sizes) the compose bar in the page.
    @ViewBuilder private var readinessBlock: some View {
        if !composing, !snap.prep.title.isEmpty { PrepLine(prep: snap.prep, phase: snap.phase) }
        // 2.2.2: at accessibility text sizes the compose bar sits in the page instead of over it. Pinned at the
        // bottom it, plus the tab bar, covered Start capture and the live caption on small phones.
        if typeSize.isAccessibilitySize {
            ComposeBar(engine: engine, composing: $composing).padding(.horizontal, -KitSpace.margin)
        }
    }

    // MARK: Header (replaces the system bar on this screen: no blur, no hairline, no glass slab)
    private var header: some View {
        HStack(spacing: KitSpace.tight) {
            Image(systemName: "character.bubble.fill")
                .font(.title3)
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            Text("ScreenLingo").font(.headline).lineLimit(1).minimumScaleFactor(0.7)   // 2.2.2: never "ScreenLin-go"
            Spacer(minLength: KitSpace.tight)
            moreMenu
        }
        .frame(minHeight: 44)
        .alert("Hybrid Recovery was removed", isPresented: hybridNotice) {
            Button("OK") {}
        } message: {
            Text("Your translation mode was Hybrid Recovery. It is now Low Latency. In tests Hybrid behaved either like Low Latency or like Legacy, never better than both. You can choose Legacy or Low Latency on this screen.")
        }
    }

    /// Shown once. Closing it marks the notice as seen.
    private var hybridNotice: Binding<Bool> {
        Binding(get: { hybridNoticePending }, set: { shown in
            guard !shown else { return }
            hybridNoticePending = false
            UserDefaults.standard.set(true, forKey: TranslationSystem.hybridNoticeShownKey)
        })
    }

    /// Nil lets Start open the system sheet. Low Latency without its language pack asks first; the app never
    /// changes the model by itself.
    private var packQuestion: (() -> Void)? {
        if case .askForPack = snap.packGate { return { askingForPack = true } }
        return nil
    }

    private var moreMenu: some View {
        Menu {
            Button { router.present(.more) } label: { Label("Reading and window", systemImage: "slider.horizontal.3") }
            Button { router.present(.status) } label: { Label("Session", systemImage: "timer") }
            Button {
                if snap.pipActive { engine.pip.stop() } else { engine.startPiP() }
            } label: {
                Label(snap.pipActive ? "Close floating window" : "Open floating window", systemImage: snap.pipActive ? "pip.exit" : "pip.enter")
            }
            Button { focus = true } label: { Label("Focus mode", systemImage: "text.book.closed") }
            Button { router.present(.test) } label: {
                Label(test.value.recording ? "Test both modes (recording)" : "Test both modes · \(test.value.savedModes) of 2 saved", systemImage: "checklist")
            }
        } label: {
            Label("More", systemImage: "ellipsis.circle")
                .labelStyle(.iconOnly)
                .font(.title3)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("More")
    }

    // MARK: Idle
    @ViewBuilder private var idleHero: some View {
        VStack(spacing: KitSpace.unit) {
            StartButton(live: false, onTap: startTapped, intercept: packQuestion)
                .modifier(MorphTarget(namespace: reduceMotion ? nil : morph))
                .background { RippleBackdrop(live: false).frame(width: 220, height: 220) }
            Text("Start capture").font(.title3.weight(.semibold))
            Text("Choose ScreenLingo Capture in the system sheet, then Start Broadcast.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            // 2.2.0: the floating window has its own button. It used to be opened by the same tap as the
            // system capture sheet, and iOS may refuse to open it while that sheet is coming up.
            Button { if snap.pipActive { engine.pip.stop() } else { engine.startPiP() } } label: {
                Label(snap.pipActive ? "Close floating window" : "Open floating window",
                      systemImage: snap.pipActive ? "pip.exit" : "pip.enter")
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
                    .padding(.horizontal, KitSpace.row)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .padding(.top, KitSpace.tight)
        }
        .frame(maxWidth: .infinity)
    }

    private var pairTitle: some View {
        let line = snap.packLine
        return LanguagePairTitle(source: snap.sourceName, target: snap.targetName, status: line.text,
                                 statusSymbol: line.symbol, statusTone: line.tone, canSwap: snap.canSwap,
                                 onSource: { router.languageSide = .source; router.present(.languages) },
                                 onTarget: { router.languageSide = .target; router.present(.languages) },
                                 onSwap: { engine.swapLanguages() })
    }

    private func modeNote(_ s: TranslationSystem) -> String {
        switch s {
        case .legacy: return "The proven original pipeline with Apple's default translation. Works with every installed language pair."
        case .lowLatency: return "The fast translation model for both the early guess and the confirmed text. Needs its own language pack; wording can differ from Legacy."
        }
    }

    /// Translation system as two tappable mode chips with a one-line note, then three capsule menus.
    private var controls: some View {
        VStack(alignment: .leading, spacing: KitSpace.row) {
            Text("Setup").font(.headline)
            HStack(spacing: KitSpace.unit) {
                modeChip("Legacy", "text.quote", .legacy)
                modeChip("Low Latency", "bolt.fill", .lowLatency)
            }
            .padding(KitSpace.unit)
            .background(Color(.secondarySystemGroupedBackground), in: Capsule())
            Text(modeNote(TranslationSystem(rawValue: translationSystem) ?? .legacy))
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if snap.phase.isSession, (TranslationSystem(rawValue: translationSystem) ?? .legacy).shortName != snap.modeName {
                Label("This session keeps using \(snap.modeName). The new mode starts with the next session.", systemImage: "info.circle")
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if typeSize >= .xxLarge {
                VStack(alignment: .leading, spacing: KitSpace.tight) { contentMenu; speedMenu; areaMenu }
            } else {
                HStack(spacing: KitSpace.tight) { contentMenu; speedMenu; areaMenu }
            }
        }
    }

    private func modeChip(_ title: String, _ symbol: String, _ system: TranslationSystem) -> some View {
        let on = translationSystem == system.rawValue
        return Button {
            withAnimation(KitMotion.state(reduceMotion)) { translationSystem = system.rawValue }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol).accessibilityHidden(true)
                Text(title).lineLimit(1).minimumScaleFactor(0.75)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(on ? Color.white : Color.primary)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(on ? Color.accentColor : Color.clear, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
        .accessibilityAddTraits(on ? .isSelected : [])
        .sensoryFeedback(.selection, trigger: on)
    }

    /// 2.2.1 (E4): the style also writes the three recognition switches it recommends.
    private var contentSelection: Binding<String> {
        Binding(get: { mode }, set: { PresetRecognitionPolicy.apply(mode: $0) })
    }

    private var contentMenu: some View {
        Menu {
            Picker("Content style", selection: contentSelection) { ForEach(TranslateMode.allCases) { Text($0.title).tag($0.rawValue) } }
        } label: {
            menuLabel("Content", (TranslateMode(rawValue: mode) ?? .movie).title)
        }
        .accessibilityLabel("Content type")
    }

    private var speedMenu: some View {
        Menu {
            Picker("Reading speed", selection: $speed) { ForEach(SpeedPreset.allCases) { Text($0.title).tag($0.rawValue) } }
        } label: {
            menuLabel("Speed", (SpeedPreset(rawValue: speed) ?? .balanced).title)
        }
        .accessibilityLabel("Reading speed")
    }

    private var areaMenu: some View {
        Menu {
            Picker("Area", selection: $area) {
                ForEach(OCRArea.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Button("Adjust the band…") { router.present(.captureArea) }
        } label: {
            menuLabel("Area", (OCRArea(rawValue: area) ?? .smart).title)
        }
        .accessibilityLabel("Area to read")
    }

    private func menuLabel(_ title: String, _ value: String) -> some View {
        SetupTile(title: title, value: value,
                  symbol: title == "Content" ? "film" : (title == "Speed" ? "gauge.with.dots.needle.50percent" : "viewfinder"))
    }

    // MARK: Live, starting, paused, attention
    @ViewBuilder private var sessionHero: some View {
        HStack(spacing: KitSpace.row) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                PhaseHeader(phase: snap.phase,
                            elapsed: snap.sessionStarted.map { context.date.timeIntervalSince($0) },
                            mode: snap.modeName, action: { router.present(.status) }, morph: morph)
            }
            if !typeSize.isAccessibilitySize, snap.phase == .live { WaveformBars(active: snap.phase == .live && snap.stage != .showing) }   // 2.2.2: decoration only; at large text the status line needs the room
            Spacer(minLength: KitSpace.tight)
            if snap.phase == .live || snap.phase == .paused {
                // 3.0.0: the button's own frame has room for its glow; here only the ring is drawn, so take just that.
                StartButton(live: true, size: 52, onTap: {}).frame(width: 72, height: 72)
            }
        }
        if case .attention(let reason) = snap.phase { attentionAction(reason) }
        if snap.phase == .starting {
            Text("Choose ScreenLingo Capture in the system sheet, then Start Broadcast. Then switch to your video or app.")
                .font(.subheadline).foregroundStyle(.secondary)
        }
        pairLine
        LiveCaption(translated: snap.translated, original: snap.original, showOriginal: showOriginal,
                    stage: snap.stage, held: snap.held)
        if snap.hasOutput { actionRow }
    }

    /// The pair in one small line during a session; a tap changes it.
    private var pairLine: some View {
        Button { router.languageSide = .source; router.present(.languages) } label: {
            HStack(spacing: 6) {
                Text(snap.sourceName)
                Image(systemName: "arrow.right").font(.caption.weight(.semibold)).accessibilityHidden(true)
                Text(snap.targetName)
                if snap.packLine.tone != .neutral {
                    Image(systemName: snap.packLine.symbol).foregroundStyle(snap.packLine.tone.color).accessibilityLabel(snap.packLine.text)
                }
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Changes the languages")
    }

    @ViewBuilder private func attentionAction(_ reason: AttentionReason) -> some View {
        switch reason {
        case .captureLost, .timedOut:
            HStack(spacing: KitSpace.row) {
                StartButton(live: false, size: 56, onTap: startTapped, intercept: packQuestion).frame(width: 76, height: 76)
                Text(reason.action).font(.headline)
            }
        case .packMissing:
            Button(reason.action) { router.present(.languages) }.buttonStyle(.borderedProminent).frame(minHeight: 44)
        case .windowClosed:
            VStack(alignment: .leading, spacing: KitSpace.tight) {
                Button(reason.action) { engine.startPiP() }.buttonStyle(.borderedProminent).frame(minHeight: 44)
                Text("Open it before you leave the app.").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    /// Four actions on one row; at large text sizes they fall back to two rows of two.
    @ViewBuilder private var actionRow: some View {
        if typeSize.isAccessibilitySize {
            VStack(spacing: KitSpace.row) {
                HStack { holdButton; copyButton }
                HStack { listenButton; focusButton }
            }
        } else {
            HStack { holdButton; copyButton; listenButton; focusButton }
        }
    }
    private var holdButton: some View {
        StageAction(title: snap.held ? "Release" : "Hold", symbol: snap.held ? "pin.slash" : "pin", on: snap.held,
                    enabled: snap.hasOutput) { engine.toggleFrozenOutput() }
    }
    private var copyButton: some View {
        StageAction(title: "Copy", symbol: "doc.on.doc", enabled: snap.hasOutput) {
            UIPasteboard.general.string = snap.translated
            feedback.show("Translation copied", severity: .success)
        }
    }
    private var listenButton: some View {
        StageAction(title: "Listen", symbol: "speaker.wave.2", enabled: snap.hasOutput) { engine.speak(snap.translated) }
    }
    private var focusButton: some View {
        StageAction(title: "Focus", symbol: "arrow.up.left.and.arrow.down.right") { focus = true }
    }

    /// Pause, floating window (PiP) and session: always on screen, as on the old Live tab.
    private var controlTiles: some View {
        HStack(spacing: KitSpace.tight) {
            tile(snap.paused ? "Resume" : "Pause", snap.paused ? "play.fill" : "pause.fill", enabled: snap.phase.isSession) {
                engine.paused.toggle()
            }
            tile(snap.pipActive ? "Close window" : "Floating window", snap.pipActive ? "pip.exit" : "pip.enter") {
                if snap.pipActive { engine.pip.stop() } else { engine.startPiP() }
            }
            tile("Session", "list.bullet.rectangle") { router.present(.status) }
        }
    }

    private func tile(_ title: String, _ symbol: String, enabled: Bool = true, run: @escaping () -> Void) -> some View {
        Button { Feedback.tap(); run() } label: {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.title3.weight(.semibold)).contentTransition(.symbolEffect(.replace))
                Text(title).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 64)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(PressableStyle())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityLabel(title)
    }

    private var finishSetupRow: some View {
        Button { onboarded = false } label: {
            LensRow(title: "Finish setup", value: "Not finished", symbol: "checklist")
        }
        .buttonStyle(.plain)
    }

    private func startTapped() {
        // Capture only. The floating window is opened with its own button (or "Show window" if it is closed).
        engine.captureRequested()
    }

    private func endCompose() {
        composing = false
        engine.endWorkspace()
    }
}
