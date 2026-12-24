import SwiftUI

// 监控、门铃现在的设置（家里电脑的桥接说的）：设备页、设置页、全屏看的是同一份。
// cam_get 读，cam_set 改，回 ok 才算改了。

struct CamSettings {
    var led: Bool?
    var flip: Bool?                 // 门铃的翻转是开 / 关，能显示状态；监控的翻转只是切一下，读不到
    var hd: Bool?
    var brightness: Double?
    var brightKey = "brightness"
    var contrast: Double?
    var loaded = false
    /// 桥接说这台设备有哪些按钮（门铃会说，监控不说 = 全有，除了只有门铃才有的「高清」）
    var features: [String]?
    var note: String?
    // 门铃的（nil = 桥接没说，不预选）
    var humanDetect: Bool?
    var motion: Bool?
    var motionSens: Double?
    var ringVolume: Double?
    var colorNight: Bool?
    var track: Bool?
    var guardBack: Bool?
    var zones: [Zone]?
    var micGain: Double?

    func has(_ a: String) -> Bool { features?.contains(a) ?? (a != "quality") }
    /// 桥接明说有的才算（说话、门铃设置这些不能猜）
    func says(_ a: String) -> Bool { features?.contains(a) == true }

    /// 上次读到的功能记在手机上：下次打开按钮不会先少几个再冒出来
    init(saved name: String) {
        features = UserDefaults.standard.stringArray(forKey: "cam.features." + name)
    }

    /// 是不是门铃：只有门铃有「高清」（打开过设备页才知道）
    static func isBell(_ name: String) -> Bool { UserDefaults.standard.bool(forKey: "cam.bell." + name) }

    mutating func take(_ st: [String: Any], _ name: String) {
        led = (st["led"] as? Bool) ?? led
        // 亮度的字段名：桥接报的是哪个，改的时候就发哪个
        brightKey = st["brightness"] == nil && st["bright"] != nil ? "bright" : "brightness"
        brightness = (st[brightKey] as? NSNumber)?.doubleValue ?? brightness
        contrast = (st["contrast"] as? NSNumber)?.doubleValue ?? contrast
        flip = (st["flip"] as? Bool) ?? flip
        hd = (st["hd"] as? Bool) ?? hd
        if let v = st["features"] as? [String] {
            features = v
            UserDefaults.standard.set(v, forKey: "cam.features." + name)
            UserDefaults.standard.set(v.contains("quality"), forKey: "cam.bell." + name)
        }
        note = (st["note"] as? String) ?? note
        // 门铃没改过的项可能缺，缺了就不预选
        humanDetect = st["human_detect"] as? Bool
        motion = st["motion"] as? Bool
        motionSens = (st["motion_sens"] as? NSNumber)?.doubleValue
        ringVolume = (st["ring_volume"] as? NSNumber)?.doubleValue
        colorNight = st["color_night"] as? Bool
        track = st["track"] as? Bool
        guardBack = st["guard"] as? Bool
        micGain = (st["mic_gain"] as? NSNumber)?.doubleValue
        zones = (st["zones"] as? [[String: Any]])?.compactMap(Zone.init(json:))
        loaded = true
    }
}

@MainActor
final class CamStore: ObservableObject {
    static let shared = CamStore()
    @Published private var all: [String: CamSettings] = [:]
    /// 能不能转镜头：nil = 还没问过
    @Published private var turns: [String: Bool] = [:]
    /// 门铃改设置后画面上的一句话（几秒后自己消失）
    @Published private(set) var blips: [String: String] = [:]
    private var askedAt: [String: Date] = [:]
    private var blipTasks: [String: Task<Void, Never>] = [:]

    private init() {}

    func of(_ name: String) -> CamSettings { all[name] ?? CamSettings(saved: name) }

    /// 太久没读才读一次，读完再问能不能转
    func load(_ d: Device, maxAge: TimeInterval = 60) async {
        guard d.kind == .camera else { return }
        let n = d.name
        if Date().timeIntervalSince(askedAt[n] ?? .distantPast) >= maxAge {
            askedAt[n] = Date()
            let rc = RemoteControl.shared
            if await rc.send("cam_get", to: n, wait: 25, quiet: true), let r = rc.reply("cam_get", from: n),
               let st = r["state"] as? [String: Any] ?? (RemoteControl.lacks(r) ? ["features": [String]()] as [String: Any] : nil) {   // 连设置都读不了的：只有画面
                var c = of(n)
                c.take(st, n)
                all[n] = c
                if let v = st["night"] as? Bool { DeviceStore.shared.setTorch(v, for: n) }
            }
        }
        if of(n).features?.contains("record") ?? d.records { Task { await RecKeeper.shared.keep(n) } }   // 录像关着的替他打开
        await probe(n)
    }

    /// 回执里带的最新状态（夜视 night、翻转 flip）：按它说的显示，别的手机改过也不会反着来。没带是 nil
    static func told(_ r: [String: Any]?, _ key: String) -> Bool? {
        (r?[key] as? Bool) ?? ((r?["state"] as? [String: Any])?[key] as? Bool)
    }

    /// 改设置。回 ok 才改这边的值；返回对方回的话（没回、没成功是 nil）
    @discardableResult
    func set(_ name: String, _ args: [String: Any], _ apply: (inout CamSettings) -> Void = { _ in }) async -> String? {
        let rc = RemoteControl.shared
        guard await rc.send("cam_set", to: name, wait: 30, extra: args),
              let r = rc.reply("cam_set", from: name), (r["ok"] as? Bool) == true else { return nil }
        var c = of(name)
        apply(&c)
        if let f = Self.told(r, "flip") { c.flip = f }
        all[name] = c
        let text = (r["text"] as? String) ?? ""
        if text.contains("下次") { Toast.shared.show(RemoteControl.firstLine(text)) }   // 门铃睡着：存好了，下次醒来生效
        return text
    }

    // MARK: 灯

    /// 手电 / 夜视 / 补光灯。回 ok 才算
    func toggleTorch(_ d: Device) async {
        let rc = RemoteControl.shared, n = d.name
        guard !rc.isPending("torch", on: n) else { return }
        let on = DeviceStore.shared.status[n]?.torch != true
        guard await rc.send("torch", to: n, on: on, wait: d.isDoor ? 30 : 90) else { return }
        let r = rc.reply("torch", from: n)
        guard (r?["ok"] as? Bool) ?? true else { return }
        DeviceStore.shared.setTorch(Self.told(r, "night") ?? on, for: n)
        blip(d, r?["text"] as? String ?? "")
    }

    /// 门铃改灯、翻转、高清都会重启视频编码器，画面断 2～3 秒：在画面上轻轻说一声。
    /// 门铃睡着时会回「下次打开画面时生效」，那就显示它回的话，画面不会断
    func blip(_ d: Device, _ text: String) {
        guard d.isDoor else { return }
        let later = text.contains("下次"), n = d.name
        if !later { LiveHub.shared.video(n).expectBlip() }
        withAnimation(.snappy) { blips[n] = later ? RemoteControl.firstLine(text) : "切换中，画面会顿一下" }
        blipTasks[n]?.cancel()
        blipTasks[n] = Task {
            try? await Task.sleep(nanoseconds: later ? 5_000_000_000 : 4_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut) { self.blips[n] = nil }
        }
    }

    // MARK: 能不能转镜头

    private static func key(_ name: String) -> String { "gimbal.supported." + name }

    func canTurn(_ d: Device) -> Bool {
        guard d.kind == .camera else { return false }
        return turns[d.name] ?? (UserDefaults.standard.object(forKey: Self.key(d.name)) as? Bool) ?? false
    }

    /// 按了、对方说没有的（「设备名/动作」）
    @Published private var refused: Set<String> = []

    /// 有没有回中（center）、自检（selfcheck）：能转的摄像头都有，只是门铃没有回中。
    /// 按了对方说没有的收起来，下次打开 App 再摆
    func offers(_ d: Device, _ action: String) -> Bool {
        guard canTurn(d), !refused.contains(d.name + "/" + action) else { return false }
        let c = of(d.name)
        return action != "center" || (c.features != nil && !c.says("settings"))
    }

    /// 云台回了话：说没有这个动作的记下来
    func heard(_ name: String, _ action: String, _ r: [String: Any]?) {
        guard ["center", "selfcheck"].contains(action), let r, RemoteControl.lacks(r) else { return }
        refused.insert(name + "/" + action)
    }

    /// 问一次「云台状态」：门铃回 ok，普通监控回「不支持」，结果记在手机上。能转的以后不再问；
    /// 不能转的每次打开 App 再问一次，家里电脑后来接上了，按钮自己会出来
    private func probe(_ n: String) async {
        guard !UserDefaults.standard.bool(forKey: Self.key(n)), turns[n] == nil else { return }
        let rc = RemoteControl.shared
        guard await rc.send("gimbal", to: n, wait: 20, extra: ["action": "status"], quiet: true),
              let r = rc.reply("gimbal", from: n) else { return }
        let ok = (r["ok"] as? Bool) ?? false
        guard ok || RemoteControl.lacks(r) else { return }
        if !Demo.on { UserDefaults.standard.set(ok, forKey: Self.key(n)) }
        turns[n] = ok
    }
}
