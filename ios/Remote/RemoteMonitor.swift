import Combine
import Foundation
import UIKit

// 移动侦测（被控端是安卓 0.8+）：开关、灵敏度、只看哪块区域、录多久、Telegram 提醒、备份；看录好的事件、回放、存相册。
// 侦测在安卓手机上跑，录像先存在那台手机上，再慢慢备份到云盘；这边只是发指令（即时信箱）、看结果。
// 声音监听（安卓 0.41+）：平时只听不录，有声音才录一段（只有声音，.wav），和录像放在同一个列表里。
// 首页、动态、设备页看的是同一份列表（App/Records.swift 的 RecordHub）；设置页在 App/MonitorSettings.swift。

struct MonitorEvent: Identifiable {
    let name: String
    let at: Date
    let dur: Int        // 毫秒
    let motions: Int
    let video: Bool
    let uploaded: String
    let size: Int
    let labels: String  // 认出来在动的是什么（「人×2、猫」），安卓 0.12+，认不出来是空
    let sound: Bool     // 声音监听录的一段（只有声音，.wav），安卓 0.41+
    let thumb: UIImage?
    /// 家里电脑看过画面：有人 true、没人 false；没看过是 nil，就按 labels 算
    var person: Bool? = nil
    /// 小图在云盘里的路径（监控给的是路径，不是图），显示的时候再去取，见 EventPics
    var pic = ""
    /// 有没有能放的文件（视频或者录音）
    var hasMedia: Bool { video || sound }
    var id: String { name }
}

@MainActor
final class RemoteMonitor: ObservableObject {
    @Published var on = false
    @Published var sensitivity = 50.0
    @Published var regions: [CGRect] = []     // 转正后的画面上，0…1
    @Published var pre = 5
    @Published var post = 15
    @Published var notify = true
    @Published var people = false             // 只在认出人时提醒（安卓 0.12+）
    @Published var cooldown = 5
    @Published var audio = true
    @Published var upload = true
    @Published var lens = "back"
    @Published var width = 640
    @Published var eco = true                 // 省电侦测（安卓 0.14+）
    @Published var engine = "kotlin"          // 侦测引擎（安卓 0.29+）：kotlin 基准 / native C++ 超低功耗 / ab 两个对比
    // 声音监听（安卓 0.41+）：和移动侦测各开各的
    @Published var sound = false
    @Published var soundSens = 50.0
    @Published var soundPre = 3
    @Published var soundPost = 10
    @Published var soundNotify = false

    @Published private(set) var loaded = false
    @Published private(set) var inflight = 0   // 几条指令在等回执（可以同时好几条）
    var busy: Bool { inflight > 0 }
    @Published private(set) var note = ""
    @Published private(set) var opening = ""   // 正在打开的那一段（列表里那一行转圈、下面显示进度）
    @Published private(set) var statusLine = ""
    @Published private(set) var telegram = ""
    @Published private(set) var backup = ""
    @Published private(set) var objects = ""   // 对方能认东西时是模型名（FastestDet），不能是空
    @Published private(set) var engineLine = "" // 侦测引擎的实测（安卓 0.29+）
    @Published private(set) var hasEngine = false // 对方认得 engine 字段（0.29 以上）
    @Published private(set) var hasSound = false  // 对方有声音监听（0.41 以上）
    @Published private(set) var soundLine = ""    // 声音监听现在的状态（在不在听、音量、底噪）
    @Published private(set) var events: [MonitorEvent] = []
    @Published private(set) var moreEvents = false

    private(set) var target = ""

    @Published private(set) var listed = false   // 列表问到过
    @Published private(set) var failed = false   // 最近一次没问到
    private var askedAt = Date.distantPast
    private var asking: Task<Bool, Never>?
    private var askingMore = false
    private var recalled = false

    func use(_ t: String) { if t != target { target = t; loaded = false; events = [] } }

    /// 演示模式（截图用）：放几段假的录像
    func demo(_ list: [MonitorEvent]) { events = list.sorted { $0.at > $1.at }; loaded = true; listed = true }

    /// 发一条指令，等回执（即时信箱）。
    func call(_ action: String, _ extra: [String: Any] = [:], wait: Int = 30) async -> [String: Any]? {
        let s = Store.shared
        let dev = target.trimmingCharacters(in: .whitespaces)
        guard !dev.isEmpty else { note = "先填要控制的设备名"; return nil }
        guard !s.cloudToken.isEmpty else { note = "先在设置里填小橘云盘令牌"; return nil }
        let cf = CloudFiles(base: s.cloudURL.isEmpty ? Store.defaultCloudURL : s.cloudURL,
                            readToken: s.cloudToken, writeToken: s.cloudToken)
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss-"
        let id = f.string(from: Date()) + String(UUID().uuidString.prefix(6))
        var cmd = extra
        cmd["id"] = id; cmd["do"] = action
        cmd["pair"] = s.pair(for: dev)
        do {
            try await cf.relaySend(RemoteBox.inbox(dev), cmd)
            await RemoteBackup.refreshOnce(dev, cf)
        } catch {
            // 云盘连不上：改走备用通道（ntfy.sh，加密，见 RemoteBackup）
            guard let info = RemoteBackup.info(dev) else { note = "发送失败：\(error.localizedDescription)"; return nil }
            let sent = Date()
            do { try await RemoteBackup.send(info, cmd) } catch {
                note = "发送失败：云盘和备用通道都连不上"; return nil
            }
            note = "云盘连不上，走的备用通道"
            if let r = await RemoteBackup.wait(info, id: id, since: sent,
                                               deadline: Date().addingTimeInterval(TimeInterval(wait) + RemoteBackup.extraWait)) { return r }
            note = "云盘连不上，走备用通道也没等到它回话"
            return nil
        }
        let deadline = Date().addingTimeInterval(TimeInterval(wait))
        while Date() < deadline {
            let left = max(1, min(25, Int(deadline.timeIntervalSinceNow)))
            if let r = (try? await cf.relayWait(RemoteBox.receipt(dev, id), seconds: left))?.first { return r }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        note = DeviceStore.shared.device(dev)?.kind == .camera ? "家里电脑没回话" : "它没回话：看看那台手机开着没有、联网没有"
        return nil
    }

    func refresh() async {
        inflight += 1; defer { inflight -= 1 }
        guard let r = await call("monitor_status") else { return }
        take(r)
        loaded = true
    }

    /// 打开 / 关闭 / 改设置：把这边的设置全发过去。
    /// 返回对方存没存上
    @discardableResult
    func save(turnOn: Bool? = nil, soundOn: Bool? = nil) async -> Bool {
        inflight += 1; defer { inflight -= 1 }
        var cmd: [String: Any] = [
            "sensitivity": Int(sensitivity), "pre": pre, "post": post, "notify": notify, "people": people, "cooldown": cooldown,
            "audio": audio, "upload": upload, "lens": lens, "width": width, "eco": eco, "engine": engine,
            "regions": regions.map { [$0.minX, $0.minY, $0.width, $0.height] },
        ]
        cmd["on"] = turnOn ?? on
        // 声音监听的设置一起发（老版本的安卓不认这几个字段，会当没看见）
        cmd["sound"] = soundOn ?? sound
        cmd["sound_sens"] = Int(soundSens); cmd["sound_pre"] = soundPre; cmd["sound_post"] = soundPost
        cmd["sound_notify"] = soundNotify
        guard let r = await call("monitor", cmd) else { return false }
        take(r)
        return (r["ok"] as? Bool) != false
    }

    private func take(_ r: [String: Any]) {
        note = (r["text"] as? String) ?? ""
        if (r["ok"] as? Bool) == false { return }
        guard let st = r["status"] as? [String: Any] else { return }
        if let m = st["monitor"] as? [String: Any] {
            on = (m["on"] as? Bool) ?? false
            sensitivity = Double((m["sensitivity"] as? Int) ?? 50)
            pre = (m["pre"] as? Int) ?? 5
            post = (m["post"] as? Int) ?? 15
            notify = (m["notify"] as? Bool) ?? true
            people = (m["people"] as? Bool) ?? false
            cooldown = (m["cooldown"] as? Int) ?? 5
            audio = (m["audio"] as? Bool) ?? true
            upload = (m["upload"] as? Bool) ?? true
            lens = (m["lens"] as? String) ?? "back"
            width = (m["width"] as? Int) ?? 640
            eco = (m["eco"] as? Bool) ?? true
            hasEngine = m["engine"] != nil
            hasSound = m["sound"] != nil
            sound = (m["sound"] as? Bool) ?? false
            soundSens = Double((m["sound_sens"] as? Int) ?? 50)
            soundPre = (m["sound_pre"] as? Int) ?? 3
            soundPost = (m["sound_post"] as? Int) ?? 10
            soundNotify = (m["sound_notify"] as? Bool) ?? false
            engine = (m["engine"] as? String) ?? "kotlin"
            regions = ((m["regions"] as? [[Double]]) ?? []).compactMap { a in
                a.count == 4 ? CGRect(x: a[0], y: a[1], width: a[2], height: a[3]) : nil
            }
        }
        var parts: [String] = []
        switch (st["stage"] as? String) ?? "" {
        case "watch": parts.append("省电守望中")
        case "record": parts.append((st["recording"] as? Bool) == true ? "正在录" : "开着编码器（不省电）")
        default: if (st["recording"] as? Bool) == true { parts.append("正在录") }
        }
        if let ma = st["current_ma"] as? Int, ma > 0 { parts.append("电流约 \(ma) mA") }
        parts.append("今天 \((st["today"] as? Int) ?? 0) 段")
        parts.append("手机上共 \((st["events"] as? Int) ?? 0) 段（\((st["storage_mb"] as? Int) ?? 0) MB，还剩 \((st["free_mb"] as? Int) ?? 0) MB）")
        if let p = st["pending"] as? Int, p > 0 { parts.append("\(p) 段等着备份") }
        if on, let sc = st["score"] as? Double { parts.append(String(format: "画面变化 %.1f%%", sc * 100)) }
        statusLine = parts.joined(separator: " · ")
        telegram = (st["telegram"] as? String) ?? ""
        backup = (st["backup"] as? String) ?? ""
        objects = (st["objects"] as? String) ?? ""
        engineLine = Self.engineText(st["engine"] as? [String: Any])
        soundLine = Self.soundText(st["sound"] as? [String: Any])
        if let n = st["codec_note"] as? String, !n.isEmpty { note += "\n\(n)" }
    }

    /// 声音监听现在怎么样：在不在听、正在录没有、音量和底噪（分贝，比底噪高出门槛才算有声音）。
    static func soundText(_ s: [String: Any]?) -> String {
        guard let s = s, (s["on"] as? Bool) == true else { return "" }
        guard (s["listening"] as? Bool) == true else { return "麦克风还没开（被别的占着，或者没有麦克风权限）" }
        var p: [String] = [(s["recording"] as? Bool) == true ? "正在录" : "正在听"]
        if let l = s["level"] as? Int, let f = s["floor"] as? Int {
            p.append("现在音量 \(l)、底噪 \(f)")
            if let m = s["margin"] as? Int { p.append("比底噪高 \(m) 才录") }
        }
        return p.joined(separator: " · ")
    }

    /// 侦测引擎的实测写成一句话：报了几次、过滤掉几次、待命时相机实际帧率、App 的 CPU、掉电速度、对比结果。
    static func engineText(_ e: [String: Any]?) -> String {
        guard let e = e, let name = e["engine"] as? String else { return "" }
        var p: [String] = [name == "native" ? "C++ 引擎" : name == "ab" ? "C++ 和 Kotlin 对比" : "Kotlin 引擎"]
        if let m = e["since_min"] as? Int { p.append("开了 \(m) 分钟") }
        if let n = e["events"] as? Int { p.append("报了 \(n) 次") }
        if let f = e["filtered"] as? Int, f > 0 { p.append("过滤掉 \(f) 次") }
        if let s = e["standby_sensor_fps"] as? Double, let l = e["standby_looks_per_s"] as? Double {
            p.append(String(format: "待命时相机每秒出 %.1f 帧、看 %.1f 帧", s, l))
        }
        if let c = e["app_cpu_pct"] as? Double { p.append(String(format: "App CPU %.1f%%", c)) }
        if let b = e["battery_pct_per_h"] as? Double { p.append(String(format: "每小时掉电 %.1f%%", b)) }
        if let ab = e["ab"] as? [String: Any] {
            p.append("两个都发现 \((ab["both"] as? Int) ?? 0) 次、只有 C++ \((ab["native_only"] as? Int) ?? 0) 次、只有 Kotlin \((ab["kotlin_only"] as? Int) ?? 0) 次")
        }
        if let note = e["note"] as? String, !note.isEmpty { p.append(note) }
        return p.joined(separator: " · ")
    }

    // MARK: 列表

    /// 先把上次看到的几条摆出来，不用等
    func recall() {
        guard !recalled, !Demo.on else { return }
        recalled = true
        guard events.isEmpty, let d = try? Data(contentsOf: feedURL),
              let list = (try? JSONSerialization.jsonObject(with: d)) as? [[String: Any]] else { return }
        events = Self.parse(list)
    }

    /// 太久没问了才问一次最新的；正在问就等那一次
    @discardableResult
    func fresh(_ maxAge: TimeInterval = 45) async -> Bool {
        guard !Demo.on else { return true }
        recall()
        if let t = asking { return await t.value }
        guard Date().timeIntervalSince(askedAt) >= maxAge else { return !failed }
        return await loadEvents()
    }

    @discardableResult
    func loadEvents(more: Bool = false) async -> Bool {
        guard !Demo.on else { return true }
        if more {
            guard !askingMore else { return false }
            askingMore = true; defer { askingMore = false }
            return await ask(more: true)
        }
        if let t = asking { return await t.value }
        let t = Task { await self.ask(more: false) }   // 页面关了也问完，别的页还要用
        asking = t
        let ok = await t.value
        asking = nil
        return ok
    }

    private func ask(more: Bool) async -> Bool {
        inflight += 1; defer { inflight -= 1 }
        var extra: [String: Any] = ["limit": 30]
        if more, let last = events.last { extra["before"] = last.name }
        let r = await call("events", extra)
        askedAt = Date()
        guard let r, let list = r["events"] as? [[String: Any]] else {
            if let r, RemoteControl.lacks(r) {   // 这台只有画面，不记录像：不算没问到
                Self.setNone(target, true)
                failed = false; events = []; moreEvents = false; note = ""
                return true
            }
            failed = true
            if let r { note = (r["text"] as? String) ?? "对方没给列表" }
            return false
        }
        failed = false
        Self.setNone(target, false)
        let got = Self.merge(old: events, page: Self.parse(list), older: more,
                             hasMore: (r["more"] as? Bool) ?? (list.count >= 30))
        events = got.events
        if let m = got.more { moreEvents = m }
        listed = true
        note = ""
        if !more { keep(list) }
        return true
    }

    /// 这台说过它不记录像（只有实时画面的摄像头）。以后它能记了，打开设备页一问就改回来
    nonisolated static func hasNone(_ name: String) -> Bool { UserDefaults.standard.bool(forKey: "cam.norecord." + name) }
    private static func setNone(_ name: String, _ v: Bool) {
        if hasNone(name) != v { UserDefaults.standard.set(v, forKey: "cam.norecord." + name) }
    }

    /// 新的一页并进来：以前翻出来的还留着；这页管到的时间里对方没有的就是删掉了。
    /// 返回的 more 是 nil：后面还有没有更早的，还按以前知道的算
    nonisolated static func merge(old: [MonitorEvent], page: [MonitorEvent], older: Bool,
                                  hasMore: Bool) -> (events: [MonitorEvent], more: Bool?) {
        let names = Set(page.map(\.name))
        var rest: [MonitorEvent] = []
        if older {
            rest = old.filter { !names.contains($0.name) }
        } else if hasMore, let end = page.map(\.at).min() {
            rest = old.filter { $0.at < end && !names.contains($0.name) }
        }
        let all = (page + rest).sorted { $0.at > $1.at }
        return (all, older || rest.isEmpty ? hasMore : nil)
    }

    /// 一页页往前翻，翻到这个时间为止
    func back(to day: Date, pages: Int = 6) async {
        var left = pages
        while left > 0, moreEvents, let last = events.last, last.at > day {
            left -= 1
            guard await loadEvents(more: true) else { return }
        }
    }

    /// 把今天的都问来：动静多的时候一页 30 条不够，早一点来的人会漏掉
    func today(_ maxAge: TimeInterval = 45) async {
        guard !Demo.on else { return }
        guard await fresh(maxAge) else { return }
        await back(to: Calendar.current.startOfDay(for: Date()), pages: 5)
    }

    private var feedURL: URL { Storage.folder("feed").appendingPathComponent(Storage.safe(target) + ".json") }

    private func keep(_ list: [[String: Any]]) {
        guard let d = try? JSONSerialization.data(withJSONObject: Array(list.prefix(12))) else { return }
        let url = feedURL
        Task.detached { try? d.write(to: url, options: .atomic) }
    }

    /// 重新拉最新一页，找同一段（看它传上云盘没有），顺便更新列表里的这一条
    private func latest(_ e: MonitorEvent) async -> MonitorEvent? {
        guard let r = await call("events", ["limit": 30]), let list = r["events"] as? [[String: Any]],
              let new = Self.parse(list).first(where: { $0.name == e.name }) else { return nil }
        if let i = events.firstIndex(where: { $0.name == e.name }) { events[i] = new }
        return new
    }

    nonisolated static func parse(_ list: [[String: Any]]) -> [MonitorEvent] {
        list.map { o -> MonitorEvent in
            let t = (o["thumb"] as? String) ?? ""
            let path = [".jpg", ".jpeg", ".png", ".webp"].contains { t.lowercased().hasSuffix($0) }
            let thumb = path ? nil : Data(base64Encoded: t).flatMap { UIImage(data: $0) }
            let at = Date(timeIntervalSince1970: ((o["at"] as? NSNumber)?.doubleValue ?? 0) / 1000)
            return MonitorEvent(name: (o["name"] as? String) ?? "", at: at, dur: (o["dur"] as? NSNumber)?.intValue ?? 0,
                                motions: (o["motions"] as? Int) ?? 1, video: (o["video"] as? Bool) ?? false,
                                uploaded: (o["uploaded"] as? String) ?? "", size: (o["size"] as? Int) ?? 0,
                                labels: (o["labels"] as? String) ?? "", sound: (o["sound"] as? Bool) ?? false, thumb: thumb,
                                person: o["person"] as? Bool, pic: path ? t : "")
        }
    }

    /// 点开一段：备份过的视频有中转就直接返回中转地址（边下边放，不用等整段下完），
    /// 别的照旧下到本机（fetch）。返回 nil 表示打不开，原因在 note。
    func open(_ e: MonitorEvent) async -> URL? {
        opening = e.name; defer { opening = "" }
        if e.video, !e.sound, !e.uploaded.isEmpty, !FileManager.default.fileExists(atPath: localURL(e).path) {
            note = "问云盘要中转地址…"
            let s = Store.shared
            let cf = CloudFiles(base: s.cloudURL.isEmpty ? Store.defaultCloudURL : s.cloudURL,
                                readToken: s.cloudToken, writeToken: s.cloudToken)
            if let st = try? await cf.streamURL(e.uploaded) { note = ""; return st }
        }
        return await fetch(e, viaRelay: false, preferStream: true)
    }

    func localURL(_ e: MonitorEvent) -> URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("monitor")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("\(target)-\(e.name).\(e.sound ? "wav" : e.video ? "mov" : "jpg")")
    }

    /// 取一段视频（或者录音），存成本机的临时文件（取过的不再取）。都没有时返回截图文件。
    /// viaRelay：备份过的视频先试从中转整段下（中转放不了时用 false，直接走云盘）。
    /// preferStream：对方手机刚传到云盘的视频，有中转就返回中转地址（边下边放），不再从家里电脑整段下。
    func fetch(_ e: MonitorEvent, viaRelay: Bool = true, preferStream: Bool = false) async -> URL? {
        let local = localURL(e)
        let what = e.sound ? "录音" : "视频"
        if FileManager.default.fileExists(atPath: local.path) { return local }
        inflight += 1; defer { inflight -= 1 }
        let s = Store.shared
        let cf = CloudFiles(base: s.cloudURL.isEmpty ? Store.defaultCloudURL : s.cloudURL,
                            readToken: s.cloudToken, writeToken: s.cloudToken)
        // 已经备份到云盘的：直接从云盘下，不用先问对方手机（对方离线、改了设备名、相机卡住时也能看）
        if e.hasMedia, !e.uploaded.isEmpty {
            // 视频先试中转：家里电脑只告诉它视频在 Telegram 哪几条消息里，视频本身从机房直接下，不受家里网速拖累
            if viaRelay, e.video, !e.sound, let st = try? await cf.streamURL(e.uploaded) {
                note = "从中转下载…"
                if await CloudFiles.downloadStream(st, to: local) { note = ""; return local }
            }
            note = "从云盘下载…"
            do {
                if let d = try await cf.readData(e.uploaded), (try? d.write(to: local)) != nil { note = ""; return local }
                note = "云盘上没找到这段，问对方手机要…"
            } catch {
                note = "云盘下载失败（\(error.localizedDescription)），问对方手机要…"
            }
        } else {
            note = e.size > (5 << 20) ? "\(what)比较大，对方先传到云盘再给你，要等一会儿…" : "取\(what)…"
        }
        guard let r = await call("event_get", ["name": e.name], wait: 180) else { return nil }
        guard (r["ok"] as? Bool) != false else {
            let why = (r["text"] as? String) ?? "取不到"
            // 列表是之前拉的，这段可能刚传好：再问一次列表，有云盘路径了就从云盘放
            if e.uploaded.isEmpty, let new = await latest(e) {
                if !new.uploaded.isEmpty { return await open(new) }
                if DeviceStore.shared.device(target)?.kind == .camera {
                    note = "这段还没传上云盘，过一两分钟再点" + (why.contains("能用的") ? "" : "\n\(why)")
                    return nil
                }
            }
            note = why
            return nil
        }
        var data: Data?
        for entry in (r["files"] as? [Any]) ?? [] where data == nil {
            if let o = entry as? [String: Any], let b64 = o["data"] as? String { data = Data(base64Encoded: b64) }
            else if let p = entry as? String {
                if preferStream, e.video, !e.sound {
                    note = "对方传好了，问云盘要中转地址…"
                    if let st = try? await cf.streamURL(p) { note = ""; return st }
                }
                note = "从云盘下载…"
                do { data = try await cf.readData(p) } catch { note = "云盘下载失败：\(error.localizedDescription)"; return nil }
                if data == nil { note = "云盘上没找到 \(p)"; return nil }
            }
        }
        guard let data else { note = "对方回执里没有\(what)"; return nil }
        guard (try? data.write(to: local)) != nil else { note = "存不下（手机空间满了？）"; return nil }
        note = ""
        return local
    }

    @discardableResult
    func delete(_ e: MonitorEvent) async -> Bool {
        if Demo.on { events.removeAll { $0.name == e.name }; return true }
        guard let r = await call("event_delete", ["name": e.name]) else { return false }
        guard (r["ok"] as? Bool) == true else { note = (r["text"] as? String) ?? "没删掉"; return false }
        note = ""
        events.removeAll { $0.name == e.name }
        return true
    }

    /// 让对方拍一张（相机开着时从画面截），框选区域用。
    func snapshot() async -> UIImage? {
        inflight += 1; defer { inflight -= 1 }
        guard let r = await call("photo", ["lens": lens], wait: 40) else { return nil }
        for entry in (r["files"] as? [Any]) ?? [] {
            if let o = entry as? [String: Any], let b64 = o["data"] as? String, let d = Data(base64Encoded: b64) {
                return UIImage(data: d)
            }
        }
        note = (r["text"] as? String) ?? "没拿到画面"
        return nil
    }
}
