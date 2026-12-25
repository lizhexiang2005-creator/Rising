import SwiftUI

// 完整日期选择器：选年 → 选月 → 选日，跳到具体某天。
// 缩放浮现，慢而丝滑；尊重"减少动态效果"。
struct FullDatePicker: View {
    @Binding var month: Date
    let calendar: BookCalendar
    let onPick: (Date) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var draftYear: Int
    @State private var draftMonth: Int
    @State private var showYearStrip = false

    private let monthColumns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 4)
    private let dayColumns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 7)
    private let weekSymbols = ["一", "二", "三", "四", "五", "六", "日"]

    init(month: Binding<Date>, calendar: BookCalendar, onPick: @escaping (Date) -> Void) {
        self._month = month
        self.calendar = calendar
        self.onPick = onPick
        let y = calendar.calendar.component(.year, from: month.wrappedValue)
        let m = calendar.calendar.component(.month, from: month.wrappedValue)
        self._draftYear = State(initialValue: y)
        self._draftMonth = State(initialValue: m)
        self._showYearStrip = State(initialValue: false)
    }

    private var years: [Int] { Array((draftYear - 8)...(draftYear + 8)) }

    private var firstWeekdayIndex: Int {
        guard let first = date(day: 1) else { return 0 }
        let w = calendar.calendar.component(.weekday, from: first) // 1=周日
        return (w + 5) % 7 // 周一=0
    }

    private var daysInMonth: Int {
        guard let first = date(day: 1),
              let range = calendar.calendar.range(of: .day, in: .month, for: first) else { return 30 }
        return range.count
    }

    private var todayKey: String { calendar.day(Date()) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 顶部标题 + 年份（点年份展开选年条）
            HStack(spacing: 6) {
                Button {
                    withAnimation(anim) { showYearStrip.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Text("\(draftYear) 年")
                            .font(.system(size: 19, weight: .bold, design: .rounded))
                            .foregroundStyle(ink)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(accent)
                            .rotationEffect(.degrees(showYearStrip ? 180 : 0))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("选择年份")

                Spacer(minLength: 0)
                Text("选择日期")
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(muted)
            }
            .padding(.horizontal, DS.Space.l)
            .padding(.top, DS.Space.m)
            .padding(.bottom, DS.Space.s)

            if showYearStrip {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(years, id: \.self) { y in
                            Button {
                                withAnimation(anim) {
                                    draftYear = y
                                    showYearStrip = false
                                }
                            } label: {
                                Text("\(y)")
                                    .font(.system(size: 12, weight: y == draftYear ? .bold : .medium, design: .rounded))
                                    .foregroundStyle(y == draftYear ? .white : ink)
                                    .padding(.horizontal, 12)
                                    .frame(height: 28)
                                    .background(y == draftYear ? accent : DS.tintSoft,
                                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, DS.Space.l)
                }
                .padding(.bottom, DS.Space.s)
                .transition(.scale(scale: 0.96).combined(with: .opacity))
            }

            Divider().padding(.horizontal, DS.Space.l)

            // 月份网格（点选后展开下面的日期，不关闭）
            LazyVGrid(columns: monthColumns, spacing: 8) {
                ForEach(1...12, id: \.self) { m in
                    Button {
                        withAnimation(anim) { draftMonth = m }
                    } label: {
                        Text("\(m)月")
                            .font(.system(size: 13, weight: m == draftMonth ? .bold : .medium, design: .rounded))
                            .foregroundStyle(m == draftMonth ? .white : ink)
                            .frame(maxWidth: .infinity)
                            .frame(height: 32)
                            .background(m == draftMonth ? accent : DS.surface,
                                        in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay {
                                if m != draftMonth {
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .strokeBorder(DS.separator, lineWidth: 1)
                                }
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(draftYear)年\(m)月")
                }
            }
            .padding(.horizontal, DS.Space.l)
            .padding(.top, DS.Space.s)

            Divider().padding(.horizontal, DS.Space.l)

            // 星期头
            HStack(spacing: 4) {
                ForEach(weekSymbols, id: \.self) { w in
                    Text(w)
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundStyle(muted)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, DS.Space.l)
            .padding(.top, DS.Space.s)

            // 日期网格
            LazyVGrid(columns: dayColumns, spacing: 4) {
                ForEach(0..<firstWeekdayIndex, id: \.self) { _ in
                    Color.clear.frame(height: 30)
                }
                ForEach(1...daysInMonth, id: \.self) { d in
                    Button {
                        if let picked = date(day: d) { onPick(picked) }
                    } label: {
                        Text("\(d)")
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(isToday(d) ? .white : ink)
                            .frame(maxWidth: .infinity)
                            .frame(height: 30)
                            .background(isToday(d) ? accent : .clear,
                                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(draftYear)年\(draftMonth)月\(d)日")
                }
            }
            .padding(.horizontal, DS.Space.l)
            .padding(.bottom, DS.Space.l)
        }
        .frame(width: 340)
        .whiteBento(radius: 18)
        // 进场动效由外层浮层统一控制，此处不再叠加 transition
    }

    private var anim: Animation? {
        reduceMotion ? nil : .spring(response: 0.5, dampingFraction: 0.84, blendDuration: 0.2)
    }

    private func date(day: Int) -> Date? {
        var comps = DateComponents()
        comps.year = draftYear
        comps.month = draftMonth
        comps.day = day
        return calendar.calendar.date(from: comps)
    }

    private func isToday(_ day: Int) -> Bool {
        guard let d = date(day: day) else { return false }
        return calendar.day(d) == todayKey
    }
}
