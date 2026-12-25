import SwiftUI

let brandName = "Rising"

struct RixinIcon: View {
    let size: CGFloat

    var body: some View {
        let silhouette = RoundedRectangle(cornerRadius: size * 0.23)
        ZStack {
            silhouette.fill(LinearGradient(colors: [.white, Color(red: 0.949, green: 0.957, blue: 0.973)],
                                           startPoint: .top, endPoint: .bottom))
            silhouette.strokeBorder(Color(red: 0.86, green: 0.82, blue: 0.82),
                                    lineWidth: max(0.65, size * 0.0028))
            // 与 App 图标同款「翻页见日」图案，坐标按放大后的图标 1:1 对应；
            // 裁进白底轮廓：保证任何元素都不会溢出圆角方块
            RixinMark()
                .clipShape(silhouette)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

private struct RixinMark: View {
    // 与 logo 生成脚本同一组颜色
    private let blueTop = Color(red: 0.102, green: 0.573, blue: 1.0)     // #1A92FF
    private let blueBottom = Color(red: 0.024, green: 0.412, blue: 0.886) // #0669E2
    private let darkBlue = Color(red: 0.027, green: 0.388, blue: 0.808)  // #0763CE
    private let sunTop = Color(red: 1.0, green: 0.769, blue: 0.337)      // #FFC456
    private let sunBottom = Color(red: 0.969, green: 0.62, blue: 0.024)  // #F79E06

    var body: some View {
        GeometryReader { proxy in
            let s = proxy.size.width
            ZStack {
                // 右上角朝阳：半掩在日历后（左下移一点，遮挡稍多），轻微纵向渐变提质感
                Circle()
                    .fill(LinearGradient(colors: [sunTop, sunBottom],
                                         startPoint: .top, endPoint: .bottom))
                    .frame(width: s * 0.26, height: s * 0.26)
                    .position(x: s * 0.755, y: s * 0.27)

                // 日历主体：水晶质感 = 极轻纵向渐变 + 上半部玻璃反光
                RoundedRectangle(cornerRadius: s * 0.0924)
                    .fill(LinearGradient(colors: [blueTop, blueBottom],
                                         startPoint: .top, endPoint: .bottom))
                    .overlay(alignment: .top) {
                        LinearGradient(colors: [.white.opacity(0.26), .white.opacity(0.0)],
                                       startPoint: .top, endPoint: .bottom)
                            .frame(height: s * 0.34)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: s * 0.0924))
                    .frame(width: s * 0.7128, height: s * 0.6072)
                    .position(x: s * 0.4406, y: s * 0.5792)

                // 深蓝顶栏：顶部两角圆润、底部平切
                Path { path in
                    func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                        CGPoint(x: x * s, y: y * s)
                    }
                    path.move(to: point(0.0842, 0.4340))
                    path.addLine(to: point(0.0842, 0.3680))
                    path.addQuadCurve(to: point(0.1766, 0.2756), control: point(0.0842, 0.2756))
                    path.addLine(to: point(0.7046, 0.2756))
                    path.addQuadCurve(to: point(0.7970, 0.3680), control: point(0.7970, 0.2756))
                    path.addLine(to: point(0.7970, 0.4340))
                    path.closeSubpath()
                }
                .fill(darkBlue)

                // 两个装订环
                RoundedRectangle(cornerRadius: s * 0.033)
                    .fill(blueTop)
                    .frame(width: s * 0.066, height: s * 0.1716)
                    .position(x: s * 0.2756, y: s * 0.2690)
                RoundedRectangle(cornerRadius: s * 0.033)
                    .fill(blueTop)
                    .frame(width: s * 0.066, height: s * 0.1716)
                    .position(x: s * 0.6056, y: s * 0.2690)

                // 白色圆点
                // 三点等距：0.2426 / 0.4406 / 0.6386（间距均为 0.198，与 App 图标一致）
                ForEach([(0.2426, 0.5792), (0.4406, 0.5792), (0.6386, 0.5792),
                         (0.2426, 0.7244), (0.4406, 0.7244)], id: \.0) { px, py in
                    Circle()
                        .fill(Color.white.opacity(0.94))
                        .frame(width: s * 0.0528, height: s * 0.0528)
                        .position(x: s * px, y: s * py)
                }
            }
            // 图样整体右移：太阳偏右后构图更平衡
            .offset(x: s * 0.026)
        }
    }
}
