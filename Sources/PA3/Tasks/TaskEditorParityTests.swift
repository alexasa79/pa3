import AppKit

@MainActor
func snapshotTestPasteboard() -> [NSPasteboardItem] {
    (NSPasteboard.general.pasteboardItems ?? []).map { original in
        let item = NSPasteboardItem()
        for type in original.types { if let data = original.data(forType: type) { item.setData(data, forType: type) } }
        return item
    }
}

@MainActor
func runTaskEditorParityTests() -> [String] {
    var failures: [String] = []
    func check(_ condition: Bool, _ message: String) { if !condition { failures.append("Veda parity: " + message) } }
    let pasteboard = NSPasteboard.general
    let originalItems = snapshotTestPasteboard()
    defer { pasteboard.clearContents(); pasteboard.writeObjects(originalItems) }
    let editor = TaskModalTextView(frame: NSRect(x: 0, y: 0, width: 320, height: 500))
    editor.isRichText = false
    editor.allowsUndo = true
    editor.font = .monospacedSystemFont(ofSize: 16, weight: .regular)
    var sequence = 0
    func show(_ body: String, at point: Int = 0) {
        sequence += 1
        editor.display(documentID: "parity-\(sequence)", body: body)
        editor.setSelectedRange(NSRange(location: point, length: 0))
    }
    func press(_ value: String, code: UInt16 = 0, flags: NSEvent.ModifierFlags = []) {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                    windowNumber: 0, context: nil, characters: value, charactersIgnoringModifiers: value,
                                    isARepeat: false, keyCode: code)!
        editor.keyDown(with: event)
    }
    func keys(_ value: String) { for character in value { press(String(character)) } }
    func escape() { press("", code: 53) }
    func copy(_ text: String) { pasteboard.clearContents(); pasteboard.setString(text, forType: .string) }
    func text(_ expected: String, _ message: String) {
        check(editor.string == expected, "\(message): got \(editor.string.debugDescription), expected \(expected.debugDescription)")
        let lineCount = 1 + expected.filter { $0.isNewline }.count
        check(editor.textGrid.lineStarts.count == lineCount, message + " refreshes actual gutter lines")
    }

    func selected() -> String { (editor.string as NSString).substring(with: editor.selectedRange()) }
    // Veda visual_line_mode_test.go covers both directions and an unterminated final line.
    let lines = "one\ntwo\nthree\nfour"
    for (point, sequence, expected) in [(4, "V", "two\n"), (4, "Vj", "two\nthree\n"),
                                         (8, "Vk", "two\nthree\n"), (14, "V", "four")] {
        show(lines, at: point); keys(sequence)
        check(editor.mode == .visualLine && selected() == expected, "line range for \(sequence) from \(point)")
        keys("y")
        check(editor.mode == .normal && editor.string == lines && pasteboard.string(forType: .string) ==
              (expected.hasSuffix("\n") ? expected : expected + "\n"), "line yank preserves text and exits")
    }
    show(lines, at: 4); keys("Vjd")
    check(editor.mode == .normal && editor.string == "one\nfour" && pasteboard.string(forType: .string) == "two\nthree\n",
          "visual delete removes only the two middle lines and updates the clipboard")
    keys("P"); text(lines, "P restores deleted lines from the system clipboard")
    show("abcdef", at: 1); keys("vld")
    check(pasteboard.string(forType: .string) == "bc", "character delete copies the exact selection")
    copy("later copy"); keys("P")
    text("alater copydef", "paste uses the latest clipboard contents")
    show("a👩‍💻bc", at: 1); keys("2x")
    check(pasteboard.string(forType: .string) == "👩‍💻b", "counted x copies whole composed characters")
    pasteboard.clearContents(); keys("p")
    text("ac", "an empty clipboard cannot paste stale deleted text")
    show("abc\ndef"); editor.setSelectedRange(NSRange(location: 1, length: 4)); keys("x")
    check(pasteboard.string(forType: .string) == "bc\nd", "x copies a native selection")
    show("one\r\n", at: 5); keys("dd")
    check(pasteboard.string(forType: .string) == "\r\n", "deleting the last empty row copies its separator")
    show("first second"); keys("v4lc")
    check(pasteboard.string(forType: .string) == "first" && editor.mode == .insert,
          "visual change keeps PA3 clipboard behavior")
    escape()
    show("one\ntwo\nthree", at: 4); keys("Vj"); escape(); keys("V")
    check(selected() == "three", "Escape resets the old line anchor")

    // Veda visual_find_till_test.go, plus command-like targets and grapheme boundaries.
    for (motion, expected) in [("t)", "abc(def"), ("f)", "abc(def)"), ("fd", "abc(d"),
                               ("fZ", "a"), ("f3", "abc(def) 3")] {
        show("abc(def) 3\nZ"); keys("v" + motion)
        check(editor.mode == .visual && selected() == expected && !editor.hasPendingCommand,
              "visual \(motion) consumes its target on this line")
    }
    show("a👩‍💻bc"); keys("vtb")
    check(selected() == "a👩‍💻", "t stops on a whole composed character")
    show("abc(def) ghi"); keys("Vt)v")
    check(selected() == "abc(def", "Visual Line retains the till endpoint when switching modes")
    show("a b"); keys("vf"); escape()
    check(editor.mode == .normal && !editor.hasPendingCommand, "Escape clears a pending visual find")
    show("a bc"); keys("i")
    editor.insertText("X", replacementRange: editor.selectedRange())
    press("\u{f703}", code: 124, flags: .shift)
    check(editor.mode == .visual && selected() == "a ", "Shift-Right starts at the Insert caret")
    escape(); keys("u"); text("a bc", "Shift-arrow finishes the Insert undo group")

    // Veda TestIndentWithVisualMode, including counts typed after selection.
    show("line1\nline2\nline3"); keys("Vj3>>")
    text("            line1\n            line2\nline3", "3>> indents both lines by three levels")
    check(editor.mode == .visualLine && editor.selectedRange().location == 0, "indent stays visual at the selection start")
    escape(); check(editor.selectedRange().location == 0, "indent cursor returns to column zero")
    keys("u"); text("line1\nline2\nline3", "counted indent is one undo step")
    show("        one\n        two\n    three"); keys("Vj2<<")
    text("one\ntwo\n    three", "2<< removes two levels from both lines")
    show("one\n\ntwo"); keys("vG>>")
    text("    one\n    \n    two", "character selection indents every touched line")
    show("const value;"); keys("v4l"); press("u", flags: .option)
    check(selected() == "CONST" && editor.mode == .visual, "uppercasing keeps Visual active")
    press("l", flags: .option); text("const value;", "lowercase uses the same selection")
    show("straße\nnext"); keys("V"); press("u", flags: .option)
    check(editor.mode == .visualLine && selected() == "STRASSE\n", "case expansion preserves logical selection")

    // Veda move_lines_test.go. Keep anchor direction, separators and undo granularity.
    show(lines, at: 4); keys("Vj"); press("\u{f701}", code: 125, flags: .control)
    text("one\nfour\ntwo\nthree", "Control-Down moves both lines together")
    check(editor.mode == .visualLine && selected() == "two\nthree", "the selection follows the moved lines")
    press("\u{f701}", code: 125, flags: .control)
    text("one\nfour\ntwo\nthree", "moving past the bottom is a no-op")
    escape(); keys("u"); text(lines, "one undo restores the block")
    show("a\r\nb\r\nc\r\nd\r\n", at: 6); keys("Vk")
    press("\u{f700}", code: 126, flags: .option)
    text("b\r\nc\r\na\r\nd\r\n", "Option-Up moves a reversed CRLF selection")
    check(selected() == "b\r\nc\r\n", "reversed line block stays selected")
    escape(); check(editor.selectedRange().location == 0, "reverse selection retains its moving endpoint")
    show("~~~cpp\n  int a;\nint b;\nint c;\n~~~", at: 7)
    keys("Vj"); press("/", code: 44, flags: .control)
    text("~~~cpp\n  // int a;\n// int b;\nint c;\n~~~", "Control-/ comments selected fenced code")
    press("/", code: 44, flags: .control)
    text("~~~cpp\n  int a;\nint b;\nint c;\n~~~", "Control-/ toggles comments without reselecting")
    show("prose\nsecond"); keys("Vj"); press("/", code: 44, flags: .control)
    text("prose\nsecond", "plain prose has no code comment prefix")
    show("|Name|Positions|\n|---|---:|\n|Q1|977|", at: 29); keys("v5ly")
    check(pasteboard.string(forType: .string) == "Q1|977", "table selection yanks exact Markdown source")

    show("a👩‍💻be\u{301}d", at: 1)
    keys("v")
    check(editor.mode == .visual && selected() == "👩‍💻", "v starts on a complete emoji")
    keys("2l")
    check(selected() == "👩‍💻be\u{301}", "visual counts include both ends and combining marks")
    keys("3h")
    check(selected() == "a👩‍💻", "moving back through the anchor reverses the selection")
    keys("ol")
    check(selected() == "a👩‍💻b", "o switches the moving endpoint")
    keys("y")
    check(editor.mode == .normal && editor.selectedRange() == NSRange(location: 0, length: 0)
          && pasteboard.string(forType: .string) == "a👩‍💻b" && editor.undoManager?.canUndo == false,
          "visual yank copies the selection without an undo step")
    keys("vld"); text("be\u{301}d", "visual delete removes two composed characters")
    keys("u"); text("a👩‍💻be\u{301}d", "visual delete undoes once")

    show("abcde\nx\n12345", at: 3)
    keys("vj")
    check(selected() == "de\nx", "visual j clamps to a shorter line")
    press("\u{f701}", code: 125)
    check(selected() == "de\nx\n1234", "Down recovers the preferred column")
    keys("V")
    check(editor.mode == .visualLine && selected() == editor.string, "V expands to logical lines")
    keys("v"); escape()
    check(editor.mode == .normal && editor.selectedRange() == NSRange(location: 11, length: 0),
          "switching back and escaping keeps the moving endpoint")
    keys("Vgg")
    check(selected() == editor.string, "Vgg extends upward to the first line")
    keys("y")
    check(pasteboard.string(forType: .string) == "abcde\nx\n12345\n", "V yank at EOF is linewise")

    let visualParagraph = String(repeating: "wrapped text ", count: 10)
    show("first\n" + visualParagraph + "\n\nlast", at: 9)
    keys("Vj")
    check(selected() == visualParagraph + "\n\n", "Vj selects a wrapped paragraph and a blank line")
    let dictation = TaskDictationInsertion(text: editor.string, selection: editor.selectionForReplacement)
    check(dictation.applying("new") == "first\nnew\nlast", "line dictation preserves the next line")
    keys("c")
    check(editor.mode == .insert, "visual line change enters Insert")
    editor.insertText("new", replacementRange: editor.selectedRange()); escape()
    text("first\nnew\nlast", "line change preserves the following line")
    keys("u"); text("first\n" + visualParagraph + "\n\nlast", "line change and typing undo together")
    show("one\ntwo\nthree", at: 4)
    keys("VGx"); text("one", "line deletion through EOF removes the preceding separator")
    show("one\n", at: 4)
    keys("Vd"); text("one", "deleting the final empty line removes its newline")
    show(""); keys("V"); escape()
    check(editor.mode == .normal && editor.selectedRange().length == 0, "empty document supports Visual Line")

    show("one two three", at: 4)
    keys("vwc")
    editor.insertText("T", replacementRange: editor.selectedRange()); escape()
    text("one Three", "visual word motion includes the next word's first character")
    keys("u"); text("one two three", "visual change is a single undo step")
    show("abc\ndef\nghi")
    keys("2V>>"); text("    abc\n    def\nghi", "visual indentation covers selected lines")
    escape(); keys("u"); text("abc\ndef\nghi", "visual indentation undoes as one edit")
    show("abc\ndef\nghi")
    copy("replacement"); keys("Vjp"); text("replacement\nghi", "line paste preserves the next line")
    show("abc\r\ndef")
    keys("Vp"); text("replacement\r\ndef", "line paste preserves CRLF")
    show("alpha beta", at: 6)
    keys("v$"); press("u", flags: .option); text("alpha BETA", "visual case conversion uses just the selection")
    keys("v"); show("b")
    check(editor.mode == .normal && editor.selectedRange().length == 0, "document changes exit Visual")

    show("a👩‍💻b\nnext", at: ("a👩‍💻" as NSString).length)
    press("c"); press("\u{f702}", code: 123)
    check(editor.mode == .insert, "c then Left enters Insert mode")
    text("ab\nnext", "c then Left removes the preceding composed character")
    editor.insertText("X", replacementRange: editor.selectedRange()); escape()
    text("aXb\nnext", "replacement goes at the removed character")
    press("u"); text("a👩‍💻b\nnext", "c then Left and replacement undo together")

    show("abc\nnext", at: 1)
    press("c"); press("\u{f703}", code: 124)
    editor.insertText("X", replacementRange: editor.selectedRange()); escape()
    text("aXc\nnext", "c then Right changes the character under the cursor")
    press("l"); press(".")
    text("aXX\nnext", "dot repeats c then Right at the last character")

    show("abc\n\nnext", at: 4)
    press("c"); press("\u{f702}", code: 123)
    check(editor.mode == .normal && !editor.hasPendingCommand, "c then Left cancels at line start")
    press("c"); press("\u{f703}", code: 124); press(".")
    text("abc\n\nnext", "c then arrows and dot preserve the newline on an empty line")

    let deletions: [(String, Int, String, String)] = [
        ("one\ntwo\nthree", 9, "dd", "one\ntwo"),
        ("one\ntwo\n", 8, "dd", "one\ntwo"),
        ("\n", 1, "dd", ""),
        ("one\n\n", 5, "dd", "one\n"),
        ("one\ntwo\nthree", 4, "2dd", "one"),
        ("one\ntwo\n", 4, "2dd", "one"),
        ("one\ntwo\nthree", 0, "99dd", ""),
        ("one\r\ntwo\r\nthree", 11, "dd", "one\r\ntwo"),
        ("one\r\n", 5, "dd", "one"),
        ("one\u{2028}two", 5, "dd", "one"),
        ("Title\n👨‍👩‍👧‍👦\nlast", 19, "dd", "Title\n👨‍👩‍👧‍👦")
    ]
    for (body, point, command, expected) in deletions {
        show(body, at: point); keys(command)
        text(expected, "\(command) removes whole final logical lines")
        check(editor.visibleLineNumbers.last?.number == 1 + expected.filter { $0.isNewline }.count,
              "the visible gutter loses the deleted line")
        press("u"); text(body, "whole-line deletion undoes as one edit")
        press("U"); text(expected, "whole-line deletion redoes without a phantom line")
    }
    show("one\ntwo\nthree\nfour\nfive", at: 14) // line 4 ("four")
    keys("dd")
    text("one\ntwo\nthree\nfive", "dd on interior line 4 deletes line 4")
    check(editor.selectedRange().location == 14, "dd on interior line 4 stays on line 4 ('five'), got \(editor.selectedRange().location)")
    keys("dd")
    text("one\ntwo\nthree", "dd on new final line 4 deletes line 4")
    check(editor.selectedRange().location == 8, "dd on final line moves up to line 3 ('three'), got \(editor.selectedRange().location)")

    // Escape cancels pending operator/count without executing or leaking count.
    show("abcdef", at: 0)
    keys("d3"); escape(); press("x")
    text("bcdef", "Escape cancels pending operator and infix count")

    // Normal-mode cursor clamping after dw, dW, d$, D, and whitespace-only J.
    show("Hello world", at: 6); keys("dw")
    text("Hello ", "dw at end of line deletes last word")
    check(editor.selectedRange().location == 5, "dw clamps Normal cursor to last character, got \(editor.selectedRange().location)")
    show("Hello world", at: 6); keys("d$")
    text("Hello ", "d$ deletes to end of line")
    check(editor.selectedRange().location == 5, "d$ clamps Normal cursor to last character, got \(editor.selectedRange().location)")
    show("one\n   ", at: 0); press("J")
    text("one", "J onto whitespace-only line removes blank tail")
    check(editor.selectedRange().location == 2, "J onto whitespace-only line clamps cursor to last character, got \(editor.selectedRange().location)")
    show("keep", at: 0); press("x"); show("", at: 0); press("D")
    check(editor.undoManager?.canUndo == false, "D on an empty line does not record a no-op undo step")

    show("a\nb\nc\nd\ne\nf\ng")
    keys("2d3d"); text("g", "prefix and infix counts multiply")

    for (body, point, command, cleared) in [
        ("one\ntwo\nthree", 5, "cc", "one\n\nthree"),
        ("one\ntwo", 5, "cc", "one\n"),
        ("one\ntwo\nthree", 4, "2cc", "one\n"),
        ("one\ntwo\nthree", 0, "2cc", "\nthree")
    ] {
        show(body, at: point); keys(command)
        text(cleared, "\(command) preserves one empty line for replacement text")
        check(editor.mode == .insert, command + " enters Insert")
        editor.insertText("new", replacementRange: editor.selectedRange())
        escape(); press("u")
        text(body, command + " and its typed replacement undo together")
    }
    for (body, point, command, expected) in [
        ("hello_world next", 4, "dw", "next"),
        ("hello_world next", 4, "dW", "hell next"),
        ("alpha\nbeta", 2, "dw", "\nbeta"),
        ("a   b", 2, "dw", "a b"),
        ("a... b", 2, "dw", "a.. b"),
        ("alpha beta gamma", 2, "2dw", "gamma")
    ] {
        show(body, at: point); keys(command); text(expected, command + " uses Veda word boundaries")
        press("u"); text(body, command + " undoes exactly")
    }
    for (command, expected) in [("cw", " next"), ("cW", "hell next"), ("C", "hell"), ("c$", "hell")] {
        let body = "hello_world next"
        show(body, at: 4); keys(command); text(expected, command + " clears the expected text")
        editor.insertText("X", replacementRange: editor.selectedRange()); escape(); press("u")
        text(body, command + " and insertion form one undo group")
    }
    show("alpha beta gamma", at: 2); keys("2cw"); text(" gamma", "counted cw leaves trailing separator untouched"); escape()
    show("a b c d e f g"); keys("2d3w"); text("g", "word operator counts multiply")

    func highlightedRange(at point: Int) -> NSRange? {
        var range = NSRange()
        let full = NSRange(location: 0, length: editor.string.utf16.count)
        guard let color = editor.layoutManager?.temporaryAttribute(.backgroundColor, atCharacterIndex: point,
                                                                   longestEffectiveRange: &range, in: full) as? NSColor,
              color == PaperTheme.selection else { return nil }
        return range
    }
    let words = "🌿 alpha  beta\ngamma\nlast"
    let alpha = (words as NSString).range(of: "alpha").location
    show(words, at: alpha + 2); keys("yw")
    check(highlightedRange(at: alpha) == (words as NSString).range(of: "alpha  ")
          && pasteboard.string(forType: .string) == "alpha  ", "yw highlights the copied word and spaces after Unicode")
    check(editor.selectedRange() == NSRange(location: alpha + 2, length: 0) && editor.undoManager?.canUndo == false,
          "yank feedback neither selects text nor creates an undo step")
    keys("yW")
    check(highlightedRange(at: alpha) == nil && highlightedRange(at: alpha + 2) == (words as NSString).range(of: "pha"),
          "yW replaces the previous highlight with only the word suffix")
    keys("y$")
    check(highlightedRange(at: alpha + 2) == (words as NSString).range(of: "pha  beta"), "y$ stops before the newline")
    keys("2yy")
    check(highlightedRange(at: 0) == (words as NSString).range(of: "🌿 alpha  beta\ngamma\n"), "2yy highlights both copied lines")
    show("one\ntwo", at: 5)
    check(highlightedRange(at: 0) == nil, "changing documents clears the yank highlight")
    keys("yy")
    check(pasteboard.string(forType: .string) == "two\n", "yy on the last line copies linewise")
    check(editor.selectedRange().location == 5 && editor.string == "one\ntwo", "yy preserves text and cursor")
    check(highlightedRange(at: 5) == NSRange(location: 4, length: 3), "yy excludes the synthetic final newline from the highlight")
    show("alpha beta"); keys("yw"); press("x")
    check(highlightedRange(at: 0) == nil, "editing clears yank feedback immediately")
    for (body, point, command, clipboard, expected, cursor) in [
        ("ABC\nDEF", 5, "p", "123", "ABC\nDE123F", 8),
        ("ABC\nDEF", 5, "P", "123", "ABC\nD123EF", 7),
        ("a\nb", 0, "p", "new\n", "a\nnew\nb", 0),
        ("a\nb", 2, "P", "new\n", "a\nnew\nb", 6),
        ("a", 0, "p", "new\n", "a\nnew\n", 6),
        ("a\nb", 0, "2p", "new\n", "a\nnew\nnew\nb", 0),
        ("👨‍👩‍👧‍👦x", 0, "p", "é", "👨‍👩‍👧‍👦éx", 11)
    ] {
        show(body, at: point); copy(clipboard); keys(command)
        text(expected, command + " chooses linewise or characterwise placement")
        check(editor.selectedRange().location == cursor, command + " leaves the cursor at its intended position")
        press("u"); text(body, command + " undoes as one edit")
    }
    show("one\ntwo", at: 1); keys("yy"); press("p"); text("one\none\ntwo", "yy followed by p duplicates the whole line")
    show("ABC"); editor.setSelectedRange(NSRange(location: 1, length: 1)); copy("xyz"); press("p")
    text("AxyzC", "modal paste still replaces an explicit native selection")

    for (body, command, expected) in [
        ("one\n  two", "J", "one two"), ("one \n\ttwo", "J", "one two"),
        ("one\n   ", "J", "one"), ("\n  two", "J", "two"),
        ("one\r\n two", "J", "one two"), ("one\ntwo\nthree", "2J", "one two three")
    ] {
        show(body); keys(command); text(expected, command + " joins without stray indentation or duplicate spaces")
        press("u"); text(body, command + " undoes the complete join")
    }

    for (body, point, command, expected) in [
        ("foo_bar next", 0, "w", 8), ("foo_bar next", 0, "W", 3),
        ("foo_bar next", 4, "B", 0), ("hello, world! foo-bar", 17, "b", 14),
        ("alpha\nbeta", 0, "w", 4), ("alpha\nbeta", 4, "w", 6),
        ("a... b", 1, "w", 2), ("alpha", 0, "$", 4),
        ("a\nb", 0, "h", 0), ("a\nb", 0, "l", 0),
        ("first\nlast\n", 0, "G", 9)
    ] {
        show(body, at: point); keys(command)
        check(editor.selectedRange().location == expected, "\(command) moves to \(expected), got \(editor.selectedRange().location)")
        text(body, command + " leaves text untouched")
    }
    let wrapped = String(repeating: "word ", count: 40) + "\nnext"
    show(wrapped, at: 80); keys("0"); check(editor.selectedRange().location == 0, "0 reaches logical line start across wrapping")
    keys("$"); check(editor.selectedRange().location == 199, "$ reaches the last character of the logical wrapped line")
    keys("A"); check(editor.selectedRange().location == 200 && editor.mode == .insert, "A appends at logical line end"); escape()
    show("\nnext"); keys("a"); check(editor.selectedRange().location == 0, "a on an empty line does not cross its newline"); escape()
    show("A 👨‍👩‍👧‍👦"); keys("A"); escape()
    check(editor.selectedRange().location == 2, "Escape from Insert moves back one whole Unicode character")
    for (body, point, command, expected) in [
        ("  one\ntwo", 2, "o", "  one\n  \ntwo"),
        ("  one\ntwo", 6, "O", "  one\n  \ntwo"),
        ("  one", 2, "O", "\n  one")
    ] {
        show(body, at: point); keys(command); text(expected, command + " uses Veda's plain-text indentation context")
        editor.insertText("X", replacementRange: editor.selectedRange()); escape(); press("u")
        text(body, command + " and typing undo as one Insert session")
    }
    show("  one", at: 5); press("i"); press("\r", code: 36)
    text("  one\n  ", "Insert Return carries plain-text indentation")
    escape(); press("u"); text("  one", "Return and indentation undo together")
    show("abcdef"); press("x"); press("x"); keys("2u"); text("abcdef", "counted undo restores separate edits")
    keys("2U"); text("cdef", "counted redo reapplies separate edits")
    press("u"); press("u"); press("2"); press("r", flags: .control)
    text("cdef", "the PA3 Control-R redo alias honors a count")
    press("u", flags: .option); text("cdef", "unimplemented Option-U does not accidentally undo")
    show("a\nb", at: 2); press("\u{f702}", code: 123)
    check(editor.selectedRange().location == 2, "plain Normal Left does not cross a logical line boundary")
    show("abc"); editor.setSelectedRange(NSRange(location: 0, length: 2)); press("\u{f703}", code: 124)
    check(editor.selectedRange().location == 2, "native Right collapses an explicit selection")

    // Repeat last change (.) across deletes, changes, inserts, counts, and documents.
    let fresh = TaskModalTextView(frame: NSRect(x: 0, y: 0, width: 320, height: 500))
    fresh.isRichText = false; fresh.allowsUndo = true
    fresh.display(documentID: "repeat-empty", body: "Hello World")
    fresh.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                         windowNumber: 0, context: nil, characters: ".", charactersIgnoringModifiers: ".",
                                         isARepeat: false, keyCode: 47)!)
    check(fresh.string == "Hello World", ". with no prior edit leaves text untouched")

    show("one\ntwo\nthree\nfour", at: 0)
    keys("dd."); text("three\nfour", ". repeats dd")
    press("u"); text("two\nthree\nfour", "repeated dd undoes in one step")

    show("1 2 3 4 5 6 7 8 9 10 11 12 13", at: 0)
    keys("2d3w."); text("13", ". preserves multiplied operator count (2d3w -> 6 words)")

    show("word1 word2 word3 word4", at: 0)
    keys("dw"); keys("2."); text("word4", "explicit count on . overrides recorded count")

    show("Line 1 text\nLine 2 text\nLine 3 text", at: 5)
    keys("D"); editor.setSelectedRange(NSRange(location: 11, length: 0)); keys(".")
    text("Line \nLine \nLine 3 text", ". repeats D across lines")

    show("abcdef", at: 0)
    keys("2x."); text("ef", ". repeats counted x")

    show("Hello World", at: 5)
    press("i"); editor.insertText(",", replacementRange: editor.selectedRange()); escape()
    text("Hello, World", "initial insert records repeatable text")
    keys("$."); text("Hello, Worl,d", ". repeats i insertion at new cursor")

    // Repeat insert across documents (like Veda's repeat across buffers).
    show("Buffer2", at: 6)
    keys("."); text("Buffer,2", ". repeats last edit across tasks")

    show("one\ntwo", at: 0)
    press("A"); editor.insertText("!", replacementRange: editor.selectedRange()); escape()
    keys("j."); text("one!\ntwo!", ". repeats A append at end of next line")

    show("one\ntwo", at: 0)
    press("I"); editor.insertText("- ", replacementRange: editor.selectedRange()); escape()
    keys("j."); text("- one\n- two", ". repeats I insert at start of next line")

    show("  first\n    second", at: 2)
    press("o"); editor.insertText("item", replacementRange: editor.selectedRange()); escape()
    text("  first\n  item\n    second", "initial o with text")
    editor.setSelectedRange(NSRange(location: 19, length: 0)) // on "    second"
    keys("."); text("  first\n  item\n    second\n    item", ". repeats o carrying target line indentation")

    show("alpha beta gamma", at: 0)
    keys("cw"); editor.insertText("X", replacementRange: editor.selectedRange()); escape()
    text("X beta gamma", "initial cw replacement")
    keys("w."); text("X X gamma", ". repeats cw with replacement text")
    press("u"); text("X beta gamma", "repeated cw undoes in one step")

    show("one\ntwo\nthree", at: 0)
    keys("cc"); editor.insertText("NEW", replacementRange: editor.selectedRange()); escape()
    keys("j."); text("NEW\nNEW\nthree", ". repeats cc with replacement text")

    show("a\nb\nc", at: 0)
    keys("J."); text("a b c", ". repeats J join")

    show("AB", at: 0); copy("x")
    keys("p."); text("AxxB", ". repeats p")

    show("ABCD", at: 0)
    keys("x"); keys("yy"); keys(".")
    text("CD", "yy does not clobber the repeatable last change")

    // Indentation: always 4 spaces (Tab, Shift-Tab, Return/o/O tab expansion, >>, <<, and . repeat).
    show("int main() {", at: 12)
    press("i")
    press("\r", code: 36)
    press("\t", code: 48)
    editor.insertText("if (ok) {", replacementRange: editor.selectedRange())
    press("\r", code: 36)
    press("\t", code: 48)
    editor.insertText("return 0;", replacementRange: editor.selectedRange())
    escape()
    text("int main() {\n    if (ok) {\n        return 0;",
         "Tab in Insert mode inserts 4 spaces (never tabs) and Return carries 4-space indentation")
    check(!editor.string.contains("\t"), "Tab indentation produces spaces only, never tab characters")

    show("        return 0;", at: 10)
    press("i")
    press("\t", code: 48, flags: .shift)
    text("    return 0;", "Shift-Tab in Insert mode removes 4 leading spaces")
    check(editor.selectedRange().location == 6, "Shift-Tab keeps caret aligned after unindenting")
    press("\t", code: 48, flags: .shift)
    text("return 0;", "second Shift-Tab unindents to column 0")
    press("\t", code: 48, flags: .shift)
    text("return 0;", "Shift-Tab at column 0 is a safe no-op")
    escape()

    show("\tint x;", at: 6)
    press("o"); editor.insertText("int y;", replacementRange: editor.selectedRange()); escape()
    text("\tint x;\n    int y;", "o expands legacy tab indentation to 4 spaces")

    show("one\ntwo\nthree", at: 0)
    keys(">>")
    text("    one\ntwo\nthree", ">> indents line by 4 spaces")
    check(editor.selectedRange().location == 4, ">> places cursor on first non-whitespace character")
    keys(".")
    text("        one\ntwo\nthree", ". repeats >>")
    keys("<<")
    text("    one\ntwo\nthree", "<< unindents line by 4 spaces")
    keys(".")
    text("one\ntwo\nthree", ". repeats <<")
    keys("2>>")
    text("    one\n    two\nthree", "2>> indents two lines by 4 spaces")
    press("u")
    text("one\ntwo\nthree", "2>> undoes in one step")
    press("\t", code: 48)
    text("one\ntwo\nthree", "Tab in Normal mode leaves text untouched")

    return failures
}
