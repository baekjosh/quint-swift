#if canImport(CryptoKit)
import CryptoKit
#endif
import Foundation

/// SHA-256 hex digest using CryptoKit on Apple platforms and a pure-Swift FIPS 180-4
/// implementation elsewhere (zero third-party dependencies).
enum SHA256Digest {
    private static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)

    private static let initialHash: [UInt32] = [
        0x6a09_e667, 0xbb67_ae85, 0x3c6e_f372, 0xa54f_f53a,
        0x510e_527f, 0x9b05_688c, 0x1f83_d9ab, 0x5be0_cd19,
    ]

    private static let roundConstants: [UInt32] = [
        0x428a_2f98, 0x7137_4491, 0xb5c0_fbcf, 0xe9b5_dba5,
        0x3956_c25b, 0x59f1_11f1, 0x923f_82a4, 0xab1c_5ed5,
        0xd807_aa98, 0x1283_5b01, 0x2431_85be, 0x550c_7dc3,
        0x72be_5d74, 0x80de_b1fe, 0x9bdc_06a7, 0xc19b_f174,
        0xe49b_69c1, 0xefbe_4786, 0x0fc1_9dc6, 0x240c_a1cc,
        0x2de9_2c6f, 0x4a74_84aa, 0x5cb0_a9dc, 0x76f9_88da,
        0x983e_5152, 0xa831_c66d, 0xb003_27c8, 0xbf59_7fc7,
        0xc6e0_0bf3, 0xd5a7_9147, 0x06ca_6351, 0x1429_2967,
        0x27b7_0a85, 0x2e1b_2138, 0x4d2c_6dfc, 0x5338_0d13,
        0x650a_7354, 0x766a_0abb, 0x81c2_c92e, 0x9272_2c85,
        0xa2bf_e8a1, 0xa81a_664b, 0xc24b_8b70, 0xc76c_51a3,
        0xd192_e819, 0xd699_0624, 0xf40e_3585, 0x106a_a070,
        0x19a4_c116, 0x1e37_6c08, 0x2748_774c, 0x34b0_bcb5,
        0x391c_0cb3, 0x4ed8_aa4a, 0x5b9c_ca4f, 0x682e_6ff3,
        0x748f_82ee, 0x78a5_636f, 0x84c8_7814, 0x8cc7_0208,
        0x90be_fffa, 0xa450_6ceb, 0xbef9_a3f7, 0xc671_78f2,
    ]

    static func hex(of data: Data) -> String {
        #if canImport(CryptoKit)
        return hexString(SHA256.hash(data: data))
        #else
        return pureSwiftHex(of: data)
        #endif
    }

    static func pureSwiftHex(of data: Data) -> String {
        var state = initialHash
        var schedule = [UInt32](repeating: 0, count: 64)

        let totalBytes = data.count
        let fullBlocks = totalBytes / 64
        let remainder = totalBytes % 64

        data.withUnsafeBytes { raw in
            for blockIndex in 0..<fullBlocks {
                compress(raw, offset: blockIndex * 64, state: &state, schedule: &schedule)
            }

            let paddedLength = remainder < 56 ? 64 : 128
            var tail = [UInt8](repeating: 0, count: paddedLength)
            if remainder > 0 {
                let start = fullBlocks * 64
                for index in 0..<remainder {
                    tail[index] = raw[start + index]
                }
            }
            tail[remainder] = 0x80

            let bitLength = UInt64(totalBytes) << 3
            for byteOffset in 0..<8 {
                tail[paddedLength - 8 + byteOffset] = UInt8(truncatingIfNeeded: bitLength >> ((7 - byteOffset) * 8))
            }

            tail.withUnsafeBytes { tailRaw in
                compress(tailRaw, offset: 0, state: &state, schedule: &schedule)
                if paddedLength == 128 {
                    compress(tailRaw, offset: 64, state: &state, schedule: &schedule)
                }
            }
        }

        var digestBytes = [UInt8]()
        digestBytes.reserveCapacity(32)
        for word in state {
            digestBytes.append(UInt8(truncatingIfNeeded: word >> 24))
            digestBytes.append(UInt8(truncatingIfNeeded: word >> 16))
            digestBytes.append(UInt8(truncatingIfNeeded: word >> 8))
            digestBytes.append(UInt8(truncatingIfNeeded: word))
        }
        return hexString(digestBytes)
    }

    private static func compress(
        _ buffer: UnsafeRawBufferPointer,
        offset: Int,
        state: inout [UInt32],
        schedule: inout [UInt32]
    ) {
        for index in 0..<16 {
            let base = offset + index * 4
            schedule[index] =
                (UInt32(buffer[base]) << 24)
                | (UInt32(buffer[base + 1]) << 16)
                | (UInt32(buffer[base + 2]) << 8)
                | UInt32(buffer[base + 3])
        }
        for index in 16..<64 {
            let s0 = rotr(schedule[index - 15], 7) ^ rotr(schedule[index - 15], 18) ^ (schedule[index - 15] >> 3)
            let s1 = rotr(schedule[index - 2], 17) ^ rotr(schedule[index - 2], 19) ^ (schedule[index - 2] >> 10)
            schedule[index] = schedule[index - 16] &+ s0 &+ schedule[index - 7] &+ s1
        }

        var a = state[0]
        var b = state[1]
        var c = state[2]
        var d = state[3]
        var e = state[4]
        var f = state[5]
        var g = state[6]
        var h = state[7]

        for index in 0..<64 {
            let sigma1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
            let ch = (e & f) ^ (~e & g)
            let temp1 = h &+ sigma1 &+ ch &+ roundConstants[index] &+ schedule[index]
            let sigma0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
            let maj = (a & b) ^ (a & c) ^ (b & c)
            let temp2 = sigma0 &+ maj

            h = g
            g = f
            f = e
            e = d &+ temp1
            d = c
            c = b
            b = a
            a = temp1 &+ temp2
        }

        state[0] = state[0] &+ a
        state[1] = state[1] &+ b
        state[2] = state[2] &+ c
        state[3] = state[3] &+ d
        state[4] = state[4] &+ e
        state[5] = state[5] &+ f
        state[6] = state[6] &+ g
        state[7] = state[7] &+ h
    }

    @inline(__always)
    private static func rotr(_ value: UInt32, _ shift: UInt32) -> UInt32 {
        (value &>> shift) | (value &<< (32 &- shift))
    }

    private static func hexString<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
        var output = [UInt8]()
        output.reserveCapacity(64)
        for byte in bytes {
            output.append(hexDigits[Int(byte >> 4)])
            output.append(hexDigits[Int(byte & 0x0f)])
        }
        return String(decoding: output, as: UTF8.self)
    }
}
