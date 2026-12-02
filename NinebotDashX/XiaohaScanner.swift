import CoreBluetooth
import Foundation

/// Xiaoha lithium battery broadcast: name like `HBB8909096065SOC046` -> 46%.
/// Passive scan-only, independent of vehicle BLE.
struct XiaohaBatteryReading: Equatable {
    let percent: Int
    let deviceName: String
    let rssi: Int
    let observedAt: Date

    static func parse(name: String, rssi: Int, now: Date = Date()) -> XiaohaBatteryReading? {
        guard name.hasPrefix("HBB"), name.count >= 7 else { return nil }
        guard let range = name.range(of: #"SOC(\d{3})$"#, options: .regularExpression) else { return nil }
        let digits = name[range].dropFirst(3)
        guard let raw = Int(digits), raw <= 100 else { return nil }
        return XiaohaBatteryReading(percent: raw, deviceName: name, rssi: rssi, observedAt: now)
    }
}

final class XiaohaScanner: NSObject, CBCentralManagerDelegate {
    private var central: CBCentralManager?
    private(set) var latest: XiaohaBatteryReading?
    private(set) var scanning = false
    /// When bound, only this prefix's broadcasts count.
    var boundPrefix: String? {
        didSet { UserDefaults.standard.set(boundPrefix, forKey: "xiaohaBoundPrefix") }
    }
    var onReading: ((XiaohaBatteryReading) -> Void)?
    var onDiscovered: (([XiaohaBatteryReading]) -> Void)?
    private var discovered: [String: XiaohaBatteryReading] = [:]

    override init() {
        super.init()
        boundPrefix = UserDefaults.standard.string(forKey: "xiaohaBoundPrefix")
    }

    func start() {
        if central == nil { central = CBCentralManager(delegate: self, queue: .main) }
    }

    func stop() {
        central?.stopScan()
        scanning = false
    }

    func scanOnce() {
        discovered.removeAll()
        start()
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central.state == .poweredOn else { scanning = false; return }
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        scanning = true
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name ?? ""
        guard let reading = XiaohaBatteryReading.parse(name: name, rssi: RSSI.intValue) else { return }
        if let bound = boundPrefix, !name.hasPrefix(bound) { return }
        discovered[name] = reading
        onDiscovered?(Array(discovered.values))
        // pick strongest unbound reading
        let best = discovered.values.max { $0.rssi < $1.rssi } ?? reading
        if boundPrefix != nil { if reading.deviceName.hasPrefix(boundPrefix!) { latest = reading; onReading?(reading) }; return }
        latest = best
        onReading?(best)
    }
}
