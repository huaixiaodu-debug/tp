import Combine
import CoreVideo
import Foundation
import UIKit

/// Central orchestrator: sensors -> telemetry snapshot -> render -> stream/encode,
/// plus BLE connections (Ninebot vehicle, ANT BMS, Xiaoha broadcast).
@MainActor
final class DashboardController: ObservableObject {
    // MARK: published UI state
    @Published var snapshot = TelemetrySnapshot()
    @Published var theme: DashboardTheme = .sport {
        didSet { UserDefaults.standard.set(theme.rawValue, forKey: "dashboard.theme") }
    }
    @Published var streaming = false
    @Published var streamStatus = "未推流"
    @Published var previewImage: UIImage?
    @Published var demoMode = false
    @Published var dashboardIP = "192.168.1.1" {
        didSet { UserDefaults.standard.set(dashboardIP, forKey: "dashboard.ip") }
    }
    @Published var fpsSelection = 15
    @Published var useBLEPriority = true

    // vehicle connection (carwithin logic)
    let vehicle = NinebotVehicleConnection()
    // ANT BMS
    let bmsClient = ANTBMSClient()
    @Published var antBMSEnabled = false {
        didSet {
            UserDefaults.standard.set(antBMSEnabled, forKey: "antBMSEnabled")
            if antBMSEnabled { bmsClient.start() } else { bmsClient.stop() }
        }
    }
    @Published var bmsCardConfiguration = ANTBMSCardConfiguration()

    // xiaoha
    let xiaoha = XiaohaScanner()
    @Published var xiaohaEnabled = false {
        didSet {
            UserDefaults.standard.set(xiaohaEnabled, forKey: "xiaohaEnabled")
            if xiaohaEnabled { xiaoha.start() } else { xiaoha.stop() }
        }
    }
    @Published var latestXiaoha: XiaohaBatteryReading?

    // 哈啰换电云端电量（锁屏同步通道）
    let hellobike = HellobikeCloudClient()
    @Published var hellobikeEnabled = false {
        didSet {
            UserDefaults.standard.set(hellobikeEnabled, forKey: "hellobikeEnabled")
            if hellobikeEnabled { hellobike.start() } else { hellobike.stop() }
        }
    }
    @Published var hellobikeKeepalive = false {
        didSet {
            UserDefaults.standard.set(hellobikeKeepalive, forKey: "hellobikeKeepalive")
            if hellobikeKeepalive, hellobikeEnabled { hellobike.keepalive.start() }
            else { hellobike.keepalive.stop() }
        }
    }

    let logStore = DiagnosticLogStore()

    private let fusion = SpeedFusionEngine()
    private let demo = DemoRideSimulator()
    private let renderer = DashboardRenderer()
    private let streamer = NinebotStreamer()
    private let bmsOverlay = BMSOverlayPresenter()
    private var renderTimer: Timer?
    private var trip = TripStats()
    private var cancellables = Set<AnyCancellable>()
    private var lastSpeedUpdateAt: TimeInterval = 0
    private var lastSnapshotTime = Date()
    private var distanceAccumulator: Double = 0
    private var navigationRequested = false

    init() {
        theme = DashboardTheme(rawValue: UserDefaults.standard.string(forKey: "dashboard.theme") ?? "") ?? .sport
        dashboardIP = UserDefaults.standard.string(forKey: "dashboard.ip") ?? "192.168.1.1"
        antBMSEnabled = UserDefaults.standard.bool(forKey: "antBMSEnabled")
        xiaohaEnabled = UserDefaults.standard.bool(forKey: "xiaohaEnabled")
        hellobikeEnabled = UserDefaults.standard.bool(forKey: "hellobikeEnabled")
        hellobikeKeepalive = UserDefaults.standard.bool(forKey: "hellobikeKeepalive")
        bmsCardConfiguration = ANTBMSCardConfiguration(
            savedFields: UserDefaults.standard.stringArray(forKey: "antBMSCardFields"),
            sizeRawValue: UserDefaults.standard.object(forKey: "antBMSCardSize") as? Int,
            positionRawValue: UserDefaults.standard.object(forKey: "antBMSPosition") as? Int,
            backgroundRawValue: UserDefaults.standard.object(forKey: "antBMSCardBackground") as? Int)
        wireCallbacks()
    }

    private func wireCallbacks() {
        fusion.onLog = { [weak self] in self?.logStore.log($0) }
        streamer.onLog = { [weak self] in self?.logStore.log($0) }
        streamer.onStateChange = { [weak self] state in
            guard let self else { return }
            Task { @MainActor in
                switch state {
                case .idle: self.streamStatus = "未推流"
                case .waitingReply: self.streamStatus = "等待九号仪表回应…"
                case .streaming: self.streamStatus = "仪表已回应 · 正在推流"
                case .failed(let msg): self.streamStatus = msg
                }
                self.objectWillChange.send()
            }
        }
        streamer.onDashboardFeedback = { [weak self] in self?.logStore.log($0) }
        vehicle.onLog = { [weak self] in self?.logStore.log($0) }
        bmsClient.onLog = { [weak self] in self?.logStore.log("BMS：" + $0) }
        bmsClient.onChange = { [weak self] in self?.objectWillChange.send() }
        xiaoha.onReading = { [weak self] reading in
            Task { @MainActor in self?.latestXiaoha = reading }
        }
        xiaoha.onLog = { [weak self] in self?.logStore.log("小哈：" + $0) }
        hellobike.onLog = { [weak self] in self?.logStore.log("哈啰云：" + $0) }
    }

    // MARK: lifecycle

    func start() {
        fusion.start()
        fusion.setBackgroundLocationEnabled(false)
        if antBMSEnabled { bmsClient.start() }
        if xiaohaEnabled { xiaoha.start() }
        if hellobikeEnabled { hellobike.start() }
        if hellobikeKeepalive, hellobikeEnabled { hellobike.keepalive.start() }
        let timer = Timer(timeInterval: 1.0 / 15.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        renderTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func stop() {
        renderTimer?.invalidate(); renderTimer = nil
        fusion.stop()
        stopStreaming()
    }

    // MARK: streaming control — carwithin-style: BLE first, navi on, then stream

    func startStreaming() {
        guard !streaming else { return }
        streaming = true
        fusion.setBackgroundLocationEnabled(true)
        // If a vehicle is paired, run the carwithin flow: connect BLE, authenticate,
        // send navi-on (0x71). The dashboard then wakes its Wi-Fi projection.
        if vehicle.garage.selected != nil {
            navigationRequested = true
            vehicle.startProjection()
            logStore.log("已通过 BLE 请求仪表开启导航投屏（免九号出行）")
        } else {
            logStore.log("未配对车辆：假定仪表已通过九号出行开启投屏")
            beginUDPStream()
        }
    }

    func stopStreaming() {
        guard streaming else { return }
        streaming = false
        fusion.setBackgroundLocationEnabled(false)
        if navigationRequested {
            navigationRequested = false
            vehicle.stopProjection()
        }
        streamer.stop()
    }

    /// Called from tick: watch vehicle phase and begin UDP streaming once navigation is active.
    private func watchVehicleNavigation() {
        guard streaming, navigationRequested else { return }
        if vehicle.phase == .active, streamer.state == .idle {
            beginUDPStream()
        }
    }

    private func beginUDPStream() {
        guard streamer.state == .idle || streamer.state.isFailure else { return }
        streamer.config.dashboardIP = dashboardIP
        streamer.config.fps = fpsSelection
        streamer.start()
    }

    func toggleDemo() {
        demoMode.toggle()
        demo.setActive(demoMode)
        logStore.log(demoMode ? "已进入模拟骑行模式" : "已退出模拟骑行模式")
    }

    func resetTrip() {
        trip.reset()
        snapshot.maxSpeedKph = 0
        snapshot.peakPowerWatts = 0
        snapshot.peakRegenWatts = 0
        logStore.log("已重置行程里程、极速与功率峰值统计")
    }

    // MARK: main render tick (~15 Hz)

    private func tick() {
        var s = TelemetrySnapshot()
        let now = Date()
        let dt = min(1.0, now.timeIntervalSince(lastSnapshotTime))
        lastSnapshotTime = now

        // speed chain: BLE vehicle speed is not implemented in this build (V3 registers);
        // fusion (GPS+IMU) is the source. Demo overrides everything.
        s.speedKph = fusion.speedKph
        s.longitudinalG = fusion.longitudinalG
        s.leanAngleDeg = fusion.leanAngleDeg
        s.headingDegrees = fusion.headingDegrees
        s.hasGPSFix = fusion.hasGPSFix

        // power/battery chain priority: ANT BMS > xiaoha broadcast > none
        let antReading = bmsClient.freshReading
        if antBMSEnabled, let reading = antReading {
            s.batteryPercent = reading.stateOfCharge
            s.batteryVoltage = reading.voltage
            s.batteryCurrentAmps = reading.current
            s.batteryTempMax = reading.maximumTemperature
            s.batteryCellDeltaV = reading.cellDelta
            s.vehiclePowerWatts = Double(reading.power)
            s.batterySource = .antBMS
            s.antBMSConnected = true
        } else if xiaohaEnabled, let x = latestXiaoha, Date().timeIntervalSince(x.observedAt) < 30 {
            s.batteryPercent = x.percent
            s.batterySource = .xiaoha
            // power falls back to ANT-less estimate: unknown
        } else if hellobikeEnabled, let h = hellobike.latest,
                  Date().timeIntervalSince(h.observedAt) < HellobikeCloudClient.freshnessSec {
            s.batteryPercent = h.percent
            s.batterySource = .hellobikeCloud
            s.hellobikeReportTime = h.reportTime
        } else {
            s.batteryPercent = nil
            s.batterySource = .none
        }

        // trip accumulation
        if trip.startDate == nil, s.speedKph > 2 { trip.startDate = now }
        distanceAccumulator += s.speedKph / 3600 * dt
        s.tripDistanceKm = trip.distanceKm + distanceAccumulator
        trip.maxSpeedKph = max(trip.maxSpeedKph, s.speedKph)
        s.maxSpeedKph = trip.maxSpeedKph
        s.tripDurationSec = trip.durationSec
        if let watts = s.vehiclePowerWatts {
            trip.peakPowerWatts = max(trip.peakPowerWatts, watts)
            trip.peakRegenWatts = min(trip.peakRegenWatts, watts)
        }
        s.peakPowerWatts = trip.peakPowerWatts
        s.peakRegenWatts = abs(trip.peakRegenWatts)

        s.bleConnected = vehicle.phase == .active
        s.dashboardConnected = streamer.state == .streaming
        s.timestamp = now

        if demoMode { demo.snapshot(into: &s) }
        snapshot = s

        watchVehicleNavigation()

        // render for stream when active; always render lightweight preview at ~5 Hz
        if streaming, let buffer = renderer.makePixelBuffer() {
            if renderer.render(snapshot: s, theme: theme, into: buffer) {
                let ms = UInt32(ProcessInfo.processInfo.systemUptime * 1000)
                streamer.submitFrame(buffer, timestampMs: ms)
            }
        }
        // phone preview at reduced cadence
        if Int(ProcessInfo.processInfo.systemUptime * 5) != Int((ProcessInfo.processInfo.systemUptime - 1.0/15.0) * 5) {
            previewImage = renderer.renderPreviewImage(snapshot: s, theme: theme)
        }
    }

    func renderPreviewNow() {
        previewImage = renderer.renderPreviewImage(snapshot: snapshot, theme: theme)
    }
}

extension NinebotStreamer.State {
    var isFailure: Bool {
        if case .failed = self { return true }
        return false
    }
}
