import SwiftUI

// 一台设备：上面是实时画面（打开就播，点全屏转横屏），能转的门铃画面正下方是云台方向键，下面一行状态（在线、电量、上次回应），
// 再下面是控制按钮（照控制中心），然后是录像回放、移动侦测、云台这些功能，最后是这台最近的记录。
struct DeviceDetailView: View {
    let name: String
    @EnvironmentObject var devices: DeviceStore
    @EnvironmentObject var events: EventStore
    @ObservedObject private var control = RemoteControl.shared
    @Environment(\.dismiss) private var dismiss
    @State private var live = false
    @State private var editing = false
    @State private var gimbal = false
    @State private var confirmDelete = false
    @State private var selected: ConsoleEvent?
    @State private var holding: Device?   // 设备页开着就一直接着实时画面（往下翻也不断）
    @State private var cam = CamSettings()  // 监控：指示灯、亮度、对比度（打开页面时从桥接读一次）
    @State private var blip = ""            // 门铃改设置后画面上的轻提示（几秒后自己消失）
    @State private var blipTask: Task<Void, Never>?

    var body: some View {
        if let d = devices.device(name) {
            content(d)
        } else {
            ContentUnavailableView("这台设备已经删掉了", systemImage: "trash")
        }
    }

    private func content(_ d: Device) -> some View {
        let st = devices.status[d.name]
        let recent = Array(events.list(for: d.name).prefix(4))
        return List {
            if d.kind.hasVideo {
                Section {
                    InlinePlayer(device: d, video: LiveHub.shared.video(d.name), fixPair: { editing = true }) { live = true }
                        .overlay(alignment: .top) {
                            if !blip.isEmpty {
                                Label(blip, systemImage: "arrow.triangle.2.circlepath")
                                    .font(.caption.weight(.semibold)).foregroundStyle(.white)
                                    .lineLimit(2).multilineTextAlignment(.center)
                                    .padding(.horizontal, 12).padding(.vertical, 6)
                                    .background(.black.opacity(0.6), in: Capsule())
                                    .padding(.top, 44).padding(.horizontal, 16)
                                    .transition(.opacity.combined(with: .move(edge: .top)))
                                    .allowsHitTesting(false)
                            }
                        }
                }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.black)
            }
            if d.kind == .camera && GimbalPad.supported(d.name) == true {
                Section { GimbalPad(device: d) }
            }
            if d.kind == .camera && cam.features?.contains("talk") == true {
                Section { TalkButton(device: d) }
            }
            Section { stats(d, st) }
            Section {
                controls(d, st)
                    .listRowInsets(EdgeInsets(top: 16, leading: 8, bottom: 12, trailing: 8))
            } header: {
                Text("控制")
            } footer: {
                if d.kind == .camera {
                    Text(cam.note ?? "监控通过家里电脑上的桥接程序控制。夜视红外没人看 60 秒会自动关，省电。翻转、镜像是切换，点一下变一次。对时 = 把家里电脑的时间写进监控（桥接每 6 小时也会自动对一次）。")
                }
            }
            if d.kind == .camera && cam.has("brightness") { cameraImage(d) }
            if d.kind == .camera && cam.features?.contains("settings") == true { bellSettings(d) }
            features(d)
            Section {
                if recent.isEmpty {
                    Text("还没有记录").foregroundStyle(Theme.muted)
                }
                ForEach(recent) { e in
                    Button { selected = e } label: {
                        EventRow(event: e, deviceTitle: nil, image: events.image(e))
                    }
                    .buttonStyle(.plain)
                }
                if events.list(for: d.name).count > recent.count {
                    NavigationLink { EventsView(filter: d.name) } label: { Text("全部记录") }
                }
            } header: {
                Text("最近")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(d.title)
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { Task { await control.send("info", to: d.name, wait: 25) } } label: {
                        Label("检查状态", systemImage: "arrow.clockwise")
                    }
                    Button { editing = true } label: { Label("编辑", systemImage: "pencil") }
                    Divider()
                    Button(role: .destructive) { confirmDelete = true } label: { Label("从控制台删除", systemImage: "trash") }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("更多")
            }
        }
        .refreshable {
            Task { await control.send("info", to: d.name, wait: 25) }
            try? await Task.sleep(nanoseconds: 600_000_000)
        }
        .fullScreenCover(isPresented: $live) { LiveView(device: d, video: LiveHub.shared.video(d.name)) }
        .sheet(isPresented: $editing) { DeviceEditor(editing: d) }
        .sheet(isPresented: $gimbal) { GimbalView(device: d) }
        .sheet(item: $selected) { e in EventDetailView(event: e) }
        .confirmationDialog("从控制台删掉「\(d.title)」？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除", role: .destructive) { devices.remove(d.name); dismiss() }
        } message: {
            Text("只是从这个 App 里删掉，那台设备上什么都不会变。")
        }
        .task(id: d.name) {
            guard d.kind == .camera && !Demo.on else { return }
            await loadCam(d.name)
            await GimbalPad.probe(d.name)
        }
        .onAppear {
            if Demo.screen == "live" && !Demo.livePresented { Demo.livePresented = true; live = true }
            if d.kind.hasVideo && holding == nil { holding = d; LiveHub.shared.acquire(d, .full) }
        }
        .onDisappear {
            if let h = holding { holding = nil; LiveHub.shared.release(h, .full) }
        }
    }

    // MARK: 状态行

    private func stats(_ d: Device, _ st: DeviceStatus?) -> some View {
        let p = devices.presence(d.name)
        return HStack(spacing: 0) {
            StatCell(title: "状态", value: control.isPending("info", on: d.name) ? "检查中" : p.label,
                     color: control.isPending("info", on: d.name) ? Theme.muted : p.color)
            Divider().frame(height: 36).padding(.horizontal, 12)
            if let b = st?.battery {
                StatCell(title: st?.charging == true ? "电量 · 充电中" : "电量", value: "\(b)%",
                         color: st?.lowBattery == true ? Theme.danger : Theme.text,
                         symbol: st?.charging == true ? "bolt.fill" : nil)
            } else {
                StatCell(title: "电量", value: "—", color: Theme.muted)
            }
            Divider().frame(height: 36).padding(.horizontal, 12)
            StatCell(title: "上次回应", value: st?.lastSeen.map { Format.ago($0) } ?? "—",
                     color: st?.lastSeen == nil ? Theme.muted : Theme.text)
        }
        .padding(.vertical, 4)
    }

    // MARK: 控制按钮

    private func controls(_ d: Device, _ st: DeviceStatus?) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4), spacing: 16) {
            ForEach(d.kind.actions.filter { d.kind != .camera || cam.has($0) }, id: \.self) { a in tile(a, d, st) }
        }
    }

    @ViewBuilder private func tile(_ a: String, _ d: Device, _ st: DeviceStatus?) -> some View {
        let n = d.name
        switch a {
        case "photo":
            button(ControlTile(title: "拍照", symbol: "camera.fill", busy: pending("photo", n))) {
                await control.send("photo", to: n, lens: "back")
            }
        case "front":
            button(ControlTile(title: "前摄", symbol: "camera.rotate.fill")) {
                await control.send("photo", to: n, lens: "front")
            }
        case "audio":
            timed(ControlTile(title: "录音", symbol: "mic.fill", busy: pending("audio", n))) { s in
                await control.send("audio", to: n, seconds: s)
            }
        case "ring":
            timed(ControlTile(title: "响铃", symbol: "bell.fill", busy: pending("ring", n))) { s in
                await control.send("ring", to: n, seconds: s)
            }
        case "torch":
            let on = st?.torch == true
            if bell(n) {
                // 门铃的灯是补光灯（ir_led）：开了夜里画面变彩色
                button(ControlTile(title: "补光灯", symbol: on ? "lightbulb.max.fill" : "lightbulb",
                                   on: on, onColor: Theme.torch, busy: pending("torch", n))) {
                    guard await control.send("torch", to: n, on: !on, wait: 30), ok("torch", n) else { return }
                    devices.setTorch(!on, for: n)
                    showBlip(n, reply: "torch")
                }
            } else {
                button(ControlTile(title: d.kind == .camera ? "夜视" : "手电",
                                   symbol: d.kind == .camera ? "moon.stars.fill" : (on ? "flashlight.on.fill" : "flashlight.off.fill"),
                                   on: on, onColor: d.kind == .camera ? Theme.night : Theme.torch, busy: pending("torch", n))) {
                    if await control.send("torch", to: n, on: !on) { devices.setTorch(!on, for: n) }
                }
            }
        case "led":
            let on = cam.led == true
            button(ControlTile(title: "指示灯", symbol: on ? "lightbulb.fill" : "lightbulb.slash",
                               on: on, onColor: Theme.torch, busy: setting("led"))) {
                await camSet(n, ["led": !on], key: "led") { cam.led = !on }
            }
        case "flip":
            let on = cam.flip == true
            button(ControlTile(title: "上下翻转", symbol: "arrow.up.and.down.righttriangle.up.righttriangle.down",
                               on: on, busy: setting("flip"))) {
                await camSet(n, ["flip": true], key: "flip") { if cam.flip != nil { cam.flip = !on }; showBlip(n, reply: "cam_set") }
            }
        case "quality":
            let on = cam.hd == true
            button(ControlTile(title: on ? "高清" : "标清", symbol: "tv", on: on, busy: setting("hd"))) {
                await camSet(n, ["hd": !on], key: "hd") { cam.hd = !on; showBlip(n, reply: "cam_set") }
            }
        case "mirror":
            button(ControlTile(title: "左右镜像", symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right",
                               busy: setting("mirror"))) {
                await camSet(n, ["mirror": true], key: "mirror")
            }
        case "synctime":
            button(ControlTile(title: "对时", symbol: "clock.arrow.2.circlepath", busy: setting("sync"))) {
                await camSet(n, ["sync_time": true], key: "sync")
            }
        case "location":
            button(ControlTile(title: "定位", symbol: "location.fill", busy: pending("location", n))) {
                await control.send("location", to: n)
            }
        case "vibrate":
            button(ControlTile(title: "震动", symbol: "iphone.radiowaves.left.and.right", busy: pending("vibrate", n))) {
                await control.send("vibrate", to: n, extra: ["ms": 800])
            }
        case "info":
            button(ControlTile(title: "信息", symbol: "info.circle.fill", busy: pending("info", n))) {
                await control.send("info", to: n, wait: 25)
            }
        case "update":
            button(ControlTile(title: "更新", symbol: "arrow.down.circle.fill", busy: pending("update", n))) {
                await control.send("update", to: n, wait: 300)
            }
        default:
            EmptyView()
        }
    }

    private func pending(_ a: String, _ n: String) -> Bool { control.isPending(a, on: n) }

    /// 是不是门铃：桥接这次说了就按这次的，还没读到就按上次记在手机上的（免得按钮先显示「夜视」再变）
    private func bell(_ n: String) -> Bool { cam.features.map { $0.contains("quality") } ?? CamSettings.isBell(n) }

    /// 回执里 ok 不是 false（没有这个字段的当成功）
    private func ok(_ a: String, _ n: String) -> Bool { (control.reply(a, from: n)?["ok"] as? Bool) ?? true }

    /// 门铃改了设置：画面会断 2～3 秒（门铃重启视频编码器，桥接会重新叫它推流），在画面上轻轻说一声，几秒后消失。
    /// 门铃睡着时桥接先存着、下次叫醒再发，回的话里会说「下次打开画面时生效」，这时就显示它回的话，画面不会断。
    private func showBlip(_ n: String, reply a: String) {
        guard bell(n) else { return }
        let text = (control.reply(a, from: n)?["text"] as? String) ?? ""
        let later = text.contains("下次")
        if !later { LiveHub.shared.video(n).expectBlip() }
        let msg = later ? (text.split(separator: "\n").first.map(String.init) ?? text) : "切换中，画面会顿一下"
        blipTask?.cancel()
        withAnimation(.snappy) { blip = msg }
        blipTask = Task {
            try? await Task.sleep(nanoseconds: later ? 5_000_000_000 : 4_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut) { blip = "" }
        }
    }

    // MARK: 监控的设置（指示灯、翻转、镜像、亮度、对比度、对时）

    private func setting(_ key: String) -> Bool { cam.busy.contains(key) }

    private func loadCam(_ n: String) async {
        guard await control.send("cam_get", to: n, wait: 25),
              let st = control.reply("cam_get", from: n)?["state"] as? [String: Any] else { return }
        if let v = st["led"] as? Bool { cam.led = v }
        // 亮度的字段名：桥接报的是哪个，改的时候就发哪个
        cam.brightKey = st["brightness"] == nil && st["bright"] != nil ? "bright" : "brightness"
        if let v = st[cam.brightKey] as? Int { cam.brightness = Double(v) }
        if let v = st["contrast"] as? Int { cam.contrast = Double(v) }
        if let v = st["night"] as? Bool { devices.setTorch(v, for: n) }
        if let v = st["flip"] as? Bool { cam.flip = v }
        if let v = st["hd"] as? Bool { cam.hd = v }
        if let v = st["features"] as? [String] {
            cam.features = v
            CamSettings.rememberBell(n, cam.isBell)   // 全屏画面里的补光灯按钮也要知道
        }
        if let v = st["note"] as? String { cam.note = v }
        // 门铃设置（features 里有 settings 才有；没改过的项可能缺，缺了就不预选）
        cam.humanDetect = st["human_detect"] as? Bool
        cam.motion = st["motion"] as? Bool
        cam.motionSens = (st["motion_sens"] as? NSNumber)?.doubleValue
        cam.ringVolume = (st["ring_volume"] as? NSNumber)?.doubleValue
        cam.colorNight = st["color_night"] as? Bool
        cam.track = st["track"] as? Bool
        cam.guardBack = st["guard"] as? Bool
        cam.micGain = (st["mic_gain"] as? NSNumber)?.doubleValue
        if let z = st["zones"] as? [[String: Any]] { cam.zones = z.compactMap(Zone.init(json:)) } else { cam.zones = nil }
        cam.loaded = true
    }

    private func camSet(_ n: String, _ args: [String: Any], key: String, done: () -> Void = {}) async {
        cam.busy.insert(key)
        defer { cam.busy.remove(key) }
        if await control.send("cam_set", to: n, wait: 30, extra: args),
           (control.reply("cam_set", from: n)?["ok"] as? Bool) ?? false {
            done()
        }
    }

    // MARK: 门铃设置（人体侦测、移动侦测、灵敏度、侦测区域、门铃音量、彩色夜视、人形追踪、追完回原位）

    @ViewBuilder private func bellSettings(_ d: Device) -> some View {
        let n = d.name
        Section {
            onOff("人体侦测", "figure.stand", cam.humanDetect, key: "human_detect", n) { cam.humanDetect = $0 }
            onOff("移动侦测", "figure.walk.motion", cam.motion, key: "motion", n) { cam.motion = $0 }
            bellSlider("侦测灵敏度", "dial.medium.fill", cam.motionSens, key: "motion_sens", n) { cam.motionSens = $0 }
            NavigationLink {
                ZoneEditor(device: d, zones: cam.zones ?? []) { z in
                    await bellSet(n, ["zones": z.map(\.json)], key: "zones") { cam.zones = z }
                }
            } label: {
                HStack {
                    Label("侦测区域", systemImage: "square.dashed")
                    Spacer()
                    if setting("zones") { ProgressView().controlSize(.small) }
                    Text(cam.zones.map { $0.isEmpty ? "整个画面" : "\($0.count) 个框" } ?? "未知")
                        .foregroundStyle(Theme.muted)
                }
            }
            bellSlider("门铃音量", "speaker.wave.2.fill", cam.ringVolume, key: "ring_volume", n) { cam.ringVolume = $0 }
            BellSlider(title: "门口收音音量", symbol: "mic.fill", value: cam.micGain, busy: setting("mic_gain"),
                       range: 0...200, unit: "%", fallback: 100) { v in
                await bellSet(n, ["mic_gain": Int(v)], key: "mic_gain") { cam.micGain = v }
            }
            onOff("彩色夜视", "moon.haze.fill", cam.colorNight, key: "color_night", n) { cam.colorNight = $0 }
            onOff("人形追踪", "person.crop.rectangle", cam.track, key: "track", n) { cam.track = $0 }
            onOff("追完回原位", "arrow.uturn.backward", cam.guardBack, key: "guard", n) { cam.guardBack = $0 }
        } header: {
            Text("门铃设置")
        } footer: {
            Text(cam.settingsNote ?? "人体侦测是总开关，关了不侦测有人来（按门铃不受影响）。追完回原位 = 追踪停下约 10 秒后云台转回原来的位置。门口收音音量是家里电脑转发声音时放大 / 调小（100% = 原样），马上生效。门铃睡着时改的设置下次叫醒自动生效。")
        }
    }

    /// 开 / 关两段：读不到现在的值时两边都不选
    private func onOff(_ title: String, _ symbol: String, _ value: Bool?, key: String, _ n: String,
                       apply: @escaping (Bool) -> Void) -> some View {
        HStack {
            Label(title, systemImage: symbol)
            Spacer()
            if setting(key) { ProgressView().controlSize(.small) }
            Picker(title, selection: Binding<Bool?>(
                get: { value },
                set: { v in
                    guard let v, v != value, !setting(key) else { return }
                    Haptics.tap()
                    Task { await bellSet(n, [key: v], key: key) { apply(v) } }
                })) {
                Text("开").tag(Bool?.some(true))
                Text("关").tag(Bool?.some(false))
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 110)
            .disabled(setting(key))
        }
    }

    /// 0–100 的滑块，松手才发；读不到现在的值时显示「未知」
    private func bellSlider(_ title: String, _ symbol: String, _ value: Double?, key: String, _ n: String,
                            apply: @escaping (Double) -> Void) -> some View {
        BellSlider(title: title, symbol: symbol, value: value, busy: setting(key)) { v in
            await bellSet(n, [key: Int(v)], key: key) { apply(v) }
        }
    }

    /// 发门铃设置：回 ok 才改本地的值；桥接回的话放在小节下面（门铃睡着时会说「存好了，下次…生效」）
    private func bellSet(_ n: String, _ args: [String: Any], key: String, done: () -> Void) async {
        await camSet(n, args, key: key, done: done)
        if let t = control.reply("cam_set", from: n)?["text"] as? String, !t.isEmpty {
            cam.settingsNote = t
        }
    }

    @ViewBuilder private func cameraImage(_ d: Device) -> some View {
        Section {
            slider("亮度", "sun.max.fill", $cam.brightness, key: cam.brightKey, d.name)
            slider("对比度", "circle.lefthalf.filled", $cam.contrast, key: "contrast", d.name)
        } header: {
            Text("画面")
        } footer: {
            Text(cam.loaded ? "松手就发给监控。默认都是 50。" : "正在读监控现在的设置…（读不到就先显示 50）")
        }
    }

    private func slider(_ title: String, _ symbol: String, _ value: Binding<Double>, key: String, _ n: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(title, systemImage: symbol)
                Spacer()
                if setting(key) { ProgressView().controlSize(.small) }
                Text("\(Int(value.wrappedValue))").monospacedDigit().foregroundStyle(Theme.muted)
            }
            Slider(value: value, in: 0...100, step: 5) { editing in
                if !editing {
                    Haptics.tap()
                    let v = Int(value.wrappedValue)
                    Task { await camSet(n, [key: v], key: key) }
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func button(_ tile: ControlTile, _ run: @escaping () async -> Void) -> some View {
        Button {
            Haptics.tap(); Task { await run() }
        } label: { tile }
        .buttonStyle(PressStyle())
    }

    /// 点一下 = 5 秒，长按选时长
    private func timed(_ tile: ControlTile, _ run: @escaping (Int) async -> Void) -> some View {
        Menu {
            ForEach([5, 10, 30, 60], id: \.self) { s in
                Button("\(s) 秒") { Haptics.tap(); Task { await run(s) } }
            }
        } label: {
            tile
        } primaryAction: {
            Haptics.tap(); Task { await run(5) }
        }
        .buttonStyle(PressStyle())
    }

    // MARK: 功能

    @ViewBuilder private func features(_ d: Device) -> some View {
        if d.kind.hasMotion || d.kind.hasGimbal || d.kind.hasPlayback || d.kind == .android {
            Section {
                if d.kind == .camera && bell(d.name) {
                    NavigationLink { DoorEventsView(device: d) } label: {
                        feature("门口记录", "有人来时的截图和录像", "person.crop.rectangle.stack.fill", Color(uiColor: .systemBlue))
                    }
                }
                // 门铃：桥接说有 record 才有录像回放（和家里监控同一个页面）
                if d.kind.hasPlayback && (d.kind != .camera || !bell(d.name) || cam.has("record")) {
                    NavigationLink(value: Route.playback(d.name)) {
                        feature("录像回放", d.kind == .camera ? (bell(d.name) ? "有人来录的、全天录像" : "家里电脑录的") : "移动侦测录的，按时间看",
                                "play.rectangle.on.rectangle.fill", Color(uiColor: .systemRed))
                    }
                }
                if d.kind.hasMotion {
                    NavigationLink { RemoteMonitorView(target: d.name) } label: {
                        feature("移动侦测", "开关、灵敏度、区域、提醒", "figure.walk.motion", Color(uiColor: .systemOrange))
                    }
                }
                if d.kind.hasGimbal {
                    Button { gimbal = true } label: {
                        feature("云台", "大疆 OM：转动、回中", "move.3d", Color(uiColor: .systemPurple))
                    }
                    .foregroundStyle(Theme.text)
                }
                if d.kind == .android {
                    Button { Task { await control.send("update", to: d.name, wait: 60, extra: ["check": true]) } } label: {
                        feature("查更新", "只看有没有新版本，不装", "arrow.triangle.2.circlepath", Color(uiColor: .systemTeal),
                                busy: control.isPending("update", on: d.name))
                    }
                    .foregroundStyle(Theme.text)
                    Button { Task { await control.send("bench", to: d.name, wait: 180) } } label: {
                        feature("模型测速", "大约 1 分钟", "speedometer", Color(uiColor: .systemGreen),
                                busy: control.isPending("bench", on: d.name))
                    }
                    .foregroundStyle(Theme.text)
                }
            } header: {
                Text("功能")
            }
        }
    }

    /// 设置 App 那样的一行：彩色方块图标 + 标题 + 小字
    private func feature(_ title: String, _ sub: String, _ symbol: String, _ color: Color, busy: Bool = false) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(color, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(sub).font(.caption).foregroundStyle(Theme.muted)
            }
            Spacer()
            if busy { ProgressView() }
        }
    }
}

/// 监控的几项设置（存在设备页上，打开时从桥接读）
struct CamSettings {
    var led: Bool?
    var flip: Bool?                 // 门铃的翻转是开 / 关，能显示状态；监控的翻转只是切一下，读不到
    var hd: Bool?
    var brightness: Double = 50
    var brightKey = "brightness"
    var contrast: Double = 50
    var loaded = false
    var busy: Set<String> = []
    /// 桥接说这台设备有哪些按钮（门铃会说，监控不说 = 全有，除了只有门铃才有的「高清」）
    var features: [String]?
    var note: String?
    // 门铃设置（nil = 桥接没说，不预选）
    var humanDetect: Bool?
    var motion: Bool?
    var motionSens: Double?
    var ringVolume: Double?
    var colorNight: Bool?
    var track: Bool?
    var guardBack: Bool?
    var zones: [Zone]?
    var micGain: Double?
    var settingsNote: String?

    func has(_ a: String) -> Bool { features?.contains(a) ?? (a != "quality") }
    /// 门铃：只有门铃有「高清/标清」（桥接给的 features 里有 quality）
    var isBell: Bool { features?.contains("quality") == true }

    /// 记在手机上：这台是不是门铃（打开过设备页才知道）
    static func rememberBell(_ name: String, _ bell: Bool) { UserDefaults.standard.set(bell, forKey: "cam.bell." + name) }
    static func isBell(_ name: String) -> Bool { UserDefaults.standard.bool(forKey: "cam.bell." + name) }
}

// MARK: 画面下面的云台方向键（门铃）

/// 点一下转一小步的步子大小（记在手机上，门铃和大疆云台共用）
enum GimbalStep: String, CaseIterable {
    case small, medium, large
    var title: String { switch self { case .small: return "小"; case .medium: return "中"; case .large: return "大" } }
    /// 左右 / 上下各转多少度
    var yaw: Double { switch self { case .small: return 5; case .medium: return 10; case .large: return 30 } }
    var pitch: Double { switch self { case .small: return 5; case .medium: return 10; case .large: return 15 } }

    static let key = "gimbal.step"
}

struct GimbalStepPicker: View {
    @AppStorage(GimbalStep.key) private var step = GimbalStep.small
    var body: some View {
        Picker("每下转多少", selection: $step) {
            ForEach(GimbalStep.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
    }
}

/// 点一下转一下，不点就停。对方是一条一条排队做的，所以上一下没转完时不能接着发（不然手停了它还在转）：
/// 只留最后点的那一下，转完马上补上；等太久的就不要了。
@MainActor
final class GimbalJog: ObservableObject {
    @Published private(set) var moving = false
    private var next: (args: [String: Any], at: Date)?
    private static let keep: TimeInterval = 3

    func tap(_ args: [String: Any], on device: String) {
        Haptics.tap()
        if moving { next = (args, Date()); return }
        moving = true
        Task {
            var now: [String: Any]? = args
            while let a = now {
                next = nil
                let answered = await RemoteControl.shared.send("gimbal", to: device, wait: 10, extra: a)
                now = nil
                if answered, let n = next, Date().timeIntervalSince(n.at) < Self.keep { now = n.args }
            }
            next = nil
            moving = false
        }
    }

    /// 按了停、回中：没发出去的那一下不要了
    func dropNext() { next = nil }
}

/// 点一下转一小步（默认左右、上下都约 5°，可以选中、大）；门铃要在推画面才转得动（设备页开着就在推）。
/// 只给能转的显示：打开设备页时问一次桥接「云台状态」，门铃回 ok，普通监控回「不支持」，结果记在手机上。
struct GimbalPad: View {
    let device: Device
    @ObservedObject private var control = RemoteControl.shared
    @StateObject private var jog = GimbalJog()
    @AppStorage(GimbalStep.key) private var step = GimbalStep.small
    private let key = 52.0
    @State private var confirmCheck = false

    private static func storeKey(_ name: String) -> String { "gimbal.supported." + name }

    /// nil = 还没问过
    static func supported(_ name: String) -> Bool? {
        UserDefaults.standard.object(forKey: storeKey(name)) as? Bool
    }

    /// 没问过才问（问一次要一两秒，结果记住，以后打开设备页直接显示）
    @MainActor static func probe(_ name: String) async {
        guard supported(name) == nil else { return }
        let rc = RemoteControl.shared
        guard await rc.send("gimbal", to: name, wait: 20, extra: ["action": "status"]),
              let r = rc.reply("gimbal", from: name) else { return }
        let ok = (r["ok"] as? Bool) ?? false
        let text = (r["text"] as? String) ?? ""
        if ok || text.contains("不支持") {
            UserDefaults.standard.set(ok, forKey: storeKey(name))
            DeviceStore.shared.objectWillChange.send()
        }
    }

    private var busy: Bool { jog.moving || control.isPending("gimbal", on: device.name) }
    private var hint: String {
        if busy { return "在转…（自检要久一点）" }
        if let t = control.reply("gimbal", from: device.name)?["text"] as? String, !t.isEmpty { return t }
        return "点一下转一下，不点就停。转到头就不动了。"
    }

    var body: some View {
        HStack(spacing: 18) {
            Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                GridRow { gap; pad("chevron.up", "抬头", ["pitch": step.pitch]); gap }
                GridRow {
                    pad("chevron.left", "左转", ["yaw": -step.yaw])
                    ZStack {
                        Circle().fill(Theme.fill)
                        if busy { ProgressView() } else { Image(systemName: "move.3d").foregroundStyle(Theme.faint) }
                    }
                    .frame(width: key, height: key)
                    pad("chevron.right", "右转", ["yaw": step.yaw])
                }
                GridRow { gap; pad("chevron.down", "低头", ["pitch": -step.pitch]); gap }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("云台").font(.headline)
                Text(hint).font(.footnote).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                GimbalStepPicker()
                Button { confirmCheck = true } label: { Label("自检", systemImage: "arrow.triangle.2.circlepath") }
                    .buttonStyle(.bordered).controlSize(.small)
                    .disabled(busy)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 6)
        .confirmationDialog("云台自检", isPresented: $confirmCheck, titleVisibility: .visible) {
            Button("开始自检") {
                Haptics.tap()
                Task { await control.send("gimbal", to: device.name, wait: 60, extra: ["action": "selfcheck"]) }
            }
        } message: {
            Text("云台会整圈转一下再停，门铃要醒着（看着画面时）才能做。")
        }
    }

    private var gap: some View { Color.clear.frame(width: key, height: key) }

    private func pad(_ symbol: String, _ label: String, _ args: [String: Any]) -> some View {
        Button {
            var a = args
            a["action"] = "turn"
            jog.tap(a, on: device.name)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(Theme.accent)
                .frame(width: key, height: key)
                .background(Theme.raised, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(PressStyle())
        .disabled(busy && !jog.moving)   // 自检时先别转
        .accessibilityLabel(label)
    }
}

// MARK: 云台（夹着 iPhone 的大疆 OM）

struct GimbalView: View {
    let device: Device
    @ObservedObject private var control = RemoteControl.shared
    @StateObject private var jog = GimbalJog()
    @AppStorage(GimbalStep.key) private var step = GimbalStep.small
    @Environment(\.dismiss) private var dismiss

    /// 小步用「按速度转一会儿」（move）：到时间就停，不像 turn 要等姿态对准好几秒
    private static let speed = 20.0
    private func nudge(yaw: Double = 0, pitch: Double = 0) -> [String: Any] {
        let deg = max(abs(yaw), abs(pitch))
        return ["action": "move", "yaw": yaw / deg * Self.speed, "pitch": pitch / deg * Self.speed,
                "ms": Int(deg / Self.speed * 1000)]
    }
    /// 在做连接、回中这些：先别转（停一直能按）
    private var blocked: Bool { !jog.moving && control.isPending("gimbal", on: device.name) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 28) {
                ZStack {
                    Circle().fill(Theme.card)
                    Circle().stroke(Theme.fill, lineWidth: 1)
                    pad("chevron.up", "抬头", nudge(pitch: step.pitch)).offset(y: -88)
                    pad("chevron.down", "低头", nudge(pitch: -step.pitch)).offset(y: 88)
                    pad("chevron.left", "左转", nudge(yaw: -step.yaw)).offset(x: -88)
                    pad("chevron.right", "右转", nudge(yaw: step.yaw)).offset(x: 88)
                    Button { send(["action": "center"]) } label: {
                        Text("回中").font(.headline).foregroundStyle(.white)
                            .frame(width: 84, height: 84)
                            .background(Theme.accent, in: Circle())
                    }
                    .buttonStyle(PressStyle())
                }
                .frame(width: 260, height: 260)

                GimbalStepPicker().frame(maxWidth: 260)

                HStack(spacing: 12) {
                    Button { send(["action": "connect"], wait: 30) } label: { Label("连接", systemImage: "link").frame(maxWidth: .infinity) }
                    Button { send(["action": "status"]) } label: { Label("状态", systemImage: "info.circle").frame(maxWidth: .infinity) }
                    Button(role: .destructive) { send(["action": "stop"]) } label: { Label("停", systemImage: "stop.fill").frame(maxWidth: .infinity) }
                }
                .buttonStyle(.bordered).controlSize(.large)

                if jog.moving || control.isPending("gimbal", on: device.name) {
                    HStack(spacing: 8) { ProgressView(); Text(jog.moving ? "在转…" : "在做，要几秒…").foregroundStyle(Theme.muted) }
                        .font(.footnote)
                }
                Spacer()
            }
            .padding(24)
            .frame(maxWidth: .infinity)
            .background(Theme.bg)
            .navigationTitle("云台 · \(device.title)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    private func pad(_ symbol: String, _ label: String, _ args: [String: Any]) -> some View {
        Button { jog.tap(args, on: device.name) } label: {
            Image(systemName: symbol).font(.system(size: 24, weight: .bold))
                .foregroundStyle(Theme.accent)
                .frame(width: 60, height: 60).contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .disabled(blocked)
        .accessibilityLabel(label)
    }

    private func send(_ args: [String: Any], wait: TimeInterval = 40) {
        jog.dropNext()
        Haptics.tap()
        Task { await control.send("gimbal", to: device.name, wait: wait, extra: args) }
    }
}

// MARK: 设备页上面的实时画面（打开设备页就开始播，点全屏转横屏）

struct InlinePlayer: View {
    let device: Device
    @ObservedObject var video: RemoteVideo
    var fixPair: (() -> Void)? = nil
    let fullscreen: () -> Void
    @EnvironmentObject var devices: DeviceStore
    @AppStorage("liveSound") private var sound = true
    @State private var startedAt = Date()
    @State private var saved = false

    private var frame: UIImage? { Demo.on ? Demo.liveFrame(device) : (video.running ? video.frame : nil) }

    var body: some View {
        ZStack {
            Color.black
            if let f = frame {
                Image(uiImage: f).resizable().scaledToFit()
            } else {
                if let snap = devices.snapshots[device.name] {
                    Image(uiImage: snap).resizable().scaledToFit().opacity(0.35)
                }
                VStack(spacing: 10) {
                    if video.running {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: "video.slash.fill").font(.title2).foregroundStyle(.white.opacity(0.7))
                    }
                    Text(video.note.isEmpty ? "正在连接…" : video.note)
                        .font(.footnote).foregroundStyle(.white.opacity(0.85))
                        .multilineTextAlignment(.center).lineLimit(3)
                    if !video.running {
                        HStack(spacing: 10) {
                            if video.note.contains("口令"), let fixPair {
                                Button("改口令") { Haptics.tap(); fixPair() }
                                    .buttonStyle(.bordered).tint(.white).controlSize(.small)
                            }
                            Button("重新连接") { Haptics.tap(); LiveHub.shared.restart(device, sound: sound) }
                                .buttonStyle(.borderedProminent).controlSize(.small)
                        }
                    }
                }
                .padding(20)
            }
        }
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
        .overlay(alignment: .topLeading) {
            if frame != nil {
                // 「● 实时 00:12」一个红色胶囊（时长也放在里面，不会和画面上的时间水印叠在一起）
                TimelineView(.periodic(from: startedAt, by: 1)) { ctx in
                    let t = max(0, Int(ctx.date.timeIntervalSince(startedAt)))
                    HStack(spacing: 4) {
                        Image(systemName: "circle.fill").font(.system(size: 6)).symbolEffect(.pulse)
                        Text("实时")
                        Text(String(format: "%02d:%02d", t / 60, t % 60)).monospacedDigit()
                    }
                    .font(.caption2.weight(.bold)).foregroundStyle(.white)
                    .lineLimit(1).fixedSize()
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Color(uiColor: .systemRed), in: Capsule())
                }
                .fixedSize()
                .padding(10)
            }
        }
        .overlay(alignment: .bottom) {
            HStack(spacing: 10) {
                if sound {
                    GlassCircleButton(symbol: video.muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                                      label: video.muted ? "打开声音" : "静音") { video.muted.toggle() }
                } else {
                    GlassCircleButton(symbol: "speaker.slash", label: "开声音") {
                        sound = true; LiveHub.shared.setSound(device, true)
                    }
                }
                GlassCircleButton(symbol: saved ? "checkmark" : "camera.viewfinder", label: "截图存相册") { capture() }
                Spacer()
                GlassCircleButton(symbol: "arrow.up.left.and.arrow.down.right", label: "全屏") { fullscreen() }
            }
            .padding(10)
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { fullscreen() }
        .onChange(of: video.running) { if video.running { startedAt = Date() } }
    }

    private func capture() {
        guard let img = frame else { return }
        Haptics.success()
        if !Demo.on {
            UIImageWriteToSavedPhotosAlbum(img, nil, nil, nil)
            devices.setSnapshot(img, for: device.name)
            EventStore.shared.add(target: device.name, action: "video", text: "实时画面截图（已存到相册）", outcome: .ok, image: img)
        }
        withAnimation { saved = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { withAnimation { saved = false } }
    }
}

// MARK: 门铃设置用到的小件

/// 侦测区域的一个框：画面的 0～1（发给桥接时换成 0～100 的百分比，左上角 0,0）
struct Zone: Equatable, Identifiable {
    var rect: CGRect
    var id: String { "\(rect.minX),\(rect.minY),\(rect.maxX),\(rect.maxY)" }

    init(rect: CGRect) { self.rect = rect }

    init?(json o: [String: Any]) {
        func v(_ k: String) -> Double? { (o[k] as? NSNumber)?.doubleValue }
        guard let x1 = v("x1"), let y1 = v("y1"), let x2 = v("x2"), let y2 = v("y2") else { return nil }
        rect = CGRect(x: min(x1, x2) / 100, y: min(y1, y2) / 100, width: abs(x2 - x1) / 100, height: abs(y2 - y1) / 100)
    }

    var json: [String: Int] {
        func p(_ x: CGFloat) -> Int { Int((min(max(x, 0), 1) * 100).rounded()) }
        return ["x1": p(rect.minX), "y1": p(rect.minY), "x2": p(rect.maxX), "y2": p(rect.maxY)]
    }
}

/// 0–100 的滑块：拖的时候只改自己，松手才发
struct BellSlider: View {
    let title: String
    let symbol: String
    let value: Double?
    let busy: Bool
    var range: ClosedRange<Double> = 0...100
    var unit = ""
    var fallback = 50.0   // 读不到现在的值时滑块停在哪
    let send: (Double) async -> Void
    @State private var draft: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(title, systemImage: symbol)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Text((draft ?? value).map { "\(Int($0))\(unit)" } ?? "未知").monospacedDigit().foregroundStyle(Theme.muted)
            }
            Slider(value: Binding(get: { draft ?? value ?? fallback }, set: { draft = $0 }), in: range, step: 5) { editing in
                guard !editing, let v = draft else { return }
                Haptics.tap()
                Task {
                    await send(v)
                    draft = nil   // 回 ok 了外面的值已经改了；没 ok 就回到原来的值
                }
            }
            .disabled(busy)
        }
        .padding(.vertical, 4)
    }
}

/// 侦测区域：在当前画面上拖框（最多 3 个），点框角上的 × 删掉；一个框都没有 = 整个画面
struct ZoneEditor: View {
    let device: Device
    @State var zones: [Zone]
    let save: ([Zone]) async -> Void
    @EnvironmentObject var devices: DeviceStore
    @Environment(\.dismiss) private var dismiss
    @State private var drawing: CGRect?
    @State private var saving = false
    private static let maxZones = 3

    init(device: Device, zones: [Zone], save: @escaping ([Zone]) async -> Void) {
        self.device = device
        _zones = State(initialValue: zones)
        self.save = save
    }

    private var picture: UIImage? {
        let v = LiveHub.shared.video(device.name)
        return v.frame ?? v.lastFrame ?? devices.snapshots[device.name]
    }

    var body: some View {
        List {
            Section {
                canvas
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.black)
            } footer: {
                Text(zones.isEmpty
                     ? "现在是整个画面都侦测。在画面上拖一下画一个框，最多 \(Self.maxZones) 个。"
                     : "只侦测框里的地方。再拖一下可以加框（最多 \(Self.maxZones) 个），点框角上的 × 删掉。")
            }
            Section {
                Button(role: .destructive) { Haptics.tap(); zones = [] } label: {
                    Label("清空（整个画面都侦测）", systemImage: "trash")
                }
                .disabled(zones.isEmpty)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("侦测区域")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if saving { ProgressView() } else {
                    Button("保存") {
                        Haptics.tap()
                        saving = true
                        Task { await save(zones); saving = false; dismiss() }
                    }
                }
            }
        }
    }

    private var canvas: some View {
        GeometryReader { g in
            let size = g.size
            ZStack(alignment: .topLeading) {
                Color.black
                if let img = picture {
                    Image(uiImage: img).resizable().scaledToFill().frame(width: size.width, height: size.height).clipped()
                } else {
                    Text("还没有画面截图：先在设备页看一会儿实时画面").font(.footnote)
                        .foregroundStyle(.white.opacity(0.8)).frame(width: size.width, height: size.height)
                }
                ForEach(Array(zones.enumerated()), id: \.offset) { i, z in
                    box(z.rect, size, index: i)
                }
                if let r = drawing { box(r, size, index: nil) }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 4)
                    .onChanged { v in
                        guard zones.count < Self.maxZones else { return }
                        drawing = Self.rect(v.startLocation, v.location, size)
                    }
                    .onEnded { v in
                        defer { drawing = nil }
                        guard zones.count < Self.maxZones else { return }
                        let r = Self.rect(v.startLocation, v.location, size)
                        guard r.width > 0.03, r.height > 0.03 else { return }
                        Haptics.tap()
                        zones.append(Zone(rect: r))
                    }
            )
        }
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
    }

    private func box(_ r: CGRect, _ size: CGSize, index: Int?) -> some View {
        let frame = CGRect(x: r.minX * size.width, y: r.minY * size.height,
                           width: r.width * size.width, height: r.height * size.height)
        return ZStack(alignment: .topTrailing) {
            Rectangle().fill(Color.yellow.opacity(0.18))
            Rectangle().stroke(Color.yellow, style: StrokeStyle(lineWidth: 2, dash: index == nil ? [6, 4] : []))
            if let i = index {
                Button { Haptics.tap(); zones.remove(at: i) } label: {
                    Image(systemName: "xmark.circle.fill").font(.title3)
                        .symbolRenderingMode(.palette).foregroundStyle(.black, .yellow)
                        .padding(2)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("删掉第 \(i + 1) 个框")
            }
        }
        .frame(width: frame.width, height: frame.height)
        .offset(x: frame.minX, y: frame.minY)
    }

    private static func rect(_ a: CGPoint, _ b: CGPoint, _ size: CGSize) -> CGRect {
        func cx(_ x: CGFloat) -> CGFloat { min(max(x / size.width, 0), 1) }
        func cy(_ y: CGFloat) -> CGFloat { min(max(y / size.height, 0), 1) }
        let x1 = cx(a.x), x2 = cx(b.x), y1 = cy(a.y), y2 = cy(b.y)
        return CGRect(x: min(x1, x2), y: min(y1, y2), width: abs(x2 - x1), height: abs(y2 - y1))
    }
}

// MARK: 门口记录（前门门铃：有人来 / 按门铃时家里电脑截的图）

/// 和手机监控的录像列表同一个格式（events / event_get / event_delete）。
/// 有录像的（video: true，有人来时电脑录的 20 秒）点开就放：传好云盘的从云盘放，还没传完的问家里电脑要；
/// 只有截图的（video: false）点开看大图。
struct DoorEventsView: View {
    let device: Device
    @StateObject private var m = RemoteMonitor()
    @State private var showing: MonitorEvent?
    @State private var playing: URL?
    @State private var playingEvent: MonitorEvent?

    var body: some View {
        List {
            Section {
                if m.events.isEmpty {
                    Text(m.loaded ? "还没有记录" : (m.busy ? "正在问家里电脑…" : (m.note.isEmpty ? "下拉刷新" : m.note)))
                        .foregroundStyle(Theme.muted)
                }
                ForEach(m.events) { e in
                    Button { tap(e) } label: { row(e) }
                        .buttonStyle(.plain)
                        .swipeActions {
                            Button(role: .destructive) { Task { await m.delete(e) } } label: { Label("删", systemImage: "trash") }
                        }
                }
                if !m.opening.isEmpty {
                    Text(m.note.isEmpty ? "打开中…" : m.note).font(.footnote).foregroundStyle(Theme.orangeText)
                }
                if m.moreEvents {
                    Button("更早的…") { Task { await m.loadEvents(more: true) } }
                }
            } footer: {
                Text(!m.note.isEmpty && !m.events.isEmpty && m.opening.isEmpty ? m.note
                     : "门铃感应到有人、有人按门铃时，家里电脑截一张图、录一段 20 秒的视频记在这里，并用 ntfy 推到手机。录像先存在家里电脑，传好云盘后从云盘放。左滑删除。")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("门口记录")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await m.loadEvents() }
        .task {
            m.use(device.name)
            await m.loadEvents()
            if m.note.isEmpty || !m.events.isEmpty { m.markLoaded() }
        }
        .sheet(item: $showing) { e in DoorEventDetail(event: e) }
        .sheet(item: Binding(get: { playing.map { PlayItem(url: $0) } }, set: { playing = $0?.url })) { item in
            MonitorPlayer(url: item.url, fallback: {
                // 中转放不了：改从云盘整段下（还没传完的问家里电脑要）
                guard let e = playingEvent else { return nil }
                return await m.fetch(e, viaRelay: false)
            })
        }
    }

    /// 有录像就放，没有就看截图
    private func tap(_ e: MonitorEvent) {
        Haptics.tap()
        guard e.hasMedia else { showing = e; return }
        guard m.opening.isEmpty else { return }
        Task {
            if let u = await m.open(e) { playingEvent = e; playing = u }
        }
    }

    private func row(_ e: MonitorEvent) -> some View {
        HStack(spacing: 12) {
            Group {
                if let t = e.thumb {
                    Image(uiImage: t).resizable().scaledToFill()
                } else {
                    Color.black.opacity(0.3).overlay { Image(systemName: "photo").foregroundStyle(Theme.muted) }
                }
            }
            .frame(width: 80, height: 45).clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay {
                if e.video {
                    Image(systemName: m.opening == e.name ? "hourglass" : "play.circle.fill")
                        .font(.title3).foregroundStyle(.white).shadow(radius: 2)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(Self.time.string(from: e.at)).foregroundStyle(Theme.text)
                Text(e.labels.isEmpty ? "门口有动静" : e.labels).font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.orangeText)
                if e.video && e.uploaded.isEmpty {
                    Text("录像还在家里电脑上，没传完云盘").font(.caption2).foregroundStyle(Theme.muted)
                }
            }
            Spacer()
        }
        .contentShape(Rectangle())
    }

    static let time: DateFormatter = { let f = DateFormatter(); f.dateFormat = "M月d日 HH:mm:ss"; return f }()
}

private struct DoorEventDetail: View {
    let event: MonitorEvent
    @Environment(\.dismiss) private var dismiss
    @State private var saved = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                if let t = event.thumb {
                    Image(uiImage: t).resizable().scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                } else {
                    ContentUnavailableView("没有截图", systemImage: "photo")
                }
                Text(event.labels.isEmpty ? "门口有动静" : event.labels).font(.headline)
                Text(DoorEventsView.time.string(from: event.at)).foregroundStyle(Theme.muted)
                Spacer()
            }
            .padding()
            .navigationTitle("门口记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
                if let t = event.thumb {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            UIImageWriteToSavedPhotosAlbum(t, nil, nil, nil)
                            Haptics.success(); saved = true
                        } label: { Label(saved ? "已存" : "存相册", systemImage: saved ? "checkmark" : "square.and.arrow.down") }
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
