// 哈啰换电（小哈锂电）云端电量数据源。
// 绕开 iOS 锁屏对无过滤 BLE 扫描的暂停：HTTP 轮询 + 独立后台保活。
// 云端读数被包装成 XiaohaBatteryReading，直接注入既有 BatteryTelemetryResolver 电量链。
// 数据：switchpowerapi.hellobike.com 明文 POST（无签名），凭据来自哈啰 App 抓包。

#if os(iOS)
import Foundation
#if canImport(NinebotDashCore)
import NinebotDashCore
#endif

final class HellobikeCloudClient {
    static let pollIntervalSec: TimeInterval = 20
    /// 云端读数包装成 XiaohaBatteryReading 时的设备名前缀（用于 UI 标识来源）
    static let cloudDevicePrefix = "CLOUD"
    static let ticketExpiryKey = "hb.ticket.expiry"

    private let base = "https://switchpowerapi.hellobike.com/api"
    private let ua = "Mozilla/5.0 (iPhone; CPU iPhone OS 16_6_1 like Mac OS X) AppleWebKit/605.1.15 "
        + "(KHTML, like Gecko) Mobile/15E148; app=easybike; version=7.0.53; webContainer=realm_3.0.0"

    /// 包装好的读数，nil 表示尚未成功拉取
    private(set) var cloudReading: XiaohaBatteryReading?
    private(set) var lastError: String?
    private(set) var ticketExpiry: Date?
    private(set) var polling = false
    private(set) var lastFetchAt: Date?
    private(set) var batteryReportTime: Date?

    var onLog: ((String) -> Void)?
    var onReading: ((XiaohaBatteryReading) -> Void)?

    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "NinebotDash.hellobike.cloud", qos: .utility)
    private var inFlight = false

    // MARK: - 凭据（UserDefaults；来自哈啰 App 抓包）

    var token: String { UserDefaults.standard.string(forKey: "hb.token") ?? "" }
    var ticket: String { UserDefaults.standard.string(forKey: "hb.ticket") ?? "" }
    var batteryNo: String { UserDefaults.standard.string(forKey: "hb.batteryNo") ?? "" }
    var cityCode: String { UserDefaults.standard.string(forKey: "hb.cityCode") ?? "010" }
    var adCode: String { UserDefaults.standard.string(forKey: "hb.adCode") ?? "110113" }

    func saveCredentials(token: String, ticket: String, batteryNo: String,
                         cityCode: String, adCode: String) {
        let ud = UserDefaults.standard
        ud.set(token.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "hb.token")
        ud.set(ticket.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "hb.ticket")
        ud.set(batteryNo.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "hb.batteryNo")
        ud.set(cityCode.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "hb.cityCode")
        ud.set(adCode.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "hb.adCode")
        decodeTicketExpiry()
        log("哈啰云凭据已保存（电池 \(batteryNo)）")
    }

    /// ticket 形如 base64(过期时间戳).签名
    func decodeTicketExpiry() {
        let prefix = ticket.split(separator: ".").first.map(String.init) ?? ""
        var expiry: Date?
        if let data = Data(base64Encoded: prefix),
           let str = String(data: data, encoding: .utf8),
           let secs = TimeInterval(str), secs > 1_500_000_000 {
            expiry = Date(timeIntervalSince1970: secs)
        }
        ticketExpiry = expiry
        UserDefaults.standard.set(expiry?.timeIntervalSince1970, forKey: Self.ticketExpiryKey)
    }

    // MARK: - 轮询生命周期

    func startPolling() {
        decodeTicketExpiry()
        guard token.isEmpty == false, ticket.isEmpty == false else {
            lastError = "未配置哈啰云 token/ticket"
            log("哈啰云轮询未启动：" + lastError!)
            return
        }
        guard timer == nil else { return }
        polling = true
        pollNow()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + Self.pollIntervalSec, repeating: Self.pollIntervalSec)
        t.setEventHandler { [weak self] in self?.pollNow() }
        t.resume()
        timer = t
        log("哈啰云轮询已启动（每 \(Int(Self.pollIntervalSec))s）")
    }

    func stopPolling() {
        timer?.cancel()
        timer = nil
        polling = false
        log("哈啰云轮询已停止")
    }

    func pollNow() {
        guard !inFlight else { return }
        inFlight = true
        Task { [weak self] in
            await self?.fetchOnce()
            self?.inFlight = false
        }
    }

    // MARK: - API

    private func call(action: String, extra: [String: Any]) async throws -> [String: Any] {
        var body: [String: Any] = [
            "systemCode": "61",
            "version": "6.40.10",
            "appVersion": "7.0.53",
            "action": action,
            "token": token,
            "ticket": ticket,
            "chaosChangeBattery": true,
            "os": "iOS",
            "appName": "AppHelloPowerAliMP"
        ]
        for (k, v) in extra { body[k] = v }
        var req = URLRequest(url: URL(string: base + "?" + action)!)
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        req.setValue("text/plain;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.setValue("63", forHTTPHeaderField: "systemCode")
        req.setValue("https://m.hellobike.com", forHTTPHeaderField: "Origin")
        req.setValue("https://m.hellobike.com/", forHTTPHeaderField: "Referer")
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw CloudError.network("HTTP \(String(describing: (resp as? HTTPURLResponse)?.statusCode))")
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CloudError.network("响应非 JSON")
        }
        if let code = json["code"] as? Int, code == 103 { throw CloudError.credentialExpired }
        if let code = json["code"] as? Int, code != 0 {
            throw CloudError.network("code=\(code) \(json["msg"] as? String ?? "")")
        }
        return json
    }

    func fetchOnce() async {
        guard !token.isEmpty, !ticket.isEmpty else {
            lastError = "未配置哈啰云 token/ticket"
            return
        }
        do {
            let r1 = try await call(action: "switchpower.user.getBatteryLifeInfo", extra: [
                "waitBatteryLifeCmdResultFlag": true,
                "cityCode": cityCode,
                "batteries": [["batteryNo": batteryNo]]
            ])
            guard let data = r1["data"] as? [String: Any],
                  let bind = data["bindBatteries"] as? [[String: Any]],
                  let b = bind.first else {
                throw CloudError.network("返回里没有 bindBatteries")
            }
            let pct = (b["hidedBatteryLife"] as? NSNumber)?.intValue
                ?? (b["batteryLife"] as? NSNumber)?.intValue ?? 0
            var report: Date?
            if let rt = (b["reportTime"] as? NSNumber)?.doubleValue {
                let secs = rt > 1e11 ? rt / 1000 : rt
                report = Date(timeIntervalSince1970: secs)
            }
            let now = Date()
            let reading = XiaohaBatteryReading(
                percent: pct,
                devicePrefix: Self.cloudDevicePrefix,
                rawName: "哈啰云 · 电池 \(batteryNo) · SOC \(pct)%",
                deviceID: batteryNo,
                rssi: 0,
                advertisedServiceUUIDs: [],
                observedAt: now,
                observedUptime: ProcessInfo.processInfo.systemUptime
            )
            cloudReading = reading
            batteryReportTime = report
            lastFetchAt = now
            lastError = nil
            onReading?(reading)
        } catch CloudError.credentialExpired {
            lastError = "凭据失效(code 103)：重新抓包哈啰 App 更新 token/ticket"
            log("哈啰云：" + lastError!)
        } catch {
            lastError = String(describing: error)
            log("哈啰云拉取失败：\(lastError ?? "")")
        }
    }

    private func log(_ msg: String) { onLog?(msg) }

    enum CloudError: LocalizedError {
        case network(String)
        case credentialExpired
        var errorDescription: String? {
            switch self {
            case .network(let m): return m
            case .credentialExpired: return "凭据失效"
            }
        }
    }
}
#endif
