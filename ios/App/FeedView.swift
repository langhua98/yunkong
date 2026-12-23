import SwiftUI

// 动态（第二个标签）：每一台的「谁来过、哪儿有动静」放在一起，按天排，有人来的用大图。
// 从设备页「看全部」进来时先只看那一台。

struct FeedView: View {
    var only: String?
    let open: (Visit) -> Void
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var devices: DeviceStore
    @ObservedObject private var hub = RecordHub.shared
    @State private var who = ""
    @State private var day = RecDay.today
    @State private var opened: Set<String> = []
    @State private var ready = false

    init(only: String? = nil, open: @escaping (Visit) -> Void) { self.only = only; self.open = open }

    private var list: [Device] { devices.recorders.filter { who.isEmpty || $0.name == who } }

    private struct Day: Identifiable { let id: String; let title: String; var visits: [Visit] }

    /// 从选的那天往前排。有的设备只问到昨天，有的问到上周：都问到的那段时间才列出来，免得漏
    private var days: [Day] {
        let floor = list.compactMap { d -> Date? in let m = hub.of(d.name); return m.moreEvents ? m.events.last?.at : nil }.max() ?? .distantPast
        let to = RecDay.start(day).addingTimeInterval(86_400)
        let all = list.flatMap { d in
            hub.of(d.name).events.filter { $0.at < to && $0.at >= floor }.map { Visit(device: d, event: $0) }
        }.sorted { $0.event.at > $1.event.at }
        var out: [Day] = []
        for v in all {
            let k = RecDay.key(v.event.at)
            if out.last?.id == k { out[out.count - 1].visits.append(v) }
            else { out.append(Day(id: k, title: Format.dayTitle(v.event.at), visits: [v])) }
        }
        if out.first?.id != day { out.insert(Day(id: day, title: Format.dayTitle(RecDay.start(day)), visits: []), at: 0) }
        return Array(out.prefix(7))
    }

    var body: some View {
        let mons = list.map { hub.of($0.name) }
        let busy = mons.contains(where: \.busy), more = mons.contains(where: \.moreEvents)
        let quiet = list.filter { hub.of($0.name).failed }.map(\.title)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                DayStrip(day: day, dots: Set(mons.flatMap { $0.events.filter(\.isPerson).map { RecDay.key($0.at) } }), pick: pick)
                    .padding(.horizontal, -6)
                ForEach(days) { section($0, busy: busy) }
                if !quiet.isEmpty {
                    Text(quiet.joined(separator: "、") + "没回话，它的先没列出来").font(.footnote).foregroundStyle(Theme.muted)
                        .frame(maxWidth: .infinity)
                }
                if more {
                    SoftButton(text: busy ? "正在找…" : "更早的", block: true) {
                        for m in mons where m.moreEvents { Task { await m.loadEvents(more: true) } }
                    }
                    .disabled(busy)
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 24)
        }
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle("动态")
        .navigationBarTitleDisplayMode(only == nil ? .large : .inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { filter } }
        .refreshable { for m in mons { await m.fresh(0) } }
        .onAppear {
            if !ready { ready = true; who = only ?? "" }
        }
        .task {
            while !Task.isCancelled {
                hub.fresh(list, 20)
                try? await Task.sleep(nanoseconds: 60_000_000_000)
            }
        }
    }

    private var filter: some View {
        Menu {
            Picker("看哪台的", selection: $who) {
                Text("全部设备").tag("")
                ForEach(devices.recorders) { Text($0.title).tag($0.name) }
            }
        } label: {
            HStack(spacing: 4) {
                Text(who.isEmpty ? "全部设备" : devices.device(who)?.title ?? who)
                Image(systemName: "chevron.down").font(.system(size: 12, weight: .bold))
            }
            .font(.subheadline.weight(.semibold))
        }
        .accessibilityIdentifier("feed-filter")
    }

    private func pick(_ d: String) {
        day = d
        for x in list { let m = hub.of(x.name); Task { await m.back(to: RecDay.start(d), pages: 8) } }
    }

    @ViewBuilder private func section(_ d: Day, busy: Bool) -> some View {
        let man = d.visits.filter(\.event.isPerson), big = man.count <= 4 ? man : Array(man.prefix(1))
        let rest = d.visits.filter { v in !big.contains { $0.id == v.id } }, most = opened.contains(d.id) ? 999 : 12
        DayHead(title: d.title, sub: d.visits.map(\.event).summary) {}
        if d.visits.isEmpty {
            HStack(spacing: 8) {
                if busy { ProgressView() }
                Text(busy ? "正在看有没有人来过…" : !store.ready && !Demo.on ? "先在设置里填云盘令牌"
                     : d.id == RecDay.today ? "今天还没人来过，也没动静" : "这天没人来过，也没动静").foregroundStyle(Theme.muted)
            }
            .padding(.bottom, 8)
        }
        ForEach(big) { v in EventBig(visit: v) { Haptics.tap(); open(v) } }
        if !rest.isEmpty {
            EventGrid(gap: 12) {
                ForEach(rest.prefix(most)) { v in EventCard(device: v.device, event: v.event, who: true) { Haptics.tap(); open(v) } }
            }
        }
        if rest.count > most {
            SoftButton(text: "还有 \(rest.count - most) 次", block: true) { opened.insert(d.id) }
        }
    }
}
