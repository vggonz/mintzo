import Foundation

/// Downloads shared files with two checks `URLSession.download(for:)` cannot make: the size limit is enforced while
/// the bytes arrive (a sender that lies about, or leaves out, the size cannot fill the disk first), and a redirect is
/// followed only when it stays on the same host over HTTPS.
final class GuardedDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    enum Outcome {
        /// The file was fetched; the caller owns it and must delete it.
        case file(URL, HTTPURLResponse)
        case tooLarge
        case failed
    }

    private struct Job {
        let host: String
        let limit: Int64
        let continuation: CheckedContinuation<Outcome, Never>
        var exceeded = false
        var file: URL?
    }

    private let lock = NSLock()
    private var jobs: [Int: Job] = [:]
    private var session: URLSession!

    override init() {
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        // A server that trickles bytes would otherwise keep the request alive indefinitely.
        configuration.timeoutIntervalForResource = 600
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    /// The session keeps its delegate alive until it is invalidated.
    func invalidate() {
        session.invalidateAndCancel()
    }

    func download(_ request: URLRequest, limit: Int64) async -> Outcome {
        await withCheckedContinuation { continuation in
            let task = session.downloadTask(with: request)
            lock.lock()
            jobs[task.taskIdentifier] = Job(
                host: request.url?.host?.lowercased() ?? "", limit: limit, continuation: continuation)
            lock.unlock()
            task.resume()
        }
    }

    // MARK: URLSessionDownloadDelegate

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        lock.lock()
        let host = jobs[task.taskIdentifier]?.host
        lock.unlock()
        let target = request.url
        let allowed = target?.scheme?.lowercased() == "https" && target?.host?.lowercased() == host
        completionHandler(allowed ? request : nil)
    }

    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
    ) {
        lock.lock()
        let limit = jobs[downloadTask.taskIdentifier]?.limit
        let over = limit.map { totalBytesWritten > $0 || totalBytesExpectedToWrite > $0 } ?? false
        if over { jobs[downloadTask.taskIdentifier]?.exceeded = true }
        lock.unlock()
        if over { downloadTask.cancel() }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The system deletes `location` as soon as this returns.
        let kept = FileManager.default.temporaryDirectory.appending(path: "mintzo-download-\(UUID().uuidString)")
        let moved = (try? FileManager.default.moveItem(at: location, to: kept)) != nil
        lock.lock()
        if moved { jobs[downloadTask.taskIdentifier]?.file = kept }
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let job = jobs.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        guard let job else { return }
        if error == nil, !job.exceeded, let file = job.file, let response = task.response as? HTTPURLResponse {
            job.continuation.resume(returning: .file(file, response))
            return
        }
        if let file = job.file { try? FileManager.default.removeItem(at: file) }
        job.continuation.resume(returning: job.exceeded ? .tooLarge : .failed)
    }
}
