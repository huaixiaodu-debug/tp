// Copyright (c) 2026 Fancy (zyfzsi) <https://github.com/zyfzsi/NinebotDash>
// SPDX-License-Identifier: GPL-3.0-only
// Licensed under the GNU General Public License v3.0 with additional terms under Section 7 (see NOTICE).

import Foundation

/// Trigger source mode for global Nitro Boost (`氮气加速`).
public enum NitroTriggerMode: String, CaseIterable, Codable, Sendable, Identifiable {
    /// Prefers genuine vehicle BLE `DIS 0x01:0x5E` (`rNos`) when supported; seamlessly falls back
    /// to cross-power algorithmic boost on non-NOS vehicles, external controllers, GPS+IMU, and Demo mode.
    case auto = "auto"
    /// Always uses the cross-power algorithmic boost engine regardless of factory `0x01:0x5E` state.
    case algorithmOnly = "algorithm"
    /// Only triggers when authenticated Ninebot BLE `DIS 0x01:0x5E` reports active NOS discharge.
    case factoryOnly = "factory"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "自动（原厂优先 / 算法兜底）"
        case .algorithmOnly: return "算法模拟（全车型通用）"
        case .factoryOnly: return "仅原厂直读（0x5E）"
        }
    }

    public var shortLabel: String {
        switch self {
        case .auto: return "自动"
        case .algorithmOnly: return "算法"
        case .factoryOnly: return "原厂"
        }
    }

    public static func fromRaw(_ raw: String?) -> NitroTriggerMode {
        guard let key = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            return .auto
        }
        return NitroTriggerMode(rawValue: key) ?? .auto
    }
}

/// Throttle / acceleration sensitivity preset for algorithmic Nitro mode.
public enum NitroSensitivity: String, CaseIterable, Codable, Sendable, Identifiable {
    case conservative = "conservative"
    case standard = "standard"
    case aggressive = "aggressive"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .conservative: return "轻度（满把触发）"
        case .standard: return "标准"
        case .aggressive: return "激进（灵敏）"
        }
    }

    public var shortLabel: String {
        switch self {
        case .conservative: return "轻度"
        case .standard: return "标准"
        case .aggressive: return "激进"
        }
    }

    public static func fromRaw(_ raw: String?) -> NitroSensitivity {
        guard let key = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            return .standard
        }
        return NitroSensitivity(rawValue: key) ?? .standard
    }
}

/// User-facing global configuration for Nitro Boost.
public struct NitroBoostConfig: Equatable, Codable, Sendable {
    public static let `default` = NitroBoostConfig()

    public var enabled: Bool
    public var mode: NitroTriggerMode
    public var sensitivity: NitroSensitivity
    /// When `true` (default), algorithmic Nitro uses a `0~100%` virtual NOS tank that drains during bursts
    /// and recharges during cruising / kinetic regen (with depletion cooldown below `35%`).
    /// When `false`, algorithmic Nitro runs in unlimited zero-cooldown mode (fires on every hard burst).
    public var algorithmCooldownEnabled: Bool

    public init(
        enabled: Bool = false,
        mode: NitroTriggerMode = .auto,
        sensitivity: NitroSensitivity = .standard,
        algorithmCooldownEnabled: Bool = true
    ) {
        self.enabled = enabled
        self.mode = mode
        self.sensitivity = sensitivity
        self.algorithmCooldownEnabled = algorithmCooldownEnabled
    }
}

/// Dual-path Nitro Boost detector & virtual tank state machine (exact twin of Kotlin `NitroBoostEngine`).
///
/// Supports:
/// 1. **Factory Native NOS (`DIS 0x01:0x5E`)**:
///    Applies the official `smoothed = 0.2 * newVal + 0.8 * old` (`smoothed < old && nosOpen`) decay detector
///    stepped strictly per fresh BLE `.nos` packet, guarded against standstill / regen / flat-tail stickiness.
/// 2. **Cross-Power Algorithmic NOS**:
///    Learns the active vehicle's real sustained power envelope above a voltage-aware floor (`48V` 650W,
///    `60V` 1200W, `72V+` 1800W, scaling automatically up to `20 kW+` modified controllers) or falls back
///    to longitudinal `G` + speed climb rate on pure GPS+IMU vehicles, with optional virtual tank cooldown.
public final class NitroBoostEngine {
    public static let unlockThresholdPercent: Double = 35.0
    public static let drainPercentPerSec: Double = 20.0
    public static let cruiseRechargePercentPerSec: Double = 6.5
    public static let regenRechargePercentPerSec: Double = 14.0

    // Factory path state
    private var sessionFactorySupported: Bool = false
    private var factorySmoothed: Double = -1.0
    private var lastRawFactoryPct: Int = -1
    private var lastProcessedFactoryUptime: TimeInterval = -1.0
    private var factoryFlatPollCount: Int = 0
    private var factoryAccelerating: Bool = false

    // Algorithmic path state
    private var virtualTankPercent: Double = 100.0
    private var algoCooldownLocked: Bool = false
    private var algoActive: Bool = false
    private var triggerHoldSec: Double = 0.0
    private var holdDropGraceSec: Double = 0.0
    private var learnedPeakWatts: Double = 0.0
    private var fastPowerWatts: Double = 0.0
    private var overPeakSec: Double = 0.0
    private var hasPowerHistory: Bool = false
    private var prevSpeedKmh: Double = 0.0
    private var hasSpeedHistory: Bool = false
    private var smoothedAccelKmhPerSec: Double = 0.0

    // Link / mode transition tracking
    private var wasBleConnected: Bool = false
    private var wasSimulated: Bool = false

    public init() {}

    public func reset() {
        sessionFactorySupported = false
        factorySmoothed = -1.0
        lastRawFactoryPct = -1
        lastProcessedFactoryUptime = -1.0
        factoryFlatPollCount = 0
        factoryAccelerating = false

        virtualTankPercent = 100.0
        algoCooldownLocked = false
        algoActive = false
        triggerHoldSec = 0.0
        holdDropGraceSec = 0.0
        learnedPeakWatts = 0.0
        fastPowerWatts = 0.0
        overPeakSec = 0.0
        hasPowerHistory = false
        prevSpeedKmh = 0.0
        hasSpeedHistory = false
        smoothedAccelKmhPerSec = 0.0
        wasBleConnected = false
        wasSimulated = false
    }

    public func step(
        config: NitroBoostConfig,
        dt rawDt: TimeInterval,
        speedKmh: Double,
        vehiclePowerWatts: Double?,
        longitudinalG: Double,
        batteryNominalVoltage: Int?,
        batteryVoltageVolts: Double?,
        bleConnected: Bool,
        factoryNosPercent: Int?,
        factoryNosOpen: Bool?,
        factoryNosUpdatedUptime: TimeInterval?,
        isSimulated: Bool
    ) -> NitroReading {
        let simChanged = wasSimulated != isSimulated
        if wasBleConnected != bleConnected || simChanged {
            wasBleConnected = bleConnected
            wasSimulated = isSimulated
            resetFactoryState()
            if simChanged {
                hasSpeedHistory = false
                hasPowerHistory = false
            }
        }

        guard config.enabled else {
            factoryAccelerating = false
            algoActive = false
            triggerHoldSec = 0.0
            holdDropGraceSec = 0.0
            return NitroReading()
        }

        let dt = min(max(rawDt, 0.001), 0.25)
        let speed = max(0.0, speedKmh)

        // Update smoothed speed climb rate (km/h/s)
        if hasSpeedHistory {
            let rawAccel = min(max((speed - prevSpeedKmh) / dt, -45.0), 45.0)
            let aAlpha = 1.0 - exp(-dt / 0.14)
            smoothedAccelKmhPerSec += (rawAccel - smoothedAccelKmhPerSec) * aAlpha
        } else {
            hasSpeedHistory = true
            smoothedAccelKmhPerSec = 0.0
        }
        prevSpeedKmh = speed

        // Detect whether the connected Ninebot vehicle genuinely supports factory `rNos` (`0x01:0x5E`).
        // Non-NOS vehicles either omit `0x5E` or return `[0x00, 0x00]` (`open=false, pct=0`).
        if !isSimulated && bleConnected,
           let pct = factoryNosPercent,
           let open = factoryNosOpen,
           (open || pct > 0) {
            sessionFactorySupported = true
        }

        let useFactory: Bool = !isSimulated && bleConnected && (
            config.mode == .factoryOnly || (config.mode == .auto && sessionFactorySupported)
        )

        if config.mode == .factoryOnly && !useFactory {
            resetFactoryState()
            return NitroReading(
                isEnabled: true,
                hasTank: false,
                isOpen: false,
                isActive: false,
                levelPercent: 0.0,
                intensity: 0.0,
                isFactorySource: true
            )
        }

        if useFactory {
            // Keep algorithmic tank gently recharged in background in case mode switches mid-ride
            algoActive = false
            triggerHoldSec = 0.0
            if config.algorithmCooldownEnabled {
                virtualTankPercent = min(100.0, virtualTankPercent + Self.cruiseRechargePercentPerSec * dt)
                if virtualTankPercent >= Self.unlockThresholdPercent {
                    algoCooldownLocked = false
                }
            } else {
                virtualTankPercent = 100.0
                algoCooldownLocked = false
            }
            return stepFactory(
                speed: speed,
                powerWatts: vehiclePowerWatts,
                nosPercent: factoryNosPercent,
                nosOpen: factoryNosOpen,
                nosUpdatedUptime: factoryNosUpdatedUptime
            )
        }

        return stepAlgorithm(
            config: config,
            dt: dt,
            speed: speed,
            powerWatts: vehiclePowerWatts,
            longitudinalG: longitudinalG,
            nominalVoltage: batteryNominalVoltage,
            voltageVolts: batteryVoltageVolts
        )
    }

    private func resetFactoryState() {
        sessionFactorySupported = false
        factorySmoothed = -1.0
        lastRawFactoryPct = -1
        lastProcessedFactoryUptime = -1.0
        factoryFlatPollCount = 0
        factoryAccelerating = false
    }

    // MARK: - Path 1: Factory Ninebot BLE `DIS 0x01:0x5E` (`0.2 * newVal + 0.8 * old`)

    private func stepFactory(
        speed: Double,
        powerWatts: Double?,
        nosPercent: Int?,
        nosOpen: Bool?,
        nosUpdatedUptime: TimeInterval?
    ) -> NitroReading {
        guard let pct = nosPercent, let open = nosOpen else {
            factoryAccelerating = false
            return NitroReading(
                isEnabled: true,
                hasTank: sessionFactorySupported,
                isOpen: false,
                isActive: false,
                levelPercent: 0.0,
                intensity: 0.0,
                isFactorySource: true
            )
        }

        let clampedPct = min(max(pct, 0), 100)
        let level = Double(clampedPct)

        // Immediate frame-rate safety cutoff when NOS is disabled, empty, parked, or regen-braking
        if !open || clampedPct <= 0 || speed < 2.0 || (powerWatts ?? 0.0) < -35.0 {
            factoryAccelerating = false
            if clampedPct <= 0 {
                factorySmoothed = -1.0
                lastRawFactoryPct = 0
            } else if factorySmoothed > level {
                factorySmoothed = level
            }
            factoryFlatPollCount = 0
            if let up = nosUpdatedUptime {
                lastProcessedFactoryUptime = up
            }
            return NitroReading(
                isEnabled: true,
                hasTank: true,
                isOpen: open,
                isActive: false,
                levelPercent: level,
                intensity: 0.0,
                isFactorySource: true
            )
        }

        // Step the official 0.2 / 0.8 EMA strictly once per fresh BLE `.nos` packet
        let isNewPacket: Bool
        if let up = nosUpdatedUptime {
            isNewPacket = abs(up - lastProcessedFactoryUptime) > 1e-6
            if isNewPacket {
                lastProcessedFactoryUptime = up
            }
        } else {
            isNewPacket = (clampedPct != lastRawFactoryPct)
        }

        if isNewPacket {
            if factorySmoothed < 0.0 {
                // Seed initial sample directly to prevent cold-start jump false negatives
                factorySmoothed = level
                factoryAccelerating = false
                factoryFlatPollCount = 0
            } else if clampedPct > lastRawFactoryPct && lastRawFactoryPct >= 0 {
                // Tank is actively recharging -> immediately exit boost and align EMA
                factorySmoothed = 0.2 * level + 0.8 * factorySmoothed
                factoryAccelerating = false
                factoryFlatPollCount = 0
            } else {
                if clampedPct == lastRawFactoryPct {
                    factoryFlatPollCount += 1
                } else {
                    factoryFlatPollCount = 0
                }
                let old = factorySmoothed
                let smoothed = 0.2 * level + 0.8 * old
                factorySmoothed = smoothed

                if factoryFlatPollCount >= 2 {
                    // Tank stopped draining for >= 2 consecutive BLE polls (~0.85s) -> prevent asymptotic tail
                    factoryAccelerating = false
                    factorySmoothed = level
                } else {
                    factoryAccelerating = (old - smoothed) >= 0.05 && open
                }
            }
            lastRawFactoryPct = clampedPct
        }

        return NitroReading(
            isEnabled: true,
            hasTank: true,
            isOpen: open,
            isActive: factoryAccelerating,
            levelPercent: level,
            intensity: factoryAccelerating ? 1.0 : 0.0,
            isFactorySource: true
        )
    }

    // MARK: - Path 2: Cross-Power Vehicle Adaptive Algorithmic Boost

    private func stepAlgorithm(
        config: NitroBoostConfig,
        dt: Double,
        speed: Double,
        powerWatts: Double?,
        longitudinalG: Double,
        nominalVoltage: Int?,
        voltageVolts: Double?
    ) -> NitroReading {
        let voltageFloor = Self.inferReferencePowerFloor(
            nominalVoltage: nominalVoltage,
            voltageVolts: voltageVolts
        )

        var dPowerDt = 0.0
        if let w = powerWatts {
            if hasPowerHistory {
                let prevFast = fastPowerWatts
                let pAlpha = 1.0 - exp(-dt / 0.10)
                fastPowerWatts += (w - fastPowerWatts) * pAlpha
                dPowerDt = (fastPowerWatts - prevFast) / dt
            } else {
                hasPowerHistory = true
                fastPowerWatts = w
            }

            let basePeak = max(learnedPeakWatts, voltageFloor)
            // 绝对封顶：学习峰值不允许超过 参考下限×1.8（按车型电压档等比缩放）。
            // 防止持续型功率毛刺按 +8%/帧指数抬升（1.08^N 可到数千瓦），把特效门槛永久抬起。
            // 不再用 2000W 兜底：那会让 48V 车型（floor 650W）的帽高达 3.1×floor，
            // 毛刺可把触发门槛抬到 ~1640W——48V 车身永远给不出，氮气整段骑行不可触发。
            let peakHardCap = voltageFloor * 1.8
            if fastPowerWatts > basePeak {
                // Require sustained over-peak (~0.5 s) before learning upward so a
                // single-frame telemetry glitch (BMS spike) cannot instantly inflate
                // the learned peak and lock nitro triggers out for minutes.
                overPeakSec += dt
                if overPeakSec >= 0.5 {
                    let upAlpha = 1.0 - exp(-dt / 0.22)
                    let candidate = basePeak + (fastPowerWatts - basePeak) * upAlpha
                    // Cap a single accepted upward step at +8% to bound worst-case growth.
                    learnedPeakWatts = min(candidate, basePeak * 1.08, peakHardCap)
                }
            } else {
                overPeakSec = 0.0
                // Fast recovery: glitch-inflated peaks decay back within seconds
                // (0.02/s half-life ~35 s; the old 0.0012/s took ~10 min, which is
                // exactly the "nitro effect disappears after riding a while" bug).
                learnedPeakWatts = max(voltageFloor, min(basePeak * (1.0 - 0.02 * dt), peakHardCap))
            }
        } else {
            hasPowerHistory = false
            overPeakSec = 0.0
        }

        let effectiveRefPower = max(voltageFloor, learnedPeakWatts)

        let entryPowerRatio: Double
        let holdPowerRatio: Double
        let entryG: Double
        let entryAccel: Double
        let debounceSec: Double
        switch config.sensitivity {
        case .aggressive:
            entryPowerRatio = 0.62
            holdPowerRatio = 0.44
            entryG = 0.12
            entryAccel = 3.8
            debounceSec = 0.15
        case .standard:
            entryPowerRatio = 0.74
            holdPowerRatio = 0.52
            entryG = 0.16
            entryAccel = 5.0
            debounceSec = 0.20
        case .conservative:
            entryPowerRatio = 0.84
            holdPowerRatio = 0.62
            entryG = 0.22
            entryAccel = 6.4
            debounceSec = 0.26
        }

        let brakingOrStopped = speed < 5.0
            || (powerWatts ?? 10.0) < -25.0
            || smoothedAccelKmhPerSec < -3.0
            || longitudinalG < -0.08

        let rawTrigger: Bool
        let rawHold: Bool
        let rawIntensity: Double

        if let watts = powerWatts {
            let ratio = watts / max(300.0, effectiveRefPower)
            let highOutputTrigger = speed >= 8.0
                && ratio >= entryPowerRatio
                && (smoothedAccelKmhPerSec >= 0.8 || ratio >= min(0.92, entryPowerRatio + 0.12))
            let punchTrigger = speed >= 6.0
                && ratio >= (entryPowerRatio - 0.14)
                && dPowerDt >= 0.42 * effectiveRefPower
                && smoothedAccelKmhPerSec >= 3.6
            rawTrigger = !brakingOrStopped && watts > 80.0 && (highOutputTrigger || punchTrigger)
            rawHold = !brakingOrStopped && watts > 50.0 && ratio >= holdPowerRatio
            let norm = (ratio - holdPowerRatio) / max(0.20, 1.0 - holdPowerRatio)
            rawIntensity = min(1.0, max(0.72, 0.72 + norm * 0.28))
        } else {
            rawTrigger = !brakingOrStopped
                && speed >= 10.0
                && (longitudinalG >= entryG || smoothedAccelKmhPerSec >= entryAccel)
            rawHold = !brakingOrStopped
                && speed >= 6.5
                && (longitudinalG >= max(0.05, entryG * 0.42) || smoothedAccelKmhPerSec >= max(1.0, entryAccel * 0.30))
            rawIntensity = min(1.0, max(0.75, longitudinalG / max(0.20, entryG * 1.6)))
        }

        if config.algorithmCooldownEnabled {
            if algoCooldownLocked && virtualTankPercent >= Self.unlockThresholdPercent {
                algoCooldownLocked = false
            }
            let canIgnite = !algoCooldownLocked && virtualTankPercent >= Self.unlockThresholdPercent

            if !algoActive {
                if canIgnite && rawTrigger {
                    triggerHoldSec += dt
                    if triggerHoldSec >= debounceSec {
                        algoActive = true
                        holdDropGraceSec = 0.0
                    }
                } else {
                    triggerHoldSec = max(0.0, triggerHoldSec - dt * 2.0)
                }

                if !algoActive {
                    let isRegen = (powerWatts ?? 0.0) < -40.0 || longitudinalG < -0.10
                    let rate = isRegen ? Self.regenRechargePercentPerSec : Self.cruiseRechargePercentPerSec
                    virtualTankPercent = min(100.0, virtualTankPercent + rate * dt)
                    if algoCooldownLocked && virtualTankPercent >= Self.unlockThresholdPercent {
                        algoCooldownLocked = false
                    }
                }
            } else {
                virtualTankPercent = max(0.0, virtualTankPercent - Self.drainPercentPerSec * dt)
                if virtualTankPercent <= 0.01 {
                    virtualTankPercent = 0.0
                    algoActive = false
                    algoCooldownLocked = true
                    triggerHoldSec = 0.0
                    holdDropGraceSec = 0.0
                } else if brakingOrStopped {
                    algoActive = false
                    triggerHoldSec = 0.0
                    holdDropGraceSec = 0.0
                } else if !rawHold {
                    holdDropGraceSec += dt
                    if holdDropGraceSec >= 0.22 {
                        algoActive = false
                        triggerHoldSec = 0.0
                        holdDropGraceSec = 0.0
                    }
                } else {
                    holdDropGraceSec = 0.0
                }
            }

            return NitroReading(
                isEnabled: true,
                hasTank: true,
                isOpen: !algoCooldownLocked,
                isActive: algoActive,
                levelPercent: virtualTankPercent,
                intensity: algoActive ? rawIntensity : 0.0,
                isFactorySource: false
            )
        } else {
            // Unlimited / Zero-Cooldown Algorithmic Mode
            algoCooldownLocked = false
            virtualTankPercent = 100.0

            if !algoActive {
                if rawTrigger {
                    triggerHoldSec += dt
                    if triggerHoldSec >= debounceSec {
                        algoActive = true
                        holdDropGraceSec = 0.0
                    }
                } else {
                    triggerHoldSec = max(0.0, triggerHoldSec - dt * 2.0)
                }
            } else if brakingOrStopped {
                algoActive = false
                triggerHoldSec = 0.0
                holdDropGraceSec = 0.0
            } else if !rawHold {
                holdDropGraceSec += dt
                if holdDropGraceSec >= 0.22 {
                    algoActive = false
                    triggerHoldSec = 0.0
                    holdDropGraceSec = 0.0
                }
            } else {
                holdDropGraceSec = 0.0
            }

            return NitroReading(
                isEnabled: true,
                hasTank: true,
                isOpen: true,
                isActive: algoActive,
                levelPercent: 100.0,
                intensity: algoActive ? rawIntensity : 0.0,
                isFactorySource: false
            )
        }
    }

    /// Infers a sensible cold-start full-throttle reference power floor from pack voltage so:
    /// - 48V commuter e-bikes (~600–900 W peak) trigger effortlessly on full throttle (`650 W` floor),
    /// - 60V / 72V+ e-motorcycles (`1200 W` / `1800 W` floor) never false-trigger on gentle 600 W garage rollouts,
    /// - Higher-power vehicles (`3 kW – 20 kW+`) automatically scale `learnedPeakWatts` upward on the first real pull.
    public static func inferReferencePowerFloor(nominalVoltage: Int?, voltageVolts: Double?) -> Double {
        if let nom = nominalVoltage, nom > 0 {
            if nom <= 48 { return 650.0 }
            if nom <= 64 { return 1200.0 }
            return 1800.0
        }
        if let v = voltageVolts, v >= 20.0 {
            if v <= 57.5 { return 650.0 }
            if v <= 69.5 { return 1200.0 }
            return 1800.0
        }
        return 800.0
    }
}
