import AVKit
import SwiftUI
import UIKit

// 录像回放（像监控 App 的回放页）：上面是播放器（系统播放器，自带进度条和全屏按钮，转手机就横屏），
// 下面按天列出录像：小图、几点几分、多长、认出了什么（人、猫…）。点一段就在上面放。
// 录像来源：安卓（法莉娅）移动侦测录的，用 events / event_get 指令取；监控是家里电脑的桥接录的（同样的指令）。
// 监控多一个「全天」：24 小时时间轴，点哪儿从哪儿放，一段放完接下一段；右上角齿轮是录像设置（CameraRecording.swift）。
struct PlaybackView: View {
    let name: String
    @EnvironmentObject var devices: DeviceStore
    @StateObject private var m = RemoteMonitor()
    @State private var selected: MonitorEvent?
    @State private var player: AVPlayer?
    @State private var failed = ""
    @State private var confirmDelete: MonitorEvent?
    @Environment(\.verticalSizeClass) private var vsc
    // 监控：「有动静」0 /「全天」1
    @State private var tab = 0
    @State private var rec = RecDay()
    @State private var recLoading = false
    @State private var segPlaying: RecPiece?
    @State private var playhead: Date?
    @State private var timeObs: Any?
    @State private var endObs: NSObjectProtocol?
    @State private var showSettings = false

    private var device: Device? { devices.device(name) }
    private var isCamera: Bool { device?.kind == .camera }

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
            if !wide {
                if isCamera {
                    Picker("看哪种", selection: $tab) {
                        Text("有动静").tag(0)
                        Text("全天").tag(1)
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(Theme.bg)
                }
                if isCamera && tab == 1 { timelinePane } else { list }
            }
        }
        .onChange(of: tab) {
            if tab == 1 && rec.day.isEmpty { Task { await loadDay(RecDay.today) } }
        }
        .toolbar {
            if isCamera && !wide {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("录像设置")
                }
            }
        }
        .sheet(isPresented: $showSettings) { RecordingSettingsView(m: m, bell: CamSettings.isBell(name)) }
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
                if Demo.screen == "timeline" {
                    tab = 1
                    rec = Demo.timeline
                    selected = nil
                    segPlaying = Demo.timeline.segments.dropLast(3).last
                    playhead = segPlaying?.at.addingTimeInterval(200)
                }
                if Demo.screen == "recset" { showSettings = true }
            } else if !m.loaded {
                await m.loadEvents()
            }
        }
        .onAppear { Orientation.set(.allButUpsideDown) }
        .onDisappear {
            stopPlayer()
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
            Text(isCamera ? "会挪进小橘云盘的回收站，30 天内能找回来。" : "那台设备上的这段录像会被删掉。")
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
            } else if let sp = segPlaying {
                VStack(spacing: 10) {
                    if failed.isEmpty {
                        if Demo.on {
                            Image(uiImage: Demo.cameraScene).resizable().scaledToFit()
                        } else {
                            ProgressView().tint(.white)
                            Text("取 \(Format.timeSec.string(from: playhead ?? sp.at)) 的录像…")
                                .font(.footnote).foregroundStyle(.white.opacity(0.9))
                        }
                    } else {
                        Text(failed).font(.footnote).foregroundStyle(.white).multilineTextAlignment(.center)
                    }
                }
                .padding(16)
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
        if device?.kind == .camera { return "家里电脑还没录到有动静的片段。想看任意时间点，切到「全天」；右上角齿轮是录像设置。" }
        return "打开移动侦测，有动静就会录，录好的都在这里。"
    }

    // MARK: 放

    @MainActor private func play(_ e: MonitorEvent) async {
        Haptics.tap()
        stopPlayer()
        segPlaying = nil
        playhead = nil
        selected = e
        failed = ""
        guard !Demo.on else { return }
        guard e.hasMedia else { failed = "这段只有截图，没有录像"; return }
        guard let url = await m.open(e) else { failed = m.note.isEmpty ? "打不开这段" : m.note; return }
        guard selected?.id == e.id else { return }   // 等的时候又点了别的
        let p = AVPlayer(url: url)
        player = p
        p.play()
    }
}

// MARK: 监控的「全天」

extension PlaybackView {
    fileprivate var timelinePane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                dayChips
                RecTimeline(day: RecDay.start(rec.day.isEmpty ? RecDay.today : rec.day),
                            segments: rec.segments, events: rec.events, playhead: playhead) { t in
                    Task { await playAt(t) }
                }
                Group {
                    if recLoading && rec.segments.isEmpty {
                        HStack(spacing: 8) { ProgressView(); Text("问家里电脑要这天的录像…") }
                    } else if rec.segments.isEmpty && rec.events.isEmpty {
                        Text(m.note.isEmpty ? "这天没有录像。" : m.note)
                    } else {
                        Text(rec.summary)
                    }
                }
                .font(.footnote).foregroundStyle(Theme.muted)
                .padding(.horizontal, 16)
                HStack(spacing: 16) {
                    legend(Theme.accent.opacity(0.55), "全天录像")
                    legend(Color(uiColor: .systemOrange), "有动静")
                    legend(.red, "正在放")
                }
                .padding(.horizontal, 16)
                Text("点时间轴上哪儿就从哪儿放，一段放完自动接下一段。正在录的那 10 分钟要录完、传上云盘才能看；想看现在的画面用实时画面。")
                    .font(.caption).foregroundStyle(Theme.muted)
                    .padding(.horizontal, 16)
            }
            .padding(.vertical, 8)
        }
        .background(Theme.bg)
        .refreshable { await loadDay(rec.day.isEmpty ? RecDay.today : rec.day) }
    }

    private var dayChips: some View {
        let days = rec.days.isEmpty ? [RecDay.today] : rec.days
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(days, id: \.self) { d in
                    let on = d == (rec.day.isEmpty ? RecDay.today : rec.day)
                    Button {
                        Haptics.select()
                        Task { await loadDay(d) }
                    } label: {
                        Text(Format.dayTitle(RecDay.start(d)))
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14).padding(.vertical, 7)
                            .background(on ? Theme.accent : Theme.fill, in: Capsule())
                            .foregroundStyle(on ? Color.white : Theme.text)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func legend(_ c: Color, _ t: String) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 14, height: 8)
            Text(t).font(.caption).foregroundStyle(Theme.muted)
        }
    }

    @MainActor fileprivate func loadDay(_ day: String) async {
        if Demo.on { rec = Demo.timeline; return }
        recLoading = true
        defer { recLoading = false }
        guard let r = await m.call("timeline", ["day": day], wait: 25) else { return }
        var d = RecDay()
        d.day = (r["day"] as? String) ?? day
        d.segments = ((r["segments"] as? [[String: Any]]) ?? []).compactMap { RecPiece($0) }
        d.events = ((r["events"] as? [[String: Any]]) ?? []).compactMap { RecPiece($0) }
        d.days = (r["days"] as? [String]) ?? []
        if !d.days.contains(d.day) { d.days.insert(d.day, at: 0) }
        rec = d
    }

    /// 点时间轴：找到那个时间所在的一段（点在空白处就放后面最近的一段），从那一秒开始放
    @MainActor fileprivate func playAt(_ t: Date) async {
        Haptics.tap()
        let segs = rec.segments
        guard let s = segs.first(where: { $0.at <= t && t < $0.end }) ?? segs.first(where: { $0.at > t }) else {
            stopPlayer()
            selected = nil
            segPlaying = RecPiece(name: "none", at: t, dur: 0, path: "")
            playhead = t
            failed = "这个时间以后没有全天录像"
            return
        }
        await playSegment(s, offset: max(0, t.timeIntervalSince(s.at)))
    }

    @MainActor fileprivate func playSegment(_ piece: RecPiece, offset: TimeInterval) async {
        var s = piece
        stopPlayer()
        selected = nil
        failed = ""
        segPlaying = s
        playhead = s.at.addingTimeInterval(offset)
        guard !Demo.on else { return }
        if s.path.isEmpty {   // 手里的列表是之前拉的，可能已经传好了：重新问一次
            await loadDay(rec.day.isEmpty ? RecDay.today : rec.day)
            guard segPlaying?.id == s.id else { return }   // 等的时候又点了别处
            if let new = rec.segments.first(where: { $0.id == piece.id }) { s = new; segPlaying = new }
        }
        guard !s.path.isEmpty else {
            failed = s.live ? "这一段还在录，录完（最多 10 分钟）传上云盘就能看" : "这一段还在往云盘传，等一会儿再点"
            return
        }
        guard let url = await RecPiece.stream(s.path) else { failed = "云盘打不开这一段，下拉刷新再试"; return }
        guard segPlaying?.id == s.id else { return }   // 等的时候又点了别处
        let p = AVPlayer(url: url)
        // 等它能放了再跳到那一秒
        for _ in 0..<60 where p.currentItem?.status != .readyToPlay {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        guard segPlaying?.id == s.id else { return }
        if offset > 1 {
            _ = await p.seek(to: CMTime(seconds: offset, preferredTimescale: 600),
                             toleranceBefore: .zero, toleranceAfter: CMTime(seconds: 1, preferredTimescale: 600))
        }
        player = p
        timeObs = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: 1, preferredTimescale: 2), queue: .main) { tm in
            guard tm.seconds.isFinite else { return }
            MainActor.assumeIsolated { playhead = s.at.addingTimeInterval(tm.seconds) }   // 回调在主线程（queue: .main）
        }
        endObs = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: p.currentItem,
                                                        queue: .main) { _ in
            Task { @MainActor in await playNext(after: s) }
        }
        p.play()
    }

    /// 一段放完：后面紧接着（隔不到 1 分钟）还有就接着放
    @MainActor fileprivate func playNext(after s: RecPiece) async {
        guard segPlaying?.id == s.id,
              let next = rec.segments.first(where: { $0.at > s.at }),
              next.at.timeIntervalSince(s.end) < 60 else { return }
        await playSegment(next, offset: 0)
    }

    @MainActor fileprivate func stopPlayer() {
        if let o = timeObs, let p = player { p.removeTimeObserver(o) }
        timeObs = nil
        if let e = endObs { NotificationCenter.default.removeObserver(e) }
        endObs = nil
        player?.pause()
        player = nil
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
