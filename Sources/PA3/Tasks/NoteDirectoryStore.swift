import Darwin
import Foundation

/// Filesystem-backed note store with no database. Top-level directories are
/// sections, nested subdirectories are projects/subprojects, and `.md` files
/// inside projects are notes named with PKB's `YYYY-MM-DDTHH-MM-SS.md` format.
actor NoteDirectoryStore: TaskWorkspaceStore {
    let rootURL: URL
    nonisolated var locationURL: URL { rootURL }
    private(set) var loadCount = 0

    init(rootURL: URL) {
        self.rootURL = rootURL.standardizedFileURL
    }

    func open() throws -> TaskSnapshot {
        try TaskDatabaseLocation.requireDownloaded(rootURL)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        let existingSections = try visibleSubdirectories(in: rootURL)
        if existingSections.isEmpty {
            for name in ["Personal", "Work"] {
                try createDirectoryCoordinated(at: rootURL.appendingPathComponent(name, isDirectory: true))
            }
        }
        return try snapshot()
    }

    func load() throws -> TaskSnapshot {
        loadCount += 1
        return try snapshot()
    }

    func status(selectedItemID: String?) -> String {
        if let selectedItemID, !selectedItemID.isEmpty {
            let fileURL = url(for: selectedItemID)
            if FileManager.default.fileExists(atPath: fileURL.path) {
                return uploadStatus(fileURL)
            }
        }
        return uploadStatus(rootURL)
    }

    func revealURL(selectedItemID: String?, selectedProjectID: String?) -> URL {
        if let selectedItemID, !selectedItemID.isEmpty {
            let fileURL = url(for: selectedItemID)
            if FileManager.default.fileExists(atPath: fileURL.path) { return fileURL }
        }
        if let selectedProjectID, !selectedProjectID.isEmpty {
            let dirURL = url(for: selectedProjectID, isDirectory: true)
            if FileManager.default.fileExists(atPath: dirURL.path) { return dirURL }
        }
        return rootURL
    }

    func addCategory(name: String) throws -> String {
        let valid = try Self.validFolderName(name)
        try ensureSiblingAvailable(valid, in: rootURL)
        let destination = rootURL.appendingPathComponent(valid, isDirectory: true)
        try createDirectoryCoordinated(at: destination)
        return valid
    }

    func renameCategory(_ id: String, name: String) throws -> String {
        let valid = try Self.validFolderName(name)
        let source = url(for: id, isDirectory: true)
        guard directoryExists(at: source) else { throw TaskStoreError.message("The section no longer exists.") }
        if valid == id { return id }
        try ensureSiblingAvailable(valid, in: rootURL, ignoring: id)
        let destination = rootURL.appendingPathComponent(valid, isDirectory: true)
        try moveCoordinated(from: source, to: destination)
        return valid
    }

    func addProject(name: String, categoryID: String, parentID: String?) throws -> String {
        let valid = try Self.validFolderName(name)
        let parentPath = parentID ?? categoryID
        let parentURL = url(for: parentPath, isDirectory: true)
        guard directoryExists(at: parentURL) else { throw TaskStoreError.message("The parent folder no longer exists.") }
        if let parentID {
            guard Self.sectionName(of: parentID) == categoryID else {
                throw TaskStoreError.message("A subproject must have the same section as its parent.")
            }
        }
        try ensureSiblingAvailable(valid, in: parentURL)
        let destination = parentURL.appendingPathComponent(valid, isDirectory: true)
        try createDirectoryCoordinated(at: destination)
        return "\(parentPath)/\(valid)"
    }

    func renameProject(_ id: String, name: String) throws -> String {
        let valid = try Self.validFolderName(name)
        let source = url(for: id, isDirectory: true)
        guard directoryExists(at: source) else { throw TaskStoreError.message("The project no longer exists.") }
        let parentURL = source.deletingLastPathComponent()
        let currentName = source.lastPathComponent
        if valid == currentName { return id }
        try ensureSiblingAvailable(valid, in: parentURL, ignoring: currentName)
        let destination = parentURL.appendingPathComponent(valid, isDirectory: true)
        try moveCoordinated(from: source, to: destination)
        return relativePath(of: destination)
    }

    func moveProject(_ id: String, to parentID: String?, categoryID: String) throws -> String {
        let source = url(for: id, isDirectory: true)
        guard directoryExists(at: source) else { throw TaskStoreError.message("The project no longer exists.") }
        let targetParentPath = parentID ?? categoryID
        if targetParentPath == id || targetParentPath.hasPrefix(id + "/") {
            throw TaskStoreError.message("A project cannot be moved into itself or one of its subprojects.")
        }
        let targetParentURL = url(for: targetParentPath, isDirectory: true)
        guard directoryExists(at: targetParentURL) else {
            throw TaskStoreError.message("The destination folder no longer exists. Reload and try again.")
        }
        let folderName = source.lastPathComponent
        let destination = targetParentURL.appendingPathComponent(folderName, isDirectory: true)
        let newID = relativePath(of: destination)
        if newID == id { return id }
        try ensureSiblingAvailable(folderName, in: targetParentURL)
        try moveCoordinated(from: source, to: destination)
        return newID
    }

    func deleteEmptyProject(_ id: String) throws {
        let target = url(for: id, isDirectory: true)
        guard directoryExists(at: target) else { return }
        try coordinateWrite(at: target, options: .forDeleting) { coordinatedURL in
            try coordinatedURL.withUnsafeFileSystemRepresentation { path in
                guard let path else { throw POSIXError(.EINVAL) }
                // rmdir checks emptiness at deletion time, including hidden entries.
                guard Darwin.rmdir(path) != 0 else { return }
                let failure = errno
                if failure == ENOENT { return }
                if failure == ENOTEMPTY || failure == EEXIST {
                    throw TaskStoreError.message("This project folder contains files or folders. Move or remove them before deleting the project.")
                }
                throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO)
            }
        }
    }

    func addTask(projectID: String, body: String = "") throws -> String {
        let projectURL = url(for: projectID, isDirectory: true)
        guard directoryExists(at: projectURL) else { throw TaskStoreError.message("The project no longer exists.") }
        let filename = nextTimestampFilename(in: projectURL, date: Date())
        let destination = projectURL.appendingPathComponent(filename, isDirectory: false)
        try writeCoordinated(body, to: destination)
        return "\(projectID)/\(filename)"
    }

    func saveTask(_ id: String, body: String, expectedBody: String) throws {
        let fileURL = url(for: id)
        try TaskDatabaseLocation.requireDownloaded(fileURL)
        try coordinateWrite(at: fileURL) { coordinatedURL in
            guard FileManager.default.fileExists(atPath: coordinatedURL.path) else { throw TaskStoreError.conflict }
            let current = try String(contentsOf: coordinatedURL, encoding: .utf8)
            guard current == expectedBody else { throw TaskStoreError.conflict }
            try body.write(to: coordinatedURL, atomically: true, encoding: .utf8)
        }
    }

    func moveTask(_ id: String, projectID: String) throws -> String {
        let source = url(for: id)
        try TaskDatabaseLocation.requireDownloaded(source)
        guard FileManager.default.fileExists(atPath: source.path) else {
            throw TaskStoreError.message("The note no longer exists.")
        }
        let targetDir = url(for: projectID, isDirectory: true)
        guard directoryExists(at: targetDir) else { throw TaskStoreError.message("The destination project no longer exists.") }
        let currentParent = relativePath(of: source.deletingLastPathComponent())
        if currentParent == projectID { return id }
        let filename = uniqueFilename(preferred: source.lastPathComponent, in: targetDir)
        let destination = targetDir.appendingPathComponent(filename, isDirectory: false)
        try moveCoordinated(from: source, to: destination)
        return "\(projectID)/\(filename)"
    }

    func deleteTask(_ id: String, expectedBody: String) throws {
        let fileURL = url(for: id)
        try TaskDatabaseLocation.requireDownloaded(fileURL)
        try coordinateWrite(at: fileURL, options: .forDeleting) { coordinatedURL in
            guard FileManager.default.fileExists(atPath: coordinatedURL.path) else { throw TaskStoreError.conflict }
            let current = try String(contentsOf: coordinatedURL, encoding: .utf8)
            guard current == expectedBody else { throw TaskStoreError.conflict }
            try FileManager.default.removeItem(at: coordinatedURL)
        }
    }

    // MARK: - Timestamp naming (matches PKB's `YYYY-MM-DDTHH-MM-SS.md`)

    static func timestampFilename(for date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(format: "%04d-%02d-%02dT%02d-%02d-%02d.md",
                      c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
    }

    private static let timestampParser: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH-mm-ss"
        return formatter
    }()

    private static func noteCreation(for file: URL, fileDate: Date?) -> (label: String?, date: Date?) {
        let stem = file.deletingPathExtension().lastPathComponent
        if let match = stem.wholeMatch(of: /([0-9]{4}-[0-9]{2}-[0-9]{2})T([0-9]{2})-([0-9]{2})-[0-9]{2}(?:-[0-9]+)*/) {
            return ("\(match.1) \(match.2):\(match.3)",
                    timestampParser.date(from: String(stem.prefix(19))) ?? fileDate)
        }
        return (fileDate?.formatted(.dateTime.year().month(.abbreviated).day().hour().minute()), fileDate)
    }

    func savedNoteAttributes(_ id: String) -> (modified: Date?, size: Int?) {
        let attributes = try? url(for: id).resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        return (attributes?.contentModificationDate, attributes?.fileSize)
    }

    private func nextTimestampFilename(in directory: URL, date: Date) -> String {
        uniqueFilename(preferred: Self.timestampFilename(for: date), in: directory)
    }

    private func uniqueFilename(preferred: String, in directory: URL) -> String {
        let ext = (preferred as NSString).pathExtension
        let stem = (preferred as NSString).deletingPathExtension
        var candidate = preferred
        var counter = 1
        while fileOrPlaceholderExists(named: candidate, in: directory) {
            candidate = ext.isEmpty ? "\(stem)-\(counter)" : "\(stem)-\(counter).\(ext)"
            counter += 1
        }
        return candidate
    }

    private func fileOrPlaceholderExists(named filename: String, in directory: URL) -> Bool {
        let direct = directory.appendingPathComponent(filename).path
        let placeholder = directory.appendingPathComponent(".\(filename).icloud").path
        return FileManager.default.fileExists(atPath: direct) || FileManager.default.fileExists(atPath: placeholder)
    }

    // MARK: - Snapshot & Directory Scanning

    private func snapshot() throws -> TaskSnapshot {
        try TaskDatabaseLocation.requireDownloaded(rootURL)
        guard directoryExists(at: rootURL) else {
            throw TaskStoreError.message("The notes folder is unavailable.")
        }
        let sectionURLs = try visibleSubdirectories(in: rootURL)
        var snapshot = TaskSnapshot(categories: [], projects: [], tasks: [])

        for sectionURL in sectionURLs {
            let sectionName = sectionURL.lastPathComponent
            snapshot.categories.append(TaskCategory(id: sectionName, name: sectionName))
            let topProjects = try visibleSubdirectories(in: sectionURL)
            for projectURL in topProjects {
                try collectProjectTree(at: projectURL, categoryID: sectionName, parentID: nil, snapshot: &snapshot)
            }
        }
        return snapshot
    }

    private func collectProjectTree(at directoryURL: URL, categoryID: String, parentID: String?,
                                    snapshot: inout TaskSnapshot) throws {
        let projectID = relativePath(of: directoryURL)
        snapshot.projects.append(TaskProject(id: projectID, parentID: parentID, categoryID: categoryID, name: directoryURL.lastPathComponent))

        let entries = try noteEntries(in: directoryURL)
        for fileURL in entries {
            let noteID = "\(projectID)/\(fileURL.lastPathComponent)"
            do {
                snapshot.tasks.append(try readNote(from: fileURL, id: noteID, projectID: projectID))
            } catch TaskStoreError.downloading {
                snapshot.noteReadWarnings.append("\(noteID)\nDownloading from iCloud…")
            } catch {
                snapshot.noteReadWarnings.append("\(noteID)\n\(error.localizedDescription)")
            }
        }

        let subprojects = try visibleSubdirectories(in: directoryURL)
        for childURL in subprojects {
            try collectProjectTree(at: childURL, categoryID: categoryID, parentID: projectID, snapshot: &snapshot)
        }
    }

    private func visibleSubdirectories(in directory: URL) throws -> [URL] {
        let items = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        )
        return items.filter { url in
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            return values?.isDirectory == true && values?.isSymbolicLink != true
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    private func noteEntries(in directory: URL) throws -> [URL] {
        let items = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        )
        var files: [String: URL] = [:]
        for item in items {
            let name = item.lastPathComponent
            if name.hasPrefix("."), item.pathExtension == "icloud" {
                let realName = String(item.deletingPathExtension().lastPathComponent.dropFirst())
                let realURL = directory.appendingPathComponent(realName, isDirectory: false)
                if !realName.hasPrefix("."), realURL.pathExtension.lowercased() == "md" {
                    files[realName] = files[realName] ?? realURL
                }
                continue
            }
            guard !name.hasPrefix("."), item.pathExtension.lowercased() == "md" else { continue }
            let values = try? item.resourceValues(forKeys: [.isDirectoryKey])
            guard values?.isDirectory != true else { continue }
            files[name] = item
        }
        // Sort newest timestamp first (reverse chronological for YYYY-MM-DDTHH-MM-SS.md).
        return files.values.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedDescending }
    }

    // MARK: - Path & Validation Helpers

    private static func validFolderName(_ name: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw TaskStoreError.message("Enter a name.") }
        guard trimmed != ".", trimmed != "..", !trimmed.hasPrefix("."),
              !trimmed.contains("/"), !trimmed.contains(":") else {
            throw TaskStoreError.message("Folder names cannot start with '.' or contain '/' or ':'.")
        }
        return trimmed
    }

    private static func sectionName(of relativePath: String) -> String {
        String(relativePath.split(separator: "/", maxSplits: 1).first ?? "")
    }

    private func url(for relativeID: String, isDirectory: Bool = false) -> URL {
        var current = rootURL
        let components = relativeID.split(separator: "/").map(String.init)
        for (index, part) in components.enumerated() {
            current.appendPathComponent(part, isDirectory: isDirectory || index < components.count - 1)
        }
        return current
    }

    private func relativePath(of target: URL) -> String {
        let rootPath = rootURL.standardizedFileURL.path
        let targetPath = target.standardizedFileURL.path
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        if targetPath.hasPrefix(prefix) { return String(targetPath.dropFirst(prefix.count)) }
        return target.lastPathComponent
    }

    private func directoryExists(at url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    private func ensureSiblingAvailable(_ name: String, in parent: URL, ignoring currentName: String? = nil) throws {
        let existing = (try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? []
        let lowered = name.lowercased()
        let ignoredLowered = currentName?.lowercased()
        if existing.contains(where: { item in
            let itemLowered = item.lowercased()
            if let ignoredLowered, itemLowered == ignoredLowered { return false }
            return itemLowered == lowered
        }) {
            throw TaskStoreError.message("An item named \"\(name)\" already exists here.")
        }
    }

    private func uploadStatus(_ location: URL) -> String {
        let raw = TaskDatabaseLocation.uploadStatus(location)
        return raw.replacingOccurrences(of: "custom database location", with: "custom notes folder")
    }

    // MARK: - NSFileCoordinator wrappers

    private func readNote(from fileURL: URL, id: String, projectID: String) throws -> PersonalTask {
        try TaskDatabaseLocation.requireDownloaded(fileURL)
        var coordinationError: NSError?
        var result: Result<PersonalTask, Error>?
        NSFileCoordinator().coordinate(readingItemAt: fileURL, options: [], error: &coordinationError) { coordinatedURL in
            result = Result {
                let body = try String(contentsOf: coordinatedURL, encoding: .utf8)
                let attributes = try? coordinatedURL.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey, .fileSizeKey])
                let creation = Self.noteCreation(for: fileURL, fileDate: attributes?.creationDate)
                return PersonalTask(id: id, projectID: projectID, body: body, noteTimestamp: creation.label,
                                    noteCreatedAt: creation.date, noteModifiedAt: attributes?.contentModificationDate,
                                    noteSize: attributes?.fileSize ?? body.utf8.count)
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw TaskStoreError.message("Could not read \(fileURL.lastPathComponent).") }
        return try result.get()
    }

    private func writeCoordinated(_ body: String, to fileURL: URL) throws {
        try coordinateWrite(at: fileURL) { coordinatedURL in
            try body.write(to: coordinatedURL, atomically: true, encoding: .utf8)
        }
    }

    private func coordinateWrite(at fileURL: URL, options: NSFileCoordinator.WritingOptions = [],
                                 _ operation: (URL) throws -> Void) throws {
        var coordinationError: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: fileURL, options: options, error: &coordinationError) { coordinatedURL in
            result = Result { try operation(coordinatedURL) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw TaskStoreError.message("Could not write \(fileURL.lastPathComponent).") }
        try result.get()
    }

    private func createDirectoryCoordinated(at url: URL) throws {
        try coordinateWrite(at: url) { coordinatedURL in
            try FileManager.default.createDirectory(at: coordinatedURL, withIntermediateDirectories: false)
        }
    }

    private func moveCoordinated(from source: URL, to destination: URL) throws {
        var coordinationError: NSError?
        var result: Result<Void, Error>?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(writingItemAt: source, options: .forMoving,
                               writingItemAt: destination, options: .forReplacing,
                               error: &coordinationError) { src, dst in
            result = Result {
                coordinator.item(at: src, willMoveTo: dst)
                try FileManager.default.moveItem(at: src, to: dst)
                coordinator.item(at: src, didMoveTo: dst)
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw TaskStoreError.message("Could not move \(source.lastPathComponent).") }
        try result.get()
    }
}
