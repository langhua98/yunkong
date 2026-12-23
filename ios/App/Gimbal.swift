import SwiftUI

// 转镜头：门铃自己的云台，和夹着 iPhone 的大疆 OM。点一下转一小步，不点就停。

/// 点一下转多少（记在手机上，门铃和大疆云台共用）
enum GimbalStep: String, CaseIterable {
    case small, medium, large
    var title: String { switch self { case .small: return "小"; case .medium: return "中"; case .large: return "大" } }
    /// 左右 / 上下各转多少度
    var yaw: Double { switch self { case .small: return 5; case .medium: return 10; case .large: return 30 } }
    var pitch: Double { switch self { case .small: return 5; case .medium: return 10; case .large: return 15 } }

    static let key = "gimbal.step"
}

struct GimbalStepPicker: View {
    var vertical = false
    @AppStorage(GimbalStep.key) private var step = GimbalStep.small
    init(vertical: Bool = false) { self.vertical = vertical }
    var body: some View {
        Seg(options: GimbalStep.allCases.map { ($0, $0.title) }, value: step, vertical: vertical) { step = $0 }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("一下转多少")
    }
}

/// 对方是一条一条排队做的，所以上一下没转完时不能接着发（不然手停了它还在转）：
/// 只留最后点的那一下，转完马上补上；等太久的就不要了。
@MainActor
final class GimbalJog: ObservableObject {
    @Published private(set) var moving = false
    private var next: (args: [String: Any], wait: TimeInterval, at: Date)?
    private static let keep: TimeInterval = 3

    func tap(_ args: [String: Any], on device: String, wait: TimeInterval = 10) {
        Haptics.tap()
        if moving { next = (args, wait, Date()); return }
        moving = true
        Task {
            let rc = RemoteControl.shared
            var now: (args: [String: Any], wait: TimeInterval)? = (args, wait)
            while let a = now {
                next = nil
                let answered = await rc.send("gimbal", to: device, wait: a.wait, extra: a.args)
                now = nil
                if answered {
                    CamStore.shared.heard(device, a.args["action"] as? String ?? "", rc.reply("gimbal", from: device))
                    if let n = next, Date().timeIntervalSince(n.at) < Self.keep { now = (n.args, n.wait) }
                }
            }
            next = nil
            moving = false
        }
    }

    /// 转到正中间：路远，多等一会儿
    func center(on device: String) { tap(["action": "center"], on: device, wait: 30) }

    /// 按了停、回中：没发出去的那一下不要了
    func dropNext() { next = nil }

    /// 点一下发什么。门铃用 turn（转多少度）；大疆用「按速度转一会儿」（move）：到时间就停，不像 turn 要等姿态对准好几秒
    static func args(_ d: Device, x: Double, y: Double, step: GimbalStep) -> [String: Any] {
        if d.kind == .camera {
            return x != 0 ? ["action": "turn", "yaw": x * step.yaw] : ["action": "turn", "pitch": y * step.pitch]
        }
        let speed = 20.0
        let deg = x != 0 ? step.yaw : step.pitch
        return ["action": "move", "yaw": x * speed, "pitch": y * speed, "ms": Int(deg / speed * 1000)]
    }
}

/// 圆盘：上下左右四个键；能回中的，中间是「回中」
struct Dial: View {
    let device: Device
    @ObservedObject var jog: GimbalJog
    var size: CGFloat = 196
    /// 盖在画面上的（深色玻璃）
    var dark = false
    @ObservedObject private var control = RemoteControl.shared
    @ObservedObject private var cams = CamStore.shared
    @AppStorage(GimbalStep.key) private var step = GimbalStep.small

    init(device: Device, jog: GimbalJog, size: CGFloat = 196, dark: Bool = false) {
        self.device = device; self.jog = jog; self.size = size; self.dark = dark
    }

    /// 自检、连接这些还没做完：先别转
    private var blocked: Bool { !jog.moving && control.isPending("gimbal", on: device.name) }

    var body: some View {
        ZStack {
            if dark { Color.clear.glass(Circle()) } else {
                Circle().fill(Theme.disc).shadow(color: Color(dark: 0x000000, light: 0x0a3282).opacity(0.18), radius: 11, y: 8)
            }
            Circle().fill(dark ? Color.white.opacity(0.16) : Theme.hub).padding(size * 0.35)
            if cams.offers(device, "center") { middle }
            if jog.moving { ProgressView().tint(dark ? .white : Theme.accent).allowsHitTesting(false) }
            key("chevron.up", "往上", 0, 1)
            key("chevron.down", "往下", 0, -1)
            key("chevron.left", "往左", -1, 0)
            key("chevron.right", "往右", 1, 0)
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("转镜头")
    }

    private var middle: some View {
        Button { jog.center(on: device.name) } label: {
            Text("回中").font(.system(size: max(13, size * 0.078), weight: .bold))
                .foregroundStyle(jog.moving ? Color.clear : dark ? Color.white : Theme.accent)   // 正在转：让给转圈的
                .frame(width: size * 0.3, height: size * 0.3)
                .contentShape(Circle())
        }
        .buttonStyle(DialKeyStyle())
        .disabled(blocked)
        .opacity(blocked ? 0.35 : 1)
        .accessibilityLabel("回中")
    }

    private func key(_ symbol: String, _ label: String, _ x: Double, _ y: Double) -> some View {
        Button { jog.tap(GimbalJog.args(device, x: x, y: y, step: step), on: device.name) } label: {
            Image(systemName: symbol).font(.system(size: size * 0.115, weight: .bold))
                .foregroundStyle(dark ? Color.white : Theme.accent)
                .frame(width: size * 0.36, height: size * 0.36)
                .contentShape(Circle())
        }
        .buttonStyle(DialKeyStyle())
        .disabled(blocked)
        .opacity(blocked ? 0.35 : 1)
        .offset(x: x * size * 0.3, y: -y * size * 0.3)
        .accessibilityLabel(label)
    }
}

private struct DialKeyStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Theme.fill.opacity(0.25) : Color.clear, in: Circle())
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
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
        return t.contains("转好") || t.contains("好了") || t.contains("已") ? "" : RemoteControl.firstLine(t)
    }

    var body: some View {
        HStack(spacing: 20) {
            Dial(device: device, jog: jog)
            VStack(spacing: 8) {
                Text("一下转多少").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
                GimbalStepPicker(vertical: true)
                if !note.isEmpty { Text(note).font(.footnote).foregroundStyle(Theme.muted).multilineTextAlignment(.center) }
            }
            .frame(maxWidth: 200)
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
                    HStack(spacing: 22) {
                        Dial(device: device, jog: jog)
                        VStack(spacing: 8) {
                            Text("点一下转多少").font(.subheadline.weight(.semibold))
                            GimbalStepPicker(vertical: true)
                        }
                        .frame(maxWidth: 160)
                    }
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
                    Text("用的是大疆手持云台：那台 iPhone 要开着小橘遥控、连着云台。转不动先点「连接」。")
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
        jog.dropNext()
        Task { await control.send("gimbal", to: device.name, wait: wait, extra: ["action": action]) }
    }
}
