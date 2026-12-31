import AppKit
import Foundation
import SwiftUI

enum EditAction {
    case replace
    case replaceAll
    case insertBefore
    case insertAfter
}

struct TranscriptToken: Identifiable {
    let id: Int
    let text: String
    let paragraph: Int
    let selected: Bool
    let pending: Bool
}

@MainActor
final class DictationController: ObservableObject {
    @Published var text = ""
    @Published private(set) var detectedLanguage: String?
    @Published private(set) var transcriptionIterations = 0
    @Published private(set) var recordingDuration: Double?
    @Published var dictating = false
    @Published var recordingActive = false
    @Published var alwaysOnTop = true {
        didSet { preferences.set(alwaysOnTop, forKey: Self.alwaysOnTopKey) }
    }
    static let alwaysOnTopKey = "alwaysOnTop"
    @Published var autoMuteAudio = true {
        didSet {
            preferences.set(autoMuteAudio, forKey: Self.autoMuteAudioKey)
            if dictating {
                if autoMuteAudio { duckOutput() } else { restoreOutput() }
            }
        }
    }
    static let autoMuteAudioKey = "autoMuteAudio"
    @Published private(set) var showingShortcuts = false
    @Published var globalShortcuts = GlobalShortcutConfiguration()
    @Published var spellChecking = false
    @Published var words: [String] = []
    @Published var wordParagraphs: [Int] = []
    @Published var selectedWord = -1
    @Published var selectionStart = -1
    @Published var selectionEnd = -1
    @Published var pendingWordStart = -1
    @Published var editMode = false
    @Published var editText = ""
    @Published var lastReplace = ""
    @Published var lastReplaceSet = false
    @Published var lastUpdate: Date?
    @Published var debugMessage = "Ready"
    @Published var serviceMessage = ""
    @Published var vocabularyWords: [String] = []
    @Published var vocabularyNotice = ""
    /// Minimum context before sentence trimming, in seconds. Stored separately from the old sentence preference.
    @Published private(set) var contextSeconds = Int(SegmentationConfig.default.trimAfterSeconds)
    static let contextSecondsKey = "contextSeconds"
    static let contextSecondsRange = SegmentationConfig.contextSecondsRange

    var onPasteAndHide: ((String) -> Void)?
    var onOpenDictionaries: (() -> Void)?
    var onHide: (() -> Void)?
    var onQuit: (() -> Void)?
    var onDictationWillStart: (() -> Void)?
    var onOpenTasks: (() -> Void)?
    var onOpenNotes: (() -> Void)?
    /// Embedded editors supply finish/discard actions instead of pasting into another app.
    var onFinishEmbeddedSession: (() -> Void)?
    var onDiscardEmbeddedSession: (() -> Void)?
    var canAcquireMicrophone: (() -> Bool)?
    var prepareModels: (() -> Bool)?
    var narrationIsBlocked: Bool { dictating || runningStop || muter.isActive || transcriber.captureIsBusy }

    private let transcriber: TranscriberService
    private let preferences: UserDefaults
    private var vocabulary: Vocabulary
    private var committed = ""
    private var segment = ""
    private var segmentSeparator = "\n\n"
    /// Number of existing paragraphs before this segment; the rest remain after it.
    private var segmentInsertionParagraph: Int?
    /// A clipboard insertion can resume speech before an existing paragraph tail.
    private var clipboardContinuation: ClipboardContinuation?
    private struct ClipboardContinuation {
        let word: Int
        let separator: String
        let suffixSeparator: String
        let joinsSentence: Bool
    }
    private var transcriptionGeneration = 0
    private var pendingWordEnd = -1
    private var selectionAnchor = -1
    private var editAction: EditAction = .replace
    private var editSelectAll = false
    @Published private var runningStop = false
    private var resumeAfterShortcuts = false
    private var documentFinishing = false
    private var transcriptColumnLimit = 100
    private var wordFrames: [Int: CGRect] = [:]
    private struct ReplacementSource {
        let words: [String]
        let paragraphs: [Int]
    }
    private var lastReplaceSource: ReplacementSource?

    private struct EditSnapshot {
        let text: String
        let selectedWord: Int
        let selectionStart: Int
        let selectionEnd: Int
        let selectionAnchor: Int
        let lastReplace: String
        let lastReplaceSet: Bool
        let lastReplaceSource: ReplacementSource?
        let clipboardContinuation: ClipboardContinuation?
    }
    private var undoHistory: [(before: EditSnapshot, after: String)] = []

    /// Mutes output while dictating (and re-asserts across the Bluetooth profile switch the
    /// microphone triggers). We mute rather than lower the volume because a Bluetooth headset's
    /// volume control has no audible effect while its mic is open, but its mute control does.
    private let muter: any AudioOutputMuting

    private func duckOutput() {
        guard autoMuteAudio else { return }
        muter.start()
    }

    private func restoreOutput() {
        muter.stop()
    }

    init(transcriber: TranscriberService, preferences: UserDefaults = .standard,
         outputMuter: any AudioOutputMuting = OutputMuter()) {
        self.transcriber = transcriber
        self.preferences = preferences
        self.muter = outputMuter
        preferences.register(defaults: [Self.alwaysOnTopKey: true, Self.autoMuteAudioKey: true])
        alwaysOnTop = preferences.bool(forKey: Self.alwaysOnTopKey)
        autoMuteAudio = preferences.bool(forKey: Self.autoMuteAudioKey)
        self.vocabulary = Vocabulary(path: Self.vocabularyPath())
        self.vocabularyWords = vocabulary.allWords()
        transcriber.setVocabulary(vocabulary.allWords())
        if preferences.object(forKey: Self.contextSecondsKey) != nil {
            contextSeconds = Self.contextSecondsRange.clamped(preferences.integer(forKey: Self.contextSecondsKey))
        }
        transcriber.setContextSeconds(contextSeconds)
        transcriber.setRecordingDurationHandler { [weak self] duration in
            Task { @MainActor in
                self?.recordingDuration = duration
            }
        }
        transcriber.setRecordingActivityHandler { [weak self, weak transcriber] in
            Task { @MainActor in
                guard let self, let transcriber else { return }
                self.recordingActive = transcriber.isRecording
            }
        }
        transcriber.setStatusHandler { [weak self] message in
            Task { @MainActor in
                guard let self else { return }
                self.serviceMessage = message
                self.debugMessage = message
            }
        }
        updateDisplay()
    }

    private static func vocabularyPath() -> URL {
        let path = userDataDirectory().appendingPathComponent("vocabulary.txt")
        let oldPath = appResourceDirectory().appendingPathComponent("vocabulary.txt")
        if !FileManager.default.fileExists(atPath: path.path),
           FileManager.default.fileExists(atPath: oldPath.path) {
            try? FileManager.default.copyItem(at: oldPath, to: path)
        }
        return path
    }

    func beginNewSession() {
        transcriptionIterations = 0
        recordingDuration = nil
        resumeAfterShortcuts = false
        showingShortcuts = false
        detectedLanguage = nil
        undoHistory.removeAll()
        committed = ""
        segment = ""
        segmentInsertionParagraph = nil
        clipboardContinuation = nil
        transcriptionGeneration += 1
        text = ""
        words = []
        wordParagraphs = []
        clearSelection()
        pendingWordStart = -1
        lastUpdate = nil
        editMode = false
        editText = ""
        serviceMessage = ""
        debugMessage = "Ready"
        updateDisplay()
    }

    func shutdown() {
        resumeAfterShortcuts = false
        stopDictation()
        transcriptionGeneration += 1
        restoreOutput()
        transcriber.close()
    }

    /// Complete the last partial chunk before using the transcript. A discard
    /// or session change during the drain cancels the pending command.
    private func finishQwenBeforeEditing(_ action: @escaping @MainActor (DictationController) -> Void) -> Bool {
        guard transcriber.engine == .qwen, dictating || runningStop else { return false }
        guard !documentFinishing else { return true }
        documentFinishing = true
        let generation = transcriptionGeneration
        stopDictation()
        Task { @MainActor in
            while runningStop { try? await Task.sleep(for: .milliseconds(20)) }
            documentFinishing = false
            guard transcriptionGeneration == generation, !transcriber.recognitionFailed else { return }
            action(self)
        }
        return true
    }

    func pasteAndHide() {
        if let onFinishEmbeddedSession { onFinishEmbeddedSession(); return }
        resumeAfterShortcuts = false
        if finishQwenBeforeEditing({ $0.pasteAndHide() }) { return }
        stopDictation()
        transcriptionGeneration += 1
        restoreOutput()
        onPasteAndHide?(text)
    }

    func discardAndHide() {
        if let onDiscardEmbeddedSession { onDiscardEmbeddedSession(); return }
        if let onFinishEmbeddedSession { onFinishEmbeddedSession(); return }
        resumeAfterShortcuts = false
        stopDictation()
        transcriptionGeneration += 1
        restoreOutput()
        onHide?()
    }

    func handleKey(_ event: KeyEvent) {
        if editMode {
            handleEditKey(event)
            return
        }

        switch (event.key, event.characters) {
        case (.enter, _):
            pasteAndHide()
        case (.escape, _):
            if showingShortcuts { toggleShortcuts() } else { discardAndHide() }
        case (.space, _):
            toggleDictation()
        case (.left, _):
            if !dictating { moveSelectionHorizontal(-1, extend: event.shift) }
        case (.right, _):
            if !dictating { moveSelectionHorizontal(1, extend: event.shift) }
        case (.up, _):
            if !dictating { moveSelectionVertical(-1, extend: event.shift) }
        case (.down, _):
            if !dictating { moveSelectionVertical(1, extend: event.shift) }
        case (.backspace, _), (.delete, _):
            break
        case (.home, _), (.end, _):
            break
        case (.character, let chars):
            handleCharacter(chars)
        }
    }

    /// Drain callbacks before an embedding editor changes its destination document.
    func finishForDocument() async -> String {
        documentFinishing = true
        resumeAfterShortcuts = false
        stopDictation()
        while runningStop || spellChecking || transcriber.captureIsBusy {
            try? await Task.sleep(for: .milliseconds(20))
        }
        transcriptionGeneration += 1
        documentFinishing = false
        return text
    }

    private func handleCharacter(_ chars: String) {
        guard let ch = chars.first else { return }
        switch ch {
        case "?":
            toggleShortcuts()
        case "\u{3}":
            discardAndHide()
        case " ":
            toggleDictation()
        case "v":
            insertClipboard(separateParagraph: false)
        case "V":
            insertClipboard(separateParagraph: true)
        case "s":
            startTranscriptSpellCheck()
        case "R":
            restartDictation()
        case "q", "Q":
            discardAndHide()
        case "o":
            startNewParagraph()
        case "O":
            startDictation(continuingParagraph: true)
        case "J":
            if !dictating { joinNextParagraph() }
        case "S":
            if !dictating { splitCurrentParagraph() }
        case ".":
            if !dictating { applyLastReplace() }
        case ">":
            if !dictating { applyLastReplaceToAll() }
        case "c":
            if !dictating { startEditMode(.replace) }
        case "C":
            if !dictating { startEditMode(.replaceAll) }
        case "a":
            if !dictating { startEditMode(.insertAfter) }
        case "t":
            if !dictating { cycleCurrentWordCapitalization() }
        case "u":
            if !dictating { undoLastEdit() }
        case "A":
            addSelectedWordToVocabulary()
        case "D":
            openVocabularyEditor()
        case "i", "I":
            if !dictating { startEditMode(.insertBefore) }
        case "x":
            if !dictating { deleteSelection() }
        case "X":
            if !dictating { deleteToSentenceEnd() }
        default:
            break
        }
    }

    func toggleShortcuts() {
        if showingShortcuts {
            showingShortcuts = false
            resumeDictationAfterShortcutsIfReady()
        } else {
            resumeAfterShortcuts = dictating || resumeAfterShortcuts
            showingShortcuts = true
            stopDictation()
        }
    }

    private func resumeDictationAfterShortcutsIfReady() {
        guard resumeAfterShortcuts, !showingShortcuts, !runningStop else { return }
        resumeAfterShortcuts = false
        startDictation()
    }

    var canStartDictation: Bool { !dictating && !showingShortcuts && !runningStop && !documentFinishing }

    func shortcutSections() -> [(title: String, bindings: [String])] {
        let embedded = onFinishEmbeddedSession != nil
        return [
            ("General", ["?: show/hide shortcuts (pauses dictation)", embedded ? "esc: close shortcuts, otherwise finish dictation and return to Normal" : "esc: close shortcuts, otherwise discard", "space: pause/resume dictation", embedded ? "enter: finish dictation and return to Normal" : "enter: paste result", embedded ? "q / Q: discard dictation and return to Normal" : "q / Q: discard", embedded ? "ctrl+c: discard dictation and return to Normal" : "ctrl+c: abort", "v: paste a sentence or inline fragment (based on ending punctuation)", "V: insert clipboard as a separate paragraph"]),
            ("Dictation", ["R: restart dictation", "o: new paragraph after current paragraph", "O: continue current paragraph", "s: spell check transcript", "D: edit dictionary"]),
            ("Navigation · while paused", ["arrows: navigate words", "shift+arrows: expand selection", "J: join next paragraph", "S: split paragraph after current word"]),
            ("Editing · while paused", ["c: edit selection", "C: change all matching text", "a: append after", "i / I: insert before", "x: delete selection", "X: delete to sentence end (keep ending punctuation)", "t: cycle capitalization", "u: undo last change", ".: repeat change", ">: repeat change on all matches", "A: add selected word to dictionary"]),
            ("Inside the text editor", ["enter: apply edit", "esc: cancel edit", "arrows: move cursor", "home/end: jump", "alt+backspace: delete word", "backspace: delete character", "delete: delete ahead", "cmd+a: select all"]),
            ("From any app", ["\(globalShortcuts.dictation.display): open dictation", "\(globalShortcuts.selection.display): read selection / stop narration", "\(globalShortcuts.screen.display): read screen rectangle / stop narration", "\(globalShortcuts.tasks.display): open task manager", "\(globalShortcuts.notes.display): open note manager"])
        ]
    }

    func keyBindings() -> [String] {
        shortcutSections().flatMap { $0.bindings }
    }

    func applyCurrentEdit() {
        if editAction == .replaceAll {
            commitEditModeReplaceAll()
        } else {
            commitEditMode()
        }
    }

    func cancelCurrentEdit() {
        cancelEditMode()
    }

    func openVocabularyEditor() {
        onOpenDictionaries?()
    }

    func replaceVocabulary(with text: String) throws {
        vocabularyWords = try vocabulary.replace(with: text)
        transcriber.setVocabulary(vocabulary.allWords())
        showVocabularyNotice("\(vocabularyWords.count) dictionary words saved")
    }

    func setTranscriptLayoutWidth(_ width: CGFloat) {
        let contentWidth = max(0, width - 36)
        let estimatedMonospaceCharacterWidth = 9.65
        transcriptColumnLimit = max(20, Int(contentWidth / estimatedMonospaceCharacterWidth))
    }

    func setWordFrames(_ frames: [Int: CGRect]) {
        wordFrames = frames
    }

    func tokens() -> [TranscriptToken] {
        words.enumerated().map { index, word in
            TranscriptToken(
                id: index,
                text: word,
                paragraph: index < wordParagraphs.count ? wordParagraphs[index] : 0,
                selected: selectionStart >= 0 && selectionEnd >= selectionStart && index >= selectionStart && index <= selectionEnd,
                pending: pendingWordStart >= 0 && index >= pendingWordStart && index <= pendingWordEnd
            )
        }
    }

    private func hasSelection() -> Bool {
        !dictating && !words.isEmpty && selectionStart >= 0 && selectionEnd >= selectionStart && selectionEnd < words.count
    }

    private func dictationParts() -> (prefix: String, suffix: String) {
        let c = committed.trimmingCharacters(in: .whitespacesAndNewlines)
        if let continuation = clipboardContinuation {
            let (words, paragraphs) = splitWordsAndParagraphs(c)
            let insertion = min(continuation.word, words.count)
            return (buildTextFromWordData(words: Array(words.prefix(insertion)), paragraphs: Array(paragraphs.prefix(insertion))),
                    buildTextFromWordData(words: Array(words.dropFirst(insertion)), paragraphs: Array(paragraphs.dropFirst(insertion))))
        }
        guard let insertion = segmentInsertionParagraph else { return (c, "") }
        let paragraphs = c.components(separatedBy: "\n\n").filter {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return (paragraphs.prefix(insertion).joined(separator: "\n\n"),
                paragraphs.dropFirst(insertion).joined(separator: "\n\n"))
    }

    private func combineText() -> String {
        let s = segment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return committed.trimmingCharacters(in: .whitespacesAndNewlines) }
        let parts = dictationParts()
        let continuation = clipboardContinuation?.joinsSentence == true ? clipboardContinuationText(s) : s
        let prefix = [parts.prefix, continuation].filter { !$0.isEmpty }.joined(separator: segmentSeparator)
        return [prefix, parts.suffix].filter { !$0.isEmpty }.joined(separator: clipboardContinuation?.suffixSeparator ?? "\n\n")
    }

    private func updateDisplay() {
        let combined = combineText()
        let split = splitWordsAndParagraphs(combined)
        let filtered = filterBlankAudioWords(words: split.0, paragraphs: split.1)
        var normalized = combined.replacingOccurrences(of: blankAudioToken, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !filtered.0.isEmpty {
            normalized = buildTextFromWordData(words: filtered.0, paragraphs: filtered.1)
        }

        text = normalized
        words = split.0
        wordParagraphs = split.1
        pendingWordStart = -1
        pendingWordEnd = -1

        if dictating, !segment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let stableRunes = max(0, transcriber.stablePrefixRunes())
            let committedWords = splitWords(dictationParts().prefix)
            let segmentWords = splitWords(segment.trimmingCharacters(in: .whitespacesAndNewlines))
            if !segmentWords.isEmpty {
                let segmentPending = wordIndexForRunes(words: segmentWords, stableRunes: stableRunes)
                if segmentPending < segmentWords.count {
                    pendingWordStart = committedWords.count + segmentPending
                    pendingWordEnd = committedWords.count + segmentWords.count - 1
                }
            }
        }

        if words.isEmpty || dictating {
            clearSelection()
        } else {
            let maxIdx = words.count - 1
            if selectedWord < 0 {
                setSelection(maxIdx)
            } else {
                selectedWord = min(selectedWord, maxIdx)
                if selectionStart < 0 || selectionStart > maxIdx { selectionStart = selectedWord }
                if selectionEnd < selectionStart { selectionEnd = selectionStart }
                if selectionEnd > maxIdx { selectionEnd = maxIdx }
                if selectionAnchor < 0 || selectionAnchor > maxIdx { selectionAnchor = selectedWord }
            }
        }
        lastUpdate = Date()
    }

    // Batch recognition comes and goes while the microphone remains active.
    // Present the session state, rather than each batch's service message.
    var startingDictation: Bool {
        dictating && !recordingActive
    }

    var status: String {
        if runningStop { return "Finishing transcription…" }
        if spellChecking { return "Checking spelling…" }
        if startingDictation {
            if serviceMessage == "Starting Qwen3..." { return "Starting Qwen3…" }
            return serviceMessage.hasPrefix("Starting Whisper...") || serviceMessage == "Waiting for Whisper..."
                ? "Starting Whisper…" : "Starting microphone…"
        }
        return dictating ? "Dictation active" : "Dictation paused"
    }

    var statusDetail: String {
        if debugMessage == "Starting Qwen3..." || debugMessage.hasPrefix("Starting Whisper...") || debugMessage == "Waiting for Whisper..." {
            return ""
        }
        switch debugMessage {
        case "", "Ready", "Dictation active", "Dictation stopped", "Transcribing...",
             "Whisper ready", "Starting microphone...", "Stopping dictation...",
             "Preparing spell check...":
            return ""
        default:
            return debugMessage
        }
    }

    var characterCount: Int { text.count }

    var wordCount: Int {
        var count = 0
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: [.byWords, .substringNotRequired]) { _, _, _, _ in
            count += 1
        }
        return count
    }

    func handleTranscription(_ update: TranscriptionUpdate) {
        if update.isRecognition { transcriptionIterations += 1 }
        detectedLanguage = update.language
        serviceMessage = ""
        debugMessage = "Dictation active"
        segment = update.text.trimmingCharacters(in: .whitespacesAndNewlines)
        updateDisplay()
    }

    func adjustContextSeconds(by delta: Int) {
        let value = Self.contextSecondsRange.clamped(contextSeconds + delta)
        guard value != contextSeconds else { return }
        contextSeconds = value
        preferences.set(value, forKey: Self.contextSecondsKey)
        transcriber.setContextSeconds(value)
        Logger.info("contextSeconds=\(value)")
    }

    func startDictation(continuingParagraph: Bool = false, afterSelectedParagraph: Bool = false) {
        Logger.info("startDictation requested")
        guard canStartDictation else { return }
        guard canAcquireMicrophone?() ?? true else {
            debugMessage = "Finish dictation in the other PA3 window first."
            return
        }
        // Both hosts use the same dictionary file, including changes made while
        // this controller was idle in another window.
        vocabulary = Vocabulary(path: Self.vocabularyPath())
        vocabularyWords = vocabulary.allWords()
        transcriber.setVocabulary(vocabularyWords)
        autoMuteAudio = preferences.bool(forKey: Self.autoMuteAudioKey)
        if preferences.object(forKey: Self.contextSecondsKey) != nil {
            contextSeconds = Self.contextSecondsRange.clamped(preferences.integer(forKey: Self.contextSecondsKey))
            transcriber.setContextSeconds(contextSeconds)
        }
        if continuingParagraph || afterSelectedParagraph { clipboardContinuation = nil }
        segmentSeparator = clipboardContinuation?.separator ?? (continuingParagraph ? " " : "\n\n")
        segmentInsertionParagraph = nil
        if continuingParagraph || afterSelectedParagraph,
           wordParagraphs.indices.contains(selectedWord) {
            segmentInsertionParagraph = wordParagraphs[selectedWord] + 1
        }
        guard prepareModels?() ?? true else {
            serviceMessage = "Downloading speech models. Start dictation when the download finishes."
            debugMessage = serviceMessage
            return
        }
        undoHistory.removeAll()
        onDictationWillStart?()
        if editMode { cancelEditMode() }
        segment = ""
        recordingActive = false
        dictating = true
        duckOutput()
        let engine = DictationEngine.selected(in: preferences)
        serviceMessage = "Starting \(engine.name)..."
        debugMessage = serviceMessage
        clearSelection()
        transcriptionGeneration += 1
        let generation = transcriptionGeneration
        transcriber.onRecognitionFailure = { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.transcriptionGeneration == generation else { return }
                self.stopDictation()
                self.debugMessage = "Qwen3 stopped. Retry or switch to Whisper in Settings."
            }
        }
        transcriber.startTranscribeUpdates(engine: engine) { [weak self] value in
            // The service delivers updates on the main queue. Apply the final
            // result before the stop completion already queued behind it.
            MainActor.assumeIsolated {
                guard let self, self.transcriptionGeneration == generation else { return }
                self.handleTranscription(value)
            }
        }
        updateDisplay()
    }

    func stopDictation() {
        Logger.info("stopDictation requested")
        if !dictating { return }
        runningStop = true
        dictating = false
        recordingActive = false
        restoreOutput()
        serviceMessage = ""
        debugMessage = "Stopping dictation..."
        let transcriber = transcriber
        DispatchQueue.global(qos: .userInitiated).async {
            transcriber.stopTranscribe(finish: true)
            DispatchQueue.main.async {
                self.runningStop = false
                self.commitSegment()
                self.updateDisplay()
                if !transcriber.recognitionFailed { self.debugMessage = "Dictation stopped" }
                self.resumeDictationAfterShortcutsIfReady()
            }
        }
    }

    private func toggleDictation() {
        dictating ? stopDictation() : startDictation()
    }

    func restartDictation() {
        guard !showingShortcuts, !runningStop, !documentFinishing else { return }
        transcriptionIterations = 0
        undoHistory.removeAll()
        let wasDictating = dictating
        if wasDictating {
            dictating = false
            serviceMessage = ""
            debugMessage = "Restarting dictation..."
        }
        committed = ""
        segment = ""
        segmentInsertionParagraph = nil
        clipboardContinuation = nil
        transcriptionGeneration += 1
        clearSelection()
        updateDisplay()
        guard wasDictating else {
            startDictation()
            return
        }
        let transcriber = transcriber
        runningStop = true
        DispatchQueue.global(qos: .userInitiated).async {
            transcriber.stopTranscribe()
            DispatchQueue.main.async {
                self.runningStop = false
                if !self.documentFinishing { self.startDictation() }
            }
        }
    }

    private func startNewParagraph() {
        if finishQwenBeforeEditing({ $0.startDictation(afterSelectedParagraph: true) }) { return }
        guard !showingShortcuts, !runningStop, !documentFinishing else { return }
        if dictating {
            dictating = false
            serviceMessage = ""
            debugMessage = "Starting new paragraph..."
            commitSegment()
            updateDisplay()
            let transcriber = transcriber
            runningStop = true
            DispatchQueue.global(qos: .userInitiated).async {
                transcriber.stopTranscribe()
                DispatchQueue.main.async {
                    self.runningStop = false
                    if !self.documentFinishing { self.startDictation(afterSelectedParagraph: true) }
                }
            }
            return
        }
        startDictation(afterSelectedParagraph: true)
    }

    private func insertClipboard(separateParagraph: Bool, captured: String? = nil) {
        guard !runningStop else { return }
        let clipboard = captured ?? NSPasteboard.general.string(forType: .string) ?? ""
        let normalized = joinParagraphWords(splitWords(clipboard))
        guard !normalized.isEmpty else { return }
        if finishQwenBeforeEditing({ controller in
            controller.insertClipboard(separateParagraph: separateParagraph, captured: clipboard)
            controller.startDictation()
        }) { return }
        let before = editSnapshot()
        let wasDictating = dictating
        let selectedInsertion = words.indices.contains(selectedWord) ? max(selectedWord, selectionEnd) + 1 : words.count
        // Invalidate queued updates from the old audio before fixing the paste in place.
        transcriptionGeneration += 1
        let liveEnd = splitWords(dictationParts().prefix).count + splitWords(segment).count
        dictating = false
        commitSegment()
        let (existingWords, paragraphs) = splitWordsAndParagraphs(committed)
        var insertion = wasDictating ? liveEnd : selectedInsertion
        insertion = min(insertion, existingWords.count)
        let isSentence = !separateParagraph && clipboardPasteIsSentence(normalized)
        if isSentence, insertion > 0,
           let sentence = sentenceWordRange(words: existingWords, paragraphs: paragraphs, containing: insertion - 1) {
            insertion = sentence.upperBound + 1
        }
        if separateParagraph, insertion > 0 {
            let paragraph = paragraphs[insertion - 1]
            while insertion < paragraphs.count && paragraphs[insertion] == paragraph { insertion += 1 }
        }
        var prefix = buildTextFromWordData(words: Array(existingWords.prefix(insertion)), paragraphs: Array(paragraphs.prefix(insertion)))
        if !separateParagraph {
            prefix = isSentence ? clipboardSentencePrefix(prefix) : clipboardFragmentPrefix(prefix)
        }
        var suffix = buildTextFromWordData(words: Array(existingWords.dropFirst(insertion)), paragraphs: Array(paragraphs.dropFirst(insertion)))
        let separator = separateParagraph ? "\n\n" : " "
        let suffixSeparator = separateParagraph || (insertion > 0 && insertion < paragraphs.count && paragraphs[insertion - 1] != paragraphs[insertion]) ? "\n\n" : " "
        if !separateParagraph && !isSentence && suffixSeparator == " " {
            suffix = clipboardContinuationText(suffix)
        }
        let pastedPrefix = [prefix, normalized].filter { !$0.isEmpty }.joined(separator: separator)
        let continuationWord = splitWords(pastedPrefix).count
        committed = [pastedPrefix, suffix].filter { !$0.isEmpty }.joined(separator: suffixSeparator)
        segment = ""
        clipboardContinuation = ClipboardContinuation(word: continuationWord,
                                                     separator: separator, suffixSeparator: suffixSeparator,
                                                     joinsSentence: !separateParagraph && !isSentence)
        segmentSeparator = separator
        updateDisplay()
        setSelection(continuationWord - 1)
        recordEdit(before, preserveClipboardContinuation: true)
        guard wasDictating else { return }
        runningStop = true
        recordingActive = false
        serviceMessage = ""
        debugMessage = "Inserting clipboard..."
        let generation = transcriptionGeneration
        let transcriber = transcriber
        DispatchQueue.global(qos: .userInitiated).async {
            transcriber.stopTranscribe()
            DispatchQueue.main.async {
                self.runningStop = false
                guard self.transcriptionGeneration == generation else { return }
                self.startDictation()
            }
        }
    }

    private func startTranscriptSpellCheck() {
        if finishQwenBeforeEditing({ $0.startTranscriptSpellCheck() }) { return }
        if spellChecking { return }
        let wasDictating = dictating
        if wasDictating {
            dictating = false
            restoreOutput()
            serviceMessage = ""
            debugMessage = "Preparing spell check..."
        }
        commitSegment()
        let input = committed.trimmingCharacters(in: .whitespacesAndNewlines)
        if input.isEmpty { return }
        spellChecking = true
        let transcriber = transcriber
        DispatchQueue.global(qos: .userInitiated).async {
            if wasDictating {
                transcriber.stopTranscribe()
            }
            let result = Result { try OllamaClient().spellCheckTranscript(input) }
            DispatchQueue.main.async {
                self.spellChecking = false
                switch result {
                case .success(let output):
                    if self.committed.trimmingCharacters(in: .whitespacesAndNewlines) == input {
                        let before = self.editSnapshot()
                        defer { self.recordEdit(before) }
                        self.committed = output.trimmingCharacters(in: .whitespacesAndNewlines)
                        self.segment = ""
                        self.updateDisplay()
                    }
                case .failure(let error):
                    Logger.warn("transcript spell check failed: \(error)")
                }
            }
        }
    }

    private func addSelectedWordToVocabulary() {
        guard selectedWord >= 0, selectedWord < words.count else { return }
        let word = words[selectedWord].trimmingCharacters(in: .whitespacesAndNewlines)
        if word.isEmpty || word.caseInsensitiveCompare(blankAudioToken) == .orderedSame {
            return
        }
        let result = vocabulary.add(word)
        if result.added {
            vocabularyWords = vocabulary.allWords()
            transcriber.setVocabulary(vocabulary.allWords())
            showVocabularyNotice("Added \"\(result.normalized)\"")
        } else if !result.normalized.isEmpty {
            debugMessage = "\"\(result.normalized)\" is already in dictionary"
        }
    }

    private func showVocabularyNotice(_ message: String) {
        vocabularyNotice = message
        debugMessage = message
        let expected = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            if self.vocabularyNotice == expected {
                self.vocabularyNotice = ""
            }
        }
    }

    private func commitSegment() {
        if segmentInsertionParagraph != nil || clipboardContinuation != nil {
            let prefixWords = splitWords(dictationParts().prefix).count
            let segmentWords = splitWords(segment).count
            setSelection(max(0, prefixWords + segmentWords - 1))
        }
        committed = combineText()
        segment = ""
        segmentInsertionParagraph = nil
        clipboardContinuation = nil
    }

    private func clearSelection() {
        selectedWord = -1
        selectionStart = -1
        selectionEnd = -1
        selectionAnchor = -1
    }

    private func setSelection(_ idx: Int) {
        if words.isEmpty {
            clearSelection()
            return
        }
        let clamped = max(0, min(idx, words.count - 1))
        selectedWord = clamped
        selectionStart = clamped
        selectionEnd = clamped
        selectionAnchor = clamped
    }

    private func moveSelectionHorizontal(_ direction: Int, extend: Bool) {
        let paragraph = words.indices.filter { wordParagraphs.indices.contains($0) &&
            wordParagraphs.indices.contains(selectedWord) && wordParagraphs[$0] == wordParagraphs[selectedWord] }
            .map { words[$0] }.joined(separator: " ")
        let rtl = TranscriptLayout.writingDirection(for: paragraph, language: detectedLanguage) == .rightToLeft
        if let current = wordFrames[selectedWord] {
            let candidates = wordFrames.filter { index, frame in
                words.indices.contains(index) && abs(frame.midY - current.midY) < 4 &&
                    (direction < 0 ? frame.midX < current.midX : frame.midX > current.midX)
            }
            if let next = candidates.min(by: { abs($0.value.midX - current.midX) < abs($1.value.midX - current.midX) })?.key {
                moveSelection(next - selectedWord, extend: extend)
                return
            }
            let down = rtl ? direction < 0 : direction > 0
            let otherRows = wordFrames.filter { index, frame in
                words.indices.contains(index) && (down ? frame.midY > current.midY + 4 : frame.midY < current.midY - 4)
            }
            if let distance = otherRows.values.map({ abs($0.midY - current.midY) }).min() {
                let row = otherRows.filter { abs(abs($0.value.midY - current.midY) - distance) < 4 }
                if let next = row.min(by: { direction < 0 ? $0.value.midX > $1.value.midX : $0.value.midX < $1.value.midX })?.key {
                    moveSelection(next - selectedWord, extend: extend)
                }
            }
            return
        }
        moveSelection(rtl ? -direction : direction, extend: extend)
    }

    private func moveSelection(_ delta: Int, extend: Bool) {
        if words.isEmpty {
            clearSelection()
            return
        }
        if selectedWord < 0 {
            setSelection(delta >= 0 ? 0 : words.count - 1)
            return
        }
        if !extend {
            setSelection(max(0, min(words.count - 1, selectedWord + delta)))
            return
        }
        if selectionAnchor < 0 { selectionAnchor = selectedWord }
        let next = max(0, min(words.count - 1, selectedWord + delta))
        selectedWord = next
        selectionStart = min(next, selectionAnchor)
        selectionEnd = max(next, selectionAnchor)
    }

    private func moveSelectionVertical(_ direction: Int, extend: Bool) {
        if moveSelectionUsingRenderedFrames(direction: direction, extend: extend) {
            return
        }
        let columns = layoutColumns(maxWidth: transcriptColumnLimit)
        guard selectedWord >= 0, selectedWord < columns.count else {
            setSelection(direction > 0 ? 0 : words.count - 1)
            return
        }
        let current = columns[selectedWord]
        var best: Int?
        var bestDistance = Int.max
        for (idx, candidate) in columns.enumerated() where direction < 0 ? candidate.line < current.line : candidate.line > current.line {
            let lineDistance = abs(candidate.line - current.line)
            let colDistance = abs(candidate.column - current.column)
            let score = lineDistance * 10_000 + colDistance
            if score < bestDistance {
                bestDistance = score
                best = idx
            }
        }
        if let best {
            if extend {
                if selectionAnchor < 0 { selectionAnchor = selectedWord }
                selectedWord = best
                selectionStart = min(best, selectionAnchor)
                selectionEnd = max(best, selectionAnchor)
            } else {
                setSelection(best)
            }
        }
    }

    private func moveSelectionUsingRenderedFrames(direction: Int, extend: Bool) -> Bool {
        guard selectedWord >= 0,
              let current = wordFrames[selectedWord],
              !wordFrames.isEmpty else {
            return false
        }
        let verticalTolerance: CGFloat = 4
        let candidates = wordFrames.filter { index, frame in
            index >= 0 && index < words.count &&
                (direction < 0 ? frame.midY < current.midY - verticalTolerance : frame.midY > current.midY + verticalTolerance)
        }
        guard !candidates.isEmpty else {
            return false
        }

        let nearestYDistance = candidates.values
            .map { abs($0.midY - current.midY) }
            .min() ?? 0
        let sameVisualRowTolerance: CGFloat = 6
        let nearestRow = candidates.filter { _, frame in
            abs(abs(frame.midY - current.midY) - nearestYDistance) <= sameVisualRowTolerance
        }

        let currentX = current.midX
        let best = nearestRow.min { lhs, rhs in
            let leftDistance = abs(lhs.value.midX - currentX)
            let rightDistance = abs(rhs.value.midX - currentX)
            if leftDistance == rightDistance {
                return lhs.key < rhs.key
            }
            return leftDistance < rightDistance
        }
        guard let best else {
            return false
        }
        if extend {
            if selectionAnchor < 0 { selectionAnchor = selectedWord }
            selectedWord = best.key
            selectionStart = min(best.key, selectionAnchor)
            selectionEnd = max(best.key, selectionAnchor)
        } else {
            setSelection(best.key)
        }
        return true
    }

    private func layoutColumns(maxWidth: Int) -> [(line: Int, column: Int)] {
        var result = Array(repeating: (line: 0, column: 0), count: words.count)
        var line = 0
        var column = 0
        for (index, word) in words.enumerated() {
            if index > 0, index < wordParagraphs.count, wordParagraphs[index] != wordParagraphs[index - 1] {
                line += 2
                column = 0
            }
            let needsSpace = column > 0 && hasAlphanumeric(word)
            let width = word.count + (needsSpace ? 1 : 0)
            if column > 0 && column + width > maxWidth {
                line += 1
                column = 0
            }
            if column > 0 && needsSpace {
                column += 1
            }
            result[index] = (line, column)
            column += word.count
        }
        return result
    }

    private func cycleCurrentWordCapitalization() {
        let before = editSnapshot()
        defer { recordEdit(before) }
        guard words.indices.contains(selectedWord) else { return }
        let replacement = nextWordCapitalization(words[selectedWord])
        guard replacement != words[selectedWord] else { return }
        words[selectedWord] = replacement
        committed = buildTextFromWordData(words: words, paragraphs: wordParagraphs)
        segment = ""
        updateDisplay()
    }

    private func editSnapshot() -> EditSnapshot {
        EditSnapshot(text: text, selectedWord: selectedWord, selectionStart: selectionStart,
                     selectionEnd: selectionEnd, selectionAnchor: selectionAnchor,
                     lastReplace: lastReplace, lastReplaceSet: lastReplaceSet,
                     lastReplaceSource: lastReplaceSource, clipboardContinuation: clipboardContinuation)
    }

    private func recordEdit(_ before: EditSnapshot, preserveClipboardContinuation: Bool = false) {
        guard before.text != text, !dictating, !runningStop else { return }
        if !preserveClipboardContinuation { clipboardContinuation = nil }
        undoHistory.append((before, text))
        if undoHistory.count > 100 { undoHistory.removeFirst() }
        objectWillChange.send()
    }

    private func undoLastEdit() {
        guard !runningStop, let undo = undoHistory.last else { return }
        guard text == undo.after else {
            undoHistory.removeAll()
            return
        }
        undoHistory.removeLast()
        committed = undo.before.text
        segment = ""
        selectedWord = undo.before.selectedWord
        selectionStart = undo.before.selectionStart
        selectionEnd = undo.before.selectionEnd
        selectionAnchor = undo.before.selectionAnchor
        lastReplace = undo.before.lastReplace
        lastReplaceSet = undo.before.lastReplaceSet
        lastReplaceSource = undo.before.lastReplaceSource
        clipboardContinuation = undo.before.clipboardContinuation
        segmentSeparator = clipboardContinuation?.separator ?? "\n\n"
        updateDisplay()
    }

    private func deleteToSentenceEnd() {
        guard !runningStop, !words.isEmpty else { return }
        let start = words.indices.contains(selectedWord) ? selectedWord : validSelectionStart()
        guard let sentence = sentenceWordRange(words: words, paragraphs: wordParagraphs, containing: start) else {
            Logger.error("Could not find the sentence containing the selected word")
            return
        }
        var end = sentence.upperBound
        if start > sentence.lowerBound {
            var punctuationStart = end + 1
            while punctuationStart > sentence.lowerBound &&
                  words[punctuationStart - 1].unicodeScalars.allSatisfy({ CharacterSet.punctuationCharacters.contains($0) }) {
                punctuationStart -= 1
            }
            if punctuationStart <= end {
                let punctuation = words[punctuationStart...end].joined()
                if punctuation.contains(where: { ".!?…。！？؟".contains($0) }) {
                    end = punctuationStart - 1
                }
            }
        }
        guard end >= start else { return }
        deleteSelection(range: start...end)
    }

    private func deleteSelection(range: ClosedRange<Int>? = nil) {
        let before = editSnapshot()
        defer { recordEdit(before) }
        if words.isEmpty {
            clearSelection()
            committed = ""
            segment = ""
            updateDisplay()
            return
        }
        let start = range?.lowerBound ?? validSelectionStart()
        let end = range?.upperBound ?? validSelectionEnd(start)
        var newWords = Array(words[..<start])
        if end + 1 < words.count {
            newWords += words[(end + 1)...]
        }
        var newParagraphs: [Int] = []
        if wordParagraphs.count == words.count {
            newParagraphs = Array(wordParagraphs[..<start])
            if end + 1 < wordParagraphs.count {
                newParagraphs += wordParagraphs[(end + 1)...]
            }
        } else {
            newParagraphs = Array(repeating: 0, count: newWords.count)
        }
        let cleaned = cleanupDeletion(words: newWords, paragraphs: newParagraphs, at: start,
                                      deletedParagraph: wordParagraphs.count == words.count ? wordParagraphs[end] : 0)
        words = cleaned.words
        wordParagraphs = cleaned.paragraphs
        committed = buildTextFromWordData(words: words, paragraphs: wordParagraphs)
        segment = ""
        if words.isEmpty {
            clearSelection()
        } else {
            setSelection(min(start, words.count - 1))
        }
        updateDisplay()
    }

    private func startEditMode(_ action: EditAction) {
        if editMode || dictating { return }
        if words.isEmpty, action == .replace || action == .replaceAll { return }
        if words.isEmpty {
            selectionStart = 0
            selectionEnd = -1
        } else if selectionStart < 0 || selectionStart >= words.count {
            setSelection(max(0, min(selectedWord, words.count - 1)))
        }
        editAction = action
        if action == .replace || action == .replaceAll {
            let start = validSelectionStart()
            let end = validSelectionEnd(start)
            editText = words[start...end].joined(separator: " ")
            editSelectAll = true
        } else {
            editText = ""
            editSelectAll = false
        }
        editMode = true
    }

    private func cancelEditMode() {
        editMode = false
        editText = ""
        editSelectAll = false
        editAction = .replace
    }

    private func handleEditKey(_ event: KeyEvent) {
        switch event.key {
        case .enter:
            if editAction == .replaceAll {
                commitEditModeReplaceAll()
            } else {
                commitEditMode()
            }
        case .escape:
            cancelEditMode()
        case .backspace:
            if event.option {
                editText = editText.trimmingCharacters(in: .whitespaces)
                if let idx = editText.lastIndex(where: { $0.isWhitespace }) {
                    editText = String(editText[..<idx]).trimmingCharacters(in: .whitespaces)
                } else {
                    editText = ""
                }
            } else if !editText.isEmpty {
                editText.removeLast()
            }
        case .delete:
            break
        case .character:
            if let first = event.characters.first, first.isNewline == false, first.unicodeScalars.first?.value ?? 0 >= 32 {
                if editSelectAll {
                    editText = ""
                    editSelectAll = false
                }
                editText.append(first)
            }
        default:
            break
        }
    }

    private func commitEditMode() {
        let replacementWords = splitWords(editText.trimmingCharacters(in: .whitespacesAndNewlines))
        let oldCount = words.count
        switch editAction {
        case .insertBefore, .insertAfter:
            let before = editSnapshot()
            defer { recordEdit(before) }
            if replacementWords.isEmpty {
                cancelEditMode()
                return
            }
            let insertPos: Int
            if oldCount == 0 {
                insertPos = 0
            } else if editAction == .insertBefore {
                insertPos = max(0, min(selectionStart, oldCount))
            } else {
                insertPos = max(0, min(selectionEnd + 1, oldCount))
            }
            let para = paragraphForInsert(insertPos, action: editAction)
            words = Array(words[..<insertPos]) + replacementWords + Array(words[insertPos...])
            wordParagraphs = normalizeParagraphs(Array(wordParagraphs.prefix(insertPos)) + Array(repeating: para, count: replacementWords.count) + Array(wordParagraphs.dropFirst(insertPos)))
            committed = buildTextFromWordData(words: words, paragraphs: wordParagraphs)
            segment = ""
            cancelEditMode()
            selectionStart = insertPos
            selectionEnd = insertPos + replacementWords.count - 1
            selectionAnchor = selectionStart
            selectedWord = selectionEnd
            updateDisplay()
        case .replace:
            replaceSelection(with: replacementWords, remember: true)
        case .replaceAll:
            commitEditModeReplaceAll()
        }
    }

    private func commitEditModeReplaceAll() {
        let before = editSnapshot()
        defer { recordEdit(before) }
        guard !words.isEmpty else {
            cancelEditMode()
            return
        }
        let start = validSelectionStart()
        let end = validSelectionEnd(start)
        let pattern = words[start...end].joined(separator: " ")
        let replacement = editText.trimmingCharacters(in: .whitespacesAndNewlines)
        rememberReplacement(from: start...end, replacement: splitWords(replacement))
        committed = committed.replacingOccurrences(of: pattern, with: replacement)
        segment = ""
        let split = splitWordsAndParagraphs(committed)
        words = split.0
        wordParagraphs = split.1
        cancelEditMode()
        clearSelection()
        updateDisplay()
    }

    private func replaceSelection(with replacementWords: [String], remember: Bool) {
        let before = editSnapshot()
        defer { recordEdit(before) }
        guard !words.isEmpty else {
            cancelEditMode()
            return
        }
        let start = validSelectionStart()
        let end = validSelectionEnd(start)
        if remember {
            rememberReplacement(from: start...end, replacement: replacementWords)
        }
        let para = paragraphForReplacement(start)
        words = Array(words[..<start]) + replacementWords + (end + 1 < words.count ? Array(words[(end + 1)...]) : [])
        wordParagraphs = normalizeParagraphs(Array(wordParagraphs.prefix(start)) + Array(repeating: para, count: replacementWords.count) + (end + 1 < wordParagraphs.count ? Array(wordParagraphs[(end + 1)...]) : []))
        committed = buildTextFromWordData(words: words, paragraphs: wordParagraphs)
        segment = ""
        cancelEditMode()
        if replacementWords.isEmpty {
            if words.isEmpty { clearSelection() } else { setSelection(min(start, words.count - 1)) }
        } else {
            selectionStart = min(start, words.count - 1)
            selectionEnd = min(selectionStart + replacementWords.count - 1, words.count - 1)
            selectedWord = selectionEnd
            selectionAnchor = selectionStart
        }
        updateDisplay()
    }

    private func applyLastReplace() {
        if dictating || !lastReplaceSet { return }
        replaceSelection(with: splitWords(lastReplace), remember: false)
    }

    private func rememberReplacement(from range: ClosedRange<Int>, replacement: [String]) {
        lastReplaceSource = ReplacementSource(
            words: Array(words[range]),
            paragraphs: normalizeParagraphs(Array(wordParagraphs[range])))
        lastReplace = joinParagraphWords(replacement)
        lastReplaceSet = true
    }

    private func applyLastReplaceToAll() {
        guard !dictating, lastReplaceSet, let source = lastReplaceSource,
              !source.words.isEmpty, wordParagraphs.count == words.count else { return }
        let before = editSnapshot()
        defer { recordEdit(before) }
        let replacement = splitWords(lastReplace)
        var matches: [Range<Int>] = []
        var index = 0
        // Find non-overlapping whole-token matches in the original transcript.
        // Inserted replacement text is never searched again during this edit.
        while index + source.words.count <= words.count {
            let range = index..<(index + source.words.count)
            if Array(words[range]) == source.words &&
                normalizeParagraphs(Array(wordParagraphs[range])) == source.paragraphs {
                matches.append(range)
                index = range.upperBound
            } else {
                index += 1
            }
        }
        guard !matches.isEmpty else { return }
        for range in matches.reversed() {
            let paragraph = wordParagraphs[range.lowerBound]
            words.replaceSubrange(range, with: replacement)
            wordParagraphs.replaceSubrange(range, with: Array(repeating: paragraph, count: replacement.count))
            func adjusted(_ index: Int) -> Int {
                if index >= range.upperBound { return index + replacement.count - range.count }
                if index >= range.lowerBound {
                    return range.lowerBound + min(index - range.lowerBound, max(0, replacement.count - 1))
                }
                return index
            }
            selectedWord = adjusted(selectedWord)
            selectionStart = adjusted(selectionStart)
            selectionEnd = adjusted(selectionEnd)
            selectionAnchor = adjusted(selectionAnchor)
        }
        wordParagraphs = normalizeParagraphs(wordParagraphs)
        committed = buildTextFromWordData(words: words, paragraphs: wordParagraphs)
        segment = ""
        updateDisplay()
    }

    private func joinNextParagraph() {
        let before = editSnapshot()
        defer { recordEdit(before) }
        guard !words.isEmpty, wordParagraphs.count == words.count else { return }
        let idx = max(0, min(selectedWord, words.count - 1))
        let current = wordParagraphs[idx]
        let next = current + 1
        if !wordParagraphs.contains(next) { return }
        for i in wordParagraphs.indices {
            if wordParagraphs[i] == next { wordParagraphs[i] = current }
            else if wordParagraphs[i] > next { wordParagraphs[i] -= 1 }
        }
        wordParagraphs = normalizeParagraphs(wordParagraphs)
        committed = buildTextFromWordData(words: words, paragraphs: wordParagraphs)
        updateDisplay()
        setSelection(min(idx, words.count - 1))
    }

    private func splitCurrentParagraph() {
        let before = editSnapshot()
        defer { recordEdit(before) }
        guard !words.isEmpty, wordParagraphs.count == words.count else { return }
        let idx = max(0, min(selectedWord, words.count - 1))
        let current = wordParagraphs[idx]
        var hasTail = false
        for i in (idx + 1)..<wordParagraphs.count {
            if wordParagraphs[i] == current {
                hasTail = true
                break
            }
            if wordParagraphs[i] > current { break }
        }
        if !hasTail { return }
        for i in wordParagraphs.indices {
            if wordParagraphs[i] == current && i > idx { wordParagraphs[i] = current + 1 }
            else if wordParagraphs[i] > current { wordParagraphs[i] += 1 }
        }
        wordParagraphs = normalizeParagraphs(wordParagraphs)
        committed = buildTextFromWordData(words: words, paragraphs: wordParagraphs)
        updateDisplay()
        setSelection(idx)
    }

    private func validSelectionStart() -> Int {
        if selectionStart >= 0, selectionStart < words.count {
            return selectionStart
        }
        return max(0, min(selectedWord, max(0, words.count - 1)))
    }

    private func validSelectionEnd(_ start: Int) -> Int {
        if selectionEnd >= start, selectionEnd < words.count {
            return selectionEnd
        }
        return start
    }

    private func paragraphForInsert(_ insertPos: Int, action: EditAction) -> Int {
        if wordParagraphs.isEmpty { return 0 }
        if action == .insertBefore {
            return insertPos < wordParagraphs.count ? wordParagraphs[insertPos] : wordParagraphs.last ?? 0
        }
        if insertPos <= 0 { return wordParagraphs[0] }
        return wordParagraphs[min(insertPos - 1, wordParagraphs.count - 1)]
    }

    private func paragraphForReplacement(_ start: Int) -> Int {
        if wordParagraphs.isEmpty { return 0 }
        return wordParagraphs[min(start, wordParagraphs.count - 1)]
    }
}
