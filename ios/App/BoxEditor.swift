import SwiftUI
import UIKit

// 在画面上拖方框：门铃只看哪些地方（最多 3 个），安卓侦测只看哪几块（最多 4 块）。框是 0…1。

/// 门铃的一个框（桥接用 0…100 的四个角）
struct Zone: Equatable {
    var rect: CGRect

    init(rect: CGRect) { self.rect = rect }

    init?(json o: [String: Any]) {
        func v(_ k: String) -> Double? { (o[k] as? NSNumber)?.doubleValue }
        guard let x1 = v("x1"), let y1 = v("y1"), let x2 = v("x2"), let y2 = v("y2") else { return nil }
        rect = CGRect(x: min(x1, x2) / 100, y: min(y1, y2) / 100, width: abs(x2 - x1) / 100, height: abs(y2 - y1) / 100)
    }

    var json: [String: Int] {
        func p(_ x: CGFloat) -> Int { Int((min(max(x, 0), 1) * 100).rounded()) }
        return ["x1": p(rect.minX), "y1": p(rect.minY), "x2": p(rect.maxX), "y2": p(rect.maxY)]
    }
}

struct BoxEditor: View {
    let image: UIImage?
    let most: Int
    @Binding var rects: [CGRect]
    @State private var drawing: CGRect?

    init(image: UIImage?, most: Int, rects: Binding<[CGRect]>) { self.image = image; self.most = most; _rects = rects }

    private var ratio: CGFloat {
        guard let s = image?.size, s.width > 0, s.height > 0 else { return 16 / 9 }
        return s.width / s.height
    }

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .topLeading) {
                Theme.deep
                if let image { Image(uiImage: image).resizable() } else { ProgressView().tint(.white).frame(width: g.size.width, height: g.size.height) }
                ForEach(rects.indices, id: \.self) { i in box(rects[i], g.size, i) }
                if let r = drawing { box(r, g.size, nil) }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 4)
                .onChanged { v in if rects.count < most, image != nil { drawing = Self.rect(v.startLocation, v.location, g.size) } }
                .onEnded { v in
                    drawing = nil
                    let r = Self.rect(v.startLocation, v.location, g.size)
                    guard rects.count < most, image != nil, r.width > 0.03, r.height > 0.03 else { return }
                    Haptics.tap()
                    rects.append(r)
                })
        }
        .aspectRatio(ratio, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(rects.isEmpty ? "看整个画面" : "只看 \(rects.count) 个框")
    }

    private func box(_ r: CGRect, _ s: CGSize, _ i: Int?) -> some View {
        ZStack(alignment: .topTrailing) {
            Rectangle().fill(Theme.fill.opacity(0.22))
            Rectangle().strokeBorder(Color.white, style: StrokeStyle(lineWidth: 2, dash: i == nil ? [6, 4] : []))
            if let i {
                Button { Haptics.tap(); if rects.indices.contains(i) { rects.remove(at: i) } } label: {
                    Image(systemName: "xmark").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 28, height: 28).background(Theme.fill, in: Circle()).padding(6).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("删掉第 \(i + 1) 个框")
            }
        }
        .frame(width: r.width * s.width, height: r.height * s.height)
        .offset(x: r.minX * s.width, y: r.minY * s.height)
    }

    static func rect(_ a: CGPoint, _ b: CGPoint, _ s: CGSize) -> CGRect {
        func c(_ v: CGFloat) -> CGFloat { min(max(v, 0), 1) }
        let x0 = c(min(a.x, b.x) / s.width), y0 = c(min(a.y, b.y) / s.height)
        return CGRect(x: x0, y: y0, width: c(max(a.x, b.x) / s.width) - x0, height: c(max(a.y, b.y) / s.height) - y0)
    }
}

/// 门铃：看哪些地方
struct ZonesPage: View {
    let device: Device
    @EnvironmentObject private var devices: DeviceStore
    @ObservedObject private var cams = CamStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var edited = false   // 自己动过框，就不再换成读到的
    @State private var rects: [CGRect] = []
    @State private var image: UIImage?
    @State private var saving = false
    @State private var ready = false

    init(device: Device) { self.device = device }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                BoxEditor(image: image, most: 3, rects: Binding(get: { rects }, set: { rects = $0; edited = true }))
                Text(rects.isEmpty ? "现在看整个画面。只想看一块地方，就在画面上拖一个框，最多 3 个。" : "只看框里的地方。再拖一下可以加框（最多 3 个），点框角上的 × 删掉。")
                    .font(.footnote).foregroundStyle(Theme.muted)
                HStack {
                    SoftButton(text: "看整个画面", bad: true) { rects = []; edited = true }.disabled(rects.isEmpty).opacity(rects.isEmpty ? 0.4 : 1)
                    Spacer()
                    SoftButton(text: saving ? "保存中…" : "保存", solid: true) { save() }.disabled(saving)
                }
            }
            .padding(16)
        }
        .scrollDisabled(true)   // 拖框的时候页面不能跟着动
        .plainPage("看哪些地方")
        .task { await cams.load(device) }
        .onChange(of: zones) { if !edited, let z = zones { rects = z.map(\.rect) } }   // 打开以后才读到现在的框
        .onAppear {
            guard !ready else { return }
            ready = true
            rects = (zones ?? []).map(\.rect)
            let v = LiveHub.shared.video(device.name)
            image = Demo.on ? Demo.liveFrame(device) : v.frame ?? v.lastFrame ?? devices.snapshots[device.name]
        }
    }

    private var zones: [Zone]? { cams.of(device.name).zones }

    private func save() {
        saving = true
        let zones = rects.map(Zone.init(rect:))
        Task {
            let r = await CamStore.shared.set(device.name, ["zones": zones.map(\.json)]) { $0.zones = zones }
            saving = false
            guard let r else { return }
            Haptics.success()
            let t = RemoteControl.firstLine(r)
            Toast.shared.show(t.isEmpty ? "保存好了" : t)
            dismiss()
        }
    }
}
