import AVFoundation
import Photos
import SwiftUI
import UIKit

// 看一台设备：实时，或者以前的某一段。设备页的画面、时间条、按钮、谁来过都看它。
// live 实时；clip 有人来、有动静的一段；seg 全天录像里的某一刻（只有监控、门铃有，10 分钟一段）。

/// 正在看几点。一秒变两次，单独放，免得整页跟着重画
@MainActor
final class Playhead: ObservableObject {
    @Published var at = Date()
}

@MainActor
final class Viewer: ObservableObject {
    enum Mode { case live, clip, seg }
    private enum Hold { case none, tile, full }

    let device: Device
    let m: RemoteMonitor
    let head = Playhead()

    @Published private(set) var mode = Mode.live
    @Published private(set) var event: MonitorEvent?
    @Published private(set) var seg: RecPiece?
    /// 时间条和列表现在是哪一天（yyyy-MM-dd）
    @Published private(set) var day = RecDay.today
    @Published private(set) var fail = ""
    @Published private(set) var note = ""
    @Published private(set) var player: AVPlayer?
    /// 每天录了哪些（问过的）
    @Published private(set) var recs: [String: RecDay] = [:]
    @Published private(set) var asking: Set<String> = []
    /// 正在放的文件（存到相册用）
    private(set) var url: URL?

    private let aux = RemoteMonitor()   // 问时间轴用，它的提示不和列表的混在一起
    private var gen = 0
    private var held = Hold.none
    private var idle: Task<Void, Never>?
    private var timeObs: Any?
    private var endObs: NSObjectProtocol?
    private var opened = false
    private var onScreen = false
    private var day0 = RecDay.today   // 打开时的今天（过了半夜要换）

    init(_ d: Device) {
        device = d
        m = RecordHub.shared.of(d.name)
        aux.use(d.name)
    }

    var video: RemoteVideo { LiveHub.shared.video(device.name) }
    var past: Bool { mode != .live || day != RecDay.today }
    var segments: [RecPiece] { recs[day]?.segments ?? [] }
    var loadingDay: Bool { asking.contains(day) }

    // MARK: 打开、离开

    /// at：打开就放这一段（从首页、动态点进来的）；nil = 看现在
    func appear(at name: String?) {
        onScreen = true
        guard !opened else {   // 从设置、全屏回来
            if mode == .live { goLive() }
            return
        }
        opened = true
        if device.kind.keeps { Task { await m.today(20) } }   // 说过不记录像的也问一次，也许现在能记了
        guard let name else { live(); Task { await loadDay(day) }; return }
        if let e = m.events.first(where: { $0.name == name }) { play(e); return }
        begin(.clip)
        let g = gen
        Task {
            await m.fresh(0)
            guard g == gen else { return }
            if let e = m.events.first(where: { $0.name == name }) { play(e) }
            else { Toast.shared.show("这段找不到了，可能已经删掉"); live() }
        }
    }

    func disappear() {
        onScreen = false
        player?.pause()
        idle?.cancel()
        hold(.none)
    }

    /// 开着的时候每分钟看一次有没有新的
    func watch() async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            guard !Task.isCancelled else { return }
            if day0 != RecDay.today {   // 过了半夜
                if day == day0 && mode == .live { day = RecDay.today }
                day0 = RecDay.today
            }
            if device.records { await m.today(45) }
            if day == RecDay.today { await loadDay(day) }
        }
    }

    // MARK: 实时

    /// 占着直播：full 有声音、清楚；tile 不出声；none = 放手
    private func hold(_ use: Hold) {
        guard use != held, device.kind.hasVideo else { return }
        let was = held, hub = LiveHub.shared
        held = use
        if use == .full { hub.acquire(device, .full) } else if use == .tile { hub.acquire(device, .tile) }
        if was == .full { hub.release(device, .full) } else if was == .tile { hub.release(device, .tile) }
    }

    func live() {
        halt()
        idle?.cancel()
        mode = .live; event = nil; seg = nil; fail = ""; note = ""; day = RecDay.today
        goLive()
    }

    private func goLive() {
        guard onScreen else { return }
        hold(.full)
        // 刚才看录像时关掉的声音开回来（不用重新连）
        if LivePrefs.sound { video.setSound(true) }
    }

    /// 看以前的：直播马上不出声；监控留 45 秒，回来不用重新连
    private func leaveLive() {
        guard held == .full else { return }
        video.setSound(false)
        guard device.kind == .camera else { hold(.none); return }
        if video.running, video.audioRequested { LiveHub.shared.setSound(device, false) }
        hold(.tile)
        idle = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 45_000_000_000)
            guard !Task.isCancelled else { return }
            self?.hold(.none)
        }
    }

    // MARK: 以前的

    private func halt() {
        gen += 1
        if let o = timeObs, let p = player { p.removeTimeObserver(o) }
        timeObs = nil
        if let o = endObs { NotificationCenter.default.removeObserver(o) }
        endObs = nil
        player?.pause()
        player = nil; url = nil
    }

    private func begin(_ mode: Mode) {
        halt()
        leaveLive()
        self.mode = mode
        event = nil; seg = nil; fail = ""; note = ""
    }

    func play(_ e: MonitorEvent) {
        begin(.clip)
        event = e; head.at = e.at; day = RecDay.key(e.at)
        let g = gen, that = day
        Task { await loadDay(that) }
        guard e.hasMedia else {
            fail = e.thumb == nil ? "这次没有录像" : "这次只拍了照片，没有录像"
            return
        }
        guard !Demo.on else { Task { url = await Demo.clip() }; return }
        Task {
            let got = await m.open(e)
            guard g == gen else { return }
            guard let got else { fail = m.note.isEmpty ? "这段打不开" : m.note; return }
            await show(got, base: e.at, offset: 0, g) { [m] in await m.fetch(e, viaRelay: false) }
            atEnd(g) { [weak self] in   // 同一次后面还有几段，接着放
                guard let self, let n = self.visit(e).all.first(where: { $0.at > e.at && $0.video && !$0.sound }) else { return }
                self.play(n)
            }
        }
    }

    func play(_ piece: RecPiece, offset: TimeInterval) {
        begin(.seg)
        seg = piece; head.at = piece.at.addingTimeInterval(offset); day = RecDay.key(piece.at)
        guard !Demo.on else { return }
        let g = gen, that = day
        Task {
            var s = piece
            if s.path.isEmpty {   // 手里的列表是之前拉的，可能已经传好了：重新问一次
                await loadDay(that, force: true)
                guard g == gen else { return }
                s = recs[that]?.segments.first { $0.name == piece.name } ?? piece
                seg = s
            }
            guard !s.path.isEmpty else {
                fail = s.live ? "这一段还在录，最多再等 10 分钟就能看" : "这一段还在往云盘传，等一会儿再点"
                return
            }
            let got = await RecPiece.stream(s.path)
            guard g == gen else { return }
            guard let got else { fail = "云盘打不开这一段，再点一下试试"; return }
            await show(got, base: s.at, offset: offset, g) { await RecPiece.download(s.path) }
            atEnd(g) { [weak self] in self?.next(after: s) }
        }
    }

    /// 这段放完了做什么。中间换了别的就不管
    private func atEnd(_ g: Int, _ run: @escaping @MainActor () -> Void) {
        guard g == gen, let item = player?.currentItem else { return }
        endObs = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in if self?.gen == g { run() } }
        }
    }

    /// 后面紧接着（隔不到 1 分钟）还有就接着放
    private func next(after s: RecPiece) {
        guard let n = segments.first(where: { $0.at > s.at }), n.at.timeIntervalSince(s.end) < 60 else { return }
        play(n, offset: 0)
    }

    /// 放起来。等它能放了再露面；中转放不了（出错，或者 20 秒没动静）就整段下下来放
    private func show(_ u: URL, base: Date, offset: TimeInterval, _ g: Int, fallback: @escaping () async -> URL?) async {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        try? AVAudioSession.sharedInstance().setActive(true)
        let p = AVPlayer(url: u)
        for _ in 0..<200 where p.currentItem?.status == .unknown {
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard g == gen else { return }
        }
        guard p.currentItem?.status == .readyToPlay else {
            guard !u.isFileURL else { fail = "这段放不了，可能录坏了"; return }
            note = "放得不顺，换一条路取，会慢一点…"
            let local = await fallback()
            guard g == gen else { return }
            guard let local else { fail = "云盘也取不到这一段，等一会儿再试"; return }
            await show(local, base: base, offset: offset, g, fallback: { nil })
            return
        }
        if offset > 1 {
            _ = await p.seek(to: CMTime(seconds: offset, preferredTimescale: 600), toleranceBefore: .zero,
                             toleranceAfter: CMTime(seconds: 1, preferredTimescale: 600))
            guard g == gen else { return }
        }
        note = ""
        url = u
        player = p
        timeObs = p.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 2), queue: .main) { [weak self] t in
            guard t.seconds.isFinite else { return }
            MainActor.assumeIsolated { self?.head.at = base.addingTimeInterval(t.seconds) }   // 回调在主线程（queue: .main）
        }
        if onScreen { p.play() }
    }

    // MARK: 时间条

    /// 从这个时间开始看。near：离哪一次有人来不到这么多秒，就放那一次
    func play(at t: Date, near: TimeInterval) {
        let key = RecDay.key(t)
        if let e = Self.nearest(marks(key), t, near) { play(e); return }
        if let (s, offset) = Self.pick(recs[key]?.segments ?? [], t) { play(s, offset: offset); return }
        begin(.seg)
        seg = RecPiece(name: "", at: t, dur: 0, path: "")
        head.at = t; day = key
        guard asking.contains(key) else { fail = "这个时间没有录像"; return }
        note = "正在找这个时间的录像…"
        let g = gen
        Task {
            while asking.contains(key), g == gen { try? await Task.sleep(nanoseconds: 200_000_000) }
            if g == gen { play(at: t, near: near) }
        }
    }

    nonisolated static func nearest(_ list: [MonitorEvent], _ t: Date, _ near: TimeInterval) -> MonitorEvent? {
        list.filter { abs($0.at.timeIntervalSince(t)) <= near }
            .min { abs($0.at.timeIntervalSince(t)) < abs($1.at.timeIntervalSince(t)) }
    }

    /// 这个时间在哪一段的第几秒；落在空白处，后面 10 分钟里有就从那段开头
    nonisolated static func pick(_ segs: [RecPiece], _ t: Date) -> (RecPiece, TimeInterval)? {
        if let s = segs.first(where: { $0.at <= t && t < $0.end }) { return (s, t.timeIntervalSince(s.at)) }
        if let s = segs.first(where: { $0.at > t && $0.at.timeIntervalSince(t) < 600 }) { return (s, 0) }
        return nil
    }

    /// 换一天看：时间条和下面的列表换过去，画面等点了再换
    func open(day d: String) {
        if mode != .live { live() }
        day = d
        Task { await loadDay(d) }
        Task { await m.back(to: RecDay.start(d)) }
    }

    /// 这天有人来、有动静的，新的在前。时间轴上多出来的（列表里没有的）也算
    func marks(_ d: String) -> [MonitorEvent] {
        let from = RecDay.start(d), to = from.addingTimeInterval(86_400)
        var out = m.events.filter { $0.at >= from && $0.at < to }
        for e in recs[d]?.events ?? [] where !out.contains(where: { $0.name == e.name || abs($0.at.timeIntervalSince(e.at)) < 3 }) {
            out.append(e)
        }
        return out.sorted { $0.at > $1.at }
    }

    /// 这天的每一次（同一次的几段算一次），新的在前
    func visits(_ d: String) -> [Visit] { Visit.group(device, marks(d)) }

    /// 这一段属于哪一次
    func visit(_ e: MonitorEvent) -> Visit {
        visits(RecDay.key(e.at)).first { v in v.all.contains { $0.name == e.name } } ?? Visit(device, [e])
    }

    /// 正在看的这段的小图
    var picture: UIImage? { event.flatMap { $0.thumb ?? EventPics.cached($0) } }

    /// 有人来过的日子
    var dots: Set<String> { Set(m.events.filter(\.isPerson).map { RecDay.key($0.at) }) }

    /// 问家里电脑这天录了哪些（只有监控、门铃有全天录像）
    func loadDay(_ d: String, force: Bool = false) async {
        if Demo.on { if device.kind == .camera { recs[d] = Demo.recDay(d, device.name) }; return }
        guard device.kind == .camera, !asking.contains(d) else { return }
        if !force, let r = recs[d], d != RecDay.today || Date().timeIntervalSince(r.loadedAt) < 110 { return }
        asking.insert(d)
        defer { asking.remove(d) }
        guard let r = await aux.call("timeline", ["day": d], wait: 25), (r["ok"] as? Bool) != false else { return }
        recs[d] = RecDay(r)
    }

    func remove() async {
        guard let e = event else { return }
        for x in visit(e).all {   // 一次有几段的一起删
            guard await m.delete(x) else { Toast.shared.show(m.note.isEmpty ? "没删掉" : m.note); return }
            for k in recs.keys { recs[k]?.events.removeAll { $0.name == x.name } }
        }
        Toast.shared.show("删掉了")
        if event?.name == e.name { live() }
    }
}

// MARK: 存到相册

/// 把正在放的这段存到相册或者分享出去（边下边放的先整段下到手机）
enum ClipSaver {
    enum Result: Equatable { case saved, denied, failed(String) }

    /// 手机上的文件，后缀和里面的格式对得上（相册、分享都看后缀）
    static func file(_ u: URL) async -> URL? {
        var f = u
        if !u.isFileURL {
            f = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
            guard await CloudFiles.downloadStream(u, to: f) else { return nil }
        }
        guard let ext = kind(f), ext != f.pathExtension.lowercased() else { return f }
        let to = FileManager.default.temporaryDirectory.appendingPathComponent(f.deletingPathExtension().lastPathComponent + "." + ext)
        try? FileManager.default.removeItem(at: to)
        guard (try? FileManager.default.copyItem(at: f, to: to)) != nil else { return f }
        if f != u { try? FileManager.default.removeItem(at: f) }
        return to
    }

    /// 看文件开头认格式：mp4、mov、wav；认不出是 nil
    static func kind(_ f: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: f) else { return nil }
        defer { try? h.close() }
        guard let d = try? h.read(upToCount: 12), d.count == 12 else { return nil }
        let head = String(decoding: d[0..<4], as: UTF8.self), box = String(decoding: d[4..<8], as: UTF8.self), brand = String(decoding: d[8..<12], as: UTF8.self)
        if box == "ftyp" { return brand == "qt  " ? "mov" : "mp4" }
        return head == "RIFF" && brand == "WAVE" ? "wav" : nil
    }

    /// 真的存进去了才算 saved
    static func album(_ u: URL) async -> Result {
        let ok = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard ok == .authorized || ok == .limited else { return .denied }
        guard let f = await file(u) else { return .failed("没下下来，等一会儿再试") }
        defer { if f != u { try? FileManager.default.removeItem(at: f) } }
        if UIVideoAtPathIsCompatibleWithSavedPhotosAlbum(f.path), await add(f) { return .saved }
        // 相册不认这个格式：转一下再存。先只换壳（快），不行再重新压
        for preset in [AVAssetExportPresetPassthrough, AVAssetExportPresetHighestQuality] {
            guard let g = await convert(f, preset) else { continue }
            defer { try? FileManager.default.removeItem(at: g) }
            if await add(g) { return .saved }
        }
        return .failed("这段相册不认，点「分享」存到「文件」里")
    }

    private static func add(_ f: URL) async -> Bool {
        (try? await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: f, options: nil)
        }) != nil
    }

    static func convert(_ f: URL, _ preset: String) async -> URL? {
        guard let s = AVAssetExportSession(asset: AVURLAsset(url: f), presetName: preset) else { return nil }
        let to = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        s.outputURL = to
        s.outputFileType = .mp4
        await s.export()
        return s.status == .completed ? to : nil
    }
}
