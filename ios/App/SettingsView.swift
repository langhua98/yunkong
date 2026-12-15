import SwiftUI

// 设置：云盘地址、令牌、配对口令，加一个「试一下」看令牌能不能用。
struct SettingsView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var checking = false
    @State private var result = ""
    @State private var resultOK = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(Store.defaultCloudURL, text: $store.cloudURL)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("xa_ 令牌", text: $store.cloudToken)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button {
                        Haptics.tap()
                        Task { await check() }
                    } label: {
                        HStack {
                            Text(checking ? "正在试…" : "试一下")
                            if checking { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(checking || !store.ready)
                    if !result.isEmpty {
                        Text(result).font(.footnote).foregroundStyle(resultOK ? Theme.green : Theme.redText)
                    }
                } header: {
                    Text("小橘云盘")
                } footer: {
                    Text("地址空着就用家里电脑（\(Store.defaultCloudURL)）。令牌要有上传权限：实时画面要连直播通道。令牌存在钥匙串里。")
                }
                .listRowBackground(Theme.card)

                Section {
                    SecureField("配对口令（空着 = 0）", text: $store.remotePair)
                } header: {
                    Text("配对口令")
                } footer: {
                    Text("要和被控端（法莉娅、Vania、家里电脑的监控桥接）填的一样，不一样它会拒绝。")
                }
                .listRowBackground(Theme.card)

                Section("关于") {
                    LabeledContent("版本", value: version)
                    Link("源码：github.com/langhua98/yunkong", destination: URL(string: "https://github.com/langhua98/yunkong")!)
                }
                .listRowBackground(Theme.card)
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
    }

    private var version: String {
        let i = Bundle.main.infoDictionary
        let v = i?["CFBundleShortVersionString"] as? String ?? "?"
        let b = i?["CFBundleVersion"] as? String ?? "?"
        return "\(v)（构建 \(b)）"
    }

    /// 读一下云盘根目录：能读就说明地址和令牌都对
    @MainActor private func check() async {
        checking = true
        defer { checking = false }
        let base = store.cloudURL.trimmingCharacters(in: .whitespaces).isEmpty ? Store.defaultCloudURL : store.cloudURL
        let cf = CloudFiles(base: base, readToken: store.cloudToken, writeToken: store.cloudToken)
        do {
            _ = try await cf.list("/", limit: 1)
            resultOK = true
            result = "连上了"
            Haptics.success()
        } catch {
            resultOK = false
            result = (error as? PushError)?.message ?? error.localizedDescription
            Haptics.error()
        }
    }
}
