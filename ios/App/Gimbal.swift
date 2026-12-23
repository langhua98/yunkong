import SwiftUI

// 转镜头：前门、云台监控自己的云台，和夹着 iPhone 的大疆 OM。摇杆：推着就转，松手就停。

/// 摇杆推到哪儿、该发什么（桥接还不会「一直转」的时候用）。桥接每条只会「转几度就停」，正在转时又来的只留最新一条，
/// 所以要让下一条总在这一条转完之前到，中间才不停顿；早了没关系，多的会被顶掉。转一下要多久每台不一样，
/// 看回执学：有被顶掉的就发慢一点，没有就快一点（Pace，每台记着）。松手就不再发。
/// 只管算，不碰网络，和网页的 StickPlan 一样。
struct StickPlan {
    /// bell：门铃，5° 就是 5°；cam：YIIOT 云台监控，5 = 最小的一下（实际约 12°）；
    /// om：大疆，那台 iPhone 一条做完才做下一条，只能一段一段转，两个方向能一起
    enum Style { case bell, cam, om }
    enum Move: Equatable {
        case yaw(Double), pitch(Double), run(yaw: Double, pitch: Double), stop

        var args: [String: Any] {
            switch self {
            case .yaw(let d): return ["action": "turn", "yaw": d]
            case .pitch(let d): return ["action": "turn", "pitch": d]
            case .run(let y, let p): return ["action": "move", "yaw": y, "pitch": p, "ms": 800]
            case .stop: return ["action": "stop"]
            }
        }
        /// 转多少度；不是 turn 的是 0
        var turn: Int {
            switch self {
            case .yaw(let d), .pitch(let d): return Int(abs(d))
            default: return 0
            }
        }
        /// 踩刹车的那一条：没成功也不用说
        var brake: Bool { self == .stop || turn == 1 }
    }

    /// 几秒发一条（按一下转多少度分开记）
    struct Pace: Equatable {
        var beat: [Int: Double] = [:]
        /// 已经碰到过「太快」：以后小步试
        var met: Set<Int> = []
        var trip: Double?

        func at(_ size: Int) -> Double { beat[size] ?? (size == 10 ? 0.42 : 0.35) }

        /// 收到回执：done 是转了，false 是被新的顶掉了；took 是一来一回几秒
        mutating func heard(_ m: Move, done: Bool, took: Double) {
            let a = m.turn
            guard a >= 5 else { return }
            let best = min(took, (trip ?? took) + 0.03)
            trip = best
            let slow = !done || took > best + 1.2   // 越等越久：对方在排队，也慢一点
            if slow { met.insert(a) }
            beat[a] = min(1.2, max(0.15, at(a) * (slow ? 1.1 : met.contains(a) ? 0.985 : 0.93)))
        }
    }

    static let dead = 0.2
    let style: Style
    var pace: Pace
    /// 往哪边推：右、上为正
    private(set) var x = 0.0, y = 0.0
    private var push = 0.0            // 推了多少：0～1
    private var owe = (x: 0.0, y: 0.0)   // 斜着推：两个方向轮流，欠得多的先转
    private var due = 0.0
    private var last: Move?
    private(set) var sent = 0

    init(style: Style, pace: Pace = Pace()) { self.style = style; self.pace = pace }

    /// 手推到 (x, y)，推到底是 1。偏一点点的当成没偏，免得左右转的时候上下乱动。换了方向回 true
    @discardableResult
    mutating func aim(_ ax: Double, _ ay: Double, at now: Double) -> Bool {
        var nx = ax, ny = ay
        let m = hypot(ax, ay), was = x != 0 || y != 0
        if m < Self.dead { nx = 0; ny = 0 }
        else if abs(ax) < abs(ay) * 0.38 { nx = 0 }
        else if abs(ay) < abs(ax) * 0.38 { ny = 0 }
        let turned = Self.sign(nx) != Self.sign(x) || Self.sign(ny) != Self.sign(y)
        if turned { owe = (0, 0); due = was ? now : now + 0.06 }   // 换方向马上发；刚推的一瞬间方向还没推准，等一下下
        x = nx; y = ny
        push = nx == 0 && ny == 0 ? 0 : min(1, (m - Self.dead) / (1 - Self.dead))
        return turned
    }

    /// 往哪边、多快：-1～1，长连接上发的就是它
    var vector: (x: Double, y: Double) {
        let m = hypot(x, y)
        guard m > 0 else { return (0, 0) }
        let v = (0.1 + 0.9 * push) / m
        return (x * v, y * v)
    }

    /// 现在该发的一条；还不到时候、路上的太多，是 nil
    mutating func next(at now: Double, flying: Int) -> Move? {
        guard x != 0 || y != 0, now >= due else { return nil }
        if style == .om {
            guard flying == 0 else { return nil }
            let m = hypot(x, y), v = 8 + 22 * push
            sent += 1
            return .run(yaw: (v * x / m).rounded(), pitch: (v * y / m).rounded())
        }
        guard flying < 6 else { return nil }
        let sum = abs(x) + abs(y), a = Double(size)
        owe = (owe.x + abs(x) / sum, owe.y + abs(y) / sum)
        let side = owe.x >= owe.y
        if side { owe.x -= 1 } else { owe.y -= 1 }
        sent += 1
        due = max(due, now - 0.06) + gap
        let m: Move = side ? .yaw(Self.sign(x) * a) : .pitch(Self.sign(y) * a)
        last = m
        return m
    }

    /// 松手：轻轻拨一下的还没来得及发，补一小步；连着转的踩一脚刹车，不然排着的那条还会转完。
    /// 云台监控有「停」；门铃没有，发个 1 度的，把排着的那条顶掉
    mutating func release(at now: Double, flying: Int) -> Move? {
        defer { self = StickPlan(style: style, pace: pace) }
        if sent == 0, x != 0 || y != 0 { due = 0; push = 0; return next(at: now, flying: flying) }
        guard sent > 1 else { return nil }
        switch (style, last) {
        case (.cam, _): return .stop
        case (.bell, .yaw(let d)): return .yaw(Self.sign(d))
        case (.bell, .pitch(let d)): return .pitch(Self.sign(d))
        default: return nil
        }
    }

    /// 一下转多少：门铃推得多用 10 度的，转起来快一倍
    private var size: Int { style == .bell && push >= 0.6 ? 10 : 5 }
    /// 隔多久发下一条。推得多（flow 以上）连着转；再轻就一下一下，方便对准
    private var gap: Double {
        let b = pace.at(size), flow = style == .bell ? 0.25 : 0.5
        return push >= flow ? b : max(b, 0.9 - (0.9 - b) * push / flow)
    }
    private static func sign(_ v: Double) -> Double { v > 0 ? 1 : v < 0 ? -1 : 0 }
}

/// 摇杆的长连接（桥接报了 "drive" 才用，格式见 docs/电脑交接.md 的任务 17）：像对讲那样开一个房间，叫桥接进来听，
/// 推着的时候每 50 毫秒说一次现在推到哪，桥接带着电机一直转，中间不等来回。
/// 摇杆一摆出来就先连好；没连上照样能用 StickPlan 转。和网页的 DriveLink 一样
@MainActor
final class DriveLink {
    let name: String
    private(set) var ready = false
    private var ws: URLSessionWebSocketTask?
    private var watch: Task<Void, Never>?
    private var brake: Task<Void, Never>?
    private var again = 0.0, at = 0.0
    private var writing = 0            // 还没写出去的
    /// 桥接说没有的：这次打开 App 不再问
    private static var refused: Set<String> = []

    private static var all: [String: DriveLink] = [:]
    /// 一台一条：设备页上面盖着全屏的时候两个摇杆都在，用同一条
    static func of(_ name: String) -> DriveLink {
        if let l = all[name] { return l }
        let l = DriveLink(name)
        all[name] = l
        return l
    }
    /// 哪几个摇杆在用
    private var users: Set<ObjectIdentifier> = []
    /// 桥接进来又走了几回：越连不住隔越久再连
    private var lost = 0, readyAt = 0.0
    /// 桥接说「这会儿不行」几回了（门铃还没醒）
    private var nos = 0

    private init(_ name: String) { self.name = name }

    private var now: Double { ProcessInfo.processInfo.systemUptime }
    private var wanted: Bool {
        !Demo.on && !Self.refused.contains(name) && !Store.shared.cloudToken.isEmpty && CamStore.shared.of(name).says("drive")
    }

    /// 摇杆摆出来了
    func warm(_ user: AnyObject) {
        users.insert(ObjectIdentifier(user))
        guard watch == nil else { return }
        watch = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.check()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    /// 摇杆收起来了、切到后台了：没人用就断开
    func cool(_ user: AnyObject) {
        users.remove(ObjectIdentifier(user))
        guard users.isEmpty else { return }
        watch?.cancel(); watch = nil
        close()
    }

    private func check() {
        guard wanted else { close(); return }
        if ws == nil { if now >= again { open() } }
        else if !ready { if now - at > 25 { drop(30) } }
        else if now - at > 10 { say(0, 0) }   // 没推也隔一会儿说一声，桥接知道人还在
    }

    private func open() {
        let s = Store.shared
        let base = (s.cloudURL.isEmpty ? Store.defaultCloudURL : s.cloudURL).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let room = "stick-" + String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16)).lowercased()
        let wsBase: String = base.hasPrefix("https") ? "wss" + base.dropFirst(5) : "ws" + base.dropFirst(4)
        var c = URLComponents(string: wsBase + "/api/agent/v1/stream")
        c?.queryItems = [URLQueryItem(name: "room", value: room), URLQueryItem(name: "role", value: "pub")]
        at = now
        guard let url = c?.url else { again = now + 30; return }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(s.cloudToken)", forHTTPHeaderField: "Authorization")
        let ws = URLSession.shared.webSocketTask(with: req)
        self.ws = ws; writing = 0
        ws.resume()
        Task { await listen(ws, room) }
    }

    /// 云盘连上先说一句 {"subs":0}，桥接进来了是 {"subs":1}，走了又是 0
    private func listen(_ ws: URLSessionWebSocketTask, _ room: String) async {
        var asked = false
        while self.ws === ws {
            guard let msg = try? await ws.receive() else { if self.ws === ws { drop(5) }; return }
            guard self.ws === ws else { return }
            if !asked { asked = true; Task { await invite(ws, room) } }
            guard case .string(let t) = msg,
                  let j = try? JSONSerialization.jsonObject(with: Data(t.utf8)) as? [String: Any],
                  let n = (j["subs"] as? NSNumber)?.intValue else { continue }
            if ready, n == 0 {
                lost = now - readyAt > 60 ? 1 : lost + 1
                drop(min(60, 3 * pow(2, Double(lost - 1))))
                return
            }
            if n > 0, !ready { ready = true; readyAt = now; nos = 0 }
        }
    }

    private func invite(_ ws: URLSessionWebSocketTask, _ room: String) async {
        var got: [String: Any]?
        _ = await RemoteControl.shared.send("gimbal", to: name, wait: 15, extra: ["action": "drive", "room": room], quiet: true, heard: { got = $0 })
        guard self.ws === ws else { return }
        if let got {
            if (got["ok"] as? Bool) != false { return }
            if RemoteControl.lacks(got) { Self.refused.insert(name) }
        } else if ready { return }
        drop(min(30, 3 * pow(2, Double(nos))))   // 过几秒再问，越问越慢
        nos += 1
    }

    /// 开始推了还没连上：不等了，马上再试一次
    func hurry() {
        guard ws == nil, again > now, watch != nil else { return }
        again = 0
        check()
    }

    /// 断开，过几秒再连
    private func drop(_ wait: Double) { close(); again = now + wait }

    private func close() {
        let old = ws
        ws = nil; ready = false
        brake?.cancel(); brake = nil
        old?.cancel(with: .goingAway, reason: nil)
    }

    func push(_ v: (x: Double, y: Double)) {
        brake?.cancel(); brake = nil
        say(v.x, v.y)
    }

    /// 停。多说几遍：云盘那边两条挨得太近（33 毫秒）会丢掉后一条。
    /// again：轻轻一拨的，先照刚才的方向再说几遍（45 毫秒一遍）才停，至少转一小步
    func stop(_ v: (x: Double, y: Double) = (0, 0), again: Int = 0) {
        brake?.cancel()
        var steps: [(wait: Double, x: Double, y: Double)] = []
        for _ in 0..<max(0, again) { steps.append((0.045, v.x, v.y)) }
        for t in [again > 0 ? 0.045 : 0.0, 0.06, 0.09, 0.15, 0.2, 0.3] { steps.append((t, 0, 0)) }
        let all = steps
        brake = Task { [weak self] in
            for s in all {
                if s.wait > 0 { try? await Task.sleep(nanoseconds: UInt64(s.wait * 1e9)) }
                guard let self, !Task.isCancelled, self.ready else { return }
                self.say(s.x, s.y)
            }
        }
    }

    /// 说一次推到哪。网络堵住的时候不往里堆：堆着的到了也是旧的
    private func say(_ x: Double, _ y: Double) {
        guard let ws else { return }
        guard writing < 4 else { if now - at > 1.5 { drop(1) }; return }
        at = now
        writing += 1
        ws.send(.data(Self.packet(x, y, UInt64(Date().timeIntervalSince1970 * 1000)))) { [weak self] _ in
            Task { @MainActor in if let self, self.ws === ws { self.writing -= 1 } }
        }
    }

    /// [9][1][x][y][毫秒时间戳 8 字节大端]。x 右为正、y 上为正，-100～100
    nonisolated static func packet(_ x: Double, _ y: Double, _ ms: UInt64) -> Data {
        func b(_ v: Double) -> UInt8 { UInt8(bitPattern: Int8(max(-100, min(100, (v * 100).rounded())))) }
        return Data([9, 1, b(x), b(y)]) + withUnsafeBytes(of: ms.bigEndian) { Data($0) }
    }
}

/// 推着的时候一直发，松手就不发了。一秒要发好几条，不记进「最近做过的」
@MainActor
final class GimbalJog: ObservableObject {
    @Published private(set) var pushing = false
    @Published private(set) var flying = 0
    /// 刚才往哪边转了几下（旁白念的）
    @Published private(set) var said = ""
    private(set) var plan = StickPlan(style: .bell)
    private var stuck = false, round = 0, turns = 0
    private var loop: Task<Void, Never>?
    /// 桥接会「一直转」的走这条（大疆没有）
    private var link: DriveLink?
    private var linked = false, since = 0.0
    /// 每台几秒发一条合适：记着，下次一推就顺
    private static var paces: [String: StickPlan.Pace] = [:]

    var moving: Bool { pushing || flying > 0 }
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    static func style(_ d: Device) -> StickPlan.Style {
        d.kind != .camera ? .om : CamStore.shared.offers(d, "center") ? .cam : .bell
    }

    /// 摇杆摆出来了：先连好，一推就能转
    func warm(_ d: Device) {
        guard d.kind == .camera else { return }
        link = DriveLink.of(d.name)
        link?.warm(self)
    }
    func cool() { link?.cool(self) }

    private static func pace(_ name: String) -> StickPlan.Pace {
        if let p = paces[name] { return p }
        var p = StickPlan.Pace()
        for (k, v) in UserDefaults.standard.dictionary(forKey: "gimbal.pace." + name) as? [String: Double] ?? [:] { if let a = Int(k) { p.beat[a] = v } }
        return p
    }
    private func learn(_ m: StickPlan.Move, _ name: String, done: Bool, took: Double) {
        var p = Self.pace(name)
        p.heard(m, done: done, took: took)
        Self.paces[name] = p
        plan.pace = p
    }

    /// 推到 (x, y)：右、上为正，推到底是 1
    func push(_ x: Double, _ y: Double, on d: Device) {
        if !pushing {
            Haptics.tap()
            plan = StickPlan(style: Self.style(d), pace: Self.pace(d.name))
            stuck = false; round += 1; turns = 0
            linked = false
            link?.hurry()
            pushing = true
            loop = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                    guard let self, !Task.isCancelled else { return }
                    self.tick(d)
                }
            }
        }
        if plan.aim(x, y, at: now) { stuck = false }   // 换个方向再试
        tick(d)
    }

    func release(on d: Device) {
        guard pushing else { return }
        loop?.cancel(); loop = nil
        pushing = false
        if linked, let link, link.ready || plan.sent == 0 {
            link.stop(plan.vector, again: Int((0.15 - (now - since)) / 0.045))
            return
        }
        if let m = plan.release(at: now, flying: flying), !stuck { fire(m, d) }
        if let p = Self.paces[d.name], !Demo.on {
            UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: p.beat.map { (String($0.key), $0.value) }), forKey: "gimbal.pace." + d.name)
        }
    }

    /// 转一小步（旁白用的）
    func nudge(_ x: Double, _ y: Double, on d: Device) { push(x * 0.3, y * 0.3, on: d); release(on: d) }

    /// 转到正中间：路远，多等一会儿
    func center(on d: Device) {
        flying += 1
        Task {
            let rc = RemoteControl.shared
            if await rc.send("gimbal", to: d.name, wait: 30, extra: ["action": "center"]) {
                CamStore.shared.heard(d.name, "center", rc.reply("gimbal", from: d.name))
            }
            flying -= 1
        }
    }

    private func tick(_ d: Device) {
        guard pushing else { return }
        if let link, link.ready {
            let v = plan.vector
            if !linked {
                if v.x == 0, v.y == 0 { return }   // 刚按下还没推：先不说，免得挤掉真推的那条
                linked = true; since = now
            }
            link.push(v)
            if let w = Self.way(.run(yaw: v.x, pitch: v.y)), said != "正在往\(w)转" { said = "正在往\(w)转" }
            return
        }
        guard !stuck, let m = plan.next(at: now, flying: flying) else { return }
        fire(m, d)
    }

    private func fire(_ m: StickPlan.Move, _ d: Device) {
        let mine = round, at = now
        flying += 1
        if !m.brake, let w = Self.way(m) { turns += 1; said = "往\(w)转了 \(turns) 下" }
        Task {
            let rc = RemoteControl.shared
            var got: [String: Any]?
            _ = await rc.send("gimbal", to: d.name, wait: 10, extra: m.args, quiet: true, heard: { got = $0 })
            flying -= 1
            if let got {
                let old = RemoteControl.superseded("gimbal", got)
                if old || (got["ok"] as? Bool) != false { learn(m, d.name, done: !old, took: now - at); return }
            }
            // 转不了：说一次，松手再推之前不再发
            guard !m.brake, mine == round, !stuck else { return }
            stuck = true
            Toast.shared.show("转镜头：" + (got.map { RemoteControl.firstLine($0["text"] as? String ?? "没成功") } ?? rc.quietNote))
        }
    }

    private static func way(_ m: StickPlan.Move) -> String? {
        func side(_ y: Double) -> String { y > 0 ? "右" : "左" }
        func tall(_ p: Double) -> String { p > 0 ? "上" : "下" }
        switch m {
        case .yaw(let y): return side(y)
        case .pitch(let p): return tall(p)
        case .run(let y, let p): return (y != 0 ? side(y) : "") + (p != 0 ? tall(p) : "")
        case .stop: return nil
        }
    }
}

/// 摇杆：推着就转，推得越多越快，松手就停
struct Stick: View {
    let device: Device
    @ObservedObject var jog: GimbalJog
    var size: CGFloat = 196
    /// 盖在画面上的（深色玻璃）
    var dark = false
    @ObservedObject private var control = RemoteControl.shared
    @Environment(\.scenePhase) private var phase
    @State private var knob = CGSize.zero
    @State private var from: CGPoint?

    init(device: Device, jog: GimbalJog, size: CGFloat = 196, dark: Bool = false) {
        self.device = device; self.jog = jog; self.size = size; self.dark = dark
    }

    /// 自检、连接这些还没做完：先别转
    private var blocked: Bool { !jog.moving && control.isPending("gimbal", on: device.name) }
    /// 头能推多远
    private var reach: CGFloat { size * 0.28 }

    // 分成几块写：一整句太长，编译器算不过来
    var body: some View {
        pad
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("转镜头的摇杆"))
            .accessibilityValue(Text(jog.said))
            .accessibilityHint(Text("推着就转，松手就停。用操作一小步一小步转"))
            .accessibilityAction(named: Text("往左")) { jog.nudge(-1, 0, on: device) }
            .accessibilityAction(named: Text("往右")) { jog.nudge(1, 0, on: device) }
            .accessibilityAction(named: Text("往上")) { jog.nudge(0, 1, on: device) }
            .accessibilityAction(named: Text("往下")) { jog.nudge(0, -1, on: device) }
    }

    private var pad: some View {
        face
            .opacity(blocked ? 0.45 : 1)
            .overlay { TouchPad(on: touch).allowsHitTesting(!blocked) }
            .onChange(of: phase) { if phase == .active { jog.warm(device) } else { letGo(); jog.cool() } }
            .onAppear { jog.warm(device) }
            .onDisappear { letGo(); jog.cool() }
    }

    private var face: some View {
        ZStack {
            plate
            arrow("chevron.up", 0, 1)
            arrow("chevron.down", 0, -1)
            arrow("chevron.left", -1, 0)
            arrow("chevron.right", 1, 0)
            head
        }
        .frame(width: size, height: size)
    }

    @ViewBuilder private var plate: some View {
        if dark {
            Color.clear.glass(Circle())
        } else {
            let shade: Color = Color(dark: 0x000000, light: 0x0a3282).opacity(0.18)
            Circle().fill(Theme.disc).shadow(color: shade, radius: 11, y: 8)
        }
    }

    private var head: some View {
        let blue = LinearGradient(colors: [Color(red: 0.29, green: 0.58, blue: 1), Theme.fill], startPoint: .top, endPoint: .bottom)
        let paint: AnyShapeStyle = dark ? AnyShapeStyle(Color.white) : AnyShapeStyle(blue)
        let wide: CGFloat = size * 0.44
        return Circle().fill(paint)
            .shadow(color: Color.black.opacity(0.28), radius: 7, y: 5)
            .frame(width: wide, height: wide)
            .offset(knob)
    }

    private func arrow(_ symbol: String, _ x: Double, _ y: Double) -> some View {
        let way: Double = x != 0 ? jog.plan.x * x : jog.plan.y * y
        let lit = jog.pushing && way > 0, far: CGFloat = size * 0.39
        return Image(systemName: symbol).font(.system(size: size * 0.095, weight: .bold))
            .foregroundStyle(dark ? Color.white : Theme.accent)
            .opacity(lit ? 1 : 0.45)
            .offset(x: CGFloat(x) * far, y: -CGFloat(y) * far)
    }

    private func touch(_ p: CGPoint?) {
        guard let p else { letGo(); return }
        let c = CGPoint(x: size / 2, y: size / 2)
        // 按在头上：从按的地方算；按在边上：直接往那边转
        let o = from ?? (hypot(p.x - c.x, p.y - c.y) < size * 0.24 ? p : c)
        from = o
        var x = (p.x - o.x) / reach, y = (o.y - p.y) / reach
        let m = hypot(x, y)
        if m > 1 { x /= m; y /= m }
        knob = CGSize(width: x * reach, height: -y * reach)
        jog.push(x, y, on: device)
    }

    private func letGo() {
        from = nil
        jog.release(on: device)
        withAnimation(.spring(response: 0.22, dampingFraction: 0.75)) { knob = .zero }
    }
}

/// 手指的位置，松开或者被打断是 nil。用系统的长按手势（0 秒）：一按下去就算它的，外面能上下滑的页面、弹窗抢不走
private struct TouchPad: UIViewRepresentable {
    let on: @MainActor (CGPoint?) -> Void

    func makeCoordinator() -> Hand { Hand(on) }
    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.backgroundColor = .clear
        let g = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Hand.moved(_:)))
        g.minimumPressDuration = 0
        g.allowableMovement = .greatestFiniteMagnitude
        v.addGestureRecognizer(g)
        return v
    }
    func updateUIView(_ v: UIView, context: Context) { context.coordinator.on = on }

    @MainActor
    final class Hand: NSObject {
        var on: @MainActor (CGPoint?) -> Void
        init(_ on: @escaping @MainActor (CGPoint?) -> Void) { self.on = on }
        @objc func moved(_ g: UILongPressGestureRecognizer) {
            switch g.state {
            case .began, .changed: on(g.location(in: g.view))
            case .ended, .cancelled, .failed: on(nil)
            default: break
            }
        }
    }
}

/// 「回中」：能回中的才有（门铃没有）
struct MidButton: View {
    let device: Device
    @ObservedObject var jog: GimbalJog
    var dark = false
    @ObservedObject private var cams = CamStore.shared

    init(device: Device, jog: GimbalJog, dark: Bool = false) { self.device = device; self.jog = jog; self.dark = dark }

    var body: some View {
        if cams.offers(device, "center") {
            Button { Haptics.tap(); jog.center(on: device) } label: {
                if dark {
                    VStack(spacing: 6) {
                        GlassIcon(symbol: "scope")
                        Text("回中").font(.footnote.weight(.semibold)).foregroundStyle(.white).shadow(color: .black.opacity(0.5), radius: 4)
                    }
                    .contentShape(Rectangle())
                } else {
                    Label("回中", systemImage: "scope").font(.callout.weight(.semibold)).foregroundStyle(Theme.accent)
                        .padding(.horizontal, 16).frame(minHeight: 44)
                        .background(Theme.card, in: Capsule()).contentShape(Capsule())
                }
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("回中")
        }
    }
}

/// 设备页上点开「转镜头」出来的那一块
struct PadPanel: View {
    let device: Device
    @ObservedObject var jog: GimbalJog
    @ObservedObject private var control = RemoteControl.shared

    init(device: Device, jog: GimbalJog) { self.device = device; self.jog = jog }

    /// 转到头了、转不了，才写一句
    private var note: String {
        guard !jog.moving, let t = control.reply("gimbal", from: device.name)?["text"] as? String else { return "" }
        return ["转好", "好了", "已", "转了"].contains { t.contains($0) } ? "" : RemoteControl.firstLine(t)
    }

    var body: some View {
        HStack(spacing: 20) {
            Stick(device: device, jog: jog)
            VStack(alignment: .leading, spacing: 8) {
                Text("推着就转").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
                Text("推得越多越快，松手就停").font(.footnote).foregroundStyle(Theme.muted)
                MidButton(device: device, jog: jog)
                if !note.isEmpty { Text(note).font(.footnote).foregroundStyle(Theme.muted) }
            }
            .frame(maxWidth: 200, alignment: .leading)
        }
        .padding(18)
        .frame(maxWidth: .infinity)
        .background(Theme.pad, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
    }
}

/// iPhone 上的大疆 OM
struct GimbalSheet: View {
    let device: Device
    @ObservedObject private var control = RemoteControl.shared
    @StateObject private var jog = GimbalJog()
    @Environment(\.dismiss) private var dismiss

    private var doing: Bool { !jog.moving && control.isPending("gimbal", on: device.name) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    Stick(device: device, jog: jog)
                    HStack(spacing: 8) {
                        SoftButton(text: "回中") { send("center") }
                        SoftButton(text: "连接") { send("connect", wait: 30) }
                        SoftButton(text: "看状态") { send("status") }
                    }
                    .disabled(doing)
                    SoftButton(text: "停", bad: true, block: true) { send("stop") }
                    if doing {
                        HStack(spacing: 8) { ProgressView(); Text("等它回话…") }.font(.footnote).foregroundStyle(Theme.muted)
                    } else if let t = control.reply("gimbal", from: device.name)?["text"] as? String, !t.isEmpty {
                        Text(t).font(.footnote).foregroundStyle(Theme.muted).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Text("推着就转，松手就停。用的是大疆手持云台：那台 iPhone 要开着小橘遥控、连着云台。转不动先点「连接」。")
                        .font(.footnote).foregroundStyle(Theme.muted).frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(20)
            }
            .background(Theme.bg.ignoresSafeArea())
            .navigationTitle("转镜头")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .toastHost(bottom: 24)
        .presentationDetents([.fraction(0.66), .large])
    }

    private func send(_ action: String, wait: TimeInterval = 40) {
        jog.release(on: device)
        Task { await control.send("gimbal", to: device.name, wait: wait, extra: ["action": action]) }
    }
}
