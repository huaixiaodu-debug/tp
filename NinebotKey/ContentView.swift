import SwiftUI
import UIKit
import Security

struct ContentView: View {
    @StateObject private var s = NinebotSession()
    @State private var nameOverride = ""
    @State private var pwdInput = ""
    @State private var identInput = ""
    @State private var rawHex = ""
    @State private var toast = ""
    @State private var showLog = false
    @State private var showGen3 = false
    @State private var gen3SN = ""
    @State private var gen3Key1 = ""
    @State private var gen3AppEnc = ""
    @State private var gen3Next = ""
    @State private var gen3Board = "04"
    @State private var gen3Result = ""
    @State private var scanFilter = ""
    @State private var showRawMfr = true

    private var key1: String {
        let t = nameOverride.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? s.deviceName : t
    }

    private var logTail: [String] { Array(s.log.suffix(40)) }

    var body: some View {
        NavigationView {
            List {
                scanSection
                if s.connected || !s.authParamHex.isEmpty { paramSection }
                actionSection
                if let c = s.credential { resultSection(c) }
                if s.connected { rawSection }
                gen3Section
                logSection
                aboutSection
            }
            .listStyle(.insetGrouped)
            .navigationTitle("NinebotKey 取证")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(s.isScanning ? "停止" : "扫描") {
                        if s.isScanning { s.stopScan() } else { s.startScan() }
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
        .overlay(alignment: .top) {
            if !toast.isEmpty {
                Text(toast)
                    .font(.footnote)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(Color.black.opacity(0.78))
                    .foregroundColor(.white)
                    .cornerRadius(10)
                    .padding(.top, 8)
                    .onAppear {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { toast = "" }
                    }
            }
        }
    }

    // MARK: - 扫描

    private var scanSection: some View {
        Section(header: Text("① 找车"),
                footer: Text("列表含全部 BLE 设备。🎯 = 名字匹配 LDBJ 的目标车。mfr 是原始厂商数据，复制出来可判断广播格式。")) {
            Text(s.status).font(.footnote).foregroundColor(.secondary)
            HStack {
                TextField("筛选名字/车架号，如 LDBJ2641", text: $scanFilter)
                    .textInputAutocapitalization(.never).disableAutocorrection(true)
                    .font(.system(.footnote, design: .monospaced))
                Button(showRawMfr ? "隐藏mfr" : "显示mfr") { showRawMfr.toggle() }
                    .font(.caption)
            }
            ForEach(s.devices.filter { d in
                scanFilter.isEmpty || d.name.localizedCaseInsensitiveContains(scanFilter)
                    || d.mfrHex.localizedCaseInsensitiveContains(scanFilter)
            }) { d in
                Button {
                    Task { await connect(d) }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 4) {
                                if d.name.localizedCaseInsensitiveContains("LDBJ") {
                                    Text("🎯").font(.caption)
                                }
                                Text(d.name).font(.body)
                            }
                            Text(d.adv?.summary ?? "非九号广播 · \(d.rssi)dBm")
                                .font(.caption2).foregroundColor(.secondary)
                            if showRawMfr {
                                Text("mfr=\(d.mfrHex.isEmpty ? "—" : d.mfrHex)")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundColor(d.name.localizedCaseInsensitiveContains("LDBJ")
                                                     ? .orange : .secondary)
                                    .textSelection(.enabled)
                                if !d.localName.isEmpty {
                                    Text("local=\(d.localName)")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                        Spacer()
                        if s.connected, s.deviceName == d.name {
                            Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
                        }
                    }
                }
            }
            if !s.devices.isEmpty {
                Button("清空列表") { s.devices.removeAll() }
                    .foregroundColor(.red)
            }
        }
    }

    // MARK: - 认证参数

    private var paramSection: some View {
        Section(header: Text("② 认证参数（0x5B 回包）"),
                footer: Text("key1 = BLE 广播名按 UTF-8 取最后 16 字节。authParam = 0x5B 回包前 16 字节，SN = 其余字节（长度参考广播里的 advSN）。")) {
            HStack {
                Text("设备名 key1").frame(width: 96, alignment: .leading)
                TextField(s.deviceName.isEmpty ? "如 波音747" : s.deviceName, text: $nameOverride)
                    .textInputAutocapitalization(.never)
                    .disableAutocorrection(true)
                    .font(.system(.footnote, design: .monospaced))
            }
            HStack {
                Text("authParam").frame(width: 96, alignment: .leading)
                Text(s.authParamHex.isEmpty ? "—" : s.authParamHex)
                    .font(.system(.caption2, design: .monospaced))
                    .textSelection(.enabled)
            }
            HStack {
                Text("SN").frame(width: 96, alignment: .leading)
                Text(s.snHex.isEmpty ? "—" : s.snHex)
                    .font(.system(.caption2, design: .monospaced))
                    .textSelection(.enabled)
            }
            HStack {
                Text("ident(可选)").frame(width: 96, alignment: .leading)
                TextField("32 hex，仅记录用", text: $identInput)
                    .textInputAutocapitalization(.never)
                    .disableAutocorrection(true)
                    .font(.system(.footnote, design: .monospaced))
            }
            Button("读取认证参数（0x5B）") { Task { await doPrecomm() } }
                .disabled(s.busy || !s.connected)
            Button {
                Task { await doAutoProbe() }
            } label: {
                Label("自动试所有 key1 候选", systemImage: "wand.and.rays")
            }
            .disabled(s.busy || !s.connected)
            if !s.nameCandidates.isEmpty {
                Text("候选：" + s.nameCandidates.joined(separator: " / "))
                    .font(.caption2).foregroundColor(.secondary)
            }
        }
    }

    // MARK: - 动作

    private var actionSection: some View {
        Section(header: Text("③ 验证 / 配对"),
                footer: Text("配对会用新密码覆盖车端保存的密码：九号出行会掉线，需要它自己重新配对才能恢复。确认要配对再点。")) {
            HStack {
                Text("密码").frame(width: 52, alignment: .leading)
                TextField("32 位 hex", text: $pwdInput)
                    .textInputAutocapitalization(.never)
                    .disableAutocorrection(true)
                    .font(.system(.footnote, design: .monospaced))
                Button("粘贴") {
                    if let t = UIPasteboard.general.string { pwdInput = t.trimmingCharacters(in: .whitespacesAndNewlines) }
                }.font(.caption)
            }
            Button {
                Task { await doVerify() }
            } label: {
                Label("用这个密码认证（0x5D）", systemImage: "checkmark.shield")
            }
            .disabled(s.busy || !s.connected || Hex.data(pwdInput)?.count != 16)

            Button {
                pwdInput = randomPwdHex()
                toast = "已生成新密码"
            } label: {
                Label("生成随机 16 字节密码", systemImage: "dice")
            }

            Button {
                Task { await doPair() }
            } label: {
                Label("配对：下发新密码后按车上 P 键", systemImage: "key.fill")
            }
            .foregroundColor(.orange)
            .disabled(s.busy || !s.connected || Hex.data(pwdInput)?.count != 16)

            if s.busy { HStack { ProgressView(); Text("执行中…").font(.footnote) } }
            if s.connected {
                Button("断开连接") { s.disconnect() }.foregroundColor(.red)
            }
        }
    }

    // MARK: - 结果

    private func resultSection(_ c: Credential) -> some View {
        Section(header: Text("④ 凭证"),
                footer: Text("NinebotDash 填：SN / 密码 / 蓝牙名。密码就是 32 位 hex 那一串。")) {
            kv("SN", c.sn)
            kv("密码", c.pwd)
            kv("蓝牙名", c.btName)
            if let id = c.ident, !id.isEmpty { kv("ident", id) }
            kv("authParam", c.authParam)
            HStack {
                Button("复制 JSON") {
                    UIPasteboard.general.string = c.json
                    toast = "已复制 JSON"
                }
                Spacer()
                Button("复制密码") {
                    UIPasteboard.general.string = c.pwd
                    toast = "已复制密码"
                }
            }
            Text(c.json)
                .font(.system(.caption2, design: .monospaced))
                .textSelection(.enabled)
        }
    }

    private func kv(_ k: String, _ v: String) -> some View {
        HStack(alignment: .top) {
            Text(k).frame(width: 88, alignment: .leading).font(.footnote)
            Text(v).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
        }
    }

    // MARK: - 原始帧 / V3 探测

    private var rawSection: some View {
        Section(header: Text("⑤ 原始帧（V3 探测用，不加密）"),
                footer: Text("V3Auth(Gen3) 的车不答 Enc2 的 0x5B，改用 0x6005/0x6006。这里可以直接把整帧 hex 写进 NUS，看车回什么。")) {
            Toggle("记录原始 RX", isOn: $s.rawMode)
            HStack {
                TextField("如 5AA5... ", text: $rawHex)
                    .textInputAutocapitalization(.never)
                    .disableAutocorrection(true)
                    .font(.system(.footnote, design: .monospaced))
                Button("发送") { Task { await doRawSend() } }
                    .disabled(s.busy || !s.connected || rawHex.isEmpty)
            }
            if !s.rawLast.isEmpty {
                Text(s.rawLast)
                    .font(.system(size: 10, design: .monospaced))
                    .textSelection(.enabled)
            }
            Button("清空接收缓冲") {
                s.rawLast = ""
            }.font(.caption)
        }
    }

    // MARK: - Gen3 / V3Auth 快连

    private var gen3Section: some View {
        Section(header: Text("⑥ Gen3 / V3Auth（需已有 appEnc）"),
                footer: Text("appEnc 是你官方 App 已授权会话按 SN 下发的 32 位 hex，无法离线生成。这里只验证它对这台车是否有效，读出 SN/PN。首次授权（6001–6004）不支持。")) {
            Button(showGen3 ? "收起 Gen3" : "展开 Gen3 快连") { showGen3.toggle() }
            if showGen3 {
                HStack {
                    Text("SN").frame(width: 88, alignment: .leading)
                    TextField("车架号 / SN", text: $gen3SN)
                        .textInputAutocapitalization(.never).disableAutocorrection(true)
                        .font(.system(.footnote, design: .monospaced))
                }
                HStack {
                    Text("board").frame(width: 88, alignment: .leading)
                    TextField("04", text: $gen3Board)
                        .keyboardType(.numberPad)
                        .font(.system(.footnote, design: .monospaced))
                }
                HStack {
                    Text("key1(16B)").frame(width: 88, alignment: .leading)
                    TextField("32 hex，蓝牙名或设备配置", text: $gen3Key1)
                        .textInputAutocapitalization(.never).disableAutocorrection(true)
                        .font(.system(.caption2, design: .monospaced))
                }
                HStack {
                    Text("appEnc").frame(width: 88, alignment: .leading)
                    TextField("32 hex（已授权）", text: $gen3AppEnc)
                        .textInputAutocapitalization(.never).disableAutocorrection(true)
                        .font(.system(.caption2, design: .monospaced))
                }
                HStack {
                    Text("next(可选)").frame(width: 88, alignment: .leading)
                    TextField("32 hex", text: $gen3Next)
                        .textInputAutocapitalization(.never).disableAutocorrection(true)
                        .font(.system(.caption2, design: .monospaced))
                }
                Button {
                    Task { await doGen3() }
                } label: {
                    Label("Gen3 快连验证（6005→6006）", systemImage: "key.horizontal")
                }
                .disabled(s.busy || !s.connected || gen3SN.isEmpty
                          || Hex.data(gen3Key1)?.count != 16
                          || Hex.data(gen3AppEnc)?.count != 16)
                if !gen3Result.isEmpty {
                    Text(gen3Result)
                        .font(.system(.caption2, design: .monospaced))
                        .textSelection(.enabled)
                }
                Button("填入广播名作 key1") {
                    gen3Key1 = Array(s.deviceName.utf8.suffix(16).map {
                        String(format: "%02x", $0)
                    }).joined()
                }.font(.caption)
            }
        }
    }

    private func doGen3() async {
        s.busy = true
        defer { s.busy = false }
        guard let key1 = Hex.data(gen3Key1), let board = UInt8(gen3Board, radix: 16) else {
            toast = "board 必须是十六进制（如 04）"; return
        }
        var cfg = Gen3Session.Config(serial: gen3SN, key1Hex: Hex.of(key1),
                                     appEncHex: gen3AppEnc, nextKeyHex: gen3Next)
        cfg.board = board
        guard let g3 = try? Gen3Session(config: cfg) else {
            toast = "Gen3 参数不合法"; return
        }
        do {
            s.gen3Reset(plain: true)
            let wire = try g3.challenge()
            try await s.gen3Send(wire)
            let reply = try await s.gen3Recv(timeout: 12)
            let r = try g3.accept(reply)
            if r.ok {
                s.gen3Reset(plain: false)
                gen3Result = """
                ✅ Gen3 握手成功
                SN=\(r.sn)
                PN=\(r.pn.isEmpty ? "—" : r.pn)
                key_state=\(r.keyState)  used_next=\(r.usedNext ? "yes" : "no")
                appEnc=\(gen3AppEnc)
                \(r.detail)
                """
                toast = "Gen3 已连接，会话 cipher 就绪"
            } else if r.needsAuth {
                gen3Result = "❌ \(r.detail)（SN=\(r.sn) key_state=\(r.keyState)）\n首次授权需官方 App + 云端，本工具不支持。"
                toast = "需要重新授权"
            } else if r.keyState == 2 || r.keyState == 4 {
                gen3Result = "⚠️ \(r.detail)　正在用 cur 重试…"
                let wire2 = try g3.challenge()
                try await s.gen3Send(wire2)
                let reply2 = try await s.gen3Recv(timeout: 12)
                let r2 = try g3.accept(reply2)
                if r2.ok {
                    s.gen3Reset(plain: false)
                    gen3Result = "✅ cur 重试成功\nSN=\(r2.sn) PN=\(r2.pn)\nkey_state=\(r2.keyState)"
                    toast = "Gen3 cur 密钥握手成功"
                } else {
                    gen3Result = "❌ cur 也失败：\(r2.detail)"
                    toast = "Gen3 授权失效"
                }
            } else {
                gen3Result = "❌ \(r.detail)"
                toast = "Gen3 验证失败"
            }
        } catch {
            gen3Result = "失败：\(error.localizedDescription)"
            toast = "Gen3 失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 日志
    private var logSection: some View {
        Section(header: HStack {
            Text("日志")
            Spacer()
            Button(showLog ? "收起" : "展开") { showLog.toggle() }.font(.caption)
            Button("复制") {
                UIPasteboard.general.string = s.log.joined(separator: "\n")
                toast = "日志已复制"
            }.font(.caption)
        }) {
            if showLog {
                ForEach(logTail.indices, id: \.self) { i in
                    Text(logTail[i])
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(.secondary)
                }
            } else if let last = s.log.last {
                Text(last).font(.system(size: 10, design: .monospaced)).foregroundColor(.secondary)
            }
        }
    }

    private var aboutSection: some View {
        Section(header: Text("说明")) {
            Text("""
            流程：0x5B 取 authParam → 0x5D 用密码认证（idx=1 成功）。
            配对：0x5C 下发新密码 → 车回 idx=0 → 你短按车上 P 键 → 车回 idx=1 → 再 0x5D 认证。
            加密：Enc2（AES-128 自定义 CTR + CBC-MAC）。KEY = SHA1(前16B ‖ 后16B)[:16]，
            名用 UTF-8 最后 16 字节，authParam 用回包前 16 字节。
            """)
            .font(.caption2)
            .foregroundColor(.secondary)
        }
    }

    // MARK: - 动作实现

    private func connect(_ d: Discovered) async {
        s.busy = true
        defer { s.busy = false }
        do {
            try await s.connect(d)
            if nameOverride.isEmpty { nameOverride = d.name }
            toast = "已连接，可读认证参数"
        } catch {
            toast = "连接失败：\(error.localizedDescription)"
        }
    }

    private func advSNLen() -> Int? {
        let d = s.devices.first { $0.name == s.deviceName }
        return d?.adv?.serial?.count
    }

    private func doAutoProbe() async {
        toast = "逐个候选试 0x5B…"
        if let r = await s.autoProbe(extra: nameOverride) {
            nameOverride = r.0
            toast = "key1=\"\(r.0)\" 有回包"
        } else {
            toast = "全部候选都没回包 → 大概率 V3Auth 车"
        }
    }

    private func doRawSend() async {
        do {
            try await s.sendRaw(hex: rawHex)
            toast = "已发送原始帧"
        } catch {
            toast = "发送失败：\(error.localizedDescription)"
        }
    }

    private func doPrecomm() async {
        s.busy = true
        defer { s.busy = false }
        do {
            _ = try await s.precomm(key1: key1, advSNLen: advSNLen())
            toast = "拿到认证参数"
        } catch {
            toast = "失败：\(error.localizedDescription)"
        }
    }

    private func doVerify() async {
        guard let pwd = Hex.data(pwdInput), pwd.count == 16 else { toast = "密码要 16 字节"; return }
        s.busy = true
        defer { s.busy = false }
        do {
            let r = try await s.authenticate(key1: key1, pwd: pwd, advSNLen: advSNLen())
            if r.ok {
                s.credential = Credential(sn: Hex.of(r.sn), pwd: Hex.of(pwd),
                                          ident: identInput.isEmpty ? "" : identInput,
                                          btName: key1, authParam: Hex.of(r.authParam),
                                          advVersion: nil, model: nil, createdAt: Date())
                toast = "✅ 凭证有效"
            } else {
                toast = "❌ 被拒（idx=\(r.idx)），密码不是车当前存的那个"
            }
        } catch {
            toast = "失败：\(error.localizedDescription)"
        }
    }

    private func doPair() async {
        guard let pwd = Hex.data(pwdInput), pwd.count == 16 else { toast = "密码要 16 字节"; return }
        s.busy = true
        defer { s.busy = false }
        do {
            let r = try await s.pair(key1: key1, newPwd: pwd, advSNLen: advSNLen()) {
                toast = "现在短按车上 P 键"
            }
            if r.ok {
                s.credential = Credential(sn: Hex.of(r.sn), pwd: Hex.of(pwd),
                                          ident: identInput.isEmpty ? "" : identInput,
                                          btName: key1, authParam: Hex.of(r.authParam),
                                          advVersion: nil, model: nil, createdAt: Date())
                toast = "✅ 配对成功，凭证已生成"
            } else {
                toast = "配对未完成（idx=\(r.idx)）"
            }
        } catch {
            toast = "失败：\(error.localizedDescription)"
        }
    }

    private func randomPwdHex() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Hex.of(Data(bytes))
    }
}
