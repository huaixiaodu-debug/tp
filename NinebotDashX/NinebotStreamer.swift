import CoreMedia
import CoreVideo
import Foundation

/// Owns the UDP 5012/5013 streaming pipeline toward the 5-inch dashboard:
/// heartbeat on 5013, H.264 packets on 5012, loss/RTT supervision.
final class NinebotStreamer {
    enum State: Equatable {
        case idle
        case waitingReply
        case streaming
        case failed(String)
    }

    struct Config {
        var dashboardIP = "192.168.1.1"
        var fps: Int = 15
        var bitrateKbps: Int = 1600
    }

    struct StreamStats {
        var framesSent: UInt64 = 0
        var packetsSent: UInt64 = 0
        var bytesSent: UInt64 = 0
        var dashboardLossReports: UInt64 = 0
        var rttMs: Double = 0
        var lastHeartbeatReplyAt: Date?
        var fpsActual: Double = 0
    }

    private(set) var state: State = .idle
    private(set) var stats = StreamStats()
    var config = Config()
    var onStateChange: ((State) -> Void)?
    var onLog: ((String) -> Void)?
    var onDashboardFeedback: ((String) -> Void)?

    private var videoSocket: NinebotUDPSocket?
    private var controlSocket: NinebotUDPSocket?
    private var encoder: H264Encoder?
    private let packetizer = NinebotH264Packetizer()
    private let queue = DispatchQueue(label: "ninebot.streamer", qos: .userInitiated)
    private var heartbeatTimer: DispatchSourceTimer?
    private var heartbeatCounter: UInt32 = 0
    private var heartbeatSentAt: [UInt32: TimeInterval] = [:]
    private var running = false
    private var lastFrameAt: TimeInterval = 0
    private var frameCountWindow: [TimeInterval] = []
    private var firstReplyLogged = false
    private var waitingKeyframe = true
    private var receiveActive = false
    /// Latest accepted encoded frame; dropped silently when the encoder is busy.
    private var pendingBuffer: CVPixelBuffer?
    private var pendingTimestampMs: UInt32 = 0
    private var pendingKeyframe = false
    private var encodeInFlight = false

    // MARK: lifecycle

    func start() {
        queue.async { [weak self] in self?._start() }
    }

    private func _start() {
        guard !running else { return }
        running = true
        firstReplyLogged = false
        waitingKeyframe = true
        do {
            let control = try NinebotUDPSocket(localIP: "0.0.0.0", localPort: NinebotH264Packetizer.controlPort,
                                               remoteIP: config.dashboardIP, remotePort: NinebotH264Packetizer.controlPort)
            let video = try NinebotUDPSocket(localIP: "0.0.0.0", localPort: 0,
                                             remoteIP: config.dashboardIP, remotePort: NinebotH264Packetizer.videoPort)
            controlSocket = control
            videoSocket = video

            let enc = try H264Encoder(width: DashboardRenderer.width, height: DashboardRenderer.height,
                                      fps: config.fps, bitrate: config.bitrateKbps * 1000) { [weak self] result in
                self?.handleEncoded(result)
            }
            encoder = enc

            setState(.waitingReply)
            startHeartbeat()
            receiveActive = true
            queue.async { [weak self] in self?.controlReceiveLoop() }
            onLog?("九号 5 寸推流已启动：目标 \(config.dashboardIP) UDP 5012/5013")
        } catch {
            setState(.failed("启动九号推流失败：\(error.localizedDescription)"))
            onLog?("启动九号推流失败：\(error.localizedDescription)")
            running = false
        }
    }

    func stop() {
        queue.async { [weak self] in self?._stop() }
    }

    private func _stop() {
        guard running else { return }
        running = false
        receiveActive = false
        heartbeatTimer?.cancel(); heartbeatTimer = nil
        if let control = controlSocket {
            try? control.send(NinebotH264Packetizer.bye)
            onLog?("已发送停止信号 (BYE 80 cb 00 00)，本次累计发送 \(stats.framesSent) 帧")
        }
        encoder?.invalidate(); encoder = nil
        videoSocket?.close(); videoSocket = nil
        controlSocket?.close(); controlSocket = nil
        pendingBuffer = nil
        encodeInFlight = false
        setState(.idle)
        onLog?("已停止九号仪表推流")
    }

    // MARK: frame input — safe to call from any thread

    func submitFrame(_ pixelBuffer: CVPixelBuffer, timestampMs: UInt32, forceKeyframe: Bool = false) {
        guard running else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let minInterval = 1.0 / Double(config.fps)
        guard now - lastFrameAt >= minInterval * 0.92 else { return }
        lastFrameAt = now
        queue.async { [weak self] in
            guard let self, self.running else { return }
            self.pendingBuffer = pixelBuffer
            self.pendingTimestampMs = timestampMs
            self.pendingKeyframe = forceKeyframe
            self.pumpEncode()
        }
    }

    private func pumpEncode() {
        guard !encodeInFlight, let buffer = pendingBuffer, let encoder else { return }
        pendingBuffer = nil
        encodeInFlight = true
        let time = CMTime(value: CMTimeValue(pendingTimestampMs), timescale: 1000)
        do {
            try encoder.encode(buffer, presentationTime: time, forceKeyframe: pendingKeyframe || waitingKeyframe)
            if waitingKeyframe { waitingKeyframe = false }
        } catch {
            encodeInFlight = false
            waitingKeyframe = true
            onLog?("提交编码帧失败：\(error.localizedDescription)")
        }
    }

    private func handleEncoded(_ result: Result<H264EncodedFrame, Error>) {
        queue.async { [weak self] in
            guard let self, self.running else { return }
            self.encodeInFlight = false
            switch result {
            case .success(let frame):
                self.send(encoded: frame)
            case .failure(let error):
                if case H264EncoderError.frameDropped = error { break }
                self.onLog?("H.264 编码异常：\(error.localizedDescription)")
                self.waitingKeyframe = true
            }
            self.pumpEncode()
        }
    }

    private func send(encoded: H264EncodedFrame) {
        guard let video = videoSocket else { return }
        do {
            let timestampMs = UInt32(CMTimeGetSeconds(encoded.presentationTime) * 1000)
            let packets = packetizer.packets(for: encoded.data, timestampMilliseconds: timestampMs,
                                             isKeyframe: encoded.isKeyframe, repeatKeyframe: false)
            for packet in packets { try video.send(packet) }
            stats.framesSent &+= 1
            stats.packetsSent &+= UInt64(packets.count)
            stats.bytesSent &+= UInt64(encoded.data.count)
            let now = ProcessInfo.processInfo.systemUptime
            frameCountWindow.append(now)
            frameCountWindow = frameCountWindow.filter { now - $0 < 3 }
            stats.fpsActual = Double(frameCountWindow.count) / 3.0
        } catch {
            onLog?("视频发送失败：\(error.localizedDescription)，等待下一关键帧自动恢复")
            waitingKeyframe = true
        }
    }

    // MARK: heartbeat / control

    private func startHeartbeat() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.2, repeating: 1.0)
        timer.setEventHandler { [weak self] in self?.sendHeartbeat() }
        timer.resume()
        heartbeatTimer = timer
    }

    private func sendHeartbeat() {
        guard let control = controlSocket else { return }
        heartbeatCounter &+= 1
        do {
            try control.send(NinebotH264Packetizer.heartbeat(counter: heartbeatCounter))
            heartbeatSentAt[heartbeatCounter] = ProcessInfo.processInfo.systemUptime
            heartbeatSentAt = heartbeatSentAt.filter { heartbeatCounter &- $0.key < 32 }
            if heartbeatCounter == 1 { onLog?("已发送首个 UDP 5013 心跳包 (counter=1)") }
        } catch {
            onLog?("心跳发送异常：\(error.localizedDescription)")
        }
        if state == .streaming, let last = stats.lastHeartbeatReplyAt, Date().timeIntervalSince(last) > 4 {
            onLog?("超过 4 秒未收到仪表心跳回应，等待重连…")
            setState(.waitingReply)
        }
    }

    private func controlReceiveLoop() {
        while receiveActive {
            guard let control = controlSocket else { return }
            do {
                guard let data = try control.receive() else {
                    usleep(50_000)
                    continue
                }
                handleControl(data)
            } catch {
                if receiveActive { usleep(200_000) }
            }
        }
    }

    private func handleControl(_ data: Data) {
        if let counter = NinebotH264Packetizer.heartbeatReplyCounter(data) {
            stats.lastHeartbeatReplyAt = Date()
            if let sent = heartbeatSentAt[counter] {
                stats.rttMs = (ProcessInfo.processInfo.systemUptime - sent) * 1000
            }
            if state == .waitingReply {
                if !firstReplyLogged {
                    firstReplyLogged = true
                    onLog?("收到九号仪表心跳回应 (counter=\(counter))")
                }
                setState(.streaming)
            }
            return
        }
        let bytes = [UInt8](data)
        guard bytes.count >= 8 else { return }
        // dashboard feedback: best-effort, mirrors the original app's log strings
        switch bytes[1] {
        case 0xd1:
            stats.dashboardLossReports &+= 1
            onLog?("收到仪表 5013 丢包报告 (value=\(bytes[4]))")
        case 0xd2 where bytes.count >= 12:
            let kbps = Int(readLE32(bytes, at: 8))
            if kbps > 0 {
                onDashboardFeedback?("仪表请求码率 \(kbps)")
                onLog?("收到仪表 5013 请求码率：\(kbps) kbps")
            }
        case 0xd3 where bytes.count >= 12:
            let fps = Int(readLE32(bytes, at: 8))
            if fps > 0 {
                onDashboardFeedback?("仪表请求帧率 \(fps)")
                onLog?("收到仪表 5013 请求帧率：\(fps)")
            }
        default:
            onLog?("收到未知 5013 报文 (\(bytes.prefix(4).map { String(format: "%02x", $0) }.joined(separator: " ")))")
        }
    }

    private func readLE32(_ bytes: [UInt8], at index: Int) -> UInt32 {
        UInt32(bytes[index]) | UInt32(bytes[index + 1]) << 8 | UInt32(bytes[index + 2]) << 16 | UInt32(bytes[index + 3]) << 24
    }

    private func setState(_ next: State) {
        guard state != next else { return }
        state = next
        let handler = onStateChange
        DispatchQueue.main.async { handler?(next) }
    }
}
