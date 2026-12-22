import SwiftUI
import UIKit

// 安卓的「有人来」：移动侦测和声音监听的设置。录下来的在「动态」和它的设备页里看。
// 开关马上发；别的改完点「保存设置」一起发。

struct MonitorSettings: View {
    let device: Device
    @StateObject private var m = RemoteMonitor()
    @State private var dirty = false
    @State private var picking = false

    init(device: Device) { self.device = device }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                motion
                how
                sound
            }
            .padding(.horizontal, 16).padding(.bottom, 28)
        }
        .plainPage("有人来")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if m.busy { ProgressView() } else {
                    Button { Task { await m.refresh() } } label: { Image(systemName: "arrow.clockwise") }.accessibilityLabel("刷新")
                }
            }
        }
        .refreshable { await m.refresh() }
        .task { m.use(device.name); if Demo.on { m.demo([]) } else { await m.refresh() } }
        .sheet(isPresented: $picking) { RegionSheet(monitor: m) { save() } }
    }

    private func set<T>(_ kp: ReferenceWritableKeyPath<RemoteMonitor, T>, _ v: T) { m[keyPath: kp] = v; dirty = true }
    private func save() { Task { await m.save(); if m.note.isEmpty || !m.note.contains("没") { dirty = false } } }

    private var motion: some View {
        SetGroup(title: "有动静", help: "那台手机自己看着：有动静就录（前几秒也在里面），先存在手机上，再慢慢传到云盘，同时发 Telegram 提醒。还会认出是人、猫、狗还是车。那台手机要一直插着电。") {
            SwitchRow(title: "有动静就录", on: m.on, disabled: !m.loaded) { await m.save(turnOn: $0) }
            let lines = [m.statusLine, m.engineLine, m.telegram, m.backup].filter { !$0.isEmpty }
            if !lines.isEmpty { NoteRow(text: lines.joined(separator: "\n")) }
            if !m.note.isEmpty { NoteRow(text: m.note, color: Theme.accent) }
        }
    }

    private var how: some View {
        SetGroup(title: "怎么录") {
            SliderRow(title: "灵敏度", value: m.sensitivity, range: 1...100, step: 1) { set(\.sensitivity, $0) }
            GoRow(title: m.regions.isEmpty ? "只看画面的一部分" : "只看 \(m.regions.count) 个区域", value: m.regions.isEmpty ? "现在看整个画面" : "") { picking = true }
            SwitchRow(title: "省电", sub: m.eco ? "没动静时相机每秒只看 4 帧、不录像，有动静才开始录（动静前只留几张画面，最多 3 秒）。安卓 0.14 以上。"
                      : "编码器一直开着，能录到动静前 \(m.pre) 秒，但费电得多，要一直插着电。", on: m.eco) { set(\.eco, $0) }
            if m.eco && m.hasEngine {
                Row {
                    VStack(alignment: .leading, spacing: 8) {
                        Seg(options: [("kotlin", "Kotlin 基准"), ("native", "C++ 省电"), ("ab", "两个对比")], value: m.engine, wide: true) { set(\.engine, $0) }
                        Text(["native": "C++ 超低功耗版：没动静时每秒只看 2 帧，有变化升到 4 帧、连续 3 帧才算，误报少。安卓 0.29 以上。",
                              "ab": "两个引擎看同一帧，按 C++ 的结果录像，状态里记下两个哪里不一样（用来比漏检和误报）。"][m.engine]
                             ?? "原来的版本：没动静时每秒看 4 帧、连续 2 帧算动。").font(.footnote).foregroundStyle(Theme.muted)
                    }
                    .padding(.vertical, 6)
                }
            }
            StepperRow(title: m.eco ? "动静前留 \(min(m.pre, 3)) 秒画面" : "动静前录 \(m.pre) 秒", value: m.pre, range: 0...10) { set(\.pre, $0) }
            StepperRow(title: "动静停了再录 \(m.post) 秒", value: m.post, range: 5...120, step: 5) { set(\.post, $0) }
            SwitchRow(title: "录声音", on: m.audio) { set(\.audio, $0) }
            SwitchRow(title: "Telegram 提醒（带截图）", on: m.notify) { set(\.notify, $0) }
            if m.notify {
                SwitchRow(title: "只在认出人时提醒", sub: m.objects.isEmpty ? "那台手机的安装包不带识别模型（或版本低于 0.12），开了也照常提醒"
                          : "猫、狗、车这些照样录，只是不发提醒", on: m.people) { set(\.people, $0) }
                StepperRow(title: "两次提醒至少隔 \(m.cooldown) 分钟", value: m.cooldown, range: 0...60) { set(\.cooldown, $0) }
            }
            SwitchRow(title: "慢慢备份到云盘", on: m.upload) { set(\.upload, $0) }
            Row { Text("镜头"); Spacer(minLength: 8); Seg(options: [("back", "后置"), ("front", "前置")], value: m.lens) { set(\.lens, $0) } }
            Row { Text("清晰度"); Spacer(minLength: 8); Seg(options: [(480, "标准"), (640, "高清"), (960, "超清")], value: m.width) { set(\.width, $0) } }
            Row { saveButton(dirty ? "保存设置（改了还没保存）" : "保存设置") }
        }
    }

    private var sound: some View {
        SetGroup(title: "有声音", help: "平时只听不录，只算音量；有声音才录一段（只录声音，不开相机），录好的在「动态」里也能看到。冰箱、风扇这种一直响的声音，响一会儿就不算了。麦克风一直开着比较费电，那台手机要一直插着电。") {
            SwitchRow(title: "有声音就录", sub: m.loaded && !m.hasSound ? "那台手机的小橘遥控要更新到安卓 0.41 以上才有。" : "",
                      on: m.sound, disabled: !m.loaded || !m.hasSound) { await m.save(soundOn: $0) }
            if !m.soundLine.isEmpty { NoteRow(text: m.soundLine) }
            if m.hasSound {
                SliderRow(title: "灵敏度", value: m.soundSens, range: 1...100, step: 1) { set(\.soundSens, $0) }
                StepperRow(title: "有声音前留 \(m.soundPre) 秒", value: m.soundPre, range: 0...10) { set(\.soundPre, $0) }
                StepperRow(title: "安静 \(m.soundPost) 秒后停", value: m.soundPost, range: 5...120, step: 5) { set(\.soundPost, $0) }
                SwitchRow(title: "Telegram 提醒", sub: "录到一段就发一句话（不带录音），两次至少隔 \(m.cooldown) 分钟。", on: m.soundNotify) { set(\.soundNotify, $0) }
                Row { saveButton("保存") }
            }
        }
    }

    private func saveButton(_ t: String) -> some View {
        SoftButton(text: m.busy ? "请稍等…" : t, solid: dirty, block: true, action: save).disabled(!m.loaded || m.busy)
    }
}

/// 只看哪几块：先让对方拍一张，在图上拖方框（最多 4 块）
private struct RegionSheet: View {
    @ObservedObject var monitor: RemoteMonitor
    let save: () -> Void
    @State private var image: UIImage?
    @State private var rects: [CGRect] = []
    @State private var asking = false
    @Environment(\.dismiss) private var dismiss

    init(monitor: RemoteMonitor, save: @escaping () -> Void) { self.monitor = monitor; self.save = save }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                BoxEditor(image: image, most: 4, rects: $rects).frame(maxHeight: 460).frame(maxWidth: .infinity)
                Text(asking ? "让对方拍一张…" : image == nil ? (monitor.note.isEmpty ? "拿不到画面" : monitor.note)
                     : "在图上拖出要看的地方（最多 4 块），点 × 删掉。不框 = 看整个画面。").font(.footnote).foregroundStyle(Theme.muted)
                HStack {
                    SoftButton(text: "再拍一张") { take() }.disabled(asking)
                    SoftButton(text: "全部清掉", bad: true) { rects = [] }.disabled(rects.isEmpty)
                    Spacer()
                    SoftButton(text: "保存", solid: true) { monitor.regions = rects; dismiss(); save() }
                }
                Spacer(minLength: 0)
            }
            .padding(16)
            .background(Theme.bg.ignoresSafeArea())
            .navigationTitle("只看这些地方")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
        .interactiveDismissDisabled()
        .onAppear { rects = monitor.regions; if image == nil { take() } }
    }

    private func take() {
        asking = true
        Task {
            let i = Demo.on ? Demo.room(1) : await monitor.snapshot()
            if let i { image = i }
            asking = false
        }
    }
}
