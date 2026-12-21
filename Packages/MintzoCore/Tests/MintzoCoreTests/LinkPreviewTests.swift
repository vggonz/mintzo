import XCTest
@testable import MintzoCore

final class LinkPreviewTests: XCTestCase {
    private let base = URL(string: "https://example.org/articles/one")!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: Which links

    func testThePreviewIsOfTheFirstWebAddress() {
        XCTAssertEqual(
            LinkPreviewPolicy.eligibleURL(in: "look https://example.org/a and https://example.net/b")?.absoluteString,
            "https://example.org/a")
        XCTAssertEqual(LinkPreviewPolicy.eligibleURL(in: "www.example.org/x")?.absoluteString, "https://www.example.org/x")
        XCTAssertEqual(
            LinkPreviewPolicy.eligibleURL(in: "xmpp:ana@example.org?join then https://example.net/b")?.absoluteString,
            "https://example.net/b")
        XCTAssertNil(LinkPreviewPolicy.eligibleURL(in: "xmpp:ana@example.org?join"))
    }

    func testOnlySafeLinksAreFetched() {
        for text in [
            "http://example.org/plain", "https://user:secret@example.org/", "https://example.org:8443/", "https://localhost/",
            "https://192.168.1.10/admin", "https://[::1]/", "https://intranet/", "https://printer.local/",
            "https://router.lan/", "https://127.1/", "https://0x7f.1/", "https://example.org.internal/",
        ] {
            XCTAssertNil(LinkPreviewPolicy.eligibleURL(in: text), text)
        }
        XCTAssertNotNil(LinkPreviewPolicy.eligibleURL(in: "https://example.org:443/ok"))
    }

    func testAQuotedLinkIsNotPreviewed() {
        XCTAssertNil(LinkPreviewPolicy.eligibleURL(in: "> see https://example.org/old\nyes"))
        XCTAssertEqual(
            LinkPreviewPolicy.eligibleURL(in: "> see https://example.org/old\nbetter https://example.net/new")?
                .absoluteString,
            "https://example.net/new")
    }

    func testHostsInsidePrivateNetworksAreRefused() {
        XCTAssertTrue(LinkPreviewPolicy.isSafeHost("www.example.org"))
        XCTAssertTrue(LinkPreviewPolicy.isSafeHost("Example.ORG."))
        for host in ["", "localhost", "example", "a..b", "-", "1.2.3.4", "foo.local", "host.localdomain", "bücher.example"] {
            XCTAssertFalse(LinkPreviewPolicy.isSafeHost(host), host)
        }
        XCTAssertFalse(LinkPreviewPolicy.isSafeHost(String(repeating: "a", count: 64) + ".org"))
    }

    func testResolvedAddressesMustBePublic() {
        XCTAssertTrue(LinkPreviewPolicy.isPublicAddress([93, 184, 216, 34]))
        for address: [UInt8] in [
            [10, 0, 0, 1], [127, 0, 0, 1], [0, 0, 0, 0], [169, 254, 169, 254], [172, 16, 0, 1], [172, 31, 255, 255],
            [192, 168, 0, 215], [100, 64, 0, 1], [224, 0, 0, 1], [255, 255, 255, 255],
        ] {
            XCTAssertFalse(LinkPreviewPolicy.isPublicAddress(address), "\(address)")
        }
        XCTAssertTrue(LinkPreviewPolicy.isPublicAddress([172, 32, 0, 1]))
        // 2606:4700:4700::1111
        XCTAssertTrue(LinkPreviewPolicy.isPublicAddress([0x26, 0x06, 0x47, 0, 0x47, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x11, 0x11]))
        let loopback = [UInt8](repeating: 0, count: 15) + [1]
        XCTAssertFalse(LinkPreviewPolicy.isPublicAddress(loopback))
        let uniqueLocal: [UInt8] = [0xFD] + [UInt8](repeating: 0, count: 14) + [1]
        XCTAssertFalse(LinkPreviewPolicy.isPublicAddress(uniqueLocal))
        let linkLocal: [UInt8] = [0xFE, 0x80] + [UInt8](repeating: 0, count: 13) + [1]
        XCTAssertFalse(LinkPreviewPolicy.isPublicAddress(linkLocal))
        let mappedPrivate: [UInt8] = [UInt8](repeating: 0, count: 10) + [0xFF, 0xFF, 10, 0, 0, 1]
        XCTAssertFalse(LinkPreviewPolicy.isPublicAddress(mappedPrivate))
        let mappedPublic: [UInt8] = [UInt8](repeating: 0, count: 10) + [0xFF, 0xFF, 93, 184, 216, 34]
        XCTAssertTrue(LinkPreviewPolicy.isPublicAddress(mappedPublic))
        let sixToFourPrivate: [UInt8] = [0x20, 0x02, 192, 168, 0, 1] + [UInt8](repeating: 0, count: 10)
        XCTAssertFalse(LinkPreviewPolicy.isPublicAddress(sixToFourPrivate))
        XCTAssertFalse(LinkPreviewPolicy.isPublicAddress([1, 2, 3]))
    }

    // MARK: Reading a page

    private func parse(_ html: String, charset: String? = nil) -> LinkMetadata {
        LinkMetadataParser.parse(html: Data(html.utf8), charset: charset, baseURL: base)
    }

    func testOpenGraphTagsAreRead() {
        let page = parse("""
            <!doctype html><html><head><title>Plain title</title>
            <meta property="og:title" content="Graph title">
            <meta property="og:description" content="About &amp; around">
            <meta property="og:site_name" content="Example">
            <meta property="og:image" content="/img/cover.png">
            </head><body>ignored</body></html>
            """)
        XCTAssertEqual(page.title, "Graph title")
        XCTAssertEqual(page.summary, "About & around")
        XCTAssertEqual(page.siteName, "Example")
        XCTAssertEqual(page.imageURL?.absoluteString, "https://example.org/img/cover.png")
        XCTAssertFalse(page.isEmpty)
    }

    func testTheTwitterCardAndPlainTagsAreTheFallback() {
        let page = parse("""
            <head><META NAME='twitter:title' CONTENT='Card title'>
            <meta name=description content=Plain>
            <meta name="twitter:image" content="http://cdn.example.org/a.jpg"></head>
            """)
        XCTAssertEqual(page.title, "Card title")
        XCTAssertEqual(page.summary, "Plain")
        XCTAssertEqual(page.imageURL?.absoluteString, "https://cdn.example.org/a.jpg")
    }

    func testTheTitleTagIsUsedWhenThereIsNothingElse() {
        let page = parse("<html><head><title>  Hello\n   world </title></head>")
        XCTAssertEqual(page.title, "Hello world")
        XCTAssertNil(page.summary)
        XCTAssertNil(page.imageURL)
    }

    func testPicturesOnUnsafeAddressesAreDropped() {
        for source in ["http://127.0.0.1/a.png", "https://192.168.0.2/a.png", "https://example.org:9000/a.png", "data:image/png;base64,AAAA", "javascript:alert(1)"] {
            XCTAssertNil(parse("<meta property='og:image' content='\(source)'>").imageURL, source)
        }
    }

    func testScriptsStylesAndCommentsAreSkipped() {
        let page = parse("""
            <head><!-- <meta property="og:title" content="Commented"> -->
            <script>var s = '<meta property="og:title" content="From script">';</script>
            <style>.a { content: '<title>Style</title>' }</style>
            <meta property="og:title" content="Real">
            <meta http-equiv="refresh" content="0; url=http://127.0.0.1/"></head>
            """)
        XCTAssertEqual(page.title, "Real")
    }

    func testTheFirstTagOfAKindWinsAndTheBodyIsNotRead() {
        let page = parse("""
            <head><meta property="og:title" content="First"><meta property="og:title" content="Second"></head>
            <body><meta property="og:description" content="Too late"></body>
            """)
        XCTAssertEqual(page.title, "First")
        XCTAssertNil(page.summary)
    }

    func testValuesAreCleanedAndBounded() {
        let long = String(repeating: "word ", count: 200)
        let page = parse("""
            <meta property="og:title" content="Evil\u{202E}title&#x1F600; &#65;&bogus;">
            <meta property="og:description" content="\(long)">
            """)
        XCTAssertEqual(page.title, "Eviltitle😀 A&bogus;")
        XCTAssertEqual(page.summary?.count, LinkMetadataParser.maxSummaryLength)
        XCTAssertTrue(page.summary?.hasSuffix("…") == true)
    }

    func testBrokenOrEmptyPagesGiveNothing() {
        for html in ["", "<", "<meta", "<meta property=", "<meta property=\"og:title\" content=\"unterminated", "<<<<>>>>", "<!--"] {
            XCTAssertTrue(parse(html).isEmpty, html)
        }
        XCTAssertTrue(LinkMetadataParser.parse(html: Data([0xFF, 0xFE, 0x00, 0x3C]), baseURL: base).isEmpty)
    }

    func testOnlyTheStartOfAHugePageIsRead() {
        let padding = String(repeating: "x", count: LinkPreviewPolicy.maxHTMLBytes)
        XCTAssertTrue(parse(padding + "<meta property=\"og:title\" content=\"Late\">").isEmpty)
    }

    func testLatin1PagesAreDecoded() {
        let html = Data("<meta property=\"og:title\" content=\"Caf".utf8) + Data([0xE9]) + Data("\">".utf8)
        XCTAssertEqual(LinkMetadataParser.parse(html: html, charset: "ISO-8859-1", baseURL: base).title, "Café")
    }

    // MARK: Cache

    func testTheCacheKeepsPagesForAMonthAndFailuresForADay() {
        let page = LinkPreviewRecord(url: "https://example.org/", title: "Title", fetchedAt: now)
        XCTAssertEqual(LinkPreviewCache.lookup(nil, now: now), .missing)
        XCTAssertEqual(LinkPreviewCache.lookup(page, now: now + 29 * 24 * 3600), .ready(page))
        XCTAssertEqual(LinkPreviewCache.lookup(page, now: now + 31 * 24 * 3600), .missing)
        let failure = LinkPreviewRecord.failure(url: URL(string: "https://example.org/")!, at: now)
        XCTAssertEqual(LinkPreviewCache.lookup(failure, now: now + 3600), .failed)
        XCTAssertEqual(LinkPreviewCache.lookup(failure, now: now + 25 * 3600), .missing)
        // A clock set back never keeps an entry forever.
        XCTAssertEqual(LinkPreviewCache.lookup(page, now: now - 3600), .missing)
    }

    func testPreviewsAreSavedAndTheOldestForgotten() async throws {
        let store = ChatStore(database: try MintzoDatabase.inMemory())
        let url = URL(string: "https://example.org/a")!
        let record = LinkPreviewRecord(
            url: url.absoluteString, title: "A", summary: "S", siteName: "Site", imageData: Data([1, 2, 3]), fetchedAt: now)
        try await store.saveLinkPreview(record)
        let cached = try await store.cachedLinkPreview(url: url, now: now)
        XCTAssertEqual(cached, .ready(record))

        for index in 0..<LinkPreviewCache.maxEntries {
            try await store.saveLinkPreview(
                LinkPreviewRecord(url: "https://example.org/n\(index)", fetchedAt: now + TimeInterval(index + 1)))
        }
        let forgotten = try await store.cachedLinkPreview(url: url, now: now)
        let newest = try await store.cachedLinkPreview(
            url: URL(string: "https://example.org/n\(LinkPreviewCache.maxEntries - 1)")!, now: now + 1000)
        XCTAssertEqual(forgotten, .missing)
        XCTAssertNotEqual(newest, .missing)

        try await store.clearLinkPreviews()
        let cleared = try await store.cachedLinkPreview(
            url: URL(string: "https://example.org/n0")!, now: now + 1000)
        XCTAssertEqual(cleared, .missing)
    }

    func testAnOversizedPictureIsNotKept() async throws {
        let store = ChatStore(database: try MintzoDatabase.inMemory())
        let url = URL(string: "https://example.org/big")!
        let big = Data(count: LinkPreviewPolicy.storedImageMaxBytes + 1)
        try await store.saveLinkPreview(LinkPreviewRecord(url: url.absoluteString, title: "Big", imageData: big, fetchedAt: now))
        guard case .ready(let record) = try await store.cachedLinkPreview(url: url, now: now) else {
            return XCTFail("expected a cached preview")
        }
        XCTAssertEqual(record.title, "Big")
        XCTAssertNil(record.imageData)
    }
}
