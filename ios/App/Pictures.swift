import AVKit
import SwiftUI
import UIKit

// 画面：实时的、上次的、录像的；还有首页的小窗、谁来过的卡片。

/// 一台设备现在的画面，没在播就是上次的画面。只有它跟着每一帧重画，外面的页面不动
struct LivePicture: View {
    let device: Device
    var fit = false
    @ObservedObject private var video: RemoteVideo
    @EnvironmentObject private var devices: DeviceStore

    init(_ d: Device, fit: Bool = false) {
        device = d; self.fit = fit
        video = LiveHub.shared.video(d.name)
    }

    static func image(_ d: Device, _ v: RemoteVideo, _ s: DeviceStore) -> UIImage? {
        Demo.on ? Demo.liveFrame(d) : v.frame ?? s.snapshots[d.name]
    }

    var body: some View {
        if let img = Self.image(device, video, devices) { Picture(img, fit: fit) }
        else {
            ZStack {
                Theme.track
                Image(systemName: device.kind.symbol).font(.system(size: 26)).foregroundStyle(Theme.faint)
            }
        }
    }
}

/// 图片撑满（或者完整放进）给它的地方，不会把外面撑大
struct Picture: View {
    let image: UIImage
    var fit = false
    init(_ i: UIImage, fit: Bool = false) { image = i; self.fit = fit }
    var body: some View {
        Color.clear
            .overlay { Image(uiImage: image).resizable().aspectRatio(contentMode: fit ? .fit : .fill) }
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// 看得见、又允许自动播的时候，才接上这台的实时画面（低清晰度、不出声）
struct Watching: ViewModifier {
    let device: Device
    @AppStorage("tilePreview") private var mode = "always"
    @ObservedObject private var net = Net.shared
    @EnvironmentObject private var devices: DeviceStore
    @State private var visible = false
    @State private var holding = false

    init(device: Device) { self.device = device }

    private var allowed: Bool {
        device.kind.hasVideo && devices.status[device.name]?.lowBattery != true
            && (mode == "always" || (mode == "wifi" && net.onWiFi))
    }

    func body(content: Content) -> some View {
        content
            .onAppear { visible = true; sync(true) }
            .onDisappear { visible = false; sync(false) }
            .onChange(of: allowed) { sync(visible) }
    }

    private func sync(_ visible: Bool) {
        let want = visible && allowed
        guard want != holding else { return }
        holding = want
        if want { LiveHub.shared.acquire(device, .tile) } else { LiveHub.shared.release(device, .tile) }
    }
}

extension View {
    func watching(_ d: Device) -> some View { modifier(Watching(device: d)) }
}

/// 只在不对劲的时候出现的黄标签
struct DeviceWarn: View {
    let device: Device
    @ObservedObject private var video: RemoteVideo
    @EnvironmentObject private var devices: DeviceStore

    init(_ d: Device) { device = d; video = LiveHub.shared.video(d.name) }

    var body: some View {
        let s = devices.status[device.name]
        if video.frame == nil, devices.presence(device.name) == .noAnswer {
            WarnTag(symbol: "exclamationmark.triangle.fill", text: "没回应")
        } else if !Demo.on, !video.running, !video.note.isEmpty, LiveHub.shared.watched(device.name) {
            WarnTag(symbol: "exclamationmark.triangle.fill", text: "没画面")
        } else if let s, s.lowBattery, let b = s.battery {
            WarnTag(symbol: "battery.25percent", text: "电量 \(b)%")
        }
    }
}

/// 上次画面模糊了加一层深蓝，垫在设备页顶上
struct Ambience: View {
    let name: String
    @EnvironmentObject private var devices: DeviceStore
    var body: some View {
        ZStack {
            Color(uiColor: UIColor(hex: 0x14264d))
            if let i = devices.snapshots[name] {
                Picture(i).scaleEffect(1.4).blur(radius: 40).saturation(1.1)
            }
            LinearGradient(colors: [Color(uiColor: UIColor(hex: 0x092056)).opacity(0.62), Color(uiColor: UIColor(hex: 0x061230)).opacity(0.8)],
                           startPoint: .top, endPoint: .bottom)
        }
        .clipped()
        .accessibilityHidden(true)
    }
}

/// 首页的小窗：实时画面加名字，点进去控制
struct WindowCard: View {
    let device: Device
    /// 占一整行的那种
    let big: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: big ? 26 : 22, style: .continuous)
        NavigationLink(value: Route.device(device.name)) {
            LivePicture(device)
                .aspectRatio(big ? 16 / 9 : 3 / 2, contentMode: .fit)
                .overlay { LinearGradient(colors: [.clear, Color(uiColor: UIColor(hex: 0x06122c)).opacity(0.72)], startPoint: .center, endPoint: .bottom) }
                .overlay(alignment: .bottom) {
                    HStack(alignment: .lastTextBaseline, spacing: 8) {
                        Text(device.title).font(big ? .title3.weight(.semibold) : .body.weight(.semibold)).lineLimit(1)
                        Spacer(minLength: 0)
                        NotLive(device, words: big)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, big ? 18 : 13).padding(.bottom, big ? 13 : 10)
                }
                .overlay(alignment: .topLeading) { DeviceWarn(device).padding(big ? 12 : 9) }
                .clipShape(shape)
                .contentShape(shape)
        }
        .buttonStyle(PressStyle())
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .watching(device)
        .accessibilityElement(children: .combine)
        .accessibilityHint("点进去控制")
        .accessibilityIdentifier("win-" + device.name)
    }
}

/// 小窗右下角：正在连就转圈，没在播就写画面是多久以前的，正在播什么都不写
private struct NotLive: View {
    let device: Device
    let words: Bool
    @ObservedObject private var video: RemoteVideo
    @EnvironmentObject private var devices: DeviceStore

    init(_ d: Device, words: Bool) { device = d; self.words = words; video = LiveHub.shared.video(d.name) }

    var body: some View {
        if Demo.on || video.frame != nil { EmptyView() }
        else if video.running { ProgressView().controlSize(.small).tint(.white) }
        else if words, let at = devices.status[device.name]?.snapshotAt {
            Text(Format.ago(at) + "的画面").font(.footnote.weight(.medium)).opacity(0.92).lineLimit(1)
        }
    }
}

// MARK: 谁来过的卡片

/// 有动静那一刻的图；没带图的去取一张，取不到（或者只有声音）就画个图标
struct EventPicture: View {
    let event: MonitorEvent
    @State private var found: UIImage?
    var body: some View {
        if let t = event.thumb ?? found ?? EventPics.cached(event) { Picture(t) } else {
            ZStack {
                Theme.track
                Image(systemName: event.sound ? "waveform" : "photo").font(.system(size: 24)).foregroundStyle(Theme.faint)
            }
            .task { found = await EventPics.load(event) }
        }
    }
}

/// 小卡片，一次来访一张。who：写上是哪台
struct EventCard: View {
    let visit: Visit
    var who = false
    var on = false
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let event = visit.event
        // 字特别大的时候，时间和说法分两行，一行放不下
        let line = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 6))
        Button(action: action) {
            VStack(alignment: .leading, spacing: 7) {
                EventPicture(event: event)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .overlay(alignment: .bottomTrailing) { if event.hasMedia { length.padding(7) } }
                    .clipShape(RoundedRectangle(cornerRadius: who ? 15 : 16, style: .continuous))
                    .overlay {
                        if on { RoundedRectangle(cornerRadius: 19, style: .continuous).stroke(Theme.accent, lineWidth: 3).padding(-4.5) }
                    }
                line {
                    Text(Format.time.string(from: visit.from)).fontWeight(.semibold).monospacedDigit().foregroundStyle(Theme.text)
                    Text((who ? visit.device.title : "") + event.what(visit.device)).foregroundStyle(Theme.muted)
                }
                .font(who ? .subheadline : .callout)
                .lineLimit(1)
                .padding(.horizontal, who ? 8 : 0)
            }
            .padding(who ? 6 : 0).padding(.bottom, who ? 5 : 0)
            .background { if who { RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Theme.card) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("event-" + event.name)
    }

    private var length: some View {
        HStack(spacing: 4) {
            Image(systemName: "play.fill").font(.system(size: 9))
            let t = visit.length
            if !t.isEmpty { Text(t) }
        }
        .font(.footnote.weight(.semibold)).foregroundStyle(.white)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .padding(.leading, 8).padding(.trailing, 9).frame(height: 24)
        .background(Color(uiColor: UIColor(hex: 0x06122c)).opacity(0.66), in: Capsule())
    }
}

/// 两列小卡片
struct EventGrid<Content: View>: View {
    var gap: CGFloat = 16
    @ViewBuilder let content: Content
    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: gap) { content }
    }
}

struct PlayPill: View {
    let text: String
    var height: CGFloat = 44
    var play = true
    var body: some View {
        HStack(spacing: 7) {
            if play { Image(systemName: "play.fill").font(.system(size: height * 0.28)) }
            Text(text)
        }
        .font(height > 50 ? .headline : .subheadline.weight(.semibold)).foregroundStyle(.white)
        .padding(.horizontal, height * 0.36).frame(minHeight: height)
        .background(Theme.fill, in: Capsule())
        .fixedSize()
    }
}

/// 大图卡片（动态里有人来过）
struct EventBig: View {
    let visit: Visit
    let action: () -> Void
    @State private var sharp: UIImage?

    var body: some View {
        let e = visit.event
        Button(action: action) {
            ZStack {
                EventPicture(event: e)
                if let i = sharp ?? SharpImages.cached(visit) { Picture(i).transition(.opacity) }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay { LinearGradient(stops: [.init(color: .clear, location: 0.4), .init(color: Color(uiColor: UIColor(hex: 0x06122c)).opacity(0.82), location: 1)],
                                      startPoint: .top, endPoint: .bottom) }
            .overlay(alignment: .bottom) {
                HStack(alignment: .bottom, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(Format.time.string(from: visit.from)).font(.system(size: 38, weight: .bold)).monospacedDigit().tracking(-1)
                        Text(visit.device.title + e.what(visit.device) + (visit.to.timeIntervalSince(visit.from) > 300 ? "，到 " + Format.time.string(from: visit.to) : ""))
                            .font(.headline).lineLimit(1)
                    }
                    .foregroundStyle(.white)
                    Spacer(minLength: 0)
                    if e.hasMedia { PlayPill(text: visit.length.isEmpty ? "看录像" : visit.length) }
                }
                .padding(.leading, 18).padding(.trailing, 16).padding(.bottom, 15)
            }
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        }
        .buttonStyle(PressStyle())
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("event-" + e.name)
    }
}

/// 收起来的「别的动静」（光线、树影、没看清的）：点一下才列出来
struct FoldButton: View {
    let count: Int
    let open: Bool
    let action: () -> Void
    var body: some View {
        Button { Haptics.tap(); action() } label: {
            HStack(spacing: 7) {
                Text(open ? "收起别的动静" : "别的动静 \(count) 次")
                Image(systemName: open ? "chevron.up" : "chevron.down").font(.system(size: 13, weight: .bold))
            }
            .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(Theme.tint, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
        .accessibilityIdentifier("fold")
    }
}

struct DayHead<Trailing: View>: View {
    let title: String
    var sub = ""
    @ViewBuilder let trailing: Trailing
    var body: some View {
        HStack(spacing: 10) {
            Text(title).font(.title2.weight(.bold)).foregroundStyle(Theme.text).accessibilityAddTraits(.isHeader)
            Text(sub).font(.subheadline).foregroundStyle(Theme.muted).lineLimit(1)
            Spacer(minLength: 0)
            trailing
        }
        .frame(minHeight: 44)
    }
}

/// 「别的日子 ›」这种蓝字
struct MoreLabel: View {
    let text: String
    var symbol = "chevron.right"
    var body: some View {
        HStack(spacing: 3) {
            Text(text)
            Image(systemName: symbol).font(.system(size: 13, weight: .bold))
        }
        .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent)
        .frame(minHeight: 44).contentShape(Rectangle())
    }
}

/// 放录像（系统播放器：能拖进度、投到电视、画中画）
struct PlayerController: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = player
        vc.view.backgroundColor = .clear
        vc.allowsPictureInPicturePlayback = true
        vc.entersFullScreenWhenPlaybackBegins = false
        vc.exitsFullScreenWhenPlaybackEnds = true
        return vc
    }

    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {
        if vc.player !== player { vc.player = player }
    }
}
