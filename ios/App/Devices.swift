import SwiftUI
import UIKit

// 控制台的设备：名字（被控端信箱名，遥控/<名字>/收件）、显示名、类型；
// 每台的状态（最近一次回应、电量、夜视、上次画面）存在手机上，下次打开还在。

enum DeviceKind: String, Codable, CaseIterable, Identifiable {
    case android, iphone, camera, computer
    var id: String { rawValue }

    var title: String {
        switch self {
        case .android: "安卓手机（法莉娅）"
        case .iphone: "iPhone（Vania）"
        case .camera: "监控摄像头"
        case .computer: "电脑"
        }
    }

    var short: String {
        switch self {
        case .android: "安卓"
        case .iphone: "iPhone"
        case .camera: "监控"
        case .computer: "电脑"
        }
    }

    var symbol: String {
        switch self {
        case .android: "smartphone"
        case .iphone: "iphone"
        case .camera: "web.camera"
        case .computer: "desktopcomputer"
        }
    }

    /// 没有画面时卡片底色的色相
    var tint: Color {
        switch self {
        case .android: Color(uiColor: .systemTeal)
        case .iphone: Color(uiColor: .systemBlue)
        case .camera: Color(uiColor: .systemIndigo)
        case .computer: Color(uiColor: .systemGray)
        }
    }

    /// 这类设备能做的事（监控走家里电脑的桥接，只有实时画面、夜视、信息）
    var actions: [String] {
        switch self {
        case .android: ["photo", "front", "audio", "torch", "ring", "location", "vibrate", "info", "update"]
        case .iphone: ["photo", "front", "audio", "torch", "ring", "location", "vibrate", "info"]
        case .camera: ["torch", "led", "flip", "mirror", "synctime", "quality", "info"]
        case .computer: ["info"]
        }
    }

    var hasVideo: Bool { self != .computer }
    var hasPlayback: Bool { self == .android || self == .camera }
    var hasMotion: Bool { self == .android }
    var hasGimbal: Bool { self == .iphone }

    /// 设备.json 里写的类型。门铃桥接写的是 doorbell，在 App 里按监控算（有哪些按钮看 cam_get 的 features）
    init?(file kind: String) {
        if kind == "doorbell" { self = .camera } else { self.init(rawValue: kind) }
    }

    /// 按名字猜类型：法莉娅是 A～D
    static func guess(_ name: String) -> DeviceKind {
        if ["A", "B", "C", "D"].contains(name.uppercased()) { return .android }
        if name.contains("监控") || name.contains("门铃") || name == "前门" || name.lowercased().contains("cam") { return .camera }
        return .iphone
    }
}

struct Device: Codable, Identifiable, Hashable {
    /// 信箱名，要和被控端填的一样
    var name: String
    /// 显示名，空着用 name
    var alias: String = ""
    var kind: DeviceKind

    var id: String { name }
    var title: String { alias.trimmingCharacters(in: .whitespaces).isEmpty ? name : alias }
}

struct DeviceStatus: Codable, Equatable {
    var lastSeen: Date?
    var lastMiss: Date?
    var battery: Int?
    var charging: Bool?
    /// 手电 / 夜视红外现在开着没有（监控从「设备信息」读，手机是上次发的）
    var torch: Bool?
    var info: String?
    var infoAt: Date?
    var snapshotAt: Date?

    var lowBattery: Bool { (battery ?? 100) <= 20 && charging != true }
}

/// 在线状态：按最近一次回应算（被控端没有心跳，控制台下拉或发指令时才知道）
enum Presence: Equatable {
    case online            // 5 分钟内回过话
    case seen(Date)        // 更早回过话
    case noAnswer          // 最近一次没等到回执
    case unknown           // 还没联系过

    init(_ s: DeviceStatus?, now: Date = Date()) {
        guard let s else { self = .unknown; return }
        if let miss = s.lastMiss, miss > (s.lastSeen ?? .distantPast) { self = .noAnswer; return }
        guard let seen = s.lastSeen else { self = .unknown; return }
        self = now.timeIntervalSince(seen) < 300 ? .online : .seen(seen)
    }

    var label: String {
        switch self {
        case .online: "在线"
        case .seen(let d): Format.ago(d)
        case .noAnswer: "没回应"
        case .unknown: "未检查"
        }
    }

    var color: Color {
        switch self {
        case .online: Theme.online
        case .seen: Color(uiColor: .systemGray)
        case .noAnswer: Theme.warning
        case .unknown: Color(uiColor: .systemGray2)
        }
    }

    var isOnline: Bool { self == .online }
}

enum Format {
    static func ago(_ d: Date, now: Date = Date()) -> String {
        let s = Int(now.timeIntervalSince(d))
        if s < 60 { return "刚刚" }
        if s < 3600 { return "\(s / 60) 分钟前" }
        if s < 86400 { return "\(s / 3600) 小时前" }
        if s < 86400 * 7 { return "\(s / 86400) 天前" }
        return day.string(from: d)
    }

    static let time: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "zh_CN"); f.dateFormat = "HH:mm"; return f
    }()
    static let timeSec: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "zh_CN"); f.dateFormat = "HH:mm:ss"; return f
    }()
    static let day: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "zh_CN"); f.dateFormat = "M月d日"; return f
    }()
    static let full: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "zh_CN"); f.dateFormat = "yyyy年M月d日 HH:mm:ss"; return f
    }()

    /// 按天分组的标题
    static func dayTitle(_ d: Date) -> String {
        let c = Calendar.current
        if c.isDateInToday(d) { return "今天" }
        if c.isDateInYesterday(d) { return "昨天" }
        return day.string(from: d)
    }
}

/// 存东西的文件夹：Application Support/Yunkong/
enum Storage {
    static let root: URL = {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Yunkong", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()

    static func folder(_ name: String) -> URL {
        let u = root.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// 设备名可能有中文、斜杠：文件名用 UTF-8 的十六进制
    static func safe(_ s: String) -> String { s.utf8.map { String(format: "%02x", $0) }.joined() }
}

@MainActor
final class DeviceStore: ObservableObject {
    static let shared = DeviceStore()

    @Published var devices: [Device] = [] { didSet { save() } }
    @Published private(set) var status: [String: DeviceStatus] = [:]
    @Published private(set) var snapshots: [String: UIImage] = [:]

    private let persist: Bool
    private let defaults = UserDefaults.standard

    private init() {
        if Demo.on {
            persist = false
            devices = Demo.devices
            status = Demo.status
            snapshots = Demo.snapshots
            return
        }
        persist = true
        if let d = defaults.data(forKey: "devices"), let list = try? JSONDecoder().decode([Device].self, from: d) {
            devices = list
        } else {
            // 第一次打开：小橘推送里选过的那台先放进来
            let t = Store.shared.remoteTarget.trimmingCharacters(in: .whitespaces)
            if !t.isEmpty { devices = [Device(name: t, kind: DeviceKind.guess(t))] }
        }
        if let d = defaults.data(forKey: "deviceStatus"),
           let s = try? JSONDecoder().decode([String: DeviceStatus].self, from: d) {
            status = s
        }
        for dev in devices {
            if let img = UIImage(contentsOfFile: snapshotURL(dev.name).path) { snapshots[dev.name] = img }
        }
    }

    func device(_ name: String) -> Device? { devices.first { $0.name == name } }
    func presence(_ name: String) -> Presence { Presence(status[name]) }

    // MARK: 增删改

    func add(_ d: Device) {
        guard device(d.name) == nil else { return }
        var gone = Set(defaults.stringArray(forKey: "removedDevices") ?? [])
        if gone.remove(d.name) != nil { defaults.set(Array(gone), forKey: "removedDevices") }
        devices.append(d)
    }

    // MARK: 自动找设备（不用再绑定一次）

    /// 在云盘 /小橘推送/遥控/ 下面找已经在用的被控端，没在控制台上的自动加进来。
    /// 算「在用」的：文件夹里有 设备.json（家里电脑的监控桥接写的，带类型和名字），
    /// 或者有 备用通道.json（安卓被控端 0.31+ 写的）。只有收件、录像这些的老测试文件夹不算。
    /// 自己从控制台删掉的不会再加回来。
    private(set) var discovering = false

    func discover() async {
        guard persist, !discovering else { return }
        let s = Store.shared
        guard !s.cloudToken.isEmpty else { return }
        discovering = true; defer { discovering = false }
        let cf = CloudFiles(base: s.cloudURL.isEmpty ? Store.defaultCloudURL : s.cloudURL,
                            readToken: s.cloudToken, writeToken: s.cloudToken)
        guard let folders = try? await cf.list("/小橘推送/遥控", limit: 100) else { return }
        let gone = Set(defaults.stringArray(forKey: "removedDevices") ?? [])
        for f in folders where f.isFolder && device(f.name) == nil && !gone.contains(f.name) {
            guard let files = try? await cf.list("/小橘推送/遥控/\(f.name)", limit: 100) else { continue }
            let names = Set(files.map(\.name))
            if names.contains("设备.json") {
                var kind = DeviceKind.guess(f.name)
                var alias = ""
                if let d = try? await cf.readData("/小橘推送/遥控/\(f.name)/设备.json"),
                   let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
                    if let k = o["kind"] as? String, let v = DeviceKind(file: k) { kind = v }
                    if let t = o["title"] as? String, t != f.name { alias = t }
                }
                add(Device(name: f.name, alias: alias, kind: kind))
            } else if names.contains("备用通道.json") {
                add(Device(name: f.name, kind: DeviceKind.guess(f.name)))
            }
        }
    }

    func update(_ d: Device) {
        guard let i = devices.firstIndex(where: { $0.name == d.name }) else { return }
        devices[i] = d
    }

    func remove(_ name: String) {
        // 记下来：自动找设备时不再把它加回来（手动添加还是可以）
        var gone = Set(defaults.stringArray(forKey: "removedDevices") ?? [])
        gone.insert(name)
        defaults.set(Array(gone), forKey: "removedDevices")
        devices.removeAll { $0.name == name }
        status[name] = nil
        snapshots[name] = nil
        try? FileManager.default.removeItem(at: snapshotURL(name))
        saveStatus()
    }

    func move(from: IndexSet, to: Int) { devices.move(fromOffsets: from, toOffset: to) }

    // MARK: 状态

    /// 收到这台的回执
    func heard(from target: String, action: String, text: String, image: UIImage?) {
        var s = status[target] ?? DeviceStatus()
        s.lastSeen = Date()
        if action == "info" {
            s.info = text; s.infoAt = Date()
            let b = Self.parseBattery(text)
            if let p = b.percent { s.battery = p }
            if let c = b.charging { s.charging = c }
            if let n = Self.parseNight(text) { s.torch = n }
        }
        status[target] = s
        if let image { setSnapshot(image, for: target) } else { saveStatus() }
    }

    /// 实时画面收到过画面：算它在线
    func markSeen(_ target: String) {
        var s = status[target] ?? DeviceStatus()
        s.lastSeen = Date()
        status[target] = s
        saveStatus()
    }

    /// 等不到回执
    func noAnswer(_ target: String) {
        var s = status[target] ?? DeviceStatus()
        s.lastMiss = Date()
        status[target] = s
        saveStatus()
    }

    func setTorch(_ on: Bool, for target: String) {
        var s = status[target] ?? DeviceStatus()
        s.torch = on
        status[target] = s
        saveStatus()
    }

    /// 拍照的回执、实时画面截图、看完实时画面的最后一帧：当这台的「上次画面」
    func setSnapshot(_ img: UIImage, for target: String) {
        snapshots[target] = img
        var s = status[target] ?? DeviceStatus()
        s.snapshotAt = Date()
        status[target] = s
        saveStatus()
        guard persist else { return }
        let url = snapshotURL(target)
        let small = Self.shrink(img, maxSide: 960)
        Task.detached { try? small.jpegData(compressionQuality: 0.8)?.write(to: url) }
    }

    /// 下拉刷新：给每台发「设备信息」，回执回来就更新卡片
    func refreshAll() {
        guard !Demo.on else { return }
        for d in devices where !RemoteControl.shared.isPending("info", on: d.name) {
            Task { await RemoteControl.shared.send("info", to: d.name, wait: 25) }
        }
    }

    // MARK: 读回执里的字

    /// 「电量：85%，没在充电」「电量：92%（在充电 / 插着电，4.10 V）」
    nonisolated static func parseBattery(_ text: String) -> (percent: Int?, charging: Bool?) {
        guard let r = text.range(of: #"电量[：:]\s*(\d{1,3})\s*%"#, options: .regularExpression) else { return (nil, nil) }
        let digits = text[r].filter(\.isNumber)
        let line = text[r.lowerBound...].prefix { $0 != "\n" }
        var charging: Bool?
        if line.contains("没在充电") || line.contains("没插电") || line.contains("未充电") { charging = false }
        else if line.contains("在充电") || line.contains("充电中") || line.contains("插着电") { charging = true }
        return (Int(digits), charging)
    }

    /// 监控桥接的「夜视红外：开」
    nonisolated static func parseNight(_ text: String) -> Bool? {
        if text.contains("夜视红外：开") { return true }
        if text.contains("夜视红外：关") { return false }
        return nil
    }

    nonisolated static func shrink(_ img: UIImage, maxSide: CGFloat) -> UIImage {
        let s = max(img.size.width, img.size.height)
        guard s > maxSide else { return img }
        let k = maxSide / s
        let size = CGSize(width: (img.size.width * k).rounded(), height: (img.size.height * k).rounded())
        let f = UIGraphicsImageRendererFormat.default(); f.scale = 1
        return UIGraphicsImageRenderer(size: size, format: f).image { _ in img.draw(in: CGRect(origin: .zero, size: size)) }
    }

    // MARK: 存

    private func snapshotURL(_ name: String) -> URL {
        Storage.folder("snapshots").appendingPathComponent(Storage.safe(name) + ".jpg")
    }

    private func save() {
        guard persist, let d = try? JSONEncoder().encode(devices) else { return }
        defaults.set(d, forKey: "devices")
    }

    private func saveStatus() {
        guard persist, let d = try? JSONEncoder().encode(status) else { return }
        defaults.set(d, forKey: "deviceStatus")
    }
}
