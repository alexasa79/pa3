import CryptoKit
import Foundation

enum WorkspaceStorage {
    private static let directoryKey = "workspaceStorageDirectory"

    static func defaultDirectory(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent(".pa3", isDirectory: true)
    }

    static func directory(preferences: UserDefaults = .standard,
                          home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        guard let path = preferences.string(forKey: directoryKey) else { return defaultDirectory(home: home) }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    static func saveDirectory(_ directory: URL, preferences: UserDefaults = .standard) {
        if directory.path == defaultDirectory().path {
            preferences.removeObject(forKey: directoryKey)
        } else {
            preferences.set(directory.path, forKey: directoryKey)
        }
    }

    static func backups(for directory: URL) -> URL {
        let root = userDataDirectory().appendingPathComponent("task-backups", isDirectory: true)
        let path = directory.resolvingSymlinksInPath().path
        guard path != defaultDirectory().resolvingSymlinksInPath().path else { return root }
        let digest = SHA256.hash(data: Data(path.utf8))
        let folder = digest.map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent(folder, isDirectory: true)
    }
}
