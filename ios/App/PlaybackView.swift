import AVKit
import SwiftUI
import UIKit

// 录像回放（像监控 App 的回放页）：上面是播放器（系统播放器，自带进度条和全屏按钮，转手机就横屏），
// 下面按天列出录像：小图、几点几分、多长、认出了什么（人、猫…）。点一段就在上面放。
// 录像来源：安卓（法莉娅）移动侦测录的，用 events / event_get 指令取；监控等家里电脑的桥接支持了同样的指令就能看。
struct PlaybackView: View {
    let name: String
    @EnvironmentObject var devices: DeviceStore
    @StateObject private var m = RemoteMonitor()
    @State private var selected: MonitorEvent?
    @State private var player: AVPlayer?
    @State private var failed = ""
    @State private var confirmDelete: MonitorEvent?
    @Environment(\.verticalSizeClass) private var vsc

    private var device: Device? { devices.device(name) }

    private struct Day: Identifiable {
        let title: String
        var items: [MonitorEvent]
        var id: String { title }
    }

    private var days: [Day] {
        var out: [Day] = []
        for e in m.events {
            let t = Format.dayTitle(e.at)
            if out.last?.title == t { out[out.count - 1].items.append(e) } else { out.append(Day(title: t, items: [e])) }
        }
        return out
    }

    var body: some View {
        // 手机横过来：只剩画面，铺满屏幕（像全屏看）
        let wide = vsc == .compact
        VStack(spacing: 0) {
            stage(wide)
            if !wide { list }
        }
        .background(wide ? Color.black : Theme.bg)
        .toolbar(wide ? .hidden : .visible, for: .navigationBar)
        .toolbar(wide ? .hidden : .visible, for: .tabBar)
        .statusBarHidden(wide)
        .navigationTitle("回放 · \(device?.title ?? name)")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            m.use(name)
            if Demo.on {
                m.demo(Demo.recordings)
                selected = Demo.recordings.first
            } else if !m.loaded {
                await m.loadEvents()
            }
        }
        .onAppear { Orientation.set(.allButUpsideDown) }
        .onDisappear {
            player?.pause()
            Orientation.set(.portrait, rotate: .portrait)
        }
        .confirmationDialog("删掉这段录像？", isPresented: Binding(get: { confirmDelete != nil },
                                                             set: { if !$0 { confirmDelete = nil } }),
                            titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let e = confirmDelete { Task { await m.delete(e) } }
                confirmDelete = nil
            }
        } message: {
            Text("那台设备上的这段录像会被删掉。")
        }
    }

    private var list: some View {
            List {
                if m.events.isEmpty {
                    Section {
                        if m.inflight > 0 && !m.loaded {
                            HStack(spacing: 10) { ProgressView(); Text("问对方要录像列表…").foregroundStyle(Theme.muted) }
                        } else {
                            ContentUnavailableView {
                                Label("还没有录像", systemImage: "film.stack")
                            } description: {
                                Text(emptyText)
                            }
                        }
                    }
                }
                ForEach(days) { day in
                    Section(day.title) {
                        ForEach(day.items) { e in
                            Button { Task { await play(e) } } label: { row(e) }
                                .buttonStyle(.plain)
                                .listRowBackground(selected?.id == e.id ? Theme.accent.opacity(0.12) : Theme.card)
                                .swipeActions {
                                    Button(role: .destructive) { confirmDelete = e } label: { Label("删除", systemImage: "trash") }
                                }
                        }
                    }
                }
                if m.moreEvents {
                    Section {
                        Button {
                            Task { await m.loadEvents(more: true) }
                        } label: {
                            HStack { Text("更早的录像"); Spacer(); if m.inflight > 0 { ProgressView() } }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .refreshable { await m.loadEvents() }
    }

    // MARK: 播放器

    @ViewBuilder private func stage(_ wide: Bool) -> some View {
        if wide { stageCore.ignoresSafeArea() } else { stageCore.aspectRatio(16.0 / 9.0, contentMode: .fit) }
    }

    private var stageCore: some View {
        ZStack {
            Color.black
            if let player {
                PlayerController(player: player)
            } else if let e = selected {
                if let t = e.thumb { Image(uiImage: t).resizable().scaledToFit() }
                VStack(spacing: 10) {
                    if m.opening == e.name {
                        ProgressView().tint(.white)
                        Text(m.note.isEmpty ? "取录像…" : m.note).font(.footnote).foregroundStyle(.white.opacity(0.9))
                    } else if !failed.isEmpty {
                        Text(failed).font(.footnote).foregroundStyle(.white).multilineTextAlignment(.center)
                    } else {
                        Image(systemName: "play.circle.fill").font(.system(size: 54))
                            .symbolRenderingMode(.hierarchical).foregroundStyle(.white)
                    }
                }
                .padding(16)
                .background(m.opening == e.name || !failed.isEmpty ? Color.black.opacity(0.45) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .onTapGesture { Task { await play(e) } }
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "film").font(.title).foregroundStyle(.white.opacity(0.6))
                    Text("选一段录像").font(.footnote).foregroundStyle(.white.opacity(0.7))
                }
            }
        }
    }

    // MARK: 一段录像

    private func row(_ e: MonitorEvent) -> some View {
        HStack(spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                Group {
                    if let t = e.thumb {
                        Image(uiImage: t).resizable().scaledToFill()
                    } else {
                        ZStack {
                            Theme.fill
                            Image(systemName: e.sound ? "waveform" : "film").foregroundStyle(Theme.muted)
                        }
                    }
                }
                .frame(width: 104, height: 58)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                Text(duration(e.dur))
                    .font(.caption2.weight(.semibold).monospacedDigit()).foregroundStyle(.white)
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .padding(4)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(Format.timeSec.string(from: e.at)).font(.subheadline.weight(.semibold)).monospacedDigit()
                    if e.sound { Image(systemName: "waveform").font(.caption).foregroundStyle(Theme.muted) }
                    if !e.uploaded.isEmpty {
                        Image(systemName: "icloud.fill").font(.caption).foregroundStyle(Theme.muted)
                            .accessibilityLabel("已备份到云盘")
                    }
                }
                Text(e.labels.isEmpty ? (e.sound ? "有声音" : "有动静 \(e.motions) 次") : e.labels)
                    .font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
            }
            Spacer(minLength: 0)
            if m.opening == e.name { ProgressView() }
            else if selected?.id == e.id && player != nil {
                Image(systemName: "speaker.wave.2.fill").font(.caption).foregroundStyle(Theme.accent)
            }
        }
        .contentShape(Rectangle())
    }

    private func duration(_ ms: Int) -> String {
        let s = max(1, ms / 1000)
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    private var emptyText: String {
        if !m.note.isEmpty { return m.note }
        if device?.kind == .camera { return "监控没有存储卡，回放要家里电脑帮它录像。" }
        return "打开移动侦测，有动静就会录，录好的都在这里。"
    }

    // MARK: 放

    @MainActor private func play(_ e: MonitorEvent) async {
        Haptics.tap()
        selected = e
        failed = ""
        player?.pause()
        player = nil
        guard !Demo.on else { return }
        guard e.hasMedia else { failed = "这段只有截图，没有录像"; return }
        guard let url = await m.open(e) else { failed = m.note.isEmpty ? "打不开这段" : m.note; return }
        guard selected?.id == e.id else { return }   // 等的时候又点了别的
        let p = AVPlayer(url: url)
        player = p
        p.play()
    }
}

/// 系统播放器（进度条、暂停、全屏、画中画都是系统的）
struct PlayerController: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = player
        vc.allowsPictureInPicturePlayback = true
        vc.entersFullScreenWhenPlaybackBegins = false
        vc.exitsFullScreenWhenPlaybackEnds = true
        return vc
    }

    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {
        if vc.player !== player { vc.player = player }
    }
}
