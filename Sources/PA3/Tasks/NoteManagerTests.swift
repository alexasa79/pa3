import AppKit
import Foundation

@MainActor
func runNoteStorageTests() async -> [String] {
    var failures: [String] = []
    func check(_ condition: Bool, _ name: String) { if !condition { failures.append("notes storage: " + name) } }

    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent("pa3-notes-storage-\(UUID().uuidString)", isDirectory: true)
    let suite = root.lastPathComponent
    let preferences = UserDefaults(suiteName: suite)!
    defer {
        try? files.removeItem(at: root)
        preferences.removePersistentDomain(forName: suite)
    }

    do {
        let store = NoteDirectoryStore(rootURL: root)
        _ = try await store.open()
        let protectedEntries = ["attachment.pdf", ".draft.md", ".archive/draft.md"]
        let contents = Data("Keep this file".utf8)
        for (index, entry) in protectedEntries.enumerated() {
            let id = try await store.addProject(name: "Protected \(index)", categoryID: "Work", parentID: nil)
            let file = root.appendingPathComponent(id).appendingPathComponent(entry)
            try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try contents.write(to: file)
            do {
                try await store.deleteEmptyProject(id)
                check(false, "refuse to delete project containing \(entry)")
            } catch TaskStoreError.message {} catch {
                check(false, "project containing \(entry) reports that it is nonempty")
            }
            check((try? Data(contentsOf: file)) == contents, "project deletion preserves \(entry)")
        }
        let empty = try await store.addProject(name: "Empty", categoryID: "Work", parentID: nil)
        try await store.deleteEmptyProject(empty)
        check(!files.fileExists(atPath: root.appendingPathComponent(empty).path), "truly empty project is deleted")

        let personal = try await store.addProject(name: "Reading", categoryID: "Personal", parentID: nil)
        let work = try await store.addProject(name: "Writing", categoryID: "Work", parentID: nil)
        let unreadableID = "\(personal)/z-unreadable.md"
        let pendingID = "\(personal)/z-pending.md"
        let unreadableURL = root.appendingPathComponent(unreadableID)
        let pendingURL = root.appendingPathComponent(pendingID)
        let placeholderURL = pendingURL.deletingLastPathComponent().appendingPathComponent(".z-pending.md.icloud")
        let invalidUTF8 = Data([0xFF])
        try invalidUTF8.write(to: unreadableURL)
        try Data().write(to: placeholderURL)
        let personalNote = try await store.addTask(projectID: personal, body: "# Reading")
        let workNote = try await store.addTask(projectID: work, body: "# Writing")

        let controller = DictationController(transcriber: TranscriberService(), preferences: preferences)
        let model = TaskManagerModel(kind: .notes, dictation: controller, store: store, preferences: preferences)
        await model.open()
        check(model.loaded && model.errorMessage.isEmpty && Set(model.tasks.map(\.id)) == [personalNote, workNote],
              "open loads readable notes in the affected project and other sections")
        check(model.noteReadWarnings.count == 2
              && model.noteReadWarnings.contains { $0.hasPrefix(unreadableID + "\n") }
              && model.noteReadWarnings.contains { $0.hasPrefix(pendingID + "\n") },
              "open reports each unavailable note by relative path: \(model.noteReadWarnings)")
        check((try? Data(contentsOf: unreadableURL)) == invalidUTF8 && files.fileExists(atPath: placeholderURL.path),
              "scanning preserves the unreadable file and iCloud placeholder")

        model.selectProject(work)
        model.addTask()
        for _ in 0..<200 where model.busy { try await Task.sleep(for: .milliseconds(10)) }
        check(model.selectedTask?.id != workNote && model.selectedTask?.body == TaskManagerModel.newDocumentTemplate
              && model.editorMode == .insert && model.errorMessage.isEmpty,
              "a new note is selected and opens for editing while other notes are unavailable")
        model.edit("# New readable note")
        model.changeEditorMode(.normal)
        let saved = await model.flush()
        let reloaded = try await store.load()
        check(saved && reloaded.tasks.contains { $0.id == model.selectedTaskID && $0.body == "# New readable note" }
              && model.noteReadWarnings.count == 2,
              "saving a healthy note succeeds and preserves the read warnings")

        try Data("# Recovered".utf8).write(to: unreadableURL)
        try files.moveItem(at: placeholderURL, to: pendingURL)
        try Data("# Downloaded".utf8).write(to: pendingURL)
        await model.refresh()
        check(model.noteReadWarnings.isEmpty && model.tasks.contains { $0.id == unreadableID && $0.body == "# Recovered" }
              && model.tasks.contains { $0.id == pendingID && $0.body == "# Downloaded" },
              "refresh restores recovered notes and clears their warnings")
        check(model.tasks.first { $0.id == unreadableID }?.noteTimestamp != nil,
              "notes with custom filenames show their file creation time")

        let timestampedID = "\(work)/2026-11-27T19-54-05-1.md"
        try Data("# Timestamped note".utf8).write(to: root.appendingPathComponent(timestampedID))
        await model.refresh()
        check(model.tasks.first { $0.id == timestampedID }?.noteTimestamp == "2026-11-27 19:54",
              "a collision suffix preserves the original note timestamp")

        let sortingProject = try await store.addProject(name: "Sorting", categoryID: "Work", parentID: nil)
        let old = "\(sortingProject)/2026-01-01T12-00-00.md"
        let middle = "\(sortingProject)/2026-01-02T12-00-00.md"
        let newest = "\(sortingProject)/2026-01-03T12-00-00.md"
        for (id, body, modified) in [(old, "# Zebra\nTest notes with the largest body", 10.0),
                                     (middle, "# Alpha\nTest notes", 30.0),
                                     (newest, "# Middle\nTest notes", 20.0)] {
            let url = root.appendingPathComponent(id)
            try Data(body.utf8).write(to: url)
            try files.setAttributes([.modificationDate: Date(timeIntervalSince1970: modified)], ofItemAtPath: url.path)
        }
        await model.refresh()
        model.selectProject(sortingProject)
        model.updateSearch("Test notes")
        let defaultOrders = [(NoteSort.created, [newest, middle, old]), (.modified, [middle, newest, old]),
                             (.size, [old, newest, middle]), (.name, [middle, newest, old])]
        for (sort, ids) in defaultOrders {
            model.noteSort = sort
            check(model.visibleTasks.map(\.id) == ids, "\(sort) keeps its default order in the filtered note list")
        }
        for (sort, ids) in defaultOrders {
            model.noteSort = sort
            model.sortDirection = sort == .name ? .descending : .ascending
            check(model.visibleTasks.map(\.id) == Array(ids.reversed()), "\(sort) reverses the filtered note list")
            check(model.selectedTaskID == newest, "\(sort) preserves the selection")
        }
        model.sortDirection = .ascending
        model.updateSearch("")
        model.activatePane(.tasks, requestFocus: false)
        model.moveSelection(1)
        check(model.selectedTaskID == old, "keyboard navigation follows the sorted note list")
        model.noteSort = .modified
        model.sortDirection = .descending
        model.edit("# Zebra\nSaved edit")
        let savedSortedNote = await model.flush()
        check(savedSortedNote && model.visibleTasks.first?.id == old, "saving updates the note's modified order")
        model.noteSort = .size
        check(model.visibleTasks.last?.id == old, "saving updates the note's size order")
        let reopened = TaskManagerModel(kind: .notes, dictation: controller, store: store, preferences: preferences)
        check(reopened.noteSort == .size && reopened.sortDirection == .descending, "note sort field and direction persist")
        let tasks = TaskManagerModel(dictation: controller, preferences: preferences)
        check(tasks.sortDirection == .ascending, "notes and tickets keep independent sort directions")
    } catch {
        failures.append("notes storage: unexpected error: \(error)")
    }
    return failures
}

@MainActor
func runNoteManagerTests() async -> [String] {
    var failures: [String] = []
    func check(_ condition: Bool, _ name: String) { if !condition { failures.append("notes: " + name) } }

    let root = FileManager.default.temporaryDirectory.appendingPathComponent("pa3-notes-\(UUID().uuidString)", isDirectory: true)
    let suite = "PA3NotesTests-\(UUID().uuidString)"
    let preferences = UserDefaults(suiteName: suite)!
    defer {
        try? FileManager.default.removeItem(at: root)
        preferences.removePersistentDomain(forName: suite)
    }

    do {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // Coexist cleanly with pa3.sqlite and hidden files in the shared PA3 folder.
        try Data("sqlite-placeholder".utf8).write(to: root.appendingPathComponent("pa3.sqlite"))
        try Data().write(to: root.appendingPathComponent(".DS_Store"))

        let store = NoteDirectoryStore(rootURL: root)
        let initial = try await store.open()
        check(initial.categories.map(\.name) == ["Personal", "Work"], "initial sections are Personal and Work")
        check(initial.projects.isEmpty && initial.tasks.isEmpty, "no invented projects or notes")

        // Verify timestamp filename matches PKB's YYYY-MM-DDTHH-MM-SS.md convention.
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let sampleDate = utc.date(from: DateComponents(year: 2026, month: 11, day: 27, hour: 19, minute: 54, second: 5))!
        check(NoteDirectoryStore.timestampFilename(for: sampleDate, calendar: utc) == "2026-11-27T19-54-05.md",
              "note filename matches PKB timestamp convention")

        // Folder structure: section -> project -> subproject -> nested subproject.
        let onboarding = try await store.addProject(name: "Onboarding", categoryID: "Work", parentID: nil)
        let setup = try await store.addProject(name: "Setup", categoryID: "Work", parentID: onboarding)
        let laptop = try await store.addProject(name: "Laptop", categoryID: "Work", parentID: setup)
        check(onboarding == "Work/Onboarding" && setup == "Work/Onboarding/Setup" && laptop == "Work/Onboarding/Setup/Laptop",
              "projects map directly to nested directories")

        // Reject invalid folder names and cycles.
        do { _ = try await store.addProject(name: "bad/name", categoryID: "Work", parentID: nil); check(false, "reject slash in folder name") } catch {}
        do { _ = try await store.addProject(name: ".hidden", categoryID: "Work", parentID: nil); check(false, "reject hidden folder name") } catch {}
        do { _ = try await store.moveProject(onboarding, to: laptop, categoryID: "Work"); check(false, "reject moving project into descendant") } catch {}
        do { try await store.deleteEmptyProject(onboarding); check(false, "refuse deleting non-empty project") } catch {}

        // Create notes, verify .md files on disk, collision handling, exact UTF-8 round-trip.
        let body = "# Architecture Notes\n\n  Preserve  spacing\tand שלום 👨‍👩‍👧‍👦.\n#due:tomorrow #done\n"
        let note1 = try await store.addTask(projectID: setup, body: body)
        let note2 = try await store.addTask(projectID: setup, body: "Second note\nCreated in same second")
        check(note1.hasPrefix("Work/Onboarding/Setup/") && note1.hasSuffix(".md"), "note stored as .md inside project directory")
        check(note1 != note2 && note2.hasSuffix(".md"), "rapid note creation avoids filename collision")
        let diskText = try String(contentsOf: root.appendingPathComponent(note1), encoding: .utf8)
        check(diskText == body, "note file on disk preserves exact UTF-8 bytes")

        // Optimistic conflict detection on external file edits.
        try await store.saveTask(note1, body: body + "Edit A", expectedBody: body)
        do {
            try await store.saveTask(note1, body: body + "Edit B", expectedBody: body)
            check(false, "stale save reports conflict")
        } catch TaskStoreError.conflict {} catch { check(false, "stale save throws TaskStoreError.conflict") }
        do {
            try await store.deleteTask(note1, expectedBody: body)
            check(false, "stale delete reports conflict")
        } catch TaskStoreError.conflict {} catch { check(false, "stale delete throws TaskStoreError.conflict") }

        // Move note across nested projects and move project subtree across sections.
        let movedNote = try await store.moveTask(note1, projectID: laptop)
        check(movedNote.hasPrefix("Work/Onboarding/Setup/Laptop/"), "moving note relocates markdown file")
        let movedProject = try await store.moveProject(onboarding, to: nil, categoryID: "Personal")
        check(movedProject == "Personal/Onboarding", "moving project moves subtree to another section")
        let afterMove = try await store.load()
        check(afterMove.projects.contains { $0.id == "Personal/Onboarding/Setup/Laptop" && $0.categoryID == "Personal" },
              "moved project subtree updates section and ancestry")
        check(afterMove.tasks.contains { $0.projectID == "Personal/Onboarding/Setup/Laptop" && $0.body == body + "Edit A" },
              "notes travel with their moved project folder")

        // Empty project deletion succeeds once empty.
        let emptyProject = try await store.addProject(name: "Temp", categoryID: "Work", parentID: nil)
        try await store.deleteEmptyProject(emptyProject)
        check(!(try await store.load().projects.contains { $0.id == emptyProject }), "empty project folder can be deleted")

        // Full model + window integration for .notes workspace.
        let controller = DictationController(transcriber: TranscriberService(), preferences: preferences)
        controller.prepareModels = { false }
        let model = TaskManagerModel(kind: .notes, dictation: controller, databaseURL: root, preferences: preferences)
        await model.open()
        check(model.loaded && model.kind == .notes, "notes model opens directory store")
        check(model.categories.map(\.name) == ["Personal", "Work"], "notes model loads sections")
        // Notes containing #done must remain visible (no task-completion filtering in notes).
        model.selectProject("Personal/Onboarding/Setup/Laptop")
        check(model.visibleTasks.count == 1 && model.selectedTask?.body == body + "Edit A",
              "notes with #done stay visible in note list")

        // Notes editor does NOT rewrite #due:tomorrow on leaving Insert mode.
        let manager = TaskManagerWindow(model: model)
        guard let window = manager.window as? TaskNavigationWindow else { return failures + ["notes: missing window"] }
        defer { window.orderOut(nil); model.stopMonitoring() }
        check(window.title == "PA3 Notes", "notes window uses PA3 Notes title")
        check(window.collectionBehavior.contains(.moveToActiveSpace), "opening Notes brings its window to the active Space")
        manager.present(forTesting: true)
        window.contentView?.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(80))
        check(model.activePane == .tasks && (window.firstResponder as? NSView)?.identifier?.rawValue == "tasks.pane.tasks",
              "opening Notes gives native focus to the note list")
        let deleteEvent = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                            windowNumber: window.windowNumber, context: nil, characters: "d",
                                            charactersIgnoringModifiers: "d", isARepeat: false, keyCode: 2)!
        check(window.handleTaskKey(deleteEvent) && !model.showingDeletePrompt, "one d only starts the note delete shortcut")
        check(window.handleTaskKey(deleteEvent) && model.showingDeletePrompt, "dd prompts to delete the selected note")
        model.showingDeletePrompt = false

        model.activatePane(.description)
        model.editor?.setMode(.insert)
        model.editor?.insertText("\nKeep #due:tomorrow literal", replacementRange: NSRange(location: (model.draft as NSString).length, length: 0))
        model.escapeDescription()
        _ = await model.flush()
        check(model.draft.contains("#due:tomorrow"), "notes preserve #due:tomorrow literally without date expansion")

        // Pressing q in Dictation mode discards dictated text without closing the Notes window.
        let noteBeforeDictation = model.draft
        model.beginDictation()
        for _ in 0..<200 where model.busy { try? await Task.sleep(for: .milliseconds(10)) }
        try? await Task.sleep(for: .milliseconds(60))
        controller.handleTranscription(TranscriptionUpdate(text: "Dictated note text.", language: "en"))
        check(model.draft.contains("Dictated note text."), "notes dictation previews live speech before discard")
        let qEvent = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                      windowNumber: window.windowNumber, context: nil, characters: "q",
                                      charactersIgnoringModifiers: "q", isARepeat: false, keyCode: 12)!
        check(!window.handleTaskKey(qEvent), "q passes through to Dictation in notes")
        window.sendEvent(qEvent)
        for _ in 0..<200 where model.editorMode == .dictation || model.busy || model.dirty { try? await Task.sleep(for: .milliseconds(10)) }
        try? await Task.sleep(for: .milliseconds(60))
        let persistedNote = try await store.load().tasks.first { $0.id == model.selectedTaskID }?.body
        check(window.isVisible && model.editorMode == .normal && model.activePane == .description
              && model.draft == noteBeforeDictation && persistedNote == noteBeforeDictation
              && !model.draft.contains("Dictated note text."),
              "q in notes Dictation discards dictated text and returns to Normal without closing the window")

        // Fuzzy search (/) works in notes pane with zero extra disk loads.
        model.activatePane(.tasks)
        let loadsBefore = await model.databaseLoadCount()
        check(window.handleTaskKey(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                    windowNumber: window.windowNumber, context: nil, characters: "/",
                                                    charactersIgnoringModifiers: "/", isARepeat: false, keyCode: 44)!),
              "/ opens fuzzy search in notes pane")
        model.updateSearch("architecture")
        let loadsAfter = await model.databaseLoadCount()
        check(model.visibleTasks.count == 1 && loadsAfter == loadsBefore,
              "fuzzy search filters notes in memory with zero disk reloads")
        model.cancelTaskSearch()

        // Search releases AppKit's field editor on the next focus update.
        func notesListHasFocus() -> Bool {
            (window.firstResponder as? NSView)?.identifier?.rawValue == "tasks.pane.tasks"
        }
        for _ in 0..<200 where !notesListHasFocus() { try await Task.sleep(for: .milliseconds(10)) }
        guard notesListHasFocus() else { return failures + ["notes: cancelling search restores the notes pane's focus"] }

        let newNoteEvent = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                            windowNumber: window.windowNumber, context: nil, characters: "n",
                                            charactersIgnoringModifiers: "n", isARepeat: false, keyCode: 45)!
        guard window.handleTaskKey(newNoteEvent) else { return failures + ["notes: n creates a note from the notes pane"] }
        for _ in 0..<200 where model.busy || model.editor?.isEditable != true
            || model.editor?.mode != .insert || window.firstResponder !== model.editor {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard let editor = model.editor, window.firstResponder === editor, editor.isEditable, editor.mode == .insert,
              model.editorMode == .insert, model.draft == "# ", model.selectedTask?.isUntitled == true,
              editor.selectedRange() == NSRange(location: 2, length: 0),
              let undoManager = editor.undoManager, undoManager.groupingLevel > 0 else {
            return failures + ["notes: new note starts with '# ' and caret at end in Insert mode"]
        }
        editor.insertText("Design Doc", replacementRange: editor.selectedRange())
        model.escapeDescription()
        _ = await model.flush()
        check(model.selectedTask?.body == "# Design Doc" && model.selectedTask?.subject == "Design Doc"
              && model.selectedTask?.isUntitled == false,
              "note list displays title with leading '# ' removed")

        // Renaming a section remaps selected project & note paths seamlessly.
        model.renameCategory("Personal", name: "Private")
        for _ in 0..<200 where model.busy { try? await Task.sleep(for: .milliseconds(10)) }
        check(model.selectedProjectID == "Private/Onboarding/Setup/Laptop"
              && model.selectedTaskID?.hasPrefix("Private/Onboarding/Setup/Laptop/") == true,
              "renaming a section preserves selection across updated directory paths")

        // Preferences namespace is separate from tasks.*
        check(preferences.string(forKey: "notes.selectedProject") == "Private/Onboarding/Setup/Laptop"
              && preferences.string(forKey: "tasks.selectedProject") == nil,
              "notes preferences do not collide with tasks preferences")

        // Reopening with custom sections never re-creates deleted/renamed default sections.
        let reopened = try await store.open()
        check(reopened.categories.map(\.name) == ["Private", "Work"],
              "reopening does not re-create renamed default sections")

    } catch {
        failures.append("notes: unexpected error: \(error)")
    }
    return failures
}
