import SwiftUI

struct BMSSettingsView: View {
    @EnvironmentObject var controller: DashboardController
    @Environment(\.dismiss) private var dismiss
    @State private var rescans = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("读取并显示 ANT BMS", isOn: $controller.antBMSEnabled)
                    HStack {
                        Text("状态")
                        Spacer()
                        Text(controller.bmsClient.status).foregroundStyle(.secondary)
                    }
                } footer: {
                    Text("通过 FFE0/FFE1 通道每秒只读查询蚂蚁保护板实时数据，绝不写入电池配置或控制命令。")
                        .font(.caption)
                }

                if controller.antBMSEnabled {
                    Section {
                        ForEach(controller.bmsClient.devices, id: \.id) { device in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(device.name).font(.subheadline)
                                    Text("\(device.rssi) dBm").font(.caption2).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if controller.bmsClient.selectedID == device.id {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                                }
                            }
                            .contentShape(Rectangle())
                            .onTapGesture { controller.bmsClient.select(device.id) }
                        }
                        HStack {
                            Button(rescans ? "扫描中…" : "扫描 ANT BMS") {
                                controller.bmsClient.scan()
                                rescans = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 15) { rescans = false }
                            }
                            .disabled(rescans)
                            Spacer()
                            if controller.bmsClient.selectedID != nil {
                                Button("解除绑定", role: .destructive) { controller.bmsClient.forget() }
                            }
                        }
                    } header: {
                        Text("选择自己的 ANT 设备")
                    } footer: {
                        Text("当前绑定：\(controller.bmsClient.selectedName)。只按你的明确选择连接，不按信号自动猜测。")
                            .font(.caption)
                    }

                    if let reading = controller.bmsClient.freshReading {
                        Section("电池详情") {
                            row("电量", "\(reading.stateOfCharge)%")
                            row("总压", String(format: "%.2f V", reading.voltage))
                            row("电流", String(format: "%+.1f A", reading.current))
                            row("功率", "\(reading.power) W")
                            row("容量", String(format: "%.1f Ah / 剩余 %.1f Ah", reading.capacityAh, reading.remainingAh))
                            if let t = reading.maximumTemperature { row("最高温度", String(format: "%.0f °C", t)) }
                            if let mos = reading.mosTemperature { row("MOS 温度", String(format: "%.0f °C", mos)) }
                            if let delta = reading.cellDelta { row("单体压差", String(format: "%.0f mV", delta * 1000)) }
                            let validCells = reading.cells.compactMap { $0 }
                            if !validCells.isEmpty {
                                row("单体串数", "\(validCells.count)")
                                row("告警", reading.hasAlarm ? "有告警/保护" : "无")
                            }
                        }
                    }
                }

                Section("小哈锂电") {
                    Toggle("启用小哈锂电定时扫描", isOn: $controller.xiaohaEnabled)
                    if let x = controller.latestXiaoha {
                        row("最近小哈广播", "\(x.deviceName) → \(x.percent)%")
                    }
                    Text("自动识别以 HBB 开头、SOC0XX/SOC100 结尾的广播名。ANT BMS 数据优先于小哈电量显示。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("电池与 BMS")
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) {
                Button("完成") { dismiss() }
            } }
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value).foregroundStyle(.secondary).font(.subheadline.monospacedDigit())
        }
    }
}
