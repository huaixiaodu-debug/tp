import Foundation
import CryptoKit

/// Gen3 / V2_3 加密原语。算法对照 OpenNinebot 对官方 6.10.11 librust_lib.so 的逐指令逆向，
/// 会话 cipher 24/24 匹配冻结向量；6005 payload 结构与 2 字节校验和已离线验证。
/// 注意：这里只实现协议原语，不产生凭证。appEnc 必须由用户从自己已授权的官方会话取得。
enum Gen3Crypto {
    static let firmware: [UInt8] = [0x97, 0xCF, 0xB8, 0x02, 0x84, 0x41, 0x43, 0xDE,
                                    0x56, 0x00, 0x2B, 0x3B, 0x34, 0x78, 0x0A, 0x5D]

    // MARK: - 底层工具

    static func aes(_ key: [UInt8], _ block: [UInt8]) throws -> [UInt8] {
        guard key.count == 16, block.count == 16 else {
            throw CryptoError.bad("AES 输入必须 16 字节")
        }
        return AES128.encryptBlock(key: key, block: block)
    }

    private static func counterBlock(_ counter: UInt32, _ auth: [UInt8], _ index: UInt8) -> [UInt8] {
        var r = [UInt8](repeating: 0, count: 16)
        r[0] = 1
        for i in 0..<4 { r[1 + i] = UInt8(truncatingIfNeeded: counter >> (24 - 8 * i)) }
        for i in 0..<8 { r[5 + i] = auth[i] }
        r[15] = index
        return r
    }

    fileprivate static func authenticatedTag(_ key: [UInt8], _ plain: [UInt8],
                                         header: Int, counter: UInt32,
                                         _ auth: [UInt8]) throws -> [UInt8] {
        var initial = counterBlock(counter, auth, 0)
        initial[0] = 0x59
        let body = plain.count - header
        initial[14] = UInt8(truncatingIfNeeded: body >> 8)
        initial[15] = UInt8(truncatingIfNeeded: body)
        var state = try aes(key, initial)
        func mix(_ bytes: [UInt8]) throws {
            for i in 0..<bytes.count { state[i] ^= bytes[i] }
            state = try aes(key, state)
        }
        try mix(Array(plain[0..<header]))
        var off = header
        while off < plain.count {
            let end = min(off + 16, plain.count)
            try mix(Array(plain[off..<end]))
            off = end
        }
        let mask = try aes(key, counterBlock(counter, auth, 0))
        return (0..<4).map { state[$0] ^ mask[$0] }
    }

    fileprivate static func xorBody(_ key: [UInt8], _ input: [UInt8], header: Int,
                                body: Int, counter: UInt32,
                                _ auth: [UInt8]) throws -> [UInt8] {
        var out = input
        var off = 0
        while off < body {
            let block = counterBlock(counter, auth, UInt8(off / 16 + 1))
            let mask = try aes(key, block)
            let n = min(16, body - off)
            for i in 0..<n { out[header + off + i] ^= mask[i] }
            off += 16
        }
        return out
    }

    // MARK: - AES-128-CCM (nonce 8 / tag 16 / AAD 空)

    /// 构造 6005 挑战的 34 字节 payload。
    /// plain = 0C 04 || LE32(unix_seconds)，sealed = CCM(key=appEnc, nonce=nonce8, tag=16)，
    /// payload = 13 16 || sealed[22] || 02 08 || nonce[8]。
    static func buildChallenge(appEncHex: String, unixSeconds: UInt32,
                               nonce8: [UInt8]) throws -> [UInt8] {
        guard appEncHex.count == 32, nonce8.count == 8,
              let key = Hex.data(appEncHex) else {
            throw CryptoError.bad("appEnc 必须 32 hex，nonce 必须 8 字节")
        }
        let keyBytes = [UInt8](key)
        let plain: [UInt8] = [0x0C, 0x04,
                              UInt8(truncatingIfNeeded: unixSeconds),
                              UInt8(truncatingIfNeeded: unixSeconds >> 8),
                              UInt8(truncatingIfNeeded: unixSeconds >> 16),
                              UInt8(truncatingIfNeeded: unixSeconds >> 24)]

        // CCM: M=16 tag, L=15-8=7 length bytes, AAD empty -> flags = 7<<3 | 6 = 0x3E
        let flags: UInt8 = 0x3E
        var b0: [UInt8] = [flags] + nonce8
        for shift in stride(from: 48, through: 0, by: -8) {
            b0.append(UInt8(truncatingIfNeeded: UInt64(plain.count) >> shift))
        }
        var mac = try aes(keyBytes, b0)
        for i in 0..<plain.count { mac[i] ^= plain[i] }
        mac = try aes(keyBytes, mac)

        var a0: [UInt8] = [6] + nonce8 + [UInt8](repeating: 0, count: 7)
        let s0 = try aes(keyBytes, a0)
        let tag = (0..<16).map { mac[$0] ^ s0[$0] }

        var sealed: [UInt8] = []
        var off = 0
        while off < plain.count {
            a0 = [6] + nonce8
            for shift in stride(from: 48, through: 0, by: -8) {
                a0.append(UInt8(truncatingIfNeeded: UInt64(off / 16 + 1) >> shift))
            }
            let si = try aes(keyBytes, a0)
            let n = min(16, plain.count - off)
            for i in 0..<n { sealed.append(plain[off + i] ^ si[i]) }
            off += 16
        }
        sealed.append(contentsOf: tag)
        guard sealed.count == 22 else { throw CryptoError.bad("CCM 输出长度异常") }
        return [0x13, 0x16] + sealed + [0x02, 0x08] + nonce8
    }

    // MARK: - V2_3 明文帧（带 2 字节校验和）

    static func encodePlain(board: UInt8, group: UInt8, index: UInt8,
                            payload: [UInt8]) throws -> [UInt8] {
        guard payload.count <= 255 else { throw CryptoError.bad("payload 超长") }
        // 线上布局：5A A5 LEN | board | 3E | group | index | payload | CS16
        var out: [UInt8] = [0x5A, 0xA5, UInt8(payload.count), board,
                            0x3E, group, index] + payload
        var sum: UInt16 = 0
        for i in 2..<out.count { sum = sum &+ UInt16(out[i]) }
        let cs = ~sum
        out.append(UInt8(truncatingIfNeeded: cs))
        out.append(UInt8(truncatingIfNeeded: cs >> 8))
        return out
    }

    static func decodePlain(_ wire: [UInt8]) throws -> (board: UInt8, group: UInt8,
                                                       index: UInt8, payload: [UInt8]) {
        guard wire.count >= 9, wire[0] == 0x5A, wire[1] == 0xA5,
              wire.count == Int(wire[2]) + 9, wire[4] == 0x3E else {
            throw CryptoError.bad("V2_3 帧头/长度异常")
        }
        var sum: UInt16 = 0
        for i in 2..<(wire.count - 2) { sum = sum &+ UInt16(wire[i]) }
        let cs = ~sum
        guard wire[wire.count - 2] == UInt8(truncatingIfNeeded: cs),
              wire[wire.count - 1] == UInt8(truncatingIfNeeded: cs >> 8) else {
            throw CryptoError.bad("V2_3 校验和失败")
        }
        let payload = Array(wire[7..<(wire.count - 2)])
        return (wire[3], wire[5], wire[6], payload)
    }

    /// 解密后的帧（无 CS16 尾）：5A A5 LEN board 3E group index payload，长度 LEN+7。
    static func decodeDecrypted(_ plain: [UInt8]) throws -> (board: UInt8, group: UInt8,
                                                             index: UInt8, payload: [UInt8]) {
        guard plain.count >= 7, plain[0] == 0x5A, plain[1] == 0xA5,
              plain.count == Int(plain[2]) + 7, plain[4] == 0x3E else {
            throw CryptoError.bad("解密帧格式异常")
        }
        return (plain[3], plain[5], plain[6], Array(plain[7..<plain.count]))
    }

    /// TLV: type(1) length(1) value，后条完整覆盖同 tag 的前条。
    static func parseTLV(_ bytes: [UInt8]) -> [UInt8: [UInt8]] {
        var out: [UInt8: [UInt8]] = [:]
        var pos = 0
        while pos + 2 <= bytes.count {
            let type = bytes[pos]
            let len = Int(bytes[pos + 1])
            pos += 2
            guard pos + len <= bytes.count else { break }
            out[type] = Array(bytes[pos..<(pos + len)])
            pos += len
        }
        return out
    }
}

/// V2_3 会话帧 cipher：key1/key2/auth 各 16 字节，SHA1(key1||key2)[:16] 为会话 key。
/// counter=0 用 firmware 静态掩码 + 2 字节校验和；counter>0 用 CTR + 4 字节 MAC tag。
/// 与 V2Crypto 的差异：nonce 12 字节（无尾部 0x00），B0 长度字段 2 字节大端。
final class Gen3FrameCipher {
    private let key: [UInt8]
    private let auth: [UInt8]
    private var tx: UInt32
    private var rx: UInt32

    init(key1: [UInt8], key2: [UInt8], auth: [UInt8],
         txCounter: UInt32 = 0, rxCounter: UInt32 = 0) throws {
        guard key1.count == 16, key2.count == 16, auth.count == 16 else {
            throw CryptoError.bad("Gen3 cipher 输入必须 16 字节")
        }
        let digest = Insecure.SHA1.hash(data: Data(key1 + key2)).prefix(16)
        self.key = Array(digest)
        self.auth = auth
        self.tx = txCounter
        self.rx = rxCounter
    }

    private func headerSize(_ data: [UInt8]) -> Int {
        if data.count >= 2, data[0] == 0x5A, data[1] == 0xA5 { return 3 }
        if data.count >= 2, data[0] == 0xAA, data[1] == 0x55 { return 4 }
        return 0
    }

    func encrypt(_ plain: [UInt8]) throws -> [UInt8] {
        let header = headerSize(plain)
        guard header > 0, plain.count >= header + 4 else {
            throw CryptoError.bad("明文帧长度异常")
        }
        let body = plain.count - header
        var result = [UInt8](repeating: 0, count: plain.count + 6)
        for i in 0..<header { result[i] = plain[i] }
        var next = tx
        if next > 0 {
            next = max(next, rx)
            guard next < UInt32.max else { throw CryptoError.bad("序号耗尽") }
            next += 1
            let tag = try Gen3Crypto.authenticatedTag(key, plain, header: header,
                                                      counter: next, auth)
            let enc = try Gen3Crypto.xorBody(key, plain, header: header,
                                             body: body, counter: next, auth)
            for i in 0..<body { result[header + i] = enc[header + i] }
            for i in 0..<4 { result[plain.count + i] = tag[i] }
            result[result.count - 2] = UInt8(truncatingIfNeeded: next >> 8)
            result[result.count - 1] = UInt8(truncatingIfNeeded: next)
        } else {
            let mask = try Gen3Crypto.aes(key, Gen3Crypto.firmware)
            var sum: UInt32 = 0
            for i in 0..<body {
                let v = plain[header + i]
                sum += UInt32(v)
                result[header + i] = v ^ mask[i % 16]
            }
            let cs = ~UInt16(truncatingIfNeeded: sum)
            result[plain.count + 2] = UInt8(truncatingIfNeeded: cs)
            result[plain.count + 3] = UInt8(truncatingIfNeeded: cs >> 8)
        }
        tx = next
        return result
    }

    func decrypt(_ wire: [UInt8]) throws -> [UInt8] {
        let header = headerSize(wire)
        guard header > 0, wire.count >= header + 4 + 6 else {
            throw CryptoError.bad("密文帧长度异常")
        }
        let low = UInt16(wire[wire.count - 2]) << 8 | UInt16(wire[wire.count - 1])
        var received = (rx & 0xFFFF0000) | UInt32(low)
        if (rx & 0x8000) != 0, (low & 0x8000) == 0 {
            guard (rx & 0xFFFF0000) != 0xFFFF0000 else { throw CryptoError.bad("序号耗尽") }
            received += 0x10000
        }
        if received != 0, received <= rx { throw CryptoError.bad("序号过期") }
        if received == 0, rx != 0 || tx != 0 { throw CryptoError.bad("序号回退") }
        var result = [UInt8](wire[0..<(wire.count - 6)])
        let body = result.count - header
        if received == 0 {
            let mask = try Gen3Crypto.aes(key, Gen3Crypto.firmware)
            var sum: UInt32 = 0
            for i in 0..<body {
                result[header + i] ^= mask[i % 16]
                sum += UInt32(result[header + i])
            }
            let cs = ~UInt16(truncatingIfNeeded: sum)
            guard wire[wire.count - 4] == UInt8(truncatingIfNeeded: cs),
                  wire[wire.count - 3] == UInt8(truncatingIfNeeded: cs >> 8) else {
                throw CryptoError.bad("校验和失败")
            }
        } else {
            result = try Gen3Crypto.xorBody(key, wire, header: header,
                                            body: body, counter: received, auth)
            let expected = try Gen3Crypto.authenticatedTag(key, result, header: header,
                                                           counter: received, auth)
            var diff: UInt8 = 0
            for i in 0..<4 { diff |= expected[i] ^ wire[wire.count - 6 + i] }
            guard diff == 0 else { throw CryptoError.bad("TAG 校验失败") }
        }
        rx = received
        return result
    }

    var counters: (tx: UInt32, rx: UInt32) { (tx, rx) }
}
