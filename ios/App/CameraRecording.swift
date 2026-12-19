import AVKit
import SwiftUI

// 监控的录像（家里电脑上的桥接程序录的，存在小橘云盘）：「全天」时间轴和录像设置。
// 指令都走 RemoteMonitor.call（和安卓的回放共用一套）：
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
}

/// 某一天的录像
struct RecDay {
    var day = ""
    var segments: [RecPiece] = []
    var events: [RecPiece] = []
    var days: [String] = []

    static let fmt: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f
    }()
    static var today: String { fmt.string(from: Date()) }
    static func start(_ day: String) -> Date { fmt.date(from: day) ?? Calendar.current.startOfDay(for: Date()) }

    /// 「这天录了 5 小时 20 分 · 有动静 12 次」
    var summary: String {
        let mins = Int(segments.reduce(0) { $0 + $1.dur } / 60)
        let rec = mins >= 60 ? "\(mins / 60) 小时 \(mins % 60) 分" : "\(mins) 分钟"
        return "这天全天录了 \(rec) · 有动静 \(events.count) 次"
    }
}

// MARK: 时间轴（24 小时，横着滑；蓝色是全天录像，橙色是有动静，红线是正在放的位置）

struct RecTimeline: View {
    let day: Date
    let segments: [RecPiece]
    let events: [RecPiece]
    let playhead: Date?
    let pick: (Date) -> Void

    private var hourW: CGFloat { 76 }
    private var barH: CGFloat { 46 }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                ZStack(alignment: .topLeading) {
                    Canvas { ctx, size in draw(ctx, size) }
                        .frame(width: hourW * 24, height: barH + 22)
                    HStack(spacing: 0) {   // 每个整点一个看不见的锚点，打开时滚过去
                        ForEach(0..<24, id: \.self) { h in Color.clear.frame(width: hourW, height: 1).id(h) }
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture(coordinateSpace: .local) { p in
                    let x = max(0, min(p.x, hourW * 24))
                    pick(day.addingTimeInterval(Double(x / hourW) * 3600))
                }
                .padding(.horizontal, 16)
            }
            .onAppear { scroll(proxy) }
            .onChange(of: segments.count) { scroll(proxy) }
            .onChange(of: day) { scroll(proxy) }
        }
        .accessibilityElement()
        .accessibilityLabel("时间轴")
        .accessibilityHint("点哪个时间就从那儿放")
    }

    private func scroll(_ proxy: ScrollViewProxy) {
        let ref = playhead ?? segments.last?.end ?? Date()
        let h = Int(ref.timeIntervalSince(day) / 3600)
        proxy.scrollTo(max(0, min(23, h - 1)), anchor: .leading)
    }

    private func x(_ d: Date) -> CGFloat { CGFloat(d.timeIntervalSince(day) / 3600) * hourW }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize) {
        let track = CGRect(x: 0, y: 0, width: size.width, height: barH)
        ctx.fill(Path(roundedRect: track, cornerRadius: 8), with: .color(Theme.fill))
        var inner = ctx
        inner.clip(to: Path(roundedRect: track, cornerRadius: 8))
        for s in segments {
            let r = CGRect(x: x(s.at), y: 0, width: max(2, x(s.end) - x(s.at)), height: barH)
            inner.fill(Path(r), with: .color(Theme.accent.opacity(s.path.isEmpty ? 0.25 : 0.55)))
        }
        for e in events {
            let r = CGRect(x: x(e.at), y: barH * 0.5, width: max(3, x(e.end) - x(e.at)), height: barH * 0.5)
            inner.fill(Path(r), with: .color(Color(uiColor: .systemOrange)))
        }
        for h in 0...24 {
            let px = CGFloat(h) * hourW
            let major = h % 6 == 0
            inner.fill(Path(CGRect(x: px, y: barH - (major ? 14 : 8), width: 1, height: major ? 14 : 8)),
                       with: .color(.primary.opacity(0.25)))
            if h < 24 {
                ctx.draw(Text(String(format: "%02d:00", h)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary),
                         at: CGPoint(x: px + 2, y: barH + 4), anchor: .topLeading)
            }
        }
        if let p = playhead, p >= day, p < day.addingTimeInterval(86_400) {
            ctx.fill(Path(roundedRect: CGRect(x: x(p) - 1.5, y: -3, width: 3, height: barH + 6), cornerRadius: 1.5),
                     with: .color(.red))
        }
    }
}

// MARK: 录像设置

struct RecSettings {
    var continuous = true
    var motion = true
    var sens: Double = 50
    var pre = 5
    var post = 15
    var night = true
}

struct RecordingSettingsView: View {
    @ObservedObject var m: RemoteMonitor
    /// 前门门铃：门铃一直醒着才能全天录、只在插电时录；没有「晚上自动开夜视」
    var bell = false
    @Environment(\.dismiss) private var dismiss
    @State private var s = RecSettings()
    @State private var status: [String: Any] = [:]
    @State private var loaded = false
    @State private var note = ""
    @State private var reply = ""   // rec_set 回的话（直接给人看）

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("全天录像", isOn: flag(\.continuous, "continuous"))
                    Toggle("有动静就录", isOn: flag(\.motion, "motion"))
                } header: {
                    Text("录像")
                } footer: {
                    Text(bell
                         ? "全天录像：门铃会一直醒着，只在插电时录，拔了电自动停；每 10 分钟一段，先存家里电脑再传小橘云盘。没开全天录像时，门铃被人体感应叫醒就录一段 20 秒。"
                         : "全天录像每 10 分钟一段，一天大约 5 GB；有动静的另外存一段，动之前几秒也在里面。都存在小橘云盘（Telegram 频道），永久保留，不占家里电脑的硬盘。")
                }
                if !reply.isEmpty {
                    Section { Text(reply).font(.footnote).foregroundStyle(Theme.muted) }
                }
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("灵敏度")
                            Spacer()
                            Text("\(Int(s.sens))").monospacedDigit().foregroundStyle(Theme.muted)
                        }
                        Slider(value: $s.sens, in: 0...100, step: 5) { editing in
                            if !editing { save(["sens": Int(s.sens)]) }
                        }
                    }
                    Stepper(value: Binding(get: { s.pre }, set: { s.pre = $0; save(["pre": $0]) }), in: 0...10) {
                        Text("动之前录 \(s.pre) 秒")
                    }
                    Stepper(value: Binding(get: { s.post }, set: { s.post = $0; save(["post": $0]) }), in: 5...60, step: 5) {
                        Text("动停了再录 \(s.post) 秒")
                    }
                } header: {
                    Text("有动静")
                } footer: {
                    Text("灵敏度越高，越小的动静也算。画面左上角的时间水印不算；开关灯、夜视切换那一下也不算。")
                }
                .disabled(!s.motion)
                if !bell { Section {
                    Toggle("晚上自动开夜视", isOn: flag(\.night, "night"))
                    if let n = status["ir_note"] as? String, !n.isEmpty {
                        Text(n).font(.footnote).foregroundStyle(Theme.muted)
                    }
                } header: {
                    Text("夜视")
                } footer: {
                    Text("太阳下山 15 分钟后开，日出 15 分钟后关；白天屋里太暗（拉着窗帘）也会开。你在 App 里手动开关过夜视，就到下次天亮或天黑之前不自动管。")
                } }
                Section("现在") {
                    LabeledContent("录像", value: (status["recording"] as? Bool) == true ? "正在录" : "没在录")
                    if let on = status["allday_on"] as? Bool {
                        LabeledContent("全天录像", value: on ? "正在录" : "没在录")
                    }
                    if let w = status["why_not"] as? String, !w.isEmpty {
                        Text("没在录：\(w)").font(.footnote).foregroundStyle(Theme.orangeText)
                    }
                    LabeledContent("今天全天录了", value: minutes(int("today_minutes")))
                    LabeledContent("今天有动静", value: "\(int("today_events")) 段")
                    LabeledContent("等着传云盘", value: int("pending") == 0 ? "没有" :
                                    "\(int("pending")) 段（\(String(format: "%.1f", (status["pending_mb"] as? NSNumber)?.doubleValue ?? 0)) MB）")
                    if let e = status["upload_error"] as? String, !e.isEmpty {
                        Text(e).font(.footnote).foregroundStyle(Theme.danger)
                    }
                }
                if !note.isEmpty {
                    Section { Text(note).foregroundStyle(Theme.danger) }
                }
            }
            .disabled(!loaded)
            .overlay {
                if !loaded && note.isEmpty { ProgressView("问家里电脑…") }
            }
            .navigationTitle("录像设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .task { await load() }
            .refreshable { await load() }
        }
    }

    private func int(_ k: String) -> Int { (status[k] as? NSNumber)?.intValue ?? 0 }

    private func minutes(_ m: Int) -> String { m >= 60 ? "\(m / 60) 小时 \(m % 60) 分" : "\(m) 分钟" }

    private func flag(_ kp: WritableKeyPath<RecSettings, Bool>, _ key: String) -> Binding<Bool> {
        Binding(get: { s[keyPath: kp] }, set: { v in s[keyPath: kp] = v; save([key: v]) })
    }

    @MainActor private func load() async {
        if Demo.on {
            status = ["recording": true, "today_minutes": 584, "today_events": 12, "pending": 1, "pending_mb": 3.4,
                      "ir_note": "白天（16:44 天黑后自动开夜视）"]
            loaded = true
            return
        }
        if let r = await m.call("rec_get", [:], wait: 25) { apply(r) } else { note = m.note.isEmpty ? "家里电脑没回答" : m.note }
    }

    private func save(_ changes: [String: Any]) {
        Haptics.tap()
        guard !Demo.on else { return }
        Task { @MainActor in
            if let r = await m.call("rec_set", changes, wait: 25) {
                apply(r)
                if (r["ok"] as? Bool) != false { reply = (r["text"] as? String) ?? "" }
            } else { note = m.note.isEmpty ? "没保存上：家里电脑没回答" : m.note }
        }
    }

    @MainActor private func apply(_ r: [String: Any]) {
        if let o = r["settings"] as? [String: Any] {
            s.continuous = (o["continuous"] as? Bool) ?? s.continuous
            s.motion = (o["motion"] as? Bool) ?? s.motion
            s.night = (o["night"] as? Bool) ?? s.night
            s.sens = (o["sens"] as? NSNumber)?.doubleValue ?? s.sens
            s.pre = (o["pre"] as? NSNumber)?.intValue ?? s.pre
            s.post = (o["post"] as? NSNumber)?.intValue ?? s.post
        }
        if let o = r["status"] as? [String: Any] { status = o }
        if (r["ok"] as? Bool) == false, let t = r["text"] as? String { note = t } else { note = "" }
        loaded = true
    }
}
