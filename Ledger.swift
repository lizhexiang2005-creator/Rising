import AppKit
import SwiftUI

// 颜色常量已迁移至 DesignSystem.swift（Apple 风格语义色）。

// 双指左右横滑统一分发：macOS 的横滑以滚轮 deltaX 形式送达，用本地事件监听捕获。
// 日历页横滑＝翻月；其余功能页横滑＝切换底部导航页。单一监听避免两套手势打架。
// 关键：一次滑动手势会产生几十个滚轮事件——累计位移达到阈值才触发「一次」，
// 触发完立即锁定，直到手势结束（事件停歇 0.25s）才解锁，避免划一下连跳多页。
private final class SwipeGate {
    var accumulated: CGFloat = 0
    var locked = false
    var unlockWork: DispatchWorkItem?
    var lastEventTime: TimeInterval = 0
}

private struct WorkspaceSwipeModifier: ViewModifier {
    @Binding var selection: WorkspaceTab
    @Binding var month: Date
    @Binding var selected: Date
    let calendar: BookCalendar
    @State private var monitor: Any?
    @State private var gate = SwipeGate()

    // 累计多少横向位移算一次翻页
    private let threshold: CGFloat = 22
    // 手势结束判定：距上一个滚轮事件超过这个秒数
    private let gestureGap: TimeInterval = 0.25

    func body(content: Content) -> some View {
        content
            .onAppear {
                guard monitor == nil else { return }
                monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
                    // 只处理以横向为主的滑动
                    guard abs(event.deltaX) > abs(event.deltaY), abs(event.deltaX) > 0.5 else {
                        return event
                    }

                    let now = ProcessInfo.processInfo.systemUptime
                    // 距上次事件太久 → 新手势，重置累计
                    if now - gate.lastEventTime > gestureGap {
                        gate.accumulated = 0
                        gate.locked = false
                        gate.unlockWork?.cancel()
                    }
                    gate.lastEventTime = now

                    // 安排手势结束后的清理（每次事件都顺延）
                    gate.unlockWork?.cancel()
                    let work = DispatchWorkItem {
                        gate.accumulated = 0
                        gate.locked = false
                    }
                    gate.unlockWork = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + gestureGap, execute: work)

                    // 已触发过一次 → 本次手势剩余事件全部吞掉
                    if gate.locked { return nil }

                    gate.accumulated += event.deltaX
                    guard abs(gate.accumulated) >= threshold else { return nil }

                    // 达到阈值：触发且只触发一次，立即锁定
                    gate.locked = true
                    let shift = gate.accumulated > 0 ? -1 : 1
                    if selection == .calendar {
                        // 日历页：翻月。只改数据，滑动动画统一由 MonthPager 驱动
                        if let next = calendar.calendar.date(byAdding: .month, value: shift,
                                                              to: calendar.monthStart(month)) {
                            month = next
                            selected = next
                        }
                    } else {
                        // 其余页：切换底部功能页
                        let tabs = WorkspaceTab.allCases
                        if let index = tabs.firstIndex(of: selection) {
                            let next = index + shift
                            if tabs.indices.contains(next) {
                                withAnimation(.easeInOut(duration: DS.Motion.quick)) {
                                    selection = tabs[next]
                                }
                            }
                        }
                    }
                    return nil
                }
            }
            .onDisappear {
                if let monitor { NSEvent.removeMonitor(monitor) }
                monitor = nil
                gate.unlockWork?.cancel()
            }
    }
}

func money(_ cents: Int64) -> String {
    (Decimal(cents) / 100).formatted(.currency(code: "CNY").locale(Locale(identifier: "zh_CN")))
}

// 标题行按钮锚点：年月选择卡片要显示在按钮正下方，按钮上报自己在日历区的位置。
// MonthPager 三页都会渲染标题（prev/当前/next）——reduce 取 minX 离 0 最近的那份（当前页）。
private struct MonthAnchorKey: PreferenceKey {
    static var defaultValue: CGRect = .null
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if value.isNull || abs(next.minX) < abs(value.minX) { value = next }
    }
}

private struct YearAnchorKey: PreferenceKey {
    static var defaultValue: CGRect = .null
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if value.isNull || abs(next.minX) < abs(value.minX) { value = next }
    }
}

// 「选日期」按钮锚点：完整日期选择卡显示在按钮正下方
private struct DateButtonAnchorKey: PreferenceKey {
    static var defaultValue: CGRect = .null
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if value.isNull || abs(next.minX) < abs(value.minX) { value = next }
    }
}

struct BookCalendar {
    var calendar: Calendar
    init(timeZone: TimeZone = .current) {
        calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
    }

    func day(_ date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    func date(for day: String) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    func monthStart(_ date: Date) -> Date {
        calendar.dateInterval(of: .month, for: date)!.start
    }

    func addingDays(_ days: Int, to date: Date) -> Date {
        calendar.date(byAdding: .day, value: days, to: date)!
    }

    func dates(in month: Date, minimumWeeks: Int = 1) -> [Date] {
        let start = monthStart(month)
        let offset = (calendar.component(.weekday, from: start) + 5) % 7
        let dayCount = calendar.range(of: .day, in: .month, for: month)!.count
        let cellCount = max(minimumWeeks, (offset + dayCount + 6) / 7) * 7
        return (0..<cellCount).map { addingDays($0 - offset, to: start) }
    }

    func label(_ date: Date, _ format: String, locale: String = "zh_CN") -> String {
        DateFormatterCache.formatter(format: format,
                                     locale: locale,
                                     timeZone: calendar.timeZone,
                                     calendarIdentifier: calendar.identifier)
            .string(from: date)
    }
}

// DateFormatter 的创建成本远高于格式化本身。主日历常驻三页 × 42 个日期格，
// 每个格子的读屏标签都要格式化一次；翻月、点选日期时整棵树重算，
// 每次都新建 formatter 是白白的重复开销。这里按「格式 + 语言 + 时区 + 日历」缓存复用。
// NSDateFormatter 自 macOS 10.9 起可并发格式化；本项目全部在主线程调用，加锁只是兜底。
private enum DateFormatterCache {
    private static var cache: [String: DateFormatter] = [:]
    private static let lock = NSLock()

    static func formatter(format: String, locale: String, timeZone: TimeZone,
                          calendarIdentifier: Calendar.Identifier) -> DateFormatter {
        let key = "\(format)|\(locale)|\(timeZone.identifier)|\(calendarIdentifier)"
        lock.lock()
        defer { lock.unlock() }
        if let cached = cache[key] { return cached }
        let formatter = DateFormatter()
        var calendar = Calendar(identifier: calendarIdentifier)
        calendar.timeZone = timeZone
        formatter.locale = Locale(identifier: locale)
        formatter.calendar = calendar
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        cache[key] = formatter
        return formatter
    }
}

enum Direction: String, CaseIterable, Codable, Identifiable {
    case expense = "支出"
    case income = "收入"

    var id: Self { self }
    var icon: String { self == .expense ? "arrow.up.right" : "arrow.down.left" }
    var color: Color { self == .expense ? clay : incomeGreen }
    var sign: String { self == .expense ? "−" : "+" }
    var defaultCategory: String { self == .expense ? "日常" : "其他" }
}

struct Entry: Codable, Identifiable, Equatable {
    var id = UUID()
    var day: String
    var direction: Direction
    var cents: Int64
    var category: String
    var note: String
}

struct Totals {
    var income: Int64 = 0
    var expense: Int64 = 0
    var balance: Int64 { income - expense }

    init(_ entries: [Entry]) {
        for entry in entries {
            switch entry.direction {
            case .income: income += entry.cents
            case .expense: expense += entry.cents
            }
        }
    }
}

enum LedgerError: LocalizedError {
    case invalidAmount, locked, invalidEntries

    var errorDescription: String? {
        switch self {
        case .invalidAmount: "请输入大于零的金额，最多保留两位小数。单笔金额须小于 10 亿元。"
        case .locked: "账本未能读取，为保护原始数据，当前无法保存。"
        case .invalidEntries: "账本中有无法识别的记录。"
        }
    }
}

func parseAmount(_ text: String) throws -> Int64 {
    let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "。", with: ".")
    guard cleaned.range(of: #"^[0-9]{1,9}(\.[0-9]{1,2})?$"#, options: .regularExpression) != nil,
          let amount = Decimal(string: cleaned, locale: Locale(identifier: "en_US_POSIX")), amount > 0 else {
        throw LedgerError.invalidAmount
    }
    return NSDecimalNumber(decimal: amount * 100).int64Value
}

final class Ledger: ObservableObject {
    @Published private(set) var entries: [Entry] = []
    private(set) var loadError: String?
    private let file: URL

    static var storage: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CalendarLedger", isDirectory: true).appendingPathComponent("ledger.json")
    }

    init(file: URL = Ledger.storage) {
        self.file = file
        do {
            let decoded = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: file))
            guard Set(decoded.map(\.id)).count == decoded.count,
                  decoded.allSatisfy({ $0.cents > 0 && $0.cents < 100_000_000_000 }) else {
                throw LedgerError.invalidEntries
            }
            entries = decoded
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            // A new ledger starts empty.
        } catch {
            loadError = "无法打开本地账本。原文件已保留。\n\(file.path)\n\(error.localizedDescription)"
        }
    }

    func upsert(_ entry: Entry) throws {
        var updated = entries
        if let index = updated.firstIndex(where: { $0.id == entry.id }) {
            updated[index] = entry
        } else {
            updated.append(entry)
        }
        try persist(updated)
    }

    func remove(_ entry: Entry) throws {
        try persist(entries.filter { $0.id != entry.id })
    }

    func spending(days: Int, through today: Date, using calendar: BookCalendar) -> Int64 {
        let start = calendar.day(calendar.addingDays(1 - days, to: today))
        let end = calendar.day(today)
        return Totals(entries.filter { $0.day >= start && $0.day <= end }).expense
    }

    private func persist(_ updated: [Entry]) throws {
        guard loadError == nil else { throw LedgerError.locked }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(updated).write(to: file, options: .atomic)
        entries = updated
    }
}

// 年份区下方的星期标签：选中日期变化时按方向滚动切换——
// 换到更晚的日期，新星期从下方滑入、旧的向上滑出；更早则相反。
// 自带旧值捕获，主视图各处改 selected 均无需逐处包动画。
private struct RollingWeekday: View {
    let date: Date
    let color: Color
    var calendar = BookCalendar()
    @State var current: Date?
    @State var upward = true

    var body: some View {
        ZStack {
            if let current {
                Text(calendar.label(current, "EEEE", locale: "en_US").uppercased())
                    .font(.system(size: 9, weight: .semibold, design: .rounded))
                    .foregroundStyle(color)
                    .id(current)
                    .transition(.asymmetric(
                        insertion: .move(edge: upward ? .bottom : .top).combined(with: .opacity),
                        removal: .move(edge: upward ? .top : .bottom).combined(with: .opacity)))
            }
        }
        .onChange(of: date) { old, new in
            upward = new > old
            withAnimation(.timingCurve(0.22, 0.61, 0.36, 1, duration: 0.45)) {
                current = new
            }
        }
        .onAppear { current = date }
    }
}

// 「日程 / 账目」添加选择卡：圆圈加号按钮弹出，两行选项，视觉与行操作菜单同语言
struct AddChoiceCard: View {
    let onPick: (Bool) -> Void   // true=日程 false=账目

    static let width: CGFloat = 132
    static let height: CGFloat = 72

    var body: some View {
        VStack(spacing: 2) {
            choiceRow(icon: "calendar.badge.plus", label: "日程", tint: accent) { onPick(true) }
            choiceRow(icon: "creditcard", label: "账目", tint: DS.muted) { onPick(false) }
        }
        .padding(5)
        .frame(width: Self.width)
        .background(DS.cardSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(DS.cardStroke, lineWidth: 1))
        .shadow(color: DS.cardShadow, radius: 12, x: 0, y: 5)
    }

    private func choiceRow(icon: String, label: String, tint: Color,
                           action: @escaping () -> Void) -> some View {
        Button {
            action()
        } label: {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(tint)
                Text(label)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(ink)
            }
            // 去掉 Spacer，图标+文字作为一组在卡片内水平居中，不再顶到左边
            .frame(maxWidth: .infinity, alignment: .center)
            .frame(height: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("添加\(label)")
    }
}

struct QuickButton: View {
    let title: String
    let icon: String
    var filled = false
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .padding(.horizontal, DS.Space.l)
                .frame(height: 32)
                .foregroundStyle(filled ? .white : accent)
                .background(
                    filled ? (hovering ? tintHover : accent) : (hovering ? DS.tintSoft : .clear),
                    in: RoundedRectangle(cornerRadius: DS.Radius.control)
                )
                .overlay {
                    if !filled {
                        RoundedRectangle(cornerRadius: DS.Radius.control)
                            .strokeBorder(DS.tintMid, lineWidth: 1)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .opacity(enabled ? 1 : 0.4)
        .animation(reduceMotion ? nil : .easeInOut(duration: DS.Motion.quick), value: hovering)
    }

    private var tintHover: Color { accent.opacity(0.85) }
}

// 纯图标圆形按钮：用于「今天 / 选日期」等高频控件，去掉文字只留图标。
// 保留悬停提示与读屏语义，可用性不打折。
struct IconButton: View {
    let icon: String
    let label: String
    var filled = false
    var size: CGFloat = 13          // 图标字号
    var diameter: CGFloat = 32      // 圆形按钮直径
    var badge: String? = nil        // 右下角小角标（如 plus），与 badge.plus 图标同语感
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            ZStack {
                Image(systemName: icon)
                    .font(.system(size: size, weight: .medium))
                    .foregroundStyle(filled ? .white : accent)
                // 右下角小角标：实心圆 + 白色符号，与日历 badge.plus 同一视觉语言
                if let badge {
                    ZStack {
                        Circle().fill(filled ? .white : accent)
                        Image(systemName: badge)
                            .font(.system(size: 5, weight: .bold))
                            .foregroundStyle(filled ? accent : .white)
                    }
                    .frame(width: 9, height: 9)
                    .offset(x: 7, y: 7)
                }
            }
            .frame(width: diameter, height: diameter)
                .background(
                    filled ? (hovering ? accent.opacity(0.85) : accent)
                           : (hovering ? DS.tintSoft : .clear),
                    in: Circle()
                )
                .overlay {
                    if !filled {
                        Circle().strokeBorder(DS.tintMid, lineWidth: 1)
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : .easeInOut(duration: DS.Motion.quick), value: hovering)
    }
}

struct Metric: View {
    let title: String
    let amount: Int64
    let detail: String
    var prominent = false

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            Text(title)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(muted)
            Text(money(amount))
                .font(.system(size: 21, weight: prominent ? .semibold : .medium, design: .rounded))
                .foregroundStyle(prominent ? accent : ink)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            Text(detail)
                .font(.system(size: 10, design: .rounded))
                .foregroundStyle(muted)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// 扁平三角：日历账目标记专用，比 SF Symbol 更扁更宽，小尺寸下更醒目。
struct FlatTriangle: Shape {
    var pointsDown: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        if pointsDown {
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        } else {
            path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.minY))
        }
        path.closeSubpath()
        return path
    }
}

struct DayCell: View {
    let date: Date
    let calendar: BookCalendar
    let appointments: [Appointment]
    let cash: Totals?
    let inMonth: Bool
    let selected: Bool
    let today: Bool
    let action: () -> Void
    @State private var hovering = false
    @State private var showAppointments = false
    @State private var hoveringArrow = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var hasOverflow: Bool { appointments.count > 3 }
    private var scheduleNames: String {
        appointments.map { $0.done ? "\($0.title)（已完成）" : $0.title }.joined(separator: "、")
    }
    private var cashSummary: String {
        guard let cash, cash.expense > 0 || cash.income > 0 else { return "" }
        var parts: [String] = []
        if cash.expense > 0 { parts.append("支出 \(money(cash.expense))") }
        if cash.income > 0 { parts.append("收入 \(money(cash.income))") }
        return "，" + parts.joined(separator: "、")
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            dateButton
            if hasOverflow { overflowButton.padding([.trailing, .bottom], 3) }
        }
    }

    private var dateButton: some View {
        Button(action: action) {
            VStack(spacing: DS.Space.xs) {
                Text(String(calendar.calendar.component(.day, from: date)))
                    .font(.system(size: 17, weight: (today || selected) ? .semibold : .medium, design: .rounded))
                    .monospacedDigit()
                    .frame(width: 34, height: 34)
                    .foregroundStyle((today || selected) ? .white : (inMonth ? ink : muted.opacity(0.55)))
                    // 选中才画蓝圆；今天是整格蓝底，数字直接白字不再套圆
                    .background(selected && !today ? accent : .clear, in: Circle())
                // 当日进出账形象化标记：红色下三角＝出账、绿色上三角＝入账，
                // 形状+颜色双重编码（不只靠颜色）；具体金额见悬停提示与读屏值
                if let cash, cash.expense > 0 || cash.income > 0 {
                    HStack(spacing: 4) {
                        if cash.expense > 0 {
                            FlatTriangle(pointsDown: true)
                                .fill(today ? Color.white : DS.expense)
                                .frame(width: 15, height: 7.5)
                        }
                        if cash.income > 0 {
                            FlatTriangle(pointsDown: false)
                                .fill(today ? Color.white : DS.income)
                                .frame(width: 15, height: 7.5)
                        }
                    }
                    .opacity(inMonth ? 1 : 0.45)
                    .accessibilityHidden(true) // 金额语义已并入下方 accessibilityValue
                }
                HStack(spacing: 3) {
                    // 未完成实心、已完成空心——月历上一眼看出哪天还有事没做；今天格内转白
                    ForEach(Array(appointments.prefix(3).enumerated()), id: \.offset) { _, appt in
                        if appt.done {
                            Circle().strokeBorder((today ? Color.white : accent).opacity(0.5), lineWidth: 1).frame(width: 5, height: 5)
                        } else {
                            Circle().fill(today ? Color.white : accent).frame(width: 5, height: 5)
                        }
                    }
                }
                .frame(height: 5)
                Spacer(minLength: 0)
            }
            .padding(.top, DS.Space.m)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // 今天 = 整格蓝底方框；选中 = 数字上蓝圆；其余只有悬停淡反馈
            .background(
                today ? AnyShapeStyle(accent)
                    : (hovering && !selected ? AnyShapeStyle(DS.tintSoft.opacity(0.55)) : AnyShapeStyle(Color.clear)),
                in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : .easeInOut(duration: DS.Motion.quick), value: selected)
        .accessibilityLabel(calendar.label(date, "yyyy年M月d日") + (today ? "，今天" : "") + (selected ? "，已选中" : ""))
        .accessibilityValue((appointments.isEmpty ? "无日程" : "日程：\(scheduleNames)") + cashSummary)
    }

    private var overflowButton: some View {
        Button { showAppointments.toggle() } label: {
            Image(systemName: "chevron.down")
                .font(.system(size: 8, weight: .semibold, design: .rounded))
                .foregroundStyle(today ? Color.white : accent)
                .rotationEffect(.degrees(showAppointments ? 180 : 0))
                .frame(width: 16, height: 16)
                .background(hoveringArrow || showAppointments ? (today ? Color.white.opacity(0.3) : DS.tintSoft) : .clear, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hoveringArrow = $0 }
        .animation(reduceMotion ? nil : .easeInOut(duration: DS.Motion.quick), value: showAppointments)
        .accessibilityLabel(calendar.label(date, "M月d日") + "的全部日程")
        .accessibilityValue("\(appointments.count) 项")
        .popover(isPresented: $showAppointments, attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
            AppointmentPopover(title: calendar.label(date, "M月d日"), appointments: appointments) {
                showAppointments = false
            }
        }
    }
}

struct AppointmentSummary: View {
    let item: Appointment
    // 可选回调：右栏传入后显示勾选框并支持点标题编辑；浮层/统计页不传则保持只读展示。
    var onToggleDone: (() -> Void)? = nil
    var onEdit: (() -> Void)? = nil
    // 批量删除模式：在同一位置复用勾选框，切换完成时布局不跳动
    var batchMode = false
    var batchSelected = false
    var onBatchToggle: (() -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            // 勾选框位置：批量模式显示选择圈（红圆白横杠），否则显示完成勾选。同位置同尺寸，切换不跳动。
            if batchMode {
                Button(action: { onBatchToggle?() }) {
                    ZStack {
                        if batchSelected {
                            Circle().fill(clay)
                            Capsule().fill(.white).frame(width: 9, height: 2)
                        } else {
                            Circle().strokeBorder(muted.opacity(0.6), lineWidth: 1.5)
                        }
                    }
                    .frame(width: 19, height: 19)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(batchSelected ? "取消选择：\(item.title)" : "选择：\(item.title)")
                .accessibilityAddTraits(batchSelected ? .isSelected : [])
                .frame(maxHeight: .infinity, alignment: .center)
            } else if let onToggleDone {
                Button(action: onToggleDone) {
                    ZStack {
                        Circle().strokeBorder(item.done ? accent : muted.opacity(0.6), lineWidth: 1.5)
                        if item.done {
                            Image(systemName: "checkmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white)
                        }
                    }
                    .frame(width: 19, height: 19)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.done ? "取消完成：\(item.title)" : "标记完成：\(item.title)")
                .accessibilityAddTraits(item.done ? .isSelected : [])
                // 撑满行高并居中：多行日程时圆圈对齐行中央而非第一行
                .frame(maxHeight: .infinity, alignment: .center)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(item.minutes.map(Appointment.timeLabel) ?? "全天")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(item.done ? muted : accent)
                if let end = item.endMinutes {
                    Text((item.endsNextDay ? "次日 " : "至 ") + Appointment.timeLabel(end))
                        .font(.system(size: 11, design: .rounded))
                        .foregroundStyle(muted)
                }
            }
            .frame(width: 61, alignment: .leading)
            .padding(.top, 1)

            // 点标题/备注直接进编辑（传了 onEdit 时）
            VStack(alignment: .leading, spacing: 6) {
                Text(item.title)
                    .font(.system(size: 14, weight: .medium, design: .rounded))
                    .strikethrough(item.done, color: muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineSpacing(3)   // 标题折行时行距更宽松，呼吸感更好
                if !item.note.isEmpty {
                    Text(item.note)
                        .font(.system(size: 11, design: .rounded))
                        .foregroundStyle(muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .lineSpacing(2)   // 备注折行同步放宽
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { onEdit?() }
        }
        .opacity(item.done ? 0.55 : 1)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: item.done)
        .accessibilityElement(children: onToggleDone == nil ? .combine : .ignore)
    }
}

struct AppointmentPopover: View {
    let title: String
    let appointments: [Appointment]
    let close: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var revealed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .center, spacing: 10) {
                Text(title)
                    .font(DS.FontRole.section)
                    .accessibilityAddTraits(.isHeader)
                Text("\(appointments.count) 项日程")
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(muted)
                Spacer(minLength: 0)
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(muted)
                        .frame(width: 24, height: 24)
                        .background(.primary.opacity(0.06), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("关闭日程浮层")
            }
            Divider()
            ViewThatFits(in: .vertical) {
                rows.fixedSize(horizontal: false, vertical: true)
                ScrollView { rows }.frame(height: 264)
            }
            .frame(maxHeight: 264, alignment: .top)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 310)
        .foregroundStyle(ink)
        .opacity(revealed || reduceMotion ? 1 : 0)
        .scaleEffect(revealed || reduceMotion ? 1 : 0.97, anchor: .top)
        .offset(y: revealed || reduceMotion ? 0 : -4)
        .background(.regularMaterial)
        .task {
            await Task.yield()
            guard !Task.isCancelled else { return }
            if reduceMotion {
                revealed = true
            } else {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) { revealed = true }
            }
        }
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(appointments) { item in
                AppointmentSummary(item: item)
                    .padding(.vertical, 8)
                if item.id != appointments.last?.id { Divider() }
            }
        }
    }
}

private enum EditorSheet: Identifiable {
    case ledger(Entry)
    case schedule(Appointment)

    var id: UUID {
        switch self {
        case .ledger(let entry): entry.id
        case .schedule(let appointment): appointment.id
        }
    }
}

struct LedgerView: View {
    @ObservedObject var ledger: Ledger
    @ObservedObject var schedule: ScheduleBook
    @ObservedObject private var theme = ThemeStore.shared
    @StateObject private var profile = ProfileStore()
    @StateObject private var tasks = WorkspaceTasks()
    // 每日诗句：按日期缓存、日更；模型不可用时内置名句兜底
    @StateObject private var verseStore = DailyVerseStore()
    // 日记本
    @StateObject private var diaryBook = DiaryBook.shared
    @State private var workspace = WorkspaceTab.calendar
    // 日程面板点羽毛笔 → 请求写某天的日记（日记页监听后打开）
    @State private var composeDiaryDay: String?
    @State private var section: DaySection = .schedule
    // 日程/账目添加选择卡：锚点 + 显示状态
    @State private var showAddChoice = false
    @State private var addAnchor: CGRect = .null
    @State private var appointmentToDelete: Appointment?
    // 批量删除当天日程：选择模式 + 已选中的 id
    @State private var batchDeleteMode = false
    @State private var batchSelected: Set<UUID> = []
    @State private var showBatchConfirm = false
    @State private var today = Date()
    @State private var selected = Date()
    @State private var month = Date()
    @State private var showMonthPicker = false
    @State private var showYearPicker = false
    @State private var showDatePicker = false
    @State private var openMenu: MenuContext?
    // 年月选择卡片的锚点：显示在「月份」「年份」按钮正下方
    @State private var monthAnchor = CGRect.null
    @State private var yearAnchor = CGRect.null
    @State private var dateButtonAnchor = CGRect.null
    // 点开瞬间冻结锚点：动画期间不再随 preference 刷新，卡片位置绝对稳定
    @State private var frozenOrigin = CGPoint(x: 6, y: 62)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var editor: EditorSheet?
    @State private var deleting: Entry?
    @State private var errorMessage: String?
    private var calendar: BookCalendar { BookCalendar() }
    private var selectionKey: String { calendar.day(selected) }

    // 选择卡片的原点：就地出现在「被点击的那个控件」正下方——
    // 人在哪点的，卡片就在哪下方，绝不让人跑到别处追卡片
    private var pickerOrigin: CGPoint {
        let anchor: CGRect
        if showDatePicker {
            anchor = dateButtonAnchor
        } else if showYearPicker {
            anchor = yearAnchor
        } else {
            anchor = monthAnchor
        }
        guard !anchor.isNull else { return CGPoint(x: 6, y: 62) }
        // 三角在左：卡片左缘贴三角；「选日期」按钮在右：卡片右缘贴按钮，不伸进右栏
        let x = showDatePicker ? (anchor.maxX - 340) : (anchor.minX - 6)
        return CGPoint(x: max(4, x), y: anchor.maxY + 8)
    }
    private var selectedEntries: [Entry] { Array(ledger.entries.filter { $0.day == selectionKey }.reversed()) }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            header
            Rectangle().fill(line).frame(height: 1)
            ZStack {
                switch workspace {
                case .calendar: calendarWorkspace
                case .diary: DiaryPage(book: diaryBook, calendar: calendar, today: today,
                                       schedule: schedule, verseStore: verseStore, composeDay: $composeDiaryDay)
                case .statistics: StatisticsPage(entries: ledger.entries, today: today, profile: profile, tasks: tasks)
                case .planner: PlannerPage(profile: profile, schedule: schedule, tasks: tasks)
                case .profile: Color.clear
                }
                ProfilePage(store: profile)
                    .opacity(workspace == .profile ? 1 : 0)
                    .allowsHitTesting(workspace == .profile)
                    .accessibilityHidden(workspace != .profile)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // 双指横滑：日历页翻月，其余页切换底部功能页
            .modifier(WorkspaceSwipeModifier(selection: $workspace, month: $month, selected: $selected, calendar: calendar))
            WorkspaceNavigation(selection: $workspace)
        }
        .padding(.horizontal, DS.Space.xxl)
        .padding(.vertical, DS.Space.xl)
        .frame(minWidth: 970, minHeight: 704)
        .background { GlassBackdrop() }
        .foregroundStyle(ink)
        .preferredColorScheme(theme.mode == .noir ? .dark : .light)
        // 每日诗句：启动加载一次；复用共享的 profile/schedule，避免重复读钥匙串
        .task {
            verseStore.configure(profileStore: profile, schedule: schedule)
            await verseStore.loadIfNeeded()
            // 常开跨午夜时自动日更：每分钟只比对日期字符串，不变则不做事
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                guard !Task.isCancelled else { break }
                await verseStore.loadIfNeeded()   // 内部按日期缓存，同日直接返回
            }
        }
        .sheet(item: $editor) { sheet in
            switch sheet {
            case .ledger(let entry):
                LedgerEditor(entry: entry, ledger: ledger) { date in
                    selected = date
                    month = date
                    section = .ledger
                }
                .presentationBackground(.regularMaterial)
            case .schedule(let appointment):
                AppointmentEditor(appointment: appointment, schedule: schedule) { date in
                    selected = date
                    month = date
                }
                .presentationBackground(.regularMaterial)
            }
        }
        .overlay {
            if let appointment = appointmentToDelete {
                ConfirmCard(title: "删除这项日程？",
                            message: "「\(appointment.title)」将从日程中移除。",
                            confirmLabel: "删除日程") {
                    do { try schedule.remove(appointment) }
                    catch { errorMessage = error.localizedDescription }
                    withAnimation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.86)) {
                        appointmentToDelete = nil
                    }
                } onCancel: {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.86)) {
                        appointmentToDelete = nil
                    }
                }
                .zIndex(100)
            }
            if showBatchConfirm {
                ConfirmCard(title: "删除这 \(batchSelected.count) 项日程？",
                            message: "选中的日程将从当天移除，此操作不可撤销。",
                            confirmLabel: "删除日程") {
                    do { try schedule.remove(ids: batchSelected) }
                    catch { errorMessage = error.localizedDescription }
                    withAnimation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.86)) {
                        batchSelected.removeAll()
                        batchDeleteMode = false
                        showBatchConfirm = false
                    }
                } onCancel: {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.86)) {
                        showBatchConfirm = false
                    }
                }
                .zIndex(100)
            }
            if let entry = deleting {
                ConfirmCard(title: "删除这笔记录？",
                            message: "「\(entry.category)」的这笔账目将从账本中移除。",
                            confirmLabel: "删除记录") {
                    do { try ledger.remove(entry) }
                    catch { errorMessage = error.localizedDescription }
                    withAnimation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.86)) {
                        deleting = nil
                    }
                } onCancel: {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.86)) {
                        deleting = nil
                    }
                }
                .zIndex(100)
            }
        }
        .onChange(of: selectionKey) { _, _ in
            // 切换日期时退出批量选择，避免把别天的日程误删
            if batchDeleteMode {
                batchDeleteMode = false
                batchSelected.removeAll()
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.86), value: appointmentToDelete)
        .animation(.spring(response: 0.4, dampingFraction: 0.86), value: deleting)
        .alert("账本提示", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) {
            Button("好") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .onAppear {
            let errors = [ledger.loadError, schedule.loadError].compactMap { $0 }
            if !errors.isEmpty { errorMessage = errors.joined(separator: "\n\n") }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refreshToday() }
        .onReceive(NotificationCenter.default.publisher(for: .miniNavigate)) { notification in
            guard let date = notification.object as? Date, editor == nil else { return }
            if notification.userInfo?["planner"] as? Bool == true {
                if tasks.request.isEmpty && tasks.drafts.isEmpty && !tasks.planning { tasks.start = date }
                workspace = .planner
            } else {
                workspace = .calendar
                selected = date
                month = calendar.monthStart(date)
                section = .schedule
                batchDeleteMode = false
                batchSelected.removeAll()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .miniRequestEntry)) { _ in
            newEntry(.expense)
        }
        .onReceive(NotificationCenter.default.publisher(for: .miniRequestSchedule)) { _ in
            newAppointment()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in refreshToday() }
    }

    private var header: some View {
        HStack(spacing: DS.Space.m) {
            RixinIcon(size: 32)
            Text(brandName)
                .font(.system(size: 22, weight: .semibold, design: .rounded))
            Spacer()
            Text(calendar.label(today, "M月d日 EEEE"))
                .foregroundStyle(muted)
                .font(.system(size: 13, design: .rounded))
            if workspace == .calendar {
                // 同类操作统一视觉语言：两枚同为描边圆、同尺寸同字号，不靠实心/描边制造权重差
                IconButton(icon: "calendar.badge.plus", label: "记日程", size: 16, diameter: 36) { newAppointment() }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                    .disabled(schedule.loadError != nil)
                IconButton(icon: "list.bullet", label: "记一笔", size: 16, diameter: 36, badge: "plus") { newEntry(.expense) }
                    .keyboardShortcut("n", modifiers: .command)
                    .disabled(ledger.loadError != nil)
            }
        }
        .padding(.bottom, DS.Space.s)
    }

    // 关闭用短 ease-in：退场比进场快，不拖沓、不回弹
    private func closePickers() {
        withAnimation(reduceMotion ? nil : .easeIn(duration: 0.26)) {
            showMonthPicker = false
            showYearPicker = false
            showDatePicker = false
        }
    }

    // 进场：从上往下轻微滑入 + 渐次显现，单一 ease-out，无过冲
    private var pickerOpenAnimation: Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.34)
    }

    private var pickerTransition: AnyTransition {
        reduceMotion ? .opacity :
            AnyTransition.offset(x: 0, y: -18).combined(with: .opacity)
    }

    // 「日程 / 账目」添加选择卡：从加号上沿向下轻滑 + 淡入，单一 ease-out，无回弹。
    // 与年月选择卡同一套纵向语言，保证全应用弹出层动效一致。
    private var addChoiceOpenAnimation: Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.34)
    }

    private var addChoiceTransition: AnyTransition {
        reduceMotion ? .opacity :
            AnyTransition.offset(x: 0, y: -16).combined(with: .opacity)
    }

    // 退场比进场快：向上收回并淡出，不拖沓、不回弹
    private func closeAddChoice() {
        withAnimation(reduceMotion ? nil : .easeIn(duration: 0.26)) {
            showAddChoice = false
        }
    }

    private func triangleOrigin(_ anchor: CGRect) -> CGPoint {
        guard !anchor.isNull else { return CGPoint(x: 6, y: 62) }
        return CGPoint(x: max(4, anchor.minX - 6), y: anchor.maxY + 8)
    }

    private var dateButtonOrigin: CGPoint {
        guard !dateButtonAnchor.isNull else { return CGPoint(x: 6, y: 62) }
        return CGPoint(x: max(4, dateButtonAnchor.maxX - 340), y: dateButtonAnchor.maxY + 8)
    }

    private var calendarWorkspace: some View {
        HStack(alignment: .top, spacing: DS.bentoGap) {
            calendarPanel
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            dayPanel
                .bentoCard(highlighted: true)
                .frame(width: 300, alignment: .leading)
        }
        .overlay(alignment: .topLeading) {
            // 显式 ZStack(alignment: .topLeading)：浮层里多子视图默认居中摆放，
            // 卡片会飘到日历中央——必须钉在左上角，再按冻结锚点偏移到小三角正下方。
            ZStack(alignment: .topLeading) {
                // 捕获层：卡片显示时才可点击，空白外点一下收起
                Rectangle()
                    .fill(Color.clear)
                    .contentShape(Rectangle())
                    .onTapGesture { if showMonthPicker || showDatePicker { closePickers() } }
                    .allowsHitTesting(showMonthPicker || showDatePicker)
                    .zIndex(10)

                // 条件卡片直接作为 ZStack 子视图：进场/退场 transition 都会播放
                if showDatePicker {
                    FullDatePicker(month: $month, calendar: calendar) { date in
                        selected = date
                        month = date
                        closePickers()
                    }
                    .offset(x: frozenOrigin.x, y: frozenOrigin.y)
                    .zIndex(20)
                    .transition(pickerTransition)
                } else if showMonthPicker {
                    CalendarPicker(month: $month, calendar: calendar, startWithYears: showYearPicker) { date in
                        selected = date
                        closePickers()
                    }
                    .offset(x: frozenOrigin.x, y: frozenOrigin.y)
                    .zIndex(20)
                    .transition(pickerTransition)
                }
            }
        }
        // 行操作菜单：顶层渲染。垫底捕获层盖住全部内容 → 点卡片外任意处收起；
        // 卡片锚定触发按钮右下，编辑/删除可正常点击。
        .overlay {
            ZStack {
                if let context = openMenu {
                    Rectangle()
                        .fill(Color.clear)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.86, blendDuration: 0.1)) {
                                openMenu = nil
                            }
                        }
                        .accessibilityHidden(true)

                    RowActionCard(context: context) {
                        withAnimation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.86, blendDuration: 0.1)) {
                            openMenu = nil
                        }
                    }
                    .position(x: context.frame.maxX - 8 - RowActionCard.width / 2,
                              y: context.frame.maxY + 6 + RowActionCard.height / 2)
                    .transition(.scale(scale: 0.9, anchor: .topTrailing).combined(with: .opacity))
                }

                // 日程/账目添加选择卡：锚定加号按钮正下方，从上方滑出
                if showAddChoice {
                    Rectangle()
                        .fill(Color.clear)
                        .contentShape(Rectangle())
                        .onTapGesture { closeAddChoice() }
                        .accessibilityHidden(true)

                    AddChoiceCard { isSchedule in
                        closeAddChoice()
                        if isSchedule { newAppointment() } else { newEntry(.expense) }
                    }
                    .position(x: addAnchor.midX + 4,
                              y: addAnchor.maxY + 8 + AddChoiceCard.height / 2)
                    .transition(addChoiceTransition)
                }
            }
        }
        .coordinateSpace(name: "calendarSpace")
        .onPreferenceChange(MonthAnchorKey.self) { monthAnchor = $0 }
        .onPreferenceChange(YearAnchorKey.self) { yearAnchor = $0 }
        .onPreferenceChange(DateButtonAnchorKey.self) { dateButtonAnchor = $0 }
    }

    private var calendarPanel: some View {
        let appointmentsByDay = schedule.byDay
        // 每日进出账汇总：键为 "yyyy-MM-dd"，与日程 byDay 同口径
        let cashByDay = Dictionary(grouping: ledger.entries, by: \.day)
            .mapValues(Totals.init)
        let todayKey = calendar.day(today)
        return VStack(alignment: .leading, spacing: 0) {
            MonthPager(month: month, calendar: calendar) { pageMonth in
                VStack(alignment: .leading, spacing: 0) {
                    monthHeading(pageMonth)
                    HStack(spacing: 0) {
                        ForEach(["一", "二", "三", "四", "五", "六", "日"], id: \.self) { day in
                            Text(day)
                                .font(DS.FontRole.weekdayRound)
                                .foregroundStyle(day == "六" || day == "日" ? accent : muted)
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .frame(height: 34)
                    .overlay(alignment: .bottom) { Rectangle().fill(DS.separator).frame(height: 1) }
                    .padding(.bottom, DS.Space.s)
                    weekdayGrid(month: pageMonth, appointmentsByDay: appointmentsByDay, cashByDay: cashByDay,
                                todayKey: todayKey)
                }
            }
            .frame(maxHeight: .infinity)
            verseBar
        }
    }

    // 每日诗句横条：明朝体承载诗句本体，出处以更轻的字号靠右收尾。
    // 上下留白压紧，只留一条极浅分隔线与月历相区——让诗句本身成为唯一重点。
    private var verseBar: some View {
        let verse = verseStore.verse
        return VStack(alignment: .leading, spacing: 3) {
            if verse.text.isEmpty {
                Text("每日一句，静候佳句")
                    .font(VerseFont.light(15))
                    .foregroundStyle(muted)
                    .frame(height: 20)
            } else {
                Text(verse.text)
                    .font(VerseFont.light(17))   // 文楷 Light，字距微开更透气
                    .foregroundStyle(muted.opacity(0.9))   // 与出处同一淡色，不抢眼
                    .kerning(0.5)
                    .lineSpacing(3)
                    .padding(.leading, 14)     // 诗句整体右移，不贴左边缘
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("今日诗句：\(verse.text)")
                HStack {
                    Spacer(minLength: 0)
                    Text("———— \(verse.source)")   // 加长破折号作引导线
                        .font(VerseFont.light(11))
                        .foregroundStyle(muted.opacity(0.85))
                        .kerning(0.3)
                        .padding(.trailing, 18)   // 出处整体左移，不贴右边缘
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 6)                  // 压紧：原 DS.Space.m 留白过多显空旷
        .overlay(alignment: .top) {
            Rectangle().fill(DS.separator.opacity(0.5)).frame(height: 0.5)
        }
        .padding(.top, 5)
    }

    private func monthHeading(_ pageMonth: Date) -> some View {
        // MonthPager 三页同时渲染标题——只有当前页上报锚点，避免三份互相覆盖
        let isCurrentPage = calendar.monthStart(pageMonth) == calendar.monthStart(month)
        return HStack(alignment: .center, spacing: DS.Space.m) {
            // 点月份 → 弹年历；已弹起时再点收回
            Button {
                if showMonthPicker && !showYearPicker && !showDatePicker {
                    closePickers()
                } else {
                    frozenOrigin = triangleOrigin(monthAnchor)
                    showDatePicker = false
                    showYearPicker = false
                    withAnimation(pickerOpenAnimation) { showMonthPicker = true }
                }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(calendar.label(pageMonth, "M月"))
                        .font(DS.FontRole.hero)
                        .foregroundStyle(ink)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(showMonthPicker && !showYearPicker ? accent : muted)
                        // 锚点：小三角本身——卡片就地出现在三角正下方（上报放在旋转/偏移前，测真实布局位置）
                        .background {
                            GeometryReader { geo in
                                Color.clear.preference(key: MonthAnchorKey.self,
                                                       value: isCurrentPage ? geo.frame(in: .named("calendarSpace")) : CGRect.null)
                            }
                        }
                        .rotationEffect(.degrees(showMonthPicker && !showYearPicker ? 180 : 0))
                        .offset(y: -6)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("选择月份，当前 \(calendar.label(pageMonth, "yyyy年M月"))")
            .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 2) {
                // 点年份 → 弹年历并直接展开选年；已展开时再点收回
                Button {
                    if showMonthPicker && showYearPicker {
                        closePickers()
                    } else {
                        frozenOrigin = triangleOrigin(yearAnchor)
                        showDatePicker = false
                        showYearPicker = true
                        withAnimation(pickerOpenAnimation) { showMonthPicker = true }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(calendar.label(pageMonth, "yyyy"))
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .foregroundStyle(showMonthPicker && showYearPicker ? accent : muted)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(showMonthPicker && showYearPicker ? accent : muted)
                            // 锚点：小三角本身——卡片就地出现在三角正下方
                            .background {
                                GeometryReader { geo in
                                    Color.clear.preference(key: YearAnchorKey.self,
                                                           value: isCurrentPage ? geo.frame(in: .named("calendarSpace")) : CGRect.null)
                                }
                            }
                            .rotationEffect(.degrees(showMonthPicker && showYearPicker ? 180 : 0))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("选择年份，当前 \(calendar.label(pageMonth, "yyyy")) 年")
                // 星期标签跟随选中日期变化，切换时按方向滚动（见 RollingWeekday）
                RollingWeekday(date: selected, color: accent)
                    .accessibilityHidden(true)
            }
            Spacer(minLength: 0)
            HStack(spacing: DS.Space.xs) {
                IconButton(icon: "location", label: "今天") { jumpToToday() }
                // 选日期：弹完整年月日选择器；已弹起时再点收回
                IconButton(icon: "calendar", label: "选日期", filled: showDatePicker) {
                    if showDatePicker {
                        closePickers()
                    } else {
                        frozenOrigin = dateButtonOrigin
                        showMonthPicker = false
                        showYearPicker = false
                        withAnimation(pickerOpenAnimation) { showDatePicker = true }
                    }
                }
                .background {
                    GeometryReader { geo in
                        Color.clear.preference(key: DateButtonAnchorKey.self,
                                               value: isCurrentPage ? geo.frame(in: .named("calendarSpace")) : CGRect.null)
                    }
                }
            }
        }
        .padding(.bottom, DS.Space.l)
    }

    private func weekdayGrid(
        month pageMonth: Date, appointmentsByDay: [String: [Appointment]],
        cashByDay: [String: Totals], todayKey: String
    ) -> some View {
        // 只显示当月实际需要的周数，到 31 号那行为止，不多画整行下月日期
        let dates = calendar.dates(in: pageMonth, minimumWeeks: 1)
        return VStack(spacing: 0) {
            ForEach(0..<(dates.count / 7), id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(dates[(row * 7)..<(row * 7 + 7)], id: \.self) { date in
                        let key = calendar.day(date)
                        DayCell(date: date, calendar: calendar, appointments: appointmentsByDay[key] ?? [],
                                cash: cashByDay[key],
                                inMonth: calendar.calendar.isDate(date, equalTo: pageMonth, toGranularity: .month),
                                selected: key == selectionKey, today: key == todayKey) {
                            selected = date
                            month = date
                        }
                        .overlay(alignment: .trailing) {
                            if date != dates[(row * 7)..<(row * 7 + 7)].last {
                                Rectangle().fill(DS.separator.opacity(0.28)).frame(width: 0.5)
                            }
                        }
                    }
                }
                .frame(maxHeight: .infinity)
                .overlay(alignment: .bottom) {
                    if row < dates.count / 7 - 1 {
                        Rectangle().fill(DS.separator.opacity(0.28)).frame(height: 0.5)
                    }
                }
            }
        }
        .padding(DS.Space.s)
        .whiteBento()
    }

    private var dayPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Text(calendar.label(selected, "M月d日"))
                    .font(.system(size: 25, weight: .semibold, design: .rounded))
                    .accessibilityAddTraits(.isHeader)
                Text(calendar.label(selected, "EEEE"))
                    .font(.system(size: 11))
                    .foregroundStyle(muted)
                Spacer()
                // 羽毛笔：为这一天写日记（联动入口），纯图标
                Button {
                    composeDiaryDay = selectionKey
                    withAnimation(.easeInOut(duration: DS.Motion.quick)) { workspace = .diary }
                } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(accent)
                        .frame(width: 26, height: 26)
                        .background(accent.opacity(0.10), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("为这天写日记")
                .help("为这天写日记")
            }
            .padding(.top, 4)
            HStack(spacing: DS.Space.xs) {
                ForEach(DaySection.allCases) { option in
                    Button { withAnimation(.easeInOut(duration: DS.Motion.quick)) { section = option } } label: {
                        Text(option.rawValue)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(section == option ? .white : muted)
                            .padding(.horizontal, DS.Space.m)
                            .frame(height: 28)
                            .background(section == option ? accent : DS.tintSoft,
                                        in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(section == option ? .isSelected : [])
                }

                // 添加按钮：圆圈套加号，点击弹出「日程 / 账目」选择卡
                GeometryReader { geo in
                    Button {
                        addAnchor = geo.frame(in: .named("calendarSpace"))
                        if showAddChoice {
                            closeAddChoice()
                        } else {
                            withAnimation(addChoiceOpenAnimation) { showAddChoice = true }
                        }
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white)
                            .frame(width: 28, height: 28)
                            .background(accent, in: Circle())
                            .shadow(color: accent.opacity(0.3), radius: 4, y: 2)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("添加日程或账目")
                }
                .frame(width: 28, height: 28)
                .padding(.leading, 2)

                // 批量删除按钮：与加号同一套样式（同尺寸、同蓝底白图标、同阴影），
                // 只在日程页出现。点击进入/退出选择模式。
                if section == .schedule {
                    Button {
                        withAnimation(.easeInOut(duration: DS.Motion.quick)) {
                            batchDeleteMode.toggle()
                            batchSelected.removeAll()
                        }
                    } label: {
                        Image(systemName: batchDeleteMode ? "checkmark" : "minus")
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white)
                            .frame(width: 28, height: 28)
                            .background(batchDeleteMode ? clay : accent, in: Circle())
                            .shadow(color: (batchDeleteMode ? clay : accent).opacity(0.3), radius: 4, y: 2)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(batchDeleteMode ? "退出批量删除" : "批量删除日程")
                    .help(batchDeleteMode ? "退出批量删除" : "批量删除日程")
                }

                Spacer(minLength: 0)
            }

            switch section {
            case .ledger: dailyLedger
            case .schedule: dailySchedule
            }
        }
        .frame(maxHeight: .infinity, alignment: .topLeading)
    }

    private var dailyLedger: some View {
        let totals = Totals(selectedEntries)
        return VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 8) {
                dailyAmount("收入", value: totals.income, color: incomeGreen)
                dailyAmount("支出", value: totals.expense, color: clay)
            }
            HStack(spacing: 8) {
                Text("当日结余").foregroundStyle(muted)
                Spacer()
                Text(money(totals.balance)).monospacedDigit().fontWeight(.semibold)
            }
            .font(.system(size: 12))
            Divider()
            if selectedEntries.isEmpty {
                VStack(spacing: 9) {
                    Image(systemName: "list.bullet.rectangle")
                        .font(.system(size: 26, weight: .light, design: .rounded)).foregroundStyle(accent)
                        .frame(width: 55, height: 55).background(blush, in: Circle())
                        .accessibilityHidden(true)
                    Text("当天暂无记录").font(.system(size: 14, weight: .semibold))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(selectedEntries) { entry in
                            entryRow(entry)
                            if entry.id != selectedEntries.last?.id { Divider() }
                        }
                    }
                }
            }
            HStack {
                QuickButton(title: "记支出", icon: "arrow.up.right", filled: true) { newEntry(.expense) }
                Spacer(minLength: 0)
                QuickButton(title: "记收入", icon: "arrow.down.left") { newEntry(.income) }
            }
            .disabled(ledger.loadError != nil)
        }
    }

    private var dailySchedule: some View {
        let all = schedule.on(selectionKey)
        // 未完成在前、已完成在后，各自内部仍按时间排
        let pending = all.filter { !$0.done }
        let finished = all.filter { $0.done }
        let items = pending + finished
        return VStack(alignment: .leading, spacing: 12) {
            if items.isEmpty {
                VStack(spacing: 9) {
                    Image(systemName: "calendar.badge.plus")
                        .font(.system(size: 24, weight: .light, design: .rounded)).foregroundStyle(accent)
                        .frame(width: 55, height: 55).background(accent.opacity(0.08), in: Circle())
                        .accessibilityHidden(true)
                    Text("当天暂无日程").font(.system(size: 14, weight: .semibold))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // 进度抬头：一眼看清还剩几项、已完成几项
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12)).foregroundStyle(accent)
                    Text(finished.isEmpty ? "还有 \(pending.count) 项待完成"
                         : (pending.isEmpty ? "全部完成 · \(finished.count) 项" : "已完成 \(finished.count) / \(all.count)"))
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(muted)
                        .accessibilityLabel("完成进度：已完成 \(finished.count) 项，共 \(all.count) 项")
                    Spacer(minLength: 0)
                    // 批量模式：进度行右侧的「全选」，一进删除模式就能看到；与底部全选共用同一套逻辑
                    if batchDeleteMode {
                        Button {
                            withAnimation(.easeInOut(duration: DS.Motion.quick)) {
                                let dayIDs = Set(schedule.on(selectionKey).map(\.id))
                                batchSelected = batchSelected.count == dayIDs.count ? [] : dayIDs
                            }
                        } label: {
                            Text(batchSelected.count == schedule.on(selectionKey).count && !batchSelected.isEmpty ? "取消全选" : "全选")
                                .font(.system(size: 12, weight: .medium, design: .rounded))
                                .foregroundStyle(accent)
                                .frame(height: 26)
                                .padding(.horizontal, 10)
                                .background(DS.tintSoft, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(batchSelected.isEmpty ? "全选当天日程" : "取消全选")
                    }
                }
                // 固定高度约 5 条；超出时右侧显示细滚动条，可滑动查看全部日程。
                // 不随日程条数变化——框尺寸恒定，避免条目增减时卡片忽大忽小。
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(spacing: 0) {
                        ForEach(items) { item in
                            appointmentRow(item)
                            if item.id != items.last?.id { Divider() }
                        }
                    }
                }
                .frame(height: 360)
                .scrollIndicators(.visible)
            }
            // 批量模式：底部换成「删除选中」，与主操作同一位置、同一视觉语言
            if batchDeleteMode {
                HStack(spacing: 10) {
                    Button {
                        withAnimation(.easeInOut(duration: DS.Motion.quick)) {
                            let dayIDs = Set(schedule.on(selectionKey).map(\.id))
                            batchSelected = batchSelected.count == dayIDs.count ? [] : dayIDs
                        }
                    } label: {
                        Text(batchSelected.count == schedule.on(selectionKey).count && !batchSelected.isEmpty ? "取消全选" : "全选")
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .foregroundStyle(accent)
                            .frame(height: 32)
                            .padding(.horizontal, DS.Space.m)
                            .background(DS.tintSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(batchSelected.isEmpty ? "全选当天日程" : "取消全选")

                    QuickButton(title: batchSelected.isEmpty ? "删除选中" : "删除选中 \(batchSelected.count) 项",
                                icon: "trash", filled: true) {
                        if !batchSelected.isEmpty { showBatchConfirm = true }
                    }
                    .disabled(batchSelected.isEmpty)
                }
            } else {
                QuickButton(title: "添加日程", icon: "plus", filled: true) { newAppointment() }
                .disabled(schedule.loadError != nil)
            }
        }
    }

    private func appointmentRow(_ item: Appointment) -> some View {
        HStack(alignment: .top, spacing: 8) {
            AppointmentSummary(item: item,
                               onToggleDone: { toggleAppointmentDone(item) },
                               onEdit: { if !batchDeleteMode { editor = .schedule(item) } },
                               batchMode: batchDeleteMode,
                               batchSelected: batchSelected.contains(item.id),
                               onBatchToggle: {
                                   if batchSelected.contains(item.id) { batchSelected.remove(item.id) }
                                   else { batchSelected.insert(item.id) }
                               })
            RowActionMenu(rowID: item.id.uuidString, openMenu: $openMenu,
                          coordinateSpace: "calendarSpace",
                          onEdit: { editor = .schedule(item) },
                          onDelete: { appointmentToDelete = item })
            .opacity(batchDeleteMode ? 0 : 1)
            .disabled(batchDeleteMode)
            .accessibilityLabel("日程操作")
        }
        .padding(.vertical, 9)
        .contentShape(Rectangle())
        .onTapGesture {
            if batchDeleteMode {
                if batchSelected.contains(item.id) { batchSelected.remove(item.id) }
                else { batchSelected.insert(item.id) }
            }
        }
    }

    private func toggleAppointmentDone(_ item: Appointment) {
        do {
            try schedule.toggleDone(item)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func dailyAmount(_ title: String, value: Int64, color: Color) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            Text(title).font(.system(size: 11)).foregroundStyle(muted)
            Text(money(value)).font(.system(size: 15, weight: .semibold))
                .monospacedDigit().foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DS.Space.s)
        .background(DS.surface, in: RoundedRectangle(cornerRadius: DS.Radius.control))
    }

    private func entryRow(_ entry: Entry) -> some View {
        HStack(spacing: 8) {
            Image(systemName: entry.direction.icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(entry.direction.color)
                .frame(width: 27, height: 27)
                .background(entry.direction.color.opacity(0.08), in: Circle())
                .accessibilityLabel(entry.direction.rawValue)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.category).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                if !entry.note.isEmpty {
                    Text(entry.note).font(.system(size: 11)).foregroundStyle(muted).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            Text(entry.direction.sign + money(entry.cents))
                .font(.system(size: 12, weight: .semibold)).monospacedDigit()
                .foregroundStyle(entry.direction.color).lineLimit(1).minimumScaleFactor(0.65)
            RowActionMenu(rowID: entry.id.uuidString, openMenu: $openMenu,
                          coordinateSpace: "calendarSpace",
                          onEdit: { editor = .ledger(entry) },
                          onDelete: { deleting = entry })
            .accessibilityLabel("记录操作")
        }
        .padding(.vertical, 7)
    }

    private func arrow(_ icon: String, label: String, shift: Int) -> some View {
        Button {
            month = calendar.calendar.date(byAdding: .month, value: shift, to: calendar.monthStart(month))!
            selected = month
        } label: {
            Image(systemName: icon).font(.system(size: 11, weight: .semibold, design: .rounded))
                .frame(width: 28, height: 32).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }

    private func refreshToday() {
        let previous = calendar.day(today)
        today = Date()
        if calendar.day(today) != previous, selectionKey == previous {
            selected = today
            month = today
        }
    }

    private func jumpToToday() {
        today = Date()
        selected = today
        month = today
    }

    private func newAppointment() {
        section = .schedule
        editor = .schedule(Appointment(day: selectionKey))
    }

    private func newEntry(_ direction: Direction) {
        editor = .ledger(Entry(day: selectionKey, direction: direction, cents: 0, category: "", note: ""))
    }
}

struct LedgerEditor: View {
    @Environment(\.dismiss) private var dismiss
    @FocusState private var amountFocused: Bool
    @FocusState private var categoryFocused: Bool
    let ledger: Ledger
    let onSave: (Date) -> Void
    @State private var entry: Entry
    @State private var date: Date
    @State private var amount: String
    @State private var errorMessage: String?
    private let isNew: Bool

    init(entry: Entry, ledger: Ledger, onSave: @escaping (Date) -> Void) {
        self.ledger = ledger
        self.onSave = onSave
        _entry = State(initialValue: entry)
        _date = State(initialValue: BookCalendar().date(for: entry.day) ?? Date())
        _amount = State(initialValue: entry.cents == 0 ? "" : NSDecimalNumber(decimal: Decimal(entry.cents) / 100).stringValue)
        isNew = entry.cents == 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            EditorHeading(title: isNew ? "记" + entry.direction.rawValue : "编辑账目")
            HStack(spacing: 10) {
                ForEach(Direction.allCases) { direction in directionButton(direction) }
            }
            amountField
            HStack(spacing: 11) {
                editorLabel("日期")
                EditorDateControl(date: $date)
            }
            VStack(alignment: .leading, spacing: 6) {
                editorLabel("类别")
                TextField(entry.direction.defaultCategory, text: $entry.category)
                    .font(.system(size: 13, design: .rounded))
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    .editorField(focused: categoryFocused)
                    .focused($categoryFocused)
                    .accessibilityLabel("类别")
            }
            EditorNotes(note: $entry.note)
            if let errorMessage {
                Text(errorMessage).foregroundStyle(clay).font(.system(size: 12, design: .rounded))
            }
            EditorActions(saveTitle: "保存账目", cancel: { dismiss() }, save: save)
        }
        .editorSurface()
        .onAppear { amountFocused = true }
        .onChange(of: amount) { errorMessage = nil }
    }

    private var amountField: some View {
        VStack(alignment: .leading, spacing: 6) {
            editorLabel("金额")
            HStack(spacing: DS.Space.s) {
                Text("¥")
                    .font(.system(size: 24, weight: .medium, design: .rounded))
                    .foregroundStyle(entry.direction.color)
                    .accessibilityHidden(true)
                TextField("0.00", text: $amount)
                    .font(.system(size: 30, weight: .semibold, design: .rounded))
                    .foregroundStyle(ink)
                    .monospacedDigit()
                    .textFieldStyle(.plain)
                    .focused($amountFocused)
                    .accessibilityLabel("金额（人民币）")
            }
            .padding(.horizontal, 12)
            .frame(height: 57)
            .editorField(focused: amountFocused)
        }
    }

    private func directionButton(_ direction: Direction) -> some View {
        let selected = entry.direction == direction
        return Button {
            entry.direction = direction
        } label: {
            HStack(spacing: 7) {
                Image(systemName: direction.icon)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                Text(direction.rawValue).font(.system(size: 13, weight: .semibold, design: .rounded))
            }
            .foregroundStyle(selected ? direction.color : muted)
            .frame(maxWidth: .infinity)
            .frame(height: 35)
            .background(selected ? direction.color.opacity(0.12) : DS.surface,
                        in: RoundedRectangle(cornerRadius: DS.Radius.control))
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.control).strokeBorder(selected ? direction.color.opacity(0.6) : line))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(direction.rawValue)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func save() {
        do {
            entry.cents = try parseAmount(amount)
            entry.day = BookCalendar().day(date)
            entry.category = entry.category.trimmingCharacters(in: .whitespacesAndNewlines)
            if entry.category.isEmpty { entry.category = entry.direction.defaultCategory }
            entry.note = entry.note.trimmingCharacters(in: .whitespacesAndNewlines)
            try ledger.upsert(entry)
            onSave(date)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

@main
struct CalendarLedgerApp {
    static func main() {
        if CommandLine.arguments.contains("--self-test") {
            do {
                try selfTest()
                try scheduleSelfTest()
                try workspaceSelfTest()
                try themeSelfTest()
                try DailyVerseStore.selfTest()
                try DiaryBook.selfTest()
                try ScheduleBook.batchRemoveSelfTest()
                try miniDesktopPreferenceSelfTest()
                try LocalCapture.selfTest()
                MiniKeys.selfTest()
                MiniVoice.permissionSelfTest()
                try miniInteractionSelfTest()
                print("Ledger, schedule and workspace checks passed.")
            } catch {
                fputs("\(error)\n", stderr)
                exit(1)
            }
            return
        }
        launch()
    }

    // 分布式通知：第二个实例启动时用它唤醒已有实例的主窗口
    static let wakeNotification = Notification.Name("rising.wake.mainWindow")

    private static func launch() {
        // 单实例：若已有实例在运行，唤醒它的主窗口后本进程直接退出。
        // 避免两个进程各自缓存同一份 JSON、后写覆盖先写，导致"数据不共享"。
        let bundleID = Bundle.main.bundleIdentifier ?? "com.local.calendarledger"
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
        if let existing = others.first {
            existing.activate()
            DistributedNotificationCenter.default().postNotificationName(
                wakeNotification as NSNotification.Name,
                object: nil, userInfo: nil, deliverImmediately: true)
            exit(0)
        }

        let delegate = LedgerApplicationDelegate()
        let application = NSApplication.shared
        application.setActivationPolicy(.regular)
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }

}

final class LedgerApplicationDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?
    private var ledger = Ledger()
    private var schedule = ScheduleBook()

    // 主窗口整体等比缩放：字体、间距、图标连同窗口一起等比缩放。
    // 内容按原尺寸 (1040×728) 布局后整体 scaleEffect，窗口同步缩放，
    // 这样是真正的等比例缩放，而不是压缩窗口让内容挤在一起。
    // 0.85 → 内容 884×619（含标题栏约 884×647），与 WorkBuddy 窗口尺寸接近。
    private static let windowScale: CGFloat = 0.85
    private static let baseSize = NSSize(width: 1040, height: 728)
    private static let baseMinSize = NSSize(width: 970, height: 704)
    private var scaledSize: NSSize {
        NSSize(width: Self.baseSize.width * Self.windowScale,
               height: Self.baseSize.height * Self.windowScale)
    }
    private var scaledMinSize: NSSize {
        NSSize(width: Self.baseMinSize.width * Self.windowScale,
               height: Self.baseMinSize.height * Self.windowScale)
    }
    private func scaledRootView() -> some View {
        LedgerView(ledger: ledger, schedule: schedule)
            .frame(width: Self.baseSize.width, height: Self.baseSize.height)
            .scaleEffect(Self.windowScale, anchor: .topLeading)
            // 关键 alignment：内层未缩放时是 1040×728，比外层 780×546 大；
            // 默认 center 会把它居中后再从左上缩放，导致内容偏移、右下留白。
            // 必须 topLeading 放置，缩放后才严丝合缝填满窗口。
            .frame(width: scaledSize.width, height: scaledSize.height, alignment: .topLeading)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 注册嵌入的文楷字体，保证诗句用文艺字体（不依赖用户系统装过）
        VerseFont.registerIfNeeded()
        let appMenu = NSMenu()
        let appItem = NSMenuItem()
        appMenu.addItem(appItem)
        appItem.submenu = NSMenu()
        let miniItem = NSMenuItem(title: "Mini 模式", action: #selector(toggleMini(_:)), keyEquivalent: "m")
        miniItem.keyEquivalentModifierMask = [.command, .shift]
        appItem.submenu?.addItem(miniItem)
        appItem.submenu?.addItem(NSMenuItem.separator())
        appItem.submenu?.addItem(withTitle: "退出\(brandName)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editItem.submenu = editMenu
        appMenu.addItem(editItem)
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(.separator())
        // 仅旧版用户需要：把钥匙串里的 API Key 搬到应用本地文件。
        // 新安装的机器钥匙串里没有旧记录，用不到这项，也不会弹系统授权框。
        editMenu.addItem(withTitle: "从旧版钥匙串迁移 API Key…",
                         action: #selector(migrateLegacyKeys(_:)), keyEquivalent: "")
        NSApp.mainMenu = appMenu

        // 接收第二个实例发来的唤醒请求：打开主窗口
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(wakeMainWindow(_:)),
            name: CalendarLedgerApp.wakeNotification as NSNotification.Name,
            object: nil)

        RisingAssistant.shared.configure(book:schedule,ledger:ledger,mini:MiniController.shared)
        MiniKeys.shared.start()
        VoiceOrb.shared.display(nil)
        let mini = MiniController.shared
        mini.configure(ledger: ledger, schedule: schedule) { [weak self] in
            self?.showMainWindow()
        }
        let host = NSHostingController(rootView: scaledRootView())
        let window = NSWindow(contentViewController: host)
        window.title = brandName
        window.titlebarAppearsTransparent = true
        window.backgroundColor = NSColor(paper)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.contentMinSize = scaledMinSize
        window.setContentSize(scaledSize)
        window.center()
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = window
        // 桌面小组件：按用户偏好决定是否挂载（可在个人信息页或 Mini 右键菜单切换）
        if MiniController.desktopVisible() { mini.show() }
    }

    func showMainWindow() {
        // 窗口关闭后强引用还在但 isVisible=false，只判断 nil 会导致 makeKeyAndOrderFront 无效；
        // 这里按"窗口不存在或已关闭"重建，确保 Dock 点击 / 分布式唤醒一定能看到主界面。
        if window == nil || window?.isVisible == false {
            let host = NSHostingController(rootView: scaledRootView())
            let w = NSWindow(contentViewController: host)
            w.title = brandName
            w.titlebarAppearsTransparent = true
            w.backgroundColor = NSColor(paper)
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            w.contentMinSize = scaledMinSize
            w.setContentSize(scaledSize)
            w.center()
            w.isReleasedWhenClosed = false
            window = w
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func wakeMainWindow(_ notification: Notification) {
        showMainWindow()
    }

    // 点 Dock 图标：没有可见窗口时主动重建主窗口，返回 false 阻止系统再做默认处理
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return false
    }

    @objc private func toggleMini(_ sender: Any) {
        let mini = MiniController.shared
        if mini.isVisible {
            mini.hide()
        } else {
            mini.show()
        }
    }

    /// 手动迁移旧版钥匙串里的 API Key 到本地文件。
    /// 会弹一次系统授权框（仅这一次）；迁移后所有 API 调用不再访问钥匙串。
    @objc private func migrateLegacyKeys(_ sender: Any) {
        let store = ProfileStore()
        store.migrateKeysToLocal()
        let migrated = store.services.filter {
            guard let url = URLComponents(string: $0.endpoint)?.url else { return false }
            return store.hasKey(for: ModelSettings(endpoint: url.absoluteString, model: $0.model))
        }.count
        let alert = NSAlert()
        alert.messageText = migrated == store.services.count ? "密钥迁移完成" : "部分密钥未能迁移"
        alert.informativeText = "已迁移 \(migrated) / \(store.services.count) 个服务的密钥到应用本地文件。\n若某项未完成，可在「个人信息 → 模型服务」中重新粘贴该密钥。"
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    // mini 留在桌面时，关掉主窗口不应退出 App
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        RisingAssistant.shared.pause()
        OrbConversation.shared.pause()
        MiniController.shared.stopVoice()
        return MiniController.shared.confirmQuit() ? .terminateNow : .terminateCancel
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

func selfTest() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("ledger.json")
    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    let book = Ledger(file: file)
    let calendar = BookCalendar(timeZone: TimeZone(identifier: "Asia/Shanghai")!)
    let today = ISO8601DateFormatter().date(from: "2026-11-18T04:00:00Z")!
    precondition(calendar.day(today) == "2026-11-18")
    precondition(calendar.day(calendar.dates(in: today)[0]) == "2026-10-26")
    precondition(calendar.dates(in: today).count == 42)
    let cents = try parseAmount("12.39")
    precondition(cents == 1239)
    precondition((try? parseAmount("0")) == nil && (try? parseAmount("1.234")) == nil)
    var expense = Entry(day: "2026-11-12", direction: .expense, cents: 5500, category: "餐饮", note: "")
    try book.upsert(expense)
    try book.upsert(Entry(day: "2026-10-20", direction: .expense, cents: 100, category: "日常", note: "30天边界"))
    try book.upsert(Entry(day: "2026-10-19", direction: .expense, cents: 500, category: "日常", note: "范围外"))
    try book.upsert(Entry(day: "2026-11-19", direction: .expense, cents: 600, category: "日常", note: "未来"))
    try book.upsert(Entry(day: "2026-11-18", direction: .income, cents: 10000, category: "工资", note: ""))
    precondition(book.spending(days: 7, through: today, using: calendar) == 5500)
    precondition(book.spending(days: 30, through: today, using: calendar) == 5600)
    precondition(Totals(book.entries).balance == 3300)
    expense.cents = 800
    try book.upsert(expense)
    let reopened = Ledger(file: file)
    precondition(reopened.entries.count == 5 && reopened.entries.first == expense)
    try reopened.remove(expense)
    precondition(Ledger(file: file).entries.count == 4)
    try Data("broken".utf8).write(to: file)
    let damaged = Ledger(file: file)
    precondition(damaged.loadError != nil && (try? damaged.upsert(expense)) == nil)
    let original = try String(contentsOf: file, encoding: .utf8)
    precondition(original == "broken")
}


func themeSelfTest() throws {
    let store = ThemeStore.shared
    let original = store.mode
    defer { store.mode = original }
    store.mode = .classic
    guard store.palette.isDark == false,
          store.palette.tint != store.palette.ink else {
        struct Bad: Error {}
        throw Bad()
    }
    store.mode = .noir
    guard store.palette.isDark == true else {
        struct Bad: Error {}
        throw Bad()
    }
}
