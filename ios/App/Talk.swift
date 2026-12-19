import AVFoundation
import SwiftUI

// 对讲：手机说话 → 门铃喇叭（前门门铃，经家里电脑的桥接）。只能在看着前门实时画面时用。
// 1. 随机起一个房间名，用直播同一个接口以推流方连上：/api/agent/v1/stream?room=<房间>&role=pub；
// 2. 发 talk {"on": true, "room": <房间>}，回 ok 才开始推声音（回 ok:false 时它的 text 说原因，比如门铃在睡）；
// 3. 每 20 ms 一包：[0x02][0x03][毫秒时间戳 8 字节大端][16 kHz 单声道 16 位小端 PCM，320 个样本]；
// 4. 松手：发 talk {"on": false}，断开。桥接那边 20 秒没收到声音也会自己停。
// 说话时把直播的声音关掉（免得回声），说完再开回来。
@MainActor
final class TalkController: ObservableObject {
    static let shared = TalkController()

    enum Phase: Equatable { case idle, connecting, talking, stopping }
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var note = ""
    @Published private(set) var level: Float = 0   // 说话音量 0…1（按钮上的小波纹）

    private var target = ""
    private var socket: URLSessionWebSocketTask?
    private var engine: AVAudioEngine?
    private var wantStop = false
    private var soundWasOn = false
    private var gen = 0

    nonisolated private static let rate = 16_000.0
    nonisolated private static let chunk = 320   // 20 ms

    private init() {}

    /// 按下
    func start(_ device: Device) {
        guard phase == .idle else { return }
        gen += 1
        let g = gen
        target = device.name
        wantStop = false
        phase = .connecting
        note = "正在接通门铃…"
        Task { await self.begin(device, g) }
    }

    /// 松手
    func stop() {
        wantStop = true
        // 还在接通：等接通的那一步自己收尾（见 begin）
        guard phase == .talking else { return }
        phase = .stopping
        Task { await self.end(gen) }
    }

    private func begin(_ device: Device, _ g: Int) async {
        // 麦克风权限
        let allowed = await AVAudioApplication.requestRecordPermission()
        guard g == gen else { return }
        guard allowed else {
            fail("没有麦克风权限：到 设置 → 小橘云控 里打开麦克风")
            return
        }
        if wantStop {   // 第一次弹权限框时手已经松开了
            phase = .idle
            note = "可以了，再按住说话"
            return
        }
        // 推流口
        let s = Store.shared
        let base = (s.cloudURL.isEmpty ? Store.defaultCloudURL : s.cloudURL).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let room = "talk-" + String(UUID().uuidString.prefix(8)).lowercased()
        let wsBase = base.hasPrefix("https") ? "wss" + base.dropFirst(5) : "ws" + base.dropFirst(4)
        guard var c = URLComponents(string: wsBase + "/api/agent/v1/stream") else { fail("云盘地址不对"); return }
        c.queryItems = [URLQueryItem(name: "room", value: room), URLQueryItem(name: "role", value: "pub")]
        guard let url = c.url else { fail("云盘地址不对"); return }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(s.cloudToken)", forHTTPHeaderField: "Authorization")
        let ws = URLSession.shared.webSocketTask(with: req)
        ws.resume()
        socket = ws
        // 叫桥接开对讲（门铃可能要先被叫醒）
        let rc = RemoteControl.shared
        let got = await rc.send("talk", to: device.name, wait: 20, extra: ["on": true, "room": room])
        guard g == gen else { return }
        let r = rc.reply("talk", from: device.name)
        guard got, (r?["ok"] as? Bool) ?? true else {
            ws.cancel(with: .goingAway, reason: nil); socket = nil
            fail((r?["text"] as? String).map { "对讲没接通：" + $0 } ?? "对讲没接通：家里电脑没回答")
            return
        }
        if wantStop {   // 接通前就松手了
            phase = .stopping
            await end(g)
            return
        }
        // 说话时关掉直播的声音，免得回声
        let v = LiveHub.shared.video(device.name)
        soundWasOn = v.playingSound
        if soundWasOn { _ = v.setSound(false) }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetooth])
            try session.setActive(true)
            engine = try Self.makeMic(ws) { [weak self] lvl in
                Task { @MainActor in self?.level = lvl }
            }
        } catch {
            if soundWasOn { _ = v.setSound(true) }
            await sendOff()
            ws.cancel(with: .goingAway, reason: nil); socket = nil
            fail("麦克风打不开：\(error.localizedDescription)")
            return
        }
        phase = .talking
        note = "正在说话，松手结束"
    }

    /// 录音：麦克风 → 16 kHz 16 位单声道 → 20 ms 一包发出去。录音回调在音频线程上跑，所以这里不挂在主线程上。
    nonisolated private static func makeMic(_ ws: URLSessionWebSocketTask,
                                            onLevel: @escaping @Sendable (Float) -> Void) throws -> AVAudioEngine {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let inFormat = input.outputFormat(forBus: 0)
        guard inFormat.sampleRate > 0,
              let outFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: inFormat, to: outFormat) else {
            throw NSError(domain: "talk", code: 1, userInfo: [NSLocalizedDescriptionKey: "麦克风格式不对"])
        }
        let packer = TalkPacker(socket: ws, chunk: chunk, onLevel: onLevel)
        input.installTap(onBus: 0, bufferSize: 1024, format: inFormat) { buf, _ in
            let cap = AVAudioFrameCount(Double(buf.frameLength) * rate / inFormat.sampleRate) + 32
            guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: cap) else { return }
            var fed = false
            var err: NSError?
            converter.convert(to: out, error: &err) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true
                status.pointee = .haveData
                return buf
            }
            guard err == nil, out.frameLength > 0, let p = out.int16ChannelData?[0] else { return }
            packer.add(UnsafeBufferPointer(start: p, count: Int(out.frameLength)))
        }
        engine.prepare()
        try engine.start()
        return engine
    }

    private func end(_ g: Int) async {
        if let e = engine {
            e.inputNode.removeTap(onBus: 0)
            e.stop()
            engine = nil
        }
        level = 0
        await sendOff()
        socket?.cancel(with: .goingAway, reason: nil); socket = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        // 直播的声音开回来（重建播放器，会重新设成只播放）
        if soundWasOn { _ = LiveHub.shared.video(target).setSound(true); soundWasOn = false }
        guard g == gen else { return }
        phase = .idle
        if note.hasPrefix("正在") { note = "" }
    }

    private func sendOff() async {
        let t = target
        Task { await RemoteControl.shared.send("talk", to: t, wait: 15, extra: ["on": false]) }
    }

    private func fail(_ s: String) {
        note = s
        phase = .idle
        Haptics.error()
    }
}

/// 把录到的 16 kHz 16 位声音切成 20 ms 一包发出去（在录音线程上跑）
private final class TalkPacker: @unchecked Sendable {
    private let socket: URLSessionWebSocketTask
    private let chunk: Int
    private let onLevel: (Float) -> Void
    private var buf: [Int16] = []
    private var sent = 0
    private let lock = NSLock()

    init(socket: URLSessionWebSocketTask, chunk: Int, onLevel: @escaping (Float) -> Void) {
        self.socket = socket
        self.chunk = chunk
        self.onLevel = onLevel
    }

    func add(_ samples: UnsafeBufferPointer<Int16>) {
        lock.lock(); defer { lock.unlock() }
        buf.append(contentsOf: samples)
        var peak: Int32 = 0
        while buf.count >= chunk {
            var d = Data([0x02, 0x03])
            var ms = UInt64(Date().timeIntervalSince1970 * 1000).bigEndian
            withUnsafeBytes(of: &ms) { d.append(contentsOf: $0) }
            for i in 0..<chunk {
                var v = buf[i].littleEndian
                peak = max(peak, abs(Int32(buf[i])))
                withUnsafeBytes(of: &v) { d.append(contentsOf: $0) }
            }
            buf.removeFirst(chunk)
            socket.send(.data(d)) { _ in }
            sent += 1
        }
        if peak > 0 || sent % 10 == 0 { onLevel(min(1, Float(peak) / 12_000)) }
    }
}

/// 「按住说话」按钮（前门门铃，看着画面时）
struct TalkButton: View {
    let device: Device
    @ObservedObject private var talk = TalkController.shared
    @State private var pressed = false

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle().fill(pressed || talk.phase == .talking ? Theme.accent : Theme.raised)
                    .scaleEffect(1 + CGFloat(talk.level) * 0.18)
                    .animation(.easeOut(duration: 0.1), value: talk.level)
                if talk.phase == .connecting || talk.phase == .stopping {
                    ProgressView().tint(pressed ? .white : Theme.accent)
                } else {
                    Image(systemName: talk.phase == .talking ? "waveform" : "mic.fill")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(pressed || talk.phase == .talking ? .white : Theme.accent)
                }
            }
            .frame(width: 60, height: 60)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !pressed else { return }
                        pressed = true
                        Haptics.tap()
                        talk.start(device)
                    }
                    .onEnded { _ in
                        pressed = false
                        talk.stop()
                    }
            )
            .accessibilityLabel("按住说话")
            .accessibilityAddTraits(.isButton)
            VStack(alignment: .leading, spacing: 4) {
                Text("按住说话").font(.headline)
                Text(talk.note.isEmpty ? "按住对着手机说，门铃喇叭会放出来，松手结束。延迟大约半秒。" : talk.note)
                    .font(.footnote).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 6)
        .onDisappear { if pressed { pressed = false }; talk.stop() }
    }
}
