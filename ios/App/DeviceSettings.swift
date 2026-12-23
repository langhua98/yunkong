import SwiftUI

// 一台设备的设置：顶上是画面（调了马上看得到），下面一组一组。读不到的不猜，按下去等对方回了话才算。

struct DeviceSettings: View {
    let device: Device
    /// 从家里删掉以后：退回第一页
    let removed: () -> Void
    @ObservedObject private var cams = CamStore.shared
    @ObservedObject private var control = RemoteControl.shared
    @ObservedObject private var video: RemoteVideo
    @EnvironmentObject private var devices: DeviceStore
    @StateObject private var asker = Asker()
    @StateObject private var jog = GimbalJog()
    @State private var editing = false
    @State private var recording = false
    @State private var deleting = false
    @State private var checking = false
    @State private var busy: Set<String> = []

    init(device: Device, removed: @escaping () -> Void) {
        self.device = device; self.removed = removed
        video = LiveHub.shared.video(device.name)
    }

    private var n: String { device.name }
    private var c: CamSettings { cams.of(n) }
    private var cam: Bool { device.kind == .camera }
    /// 桥接说有门铃那一套设置
    private var door: Bool { c.says("settings") }
    private var title: String { devices.device(n)?.title ?? device.title }

    var body: some View {
        VStack(spacing: 0) {
            if device.kind.hasVideo { picture }
            ScrollView {
                VStack(spacing: 18) {
                    if cam { camera }
                    if device.kind == .android {
                        SetGroup(title: "有人来") { LinkRow(title: "有人来就录、提醒", route: .monitor(n)) }
                    }
                    if device.kind == .android || device.kind == .iphone { PhoneTools(device: device, asker: asker) }
                    about
                    SoftButton(text: "从家里删掉", bad: true, block: true) { deleting = true }.padding(.top, 6)
                }
                .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 28)
            }
        }
        .plainPage(device.kind.hasVideo ? title + "的设置" : title)
        .task { await cams.load(device, maxAge: 15) }
        .sheet(isPresented: $editing) { DeviceEditor(editing: devices.device(n) ?? device) }
        .sheet(isPresented: $recording) { RecordingSettingsView(device: device) }
        .askSheet(asker)
        .confirmationDialog("从家里删掉「\(title)」？", isPresented: $deleting, titleVisibility: .visible) {
            Button("删掉", role: .destructive) { removed(); devices.remove(n) }
        } message: { Text("只是从这个 App 里删掉，那台设备上什么都不会变。") }
        .confirmationDialog("检查镜头转动？", isPresented: $checking, titleVisibility: .visible) {
            Button("开始") { selfcheck() }
        } message: { Text(around) }
        .onAppear { if Demo.screen == "recset" { recording = true } }
    }

    private var picture: some View {
        ZStack {
            LivePicture(device, fit: true).background(Theme.deep)
            if let b = cams.blips[n] { Pill(text: b).transition(.opacity) }
            else if !Demo.on, video.running, video.frame == nil { ProgressView().tint(.white) }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .frame(maxHeight: 210)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .padding(.horizontal, 16).padding(.bottom, 8)
        .watching(device)
    }

    // MARK: 监控、门铃

    @ViewBuilder private var camera: some View {
        if c.has("flip") || c.has("brightness") || c.says("quality") || (c.has("led") && !door) || door { look }
        if door {
            SetGroup(title: "有人来", help: "关掉「有人来就录」以后，有人来不会录；按门铃不受影响。门铃睡着时改的，下次醒来自动生效。「跟完转回原位」要等人走开大约 10 秒。") {
                flag("有人来就录", c.humanDetect, "human_detect") { $0.humanDetect = $1 }
                flag("有动静就录", c.motion, "motion") { $0.motion = $1 }
                bar("多灵敏", c.motionSens, "motion_sens") { $0.motionSens = $1 }
                LinkRow(title: "看哪些地方", value: c.zones.map { $0.isEmpty ? "整个画面" : "\($0.count) 个框" } ?? "", route: .zones(n))
                flag("镜头跟着人转", c.track, "track") { $0.track = $1 }
                flag("跟完转回原位", c.guardBack, "guard") { $0.guardBack = $1 }
            }
            SetGroup(title: "声音", help: "门口收音：听门口的声音时放大还是调小，100% 是原样，马上生效。") {
                bar("门铃音量", c.ringVolume, "ring_volume") { $0.ringVolume = $1 }
                bar("门口收音", c.micGain, "mic_gain", range: 0...200, unit: "%", fallback: 100) { $0.micGain = $1 }
            }
        }
        if cams.canTurn(device) {
            SetGroup(title: "转镜头", help: cams.offers(device, "selfcheck") ? "检查的时候，" + around : "") {
                Row { Text("一下转多少"); Spacer(minLength: 8); GimbalStepPicker() }
                if cams.offers(device, "selfcheck") { GoRow(title: "检查镜头转动", busy: control.isPending("gimbal", on: n)) { checking = true } }
            }
        }
    }

    private var around: String {
        "镜头会自己上下左右转一圈，大约 20 秒，这会儿先别按方向键。转完不会回到原来的位置，要用方向键"
            + (cams.offers(device, "center") ? "或者「回中」" : "") + "转回来。"
    }

    private var look: some View {
        let half = !door && !c.has("mirror")   // 没有「左右翻转」的，翻一下是整个转 180°
        return SetGroup(title: "画面", help: door || !c.has("brightness") ? "" : "松手就生效。亮度、对比度平常都是 50。翻转点一下变一次。") {
            if c.has("brightness") && !door {
                bar("亮度", c.brightness, c.brightKey) { $0.brightness = $1 }
                bar("对比度", c.contrast, "contrast") { $0.contrast = $1 }
            }
            if c.says("quality") {
                OnOffRow(title: "更清楚（1080P）", on: c.hd) { v in blip(await cams.set(n, ["hd": v]) { $0.hd = v }) }
            }
            if c.has("flip") {
                if let f = c.flip { SwitchRow(title: half ? "画面翻转" : "上下翻转", sub: half ? "倒着装的时候用，画面转 180°" : "", on: f) { _ in await flip(!f) } }
                else { DoRow(title: "上下翻转", button: "翻一下", busy: busy.contains("flip")) { once("flip") { await flip(nil) } } }
            }
            if c.has("mirror") && !door {
                DoRow(title: "左右翻转", button: "翻一下", busy: busy.contains("mirror")) { once("mirror") { await cams.set(n, ["mirror": true]) } }
            }
            if door { flag("晚上也看彩色", c.colorNight, "color_night") { $0.colorNight = $1 } }
            if c.has("led") && !door { flag("机身上的小灯", c.led, "led") { $0.led = $1 } }
        }
    }

    private func flag(_ t: String, _ v: Bool?, _ key: String, _ apply: @escaping (inout CamSettings, Bool) -> Void) -> some View {
        OnOffRow(title: t, on: v) { on in await cams.set(n, [key: on]) { apply(&$0, on) } }
    }

    private func bar(_ t: String, _ v: Double?, _ key: String, range: ClosedRange<Double> = 0...100, unit: String = "", fallback: Double = 50,
                     _ apply: @escaping (inout CamSettings, Double) -> Void) -> some View {
        SliderRow(title: t, value: v, range: range, unit: unit, fallback: fallback) { x in
            await cams.set(n, [key: Int(x.rounded())]) { apply(&$0, x) }
        }
    }

    /// 翻转是切一下（一直发 true）；门铃读得到现在翻没翻，监控读不到
    private func flip(_ to: Bool?) async { blip(await cams.set(n, ["flip": true]) { if let to { $0.flip = to } }) }
    private func blip(_ reply: String?) { if let reply { cams.blip(device, reply) } }

    private func once(_ key: String, _ run: @escaping () async -> Void) {
        busy.insert(key)
        Task { await run(); busy.remove(key) }
    }

    private func selfcheck() {
        Task {
            guard await control.send("gimbal", to: n, wait: 60, extra: ["action": "selfcheck"]), let r = control.reply("gimbal", from: n) else { return }
            cams.heard(n, "selfcheck", r)
            guard (r["ok"] as? Bool) ?? true else { return }
            let t = RemoteControl.firstLine(r["text"] as? String ?? "")
            Toast.shared.show(t.isEmpty ? "转好了" : t)
        }
    }

    // MARK: 这台设备

    private var about: some View {
        let s = devices.status[n], asking = control.isPending("info", on: n)
        return SetGroup(title: "这台设备", help: cam ? (c.note ?? "通过家里的电脑控制，电脑要开着。") : "") {
            if let b = s?.battery { InfoRow(title: "电量", value: "\(b)%" + (s?.charging == true ? "，充着电" : "")) }
            GoRow(title: "上次回应", value: asking ? "" : devices.presence(n) == .noAnswer ? "刚才没回应" : s?.lastSeen.map { Format.ago($0) } ?? "还没问过",
                  busy: asking) { asker.ask(device, "info", wait: 25) }
            GoRow(title: "改名字和口令") { editing = true }
            if cam && device.records && c.has("record") { GoRow(title: "录像") { recording = true } }
            if cam && c.has("synctime") && !door {
                DoRow(title: "对时间", button: "对一下", busy: busy.contains("time")) {
                    once("time") { if await cams.set(n, ["sync_time": true]) != nil { Toast.shared.show("时间对好了") } }
                }
            }
            if device.kind == .android {
                GoRow(title: "有没有新版本", busy: control.isPending("update", on: n)) { asker.ask(device, "update", wait: 60, extra: ["check": true]) }
                GoRow(title: "装新版本", busy: control.isPending("update", on: n)) { asker.ask(device, "update", wait: 300) }
                GoRow(title: "测测认人有多快", value: control.isPending("bench", on: n) ? "" : "大约 1 分钟", busy: control.isPending("bench", on: n)) {
                    asker.ask(device, "bench", wait: 180)
                }
            }
            LinkRow(title: "最近做过的", route: .events(n))
        }
    }
}
