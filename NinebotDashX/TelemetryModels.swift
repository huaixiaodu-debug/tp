import Foundation

/// One immutable frame of everything the dashboard draws.
struct TelemetrySnapshot {
    var speedKph: Double = 0
    var maxSpeedKph: Double = 0
    var avgSpeedKph: Double = 0
    var tripDistanceKm: Double = 0
    var tripDurationSec: Double = 0
    var headingDegrees: Double = 0
    var longitudinalG: Double = 0
    var leanAngleDeg: Double = 0
    var hasGPSFix: Bool = false

    /// Signed motor watts: positive discharge, negative regen. nil = unknown.
    var vehiclePowerWatts: Double? = nil
    var peakPowerWatts: Double = 0
    var peakRegenWatts: Double = 0

    /// 0-100, nil = no source
    var batteryPercent: Int? = nil
    var batteryVoltage: Double? = nil
    var batteryCurrentAmps: Double? = nil
    var batteryTempMax: Double? = nil
    var batteryCellDeltaV: Double? = nil
    var batterySource: BatterySource = .none
    var vehicleRangeKm: Double? = nil

    var bleConnected: Bool = false
    var antBMSConnected: Bool = false
    var dashboardConnected: Bool = false
    var isSimulated: Bool = false
    var hellobikeReportTime: Date? = nil
    var timestamp: Date = Date()

    enum BatterySource: String {
        case none, antBMS, xiaoha, vehicleBLE, voltageEstimate, hellobikeCloud
    }
}

/// GPS/IMU speed + BLE fusion output is written here by the controller,
/// read at render time. Value semantics keep the render loop simple.
struct TripStats {
    var maxSpeedKph: Double = 0
    var distanceKm: Double = 0
    var startDate: Date?
    var peakPowerWatts: Double = 0
    var peakRegenWatts: Double = 0

    var durationSec: Double {
        guard let startDate else { return 0 }
        return max(0, Date().timeIntervalSince(startDate))
    }

    mutating func reset() {
        self = TripStats()
    }
}
