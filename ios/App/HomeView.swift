import SwiftUI

// 家里（第一个标签）：最上面是刚才来过的人（没人来过就是现在的画面），下面一排是今天的几次和「现在」，再下面是别的设备。
// 正常的什么都不写，不对劲才出黄标签。

struct HomeView: View {
    let goSettings: () -> Void
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var devices: DeviceStore
    @AppStorage("star") private var starName = ""   // 设置里换了放大看哪台，这里跟着变
    @State private var adding = false
    @State private var turning = false

    var body: some View {
        Group {
            if let star = devices.star { HomeStar(star: star).id(star.name) } else { plain }
        }
        .toolbar {
            let dark = devices.star != nil
            ToolbarItem(placement: .topBarTrailing) {
                Button { refresh() } label: { BarIcon(symbol: "arrow.clockwise", dark: dark, angle: turning ? 360 : 0) }
                    .accessibilityLabel("刷新")
            }
            .plainBackground(dark)
            ToolbarItem(placement: .topBarTrailing) {
                Button { Haptics.tap(); adding = true } label: { BarIcon(symbol: "plus", dark: dark) }
                    .accessibilityLabel("添加设备")
            }
            .plainBackground(dark)
        }
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $adding) { DeviceEditor(editing: nil) }
        .task { await devices.discover() }
        .onAppear { if Demo.screen == "add" { adding = true } }
    }

    /// 还没连上、还没有设备；或者有设备但都没画面（只有电脑）
    private var plain: some View {
        ScrollView {
            if !store.ready && !Demo.on {
                EmptyPage(symbol: "icloud.slash", title: "还没连上小橘云盘", text: "填好云盘令牌，家里在用的设备会自己出现。",
                          button: "去填令牌", action: goSettings).padding(.top, 90)
            } else if devices.devices.isEmpty {
                EmptyPage(symbol: "house", title: "还没有设备", text: "家里在用的设备会自己出现，也可以自己添加。",
                          button: "添加设备") { adding = true }.padding(.top, 90)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 158))], spacing: 10) {
                    ForEach(devices.devices) { RoomCard(device: $0) }
                }
                .padding(16)
            }
        }
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle("家里")
    }

    private func refresh() {
        Haptics.tap()
        guard store.ready else { goSettings(); return }
        withAnimation(.easeInOut(duration: 0.7)) { turning = true } completion: { turning = false }
        RecordHub.shared.fresh(devices.recorders, 0)
        devices.refreshAll()
        LiveHub.shared.retryFailed()
        Task { await devices.discover() }
    }
}

/// 顶上一条里的图标。画面上的（dark）：深色玻璃圆底、白图标，画面多亮都看得清；普通页面用系统的样子
struct BarIcon: View {
    let symbol: String
    var dark = false
    var angle = 0.0

    private var size: CGFloat {
        if #available(iOS 26.0, *) { return 44 }
        return 36
    }

    var body: some View {
        let icon = Image(systemName: symbol).rotationEffect(.degrees(angle))
        if dark {
            icon.font(.system(size: size * 0.39, weight: .semibold)).foregroundStyle(.white)
                .frame(width: size, height: size).contentShape(Circle())
                .glass(Circle(), interactive: true)
        } else { icon }
    }
}

/// 有画面的首页
private struct HomeStar: View {
    let star: Device
    @EnvironmentObject private var devices: DeviceStore
    @ObservedObject private var hub = RecordHub.shared
    /// nil = 自动挑最近来的人；"now" = 现在；不然是哪一次
    @State private var picked: String?

    init(star: Device) { self.star = star }

    /// 今天的几次：人优先，最多 8 个，早的在前
    private var visits: [Visit] {
        let from = Calendar.current.startOfDay(for: Date())
        let all = devices.recorders.flatMap { d in
            hub.of(d.name).events.filter { $0.at >= from && $0.thumb != nil }.map { Visit(device: d, event: $0) }
        }.sorted { $0.event.at > $1.event.at }
        let man = Array(all.filter(\.event.isPerson).prefix(8))
        return (man + all.filter { !$0.event.isPerson }.prefix(8 - man.count)).sorted { $0.event.at < $1.event.at }
    }

    private func current(_ list: [Visit]) -> Visit? {
        if picked == "now" { return nil }
        return list.first { $0.id == picked } ?? list.last { $0.event.isPerson } ?? list.last
    }

    var body: some View {
        GeometryReader { g in
            let list = visits, now = current(list)
            let full = g.size.height + g.safeAreaInsets.top + g.safeAreaInsets.bottom
            // 让房间那排刚好露在导航上面
            let tall = min(max(320, full - 312), min(full * 0.64, 600))
            ScrollView {
                VStack(spacing: 0) {
                    Hero(star: star, visit: now).frame(height: tall)
                    VStack(alignment: .leading, spacing: 6) {
                        Strip(star: star, visits: list, current: now) { picked = $0 }
                        rooms
                    }
                    .padding(.top, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(alignment: .top) {
                        UnevenRoundedRectangle(topLeadingRadius: 30, topTrailingRadius: 30, style: .continuous)
                            .fill(Theme.sheet).frame(height: full)
                    }
                    .padding(.top, -30)
                }
                .padding(.bottom, 16)
            }
            .scrollIndicators(.hidden)
            .ignoresSafeArea(edges: .top)
            .background(Theme.sheet.ignoresSafeArea())
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                HStack(spacing: 10) {
                    Text("家里").font(.title2.weight(.bold)).foregroundStyle(.white).fixedSize()
                    DeviceWarn(star)
                }
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
                .accessibilityAddTraits(.isHeader)
            }
            .plainBackground(true)
        }
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .watching(star)
        .task {
            // 开着的时候每分钟看一次有没有人来
            while !Task.isCancelled {
                hub.fresh(devices.recorders, 20)
                try? await Task.sleep(nanoseconds: 60_000_000_000)
            }
        }
    }

    @ViewBuilder private var rooms: some View {
        let others = devices.devices.filter { $0.name != star.name }
        if !others.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 10) { ForEach(others) { RoomCard(device: $0) } }
                    .padding(.horizontal, 20)
            }
            .frame(height: 112)
            .padding(.top, 14)
        }
    }
}

extension ToolbarContent {
    /// iOS 26 会给每个按钮加玻璃底；标题、自己带底的按钮不要
    @ToolbarContentBuilder func plainBackground(_ plain: Bool) -> some ToolbarContent {
        if #available(iOS 26.0, *) { self.sharedBackgroundVisibility(plain ? .hidden : .automatic) } else { self }
    }
}

/// 大图
private struct Hero: View {
    let star: Device
    let visit: Visit?
    @State private var sharp: (id: String, image: UIImage)?

    var body: some View {
        let d = visit?.device ?? star
        NavigationLink(value: Route.device(d.name, at: visit?.event.name)) {
            ZStack {
                if let v = visit {
                    EventPicture(event: v.event)
                    if let i = sharp?.id == v.id ? sharp?.image : SharpImages.cached(v) { Picture(i).transition(.opacity) }
                } else {
                    LivePicture(star)
                }
            }
            .overlay(alignment: .top) { shade(top: true) }
            .overlay(alignment: .bottom) { shade(top: false) }
            .overlay(alignment: .bottom) { words(d).padding(.leading, 22).padding(.trailing, 20).padding(.bottom, 50) }
            .background(Theme.deep)
            .clipped()
            .contentShape(Rectangle())
        }
        .buttonStyle(HeroStyle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("hero")
        .task(id: visit?.id) {
            guard let v = visit, let i = await SharpImages.load(v), !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.35)) { sharp = (v.id, i) }
        }
    }

    /// 上下各压暗一段，字才看得清。放在 overlay 里：小屏幕上比画面高也不会把画面撑大
    private func shade(top: Bool) -> some View {
        let c = Color(uiColor: UIColor(hex: 0x06122c))
        let stops: [Gradient.Stop] = top ? [.init(color: c.opacity(0.6), location: 0), .init(color: .clear, location: 1)]
            : [.init(color: .clear, location: 0), .init(color: c.opacity(0.62), location: 0.56), .init(color: c.opacity(0.86), location: 1)]
        return LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
            .frame(height: top ? 150 : 270).allowsHitTesting(false)
    }

    private func words(_ d: Device) -> some View {
        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                TimelineView(.periodic(from: .now, by: 5)) { t in
                    Text(Format.time.string(from: visit?.event.at ?? (Demo.on ? Demo.now : t.date)))
                        .font(.system(size: 72, weight: .bold)).monospacedDigit().tracking(-2.5)
                        .lineLimit(1).minimumScaleFactor(0.6)
                }
                Text(d.title + (visit.map { $0.event.what(d) } ?? "现在的样子")).font(.title2.weight(.semibold)).lineLimit(2)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, alignment: .leading)
            if let v = visit { PlayPill(text: Format.howLong(v.event.dur).isEmpty ? "看录像" : Format.howLong(v.event.dur), height: 56) }
            else { PlayPill(text: "进去看", height: 56, play: false) }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }
}

private struct HeroStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label.brightness(configuration.isPressed ? -0.06 : 0) }
}

/// 今天的几次，最后一个是「现在」
private struct Strip: View {
    let star: Device
    let visits: [Visit]
    let current: Visit?
    let pick: (String) -> Void

    var body: some View {
        // 只有两三个的时候摊开，占满一行
        let few = visits.count <= 2
        ScrollViewReader { p in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(visits) { v in
                        cell(v.id, on: current?.id == v.id, text: Format.time.string(from: v.event.at), few: few,
                             label: "\(Format.time.string(from: v.event.at))，\(v.device.title)\(v.event.what(v.device))") { EventPicture(event: v.event) }
                    }
                    cell("now", on: current == nil, text: "现在", few: few, label: "现在") { LivePicture(star) }
                }
                .padding(.horizontal, 20).padding(.vertical, 8)
            }
            .onAppear { p.scrollTo(current?.id ?? "now", anchor: .center) }
            .onChange(of: current?.id) { withAnimation { p.scrollTo(current?.id ?? "now", anchor: .center) } }
            .onChange(of: visits.count) { p.scrollTo(current?.id ?? "now", anchor: .center) }
        }
    }

    private func cell<P: View>(_ id: String, on: Bool, text: String, few: Bool, label: String, @ViewBuilder _ pic: () -> P) -> some View {
        Button { Haptics.select(); withAnimation(.easeOut(duration: 0.2)) { pick(id) } } label: {
            VStack(spacing: 9) {
                pic()
                    .frame(width: few ? 132 : 109, height: few ? 74 : 62)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay {
                        if on { RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Theme.accent, lineWidth: 3).padding(-4.5) }
                    }
                Text(text).font(.footnote.weight(on ? .bold : .medium)).monospacedDigit()
                    .foregroundStyle(on ? Theme.text : Theme.muted)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id(id)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("strip-" + id)
    }
}
