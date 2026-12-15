import SwiftUI
import UIKit

// 事件（第二个标签）：所有设备发出去的指令和回执，按天分组，最新的在上面；带照片的有小图。
// 从设备页「全部记录」进来时只看那一台。
struct EventsView: View {
    var filter: String?
    @EnvironmentObject var events: EventStore
    @EnvironmentObject var devices: DeviceStore
    @ObservedObject private var control = RemoteControl.shared
    @State private var device: String?
    @State private var confirmClear = false
    @State private var selected: ConsoleEvent?

    private var target: String? { filter ?? device }

    private struct Day: Identifiable {
        let title: String
        var items: [ConsoleEvent]
        var id: String { title }
    }

    private var days: [Day] {
        var out: [Day] = []
        for e in events.list(for: target) {
            let t = Format.dayTitle(e.date)
            if out.last?.title == t { out[out.count - 1].items.append(e) } else { out.append(Day(title: t, items: [e])) }
        }
        return out
    }

    var body: some View {
        let running = control.pending.filter { target == nil || $0.target == target }
        let groups = days
        List {
            if !running.isEmpty {
                Section("正在执行") {
                    ForEach(running) { p in
                        PendingRow(command: p, deviceTitle: title(p.target))
                    }
                }
            }
            ForEach(groups) { g in
                Section(g.title) {
                    ForEach(g.items) { e in
                        Button { selected = e } label: {
                            EventRow(event: e, deviceTitle: target == nil ? title(e.target) : nil, image: events.image(e))
                        }
                        .buttonStyle(.plain)
                        .swipeActions {
                            Button(role: .destructive) { events.delete(e) } label: { Label("删除", systemImage: "trash") }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            if groups.isEmpty && running.isEmpty {
                ContentUnavailableView("还没有记录", systemImage: "list.bullet.rectangle",
                                       description: Text("发出的指令和对方的回执都记在这里，照片也在。"))
            }
        }
        .navigationTitle(filter == nil ? "事件" : "\(title(filter!)) 的记录")
        .navigationBarTitleDisplayMode(filter == nil ? .large : .inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if filter == nil {
                        Picker("设备", selection: $device) {
                            Text("全部设备").tag(String?.none)
                            ForEach(devices.devices) { d in Text(d.title).tag(Optional(d.name)) }
                        }
                        Divider()
                    }
                    Button(role: .destructive) { confirmClear = true } label: {
                        Label(target == nil ? "清空全部记录" : "清空这台的记录", systemImage: "trash")
                    }
                    .disabled(groups.isEmpty)
                } label: {
                    Image(systemName: device == nil ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                }
                .accessibilityLabel("筛选")
            }
        }
        .confirmationDialog(target == nil ? "清空全部记录？" : "清空「\(title(target!))」的记录？",
                            isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清空", role: .destructive) { events.clear(target) }
        } message: {
            Text("只删这个 App 里的记录和小图，设备上、云盘上的不动。")
        }
        .sheet(item: $selected) { e in EventDetailView(event: e) }
    }

    private func title(_ name: String) -> String {
        if name.isEmpty { return "" }
        return devices.device(name)?.title ?? name
    }
}

// MARK: 一条记录的详情

struct EventDetailView: View {
    let event: ConsoleEvent
    @EnvironmentObject var events: EventStore
    @EnvironmentObject var devices: DeviceStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let img = events.image(event)
        NavigationStack {
            List {
                if let img {
                    Section {
                        Image(uiImage: img).resizable().scaledToFit()
                            .frame(maxWidth: .infinity)
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.black)
                }
                Section {
                    LabeledContent("设备", value: event.target.isEmpty ? "—" : (devices.device(event.target)?.title ?? event.target))
                    LabeledContent("时间", value: Format.full.string(from: event.date))
                    LabeledContent("结果") {
                        Label(outcome, systemImage: event.symbol).foregroundStyle(event.tint)
                    }
                }
                Section("内容") {
                    Text(event.text).textSelection(.enabled)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(RemoteControl.label(event.action))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if let img {
                        ShareLink(item: Image(uiImage: img), preview: SharePreview("照片", image: Image(uiImage: img)))
                    } else {
                        ShareLink(item: event.text)
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
        .presentationDetents(img == nil ? [.medium, .large] : [.large])
    }

    private var outcome: String {
        switch event.outcome {
        case .ok: "成功"
        case .failed: "没成功"
        case .note: "提示"
        }
    }
}
