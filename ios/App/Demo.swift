import AVFoundation
import SwiftUI
import UIKit

// 演示模式：只在启动参数里有 -demo 时打开（GitHub 上用模拟器截图、自动点一遍用，正常打开 App 永远不会进来）。
// 放几台假设备、假状态、假录像；不连云盘、不发指令；点「存到相册」存的是一秒的假录像。
// 画面用 ios/scripts/demo/ 里的图（自己做的三维场景，只放进模拟器版），没有图就用代码画一间屋子。
// -screen home | home4（四台）| only（只有画面、能转的摄像头）| device | past | pad | live | tall（竖着全屏）| liveset | phone | om（大疆云台）| set | zones | recset | monitor
//         | feed | events | detail | settings | add：一打开就停在哪一页。
// -night：晚上。时间固定成下午 3:26 / 晚上 9:40，每次截的图都一样。
enum Demo {
    static let args = ProcessInfo.processInfo.arguments
    static let on = args.contains("-demo")
    static let night = args.contains("-night")
    static let screen: String = {
        guard on, let i = args.firstIndex(of: "-screen"), i + 1 < args.count else { return "" }
        return args[i + 1]
    }()
    private static var prepared = false

    static var startTab: AppTab {
        switch screen {
        case "feed": .feed
        case "settings", "events", "detail": .settings
        default: .home
        }
    }

    static var startPath: [Route] {
        switch screen {
        case "device", "pad", "live", "tall": [.device("前门")]
        case "past": [.device("前门", at: "door-1024")]
        case "phone", "om": [.device("Vania")]
        case "only", "rec": [.device("云台监控")]
        case "liveset": [.device("A")]
        case "set": [.device("前门"), .deviceSet("前门")]
        case "recset": [.device("监控"), .deviceSet("监控")]
        case "zones": [.device("前门"), .deviceSet("前门"), .zones("前门")]
        case "monitor": [.device("A"), .deviceSet("A"), .monitor("A")]
        default: []
        }
    }

    static var settingsPath: [Route] { ["events", "detail"].contains(screen) ? [.events("")] : [] }

    /// 换一个时区，让「现在」正好是下午 3:26（晚上是 9:40）。要在用到任何时间之前做
    static func setClock() {
        guard on else { return }
        let want = night ? 21 * 3600 + 40 * 60 : 15 * 3600 + 26 * 60
        var off = want - Int(Date().timeIntervalSince1970) % 86_400
        off += 59 - (off % 60 + 59) % 60   // 凑成整分钟：时区带零头的秒数时，日历和写时间的差一分钟
        if off > 43_200 { off -= 86_400 }
        if off < -43_200 { off += 86_400 }
        NSTimeZone.default = TimeZone(secondsFromGMT: off) ?? .current
    }

    static var now: Date { Date() }

    /// 门铃有哪些按钮、现在什么设置；放一条「正在做」，那一页才看得到那一块
    @MainActor static func prepare() {
        guard on, !prepared else { return }
        prepared = true
        UserDefaults.standard.set(screen == "pad", forKey: "padOpen")
        if screen == "events" { RemoteControl.shared.demoPending("audio", "A") }
    }

    static func setDefaults() {
        guard on else { return }
        let d = UserDefaults.standard
        for k in ["cam.features.前门", "cam.bell.前门", "gimbal.supported.前门", "cam.features.监控", "cam.bell.监控",
                  "gimbal.supported.监控", "liveStats", "actSecs"] { d.removeObject(forKey: k) }
        d.set(["info", "torch", "flip"], forKey: "cam.features.云台监控")
        d.set(screen != "rec", forKey: "cam.norecord.云台监控")
        d.set(true, forKey: "cam.silent.云台监控")
        d.set(true, forKey: "gimbal.supported.云台监控")
        d.set(["torch", "flip", "quality", "talk", "settings", "gimbal", "info", "record"], forKey: "cam.features.前门")
        d.set(true, forKey: "cam.bell.前门")
        d.set(true, forKey: "gimbal.supported.前门")
        d.set(false, forKey: "gimbal.supported.监控")
        d.set(screen == "live", forKey: "liveStats")
    }

    /// 真的一小段 mp4（1 秒），自动点一遍的时候试「存到相册」
    static func clip() async -> URL? {
        let to = FileManager.default.temporaryDirectory.appendingPathComponent("demo-\(UUID().uuidString.prefix(6)).mp4")
        guard let w = try? AVAssetWriter(outputURL: to, fileType: .mp4) else { return nil }
        let i = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 360])
        let a = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: i, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 640, kCVPixelBufferHeightKey as String: 360])
        w.add(i)
        guard w.startWriting() else { return nil }
        w.startSession(atSourceTime: .zero)
        for n in 0..<15 {
            while !i.isReadyForMoreMediaData { try? await Task.sleep(nanoseconds: 10_000_000) }
            var made: CVPixelBuffer?
            guard let pool = a.pixelBufferPool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) == kCVReturnSuccess, let b = made else { return nil }
            CVPixelBufferLockBaseAddress(b, [])
            if let p = CVPixelBufferGetBaseAddress(b) { memset(p, Int32(60 + n * 8), CVPixelBufferGetDataSize(b)) }
            CVPixelBufferUnlockBaseAddress(b, [])
            a.append(b, withPresentationTime: CMTime(value: CMTimeValue(n), timescale: 15))
        }
        i.markAsFinished()
        await w.finishWriting()
        return w.status == .completed ? to : nil
    }

    private static var recOff = true

    /// 假的回话
    static func reply(_ action: String, _ dev: String, _ x: [String: Any]) -> [String: Any] {
        switch action {
        case "cam_get":
            if dev == "前门" {
                return ["ok": true, "state": ["features": ["torch", "flip", "quality", "talk", "settings", "gimbal", "info", "record"],
                                              "night": false, "flip": false, "hd": true, "human_detect": true, "motion": true, "motion_sens": 60,
                                              "ring_volume": 80, "mic_gain": 120, "color_night": false, "track": true, "guard": true,
                                              "zones": [["x1": 20, "y1": 30, "x2": 82, "y2": 96]]] as [String: Any]]
            }
            let has: [String] = screen == "rec" ? ["info", "torch", "flip", "record"] : ["info", "torch", "flip"]
            if dev == "云台监控" { return ["ok": true, "state": ["features": has, "night": false, "flip": false] as [String: Any]] }
            return ["ok": true, "state": ["brightness": 50, "contrast": 55, "led": false, "night": false] as [String: Any]]
        case "gimbal": return ["ok": ["前门", "云台监控", "Vania"].contains(dev), "text": "转好了"]
        case "info": return ["ok": true, "text": "电量：64%（在充电）"]
        case "rec_get", "rec_set":   // 云台监控的录像本来关着，App 自己打开
            if action == "rec_set" { recOff = false }
            let on = dev != "云台监控" || !recOff
            var s: [String: Any] = ["continuous": on, "motion": on, "sens": 50, "pre": 5, "post": 15]
            var st: [String: Any] = ["recording": on, "allday_on": on]
            if dev != "云台监控" {
                s["night"] = true
                st.merge(["today_minutes": 584, "today_events": 12, "pending": 1, "pending_mb": 3.4, "ir_note": "白天（16:44 天黑后自动开夜视）"]) { $1 }
            }
            return ["ok": true, "text": "", "settings": s, "status": st]
        default: return ["ok": true, "text": "好了"]
        }
    }

    // MARK: 设备和状态

    /// 首页默认三台；别的页要用到第四台（书房，快没电）
    static let devices: [Device] = [
        Device(name: "前门", kind: .camera),
        Device(name: "监控", alias: "阳台", kind: .camera),
        Device(name: "A", alias: "客厅", kind: .android),
    ] + (["", "home"].contains(screen) ? [] : [["only", "rec"].contains(screen) ? Device(name: "云台监控", kind: .camera) : Device(name: "Vania", alias: "书房", kind: .iphone)])

    static var status: [String: DeviceStatus] {
        let n = now
        return [
            "前门": DeviceStatus(lastSeen: n.addingTimeInterval(-40), battery: 86, charging: true, torch: false, snapshotAt: n.addingTimeInterval(-120)),
            "A": DeviceStatus(lastSeen: n.addingTimeInterval(-90), battery: 64, charging: true, torch: false, snapshotAt: n.addingTimeInterval(-1800)),
            "Vania": DeviceStatus(lastSeen: n.addingTimeInterval(-600), battery: 12, charging: false, snapshotAt: n.addingTimeInterval(-600)),
            "监控": DeviceStatus(lastSeen: n.addingTimeInterval(-60), snapshotAt: n.addingTimeInterval(-60)),
        ]
    }

    private static var files: [String: UIImage] = [:]
    /// 仓库里的示例图；没放进来就画一间
    static func picture(_ name: String, _ seed: Int = 0) -> UIImage {
        if let i = files[name] { return i }
        let i = Bundle.main.url(forResource: "demo-" + name, withExtension: "jpg").flatMap { UIImage(contentsOfFile: $0.path) }
            ?? room(seed, night: night)
        files[name] = i
        return i
    }

    static func liveFrame(_ d: Device) -> UIImage? {
        switch d.name {
        case "前门": picture(night ? "door-ir-live" : "door-live", 0)
        case "A": picture(night ? "living-ir" : "living", 1)
        case "监控": picture(night ? "balcony-ir" : "balcony", 2)
        default: picture("study", 2)
        }
    }

    static var snapshots: [String: UIImage] {
        Dictionary(uniqueKeysWithValues: devices.compactMap { d in liveFrame(d).map { (d.name, $0) } })
    }

    // MARK: 最近做过的

    static func events() -> ([ConsoleEvent], [UUID: UIImage]) {
        let n = now
        func e(_ ago: TimeInterval, _ t: String, _ a: String, _ text: String, _ o: ConsoleEvent.Outcome = .ok, image: Bool = false) -> ConsoleEvent {
            ConsoleEvent(date: n.addingTimeInterval(-ago), target: t, action: a, text: text, outcome: o, hasImage: image)
        }
        let list = [
            e(120, "前门", "video", "实时画面截图（存到相册了）", image: true),
            e(360, "A", "photo", "拍好了（后置，1280×960）\n（2.1 秒）", image: true),
            e(600, "Vania", "info", "它没回话。看看那台设备开着没有、口令和名字对不对。", .failed),
            e(2400, "Vania", "ring", "响完了\n（5.4 秒）"),
            e(3600, "A", "torch", "手电开了\n（0.6 秒）"),
            e(86400 + 1200, "前门", "gimbal", "转好了\n（1.2 秒）"),
            e(86400 + 4000, "A", "audio", "录好了，10 秒\n（12.3 秒）"),
        ]
        return (list, [list[0].id: picture("door-live"), list[1].id: picture("living", 1)])
    }

    // MARK: 录像

    static func records(_ device: String) -> [MonitorEvent] {
        let c = Calendar.current, today = c.startOfDay(for: now)
        func r(_ name: String, _ back: Int, _ h: Int, _ m: Int, _ secs: Int, _ labels: String, _ pic: String, sound: Bool = false) -> MonitorEvent? {
            guard let at = c.date(byAdding: .day, value: -back, to: today)?.addingTimeInterval(TimeInterval(h * 3600 + m * 60)), at < now else { return nil }
            return MonitorEvent(name: name, at: at, dur: secs * 1000, motions: 2, video: !sound, uploaded: "/demo", size: 1 << 20,
                                labels: labels, sound: sound, thumb: sound ? nil : picture(pic, 1))
        }
        /// 光线、树影一动就录的
        func moves(_ id: String, _ back: Int, _ pic: String, _ hours: [Int]) -> [MonitorEvent?] {
            hours.enumerated().map { i, h in r("\(id)-m\(back)\(i)", back, h, 7 + i * 11 % 48, 8 + i * 5 % 14, "", pic) }
        }
        switch device {
        case "前门":
            return ([r("door-0741", 0, 7, 41, 12, "猫", "door-cat"), r("door-1024", 0, 10, 24, 38, "人×1", "door-now"),
                    r("door-1025", 0, 10, 25, 20, "人×1", "door-now"), r("door-1027", 0, 10, 27, 16, "", "door-far"),
                    r("door-2032", 0, 20, 32, 46, "人×1", "door-bag-ir"),
                    r("door-y2114", 1, 21, 14, 24, "人×1、按门铃", "door-bell-ir"), r("door-y1630", 1, 16, 30, 18, "", "door-cat"),
                    r("door-y1102", 1, 11, 2, 29, "人×1", "door-now"), r("door-z0915", 3, 9, 15, 33, "人×1", "door-now")]
                    + moves("door", 0, "door-far", [6, 8, 9, 12, 13, 14]) + moves("door", 1, "door-far", [8, 12, 14, 18])).compactMap { $0 }
        case "A":
            return [r("living-1210", 0, 12, 10, 15, "猫", "living-cat"), r("living-1405", 0, 14, 5, 9, "", "", sound: true),
                    r("living-y1820", 1, 18, 20, 21, "猫", "living-cat")].compactMap { $0 }
        case "监控": return (moves("balcony", 0, "balcony", [7, 8, 10, 11, 13]) + moves("balcony", 1, "balcony", [8, 9, 13, 17])).compactMap { $0 }
        default: return []
        }
    }

    /// 全天录像：10 分钟一段，中间断过一阵；今天的最后一段正在录
    static func recDay(_ day: String, _ device: String) -> RecDay {
        let start = RecDay.start(day), end = min(now, start.addingTimeInterval(86_400))
        guard device != "云台监控", start < now, start > now.addingTimeInterval(-10 * 86_400) else { return RecDay() }
        var segs: [RecPiece] = [], t = start.addingTimeInterval(6 * 3600)
        while t < end {
            let h = t.timeIntervalSince(start) / 3600
            if !(13.1..<14).contains(h) {
                let live = t.addingTimeInterval(600) > now
                segs.append(RecPiece(name: "all-\(Int(t.timeIntervalSince1970))", at: t, dur: live ? now.timeIntervalSince(t) : 600,
                                     path: live ? "" : "/demo", live: live))
            }
            t = t.addingTimeInterval(600)
        }
        var r = RecDay()
        r.day = day; r.segments = segs; r.loadedAt = Date()
        return r
    }

    // MARK: 画面（代码画一间屋子，像监控拍的）

    static func room(_ seed: Int, night: Bool = false) -> UIImage {
        let W: CGFloat = 1280, H: CGFloat = 720   // 和真监控一样 16:9
        let f = UIGraphicsImageRendererFormat.default(); f.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: W, height: H), format: f).image { ctx in
            let c = ctx.cgContext
            let walls: [(UInt32, UInt32, UInt32)] = [(0xc9bfae, 0xa89c88, 0x6f6252), (0xb9c4c9, 0x93a1a8, 0x5d5148), (0xc8c2b4, 0xa39c8c, 0x7a6a58)]
            var (wallTop, wallBottom, floorC) = walls[seed % walls.count]
            if night { (wallTop, wallBottom, floorC) = (0x8c8f8c, 0x666966, 0x3e403e) }

            func grad(_ a: UInt32, _ b: UInt32, _ r: CGRect) {
                let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                   colors: [UIColor(hex: a).cgColor, UIColor(hex: b).cgColor] as CFArray, locations: [0, 1])!
                c.saveGState(); c.clip(to: r)
                c.drawLinearGradient(g, start: CGPoint(x: r.midX, y: r.minY), end: CGPoint(x: r.midX, y: r.maxY), options: [])
                c.restoreGState()
            }

            // 墙
            grad(wallTop, wallBottom, CGRect(x: 0, y: 0, width: W, height: H * 0.64))
            // 地板（透视）
            let floor = UIBezierPath()
            floor.move(to: CGPoint(x: 0, y: H * 0.64)); floor.addLine(to: CGPoint(x: W, y: H * 0.64))
            floor.addLine(to: CGPoint(x: W, y: H)); floor.addLine(to: CGPoint(x: 0, y: H)); floor.close()
            UIColor(hex: floorC).setFill(); floor.fill()
            UIColor(white: 0, alpha: 0.12).setStroke()
            for i in 0..<9 {
                let x = W * CGFloat(i) / 8
                let p = UIBezierPath(); p.move(to: CGPoint(x: W / 2 + (x - W / 2) * 0.55, y: H * 0.64)); p.addLine(to: CGPoint(x: x, y: H))
                p.lineWidth = 2; p.stroke()
            }
            // 窗户
            let win = CGRect(x: W * 0.56, y: H * 0.12, width: W * 0.30, height: H * 0.34)
            grad(night ? 0x2a2e2a : 0xdfe9f0, night ? 0x1c1f1c : 0xb7cddb, win)
            UIColor(hex: night ? 0x9a9d9a : 0xf4f1ea).setStroke()
            let frame = UIBezierPath(rect: win); frame.lineWidth = 12; frame.stroke()
            let mid = UIBezierPath(); mid.move(to: CGPoint(x: win.midX, y: win.minY)); mid.addLine(to: CGPoint(x: win.midX, y: win.maxY))
            mid.move(to: CGPoint(x: win.minX, y: win.midY)); mid.addLine(to: CGPoint(x: win.maxX, y: win.midY))
            mid.lineWidth = 8; mid.stroke()
            // 门
            let door = CGRect(x: W * 0.08, y: H * 0.18, width: W * 0.13, height: H * 0.46)
            UIColor(hex: night ? 0x555855 : 0x8a6f55).setFill(); UIBezierPath(rect: door).fill()
            UIColor(white: 1, alpha: 0.5).setFill()
            UIBezierPath(ovalIn: CGRect(x: door.maxX - 30, y: door.midY, width: 14, height: 14)).fill()
            // 沙发 / 柜子
            let sofa = CGRect(x: W * 0.30, y: H * 0.50, width: W * 0.44, height: H * 0.24)
            UIColor(hex: night ? 0x4a4d4a : (seed == 1 ? 0x56708a : 0x7b8a6a)).setFill()
            UIBezierPath(roundedRect: sofa, cornerRadius: 26).fill()
            UIColor(white: 0, alpha: 0.18).setFill()
            UIBezierPath(roundedRect: sofa.insetBy(dx: 18, dy: 40).offsetBy(dx: 0, dy: 20), cornerRadius: 16).fill()
            // 灯光
            if !night {
                let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                   colors: [UIColor(white: 1, alpha: 0.35).cgColor, UIColor(white: 1, alpha: 0).cgColor] as CFArray,
                                   locations: [0, 1])!
                c.drawRadialGradient(g, startCenter: CGPoint(x: W * 0.7, y: H * 0.3), startRadius: 0,
                                     endCenter: CGPoint(x: W * 0.7, y: H * 0.3), endRadius: W * 0.5, options: [])
            }
            // 暗角
            let v = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                               colors: [UIColor(white: 0, alpha: 0).cgColor, UIColor(white: 0, alpha: 0.45).cgColor] as CFArray,
                               locations: [0.55, 1])!
            c.drawRadialGradient(v, startCenter: CGPoint(x: W / 2, y: H / 2), startRadius: 0,
                                 endCenter: CGPoint(x: W / 2, y: H / 2), endRadius: W * 0.62, options: [.drawsAfterEndLocation])
            // 画面上的字（时间、通道）
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedDigitSystemFont(ofSize: 30, weight: .semibold),
                .foregroundColor: UIColor.white,
                .strokeColor: UIColor.black, .strokeWidth: -2.5,
            ]
            let ts = DateFormatter(); ts.dateFormat = "yyyy-MM-dd  HH:mm:ss"
            (ts.string(from: Date()) as NSString).draw(at: CGPoint(x: 28, y: 22), withAttributes: attrs)
            ("CH\(seed + 1)" as NSString).draw(at: CGPoint(x: W - 96, y: H - 56), withAttributes: attrs)
        }
    }
}
