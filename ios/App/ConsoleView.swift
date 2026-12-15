import SwiftUI

// 控制台（第一个标签）：上面一排状态（几台在线、电量低、正在执行），下面每台设备一张卡片。
// 下拉 = 给每台发「设备信息」，回执回来卡片就更新（被控端没有心跳，只能问一下）。
struct ConsoleView: View {
    let goSettings: () -> Void
    @EnvironmentObject var store: Store
    @EnvironmentObject var devices: DeviceStore
    @ObservedObject private var control = RemoteControl.shared
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var adding = false
    @State private var removing: Device?

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: typeSize.isAccessibilitySize ? 1 : 2)
    }

    var body: some View {
        ScrollView {
            if !store.ready && !Demo.on {
                notConnected
            } else if devices.devices.isEmpty {
                empty
            } else {
                VStack(alignment: .leading, spacing: 20) {
                    summary
                    VStack(alignment: .leading, spacing: 10) {
                        Text("设备").font(.title3.weight(.semibold))
                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(devices.devices) { d in
                                NavigationLink(value: Route.device(d.name)) { DeviceCard(device: d) }
                                    .buttonStyle(PressStyle())
                                    .contextMenu { menu(d) }
                            }
                        }
                    }
                    if !control.pending.isEmpty { running }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
        }
        .background(Theme.bg)
        .navigationTitle("控制台")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { Haptics.tap(); adding = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("添加设备")
            }
        }
        .refreshable {
            await devices.discover()
            devices.refreshAll()
            LiveHub.shared.retryFailed()
            try? await Task.sleep(nanoseconds: 700_000_000)
        }
        .sheet(isPresented: $adding) { DeviceEditor(editing: nil) }
        .confirmationDialog("从控制台删掉「\(removing?.title ?? "")」？", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let r = removing { devices.remove(r.name) }
                removing = nil
            }
        } message: {
            Text("只是从这个 App 里删掉，那台设备上什么都不会变。")
        }
        .onAppear { if Demo.screen == "add" { adding = true } }
        // 一打开就去云盘找已经在用的设备（安卓、家里电脑的监控），不用再绑定一次
        .task(id: store.cloudToken) { await devices.discover() }
    }

    // MARK: 顶上一排状态

    private var summary: some View {
        let all = devices.devices
        let online = all.filter { devices.presence($0.name).isOnline }.count
        let low = all.filter { devices.status[$0.name]?.lowBattery == true }.count
        let silent = all.filter { devices.presence($0.name) == .noAnswer }.count
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip("\(online)/\(all.count) 在线", "dot.radiowaves.left.and.right", online > 0 ? Theme.online : Theme.muted)
                if silent > 0 { chip("\(silent) 台没回应", "exclamationmark.triangle.fill", Theme.warning) }
                if low > 0 { chip("\(low) 台电量低", "battery.25percent", Theme.danger) }
                if !control.pending.isEmpty { chip("\(control.pending.count) 条在执行", "hourglass", Theme.accent) }
            }
            .padding(.vertical, 2)
        }
        .scrollClipDisabled()
    }

    private func chip(_ text: String, _ symbol: String, _ color: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).foregroundStyle(color)
            Text(text).foregroundStyle(Theme.text)
        }
        .font(.subheadline.weight(.semibold))
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(Theme.card, in: Capsule())
    }

    // MARK: 正在执行

    private var running: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("正在执行").font(.title3.weight(.semibold))
            VStack(spacing: 0) {
                ForEach(Array(control.pending.enumerated()), id: \.element.id) { i, p in
                    PendingRow(command: p, deviceTitle: devices.device(p.target)?.title ?? p.target)
                        .padding(.horizontal, 16).padding(.vertical, 12)
                    if i < control.pending.count - 1 { Divider().padding(.leading, 16) }
                }
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        }
    }

    // MARK: 长按菜单

    @ViewBuilder private func menu(_ d: Device) -> some View {
        if d.kind.hasVideo {
            NavigationLink(value: Route.device(d.name)) { Label("打开", systemImage: "rectangle.on.rectangle") }
        }
        Button { Task { await control.send("info", to: d.name, wait: 25) } } label: {
            Label("检查状态", systemImage: "arrow.clockwise")
        }
        if d.kind.actions.contains("photo") {
            Button { Task { await control.send("photo", to: d.name, lens: "back") } } label: {
                Label("拍照", systemImage: "camera")
            }
        }
        Divider()
        Button(role: .destructive) { removing = d } label: { Label("从控制台删除", systemImage: "trash") }
    }

    // MARK: 空的时候

    private var notConnected: some View {
        ContentUnavailableView {
            Label("先连上小橘云盘", systemImage: "icloud.slash")
        } description: {
            Text("填云盘地址和 xa_ 令牌（要有上传权限），就能控制法莉娅、Vania 和家里的监控。")
        } actions: {
            Button("去设置") { goSettings() }.buttonStyle(.borderedProminent)
        }
        .padding(.top, 80)
    }

    private var empty: some View {
        ContentUnavailableView {
            Label("还没有设备", systemImage: "square.grid.2x2")
        } description: {
            Text("添加要控制的设备：法莉娅（安卓）是 A～D，家里电脑接的监控叫「监控」。")
        } actions: {
            Button("添加设备") { adding = true }.buttonStyle(.borderedProminent)
        }
        .padding(.top, 80)
    }
}

// MARK: 设备卡片：上面是实时小画面（看不了时是上次画面），下面是名字

struct DeviceCard: View {
    let device: Device

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LiveTile(device: device, video: LiveHub.shared.video(device.name))
            VStack(alignment: .leading, spacing: 2) {
                Text(device.title).font(.headline).foregroundStyle(Theme.text).lineLimit(1)
                // 副标题：类型 · 设备名（设备名和标题、类型重复时只写类型，免得出现「监控 · 监控」）
                Text(device.title == device.name || device.name == device.kind.short
                     ? device.kind.short : "\(device.kind.short) · \(device.name)")
                    .font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityHint("打开这台设备")
    }
}

/// 小画面：控制台在屏幕上时自动开一路低清晰度的实时画面（设置里可以改成只在 Wi-Fi 下播，或者不播）。
/// 电量低、没插电的设备不自动播，省它的电；点进去再看。
struct LiveTile: View {
    let device: Device
    @ObservedObject var video: RemoteVideo
    @EnvironmentObject var devices: DeviceStore
    @ObservedObject private var control = RemoteControl.shared
    @ObservedObject private var net = Net.shared
    @AppStorage("tilePreview") private var mode = "always"
    @State private var holding = false

    private var lowBattery: Bool { devices.status[device.name]?.lowBattery == true }

    private var allowed: Bool {
        guard device.kind.hasVideo, !lowBattery, mode != "off" else { return false }
        return mode != "wifi" || net.onWiFi
    }

    private var liveFrame: UIImage? {
        if Demo.on { return Demo.tileLive.contains(device.name) ? Demo.liveFrame(device) : nil }
        return video.running ? video.frame : nil
    }

    var body: some View {
        let st = devices.status[device.name]
        let live = liveFrame != nil
        DeviceThumbnail(image: liveFrame ?? devices.snapshots[device.name], kind: device.kind)
            .overlay {
                if holding && video.running && video.frame == nil {
                    ProgressView().tint(.white)
                        .padding(10).background(.black.opacity(0.35), in: Circle())
                }
            }
            .overlay(alignment: .top) {
                HStack {
                    MediaPill {
                        StatusLabel(presence: live ? .online : devices.presence(device.name),
                                    checking: control.isPending("info", on: device.name))
                    }
                    Spacer()
                    if let b = st?.battery {
                        MediaPill { BatteryLabel(percent: b, charging: st?.charging).foregroundStyle(.white) }
                    }
                }
                .padding(8)
            }
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: 6) {
                    if live {
                        HStack(spacing: 4) {
                            Image(systemName: "circle.fill").font(.system(size: 6)).symbolEffect(.pulse)
                            Text("实时")
                        }
                        .font(.caption2.weight(.bold)).foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 4)
                        .background(Color(uiColor: .systemRed), in: Capsule())
                    } else if device.kind.hasVideo && lowBattery {
                        MediaPill { Label("电量低，点开再看", systemImage: "battery.25percent").font(.caption2.weight(.semibold)) }
                    } else if let at = st?.snapshotAt {
                        MediaPill { Text(Format.ago(at)).font(.caption2.weight(.semibold)) }
                    }
                    if st?.torch == true {
                        MediaPill {
                            Image(systemName: device.kind == .camera ? "moon.stars.fill" : "flashlight.on.fill")
                                .font(.caption2.weight(.semibold))
                                .accessibilityLabel(device.kind == .camera ? "夜视开着" : "手电开着")
                        }
                    }
                }
                .padding(8)
            }
            .onAppear { sync() }
            .onDisappear {
                if holding { LiveHub.shared.release(device, .tile); holding = false }
            }
            .onChange(of: allowed) { sync() }
    }

    private func sync() {
        if allowed && !holding {
            holding = true
            LiveHub.shared.acquire(device, .tile)
        } else if !allowed && holding {
            holding = false
            LiveHub.shared.release(device, .tile)
        }
    }
}

// MARK: 正在执行的一行

struct PendingRow: View {
    let command: RemoteControl.PendingCommand
    let deviceTitle: String
    @ObservedObject private var control = RemoteControl.shared

    var body: some View {
        HStack(spacing: 12) {
            ProgressView()
            VStack(alignment: .leading, spacing: 2) {
                Text("\(RemoteControl.label(command.action)) · \(deviceTitle)").font(.subheadline.weight(.semibold))
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    Text("\(command.received ? "对方在做" : "等对方收到") · \(Int(ctx.date.timeIntervalSince(command.started))) 秒")
                        .font(.caption).foregroundStyle(Theme.muted).monospacedDigit()
                }
            }
            Spacer()
            Button("取消", role: .destructive) { Haptics.tap(); Task { await control.cancel(command) } }
                .buttonStyle(.bordered).controlSize(.small)
        }
    }
}
