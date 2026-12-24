import SwiftUI
import UIKit

// 一台设备：画面固定在顶上，下面是时间条、按钮，再下面能滚动：摇杆、谁来过。
// 看以前的时候按钮换成：回到现在、存到相册、分享、删掉；手机横过来只剩画面。

struct DevicePage: View {
    let device: Device
    let at: String?
    @StateObject private var vw: Viewer
    @StateObject private var jog = GimbalJog()
    @StateObject private var asker = Asker()
    @ObservedObject private var cams = CamStore.shared
    @EnvironmentObject private var devices: DeviceStore
    @Environment(\.verticalSizeClass) private var tall
    @AppStorage("padOpen") private var padOpen = false
    @State private var full = false
    @State private var gimbal = false

    init(device: Device, at: String?) {
        self.device = device; self.at = at
        _vw = StateObject(wrappedValue: Viewer(device))
    }

    private var title: String { devices.device(device.name)?.title ?? device.title }
    /// 手机横着：只剩画面（只有放录像的时候才让横）
    private var wide: Bool { tall == .compact }

    var body: some View {
        GeometryReader { g in
            VStack(spacing: 0) {
                Stage(vw: vw, full: $full, wide: wide)
                    .frame(height: wide ? g.size.height : (g.size.width * 9 / 16).rounded())
                    .zIndex(1)
                if !wide {
                    VStack(spacing: 0) {
                        if device.records { Ribbon(vw: vw).frame(height: Ribbon.height).padding(.top, 10) }
                        ActRow(vw: vw, asker: asker, padOpen: $padOpen, gimbal: $gimbal)
                            .padding(.horizontal, 20).padding(.top, device.records ? 8 : 18).padding(.bottom, 10)
                        ScrollView {
                            VStack(spacing: 0) {
                                if padShown { PadPanel(device: device, jog: jog).padding(.top, 6).transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top))) }
                                if device.records { DayList(vw: vw) }
                                else if device.kind == .camera { OnlyLive() }
                                else { PhoneTools(device: device, asker: asker, onSheet: true) }
                            }
                            .padding(.horizontal, 20).padding(.bottom, 24)
                        }
                        .scrollIndicators(.hidden)
                        .refreshable { if device.kind.keeps { await vw.m.fresh(0) } }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background { Lip(device: device, vw: vw) }
                }
            }
        }
        .background { Ambience(name: device.name).ignoresSafeArea() }
        .animation(.snappy, value: padShown)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 8) {
                    Text(title).font(.headline).foregroundStyle(.white).lineLimit(1)
                    DeviceWarn(device)
                }
                .accessibilityAddTraits(.isHeader)
            }
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink(value: Route.deviceSet(device.name)) { BarIcon(symbol: "slider.horizontal.3", dark: true) }
                    .tint(.white)
                    .accessibilityLabel("设置")
            }
        }
        .toolbar(wide ? .hidden : .visible, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .statusBarHidden(wide)
        .onAppear {
            vw.appear(at: at)
            turnable()
            if ["live", "tall", "liveset"].contains(Demo.screen) { full = true }
            if Demo.screen == "om" { gimbal = true }
        }
        .onDisappear {
            vw.disappear()
            Orientation.set(.portrait, rotate: Orientation.isLandscape ? .portrait : nil)
        }
        .onChange(of: vw.player == nil) { turnable() }
        .task { await vw.watch() }
        .task { await cams.load(device) }
        .fullScreenCover(isPresented: $full, onDismiss: { turnable() }) { LiveView(device: device).toastHost(bottom: 40) }
        .sheet(isPresented: $gimbal) { GimbalSheet(device: device) }
        .askSheet(asker)
    }

    private var padShown: Bool { padOpen && !vw.past && cams.canTurn(device) }

    /// 放录像的时候手机可以横过来
    private func turnable() {
        guard !full else { return }
        if vw.player != nil { Orientation.set(.allButUpsideDown) }
        else { Orientation.set(.portrait, rotate: Orientation.isLandscape ? .portrait : nil) }
    }
}

/// 只有实时画面的摄像头：下面没有录像可列，说一声
private struct OnlyLive: View {
    var body: some View {
        Text("这台只有实时画面，没有录像").foregroundStyle(Theme.muted)
            .frame(maxWidth: .infinity).padding(.top, 28)
    }
}

/// 下半张：圆角的底，角上露出来的地方用画面的倒影垫着，看着像画面一直连下去
private struct Lip: View {
    let device: Device
    @ObservedObject var vw: Viewer

    var body: some View {
        ZStack(alignment: .top) {
            Group {
                if vw.mode == .live { LivePicture(device) }
                else if let t = vw.picture, vw.player == nil { Picture(t) }
                else { Theme.deep }
            }
            .aspectRatio(16 / 9, contentMode: .fill)   // 宽度撑满，只露出最上面一条
            .scaleEffect(y: -1)
            .frame(height: 30, alignment: .top).clipped()
            UnevenRoundedRectangle(topLeadingRadius: 26, topTrailingRadius: 26, style: .continuous).fill(Theme.sheet)
                .ignoresSafeArea(edges: .bottom)
        }
    }
}

// MARK: 画面

private struct Stage: View {
    @ObservedObject var vw: Viewer
    @Binding var full: Bool
    let wide: Bool
    @ObservedObject private var hub = RecordHub.shared
    @ObservedObject private var video: RemoteVideo
    @ObservedObject private var cams = CamStore.shared
    @AppStorage("liveSound") private var sound = true

    init(vw: Viewer, full: Binding<Bool>, wide: Bool) {
        self.vw = vw; _full = full; self.wide = wide
        video = vw.video
    }

    var body: some View {
        ZStack {
            if vw.mode == .live { live } else { past }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(vw.mode == .live ? "stage-live" : "stage-past")
    }

    private var hasFrame: Bool { Demo.on || video.frame != nil }

    @ViewBuilder private var live: some View {
        LivePicture(vw.device, fit: true).background(Theme.deep)
        if !hasFrame {
            StageNote(text: video.note.isEmpty ? (video.running ? "正在连…" : "没在播") : video.note, busy: video.running,
                      retry: video.running ? nil : { LiveHub.shared.restart(vw.device, sound: LivePrefs.sound) })
        }
        if let b = cams.blips[vw.device.name] { Pill(text: b).transition(.opacity) }
        HStack(spacing: 8) {
            if !video.silent {
                let on = sound && !video.muted
                GlassButton(on ? "speaker.wave.2.fill" : "speaker.slash.fill", on ? "静音" : "打开声音") { LiveHub.shared.toggleSound(vw.device) }
            }
            GlassButton("arrow.up.left.and.arrow.down.right", "全屏看") { full = true }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
    }

    @ViewBuilder private var past: some View {
        if let p = vw.player {
            PlayerController(player: p).background(Color.black)
            if !vw.note.isEmpty { Pill(text: vw.note) }
        } else {
            Theme.deep
            if let t = vw.picture ?? (Demo.on ? Demo.liveFrame(vw.device) : nil) { Picture(t, fit: true) }
            if !Demo.on || !vw.fail.isEmpty {
                StageNote(text: vw.fail.isEmpty ? (!vw.note.isEmpty ? vw.note : vw.m.note.isEmpty ? "正在取录像…" : vw.m.note) : vw.fail,
                          busy: vw.fail.isEmpty, light: vw.picture != nil)
            }
        }
    }
}

struct StageNote: View {
    let text: String
    var busy = false
    var light = false
    var retry: (() -> Void)?

    var body: some View {
        VStack(spacing: 12) {
            if busy { ProgressView().tint(.white) } else if retry != nil { Image(systemName: "video.slash.fill").font(.title2) }
            Text(text).font(.subheadline.weight(.semibold)).multilineTextAlignment(.center)
                .shadow(color: Color(uiColor: UIColor(hex: 0x06122c)).opacity(0.6), radius: 3, y: 1)
            if let retry {
                Button { Haptics.tap(); retry() } label: {
                    Text("再试一次").font(.subheadline.weight(.semibold)).padding(.horizontal, 20).frame(height: 44)
                        .glass(Capsule(), interactive: true)
                }
                .buttonStyle(PressStyle())
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: UIColor(hex: 0x06122c)).opacity(light ? 0.34 : 0.58))
    }
}

// MARK: 画面下面那一排

/// 说话、转镜头、补光灯、截图。看以前的时候换成：回到现在、存到相册、分享、删掉
private struct ActRow: View {
    @ObservedObject var vw: Viewer
    @ObservedObject var asker: Asker
    @Binding var padOpen: Bool
    @Binding var gimbal: Bool
    @ObservedObject private var cams = CamStore.shared
    @ObservedObject private var control = RemoteControl.shared
    @EnvironmentObject private var devices: DeviceStore
    @AppStorage("actSecs") private var secs = 5
    @State private var saving = false
    @State private var confirming = false
    @State private var denied = false
    @State private var shared: SharedFile?

    init(vw: Viewer, asker: Asker, padOpen: Binding<Bool>, gimbal: Binding<Bool>) {
        self.vw = vw; self.asker = asker; _padOpen = padOpen; _gimbal = gimbal
    }

    private var d: Device { vw.device }
    /// 正在看的这一次有几段（删的时候一起删）
    private var count: Int { vw.event.map { vw.visit($0).all.count } ?? 1 }

    var body: some View {
        HStack(spacing: 10) { if vw.past { past } else { live } }
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .sheet(item: $shared) { ShareSheet(url: $0.url).presentationDetents([.medium, .large]) }
            .alert("还不能存到相册", isPresented: $denied) {
                Button("去打开") { if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) } }
                Button("不用了", role: .cancel) {}
            } message: { Text("在设置里把「照片」改成「仅添加照片」，再回来点一次。") }
            .confirmationDialog(count > 1 ? "删掉这一次的 \(count) 段？" : "删掉这段？", isPresented: $confirming, titleVisibility: .visible) {
                Button("删掉", role: .destructive) { Task { await vw.remove() } }
            } message: { Text(d.kind == .camera ? "会挪进云盘的回收站，30 天内能找回来。" : "那台手机上的这一段会被删掉。") }
    }

    // MARK: 现在

    @ViewBuilder private var live: some View {
        let cam = d.kind == .camera
        if cam && cams.of(d.name).says("talk") { TalkButton(device: d) }
        else if cam { WideButton(symbol: "camera.fill", text: "截图") { LiveHub.shared.capture(d) } }
        else {
            WideButton(symbol: "camera.fill", text: "拍照", busy: control.isPending("photo", on: d.name)) {
                asker.ask(d, "photo", lens: "back")
            }
        }
        if cam ? cams.canTurn(d) : d.kind.hasGimbal {
            RoundButton(symbol: "arrow.up.and.down.and.arrow.left.and.right", label: "转镜头", on: cam && padOpen) {
                if cam { withAnimation(.snappy) { padOpen.toggle() } } else { gimbal = true }
            }
        }
        if d.hasLamp {
            let lit = devices.status[d.name]?.torch == true
            RoundButton(symbol: lit ? d.lamp.on : d.lamp.off, label: d.lamp.name, on: lit, busy: control.isPending("torch", on: d.name)) {
                Task { await cams.toggleTorch(d) }
            }
        }
        if cam && cams.of(d.name).says("talk") {
            RoundButton(symbol: "camera.fill", label: "截图") { LiveHub.shared.capture(d) }
        }
        if !cam {
            RoundButton(symbol: "bell.fill", label: "让它响铃", busy: control.isPending("ring", on: d.name)) {
                asker.ask(d, "ring", seconds: secs)
            }
        }
    }

    // MARK: 以前

    @ViewBuilder private var past: some View {
        WideButton(symbol: "", text: "回到现在", soft: true) { vw.live() }
        if vw.mode != .live && vw.fail.isEmpty {
            if vw.event?.sound != true {
                WideButton(symbol: "", text: "存到相册", busy: saving) {
                    save { u in
                        switch await ClipSaver.album(u) {
                        case .saved: Haptics.success(); toast("存到相册了")
                        case .denied: denied = true
                        case .failed(let why): toast(why)
                        }
                    }
                }
            }
            RoundButton(symbol: "square.and.arrow.up", label: "分享", busy: saving && vw.event?.sound == true) {
                save { u in
                    if let f = await ClipSaver.file(u) { shared = SharedFile(url: f) } else { toast("没下下来，等一会儿再试") }
                }
            }
        }
        if vw.mode == .clip, vw.event != nil { RoundButton(symbol: "trash", label: "删掉") { confirming = true } }
    }

    private func toast(_ s: String) { Toast.shared.show(s) }

    private func save(_ run: @escaping (URL) async -> Void) {
        guard let u = vw.url else { toast("录像还没取到，等它放起来再存"); return }
        guard !saving else { return }
        saving = true
        if !u.isFileURL { toast("正在下载这一段…") }
        Task { await run(u); saving = false }
    }
}

struct SharedFile: Identifiable { let url: URL; var id: String { url.path } }

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [url], applicationActivities: nil) }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

// MARK: 发一条指令，把结果拿出来看

/// 照片、录音、位置、文字弹出来看；只是做一下的（响铃、震动）说一声就行
@MainActor
final class Asker: ObservableObject {
    @Published var shown: ConsoleEvent?

    func ask(_ d: Device, _ action: String, lens: String? = nil, seconds: Int? = nil, wait: TimeInterval = 90, extra: [String: Any] = [:]) {
        let rc = RemoteControl.shared
        guard !rc.isPending(action, on: d.name) else { return }
        Haptics.tap()
        Task {
            guard await rc.send(action, to: d.name, lens: lens, seconds: seconds, wait: wait, extra: extra) else { return }
            let r = rc.reply(action, from: d.name)
            guard (r?["ok"] as? Bool) ?? true else { return }
            let text = RemoteControl.firstLine(r?["text"] as? String ?? "")
            if ["ring", "vibrate"].contains(action) { Toast.shared.show(text.isEmpty ? "好了" : text); return }
            shown = EventStore.shared.events.first { $0.target == d.name && $0.action == action }
        }
    }
}

extension View {
    func askSheet(_ a: Asker) -> some View { modifier(AskSheet(asker: a)) }
}

private struct AskSheet: ViewModifier {
    @ObservedObject var asker: Asker
    func body(content: Content) -> some View { content.sheet(item: $asker.shown) { EventDetailView(event: $0) } }
}

/// 安卓、iPhone 能做的别的事
struct PhoneTools: View {
    let device: Device
    @ObservedObject var asker: Asker
    @ObservedObject private var control = RemoteControl.shared
    @AppStorage("actSecs") private var secs = 5

    /// 设备页的底是白的，白卡片看不出边：换浅一点的蓝
    private let onSheet: Bool

    init(device: Device, asker: Asker, onSheet: Bool = false) { self.device = device; self.asker = asker; self.onSheet = onSheet }

    var body: some View {
        SetGroup(title: "还能让它做", fill: onSheet ? Theme.inset : Theme.card) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 3), spacing: 6) {
                tool("前面拍一张", "arrow.triangle.2.circlepath.camera", "photo") { asker.ask(device, "photo", lens: "front") }
                tool("录 \(secs) 秒音", "mic", "audio") { asker.ask(device, "audio", seconds: secs) }
                tool("响 \(secs) 秒", "bell", "ring") { asker.ask(device, "ring", seconds: secs) }
                tool("在哪里", "location", "location") { asker.ask(device, "location") }
                tool("震一下", "iphone.radiowaves.left.and.right", "vibrate") { asker.ask(device, "vibrate", extra: ["ms": 800]) }
                tool("它怎么样", "info.circle", "info") { asker.ask(device, "info", wait: 25) }
            }
            .padding(.horizontal, 10).padding(.vertical, 14)
            Row {
                ViewThatFits(in: .horizontal) {
                    HStack { Text("录音、响铃多久").fixedSize(); Spacer(minLength: 8); times }
                    VStack(alignment: .leading, spacing: 8) { Text("录音、响铃多久"); times }
                }
            }
        }
    }

    private var times: some View { Seg(options: [(5, "5"), (10, "10"), (30, "30"), (60, "60 秒")], value: secs) { secs = $0 } }

    private func tool(_ title: String, _ symbol: String, _ action: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            VStack(spacing: 8) {
                RoundIcon(symbol: symbol, busy: control.isPending(action, on: device.name)).scaleEffect(0.87)
                Text(title).font(.footnote).foregroundStyle(Theme.text).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }
}

// MARK: 这天、前一天，谁来过

private struct DayList: View {
    @ObservedObject var vw: Viewer
    @ObservedObject private var hub = RecordHub.shared
    @ObservedObject private var keeper = RecKeeper.shared
    @State private var picking = false
    @State private var most = 8
    @State private var opened: Set<String> = []

    init(vw: Viewer) { self.vw = vw }

    private var yesterday: String { RecDay.key(Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? Date()) }

    var body: some View {
        let now = vw.visits(vw.day), before = vw.day == RecDay.today ? vw.visits(yesterday) : []
        VStack(alignment: .leading, spacing: 0) {
            DayHead(title: Format.dayTitle(RecDay.start(vw.day))) {
                Button {
                    Haptics.tap()
                    if picking && vw.day != RecDay.today && vw.mode == .live { vw.live() }
                    withAnimation(.snappy) { picking.toggle() }
                } label: { MoreLabel(text: picking ? "收起" : "别的日子", symbol: picking ? "chevron.up" : "chevron.right") }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("other-days")
            }
            if picking { DayStrip(day: vw.day, dots: vw.dots) { vw.open(day: $0) }.padding(.horizontal, -6).padding(.bottom, 8) }
            if let bad {
                Text(bad).foregroundStyle(Theme.muted).padding(.vertical, 12)
                if case .off = keeping { SoftButton(text: "再试一次", block: true) { Task { await keeper.keep(vw.device.name, maxAge: 0) } } }
            }
            if !now.isEmpty { group(vw.day, now) } else if bad == nil { nothing }
            if !before.isEmpty {
                DayHead(title: "昨天") {}.padding(.top, 10)
                group(yesterday, before)
            }
            NavigationLink(value: Route.feed(vw.device.name)) { MoreLabel(text: "看全部") }
                .buttonStyle(.plain).padding(.top, 10)
        }
        .padding(.top, 2)
        .onChange(of: vw.day) { most = 8 }
    }

    /// 今天的录像开着没有（只看监控、门铃；手机自己管自己的）
    private var keeping: RecKeeper.State {
        vw.device.kind == .camera && vw.day == RecDay.today ? keeper.of(vw.device.name) : .unknown
    }

    /// 录像没开、停了就照实说，不说成「没人来过」。门铃停的是全天录像，有人来还是会录
    private var bad: String? {
        switch keeping {
        case .off(let why): "录像没打开：" + why
        case .stopped(let why): vw.device.isDoor ? nil : "现在没在录：" + why
        default: nil
        }
    }

    @ViewBuilder private var nothing: some View {
        let busy = vw.m.busy || vw.loadingDay || keeping == .opening
        HStack(spacing: 8) {
            if busy { ProgressView() }
            Text(empty(busy)).foregroundStyle(Theme.muted)
        }
        .padding(.vertical, 12)
    }

    private func empty(_ busy: Bool) -> String {
        if keeping == .opening { return "正在打开录像…" }
        if keeping == .fresh { return "录像刚打开，有人来过会列在这里" }
        if busy { return "正在看有没有人来过…" }
        if vw.m.failed && vw.m.events.isEmpty { return vw.m.note.isEmpty ? "没问到，等一会儿再看" : vw.m.note }
        return vw.day == RecDay.today ? "今天还没人来过" : "这天没人来过，也没动静"
    }

    /// 一天的：认得出的在上面，别的动静收起来，点一下才列
    @ViewBuilder private func group(_ day: String, _ l: [Visit]) -> some View {
        let tell = vw.m.canTell
        let main = tell ? l.filter(\.event.isKnown) : l, rest = tell ? l.filter { !$0.event.isKnown } : []
        let here = rest.contains(where: isOn), show = here || opened.contains(day)
        if main.isEmpty {
            Text(day == RecDay.today ? "今天没看到有人" : "这天没看到有人").foregroundStyle(Theme.muted).padding(.vertical, 12)
        } else { grid(Array(main.prefix(most))) }
        if main.count > most { SoftButton(text: "还有 \(main.count - most) 次", block: true) { most += 24 }.padding(.top, 14) }
        if !rest.isEmpty {
            FoldButton(count: rest.count, open: show) {
                if show { opened.remove(day); if here { vw.live() } } else { opened.insert(day) }
            }
            .padding(.top, 14)
            if show { grid(Array(rest.prefix(60))).padding(.top, 10) }
        }
    }

    private func isOn(_ v: Visit) -> Bool { v.all.contains { $0.name == vw.event?.name } }

    private func grid(_ l: [Visit]) -> some View {
        EventGrid {
            ForEach(l) { v in EventCard(visit: v, on: isOn(v)) { Haptics.tap(); vw.play(v.event) } }
        }
        .padding(.top, 4)
    }
}
