import SwiftUI

// 小橘云控：单独的 iPhone 云控 App。
// 下面三个标签：家里（刚才谁来过、现在的画面）、动态（每一台的谁来过、哪儿有动静）、设置。
// 点设备、点某一次，都进设备页（App/DevicePage.swift）；全屏盖住标签栏。
@main
struct YunkongApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = Store.shared
    @StateObject private var devices = DeviceStore.shared
    @StateObject private var events = EventStore.shared

    init() { Demo.setClock(); Demo.setDefaults() }   // 只在演示模式里有用

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .environmentObject(devices)
                .environmentObject(events)
                .tint(Theme.accent)
        }
    }
}

enum AppTab: Hashable { case home, feed, settings }

enum Route: Hashable {
    /// at：打开就放这一段；nil = 看现在
    case device(String, at: String? = nil)
    case deviceSet(String)
    /// 门铃只看哪些地方
    case zones(String)
    /// 安卓的「有人来就录」
    case monitor(String)
    /// 只看一台的动态
    case feed(String)
    /// 最近做过的，"" = 每一台的
    case events(String)
}

struct RootView: View {
    @Environment(\.scenePhase) private var phase
    @State private var tab: AppTab = Demo.startTab
    @State private var home: [Route] = Demo.startPath
    @State private var feed: [Route] = []
    @State private var settings: [Route] = Demo.settingsPath

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack(path: $home) {
                HomeView(goSettings: { tab = .settings }, goFeed: { tab = .feed }) {
                    home.append(.device($0.device.name, at: $0.event.name))
                }.pages($home)
            }
            .tabItem { Label("家里", systemImage: "house.fill") }
            .tag(AppTab.home)

            NavigationStack(path: $feed) {
                FeedView { feed.append(.device($0.device.name, at: $0.event.name)) }.pages($feed)
            }
            .tabItem { Label("动态", systemImage: "clock.arrow.circlepath") }
            .tag(AppTab.feed)

            NavigationStack(path: $settings) { SettingsView().pages($settings) }
                .tabItem { Label("设置", systemImage: "gearshape.fill") }
                .tag(AppTab.settings)
        }
        .toastHost()
        .onAppear { Demo.prepare() }
        // 退到后台把实时画面都停了（省流量、省对方的电），回来再接着播
        .onChange(of: phase) {
            if phase == .background { LiveHub.shared.pauseAll() }
            if phase == .active { LiveHub.shared.resumeAll() }
        }
    }
}

private extension View {
    func pages(_ path: Binding<[Route]>) -> some View {
        navigationDestination(for: Route.self) { PageView(route: $0, path: path) }
    }
}

/// 点进去的每一页
private struct PageView: View {
    let route: Route
    @Binding var path: [Route]
    @EnvironmentObject private var devices: DeviceStore

    var body: some View {
        switch route {
        case .device(let n, let at):
            if let d = devices.device(n) {
                if d.kind.hasVideo { DevicePage(device: d, at: at) } else { DeviceSettings(device: d) { path = [] } }
            } else { gone }
        case .deviceSet(let n): with(n) { d in DeviceSettings(device: d) { path = [] } }
        case .zones(let n): with(n) { ZonesPage(device: $0) }
        case .monitor(let n): with(n) { MonitorSettings(device: $0) }
        case .feed(let n):
            FeedView(only: n) { path.append(.device($0.device.name, at: $0.event.name)) }.toolbar(.hidden, for: .tabBar)
        case .events(let n): EventsView(filter: n.isEmpty ? nil : n)
        }
    }

    @ViewBuilder private func with<V: View>(_ name: String, @ViewBuilder _ page: (Device) -> V) -> some View {
        if let d = devices.device(name) { page(d) } else { gone }
    }

    private var gone: some View { EmptyPage(symbol: "questionmark.circle", title: "这台设备不在家里了", text: "可能刚刚删掉。") }
}
