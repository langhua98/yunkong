import Combine
import SwiftUI
import UIKit

// 谁来过、哪儿有动静：每台设备一份录像列表，首页、动态、设备页看的是同一份；还有「有人来过」这些说法。

@MainActor
final class RecordHub: ObservableObject {
    static let shared = RecordHub()
    private var all: [String: RemoteMonitor] = [:]
    private var subs: [String: AnyCancellable] = [:]

    private init() {}

    func of(_ name: String) -> RemoteMonitor {
        if let m = all[name] { return m }
        let m = RemoteMonitor()
        m.use(name)
        if Demo.on { m.demo(Demo.records(name)) } else { m.recall() }
        all[name] = m
        // 哪台的列表变了，看着这份的页面都更新
        subs[name] = m.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        return m
    }

    /// 几台一起问最新的
    func fresh(_ list: [Device], _ maxAge: TimeInterval = 45) {
        for d in list { let m = of(d.name); Task { await m.today(maxAge) } }
    }
}

/// 一次来访（或者一次动静），和它是哪台的。同一台前后隔不到 3 分钟的几段算同一次，只占一张卡片
struct Visit: Identifiable {
    let device: Device
    /// 最该看的那段：按门铃的、认出人的、有图的先来
    let event: MonitorEvent
    /// 这一次的每一段，旧的在前
    let all: [MonitorEvent]
    var id: String { device.name + "|" + event.name }
    var from: Date { all.first?.at ?? event.at }
    var to: Date { all.map(\.end).max() ?? event.end }
    /// 卡片角上写的：几段，或者多长
    var length: String { all.count > 1 ? "\(all.count) 段" : Format.howLong(event.dur) }

    init(_ d: Device, _ list: [MonitorEvent]) {
        device = d
        all = list.sorted { $0.at < $1.at }
        event = all.dropFirst().reduce(all[0]) { $1.rank > $0.rank ? $1 : $0 }
    }

    /// 认得出的（人、猫）先归到一起，旁边的动静并进去；剩下的动静自己归。新的在前
    static func group(_ d: Device, _ events: [MonitorEvent]) -> [Visit] {
        let gap: TimeInterval = 180, old = events.sorted { $0.at < $1.at }
        func join(_ l: [MonitorEvent]) -> [[MonitorEvent]] {
            var out: [[MonitorEvent]] = [], end = Date.distantPast
            for e in l {
                if !out.isEmpty, e.at.timeIntervalSince(end) <= gap { out[out.count - 1].append(e); end = max(end, e.end) }
                else { out.append([e]); end = e.end }
            }
            return out
        }
        var known = join(old.filter(\.isKnown)), rest: [MonitorEvent] = []
        let spans = known.map { l in (from: l[0].at.addingTimeInterval(-gap), to: (l.map(\.end).max() ?? l[0].end).addingTimeInterval(gap)) }
        for e in old where !e.isKnown {
            if let i = spans.firstIndex(where: { e.end >= $0.from && e.at <= $0.to }) { known[i].append(e) } else { rest.append(e) }
        }
        return (known + join(rest)).map { Visit(d, $0) }.sorted { $0.from > $1.from }
    }
}

extension MonitorEvent {
    var end: Date { at.addingTimeInterval(Double(dur) / 1000) }
    var byBell: Bool { labels.contains("按门铃") }
    var isPerson: Bool { !sound && (byBell || (person ?? labels.contains("人"))) }
    /// 认得出是什么的：人、猫、狗、车。别的（光线、树影、没看清的）都是「别的动静」
    var isKnown: Bool { isPerson || (!sound && !labels.isEmpty && !vague) }
    private var vague: Bool { labels.contains("动静") || labels.contains("感应") }
    /// 一次里有好几段，先看哪段
    var rank: Int { (byBell ? 8 : 0) + (isPerson ? (person == true ? 6 : 4) : isKnown ? 2 : 0) + (thumb != nil || !pic.isEmpty ? 1 : 0) }

    /// 是什么事：「有人来过」「有人按门铃」「看见猫」「有动静」
    func what(_ d: Device) -> String {
        if sound { return "有声音" }
        if byBell { return "有人按门铃" }
        if isPerson, person == nil, labels.contains("感应") { return "可能有人来" }   // 只是热感应，没人看过画面
        if isPerson { return d.isDoor ? "有人来过" : "有人" }
        if labels.isEmpty || vague { return "有动静" }
        return "看见" + labels
    }
}

extension RemoteMonitor {
    /// 这台认不认得出人。从来没认出过的（监控只看画面动没动），动静就直接列出来
    var canTell: Bool { events.contains(where: \.isKnown) }
}

extension Array where Element == Visit {
    /// 「来人 2 次，动静 3 次」，按次数算，不按段数
    var summary: String {
        let m = filter(\.event.isPerson).count
        return [m > 0 ? "来人 \(m) 次" : "", count > m ? "动静 \(count - m) 次" : ""].filter { !$0.isEmpty }.joined(separator: "，")
    }
}

/// 没带小图的：给了云盘路径就去取，没有就从录像里取一帧。滚到看得见才取，一次最多取两张，不和直播抢网
@MainActor
enum EventPics {
    private static var kept: [String: UIImage] = [:]
    private static var order: [String] = []
    private static var missed: Set<String> = []
    private static var running = 0

    private static func key(_ e: MonitorEvent) -> String { e.pic.isEmpty ? e.uploaded : e.pic }

    static func cached(_ e: MonitorEvent) -> UIImage? { kept[key(e)] }

    static func load(_ e: MonitorEvent) async -> UIImage? {
        let k = key(e)
        if let i = kept[k] { return i }
        guard !Demo.on, !k.isEmpty, !missed.contains(k) else { return nil }
        while running >= 2 {
            try? await Task.sleep(nanoseconds: 150_000_000)
            if Task.isCancelled { return nil }
        }
        running += 1
        defer { running -= 1 }
        var img: UIImage?
        if !e.pic.isEmpty {
            let s = Store.shared
            let cf = CloudFiles(base: s.cloudURL.isEmpty ? Store.defaultCloudURL : s.cloudURL, readToken: s.cloudToken, writeToken: s.cloudToken)
            if let d = try? await cf.readData(e.pic) { img = UIImage(data: d) }
        }
        if img == nil, e.video, !e.sound, !e.uploaded.isEmpty, !Net.shared.saver, !Task.isCancelled, let u = await RecPiece.stream(e.uploaded) {
            img = await VideoFrames(u).image(at: 1)
        }
        guard let img else {
            if !Task.isCancelled { missed.insert(k) }
            return nil
        }
        let small = await img.byPreparingThumbnail(ofSize: CGSize(width: 640, height: 640 * img.size.height / max(1, img.size.width))) ?? img
        kept[k] = small
        order.append(k)
        if order.count > 150 { kept[order.removeFirst()] = nil }
        return small
    }
}

extension Device {
    /// 门铃（前门）：用词、按钮和别的监控不一样
    var isDoor: Bool {
        kind == .camera && (CamSettings.isBell(name) || (name + alias).contains("门铃") || (name + alias).contains("前门"))
    }
    /// 会记下有人来、有动静的：监控、门铃（家里电脑记）、安卓（手机自己记）。只有实时画面的摄像头不算
    var records: Bool { kind == .android || (kind == .camera && !RemoteMonitor.hasNone(name)) }
    /// 有没有灯可以开。摄像头没说自己有哪些功能的，当它有
    @MainActor var hasLamp: Bool { kind != .camera || CamStore.shared.of(name).has("torch") }
    /// 灯叫什么。监控自己报了 torch 的（云台监控）开的是白光灯，红外它自己会切；没报功能的老监控开的是红外夜视
    @MainActor var lamp: (name: String, off: String, on: String) {
        if kind != .camera { return ("手电", "flashlight.off.fill", "flashlight.on.fill") }
        return isDoor || CamStore.shared.of(name).says("torch") ? ("补光灯", "lightbulb", "lightbulb.max.fill") : ("夜视", "moon.stars", "moon.stars.fill")
    }
}

extension DeviceStore {
    var recorders: [Device] { devices.filter(\.records) }
}

extension Format {
    /// 「38 秒」「1 分 5 秒」，不到一秒是空的
    static func howLong(_ ms: Int) -> String {
        let s = Int((Double(ms) / 1000).rounded())
        if s < 1 { return "" }
        if s < 60 { return "\(s) 秒" }
        return s % 60 == 0 ? "\(s / 60) 分" : "\(s / 60) 分 \(s % 60) 秒"
    }

    static func mins(_ m: Int) -> String { m >= 60 ? "\(m / 60) 小时 \(m % 60) 分" : "\(m) 分钟" }
}

/// 小图放大会糊：能从云盘边下边放的，取那一段里清楚的一帧。取不到就还是小图
@MainActor
enum SharpImages {
    private static var kept: [String: UIImage] = [:]
    private static var order: [String] = []

    static func cached(_ v: Visit) -> UIImage? { kept[v.id] }

    static func load(_ v: Visit) async -> UIImage? {
        if let i = kept[v.id] { return i }
        let e = v.event
        guard !Demo.on, e.video, !e.uploaded.isEmpty, !Net.shared.saver else { return nil }
        let local = RecordHub.shared.of(v.device.name).localURL(e)
        var url: URL? = FileManager.default.fileExists(atPath: local.path) ? local : nil
        if url == nil { url = await RecPiece.stream(e.uploaded) }
        guard let url, !Task.isCancelled else { return nil }
        // 有动静的前几秒还没人；感应到、按门铃的一开头就有
        let early = e.byBell || e.labels.contains("感应")
        let at = early ? 1 : min(6, max(1, Double(e.dur) / 2000))
        let frames = VideoFrames(url)
        guard let img = await frames.image(at: at) else { return nil }
        kept[v.id] = img
        order.append(v.id)
        if order.count > 12 { kept[order.removeFirst()] = nil }
        return img
    }
}
