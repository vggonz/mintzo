import Foundation

/// Moves the app's data from the app's own container to the one it shares with its notification extension.
public enum StorageMigration {
    public static let databaseFileName = "mintzo.sqlite"

    /// Moves the directory `legacy` to `destination` as a whole, so the database, its write-ahead log and the files
    /// stay together. Nothing is overwritten: when `destination` already holds a database, both stay as they are.
    /// Returns whether the data was moved.
    @discardableResult
    public static func adopt(legacy: URL, into destination: URL, fileManager: FileManager = .default) throws -> Bool {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: legacy.path, isDirectory: &isDirectory), isDirectory.boolValue,
            fileManager.fileExists(atPath: legacy.appending(path: databaseFileName).path)
        else { return false }

        if fileManager.fileExists(atPath: destination.path) {
            // What is there may only be the empty folders of a first start; anything real is kept.
            guard holdsNoFiles(destination, fileManager: fileManager) else { return false }
            try fileManager.removeItem(at: destination)
        }
        try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fileManager.moveItem(at: legacy, to: destination)
        return true
    }

    private static func holdsNoFiles(_ directory: URL, fileManager: FileManager) -> Bool {
        guard
            let entries = try? fileManager.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.isDirectoryKey])
        else { return false }
        return entries.allSatisfy { entry in
            (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                && holdsNoFiles(entry, fileManager: fileManager)
        }
    }
}
