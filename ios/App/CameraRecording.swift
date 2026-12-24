import SwiftUI

// 监控的录像（家里电脑上的桥接程序录的，存在小橘云盘）：某一天录了哪些，和录像设置。
// 指令都走 RemoteMonitor.call：
//   timeline {day: "2026-12-15"} → {segments: [{name, at, dur, path, live}], events: [...], days: ["2026-12-15", …]}
//   rec_get / rec_set {continuous, motion, sens, pre, post, night} → {settings, status}

/// 一段录像（全天的 10 分钟一段，或者有动静的一段）
struct RecPiece: Identifiable, Hashable {
    let name: String
    let at: Date
    let dur: TimeInterval   // 秒
    let path: String        // 云盘路径；空 = 还在录或还在上传
    var live = false
    var id: String { name }
    var end: Date { at.addingTimeInterval(dur) }

    init(name: String, at: Date, dur: TimeInterval, path: String, live: Bool = false) {
        self.name = name; self.at = at; self.dur = dur; self.path = path; self.live = live
    }

    init?(_ o: [String: Any]) {
        guard let name = o["name"] as? String, let ms = (o["at"] as? NSNumber)?.doubleValue else { return nil }
        self.name = name
        at = Date(timeIntervalSince1970: ms / 1000)
        dur = ((o["dur"] as? NSNumber)?.doubleValue ?? 0) / 1000
        path = (o["path"] as? String) ?? ""
        live = (o["live"] as? Bool) ?? false
    }

    /// 云盘给的边下边放地址
    static func stream(_ path: String) async -> URL? {
        let s = Store.shared
        let cf = CloudFiles(base: s.cloudURL.isEmpty ? Store.defaultCloudURL : s.cloudURL,
                            readToken: s.cloudToken, writeToken: s.cloudToken)
        return try? await cf.streamURL(path)
    }

    /// 中转放不了：从云盘整段下到手机
    static func download(_ path: String) async -> URL? {
        let s = Store.shared
        let cf = CloudFiles(base: s.cloudURL.isEmpty ? Store.defaultCloudURL : s.cloudURL,
                            readToken: s.cloudToken, writeToken: s.cloudToken)
        guard let d = try? await cf.readData(path) else { return nil }
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("seg-" + UUID().uuidString + ".mp4")
        return (try? d.write(to: u)) != nil ? u : nil
    }
}

/// 某一天的录像
struct RecDay {
    var day = ""
    var segments: [RecPiece] = []
    var events: [MonitorEvent] = []
    var loadedAt = Date.distantPast

    init() {}

    /// timeline 的回执
    init(_ r: [String: Any]) {
        day = (r["day"] as? String) ?? ""
        segments = ((r["segments"] as? [[String: Any]]) ?? []).compactMap { RecPiece($0) }.sorted { $0.at < $1.at }
        events = RemoteMonitor.parse(((r["events"] as? [[String: Any]]) ?? []).map { o in
            var x = o
            x["video"] = true
            x["uploaded"] = (o["path"] as? String) ?? ""
            return x
        })
        loadedAt = Date()
    }

    /// 连着的合成一条，时间条上画着省事
    var runs: [(from: Date, to: Date)] {
        var out: [(from: Date, to: Date)] = []
        for s in segments {
            if let l = out.last, s.at.timeIntervalSince(l.to) < 60 { out[out.count - 1].to = max(l.to, s.end) }
            else { out.append((s.at, s.end)) }
        }
        return out
    }

    static let fmt: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f
    }()
    static func key(_ d: Date) -> String { fmt.string(from: d) }
    static var today: String { key(Date()) }
    static func start(_ day: String) -> Date { fmt.date(from: day) ?? Calendar.current.startOfDay(for: Date()) }
}

// MARK: 录像一直开着

/// 监控、门铃的录像不给关：打开设备页、录像设置时看一眼，关着的就替他打开
@MainActor
final class RecKeeper: ObservableObject {
    static let shared = RecKeeper()

    enum State: Equatable {
        case unknown, on, opening
        case fresh             // 刚打开，还没录到东西
        case off(String)       // 打不开，和原因
        case stopped(String)   // 开着，可是停了，和原因
    }

    @Published private(set) var states: [String: State] = [:]
    /// 家里电脑最后说的 {settings, status}；没问到是 nil，原因在 notes
    private(set) var said: [String: [String: Any]] = [:]
    private(set) var notes: [String: String] = [:]
    private var askedAt: [String: Date] = [:]
    private var asking: [String: Task<Void, Never>] = [:]

    private init() {}

    func of(_ name: String) -> State { states[name] ?? .unknown }

    /// 太久没看才看；正在看就等那一次
    func keep(_ name: String, maxAge: TimeInterval = 60) async {
        if let t = asking[name] { return await t.value }
        guard Date().timeIntervalSince(askedAt[name] ?? .distantPast) >= maxAge else { return }
        askedAt[name] = Date()
        let t = Task { await self.look(name) }   // 页面关了也做完
        asking[name] = t
        await t.value
        asking[name] = nil
    }

    private func look(_ name: String) async {
        let m = RemoteMonitor()
        m.use(name)
        func ask(_ action: String, _ x: [String: Any] = [:]) async -> [String: Any]? {
            if Demo.on { return Demo.reply(action, name, x) }
            return await m.call(action, x, wait: 25)
        }
        let r = await ask("rec_get")
        guard let r, (r["ok"] as? Bool) != false, let had = r["settings"] as? [String: Any] else {
            said[name] = nil
            notes[name] = (r?["text"] as? String) ?? (m.note.isEmpty ? "家里电脑没回话" : m.note)
            return
        }
        said[name] = r
        let off = Self.off(had)
        guard !off.isEmpty else { states[name] = Self.state((r["status"] as? [String: Any]) ?? [:]); return }
        states[name] = .opening
        var want: [String: Any] = [:]
        for k in off { want[k] = true }
        let w = await ask("rec_set", want)
        let done = w != nil && (w?["ok"] as? Bool) != false
        var now = had
        for k in off where done { now[k] = true }
        if let s = w?["settings"] as? [String: Any] { now.merge(s) { $1 } }
        let st = (w?["status"] as? [String: Any]) ?? (r["status"] as? [String: Any]) ?? [:]
        said[name] = ["ok": true, "settings": now, "status": st]
        if Self.off(now).isEmpty { states[name] = .fresh; return }
        askedAt[name] = nil   // 没打开：下次进来再试
        let why = w == nil ? m.note : done ? "家里电脑没照做" : RemoteControl.firstLine((w?["text"] as? String) ?? "")
        states[name] = .off(why.isEmpty ? "家里电脑没回话" : why)
    }

    /// 哪几个开关关着（没说的不算）
    nonisolated static func off(_ s: [String: Any]) -> [String] { ["continuous", "motion"].filter { (s[$0] as? Bool) == false } }

    /// 开关都开着的时候：在录，还是停了
    nonisolated static func state(_ st: [String: Any]) -> State {
        let why = (st["why_not"] as? String) ?? ""
        return why.isEmpty || (st["recording"] as? Bool) == true ? .on : .stopped(why)
    }
}

// MARK: 录像设置（家里电脑录的）

/// 只调怎么录：录像一直开着，没有开关
struct RecSettings {
    var sens: Double = 50
    var pre = 5
    var post = 15
    var night: Bool?   // 没说有「晚上自动开夜视」的是 nil，不摆
}

struct RecordingSettingsView: View {
    let device: Device
    @StateObject private var m = RemoteMonitor()
    @ObservedObject private var keeper = RecKeeper.shared
    @Environment(\.dismiss) private var dismiss
    @State private var s = RecSettings()
    @State private var status: [String: Any] = [:]
    @State private var loaded = false
    @State private var note = ""
    @State private var reply = ""   // rec_set 回的话（直接给人看）

    /// 门铃一直醒着才能全天录、只在插电时录；没有「晚上自动开夜视」
    private var bell: Bool { device.isDoor }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    if loaded { groups } else if note.isEmpty {
                        ProgressView("问家里电脑…").padding(.top, 80)
                    } else {
                        EmptyPage(symbol: "icloud.slash", title: "没问到", text: note, button: "再试一次") { Task { await load() } }
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 24)
            }
            .background(Theme.bg.ignoresSafeArea())
            .navigationTitle("录像设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .task { m.use(device.name); await load() }
            .refreshable { await load() }
        }
        .toastHost(bottom: 24)
    }

    @ViewBuilder private var groups: some View {
        if case .off(let why) = keeper.of(device.name) {
            VStack(alignment: .leading, spacing: 10) {
                Text("录像没打开：" + why).font(.footnote).foregroundStyle(Theme.bad)
                SoftButton(text: "再试一次", block: true) { Task { await load() } }
            }
        }
        if !note.isEmpty { Text(note).font(.footnote).foregroundStyle(Theme.bad).frame(maxWidth: .infinity, alignment: .leading) }
        SetGroup(title: "录像", help: "录像一直开着，不用管。" + (bell
                 ? "插着电的时候全天录，门铃会一直醒着；每 10 分钟一段，先存家里电脑再传小橘云盘。拔了电，有人来就录一段 20 秒。"
                 : "全天录每 10 分钟一段，一天大约 5 GB；有动静的另外存一段，动之前几秒也在里面。都存在小橘云盘（Telegram 频道），永久保留，不占家里电脑的硬盘。")) {
            now
        }
        if !reply.isEmpty { Text(reply).font(.footnote).foregroundStyle(Theme.muted).frame(maxWidth: .infinity, alignment: .leading) }
        SetGroup(title: "有动静", help: "灵敏度越高，越小的动静也算。画面左上角的时间水印不算；开关灯、夜视切换那一下也不算。") {
            SliderRow(title: "灵敏度", value: s.sens) { await save(\.sens, $0, "sens", Int($0)) }
            StepperRow(title: "动之前录 \(s.pre) 秒", value: s.pre, range: 0...10) { v in
                Task { await save(\.pre, v, "pre") }
            }
            StepperRow(title: "动停了再录 \(s.post) 秒", value: s.post, range: 5...60, step: 5) { v in
                Task { await save(\.post, v, "post") }
            }
        }
        if !bell, let night = s.night {
            SetGroup(title: "夜视", help: "太阳下山 15 分钟后开，日出 15 分钟后关；白天屋里太暗（拉着窗帘）也会开。你手动开关过夜视，就到下次天亮或天黑之前不自动管。") {
                SwitchRow(title: "晚上自动开夜视", sub: (status["ir_note"] as? String) ?? "", on: night) { await save(\.night, $0, "night", $0) }
            }
        }
    }

    @ViewBuilder private var now: some View {
        let why = (status["why_not"] as? String) ?? "", bad = (status["upload_error"] as? String) ?? ""
        let mb = (status["pending_mb"] as? NSNumber)?.doubleValue ?? 0
        InfoRow(title: "录像", value: (status["recording"] as? Bool) == true ? "正在录" : "没在录")
        if let on = status["allday_on"] as? Bool { InfoRow(title: "全天录像", value: on ? "正在录" : "没在录") }
        if !why.isEmpty { NoteRow(text: "没在录：" + why) }
        InfoRow(title: "今天全天录了", value: Format.mins(int("today_minutes")))
        InfoRow(title: "今天有动静", value: "\(int("today_events")) 段")
        InfoRow(title: "等着传云盘", value: int("pending") == 0 ? "没有" : "\(int("pending")) 段（\(String(format: "%.1f", mb)) MB）")
        if !bad.isEmpty { NoteRow(text: bad, color: Theme.bad) }
    }

    private func int(_ k: String) -> Int { (status[k] as? NSNumber)?.intValue ?? 0 }

    @MainActor private func load() async {
        note = ""
        await keeper.keep(device.name, maxAge: 0)
        if let r = keeper.said[device.name] { apply(r) } else { note = keeper.notes[device.name] ?? "家里电脑没回话" }
    }

    /// 先改这边的，没保存上再改回去
    @MainActor private func save<T>(_ kp: WritableKeyPath<RecSettings, T>, _ v: T, _ key: String, _ sent: Any? = nil) async {
        let old = s
        s[keyPath: kp] = v
        guard !Demo.on else { return }
        guard let r = await m.call("rec_set", [key: sent ?? v], wait: 25) else {
            s = old
            note = "没保存上：" + (m.note.isEmpty ? "家里电脑没回话" : m.note)
            return
        }
        if (r["ok"] as? Bool) == false { s = old } else { reply = (r["text"] as? String) ?? "" }
        apply(r)
    }

    @MainActor private func apply(_ r: [String: Any]) {
        if let o = r["settings"] as? [String: Any] {
            s.night = (o["night"] as? Bool) ?? s.night
            s.sens = (o["sens"] as? NSNumber)?.doubleValue ?? s.sens
            s.pre = (o["pre"] as? NSNumber)?.intValue ?? s.pre
            s.post = (o["post"] as? NSNumber)?.intValue ?? s.post
        }
        if let o = r["status"] as? [String: Any] { status = o }
        if (r["ok"] as? Bool) == false { note = (r["text"] as? String) ?? "没成功" } else { note = ""; loaded = true }
    }
}
