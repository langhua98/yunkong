import SwiftUI

// 小橘云控：单独的 iPhone 云控 App，照苹果的设计规范做成监控控制台。
// 下面三个标签：控制台（每台设备一张卡片）、事件（所有指令和回执）、设置。
// 设备页、实时画面从控制台点进去（实时画面全屏盖住标签栏）。
@main
struct YunkongApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = Store.shared
    @StateObject private var devices = DeviceStore.shared
    @StateObject private var events = EventStore.shared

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

enum AppTab: Hashable { case console, events, settings }

/// 控制台里往下点：设备页、回放页
enum Route: Hashable {
    case device(String)
    case playback(String)
}

struct RootView: View {
    @Environment(\.scenePhase) private var phase
    @State private var tab: AppTab = Demo.startTab
    @State private var path: [Route] = Demo.startPath

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack(path: $path) {
                ConsoleView(goSettings: { tab = .settings })
                    .navigationDestination(for: Route.self) { r in
                        switch r {
                        case .device(let n): DeviceDetailView(name: n)
                        case .playback(let n): PlaybackView(name: n)
                        }
                    }
            }
            .tabItem { Label("控制台", systemImage: "square.grid.2x2.fill") }
            .tag(AppTab.console)

            NavigationStack { EventsView() }
                .tabItem { Label("事件", systemImage: "list.bullet.rectangle.portrait.fill") }
                .tag(AppTab.events)

            NavigationStack { SettingsView() }
                .tabItem { Label("设置", systemImage: "gearshape.fill") }
                .tag(AppTab.settings)
        }
        .onAppear { Demo.prepare() }
        // 退到后台把实时画面都停了（省流量、省对方的电），回来再接着播
        .onChange(of: phase) {
            if phase == .background { LiveHub.shared.pauseAll() }
            if phase == .active { LiveHub.shared.resumeAll() }
        }
    }
}
