import CoreGraphics
import Foundation
import UIKit

enum DashboardTheme: String, CaseIterable, Identifiable {
    case sport, hyperdrive, daylight, trackpro
    var id: String { rawValue }
    var title: String {
        switch self {
        case .sport: "运动仪表"
        case .hyperdrive: "超维引擎"
        case .daylight: "极简高亮"
        case .trackpro: "赛道遥测"
        }
    }
}

/// Shared helpers for power arcs, battery capsule, and BMS overlay text.
enum ThemeCommon {
    static let cyan = UIColor(red: 0.13, green: 0.83, blue: 0.93, alpha: 1)
    static let amber = UIColor(red: 1.0, green: 0.62, blue: 0.04, alpha: 1)
    static let orange = UIColor(red: 1.0, green: 0.35, blue: 0.1, alpha: 1)
    static let redline = UIColor(red: 1.0, green: 0.15, blue: 0.3, alpha: 1)
    static let pink = UIColor(red: 1.0, green: 0.2, blue: 0.65, alpha: 1)
    static let green = UIColor(red: 0.2, green: 0.9, blue: 0.45, alpha: 1)

    static func powerColor(fraction: Double) -> UIColor {
        switch fraction {
        case ..<0.35: return cyan
        case ..<0.6: return amber
        case ..<0.8: return orange
        case ..<0.95: return redline
        default: return pink
        }
    }

    /// Bottom-left battery capsule shared by dark themes; ANT data gets richer text.
    static func batteryLine(_ s: TelemetrySnapshot) -> (main: String, sub: String?) {
        guard let pct = s.batteryPercent else { return ("--", nil) }
        var main = "\(pct)%"
        if let v = s.batteryVoltage { main += String(format: "  %.1fV", v) }
        var sub: String?
        switch s.batterySource {
        case .antBMS:
            var parts: [String] = ["ANT"]
            if let c = s.batteryCurrentAmps { parts.append(String(format: "%+.1fA", c)) }
            if let t = s.batteryTempMax { parts.append(String(format: "%.0f°C", t)) }
            if let d = s.batteryCellDeltaV { parts.append(String(format: "Δ%.0fmV", d * 1000)) }
            sub = parts.joined(separator: " ")
        case .xiaoha: sub = "小哈"
        case .hellobikeCloud:
            var parts: [String] = ["哈啰云"]
            if let r = s.hellobikeReportTime {
                let df = DateFormatter()
                df.dateFormat = "HH:mm"
                parts.append("上报 " + df.string(from: r))
            }
            sub = parts.joined(separator: " ")
        case .vehicleBLE:
            if let r = s.vehicleRangeKm { sub = String(format: "续航 %.0fkm", r) }
        case .voltageEstimate: sub = "估算"
        case .none: break
        }
        return (main, sub)
    }

    static func batteryColor(pct: Int?) -> UIColor {
        guard let pct else { return .darkGray }
        if pct > 50 { return green }
        if pct > 20 { return amber }
        return redline
    }

    static func formatPower(_ watts: Double?) -> String {
        guard let watts else { return "--" }
        let absW = abs(watts)
        if absW >= 1000 { return String(format: "%+.1fkW", watts / 1000) }
        return String(format: "%+.0fW", watts)
    }
}

protocol ThemeRenderer {
    func draw(canvas: DashCanvas, s: TelemetrySnapshot, powerFX: PowerFXState)
}

/// Power bar animation state: fast attack, slow decay, peak hold.
final class PowerFXState {
    private(set) var smoothedFraction: Double = 0
    private var peakFraction: Double = 0
    private var peakUntil: TimeInterval = 0
    private var lastUptime: TimeInterval?
    /// Full-scale reference for the power bar, watts.
    var referenceWatts: Double = 6000

    func update(watts: Double?, uptime: TimeInterval) -> Double {
        defer { lastUptime = uptime }
        let dt = min(0.2, max(0.001, uptime - (lastUptime ?? uptime - 0.016)))
        let target = min(1.5, max(-0.6, (watts ?? 0) / referenceWatts))
        // asymmetric smoothing: fast rise, gentle release
        let rate = target > smoothedFraction ? 9.0 : 3.2
        smoothedFraction += (target - smoothedFraction) * min(1, rate * dt)
        if smoothedFraction > peakFraction || uptime >= peakUntil {
            peakFraction = smoothedFraction
            peakUntil = uptime + 1.2
        } else {
            peakFraction = max(smoothedFraction, peakFraction - dt * 0.25)
        }
        return smoothedFraction
    }

    var peak: Double { peakFraction }
}

// MARK: - Sport (BMW-like) theme

struct SportTheme: ThemeRenderer {
    func draw(canvas c: DashCanvas, s: TelemetrySnapshot, powerFX: PowerFXState) {
        let W = c.size.width, H = c.size.height
        c.fill(CGRect(x: 0, y: 0, width: W, height: H), color: UIColor(white: 0.03, alpha: 1))

        let frac = powerFX.update(watts: s.vehiclePowerWatts, uptime: ProcessInfo.processInfo.systemUptime)
        let center = CGPoint(x: W * 0.5, y: H * 0.62)
        let radius = H * 0.52
        let maxScale: Double = 120

        // outer tick ring 0..maxScale over 240 degrees (-210..30 like a BMW dial)
        let startDeg: CGFloat = 150, sweep: CGFloat = 240
        let fracSpeed = min(1, s.speedKph / maxScale)

        // background arc
        c.arc(center: center, radius: radius, startDeg: startDeg, endDeg: startDeg + sweep,
              color: UIColor(white: 0.16, alpha: 1), width: 14)
        // speed arc colored by zone
        let zoneColor: UIColor = fracSpeed < 0.6 ? ThemeCommon.cyan : fracSpeed < 0.85 ? ThemeCommon.amber : ThemeCommon.redline
        c.arc(center: center, radius: radius, startDeg: startDeg, endDeg: startDeg + sweep * CGFloat(fracSpeed),
              color: zoneColor, width: 14, cap: .round)

        // ticks
        for kmh in stride(from: 0, through: Int(maxScale), by: 10) {
            let angle = (startDeg + sweep * CGFloat(kmh) / CGFloat(maxScale) - 90) * .pi / 180
            let big = kmh % 20 == 0
            let r1 = radius - (big ? 26 : 18), r2 = radius - 8
            let p1 = CGPoint(x: center.x + cos(angle) * r1, y: center.y + sin(angle) * r1)
            let p2 = CGPoint(x: center.x + cos(angle) * r2, y: center.y + sin(angle) * r2)
            let path = CGMutablePath()
            path.move(to: p1); path.addLine(to: p2)
            c.strokePath(path, color: UIColor(white: big ? 0.75 : 0.4, alpha: 1), width: big ? 3 : 1.5)
            if big {
                let lr = radius - 44
                let lp = CGPoint(x: center.x + cos(angle) * lr, y: center.y + sin(angle) * lr)
                c.centeredText("\(kmh)", centerX: lp.x, y: lp.y - 10,
                               font: DashCanvas.monoFont(17, weight: .medium), color: UIColor(white: 0.65, alpha: 1))
            }
        }

        // big italic speed
        let speedText = String(format: "%.0f", s.speedKph)
        let speedFont = DashCanvas.italicFont(150)
        let speedColor = zoneColor
        c.centeredText(speedText, centerX: center.x, y: center.y - 120, font: speedFont,
                       color: speedColor, shadow: speedColor.withAlphaComponent(0.7))
        c.centeredText("km/h", centerX: center.x, y: center.y + 28,
                       font: DashCanvas.monoFont(22), color: UIColor(white: 0.55, alpha: 1))

        // power bar bottom, full width
        let barRect = CGRect(x: 40, y: H - 58, width: W - 80, height: 16)
        c.roundedRect(barRect, radius: 8, fill: UIColor(white: 0.12, alpha: 1))
        let midX = barRect.midX
        if frac > 0.004 { // discharge: right half
            let w = (barRect.width / 2) * CGFloat(min(1, frac))
            c.roundedRect(CGRect(x: midX, y: barRect.minY, width: w, height: barRect.height),
                          radius: 8, fill: ThemeCommon.powerColor(fraction: frac))
        } else if frac < -0.004 { // regen: left half, green
            let w = (barRect.width / 2) * CGFloat(min(1, -frac / 0.6))
            c.roundedRect(CGRect(x: midX - w, y: barRect.minY, width: w, height: barRect.height),
                          radius: 8, fill: ThemeCommon.green)
        }
        c.centeredText(ThemeCommon.formatPower(s.vehiclePowerWatts), centerX: W / 2, y: H - 38,
                       font: DashCanvas.monoFont(20), color: UIColor(white: 0.8, alpha: 1))

        // battery capsule bottom-left
        let (main, sub) = ThemeCommon.batteryLine(s)
        let capsule = CGRect(x: 18, y: H - 92, width: 190, height: 54)
        c.roundedRect(capsule, radius: 14, fill: UIColor(white: 0.1, alpha: 0.9))
        c.text(main, at: CGPoint(x: capsule.minX + 14, y: capsule.minY + 6),
               font: DashCanvas.monoFont(24, weight: .bold), color: ThemeCommon.batteryColor(pct: s.batteryPercent))
        if let sub {
            c.text(sub, at: CGPoint(x: capsule.minX + 14, y: capsule.minY + 32),
                   font: DashCanvas.monoFont(13, weight: .medium), color: UIColor(white: 0.55, alpha: 1))
        }

        // trip info bottom-right
        let trip = String(format: "TRIP %.1f km  极速 %.0f", s.tripDistanceKm, s.maxSpeedKph)
        let attrs: [NSAttributedString.Key: Any] = [.font: DashCanvas.monoFont(15, weight: .medium)]
        let tw = (trip as NSString).size(withAttributes: attrs).width
        c.text(trip, at: CGPoint(x: W - tw - 24, y: H - 84), font: DashCanvas.monoFont(15, weight: .medium),
               color: UIColor(white: 0.6, alpha: 1))
    }
}

// MARK: - Hyperdrive theme

struct HyperdriveTheme: ThemeRenderer {
    func draw(canvas c: DashCanvas, s: TelemetrySnapshot, powerFX: PowerFXState) {
        let W = c.size.width, H = c.size.height
        c.fill(CGRect(x: 0, y: 0, width: W, height: H), color: UIColor(red: 0.02, green: 0.02, blue: 0.08, alpha: 1))

        let frac = powerFX.update(watts: s.vehiclePowerWatts, uptime: ProcessInfo.processInfo.systemUptime)
        let center = CGPoint(x: W / 2, y: H / 2 + 10)
        let t = ProcessInfo.processInfo.systemUptime

        // star streaks background
        for i in 0..<36 {
            let seed = Double(i) * 0.6180339887
            let angle = seed * .pi * 2
            let speedFactor = 0.3 + fracSpeed(s) * 2.2
            let phase = (t * speedFactor + seed * 7).truncatingRemainder(dividingBy: 1)
            let r1 = 60 + phase * (H * 0.9)
            let len = 8 + phase * 40 * (0.4 + fracSpeed(s) * 2)
            let x1 = center.x + cos(angle) * r1, y1 = center.y + sin(angle) * r1 * 0.55
            let x2 = center.x + cos(angle) * (r1 + len), y2 = center.y + sin(angle) * (r1 + len) * 0.55
            let path = CGMutablePath(); path.move(to: CGPoint(x: x1, y: y1)); path.addLine(to: CGPoint(x: x2, y: y2))
            c.strokePath(path, color: ThemeCommon.cyan.withAlphaComponent(CGFloat(0.05 + phase * 0.25)), width: 1.5)
        }

        func fracSpeed(_ s: TelemetrySnapshot) -> Double { min(1, s.speedKph / 120) }

        // 60-segment neon ring
        let segments = 60
        let lit = Int(round(fracSpeed(s) * Double(segments)))
        let radius = H * 0.4
        for i in 0..<segments {
            let a0 = CGFloat(i) / CGFloat(segments) * 360 - 90
            let gap: CGFloat = 360 / CGFloat(segments)
            let color: UIColor = i < lit
                ? ThemeCommon.powerColor(fraction: Double(i) / Double(segments))
                : UIColor(white: 0.15, alpha: 1)
            c.arc(center: center, radius: radius, startDeg: a0 + 92, endDeg: a0 + 92 + gap * 0.72,
                  color: color, width: 10)
        }
        // turbine ring rotating with mileage
        let rotation = (s.tripDistanceKm * 40).truncatingRemainder(dividingBy: 360)
        for i in 0..<8 {
            let a = rotation + CGFloat(i) * 45
            let rad = (a - 90) * .pi / 180
            let p1 = CGPoint(x: center.x + cos(rad) * (radius + 22), y: center.y + sin(rad) * (radius + 22))
            let p2 = CGPoint(x: center.x + cos(rad) * (radius + 34), y: center.y + sin(rad) * (radius + 34))
            let path = CGMutablePath(); path.move(to: p1); path.addLine(to: p2)
            c.strokePath(path, color: ThemeCommon.cyan.withAlphaComponent(0.5), width: 3)
        }

        // center reactor core speed
        c.centeredText(String(format: "%.0f", s.speedKph), centerX: center.x, y: center.y - 66,
                       font: DashCanvas.monoFont(110, weight: .bold), color: .white,
                       shadow: ThemeCommon.cyan.withAlphaComponent(0.8))
        c.centeredText("km/h", centerX: center.x, y: center.y + 50, font: DashCanvas.monoFont(20),
                       color: ThemeCommon.cyan.withAlphaComponent(0.8))

        // power readout under center
        c.centeredText(ThemeCommon.formatPower(s.vehiclePowerWatts), centerX: center.x, y: center.y + 86,
                       font: DashCanvas.monoFont(24, weight: .bold),
                       color: ThemeCommon.powerColor(fraction: max(0, frac)))

        // battery bottom-left
        let (main, sub) = ThemeCommon.batteryLine(s)
        c.text(main, at: CGPoint(x: 24, y: H - 78), font: DashCanvas.monoFont(30, weight: .bold),
               color: ThemeCommon.batteryColor(pct: s.batteryPercent))
        if let sub {
            c.text(sub, at: CGPoint(x: 24, y: H - 44), font: DashCanvas.monoFont(14, weight: .medium),
                   color: UIColor(white: 0.6, alpha: 1))
        }

        // trip bottom-right
        let trip = String(format: "%.1f km", s.tripDistanceKm)
        let attrs: [NSAttributedString.Key: Any] = [.font: DashCanvas.monoFont(24, weight: .bold)]
        let tw = (trip as NSString).size(withAttributes: attrs).width
        c.text(trip, at: CGPoint(x: W - tw - 24, y: H - 72), font: DashCanvas.monoFont(24, weight: .bold),
               color: UIColor(white: 0.8, alpha: 1))
    }
}

// MARK: - Daylight theme

struct DaylightTheme: ThemeRenderer {
    func draw(canvas c: DashCanvas, s: TelemetrySnapshot, powerFX: PowerFXState) {
        let W = c.size.width, H = c.size.height
        c.fill(CGRect(x: 0, y: 0, width: W, height: H), color: .white)
        _ = powerFX.update(watts: s.vehiclePowerWatts, uptime: ProcessInfo.processInfo.systemUptime)

        let black = UIColor(white: 0.05, alpha: 1)
        c.centeredText(String(format: "%.0f", s.speedKph), centerX: W / 2, y: H / 2 - 120,
                       font: DashCanvas.monoFont(190, weight: .heavy), color: black)
        c.centeredText("km/h", centerX: W / 2, y: H / 2 + 80, font: DashCanvas.monoFont(30, weight: .bold),
                       color: UIColor(white: 0.35, alpha: 1))

        // power strip
        if let watts = s.vehiclePowerWatts {
            let frac = min(1, abs(watts) / 6000)
            let stripW = (W - 120) * frac
            let color: UIColor = watts >= 0 ? black : ThemeCommon.green
            c.fill(CGRect(x: 60, y: H - 84, width: stripW, height: 14), color: color)
            c.centeredText(ThemeCommon.formatPower(watts), centerX: W / 2, y: H - 60,
                           font: DashCanvas.monoFont(24, weight: .bold), color: black)
        }

        // battery top-left, big
        let (main, sub) = ThemeCommon.batteryLine(s)
        c.text(main, at: CGPoint(x: 22, y: 34), font: DashCanvas.monoFont(40, weight: .heavy), color: black)
        if let sub {
            c.text(sub, at: CGPoint(x: 24, y: 80), font: DashCanvas.monoFont(17, weight: .bold),
                   color: UIColor(white: 0.35, alpha: 1))
        }

        // trip top-right
        let trip = String(format: "%.1f km", s.tripDistanceKm)
        let attrs: [NSAttributedString.Key: Any] = [.font: DashCanvas.monoFont(32, weight: .heavy)]
        let tw = (trip as NSString).size(withAttributes: attrs).width
        c.text(trip, at: CGPoint(x: W - tw - 22, y: 40), font: DashCanvas.monoFont(32, weight: .heavy), color: black)
    }
}

// MARK: - TrackPro theme

struct TrackProTheme: ThemeRenderer {
    func draw(canvas c: DashCanvas, s: TelemetrySnapshot, powerFX: PowerFXState) {
        let W = c.size.width, H = c.size.height
        c.fill(CGRect(x: 0, y: 0, width: W, height: H), color: UIColor(white: 0.04, alpha: 1))
        let frac = powerFX.update(watts: s.vehiclePowerWatts, uptime: ProcessInfo.processInfo.systemUptime)

        // top rev/power bar MotoGP style
        let barH: CGFloat = 34
        let segments = 30
        let lit = Int(round(max(0, min(1, frac)) * Double(segments)))
        for i in 0..<segments {
            let x = 30 + CGFloat(i) * ((W - 60) / CGFloat(segments))
            let w = (W - 60) / CGFloat(segments) - 4
            let color: UIColor = i < lit ? ThemeCommon.powerColor(fraction: Double(i) / Double(segments)) : UIColor(white: 0.14, alpha: 1)
            c.roundedRect(CGRect(x: x, y: 52, width: w, height: barH), radius: 4, fill: color)
        }

        // speed center
        c.centeredText(String(format: "%.0f", s.speedKph), centerX: W / 2, y: H / 2 - 80,
                       font: DashCanvas.italicFont(160), color: .white, shadow: ThemeCommon.cyan.withAlphaComponent(0.5))
        c.centeredText("km/h", centerX: W / 2, y: H / 2 + 76, font: DashCanvas.monoFont(22),
                       color: UIColor(white: 0.5, alpha: 1))

        // telemetry row bottom
        let items: [(String, String)] = [
            ("功率", ThemeCommon.formatPower(s.vehiclePowerWatts)),
            ("电量", s.batteryPercent.map { "\($0)%" } ?? "--"),
            ("电压", s.batteryVoltage.map { String(format: "%.1fV", $0) } ?? "--"),
            ("温度", s.batteryTempMax.map { String(format: "%.0f°C", $0) } ?? "--"),
            ("压差", s.batteryCellDeltaV.map { String(format: "%.0fmV", $0 * 1000) } ?? "--"),
            ("里程", String(format: "%.1fkm", s.tripDistanceKm)),
            ("极速", String(format: "%.0f", s.maxSpeedKph)),
        ]
        let colW = (W - 40) / CGFloat(items.count)
        for (i, item) in items.enumerated() {
            let x = 20 + CGFloat(i) * colW
            c.centeredText(item.0, centerX: x + colW / 2, y: H - 88, font: DashCanvas.monoFont(14, weight: .medium),
                           color: UIColor(white: 0.45, alpha: 1))
            c.centeredText(item.1, centerX: x + colW / 2, y: H - 66, font: DashCanvas.monoFont(20, weight: .bold),
                           color: .white)
        }
        // lean angle indicator
        if abs(s.leanAngleDeg) > 1 {
            c.centeredText(String(format: "倾角 %.0f°", abs(s.leanAngleDeg)), centerX: W / 2, y: 100,
                           font: DashCanvas.monoFont(18, weight: .medium), color: ThemeCommon.cyan)
        }
    }
}

enum ThemeFactory {
    static func renderer(for theme: DashboardTheme) -> ThemeRenderer {
        switch theme {
        case .sport: return SportTheme()
        case .hyperdrive: return HyperdriveTheme()
        case .daylight: return DaylightTheme()
        case .trackpro: return TrackProTheme()
        }
    }
}
