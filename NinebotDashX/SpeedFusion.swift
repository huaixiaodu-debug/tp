import CoreLocation
import CoreMotion
import Foundation

/// GPS + 50Hz IMU speed fusion with simple latency compensation.
/// BLE vehicle speed always wins when fresh; this is the fallback chain.
final class SpeedFusionEngine: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var speedKph: Double = 0
    @Published private(set) var longitudinalG: Double = 0
    @Published private(set) var leanAngleDeg: Double = 0
    @Published private(set) var headingDegrees: Double = 0
    @Published private(set) var hasGPSFix = false
    @Published private(set) var locationReady = false

    var onLog: ((String) -> Void)?

    private let locationManager = CLLocationManager()
    private let motionManager = CMMotionManager()
    private var rawGPSSpeedKph: Double = 0
    private var lastGPSAt: Date?
    private var forwardAccel: Double = 0 // m/s² gravity-compensated, device-forward
    private var fusionTimer: Timer?
    private var running = false
    /// IMU-integrated speed offset, resynced to GPS continuously.
    private var imuSpeedKph: Double = 0
    private var lastIMUAt: TimeInterval = 0

    override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locationManager.activityType = .otherNavigation
        locationManager.distanceFilter = kCLDistanceFilterNone
    }

    func start() {
        guard !running else { return }
        running = true
        switch locationManager.authorizationStatus {
        case .notDetermined: locationManager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            locationReady = true
            locationManager.startUpdatingLocation()
            locationManager.startUpdatingHeading()
        default:
            onLog?("未获得定位权限，请在系统设置中开启位置权限以读取 GPS 速度")
        }
        if motionManager.isDeviceMotionAvailable {
            motionManager.deviceMotionUpdateInterval = 1.0 / 50.0
            motionManager.startDeviceMotionUpdates(using: .xArbitraryZVertical)
        } else {
            onLog?("设备不支持 CoreMotion 惯导，将退化为纯 GPS 测速")
        }
        let timer = Timer(timeInterval: 0.02, repeats: true) { [weak self] _ in self?.tick() }
        fusionTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func stop() {
        running = false
        fusionTimer?.invalidate(); fusionTimer = nil
        locationManager.stopUpdatingLocation()
        locationManager.stopUpdatingHeading()
        motionManager.stopDeviceMotionUpdates()
    }

    /// Call when streaming to keep location alive in background (requires background mode).
    func setBackgroundLocationEnabled(_ enabled: Bool) {
        if #available(iOS 9.0, *) {
            locationManager.allowsBackgroundLocationUpdates = enabled
        }
        locationManager.pausesLocationUpdatesAutomatically = !enabled
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            locationReady = true
            if running {
                locationManager.startUpdatingLocation()
                locationManager.startUpdatingHeading()
            }
            onLog?("GPS 定位权限已就绪（车载高敏模式 + 50Hz 惯导融合）")
        case .denied, .restricted:
            onLog?("未获得定位权限，请在系统设置中开启位置权限以读取 GPS 速度")
        default: break
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last, latest.horizontalAccuracy >= 0, latest.horizontalAccuracy < 40 else { return }
        hasGPSFix = true
        let speed = max(0, latest.speed) * 3.6 // m/s -> km/h; negative = invalid
        rawGPSSpeedKph = speed
        lastGPSAt = latest.timestamp
    }

    func locationManager(_ manager: CLLocationManager, didUpdateHeading heading: CLHeading) {
        if heading.headingAccuracy >= 0 { headingDegrees = heading.trueHeading }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        hasGPSFix = false
    }

    private func tick() {
        guard running else { return }
        var gpsFresh = false
        if let lastGPSAt { gpsFresh = Date().timeIntervalSince(lastGPSAt) < 2.5 }

        if let motion = motionManager.deviceMotion {
            let now = motion.timestamp
            let dt = min(0.1, max(0.0005, now - lastIMUAt))
            lastIMUAt = now
            // forward accel: project user acceleration onto gravity-corrected forward axis.
            // xArbitraryZVertical: z vertical, x/y horizontal but arbitrary heading.
            let ux = motion.userAcceleration.x, uy = motion.userAcceleration.y
            let horizontal = (ux * ux + uy * uy).squareRoot()
            // sign: use direction of travel estimate; simple heuristic — assume accel forward unless braking peak
            forwardAccel = horizontal * (ux + uy >= 0 ? 1 : -1)
            longitudinalG = forwardAccel / 9.81
            // integrate IMU speed, anchored to GPS
            imuSpeedKph = max(0, imuSpeedKph + forwardAccel * dt * 3.6)
            if gpsFresh {
                // complementary filter: pull IMU estimate toward GPS
                imuSpeedKph += (rawGPSSpeedKph - imuSpeedKph) * min(1, dt * 2.0)
            }
            // lean estimate from gravity in device x-plane
            let gx = motion.gravity.x
            leanAngleDeg = atan2(gx, motion.gravity.z) * 180 / .pi
        }

        let fused: Double
        if gpsFresh {
            // GPS anchor with light IMU smoothing
            fused = 0.7 * rawGPSSpeedKph + 0.3 * imuSpeedKph
        } else {
            fused = imuSpeedKph
        }
        // deadband
        speedKph = fused < 0.8 && (motionManager.deviceMotion == nil || !gpsFresh) ? 0 : max(0, fused)
        if !gpsFresh && motionManager.deviceMotion == nil { speedKph = rawGPSSpeedKph }
    }
}

/// Simulated ride for preview/demo.
final class DemoRideSimulator {
    private(set) var active = false
    private var startedAt: TimeInterval = 0
    private var distanceKm: Double = 0

    func setActive(_ value: Bool) {
        if value && !active { startedAt = ProcessInfo.processInfo.systemUptime; distanceKm = 0 }
        active = value
    }

    func snapshot(into s: inout TelemetrySnapshot) {
        guard active else { return }
        let t = ProcessInfo.processInfo.systemUptime - startedAt
        // cycle: accelerate 0-85, cruise, brake, repeat over 40s
        let phase = t.truncatingRemainder(dividingBy: 40)
        let speed: Double
        switch phase {
        case 0..<10: speed = 85 * (phase / 10)
        case 10..<22: speed = 85 - 15 * sin((phase - 10) / 12 * .pi * 2)
        case 22..<30: speed = max(0, 70 * (1 - (phase - 22) / 8))
        default: speed = 0
        }
        let dt = 1.0 / 15.0
        distanceKm += speed / 3600 * dt
        s.speedKph = speed
        s.tripDistanceKm = distanceKm
        s.maxSpeedKph = max(s.maxSpeedKph, speed)
        s.vehiclePowerWatts = phase < 10 ? 3800 * (1 - phase / 12) : (phase >= 22 && phase < 30 ? -900 : 300)
        s.longitudinalG = phase < 10 ? 0.4 : (phase >= 22 && phase < 30 ? -0.5 : 0)
        s.batteryPercent = max(5, 88 - Int(t / 60))
        s.batteryVoltage = 71.2 - speed * 0.02
        s.batteryCurrentAmps = (s.vehiclePowerWatts ?? 0) / max(50, s.batteryVoltage ?? 72)
        s.batterySource = .antBMS
        s.batteryTempMax = 31
        s.batteryCellDeltaV = 0.012
        s.isSimulated = true
        s.hasGPSFix = true
    }
}
