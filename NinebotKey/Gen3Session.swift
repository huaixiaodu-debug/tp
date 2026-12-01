import Foundation
import Security

/// Gen3 / V2_3 快连会话（已有合法 appEnc 的本地挑战路径）。
/// 协议证据来自 OpenNinebot 对官方 6.10.11 librust_lib.so 的逐指令逆向，
/// 6005 payload、6006 TLV、会话 cipher 均已离线冻结向量验证。
///
/// 重要边界：appEnc 是云端按 SN 下发给已绑定账号的会话密钥，无法从蓝牙名/SN 离线生成。
/// 本类只做「验证你已有的 appEnc 对这台车是否有效」，不产生新的授权凭证。
/// 首次授权（6001–6004 + 云端签名）不在本实现范围内。
final class Gen3Session {
    struct Config {
        var board: UInt8 = 0x04          // 认证目标 board；0x04 是 BLE 模块，按车型可能不同
        var serial: String = ""
        var key1Hex: String = ""         // 16 字节 hex，来自设备配置/广播名兜底
        var appEncHex: String = ""       // 32 字符 hex，已授权的 appEnc
        var nextKeyHex: String = ""      // 可选，next 槽
    }

    struct Result {
        var ok: Bool
        var sn: String
        var pn: String
        var keyState: UInt8
        var detail: String
        var usedNext: Bool
        var needsAuth: Bool
    }

    enum Reply {
        case ignored, invalidFrame, invalidPayload, serialMismatch
        case accepted, retryCurrent, needAuthentication, invalidKeyState
    }

    private let config: Config
    private var selectedNext: Bool
    private var challengePending = false
    private var cipher: Gen3FrameCipher?

    init(config: Config) throws {
        guard config.serial.count > 0,
              Hex.data(config.key1Hex)?.count == 16,
              Hex.data(config.appEncHex)?.count == 16 else {
            throw CryptoError.bad("Gen3 需要 SN、16B key1、32hex appEnc")
        }
        self.config = config
        self.selectedNext = !config.nextKeyHex.isEmpty &&
            Hex.data(config.nextKeyHex)?.count == 16
    }

    private var activeKeyHex: String {
        selectedNext && !config.nextKeyHex.isEmpty ? config.nextKeyHex : config.appEncHex
    }

    /// 构造 6005 挑战 wire：group=0x60, index=5。
    func challenge(unixSeconds: UInt32 = UInt32(Date().timeIntervalSince1970)) throws -> [UInt8] {
        guard cipher == nil else { throw CryptoError.bad("会话已建立") }
        var nonce = [UInt8](repeating: 0, count: 8)
        let status = SecRandomCopyBytes(kSecRandomDefault, nonce.count, &nonce)
        guard status == errSecSuccess else { throw CryptoError.bad("随机数生成失败") }
        let payload = try Gen3Crypto.buildChallenge(appEncHex: activeKeyHex,
                                                     unixSeconds: unixSeconds,
                                                     nonce8: nonce)
        let wire = try Gen3Crypto.encodePlain(board: config.board, group: 0x60,
                                              index: 5, payload: payload)
        challengePending = true
        return wire
    }

    /// 解析 6006 回复。key_state=0/1 本地完成握手；2/4 尝试 next→cur 回退；3 需重新认证。
    func accept(_ wire: [UInt8]) throws -> Result {
        guard challengePending, cipher == nil else {
            throw CryptoError.bad("没有待确认的挑战")
        }
        let f = try Gen3Crypto.decodePlain(wire)
        guard f.board == config.board, f.group == 0x60, f.index == 6 else {
            return Result(ok: false, sn: "", pn: "", keyState: 0xFF,
                          detail: "非 6006 回复", usedNext: selectedNext, needsAuth: false)
        }
        let tlv = Gen3Crypto.parseTLV(f.payload)
        guard let ks = tlv[0x0F], ks.count == 1,
              let snBytes = tlv[0x14],
              let sn = String(data: Data(snBytes), encoding: .utf8),
              !sn.isEmpty else {
            return Result(ok: false, sn: "", pn: "", keyState: 0xFF,
                          detail: "6006 TLV 缺 key_state/SN", usedNext: selectedNext,
                          needsAuth: false)
        }
        let pn = tlv[0x16].flatMap { String(data: Data($0), encoding: .utf8) } ?? ""
        let keyState = ks[0]
        let usedNext = selectedNext
        challengePending = false

        switch keyState {
        case 0, 1:
            guard let key = Hex.data(activeKeyHex),
                  let key1 = Hex.data(config.key1Hex),
                  let auth = Hex.data(activeKeyHex) else {
                throw CryptoError.bad("密钥解码失败")
            }
            cipher = try Gen3FrameCipher(key1: [UInt8](key1), key2: [UInt8](key),
                                         auth: [UInt8](auth), txCounter: 1, rxCounter: 1)
            return Result(ok: true, sn: sn, pn: pn, keyState: keyState,
                          detail: keyState == 1 ? "握手成功（后台建议刷新密钥）" : "握手成功",
                          usedNext: usedNext, needsAuth: false)
        case 2, 4:
            if selectedNext && !config.appEncHex.isEmpty {
                selectedNext = false
                return Result(ok: false, sn: sn, pn: pn, keyState: keyState,
                              detail: "next 密钥过期/无效，回退 cur 重试",
                              usedNext: true, needsAuth: false)
            }
            return Result(ok: false, sn: sn, pn: pn, keyState: keyState,
                          detail: "密钥过期/无效，需重新授权", usedNext: usedNext,
                          needsAuth: true)
        case 3:
            return Result(ok: false, sn: sn, pn: pn, keyState: 3,
                          detail: "设备密钥缺失，需重新授权", usedNext: usedNext,
                          needsAuth: true)
        default:
            return Result(ok: false, sn: sn, pn: pn, keyState: keyState,
                          detail: "未知 key_state", usedNext: usedNext, needsAuth: false)
        }
    }

    /// 会话建立后加密业务帧（例如读版本/读取寄存器）。
    func encrypt(board: UInt8, group: UInt8, index: UInt8,
                 payload: [UInt8]) throws -> [UInt8] {
        guard let c = cipher else { throw CryptoError.bad("会话未建立") }
        let plain = try Gen3Crypto.encodePlain(board: board, group: group,
                                               index: index, payload: payload)
        return try c.encrypt(plain)
    }

    func decrypt(_ wire: [UInt8]) throws -> (board: UInt8, group: UInt8,
                                             index: UInt8, payload: [UInt8]) {
        guard let c = cipher else { throw CryptoError.bad("会话未建立") }
        let plain = try c.decrypt(wire)
        return try Gen3Crypto.decodeDecrypted(plain)
    }

    var established: Bool { cipher != nil }
}
