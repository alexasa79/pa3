import AppKit
import ScreenCaptureKit

/// Exercises the hosted Notes editor in a visible window with an isolated note.
@MainActor
func runTaskScrollLiveCheck() async throws -> [String] {
    guard #available(macOS 14.4, *) else { return ["live window capture requires macOS 14.4"] }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let defaults = UserDefaults(suiteName: root.lastPathComponent)!
    let project = root.appendingPathComponent("Work/Scrolling")
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: root)
        defaults.removePersistentDomain(forName: root.lastPathComponent)
    }
    let lines = (1...240).map { "  Fixture row \($0)" }
    try lines.joined(separator: "\n").write(to: project.appendingPathComponent("2025-01-01T12-00-00.md"),
                                           atomically: true, encoding: .utf8)
    let dictation = DictationController(transcriber: TranscriberService(), preferences: defaults)
    let model = TaskManagerModel(kind: .notes, dictation: dictation, databaseURL: root, preferences: defaults)
    await model.open()
    model.selectProject("Work/Scrolling")
    let manager = TaskManagerWindow(model: model)
    guard let window = manager.window else { return ["missing Notes window"] }
    manager.present()
    defer { manager.hide(); model.stopMonitoring() }
    model.activatePane(.description)
    try await Task.sleep(for: .milliseconds(400))
    guard let editor = model.editor, let clip = editor.enclosingScrollView?.contentView,
          window.firstResponder === editor, editor.string.hasPrefix(lines[0]) else { return ["fixture failed to focus"] }
    // Keep the fixture caret drawn if another app regains desktop focus.
    (window as? TaskNavigationWindow)?.usesBackgroundTestFocus = true
    let content = try await SCShareableContent.currentProcess
    guard let fixture = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) else {
        return ["fixture window unavailable for frame capture"]
    }
    let filter = SCContentFilter(desktopIndependentWindow: fixture)
    let config = SCStreamConfiguration()
    config.ignoreShadowsSingleWindow = true
    config.width = Int(window.frame.width)
    config.height = Int(window.frame.height)
    config.showsCursor = false

    // Each line starts with two spaces. In Normal mode the first cell should
    // contain the block cursor and the second should show the paper behind it.
    func paintedCaret() async throws -> Bool {
        guard let caret = editor.normalCursorRect, editor.visibleRect.contains(caret) else { return false }
        let point = editor.convert(NSPoint(x: caret.midX, y: caret.midY), to: nil)
        let x = Int(point.x), y = Int(window.frame.height - point.y)
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        let bitmap = NSBitmapImageRep(cgImage: image)
        let neighbor = x + Int(editor.textGrid.cellWidth.rounded())
        guard x >= 0, neighbor < image.width, y >= 0, y < image.height,
              let block = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
              let paper = bitmap.colorAt(x: neighbor, y: y)?.usingColorSpace(.deviceRGB) else { return false }
        return abs(block.redComponent - paper.redComponent) > 0.15
    }
    func post(down: Bool, repeated: Bool, release: Bool = false) {
        let chars = down ? "\u{f701}" : "\u{f700}"
        let event = NSEvent.keyEvent(with: release ? .keyUp : .keyDown, location: .zero,
            modifierFlags: [.numericPad, .function], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: chars,
            charactersIgnoringModifiers: chars, isARepeat: repeated, keyCode: down ? 125 : 126)!
        NSApp.postEvent(event, atStart: false)
    }
    // Cross more than one viewport in each direction. Leave the app's run loop
    // free between events so deferred scroll animations can actually run.
    let steps = Int(ceil(clip.bounds.height / editor.textGrid.rowHeight)) + 45
    guard steps < lines.count else { return ["fixture window too tall for test note"] }
    for down in [true, false] {
        let label = down ? "Down" : "Up"
        var frameCheck: Task<Bool, Error>?
        var missingCaret = 0
        for step in 1...steps {
            post(down: down, repeated: step > 1)
            try await Task.sleep(for: step == 1 ? .milliseconds(250) : .milliseconds(17))
            if editor.normalCursorRect.map({ editor.visibleRect.contains($0) }) != true { missingCaret += 1 }
            if step == steps - 20 {
                frameCheck = Task { try await paintedCaret() }
            }
        }
        // Sample everything before releasing the key.
        let painted = try await frameCheck?.value == true
        let row = down ? steps : 0
        let expected = editor.textGrid.lineStarts[row]
        // A posted final event can still be queued when the sleep resumes.
        for _ in 0..<10 where editor.selectedRange().location != expected {
            try await Task.sleep(for: .milliseconds(5))
        }
        let reachedRow = editor.selectedRange().location == expected
        post(down: down, repeated: false, release: true)
        try await Task.sleep(for: .milliseconds(200))
        guard reachedRow, missingCaret == 0, painted else {
            return ["held \(label): reached row \(row + 1)=\(reachedRow), offscreen samples=\(missingCaret), painted caret=\(painted)"]
        }
        print("held \(label): \(steps) key-down events, caret visible in the captured frame before key-up")
    }
    return []
}
