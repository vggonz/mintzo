import Foundation
import MintzaTLS
import XCTest

final class AESGCMTests: XCTestCase {
    private func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

    func testKnownAnswerWith128BitKey() throws {
        // GCM specification, test case 2.
        let sealed = try XCTUnwrap(AESGCM.encrypt(iv: Data(count: 12), key: Data(count: 16), plaintext: Data(count: 16)))
        XCTAssertEqual(hex(sealed.ciphertext), "0388dace60b6a392f328c2b971b2fe78")
        XCTAssertEqual(hex(sealed.tag), "ab6e47d42cec13bdf53a67b21257bddf")
    }

    func testKnownAnswerWith256BitKey() throws {
        // GCM specification, test case 14.
        let sealed = try XCTUnwrap(AESGCM.encrypt(iv: Data(count: 12), key: Data(count: 32), plaintext: Data(count: 16)))
        XCTAssertEqual(hex(sealed.ciphertext), "cea7403d4d606b6e074ec5d3baf39d18")
        XCTAssertEqual(hex(sealed.tag), "d0d1c8a799996bf0265b98b5d48ab919")
    }

    func testRoundTripWithSeparateAndAppendedTag() throws {
        let key = Data((0..<16).map { UInt8($0) })
        let iv = Data((0..<12).map { UInt8(100 + $0) })
        let message = Data("héllo OMEMO 🔐".utf8)
        let sealed = try XCTUnwrap(AESGCM.encrypt(iv: iv, key: key, plaintext: message))
        XCTAssertEqual(AESGCM.decrypt(iv: iv, key: key, ciphertext: sealed.ciphertext, tag: sealed.tag), message)
        XCTAssertEqual(AESGCM.decrypt(iv: iv, key: key, ciphertext: sealed.ciphertext + sealed.tag), message)
    }

    func testTamperingAndWrongKeysAreRejected() throws {
        let key = Data(repeating: 7, count: 32)
        let iv = Data(repeating: 1, count: 12)
        let sealed = try XCTUnwrap(AESGCM.encrypt(iv: iv, key: key, plaintext: Data("secret".utf8)))
        var tampered = sealed.ciphertext
        tampered[0] ^= 1
        XCTAssertNil(AESGCM.decrypt(iv: iv, key: key, ciphertext: tampered, tag: sealed.tag))
        XCTAssertNil(AESGCM.decrypt(iv: iv, key: Data(repeating: 8, count: 32), ciphertext: sealed.ciphertext, tag: sealed.tag))
        XCTAssertNil(AESGCM.decrypt(iv: iv, key: key, ciphertext: sealed.ciphertext, tag: Data(count: 16)))
        XCTAssertNil(AESGCM.decrypt(iv: iv, key: key, ciphertext: Data(count: 4)), "shorter than a tag")
    }

    func testUnsupportedKeyLengthAndEmptyMessage() throws {
        XCTAssertNil(AESGCM.encrypt(iv: Data(count: 12), key: Data(count: 24), plaintext: Data()))
        let sealed = try XCTUnwrap(AESGCM.encrypt(iv: Data(count: 12), key: Data(count: 16), plaintext: Data()))
        XCTAssertEqual(sealed.ciphertext.count, 0)
        XCTAssertEqual(AESGCM.decrypt(iv: Data(count: 12), key: Data(count: 16), ciphertext: Data(), tag: sealed.tag), Data())
    }

    func testFileSizedPayloadWithNonStandardIVLength() throws {
        let key = Data((0..<32).map { UInt8($0) })
        let iv = Data(repeating: 9, count: 16)
        let payload = Data((0..<100_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let sealed = try XCTUnwrap(AESGCM.encrypt(iv: iv, key: key, plaintext: payload))
        XCTAssertEqual(sealed.ciphertext.count, payload.count)
        XCTAssertEqual(AESGCM.decrypt(iv: iv, key: key, ciphertext: sealed.ciphertext + sealed.tag), payload)
    }
}
