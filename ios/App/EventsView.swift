import AVFoundation
import SwiftUI
import UIKit

// 最近做过的：发出去的每条指令的结果，按天排，最新的在上面。从设置进来看全部，从一台的设置进来只看它的。

struct EventsView: View {
    var filter: String?
    @EnvironmentObject private var events: EventStore
    @EnvironmentObject private var devices: DeviceStore
    @ObservedObject private var control = RemoteControl.shared
    @State private var who = ""
    @State private var failedOnly = false
    @State private var clearing = false
    @State private var selected: ConsoleEvent?

    init(filter: String? = nil) { self.filter = filter }

    private var target: String? { filter ?? (who.isEmpty ? nil : who) }

    private struct Day: Identifiable { let title: String; var items: [ConsoleEvent]; var id: String { title } }

    private var days: [Day] {
        var out: [Day] = []
        for e in events.list(for: target) where !failedOnly || e.outcome == .failed {
            let t = Format.dayTitle(e.date)
            if out.last?.title == t { out[out.count - 1].items.append(e) } else { out.append(Day(title: t, items: [e])) }
        }
        return out
    }

    var body: some View {
        let running = control.pending.filter { target == nil || $0.target == target }
        let groups = days, all = events.list(for: target).count
        ScrollView {
            LazyVStack(spacing: 14) {
                chips
                if !running.isEmpty {
                    SetGroup(title: "正在做") { ForEach(running) { PendingRow(command: $0, title: name($0.target)) } }
                }
                ForEach(groups) { g in
                    SetGroup(title: g.title) {
                        ForEach(g.items) { e in
                            Button { Haptics.tap(); selected = e } label: { EventRow(event: e, who: target == nil ? name(e.target) : "", image: events.image(e)) }
                                .buttonStyle(RowStyle())
                                .contextMenu { Button(role: .destructive) { events.delete(e) } label: { Label("删掉", systemImage: "trash") } }
                        }
                    }
                }
                if groups.isEmpty && running.isEmpty {
                    EmptyPage(symbol: "list.bullet", title: "还没有记录", text: "拍过的照片、录过的音、让设备做过的事都在这里，最多留 300 条，只存在这部手机里。").padding(.top, 60)
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 28)
        }
        .plainPage("最近做过的")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { clearing = true } label: { Image(systemName: "trash") }.disabled(all == 0).accessibilityLabel("清空")
            }
        }
        .confirmationDialog(target.map { "清空「\(name($0))」的 \(all) 条记录？" } ?? "清空全部 \(all) 条记录？", isPresented: $clearing, titleVisibility: .visible) {
            Button("清空", role: .destructive) { events.clear(target) }
        } message: { Text("里面的照片、录音也会一起删掉，找不回来。") }
        .sheet(item: $selected) { EventDetailView(event: $0) }
        .onAppear { if Demo.screen == "detail" { selected = events.events.first } }
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if filter == nil {
                    chip("全部设备", who.isEmpty) { who = "" }
                    ForEach(devices.devices) { d in chip(d.title, who == d.name) { who = d.name } }
                }
                chip("只看没成功", failedOnly) { failedOnly.toggle() }
            }
            .padding(.vertical, 6)
        }
        .scrollClipDisabled()
    }

    private func chip(_ t: String, _ on: Bool, _ action: @escaping () -> Void) -> some View {
        SoftButton(text: t, solid: on, action: action).accessibilityAddTraits(on ? .isSelected : [])
    }

    private func name(_ n: String) -> String { devices.device(n)?.title ?? n }
}

private struct PendingRow: View {
    let command: RemoteControl.PendingCommand
    let title: String
    var body: some View {
        Row {
            ProgressView()
            TimelineView(.periodic(from: command.started, by: 1)) { t in
                Titled(title: "\(RemoteControl.label(command.action)) · \(title)",
                       sub: "\(command.received ? "它收到了，在做" : "等它回应") · \(max(0, Int(t.date.timeIntervalSince(command.started)))) 秒")
            }
            Spacer(minLength: 8)
            SoftButton(text: "取消") { Task { await RemoteControl.shared.cancel(command) } }
        }
    }
}

private struct EventRow: View {
    let event: ConsoleEvent
    let who: String
    let image: UIImage?
    var body: some View {
        Row {
            Image(systemName: event.symbol).font(.system(size: 16, weight: .medium))
                .foregroundStyle(event.outcome == .failed ? Theme.bad : Theme.accent)
                .frame(width: 34, height: 34).background(Theme.tint, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(RemoteControl.label(event.action) + (who.isEmpty ? "" : " · " + who)).lineLimit(1)
                Text(event.summary).font(.footnote).foregroundStyle(event.outcome == .failed ? Theme.bad : Theme.muted).lineLimit(1)
            }
            Spacer(minLength: 8)
            if let image { Picture(image).frame(width: 60, height: 40).clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous)) }
            Text(Format.time.string(from: event.date)).font(.footnote).foregroundStyle(Theme.muted).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: 一条记录的详情：照片、录音、文字

struct EventDetailView: View {
    let event: ConsoleEvent
    @EnvironmentObject private var events: EventStore
    @EnvironmentObject private var devices: DeviceStore
    @Environment(\.dismiss) private var dismiss

    init(event: ConsoleEvent) { self.event = event }

    var body: some View {
        let img = events.image(event), sound = events.sound(event)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let img {
                        Image(uiImage: img).resizable().scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: 520)
                            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    }
                    if let sound { SoundBar(url: sound) }
                    Card {
                        Row {
                            Text(event.text.isEmpty ? "好了" : event.text).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true).padding(.vertical, 6)
                        }
                        if let u = mapLink { Link(destination: u) { Row { Text("在地图里看").foregroundStyle(Theme.accent); ChevronTail() } }.buttonStyle(RowStyle()) }
                        InfoRow(title: "设备", value: event.target.isEmpty ? "—" : (devices.device(event.target)?.title ?? event.target))
                        InfoRow(title: "时间", value: Format.full.string(from: event.date))
                    }
                }
                .padding(16)
            }
            .background(Theme.bg.ignoresSafeArea())
            .navigationTitle(RemoteControl.label(event.action))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if let img { ShareLink(item: Image(uiImage: img), preview: SharePreview("照片", image: Image(uiImage: img))) }
                    else if let sound { ShareLink(item: sound) } else { ShareLink(item: event.text) }
                }
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
        .toastHost(bottom: 24)
        .presentationDetents(img == nil ? [.medium, .large] : [.large])
    }

    /// 位置的回执里有地图链接，或者有经纬度
    private var mapLink: URL? {
        guard event.action == "location" else { return nil }
        if let r = event.text.range(of: #"https?://\S+"#, options: .regularExpression) { return URL(string: String(event.text[r])) }
        func num(_ k: String) -> String? {
            guard let r = event.text.range(of: k + #"[：:\s]*-?\d+(\.\d+)?"#, options: .regularExpression) else { return nil }
            return event.text[r].filter { $0.isNumber || $0 == "." || $0 == "-" }
        }
        guard let a = num("纬度"), let b = num("经度") else { return nil }
        return URL(string: "https://maps.apple.com/?ll=\(a),\(b)&q=\(a),\(b)")
    }
}

/// 放录音
private struct SoundBar: View {
    let url: URL
    @State private var player: AVAudioPlayer?
    @State private var playing = false
    init(url: URL) { self.url = url }

    var body: some View {
        Card {
            Row {
                Button(action: toggle) { RoundIcon(symbol: playing ? "stop.fill" : "play.fill", on: true) }
                    .buttonStyle(PressStyle()).accessibilityLabel(playing ? "停" : "听录音")
                TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                    VStack(alignment: .leading, spacing: 6) {
                        Text("录音" + (player.map { " \(Int($0.duration.rounded())) 秒" } ?? ""))
                        ProgressView(value: player.map { $0.duration > 0 ? min(1, $0.currentTime / $0.duration) : 0 } ?? 0).tint(Theme.fill)
                    }
                    .onChange(of: player?.isPlaying) { if player?.isPlaying != true { playing = false } }
                }
            }
            .padding(.vertical, 8)
        }
        .onAppear { player = try? AVAudioPlayer(contentsOf: url) }
        .onDisappear { player?.stop() }
    }

    private func toggle() {
        Haptics.tap()
        guard let player else { Toast.shared.show("这段录音放不了，用左上角的分享存下来"); return }
        if playing { player.stop(); player.currentTime = 0; playing = false; return }
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        try? AVAudioSession.sharedInstance().setActive(true)
        playing = player.play()
    }
}
