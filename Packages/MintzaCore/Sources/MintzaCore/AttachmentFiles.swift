import Foundation

/// Where the files of messages live on this device. An attachment stores a name relative to this directory, because
/// the path of the app's container changes between installs and updates.
public struct AttachmentFiles: Sendable, Equatable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// A name for a new file: unpredictable, so nothing can be guessed from it, and keeping a plain extension so the
    /// system can tell what the file is.
    public func newName(pathExtension: String?) -> String {
        let cleaned = (pathExtension ?? "").lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(8)
        let base = UUID().uuidString.lowercased()
        return cleaned.isEmpty ? base : "\(base).\(cleaned)"
    }

    /// The location of a stored file. Only the last component counts, so a name can never point outside the directory.
    public func url(for localPath: String) -> URL {
        directory.appending(path: (localPath as NSString).lastPathComponent, directoryHint: .notDirectory)
    }

    public func exists(_ localPath: String) -> Bool {
        FileManager.default.fileExists(atPath: url(for: localPath).path)
    }

    public func size(of localPath: String) -> Int64? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url(for: localPath).path)
        return (attributes?[.size] as? NSNumber)?.int64Value
    }

    public func prepare() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public func remove(_ localPath: String) {
        try? FileManager.default.removeItem(at: url(for: localPath))
    }
}
