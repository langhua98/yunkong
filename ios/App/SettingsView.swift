import SwiftUI

// 设置（第三个标签）：小橘云盘（地址、令牌、试一下）、配对口令、设备（加、改、排序、删）、关于。
struct SettingsView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var devices: DeviceStore
    @State private var checking = false
    @State private var result = ""
    @State private var resultOK = false
    @State private var adding = false
    @State private var editing: Device?
    @AppStorage("tilePreview") private var tilePreview = "always"

    var body: some View {
        Form {
            Section {
                TextField(Store.defaultCloudURL, text: $store.cloudURL)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("xa_ 令牌", text: Demo.on ? Binding.constant("xa_demo_token") : $store.cloudToken)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button {
                    Haptics.tap()
                    Task { await check() }
                } label: {
                    HStack {
                        Label(checking ? "正在试…" : "试一下", systemImage: "antenna.radiowaves.left.and.right")
                        Spacer()
                        if checking { ProgressView() }
                    }
                }
                .disabled(checking || !store.ready)
                if !result.isEmpty {
                    Label(result, systemImage: resultOK ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(resultOK ? Theme.online : Theme.warning)
                }
            } header: {
                Text("小橘云盘")
            } footer: {
                Text("地址空着就用家里电脑。令牌要有上传权限（实时画面要连直播通道），在小橘云盘网页「AI 助手」里建，存在钥匙串里。")
            }

            Section {
                SecureField("配对口令（空着 = 0）", text: $store.remotePair)
            } header: {
                Text("通用配对口令")
            } footer: {
                Text("要和被控端填的一样，不一样它会拒绝。哪台设备的口令不一样，就在那台设备的「编辑」里单独填；监控没单独填就用 0（家里电脑桥接的默认）。")
            }

            Section {
                Picker("小图实时画面", selection: $tilePreview) {
                    Text("一直播").tag("always")
                    Text("只在 Wi-Fi 下").tag("wifi")
                    Text("不播").tag("off")
                }
            } header: {
                Text("控制台")
            } footer: {
                Text("控制台上每台设备的小图自动播低清晰度的实时画面（不带声音）；离开控制台、App 退到后台就停。电量低、没插电的设备不自动播，省它的电。选「不播」就只显示上次的画面。")
            }

            Section {
                ForEach(devices.devices) { d in
                    Button { editing = d } label: {
                        HStack(spacing: 12) {
                            Image(systemName: d.kind.symbol)
                                .font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                                .frame(width: 30, height: 30)
                                .background(d.kind.tint, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(d.title).foregroundStyle(Theme.text)
                                Text("\(d.kind.short) · 信箱名 \(d.name)").font(.caption).foregroundStyle(Theme.muted)
                            }
                        }
                    }
                }
                .onMove { devices.move(from: $0, to: $1) }
                .onDelete { idx in for i in idx.sorted(by: >) { devices.remove(devices.devices[i].name) } }
                Button { adding = true } label: { Label("添加设备", systemImage: "plus.circle.fill") }
            } header: {
                Text("设备")
            } footer: {
                Text("控制台里卡片的顺序。左滑删除，右上角「编辑」可以拖动排序。")
            }

            Section("关于") {
                LabeledContent("版本", value: version)
                Link(destination: URL(string: "https://github.com/langhua98/yunkong")!) {
                    Label("源码（GitHub）", systemImage: "chevron.left.forwardslash.chevron.right")
                }
            }
        }
        .navigationTitle("设置")
        .toolbar { ToolbarItem(placement: .topBarTrailing) { EditButton() } }
        .sheet(isPresented: $adding) { DeviceEditor(editing: nil) }
        .sheet(item: $editing) { d in DeviceEditor(editing: d) }
    }

    private var version: String {
        let i = Bundle.main.infoDictionary
        let v = i?["CFBundleShortVersionString"] as? String ?? "?"
        let b = i?["CFBundleVersion"] as? String ?? "?"
        return "\(v)（构建 \(b)）"
    }

    /// 读一下云盘根目录：能读就说明地址和令牌都对
    @MainActor private func check() async {
        if Demo.on { resultOK = true; result = "连上了"; return }
        checking = true
        defer { checking = false }
        let base = store.cloudURL.trimmingCharacters(in: .whitespaces).isEmpty ? Store.defaultCloudURL : store.cloudURL
        let cf = CloudFiles(base: base, readToken: store.cloudToken, writeToken: store.cloudToken)
        do {
            _ = try await cf.list("/", limit: 1)
            resultOK = true
            let before = DeviceStore.shared.devices.count
            await DeviceStore.shared.discover()
            let found = DeviceStore.shared.devices.count - before
            result = found > 0 ? "连上了，找到 \(found) 台在用的设备，已经放进控制台" : "连上了"
            Haptics.success()
        } catch {
            resultOK = false
            result = (error as? PushError)?.message ?? error.localizedDescription
            Haptics.error()
        }
    }
}

// MARK: 添加 / 编辑设备

struct DeviceEditor: View {
    /// nil = 添加
    let editing: Device?
    @EnvironmentObject var devices: DeviceStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var alias = ""
    @State private var kind: DeviceKind = .android
    @State private var pair = ""
    @State private var loaded = false

    private var trimmed: String { name.trimmingCharacters(in: .whitespaces) }
    private var duplicate: Bool { editing == nil && devices.device(trimmed) != nil }

    var body: some View {
        NavigationStack {
            Form {
                if editing == nil {
                    Section {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                quick("A"); quick("B"); quick("C"); quick("D"); quick("监控")
                            }
                            .padding(.vertical, 4)
                        }
                    } header: {
                        Text("常用")
                    }
                }
                Section {
                    if editing == nil {
                        TextField("设备名（比如 A、监控）", text: $name)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .onChange(of: name) { if editing == nil { kind = DeviceKind.guess(trimmed) } }
                    } else {
                        LabeledContent("设备名", value: name)
                    }
                    TextField("显示名（可以不填，比如「客厅」）", text: $alias)
                } header: {
                    Text("名字")
                } footer: {
                    if duplicate {
                        Text("控制台里已经有「\(trimmed)」了。").foregroundStyle(Theme.warning)
                    } else {
                        Text("设备名要和被控端填的一样：法莉娅（安卓）是 A～D，在它的 App 里选；家里电脑接的监控叫「监控」。")
                    }
                }
                Section {
                    SecureField(kind == .camera ? "空着 = 0" : "空着 = 用设置里的通用口令", text: $pair)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                } header: {
                    Text("这台的配对口令")
                } footer: {
                    Text("和这台被控端填的一样。各台口令不同时在这里单独填。")
                }
                Section("类型") {
                    Picker("类型", selection: $kind) {
                        ForEach(DeviceKind.allCases) { k in
                            Label(k.title, systemImage: k.symbol).tag(k)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
            }
            .navigationTitle(editing == nil ? "添加设备" : "编辑设备")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(editing == nil ? "添加" : "保存") { save() }
                        .disabled(trimmed.isEmpty || duplicate)
                }
            }
            .onAppear {
                guard !loaded else { return }
                loaded = true
                if let e = editing { name = e.name; alias = e.alias; kind = e.kind; pair = Store.shared.ownPair(e.name) }
                if Demo.screen == "add" && editing == nil { name = "监控2"; alias = "车库"; kind = .camera }
            }
        }
    }

    private func quick(_ n: String) -> some View {
        let used = devices.device(n) != nil
        return Button {
            Haptics.select(); name = n; kind = DeviceKind.guess(n)
        } label: {
            Text(n)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(trimmed == n ? Theme.accent : Theme.fill, in: Capsule())
                .foregroundStyle(trimmed == n ? Color.white : (used ? Theme.faint : Theme.text))
        }
        .buttonStyle(.plain)
        .disabled(used)
    }

    private func save() {
        Haptics.success()
        let d = Device(name: trimmed, alias: alias.trimmingCharacters(in: .whitespaces), kind: kind)
        if editing == nil { devices.add(d) } else { devices.update(d) }
        Store.shared.setOwnPair(pair, for: d.name)
        dismiss()
    }
}
