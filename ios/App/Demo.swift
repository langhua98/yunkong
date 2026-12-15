import SwiftUI
import UIKit

// 演示模式：只在启动参数里有 -demo 时打开（GitHub 上用模拟器截图用，正常打开 App 永远不会进来）。
// 放几台假设备、假状态、假记录，画面是代码画的；不连云盘、不发指令、不存东西。
// -screen console | device | live | events | settings | add：一打开就停在哪一页。
enum Demo {
    static let args = ProcessInfo.processInfo.arguments
    static let on = args.contains("-demo")
    static let screen: String = {
        guard on, let i = args.firstIndex(of: "-screen"), i + 1 < args.count else { return "" }
        return args[i + 1]
    }()
    static var livePresented = false
    private static var prepared = false

    static var startTab: AppTab {
        switch screen {
        case "events": .events
        case "settings": .settings
        default: .console
        }
    }

    static var startPath: [Route] {
        switch screen {
        case "device", "live": [.device("监控")]
        case "playback": [.device("A"), .playback("A")]
        case "timeline", "recset": [.device("监控"), .playback("监控")]
        default: []
        }
    }

    /// 控制台上这几台的小图在「实时」
    static let tileLive: Set<String> = ["监控", "A"]

    /// 放一条「正在执行」，控制台和事件页才看得到那一块
    @MainActor static func prepare() {
        guard on, !prepared else { return }
        prepared = true
        if ["console", "events"].contains(screen) { RemoteControl.shared.demoPending("audio", "A") }
    }

    // MARK: 设备和状态

    static let devices: [Device] = [
        Device(name: "监控", alias: "门口", kind: .camera),
        Device(name: "A", alias: "客厅", kind: .android),
        Device(name: "Vania", alias: "书房", kind: .iphone),
        Device(name: "B", alias: "阳台", kind: .android),
    ]

    static var status: [String: DeviceStatus] {
        let now = Date()
        return [
            "监控": DeviceStatus(lastSeen: now.addingTimeInterval(-40), battery: 86, charging: false, torch: false,
                               info: cameraInfo, infoAt: now.addingTimeInterval(-40), snapshotAt: now.addingTimeInterval(-120)),
            "A": DeviceStatus(lastSeen: now.addingTimeInterval(-90), battery: 64, charging: true, torch: true,
                              snapshotAt: now.addingTimeInterval(-1800)),
            "Vania": DeviceStatus(lastSeen: now.addingTimeInterval(-3 * 3600), battery: 18, charging: false),
            "B": DeviceStatus(lastSeen: now.addingTimeInterval(-2 * 86400), lastMiss: now.addingTimeInterval(-600),
                              battery: 41, charging: false, snapshotAt: now.addingTimeInterval(-2 * 86400)),
        ]
    }

    static let cameraInfo = "监控：TKX11E1（局域网）\n电量：86%（没插电，用电池，3.93 V）\n夜视红外：关  指示灯：灭\n省电模式：开"

    static var snapshots: [String: UIImage] {
        ["监控": cameraScene, "A": room(1), "B": room(2, night: true)]
    }

    static let cameraScene = room(0)
    static func liveFrame(_ d: Device) -> UIImage? { d.kind == .camera ? cameraScene : room(1) }

    // MARK: 记录

    static func events() -> ([ConsoleEvent], [UUID: UIImage]) {
        let now = Date()
        func e(_ ago: TimeInterval, _ t: String, _ a: String, _ text: String, _ o: ConsoleEvent.Outcome = .ok,
               image: Bool = false) -> ConsoleEvent {
            ConsoleEvent(date: now.addingTimeInterval(-ago), target: t, action: a, text: text, outcome: o, hasImage: image)
        }
        let list = [
            e(120, "监控", "info", cameraInfo + "\n（0.8 秒）"),
            e(360, "A", "photo", "拍好了（后置，1280×960）\n（2.1 秒）", image: true),
            e(600, "B", "info", "设备信息：等不到回执。确认对方开着待命、口令和设备名一致。", .failed),
            e(2400, "Vania", "location", "纬度 31.23，经度 121.47，精度 10 米\n（3.4 秒）"),
            e(3600, "A", "torch", "手电开了\n（0.6 秒）"),
            e(86400 + 1200, "监控", "video", "实时画面截图（已存到相册）", image: true),
            e(86400 + 4000, "A", "audio", "录好了，10 秒\n（12.3 秒）"),
        ]
        var imgs: [UUID: UIImage] = [:]
        imgs[list[1].id] = room(1)
        imgs[list[5].id] = cameraScene
        return (list, imgs)
    }

    // MARK: 录像（回放页）

    static let recordings: [MonitorEvent] = {
        let now = Date()
        func r(_ ago: TimeInterval, _ dur: Int, _ labels: String, _ seed: Int, night: Bool = false, sound: Bool = false,
               cloud: Bool = true) -> MonitorEvent {
            MonitorEvent(name: "demo-\(Int(ago))", at: now.addingTimeInterval(-ago), dur: dur, motions: 2, video: !sound,
                         uploaded: cloud ? "/demo" : "", size: 1 << 20, labels: labels, sound: sound,
                         thumb: Demo.room(seed, night: night))
        }
        return [
            r(600, 42_000, "人×1", 1),
            r(2_700, 18_000, "猫", 1),
            r(5_400, 9_000, "", 1, sound: true, cloud: false),
            r(9_000, 65_000, "人×2", 0),
            r(86_400 + 3_000, 31_000, "人×1", 2, night: true),
            r(86_400 + 9_000, 12_000, "", 2, night: true, cloud: false),
        ]
    }()

    /// 监控「全天」时间轴：今天 0 点到现在每 10 分钟一段（凌晨断过半小时），最后一段正在录；有动静的几段
    static let timeline: RecDay = {
        let cal = Calendar.current
        let now = Date()
        let start = cal.startOfDay(for: now)
        var segs: [RecPiece] = []
        var t = start
        while t < now.addingTimeInterval(-600) {
            let h = cal.component(.hour, from: t), m = cal.component(.minute, from: t)
            if !(h == 3 && (10..<40).contains(m)) {
                segs.append(RecPiece(name: "全天-\(Int(t.timeIntervalSince1970))", at: t, dur: 600, path: "/demo"))
            }
            t = t.addingTimeInterval(600)
        }
        segs.append(RecPiece(name: "全天-live", at: t, dur: now.timeIntervalSince(t), path: "", live: true))
        let evs = [1.2, 6.9, 7.4, 8.1, 12.6, 13.0].compactMap { hrs -> RecPiece? in
            let at = start.addingTimeInterval(hrs * 3600)
            return at < now ? RecPiece(name: "动静-\(hrs)", at: at, dur: 40 + hrs * 3, path: "/demo") : nil
        }
        return RecDay(day: RecDay.today, segments: segs, events: evs,
                      days: [RecDay.today, RecDay.fmt.string(from: now.addingTimeInterval(-86_400)),
                             RecDay.fmt.string(from: now.addingTimeInterval(-2 * 86_400))])
    }()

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
