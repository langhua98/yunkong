import SwiftUI
import UIKit

// 界面风格（第二版设计，和网页版 0.5 同一套颜色）。
// - 只有一种强调色：蓝。黄 = 要留意（没回应、快没电），红 = 删掉、没成功。
// - 正常的什么都不写，不对劲才出黄标签。
// - 画面上的按钮是玻璃的（iOS 26 用液态玻璃，见 App/UI.swift）。
// - 字体用系统文字样式，跟着「更大字体」设置变大。

extension Color {
    /// 深色、浅色各一种颜色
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
    // 底
    static let bg = Color(dark: 0x060c18, light: 0xf4f7fc)
    static let sheet = Color(dark: 0x0b1322, light: 0xffffff)
    static let card = Color(dark: 0x131d30, light: 0xffffff)
    /// 白底页面上的卡片
    static let inset = Color(dark: 0x131d30, light: 0xf4f7fc)
    /// 方向盘那块的底
    static let pad = Color(dark: 0x131d30, light: 0xedf3fd)
    /// 浅蓝：没按下的按钮、说明
    static let tint = Color(dark: 0x142a52, light: 0xe6effe)
    /// 灰蓝：没图的地方、滑块和分段的槽
    static let track = Color(dark: 0x1c2840, light: 0xe2e8f2)
    static let line = Color(dark: 0x1f2b42, light: 0xe4eaf3)
    /// 分段里选中的那一格
    static let seg = Color(dark: 0x33456a, light: 0xffffff)
    // 字
    static let text = Color(dark: 0xffffff, light: 0x0a1730)
    static let muted = Color(dark: 0x9fadc6, light: 0x56627a)
    static let faint = Color(dark: 0x6f7d98, light: 0x8c97ab)
    // 蓝：accent 是字和图标，fill 是实心按钮
    static let accent = Color(dark: 0x6aa8ff, light: 0x0b62e4)
    static let fill = Color(dark: 0x1b6ef0, light: 0x0b62e4)
    // 时间条：有录像、有动静（有人来用 fill）
    static let rec = Color(dark: 0x1a3462, light: 0xd3e3fc)
    static let mid = Color(dark: 0x3f78cf, light: 0x6ea3f3)
    // 方向盘
    static let disc = Color(dark: 0x1e2c49, light: 0xf9fbff)
    static let hub = Color(dark: 0x121b2e, light: 0xe6effe)
    // 不对劲
    static let warn = Color(uiColor: UIColor(hex: 0xffc24d))
    static let onWarn = Color(uiColor: UIColor(hex: 0x2b1a00))
    static let bad = Color(dark: 0xff7a70, light: 0xc81e14)
    /// 画面底下的深蓝（不分深色浅色）
    static let deep = Color(uiColor: UIColor(hex: 0x0a1730))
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
