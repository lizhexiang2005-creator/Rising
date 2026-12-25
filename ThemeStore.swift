import SwiftUI

// 皮肤模式：经典蓝白 / 暗夜红黑
enum ThemeMode: String, CaseIterable, Identifiable {
    case classic = "经典"
    case noir = "暗夜"

    var id: String { rawValue }
    var subtitle: String {
        switch self { case .classic: "蓝白"; case .noir: "红黑" }
    }
}

// 一组完整的语义色 token。视图只认角色，不认具体色值。
struct ThemePalette {
    let tint: Color
    let ink: Color
    let muted: Color
    let faint: Color
    let canvas: Color
    let surface: Color
    let surfaceElevated: Color
    let separator: Color
    let income: Color
    let expense: Color
    let warning: Color
    let glassStroke: Color
    let cardShadow: Color
    let cardSurface: Color
    let cardStroke: Color
    let isDark: Bool

    static let classic = ThemePalette(
        tint: Color(red: 0.0, green: 0.478, blue: 1.0),
        ink: Color(red: 0.11, green: 0.11, blue: 0.12),
        muted: Color(red: 0.43, green: 0.43, blue: 0.45),
        faint: Color(red: 0.56, green: 0.56, blue: 0.58),
        canvas: Color(red: 0.961, green: 0.969, blue: 0.980),
        surface: Color.white,
        surfaceElevated: Color(red: 0.94, green: 0.94, blue: 0.95),
        separator: Color.black.opacity(0.12),
        income: Color(red: 0.0, green: 0.48, blue: 0.24),
        expense: Color(red: 0.84, green: 0.0, blue: 0.08),
        warning: Color.orange,
        glassStroke: Color.white.opacity(0.65),
        cardShadow: Color.black.opacity(0.06),
        cardSurface: Color.white,
        cardStroke: Color.black.opacity(0.055),
        isDark: false
    )

    static let noir = ThemePalette(
        tint: Color(red: 1.0, green: 0.231, blue: 0.188),   // #FF3B30
        ink: Color(red: 0.96, green: 0.96, blue: 0.97),
        muted: Color(red: 0.65, green: 0.65, blue: 0.67),
        faint: Color(red: 0.50, green: 0.50, blue: 0.52),
        canvas: Color(red: 0.043, green: 0.043, blue: 0.051), // #0B0B0D
        surface: Color(red: 0.11, green: 0.11, blue: 0.12),  // #1C1C1E
        surfaceElevated: Color(red: 0.16, green: 0.16, blue: 0.17),
        separator: Color.white.opacity(0.12),
        income: Color(red: 1.0, green: 0.42, blue: 0.38),    // 暗夜下用暖红系表示进账
        expense: Color(red: 1.0, green: 0.231, blue: 0.188),
        warning: Color(red: 1.0, green: 0.62, blue: 0.20),
        glassStroke: Color.white.opacity(0.10),
        cardShadow: Color.black.opacity(0.55),
        cardSurface: Color(red: 0.11, green: 0.11, blue: 0.12),
        cardStroke: Color.white.opacity(0.08),
        isDark: true
    )
}

// 全局主题状态。切换时 @Published 变化 → 视图树整体重建 → 所有计算色重新求值。
final class ThemeStore: ObservableObject {
    static let shared = ThemeStore()
    @Published var mode: ThemeMode {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "rising.theme") }
    }

    private init() {
        let saved = UserDefaults.standard.string(forKey: "rising.theme") ?? ""
        mode = ThemeMode(rawValue: saved) ?? .classic
    }

    var palette: ThemePalette {
        switch mode { case .classic: .classic; case .noir: .noir }
    }

    func toggle() {
        withAnimation(.easeInOut(duration: DS.Motion.normal)) { mode = (mode == .classic) ? .noir : .classic }
    }
}
