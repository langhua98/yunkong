import SwiftUI

// 家里（第一个标签）：每台一个小窗，直接播实时画面；点进去才是控制。下面是今天谁来过。
// 正常的什么都不写，不对劲才出黄标签。

struct HomeView: View {
    let goSettings: () -> Void
    let goFeed: () -> Void
    let open: (Visit) -> Void
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var devices: DeviceStore
    @ObservedObject private var hub = RecordHub.shared
    @State private var adding = false
    @State private var turning = false

    init(goSettings: @escaping () -> Void, goFeed: @escaping () -> Void, open: @escaping (Visit) -> Void) {
        self.goSettings = goSettings; self.goFeed = goFeed; self.open = open
    }

    var body: some View {
        ScrollView {
            if !store.ready && !Demo.on {
                EmptyPage(symbol: "icloud.slash", title: "还没连上小橘云盘", text: "填好云盘令牌，家里在用的设备会自己出现。",
                          button: "去填令牌", action: goSettings).padding(.top, 60)
            } else if devices.devices.isEmpty {
                EmptyPage(symbol: "house", title: "还没有设备", text: "家里在用的设备会自己出现，也可以自己添加。",
                          button: "添加设备") { adding = true }.padding(.top, 60)
            } else {
                VStack(spacing: 12) {
                    windows
                    today
                }
                .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 24)
            }
        }
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle("家里")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { refresh() } label: { BarIcon(symbol: "arrow.clockwise", angle: turning ? 360 : 0) }
                    .accessibilityLabel("刷新")
                Button { Haptics.tap(); adding = true } label: { BarIcon(symbol: "plus") }
                    .accessibilityLabel("添加设备")
            }
        }
        .refreshable {
            refresh()
            try? await Task.sleep(nanoseconds: 700_000_000)
        }
        .sheet(isPresented: $adding) { DeviceEditor(editing: nil) }
        // 一打开就去云盘找在用的设备，不用一台台绑定；令牌刚填好也再找一次
        .task(id: store.cloudToken) { await devices.discover() }
        .task(id: devices.recorders.map(\.name)) {
            // 开着的时候每分钟看一次有没有人来
            while !Task.isCancelled {
                hub.fresh(devices.recorders, 20)
                try? await Task.sleep(nanoseconds: 60_000_000_000)
            }
        }
        .onAppear { if Demo.screen == "add" { adding = true } }
    }

    /// 单数的时候第一台占一整行，下面两台一行，正好排满；只有一两台就都占一整行
    @ViewBuilder private var windows: some View {
        let all = devices.devices, big = all.count < 3 ? all.count : all.count % 2
        ForEach(all.prefix(big)) { WindowCard(device: $0, big: true) }
        if all.count > big {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(all.dropFirst(big)) { WindowCard(device: $0, big: false) }
            }
        }
    }

    /// 今天的几次，最多 4 张，来人的排前面；点一下直接放。首页只放认得出的，光线、树影那些去「动态」里看
    @ViewBuilder private var today: some View {
        let from = Calendar.current.startOfDay(for: Date())
        let all = devices.recorders.flatMap { d in Visit.group(d, hub.of(d.name).events.filter { $0.at >= from }) }.sorted { $0.from > $1.from }
        if !all.isEmpty {
            let good = all.filter(\.event.isKnown)
            let show = Array((good.filter(\.event.isPerson) + good.filter { !$0.event.isPerson }).prefix(4))
            DayHead(title: "今天", sub: all.summary) {
                Button { Haptics.tap(); goFeed() } label: { MoreLabel(text: "看全部") }.buttonStyle(.plain)
            }
            .padding(.top, 6)
            if show.isEmpty {
                Text("今天没看到有人").foregroundStyle(Theme.muted).frame(maxWidth: .infinity, alignment: .leading)
            } else {
                EventGrid(gap: 12) {
                    ForEach(show) { v in EventCard(visit: v, who: true) { Haptics.tap(); open(v) } }
                }
            }
        }
    }

    private func refresh() {
        Haptics.tap()
        guard store.ready else { goSettings(); return }
        withAnimation(.easeInOut(duration: 0.7)) { turning = true } completion: { turning = false }
        hub.fresh(devices.recorders, 0)
        devices.refreshAll()
        LiveHub.shared.retryFailed()
        Task { await devices.discover() }
    }
}

/// 顶上一条里的图标。画面上的（dark）用白的，不然看不清。iOS 26 系统自己加玻璃底，老系统在画面上自己加一个
struct BarIcon: View {
    let symbol: String
    var dark = false
    var angle = 0.0

    var body: some View {
        let icon = Image(systemName: symbol).rotationEffect(.degrees(angle))
        if #available(iOS 26.0, *) {
            icon.foregroundStyle(dark ? Color.white : Theme.accent)
        } else if dark {
            icon.font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 36, height: 36).contentShape(Circle())
                .glass(Circle(), interactive: true)
        } else { icon }
    }
}
