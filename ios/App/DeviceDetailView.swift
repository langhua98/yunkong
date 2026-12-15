import SwiftUI

// 一台设备：上面是上次画面（点开看实时画面），下面一行状态（在线、电量、上次回应），
// 再下面是控制按钮（照控制中心），然后是移动侦测、云台这些功能，最后是这台最近的记录。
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
                Section { hero(d, st) }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.black)
            }
            Section { stats(d, st) }
            Section {
                controls(d, st)
                    .listRowInsets(EdgeInsets(top: 16, leading: 8, bottom: 12, trailing: 8))
            } header: {
                Text("控制")
            } footer: {
                if d.kind == .camera {
                    Text("监控通过家里电脑上的桥接程序控制。夜视红外没人看 60 秒会自动关，省电。")
                }
            }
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
        .fullScreenCover(isPresented: $live) { LiveView(device: d) }
        .sheet(isPresented: $editing) { DeviceEditor(editing: d) }
        .sheet(isPresented: $gimbal) { GimbalView(device: d) }
        .sheet(item: $selected) { e in EventDetailView(event: e) }
        .confirmationDialog("从控制台删掉「\(d.title)」？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除", role: .destructive) { devices.remove(d.name); dismiss() }
        } message: {
            Text("只是从这个 App 里删掉，那台设备上什么都不会变。")
        }
        .onAppear {
            if Demo.screen == "live" && !Demo.livePresented { Demo.livePresented = true; live = true }
        }
    }

    // MARK: 上次画面（点开看实时）

    private func hero(_ d: Device, _ st: DeviceStatus?) -> some View {
        Button {
            Haptics.medium(); live = true
        } label: {
            DeviceThumbnail(image: devices.snapshots[d.name], kind: d.kind, aspect: 16.0 / 10.0)
                .overlay {
                    LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .center, endPoint: .bottom)
                }
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(st?.snapshotAt.map { "上次画面 · \(Format.ago($0))" } ?? "还没有画面")
                            .font(.caption.weight(.semibold))
                        Text("点一下看实时画面").font(.caption2).opacity(0.8)
                    }
                    .foregroundStyle(.white)
                    .padding(14)
                }
                .overlay(alignment: .bottomTrailing) {
                    Label("实时", systemImage: "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(Theme.accent, in: Capsule())
                        .padding(12)
                }
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("看实时画面")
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
            ForEach(d.kind.actions, id: \.self) { a in tile(a, d, st) }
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
            button(ControlTile(title: d.kind == .camera ? "夜视" : "手电",
                               symbol: d.kind == .camera ? "moon.stars.fill" : (on ? "flashlight.on.fill" : "flashlight.off.fill"),
                               on: on, onColor: d.kind == .camera ? Theme.night : Theme.torch, busy: pending("torch", n))) {
                if await control.send("torch", to: n, on: !on) { devices.setTorch(!on, for: n) }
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
        if d.kind.hasMotion || d.kind.hasGimbal || d.kind == .android {
            Section {
                if d.kind.hasMotion {
                    NavigationLink { RemoteMonitorView(target: d.name) } label: {
                        feature("移动侦测", "有动静就录，录像和提醒", "figure.walk.motion", Color(uiColor: .systemOrange))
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

// MARK: 云台（夹着 iPhone 的大疆 OM）

struct GimbalView: View {
    let device: Device
    @ObservedObject private var control = RemoteControl.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 28) {
                ZStack {
                    Circle().fill(Theme.card)
                    Circle().stroke(Theme.fill, lineWidth: 1)
                    pad("chevron.up", "抬头 15°", ["action": "turn", "pitch": 15]).offset(y: -88)
                    pad("chevron.down", "低头 15°", ["action": "turn", "pitch": -15]).offset(y: 88)
                    pad("chevron.left", "左转 30°", ["action": "turn", "yaw": -30]).offset(x: -88)
                    pad("chevron.right", "右转 30°", ["action": "turn", "yaw": 30]).offset(x: 88)
                    Button { send(["action": "center"]) } label: {
                        Text("回中").font(.headline).foregroundStyle(.white)
                            .frame(width: 84, height: 84)
                            .background(Theme.accent, in: Circle())
                    }
                    .buttonStyle(PressStyle())
                }
                .frame(width: 260, height: 260)

                HStack(spacing: 12) {
                    Button { send(["action": "connect"], wait: 30) } label: { Label("连接", systemImage: "link").frame(maxWidth: .infinity) }
                    Button { send(["action": "status"]) } label: { Label("状态", systemImage: "info.circle").frame(maxWidth: .infinity) }
                    Button(role: .destructive) { send(["action": "stop"]) } label: { Label("停", systemImage: "stop.fill").frame(maxWidth: .infinity) }
                }
                .buttonStyle(.bordered).controlSize(.large)

                if control.isPending("gimbal", on: device.name) {
                    HStack(spacing: 8) { ProgressView(); Text("在转，闭环转动要几秒").foregroundStyle(Theme.muted) }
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
        Button { send(args) } label: {
            Image(systemName: symbol).font(.system(size: 24, weight: .bold))
                .foregroundStyle(Theme.accent)
                .frame(width: 60, height: 60).contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(label)
    }

    private func send(_ args: [String: Any], wait: TimeInterval = 40) {
        Haptics.tap()
        Task { await control.send("gimbal", to: device.name, wait: wait, extra: args) }
    }
}
