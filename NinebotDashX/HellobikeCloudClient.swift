import AVFoundation
import Foundation

/// 哈啰换电（小哈锂电）云端电量数据源。
/// 绕开 iOS 锁屏对无过滤 BLE 扫描的限制：HTTP 轮询 + 静音音频保活。
/// 接口：switchpowerapi.hellobike.com 明文 POST（无签名），凭据来自哈啰 App 抓包。
struct HellobikeCloudReading: Equatable {
    let percent: Int
    let reportTime: Date?
    let observedAt: Date
    let batteryNo: String
}

final class HellobikeCloudClient: NSObject {
    static let pollIntervalSec: TimeInterval = 20
    /// 云端读数在电量链路里的有效窗口（电池分钟级上报，取宽一点）
    static let freshnessSec: TimeInterval = 900

    private let base = "https://switchpowerapi.hellobike.com/api"
    private let ua = "Mozilla/5.0 (iPhone; CPU iPhone OS 16_6_1 like Mac OS X) AppleWebKit/605.1.15 "
        + "(KHTML, like Gecko) Mobile/15E148; app=easybike; version=7.0.53; webContainer=realm_3.0.0"

    @Published var latest: HellobikeCloudReading?
    @Published var lastError: String?
    @Published var ticketExpiry: Date?
    var onLog: ((String) -> Void)?

    private var timer: Timer?
    private(set) var polling = false
    private var inFlight = false
    let keepalive = SilentAudioKeepalive()

    // MARK: - 凭据存取（UserDefaults；token/ticket 为哈啰 App 登录态）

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

    /// ticket 形如 base64(过期时间戳).签名 —— 解出前缀得到失效日期
    func decodeTicketExpiry() {
        let prefix = ticket.split(separator: ".").first.map(String.init) ?? ""
        if let data = Data(base64Encoded: prefix),
           let str = String(data: data, encoding: .utf8),
           let secs = TimeInterval(str), secs > 1_500_000_000 {
            ticketExpiry = Date(timeIntervalSince1970: secs)
        } else {
            ticketExpiry = nil
        }
    }

    // MARK: - 轮询生命周期

    func start() {
        guard timer == nil else { return }
        decodeTicketExpiry()
        polling = true
        poll()
        timer = Timer.scheduledTimer(withTimeInterval: Self.pollIntervalSec, repeats: true) { [weak self] _ in
            self?.poll()
        }
        log("哈啰云轮询已启动（每 \(Int(Self.pollIntervalSec))s 一次）")
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        polling = false
        keepalive.stop()
        log("哈啰云轮询已停止")
    }

    func poll() {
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
        if let code = json["code"] as? Int, code == 103 {
            throw CloudError.credentialExpired
        }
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
            let pct = (b["hidedBatteryLife"] as? Int)
                ?? (b["hidedBatteryLife"] as? NSNumber)?.intValue
                ?? (b["batteryLife"] as? Int)
                ?? (b["batteryLife"] as? NSNumber)?.intValue ?? 0
            var report: Date?
            if let rt = (b["reportTime"] as? NSNumber)?.doubleValue {
                let secs = rt > 1e11 ? rt / 1000 : rt
                report = Date(timeIntervalSince1970: secs)
            }
            latest = HellobikeCloudReading(percent: pct, reportTime: report,
                                           observedAt: Date(), batteryNo: batteryNo)
            lastError = nil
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

/// 静音音频保活：锁屏期间维持 App 进程不挂起，HTTP 轮询才能继续跑。
/// 播放一段振幅≈0 的 16bit WAV 循环，听不见、系统认定为活跃音频播放。
final class SilentAudioKeepalive {
    private var player: AVAudioPlayer?
    private(set) var running = false

    func start() {
        guard player == nil else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, options: [.mixWithOthers])
            try session.setActive(true)
            let p = try AVAudioPlayer(data: Self.silentWavData(durationSec: 2))
            p.numberOfLoops = -1
            p.volume = 0.01
            p.prepareToPlay()
            p.play()
            player = p
            running = true
            NotificationCenter.default.addObserver(self, selector: #selector(handleInterruption),
                                                   name: AVAudioSession.interruptionNotification,
                                                   object: nil)
        } catch {
            running = false
        }
    }

    func stop() {
        guard player != nil else { return }
        player?.stop()
        player = nil
        running = false
        NotificationCenter.default.removeObserver(self, name: AVAudioSession.interruptionNotification, object: nil)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    @objc private func handleInterruption(_ note: Notification) {
        guard let info = note.userInfo,
              let typeRaw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              AVAudioSession.InterruptionType(rawValue: typeRaw) == .ended else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        player?.play()
    }

    /// 生成 2 秒极低振幅 16bit 单声道 WAV（听不见但合法）
    private static func silentWavData(durationSec: Double) -> Data {
        let sampleRate: Int = 22050
        let frames = Int(Double(sampleRate) * durationSec)
        var pcm = Data(capacity: frames * 2)
        for i in 0..<frames {
            // 振幅 1/32767，交替 0/1 产生直流近零波形，人耳不可感知
            let v: Int16 = (i % 2 == 0) ? 1 : 0
            withUnsafeBytes(of: v.littleEndian) { pcm.append(contentsOf: $0) }
        }
        var d = Data()
        func append(_ s: String) { d.append(contentsOf: s.utf8) }
        func appendU32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func appendU16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        append("RIFF")
        appendU32(UInt32(36 + pcm.count))
        append("WAVE")
        append("fmt ")
        appendU32(16)
        appendU16(1)          // PCM
        appendU16(1)          // mono
        appendU32(UInt32(sampleRate))
        appendU32(UInt32(sampleRate * 2))
        appendU16(2)          // block align
        appendU16(16)         // bits
        append("data")
        appendU32(UInt32(pcm.count))
        d.append(pcm)
        return d
    }
}
