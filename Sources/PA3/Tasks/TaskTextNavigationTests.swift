import AppKit

@MainActor
func runTaskTextNavigationTests() -> [String] {
    var failures: [String] = []
    func check(_ condition: Bool, _ message: String) { if !condition { failures.append("text navigation: " + message) } }
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 160),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 600, height: 160))
    scroll.hasVerticalScroller = true
    let editor = TaskModalTextView(frame: NSRect(x: 0, y: 0, width: 580, height: 2400))
    editor.isRichText = false
    editor.allowsUndo = true
    editor.font = .monospacedSystemFont(ofSize: 16, weight: .regular)
    editor.isVerticallyResizable = true
    editor.autoresizingMask = [.width]
    editor.textContainer?.widthTracksTextView = true
    scroll.documentView = editor
    window.contentView = scroll
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    window.makeKeyAndOrderFront(nil)
    window.makeFirstResponder(editor)
    defer { window.orderOut(nil) }

    let characters: [UInt16: String] = [123: "\u{f702}", 124: "\u{f703}", 125: "\u{f701}", 126: "\u{f700}",
                                       115: "\u{f729}", 119: "\u{f72b}", 116: "\u{f72c}", 121: "\u{f72d}"]
    func press(_ code: UInt16, flags: NSEvent.ModifierFlags = [], text: String? = nil,
               equivalent: Bool = false, repeating: Bool = false) {
        let key = text ?? characters[code] ?? ""
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                    windowNumber: window.windowNumber, context: nil, characters: key,
                                    charactersIgnoringModifiers: key, isARepeat: repeating, keyCode: code)!
        if equivalent { check(editor.performKeyEquivalent(with: event), "Command navigation is handled before menu equivalents") }
        else if repeating { window.sendEvent(event) }
        else { editor.keyDown(with: event) }
    }

    let prose = String(String(repeating: "word ", count: 32).dropLast()) + "."
    let reflowBody = "## Heading\n" + prose + "\n- Next item\n\nUntouched paragraph"
    for mode in [TaskEditorMode.normal, .insert] {
        editor.display(documentID: "reflow-\(mode)", body: reflowBody)
        editor.setMode(mode)
        editor.setSelectedRange(NSRange(location: 18, length: 0))
        for width in [80, 100, 120, 80] {
            press(12, flags: .option, text: "q")
            let lines = editor.string.components(separatedBy: "\n")
            check(lines.first == "## Heading" && lines[1].count == width - 1
                  && lines.suffix(3) == ["- Next item", "", "Untouched paragraph"],
                  "\(mode) Option-Q cycles through \(width) columns and edits only the current paragraph")
            check(editor.mode == mode && editor.selectedRange().location == 18,
                  "\(mode) Option-Q preserves the caret and mode")
        }
        if mode == .insert {
            let wrapped = editor.string
            editor.insertText("a", replacementRange: editor.selectedRange())
            editor.insertText("b", replacementRange: editor.selectedRange())
            editor.setMode(.normal)
            editor.undoManager?.undo()
            check(editor.string == wrapped, "typing after reflow starts a separate insert undo group")
        }
        editor.undoManager?.undo()
        let restoredWidth = editor.string.components(separatedBy: "\n")[1].count
        check(restoredWidth == 119, "\(mode) reflow is a single undo step, got \(restoredWidth)")
    }
    let originalDevspace = """
    Once configured a devspace, the command `devspaces list` should show it.
    To connect to a devspace session use `ssh <SESSION ID>` where <SESSION ID> is available from the list of devspaces.
    """
    let wrappedDevspace = """
    Once configured a devspace, the command `devspaces list` should show it. To
    connect to a devspace session use `ssh <SESSION ID>` where <SESSION ID> is
    available from the list of devspaces.
    """
    for mode in [TaskEditorMode.normal, .insert] {
        editor.display(documentID: "devspace-reflow-\(mode)", body: originalDevspace)
        editor.setMode(mode)
        let secondLine = (originalDevspace as NSString).range(of: "To connect").location
        editor.setSelectedRange(NSRange(location: secondLine, length: 0))
        press(12, flags: .option, text: "q")
        check(editor.string == wrappedDevspace && editor.mode == mode,
              "\(mode) first Option-Q starts at 80 regardless of the original line width")

        editor.display(documentID: "already-wrapped-\(mode)", body: wrappedDevspace)
        editor.setMode(mode)
        let couldUndo = editor.undoManager?.canUndo
        press(12, flags: .option, text: "q")
        check(editor.string == wrappedDevspace && editor.undoManager?.canUndo == couldUndo,
              "\(mode) first Option-Q uses 80 even when the paragraph is already wrapped there")
        press(12, flags: .option, text: "q")
        check(editor.string != wrappedDevspace, "\(mode) second Option-Q advances after an unchanged wrap")
        editor.setSelectedRange(NSRange(location: 1, length: 0))
        press(12, flags: .option, text: "q")
        check(editor.string == wrappedDevspace, "\(mode) moving the caret restarts the cycle at 80")
    }
    let quote = "> - [ ] " + prose + "\n> - [ ] Next\nOutside the quote"
    let quoteEdit = TaskParagraphReflow.edit(in: quote, at: 10)
    check(quoteEdit?.text.hasPrefix("> - [ ] ") == true && quoteEdit?.text.contains("\n>       word") == true
          && quoteEdit.map { NSMaxRange($0.range) } == 168, "quote list preserves checkbox and continuation prefix")
    let fenced = "Before the code\n```\n" + prose + "\n```\nAfter the code"
    check(TaskParagraphReflow.edit(in: fenced, at: 23) == nil, "fenced code is outside paragraph reflow")
    check(TaskParagraphReflow.edit(in: reflowBody, at: 3) == nil, "a heading is outside paragraph reflow")
    let hardBreak = prose + "  \nSeparate Markdown line"
    let hardBreakEdit = TaskParagraphReflow.edit(in: hardBreak, at: 0)
    check(hardBreakEdit?.text.hasSuffix("  ") == true && hardBreakEdit?.range.length == 162,
          "reflow keeps a Markdown hard break and stops before the following line")

    let body = "alpha beta gamma\nsecond line here\nthird line"
    // Mirrors the five scenarios in VEDA's TestLineNavigation.
    func lineNavigation(_ body: String, mode: TaskEditorMode, from start: Int,
                        steps: [(UInt16, String?, Int)], name: String) {
        editor.display(documentID: "line-navigation-\(name)", body: body)
        editor.setMode(mode)
        editor.setSelectedRange(NSRange(location: start, length: 0))
        for (key, text, offset) in steps {
            press(key, text: text)
            check(editor.selectedRange() == NSRange(location: offset, length: 0),
                  "VEDA \(name): cursor at \(editor.selectedRange().location), expected \(offset)")
            check(editor.mode == mode && editor.string == body, "VEDA \(name) preserves mode and text")
        }
    }
    lineNavigation("Hello, World!", mode: .normal, from: 7, steps: [(115, nil, 0), (0, "0", 0)],
                   name: "beginning of line")
    lineNavigation("Hello, World!", mode: .normal, from: 0, steps: [(119, nil, 12), (0, "$", 12)],
                   name: "end of line")
    lineNavigation("First line\nSecond line\nThird", mode: .normal, from: 17,
                   steps: [(115, nil, 11), (119, nil, 21), (125, nil, 27), (115, nil, 23), (119, nil, 27)],
                   name: "multiple lines")
    lineNavigation("Line1\n\nLine3", mode: .normal, from: 6, steps: [(115, nil, 6), (119, nil, 6)],
                   name: "empty line")
    lineNavigation("Hello, World!", mode: .insert, from: 7, steps: [(115, nil, 0), (119, nil, 13)],
                   name: "insert mode")
    for mode in [TaskEditorMode.normal, .insert] {
        editor.display(documentID: "navigation-\(mode)", body: body)
        editor.setMode(mode)
        func expect(_ name: String, from start: Int, code: UInt16, flags: NSEvent.ModifierFlags = [],
                    range: NSRange, text: String? = nil, equivalent: Bool = false) {
            editor.setSelectedRange(NSRange(location: start, length: 0))
            press(code, flags: flags, text: text, equivalent: equivalent)
            check(editor.selectedRange() == range, "\(mode) \(name): got \(editor.selectedRange()), expected \(range)")
            check(editor.mode == mode && editor.string == body, "\(mode) \(name) preserves the mode and text")
        }
        expect("Home", from: 26, code: 115, range: NSRange(location: 17, length: 0))
        let lineEnd = NSRange(location: mode == .normal ? 32 : 33, length: 0)
        expect("End", from: 26, code: 119, range: lineEnd)
        expect("Shift-Home", from: 26, code: 115, flags: .shift, range: NSRange(location: 17, length: 9))
        expect("Shift-End", from: 26, code: 119, flags: .shift, range: NSRange(location: 26, length: 7))
        expect("Control-Home", from: 26, code: 115, flags: .control, range: NSRange(location: 0, length: 0))
        expect("Control-End", from: 26, code: 119, flags: .control, range: NSRange(location: 44, length: 0))
        expect("Control-Shift-End", from: 26, code: 119, flags: [.control, .shift], range: NSRange(location: 26, length: 18))
        expect("Command-Left", from: 26, code: 123, flags: .command, range: NSRange(location: 17, length: 0), equivalent: true)
        expect("Command-Right", from: 26, code: 124, flags: .command, range: lineEnd, equivalent: true)
        expect("Command-Up", from: 26, code: 126, flags: .command, range: NSRange(location: 0, length: 0), equivalent: true)
        expect("Command-Down", from: 26, code: 125, flags: .command, range: NSRange(location: 44, length: 0), equivalent: true)
        expect("Command-Shift-Up", from: 26, code: 126, flags: [.command, .shift], range: NSRange(location: 0, length: 26), equivalent: true)
        expect("Command-Shift-Right", from: 26, code: 124, flags: [.command, .shift], range: NSRange(location: 26, length: 7), equivalent: true)
        for modifier in [NSEvent.ModifierFlags.control, .option] {
            expect("\(modifier) Right", from: 0, code: 124, flags: modifier, range: NSRange(location: 5, length: 0))
            expect("\(modifier) Left", from: 10, code: 123, flags: modifier, range: NSRange(location: 6, length: 0))
            expect("\(modifier) Shift-Right", from: 0, code: 124, flags: [modifier, .shift], range: NSRange(location: 0, length: 5))
            expect("\(modifier) Shift-Left", from: 10, code: 123, flags: [modifier, .shift], range: NSRange(location: 6, length: 4))
            expect("\(modifier) Up", from: 26, code: 126, flags: modifier, range: NSRange(location: 17, length: 0))
            expect("\(modifier) Down", from: 26, code: 125, flags: modifier, range: NSRange(location: 33, length: 0))
        }
        expect("Left", from: 6, code: 123, range: NSRange(location: 5, length: 0))
        expect("Right", from: 6, code: 124, range: NSRange(location: 7, length: 0))
        expect("Up", from: 17, code: 126, range: NSRange(location: 0, length: 0))
        expect("Down", from: 0, code: 125, range: NSRange(location: 17, length: 0))
        expect("Control-A", from: 26, code: 0, flags: .control, range: NSRange(location: 17, length: 0), text: "a")
        expect("Control-E", from: 26, code: 14, flags: .control, range: lineEnd, text: "e")
        expect("Control-B", from: 26, code: 11, flags: .control, range: NSRange(location: 25, length: 0), text: "b")
        expect("Control-F", from: 26, code: 3, flags: .control, range: NSRange(location: 27, length: 0), text: "f")
        expect("Control-P", from: 17, code: 35, flags: .control, range: NSRange(location: 0, length: 0), text: "p")
        expect("Control-N", from: 0, code: 45, flags: .control, range: NSRange(location: 17, length: 0), text: "n")
        expect("translated Fn-Left/Home", from: 26, code: 123, range: NSRange(location: 17, length: 0), text: "\u{f729}")
        expect("translated Fn-Right/End", from: 26, code: 124, range: lineEnd, text: "\u{f72b}")

        for (code, start, range) in [(UInt16(123), 6, NSRange(location: 5, length: 2)),
                                     (124, 6, NSRange(location: 6, length: 2)),
                                     (125, 0, NSRange(location: 0, length: 18)),
                                     (126, 17, NSRange(location: 0, length: 18))] {
            editor.setMode(mode)
            editor.setSelectedRange(NSRange(location: start, length: 0))
            press(code, flags: .shift)
            check(editor.mode == .visual && editor.selectedRange() == range && editor.string == body,
                  "\(mode) Shift-arrow \(code) enters inclusive Visual mode")
            editor.setMode(.normal)
        }

        let unicode = "A 👨‍👩‍👧‍👦 שלום B"
        let emoji = (unicode as NSString).range(of: "👨‍👩‍👧‍👦")
        editor.display(documentID: "unicode-\(mode)", body: unicode)
        editor.setMode(mode)
        editor.setSelectedRange(NSRange(location: emoji.location, length: 0))
        press(124)
        check(editor.selectedRange().location == NSMaxRange(emoji), "\(mode) Right skips a whole composed character")
        press(123)
        check(editor.selectedRange().location == emoji.location, "\(mode) Left skips a whole composed character")
        press(124, flags: .shift)
        check(editor.selectedRange() == NSRange(location: emoji.location, length: emoji.length + 1), "\(mode) Shift-Right selects the whole composed character")
        check(editor.string == unicode && editor.mode == .visual, "Shift-Right enters Visual without changing Unicode text")

        let prefix = String(repeating: "word ", count: 24)
        let trailingEmoji = "👨‍👩‍👧‍👦"
        let wrappedLine = prefix + trailingEmoji
        editor.display(documentID: "soft-wrapped-line-end-\(mode)", body: wrappedLine + "\n\nNext line")
        editor.setMode(mode)
        press(119)
        let expectedEnd = mode == .normal ? prefix.utf16.count : wrappedLine.utf16.count
        check(editor.selectedRange().location == expectedEnd, "\(mode) End reaches the logical line end")
        press(115)
        check(editor.selectedRange().location == 0, "\(mode) Home reaches the logical line start")

        let longBody = (0..<120).map { "Line \($0) with words" }.joined(separator: "\n")
        editor.display(documentID: "pages-\(mode)", body: longBody)
        editor.setMode(mode)
        editor.sizeToFit()
        for (code, start) in [(UInt16(125), 0), (UInt16(126), longBody.utf16.count)] {
            editor.setSelectedRange(NSRange(location: start, length: 0))
            press(code)
            let initialY = scroll.contentView.bounds.minY
            let initialScroller = scroll.verticalScroller?.doubleValue ?? 0
            var caretStayedVisible = true
            for _ in 0..<25 {
                press(code, repeating: true)
                let screenCaret = editor.firstRect(forCharacterRange: editor.selectedRange(), actualRange: nil)
                let caret = editor.convert(window.convertFromScreen(screenCaret), from: nil)
                caretStayedVisible = caretStayedVisible && caret.height > 0
                    && caret.midY >= editor.visibleRect.minY && caret.midY <= editor.visibleRect.maxY
            }
            let finalY = scroll.contentView.bounds.minY
            let finalScroller = scroll.verticalScroller?.doubleValue ?? 0
            check(caretStayedVisible && (code == 125 ? finalY > initialY : finalY < initialY),
                  "\(mode) repeated vertical arrows keep the caret visible before key-up")
            check(code == 125 ? finalScroller > initialScroller : finalScroller < initialScroller,
                  "\(mode) repeated vertical arrows update the scrollbar before key-up")
        }
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        editor.scrollRangeToVisible(editor.selectedRange())
        press(121)
        check(editor.selectedRange().location > 0, "\(mode) Page Down moves through a long description")
        editor.setSelectedRange(NSRange(location: (longBody as NSString).length, length: 0))
        editor.scrollRangeToVisible(editor.selectedRange())
        press(116)
        check(editor.selectedRange().location < (longBody as NSString).length, "\(mode) Page Up moves through a long description")
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        editor.scrollRangeToVisible(editor.selectedRange())
        press(121, flags: .shift)
        check(editor.selectedRange().length > 0, "\(mode) Shift-Page Down extends selection")
        check(editor.string == longBody && editor.mode == mode, "page navigation preserves text and mode")
    }
    editor.display(documentID: "vim-count", body: body)
    press(20, text: "3"); press(124)
    check(editor.selectedRange().location == 3, "Normal arrow movement preserves Vim counts")
    editor.setSelectedRange(NSRange(location: 0, length: 0))
    press(13, text: "w")
    check(editor.selectedRange().location == 6, "Vim w still moves to the next word start")
    return failures
}
