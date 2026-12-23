import SwiftUI
import UIKit

// 全屏看：打开就转横屏，也能转成竖屏（画面在上、摇杆在中间、说话在下面）。
// 和首页、设备页看的是同一路（LiveHub），进出画面不断。
// 4 秒不碰，按钮自己收起来；点一下画面收起 / 出来，两指捏合放大，点两下还原。

struct LiveView: View {
    let device: Device
    @EnvironmentObject private var devices: DeviceStore
    @ObservedObject private var video: RemoteVideo
    @ObservedObject private var cams = CamStore.shared
    @ObservedObject private var control = RemoteControl.shared
    @ObservedObject private var talk = TalkController.shared
    @StateObject private var jog = GimbalJog()
    @Environment(\.dismiss) private var dismiss
    @AppStorage("liveSound") private var sound = true
    @AppStorage("liveLens") private var lens = "back"
    @AppStorage("liveStats") private var stats = false

    @State private var chrome = true
    @State private var touched = Date()
    @State private var settings = false
    @State private var flash = false
    @State private var holding = false
    @State private var landscape = Demo.screen != "tall"
    @State private var since = Date()
    @State private var scale: CGFloat = 1
    @State private var base: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var from: CGSize = .zero

    init(device: Device) {
        self.device = device
        video = LiveHub.shared.video(device.name)
    }

    private var cam: Bool { device.kind == .camera }
    private var hasFrame: Bool { Demo.on || video.frame != nil }
    private var talks: Bool { cams.of(device.name).says("talk") }
    private var turns: Bool { cams.canTurn(device) }

    var body: some View {
        GeometryReader { g in
            let wide = g.size.width > g.size.height
            ZStack {
                picture(g, wide: wide)
                if flash { Color.white.ignoresSafeArea().allowsHitTesting(false) }
                if chrome { controls(g.size, wide: wide).transition(.opacity) }
            }
            .frame(width: g.size.width, height: g.size.height)
        }
        .background { Ambience(name: device.name).ignoresSafeArea() }
        .environment(\.colorScheme, .dark)
        .statusBarHidden(landscape || !chrome)
        .persistentSystemOverlays(chrome ? .automatic : .hidden)
        .onAppear(perform: start)
        .onDisappear(perform: finish)
        .task(id: touched) {
            // 4 秒不碰就收起来。正在说话、开着设置、旁白模式不收
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled, hasFrame, !settings, talk.phase == .idle, !jog.moving, landscape,
                  !UIAccessibility.isVoiceOverRunning, Demo.screen != "live" else { return }
            withAnimation(.easeInOut(duration: 0.25)) { chrome = false }
        }
        .onChange(of: talk.phase) { touched = Date() }
        .onChange(of: jog.moving) { touched = Date() }
        .sheet(isPresented: $settings, onDismiss: { touched = Date() }) { LiveSettings(device: device).environment(\.colorScheme, .dark) }
    }

    // MARK: 画面

    private func picture(_ g: GeometryProxy, wide: Bool) -> some View {
        // 横着、手机的竖画面：铺满整个屏幕（刘海、底下的横条也算）；竖着看监控：画面在上面
        let fill = wide || !cam, i = g.safeAreaInsets
        let size = CGSize(width: g.size.width + (fill ? i.leading + i.trailing : 0),
                          height: fill ? g.size.height + i.top + i.bottom : (g.size.width * 9 / 16).rounded())
        return ZStack {
            LivePicture(device, fit: true).scaleEffect(scale).offset(offset)
            if !hasFrame {
                StageNote(text: video.note.isEmpty ? "正在连…" : video.note, busy: video.running,
                          retry: video.running ? nil : { LiveHub.shared.restart(device, sound: sound) })
            }
            if let t = cams.blips[device.name] { Pill(text: t) } else if !video.tip.isEmpty { Pill(text: video.tip) }
        }
        .frame(width: size.width, height: size.height)
        .contentShape(Rectangle())
        .gesture(magnify(size).simultaneously(with: pan(size)))
        .onTapGesture(count: 2) { touched = Date(); withAnimation(.snappy) { scale > 1 ? reset() : zoom(2) } }
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.2)) { chrome.toggle() }
            touched = Date()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("live-picture")
        .position(x: g.size.width / 2 + (fill ? (i.trailing - i.leading) / 2 : 0),
                  y: fill ? g.size.height / 2 + (i.bottom - i.top) / 2 : 72 + size.height / 2)
    }

    private func magnify(_ s: CGSize) -> some Gesture {
        MagnifyGesture()
            .onChanged { v in touched = Date(); scale = min(max(base * v.magnification, 1), 6); keep(s) }
            .onEnded { _ in base = scale; from = offset; if scale < 1.05 { withAnimation(.snappy) { reset() } } }
    }

    private func pan(_ s: CGSize) -> some Gesture {
        DragGesture()
            .onChanged { v in
                guard scale > 1.02 else { return }
                offset = CGSize(width: from.width + v.translation.width, height: from.height + v.translation.height)
                keep(s)
            }
            .onEnded { _ in from = offset }
    }

    /// 别拖到画面外面去
    private func keep(_ s: CGSize) {
        let x = s.width * (scale - 1) / 2, y = s.height * (scale - 1) / 2
        offset = CGSize(width: min(max(offset.width, -x), x), height: min(max(offset.height, -y), y))
    }

    private func zoom(_ k: CGFloat) { scale = k; base = k }
    private func reset() { scale = 1; base = 1; offset = .zero; from = .zero }

    // MARK: 按钮

    private func controls(_ size: CGSize, wide: Bool) -> some View {
        ZStack {
            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    GlassButton("xmark", "退出全屏") { dismiss() }
                    Text(device.title).font(.headline).foregroundStyle(.white).lineLimit(1)
                        .shadow(color: .black.opacity(0.5), radius: 4)
                    Spacer(minLength: 0)
                    GlassButton(landscape ? "rectangle.portrait.rotate" : "rectangle.landscape.rotate", landscape ? "转成竖屏" : "转成横屏", action: turn)
                    GlassButton("slider.horizontal.3", "画面设置") { settings = true }
                    if !video.silent {
                        let on = sound && !video.muted
                        GlassButton(on ? "speaker.wave.2.fill" : "speaker.slash.fill", on ? "静音" : "打开声音") { LiveHub.shared.toggleSound(device) }
                    }
                }
                if stats {   // 横屏时左下角是摇杆，往右让开
                    HStack { numbers; Spacer(minLength: 0) }.padding(.leading, wide && turns ? 188 : 0)
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 14)
            if wide {
                if turns { pad(168, wide: true).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading) }
                keys(wide: true).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            } else {
                let top = cam ? 72 + size.width * 9 / 16 : 0
                VStack(spacing: 22) {
                    Spacer(minLength: 0)
                    if turns { pad(min(208, max(150, size.height - top - 210)), wide: false); Spacer(minLength: 0) }
                    keys(wide: false)
                }
                .padding(.top, top)
            }
        }
        .padding(.horizontal, 18).padding(.bottom, 14)
        .simultaneousGesture(TapGesture().onEnded { touched = Date() })
    }

    private func pad(_ s: CGFloat, wide: Bool) -> some View {
        let mid = cams.offers(device, "center")
        return HStack(alignment: wide ? .bottom : .center, spacing: 12) {
            if mid && !wide { Color.clear.frame(width: 44, height: 1) }   // 让摇杆在正中间
            Stick(device: device, jog: jog, size: s, dark: true)
            MidButton(device: device, jog: jog, dark: true)
        }
    }

    /// 灯、说话（或者截图）、截图（或者换镜头）
    private func keys(wide: Bool) -> some View {
        let lit = devices.status[device.name]?.torch == true
        return HStack(alignment: .top, spacing: wide ? 18 : 0) {
            if device.hasLamp {
                LiveKey(symbol: lit ? device.lamp.on : device.lamp.off, text: device.lamp.name, lit: lit,
                        busy: control.isPending("torch", on: device.name)) { torch() }
                    .disabled(!cam && lens == "front").opacity(!cam && lens == "front" ? 0.4 : 1)
            } else if !wide { Color.clear.frame(width: 76, height: 1) }
            if !wide { Spacer(minLength: 0) }
            if talks { LiveTalk(device: device) } else { LiveKey(symbol: "camera.fill", text: "截图", big: true) { shot() } }
            if !wide { Spacer(minLength: 0) }
            if talks { LiveKey(symbol: "camera.fill", text: "截图") { shot() } }
            else if !cam { LiveKey(symbol: "arrow.triangle.2.circlepath.camera", text: "换镜头") { switchLens(device, video, lens == "back" ? "front" : "back") } }
            else if !wide { Color.clear.frame(width: 76, height: 1) }
        }
        .padding(.horizontal, wide ? 0 : 18)
    }

    private var numbers: some View {
        let kb = Demo.on ? 1840 : video.kbps
        let img = LivePicture.image(device, video, devices)
        let rows: [(String, String)] = [
            ("线路", Demo.on ? "Wi-Fi 直连" : video.route.isEmpty ? "—" : video.route),
            ("编码", Demo.on ? "H.264" : video.codec.isEmpty ? "—" : video.codec),
            ("画面", img.map { "\(Int($0.size.width * $0.scale))×\(Int($0.size.height * $0.scale))" } ?? "—"),
            ("帧率", "\(Demo.on ? 14 : video.fps) 帧/秒"),
            ("网速", kb >= 1000 ? String(format: "%.1f Mbps", Double(kb) / 1000) : "\(kb) kbps"),
            ("缓冲", Demo.on ? "180 毫秒" : video.bufferMs > 0 ? "\(video.bufferMs) 毫秒" : video.silent ? "没有声音" : sound ? "—" : "没开声音"),
        ]
        return TimelineView(.periodic(from: since, by: 1)) { t in
            let s = max(0, Int(t.date.timeIntervalSince(since)))
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 5) {
                ForEach(rows + [("看了", String(format: "%d:%02d", s / 60, s % 60))], id: \.0) { r in
                    GridRow { Text(r.0).foregroundStyle(.white.opacity(0.7)); Text(r.1).foregroundStyle(.white) }
                }
            }
            .font(.footnote.monospacedDigit())
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .glass(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .allowsHitTesting(false)
    }

    // MARK: 做事

    private func start() {
        since = Date()
        Orientation.set(landscape ? .landscape : .portrait, rotate: landscape ? .landscapeRight : .portrait)
        if Demo.screen == "liveset" { settings = true }
        guard !holding else { return }
        holding = true
        LiveHub.shared.acquire(device, .full)
        Task { await cams.load(device) }
    }

    private func finish() {
        Orientation.set(.portrait, rotate: .portrait)
        if holding { holding = false; LiveHub.shared.release(device, .full) }
    }

    private func turn() {
        landscape.toggle()
        reset()
        Orientation.set(landscape ? .landscape : .portrait, rotate: landscape ? .landscapeRight : .portrait)
    }

    private func shot() {
        guard LiveHub.shared.capture(device) else { return }
        flash = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { withAnimation(.easeOut(duration: 0.3)) { flash = false } }
    }

    private func torch() {
        // 手机的手电：直播占着相机，走直播的调参数
        if !cam, video.running {
            let on = devices.status[device.name]?.torch != true
            video.adjust(["torch": on])
            devices.setTorch(on, for: device.name)
        } else { Task { await cams.toggleTorch(device) } }
    }
}

@MainActor
private func switchLens(_ d: Device, _ v: RemoteVideo, _ to: String) {
    UserDefaults.standard.set(to, forKey: "liveLens")
    if to == "front" { DeviceStore.shared.setTorch(false, for: d.name) }
    v.adjust(["lens": to])
}

/// 全屏底下的圆按钮，下面写着字
private struct LiveKey: View {
    let symbol: String
    let text: String
    var lit = false
    var busy = false
    var big = false
    let action: () -> Void

    var body: some View {
        Button { Haptics.tap(); action() } label: {
            LiveKeyLabel(symbol: symbol, text: text, lit: lit, busy: busy, size: big ? 84 : 64, solid: big)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(text)
        .accessibilityAddTraits(lit ? .isSelected : [])
    }
}

private struct LiveKeyLabel: View {
    let symbol: String
    let text: String
    var lit = false
    var busy = false
    var size: CGFloat = 64
    var solid = false

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                if lit { Circle().fill(.white) } else if solid { Circle().fill(Theme.fill) } else { Color.clear.glass(Circle(), interactive: true) }
                if busy { ProgressView().tint(lit ? Theme.fill : .white) }
                else { Image(systemName: symbol).font(.system(size: size * 0.36, weight: .semibold)).foregroundStyle(lit ? Color(uiColor: UIColor(hex: 0x0b62e4)) : .white) }
            }
            .frame(width: size, height: size)
            Text(text).font(.footnote.weight(.semibold)).foregroundStyle(.white).shadow(color: .black.opacity(0.6), radius: 3)
        }
        .frame(minWidth: 76)
        .contentShape(Rectangle())
    }
}

private struct LiveTalk: View {
    let device: Device
    @ObservedObject private var talk = TalkController.shared
    init(device: Device) { self.device = device }
    var body: some View {
        LiveKeyLabel(symbol: talk.phase == .talking ? "waveform" : "mic.fill", text: talk.title,
                     busy: talk.phase == .connecting || talk.phase == .stopping, size: 84, solid: true)
            .background(alignment: .top) {
                Circle().fill(Theme.accent.opacity(0.45)).frame(width: 84, height: 84).scaleEffect(1 + CGFloat(talk.level) * 0.5)
            }
            .modifier(HoldToTalk(device: device))
    }
}

// MARK: 画面设置

struct LiveSettings: View {
    let device: Device
    @ObservedObject private var video: RemoteVideo
    @Environment(\.dismiss) private var dismiss
    @AppStorage("liveFps") private var fps = 10
    @AppStorage("liveWidth") private var width = 480
    @AppStorage("liveQuality") private var quality = 50.0
    @AppStorage("liveSound") private var sound = true
    @AppStorage("liveLens") private var lens = "back"
    @AppStorage("liveStats") private var stats = false
    @AppStorage("remoteVideoCompat") private var compat = false
    @AppStorage("remoteVideoFlip") private var flip = false
    @AppStorage("remoteVideoStamp") private var stamp = true
    @State private var exposure = 0.0
    @State private var zoom = 0.0

    init(device: Device) { self.device = device; video = LiveHub.shared.video(device.name) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    if device.kind != .camera { phone }
                    Card {
                        if !video.silent {
                            SwitchRow(title: "声音", on: sound) { v in
                                sound = v
                                if v { video.muted = false }
                                LiveHub.shared.setSound(device, v)
                            }
                        }
                        SwitchRow(title: "显示网速和线路", on: stats) { stats = $0 }
                        if device.kind != .camera {
                            SwitchRow(title: "兼容模式", on: compat) { v in compat = v; video.adjust(["codec": v ? "jpeg" : "h264"]) }
                        }
                    }
                    Text("两个手指捏合能放大，点两下还原。" + (device.kind == .camera ? "" : "改声音会重新连一下。画面花了、不动的时候再开兼容模式，它更费流量。"))
                        .font(.footnote).foregroundStyle(Theme.muted).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
            }
            .background(Theme.bg.ignoresSafeArea())
            .navigationTitle("画面设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder private var phone: some View {
        SetGroup(title: "镜头") {
            Row { Seg(options: [("back", "后置"), ("front", "前置")], value: lens, wide: true) { switchLens(device, video, $0) } }
        }
        SetGroup(title: "画面") {
            Row {
                Seg(options: [(320, "流畅"), (480, "标准"), (640, "高清"), (960, "超清")], value: width, wide: true) { width = $0; video.adjust(["width": $0]) }
            }
            SliderRow(title: "画质", value: quality, range: 20...85) { quality = $0; video.adjust(["quality": Int($0)]) }
            SliderRow(title: "帧率", value: Double(fps), range: 1...15, step: 1, unit: " 帧/秒") { fps = Int($0); video.adjust(["fps": Int($0)]) }
            SliderRow(title: "亮度", value: exposure, range: -1...1, step: 0.1, show: { abs($0) < 0.05 ? "自动" : String(format: "%+.1f", $0) }) {
                exposure = $0; video.adjust(["exposure": $0])
            }
            SliderRow(title: "变焦", value: zoom, range: 0...1, step: 0.05, show: { "\(Int(($0 * 100).rounded()))%" }) { zoom = $0; video.adjust(["zoom": $0]) }
        }
        SetGroup(title: "显示") {
            SwitchRow(title: "上下翻转", on: flip) { flip = $0; video.adjust(["flip": $0]) }
            SwitchRow(title: "印日期时间", on: stamp) { stamp = $0; video.adjust(["stamp": $0]) }
        }
    }
}
