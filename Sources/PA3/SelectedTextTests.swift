import Foundation
import ApplicationServices

func runSelectedTextTests() -> [String] {
    var failures: [String] = []
    func check(_ condition: Bool, _ name: String) {
        if !condition { failures.append("selection: " + name) }
    }
    struct Node {
        var text: String? = nil
        var children: [Int] = []
    }
    func read(_ tree: [Int: Node], limit: Int = 3000) throws -> String? {
        try SelectedText.collect(from: 0, nodeLimit: limit, isSame: ==) { id in
            guard let node = tree[id] else { throw SelectedText.ReadFailure.incomplete }
            return (node.text, node.children)
        }
    }
    func rejects(_ failure: SelectedText.ReadFailure, _ name: String, _ body: () throws -> String?) {
        switch Result(catching: body) {
        case .success: failures.append("selection: " + name)
        case .failure(let error): check(error as? SelectedText.ReadFailure == failure, name + " (wrong error)")
        }
    }
    do {
        var requests: [String] = [], waits: [TimeInterval] = []
        let focus = SelectedText.focusedElement(bundleID: "com.openai.codex", query: { name -> String? in
            requests.append(name)
            if name == kAXRoleAttribute { return "AXApplication" }
            return requests.count >= 3 ? "AXWebArea" : nil
        }, wait: { waits.append($0) })
        check(focus == "AXWebArea" && waits.count == 1 &&
              requests == [kAXRoleAttribute, kAXFocusedUIElementAttribute, kAXFocusedUIElementAttribute],
              "Codex activates the web tree before reading asynchronously published focus")
        waits = []
        let ready = SelectedText.focusedElement(bundleID: "com.openai.codex", query: { $0 }, wait: { waits.append($0) })
        check(ready == kAXFocusedUIElementAttribute && waits.isEmpty, "ready Codex focus needs no wait")
        let missing = SelectedText.focusedElement(bundleID: "com.openai.codex", query: { _ -> String? in nil },
                                                  wait: { waits.append($0) })
        check(missing == nil && waits.reduce(0, +) < 0.3, "missing Codex focus leaves time for the window fallback")
        requests = []
        _ = SelectedText.focusedElement(bundleID: "com.microsoft.Outlook", query: { name -> String? in
            requests.append(name)
            return nil
        }, wait: { _ in check(false, "native apps should not wait for web focus") })
        check(requests == [kAXFocusedUIElementAttribute], "native apps keep immediate window fallback")

        // Outlook can expose no focused element, requiring a window scan through
        // many unrelated controls before the message's selection is reached.
        var outlook = [0: Node(children: Array(1...600))]
        for id in 1...599 { outlook[id] = Node() }
        outlook[600] = Node(text: "Selected message text.")
        check(try SelectedText.collect(from: 0, isSame: ==) { id in
            let node = outlook[id]!
            return (node.text, node.children)
        } == "Selected message text.", "window scan reaches selection after hundreds of Outlook controls")

        let marker = "opaque marker" as CFString
        var emptyRange = CFRange(location: 0, length: 0)
        let emptyValue = AXValueCreate(.cfRange, &emptyRange)!
        let webText = "Partial first paragraph.\n\nLast selected paragraph 🙂."
        let webSelection = try SelectedText.selection(attribute: { name in
            if name == "AXSelectedTextMarkerRange" { return marker }
            if name == kAXSelectedTextRangeAttribute { return emptyValue }
            return nil
        }, parameterized: { name, value in
            check(name == "AXStringForTextMarkerRange" && CFEqual(value, marker), "opaque marker is passed to the document")
            return webText
        })
        check(webSelection == webText, "web marker selection works with an empty ordinary range")
        check(try SelectedText.selection(attribute: { _ in marker }, parameterized: { _, _ in nil }) == "opaque marker",
              "standard selected text takes priority")
        check(try SelectedText.selection(attribute: { name in
            name == "AXSelectedTextMarkerRange" ? marker : nil
        }, parameterized: { _, _ in "" }) == nil, "collapsed web selection does not read the document")
        var range = CFRange(location: 1, length: 2)
        let rangeValue = AXValueCreate(.cfRange, &range)!
        check(try SelectedText.selection(attribute: { name in
            if name == "AXSelectedTextMarkerRange" { return marker }
            if name == kAXSelectedTextRangeAttribute { return rangeValue }
            if name == kAXValueAttribute { return "A🙂B" as CFString }
            return nil
        }, parameterized: { _, _ in nil }) == "🙂", "unsupported marker lookup retains UTF-16 range fallback")

        // Apple article views expose each selected paragraph as a sibling AXStaticText.
        let paragraphs = (1...8).map { "Selected paragraph \($0)." }
        var article = [0: Node(children: Array(1...8))]
        for (index, paragraph) in paragraphs.enumerated() { article[index + 1] = Node(text: paragraph) }
        let text = try read(article)
        check(text == paragraphs.joined(separator: "\n\n"), "all eight selected paragraphs reach narration")
        let planned = try NarrationText.plan(NarrationInput(text: text ?? ""))
        check(planned.map(\.text) == paragraphs, "narration includes the last selected paragraph")
        check(planned.dropLast().allSatisfy { $0.pauseAfter == 0.65 }, "paragraph boundaries retain narration pauses")

        check(try read([
            0: Node(children: [1, 2]), 1: Node(children: [3]),
            2: Node(text: "Second."), 3: Node(text: "First.")
        ]) == "First.\n\nSecond.", "nested paragraphs remain in reading order")

        check(try read([
            0: Node(children: [1, 2]),
            1: Node(text: "First.\n\nSecond.", children: [3, 4]),
            2: Node(text: "Third."), 3: Node(text: "First."), 4: Node(text: "Second.")
        ]) == "First.\n\nSecond.\n\nThird.", "parent selection is not repeated by descendants")

        check(try read([
            0: Node(children: [1, 2]), 1: Node(text: "Again."), 2: Node(text: "Again.")
        ]) == "Again.\n\nAgain.", "identical paragraphs in different elements are preserved")

        check(try read([
            0: Node(children: [1, 2, 3]), 1: Node(text: "First."),
            2: Node(children: [0, 1, 4]), 3: Node(text: "Third."), 4: Node(text: "Second.")
        ]) == "First.\n\nSecond.\n\nThird.", "shared elements and cycles do not duplicate selection")

        check(try read([0: Node(children: [1, 2]), 1: Node(), 2: Node(text: " \n ")]) == nil,
              "empty selections do not narrate unselected content")
        check(try read([0: Node(children: [1, 2]), 1: Node(text: " \n "), 2: Node(text: "Selected.")]) == "Selected.",
              "whitespace-only selections add no empty paragraphs")

        check(try read([
            0: Node(children: [1, 2]),
            1: Node(text: SelectedText.substring("Before 🙂 first.", range: CFRange(location: 7, length: 9))),
            2: Node(text: SelectedText.substring("Last. After", range: CFRange(location: 0, length: 5)))
        ]) == "🙂 first.\n\nLast.", "partially selected edge paragraphs exclude unselected text")

        check(try read([0: Node(children: [1, 2]), 1: Node(text: "One."), 2: Node(text: "Two.")], limit: 3) == "One.\n\nTwo.",
              "a selection exactly at the traversal limit is complete")
        let withinLimit = try read([
            0: Node(children: [1, 2]), 1: Node(text: String(repeating: "a", count: 49_999)),
            2: Node(text: String(repeating: "b", count: 49_999))
        ])
        check(withinLimit?.count == 100_000, "combined character limit includes paragraph separators")
    } catch { failures.append("selection: unexpected read failure \(error)") }

    rejects(.tooLarge, "web marker selection obeys character limit") {
        try SelectedText.selection(attribute: { name in
            name == "AXSelectedTextMarkerRange" ? "marker" as CFString : nil
        }, parameterized: { _, _ in String(repeating: "a", count: 100_001) })
    }
    rejects(.incomplete, "node limit must not silently return the first paragraph") {
        try read([0: Node(children: [1, 2]), 1: Node(text: "One."), 2: Node(text: "Two.")], limit: 2)
    }
    rejects(.incomplete, "an inaccessible node must not silently truncate the selection") {
        try read([0: Node(children: [1, 2]), 1: Node(text: "One.")])
    }
    rejects(.tooLarge, "combined selection cannot exceed the character limit") {
        try read([
            0: Node(children: [1, 2]), 1: Node(text: String(repeating: "a", count: 50_000)),
            2: Node(text: String(repeating: "b", count: 50_000))
        ])
    }
    return failures
}
