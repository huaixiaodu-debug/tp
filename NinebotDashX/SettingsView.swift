import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var controller: DashboardController
    @Environment(\.dismiss) private var dismiss
    @State private var exportFile: ExportFile?
    @State private var hbToken = UserDefaults.standard.string(forKey: "hb.token") ?? ""
    @State private var hbTicket = UserDefaults.standard.string(forKey: "hb.ticket") ?? ""
    @State private var hbBatteryNo = UserDefaults.standard.string(forKey: "hb.batteryNo") ?? ""
    @State private var hbCityCode = UserDefaults.standard.string(forKey: "hb.cityCode") ?? "010"
    @State private var hbAdCode = UserDefaults.standard.string(forKey: "hb.adCode") ?? "110113"

    var body: some View {
        NavigationStack {
            Form {
                Section("推流") {
                    Picker("帧率", selection: $controller.fpsSelection) {
                        Text("12 FPS（极速省流）").tag(12)
                        Text("15 FPS（超低延迟推荐）").tag(15)
                        Text("20 FPS（流畅均衡）").tag(20)
                        Text("25 FPS（高帧率）").tag(25)
                        Text("30 FPS（极限）").tag(30)
                    }
                    Text("锁屏放兜里可稳定推流；非投屏后台智能休眠省电。")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    Toggle("BLE 优先（断连回退 GPS+IMU）", isOn: $controller.useBLEPriority)
                } header: {
                    Text("测速")
                } footer: {
                    Text("本版本实车车速以 GPS+IMU 融合为主；ANT BMS 提供功率、电量、电压与温度。")
                        .font(.caption)
                }

                Section {
                    Toggle("启用哈啰云电量轮询", isOn: $controller.hellobikeEnabled)
                    Toggle("锁屏保活（静音音频）", isOn: $controller.hellobikeKeepalive)
                    TextField("token（哈啰 App 抓包）", text: $hbToken)
                        .font(.system(.caption, design: .monospaced)).autocorrectionDisabled()
                    TextField("ticket（哈啰 App 抓包）", text: $hbTicket)
                        .font(.system(.caption, design: .monospaced)).autocorrectionDisabled()
                    TextField("电池号 batteryNo", text: $hbBatteryNo)
                        .font(.system(.caption, design: .monospaced)).autocorrectionDisabled()
                    HStack {
                        TextField("cityCode", text: $hbCityCode)
                            .font(.system(.caption, design: .monospaced))
                        TextField("adCode", text: $hbAdCode)
                            .font(.system(.caption, design: .monospaced))
                    }
                    Button("保存凭据并立即刷新") {
                        controller.hellobike.saveCredentials(token: hbToken, ticket: hbTicket,
                                                             batteryNo: hbBatteryNo,
                                                             cityCode: hbCityCode, adCode: hbAdCode)
                        if controller.hellobikeEnabled { controller.hellobike.poll() }
                    }
                    hellobikeStatus
                } header: {
                    Text("哈啰云电量（锁屏同步）")
                } footer: {
                    Text("云端拉取不走蓝牙，锁屏后 20 秒一次轮询（需开锁屏保活）。电量链路：ANT BMS > 小哈蓝牙广播 > 哈啰云。凭据失效(code 103)时重新抓包哈啰 App 更新 token/ticket。")
                        .font(.caption)
                }

                Section("操作") {
                    Button("里程清零") { controller.resetTrip() }
                    Button("导出日志 (.txt)") { exportLogs() }
                    Button("导出蓝牙凭证 (.json)") { exportCredential() }
                }

                Section("凭证状态") {
                    if let keyOnly = keychainPasswordText() {
                        Text("钥匙串密码（已配对）：\(keyOnly)")
                            .font(.system(.caption2, design: .monospaced))
                            .textSelection(.enabled)
                    }
                    if let rec = CredentialExporter().load() {
                        Text("SN：\(rec.sn)").font(.system(.caption2, design: .monospaced)).textSelection(.enabled)
                        Text("密码：\(rec.pwd)").font(.system(.caption2, design: .monospaced)).textSelection(.enabled)
                        Text("authParam：\(rec.authParam)").font(.system(.caption2, design: .monospaced)).textSelection(.enabled)
                        Text("BT名：\(rec.btName) · v\(rec.advVersion) · \(rec.createdAt)")
                            .font(.caption2).foregroundStyle(.secondary)
                        Text("没连上车时凭证不会更新。需先启动一次投屏或配对，认证成功后才有。")
                            .font(.caption2).foregroundStyle(.secondary)
                    } else {
                        Text("尚无凭证。先配对或启动投屏一次，认证成功后自动保存。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                Section("诊断日志") {
                    ScrollView {
                        Text(controller.logStore.lines.joined(separator: "\n"))
                            .font(.system(.caption2, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(height: 240)
                }

                Section("安全提示") {
                    Text("蓝牙连接严格只读，绝不发送任何修改车辆设置或控车指令；车辆配对密钥仅加密保存在本机钥匙串。")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("避免与官方「九号出行」App 后台并发连接车辆，以免触发断线或投屏延迟。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("设置")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(item: $exportFile) { file in
                ActivityShareSheet(items: [file.url])
            }
        }
    }

    private var hellobikeStatus: some View {
        Group {
            let hb = controller.hellobike
            if let e = hb.lastError {
                Text("错误：\(e)").font(.caption2).foregroundStyle(.red)
            } else if let r = hb.latest {
                statusText(reading: r, ticketExpiry: hb.ticketExpiry)
            } else if hb.polling {
                Text("轮询中，等待首次数据…").font(.caption2).foregroundStyle(.secondary)
            } else {
                Text("未启用").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func statusText(reading r: HellobikeCloudReading, ticketExpiry: Date?) -> some View {
        let df = DateFormatter()
        df.dateFormat = "MM-dd HH:mm:ss"
        var lines = ["当前 \(r.percent)% · 拉取 \(df.string(from: r.observedAt))"]
        if let rep = r.reportTime { lines.append("电池上报 \(df.string(from: rep))") }
        if let exp = ticketExpiry {
            let days = Calendar.current.dateComponents([.day], from: Date(), to: exp).day ?? 0
            lines.append("ticket \(days > 0 ? "\(days) 天后过期" : "已过期")（\(df.string(from: exp))）")
        }
        return Text(lines.joined(separator: "\n"))
            .font(.system(.caption2, design: .monospaced))
            .textSelection(.enabled)
    }

    private func exportLogs() {
        let text = controller.logStore.exportText()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("NinebotDash-logs.txt")
        try? text.write(to: url, atomically: true, encoding: .utf8)
        exportFile = ExportFile(url: url)
    }

    private func keychainPasswordText() -> String? {
        let garage = UserDefaults.standard.data(forKey: "ninebot.vehicle.selection")
            .flatMap { try? JSONDecoder().decode(NinebotVehicleSelection.self, from: $0) }
        let store = NinebotVehicleKeyStore()
        guard let vehicle = garage?.selected ?? garage?.vehicles.first,
              let record = try? store.load(for: vehicle.id),
              let key = record.confirmedKey else { return nil }
        return [UInt8](key).map { String(format: "%02x", $0) }.joined()
    }

    private func exportCredential() {
        let exporter = CredentialExporter()
        var json = exporter.exportAllFromKeychain()
        if json.isEmpty { json = exporter.json() }
        guard json != "{}", !json.isEmpty else { return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("NinebotKey-credential.json")
        try? json.write(to: url, atomically: true, encoding: String.Encoding.utf8)
        exportFile = ExportFile(url: url)
    }
}

struct ExportFile: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
