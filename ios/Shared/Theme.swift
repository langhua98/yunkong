import SwiftUI
import UIKit

// 界面风格：照苹果的设计规范（Human Interface Guidelines）。
// - 颜色全用系统语义色：自动适配深色、浅色、高对比度，不自己写死颜色值。
// - 强调色是系统蓝（和图标一样），只给主要操作和「开着」的状态。
// - 颜色只表示状态，而且总配着字或图标：绿 = 在线，橙 = 电量低 / 在等，红 = 失败 / 删除。
// - 字体全用系统文字样式（.headline、.caption…），跟着「更大字体」设置变大。

extension Color {
    /// 深色、浅色各一种颜色（只给演示画面这种非界面的地方用）
    init(dark: UInt32, light: UInt32) {
        self.init(UIColor { t in UIColor(hex: t.userInterfaceStyle == .dark ? dark : light) })
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
                  blue: CGFloat(hex & 0xff) / 255, alpha: 1)
    }
}

enum Theme {
    // 背景和卡片：分组背景三层
    static let bg = Color(uiColor: .systemGroupedBackground)
    static let card = Color(uiColor: .secondarySystemGroupedBackground)
    static let raised = Color(uiColor: .tertiarySystemGroupedBackground)
    /// 控制按钮没开时的底色
    static let fill = Color(uiColor: .tertiarySystemFill)
    // 文字
    static let text = Color(uiColor: .label)
    static let muted = Color(uiColor: .secondaryLabel)
    static let faint = Color(uiColor: .tertiaryLabel)
    // 状态
    static let accent = Color(uiColor: .systemBlue)
    static let online = Color(uiColor: .systemGreen)
    static let warning = Color(uiColor: .systemOrange)
    static let danger = Color(uiColor: .systemRed)
    static let torch = Color(uiColor: .systemYellow)
    static let night = Color(uiColor: .systemIndigo)

    // 圆角（连续曲率，和系统卡片一样）
    static let cardRadius: CGFloat = 18
    static let tileRadius: CGFloat = 16

    // 旧名字：从小橘推送拿来的移动侦测页还在用，都指到上面的语义色
    static let orange = accent
    static let orangeText = accent
    static let redText = danger
    static let green = online
}

// MARK: 震动

enum Haptics {
    /// 点按钮
    static func tap() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    /// 切换选项
    static func select() { UISelectionFeedbackGenerator().selectionChanged() }
    static func medium() { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    static func warning() { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
    static func error() { UINotificationFeedbackGenerator().notificationOccurred(.error) }
}
