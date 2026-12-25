import AppKit
import SwiftUI

// Apple 风格设计系统（语义色 + 系统字体 + 8pt 间距）
// 所有视觉常量集中于此；界面只引用语义角色，不直接写死色值。
enum DS {
    // MARK: - 语义色（随皮肤切换：经典蓝白 / 暗夜红黑）
    // 写成计算属性，视图里的 DS.tint 等写法不变，切换皮肤后自动取到新色。
    private static var palette: ThemePalette { ThemeStore.shared.palette }

    static var tint: Color { palette.tint }
    static var tintSoft: Color { tint.opacity(palette.isDark ? 0.18 : 0.10) }
    static var tintMid: Color { tint.opacity(palette.isDark ? 0.26 : 0.18) }

    static var ink: Color { palette.ink }
    static var muted: Color { palette.muted }
    static var faint: Color { palette.faint }

    static var canvas: Color { palette.canvas }
    static var surface: Color { palette.surface }
    static var surfaceElevated: Color { palette.surfaceElevated }

    static var separator: Color { palette.separator }
    static var separatorSoft: Color { palette.separator.opacity(0.5) }

    static var income: Color { palette.income }
    static var expense: Color { palette.expense }
    static var warning: Color { palette.warning }

    // MARK: - 间距（8pt 网格）
    enum Space {
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
    }

    // MARK: - 圆角（Bento 模块用更大圆角）
    enum Radius {
        static let control: CGFloat = 8
        static let card: CGFloat = 16
        static let panel: CGFloat = 22
    }

    // MARK: - 字体层级（SF Pro Rounded 统一全局，靠字号/字重分层）
    enum FontRole {
        // 大标题：月份、页面标题
        static let hero = Font.system(size: 32, weight: .bold, design: .rounded)
        // 区块标题：板块头、单位名
        static let section = Font.system(size: 19, weight: .semibold, design: .rounded)
        // 正文：列表项、主要信息
        static let body = Font.system(size: 15, weight: .medium, design: .rounded)
        // 次要：备注、说明
        static let secondary = Font.system(size: 13, weight: .regular, design: .rounded)
        // 标签：星期栏、小标注（加大加粗）
        static let label = Font.system(size: 15, weight: .semibold, design: .rounded)
        // 星期栏专用：真圆体中文字体，与日期数字（圆体）视觉同款
        static let weekdayRound = Font.custom("Hiragino Maru Gothic ProN", size: 15).weight(.semibold)
        // 右侧日程卡：汉字宋体（醒目规整），阿拉伯数字 Times New Roman
        static func cardHan(_ size: CGFloat) -> Font { .custom("STSong", size: size) }
        static func cardDigit(_ size: CGFloat) -> Font { .custom("Times New Roman", size: size) }
        // 混排：按字符拆分，数字/冒号用 Times New Roman，其余汉字用宋体
        static func cardMixed(_ text: String, size: CGFloat) -> AttributedString {
            var result = AttributedString()
            for ch in text {
                let isDigitish = ch.isNumber || ch == ":" || ch == "."
                let pieceFont: Font = isDigitish ? cardDigit(size) : cardHan(size)
                var piece = AttributedString(String(ch))
                piece.font = pieceFont
                result.append(piece)
            }
            return result
        }
        // 数字：金额、结余（等宽圆体便于对齐）
        static func number(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
            .system(size: size, weight: weight, design: .rounded)
        }
    }

    // MARK: - 动效
    enum Motion {
        static let quick = 0.18
        static let normal = 0.26
    }

    // MARK: - Bento / 玻璃质感
    static let bentoGap: CGFloat = 14                 // 模块间距
    static var glassTintTop: Color { palette.isDark ? Color(red: 0.35, green: 0.10, blue: 0.12) : Color(red: 0.86, green: 0.91, blue: 1.0) }
    static var glassTintBottom: Color { palette.isDark ? Color(red: 0.16, green: 0.12, blue: 0.20) : Color(red: 0.96, green: 0.90, blue: 0.96) }
    static var glassStroke: Color { palette.glassStroke }
    static var cardShadow: Color { palette.cardShadow }
    static var cardSurface: Color { palette.cardSurface }
    static var cardStroke: Color { palette.cardStroke }
}

// Bento 模块：毛玻璃底 + 高光描边 + 极轻阴影，让界面有层次不呆板。
struct BentoCard: ViewModifier {
    var highlighted = false
    func body(content: Content) -> some View {
        content
            .padding(DS.Space.l)
            .background(highlighted ? AnyShapeStyle(DS.tintSoft) : AnyShapeStyle(.regularMaterial))
            .clipShape(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                    .strokeBorder(DS.glassStroke, lineWidth: 1)
            )
            .shadow(color: DS.cardShadow, radius: 8, x: 0, y: 3)
    }
}

extension View {
    func bentoCard(highlighted: Bool = false) -> some View {
        modifier(BentoCard(highlighted: highlighted))
    }
}

// 纯白 Bento 大盒：整块不透明白 + 大圆角 + 柔和阴影，作为日期区背景。
// 与磨砂不同——用户要的是干净的白色便当盒，不是玻璃。
struct WhiteBento: ViewModifier {
    var radius: CGFloat = 20
    func body(content: Content) -> some View {
        content
            .background(DS.cardSurface, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(DS.cardStroke, lineWidth: 1)
            }
            .shadow(color: DS.cardShadow, radius: 16, x: 0, y: 6)
    }
}

extension View {
    func whiteBento(radius: CGFloat = 20) -> some View {
        modifier(WhiteBento(radius: radius))
    }
}

// 玻璃背景底衬：柔和色斑透过毛玻璃显出质感（纯白底做玻璃等于白做）。
struct GlassBackdrop: View {
    var body: some View {
        ZStack {
            DS.canvas
            Circle().fill(DS.glassTintTop.opacity(0.55))
                .frame(width: 340, height: 340)
                .blur(radius: 90)
                .offset(x: -280, y: -220)
            Circle().fill(DS.glassTintBottom.opacity(0.5))
                .frame(width: 380, height: 380)
                .blur(radius: 100)
                .offset(x: 300, y: 260)
        }
        .accessibilityHidden(true)
    }
}

// 语义色和旧色名对齐：让现有视图代码无需大改即可切到 Apple 色系。
// 旧名保留，值改为 Apple 语义色，逐步替换即可。
var ink: Color { DS.ink }
var muted: Color { DS.muted }
var accent: Color { DS.tint }
var line: Color { DS.separator }
var paper: Color { DS.canvas }
var paperShade: Color { DS.surface }
var selection: Color { DS.tintSoft }
var tintSoft: Color { DS.tintSoft }
var blush: Color { DS.tintMid }
var incomeGreen: Color { DS.income }
var clay: Color { DS.expense }

// MARK: - 文艺字体（霞鹜文楷，开源 SIL OFL，可随安装包分发）
// 嵌入 Resources/Fonts，启动时向 CoreText 注册，不依赖用户系统是否装过该字体。
enum VerseFont {
    private static var registered = false

    static func registerIfNeeded() {
        guard !registered else { return }
        registered = true
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("Fonts") else { return }
        let names = ["LXGWWenKai-Regular.ttf", "LXGWWenKai-Light.ttf"]
        for name in names {
            let fontURL = url.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: fontURL.path) else { continue }
            var error: Unmanaged<CFError>?
            CTFontManagerRegisterFontsForURL(fontURL as CFURL, .process, &error)
        }
    }

    // 完整字体名（从字体文件读出的 full name）；Light 更纤细，更贴文艺气质
    static let regularName = "LXGW WenKai"
    static let lightName = "LXGW WenKai Light"

    static func regular(_ size: CGFloat) -> Font {
        guard NSFont(name: regularName, size: size) != nil else { return .system(size: size, design: .serif) }
        return .custom(regularName, size: size, relativeTo: .body)
    }
    static func light(_ size: CGFloat) -> Font {
        guard NSFont(name: lightName, size: size) != nil else { return .system(size: size, weight: .light, design: .serif) }
        return .custom(lightName, size: size, relativeTo: .body)
    }
}
