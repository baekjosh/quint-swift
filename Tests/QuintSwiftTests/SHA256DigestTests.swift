#if canImport(CryptoKit)
import CryptoKit
#endif
import Foundation
import XCTest
@testable import QuintSwift

final class SHA256DigestTests: XCTestCase {
    func testPureSwiftMatchesNISTVectors() {
        let vectors: [(input: Data, expected: String)] = [
            (
                Data(),
                "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
            ),
            (
                Data("abc".utf8),
                "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
            ),
            (
                Data("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8),
                "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"
            ),
            (
                Data(
                    "abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu".utf8
                ),
                "cf5b16a778af8380036ce59e7b0492370b249b11e8f07a51afac45037afee9d1"
            ),
            (
                Data(repeating: 0x61, count: 1_000_000),
                "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0"
            ),
        ]

        for vector in vectors {
            XCTAssertEqual(SHA256Digest.pureSwiftHex(of: vector.input), vector.expected)
            XCTAssertEqual(SHA256Digest.hex(of: vector.input), vector.expected)
        }
    }

    func testPureSwiftMatchesPlatformDigestAcrossBlockBoundaries() {
        let lengths = [0, 1, 2, 31, 55, 56, 57, 63, 64, 65, 119, 120, 127, 128, 129, 512, 4096]
        for length in lengths {
            let bytes = (0..<length).map { index in
                UInt8(truncatingIfNeeded: (index &* 73 &+ 19) ^ (index >> 3))
            }
            let payload = Data(bytes)
            let pure = SHA256Digest.pureSwiftHex(of: payload)
            XCTAssertEqual(pure.count, 64)
            XCTAssertEqual(pure, SHA256Digest.hex(of: payload), "mismatch at length \(length)")

            // Also verify sliced Data with a non-zero startIndex.
            if length > 4 {
                let sliced = payload.dropFirst(3)
                XCTAssertEqual(
                    SHA256Digest.pureSwiftHex(of: sliced),
                    SHA256Digest.hex(of: sliced),
                    "slice mismatch at length \(length)"
                )
            }

            #if canImport(CryptoKit)
            let cryptoKitHex = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
            XCTAssertEqual(pure, cryptoKitHex, "CryptoKit parity mismatch at length \(length)")
            #endif
        }
    }
}
