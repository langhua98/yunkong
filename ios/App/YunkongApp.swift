import SwiftUI

// 小橘云控：单独的 iPhone 云控 App，照苹果的设计规范做成监控控制台。
// 下面三个标签：控制台（每台设备一张卡片）、事件（所有指令和回执）、设置。
// 设备页、实时画面从控制台点进去（实时画面全屏盖住标签栏）。
@main
struct YunkongApp: App {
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

struct RootView: View {
    @State private var tab: AppTab = Demo.startTab
    @State private var path: [Device] = Demo.startPath

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack(path: $path) {
                ConsoleView(goSettings: { tab = .settings })
                    .navigationDestination(for: Device.self) { d in DeviceDetailView(name: d.name) }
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
    }
}
