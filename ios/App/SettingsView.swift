import SwiftUI

// 设置（第三个标签）：小橘云盘（地址、令牌、试一下）、口令、首页放大看哪台、设备（加、改、排顺序、删）、最近做过的、关于。

struct SettingsView: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var devices: DeviceStore
    @State private var checking = false
    @State private var result = ""
    @State private var good = false
    @State private var adding = false
    @State private var sorting = false
    @State private var editing: Device?
    @AppStorage("tilePreview") private var tiles = "always"
    @AppStorage("star") private var star = ""

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                cloud
                SetGroup(title: "口令", help: "要和设备上填的一样，不一样它不听。哪台的口令不同，就在那台的「改名字和口令」里单独填。监控、门铃没单独填就用 0。") {
                    Row { SecureField("空着就是 0", text: $store.remotePair).plainInput().accessibilityLabel("口令") }
                }
                homeGroup
                deviceGroup
                SetGroup(title: "记录") { LinkRow(title: "最近做过的", route: .events("")) }
                SetGroup(title: "关于") {
                    InfoRow(title: "版本", value: version)
                    Link(destination: URL(string: "https://github.com/langhua98/yunkong")!) { Row { Text("源码（GitHub）"); ChevronTail() } }
                        .buttonStyle(RowStyle())
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 28)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle("设置")
        .sheet(isPresented: $adding) { DeviceEditor(editing: nil) }
        .sheet(item: $editing) { DeviceEditor(editing: $0) }
        .sheet(isPresented: $sorting) { DeviceSorter() }
    }

    private var cloud: some View {
        SetGroup(title: "小橘云盘", help: "地址空着就用家里的电脑。令牌在小橘云盘网页的「AI 助手」里建，要有上传权限，不然看不了实时画面。令牌和口令只存在这部手机的钥匙串里。") {
            Row {
                VStack(alignment: .leading, spacing: 4) {
                    Text("地址").font(.footnote).foregroundStyle(Theme.muted)
                    TextField("空着就用家里的电脑", text: Demo.on ? .constant("https://cloud.example.com") : $store.cloudURL).keyboardType(.URL).plainInput().accessibilityLabel("云盘地址")
                }
                .padding(.vertical, 4)
            }
            Row {
                VStack(alignment: .leading, spacing: 4) {
                    Text("令牌").font(.footnote).foregroundStyle(Theme.muted)
                    SecureField("xa_ 令牌", text: Demo.on ? .constant("xa_demo_token") : $store.cloudToken).plainInput().accessibilityLabel("云盘令牌")
                }
                .padding(.vertical, 4)
            }
            Button { Haptics.tap(); Task { await check() } } label: {
                Row(color: Theme.accent) {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                    Text(checking ? "正在试…" : "试一下")
                    Spacer()
                    if checking { ProgressView() }
                }
            }
            .buttonStyle(RowStyle())
            .disabled(checking || (!store.ready && !Demo.on))
            if !result.isEmpty { NoteRow(text: result, color: good ? Theme.accent : Theme.bad) }
        }
    }

    private var homeGroup: some View {
        SetGroup(title: "首页", help: "小画面自动播低清晰度的实时画面，不带声音；离开首页、App 退到后台就停。快没电又没插电的不自动播，省它的电。选「不播」就只显示上次的画面。") {
            Row {
                Text("放大看哪台")
                Spacer(minLength: 8)
                Menu {
                    Picker("放大看哪台", selection: Binding(get: { devices.star?.name ?? "" }, set: { star = $0 })) {
                        ForEach(devices.devices.filter(\.kind.hasVideo)) { Text($0.title).tag($0.name) }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(devices.star?.title ?? "还没有设备")
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundStyle(Theme.muted)
                }
            }
            Row {
                ViewThatFits(in: .horizontal) {
                    HStack { Text("小画面自动播").fixedSize(); Spacer(minLength: 8); modes }
                    VStack(alignment: .leading, spacing: 8) { Text("小画面自动播"); modes }
                }
            }
        }
    }

    private var modes: some View {
        Seg(options: [("always", "一直播"), ("wifi", "只在 Wi-Fi 下"), ("off", "不播")], value: tiles) { tiles = $0 }
    }

    private var deviceGroup: some View {
        SetGroup(title: "设备", help: "点一台可以改名字、口令，也能删掉。") {
            ForEach(devices.devices) { d in
                Button { Haptics.tap(); editing = d } label: {
                    Row {
                        KindIcon(kind: d.kind)
                        Titled(title: d.title, sub: d.kind.short + (d.alias.isEmpty ? "" : " · " + d.name))
                        ChevronTail()
                    }
                }
                .buttonStyle(RowStyle())
            }
            GoRowAccent(symbol: "plus", title: "添加设备") { adding = true }
            if devices.devices.count > 1 { GoRowAccent(symbol: "arrow.up.arrow.down", title: "排顺序") { sorting = true } }
        }
    }

    private var version: String {
        let i = Bundle.main.infoDictionary
        return "\(i?["CFBundleShortVersionString"] as? String ?? "?")（构建 \(i?["CFBundleVersion"] as? String ?? "?")）"
    }

    /// 读一下云盘根目录：能读就说明地址和令牌都对
    @MainActor private func check() async {
        if Demo.on { good = true; result = "连上了"; return }
        checking = true
        defer { checking = false }
        let base = store.cloudURL.trimmingCharacters(in: .whitespaces).isEmpty ? Store.defaultCloudURL : store.cloudURL
        do {
            _ = try await CloudFiles(base: base, readToken: store.cloudToken, writeToken: store.cloudToken).list("/", limit: 1)
            let before = devices.devices.count
            await devices.discover()
            let n = devices.devices.count - before
            good = true
            result = n > 0 ? "连上了，找到 \(n) 台在用的设备，已经放进「家里」" : "连上了"
            Haptics.success()
        } catch {
            good = false
            result = "连不上：" + ((error as? PushError)?.message ?? error.localizedDescription)
            Haptics.error()
        }
    }
}

private struct GoRowAccent: View {
    let symbol: String
    let title: String
    let action: () -> Void
    var body: some View {
        Button { Haptics.tap(); action() } label: {
            Row(color: Theme.accent) { Image(systemName: symbol).frame(width: 34); Text(title); Spacer(minLength: 0) }
        }
        .buttonStyle(RowStyle())
    }
}

struct KindIcon: View {
    let kind: DeviceKind
    var body: some View {
        Image(systemName: kind.symbol).font(.system(size: 16, weight: .medium)).foregroundStyle(Theme.accent)
            .frame(width: 34, height: 34).background(Theme.tint, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }
}

extension View {
    func plainInput() -> some View { textInputAutocapitalization(.never).autocorrectionDisabled() }
}

/// 拖着排首页上的顺序
private struct DeviceSorter: View {
    @EnvironmentObject private var devices: DeviceStore
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                ForEach(devices.devices) { d in HStack(spacing: 12) { KindIcon(kind: d.kind); Text(d.title) } }
                    .onMove { devices.move(from: $0, to: $1) }
                    .listRowBackground(Theme.card)
            }
            .environment(\.editMode, .constant(.active))
            .scrollContentBackground(.hidden)
            .background(Theme.bg.ignoresSafeArea())
            .navigationTitle("排顺序")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: 添加 / 编辑设备

struct DeviceEditor: View {
    /// nil = 添加
    let editing: Device?
    @EnvironmentObject private var devices: DeviceStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var alias = ""
    @State private var kind: DeviceKind = .android
    @State private var pair = ""
    @State private var loaded = false
    @State private var deleting = false

    init(editing: Device?) { self.editing = editing }

    private var trimmed: String { name.trimmingCharacters(in: .whitespaces) }
    private var duplicate: Bool { editing == nil && devices.device(trimmed) != nil }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    if editing == nil {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) { ForEach(["A", "B", "C", "D", "监控", "前门"], id: \.self) { quick($0) } }
                        }
                        .scrollClipDisabled()
                    }
                    SetGroup(title: "名字", help: "设备名要和那台设备上填的一样：安卓是 A～D，在它的 App 里选；家里电脑接的监控叫「监控」，门铃叫「前门」。好认的名字随便起，页面上就显示它。") {
                        if editing == nil {
                            Row { TextField("设备名，比如 A、监控", text: $name).plainInput().onChange(of: name) { kind = DeviceKind.guess(trimmed) } }
                        } else { InfoRow(title: "设备名", value: name) }
                        Row { TextField("起个好认的名字，比如 客厅", text: $alias) }
                        if duplicate { NoteRow(text: "已经有「\(trimmed)」了。", color: Theme.bad) }
                    }
                    SetGroup(title: "口令", help: "和这台设备上填的一样。各台口令不同时才要单独填。") {
                        Row { SecureField(kind == .camera ? "空着就是 0" : "空着就用设置里的口令", text: $pair).plainInput().accessibilityLabel("这台的口令") }
                    }
                    SetGroup(title: "类型") {
                        ForEach(DeviceKind.allCases) { k in
                            Button { Haptics.select(); kind = k } label: {
                                Row {
                                    KindIcon(kind: k)
                                    Text(k.title)
                                    Spacer(minLength: 8)
                                    if k == kind { Image(systemName: "checkmark").font(.system(size: 16, weight: .bold)).foregroundStyle(Theme.accent) }
                                }
                            }
                            .buttonStyle(RowStyle())
                            .accessibilityAddTraits(k == kind ? .isSelected : [])
                        }
                    }
                    if editing != nil { SoftButton(text: "从家里删掉", bad: true, block: true) { deleting = true }.padding(.top, 6) }
                }
                .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 28)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.bg.ignoresSafeArea())
            .navigationTitle(editing == nil ? "添加设备" : "编辑设备")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(editing == nil ? "添加" : "保存") { save() }.disabled(trimmed.isEmpty || duplicate)
                }
            }
            .confirmationDialog("从家里删掉「\(editing?.title ?? "")」？", isPresented: $deleting, titleVisibility: .visible) {
                Button("删掉", role: .destructive) { if let e = editing { dismiss(); devices.remove(e.name) } }
            } message: { Text("只是从这个 App 里删掉，那台设备上什么都不会变。") }
            .onAppear {
                guard !loaded else { return }
                loaded = true
                if let e = editing { name = e.name; alias = e.alias; kind = e.kind; pair = Store.shared.ownPair(e.name) }
            }
        }
    }

    private func quick(_ n: String) -> some View {
        let used = devices.device(n) != nil
        return SoftButton(text: n, solid: trimmed == n) { name = n; kind = DeviceKind.guess(n) }.disabled(used).opacity(used ? 0.4 : 1)
    }

    private func save() {
        Haptics.success()
        let d = Device(name: trimmed, alias: alias.trimmingCharacters(in: .whitespaces), kind: kind)
        if editing == nil { devices.add(d) } else { devices.update(d) }
        Store.shared.setOwnPair(pair, for: d.name)
        dismiss()
    }
}
