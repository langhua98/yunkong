import SwiftUI

// 转镜头：前门、云台监控自己的云台，和夹着 iPhone 的大疆 OM。摇杆：推着就转，松手就停。

/// 摇杆推到哪儿、该发什么。桥接每条只会「转几度就停」，所以推着的时候一小步一小步接着发，推得越多发得越密；
/// 松手就不再发。只管算，不碰网络，和网页的 StickPlan 一样。
struct StickPlan {
    /// bell：门铃，5° 就是 5°；cam：YIIOT 云台监控，5 = 最小的一下（实际约 12°），所以发得稀一点；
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
    }

    static let dead = 0.2
    let style: Style
    /// 往哪边推：右、上为正
    private(set) var x = 0.0, y = 0.0
    private var push = 0.0            // 推了多少：0～1
    private var owe = (x: 0.0, y: 0.0)   // 还欠着没转的度数
    private var from = 0.0, at = 0.0, last = -1e6
    private(set) var sent = 0

    init(style: Style) { self.style = style }

    /// 手推到 (x, y)，推到底是 1。偏一点点的当成没偏，免得左右转的时候上下乱动。换了方向回 true
    @discardableResult
    mutating func aim(_ ax: Double, _ ay: Double, at now: Double) -> Bool {
        var nx = ax, ny = ay
        let m = hypot(ax, ay)
        if m < Self.dead { nx = 0; ny = 0 }
        else if abs(ax) < abs(ay) * 0.38 { nx = 0 }
        else if abs(ay) < abs(ax) * 0.38 { ny = 0 }
        let turned = Self.sign(nx) != Self.sign(x) || Self.sign(ny) != Self.sign(y)
        let rest = nx == 0 && ny == 0
        if turned && !rest {   // 刚推、换了方向：先还欠一步，马上就发
            let a = size(m), flat = abs(nx) >= abs(ny)
            owe = (flat ? a : 0, flat ? 0 : a)
            if x == 0 && y == 0 { from = now }
            at = now
        }
        x = nx; y = ny
        push = rest ? 0 : min(1, (m - Self.dead) / (1 - Self.dead))
        return turned
    }

    /// 现在该发的一条；还不到时候、路上的太多，是 nil
    mutating func next(at now: Double, flying: Int) -> Move? {
        let sum = abs(x) + abs(y)
        guard sum > 0 else { return nil }
        let go = max(0, now - at) * speed
        at = now
        let a = size(0.2 + 0.8 * push), top = a * 1.5
        owe = (min(top, owe.x + go * abs(x) / sum), min(top, owe.y + go * abs(y) / sum))
        if now - from < 0.08 || now - last < 0.3 { return nil }   // 刚推的一瞬间方向还没推准
        return step(at: now, flying: flying, a)
    }

    /// 松手：轻轻拨一下的还没来得及发，补一小步；云台监控连着转的再说一声停（门铃没有「停」，自己会停）
    mutating func release(at now: Double, flying: Int) -> Move? {
        defer { self = StickPlan(style: style) }
        if sent == 0, x != 0 || y != 0 { return step(at: now, flying: flying, size(0)) }
        return style == .cam && sent > 1 ? .stop : nil
    }

    private mutating func step(at now: Double, flying: Int, _ a: Double) -> Move? {
        if style == .om {
            guard flying == 0 else { return nil }
            let m = hypot(x, y)
            last = now; sent += 1
            return .run(yaw: (speed * x / m).rounded(), pitch: (speed * y / m).rounded())
        }
        let side = owe.x >= owe.y
        guard flying < 4, (side ? owe.x : owe.y) >= a else { return nil }
        if side { owe.x -= a } else { owe.y -= a }
        last = now; sent += 1
        return side ? .yaw(Self.sign(x) * a) : .pitch(Self.sign(y) * a)
    }

    private func size(_ m: Double) -> Double { style == .bell && m >= 0.7 ? 10 : 5 }
    /// 度/秒
    private var speed: Double {
        switch style {
        case .bell: return 7 + 13 * push
        case .cam: return 4 + 6 * push
        case .om: return 8 + 22 * push
        }
    }
    private static func sign(_ v: Double) -> Double { v > 0 ? 1 : v < 0 ? -1 : 0 }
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

    var moving: Bool { pushing || flying > 0 }
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    static func style(_ d: Device) -> StickPlan.Style {
        d.kind != .camera ? .om : CamStore.shared.offers(d, "center") ? .cam : .bell
    }

    /// 推到 (x, y)：右、上为正，推到底是 1
    func push(_ x: Double, _ y: Double, on d: Device) {
        if !pushing {
            Haptics.tap()
            plan = StickPlan(style: Self.style(d))
            stuck = false; round += 1; turns = 0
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
        if let m = plan.release(at: now, flying: flying), !stuck { fire(m, d) }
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
        guard pushing, !stuck, let m = plan.next(at: now, flying: flying) else { return }
        fire(m, d)
    }

    private func fire(_ m: StickPlan.Move, _ d: Device) {
        let mine = round
        flying += 1
        if let w = Self.way(m) { turns += 1; said = "往\(w)转了 \(turns) 下" }
        Task {
            let rc = RemoteControl.shared
            var got: [String: Any]?
            _ = await rc.send("gimbal", to: d.name, wait: 10, extra: m.args, quiet: true, heard: { got = $0 })
            flying -= 1
            if let got, RemoteControl.superseded("gimbal", got) || (got["ok"] as? Bool) != false { return }
            // 转不了：说一次，松手再推之前不再发
            guard m != .stop, mine == round, !stuck else { return }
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
            .onChange(of: phase) { if phase != .active { letGo() } }
            .onDisappear { letGo() }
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
