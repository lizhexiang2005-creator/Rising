import SwiftUI

// 年月选择器：点"M月"弹年历，点"yyyy"在下方展开选年。
// 缩放浮现动画，慢而丝滑；尊重"减少动态效果"。
struct CalendarPicker: View {
    @Binding var month: Date
    let calendar: BookCalendar
    var startWithYears = false
    let onPick: (Date) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showYears = false

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 4)
    private var currentYear: Int { calendar.calendar.component(.year, from: month) }
    private var currentMonth: Int { calendar.calendar.component(.month, from: month) }

    // 年份条：当前年前后各 8 年
    private var years: [Int] {
        let now = currentYear
        return Array((now - 8)...(now + 8))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 顶部：年份 + 提示（点年份在下方展开选年）
            Button {
                withAnimation(anim) { showYears.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Text("\(currentYear) 年")
                        .font(.system(size: 19, weight: .bold, design: .rounded))
                        .foregroundStyle(ink)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(accent)
                        .rotationEffect(.degrees(showYears ? 180 : 0))
                    Spacer(minLength: 0)
                    Text("选择年份")
                        .font(.system(size: 11, design: .rounded))
                        .foregroundStyle(muted)
                }
                .padding(.horizontal, DS.Space.l)
                .padding(.top, DS.Space.m)
                .padding(.bottom, DS.Space.s)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("选择年份，当前 \(currentYear) 年")
            .accessibilityAddTraits(showYears ? .isSelected : [])

            // 选年条（点年份后浮现）
            if showYears {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(years, id: \.self) { year in
                            Button {
                                pick(year: year, month: currentMonth)
                            } label: {
                                Text("\(year)")
                                    .font(.system(size: 12, weight: year == currentYear ? .bold : .medium, design: .rounded))
                                    .foregroundStyle(year == currentYear ? .white : ink)
                                    .padding(.horizontal, 12)
                                    .frame(height: 28)
                                    .background(year == currentYear ? accent : DS.tintSoft,
                                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(year) 年")
                        }
                    }
                    .padding(.horizontal, DS.Space.l)
                }
                .padding(.bottom, DS.Space.s)
                .transition(.scale(scale: 0.96).combined(with: .opacity))
            }

            Divider().padding(.horizontal, DS.Space.l)

            // 12 个月网格
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(1...12, id: \.self) { m in
                    Button {
                        pick(year: currentYear, month: m)
                    } label: {
                        VStack(spacing: 3) {
                            Text("\(m)月")
                                .font(.system(size: 14, weight: m == currentMonth ? .bold : .medium, design: .rounded))
                                .foregroundStyle(m == currentMonth ? .white : ink)
                            Text(shortWeekday(for: m))
                                .font(.system(size: 9, design: .rounded))
                                .foregroundStyle(m == currentMonth ? .white.opacity(0.8) : muted)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 52)
                        .background(m == currentMonth ? accent : DS.surface,
                                    in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay {
                            if m != currentMonth {
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .strokeBorder(DS.separator, lineWidth: 1)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(currentYear)年\(m)月")
                    .accessibilityAddTraits(m == currentMonth ? .isSelected : [])
                }
            }
            .padding(DS.Space.l)
        }
        .frame(width: 340)
        .whiteBento(radius: 18)
        // 缩放浮现：进入减速、稍慢丝滑
        // 进场动效由外层浮层统一控制，此处不再叠加 transition
        .animation(anim, value: showYears)
        .onAppear { if startWithYears { showYears = true } }
    }

    private var anim: Animation? {
        reduceMotion ? nil : .spring(response: 0.55, dampingFraction: 0.82, blendDuration: 0.2)
    }

    private func shortWeekday(for monthNumber: Int) -> String {
        let comps = DateComponents(year: currentYear, month: monthNumber, day: 1)
        guard let date = calendar.calendar.date(from: comps) else { return "" }
        let first = calendar.calendar.component(.weekday, from: date)
        let symbols = ["日", "一", "二", "三", "四", "五", "六"]
        return "周" + symbols[first - 1] + "始"
    }

    private func pick(year: Int, month monthNumber: Int) {
        var comps = DateComponents()
        comps.year = year
        comps.month = monthNumber
        comps.day = 1
        guard let date = calendar.calendar.date(from: comps) else { return }
        withAnimation(anim) { self.month = date }
        onPick(date)
    }
}
