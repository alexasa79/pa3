import AppKit
import SwiftUI

private struct ProjectBranch: Identifiable {
    var id: String { project.id }
    let project: TaskProject
    var children: [ProjectBranch]?
}

private struct ManagerRowSelection: ViewModifier {
    let selected: Bool

    func body(content: Content) -> some View {
        content.listRowBackground(
            RoundedRectangle(cornerRadius: 5)
                .fill(selected ? Color(nsColor: PaperTheme.selection) : .clear)
        )
    }
}

private struct ProjectTreeRow: View {
    let branch: ProjectBranch
    let selectedID: String?
    @Binding var expanded: Set<String>
    let menu: (TaskProject) -> AnyView
    let dropType: String
    let moveItem: (String, String) -> Void
    @State private var dropTargeted = false

    var body: some View {
        Group {
            if let children = branch.children {
                DisclosureGroup(isExpanded: Binding(
                    get: { expanded.contains(branch.id) },
                    set: { if $0 { expanded.insert(branch.id) } else { expanded.remove(branch.id) } }
                )) {
                    ForEach(children) { child in
                        ProjectTreeRow(branch: child, selectedID: selectedID, expanded: $expanded, menu: menu, dropType: dropType, moveItem: moveItem)
                    }
                } label: { label }
            } else { label }
        }.tag(branch.id).modifier(ManagerRowSelection(selected: selectedID == branch.id))
    }

    private var label: some View {
        Label(branch.project.name, systemImage: "folder")
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background(dropTargeted ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 4))
            .onDrop(of: [dropType], isTargeted: $dropTargeted) { providers in
                guard providers.count == 1, let provider = providers.first,
                      provider.hasItemConformingToTypeIdentifier(dropType) else { return false }
                provider.loadDataRepresentation(forTypeIdentifier: dropType) { data, _ in
                    guard let data, let id = String(data: data, encoding: .utf8) else { return }
                    Task { @MainActor in moveItem(id, branch.id) }
                }
                return true
            }
            .id(branch.id)
            .contextMenu { menu(branch.project) }
    }
}

private enum TaskNameAction {
    case project(categoryID: String, parentID: String?)
    case renameProject(String)
    case category
    case renameCategory(String)
}

struct TaskManagerView: View {
    @ObservedObject var model: TaskManagerModel
    private var itemDragType: String { "com.local.pa3.\(model.kind.rawValue)-project-item" }
    @State private var nameAction: TaskNameAction = .category
    @State private var name = ""
    @State private var promptTitle = ""
    @State private var showingNamePrompt = false
    @State private var newProjectName = ""
    @State private var showingDiscard = false
    @State private var showingNoteReadWarnings = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if model.loaded {
                TaskPanes(model: model, projects: AnyView(projectsPane), tasks: AnyView(tasksPane), editor: AnyView(editorPane))
            } else {
                ContentUnavailableView {
                    Label(model.kind == .tasks ? "Task database" : "Notes folder", systemImage: "icloud")
                } description: {
                    Text(model.errorMessage.isEmpty ? model.storageStatus : model.errorMessage)
                } actions: {
                    Button("Retry") { Task { await model.open() } }.disabled(model.busy)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if model.loaded, !model.errorMessage.isEmpty { errorBanner }
            Divider()
            HStack {
                Image(systemName: "icloud")
                Text(model.storageStatus).lineLimit(1).help(model.storageStatus)
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
                if !model.noteReadWarnings.isEmpty { noteReadWarningsButton }
                Button(model.kind.showStorageButtonTitle) {
                    model.revealStorageInFinder()
                }.buttonStyle(.plain).disabled(model.databaseURL == nil)
            }
            .font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 14).padding(.vertical, 8)
        }
        .background(Color(nsColor: PaperTheme.canvas))
        .foregroundStyle(Color(nsColor: PaperTheme.ink))
        .tint(Color(nsColor: PaperTheme.ink))
        .alert(promptTitle, isPresented: $showingNamePrompt) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") { saveName() }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .alert("Delete this \(model.kind.itemSingular)?", isPresented: $model.showingDeletePrompt) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { model.deleteTask() }
        } message: {
            Text(model.selectedTask.map { $0.isUntitled ? model.kind.untitledTitle : $0.subject } ?? "")
        }
        .alert("New project in \(model.newProjectCategory?.name ?? model.kind.sectionSingular)", isPresented: $model.showingNewProjectPrompt) {
            TextField("Name", text: $newProjectName)
            Button("Cancel", role: .cancel) { model.onFocusRequested?() }
            Button("Save") {
                if let category = model.newProjectCategory {
                    model.addProject(name: newProjectName, categoryID: category.id, parentID: nil)
                }
            }.disabled(newProjectName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .onChange(of: model.showingNewProjectPrompt) { _, showing in
            if showing { newProjectName = "" }
        }
        .alert("Discard this window's draft and reload?", isPresented: $showingDiscard) {
            Button("Cancel", role: .cancel) {}
            Button("Discard draft", role: .destructive) { model.discardDraftAndReload() }
        }
        .sheet(isPresented: $model.showingShortcutHelp, onDismiss: { model.onFocusRequested?() }) {
            TaskShortcutHelpView(model: model)
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Label(model.kind.headerTitle, systemImage: model.kind.headerIcon).font(.system(size: 19, weight: .semibold))
            Spacer()
            Button { model.addTask() } label: { Label(model.kind.newItemButtonTitle, systemImage: "plus") }
                .disabled(model.selectedProjectID == nil || model.busy || model.conflict)
            Menu {
                Button("\(model.kind.newSectionTitle)…") { prompt(model.kind.newSectionTitle, action: .category) }
                Menu(model.kind.renameSectionTitle) {
                    ForEach(model.categories) { category in
                        Button(category.name) { prompt(model.kind.renameSectionTitle, action: .renameCategory(category.id), current: category.name) }
                    }
                }
                Divider()
                Button("Refresh from disk") { Task { await model.refresh() } }
            } label: { Image(systemName: "gearshape") }.menuStyle(.borderlessButton).fixedSize()
                .disabled(!model.loaded || model.busy)
            Button {
                if model.editorMode == .dictation { model.dictation.toggleShortcuts() }
                else { model.showingShortcutHelp = true }
            } label: { Image(systemName: "questionmark.circle") }.help("Keyboard shortcuts (?)")
        }.padding(.horizontal, 16).padding(.vertical, 12).background(Color(nsColor: PaperTheme.paper))
    }

    private var projectsPane: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Projects").font(.headline)
                Spacer()
                Menu {
                    ForEach(model.categories) { category in
                        Button("New project in \(category.name)…") { prompt("New project", action: .project(categoryID: category.id, parentID: nil)) }
                    }
                } label: { Image(systemName: "plus") }.menuStyle(.borderlessButton).fixedSize().help("New project")
            }.padding(12).background(paneHighlight(.projects))
            ScrollViewReader { proxy in
                List(selection: Binding(get: { model.selectedProjectID }, set: { model.selectProject($0) })) {
                    ForEach(model.categories) { category in
                        Section {
                            if !model.collapsedCategories.contains(category.id) {
                                ForEach(branches(categoryID: category.id, parentID: nil)) { branch in
                                    ProjectTreeRow(branch: branch, selectedID: model.selectedProjectID,
                                                   expanded: $model.expandedProjects,
                                                   menu: { AnyView(projectMenu($0)) }, dropType: itemDragType,
                                                   moveItem: { model.moveTask($0, projectID: $1) })
                                }
                                if !model.projects.contains(where: { $0.categoryID == category.id }) {
                                    Button("Add project…") { prompt("New project", action: .project(categoryID: category.id, parentID: nil)) }
                                        .foregroundStyle(.secondary).buttonStyle(.borderless)
                                }
                            }
                        } header: {
                            Button {
                                if model.collapsedCategories.contains(category.id) { model.collapsedCategories.remove(category.id) }
                                else { model.collapsedCategories.insert(category.id) }
                            } label: {
                                HStack {
                                    Image(systemName: model.collapsedCategories.contains(category.id) ? "chevron.right" : "chevron.down")
                                    Text(category.name)
                                    Spacer()
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                                .accessibilityLabel(category.name)
                                .accessibilityValue(model.collapsedCategories.contains(category.id) ? "Collapsed" : "Expanded")
                        }
                    }
                }.listStyle(.sidebar).scrollContentBackground(.hidden)
                .onChange(of: model.selectedProjectID) { _, id in
                    if let id {
                        proxy.scrollTo(id)
                        model.onScrollSelectionRequested?(.projects)
                    }
                }
                .onAppear {
                    if let id = model.selectedProjectID {
                        proxy.scrollTo(id)
                        model.onScrollSelectionRequested?(.projects)
                    }
                }
            }
            HStack {
                Button("\(model.kind.newSectionTitle)…") { prompt(model.kind.newSectionTitle, action: .category) }
                Spacer()
                Button("Subproject…") {
                    if let project = model.selectedProject {
                        prompt("New subproject", action: .project(categoryID: project.categoryID, parentID: project.id))
                    }
                }.disabled(model.selectedProject == nil)
            }.font(.system(size: 11)).padding(10)
        }.disabled(model.busy || model.conflict)
    }

    private func branches(categoryID: String, parentID: String?, ancestors: Set<String> = []) -> [ProjectBranch] {
        model.projects.filter { $0.categoryID == categoryID && $0.parentID == parentID && !ancestors.contains($0.id) }.map { project in
            let children = branches(categoryID: categoryID, parentID: project.id, ancestors: ancestors.union([project.id]))
            return ProjectBranch(project: project, children: children.isEmpty ? nil : children)
        }
    }

    @ViewBuilder private func projectMenu(_ project: TaskProject) -> some View {
        Button("New subproject…") { prompt("New subproject", action: .project(categoryID: project.categoryID, parentID: project.id)) }
        Button("Rename…") { prompt("Rename project", action: .renameProject(project.id), current: project.name) }
        Menu("Move to \(model.kind.sectionSingular)") {
            ForEach(model.categories) { category in
                Button(category.name) { model.moveProject(project.id, parentID: nil, categoryID: category.id) }
            }
        }
        Menu("Move under project") {
            ForEach(model.projects.filter { $0.id != project.id }) { parent in
                Button(model.projectPath(parent)) { model.moveProject(project.id, parentID: parent.id, categoryID: parent.categoryID) }
            }
        }
        Divider()
        Button("Delete empty project", role: .destructive) { model.deleteProject(project.id) }
    }

    private func sortMenu<Sort: Hashable>(_ items: String, selection: Binding<Sort>,
                                           options: [Sort], title: @escaping (Sort) -> String) -> some View {
        Menu {
            Picker("Sort by", selection: selection) {
                ForEach(options, id: \.self) { sort in
                    Text(title(sort)).tag(sort)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Label("Sort \(items)", systemImage: "arrow.up.arrow.down")
                .labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Sort \(items) by \(title(selection.wrappedValue))")
        .disabled(model.selectedProjectID == nil)
    }

    private var sortDirectionButton: some View {
        let direction = model.sortDirection
        return Button {
            model.sortDirection = direction.reversed
        } label: {
            Label("Sort order", systemImage: direction == .ascending ? "arrow.up" : "arrow.down")
                .labelStyle(.iconOnly)
        }
        .buttonStyle(.borderless)
        .accessibilityValue(direction.title)
        .help("\(direction.title) order. Click for \(direction.reversed.title.lowercased()) order.")
        .disabled(model.selectedProjectID == nil)
    }

    private var tasksPane: some View {
        let filtered = model.visibleTasks
        let total = model.projectTasks.count
        let hasQuery = !model.search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(model.selectedProject?.name ?? model.kind.headerTitle).font(.headline).lineLimit(1)
                Spacer()
                if model.kind == .notes {
                    sortMenu("notes", selection: $model.noteSort, options: NoteSort.allCases, title: { $0.title })
                } else {
                    sortMenu("tickets", selection: $model.ticketSort, options: TicketSort.allCases, title: { $0.title })
                }
                sortDirectionButton
                Button {
                    model.activatePane(.tasks, requestFocus: false)
                    model.beginTaskSearch()
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .buttonStyle(.plain)
                .foregroundStyle(model.isSearchingTasks ? Color.accentColor : .secondary)
                .help("Search this project (/)")
                .disabled(model.selectedProjectID == nil)
                Text(hasQuery ? "\(filtered.count)/\(total)" : "\(filtered.count)")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }.padding(12).background(paneHighlight(.tasks))
            if model.isSearchingTasks {
                taskSearchDialog(matchCount: filtered.count, totalCount: total)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
            }
            ScrollViewReader { proxy in
                List(selection: Binding(get: { model.selectedTaskID }, set: { model.selectTask($0) })) {
                    ForEach(filtered) { task in
                        let selected = model.selectedTaskID == task.id
                        let detailColor = selected ? Color(nsColor: PaperTheme.ink) : .secondary
                        let title = task.isUntitled ? model.kind.untitledTitle : task.subject
                        HStack(alignment: .top, spacing: 8) {
                            if model.kind.supportsTaskMetadata {
                                Button { model.toggleCompletion(task.id) } label: { Image(systemName: task.isCompleted ? "checkmark.circle.fill" : "circle") }
                                    .buttonStyle(.plain).help(task.isCompleted ? "Reopen task" : "Complete task")
                            }
                            VStack(alignment: .leading, spacing: model.kind == .notes ? 1 : 4) {
                                Text(title).fontWeight(.bold).lineLimit(2)
                                    .strikethrough(model.kind.supportsTaskMetadata && task.isCompleted)
                                if let timestamp = task.noteTimestamp {
                                    Text(timestamp)
                                        .font(.system(size: 10))
                                        .monospacedDigit()
                                        .foregroundStyle(detailColor)
                                        .lineLimit(1)
                                }
                                if model.kind.supportsTaskMetadata, (task.metadata.priority != nil || task.metadata.due != nil) {
                                    HStack(spacing: 6) {
                                        if let priority = task.metadata.priority { priorityBadge(priority, selected: selected) }
                                        if let due = task.metadata.due { Text(due) }
                                    }.font(.system(size: 11)).foregroundStyle(detailColor)
                                }
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "line.3.horizontal")
                                .foregroundStyle(detailColor)
                                .padding(4)
                                .contentShape(Rectangle())
                                .help("Drag to another project")
                                .accessibilityLabel("Drag \(title) to another project")
                                .onDrag {
                                    let provider = NSItemProvider()
                                    provider.registerDataRepresentation(forTypeIdentifier: itemDragType, visibility: .ownProcess) { completion in
                                        completion(Data(task.id.utf8), nil)
                                        return nil
                                    }
                                    return provider
                                }
                        }.padding(.vertical, 4).tag(task.id).id(task.id)
                            .modifier(ManagerRowSelection(selected: selected))
                            .contextMenu {
                                Menu("Move to project") {
                                    ForEach(model.projects) { project in
                                        Button(model.projectPath(project)) { model.moveTask(task.id, projectID: project.id) }
                                    }
                                }
                            }
                    }
                }.listStyle(.inset).scrollContentBackground(.hidden)
                    .overlay {
                        if filtered.isEmpty {
                            let message = model.selectedProjectID == nil
                                ? "Create or select a project."
                                : (hasQuery ? "No matching \(model.kind.itemPlural)." : "No \(model.kind.itemPlural) yet. Use \(model.kind.newItemButtonTitle).")
                            Text(message)
                                .font(.callout).foregroundStyle(.secondary).padding()
                        }
                    }
                    .onChange(of: model.selectedTaskID) { _, id in
                        if let id {
                            proxy.scrollTo(id)
                            model.onScrollSelectionRequested?(.tasks)
                        }
                    }
                    .onChange(of: model.noteSort) { _, _ in
                        if let id = model.selectedTaskID { proxy.scrollTo(id) }
                    }
                    .onChange(of: model.ticketSort) { _, _ in
                        if let id = model.selectedTaskID { proxy.scrollTo(id) }
                    }
                    .onChange(of: model.sortDirection) { _, _ in
                        if let id = model.selectedTaskID { proxy.scrollTo(id) }
                    }
                    .onAppear {
                        if let id = model.selectedTaskID {
                            proxy.scrollTo(id)
                            model.onScrollSelectionRequested?(.tasks)
                        }
                    }
            }
            if model.kind.supportsTaskMetadata {
                Toggle("Show completed", isOn: $model.showCompleted).font(.system(size: 12)).padding(12)
            }
        }.disabled(model.busy || model.conflict)
    }

    private func taskSearchDialog(matchCount: Int, totalCount: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("/")
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                TaskSearchField(
                    text: Binding(get: { model.search }, set: { model.updateSearch($0) }),
                    placeholder: "Filter \(model.kind.itemPlural)…",
                    onMove: { model.moveSelection($0) },
                    onCommit: { model.commitTaskSearch() },
                    onCancel: { model.cancelTaskSearch() }
                )
                .frame(height: 18)
                Button { model.cancelTaskSearch() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Clear search (Esc)")
            }
            HStack {
                Text("↑↓ select · ⏎ open · esc clear")
                Spacer()
                Text("\(matchCount) of \(totalCount)")
                    .monospacedDigit()
            }
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: PaperTheme.paper))
                .shadow(color: .black.opacity(0.08), radius: 4, y: 2)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color(nsColor: PaperTheme.ink).opacity(0.18), lineWidth: 1)
        )
    }

    private var editorPane: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(model.kind.editorHeading).font(.headline)
                Spacer()
                Text(model.editorMode.rawValue).font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundStyle(.secondary)
                Button("Type") { model.editor?.setMode(.insert); model.activatePane(.description) }
                    .disabled(model.selectedTaskID == nil || model.editorMode == .dictation || model.busy)
                Button { model.beginDictation() } label: { Image(systemName: "mic") }.help("Dictate at cursor or replace selected text")
                    .disabled(model.selectedTaskID == nil || model.editorMode == .dictation || model.busy || model.conflict)
                Button { model.requestDelete() } label: { Image(systemName: "trash") }.help("Delete \(model.kind.itemSingular)")
                    .disabled(model.selectedTaskID == nil || model.busy || model.conflict || model.editorMode == .dictation)
            }.padding(12).background(paneHighlight(.description))
            Divider()
            ZStack {
                TaskEditorView(model: model).opacity(model.editorMode == .dictation ? 0 : 1)
                    .allowsHitTesting(model.editorMode != .dictation)
                if model.editorMode == .dictation {
                    DictationView(controller: model.dictation, embedded: true)
                } else if model.selectedTaskID == nil {
                    let subtitle = model.kind == .tasks
                        ? "The first line of its description becomes the subject."
                        : "The first line of a note becomes its title."
                    ContentUnavailableView("Select a \(model.kind.itemSingular)", systemImage: "text.alignleft", description: Text(subtitle))
                }
            }
        }
    }

    private var noteReadWarningsButton: some View {
        let count = model.noteReadWarnings.count
        return Button {
            showingNoteReadWarnings = true
        } label: {
            Label(count == 1 ? "1 note unavailable" : "\(count) notes unavailable", systemImage: "exclamationmark.triangle")
        }
        .popover(isPresented: $showingNoteReadWarnings) {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(model.noteReadWarnings, id: \.self) { warning in
                        Text(warning).textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(width: 360, height: 140)
            .padding(12)
        }
    }

    private var errorBanner: some View {
        HStack {
            Image(systemName: "exclamationmark.triangle")
            Text(model.errorMessage).font(.callout).textSelection(.enabled)
            Spacer()
            if model.conflict { Button("Save draft as new \(model.kind.itemSingular)") { model.saveConflictCopy() } }
            else { Button("Retry save") { Task { await model.flush() } } }
            Button("Reload…") { showingDiscard = true }
        }.padding(12).background(Color.orange.opacity(0.13)).disabled(model.busy)
    }

    private func prompt(_ title: String, action: TaskNameAction, current: String = "") {
        promptTitle = title; nameAction = action; name = current; showingNamePrompt = true
    }
    private func saveName() {
        switch nameAction {
        case .project(let category, let parent): model.addProject(name: name, categoryID: category, parentID: parent)
        case .renameProject(let id): model.renameProject(id, name: name)
        case .category: model.addCategory(name: name)
        case .renameCategory(let id): model.renameCategory(id, name: name)
        }
    }

    private func paneHighlight(_ pane: TaskPane) -> Color {
        model.activePane == pane ? Color.accentColor.opacity(0.12) : .clear
    }

    private func priorityBadge(_ priority: Int, selected: Bool) -> some View {
        let tint: Color = switch priority {
        case 0: .red
        case 1: .orange
        case 2: .blue
        default: .secondary
        }
        return Text("P\(priority)")
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .foregroundStyle(selected ? Color(nsColor: PaperTheme.ink) : tint)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    }
}

/// Native split views preserve the initial 25/25/50 proportions and let the
/// user resize each pane. HSplitView otherwise distributes flexible panes equally.
private struct TaskPanes: NSViewRepresentable {
    let model: TaskManagerModel
    let projects: AnyView
    let tasks: AnyView
    let editor: AnyView

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> NSSplitView {
        let split = TaskPaneSplitView(frame: NSRect(x: 0, y: 0, width: 1240, height: 600))
        split.isVertical = true
        split.dividerStyle = .thin
        split.delegate = context.coordinator
        split.savedWidths = model.paneWidths
        let widths: [CGFloat] = [309.5, 309.5, 619]
        var x: CGFloat = 0
        for (index, root) in [projects, tasks, editor].enumerated() {
            let host = TaskPaneHostingView(rootView: themed(root))
            host.identifier = NSUserInterfaceItemIdentifier("tasks.pane.\(TaskPane.allCases[index].rawValue)")
            host.usesThemedSelection = index < 2
            host.sizingOptions = []
            host.frame = NSRect(x: x, y: 0, width: widths[index], height: 600)
            host.autoresizingMask = [.width, .height]
            split.addArrangedSubview(host)
            context.coordinator.hosts.append(host)
            x += widths[index] + 1
        }
        return split
    }

    func updateNSView(_ split: NSSplitView, context: Context) {
        for (host, root) in zip(context.coordinator.hosts, [projects, tasks, editor]) { host.rootView = themed(root) }
    }

    private func themed(_ view: AnyView) -> AnyView {
        AnyView(view.background(Color(nsColor: PaperTheme.canvas))
            .foregroundStyle(Color(nsColor: PaperTheme.ink)).tint(Color(nsColor: PaperTheme.ink)))
    }

    final class Coordinator: NSObject, NSSplitViewDelegate {
        let model: TaskManagerModel
        var hosts: [NSHostingView<AnyView>] = []

        init(model: TaskManagerModel) { self.model = model }

        func splitViewDidResizeSubviews(_ notification: Notification) {
            guard let split = notification.object as? TaskPaneSplitView, split.positioned else { return }
            let widths = split.arrangedSubviews.map { $0.frame.width }
            guard widths.count == 3, widths.allSatisfy({ $0.isFinite && $0 > 0 }),
                  abs(widths.reduce(0, +) + 2 * split.dividerThickness - split.bounds.width) < 1,
                  model.paneWidths != widths else { return }
            model.paneWidths = widths
        }

        func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
            dividerIndex == 0 ? 180 : splitView.subviews[1].frame.minX + 200
        }
        func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
            dividerIndex == 0 ? splitView.subviews[1].frame.maxX - 200 : splitView.bounds.width - 400
        }
    }
}

private final class TaskPaneHostingView: NSHostingView<AnyView> {
    var usesThemedSelection = false

    override var acceptsFirstResponder: Bool { true }

    override func layout() {
        super.layout()
        // Keep native list selection while drawing its background with PaperTheme.
        if usesThemedSelection {
            suppressNativeSelection(in: self)
        }
    }

    private func suppressNativeSelection(in view: NSView) {
        if let table = view as? NSTableView {
            if table.selectionHighlightStyle != .none {
                table.selectionHighlightStyle = .none
            }
            return
        }
        for child in view.subviews {
            suppressNativeSelection(in: child)
        }
    }
}

private struct TaskSearchField: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String = "Filter tasks…"
    var onMove: (Int) -> Void
    var onCommit: () -> Void
    var onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.identifier = NSUserInterfaceItemIdentifier("tasks.search.field")
        field.placeholderString = placeholder
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.textColor = PaperTheme.ink
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = context.coordinator
        field.stringValue = text
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: TaskSearchField
        init(_ parent: TaskSearchField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.cancelOperation(_:)):
                parent.onCancel(); return true
            case #selector(NSResponder.insertNewline(_:)):
                parent.onCommit(); return true
            case #selector(NSResponder.moveDown(_:)):
                parent.onMove(1); return true
            case #selector(NSResponder.moveUp(_:)):
                parent.onMove(-1); return true
            default:
                return false
            }
        }
    }
}

private final class TaskPaneSplitView: NSSplitView {
    private(set) var positioned = false
    var savedWidths: [CGFloat]?

    override func layout() {
        super.layout()
        let dividers = 2 * dividerThickness
        guard !positioned, bounds.width >= 780 + dividers, subviews.count == 3 else { return }
        positioned = true
        let previousDelegate = delegate
        delegate = nil
        // Open the right divider first, since AppKit can initially collapse the
        // two leading hosting views while adding arranged subviews.
        if let widths = savedWidths, widths.count == 3, widths.allSatisfy({ $0.isFinite && $0 > 0 }) {
            let available = bounds.width - dividers
            var first = widths[0]
            var second = widths[1]
            if abs(widths.reduce(0, +) - available) >= 1 {
                first = min(max(first, 180), available - 200 - 400)
                second = min(max(second, 200), available - first - 400)
            }
            setPosition(first + dividerThickness + second, ofDividerAt: 1)
            setPosition(first, ofDividerAt: 0)
        } else {
            setPosition(bounds.width * 0.5, ofDividerAt: 1)
            setPosition(bounds.width * 0.25, ofDividerAt: 0)
        }
        delegate = previousDelegate
    }
}

@MainActor
final class TaskManagerWindow: NSWindowController, NSWindowDelegate {
    let model: TaskManagerModel
    var onClose: (() -> Void)?
    private(set) var isPresented = false
    private var keyMonitor: Any?
    private var closing = false
    private var frameAtClose: NSRect?

    init(model: TaskManagerModel) {
        self.model = model
        let window = TaskNavigationWindow(contentRect: NSRect(x: 0, y: 0, width: 1240, height: 720),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = model.kind.windowTitle
        window.minSize = NSSize(width: 900, height: 480)
        window.collectionBehavior.formUnion([.fullScreenPrimary, .moveToActiveSpace])
        window.isReleasedWhenClosed = false
        let hosting = NSHostingView(rootView: TaskManagerView(model: model))
        hosting.sizingOptions = []
        window.contentView = hosting
        super.init(window: window)
        if !window.setFrameUsingName(model.kind.frameAutosaveName) {
            window.center()
        }
        window.setFrameAutosaveName(model.kind.frameAutosaveName)
        window.model = model
        model.onFocusRequested = { [weak window] in
            Task { @MainActor in
                await Task.yield()
                window?.focusActivePane()
            }
        }
        model.onScrollSelectionRequested = { [weak window] pane in
            Task { @MainActor in
                await Task.yield()
                window?.scrollSelectedRowToVisible(in: pane)
            }
        }
        model.onSearchFocusRequested = { [weak window] in
            Task { @MainActor in
                await Task.yield()
                window?.focusSearchField()
            }
        }
        window.delegate = self
    }

    required init?(coder: NSCoder) { nil }

    func present(forTesting: Bool = false) {
        if !isPresented {
            model.cancelTaskSearch()
            model.activatePane(.tasks, requestFocus: false)
        }
        isPresented = true
        model.start()
        if keyMonitor == nil, let window = window as? TaskNavigationWindow {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak window] event in
                guard let window, event.window === window || event.window?.sheetParent === window,
                      window.hasTaskKeyboardFocus || window.attachedSheet?.isKeyWindow == true else { return event }
                return window.handleTaskKey(event) ? nil : event
            }
        }
        if window?.isMiniaturized == true {
            window?.deminiaturize(nil)
        }
        if forTesting {
            // AppKit still needs an ordered window for first responders and sheets.
            window?.alphaValue = 0
            window?.ignoresMouseEvents = true
            (window as? TaskNavigationWindow)?.usesBackgroundTestFocus = true
            window?.makeKeyAndOrderFront(nil)
        } else {
            showWindow(nil)
            if let frame = frameAtClose {
                window?.setFrame(frame, display: true)
                frameAtClose = nil
            }
            NSApp.activate(ignoringOtherApps: true)
        }
        if let window = window as? TaskNavigationWindow {
            window.focusActivePane()
            Task { @MainActor in
                await Task.yield()
                window.scrollSelectedRowToVisible(in: .projects)
                window.scrollSelectedRowToVisible(in: .tasks)
            }
        }
    }

    func hide() {
        isPresented = false
        window?.orderOut(nil)
    }

    func window(_ window: NSWindow, willPositionSheet sheet: NSWindow, using rect: NSRect) -> NSRect {
        if window.alphaValue == 0 {
            sheet.alphaValue = 0
            sheet.ignoresMouseEvents = true
        }
        return rect
    }

    func windowWillUseStandardFrame(_ window: NSWindow, defaultFrame newFrame: NSRect) -> NSRect {
        window.screen?.visibleFrame ?? newFrame
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard !closing else { return false }
        closing = true
        Task {
            defer { closing = false }
            if await model.prepareToClose() {
                frameAtClose = sender.frame
                if sender.alphaValue != 0 {
                    sender.saveFrame(usingName: model.kind.frameAutosaveName)
                }
                hide()
                if let keyMonitor { NSEvent.removeMonitor(keyMonitor); self.keyMonitor = nil }
                onClose?()
            }
        }
        return false
    }
}
