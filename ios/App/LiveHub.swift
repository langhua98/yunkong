import Network
import SwiftUI
import UIKit

// 每台设备只开一路实时画面，首页小图、设备页大画面、全屏都看同一路：
// 被控端一次只推一路（监控桥接收到新的直播指令会把旧的停掉），而且省流量、省对方的电。
// - 只有小图在看：低清晰度、低帧率、不要声音（省流量）；
// - 有大画面在看：按「画面设置」里的清晰度、帧率，要不要声音也按设置；
// - 没人看了 1.5 秒才真的停（从首页点进设备页时画面不断）。
// - 监控（家里电脑的桥接）一开始就向它要声音，小图里只是不播：点进设备页、回到首页、开关声音都不用重新连。
//   以前点进设备页要声音就得重开一路，桥接收到新指令要把监控的直播停了重开、再等关键帧，
//   这几秒一直卡在「对方开始推流了…」；回首页又重开一次。声音只有 8 kHz μ-law（约 64 kbps），比画面小得多。
@MainActor
final class LiveHub: ObservableObject {
    static let shared = LiveHub()

    enum Use { case tile, full }

    private var players: [String: RemoteVideo] = [:]
    private var tiles: [String: Int] = [:]
    private var fulls: [String: Int] = [:]
    private var withSound: [String: Bool] = [:]
    private var devices: [String: Device] = [:]
    private var stopping: [String: Task<Void, Never>] = [:]
    private var paused = false

    private init() {}

    func video(_ name: String) -> RemoteVideo {
        if let v = players[name] { return v }
        let v = RemoteVideo()
        v.recall(name)
        players[name] = v
        return v
    }

    func isFull(_ name: String) -> Bool { (fulls[name] ?? 0) > 0 }

    func acquire(_ d: Device, _ use: Use) {
        guard !Demo.on else { return }
        devices[d.name] = d
        stopping[d.name]?.cancel(); stopping[d.name] = nil
        switch use {
        case .tile: tiles[d.name, default: 0] += 1
        case .full: fulls[d.name, default: 0] += 1
        }
        let v = video(d.name)
        let full = isFull(d.name)
        if !v.running {
            start(d, full: full, sound: full && LivePrefs.sound)
        } else if use == .full && (fulls[d.name] ?? 0) == 1 {
            // 小图在播，点进来了：要声音就重开一路带声音的，不要就把清晰度、帧率调上去
            let p = LivePrefs.fullParams(d.kind)
            if LivePrefs.sound && withSound[d.name] != true { setSound(d, true) }
            else if !p.isEmpty { v.adjust(p) }
        }
    }

    func release(_ d: Device, _ use: Use) {
        guard !Demo.on else { return }
        switch use {
        case .tile: tiles[d.name] = max(0, (tiles[d.name] ?? 0) - 1)
        case .full: fulls[d.name] = max(0, (fulls[d.name] ?? 0) - 1)
        }
        let name = d.name
        stopping[name]?.cancel()
        stopping[name] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let self, !Task.isCancelled else { return }
            self.settle(name)
        }
    }

    /// 放手后过一会儿：没人看了就停；只剩小图在看就降回小图的画质、关掉声音
    private func settle(_ name: String) {
        stopping[name] = nil
        guard let d = devices[name], let v = players[name] else { return }
        if (tiles[name] ?? 0) == 0 && (fulls[name] ?? 0) == 0 {
            stop(name)
        } else if (fulls[name] ?? 0) == 0 && v.running {
            if withSound[name] == true { setSound(d, false) }
            else if d.kind != .camera { v.adjust(LivePrefs.tileParams) }   // 监控的清晰度是固定的
        }
    }

    /// 开关声音：监控只换本机播不播；别的设备（安卓要开关麦克风、换清晰度）重新连一次
    func setSound(_ d: Device, _ on: Bool) {
        guard !Demo.on else { return }
        if d.kind == .camera, players[d.name]?.setSound(on) == true { withSound[d.name] = on; return }
        restart(d, sound: on)
    }

    /// 喇叭按钮：没开声音就开，开着就静音 / 取消静音
    func toggleSound(_ d: Device) {
        let v = video(d.name)
        if LivePrefs.sound { v.muted.toggle(); return }
        UserDefaults.standard.set(true, forKey: "liveSound")
        v.muted = false
        setSound(d, true)
    }

    /// 有人在看这台
    func watched(_ name: String) -> Bool { (tiles[name] ?? 0) + (fulls[name] ?? 0) > 0 }

    /// 截图：存相册、当「上次画面」、记到「最近做过的」。没画面返回 false
    @discardableResult
    func capture(_ d: Device) -> Bool {
        guard let img = Demo.on ? Demo.liveFrame(d) : video(d.name).frame else { Toast.shared.show("还没有画面"); return false }
        Haptics.medium()
        if !Demo.on {
            UIImageWriteToSavedPhotosAlbum(img, nil, nil, nil)
            DeviceStore.shared.setSnapshot(img, for: d.name)
        }
        EventStore.shared.add(target: d.name, action: "video", text: "实时画面截图（存到相册了）", outcome: .ok, image: img)
        Toast.shared.show("截图存到相册了")
        return true
    }

    /// 重新连一次（连不上时的「再试一次」）
    func restart(_ d: Device, sound: Bool) {
        guard !Demo.on else { return }
        players[d.name]?.stop()
        start(d, full: isFull(d.name), sound: sound)
    }

    /// 连不上的再试一次（首页刷新时）
    func retryFailed() {
        for (name, v) in players where !v.running && ((tiles[name] ?? 0) + (fulls[name] ?? 0)) > 0 {
            if let d = devices[name] { start(d, full: isFull(name), sound: isFull(name) && LivePrefs.sound) }
        }
    }

    /// App 退到后台：全停（回来再开）
    func pauseAll() {
        guard !paused else { return }
        paused = true
        for name in players.keys where players[name]?.running == true { stop(name, keep: true) }
    }

    func resumeAll() {
        guard paused else { return }
        paused = false
        for (name, d) in devices where ((tiles[name] ?? 0) + (fulls[name] ?? 0)) > 0 {
            start(d, full: isFull(name), sound: isFull(name) && LivePrefs.sound)
        }
    }

    private func start(_ d: Device, full: Bool, sound: Bool) {
        guard !paused else { return }
        let v = video(d.name)
        let p = full ? LivePrefs.full : LivePrefs.tile
        withSound[d.name] = sound
        v.start(target: d.name, seconds: 0, fps: p.fps, width: p.width, quality: p.quality, sound: sound,
                requestAudio: d.kind == .camera ? true : sound,
                lens: d.kind == .camera ? "back" : LivePrefs.lens, compat: LivePrefs.compat,
                flip: LivePrefs.flip, stamp: LivePrefs.stamp)
    }

    /// keep：只是暂停，看的人还在（回到前台再开）
    private func stop(_ name: String, keep: Bool = false) {
        guard let v = players[name] else { return }
        if v.frames > 0 {
            if let img = v.frame ?? v.lastFrame { DeviceStore.shared.setSnapshot(img, for: name) }
            DeviceStore.shared.markSeen(name)
        }
        v.stop()
        if !keep { withSound[name] = nil }
    }
}

/// 画面设置（存在 UserDefaults，和全屏里「画面设置」的开关是同一份）
enum LivePrefs {
    private static var d: UserDefaults { .standard }

    static var fps: Int { (d.object(forKey: "liveFps") as? Int) ?? 10 }
    static var width: Int { (d.object(forKey: "liveWidth") as? Int) ?? 480 }
    static var quality: Int { Int((d.object(forKey: "liveQuality") as? Double) ?? 50) }
    static var sound: Bool { (d.object(forKey: "liveSound") as? Bool) ?? true }
    static var lens: String { d.string(forKey: "liveLens") ?? "back" }
    static var compat: Bool { d.bool(forKey: "remoteVideoCompat") }
    static var flip: Bool { d.bool(forKey: "remoteVideoFlip") }
    static var stamp: Bool { (d.object(forKey: "remoteVideoStamp") as? Bool) ?? true }

    struct Profile { let fps: Int; let width: Int; let quality: Int }
    static let tile = Profile(fps: 6, width: 320, quality: 40)
    static var full: Profile { Profile(fps: fps, width: width, quality: quality) }

    static var tileParams: [String: Any] { ["fps": tile.fps, "width": tile.width, "quality": tile.quality] }
    static func fullParams(_ kind: DeviceKind) -> [String: Any] {
        kind == .camera ? [:] : ["fps": fps, "width": width, "quality": quality]
    }

    /// 首页小图：always 一直播、wifi 只在 Wi-Fi 下播、off 不播（只显示上次画面）
    static var tilePreview: String { d.string(forKey: "tilePreview") ?? "always" }
}

/// 现在是不是 Wi-Fi（小图「只在 Wi-Fi 下播」用）
@MainActor
final class Net: ObservableObject {
    static let shared = Net()
    @Published private(set) var onWiFi = true
    /// 系统里开了「低数据模式」：不多下东西
    @Published private(set) var saver = false
    private let monitor = NWPathMonitor()

    private init() {
        monitor.pathUpdateHandler = { path in
            let wifi = path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)
            let saver = path.isConstrained
            Task { @MainActor in
                if Net.shared.onWiFi != wifi { Net.shared.onWiFi = wifi }
                if Net.shared.saver != saver { Net.shared.saver = saver }
            }
        }
        monitor.start(queue: DispatchQueue(label: "yunkong.net"))
    }
}

// MARK: 横屏

/// 整个 App 平时只竖屏；全屏看画面时转横屏，看回放时跟着手机转
final class AppDelegate: NSObject, UIApplicationDelegate {
    static var mask: UIInterfaceOrientationMask = .portrait

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        Self.mask
    }
}

@MainActor
enum Orientation {
    /// rotate：马上转到哪个方向（不填就不强转，只放开能转的方向）
    static func set(_ mask: UIInterfaceOrientationMask, rotate: UIInterfaceOrientationMask? = nil) {
        AppDelegate.mask = mask
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for w in scene.windows {
                var vc = w.rootViewController
                while let c = vc {
                    c.setNeedsUpdateOfSupportedInterfaceOrientations()
                    vc = c.presentedViewController
                }
            }
            if let r = rotate { scene.requestGeometryUpdate(.iOS(interfaceOrientations: r)) { _ in } }
        }
    }

    static var isLandscape: Bool {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.interfaceOrientation.isLandscape ?? false
    }
}
