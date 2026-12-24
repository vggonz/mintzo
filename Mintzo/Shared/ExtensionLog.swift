import Foundation

/// What the app's extensions report about their runs, one line per event, for Settings → Diagnostics. The file
/// is capped so it never grows without bound; it never holds message text.
enum ExtensionLog {
    /// The Diagnostics switch for `detail` lines.
    static let detailedLoggingKey = "detailedLogging"

    private static let maxBytes = 24_000
    private static let lock = NSLock()

    /// Whether the user switched on detailed logging in Diagnostics (off by default).
    static var isDetailed: Bool { UserDefaults.standard.bool(forKey: detailedLoggingKey) }

    /// A line for tracing a layout or link problem. It is recorded only while detailed logging is on, and the text is
    /// not even built otherwise.
    static func detail(_ line: @autoclosure () -> String) {
        guard isDetailed else { return }
        add(line())
    }

    static func add(_ line: String) {
        lock.withLock {
            let url = SharedContainer.extensionLogURL
            let manager = FileManager.default
            // The folder belongs to the app; an extension that finds it missing has nothing to report to.
            guard manager.fileExists(atPath: url.deletingLastPathComponent().path) else { return }
            trimIfNeeded(url)
            if !manager.fileExists(atPath: url.path) {
                manager.createFile(
                    atPath: url.path, contents: nil,
                    attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            }
            guard let handle = try? FileHandle(forWritingTo: url) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            let stamp = Date().formatted(.iso8601)
            try? handle.write(contentsOf: Data("\(stamp) \(line)\n".utf8))
        }
    }

    static func read() -> String {
        (try? String(contentsOf: SharedContainer.extensionLogURL, encoding: .utf8)) ?? ""
    }

    static func clear() {
        lock.withLock { try? FileManager.default.removeItem(at: SharedContainer.extensionLogURL) }
    }

    /// Keeps the newest half once the file passes the cap, starting at a line boundary.
    private static func trimIfNeeded(_ url: URL) {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size > maxBytes, let data = try? Data(contentsOf: url) else { return }
        let tail = data.suffix(maxBytes / 2)
        let start = tail.firstIndex(of: UInt8(ascii: "\n")).map { tail.index(after: $0) } ?? tail.startIndex
        try? Data(tail[start...]).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
