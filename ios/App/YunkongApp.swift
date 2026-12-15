import SwiftUI

// 小橘云控：单独的 iPhone 云控 App。
// 云控页面（Remote/）和小橘推送「工具 → 云控」是同一份代码；这里只加了入口、设置（App/）。
@main
struct YunkongApp: App {
    @StateObject private var store = Store.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .tint(Theme.orange)
        }
    }
}

struct RootView: View {
    @EnvironmentObject var store: Store
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            Group {
                if store.ready {
                    RemoteControlView()
                } else {
                    welcome
                }
            }
            .navigationTitle("小橘云控")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { Haptics.tap(); showSettings = true } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("设置")
                }
            }
        }
        .sheet(isPresented: $showSettings) { SettingsView().environmentObject(store) }
    }

    /// 还没填令牌：先去设置
    private var welcome: some View {
        VStack(spacing: 16) {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .font(.system(size: 48)).foregroundStyle(Theme.orange)
            Text("先连上小橘云盘").font(.title3.bold()).foregroundStyle(Theme.text)
            Text("填云盘地址和 xa_ 令牌（要有上传权限，在小橘云盘网页「AI 助手」里建）。填好就能控制法莉娅、Vania 和家里的监控。")
                .font(.subheadline).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
            Button { Haptics.tap(); showSettings = true } label: {
                Text("去设置").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bg)
    }
}
