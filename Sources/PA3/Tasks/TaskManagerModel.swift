import AppKit
import Combine
import Foundation

enum TaskPane: String, CaseIterable { case projects, tasks, description }

enum TaskSortDirection: String {
    case ascending, descending

    var title: String { self == .ascending ? "Ascending" : "Descending" }
    var reversed: Self { self == .ascending ? .descending : .ascending }

    func compare<Value: Comparable>(_ lhs: Value?, _ rhs: Value?) -> ComparisonResult {
        switch (lhs, rhs) {
        case (nil, nil): return .orderedSame
        case (nil, _): return .orderedDescending
        case (_, nil): return .orderedAscending
        case let (lhs?, rhs?):
            if lhs == rhs { return .orderedSame }
            let lhsFirst = self == .ascending ? lhs < rhs : lhs > rhs
            return lhsFirst ? .orderedAscending : .orderedDescending
        }
    }
}

enum TicketSort: String, CaseIterable {
    case priority, dueDate, created, name

    var title: String {
        switch self {
        case .priority: "Priority"
        case .dueDate: "Due Date"
        case .created: "Created"
        case .name: "Name"
        }
    }
}

enum NoteSort: String, CaseIterable {
    case created, modified, size, name

    var title: String {
        switch self {
        case .created: "Created"
        case .modified: "Last Modified"
        case .size: "Size"
        case .name: "Name"
        }
    }
}

@MainActor
final class TaskManagerModel: ObservableObject {
    let kind: WorkspaceKind
    @Published private(set) var categories: [TaskCategory] = []
    @Published private(set) var projects: [TaskProject] = []
    @Published private(set) var tasks: [PersonalTask] = []
    @Published private(set) var selectedProjectID: String?
    @Published private(set) var selectedTaskID: String?
    @Published private(set) var draft = ""
    @Published var editorMode: TaskEditorMode = .normal {
        didSet {
            if editorMode != .normal { saveDebounce?.cancel(); saveDebounce = nil }
        }
    }
    @Published private(set) var busy = false
    @Published private(set) var loaded = false
    @Published private(set) var storageStatus = ""
    @Published private(set) var errorMessage = ""
    @Published private(set) var noteReadWarnings: [String] = []
    @Published private(set) var conflict = false
    @Published var showCompleted = false
    @Published var noteSort: NoteSort {
        didSet { preferences.set(noteSort.rawValue, forKey: prefKey("noteSort")) }
    }
    @Published var ticketSort: TicketSort {
        didSet { preferences.set(ticketSort.rawValue, forKey: prefKey("ticketSort")) }
    }
    @Published private var sortDirectionOverride: TaskSortDirection? {
        didSet { preferences.set(sortDirectionOverride?.rawValue, forKey: prefKey("sortDirection")) }
    }
    @Published var search = ""
    @Published var isSearchingTasks = false
    @Published var showingShortcutHelp = false
    @Published var showingNewProjectPrompt = false
    @Published var showingDeletePrompt = false
    @Published private(set) var activePane: TaskPane
    @Published var expandedProjects: Set<String> = []
    @Published var collapsedCategories: Set<String> {
        didSet { preferences.set(Array(collapsedCategories), forKey: prefKey("collapsedCategories")) }
    }
    let dictation: DictationController
    weak var editor: TaskModalTextView?
    var onFocusRequested: (() -> Void)?
    var onScrollSelectionRequested: ((TaskPane) -> Void)?
    var onSearchFocusRequested: (() -> Void)?
    var beforeDictation: (() async -> Void)?
    private(set) var databaseURL: URL?
    private var store: (any TaskWorkspaceStore)?
    private var savedBody = ""
    private var displayedTaskID: String?
    private var revealedProjectID: String?
    private var preSearchTaskID: String?
    private var saveDebounce: Task<Void, Never>?
    private var saving: Task<Bool, Never>?
    private var monitor: Task<Void, Never>?
    private var textSubscription: AnyCancellable?
    private var insertion: TaskDictationInsertion?
    private var endingDictation: Task<Void, Never>?
    private let preferences: UserDefaults
    private let workspaceDirectory: URL

    init(kind: WorkspaceKind = .tasks, dictation: DictationController, databaseURL: URL? = nil,
         store: (any TaskWorkspaceStore)? = nil, preferences: UserDefaults = .standard,
         workspaceDirectory: URL? = nil) {
        self.kind = kind
        self.dictation = dictation
        self.preferences = preferences
        self.workspaceDirectory = workspaceDirectory ?? WorkspaceStorage.directory(preferences: preferences)
        self.storageStatus = kind == .tasks ? "Opening task database…" : "Opening notes folder…"
        let prefix = kind.preferencesPrefix
        noteSort = preferences.string(forKey: "\(prefix).noteSort").flatMap(NoteSort.init(rawValue:)) ?? .created
        ticketSort = preferences.string(forKey: "\(prefix).ticketSort").flatMap(TicketSort.init(rawValue:)) ?? .created
        sortDirectionOverride = preferences.string(forKey: "\(prefix).sortDirection").flatMap(TaskSortDirection.init(rawValue:))
        activePane = preferences.string(forKey: "\(prefix).activePane").flatMap(TaskPane.init(rawValue:)) ?? .projects
        collapsedCategories = Set(preferences.stringArray(forKey: "\(prefix).collapsedCategories") ?? [])
        if let store {
            self.store = store
            self.databaseURL = store.locationURL
        } else if let databaseURL {
            self.databaseURL = databaseURL
            self.store = kind == .tasks ? TaskStore(url: databaseURL) : NoteDirectoryStore(rootURL: databaseURL)
        }
        selectedProjectID = preferences.string(forKey: "\(prefix).selectedProject")
        selectedTaskID = preferences.string(forKey: "\(prefix).selectedTask")
        dictation.onFinishEmbeddedSession = { [weak self] in Task { await self?.finishDictation() } }
        dictation.onDiscardEmbeddedSession = { [weak self] in Task { await self?.finishDictation(discard: true) } }
        textSubscription = dictation.$text.dropFirst().sink { [weak self] text in
            guard let self, self.editorMode == .dictation, let insertion = self.insertion else { return }
            self.edit(insertion.applying(text))
        }
    }

    private func prefKey(_ suffix: String) -> String { "\(kind.preferencesPrefix).\(suffix)" }

    var paneWidths: [CGFloat]? {
        get { (preferences.array(forKey: prefKey("paneWidths")) as? [Double])?.map { CGFloat($0) } }
        set { preferences.set(newValue?.map { Double($0) }, forKey: prefKey("paneWidths")) }
    }

    var selectedProject: TaskProject? { projects.first { $0.id == selectedProjectID } }
    var newProjectCategory: TaskCategory? {
        categories.first { $0.id == selectedProject?.categoryID } ?? categories.first
    }
    var selectedTask: PersonalTask? { tasks.first { $0.id == selectedTaskID } }
    var dirty: Bool { draft != savedBody }
    var projectTasks: [PersonalTask] {
        tasks.filter { task in
            task.projectID == selectedProjectID
                && (!kind.supportsTaskMetadata || showCompleted || !task.isCompleted || task.id == selectedTaskID)
        }
    }

    var visibleTasks: [PersonalTask] {
        if kind == .notes { return sortedNotes(TaskSearch.filter(projectTasks, query: search)) }
        return TaskSearch.filter(sortedTickets(projectTasks), query: search)
    }

    var sortDirection: TaskSortDirection {
        get { sortDirectionOverride ?? (kind == .notes && noteSort != .name ? .descending : .ascending) }
        set { sortDirectionOverride = newValue }
    }

    private func sortedTickets(_ tickets: [PersonalTask]) -> [PersonalTask] {
        let direction = sortDirection
        return tickets.sorted { lhs, rhs in
            let order: ComparisonResult = switch ticketSort {
            case .priority:
                direction.compare(lhs.metadata.priority, rhs.metadata.priority)
            case .dueDate:
                direction.compare(lhs.metadata.due, rhs.metadata.due)
            case .created:
                direction.compare(lhs.createdAt, rhs.createdAt)
            case .name:
                compareNames(lhs, rhs, direction: direction)
            }
            return order == .orderedAscending
        }
    }

    private func compareNames(_ lhs: PersonalTask, _ rhs: PersonalTask, direction: TaskSortDirection) -> ComparisonResult {
        let lhsName = lhs.isUntitled ? kind.untitledTitle : lhs.subject
        let rhsName = rhs.isUntitled ? kind.untitledTitle : rhs.subject
        return direction == .ascending ? lhsName.localizedStandardCompare(rhsName) : rhsName.localizedStandardCompare(lhsName)
    }

    private func sortedNotes(_ notes: [PersonalTask]) -> [PersonalTask] {
        let direction = sortDirection
        return notes.sorted { lhs, rhs in
            let order: ComparisonResult = switch noteSort {
            case .created:
                direction.compare(lhs.noteCreatedAt, rhs.noteCreatedAt)
            case .modified:
                direction.compare(lhs.noteModifiedAt, rhs.noteModifiedAt)
            case .size:
                direction.compare(lhs.noteSize, rhs.noteSize)
            case .name:
                compareNames(lhs, rhs, direction: direction)
            }
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.id.localizedStandardCompare(rhs.id) == .orderedDescending
        }
    }

    var visibleProjects: [TaskProject] {
        func children(_ parent: String?, category: String, ancestors: Set<String> = []) -> [TaskProject] {
            projects.filter { $0.categoryID == category && $0.parentID == parent && !ancestors.contains($0.id) }.flatMap { project in
                [project] + (expandedProjects.contains(project.id)
                    ? children(project.id, category: category, ancestors: ancestors.union([project.id])) : [])
            }
        }
        return categories.filter { !collapsedCategories.contains($0.id) }.flatMap { children(nil, category: $0.id) }
    }

    func activatePane(_ pane: TaskPane, requestFocus: Bool = true) {
        if pane != .tasks, isSearchingTasks {
            isSearchingTasks = false
            preSearchTaskID = nil
            search = ""
        }
        if activePane != pane {
            activePane = pane
            preferences.set(pane.rawValue, forKey: prefKey("activePane"))
        }
        if requestFocus { onFocusRequested?() }
    }

    func beginTaskSearch() {
        guard activePane == .tasks, loaded, !busy, !conflict else { return }
        if !isSearchingTasks {
            preSearchTaskID = selectedTaskID
            isSearchingTasks = true
        }
        onSearchFocusRequested?()
    }

    func updateSearch(_ query: String) {
        guard search != query else { return }
        search = query
        let matches = visibleTasks
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let pre = preSearchTaskID, matches.contains(where: { $0.id == pre }) {
                selectTask(pre)
            } else if selectedTaskID == nil || !matches.contains(where: { $0.id == selectedTaskID }) {
                selectTask(matches.first?.id)
            }
        } else {
            selectTask(matches.first?.id)
        }
    }

    func commitTaskSearch() {
        guard isSearchingTasks else { return }
        let matches = visibleTasks
        let matched = selectedTaskID.flatMap { id in matches.first { $0.id == id } } ?? matches.first
        guard let matched else { return }
        isSearchingTasks = false
        preSearchTaskID = nil
        search = ""
        selectTask(matched.id)
        activatePane(.description)
        onScrollSelectionRequested?(.tasks)
    }

    func cancelTaskSearch() {
        guard isSearchingTasks || !search.isEmpty else { return }
        let restore = preSearchTaskID
        isSearchingTasks = false
        preSearchTaskID = nil
        search = ""
        let remaining = visibleTasks
        if let restore, remaining.contains(where: { $0.id == restore }) {
            selectTask(restore)
        } else if !remaining.contains(where: { $0.id == selectedTaskID }) {
            selectTask(remaining.first?.id)
        }
        activatePane(.tasks)
        onScrollSelectionRequested?(.tasks)
    }

    func enterPane() {
        guard !busy else { return }
        switch activePane {
        case .projects:
            guard selectedProject != nil else { return }
            activatePane(.tasks)
        case .tasks:
            guard selectedTask != nil else { return }
            activatePane(.description)
        case .description: break
        }
    }

    func leavePane() {
        guard !busy else { return }
        if activePane == .tasks { activatePane(.projects) }
        else if activePane == .description {
            busy = true
            Task { [self] in
                let saved = await finishEditing()
                busy = false
                if saved { activatePane(.tasks) }
            }
        }
    }

    func escapeDescription() {
        guard !busy else { return }
        switch editorMode {
        case .normal: leavePane()
        case .visual, .visualLine:
            editor?.setMode(.normal, notify: false)
            changeEditorMode(.normal)
        case .insert:
            editor?.leaveInsertMode(notify: false)
            changeEditorMode(.normal)
        case .dictation:
            if dictation.showingShortcuts { dictation.toggleShortcuts(); return }
            busy = true
            Task { [self] in
                await finishDictation()
                busy = false
                activatePane(.description)
            }
        }
    }

    func changeEditorMode(_ mode: TaskEditorMode) {
        let previous = editorMode
        if previous == .insert, mode == .normal {
            expandDueFormulas()
        }
        editorMode = mode
        if mode == .normal, previous == .insert || (previous.isVisual && dirty) {
            saveDebounce?.cancel()
            saveDebounce = Task { [weak self] in
                guard !Task.isCancelled else { return }
                await self?.flush()
            }
        }
    }

    private func expandDueFormulas() {
        guard kind.supportsTaskMetadata else { return }
        if let editor {
            editor.expandDueDateFormulas()
        } else {
            let expanded = TaskMetadata.expandingDueFormulas(in: draft).text
            if expanded != draft { edit(expanded) }
        }
    }

    private func finishEditing() async -> Bool {
        await finishDictation()
        if editorMode == .insert { expandDueFormulas() }
        editor?.setMode(.normal, notify: false)
        editorMode = .normal
        return await flush()
    }

    func moveSelection(_ offset: Int) {
        guard !busy, !conflict else { return }
        let ids = activePane == .projects ? visibleProjects.map(\.id) : visibleTasks.map(\.id)
        let current = activePane == .projects ? selectedProjectID : selectedTaskID
        guard !ids.isEmpty else { return }
        let index = current.flatMap { ids.firstIndex(of: $0) }
        let next = ids[min(max((index ?? (offset > 0 ? -1 : ids.count)) + offset, 0), ids.count - 1)]
        if activePane == .projects { selectProject(next) }
        else if activePane == .tasks { selectTask(next) }
    }

    func start() {
        guard monitor == nil else { return }
        monitor = Task { [weak self] in
            guard let self else { return }
            if !self.loaded { await self.open() }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(4)) } catch { break }
                if !self.loaded { await self.open() }
                else { await self.refresh() }
            }
        }
    }

    func stopMonitoring() { monitor?.cancel(); monitor = nil }

    func open() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            if store == nil {
                switch kind {
                case .tasks:
                    let url = workspaceDirectory.appendingPathComponent("pa3.sqlite")
                    databaseURL = url
                    store = TaskStore(url: url, backups: WorkspaceStorage.backups(for: workspaceDirectory))
                case .notes:
                    databaseURL = workspaceDirectory
                    store = NoteDirectoryStore(rootURL: workspaceDirectory)
                }
            }
            guard let store else { return }
            install(try await store.open())
            loaded = true
            onFocusRequested?()
            errorMessage = ""
            storageStatus = await store.status(selectedItemID: selectedTaskID)
            Logger.info("\(kind.headerTitle) storage opened: \(databaseURL?.path ?? "")")
        } catch {
            errorMessage = describeError(error)
            storageStatus = kind == .tasks ? "Task database unavailable" : "Notes folder unavailable"
        }
    }

    func refresh() async {
        guard let store, !busy, saving == nil, !conflict else { return }
        storageStatus = dirty ? "Unsaved changes" : await store.status(selectedItemID: selectedTaskID)
        guard !dirty, editorMode == .normal else { return }
        do {
            let snapshot = try await store.load()
            guard !busy, saving == nil, !conflict, !dirty, editorMode == .normal else { return }
            install(snapshot)
            errorMessage = ""
        } catch { errorMessage = describeError(error) }
    }

    func revealStorageInFinder() {
        guard let store else { return }
        let itemID = selectedTaskID
        let projectID = selectedProjectID
        Task {
            let url = await store.revealURL(selectedItemID: itemID, selectedProjectID: projectID)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    func databaseLoadCount() async -> Int { await store?.loadCount ?? 0 }

    private func describeError(_ error: Error) -> String {
        if case TaskStoreError.conflict = error { return kind.conflictMessage }
        if case TaskStoreError.downloading = error {
            return kind == .tasks ? "Downloading the task database from iCloud…" : "Downloading notes from iCloud…"
        }
        return error.localizedDescription
    }

    private func install(_ snapshot: TaskSnapshot) {
        categories = snapshot.categories
        projects = snapshot.projects
        tasks = snapshot.tasks
        if noteReadWarnings != snapshot.noteReadWarnings { noteReadWarnings = snapshot.noteReadWarnings }
        if !projects.contains(where: { $0.id == selectedProjectID }) { selectedProjectID = projects.first?.id }
        if !tasks.contains(where: { $0.id == selectedTaskID && $0.projectID == selectedProjectID }) {
            selectedTaskID = defaultTaskID(for: selectedProjectID)
        }
        revealSelectedProject()
        loadSelection()
    }

    private func defaultTaskID(for projectID: String?) -> String? {
        guard let projectID else { return nil }
        if !kind.supportsTaskMetadata {
            return sortedNotes(tasks.filter { $0.projectID == projectID }).first?.id
        }
        let tickets = sortedTickets(tasks.filter { $0.projectID == projectID })
        return tickets.first { !$0.isCompleted }?.id ?? (showCompleted ? tickets.first?.id : nil)
    }

    private func revealSelectedProject() {
        guard revealedProjectID != selectedProjectID else { return }
        var parent = selectedProject?.parentID
        var seen = Set<String>()
        while let id = parent, seen.insert(id).inserted {
            expandedProjects.insert(id)
            parent = projects.first { $0.id == id }?.parentID
        }
        revealedProjectID = selectedProjectID
    }

    private func loadSelection() {
        let body = selectedTask?.body ?? ""
        let changed = displayedTaskID != selectedTaskID || draft != body
        draft = body
        savedBody = draft
        if changed, editorMode != .normal { editorMode = .normal }
        displayedTaskID = selectedTaskID
        preferences.set(selectedProjectID, forKey: prefKey("selectedProject"))
        preferences.set(selectedTaskID, forKey: prefKey("selectedTask"))
    }

    func edit(_ body: String) {
        guard selectedTaskID != nil else { return }
        draft = body
        if let index = tasks.firstIndex(where: { $0.id == selectedTaskID }) { tasks[index].body = body }
        storageStatus = dirty ? "Unsaved changes" : storageStatus
        saveDebounce?.cancel()
        guard !conflict, editorMode == .normal else { return }
        saveDebounce = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            await self?.flush()
        }
    }

    @discardableResult
    func flush() async -> Bool {
        guard editorMode == .normal else { return !dirty }
        saveDebounce?.cancel()
        saveDebounce = nil
        if let saving { return await saving.value }
        guard !conflict else { return false }
        guard let store, let id = selectedTaskID, dirty else { return !dirty }
        let operation = Task { [self] in
            defer { saving = nil }
            while dirty, editorMode == .normal {
                let body = draft
                let expected = savedBody
                storageStatus = "Saving…"
                do {
                    try await store.saveTask(id, body: body, expectedBody: expected)
                    savedBody = body
                    if let noteStore = store as? NoteDirectoryStore {
                        let attributes = await noteStore.savedNoteAttributes(id)
                        if let index = tasks.firstIndex(where: { $0.id == id }) {
                            tasks[index].noteModifiedAt = attributes.modified ?? tasks[index].noteModifiedAt
                            tasks[index].noteSize = attributes.size ?? body.utf8.count
                        }
                    }
                    errorMessage = ""
                    let status = await store.status(selectedItemID: id)
                    storageStatus = dirty ? "Unsaved changes" : status
                } catch {
                    if case TaskStoreError.conflict = error { conflict = true }
                    errorMessage = describeError(error)
                    storageStatus = "Draft kept in this window · save failed"
                    return false
                }
            }
            return !dirty
        }
        saving = operation
        return await operation.value
    }

    private var needsSaveBeforeSelectionChange: Bool {
        dirty || editorMode != .normal || saving != nil
    }

    func selectProject(_ id: String?) {
        guard id != selectedProjectID, !busy, !conflict else { return }
        if needsSaveBeforeSelectionChange {
            saveAndSelect { [self] in applyProjectSelection(id) }
        } else {
            applyProjectSelection(id)
        }
    }

    func selectTask(_ id: String?) {
        guard id != selectedTaskID, !busy, !conflict else { return }
        if needsSaveBeforeSelectionChange {
            saveAndSelect { [self] in applyTaskSelection(id) }
        } else {
            applyTaskSelection(id)
        }
    }

    private func saveAndSelect(_ apply: @escaping @MainActor () -> Void) {
        guard !busy, store != nil else { return }
        busy = true
        Task { [self] in
            defer { busy = false }
            guard await finishEditing() else { return }
            apply()
        }
    }

    private func applyProjectSelection(_ id: String?) {
        if isSearchingTasks || !search.isEmpty {
            isSearchingTasks = false
            preSearchTaskID = nil
            search = ""
        }
        selectedProjectID = id
        selectedTaskID = defaultTaskID(for: id)
        revealSelectedProject()
        loadSelection()
    }

    private func applyTaskSelection(_ id: String?) {
        selectedTaskID = id
        loadSelection()
    }

    func addProject(name: String, categoryID: String, parentID: String?) {
        perform(after: { [self] in
            collapsedCategories.remove(categoryID)
            activatePane(.projects)
        }) { [self] store in
            selectedProjectID = try await store.addProject(name: name, categoryID: categoryID, parentID: parentID)
            selectedTaskID = nil
        }
    }
    func addCategory(name: String) { perform { _ = try await $0.addCategory(name: name) } }
    func renameCategory(_ id: String, name: String) {
        perform { [self] store in
            let updated = try await store.renameCategory(id, name: name)
            remapPathPrefix(from: id, to: updated)
        }
    }
    func renameProject(_ id: String, name: String) {
        perform { [self] store in
            let updated = try await store.renameProject(id, name: name)
            remapPathPrefix(from: id, to: updated)
        }
    }
    func moveProject(_ id: String, parentID: String?, categoryID: String) {
        perform { [self] store in
            let updated = try await store.moveProject(id, to: parentID, categoryID: categoryID)
            remapPathPrefix(from: id, to: updated)
        }
    }
    func deleteProject(_ id: String) { perform { try await $0.deleteEmptyProject(id) } }
    func moveTask(_ id: String, projectID: String) {
        guard !conflict, let source = tasks.first(where: { $0.id == id }),
              source.projectID != projectID, projects.contains(where: { $0.id == projectID }) else { return }
        perform { [self] store in
            let updated = try await store.moveTask(id, projectID: projectID)
            if selectedTaskID == id { selectedTaskID = updated }
        }
    }

    private func remapPathPrefix(from oldPrefix: String, to newPrefix: String) {
        guard oldPrefix != newPrefix else { return }
        func remap(_ value: String) -> String {
            if value == oldPrefix { return newPrefix }
            if value.hasPrefix(oldPrefix + "/") { return newPrefix + value.dropFirst(oldPrefix.count) }
            return value
        }
        if let project = selectedProjectID { selectedProjectID = remap(project) }
        if let task = selectedTaskID { selectedTaskID = remap(task) }
        if let revealed = revealedProjectID { revealedProjectID = remap(revealed) }
        expandedProjects = Set(expandedProjects.map(remap))
        collapsedCategories = Set(collapsedCategories.map(remap))
    }

    static let newDocumentTemplate = "# "

    func addTask() {
        guard let project = selectedProjectID else { return }
        perform(after: { [self] in
            isSearchingTasks = false
            preSearchTaskID = nil
            search = ""
            editorMode = .insert
            activatePane(.description)
            if let editor, editor.string == draft {
                let end = (draft as NSString).length
                editor.setSelectedRange(NSRange(location: end, length: 0))
            }
        }) { [self] store in selectedTaskID = try await store.addTask(projectID: project, body: Self.newDocumentTemplate) }
    }

    func requestDelete() {
        guard selectedTaskID != nil, !busy, !conflict, editorMode != .dictation else { return }
        showingDeletePrompt = true
    }

    func deleteTask() {
        guard let id = selectedTaskID else { return }
        perform { [self] store in
            try await store.deleteTask(id, expectedBody: savedBody)
            selectedTaskID = nil
        }
    }

    func toggleCompletion(_ id: String) {
        guard !conflict, let taskStore = store as? TaskStore else { return }
        perform { _ in try await taskStore.toggleCompletion(id) }
    }

    /// Selection and structural changes are serialized after the current draft
    /// has saved. A failed save never changes the editing destination.
    private func perform(after: (@MainActor () -> Void)? = nil, _ operation: @escaping @MainActor (any TaskWorkspaceStore) async throws -> Void) {
        guard !busy, let store else { return }
        busy = true
        Task { [self] in
            defer { busy = false }
            guard await finishEditing() else { return }
            do {
                try await operation(store)
                install(try await store.load())
                after?()
                storageStatus = await store.status(selectedItemID: selectedTaskID)
                errorMessage = ""
            } catch { errorMessage = describeError(error) }
        }
    }

    func saveConflictCopy() {
        guard conflict, let store, let projectID = selectedProjectID else { return }
        busy = true
        Task { [self] in
            defer { busy = false }
            await finishDictation(save: false)
            if let saving { _ = await saving.value }
            do {
                selectedTaskID = try await store.addTask(projectID: projectID, body: draft)
                conflict = false
                install(try await store.load())
                errorMessage = ""
                storageStatus = await store.status(selectedItemID: selectedTaskID)
            } catch { errorMessage = describeError(error) }
        }
    }

    func discardDraftAndReload() {
        guard !busy, let store else { return }
        busy = true
        Task { [self] in
            defer { busy = false }
            await finishDictation(save: false)
            if let saving { _ = await saving.value }
            saveDebounce?.cancel()
            do {
                let snapshot = try await store.load()
                conflict = false
                install(snapshot)
                errorMessage = ""
                storageStatus = await store.status(selectedItemID: selectedTaskID)
            } catch { errorMessage = describeError(error) }
        }
    }

    func beginDictation() {
        guard !busy, !conflict, selectedTaskID != nil, editorMode != .dictation else { return }
        busy = true
        Task { [self] in
            defer { busy = false }
            await beforeDictation?()
            let selection = editor?.selectionForReplacement ?? NSRange(location: (draft as NSString).length, length: 0)
            editor?.setMode(.normal, notify: false)
            insertion = TaskDictationInsertion(text: draft, selection: selection)
            activatePane(.description, requestFocus: false)
            dictation.beginNewSession()
            editorMode = .dictation
            dictation.startDictation()
        }
    }

    func finishDictation(save: Bool = true, discard: Bool = false) async {
        if let endingDictation { await endingDictation.value; return }
        guard editorMode == .dictation, let insertion else { return }
        let operation = Task { [self] in
            let text = await dictation.finishForDocument()
            let finalResult: (text: String, cursorLocation: Int)
            if discard {
                finalResult = (insertion.original, insertion.range.location)
            } else {
                let result = insertion.result(for: text)
                finalResult = kind.supportsTaskMetadata
                    ? TaskMetadata.expandingDueFormulas(in: result.body, cursorLocation: result.cursorLocation)
                    : (result.body, result.cursorLocation)
            }
            edit(finalResult.text)
            self.insertion = nil
            editorMode = .normal
            editor?.finishDictation(original: insertion.original, body: finalResult.text, cursorLocation: finalResult.cursorLocation)
            editor?.window?.makeFirstResponder(editor)
            onFocusRequested?()
            if save {
                _ = await flush()
                if !dirty, let store {
                    storageStatus = await store.status(selectedItemID: selectedTaskID)
                }
            } else {
                saveDebounce?.cancel()
                saveDebounce = nil
            }
            endingDictation = nil
        }
        endingDictation = operation
        await operation.value
    }

    func prepareToClose() async -> Bool {
        while busy { try? await Task.sleep(for: .milliseconds(20)) }
        let saved = await finishEditing()
        if saved { stopMonitoring() }
        return saved
    }

    func projectPath(_ project: TaskProject) -> String {
        var names = [project.name]
        var parent = project.parentID
        var seen: Set<String> = [project.id]
        while let id = parent, seen.insert(id).inserted, let item = projects.first(where: { $0.id == id }) {
            names.insert(item.name, at: 0)
            parent = item.parentID
        }
        return names.joined(separator: " / ")
    }
}
