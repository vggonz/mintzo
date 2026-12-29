import XCTest
@testable import MintzoCore

final class PresentationTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    // MARK: AvatarStyle

    func testInitialsFromNamesAndJids() {
        XCTAssertEqual(AvatarStyle.initials(from: "Alice Martin"), "AM")
        XCTAssertEqual(AvatarStyle.initials(from: "alice@example.org"), "A")
        XCTAssertEqual(AvatarStyle.initials(from: "alice.martin@example.org"), "AM")
        XCTAssertEqual(AvatarStyle.initials(from: "Weekend hike with friends"), "WH")
        XCTAssertEqual(AvatarStyle.initials(from: "  "), "?")
        XCTAssertEqual(AvatarStyle.initials(from: "éric"), "É")
    }

    func testPaletteIndexIsStableAndCaseInsensitive() {
        let index = AvatarStyle.paletteIndex(for: "alice@example.org")
        XCTAssertEqual(index, AvatarStyle.paletteIndex(for: "Alice@Example.org"))
        XCTAssertTrue((0..<AvatarStyle.paletteSize).contains(index))
        // Pinned value: the palette slot must never change between releases.
        XCTAssertEqual(AvatarStyle.paletteIndex(for: "alice@example.org"), 1)
    }

    func testEveryAvatarFillKeepsInitialsLegible() {
        for slot in 0..<AvatarStyle.paletteSize {
            let fill = AvatarStyle.fill(at: slot)
            XCTAssertGreaterThanOrEqual(
                AvatarStyle.contrastWithWhite(hue: fill.hue, saturation: fill.saturation, brightness: fill.brightness),
                AvatarStyle.minimumContrast, "slot \(slot)")
            XCTAssertEqual(fill.hue, Double(slot) / Double(AvatarStyle.paletteSize), accuracy: 1e-9)
            XCTAssertLessThanOrEqual(fill.brightness, AvatarStyle.paletteBrightness)
        }
        // Slots that were already dark enough are left alone; a bright green is darkened.
        XCTAssertEqual(AvatarStyle.fill(at: 8).brightness, AvatarStyle.paletteBrightness)
        XCTAssertLessThan(AvatarStyle.fill(at: 2).brightness, 0.6)
        XCTAssertEqual(AvatarStyle.fill(at: AvatarStyle.paletteSize + 2), AvatarStyle.fill(at: 2))
    }

    func testContrastOfWhiteOnBlackAndWhite() {
        XCTAssertEqual(AvatarStyle.contrastWithWhite(hue: 0, saturation: 0, brightness: 0), 21, accuracy: 0.01)
        XCTAssertEqual(AvatarStyle.contrastWithWhite(hue: 0, saturation: 0, brightness: 1), 1, accuracy: 0.01)
    }

    // MARK: MessageTimeline

    private func row(
        _ id: Int64, at minutes: Double, _ direction: MessageDirection = .incoming,
        nick: String? = nil, base: Date? = nil, retracted: Bool = false
    ) -> MessageRow {
        let start = base ?? Date(timeIntervalSince1970: 1_700_000_000)
        return MessageRow(message: Message(
            id: id, conversationId: 1, stanzaId: "m\(id)", senderJid: nick.map { "room/\($0)" } ?? "bob@example.org",
            senderNick: nick, direction: direction, body: "hi", sentAt: start.addingTimeInterval(minutes * 60),
            status: .delivered, isRetracted: retracted))
    }

    private func positions(_ entries: [TimelineEntry]) -> [ClusterPosition] {
        entries.compactMap { if case .message(let m) = $0 { return m.position } else { return nil } }
    }

    func testClustersConsecutiveMessagesAndSplitsOnGapAndDirection() {
        let rows = [
            row(1, at: 0), row(2, at: 1), row(3, at: 2),
            row(4, at: 3, .outgoing),
            row(5, at: 30),
        ]
        let entries = MessageTimeline.build(rows: rows, isGroup: false, calendar: calendar)
        XCTAssertEqual(positions(entries), [.first, .middle, .last, .single, .single])
    }

    func testInsertsOneSeparatorPerDay() {
        let rows = [row(1, at: 0), row(2, at: 60 * 24), row(3, at: 60 * 24 + 1)]
        let entries = MessageTimeline.build(rows: rows, isGroup: false, calendar: calendar)
        let separators = entries.filter { if case .daySeparator = $0 { return true } else { return false } }
        XCTAssertEqual(separators.count, 2)
        guard case .daySeparator = entries.first else { return XCTFail("starts with a separator") }
        XCTAssertEqual(Set(entries.map(\.id)).count, entries.count, "entry ids must be unique")
    }

    func testGroupRunsSplitBySenderAndShowNameOnFirstIncoming() {
        let rows = [
            row(1, at: 0, nick: "Bea"), row(2, at: 1, nick: "Bea"),
            row(3, at: 2, nick: "Carlos"),
            row(4, at: 3, .outgoing),
        ]
        let entries = MessageTimeline.build(rows: rows, isGroup: true, calendar: calendar)
        XCTAssertEqual(positions(entries), [.first, .last, .single, .single])
        let names = entries.compactMap { entry -> Bool? in
            if case .message(let m) = entry { return m.showsSenderName } else { return nil }
        }
        XCTAssertEqual(names, [true, false, true, false])
    }

    func testRetractedMessagesBreakRuns() {
        let rows = [row(1, at: 0), row(2, at: 1, retracted: true), row(3, at: 2)]
        let entries = MessageTimeline.build(rows: rows, isGroup: false, calendar: calendar)
        XCTAssertEqual(positions(entries), [.single, .single, .single])
    }

    func testTheUnreadMarkGoesBeforeTheFirstUnreadMessageAndBreaksTheRun() {
        let rows = [row(1, at: 0), row(2, at: 1), row(3, at: 2), row(4, at: 3)]
        let entries = MessageTimeline.build(rows: rows, isGroup: false, calendar: calendar, unreadFrom: 3)
        XCTAssertEqual(entries.map(\.id), ["day-1699920000", "msg-1", "msg-2", "unread-separator", "msg-3", "msg-4"])
        XCTAssertEqual(positions(entries), [.first, .last, .first, .last])
    }

    func testTheUnreadMarkFollowsTheDaySeparatorWhenTheMessageOpensADay() {
        let rows = [row(1, at: 0), row(2, at: 24 * 60), row(3, at: 24 * 60 + 1)]
        let entries = MessageTimeline.build(rows: rows, isGroup: false, calendar: calendar, unreadFrom: 2)
        XCTAssertEqual(
            entries.map(\.id), ["day-1699920000", "msg-1", "day-1700006400", "unread-separator", "msg-2", "msg-3"])
        XCTAssertEqual(positions(entries), [.single, .first, .last])
    }

    func testTheUnreadMarkOnTheFirstMessageLeadsTheTimeline() {
        let rows = [row(1, at: 0), row(2, at: 1)]
        let entries = MessageTimeline.build(rows: rows, isGroup: false, calendar: calendar, unreadFrom: 1)
        XCTAssertEqual(entries.map(\.id), ["day-1699920000", "unread-separator", "msg-1", "msg-2"])
    }

    func testTheUnreadMarkInAGroupKeepsSenderNamesCoherent() {
        let rows = [row(1, at: 0, nick: "ann"), row(2, at: 1, nick: "ann"), row(3, at: 2, nick: "ann")]
        let entries = MessageTimeline.build(rows: rows, isGroup: true, calendar: calendar, unreadFrom: 2)
        let names = entries.compactMap { entry -> Bool? in
            if case .message(let m) = entry { return m.showsSenderName } else { return nil }
        }
        XCTAssertEqual(names, [true, true, false])
    }

    func testNoUnreadMarkWithoutAKnownMessage() {
        let rows = [row(1, at: 0), row(2, at: 1), row(3, at: 2)]
        let plain = MessageTimeline.build(rows: rows, isGroup: false, calendar: calendar)
        XCTAssertEqual(MessageTimeline.build(rows: rows, isGroup: false, calendar: calendar, unreadFrom: nil), plain)
        XCTAssertEqual(MessageTimeline.build(rows: rows, isGroup: false, calendar: calendar, unreadFrom: 99), plain)
        XCTAssertFalse(plain.contains(.unreadSeparator))
        XCTAssertEqual(Set(plain.map(\.id)).count, plain.count)
    }

    // MARK: ScrollEnd

    func testEmptySpaceBelowOnlyCountsWhenTallContentIsScrolledPastItsEnd() {
        // Taller than the viewport and scrolled 90 pt past the end.
        XCTAssertEqual(ScrollEnd.emptySpaceBelow(contentHeight: 2000, viewportHeight: 700, distanceFromBottom: -90), 90)
        // At the end, or above it.
        XCTAssertEqual(ScrollEnd.emptySpaceBelow(contentHeight: 2000, viewportHeight: 700, distanceFromBottom: 0), 0)
        XCTAssertEqual(ScrollEnd.emptySpaceBelow(contentHeight: 2000, viewportHeight: 700, distanceFromBottom: 300), 0)
        // A short conversation is anchored to the bottom by the scroll view: whatever is above it is not a gap.
        XCTAssertEqual(ScrollEnd.emptySpaceBelow(contentHeight: 300, viewportHeight: 700, distanceFromBottom: -400), 0)
    }

    func testTheEndHasATolerance() {
        XCTAssertTrue(ScrollEnd.isAtEnd(distanceFromBottom: -50))
        XCTAssertTrue(ScrollEnd.isAtEnd(distanceFromBottom: 24))
        XCTAssertFalse(ScrollEnd.isAtEnd(distanceFromBottom: 25))
    }

    func testCorrectionIsNeededForAGapOrForSomeoneWhoLeftTheEnd() {
        // A gap bigger than the tolerance is always closed.
        XCTAssertTrue(
            ScrollEnd.needsCorrection(contentHeight: 2000, viewportHeight: 700, distanceFromBottom: -120, wasAtEnd: false))
        // A small overshoot of someone reading older messages is left alone.
        XCTAssertFalse(
            ScrollEnd.needsCorrection(contentHeight: 2000, viewportHeight: 700, distanceFromBottom: -10, wasAtEnd: false))
        // Someone who was at the end and is no longer exactly on it is brought back.
        XCTAssertTrue(
            ScrollEnd.needsCorrection(contentHeight: 2000, viewportHeight: 700, distanceFromBottom: 40, wasAtEnd: true))
        XCTAssertFalse(
            ScrollEnd.needsCorrection(contentHeight: 2000, viewportHeight: 700, distanceFromBottom: 0.5, wasAtEnd: true))
        // Reading older messages: not pulled to the end.
        XCTAssertFalse(
            ScrollEnd.needsCorrection(contentHeight: 2000, viewportHeight: 700, distanceFromBottom: 500, wasAtEnd: false))
        // Short content is never corrected.
        XCTAssertFalse(
            ScrollEnd.needsCorrection(contentHeight: 300, viewportHeight: 700, distanceFromBottom: 40, wasAtEnd: true))
    }

    // MARK: DemoSeeder

    func testDemoSeederProducesRepresentativeData() async throws {
        let store = ChatStore(database: try MintzoDatabase.inMemory())
        let account = try await DemoSeeder.seed(into: store)

        var iterator = store.conversationListStream(accountId: account.id!).makeAsyncIterator()
        let first = try await iterator.next()
        let items = try XCTUnwrap(first)
        XCTAssertEqual(items.count, 10)
        XCTAssertEqual(items.first?.conversation.kind, .groupchat, "pinned group first")
        XCTAssertEqual(items.first?.conversation.isPinned, true)
        XCTAssertEqual(items.filter { $0.conversation.kind == .groupchat }.count, 2)
        XCTAssertEqual(items.map(\.conversation.unreadCount).reduce(0, +), 6)
        XCTAssertTrue(items.contains { $0.conversation.isMuted() })
        XCTAssertTrue(items.contains { $0.conversation.omemoEnabled })

        let hike = try XCTUnwrap(items.first?.conversation)
        let rows = try await store.messageRows(conversationId: hike.id!, myKey: account.jid)
        let reacted = try XCTUnwrap(rows.first { !$0.reactions.isEmpty })
        XCTAssertEqual(reacted.reactions.first?.count, 2)
        XCTAssertTrue(reacted.reactions.contains { $0.reactedByMe })

        let bob = try XCTUnwrap(items.first { $0.conversation.jid == "bob@mintzo.demo" }?.conversation)
        let bobRows = try await store.messageRows(conversationId: bob.id!, myKey: account.jid)
        XCTAssertEqual(bobRows.first?.attachments.first?.mimeType, "image/jpeg")
    }

    func testDemoSeederWritesCallLogAndSpanishScript() async throws {
        let store = ChatStore(database: try MintzoDatabase.inMemory())
        let account = try await DemoSeeder.seed(into: store, language: "es-ES")
        XCTAssertEqual(account.displayName, "Tú")

        let alice = try await store.conversation(accountId: account.id!, jid: "alice@mintzo.demo", kind: .chat)
        let rows = try await store.messageRows(conversationId: alice.id!, myKey: account.jid)
        XCTAssertEqual(rows.first?.message.body, "¿Has probado el sitio nuevo de tapas del centro?")
        XCTAssertGreaterThanOrEqual(rows.count, 9, "enough history to fill the chat screen")

        let calls = try await store.calls(accountId: account.id!)
        XCTAssertEqual(calls.count, 10)
        XCTAssertEqual(calls.first?.outcome, .missed, "newest first")
        XCTAssertEqual(Set(calls.map(\.media)), [.audio, .video])
        XCTAssertTrue(calls.filter { $0.outcome == .completed }.allSatisfy { ($0.duration ?? 0) > 0 })
        XCTAssertEqual(Set(calls.map(\.sid)).count, calls.count)

        let english = ChatStore(database: try MintzoDatabase.inMemory())
        let englishAccount = try await DemoSeeder.seed(into: english, language: "fr")
        XCTAssertEqual(englishAccount.displayName, DemoSeeder.accountName)
    }
}
