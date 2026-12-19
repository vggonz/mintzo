import Foundation
import ImageIO
import MintzoCore
import UIKit

/// Reads the page a link points to for its preview, with the least exposure the job allows. The device contacts the
/// site directly, so the request carries no cookies, no cache and no identification of the app; only public-looking
/// `https` hosts are contacted, redirects are followed a few times and only to such hosts, a name that resolves to a
/// private address is refused, and what is downloaded is cut off at a fixed size as it arrives.
///
/// One limit remains: the name is resolved once here and again by the system when connecting, so a server that
/// answers differently the second time is not caught.
final class LinkPreviewFetcher: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private enum Kind { case html, image }

    private struct Page {
        let data: Data
        let charset: String?
        let finalURL: URL?
    }

    /// How a request ended. `unreachable` is a problem that may pass (no network, a timeout, a server error), so it
    /// must not be remembered as "this page has nothing to show".
    private enum Fetch {
        case page(Page)
        case refused
        case unreachable
    }

    private enum Resolution { case publicOnly, restricted, failed }

    private struct Job {
        let kind: Kind
        let limit: Int
        let continuation: CheckedContinuation<Fetch, Never>
        var data = Data()
        var charset: String?
        var redirects = 0
        /// A page may be longer than what is read of it; a picture that is too big is useless.
        var truncated = false
        var exceeded = false
        var serverError = false
    }

    /// A browser's identity: some sites only describe themselves to browsers, and a distinctive one would single out
    /// the app's users.
    private static let userAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    private let lock = NSLock()
    private var jobs: [Int: Job] = [:]
    private var session: URLSession!

    override init() {
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 10
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    func invalidate() {
        session.invalidateAndCancel()
    }

    // MARK: Preview

    /// What the page at `url` says about itself, or a failure record when it is refused or says nothing. `nil` when the
    /// page could not be reached at all, which says nothing about the page and is worth trying again later.
    func fetchPreview(for url: URL) async -> LinkPreviewRecord? {
        guard LinkPreviewPolicy.isSafeToFetch(url) else { return .failure(url: url) }
        let page: Page
        switch await get(url, kind: .html) {
        case .page(let found): page = found
        case .refused: return .failure(url: url)
        case .unreachable: return nil
        }
        let metadata = LinkMetadataParser.parse(html: page.data, charset: page.charset, baseURL: page.finalURL ?? url)
        guard !metadata.isEmpty else { return .failure(url: url) }
        var image: Data?
        if let imageURL = metadata.imageURL, case .page(let picture) = await get(imageURL, kind: .image) {
            image = await Task.detached(priority: .utility) { Self.downsized(picture.data) }.value
        }
        return LinkPreviewRecord(
            url: url.absoluteString, title: metadata.title, summary: metadata.summary, siteName: metadata.siteName,
            imageData: image)
    }

    /// The picture as a small JPEG that fits what a preview keeps, or `nil` when it is not an ordinary picture.
    /// Transparent areas turn white; pictures too small to look good as a banner are left out.
    private static func downsized(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int,
            min(width, height) >= 100, width * height <= 64_000_000
        else { return nil }
        for maxPixel in [LinkPreviewPolicy.storedImageMaxPixel, 320, 200] {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            ]
            guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                return nil
            }
            let size = CGSize(width: thumbnail.width, height: thumbnail.height)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            let flattened = UIGraphicsImageRenderer(size: size, format: format).image { context in
                UIColor.white.setFill()
                context.fill(CGRect(origin: .zero, size: size))
                UIImage(cgImage: thumbnail).draw(in: CGRect(origin: .zero, size: size))
            }
            for quality in [0.7, 0.5, 0.3] {
                if let jpeg = flattened.jpegData(compressionQuality: quality),
                    jpeg.count <= LinkPreviewPolicy.storedImageMaxBytes
                {
                    return jpeg
                }
            }
        }
        return nil
    }

    // MARK: Requests

    private func get(_ url: URL, kind: Kind) async -> Fetch {
        switch await Task.detached(priority: .utility, operation: { Self.resolution(of: url.host) }).value {
        case .publicOnly: break
        case .restricted: return .refused
        case .failed: return .unreachable
        }
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(
            kind == .html ? "text/html,application/xhtml+xml;q=0.9,*/*;q=0.1" : "image/*", forHTTPHeaderField: "Accept")
        let limit = kind == .html ? LinkPreviewPolicy.maxHTMLBytes : LinkPreviewPolicy.maxImageBytes
        return await withCheckedContinuation { continuation in
            let task = session.dataTask(with: request)
            lock.lock()
            jobs[task.taskIdentifier] = Job(kind: kind, limit: limit, continuation: continuation)
            lock.unlock()
            task.resume()
        }
    }

    /// Whether every address the name leads to belongs to the public internet; `failed` when it could not be looked up.
    private static func resolution(of host: String?) -> Resolution {
        guard let host else { return .restricted }
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, "443", &hints, &result) == 0, let first = result else { return .failed }
        defer { freeaddrinfo(first) }
        var found = false
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let info = cursor {
            cursor = info.pointee.ai_next
            guard let address = info.pointee.ai_addr else { return .restricted }
            let bytes: [UInt8]
            switch info.pointee.ai_family {
            case AF_INET:
                bytes = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                    withUnsafeBytes(of: $0.pointee.sin_addr) { Array($0) }
                }
            case AF_INET6:
                bytes = address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
                    withUnsafeBytes(of: $0.pointee.sin6_addr) { Array($0) }
                }
            default:
                return .restricted
            }
            guard LinkPreviewPolicy.isPublicAddress(bytes) else { return .restricted }
            found = true
        }
        return found ? .publicOnly : .failed
    }

    /// Problems of the connection rather than of the page.
    private static func isTransient(_ error: Error) -> Bool {
        switch (error as? URLError)?.code {
        case .timedOut, .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost,
            .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff, .secureConnectionFailed:
            return true
        default:
            return false
        }
    }

    private static func isAcceptable(contentType: String?, for kind: Kind) -> Bool {
        let type = contentType?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        switch kind {
        case .html: return type == "text/html" || type == "application/xhtml+xml"
        case .image: return type.hasPrefix("image/") && type != "image/svg+xml"
        }
    }

    private static func charset(in contentType: String?) -> String? {
        guard let contentType else { return nil }
        for part in contentType.split(separator: ";").dropFirst() {
            let pair = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if pair.count == 2, pair[0].lowercased() == "charset" {
                return pair[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"'")).lowercased()
            }
        }
        return nil
    }

    // MARK: URLSessionDataDelegate

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        lock.lock()
        var withinLimit = false
        if let redirects = jobs[task.taskIdentifier]?.redirects, redirects < LinkPreviewPolicy.maxRedirects {
            jobs[task.taskIdentifier]?.redirects = redirects + 1
            withinLimit = true
        }
        lock.unlock()
        guard withinLimit, let target = request.url, LinkPreviewPolicy.isSafeToFetch(target) else {
            completionHandler(nil)
            return
        }
        DispatchQueue.global(qos: .utility).async {
            completionHandler(Self.resolution(of: target.host) == .publicOnly ? request : nil)
        }
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        lock.lock()
        let job = jobs[dataTask.taskIdentifier]
        lock.unlock()
        let contentType = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type")
        let status = (response as? HTTPURLResponse)?.statusCode
        if let status, status >= 500 || status == 429 {
            lock.lock()
            jobs[dataTask.taskIdentifier]?.serverError = true
            lock.unlock()
        }
        guard let job, status == 200,
            Self.isAcceptable(contentType: contentType, for: job.kind),
            job.kind == .html || response.expectedContentLength <= Int64(job.limit)
        else {
            completionHandler(.cancel)
            return
        }
        lock.lock()
        jobs[dataTask.taskIdentifier]?.charset = Self.charset(in: contentType)
        lock.unlock()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        var stop = false
        if let job = jobs[dataTask.taskIdentifier] {
            let room = job.limit - job.data.count
            if data.count > room {
                if job.kind == .html {
                    jobs[dataTask.taskIdentifier]?.data.append(data.prefix(max(room, 0)))
                    jobs[dataTask.taskIdentifier]?.truncated = true
                } else {
                    jobs[dataTask.taskIdentifier]?.exceeded = true
                }
                stop = true
            } else {
                jobs[dataTask.taskIdentifier]?.data.append(data)
            }
        }
        lock.unlock()
        if stop { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let job = jobs.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        guard let job else { return }
        let finished = (error == nil || job.truncated) && !job.exceeded && !job.data.isEmpty
        if finished {
            job.continuation.resume(returning: .page(Page(data: job.data, charset: job.charset, finalURL: task.response?.url)))
        } else if job.serverError || (error.map(Self.isTransient) ?? false) {
            job.continuation.resume(returning: .unreachable)
        } else {
            job.continuation.resume(returning: .refused)
        }
    }
}

/// Link previews for the message list: what the cache has, or what the fetcher reads, shared between the bubbles
/// that show the same link and limited to a few downloads at a time.
@MainActor
final class LinkPreviews {
    private static let maxConcurrent = 3
    private static let unreachableRetry: TimeInterval = 300

    private let store: ChatStore
    private let fetcher = LinkPreviewFetcher()
    private var running: [URL: Task<LinkPreviewRecord?, Never>] = [:]
    /// Links that could not be reached, and when to try them again; kept in memory only.
    private var retryAfter: [URL: Date] = [:]
    private var active = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(store: ChatStore) {
        self.store = store
    }

    deinit {
        fetcher.invalidate()
    }

    /// What is already known about a link; nothing is requested from the network.
    func cached(_ url: URL) async -> LinkPreviewCache.Lookup {
        (try? await store.cachedLinkPreview(url: url)) ?? .missing
    }

    /// The preview of a link, from the cache while it is fresh and from the page otherwise. `nil` when there is
    /// nothing to show: a page that is refused or has nothing to show is not asked again for a day, and one that could
    /// not be reached (no network, a timeout) for a few minutes.
    func preview(for url: URL) async -> LinkPreviewRecord? {
        switch await cached(url) {
        case .ready(let record): return record
        case .failed: return nil
        case .missing: break
        }
        if let retry = retryAfter[url], retry > Date() { return nil }
        let task: Task<LinkPreviewRecord?, Never>
        if let existing = running[url] {
            task = existing
        } else {
            task = Task { [self] in
                await acquire()
                let record = await fetcher.fetchPreview(for: url)
                if let record {
                    try? await store.saveLinkPreview(record)
                } else {
                    if retryAfter.count > 200 { retryAfter = [:] }
                    retryAfter[url] = Date().addingTimeInterval(Self.unreachableRetry)
                }
                release()
                running[url] = nil
                return record
            }
            running[url] = task
        }
        guard let record = await task.value, !record.failed else { return nil }
        return record
    }

    /// Whether the sender of a message may have its links fetched without asking: the same rule as for files.
    func isTrusted(messageId: Int64) async -> Bool {
        (try? await store.isTrustedSource(ofMessage: messageId)) ?? false
    }

    /// Forgets everything kept about linked pages.
    func clear() async {
        retryAfter = [:]
        try? await store.clearLinkPreviews()
    }

    private func acquire() async {
        if active < Self.maxConcurrent {
            active += 1
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func release() {
        if waiting.isEmpty {
            active -= 1
        } else {
            waiting.removeFirst().resume()
        }
    }
}
