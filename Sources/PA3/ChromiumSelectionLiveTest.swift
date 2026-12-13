import AppKit

// Run from the signed PA3 bundle. Only look at a fresh, isolated test browser.
@MainActor
func runChromiumSelectionLiveTest() async -> Int32 {
    guard AXIsProcessTrusted() else { print("FAIL PA3 needs Accessibility permission"); return 1 }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pa3-selection-" + UUID().uuidString)
    let page = dir.appendingPathComponent("selection.html")
    let browser = Process()
    browser.executableURL = URL(fileURLWithPath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
    browser.arguments = ["--user-data-dir=" + dir.appendingPathComponent("profile").path,
                         "--no-first-run", "--no-default-browser-check", "--disable-background-networking",
                         "--app=" + page.absoluteString]
    browser.standardError = FileHandle.nullDevice
    defer {
        if browser.isRunning { browser.terminate(); browser.waitUntilExit() }
        try? FileManager.default.removeItem(at: dir)
    }
    do {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try """
        <!doctype html><meta charset="utf-8"><title>PA3 selection test</title>
        <p>Unselected prefix. <span id="sample">A selected <b>sentence</b> in a reply.</span> Unselected suffix.</p>
        <div contenteditable="true">Untouched editor</div>
        <script>
          const range = document.createRange()
          range.selectNodeContents(document.querySelector('#sample'))
          getSelection().removeAllRanges()
          getSelection().addRange(range)
          document.title = "Selected " + getSelection().toString().length
        </script>
        """.write(to: page, atomically: true, encoding: .utf8)
        try browser.run()
        try await Task.sleep(for: .seconds(2))
    } catch { print("FAIL Chromium fixture: \(error)"); return 1 }
    guard browser.isRunning else { print("FAIL test browser exited"); return 1 }
    for attempt in 1...2 {
        let result = SelectedText.read(pid: browser.processIdentifier)
        guard result.text == "A selected sentence in a reply." else {
            print("FAIL Chromium selection attempt \(attempt): \(result.message), chars=\(result.text?.count ?? 0)")
            return 1
        }
    }
    print("PASS exact Chromium selection on first and subsequent reads")
    return 0
}
