import Foundation
import ImageIO
import MintzoCore
import UIKit

/// Reads the page a link points to for its preview, with the least exposure the job allows. The device contacts the
/// site directly, so the request carries no cookies, no cache and no identification of the app; only public-looking
/// `https` hosts are contacted, redirects are followed a few times and only to such hosts, a name that resolves to a
/// private address is not contacted unless the person asked for that very host, and what is downloaded is cut off at
/// a fixed size as it arrives.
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
    /// must not be remembered as "this page has nothing to show". `privateAddress` is the name leading into a private
    /// network, which depends on where the device is and so is not remembered either.
    private enum Fetch {
        case page(Page)
        case refused(String)
        case unreachable(String)
        case privateAddress
    }

    private enum Resolution { case publicOnly, privateAddress, failed }

    /// How a preview ended: what the page says (or that it has nothing to say), a page that could not be reached, or
    /// a name that leads into a private network, which is only contacted when the person asks for it.
    enum Outcome {
        case page(LinkPreviewRecord)
        case unreachable
        case privateAddress
    }

    private struct Job {
        let kind: Kind
        let limit: Int
        let continuation: CheckedContinuation<Fetch, Never>
        /// The one host that may lead into a private network, when the person asked for the preview of that link.
        let privateHost: String?
        var data = Data()
        var charset: String?
        var redirects = 0
        /// A page may be longer than what is read of it; a picture that is too big is useless.
        var truncated = false
        var exceeded = false
        var serverError = false
        /// Why the response was turned down, for the diagnostics list.
        var note: String?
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

    /// What the page at `url` says about itself, or a failure record when it is refused or says nothing. A page that
    /// could not be reached at all says nothing about the page and is worth trying again later. With `allowPrivate`
    /// the host of `url` (and only that one) may be on a private network, as with a site on the local network that
    /// has a public name.
    /// `note` says in a few words how it went, for the diagnostics list; it holds no part of the page.
    func fetchPreview(for url: URL, allowPrivate: Bool = false) async -> (outcome: Outcome, note: String) {
        guard LinkPreviewPolicy.isSafeToFetch(url) else { return (.page(.failure(url: url)), "link not allowed") }
        let privateHost = allowPrivate ? url.host?.lowercased() : nil
        let page: Page
        switch await get(url, kind: .html, privateHost: privateHost) {
        case .page(let found): page = found
        case .refused(let note): return (.page(.failure(url: url)), note)
        case .unreachable(let note): return (.unreachable, note)
        case .privateAddress: return (.privateAddress, "private network address")
        }
        let metadata = LinkMetadataParser.parse(html: page.data, charset: page.charset, baseURL: page.finalURL ?? url)
        guard !metadata.isEmpty else { return (.page(.failure(url: url)), "page has no title or description") }
        var image: Data?
        if let imageURL = metadata.imageURL,
            case .page(let picture) = await get(imageURL, kind: .image, privateHost: privateHost)
        {
            image = await Task.detached(priority: .utility) { Self.downsized(picture.data) }.value
        }
        let record = LinkPreviewRecord(
            url: url.absoluteString, title: metadata.title, summary: metadata.summary, siteName: metadata.siteName,
            imageData: image)
        return (.page(record), image == nil ? "preview ready" : "preview ready, with picture")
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
            guard let thumbnail = Thumbnail.cgImage(from: source, maxPixel: maxPixel) else { return nil }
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

    private func get(_ url: URL, kind: Kind, privateHost: String?) async -> Fetch {
        switch await Task.detached(priority: .utility, operation: { Self.resolution(of: url.host) }).value {
        case .publicOnly: break
        case .privateAddress:
            guard let privateHost, url.host?.lowercased() == privateHost else { return .privateAddress }
        case .failed: return .unreachable("name could not be looked up")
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
            jobs[task.taskIdentifier] = Job(kind: kind, limit: limit, continuation: continuation, privateHost: privateHost)
            lock.unlock()
            task.resume()
        }
    }

    /// Whether every address the name leads to belongs to the public internet; `failed` when it could not be looked up.
    private static func resolution(of host: String?) -> Resolution {
        guard let host else { return .failed }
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
            guard let address = info.pointee.ai_addr else { return .failed }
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
                return .failed
            }
            guard LinkPreviewPolicy.isPublicAddress(bytes) else { return .privateAddress }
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
        var privateHost: String?
        if let redirects = jobs[task.taskIdentifier]?.redirects, redirects < LinkPreviewPolicy.maxRedirects {
            jobs[task.taskIdentifier]?.redirects = redirects + 1
            privateHost = jobs[task.taskIdentifier]?.privateHost
            withinLimit = true
        }
        lock.unlock()
        guard withinLimit, let target = request.url, LinkPreviewPolicy.isSafeToFetch(target) else {
            completionHandler(nil)
            return
        }
        let permittedHost = privateHost
        DispatchQueue.global(qos: .utility).async {
            let allowed: Bool
            switch Self.resolution(of: target.host) {
            case .publicOnly: allowed = true
            case .privateAddress: allowed = permittedHost != nil && target.host?.lowercased() == permittedHost
            case .failed: allowed = false
            }
            completionHandler(allowed ? request : nil)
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
        guard let job else {
            completionHandler(.cancel)
            return
        }
        let refusal: String?
        if status != 200 {
            refusal = "HTTP \(status.map(String.init) ?? "?")"
        } else if !Self.isAcceptable(contentType: contentType, for: job.kind) {
            refusal = "unexpected content type \(contentType.map { String($0.prefix(40)) } ?? "none")"
        } else if job.kind == .image, response.expectedContentLength > Int64(job.limit) {
            refusal = "picture too large"
        } else {
            refusal = nil
        }
        if let refusal {
            lock.lock()
            jobs[dataTask.taskIdentifier]?.note = refusal
            lock.unlock()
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
            job.continuation.resume(returning: .unreachable(Self.describe(job, error)))
        } else {
            job.continuation.resume(returning: .refused(Self.describe(job, error)))
        }
    }

    private static func describe(_ job: Job, _ error: Error?) -> String {
        if let note = job.note { return note }
        if job.exceeded { return "picture too large" }
        if let error {
            let failure = error as NSError
            return "\(failure.domain) \(failure.code)"
        }
        return "empty response"
    }
}

/// Link previews for the message list: what the cache has, or what the fetcher reads, shared between the bubbles
/// that show the same link and limited to a few downloads at a time.
@MainActor
final class LinkPreviews {
    private static let maxConcurrent = 3
    private static let unreachableRetry: TimeInterval = 300

    /// What asking for a preview came to.
    enum Result {
        case ready(LinkPreviewRecord)
        /// The page has nothing to show, or could not be reached.
        case nothing
        /// The name leads into a private network, so it is only contacted when the person asks for that link.
        case privateAddress
    }

    private struct Request: Hashable {
        let url: URL
        let allowPrivate: Bool
    }

    /// One line of the diagnostics list: which site and how it went, never the address or anything of the page.
    struct Entry: Identifiable {
        let id = UUID()
        let date: Date
        let text: String
    }

    private static let maxHistory = 30

    private let store: ChatStore
    private let fetcher = LinkPreviewFetcher()
    private var running: [Request: Task<LinkPreviewFetcher.Outcome, Never>] = [:]
    /// The latest requests and their results, newest last; kept in memory only.
    private(set) var history: [Entry] = []
    /// Links that could not be reached, and when to try them again; kept in memory only.
    private var retryAfter: [URL: Date] = [:]
    /// Links that lead into a private network, so the lookup is not repeated every time a bubble appears.
    private var privateUntil: [URL: Date] = [:]
    private var active = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(store: ChatStore) {
        self.store = store
    }

    deinit {
        fetcher.invalidate()
    }

    /// Adds a line to the diagnostics list.
    func note(_ url: URL, _ text: String) {
        let line = "\(url.host(percentEncoded: false) ?? "?"): \(text)"
        if history.last?.text == line { return }
        history.append(Entry(date: Date(), text: line))
        if history.count > Self.maxHistory { history.removeFirst(history.count - Self.maxHistory) }
    }

    /// What a card settled on (a page to show, or one known to have nothing), kept in memory so that a row built again
    /// draws it at once, with its final size, instead of after a lookup.
    private var settled: [URL: LinkPreviewModel.Phase] = [:]

    func settledPhase(_ url: URL) -> LinkPreviewModel.Phase? { settled[url] }

    func settle(_ url: URL, _ phase: LinkPreviewModel.Phase) {
        switch phase {
        case .ready, .hidden: break
        default: return
        }
        if settled.count > 120 { settled = [:] }
        settled[url] = phase
    }

    /// Reads what the cache keeps about a link into memory, so that its card is drawn as soon as the row is.
    func warm(_ url: URL) async {
        guard settled[url] == nil else { return }
        switch await cached(url) {
        case .ready(let record): settle(url, .ready(LinkPreviewModel.loaded(record)))
        case .failed: settle(url, .hidden)
        case .missing: break
        }
    }

    /// What is already known about a link; nothing is requested from the network.
    func cached(_ url: URL) async -> LinkPreviewCache.Lookup {
        (try? await store.cachedLinkPreview(url: url)) ?? .missing
    }

    /// The preview of a link, from the cache while it is fresh and from the page otherwise. A page that is refused or
    /// has nothing to show is not asked again for a day, and one that could not be reached (no network, a timeout)
    /// for a few minutes. `allowPrivate` is for a link the person asked to load: its host may then be on a private
    /// network, as with a site on the local network that has a public name.
    func preview(for url: URL, allowPrivate: Bool = false) async -> Result {
        switch await cached(url) {
        case .ready(let record): return .ready(record)
        case .failed: return .nothing
        case .missing: break
        }
        if let retry = retryAfter[url], retry > Date() { return .nothing }
        if !allowPrivate, let until = privateUntil[url], until > Date() { return .privateAddress }
        let request = Request(url: url, allowPrivate: allowPrivate)
        let task: Task<LinkPreviewFetcher.Outcome, Never>
        if let existing = running[request] {
            task = existing
        } else {
            task = Task { [self] in
                await acquire()
                let (outcome, detail) = await fetcher.fetchPreview(for: url, allowPrivate: allowPrivate)
                note(url, allowPrivate ? "\(detail) (asked for)" : detail)
                switch outcome {
                case .page(let record):
                    try? await store.saveLinkPreview(record)
                case .unreachable:
                    if retryAfter.count > 200 { retryAfter = [:] }
                    retryAfter[url] = Date().addingTimeInterval(Self.unreachableRetry)
                case .privateAddress:
                    if privateUntil.count > 200 { privateUntil = [:] }
                    privateUntil[url] = Date().addingTimeInterval(Self.unreachableRetry)
                }
                release()
                running[request] = nil
                return outcome
            }
            running[request] = task
        }
        switch await task.value {
        case .page(let record): return record.failed ? .nothing : .ready(record)
        case .unreachable: return .nothing
        case .privateAddress: return .privateAddress
        }
    }

    /// Whether the sender of a message may have its links fetched without asking: the same rule as for files.
    func isTrusted(messageId: Int64) async -> Bool {
        (try? await store.isTrustedSource(ofMessage: messageId)) ?? false
    }

    /// Forgets everything kept about linked pages.
    func clear() async {
        retryAfter = [:]
        privateUntil = [:]
        settled = [:]
        history = []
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
