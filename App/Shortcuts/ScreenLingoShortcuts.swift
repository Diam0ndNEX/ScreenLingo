// ScreenLingo – App – Actions for Shortcuts, Siri, Spotlight and the Action button (3.0.0)
// Each action calls the same engine or router method as the button in the app. Starting a screen broadcast is not here:
// iOS only allows that from its own button.
import AppIntents
import SwiftUI
import Translation

enum ShortcutProblem: Error, CustomLocalizedStringResourceConvertible {
    case notOpen, noCapture, nothingYet, autoSource, unknownScene, needsNewerSystem, packMissing, failed

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notOpen: "Open ScreenLingo first."
        case .noCapture: "Capture is not running."
        case .nothingYet: "Nothing has been translated yet."
        case .autoSource: "Pick a source language in ScreenLingo to swap."
        case .unknownScene: "There is no scene with this name."
        case .needsNewerSystem: "This action needs iOS 26 or later."
        case .packMissing: "The language pack is not on this device. Download it in ScreenLingo under Languages."
        case .failed: "The text could not be translated."
        }
    }
}

@MainActor
private func openModel() throws -> AppModel {
    guard let model = AppModel.current else { throw ShortcutProblem.notOpen }
    return model
}

struct PauseTranslatingIntent: AppIntent {
    static let title: LocalizedStringResource = "Pause or resume translating"
    static let description = IntentDescription("Pauses translating while capture keeps running, or resumes it.")

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        let engine = try openModel().engine
        guard engine.captureAlive else { throw ShortcutProblem.noCapture }
        engine.paused.toggle()
        return .result(value: engine.paused)
    }
}

struct HoldCaptionIntent: AppIntent {
    static let title: LocalizedStringResource = "Hold or release the caption"
    static let description = IntentDescription("Keeps the current translation in the floating window until you release it.")

    @MainActor func perform() async throws -> some IntentResult {
        let engine = try openModel().engine
        guard !engine.translated.isEmpty else { throw ShortcutProblem.nothingYet }
        engine.toggleFrozenOutput()
        return .result()
    }
}

struct FloatingWindowIntent: AppIntent {
    static let title: LocalizedStringResource = "Open the floating window"
    static let description = IntentDescription("Opens ScreenLingo and its floating caption window.")
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        try openModel().engine.startPiP()
        return .result()
    }
}

struct SwapLanguagesIntent: AppIntent {
    static let title: LocalizedStringResource = "Swap languages"
    static let description = IntentDescription("Swaps the languages to translate from and into.")

    @MainActor func perform() async throws -> some IntentResult {
        let engine = try openModel().engine
        guard engine.sourceCode != "auto" else { throw ShortcutProblem.autoSource }
        engine.swapLanguages()
        return .result()
    }
}

struct LastTranslationIntent: AppIntent {
    static let title: LocalizedStringResource = "Get the last translation"
    static let description = IntentDescription("Returns the newest translation as text, for example to copy it or put it in a note.")

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let engine = try openModel().engine
        let text = engine.translated.isEmpty ? (engine.history.first?.translated ?? "") : engine.translated
        guard !text.isEmpty else { throw ShortcutProblem.nothingYet }
        return .result(value: text)
    }
}

struct SceneNames: DynamicOptionsProvider {
    @MainActor func results() async throws -> [String] { AppModel.current?.engine.presets.all.map(\.name) ?? [] }
}

struct UseSceneIntent: AppIntent {
    static let title: LocalizedStringResource = "Use a scene"
    static let description = IntentDescription("Applies one of your ScreenLingo scenes.")

    @Parameter(title: "Scene", optionsProvider: SceneNames())
    var scene: String

    @MainActor func perform() async throws -> some IntentResult {
        let store = try openModel().engine.presets
        guard let match = store.all.first(where: { $0.name.localizedCaseInsensitiveCompare(scene) == .orderedSame }) else {
            throw ShortcutProblem.unknownScene
        }
        store.apply(match)
        return .result()
    }
}

struct TranslateTextIntent: AppIntent {
    static let title: LocalizedStringResource = "Translate text"
    static let description = IntentDescription("Translates text on this device with the languages chosen in ScreenLingo.")

    @Parameter(title: "Text")
    var text: String

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard #available(iOS 26.0, *) else { throw ShortcutProblem.needsNewerSystem }
        let engine = try openModel().engine
        let code = engine.sourceCode != "auto" ? engine.sourceCode : (engine.detectedLang != "–" ? engine.detectedLang : "")
        guard !code.isEmpty else { throw ShortcutProblem.autoSource }
        let source = Locale.Language(identifier: code), target = Locale.Language(identifier: engine.targetCode)
        guard await LanguageAvailability().status(from: source, to: target) == .installed else { throw ShortcutProblem.packMissing }
        let session = TranslationSession(installedSource: source, target: target)
        guard let answer = try? await session.translate(text) else { throw ShortcutProblem.failed }
        return .result(value: answer.targetText)
    }
}

enum ScreenLingoPage: String, AppEnum {
    case translate, library, words, settings
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Page"
    static let caseDisplayRepresentations: [ScreenLingoPage: DisplayRepresentation] = [
        .translate: "Translate", .library: "Library", .words: "Words", .settings: "Settings"
    ]
}

struct OpenPageIntent: AppIntent {
    static let title: LocalizedStringResource = "Open a page"
    static let description = IntentDescription("Opens ScreenLingo on the chosen page.")
    static let openAppWhenRun = true

    @Parameter(title: "Page", default: .translate)
    var page: ScreenLingoPage

    @MainActor func perform() async throws -> some IntentResult {
        let router = try openModel().router
        switch page {
        case .translate: router.go(.translate)
        case .library: router.go(.library)
        case .words: router.openWords()
        case .settings: router.go(.settings)
        }
        return .result()
    }
}

struct ScreenLingoShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: PauseTranslatingIntent(), phrases: ["Pause \(.applicationName)", "Resume \(.applicationName)"],
                    shortTitle: "Pause or resume", systemImageName: "playpause.fill")
        AppShortcut(intent: FloatingWindowIntent(), phrases: ["Open the \(.applicationName) window"],
                    shortTitle: "Floating window", systemImageName: "pip.enter")
        AppShortcut(intent: HoldCaptionIntent(), phrases: ["Hold the \(.applicationName) caption"],
                    shortTitle: "Hold caption", systemImageName: "pin.fill")
        AppShortcut(intent: SwapLanguagesIntent(), phrases: ["Swap \(.applicationName) languages"],
                    shortTitle: "Swap languages", systemImageName: "arrow.left.arrow.right")
        AppShortcut(intent: LastTranslationIntent(), phrases: ["Get the last \(.applicationName) translation"],
                    shortTitle: "Last translation", systemImageName: "text.quote")
    }
}
