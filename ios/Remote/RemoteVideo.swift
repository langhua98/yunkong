import SwiftUI
import UIKit

/// 实时画面查看器。
/// 新：WebSocket 直播通道（/api/agent/v1/stream），不限时长，点停止才停。这边每收到一帧马上回一句 ok，
/// 服务端最多让 8 帧在路上（延迟不越拖越长，离得远帧率也上得去）。
/// 服务端支持时要被控端用硬件 H.264 编码（数据量只有 JPEG 的几分之一），这边用硬件解码；「兼容模式」或旧服务端用 JPEG。
/// 旧：服务端还没有直播通道（404）时，退回即时信箱一帧帧长轮询（最多 60 秒）。
@MainActor
final class RemoteVideo: ObservableObject {
    @Published private(set) var frame: UIImage?
    /// 最后显示过的一帧（对方那头出问题时画面会先清掉，存快照用这个）
    private(set) var lastFrame: UIImage?
    @Published private(set) var running = false
    @Published private(set) var note = ""
    @Published private(set) var frames = 0
    @Published private(set) var fps = 0

    @Published var muted = false { didSet { audio?.volume = muted ? 0 : 1 } }
    @Published private(set) var tip = ""   // 调参数后对方回的话
    @Published private(set) var codec = ""     // 正在收的画面：H.264 / JPEG
    @Published private(set) var kbps = 0
    @Published private(set) var bufferMs = 0   // 有声音时的缓冲
    @Published private(set) var serverH264 = false
    @Published private(set) var askedH264 = false
    @Published private(set) var route = ""     // 经服务器 / Wi-Fi 直连

    private var target = ""

    private var task: Task<Void, Never>?
    private var socket: URLSessionWebSocketTask?
    private var window = (t: Date(), n: 0)
    // 有声音时：声音和画面按同一条时间线播（见 RemoteAV.swift）；没声音时画面一到就显示，延迟最低
    private var withAudio = false
    /// 这台只有画面、不送声音的（要了 10 秒一个声音包都没有）：不摆喇叭，画面也不等声音。以后有声音了，一收到就改回来
    @Published private(set) var silent = false
    private var wanted = false      // 看的人要不要声音（对方没声音时先不开）
    private var learn = false       // 这次要不要认它有没有声音（只认监控，手机的麦克风会被占用）
    private var heard = false
    private var firstVideoAt: Date?
    private var audio: LiveAudio?
    private var timeline = LiveTimeline(delay: 200)
    private var pending: [(at: Double, img: UIImage)] = []
    private var display: Task<Void, Never>?
    private var decoder = LiveH264Decoder()
    // 解画面排成一条队（按顺序解），不挡着收消息：以前每帧都等解完才收下一条，声音包跟着被挡住，到了一阵一阵的
    private var decodeTail: Task<Void, Never>?
    private var decoding = 0
    private var needKey = false      // 解得太慢丢过 H.264 帧：等下一个关键帧
    private var audioSeen = false    // 收到过声音：时间线只看声音的包
    private var bytes = (t: Date(), n: 0)
    private var room = ""
    private static let direct = "Wi-Fi 直连"
    private static let viaServer = "经服务器"
    private static let viaRelay = "经 Hugging Face 中转"
    private var relayOK = false      // 对方也在往 Hugging Face 中转推（回执里 relay = true，安卓 0.43+）
    // 第几次开播：重新开播（stop 再 start）时，上一次还没退出的收消息、解码、等回执都靠它认出自己已经过时。
    // 以前只看 running：重开后 running 又是 true，上一次的收消息循环会接到新连接上，两个循环抢消息，
    // 上一次结束时还会把新的这次也标成停了
    private var gen = 0
    /// 开播时向对方要了声音（监控一直要，播不播在本机决定，开关声音不用重新连）
    private(set) var audioRequested = false
    // 对方那头出问题时不马上结束（见 watchdog）：
    private var liveCmd: [String: Any] = [:]   // 发出去的直播指令（重新叫对方推流时照发，换个 id）
    private var pubGone = false                // 推流端断开了（{"pub":false}），还没回来
    private var lastVideoAt = Date()           // 最后收到一帧画面的时间（收到就算，不等解码）
    private var lastDataAt = Date()            // 最后收到任何东西（画面、声音、文字）的时间
    private var endWhy = ""                    // 为什么结束（显示给人看）
    private var guardTask: Task<Void, Never>?
    private var blipUntil = Date.distantPast   // 刚改了门铃设置：这之前断一下是正常的（见 expectBlip）

    /// 门铃每改一次设置（补光灯、翻转、高清）都会重启视频编码器，本地推流断 2～3 秒，桥接会自动重新叫它推流。
    /// 这段时间里推流端断开、几秒没画面都不当问题：画面先停在最后一帧，不清掉、不说「对方断开了」；
    /// 过了这段时间还没回来，照旧走 watchdog 的等待 / 重新叫推流。
    func expectBlip(_ seconds: TimeInterval = 10) {
        blipUntil = Date().addingTimeInterval(seconds)
    }

    private func live(_ g: Int) -> Bool { running && gen == g }

    /// sound：本机播不播声音；requestAudio：向对方要不要声音（不填和 sound 一样）。
    /// 要了声音但先不播，之后用 setSound 开关，不用重新连。
    func start(target: String, seconds: Int, fps wantFps: Int, width: Int, quality: Int, sound: Bool = false,
               requestAudio: Bool? = nil,
               lens: String = "back", compat: Bool = false, flip: Bool = false, stamp: Bool = true) {
        guard !running else { return }
        let s = Store.shared
        let dev = target.trimmingCharacters(in: .whitespaces)
        guard !dev.isEmpty else { note = "先填设备名"; return }
        guard !s.cloudToken.isEmpty else { note = "先在设置里填云盘令牌"; return }

        gen += 1
        let g = gen
        let wantAudio = sound || requestAudio == true
        running = true; frame = nil; frames = 0; fps = 0; note = "连接直播通道…"
        withAudio = false; pending = []; timeline = LiveTimeline(delay: 200); tip = ""
        decodeTail = nil; decoding = 0; needKey = false; audioSeen = false
        codec = ""; kbps = 0; bufferMs = 0; serverH264 = false; askedH264 = false; route = ""; relayOK = false
        liveCmd = [:]; pubGone = false; lastVideoAt = Date(); lastDataAt = Date(); endWhy = ""; lastFrame = nil
        decoder = LiveH264Decoder(); bytes = (Date(), 0)
        audioRequested = wantAudio
        self.target = dev
        wanted = sound; learn = requestAudio == true; heard = false; firstVideoAt = nil
        if sound && !silent { enableAudio() }
        let relay = RemoteRelay(base: s.cloudURL, token: s.cloudToken)
        let id = idString()
        var base: [String: Any] = ["id": id, "do": "video", "lens": lens,
                                   "fps": wantFps, "width": width, "quality": quality,
                                   "av": true, "audio": wantAudio,
                                   // 上下翻转、日期时间戳（安卓 0.17+，那边会记住，侦测录像也照这个来）
                                   "flip": flip, "stamp": stamp]
        base["pair"] = s.pair(for: target)
        let firstCmd = base

        task = Task {
            guard live(g) else { return }
            var cmd = firstCmd
            // 每次随机一个房间名，放在指令里，别人猜不到
            let room = "遥控/\(dev)/视频/" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased()
            self.room = room
            // 第一条消息是 {"pub":false}（新服务端还带 "h264":true）；连不上时看是不是服务端还没有直播通道。
            // 网络一时断了（没拿到 HTTP 状态码）再试一次。
            var ws: URLSessionWebSocketTask!
            var hello: URLSessionWebSocketTask.Message?
            for attempt in 0..<2 {
                guard let w = openSocket(base: s.cloudURL, token: s.cloudToken, room: room) else {
                    note = "云盘地址不对"; running = false; return
                }
                ws = w; socket = w
                do { hello = try await w.receive(); break } catch {
                    let code = (w.response as? HTTPURLResponse)?.statusCode ?? 0
                    w.cancel()
                    guard live(g) else { return }
                    if code == 404 {
                        cmd["seconds"] = 60
                        await relayFallback(relay: relay, dev: dev, cmd: cmd, g)
                        if gen == g { running = false }
                        return
                    }
                    if code > 0 { note = "连不上直播通道：HTTP \(code)"; running = false; return }
                    if attempt == 0 {
                        note = "连接直播通道…（重试）"
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                        guard live(g) else { return }
                        continue
                    }
                    let why = await Self.explain(error, base: s.cloudURL)
                    guard live(g) else { return }
                    note = why
                    running = false; return
                }
            }
            guard live(g) else { ws?.cancel(); return }
            guard let first = hello else { running = false; return }
            if case .string(let t) = first, t.contains("\"h264\":true") { serverH264 = true }
            route = Self.viaServer
            askedH264 = serverH264 && !compat
            cmd["codec"] = askedH264 ? "h264" : "jpeg"
            cmd["transport"] = "ws"; cmd["room"] = room
            do { try await relay.post(RemoteBox.inbox(dev), cmd) } catch {
                ws.cancel()
                guard live(g) else { return }
                note = "发起失败：\(error.localizedDescription)"; running = false; return
            }
            guard live(g) else { ws.cancel(); return }
            liveCmd = cmd
            note = "等对方开始推流…"
            watchdog(g)
            // 对方出错（没相机权限、连不上直播通道）会回一条 ok:false 的回执；
            // 成功的回执里有 lan（对方在局域网里的地址）：同一个 Wi-Fi 就直接连过去，不绕服务器；
            // 有 relay = true（对方也在往 Hugging Face 中转推）：连不上 Wi-Fi 就去中转看，画面不经过家里电脑
            Task { [weak self] in
                for _ in 0..<2 {
                    let msgs = (try? await relay.wait(RemoteBox.receipt(dev, id), seconds: 20)) ?? []
                    guard let self, self.live(g) else { return }
                    if let r = msgs.first {
                        if (r["ok"] as? Bool) == false {
                            self.note = (r["text"] as? String) ?? "对方没开始推流"
                            self.stop()
                        } else {
                            self.relayOK = (r["relay"] as? Bool) == true
                            if let lan = r["lan"] as? [String], !lan.isEmpty { await self.tryDirect(lan, g) }
                            if self.live(g), self.route != Self.direct, self.relayOK { _ = await self.tryRelay(g) }
                        }
                        return
                    }
                }
            }
            await receiveLoop(ws, g)
            guard gen == g else { return }
            if running {
                note = !endWhy.isEmpty ? endWhy : (frames > 0 ? "直播结束" : (note.isEmpty ? "对方没有推流" : note))
            }
            running = false
            guardTask?.cancel(); guardTask = nil
        }
    }

    /// 直播通道连不上时说清楚是谁的问题：再用普通 HTTPS 访问一下云盘首页。
    /// 云盘在家里电脑上，经 Tailscale Funnel 开到公网；电脑关机、睡着、Tailscale 掉线时，
    /// Funnel 的入口握到一半就断，iPhone 报的是「A TLS error caused the secure connection to fail」，看不出原因。
    private static func explain(_ error: Error, base: String) async -> String {
        let raw = error.localizedDescription
        guard let url = URL(string: base) else { return "连不上直播通道：\(raw)" }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.httpMethod = "GET"
        if let r = try? await URLSession.shared.data(for: req), r.1 is HTTPURLResponse {
            return "连不上直播通道（云盘本身能打开）：\(raw)"
        }
        return "连不上云盘：家里那台电脑可能关机、睡着了，或者 Tailscale 掉线了。（\(raw)）"
    }

    private func openSocket(base: String, token: String, room: String) -> URLSessionWebSocketTask? {
        let wsBase = base.hasPrefix("https") ? "wss" + base.dropFirst(5) : "ws" + base.dropFirst(4)
        guard var c = URLComponents(string: wsBase + "/api/agent/v1/stream") else { return nil }
        c.queryItems = [URLQueryItem(name: "role", value: "sub"), URLQueryItem(name: "ack", value: "1"),
                        URLQueryItem(name: "window", value: "8"), URLQueryItem(name: "room", value: room)]
        guard let url = c.url else { return nil }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let ws = URLSession.shared.webSocketTask(with: req)
        ws.maximumMessageSize = 2 << 20
        ws.resume()
        return ws
    }

    /// 收：第 1 字节是类型。1 = 画面（旧）[1][角度/90][JPEG]；3 = 画面带时间戳 [3][角度/90][时间 8 字节][JPEG]；
    /// 4 = H.264 [4][角度/90][时间 8 字节][标志][Annex-B]；2 = 声音 [2][格式][时间 8 字节][μ-law]（格式 1 = 16 kHz，2 = 8 kHz）。
    /// 每收到一帧画面马上回 ok（不等解码），服务端才接着发；声音不用回。
    private func receiveLoop(_ first: URLSessionWebSocketTask, _ g: Int) async {
        var ws = first
        var seenPub = false
        while live(g) {
            let msg: URLSessionWebSocketTask.Message
            do { msg = try await ws.receive() } catch {
                guard live(g) else { return }
                // 换了连接（切到 Wi-Fi 直连了）：接着收新的
                if let s = socket, s !== ws { ws = s; continue }
                // 直连断了（离开了 Wi-Fi）：先换中转，不行再换回服务器；中转断了也换回服务器
                if route == Self.direct, relayOK, let r = await tryRelay(g) { ws = r; continue }
                if route == Self.direct || route == Self.viaRelay, let back = await backToServer(g) { ws = back; continue }
                // 这台手机和服务器之间的连接断了（不是对方不推了：对方不推时服务端会先说 {"pub":false}，连接还在）
                guard live(g) else { return }
                endWhy = "这台手机的连接断了（\(error.localizedDescription)），不是对方那头的问题"
                return
            }
            guard live(g) else { return }
            let arrived = LiveClock.nowMs()
            lastDataAt = Date()
            switch msg {
            case .data(let d):
                guard d.count > 2 else { continue }
                count(d.count)
                let kind = d[d.startIndex]
                if kind == 2 {
                    if learn, !heard { heard = true; if silent { setSilent(false) } }
                    guard withAudio, let audio, d.count > 10 else { continue }
                    let ts = d.liveTimestamp(at: 2)
                    audioSeen = true
                    timeline.observe(senderMs: ts, arrivedMs: arrived)
                    guard let at = timeline.playout(ts) else { continue }
                    let rate: Double = d[d.startIndex + 1] == 2 ? 8000 : 16000
                    audio.schedule(ulaw: d.subdata(in: (d.startIndex + 10)..<d.endIndex), rate: rate, at: at)
                    continue
                }
                guard kind == 1 || kind == 3 || kind == 4 else { continue }
                ws.send(.string("ok")) { _ in }
                lastVideoAt = Date()
                if firstVideoAt == nil { firstVideoAt = lastVideoAt }
                if learn, !heard, !silent, let t = firstVideoAt, lastVideoAt.timeIntervalSince(t) > 10 { setSilent(true) }
                let head = kind == 4 ? 11 : (kind == 3 ? 10 : 2)
                guard d.count > head else { continue }
                var at: Double?
                if kind != 1, withAudio {
                    let ts = d.liveTimestamp(at: 2)
                    // 还没收到声音时先拿画面对表；有声音了只看声音
                    if !audioSeen { timeline.observe(senderMs: ts, arrivedMs: arrived) }
                    at = timeline.playout(ts)
                }
                let rot = Int(d[d.startIndex + 1]) * 90
                let payload = d.subdata(in: (d.startIndex + head)..<d.endIndex)
                let h264 = kind == 4
                let key = h264 && (d[d.startIndex + 10] & 1) == 1
                // 解得跟不上（排了太多）：JPEG 直接丢这一帧；H.264 丢到下一个关键帧（后面的帧要靠前面的）
                if decoding >= 24 && !key {
                    if h264 { needKey = true }
                    continue
                }
                if h264 {
                    if needKey && !key { continue }
                    if key { needKey = false }
                    if codec != "H.264" { codec = "H.264" }
                } else if codec != "JPEG" { codec = "JPEG" }
                decoding += 1
                let prev = decodeTail
                let dec = decoder   // 按顺序一帧帧解（H.264 后面的帧要靠前面的）
                decodeTail = Task { [weak self] in
                    await prev?.value
                    let img: UIImage? = h264
                        ? await Task.detached { dec.decode(payload).map { UIImage(cgImage: $0) } }.value
                        : await Task.detached { UIImage(data: payload)?.preparingForDisplay() }.value
                    guard let self, self.gen == g else { return }
                    self.decoding -= 1
                    guard self.running, let img else { return }
                    let shown = self.rotated(img, rot)
                    // 声音中途关了：排着等播的不用等了，直接显示
                    if let at, self.withAudio {
                        self.pending.append((at, shown))
                        if self.pending.count > 30 { self.pending.removeFirst(self.pending.count - 30) }
                    } else {
                        self.show(shown)
                    }
                }
            case .string(let t):
                if t.contains("\"pub\":true") {
                    seenPub = true
                    if pubGone {   // 推流端回来了：从它的关键帧重新开始，时间线重新对表
                        pubGone = false
                        switched()
                        if frame == nil { note = "对方那头回来了，等画面…" }
                    } else if frames == 0 { note = "对方开始推流了…" }
                }
                else if t.contains("\"pub\":false"), seenPub {   // 推流端断开
                    // 中转上的推流断了：对方可能还连着家里电脑，换回去试试
                    if route == Self.viaRelay, let back = await backToServer(g) { ws = back; continue }
                    // 不马上结束：连接留着，等对方回来，不回来就重新叫它推流（见 watchdog）
                    pubGone = true
                    continue
                }
            @unknown default:
                continue
            }
        }
    }

    /// 对方那头出了问题不马上结束，以前一断就是「直播结束」，对方那边没人看了也就停了，一点小毛病就整路断掉：
    /// - 推流端断开（{"pub":false}）：先等 8 秒看它自己回不回来，不回来就重新发一次直播指令（同一个房间）；
    /// - 推流端还连着，但 10 秒没来一帧画面（比如对方和摄像头之间断了）：马上重新发一次直播指令。
    /// 重发后 20 秒还没画面才结束，结束时说清楚是对方那头的问题还是这台手机收不到东西。
    /// 画面一来就算好了，下次出问题再重来一遍（对方隔一阵断一次也能接着看）。
    private func watchdog(_ g: Int) {
        guardTask?.cancel()
        guardTask = Task { [weak self] in
            var troubleAt: Date?
            var resentAt: Date?
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self, self.live(g) else { return }
                let now = Date()
                let stalled = self.frames > 0 && now.timeIntervalSince(self.lastVideoAt) > 10
                guard self.pubGone || stalled else { troubleAt = nil; resentAt = nil; continue }
                if now < self.blipUntil { continue }   // 刚改了门铃设置，断一下是正常的，等它自己回来
                let since = troubleAt ?? now
                if troubleAt == nil {
                    troubleAt = now
                    // 清掉定住的画面，让人看到现在在干什么（快照用 lastFrame）
                    self.frame = nil
                    self.note = self.pubGone ? "对方那头断开了，等它回来…" : "对方那头没画面了，重新叫它推流…"
                }
                if resentAt == nil {
                    guard stalled || now.timeIntervalSince(since) >= 8 else { continue }
                    resentAt = now
                    self.resend(g)
                } else if let r = resentAt, now.timeIntervalSince(r) >= 20 {
                    // 声音、文字一直在来：连接是好的，是对方那头不出画面
                    let linkAlive = now.timeIntervalSince(self.lastDataAt) < 5
                    self.note = self.pubGone
                        ? "对方那头断开了，重新叫它推流也没回来（是对方那头的问题，不是这台手机的网络）"
                        : (linkAlive ? "对方那头一直没画面，重新叫它推流也没恢复（是对方那头的问题，连接是好的）"
                                     : "画面和声音都停了，重新叫对方推流也没恢复（可能是这台手机的网络，也可能是对方那头）")
                    self.stop()
                    return
                }
            }
        }
    }

    /// 重新叫对方推流：照发一次直播指令（同一个房间，换个 id）。对方回 ok:false 就结束，说它回的话。
    private func resend(_ g: Int) {
        guard !liveCmd.isEmpty, !target.isEmpty else { return }
        let s = Store.shared
        let relay = RemoteRelay(base: s.cloudURL, token: s.cloudToken)
        let dev = target
        let id = idString()
        var cmd = liveCmd
        cmd["id"] = id
        let send = cmd
        note = pubGone ? "对方那头断开了，重新叫它推流…" : "对方那头没画面了，重新叫它推流…"
        switched()   // 对方重新开始推，从它的关键帧开始解
        Task { [weak self] in
            do { try await relay.post(RemoteBox.inbox(dev), send) } catch {
                guard let self, self.live(g) else { return }
                self.note = "重新叫对方推流没发出去：\(error.localizedDescription)"
                return   // 等 watchdog 到时间结束
            }
            let r = (try? await relay.wait(RemoteBox.receipt(dev, id), seconds: 20))?.first
            guard let self, self.live(g), let r, (r["ok"] as? Bool) == false else { return }
            self.note = "重新叫对方推流，对方回：" + ((r["text"] as? String) ?? "没开始推流")
            self.stop()
        }
    }

    /// 同一个 Wi-Fi：直接连对方手机（ws://局域网地址），连上了就把经服务器的那条关掉。
    private func tryDirect(_ addrs: [String], _ g: Int) async {
        for a in addrs {
            guard var c = URLComponents(string: "ws://\(a)/stream") else { continue }
            c.queryItems = [URLQueryItem(name: "room", value: room), URLQueryItem(name: "ack", value: "1"),
                            URLQueryItem(name: "window", value: "8")]
            guard let url = c.url else { continue }
            let ws = URLSession.shared.webSocketTask(with: url)
            ws.maximumMessageSize = 2 << 20
            ws.resume()
            guard live(g), case .string(let t)? = await firstMessage(ws, timeout: 2.5), t.contains("\"pub\":true"), live(g) else {
                ws.cancel()
                guard live(g) else { return }
                continue
            }
            let old = socket
            socket = ws
            route = Self.direct
            switched()   // 直连从关键帧重新开始
            old?.cancel(with: .goingAway, reason: nil)
            return
        }
    }

    /// Hugging Face 中转：向家里电脑要一张看的通行证，连中转上同一个房间；对方在推（{"pub":true}）就换过去，
    /// 把经服务器的那条关掉（服务器那边没人看了，对方就不往电脑发了）。连不上返回 nil，接着用原来那条。
    private func tryRelay(_ g: Int) async -> URLSessionWebSocketTask? {
        let s = Store.shared
        guard var c = URLComponents(string: s.cloudURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/api/agent/v1/stream/relay") else { return nil }
        c.queryItems = [URLQueryItem(name: "role", value: "sub"), URLQueryItem(name: "room", value: room)]
        guard let ticketURL = c.url else { return nil }
        var req = URLRequest(url: ticketURL, timeoutInterval: 10)
        req.setValue("Bearer \(s.cloudToken)", forHTTPHeaderField: "Authorization")
        guard let r = try? await URLSession.shared.data(for: req),
              (r.1 as? HTTPURLResponse)?.statusCode == 200,
              let obj = (try? JSONSerialization.jsonObject(with: r.0)) as? [String: Any],
              let u = obj["url"] as? String,
              let url = URL(string: u + "&ack=1&window=8"), live(g) else { return nil }
        let ws = URLSession.shared.webSocketTask(with: url)
        ws.maximumMessageSize = 2 << 20
        ws.resume()
        guard case .string(let t)? = await firstMessage(ws, timeout: 8), t.contains("\"pub\":true"), live(g) else {
            ws.cancel(); return nil
        }
        let old = socket
        socket = ws
        route = Self.viaRelay
        switched()   // 从关键帧重新开始
        old?.cancel(with: .goingAway, reason: nil)
        return ws
    }

    /// 直连断了：用同一个房间重新连服务器（对方还连着服务器）。
    private func backToServer(_ g: Int) async -> URLSessionWebSocketTask? {
        let s = Store.shared
        guard let ws = openSocket(base: s.cloudURL, token: s.cloudToken, room: room) else { return nil }
        guard await firstMessage(ws, timeout: 8) != nil, live(g) else { ws.cancel(); return nil }
        socket = ws
        route = Self.viaServer
        switched()
        return ws
    }

    /// 换了一条路（直连 / 中转 / 服务器）：解码从下一个关键帧重新开始；
    /// 时间线也重新对表——新路的延迟和原来不一样，不重对的话新路慢了，声音一包包全被当成「过时了」丢掉，
    /// 要好几秒才慢慢跟上（换路后一阵没声音、画面一顿一顿）
    private func switched() {
        decoder = LiveH264Decoder()
        timeline = LiveTimeline(delay: timeline.delay)
        audioSeen = false
    }

    /// 等第一条消息，超时返回 nil（超时会断开这条连接）。
    private func firstMessage(_ ws: URLSessionWebSocketTask, timeout: Double) async -> URLSessionWebSocketTask.Message? {
        // 注意：收到消息后会取消这个计时器，被取消时 sleep 会提前返回，这时绝不能断开连接
        // （以前就是这里把刚连上的 Wi-Fi 直连和换回的服务器连接都断掉了，直播一帧都收不到）
        let timer = Task {
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            if !Task.isCancelled { ws.cancel() }
        }
        defer { timer.cancel() }
        return try? await ws.receive()
    }

    /// 网速：每秒算一次收到多少 kbps。
    private func count(_ n: Int) {
        bytes.n += n
        let dt = Date().timeIntervalSince(bytes.t)
        guard dt >= 1 else { return }
        kbps = Int(Double(bytes.n) * 8 / dt / 1000)
        bufferMs = withAudio ? Int(timeline.delay) : 0
        bytes = (Date(), 0)
    }

    /// 有声音时：把到了播放时间的最新一帧显示出来，更早的扔掉。
    private func showDue() {
        let now = LiveClock.nowMs()
        guard let i = pending.lastIndex(where: { $0.at <= now }) else { return }
        show(pending[i].img)
        pending.removeFirst(i + 1)
    }

    private func show(_ img: UIImage) {
        frame = img
        lastFrame = img
        frames += 1
        note = ""
        window.n += 1
        if Date().timeIntervalSince(window.t) >= 1 { fps = window.n; window = (Date(), 0) }
    }

    /// 旧服务端：即时信箱一帧帧长轮询。
    private func relayFallback(relay: RemoteRelay, dev: String, cmd: [String: Any], _ g: Int) async {
        do { try await relay.post(RemoteBox.inbox(dev), cmd) } catch {
            guard live(g) else { return }
            note = RemoteRelay.missing(error) ? "云盘服务端还不支持实时画面" : "发起失败：\(error.localizedDescription)"
            return
        }
        guard live(g) else { return }
        note = "服务端还没有直播通道，用旧方式（较慢，最多 60 秒）…"
        let end = Date().addingTimeInterval(72)
        while live(g) && Date() < end {
            let msgs = (try? await relay.wait(RemoteBox.video(dev), seconds: 15)) ?? []
            guard live(g) else { return }
            if let last = msgs.last, let b64 = last["jpg"] as? String,
               let data = Data(base64Encoded: b64), let img = UIImage(data: data) {
                frame = rotated(img, (last["rot"] as? Int) ?? 0)
                frames += msgs.count
                window.n += msgs.count
                if Date().timeIntervalSince(window.t) >= 1 { fps = window.n; window = (Date(), 0) }
            }
        }
        if live(g) { note = "直播结束" }
    }

    /// 直播中调参数（lens / width / quality / fps / exposure / zoom / torch），对方回的话放进 tip。
    func adjust(_ changes: [String: Any]) {
        guard running, !target.isEmpty else { return }
        if changes["codec"] != nil {
            guard serverH264 else { tip = "云盘服务端还不能转 H.264，只能用 JPEG"; return }
            askedH264 = (changes["codec"] as? String) == "h264"
        }
        let s = Store.shared
        let relay = RemoteRelay(base: s.cloudURL, token: s.cloudToken)
        let dev = target
        let id = idString()
        var cmd = changes
        cmd["id"] = id; cmd["do"] = "video_set"
        cmd["pair"] = s.pair(for: dev)
        let send = cmd
        tip = "调整中…"
        Task {
            do { try await relay.post(RemoteBox.inbox(dev), send) } catch { tip = "没发出去：\(error.localizedDescription)"; return }
            let r = (try? await relay.wait(RemoteBox.receipt(dev, id), seconds: 15))?.first
            let said = (r?["text"] as? String) ?? "对方没回话"
            tip = said
            try? await Task.sleep(nanoseconds: 4_000_000_000)   // 看一眼就收起来，别一直挡着画面
            if tip == said { tip = "" }
        }
    }

    /// 现在在不在播对方的声音（对讲时先关掉，说完再开回来）
    var playingSound: Bool { withAudio }

    /// 直播中开关声音（只换本机播不播，不重新连）。开播时没向对方要声音的做不到，返回 false。
    @discardableResult
    func setSound(_ on: Bool) -> Bool {
        guard running, audioRequested else { return false }
        wanted = on
        let on = on && !silent
        if on != withAudio { if on { enableAudio() } else { disableAudio() } }
        return true
    }

    private static func silentKey(_ name: String) -> String { "cam.silent." + name }
    /// 上次认出来的（一打开就不摆喇叭，不用再等 10 秒）
    func recall(_ name: String) { silent = UserDefaults.standard.bool(forKey: Self.silentKey(name)) }

    private func setSilent(_ v: Bool) {
        silent = v
        UserDefaults.standard.set(v, forKey: Self.silentKey(target))
        if v { if withAudio { disableAudio() } } else if wanted, !withAudio { enableAudio() }
    }

    /// 开始播声音：声音和画面按同一条时间线播（见 RemoteAV.swift）
    private func enableAudio() {
        withAudio = true
        timeline = LiveTimeline(delay: 200); audioSeen = false; pending = []
        audio = try? LiveAudio()
        audio?.volume = muted ? 0 : 1
        display?.cancel()
        let g = gen
        display = Task { [weak self] in
            // 关声音时会取消这个循环：被取消后 sleep 马上返回，不看 isCancelled 就会空转卡住主线程
            while !Task.isCancelled, let self, self.live(g) {
                self.showDue()
                try? await Task.sleep(nanoseconds: 15_000_000)
            }
        }
    }

    /// 不播声音了：画面改成一到就显示（延迟最低）
    private func disableAudio() {
        withAudio = false
        display?.cancel(); display = nil
        audio?.stop(); audio = nil
        if let last = pending.last { show(last.img) }
        pending = []
        bufferMs = 0
    }

    func stop() {
        gen += 1
        running = false
        display?.cancel(); display = nil
        guardTask?.cancel(); guardTask = nil
        decodeTail = nil
        audio?.stop(); audio = nil
        pending = []
        socket?.cancel(with: .goingAway, reason: nil); socket = nil
        task?.cancel(); task = nil
    }

    private func idString() -> String {
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss-"
        return f.string(from: Date()) + String(UUID().uuidString.prefix(6))
    }

    /// 按被控端给的角度转正（在 iPhone 上转很便宜，不动那台老手机的 CPU）
    private func rotated(_ img: UIImage, _ rot: Int) -> UIImage {
        guard let cg = img.cgImage else { return img }
        let o: UIImage.Orientation = switch ((rot % 360) + 360) % 360 {
            case 90: .right
            case 180: .down
            case 270: .left
            default: .up
        }
        return UIImage(cgImage: cg, scale: img.scale, orientation: o)
    }
}
