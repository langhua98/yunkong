import SwiftUI
import UIKit

// 到处都用的小部件：玻璃按钮、圆按钮、分段、设置里的一行一行、提示。

// MARK: 玻璃（浮在画面上的按钮）

/// iOS 26 用液态玻璃，老系统用毛玻璃；都带一点深蓝，画面很亮时白字也看得清
struct GlassBackground<S: Shape>: ViewModifier {
    let shape: S
    var interactive = false

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(Glass.regular.tint(Theme.deep.opacity(0.45)).interactive(interactive), in: shape)
        } else {
            content
                .background {
                    shape.fill(.ultraThinMaterial).environment(\.colorScheme, .dark)
                        .overlay { shape.fill(Theme.deep.opacity(0.42)) }
                }
                .overlay { shape.stroke(Color.white.opacity(0.2), lineWidth: 1).allowsHitTesting(false) }
        }
    }
}

extension View {
    func glass<S: Shape>(_ shape: S, interactive: Bool = false) -> some View {
        modifier(GlassBackground(shape: shape, interactive: interactive))
    }
}

struct GlassIcon: View {
    let symbol: String
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
            .frame(width: 44, height: 44).contentShape(Circle())
            .glass(Circle(), interactive: true)
    }
}

/// 画面上的圆按钮
struct GlassButton: View {
    let symbol: String
    let label: String
    let action: () -> Void

    init(_ symbol: String, _ label: String, action: @escaping () -> Void) {
        self.symbol = symbol; self.label = label; self.action = action
    }

    var body: some View {
        Button { Haptics.tap(); action() } label: { GlassIcon(symbol: symbol) }
            .buttonStyle(PressStyle())
            .accessibilityLabel(label)
    }
}

/// 按下去缩一点
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

// MARK: 画面下面那一排按钮

struct ActLabel: View {
    let symbol: String
    let text: String
    var soft = false
    var busy = false

    var body: some View {
        HStack(spacing: 8) {
            if busy { ProgressView().tint(soft ? Theme.accent : .white) }
            else if !symbol.isEmpty { Image(systemName: symbol).font(.system(size: 19, weight: .semibold)) }
            Text(text).font(.headline).lineLimit(1).minimumScaleFactor(0.7)
        }
        .foregroundStyle(soft ? Theme.accent : Color.white)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: 60)
        .background(soft ? Theme.tint : Theme.fill, in: Capsule())
        .contentShape(Capsule())
    }
}

struct WideButton: View {
    let symbol: String
    let text: String
    var soft = false
    var busy = false
    let action: () -> Void

    var body: some View {
        Button { Haptics.tap(); action() } label: { ActLabel(symbol: symbol, text: text, soft: soft, busy: busy) }
            .buttonStyle(PressStyle())
            .disabled(busy)
    }
}

struct RoundIcon: View {
    let symbol: String
    var on = false
    var busy = false

    var body: some View {
        ZStack {
            Circle().fill(on ? Theme.fill : Theme.tint)
            if busy { ProgressView().tint(on ? .white : Theme.accent) }
            else {
                Image(systemName: symbol).font(.system(size: 21, weight: .medium))
                    .foregroundStyle(on ? Color.white : Theme.accent)
            }
        }
        .frame(width: 60, height: 60)
        .contentShape(Circle())
    }
}

struct RoundButton: View {
    let symbol: String
    let label: String
    var on = false
    var busy = false
    let action: () -> Void

    var body: some View {
        Button { Haptics.tap(); action() } label: { RoundIcon(symbol: symbol, on: on, busy: busy) }
            .buttonStyle(PressStyle())
            .disabled(busy)
            .accessibilityLabel(label)
            .accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: 几选一

struct Seg<T: Hashable>: View {
    let options: [(T, String)]
    let value: T
    var vertical = false
    /// 占满一行
    var wide = false
    let pick: (T) -> Void

    var body: some View {
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 0))
        layout {
            ForEach(options.indices, id: \.self) { i in
                let on = options[i].0 == value
                Button {
                    guard !on else { return }
                    Haptics.select(); pick(options[i].0)
                } label: {
                    Text(options[i].1)
                        .font(vertical ? .callout.weight(.semibold) : .subheadline.weight(on ? .semibold : .medium))
                        .foregroundStyle(on ? (vertical ? Color.white : Theme.text) : (vertical ? Theme.text : Theme.muted))
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .padding(.horizontal, 14)
                        .frame(maxWidth: vertical || wide ? .infinity : nil, minHeight: vertical ? 44 : 38)
                        .background {
                            if on { Capsule().fill(vertical ? Theme.fill : Theme.seg).shadow(color: .black.opacity(vertical ? 0 : 0.12), radius: 3, y: 1) }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(vertical ? 0 : 3)
        .background { if !vertical { Capsule().fill(Theme.track) } }
        .animation(.snappy(duration: 0.2), value: value)
    }
}

// MARK: 设置里的一组、一行

/// 一组：标题（带小问号，点开是说明）+ 一张卡片
struct SetGroup<Content: View>: View {
    let title: String
    var help = ""
    var fill = Theme.card
    @ViewBuilder let content: Content
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text(title).font(.headline).foregroundStyle(Theme.text).accessibilityAddTraits(.isHeader)
                if !help.isEmpty {
                    Button { Haptics.tap(); withAnimation(.snappy) { open.toggle() } } label: {
                        Image(systemName: "questionmark.circle").font(.system(size: 17)).foregroundStyle(Theme.accent)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(open ? "收起说明" : "\(title)的说明")
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 4)
            .frame(minHeight: 44)
            if open {
                Text(help).font(.subheadline).foregroundStyle(Theme.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.vertical, 13)
                    .background(Theme.tint, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .padding(.bottom, 12)
            }
            Card(fill: fill) { content }
        }
    }
}

/// 每一行上面画一条细线，第一行的线推到卡片外面裁掉
struct Card<Content: View>: View {
    var fill = Theme.card
    @ViewBuilder let content: Content
    var body: some View {
        VStack(spacing: 0) { content }
            .padding(.top, -1)
            .frame(maxWidth: .infinity)
            .background(fill)
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}

struct Row<Content: View>: View {
    var color = Theme.text
    @ViewBuilder let content: Content
    var body: some View {
        HStack(spacing: 12) { content }
            .font(.body).foregroundStyle(color)
            .padding(.horizontal, 18).padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 57, alignment: .leading)
            .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1).padding(.horizontal, 18) }
            .contentShape(Rectangle())
    }
}

/// 一行里的标题，下面可以有一句小字
struct Titled: View {
    let title: String
    var sub = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            if !sub.isEmpty { Text(sub).font(.footnote).foregroundStyle(Theme.muted) }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// 卡片里的一段小字
struct NoteRow: View {
    let text: String
    var color = Theme.muted
    var body: some View { Row { Text(text).font(.footnote).foregroundStyle(color).fixedSize(horizontal: false, vertical: true) } }
}

struct InfoRow: View {
    let title: String
    let value: String
    var body: some View {
        Row {
            Text(title)
            Spacer(minLength: 8)
            Text(value).foregroundStyle(Theme.muted).monospacedDigit().multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }
}

struct ChevronTail: View {
    var value = ""
    var busy = false
    var body: some View {
        Spacer(minLength: 8)
        if busy { ProgressView() }
        if !value.isEmpty { Text(value).foregroundStyle(Theme.muted).lineLimit(1) }
        Image(systemName: "chevron.right").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.faint)
    }
}

/// 点了做一件事（右边有箭头）
struct GoRow: View {
    let title: String
    var value = ""
    var busy = false
    let action: () -> Void
    var body: some View {
        Button { Haptics.tap(); action() } label: { Row { Text(title); ChevronTail(value: value, busy: busy) } }
            .buttonStyle(RowStyle())
            .disabled(busy)
    }
}

/// 去另一页
struct LinkRow: View {
    let title: String
    var value = ""
    var busy = false
    let route: Route
    var body: some View {
        NavigationLink(value: route) { Row { Text(title); ChevronTail(value: value, busy: busy) } }
            .buttonStyle(RowStyle())
    }
}

/// 右边一个小按钮
struct DoRow: View {
    let title: String
    let button: String
    var sub = ""
    var busy = false
    let action: () -> Void
    var body: some View {
        Row {
            Titled(title: title, sub: sub)
            Spacer(minLength: 8)
            if busy { ProgressView() } else { SoftButton(text: button, action: action) }
        }
    }
}

struct SoftButton: View {
    let text: String
    var solid = false
    var bad = false
    var block = false
    let action: () -> Void
    var body: some View {
        Button { Haptics.tap(); action() } label: {
            Text(text).font(.subheadline.weight(.semibold))
                .foregroundStyle(solid ? Color.white : bad ? Theme.bad : Theme.accent)
                .padding(.horizontal, 16)
                .frame(maxWidth: block ? .infinity : nil, minHeight: block ? 50 : 38)
                .background(solid ? Theme.fill : bad ? Theme.card : Theme.tint, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
    }
}

/// 整行能点的：按下去变暗
struct RowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background(configuration.isPressed ? Theme.track.opacity(0.6) : Color.clear)
    }
}

/// 开关。拨了马上变，等对方回了话再按对方说的来
struct SwitchRow: View {
    let title: String
    var sub = ""
    let on: Bool
    var disabled = false
    let set: (Bool) async -> Void
    @State private var draft: Bool?

    var body: some View {
        Row {
            Toggle(isOn: Binding(get: { draft ?? on }, set: { v in
                draft = v
                Haptics.tap()
                Task { await set(v); draft = nil }
            })) {
                HStack(spacing: 8) {
                    Titled(title: title, sub: sub)
                    if draft != nil { ProgressView() }
                }
            }
            .tint(Theme.fill)
            .disabled(disabled || draft != nil)
        }
    }
}

/// 不知道现在是开是关的开关：两个都不选，点哪个发哪个
struct OnOffRow: View {
    let title: String
    let on: Bool?
    let set: (Bool) async -> Void
    @State private var busy = false

    var body: some View {
        if let on {
            SwitchRow(title: title, on: on, set: set)
        } else {
            Row {
                Text(title)
                Spacer(minLength: 8)
                if busy { ProgressView() }
                HStack(spacing: 8) {
                    SoftButton(text: "开") { run(true) }
                    SoftButton(text: "关") { run(false) }
                }
                .disabled(busy)
            }
        }
    }

    private func run(_ v: Bool) { busy = true; Task { await set(v); busy = false } }
}

/// 滑块：拖的时候只改自己，松手才发；读不到现在的值写「不知道」
struct SliderRow: View {
    let title: String
    let value: Double?
    var range: ClosedRange<Double> = 0...100
    var step = 5.0
    var unit = ""
    var fallback = 50.0
    var disabled = false
    var show: ((Double) -> String)?
    let send: (Double) async -> Void
    @State private var draft: Double?
    @State private var busy = false

    private var text: String {
        guard let v = draft ?? value else { return "不知道" }
        return show?(v) ?? "\(Int(v.rounded()))\(unit)"
    }

    var body: some View {
        Row {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(title)
                    Spacer(minLength: 8)
                    if busy { ProgressView() }
                    Text(text).foregroundStyle(Theme.muted).monospacedDigit()
                }
                Slider(value: Binding(get: { draft ?? value ?? fallback }, set: { draft = $0 }), in: range, step: step) { editing in
                    guard !editing, let v = draft else { return }
                    Haptics.tap()
                    busy = true
                    Task { await send(v); busy = false; draft = nil }
                }
                .tint(Theme.fill)
                .disabled(disabled || busy)
                .accessibilityLabel(title)
                .accessibilityValue(text)
            }
            .padding(.vertical, 4)
        }
        .opacity(disabled ? 0.5 : 1)
    }
}

struct StepperRow: View {
    let title: String
    let value: Int
    let range: ClosedRange<Int>
    var step = 1
    var disabled = false
    let set: (Int) -> Void
    var body: some View {
        Row { Stepper(title, value: Binding(get: { value }, set: { Haptics.select(); set($0) }), in: range, step: step) }
            .disabled(disabled).opacity(disabled ? 0.5 : 1)
    }
}

// MARK: 黄标签、空页

/// 只在不对劲的时候出现
struct WarnTag: View {
    let symbol: String
    let text: String
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 11, weight: .bold))
            Text(text)
        }
        .font(.footnote.weight(.bold)).foregroundStyle(Theme.onWarn)
        .lineLimit(1).fixedSize()
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .padding(.leading, 7).padding(.trailing, 9)
        .frame(minHeight: 26)
        .background(Theme.warn, in: Capsule())
        .accessibilityElement(children: .combine)
    }
}

struct EmptyPage: View {
    let symbol: String
    let title: String
    let text: String
    var button = ""
    var action: () -> Void = {}
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 44)).foregroundStyle(Theme.faint)
            Text(title).font(.title3.weight(.bold)).foregroundStyle(Theme.text)
            Text(text).font(.subheadline).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
            if !button.isEmpty { SoftButton(text: button, solid: true, action: action).padding(.top, 8) }
        }
        .padding(32)
        .frame(maxWidth: .infinity)
    }
}

/// 画面上的一小句话
struct Pill: View {
    let text: String
    var body: some View {
        Text(text).font(.footnote.weight(.semibold)).foregroundStyle(.white)
            .multilineTextAlignment(.center).lineLimit(3)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Theme.deep.opacity(0.78), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .padding(.horizontal, 24)
            .allowsHitTesting(false)
    }
}

// MARK: 屏幕底下弹一句话

@MainActor
final class Toast: ObservableObject {
    static let shared = Toast()
    @Published private(set) var text = ""
    private var hide: Task<Void, Never>?

    func show(_ s: String) {
        let s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return }
        withAnimation(.snappy) { text = s }
        UIAccessibility.post(notification: .announcement, argument: s)
        hide?.cancel()
        hide = Task {
            try? await Task.sleep(nanoseconds: UInt64(min(6, 2 + Double(s.count) * 0.08) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut) { self.text = "" }
        }
    }
}

struct ToastHost: ViewModifier {
    var bottom: CGFloat = 76
    @ObservedObject private var toast = Toast.shared
    init(bottom: CGFloat = 76) { self.bottom = bottom }

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if !toast.text.isEmpty {
                Text(toast.text).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 20).padding(.vertical, 12)
                    .background(Color(uiColor: UIColor(hex: 0x14264d)), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .padding(.horizontal, 20).padding(.bottom, bottom)
                    .transition(.opacity.combined(with: .offset(y: 14)))
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("toast")
            }
        }
    }
}

extension View {
    func toastHost(bottom: CGFloat = 76) -> some View { modifier(ToastHost(bottom: bottom)) }

    /// 普通页面（设置这些）的底和上面那一条
    func plainPage(_ title: String) -> some View {
        self.background(Theme.bg.ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .tabBar)
    }
}
