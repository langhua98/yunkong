import SwiftUI
import UIKit

// 控制台共用的小部件。

// MARK: 玻璃（只给浮在画面上的控制条和按钮用，内容本身不用）

/// iOS 26 用液态玻璃（Liquid Glass），老系统用毛玻璃材质
struct GlassBackground<S: Shape>: ViewModifier {
    let shape: S
    var interactive = false

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(interactive ? Glass.regular.interactive() : Glass.regular, in: shape)
        } else {
            content.background(.ultraThinMaterial, in: shape)
        }
    }
}

extension View {
    func glass<S: Shape>(_ shape: S, interactive: Bool = false) -> some View {
        modifier(GlassBackground(shape: shape, interactive: interactive))
    }
}

/// 浮在画面上的圆形按钮（关闭、统计、设置）
struct GlassCircleButton: View {
    let symbol: String
    let label: String
    var active = false
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.tap(); action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(active ? Theme.accent : Color.white)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glass(Circle(), interactive: true)
        .accessibilityLabel(label)
    }
}

// MARK: 状态

/// 在线状态：圆点 + 字（颜色不单独表示状态）
struct StatusLabel: View {
    let presence: Presence
    var checking = false

    var body: some View {
        HStack(spacing: 5) {
            if checking {
                ProgressView().controlSize(.mini)
            } else {
                Circle().fill(presence.color).frame(width: 7, height: 7)
            }
            Text(checking ? "检查中" : presence.label)
        }
        .font(.caption2.weight(.semibold))
    }
}

/// 卡片画面左上角的状态胶囊（压在画面上，所以用深色毛玻璃）
struct MediaPill<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        content
            .foregroundStyle(.white)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(.ultraThinMaterial, in: Capsule())
            .environment(\.colorScheme, .dark)
    }
}

/// 电池图标 + 百分比；低电量是红色，充电带闪电
struct BatteryLabel: View {
    let percent: Int
    var charging: Bool? = nil

    private var symbol: String {
        if charging == true { return "battery.100percent.bolt" }
        switch percent {
        case 88...: return "battery.100percent"
        case 63..<88: return "battery.75percent"
        case 38..<63: return "battery.50percent"
        case 13..<38: return "battery.25percent"
        default: return "battery.0percent"
        }
    }

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: symbol)
                .symbolRenderingMode(charging == true ? .multicolor : .monochrome)
                .foregroundStyle(percent <= 20 && charging != true ? Theme.danger : Color.primary)
            Text("\(percent)%").monospacedDigit()
        }
        .font(.caption2.weight(.semibold))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("电量 \(percent)%\(charging == true ? "，在充电" : "")")
    }
}

// MARK: 画面

/// 设备的「上次画面」；没有就是带设备图标的渐变底
struct DeviceThumbnail: View {
    let image: UIImage?
    let kind: DeviceKind
    var aspect: CGFloat = 4.0 / 3.0

    var body: some View {
        Color.clear
            .aspectRatio(aspect, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    ZStack {
                        LinearGradient(colors: [kind.tint.opacity(0.28), kind.tint.opacity(0.10)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                        Image(systemName: kind.symbol)
                            .font(.system(size: 34, weight: .regular))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(kind.tint)
                    }
                }
            }
            .clipped()
    }
}

// MARK: 控制按钮（照控制中心：圆形图标 + 下面一行字）

struct ControlTile: View {
    let title: String
    let symbol: String
    var on = false
    var onColor: Color = Theme.accent
    var busy = false
    var disabled = false

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                Circle().fill(on ? onColor : Theme.fill)
                if busy {
                    ProgressView()
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(on ? Color.white : (disabled ? Theme.faint : Theme.text))
                }
            }
            .frame(width: 56, height: 56)
            Text(title)
                .font(.caption)
                .foregroundStyle(disabled ? Theme.faint : Theme.text)
                .lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(on ? "开" : "")
    }
}

/// 按下去缩一点（自己画的按钮要有按下的样子）
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

// MARK: 数字格子（设备页的状态行）

struct StatCell: View {
    let title: String
    let value: String
    var color: Color = Theme.text
    var symbol: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(Theme.muted)
            HStack(spacing: 4) {
                if let symbol { Image(systemName: symbol).foregroundStyle(color) }
                Text(value).foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.7)
            }
            .font(.title3.weight(.semibold))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// MARK: 事件一行

struct EventRow: View {
    let event: ConsoleEvent
    let deviceTitle: String?
    let image: UIImage?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: event.symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(event.tint, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(Format.time.string(from: event.date))
                        .font(.caption).foregroundStyle(Theme.muted).monospacedDigit()
                }
                Text(event.summary).font(.subheadline).foregroundStyle(Theme.muted).lineLimit(2)
            }
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .padding(.vertical, 2)
    }

    private var title: String {
        let what = RemoteControl.label(event.action)
        guard let deviceTitle, !deviceTitle.isEmpty else { return what }
        return "\(what) · \(deviceTitle)"
    }
}
