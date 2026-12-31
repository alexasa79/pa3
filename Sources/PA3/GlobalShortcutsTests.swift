import AppKit
import Carbon

@MainActor
func runGlobalShortcutsTests() -> [String] {
    var failures: [String] = []
    func check(_ condition: Bool, _ name: String) {
        if !condition { failures.append("global shortcuts: " + name) }
    }
    let suite = "PA3-shortcut-tests-\(UUID().uuidString)"
    let preferences = UserDefaults(suiteName: suite)!
    defer { preferences.removePersistentDomain(forName: suite) }
    let defaults = GlobalShortcutConfiguration()
    check(.load(from: preferences) == defaults, "first launch uses original bindings")
    check(defaults.dictation.display == "⌃⌥⌘P" && defaults.selection.display == "⌃⌥⌘O"
          && defaults.screen.display == "⌃⌥⌘R" && defaults.tasks.display == "⌃⌥⌘T"
          && defaults.notes.display == "⌃⌥⌘N", "default shortcut labels")

    var proposed = defaults
    proposed.dictation = GlobalShortcutBinding(keyCode: UInt32(kVK_ANSI_P), modifiers: UInt32(controlKey))
    proposed.selection = GlobalShortcutBinding(keyCode: UInt32(kVK_ANSI_P), modifiers: UInt32(cmdKey))
    check(proposed.validationError == nil, "same physical key with different modifiers is valid")
    proposed.save(to: preferences)
    check(.load(from: preferences) == proposed, "custom shortcuts survive reload")
    func saveLegacy(_ configuration: GlobalShortcutConfiguration, removing keys: [String]) {
        var object = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(configuration)) as! [String: Any]
        for key in keys { object.removeValue(forKey: key) }
        preferences.set(try! JSONSerialization.data(withJSONObject: object), forKey: GlobalShortcutConfiguration.preferencesKey)
    }
    saveLegacy(proposed, removing: ["tasks", "notes"])
    check(.load(from: preferences) == proposed, "upgrading three saved shortcuts preserves custom bindings and adds Tasks and Notes")
    saveLegacy(proposed, removing: ["notes"])
    check(.load(from: preferences) == proposed, "upgrading four saved shortcuts preserves custom bindings and adds Notes")
    var occupied = proposed
    occupied.screen = defaults.tasks
    saveLegacy(occupied, removing: ["tasks", "notes"])
    let migrated = GlobalShortcutConfiguration.load(from: preferences)
    check(migrated.dictation == occupied.dictation && migrated.selection == occupied.selection && migrated.screen == occupied.screen
          && migrated.tasks != occupied.screen && migrated.validationError == nil,
          "a legacy T binding is preserved and Tasks receives a free combination")
    var occupiedNotes = proposed
    occupiedNotes.screen = defaults.notes
    saveLegacy(occupiedNotes, removing: ["notes"])
    let migratedNotes = GlobalShortcutConfiguration.load(from: preferences)
    check(migratedNotes.dictation == occupiedNotes.dictation && migratedNotes.selection == occupiedNotes.selection
          && migratedNotes.screen == occupiedNotes.screen && migratedNotes.tasks == occupiedNotes.tasks
          && migratedNotes.notes != occupiedNotes.screen && migratedNotes.validationError == nil,
          "a legacy N binding is preserved and Notes receives a free combination")
    var duplicate = proposed
    duplicate.screen = proposed.selection
    check(duplicate.validationError != nil, "duplicate combinations are rejected")
    var duplicateTasks = proposed
    duplicateTasks.tasks = proposed.dictation
    check(duplicateTasks.validationError != nil, "Tasks cannot reuse another action's shortcut")
    var duplicateNotes = proposed
    duplicateNotes.notes = proposed.tasks
    check(duplicateNotes.validationError != nil, "Notes cannot reuse another action's shortcut")
    duplicate.save(to: preferences)
    check(.load(from: preferences) == defaults, "invalid saved bindings fall back to defaults")
    preferences.set(Data("broken".utf8), forKey: GlobalShortcutConfiguration.preferencesKey)
    check(.load(from: preferences) == defaults, "corrupt preferences fall back to defaults")
    check(!GlobalShortcutBinding(keyCode: 35, modifiers: UInt32(shiftKey)).isValid, "shift alone is rejected")
    check(!GlobalShortcutBinding(keyCode: 55, modifiers: UInt32(cmdKey)).isValid, "modifier-only binding is rejected")
    check(!GlobalShortcutBinding(keyCode: 300, modifiers: UInt32(cmdKey)).isValid, "out-of-range key rejected")
    check(!GlobalShortcutBinding(keyCode: 35, modifiers: UInt32(cmdKey | alphaLock)).isValid, "unsupported saved flags rejected")
    defaults.save(to: preferences)

    let registry = ShortcutTestRegistry()
    let manager = GlobalShortcutManager(preferences: preferences) { action, binding in
        ShortcutTestRegistration(registry: registry, action: action, binding: binding)
    }
    let actionCount = GlobalShortcutAction.allCases.count
    check(actionCount == 5, "five independent shortcut actions")
    check(manager.register() == nil && registry.active.count == actionCount, "all defaults register")
    check(manager.apply(proposed) == nil && registry.active.count == actionCount, "changes register immediately")
    check(manager.configuration == proposed && .load(from: preferences) == proposed, "successful registration persists")
    check(manager.apply(duplicate) != nil && registry.active.count == actionCount, "invalid edits leave bindings registered")
    var unavailable = proposed
    unavailable.tasks = GlobalShortcutBinding(keyCode: UInt32(kVK_ANSI_X), modifiers: UInt32(cmdKey | controlKey))
    registry.unavailable = unavailable.tasks
    check(manager.apply(unavailable) != nil, "registration conflict reports an error")
    check(manager.configuration == proposed && .load(from: preferences) == proposed, "failed changes are not saved")
    check(registry.active == Dictionary(uniqueKeysWithValues: GlobalShortcutAction.allCases.map { ($0, proposed[$0]) }),
          "partial registration failure restores every previous binding")

    let controller = DictationController(transcriber: TranscriberService(), preferences: preferences)
    controller.globalShortcuts = proposed
    check(controller.shortcutSections().last?.bindings.first?.hasPrefix("⌃P:") == true,
          "dictation help shows configured shortcuts")
    check(controller.shortcutSections().last?.bindings.contains("⌃⌥⌘T: open task manager") == true,
          "dictation help includes the task-manager shortcut")
    check(controller.shortcutSections().last?.bindings.contains("⌃⌥⌘N: open note manager") == true,
          "dictation help includes the note-manager shortcut")

    func event(_ key: UInt16, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                        windowNumber: 0, context: nil, characters: "p", charactersIgnoringModifiers: "p",
                        isARepeat: false, keyCode: key)!
    }
    func buttons(in view: NSView) -> [NSButton] {
        (view as? NSButton).map { [$0] } ?? view.subviews.flatMap { buttons(in: $0) }
    }
    var saves = 0
    let settings = ShortcutSettingsWindowController(shortcuts: manager, preferences: preferences) { saves += 1 }
    let controls = buttons(in: settings.window!.contentView!)
    func findControl<T: NSControl>(_ type: T.Type, in view: NSView) -> T? {
        if let control = view as? T, control.accessibilityLabel() == (type == NSPopUpButton.self ? "Dictation model" : "Narration speed") { return control }
        return view.subviews.lazy.compactMap { findControl(type, in: $0) }.first
    }
    let content = settings.window!.contentView!
    guard let popup = findControl(NSPopUpButton.self, in: content) else {
        return failures + ["missing dictation model choice"]
    }
    check(popup.title == DictationEngine.whisper.title, "existing installs keep Whisper")
    check(popup.itemTitles == [DictationEngine.whisper.title, DictationEngine.qwen.title, DictationEngine.qwen17.title],
          "Settings offers Whisper and both Qwen sizes")
    popup.selectItem(withTitle: DictationEngine.qwen.title)
    check(DictationEngine.selected(in: preferences) == .whisper, "model choice remains a draft")
    guard let speed = findControl(NSTextField.self, in: content),
          let stepper = findControl(NSStepper.self, in: content) else {
        return failures + ["missing narration speed field or stepper"]
    }
    check(speed.isEditable && speed.stringValue == "1.05", "editable narration speed defaults to 1.05×")
    check(stepper.minValue == 0.5 && stepper.maxValue == 2 && stepper.increment == 0.1 && !stepper.valueWraps,
          "narration speed steps by 0.1× within 0.5× to 2×")
    func typeSpeed(_ text: String) {
        speed.stringValue = text
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: speed)
    }
    func clickStep(up: Bool) {
        content.layoutSubtreeIfNeeded()
        let point = NSPoint(x: stepper.bounds.midX, y: stepper.bounds.height * (up == stepper.isFlipped ? 0.25 : 0.75))
        func mouse(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: stepper.convert(point, to: nil), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: settings.window!.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        NSApp.postEvent(mouse(.leftMouseUp), atStart: true)
        stepper.mouseDown(with: mouse(.leftMouseDown))
    }
    clickStep(up: true)
    check(speed.stringValue == "1.15", "increment preserves the hundredths digit")
    typeSpeed("1.37")
    clickStep(up: false)
    check(speed.stringValue == "1.27", "decrement starts from the typed speed")
    typeSpeed("1.95")
    clickStep(up: true)
    check(speed.stringValue == "2.0", "increment stops at 2×")
    typeSpeed("0.55")
    clickStep(up: false)
    check(speed.stringValue == "0.5", "decrement stops at 0.5×")
    check(NarrationSpeed.parsePercent("") == 105 && NarrationSpeed.parsePercent("1,25") == 125
          && NarrationSpeed.parsePercent("abc") == nil && NarrationSpeed.parsePercent("1.234") == nil,
          "empty, decimal comma, and invalid narration speed input")
    typeSpeed("2.1")
    controls.first { $0.title == "Save" }!.performClick(nil)
    check(saves == 0 && NarrationSpeed.percent(in: preferences) == 105, "invalid speed blocks Save")
    typeSpeed("1.37")
    check(NarrationSpeed.percent(in: preferences) == 105, "changing narration speed edits only the draft")
    let record = controls.first { $0.tag == GlobalShortcutAction.dictation.rawValue }!
    check(controls.contains { $0.tag == GlobalShortcutAction.tasks.rawValue && $0.title == "⌃⌥⌘T" },
          "settings includes an editable task-manager shortcut")
    check(controls.contains { $0.tag == GlobalShortcutAction.notes.rawValue && $0.title == "⌃⌥⌘N" },
          "settings includes an editable note-manager shortcut")
    record.performClick(nil)
    check(registry.active.isEmpty, "recording suspends existing global shortcuts")
    check(settings.capture(event(35)), "unmodified keys stay inside recorder")
    check(registry.active.isEmpty, "invalid key keeps recording")
    check(settings.capture(event(53)) && registry.active.count == actionCount, "Escape cancels recording and restores shortcuts")
    record.performClick(nil)
    check(settings.capture(event(7, [.command, .option])), "Command combination is captured")
    check(manager.configuration == proposed, "recording edits only the draft")
    controls.first { $0.title == "Save" }!.performClick(nil)
    check(saves == 1 && manager.configuration.dictation == GlobalShortcutBinding(event: event(7, [.command, .option])),
          "Save applies recorded combination")

    let storageFolder = FileManager.default.temporaryDirectory.standardizedFileURL
    func storageField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.placeholderString == "~/.pa3" { return field }
        return view.subviews.lazy.compactMap { storageField(in: $0) }.first
    }
    let saved = manager.configuration
    let cancelSettings = ShortcutSettingsWindowController(shortcuts: manager, preferences: preferences) { saves += 1 }
    let cancelControls = buttons(in: cancelSettings.window!.contentView!)
    let reopenedModel = findControl(NSPopUpButton.self, in: cancelSettings.window!.contentView!)
    check(reopenedModel?.title == DictationEngine.qwen.title, "Qwen survives reopening Settings")
    reopenedModel?.selectItem(withTitle: DictationEngine.qwen17.title)
    let reopenedSpeed = findControl(NSTextField.self, in: cancelSettings.window!.contentView!)
    check(reopenedSpeed?.stringValue == "1.37", "saved narration speed survives reopening settings")
    reopenedSpeed?.stringValue = "2.0"
    cancelControls.first { $0.title == "Restore shortcut defaults" }!.performClick(nil)
    storageField(in: cancelSettings.window!.contentView!)?.stringValue = storageFolder.path
    cancelControls.first { $0.title == "Cancel" }!.performClick(nil)
    check(DictationEngine.selected(in: preferences) == .qwen, "Cancel preserves Qwen")
    check(NarrationSpeed.percent(in: preferences) == 137, "Cancel discards narration speed changes")
    check(WorkspaceStorage.directory(preferences: preferences) == WorkspaceStorage.defaultDirectory(),
          "Cancel discards the folder change")
    check(manager.configuration == saved && saves == 1, "Cancel discards restored defaults")
    let largeSettings = ShortcutSettingsWindowController(shortcuts: manager, preferences: preferences) { saves += 1 }
    let largeContent = largeSettings.window!.contentView!
    findControl(NSPopUpButton.self, in: largeContent)?.selectItem(withTitle: DictationEngine.qwen17.title)
    buttons(in: largeContent).first { $0.title == "Save" }!.performClick(nil)
    check(DictationEngine.selected(in: preferences) == .qwen17, "Save switches to Qwen 1.7B")
    let defaultsSettings = ShortcutSettingsWindowController(shortcuts: manager, preferences: preferences) { saves += 1 }
    let savedModel = findControl(NSPopUpButton.self, in: defaultsSettings.window!.contentView!)
    check(savedModel?.title == DictationEngine.qwen17.title, "Qwen 1.7B survives reopening Settings")
    savedModel?.selectItem(withTitle: DictationEngine.whisper.title)
    let defaultsControls = buttons(in: defaultsSettings.window!.contentView!)
    defaultsControls.first { $0.title == "Restore shortcut defaults" }!.performClick(nil)
    storageField(in: defaultsSettings.window!.contentView!)?.stringValue = storageFolder.path
    defaultsControls.first { $0.title == "Save" }!.performClick(nil)
    check(DictationEngine.selected(in: preferences) == .whisper, "switch back to Whisper")
    check(NarrationSpeed.percent(in: preferences) == 137, "restoring shortcuts preserves narration speed")
    check(WorkspaceStorage.directory(preferences: preferences).path == storageFolder.path,
          "Save persists the selected notes and tasks folder")
    check(manager.configuration == defaults && .load(from: preferences) == defaults, "Restore defaults saves original combinations")
    manager.unregister()

    // Exercise the actual Carbon handler with two registrations for the same key.
    var first = 0
    var second = 0
    let firstKey = GlobalHotKey(keyCode: UInt32(kVK_F18), modifiers: UInt32(controlKey | optionKey | cmdKey | shiftKey),
                               identifier: 50001) { first += 1 }
    let secondKey = GlobalHotKey(keyCode: UInt32(kVK_F18), modifiers: UInt32(controlKey | optionKey | cmdKey),
                                identifier: 50002) { second += 1 }
    defer { firstKey.unregister(); secondKey.unregister() }
    check(firstKey.register() == noErr && secondKey.register() == noErr, "Carbon allows same key with different modifiers")
    for id: UInt32 in [50001, 50002] {
        var carbonEvent: EventRef?
        let created = CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0, 0, &carbonEvent)
        guard created == noErr, let carbonEvent else {
            check(false, "create Carbon shortcut event")
            continue
        }
        var identifier = EventHotKeyID(signature: OSType(0x50413348), id: id)
        SetEventParameter(carbonEvent, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                          MemoryLayout<EventHotKeyID>.size, &identifier)
        SendEventToEventTarget(carbonEvent, GetApplicationEventTarget())
        ReleaseEvent(carbonEvent)
    }
    check(first == 1 && second == 1, "same-key combinations dispatch only their own action")
    return failures
}

private final class ShortcutTestRegistry {
    var active: [GlobalShortcutAction: GlobalShortcutBinding] = [:]
    var unavailable: GlobalShortcutBinding?
}

private final class ShortcutTestRegistration: GlobalHotKeyRegistration {
    let registry: ShortcutTestRegistry
    let action: GlobalShortcutAction
    let binding: GlobalShortcutBinding
    var registered = false

    init(registry: ShortcutTestRegistry, action: GlobalShortcutAction, binding: GlobalShortcutBinding) {
        self.registry = registry
        self.action = action
        self.binding = binding
    }
    func register() -> OSStatus {
        if registry.unavailable == binding { return OSStatus(eventHotKeyExistsErr) }
        registry.active[action] = binding
        registered = true
        return noErr
    }
    func unregister() {
        if registered { registry.active.removeValue(forKey: action) }
        registered = false
    }
}
