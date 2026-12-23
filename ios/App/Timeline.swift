import Combine
import SwiftUI
import UIKit

// 一天的时间条：针不动，条子左右拖，停在哪儿就从哪儿看。浅蓝 = 有录像，深蓝 = 有人来，中蓝 = 有动静。
// 用系统的滚动（惯性、停下来的时机都是系统的），条子自己画。

struct Ribbon: UIViewRepresentable {
    @ObservedObject var vw: Viewer
    /// 列表变了要重画（vw 里的列表是另一个对象）
    @ObservedObject private var hub = RecordHub.shared

    init(vw: Viewer) { self.vw = vw }

    static let height: CGFloat = 84

    func makeUIView(context: Context) -> RibbonView { RibbonView(vw) }
    func updateUIView(_ v: RibbonView, context: Context) { v.reload() }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: RibbonView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 320, height: Self.height)
    }
}

/// 条子上画什么
struct RibbonModel: Equatable {
    struct Mark: Equatable { let name: String; let x: CGFloat; let man: Bool }
    var runs: [ClosedRange<CGFloat>] = []
    var marks: [Mark] = []
    var picked = ""
}

final class RibbonView: UIView, UIScrollViewDelegate {
    static let hour: CGFloat = 48
    static let needleAt: CGFloat = 0.73   // 针在屏幕宽度的哪儿
    static let bar: CGFloat = 30

    private let vw: Viewer
    private let scroll = UIScrollView()
    private let canvas = RibbonCanvas()
    private let needle = UIView()
    private let label = UILabel()
    private var user = false          // 手指在拖，或者松手后还在滑
    private var from: CGFloat = 0     // 开始拖的时候在哪儿
    private var last: CGFloat = 0     // 上一下滚到哪儿（过一次有人来就震一下）
    private var x0: CGFloat = 0
    private var shownDay = ""
    private var subs: [AnyCancellable] = []
    private let tick = UISelectionFeedbackGenerator()

    init(_ vw: Viewer) {
        self.vw = vw
        super.init(frame: .zero)
        scroll.delegate = self
        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceHorizontal = true
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.decelerationRate = .fast
        scroll.addSubview(canvas)
        addSubview(scroll)
        needle.isUserInteractionEnabled = false
        needle.layer.cornerRadius = 1.5
        needle.backgroundColor = UIColor(Theme.text)
        addSubview(needle)
        label.font = UIFontMetrics(forTextStyle: .subheadline)
            .scaledFont(for: .monospacedDigitSystemFont(ofSize: 14, weight: .bold), maximumPointSize: 20)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = UIColor(Theme.text)
        label.textAlignment = .center
        addSubview(label)
        scroll.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        isAccessibilityElement = true
        accessibilityIdentifier = "timeline"
        accessibilityTraits = .adjustable
        accessibilityLabel = "一天的时间条，左右拖，停在哪儿就从哪儿看"
        // 正在放的时候针不动、条子慢慢走
        vw.head.$at.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in self?.place(false) }.store(in: &subs)
        // 看实时的时候每 20 秒往前挪一点
        Timer.publish(every: 20, on: .main, in: .common).autoconnect().sink { [weak self] _ in
            guard let self, !self.user, self.vw.mode == .live, self.isToday else { return }
            self.reload()
        }.store(in: &subs)
    }

    required init?(coder: NSCoder) { nil }

    private var zero: Date { RecDay.start(vw.day) }
    private var isToday: Bool { vw.day == RecDay.today }
    private var end: Date { isToday ? Date() : zero.addingTimeInterval(86_400) }
    private func px(_ t: Date) -> CGFloat { CGFloat(t.timeIntervalSince(zero) / 3600) * Self.hour }
    /// 针现在指着几点
    private var pointed: Date { zero.addingTimeInterval(Double((scroll.contentOffset.x + x0) / Self.hour) * 3600) }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, scroll.frame.size != bounds.size else { return }
        x0 = (bounds.width * Self.needleAt).rounded()
        scroll.frame = bounds
        needle.frame = CGRect(x: x0 - 1.5, y: 22, width: 3, height: Self.bar + 12)
        label.frame = CGRect(x: x0 - 70, y: 0, width: 140, height: 21)
        canvas.frame = CGRect(x: -RibbonCanvas.margin, y: 0, width: 24 * Self.hour + RibbonCanvas.margin * 2, height: bounds.height)
        reload()
    }

    func reload() {
        guard bounds.width > 0, !user else { return }
        let marks = vw.marks(vw.day), last = end
        var m = RibbonModel()
        m.runs = (vw.recs[vw.day]?.runs ?? []).filter { $0.from < last }
            .map { px($0.from)...max(px($0.from) + 3, px(min($0.to, last))) }
        m.marks = (marks.filter { !$0.isPerson } + marks.filter(\.isPerson))
            .map { RibbonModel.Mark(name: $0.name, x: px($0.at), man: $0.isPerson) }
        m.picked = vw.event?.name ?? ""
        canvas.model = m
        // 条子只能拖到「现在」
        scroll.contentSize = CGSize(width: px(last), height: bounds.height)
        scroll.contentInset = UIEdgeInsets(top: 0, left: x0, bottom: 0, right: bounds.width - x0)
        let same = shownDay == vw.day
        shownDay = vw.day
        place(same)
    }

    /// 看别的日子还没点哪一段时，先停在那天最后一次有事的地方
    private var rest: Date { vw.marks(vw.day).first?.at ?? vw.segments.last?.end ?? end }

    private func place(_ smooth: Bool) {
        guard !user, bounds.width > 0 else { return }
        name()
        let t = vw.mode != .live ? vw.head.at : isToday ? end : rest
        let x = px(t) - x0
        guard abs(scroll.contentOffset.x - x) > 0.3 else { return }
        let far = abs(scroll.contentOffset.x - x) > 2
        scroll.setContentOffset(CGPoint(x: x, y: 0), animated: smooth && far && window != nil && !UIAccessibility.isReduceMotionEnabled)
    }

    private func name() {
        let live = vw.mode == .live
        label.text = user ? Format.time.string(from: pointed)
            : !live ? Format.time.string(from: vw.head.at) : isToday ? "现在" : Format.dayTitle(zero)
        accessibilityValue = label.text
    }

    // MARK: 拖

    func scrollViewWillBeginDragging(_ s: UIScrollView) {
        if !user { from = s.contentOffset.x }
        user = true
        last = s.contentOffset.x
        tick.prepare()
    }

    func scrollViewDidScroll(_ s: UIScrollView) {
        guard user else { return }
        name()
        let a = last + x0, b = s.contentOffset.x + x0
        last = s.contentOffset.x
        if canvas.model.marks.contains(where: { $0.man && ($0.x - a) * ($0.x - b) < 0 }) { tick.selectionChanged() }
    }

    func scrollViewDidEndDragging(_ s: UIScrollView, willDecelerate: Bool) { if !willDecelerate { settle() } }
    func scrollViewDidEndDecelerating(_ s: UIScrollView) { if user { settle() } }

    private func settle() {
        guard user, !scroll.isDragging else { return }
        user = false
        guard abs(scroll.contentOffset.x - from) >= 2 else { place(false); return }
        go(pointed, near: 3)
    }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        user = false
        let x = g.location(in: scroll).x
        guard x >= 0 else { return }
        go(zero.addingTimeInterval(Double(x / Self.hour) * 3600), near: 8)
    }

    /// near：离有人来的那一下不到这么多点，就放那一次
    private func go(_ t: Date, near: CGFloat) {
        Haptics.tap()
        if isToday, t > Date().addingTimeInterval(-90) { vw.live(); reload() }
        else { vw.play(at: min(t, end), near: Double(near / Self.hour) * 3600) }
    }

    override func accessibilityIncrement() { step(300) }
    override func accessibilityDecrement() { step(-300) }
    private func step(_ s: TimeInterval) {
        let now = vw.mode != .live ? vw.head.at : isToday ? end : rest
        go(max(zero, now.addingTimeInterval(s)), near: 0)
    }
}

final class RibbonCanvas: UIView {
    static let margin: CGFloat = 30
    var model = RibbonModel() { didSet { if model != oldValue { setNeedsDisplay() } } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        isUserInteractionEnabled = false
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (v: RibbonCanvas, _: UITraitCollection) in v.setNeedsDisplay() }
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ rect: CGRect) {
        let m = Self.margin, top: CGFloat = 28, bar = RibbonView.bar, hour = RibbonView.hour
        func pill(_ r: CGRect, _ radius: CGFloat, _ c: UIColor) {
            c.setFill()
            UIBezierPath(roundedRect: r, cornerRadius: min(radius, r.width / 2)).fill()
        }
        pill(CGRect(x: m, y: top, width: 24 * hour, height: bar), 9, UIColor(Theme.track).withAlphaComponent(0.55))
        for r in model.runs {
            pill(CGRect(x: m + r.lowerBound, y: top, width: r.upperBound - r.lowerBound, height: bar), 4, UIColor(Theme.rec))
        }
        for k in model.marks {
            let h = k.man ? bar : bar * 0.46, w: CGFloat = k.man ? 12 : 8
            let r = CGRect(x: m + k.x - w / 2, y: top + (bar - h) / 2, width: w, height: h)
            if k.name == model.picked {   // 正在看的这一次：外面加一圈
                UIColor(Theme.fill).setStroke()
                let p = UIBezierPath(roundedRect: r.insetBy(dx: -3.5, dy: -3.5), cornerRadius: w / 2 + 3.5)
                p.lineWidth = 2; p.stroke()
            }
            pill(r, w / 2, UIColor(k.man ? Theme.fill : Theme.mid))
        }
        let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular),
                                                    .foregroundColor: UIColor(Theme.muted)]
        for i in stride(from: 0, through: 24, by: 2) {
            let s = "\(i):00" as NSString, w = s.size(withAttributes: attrs).width
            s.draw(at: CGPoint(x: m + CGFloat(i) * hour - w / 2, y: top + bar + 6), withAttributes: attrs)
        }
    }
}

// MARK: 选哪一天

/// 最近 28 天，左右滑。dots = 有人来过的日子
struct DayStrip: View {
    let day: String
    let dots: Set<String>
    let pick: (String) -> Void

    private var days: [Date] {
        let c = Calendar.current, t = c.startOfDay(for: Date())
        return (0..<28).reversed().compactMap { c.date(byAdding: .day, value: -$0, to: t) }
    }

    var body: some View {
        ScrollViewReader { p in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(days, id: \.self) { d in cell(d).id(RecDay.key(d)) }
                }
            }
            .defaultScrollAnchor(.trailing)
            .onAppear { if day != RecDay.today { p.scrollTo(day, anchor: UnitPoint(x: 0.8, y: 0.5)) } }
            .onChange(of: day) { withAnimation { p.scrollTo(day, anchor: UnitPoint(x: 0.8, y: 0.5)) } }
        }
        .frame(height: 72)
    }

    private func cell(_ d: Date) -> some View {
        let k = RecDay.key(d), on = k == day, dot = dots.contains(k)
        return Button { Haptics.select(); pick(k) } label: {
            VStack(spacing: 2) {
                Text(["日", "一", "二", "三", "四", "五", "六"][Calendar.current.component(.weekday, from: d) - 1])
                    .font(.system(size: 13)).foregroundStyle(on ? Color.white : Theme.muted)
                Text("\(Calendar.current.component(.day, from: d))")
                    .font(.system(size: 20, weight: .bold)).monospacedDigit().foregroundStyle(on ? Color.white : Theme.text)
                Circle().fill(dot ? (on ? Color.white : Theme.accent) : Color.clear).frame(width: 5, height: 5)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { if on { RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Theme.fill) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .containerRelativeFrame(.horizontal, count: 7, spacing: 0)
        .accessibilityLabel(Format.dayTitle(d) + (dot ? "，有人来过" : ""))
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
