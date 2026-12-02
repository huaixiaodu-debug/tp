import Foundation

/// 取证辅助：在 0x5D 认证成功时保存一次完整凭证，供设置页导出。
/// DashX 主流程仍只把密钥存钥匙串；这里额外保存的是用户主动导出所需的副本。
struct CredentialExporter {
    static let storeKey = "ninebot.credential.export.v1"

    struct Record: Codable {
        var sn: String
        var pwd: String          // 32 hex（16 字节）
        var authParam: String    // 32 hex（16 字节）
        var btName: String
        var advVersion: Int
        var createdAt: String
        var ident: String
    }

    private let defaults = UserDefaults.standard

    func save(sn: Data, password: Data, authParam: Data, btName: String, version: UInt8) {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let record = Record(
            sn: hex(sn),
            pwd: hex(password),
            authParam: hex(authParam),
            btName: btName,
            advVersion: Int(version),
            createdAt: f.string(from: Date()),
            ident: ""
        )
        if let data = try? JSONEncoder().encode(record) {
            defaults.set(data, forKey: Self.storeKey)
        }
    }

    func load() -> Record? {
        guard let data = defaults.data(forKey: Self.storeKey),
              let record = try? JSONDecoder().decode(Record.self, from: data) else { return nil }
        return record
    }

    func clear() {
        defaults.removeObject(forKey: Self.storeKey)
    }

    /// 从钥匙串直接导出所有已配对车辆的密码（兼容旧版本配对数据）。
    /// SN/authParam 只有新版本认证成功后才缓存；缺失时留空并标注。
    func exportAllFromKeychain() -> String {
        let garage = UserDefaults.standard.data(forKey: "ninebot.vehicle.selection")
            .flatMap { try? JSONDecoder().decode(NinebotVehicleSelection.self, from: $0) }
        let store = NinebotVehicleKeyStore()
        let cached = load()
        var entries: [[String: Any]] = []
        for vehicle in garage?.vehicles ?? [] {
            var keyHex = ""
            if let record = try? store.load(for: vehicle.id), let key = record.confirmedKey {
                keyHex = hex(key)
            }
            let sn = (keyHex == cached?.pwd) ? (cached?.sn ?? "") : ""
            let ap = (keyHex == cached?.pwd) ? (cached?.authParam ?? "") : ""
            entries.append([
                "sn": sn,
                "pwd": keyHex,
                "bt_name": vehicle.name,
                "auth_param": ap,
                "adv_version": Int(vehicle.protocolVersion),
                "model": -1,
                "ident": "",
                "created_at": cached?.createdAt ?? "",
                "tool": "NinebotDashX"
            ])
        }
        guard !entries.isEmpty else { return "" }
        let dict: [String: Any] = ["credentials": entries, "tool": "NinebotDashX"]
        guard let d = try? JSONSerialization.data(withJSONObject: dict,
                                                  options: [.prettyPrinted, .sortedKeys]),
              let s = String(data: d, encoding: .utf8) else { return "{}" }
        return s
    }

    func json() -> String {
        guard let r = load() else { return "" }
        let dict: [String: Any] = [
            "sn": r.sn,
            "pwd": r.pwd,
            "bt_name": r.btName,
            "auth_param": r.authParam,
            "adv_version": r.advVersion,
            "model": -1,
            "ident": r.ident,
            "created_at": r.createdAt,
            "tool": "NinebotDashX"
        ]
        guard let d = try? JSONSerialization.data(withJSONObject: dict,
                                                  options: [.prettyPrinted, .sortedKeys]),
              let s = String(data: d, encoding: .utf8) else { return "{}" }
        return s
    }

    private func hex(_ data: Data) -> String {
        [UInt8](data).map { String(format: "%02x", $0) }.joined()
    }
}
