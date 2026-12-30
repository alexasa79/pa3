import AppKit
import SwiftUI

enum TaskEditorMode: String {
    case normal = "NORMAL", insert = "INSERT", dictation = "DICTATION"
    case visual = "VISUAL", visualLine = "VISUAL LINE"

    var isVisual: Bool { self == .visual || self == .visualLine }
}

struct TaskEditorView: NSViewRepresentable {
    @ObservedObject var model: TaskManagerModel

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.automaticallyAdjustsContentInsets = false
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let editor = TaskModalTextView(frame: scroll.contentView.bounds)
        editor.isRichText = false
        editor.font = .monospacedSystemFont(ofSize: 16, weight: .regular)
        editor.textColor = PaperTheme.ink
        editor.backgroundColor = PaperTheme.canvas
        editor.insertionPointColor = .clear
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isContinuousSpellCheckingEnabled = model.kind == .notes
        editor.allowsUndo = true
        editor.usesFindBar = true
        editor.isIncrementalSearchingEnabled = true
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.minSize = .zero
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.containerSize = NSSize(width: scroll.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        editor.onChange = { [weak model] text in model?.edit(text) }
        editor.onMode = { [weak model] mode in model?.changeEditorMode(mode) }
        editor.onDictation = { [weak model] in model?.beginDictation() }
        editor.onSave = { [weak model] in Task { await model?.flush() } }
        editor.expandsDueFormulas = model.kind.supportsTaskMetadata
        editor.highlightTaskTags = model.kind.supportsTaskMetadata
        editor.setAccessibilityLabel(model.kind == .tasks ? "Task description" : "Note")
        scroll.documentView = editor
        model.editor = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? TaskModalTextView else { return }
        let desiredMode = model.editorMode
        let changed = model.editorMode != .dictation && editor.display(documentID: model.selectedTaskID, body: model.draft)
        editor.isEditable = model.selectedTaskID != nil && !model.busy && model.editorMode != .dictation
        editor.isSelectable = model.selectedTaskID != nil
        if desiredMode != .dictation, editor.mode != desiredMode { editor.setMode(desiredMode, notify: false) }
        if changed, desiredMode == .insert {
            let end = (editor.string as NSString).length
            editor.setSelectedRange(NSRange(location: end, length: 0))
        }
    }
}

/// Veda-style commands on native text storage. Native insertion preserves IME,
/// composed Unicode characters, exact whitespace, and bidirectional layout.
@MainActor
final class TaskModalTextView: NSTextView {
    private static let leaderKey = " "

    private enum RepeatableEdit {
        enum Motion { case line, word, partialWord, lineEnd, characterLeft, characterRight, selection }
        enum InsertKind { case beforeCursor, afterCursor, lineStart, lineEnd, openBelow, openAbove }

        case delete(motion: Motion, count: Int)
        case change(motion: Motion, count: Int, insertedText: String)
        case insert(kind: InsertKind, insertedText: String)
        case deleteChar(count: Int)
        case paste(after: Bool, count: Int)
        case join(count: Int)
        case indent(increase: Bool, count: Int, levels: Int = 1)
    }

    private struct InsertCapture {
        enum Trigger {
            case insert(RepeatableEdit.InsertKind)
            case change(motion: RepeatableEdit.Motion, count: Int)
        }
        let trigger: Trigger
        let prefix: String
        let suffix: String
    }

    let textGrid = TaskTextGrid()
    private(set) var mode: TaskEditorMode = .normal
    // AppKit stores an ordered range. Keep both inclusive endpoints for reversals.
    private var visualAnchor = 0
    private var visualHead = 0
    private var visualColumn: Int?
    private var editingVisualSelection = false
    private var documentID: String?
    private var pending = ""
    private var pendingCount = 1
    private var countText = ""
    private var yankHighlight: NSRange?
    private var yankExpiry: Task<Void, Never>?
    private var lastEdit: RepeatableEdit?
    private var insertCapture: InsertCapture?
    private var isReplayingRepeat = false
    private var histories: [String: UndoManager] = [:]
    private var documentTexts: [String: String] = [:]
    private var groupedInsertion = false
    private var lastReflow: (cursor: Int, rulerIndex: Int)?
    private var ignoredSpellingsByDocument: [String: [String]] = [:]
    var onChange: ((String) -> Void)?
    var onMode: ((TaskEditorMode) -> Void)?
    var onDictation: (() -> Void)?
    var onSave: (() -> Void)?
    var expandsDueFormulas = true
    var highlightTaskTags = true
    override var undoManager: UndoManager? { documentID.flatMap { histories[$0] } }

    @discardableResult
    func display(documentID id: String?, body: String) -> Bool {
        guard id != documentID || body != string else { return false }
        lastReflow = nil
        let switching = id != documentID
        if switching, isContinuousSpellCheckingEnabled {
            let checker = NSSpellChecker.shared
            if let documentID {
                ignoredSpellingsByDocument[documentID] = checker.ignoredWords(inSpellDocumentWithTag: spellCheckerDocumentTag)
            }
            checker.setIgnoredWords(id.flatMap { ignoredSpellingsByDocument[$0] } ?? [],
                                    inSpellDocumentWithTag: spellCheckerDocumentTag)
        }
        if let documentID { documentTexts[documentID] = string }
        // Rendering a document must not publish a mode change back into SwiftUI.
        // The model supplies the mode separately in updateNSView.
        setMode(.normal, notify: false)
        documentID = id
        if let id, histories[id] == nil {
            let history = UndoManager()
            history.groupsByEvent = false
            history.levelsOfUndo = 100
            histories[id] = history
        }
        // A cloud replacement invalidates older undo offsets. Dictation previews
        // are instead consolidated into one undoable edit by finishDictation.
        undoManager?.disableUndoRegistration()
        string = body
        undoManager?.enableUndoRegistration()
        applySubjectStyle()
        if !switching || id.flatMap({ documentTexts[$0] }) != body { undoManager?.removeAllActions() }
        if let id { documentTexts[id] = body }
        setSelectedRange(NSRange(location: 0, length: 0))
        return true
    }

    func setMode(_ next: TaskEditorMode, notify: Bool = true) {
        clearYankHighlight()
        if next.isVisual && !mode.isVisual {
            if mode == .insert {
                if expandsDueFormulas { expandDueDateFormulas() }
                finishInsertCapture()
            } else {
                clampNormalCursor()
            }
            visualAnchor = selectedRange().location
            visualHead = visualAnchor
            visualColumn = nil
        } else if mode.isVisual && !next.isVisual {
            setSelectedRange(NSRange(location: min(visualHead, string.utf16.count), length: 0))
        }
        let changed = mode != next
        if groupedInsertion {
            undoManager?.endUndoGrouping()
            groupedInsertion = false
        }
        breakUndoCoalescing()
        mode = next
        if next != .insert { insertCapture = nil }
        insertionPointColor = next == .insert ? PaperTheme.ink : .clear
        cancelPendingCommand()
        if next.isVisual { updateVisualSelection() }
        if next == .insert, undoManager != nil {
            undoManager?.beginUndoGrouping()
            groupedInsertion = true
        }
        if notify, changed { onMode?(next) }
        updateInsertionPointStateAndRestartTimer(true)
        needsDisplay = true
    }

    func finishDictation(original: String, body: String, cursorLocation: Int) {
        // The model disables typing while draining dictation. AppKit otherwise
        // rejects the undoable replacement and a later refresh resets the caret.
        let editable = isEditable
        isEditable = true
        defer { isEditable = editable }
        undoManager?.disableUndoRegistration()
        string = original
        undoManager?.enableUndoRegistration()
        setMode(.normal)
        if body != original { replace(NSRange(location: 0, length: (original as NSString).length), with: body) }
        applySubjectStyle()
        let location = min(max(0, cursorLocation), (string as NSString).length)
        setSelectedRange(NSRange(location: location, length: 0))
        scrollRangeToVisible(selectedRange())
    }

    override func didChangeText() {
        super.didChangeText()
        if mode.isVisual && !editingVisualSelection { endVisualKeepingSelection() }
        applySubjectStyle()
        needsDisplay = true
        if let documentID { documentTexts[documentID] = string }
        onChange?(string)
    }

    override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
        clearYankHighlight()
        beginInsertionUndoGroupIfNeeded()
        return super.shouldChangeText(in: affectedCharRange, replacementString: replacementString)
    }

    private func beginInsertionUndoGroupIfNeeded() {
        if mode == .insert, !groupedInsertion, undoManager?.groupingLevel == 0 {
            undoManager?.beginUndoGrouping()
            groupedInsertion = true
        }
    }

    /// Presentation only: task/note contents and clipboard operations remain plain text.
    private func applySubjectStyle() {
        TaskMarkdownHighlighter.apply(to: self, textGrid: textGrid, highlightTaskTags: highlightTaskTags)
    }

    override var shouldDrawInsertionPoint: Bool {
        mode == .insert && super.shouldDrawInsertionPoint
    }

    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        if mode == .insert { super.drawInsertionPoint(in: rect, color: color, turnedOn: flag) }
    }

    /// Draw with the text rather than AppKit's blinking insertion indicator,
    /// whose modern implementation can bypass drawInsertionPoint entirely.
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        drawLineNumbers(in: dirtyRect)
        if let rect = normalCursorRect {
            (textColor ?? PaperTheme.ink).withAlphaComponent(0.45).setFill()
            rect.fill()
        }
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        // A final empty line has no glyph to carry a temporary background.
        if yankHighlight?.length == 0, let layout = layoutManager, let container = textContainer,
           layout.extraLineFragmentTextContainer === container {
            let cell = NSRect(x: textContainerOrigin.x + textGrid.textStartX,
                              y: textContainerOrigin.y + layout.extraLineFragmentRect.minY,
                              width: textGrid.cellWidth, height: textGrid.rowHeight)
            PaperTheme.selection.setFill()
            cell.intersection(rect).fill()
        }
        PaperTheme.muted.withAlphaComponent(0.25).setFill()
        let origin = textContainerOrigin.x + textGrid.textStartX
        for column in TaskParagraphReflow.rulers {
            let x = floor(origin + CGFloat(column) * textGrid.cellWidth)
            let guide = NSRect(x: x, y: rect.minY, width: 1, height: rect.height)
            guide.intersection(rect).fill()
        }
    }

    var normalCursorRect: NSRect? {
        guard mode.isVisual || (mode == .normal && selectedRange().length == 0), isEditable, !hasMarkedText(),
              let window, window.firstResponder === self,
              (window as? TaskNavigationWindow)?.hasTaskKeyboardFocus ?? window.isKeyWindow else { return nil }
        let source = string as NSString
        let location = min(mode.isVisual ? visualHead : selectedRange().location, source.length)
        let caret = firstRect(forCharacterRange: NSRange(location: location, length: 0), actualRange: nil)
        var rect = convert(window.convertFromScreen(caret), from: nil)
        guard rect.height > 0 else { return nil }
        let cursorFont = font ?? .monospacedSystemFont(ofSize: 16, weight: .regular)
        rect.size.width = ("M" as NSString).size(withAttributes: [.font: cursorFont]).width
        if location < source.length {
            let character = source.rangeOfComposedCharacterSequence(at: location)
            if source.substring(with: character).rangeOfCharacter(from: .whitespacesAndNewlines) == nil {
                let glyph = firstRect(forCharacterRange: character, actualRange: nil)
                if glyph.width > 0 {
                    rect.origin.x = convert(window.convertFromScreen(glyph), from: nil).minX
                    rect.size.width = glyph.width
                }
            }
        }
        return rect
    }

    override func mouseDown(with event: NSEvent) {
        if mode.isVisual { setMode(.normal) }
        super.mouseDown(with: event)
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        needsDisplay = true
    }

    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        needsDisplay = true
        return result
    }

    override func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        if result, hasPendingLeader { cancelPendingCommand() }
        needsDisplay = true
        return result
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.removeObserver(self, name: name, object: nil)
            if let window { NotificationCenter.default.addObserver(self, selector: #selector(refreshCursor), name: name, object: window) }
        }
    }

    @objc private func refreshCursor(_ notification: Notification) {
        if notification.name == NSWindow.didResignKeyNotification, hasPendingLeader { cancelPendingCommand() }
        needsDisplay = true
    }

    func replaceDocument(with body: String) {
        setMode(.normal)
        replace(NSRange(location: 0, length: (string as NSString).length), with: body)
    }

    private func replace(_ range: NSRange, with text: String) {
        let ownGroup = undoManager?.groupingLevel == 0
        if ownGroup { undoManager?.beginUndoGrouping() }
        defer { if ownGroup { undoManager?.endUndoGrouping() } }
        guard shouldChangeText(in: range, replacementString: text) else { return }
        textStorage?.replaceCharacters(in: range, with: text)
        setSelectedRange(NSRange(location: range.location + (text as NSString).length, length: 0))
        didChangeText()
    }

    private func showSpellingSuggestions(at point: Int) {
        guard let window, let documentID, point < (string as NSString).length else { return }
        let snapshot = string
        let checker = NSSpellChecker.shared
        let tag = spellCheckerDocumentTag
        let wordRange = selectionRange(forProposedRange: NSRange(location: point, length: 0),
                                       granularity: .selectByWord)
        let word = (snapshot as NSString).substring(with: wordRange)
        let spelling = checker.checkSpelling(of: word, startingAt: 0, language: nil,
                                             wrap: false, inSpellDocumentWithTag: tag, wordCount: nil)
        guard spelling.location != NSNotFound else { return }
        let range = NSRange(location: wordRange.location + spelling.location, length: spelling.length)
        guard NSLocationInRange(point, range) else { return }

        let menu = NSMenu(title: "Spelling")
        let guesses = checker.guesses(forWordRange: range, in: snapshot, language: nil,
                                      inSpellDocumentWithTag: tag) ?? []
        for guess in guesses {
            let item = menu.addItem(withTitle: guess, action: #selector(performSpellingAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = guess
        }
        if !guesses.isEmpty { menu.addItem(.separator()) }
        let ignore = menu.addItem(withTitle: "Ignore Spelling", action: #selector(performSpellingAction(_:)), keyEquivalent: "")
        ignore.target = self

        scrollRangeToVisible(range)
        let wordRect = firstRect(forCharacterRange: range, actualRange: nil)
        let anchor = convert(window.convertFromScreen(wordRect), from: nil)
        spellingMenuContext = (documentID, snapshot, range)
        defer { spellingMenuContext = nil }
        menu.popUp(positioning: nil, at: NSPoint(x: anchor.minX, y: isFlipped ? anchor.maxY : anchor.minY), in: self)
    }

    private var spellingMenuContext: (documentID: String, snapshot: String, range: NSRange)?

    @objc private func performSpellingAction(_ item: NSMenuItem) {
        guard let context = spellingMenuContext, isEditable, mode == .normal,
              documentID == context.documentID, string == context.snapshot else { return }
        if let replacement = item.representedObject as? String {
            replace(context.range, with: replacement)
            clampNormalCursor()
        } else {
            let word = (string as NSString).substring(with: context.range)
            NSSpellChecker.shared.ignoreWord(word, inSpellDocumentWithTag: spellCheckerDocumentTag)
            setSpellingState(0, range: context.range)
            checkText(in: NSRange(location: 0, length: (string as NSString).length),
                      types: NSTextCheckingResult.CheckingType.spelling.rawValue, options: [:])
        }
    }

    @discardableResult
    func expandDueDateFormulas(referenceDate: Date = Date(), calendar: Calendar = .current) -> Bool {
        let replacements = TaskMetadata.dueFormulaReplacements(in: string, referenceDate: referenceDate, calendar: calendar)
        guard !replacements.isEmpty else { return false }
        let editable = isEditable
        isEditable = true
        defer { isEditable = editable }
        let originalSelection = selectedRange()
        var cursor = originalSelection.location
        let ownGroup = undoManager?.groupingLevel == 0
        if ownGroup { undoManager?.beginUndoGrouping() }
        defer { if ownGroup { undoManager?.endUndoGrouping() } }
        var changed = false
        for item in replacements.reversed() {
            guard shouldChangeText(in: item.range, replacementString: item.replacement) else { continue }
            textStorage?.replaceCharacters(in: item.range, with: item.replacement)
            changed = true
            let delta = (item.replacement as NSString).length - item.range.length
            if cursor >= NSMaxRange(item.range) {
                cursor += delta
            } else if cursor > item.range.location {
                cursor = item.range.location + (item.replacement as NSString).length
            }
        }
        guard changed else { return false }
        let clamped = min(max(0, cursor), (string as NSString).length)
        setSelectedRange(NSRange(location: clamped, length: 0))
        didChangeText()
        return true
    }

    var hasPendingCommand: Bool { !pending.isEmpty || !countText.isEmpty }
    var hasPendingLeader: Bool { pending.hasPrefix(Self.leaderKey) }
    var awaitingVisualTarget: Bool { mode.isVisual && (pending == "f" || pending == "t") }

    @discardableResult
    func cancelPendingCommand() -> Bool {
        guard hasPendingCommand else { return false }
        pending = ""; pendingCount = 1; countText = ""
        return true
    }

    private func insertTimestamp() {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let timestamp = formatter.string(from: Date())
        replace(selectedRange(), with: timestamp)
        stepBackWithinLine()
        scrollRangeToVisible(selectedRange())
        lastEdit = .insert(kind: .beforeCursor, insertedText: timestamp)
    }

    private func beginInsertCapture(_ trigger: InsertCapture.Trigger) {
        guard !isReplayingRepeat else { return }
        let source = string as NSString
        let point = min(selectedRange().location, source.length)
        insertCapture = InsertCapture(
            trigger: trigger,
            prefix: source.substring(to: point),
            suffix: source.substring(from: point)
        )
    }

    private func finishInsertCapture() {
        guard !isReplayingRepeat, let capture = insertCapture else { return }
        insertCapture = nil
        let current = string as NSString
        let prefixLen = (capture.prefix as NSString).length
        let suffixLen = (capture.suffix as NSString).length
        guard current.length >= prefixLen + suffixLen,
              current.substring(to: prefixLen) == capture.prefix,
              current.substring(from: current.length - suffixLen) == capture.suffix else {
            return
        }
        let inserted = current.substring(with: NSRange(location: prefixLen, length: current.length - prefixLen - suffixLen))
        switch capture.trigger {
        case .insert(let kind):
            if !inserted.isEmpty || kind == .openBelow || kind == .openAbove {
                lastEdit = .insert(kind: kind, insertedText: inserted)
            }
        case .change(let motion, let count):
            lastEdit = .change(motion: motion, count: count, insertedText: inserted)
        }
    }

    private func stepBackWithinLine() {
        let source = string as NSString
        let point = selectedRange().location
        if point > TaskEditorText.line(source, at: point).range.location {
            setSelectedRange(NSRange(location: source.rangeOfComposedCharacterSequence(at: point - 1).location, length: 0))
        }
    }

    func leaveInsertMode(notify: Bool = true) {
        if mode == .insert {
            if expandsDueFormulas { expandDueDateFormulas() }
            finishInsertCapture()
            stepBackWithinLine()
        }
        setMode(.normal, notify: notify)
    }

    private func moveNormalHorizontally(forward: Bool) {
        let point = TaskEditorText.horizontal(string as NSString, at: selectedRange().location, forward: forward)
        setSelectedRange(NSRange(location: point, length: 0))
    }

    private func clampNormalCursor() {
        let source = string as NSString
        let point = min(selectedRange().location, source.length)
        let clamped = NSRange(location: min(point, TaskEditorText.lastCharacter(source, at: point)), length: 0)
        if selectedRange() != clamped { setSelectedRange(clamped) }
    }

    private func copyToClipboard(_ text: String) -> Bool {
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(text, forType: .string)
    }

    private func pasteModal(after: Bool, count: Int) {
        guard let content = NSPasteboard.general.string(forType: .string), !content.isEmpty else { return }
        let source = string as NSString
        let point = selectedRange().location
        if selectedRange().length > 0 {
            replace(selectedRange(), with: String(repeating: content, count: count))
            let end = selectedRange().location
            setSelectedRange(NSRange(location: (string as NSString).rangeOfComposedCharacterSequence(at: end - 1).location, length: 0))
            return
        }
        let row = TaskEditorText.line(source, at: point)
        let linewise = content.last?.isNewline == true
        var text = String(repeating: content, count: count)
        var position = point
        if linewise {
            position = after ? NSMaxRange(row.range) : row.range.location
            if after, row.contentEnd == NSMaxRange(row.range), position > 0 { text = "\n" + text }
        } else if after, point < row.contentEnd {
            position = NSMaxRange(source.rangeOfComposedCharacterSequence(at: point))
        }
        replace(NSRange(location: position, length: 0), with: text)
        if linewise {
            // Match Veda's linewise cursor rule: retain the original line for
            // an interior paste; appending at EOF ends on its final empty line.
            let original = after && row.contentEnd == NSMaxRange(row.range)
                ? position + (text as NSString).length
                : row.range.location + (after ? 0 : (text as NSString).length)
            let updated = string as NSString
            let target = TaskEditorText.line(updated, at: original)
            var cursor = target.range.location
            while cursor < target.contentEnd, [9, 32].contains(updated.character(at: cursor)) { cursor += 1 }
            setSelectedRange(NSRange(location: cursor, length: 0))
        } else {
            let end = position + (text as NSString).length
            let cursor = (string as NSString).rangeOfComposedCharacterSequence(at: end - 1).location
            setSelectedRange(NSRange(location: cursor, length: 0))
        }
    }

    private func joinLines(count: Int) {
        undoManager?.beginUndoGrouping()
        defer { undoManager?.endUndoGrouping() }
        for _ in 0..<count {
            let source = string as NSString
            let row = TaskEditorText.line(source, at: selectedRange().location)
            let next = NSMaxRange(row.range)
            guard row.contentEnd < next else { break }
            let following = TaskEditorText.line(source, at: next)
            var content = next
            while content < following.contentEnd, [9, 32].contains(source.character(at: content)) { content += 1 }
            let needsSpace = row.contentEnd > row.range.location && source.character(at: row.contentEnd - 1) != 32
                && content < following.contentEnd
            replace(NSRange(location: row.contentEnd, length: content - row.contentEnd), with: needsSpace ? " " : "")
            if content == following.contentEnd { clampNormalCursor() }
        }
    }

    private func showYankHighlight(_ range: NSRange) {
        clearYankHighlight()
        yankHighlight = range
        // Keep Markdown styling, selection and undo history untouched.
        if range.length > 0 {
            layoutManager?.addTemporaryAttribute(.backgroundColor, value: PaperTheme.selection, forCharacterRange: range)
        }
        needsDisplay = true
        yankExpiry = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            self?.clearYankHighlight()
        }
    }

    private func clearYankHighlight() {
        guard let range = yankHighlight else { return }
        yankExpiry?.cancel()
        yankExpiry = nil
        yankHighlight = nil
        if range.length > 0 {
            layoutManager?.removeTemporaryAttribute(.backgroundColor, forCharacterRange: range)
        }
        needsDisplay = true
    }

    @discardableResult
    private func executeOperator(_ operation: String, motion: RepeatableEdit.Motion, count: Int,
                                 enterInsert: Bool = true, selection: NSRange? = nil) -> Bool {
        let source = string as NSString
        let point = min(selectedRange().location, source.length)
        var range: NSRange?
        var lineSelection: (range: NSRange, contentEnd: Int)?
        switch motion {
        case .line:
            let lines = TaskEditorText.lines(source, at: point, count: count)
            lineSelection = lines
            if operation == "d" { range = TaskEditorText.deletionRange(source, lines: lines) }
            else if operation == "c" { range = NSRange(location: lines.range.location, length: lines.contentEnd - lines.range.location) }
            else { range = lines.range }
        case .word:
            range = TaskEditorText.words(source, at: point, count: count, whole: true, trailingSpace: operation != "c")
        case .partialWord:
            range = TaskEditorText.words(source, at: point, count: count, whole: false, trailingSpace: false)
        case .lineEnd:
            range = NSRange(location: point, length: lineEnd(point) - point)
        case .selection:
            if let selection {
                range = selection
            } else {
                // Dot repeats the character count, not the original UTF-16 length.
                var end = point
                for _ in 0..<count {
                    guard end < source.length else { break }
                    end = NSMaxRange(source.rangeOfComposedCharacterSequence(at: end))
                }
                range = NSRange(location: point, length: end - point)
            }
        case .characterLeft, .characterRight:
            let line = TaskEditorText.line(source, at: point)
            var end = point
            for _ in 0..<count {
                if motion == .characterLeft {
                    guard end > line.range.location else { break }
                    end = source.rangeOfComposedCharacterSequence(at: end - 1).location
                } else {
                    guard end < line.contentEnd else { break }
                    end = NSMaxRange(source.rangeOfComposedCharacterSequence(at: end))
                }
            }
            if end != point {
                range = source.rangeOfComposedCharacterSequences(for: NSRange(location: min(point, end), length: abs(end - point)))
            }
        }
        guard let range else { return false }
        var copied = source.substring(with: lineSelection?.range ?? range)
        if operation == "y", let lines = lineSelection, lines.contentEnd == NSMaxRange(lines.range) {
            copied += "\n" // yy remains linewise even on the last line.
        } else if operation == "d", copied.isEmpty, range.length > 0 {
            copied = source.substring(with: range) // Deleting a final empty line removes its separator.
        }
        if !copied.isEmpty {
            let didCopy = copyToClipboard(copied)
            if operation == "y", didCopy { showYankHighlight(range) }
        }
        guard operation != "y" else { return true }
        let logicalStart = lineSelection?.range.location ?? range.location
        let previousLine = logicalStart > 0
            ? TaskEditorText.line(source, at: logicalStart - 1).range.location : 0
        let removedPrecedingNewline = range.location < logicalStart
        if operation == "c", enterInsert { setMode(.insert) }
        if range.length > 0 { replace(range, with: "") }
        if operation == "c" {
            if enterInsert { beginInsertCapture(.change(motion: motion, count: count)) }
        } else if operation == "d" {
            if motion == .line {
                let target = removedPrecedingNewline ? previousLine : logicalStart
                setSelectedRange(NSRange(location: min(target, (string as NSString).length), length: 0))
            } else {
                clampNormalCursor()
            }
            if !isReplayingRepeat, range.length > 0 {
                lastEdit = .delete(motion: motion, count: count)
            }
            scrollRangeToVisible(selectedRange())
        }
        return true
    }

    private func openLine(below: Bool, enterInsert: Bool) {
        let source = string as NSString
        let point = min(selectedRange().location, source.length)
        let start = source.lineRange(for: NSRange(location: point, length: 0)).location
        let position = below ? lineEnd(point) : start
        let indent = below ? TaskEditorText.indentation(source, at: point)
            : (start > 0 ? TaskEditorText.indentation(source, at: start - 1) : "")
        if enterInsert { setMode(.insert) }
        replace(NSRange(location: position, length: 0), with: below ? "\n" + indent : indent + "\n")
        if !below { setSelectedRange(NSRange(location: start + (indent as NSString).length, length: 0)) }
        if enterInsert { beginInsertCapture(.insert(below ? .openBelow : .openAbove)) }
    }

    private func deleteCharacters(count: Int) {
        let source = string as NSString
        var range = selectedRange()
        if range.length == 0 {
            guard range.location < source.length else { return }
            range = source.rangeOfComposedCharacterSequence(at: range.location)
            for _ in 1..<count where NSMaxRange(range) < source.length {
                range = NSUnionRange(range, source.rangeOfComposedCharacterSequence(at: NSMaxRange(range)))
            }
        }
        _ = copyToClipboard(source.substring(with: range))
        replace(range, with: "")
        if !isReplayingRepeat { lastEdit = .deleteChar(count: count) }
    }

    private func replayLastEdit(explicitCount: Int?) {
        guard let edit = lastEdit else { return }
        isReplayingRepeat = true
        defer { isReplayingRepeat = false }
        let ownGroup = undoManager?.groupingLevel == 0
        if ownGroup { undoManager?.beginUndoGrouping() }
        defer { if ownGroup { undoManager?.endUndoGrouping() } }
        switch edit {
        case .delete(let motion, let recordedCount):
            executeOperator("d", motion: motion, count: explicitCount ?? recordedCount)
        case .change(let motion, let recordedCount, let insertedText):
            guard executeOperator("c", motion: motion, count: explicitCount ?? recordedCount, enterInsert: false) else { return }
            if !insertedText.isEmpty {
                replace(selectedRange(), with: insertedText)
                stepBackWithinLine()
            } else {
                clampNormalCursor()
            }
        case .insert(let kind, let insertedText):
            let repetitions = explicitCount ?? 1
            for _ in 0..<repetitions {
                let source = string as NSString
                let point = min(selectedRange().location, source.length)
                switch kind {
                case .beforeCursor: break
                case .afterCursor:
                    if point < lineEnd(point) {
                        setSelectedRange(NSRange(location: NSMaxRange(source.rangeOfComposedCharacterSequence(at: point)), length: 0))
                    }
                case .lineStart:
                    setSelectedRange(NSRange(location: TaskEditorText.line(source, at: point).range.location, length: 0))
                case .lineEnd:
                    setSelectedRange(NSRange(location: lineEnd(point), length: 0))
                case .openBelow:
                    openLine(below: true, enterInsert: false)
                case .openAbove:
                    openLine(below: false, enterInsert: false)
                }
                if !insertedText.isEmpty {
                    replace(selectedRange(), with: insertedText)
                }
            }
            if !insertedText.isEmpty {
                stepBackWithinLine()
            } else {
                clampNormalCursor()
            }
        case .deleteChar(let recordedCount):
            deleteCharacters(count: explicitCount ?? recordedCount)
        case .paste(let after, let recordedCount):
            pasteModal(after: after, count: explicitCount ?? recordedCount)
        case .join(let recordedCount):
            joinLines(count: explicitCount ?? recordedCount)
        case .indent(let increase, let recordedCount, let levels):
            indentLines(increase: increase, count: explicitCount ?? recordedCount, levels: levels)
        }
    }

    override func insertTab(_ sender: Any?) {
        guard isEditable, mode == .insert else { return }
        replace(selectedRange(), with: TaskEditorText.indentUnit)
    }

    override func insertBacktab(_ sender: Any?) {
        guard isEditable, mode == .insert else { return }
        unindentCurrentLineInInsert()
    }

    private func unindentCurrentLineInInsert() {
        let source = string as NSString
        let caret = min(selectedRange().location, source.length)
        let row = TaskEditorText.line(source, at: caret)
        let removeCount = leadingIndentRemovalCount(source, lineStart: row.range.location, contentEnd: row.contentEnd)
        guard removeCount > 0 else { return }
        let newCaret = max(row.range.location, caret - removeCount)
        replace(NSRange(location: row.range.location, length: removeCount), with: "")
        setSelectedRange(NSRange(location: newCaret, length: 0))
    }

    private func leadingIndentRemovalCount(_ source: NSString, lineStart: Int, contentEnd: Int) -> Int {
        guard lineStart < contentEnd else { return 0 }
        if source.character(at: lineStart) == 9 { return 1 }
        var spaces = 0
        while lineStart + spaces < contentEnd && spaces < TaskEditorText.indentWidth && source.character(at: lineStart + spaces) == 32 {
            spaces += 1
        }
        return spaces
    }

    private func indentLines(increase: Bool, count: Int, levels: Int = 1) {
        let source = string as NSString
        let point = min(selectedRange().location, source.length)
        let lines = TaskEditorText.lines(source, at: point, count: count)
        let blockStart = lines.range.location
        let blockEnd = NSMaxRange(lines.range)

        var pieces: [String] = []
        var cursor = blockStart
        var lineCount = 0
        while cursor < blockEnd || (cursor == blockStart && blockStart == blockEnd) {
            let row = TaskEditorText.line(source, at: cursor)
            let contentRange = NSRange(location: row.range.location, length: row.contentEnd - row.range.location)
            let terminatorRange = NSRange(location: row.contentEnd, length: NSMaxRange(row.range) - row.contentEnd)
            let content = source.substring(with: contentRange)
            let terminator = source.substring(with: terminatorRange)
            if increase {
                let shouldIndent = mode.isVisual || !content.isEmpty || count == 1
                let indent = shouldIndent ? String(repeating: TaskEditorText.indentUnit, count: levels) : ""
                pieces.append(indent + content + terminator)
            } else {
                var start = row.range.location
                for _ in 0..<levels {
                    let remove = leadingIndentRemovalCount(source, lineStart: start, contentEnd: row.contentEnd)
                    if remove == 0 { break }
                    start += remove
                }
                let trimmed = source.substring(with: NSRange(location: start, length: row.contentEnd - start))
                pieces.append(trimmed + terminator)
            }
            lineCount += 1
            let next = NSMaxRange(row.range)
            if next <= cursor { break }
            cursor = next
            if lineCount >= count { break }
        }

        let replacement = pieces.joined()
        if mode.isVisual {
            let start = mode == .visualLine ? blockStart : point
            let newStart = min(start, blockStart + replacement.utf16.count)
            applyVisualEdit(lines.range, replacement, anchor: newStart, head: newStart)
            return
        }
        if replacement != source.substring(with: lines.range) {
            replace(lines.range, with: replacement)
        }
        let updated = string as NSString
        let firstRow = TaskEditorText.line(updated, at: min(blockStart, updated.length))
        var firstNonWS = firstRow.range.location
        while firstNonWS < firstRow.contentEnd && [9, 32].contains(updated.character(at: firstNonWS)) {
            firstNonWS += 1
        }
        let target = firstNonWS < firstRow.contentEnd
            ? firstNonWS
            : TaskEditorText.lastCharacter(updated, at: firstRow.range.location)
        setSelectedRange(NSRange(location: target, length: 0))
    }

    private func motionTarget(_ key: String, from point: Int, count: Int) -> Int {
        let source = string as NSString
        switch key {
        case "0": return TaskEditorText.line(source, at: point).range.location
        case "$": return TaskEditorText.lastCharacter(source, at: point)
        case "gg": return 0
        case "G":
            var last = TaskEditorText.line(source, at: source.length)
            if last.range.length == 0, last.range.location > 0 {
                last = TaskEditorText.line(source, at: last.range.location - 1)
            }
            return TaskEditorText.lastCharacter(source, at: last.range.location)
        default:
            var destination = point
            for _ in 0..<count {
                switch key {
                case "h", "l": destination = TaskEditorText.horizontal(source, at: destination, forward: key == "l")
                case "w", "W": destination = TaskEditorText.nextWord(source, at: destination, underscore: key == "w")
                case "b", "B": destination = TaskEditorText.previousWord(source, at: destination, underscore: key == "b")
                default: return point
                }
            }
            return destination
        }
    }

    private func updateVisualSelection() {
        let source = string as NSString
        let first = min(visualAnchor, visualHead)
        let last = max(visualAnchor, visualHead)
        let start: Int
        let end: Int
        if mode == .visualLine {
            start = TaskEditorText.line(source, at: first).range.location
            end = NSMaxRange(TaskEditorText.line(source, at: last).range)
        } else {
            start = first
            end = last < source.length ? NSMaxRange(source.rangeOfComposedCharacterSequence(at: last)) : source.length
        }
        setSelectedRange(NSRange(location: start, length: end - start))
        scrollRangeToVisible(NSRange(location: visualHead, length: 0))
    }

    private func moveVisual(_ key: String, count: Int) {
        if key == "j" || key == "k" {
            // A wrapped paragraph is one logical line. Retain the desired column across short lines.
            let source = string as NSString
            let starts = textGrid.lineStarts
            let current = textGrid.lineIndex(at: visualHead)
            let column = visualColumn ?? source.substring(with: NSRange(location: starts[current],
                                                                        length: visualHead - starts[current])).count
            visualColumn = column
            let row = min(starts.count - 1, max(0, current + (key == "j" ? count : -count)))
            visualHead = starts[row]
            let last = TaskEditorText.lastCharacter(source, at: visualHead)
            for _ in 0..<column {
                if visualHead >= last { break }
                visualHead = NSMaxRange(source.rangeOfComposedCharacterSequence(at: visualHead))
            }
        } else {
            visualColumn = nil
            visualHead = motionTarget(key, from: visualHead, count: count)
        }
        updateVisualSelection()
    }

    private func endVisualKeepingSelection() {
        let selection = selectedRange()
        setMode(.normal)
        setSelectedRange(selection)
    }

    // A visual edit is one undo step. Restore both endpoints after TextKit rebuilds the grid.
    private func applyVisualEdit(_ range: NSRange, _ text: String, anchor: Int, head: Int) {
        editingVisualSelection = true
        defer { editingVisualSelection = false }
        if (string as NSString).substring(with: range) != text { replace(range, with: text) }
        let source = string as NSString
        func endpoint(_ offset: Int) -> Int {
            guard offset < source.length else { return source.length }
            return source.rangeOfComposedCharacterSequence(at: offset).location
        }
        visualAnchor = endpoint(anchor)
        visualHead = endpoint(head)
        visualColumn = nil
        updateVisualSelection()
    }

    // Like cc, replacing logical lines keeps the separator before the following line.
    var selectionForReplacement: NSRange {
        let range = selectedRange()
        guard mode == .visualLine else { return range }
        let last = TaskEditorText.line(string as NSString, at: max(visualAnchor, visualHead))
        return NSRange(location: range.location, length: last.contentEnd - range.location)
    }

    private func applyVisualOperator(_ key: String, count: Int) {
        let selection = selectedRange()
        let contentRange = selectionForReplacement
        let linewise = mode == .visualLine
        let lines = abs(textGrid.lineIndex(at: visualHead) - textGrid.lineIndex(at: visualAnchor)) + 1
        if key == ">" || key == "<" {
            indentLines(increase: key == ">", count: lines, levels: count)
            lastEdit = .indent(increase: key == ">", count: lines, levels: count)
            return
        }
        setMode(.normal)
        setSelectedRange(NSRange(location: selection.location, length: 0))
        switch key {
        case "p", "P":
            guard let content = NSPasteboard.general.string(forType: .string), !content.isEmpty else { return }
            let replacement = String(repeating: content, count: count)
            replace(replacement.last?.isNewline == true ? selection : contentRange, with: replacement)
            if linewise { setSelectedRange(NSRange(location: selection.location, length: 0)) }
            else { stepBackWithinLine() }
        default:
            let length = linewise ? lines : (string as NSString).substring(with: selection).count
            executeOperator(key == "x" ? "d" : key, motion: linewise ? .line : .selection,
                            count: length, selection: selection)
        }
        scrollRangeToVisible(selectedRange())
    }

    private func handleVisualKey(_ event: NSEvent) {
        let key = event.charactersIgnoringModifiers ?? ""
        let modifiers = event.modifierFlags.intersection([.option, .control, .command])
        if awaitingVisualTarget {
            let till = pending == "t"
            let count = pendingCount
            cancelPendingCommand()
            guard modifiers.isEmpty, key.count == 1 else { return }
            let source = string as NSString
            let end = lineEnd(visualHead)
            var target = visualHead
            for _ in 0..<count {
                guard target < end else { return }
                let start = NSMaxRange(source.rangeOfComposedCharacterSequence(at: target))
                let match = source.range(of: key, range: NSRange(location: start, length: end - start))
                guard match.location != NSNotFound else { return }
                target = source.rangeOfComposedCharacterSequence(at: match.location).location
            }
            visualHead = till ? source.rangeOfComposedCharacterSequence(at: target - 1).location : target
            visualColumn = nil
            updateVisualSelection()
            return
        }
        if modifiers == .control, key == "/" || event.keyCode == 44 {
            cancelPendingCommand()
            if let edit = TaskVisualEdit.toggleComments(in: string, anchor: visualAnchor, head: visualHead) {
                applyVisualEdit(edit.range, edit.text, anchor: edit.anchor, head: edit.head)
            }
            return
        }
        if modifiers == .option, key == "u" || key == "l" {
            cancelPendingCommand()
            let range = selectionForReplacement
            let original = (string as NSString).substring(with: range)
            let replacement = (key == "u" ? original.uppercased() : original.lowercased()) as NSString
            let first = range.location
            let last = first + (replacement.length == 0 ? 0 : replacement.rangeOfComposedCharacterSequence(at: replacement.length - 1).location)
            let forward = visualHead >= visualAnchor
            applyVisualEdit(range, replacement as String, anchor: forward ? first : last, head: forward ? last : first)
            return
        }
        guard modifiers.isEmpty else { return }
        if key.count == 1, key.first?.isASCII == true, key.first?.isNumber == true,
           key != "0" || !countText.isEmpty {
            countText = String((countText + key).prefix(3))
            return
        }
        let count = pending.isEmpty ? max(1, Int(countText) ?? 1) : pendingCount
        let prefix = pending
        cancelPendingCommand()
        if !prefix.isEmpty {
            guard key == prefix else { return }
            switch key {
            case "g": moveVisual("gg", count: 1)
            case " ": onDictation?()
            case ">", "<": applyVisualOperator(key, count: count)
            default: break
            }
            return
        }
        switch key {
        case "v", "V":
            guard !event.isARepeat else { return }
            let next: TaskEditorMode = key == "v" ? .visual : .visualLine
            setMode(mode == next ? .normal : next)
        case "o":
            swap(&visualAnchor, &visualHead)
            visualColumn = nil
            updateVisualSelection()
        case "h", "j", "k", "l", "w", "W", "b", "B", "0", "$", "G":
            moveVisual(key, count: count)
        case "g", ">", "<", " ", "f", "t":
            if !event.isARepeat { pending = key; pendingCount = count }
        case "y", "d", "x", "c", "p", "P":
            applyVisualOperator(key, count: count)
        default: break
        }
    }

    override func keyDown(with event: NSEvent) {
        guard isEditable else { return }
        if handleReflow(event) { return }
        if handleNavigation(event) { return }
        if event.modifierFlags.contains(.command) {
            if handleCommand(event) { return }
            super.keyDown(with: event)
            return
        }
        if event.keyCode == 53, !hasMarkedText() {
            if mode == .normal, cancelPendingCommand() { return }
            leaveInsertMode()
            return
        }
        if event.modifierFlags.contains(.control), event.keyCode == 49 {
            cancelPendingCommand()
            onDictation?(); return
        }
        if mode.isVisual { handleVisualKey(event); return }
        if mode == .insert || hasMarkedText() {
            if mode == .insert, !hasMarkedText() {
                if [36, 76].contains(event.keyCode) {
                    beginInsertionUndoGroupIfNeeded()
                    let indent = TaskEditorText.indentation(string as NSString, at: selectedRange().location)
                    replace(selectedRange(), with: "\n" + indent)
                    scrollRangeToVisible(selectedRange())
                    return
                }
                if event.keyCode == 48 {
                    beginInsertionUndoGroupIfNeeded()
                    if event.modifierFlags.contains(.shift) { unindentCurrentLineInInsert() }
                    else { replace(selectedRange(), with: TaskEditorText.indentUnit) }
                    return
                }
            }
            super.keyDown(with: event)
            return
        }
        let key = event.charactersIgnoringModifiers ?? ""
        if event.modifierFlags.contains(.control) {
            if hasPendingLeader { cancelPendingCommand() }
            if key == "r" {
                for _ in 0..<max(1, Int(countText) ?? 1) { undoManager?.redo() }
                pending = ""; pendingCount = 1; countText = ""
                scrollRangeToVisible(selectedRange())
            }
            return
        }
        // Unbound Option chords must not accidentally execute a plain Vim
        // command, such as treating Veda's Alt-U case conversion as undo.
        if event.modifierFlags.contains(.option) {
            cancelPendingCommand()
            return
        }
        if hasPendingLeader {
            guard !event.isARepeat else { return }
            let sequence = pending + key
            cancelPendingCommand()
            if !event.modifierFlags.contains(.shift) {
                switch sequence {
                case Self.leaderKey + Self.leaderKey: onDictation?()
                case Self.leaderKey + "i": pending = sequence
                case Self.leaderKey + "it": insertTimestamp()
                default: break
                }
            }
            return
        }
        if event.keyCode == 48 { return }
        if key.count == 1, key.first?.isASCII == true, key.first?.isNumber == true,
           key != "0" || !countText.isEmpty {
            countText = String((countText + key).prefix(3))
            return
        }
        let explicitCount = Int(countText)
        let count = max(1, explicitCount ?? 1) * (pending.isEmpty ? 1 : pendingCount)
        let source = string as NSString
        let point = min(selectedRange().location, source.length)
        if !pending.isEmpty {
            let operation = pending
            pending = ""; pendingCount = 1; countText = ""
            if operation == "g" { if key == "g" { moveToBeginningOfDocument(nil) }; return }
            if operation == "z" {
                if key == "=" { showSpellingSuggestions(at: point) }
                return
            }
            if operation == ">" || operation == "<" {
                if key == operation {
                    indentLines(increase: operation == ">", count: count)
                    if !isReplayingRepeat { lastEdit = .indent(increase: operation == ">", count: count) }
                }
                return
            }
            let motion: RepeatableEdit.Motion? = switch key {
            case operation: .line
            case "w": .word
            case "W": .partialWord
            case "$": .lineEnd
            default: nil
            }
            if let motion { executeOperator(operation, motion: motion, count: count) }
            return
        }
        switch key {
        case "v", "V":
            setMode(key == "v" ? .visual : .visualLine)
            if count > 1 { moveVisual(key == "v" ? "l" : "j", count: count - 1) }
            return
        case Self.leaderKey where !event.isARepeat && !event.modifierFlags.contains(.shift):
            pending = Self.leaderKey
        case "i":
            setMode(.insert)
            beginInsertCapture(.insert(.beforeCursor))
        case "a":
            if point < lineEnd(point) { setSelectedRange(NSRange(location: NSMaxRange(source.rangeOfComposedCharacterSequence(at: point)), length: 0)) }
            setMode(.insert)
            beginInsertCapture(.insert(.afterCursor))
        case "I":
            setSelectedRange(NSRange(location: TaskEditorText.line(source, at: point).range.location, length: 0))
            setMode(.insert)
            beginInsertCapture(.insert(.lineStart))
        case "A":
            setSelectedRange(NSRange(location: lineEnd(point), length: 0))
            setMode(.insert)
            beginInsertCapture(.insert(.lineEnd))
        case "o", "O":
            openLine(below: key == "o", enterInsert: true)
        case "h", "\u{f702}": for _ in 0..<count { moveNormalHorizontally(forward: false) }
        case "l", "\u{f703}": for _ in 0..<count { moveNormalHorizontally(forward: true) }
        case "j", "\u{f701}":
            for _ in 0..<count { moveDown(nil); clampNormalCursor() }
        case "k", "\u{f700}":
            for _ in 0..<count { moveUp(nil); clampNormalCursor() }
        case "w", "W", "b", "B", "0", "$", "G":
            let target = motionTarget(key, from: point, count: count)
            setSelectedRange(NSRange(location: target, length: 0))
        case "g": pending = "g"
        case "z" where isContinuousSpellCheckingEnabled: pending = "z"
        case "d", "c", "y", ">", "<": pending = key; pendingCount = count; countText = ""
        case "D": executeOperator("d", motion: .lineEnd, count: 1)
        case "C": executeOperator("c", motion: .lineEnd, count: 1)
        case "x": deleteCharacters(count: count)
        case "p", "P":
            pasteModal(after: key == "p", count: count)
            if !isReplayingRepeat { lastEdit = .paste(after: key == "p", count: count) }
        case ".": replayLastEdit(explicitCount: explicitCount)
        case "u": for _ in 0..<count { undoManager?.undo() }
        case "U": for _ in 0..<count { undoManager?.redo() }
        case "J":
            joinLines(count: count)
            if !isReplayingRepeat { lastEdit = .join(count: count) }
        case "/":
            let sender = NSMenuItem()
            sender.tag = Int(NSFindPanelAction.showFindPanel.rawValue)
            performFindPanelAction(sender)
        default: break
        }
        if pending.isEmpty { countText = "" }
        scrollRangeToVisible(selectedRange())
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, handleReflow(event) || handleNavigation(event) || handleCommand(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    private func handleReflow(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard flags == .option, event.charactersIgnoringModifiers?.lowercased() == "q",
              isEditable, mode != .dictation, !mode.isVisual, !hasMarkedText() else { return false }
        cancelPendingCommand()
        let cursor = selectedRange().location
        let rulers = TaskParagraphReflow.rulers
        let rulerIndex: Int
        if let previous = lastReflow, previous.cursor == cursor {
            rulerIndex = (previous.rulerIndex + 1) % rulers.count
        } else {
            rulerIndex = 0
        }
        defer { lastReflow = (selectedRange().location, rulerIndex) }
        guard let edit = TaskParagraphReflow.edit(in: string, at: cursor, width: rulers[rulerIndex]),
              (string as NSString).substring(with: edit.range) != edit.text else { return true }
        let inserting = mode == .insert
        if inserting {
            finishInsertCapture()
            if groupedInsertion {
                undoManager?.endUndoGrouping()
                groupedInsertion = false
            }
        }
        breakUndoCoalescing()
        undoManager?.beginUndoGrouping()
        replace(edit.range, with: edit.text)
        setSelectedRange(NSRange(location: edit.cursor, length: 0))
        if mode == .normal { clampNormalCursor() }
        scrollRangeToVisible(selectedRange())
        breakUndoCoalescing()
        undoManager?.endUndoGrouping()
        // The next text edit opens a fresh insert group. Opening it here
        // can leave an extra undo step if the user exits Insert immediately.
        return true
    }

    private enum CursorMotion {
        case left, right, up, down, wordLeft, wordRight, lineStart, lineEnd
        case documentStart, documentEnd, paragraphStart, paragraphEnd, pageUp, pageDown

        var commands: (move: Selector, select: Selector) {
            switch self {
            case .left: (#selector(NSResponder.moveLeft(_:)), #selector(NSResponder.moveLeftAndModifySelection(_:)))
            case .right: (#selector(NSResponder.moveRight(_:)), #selector(NSResponder.moveRightAndModifySelection(_:)))
            case .up: (#selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveUpAndModifySelection(_:)))
            case .down: (#selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveDownAndModifySelection(_:)))
            case .wordLeft: (#selector(NSResponder.moveWordLeft(_:)), #selector(NSResponder.moveWordLeftAndModifySelection(_:)))
            case .wordRight: (#selector(NSResponder.moveWordRight(_:)), #selector(NSResponder.moveWordRightAndModifySelection(_:)))
            case .lineStart: (#selector(NSResponder.moveToBeginningOfLine(_:)), #selector(NSResponder.moveToBeginningOfLineAndModifySelection(_:)))
            case .lineEnd: (#selector(NSResponder.moveToEndOfLine(_:)), #selector(NSResponder.moveToEndOfLineAndModifySelection(_:)))
            case .documentStart: (#selector(NSResponder.moveToBeginningOfDocument(_:)), #selector(NSResponder.moveToBeginningOfDocumentAndModifySelection(_:)))
            case .documentEnd: (#selector(NSResponder.moveToEndOfDocument(_:)), #selector(NSResponder.moveToEndOfDocumentAndModifySelection(_:)))
            case .paragraphStart: (#selector(NSResponder.moveToBeginningOfParagraph(_:)), #selector(NSResponder.moveToBeginningOfParagraphAndModifySelection(_:)))
            case .paragraphEnd: (#selector(NSResponder.moveToEndOfParagraph(_:)), #selector(NSResponder.moveToEndOfParagraphAndModifySelection(_:)))
            case .pageUp: (#selector(NSResponder.pageUp(_:)), #selector(NSResponder.pageUpAndModifySelection(_:)))
            case .pageDown: (#selector(NSResponder.pageDown(_:)), #selector(NSResponder.pageDownAndModifySelection(_:)))
            }
        }
    }

    /// Conventional navigation is shared by Normal and Insert. Use AppKit's
    /// movements to preserve native word boundaries, selection anchors and bidi.
    private func handleNavigation(_ event: NSEvent) -> Bool {
        guard isEditable, mode != .dictation, !hasMarkedText() else { return false }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let primary = flags.subtracting(.shift)
        var code = event.keyCode
        switch event.charactersIgnoringModifiers {
        case "\u{f729}": code = 115 // Home, including keyboards translating Fn+arrows.
        case "\u{f72b}": code = 119
        case "\u{f72c}": code = 116
        case "\u{f72d}": code = 121
        default: break
        }
        let word = primary == .control || primary == .option
        let motion: CursorMotion
        switch code {
        case 123 where primary.isEmpty: motion = .left
        case 124 where primary.isEmpty: motion = .right
        case 125 where primary.isEmpty: motion = .down
        case 126 where primary.isEmpty: motion = .up
        case 123 where word: motion = .wordLeft
        case 124 where word: motion = .wordRight
        case 123 where primary == .command: motion = .lineStart
        case 124 where primary == .command: motion = .lineEnd
        case 126 where primary == .command: motion = .documentStart
        case 125 where primary == .command: motion = .documentEnd
        case 126 where word: motion = .paragraphStart
        case 125 where word: motion = .paragraphEnd
        case 115 where primary.isEmpty: motion = .lineStart
        case 119 where primary.isEmpty: motion = .lineEnd
        case 115 where primary == .control || primary == .command: motion = .documentStart
        case 119 where primary == .control || primary == .command: motion = .documentEnd
        case 116 where primary.isEmpty: motion = .pageUp
        case 121 where primary.isEmpty: motion = .pageDown
        default:
            guard primary == .control else { return false }
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "a": motion = .lineStart
            case "e": motion = .lineEnd
            case "b": motion = .left
            case "f": motion = .right
            case "p": motion = .up
            case "n": motion = .down
            case "v": motion = .pageDown
            default: return false
            }
        }
        if flags == .shift && (123...126).contains(code) && !mode.isVisual {
            setMode(.visual)
        }
        if mode.isVisual {
            let count = max(1, Int(countText) ?? 1)
            cancelPendingCommand()
            if mode == .visualLine, flags == .control || flags == .option, code == 125 || code == 126 {
                if let edit = TaskVisualEdit.moveLines(in: string as NSString, anchor: visualAnchor,
                                                      head: visualHead, down: code == 125) {
                    applyVisualEdit(edit.range, edit.text, anchor: edit.anchor, head: edit.head)
                }
                return true
            }
            switch motion {
            case .left: moveVisual("h", count: count)
            case .right: moveVisual("l", count: count)
            case .up: moveVisual("k", count: count)
            case .down: moveVisual("j", count: count)
            case .lineStart: moveVisual("0", count: count)
            case .lineEnd: moveVisual("$", count: count)
            case .documentStart: moveVisual("gg", count: count)
            case .documentEnd: moveVisual("G", count: count)
            default:
                setSelectedRange(NSRange(location: visualHead, length: 0))
                for _ in 0..<count { doCommand(by: motion.commands.move) }
                clampNormalCursor()
                visualHead = selectedRange().location
                visualColumn = nil
                updateVisualSelection()
            }
            return true
        }
        if mode == .normal, flags.isEmpty, pending == "c", motion == .left || motion == .right {
            let count = pendingCount * max(1, Int(countText) ?? 1)
            cancelPendingCommand()
            executeOperator("c", motion: motion == .left ? .characterLeft : .characterRight, count: count)
            return true
        }
        let count = mode == .normal && primary.isEmpty ? max(1, Int(countText) ?? 1) : 1
        cancelPendingCommand()
        let commands = motion.commands
        for _ in 0..<count {
            if !flags.contains(.shift), motion == .lineStart || motion == .lineEnd {
                let source = string as NSString
                let point = selectedRange().location
                let line = TaskEditorText.line(source, at: point)
                let target = motion == .lineStart ? line.range.location : line.contentEnd
                setSelectedRange(NSRange(location: target, length: 0))
                if mode == .normal, motion == .lineEnd { clampNormalCursor() }
            } else if mode == .normal, primary.isEmpty, !flags.contains(.shift), selectedRange().length == 0,
               motion == .left || motion == .right {
                moveNormalHorizontally(forward: motion == .right)
            } else {
                doCommand(by: flags.contains(.shift) ? commands.select : commands.move)
                if mode == .normal, !flags.contains(.shift), motion == .up || motion == .down {
                    clampNormalCursor()
                }
            }
        }
        if (motion == .up || motion == .down), selectedRange().length == 0 {
            revealCaretLine()
        } else {
            scrollRangeToVisible(selectedRange())
        }
        return true
    }

    /// firstRect(forCharacterRange:) is an input-method query and may be empty
    /// outside the viewport. TextKit's line fragments stay in document coordinates.
    private func revealCaretLine() {
        guard let layout = layoutManager, let container = textContainer,
              let scroll = enclosingScrollView else { return }
        let selection = selectedRange()
        let length = textStorage?.length ?? 0
        guard length > 0, selection.location <= length else { return }
        layout.ensureLayout(forCharacterRange: selection)
        let fragment: NSRect
        if selection.location == length, layout.extraLineFragmentTextContainer === container {
            fragment = layout.extraLineFragmentRect
        } else {
            var index = min(selection.location, length - 1)
            if selectionAffinity == .upstream, index == selection.location,
               index > TaskEditorText.line(string as NSString, at: index).range.location {
                index -= 1
            }
            fragment = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: index), effectiveRange: nil)
        }
        let clip = scroll.contentView
        let line = clip.convert(fragment.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y), from: self)
        var bounds = clip.bounds
        if line.minY < bounds.minY {
            bounds.origin.y = line.minY
        } else if line.maxY > bounds.maxY {
            bounds.origin.y = line.maxY - bounds.height
        } else {
            return
        }
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        scroll.reflectScrolledClipView(clip)
    }

    private func handleCommand(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command) else { return false }
        if hasPendingLeader { cancelPendingCommand() }
        if mode.isVisual, let key = event.charactersIgnoringModifiers?.lowercased(), ["a", "f", "v", "x"].contains(key) {
            endVisualKeepingSelection()
        }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "s": onSave?()
        case "a": selectAll(nil)
        case "c": copy(nil)
        case "z":
            setMode(.normal)
            if event.modifierFlags.contains(.shift) { undoManager?.redo() } else { undoManager?.undo() }
        case "v", "x":
            guard isEditable else { return true }
            let ownGroup = undoManager?.groupingLevel == 0
            if ownGroup { undoManager?.beginUndoGrouping() }
            if event.charactersIgnoringModifiers?.lowercased() == "v" { paste(nil) } else { cut(nil) }
            if ownGroup { undoManager?.endUndoGrouping() }
        case "f":
            let sender = NSMenuItem()
            sender.tag = Int(NSFindPanelAction.showFindPanel.rawValue)
            performFindPanelAction(sender)
        default: return false
        }
        return true
    }

    private func lineEnd(_ point: Int) -> Int {
        TaskEditorText.line(string as NSString, at: point).contentEnd
    }
}
