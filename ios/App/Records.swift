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
        for d in list { let m = of(d.name); Task { await m.fresh(maxAge) } }
    }
}

/// 一次事，和它是哪台的
struct Visit: Identifiable {
    let device: Device
    let event: MonitorEvent
    var id: String { device.name + "|" + event.name }
}

extension MonitorEvent {
    var isPerson: Bool { !sound && labels.contains("人") }
    var byBell: Bool { labels.contains("按门铃") }

    /// 是什么事：「有人来过」「有人按门铃」「看见猫」「有动静」
    func what(_ d: Device) -> String {
        if sound { return "有声音" }
        if byBell { return "有人按门铃" }
        if isPerson { return d.isDoor ? "有人来过" : "有人" }
        if labels.isEmpty || labels.contains("动静") || labels.contains("感应") { return "有动静" }
        return "看见" + labels
    }
}

extension Array where Element == MonitorEvent {
    /// 「来人 2 次，动静 3 次」
    var summary: String {
        let m = filter(\.isPerson).count
        return [m > 0 ? "来人 \(m) 次" : "", count > m ? "动静 \(count - m) 次" : ""].filter { !$0.isEmpty }.joined(separator: "，")
    }
}

extension Device {
    /// 门铃（前门）：用词、按钮和别的监控不一样
    var isDoor: Bool {
        kind == .camera && (CamSettings.isBell(name) || (name + alias).contains("门铃") || (name + alias).contains("前门"))
    }
    /// 会记下有人来、有动静的：监控、门铃（家里电脑记）、安卓（手机自己记）
    var records: Bool { kind == .camera || kind == .android }
    /// 灯叫什么
    var lamp: (name: String, off: String, on: String) {
        if kind != .camera { return ("手电", "flashlight.off.fill", "flashlight.on.fill") }
        return isDoor ? ("补光灯", "lightbulb", "lightbulb.max.fill") : ("夜视", "moon.stars", "moon.stars.fill")
    }
}

extension DeviceStore {
    var recorders: [Device] { devices.filter(\.records) }

    /// 首页放大看的那台：自己选过的，不然门铃、监控、能看画面的，按这个顺序找
    var star: Device? {
        let picked = UserDefaults.standard.string(forKey: "star") ?? ""
        return devices.first { $0.name == picked && $0.kind.hasVideo } ?? devices.first(where: \.isDoor)
            ?? devices.first { $0.kind == .camera } ?? devices.first(where: \.kind.hasVideo)
    }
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
