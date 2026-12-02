import SwiftUI

struct ContentView: View {
    @EnvironmentObject var controller: DashboardController
    @State private var showSettings = false
    @State private var showPairing = false
    @State private var showBMS = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    previewCard
                    streamControlCard
                    vehicleCard
                    batteryCard
                }
                .padding()
            }
            .navigationTitle("NinebotDash")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                }
            }
            .sheet(isPresented: $showSettings) { SettingsView().environmentObject(controller) }
            .sheet(isPresented: $showPairing) {
                NavigationStack {
                    NinebotVehiclePairingView(connection: controller.vehicle, locked: controller.streaming)
                        .navigationTitle("车辆配对")
                        .toolbar { ToolbarItem(placement: .navigationBarTrailing) {
                            Button("完成") { showPairing = false }
                        } }
                }
            }
            .sheet(isPresented: $showBMS) { BMSSettingsView().environmentObject(controller) }
        }
    }

    private var previewCard: some View {
        VStack(spacing: 8) {
            if let image = controller.previewImage {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(848.0 / 480.0, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            } else {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.black)
                    .aspectRatio(848.0 / 480.0, contentMode: .fit)
                    .overlay(Text("正在渲染仪表画面…").foregroundStyle(.white).font(.footnote))
            }
            HStack {
                Picker("主题", selection: $controller.theme) {
                    ForEach(DashboardTheme.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            }
        }
    }

    private var streamControlCard: some View {
        GroupBox {
            VStack(spacing: 10) {
                HStack {
                    Circle()
                        .fill(controller.streaming ? (controller.streamStatus.contains("推流") ? Color.green : Color.orange) : Color.gray)
                        .frame(width: 10, height: 10)
                    Text(controller.streamStatus).font(.subheadline)
                    Spacer()
                }
                Button(action: {
                    if controller.streaming { controller.stopStreaming() } else { controller.startStreaming() }
                }) {
                    Text(controller.streaming ? "停止仪表投屏" : "启动仪表投屏")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
                .tint(controller.streaming ? .red : .blue)

                HStack {
                    Text("仪表 IP").font(.footnote).foregroundStyle(.secondary)
                    TextField("192.168.1.1", text: $controller.dashboardIP)
                        .keyboardType(.decimalPad)
                        .font(.footnote.monospacedDigit())
                        .multilineTextAlignment(.trailing)
                        .disabled(controller.streaming)
                }
                Toggle("模拟骑行模式（调试演示用）", isOn: Binding(
                    get: { controller.demoMode },
                    set: { _ in controller.toggleDemo() }
                )).font(.footnote)
            }
        } label: {
            Label("九号 5 寸仪表投屏", systemImage: "display")
        }
    }

    private var vehicleCard: some View {
        GroupBox {
            VStack(spacing: 8) {
                HStack {
                    Text(controller.vehicle.status).font(.footnote).foregroundStyle(.secondary)
                    Spacer()
                }
                HStack {
                    if let selected = controller.vehicle.garage.selected {
                        Label(selected.name, systemImage: "checkmark.circle.fill")
                            .font(.subheadline).foregroundStyle(.green)
                    } else {
                        Text("未选择车辆（需先在九号出行开投屏）")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(controller.vehicle.garage.selected == nil ? "配对车辆" : "管理") { showPairing = true }
                        .buttonStyle(.bordered)
                }
                if controller.vehicle.garage.selected != nil {
                    Text("配对后启动投屏将自动通过蓝牙唤醒仪表导航，无需打开九号出行。")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
        } label: {
            Label("车辆蓝牙连接（免九号出行）", systemImage: "antenna.radiowaves.left.and.right")
        }
    }

    private var batteryCard: some View {
        GroupBox {
            VStack(spacing: 8) {
                HStack {
                    Text(controller.bmsClient.status).font(.footnote).foregroundStyle(.secondary)
                    Spacer()
                }
                HStack {
                    Label("蚂蚁 ANT BMS", systemImage: "bolt.batteryblock")
                        .font(.subheadline)
                    Spacer()
                    Toggle("", isOn: $controller.antBMSEnabled).labelsHidden()
                }
                if let reading = controller.bmsClient.freshReading {
                    HStack(spacing: 14) {
                        bmsStat("电量", "\(reading.stateOfCharge)%")
                        bmsStat("总压", String(format: "%.1fV", reading.voltage))
                        bmsStat("电流", String(format: "%+.1fA", reading.current))
                        bmsStat("功率", "\(reading.power)W")
                        if let t = reading.maximumTemperature { bmsStat("温度", String(format: "%.0f°C", t)) }
                    }
                }
                HStack {
                    Label("小哈锂电广播", systemImage: "dot.radiowaves.left.and.right")
                        .font(.subheadline)
                    Spacer()
                    Toggle("", isOn: $controller.xiaohaEnabled).labelsHidden()
                }
                Button("BMS 卡片与设备设置") { showBMS = true }.font(.footnote)
            }
        } label: {
            Label("电池遥测", systemImage: "battery.100.bolt")
        }
    }

    private func bmsStat(_ label: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.footnote.monospacedDigit().bold())
        }
    }
}
