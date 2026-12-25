import SwiftUI

// 月份翻页：书页式横翻 + 翻动时的 3D 纸页感。
// 相邻月平时整页移出框外，页面完全平整；月份切换时，整个日历像一张纸被
// 轻轻带起（绕书脊倾斜 + 纸背阴影扫过），再落回平整。落定绝不残留倾斜。
// 尊重"减少动态效果"时退回瞬时横移。
struct MonthPager<Page: View>: View {
    let month: Date
    let calendar: BookCalendar
    @ViewBuilder let page: (Date) -> Page
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Position: Identifiable {
        let id: Date
        let offset: Int
    }

    var body: some View {
        let current = calendar.monthStart(month)
        let positions = (-1...1).compactMap { offset in
            calendar.calendar.date(byAdding: .month, value: offset, to: current)
                .map { Position(id: $0, offset: offset) }
        }
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                ForEach(positions) { position in
                    let active = position.offset == 0
                    page(position.id)
                        .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
                        .drawingGroup(opaque: false)   // 光栅化：翻页只变换贴图，不重算 42 个格子
                        // 相邻月整页移出框外；落定后只有当前页在框内，完全平整
                        .offset(x: CGFloat(position.offset) * geometry.size.width)
                        .allowsHitTesting(active)
                        .accessibilityHidden(!active)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
            .contentShape(Rectangle())
            // 书页横移：高阻尼 spring，带纸张重量，不回弹不拖沓
            .animation(reduceMotion ? nil : .spring(response: 0.58, dampingFraction: 0.92, blendDuration: 0.22),
                       value: current)
            // 翻页瞬间：整页绕书脊带起一个小角度再落平，配合纸背阴影——"翻书"的重量感。
            .modifier(PageTurnKick(month: current, reduceMotion: reduceMotion))
        }
    }
}

// 翻页脉冲：月份一变，纸页先立起（最多 11°）再弹回 0。
// 角度始终会在动画结束后归零，绝不停在半翻状态；连续快速翻页也会重置。
private struct PageTurnKick: ViewModifier {
    let month: Date
    let reduceMotion: Bool
    @State private var angle: Double = 0
    @State private var lastMonth: Date?

    func body(content: Content) -> some View {
        content
            .rotation3DEffect(.degrees(reduceMotion ? 0 : angle),
                              axis: (x: 0, y: 1, z: 0), anchor: .leading,
                              anchorZ: 0, perspective: 1.25)
            // 阴影随角度加深：纸页被带起时背面投下的影子
            .shadow(color: Color.black.opacity(reduceMotion ? 0 : min(abs(angle) / 90, 0.22)),
                    radius: reduceMotion ? 0 : abs(angle) * 0.9,
                    x: reduceMotion ? 0 : (angle > 0 ? -7 : 7), y: 3)
            .onChange(of: month) { newMonth in
                guard !reduceMotion else { return }
                let forward = lastMonth.map { newMonth > $0 } ?? true
                lastMonth = newMonth
                // 取消旧动画，立起 → 弹回，两个动作串行
                withAnimation(.easeOut(duration: 0.14)) {
                    angle = forward ? -11 : 11
                }
                withAnimation(.spring(response: 0.52, dampingFraction: 0.82).delay(0.14)) {
                    angle = 0
                }
            }
    }
}
