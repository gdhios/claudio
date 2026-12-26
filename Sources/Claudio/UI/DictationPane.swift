import AppKit
import SwiftUI

/// The Dictation tab: for each shortcut, the language it listens in and what
/// it pastes; the engine that listens, the words it must get right, the
/// model and the prompt of the outputs that ask one, and the dictations
/// already made. Split out of `SettingsView` like the other panes, because
/// this one carries a list.
struct DictationPane: View {
    // A preview shows fixed settings rather than this Mac's: the shot has to
    // be the same on every machine, and nothing it displays is read from — or
    // written back to — the real preferences.
    @State private var primaryLanguage = PreviewRun.isActive
        ? DictationLanguage.frFR : AppSettings.dictationPrimaryLanguage
    @State private var secondaryLanguage = PreviewRun.isActive
        ? DictationLanguage.enUS : AppSettings.dictationSecondaryLanguage
    @State private var output = PreviewRun.isActive
        ? DictationOutput.asSaid : AppSettings.dictationOutput
    // The preview shows the other shortcut translating: it is what the
    // choice is for, and a screen of three identical pickers shows nothing.
    @State private var secondaryOutput = PreviewRun.isActive
        ? DictationOutput.translateEN : AppSettings.dictationSecondaryOutput
    @State private var model = PreviewRun.isActive
        ? ModelSlot.dictation.defaultChoice : ModelSlot.dictation.current()
    @State private var pausesMedia = PreviewRun.isActive ? true : AppSettings.dictationPausesMedia
    // The preview shows the engine that has something to say under it.
    @State private var engine = PreviewRun.isActive
        ? DictationEngineChoice.parakeet : AppSettings.dictationEngine
    @ObservedObject private var parakeet = ParakeetStatus.shared
    @State private var vocabularyText = PreviewRun.isActive
        ? DictationPane.frozenVocabulary : AppSettings.dictationVocabulary
    @State private var promptText = PreviewRun.isActive
        ? DictationCleanup.defaultSystemPrompt : DictationCleanup.systemPrompt
    /// Models pulled on the Ollama server, read when the pane opens.
    @State private var localModels: [String] = []
    /// The history as it was when the pane opened. Re-read on every open: a
    /// dictation made meanwhile shows up the next time Settings is shown.
    @State private var entries: [RecentDictation] = []

    private var isCustomized: Bool { promptText != DictationCleanup.defaultSystemPrompt }

    var body: some View {
        Form {
            mainShortcut
            otherShortcut
            recognition
            vocabulary
            whileDictating
            cleanupModel
            cleanupPrompt
            history
        }
        .formStyle(.grouped)
        .task { await load() }
    }

    // MARK: - The two shortcuts

    private var mainShortcut: some View {
        Section {
            languagePicker(selection: $primaryLanguage)
                .onChange(of: primaryLanguage) { AppSettings.dictationPrimaryLanguage = primaryLanguage }
            outputPicker(selection: $output)
                .onChange(of: output) { AppSettings.dictationOutput = output }
        } header: {
            Text(loc("Raccourci principal", en: "Main shortcut"))
        } footer: {
            Text(loc("Maintiens le raccourci et parle : au relâchement, le texte se colle là où est le curseur. Tapé une fois, il écoute jusqu'au prochain appui. « Coller tel que dit » ne demande ni clé API ni modèle : les noms de ton vocabulaire sont remis, les « euh » retirés, et c'est collé.",
                     en: "Hold the shortcut and speak: on release, the text lands where the cursor is. Tapped once, it listens until the next press. “Paste as said” needs no API key and no model: the names in your vocabulary are spelled your way, the “uh”s dropped, and it is pasted."))
                .settingsNote()
        }
    }

    private var otherShortcut: some View {
        Section {
            languagePicker(selection: $secondaryLanguage)
                .onChange(of: secondaryLanguage) { AppSettings.dictationSecondaryLanguage = secondaryLanguage }
            outputPicker(selection: $secondaryOutput)
                .onChange(of: secondaryOutput) { AppSettings.dictationSecondaryOutput = secondaryOutput }
        } header: {
            Text(loc("Second raccourci", en: "Second shortcut"))
        } footer: {
            Text(loc("Pour une autre langue ou un autre résultat : parler français et coller de l'anglais, par exemple. Les deux touches se règlent dans l'onglet Raccourcis.",
                     en: "For another language or another result: speak French and paste English, say. Both keys are set in the Shortcuts tab."))
                .settingsNote()
        }
    }

    private func outputPicker(selection: Binding<DictationOutput>) -> some View {
        Picker(loc("Résultat", en: "Result"), selection: selection) {
            ForEach(DictationOutput.allCases, id: \.self) { choice in
                Text(choice.title).tag(choice)
            }
        }
    }

    private func languagePicker(selection: Binding<DictationLanguage>) -> some View {
        Picker(loc("Langue", en: "Language"), selection: selection) {
            ForEach(DictationLanguage.allCases, id: \.self) { language in
                Text(language.displayName).tag(language)
            }
        }
    }

    // MARK: - Speech recognition

    private var recognition: some View {
        Section {
            Picker(loc("Moteur", en: "Engine"), selection: $engine) {
                ForEach(DictationEngineChoice.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .onChange(of: engine) {
                AppSettings.dictationEngine = engine
                parakeet.follow()
            }
            if engine == .parakeet { ParakeetRow(status: parakeet) }
        } header: {
            Text(loc("Reconnaissance vocale", en: "Speech recognition"))
        } footer: {
            Text(loc("Les deux écoutent sur ce Mac : ta voix n'en sort pas. Parakeet ponctue mieux, suit ton vocabulaire et reconnaît seul la langue que tu parles ; il se télécharge une fois (600 Mo). Apple écoute la langue choisie plus haut, à installer dans Réglages Système → Clavier → Dictée.",
                     en: "Both listen on this Mac: your voice never leaves it. Parakeet punctuates better, follows your vocabulary and recognizes the language you speak by itself; it is downloaded once (600 MB). Apple listens in the language picked above, to install in System Settings → Keyboard → Dictation."))
                .settingsNote()
        }
    }

    // MARK: - Vocabulary

    private var vocabulary: some View {
        Section {
            TextEditor(text: $vocabularyText)
                .font(.callout)
                // Names and made-up words are all it holds: nothing typed
                // here is a mistake to correct.
                .autocorrectionDisabled()
                .frame(minHeight: 72)
                .onChange(of: vocabularyText) { AppSettings.dictationVocabulary = vocabularyText }
        } header: {
            Text(loc("Vocabulaire", en: "Vocabulary"))
        } footer: {
            Text(loc("Un nom ou terme par ligne ; « entendu → écrit » corrige ce que la dictée écrit de travers.",
                     en: "One name or term per line; “heard → written” fixes what dictation spells wrong."))
                .settingsNote()
        }
    }

    // MARK: - While dictating

    private var whileDictating: some View {
        Section {
            Toggle(loc("Mettre la musique en pause pendant la dictée", en: "Pause music while dictating"),
                   isOn: $pausesMedia)
                .onChange(of: pausesMedia) { AppSettings.dictationPausesMedia = pausesMedia }
        } header: {
            Text(loc("Pendant la dictée", en: "While dictating"))
        } footer: {
            Text(loc("La musique reprend dès que Claudio a fini d'écouter ; ce qui était déjà en pause y reste.",
                     en: "Music resumes as soon as Claudio stops listening; anything already paused stays paused."))
                .settingsNote()
        }
    }

    // MARK: - Cleanup model

    private var cleanupModel: some View {
        Section(loc("Modèle pour nettoyer, traduire ou structurer", en: "Model to clean up, translate or structure")) {
            ModelPicker(loc("Modèle", en: "Model"), selection: $model, localModels: localModels)
                .onChange(of: model) { ModelSlot.dictation.set(model) }

            Text(cleanupModelNote)
                .settingsNote()

            if localModels.isEmpty {
                NoLocalModelHint()
            }
        }
    }

    private var cleanupModelNote: String {
        "\(model.costHint). \(loc("Ne sert à rien quand le texte est collé tel que dit. S'il échoue, le texte est collé tel que dit.", en: "Not used when the text is pasted as said. If it fails, the text is pasted as said."))"
    }

    // MARK: - Cleanup prompt

    private var cleanupPrompt: some View {
        Section(loc("Prompt de nettoyage", en: "Cleanup prompt")) {
            TextEditor(text: $promptText)
                .font(.callout)
                .frame(minHeight: 180)
                .onChange(of: promptText) {
                    // Same as the default: drop the override, so the prompt
                    // follows the app's updates.
                    AppSettings.dictationSystemPrompt = isCustomized ? promptText : nil
                }
            PromptStatusRow(isCustomized: isCustomized) {
                AppSettings.dictationSystemPrompt = nil
                promptText = DictationCleanup.defaultSystemPrompt
            }
            Text(loc("Envoyé au modèle avec la transcription quand le résultat est « Nettoyer ».",
                     en: "Sent to the model along with the transcript when the result is “Clean up”."))
                .settingsNote()
        }
    }

    // MARK: - History

    private var history: some View {
        Section {
            if entries.isEmpty {
                Text(loc("Aucune dictée pour l'instant.", en: "No dictation yet."))
                    .settingsNote()
            } else {
                ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                    row(entry)
                }
            }
        } header: {
            HStack {
                Text(loc("Historique", en: "History"))
                Spacer()
                Button(loc("Effacer", en: "Clear"), role: .destructive) {
                    DictationHistory.shared.clear()
                    entries = []
                }
                .disabled(entries.isEmpty)
                .controlSize(.small)
                .textCase(nil)
            }
        } footer: {
            Text(loc("Les 50 dernières dictées, sur ce Mac seulement : ce qui a été dit et ce qui a été collé, jamais l'audio.",
                     en: "The last 50 dictations, on this Mac only: what was said and what was pasted, never the audio."))
                .settingsNote()
        }
    }

    private func row(_ entry: RecentDictation) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                // Not a word: a separator, which no language translates.
                Text(verbatim: "·")
                Text(languageName(entry.language))
                Spacer()
            }
            .settingsNote()

            Text(entry.pastedText)
                .font(.callout)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

            HStack(spacing: 8) {
                if let cleaned = entry.cleaned {
                    Button(loc("Copier le texte collé", en: "Copy pasted text")) { copy(cleaned) }
                    Button(loc("Copier tel que dit", en: "Copy as said")) { copy(entry.raw) }
                } else {
                    Button(loc("Copier", en: "Copy")) { copy(entry.raw) }
                }
                Spacer()
            }
            .controlSize(.small)
        }
        .padding(.vertical, 2)
    }

    private func languageName(_ identifier: String) -> String {
        DictationLanguage(rawValue: identifier)?.displayName ?? identifier
    }

    private func copy(_ text: String) {
        guard !text.isEmpty else { return }
        NSPasteboard.general.setText(text)
    }

    // MARK: - Opening the pane

    /// A preview renders the same screen on every machine: it asks no
    /// server for its models, and shows a fixed history instead of whatever
    /// this Mac happens to have dictated.
    private func load() async {
        entries = PreviewRun.isActive ? DictationPane.frozenHistory : DictationHistory.shared.recents.entries
        localModels = await LocalModels.discover()
    }

    /// A vocabulary nobody typed, for the preview: two terms and a
    /// replacement, both kinds of line.
    private static let frozenVocabulary = "Okonoma\nClaudio\nl'a pas compris → Lapacompris"

    /// Three dictations that never happened, for the preview: one cleaned
    /// up, one in the other language, one pasted as said.
    private static var frozenHistory: [RecentDictation] {
        let day = Date(timeIntervalSinceReferenceDate: 811_000_000)
        return [
            RecentDictation(date: day,
                            language: DictationLanguage.frFR,
                            raw: loc("euh bonjour je voulais te dire que la réunion de mardi non mercredi est décalée à quatorze heures",
                                     en: "uh hi i wanted to tell you that tuesday's no wednesday's meeting is pushed to two pm"),
                            cleaned: loc("Bonjour, je voulais te dire que la réunion de mercredi est décalée à quatorze heures.",
                                         en: "Hi, I wanted to tell you that Wednesday's meeting is pushed to two pm.")),
            RecentDictation(date: day.addingTimeInterval(-3_600),
                            language: DictationLanguage.enUS,
                            raw: "can you send me the deck before the call tomorrow morning",
                            cleaned: "Can you send me the deck before the call tomorrow morning?"),
            RecentDictation(date: day.addingTimeInterval(-7_200),
                            language: DictationLanguage.frFR,
                            raw: loc("note pour moi rappeler le comptable lundi",
                                     en: "note to self call the accountant on monday")),
        ]
    }
}
