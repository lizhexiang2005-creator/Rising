import AppKit
import SwiftUI

enum DaySection: String, CaseIterable, Identifiable {
    case schedule = "日程"
    case ledger = "账目"

    var id: Self { self }
}

struct Appointment: Codable, Identifiable, Equatable {
    var id = UUID()
    var day: String
    var title = ""
    var minutes: Int?
    var endMinutes: Int?
    var note = ""
    // 完成状态：旧日程文件没有此字段，Codable 解码时自动取默认值 false。
    var done = false

    var endsNextDay: Bool {
        guard let minutes, let endMinutes else { return false }
        return endMinutes < minutes
    }

    var hasValidTimes: Bool {
        if let minutes, !(0..<1440).contains(minutes) { return false }
        guard let endMinutes else { return true }
        return (0..<1440).contains(endMinutes) && minutes != nil && endMinutes != minutes
    }

    static func timeLabel(_ minutes: Int) -> String {
        String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }
}

// 旧日程文件没有 done 字段：Codable 默认解码会因缺 key 直接失败，
// 这里用 decodeIfPresent 兜底，缺字段时按未完成处理，保证历史数据可读。
extension Appointment {
    enum CodingKeys: String, CodingKey {
        case id, day, title, minutes, endMinutes, note, done
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        day = try c.decode(String.self, forKey: .day)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        minutes = try c.decodeIfPresent(Int.self, forKey: .minutes)
        endMinutes = try c.decodeIfPresent(Int.self, forKey: .endMinutes)
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        done = try c.decodeIfPresent(Bool.self, forKey: .done) ?? false
    }
}

enum ScheduleError: LocalizedError {
    case changed, invalidFile, unavailable, missingTitle, invalidTime

    var errorDescription: String? {
        switch self {
        case .changed: "日程已经变化，请重新打开。"
        case .invalidFile: "日程文件中有无法识别的记录。"
        case .unavailable: "日程文件读取失败，当前无法保存修改。"
        case .missingTitle: "请输入日程名称。"
        case .invalidTime: "开始时间和结束时间需要不同。"
        }
    }
}

final class ScheduleBook: ObservableObject {
    static var storage: URL {
        Ledger.storage.deletingLastPathComponent().appendingPathComponent("schedule.json")
    }

    @Published private(set) var items: [Appointment] = []
    private(set) var loadError: String?
    private let file: URL

    init(file: URL = ScheduleBook.storage) {
        self.file = file
        do {
            let decoded = try JSONDecoder().decode([Appointment].self, from: Data(contentsOf: file))
            guard Set(decoded.map(\.id)).count == decoded.count,
                  decoded.allSatisfy({ item in
                      let hasTitle = !item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                      return hasTitle && item.hasValidTimes
                  }) else {
                throw ScheduleError.invalidFile
            }
            items = decoded
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            // A new schedule starts empty.
        } catch {
            loadError = "无法打开本地日程。原文件已保留。\n\(file.path)\n\(error.localizedDescription)"
        }
    }

    var byDay: [String: [Appointment]] {
        Dictionary(grouping: items, by: \.day).mapValues(inTimeOrder)
    }

    func on(_ day: String) -> [Appointment] {
        inTimeOrder(items.filter { $0.day == day })
    }

    private func inTimeOrder(_ appointments: [Appointment]) -> [Appointment] {
        appointments.sorted { ($0.minutes ?? -1) < ($1.minutes ?? -1) }
    }

    func upsert(_ item: Appointment) throws {
        guard !item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ScheduleError.missingTitle
        }
        guard item.hasValidTimes else { throw ScheduleError.invalidTime }
        var updated = items
        if let index = updated.firstIndex(where: { $0.id == item.id }) {
            updated[index] = item
        } else {
            updated.append(item)
        }
        try persist(updated)
    }

    func addConfirmed(_ proposals: [Appointment]) throws -> Int {
        var updated = items
        var identities = Set(items.map(\.identity))
        for item in proposals {
            guard item.hasValidTimes else { throw ScheduleError.invalidTime }
            guard !item.title.trimmed.isEmpty else { throw ScheduleError.missingTitle }
            if identities.insert(item.identity).inserted { updated.append(item) }
        }
        let count = updated.count - items.count
        if count > 0 { try persist(updated) }
        return count
    }

    func remove(_ item: Appointment) throws {
        try persist(items.filter { $0.id != item.id })
    }

    /// 批量删除：一次过滤、一次落盘，避免逐条删除反复写文件
    func remove(ids: Set<UUID>) throws {
        guard !ids.isEmpty else { return }
        try persist(items.filter { !ids.contains($0.id) })
    }

    /// 批量删除自测：验证只删指定 id、其余保留、落盘后可重开
    static func batchRemoveSelfTest() throws {
        struct Bad: Error { let message: String }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("schedule.json")
        let book = ScheduleBook(file: file)
        let a = Appointment(day: "2026-11-29", title: "甲", minutes: 540)
        let b = Appointment(day: "2026-11-29", title: "乙", minutes: 600)
        let c = Appointment(day: "2026-11-29", title: "丙", minutes: 660)
        _ = try book.addConfirmed([a, b, c])
        guard book.items.count == 3 else { throw Bad(message: "初始应有 3 项") }
        try book.remove(ids: [a.id, c.id])
        guard book.items.count == 1, book.items.first?.id == b.id else {
            throw Bad(message: "批量删除后应只剩乙")
        }
        let reopened = ScheduleBook(file: file)
        guard reopened.items.count == 1, reopened.items.first?.title == "乙" else {
            throw Bad(message: "批量删除未正确落盘")
        }
    }

    // 切换完成状态：找到同一条记录，翻转 done 并落盘。
    func replaceGroup(_ old: [Appointment], with new: [Appointment]) throws {
        let ids = Set(old.map(\.id))
        let remaining = items.filter { !ids.contains($0.id) }
        guard old.allSatisfy({ items.contains($0) }), new.allSatisfy({ $0.hasValidTimes && !$0.title.trimmed.isEmpty }),
              Set((remaining + new).map(\.id)).count == remaining.count + new.count else { throw ScheduleError.changed }
        try persist(remaining + new)
    }

    func replace(_ old: Appointment, with new: Appointment) throws {
        guard old.id == new.id, items.contains(old) else { throw ScheduleError.changed }
        try upsert(new)
    }

    func toggleDone(_ item: Appointment) throws {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        var updated = items
        updated[index].done.toggle()
        try persist(updated)
    }

    private func persist(_ updated: [Appointment]) throws {
        guard loadError == nil else { throw ScheduleError.unavailable }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(updated).write(to: file, options: .atomic)
        items = updated
    }
}

struct AppointmentEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var titleFocused: Bool
    let schedule: ScheduleBook
    let onSave: (Date) -> Void
    private let isNew: Bool
    @State private var item: Appointment
    @State private var date: Date
    @State private var start: Int
    @State private var end: Int
    @State private var allDay: Bool
    @State private var errorMessage: String?

    init(appointment: Appointment, schedule: ScheduleBook, onSave: @escaping (Date) -> Void) {
        self.schedule = schedule
        self.onSave = onSave
        isNew = appointment.title.isEmpty
        let chosenDate = BookCalendar().date(for: appointment.day)
        let minutes = appointment.minutes ?? 9 * 60
        _item = State(initialValue: appointment)
        _date = State(initialValue: chosenDate ?? Date())
        _start = State(initialValue: minutes)
        _end = State(initialValue: appointment.endMinutes ?? (minutes + 60) % 1440)
        _allDay = State(initialValue: !isNew && appointment.minutes == nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            EditorHeading(title: isNew ? "添加日程" : "编辑日程")
            VStack(alignment: .leading, spacing: 6) {
                editorLabel("日程名称")
                TextField("例如：项目会议", text: $item.title)
                    .font(.system(size: 15, weight: .medium, design: .rounded))
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 12)
                    .frame(height: 38)
                    .editorField(focused: titleFocused)
                    .focused($titleFocused)
                    .accessibilityLabel("日程名称")
            }
            HStack(spacing: 11) {
                editorLabel("日期")
                EditorDateControl(date: $date)
                Toggle("全天", isOn: $allDay)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(accent)
                    .padding(.horizontal, 10)
                    .frame(height: 34)
                    .editorField()
            }
            if !allDay {
                HStack(alignment: .top, spacing: 13) {
                    TimeWheel(label: "开始时间", minutes: $start)
                    TimeWheel(label: "结束时间", minutes: $end, nextDay: end < start)
                }
                .transition(.opacity)
            }
            EditorNotes(note: $item.note)
            if let errorMessage {
                Text(errorMessage).foregroundStyle(clay).font(.system(size: 12, design: .rounded))
            }
            EditorActions(saveTitle: "保存日程", cancel: { dismiss() }, save: save)
        }
        .editorSurface()
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: allDay)
        .onAppear { titleFocused = true }
        .onChange(of: allDay) { errorMessage = nil }
        .onChange(of: start) { oldValue, newValue in
            errorMessage = nil
            // 滑动开始时间 → 结束时间保持时长同步跟随（mod 1440 处理跨天循环）。
            // 例：14:00-15:00 把开始滑到 15:00，结束自动变 16:00。
            guard !allDay else { return }
            end = ((end + (newValue - oldValue)) % 1440 + 1440) % 1440
        }
        .onChange(of: end) { errorMessage = nil }
        .onChange(of: item.title) { errorMessage = nil }
    }

    private func save() {
        guard allDay || start != end else {
            errorMessage = ScheduleError.invalidTime.localizedDescription
            return
        }
        item.day = BookCalendar().day(date)
        item.minutes = allDay ? nil : start
        item.endMinutes = allDay ? nil : end
        item.title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        item.note = item.note.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try schedule.upsert(item)
            onSave(date)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct TimeWheel: View {
    let label: String
    @Binding var minutes: Int
    var nextDay = false

    var body: some View {
        let hour = Binding(get: { minutes / 60 }, set: { minutes = $0 * 60 + minutes % 60 })
        let minute = Binding(get: { minutes % 60 }, set: { minutes = minutes / 60 * 60 + $0 })
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                Spacer(minLength: 0)
                if nextDay {
                    Text("次日")
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundStyle(accent)
                }
            }
            .padding(.horizontal, 11)
            HStack(spacing: 0) {
                WheelColumn(label: "\(label)小时", count: 24, selection: hour)
                Text(":").font(.system(size: 20, weight: .medium, design: .rounded)).foregroundStyle(accent)
                    .accessibilityHidden(true)
                WheelColumn(label: "\(label)分钟", count: 60, selection: minute)
            }
            .frame(maxWidth: 168)
            .frame(maxWidth: .infinity)
            .background {
                RoundedRectangle(cornerRadius: 7)
                    .fill(blush.opacity(0.67))
                    .frame(height: 25)
                    .padding(.horizontal, 12)
            }
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(DS.surface, in: RoundedRectangle(cornerRadius: DS.Radius.card))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.card).strokeBorder(line))
    }
}

private struct WheelColumn: View {
    let label: String
    let count: Int
    @Binding var selection: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NativeWheel(count: count, selection: $selection, reduceMotion: reduceMotion)
            .frame(width: WheelScrollView.width, height: WheelScrollView.height)
            .mask {
                LinearGradient(stops: [.init(color: .clear, location: 0),
                                       .init(color: .black.opacity(0.48), location: 0.21),
                                       .init(color: .black, location: 0.41),
                                       .init(color: .black, location: 0.59),
                                       .init(color: .black.opacity(0.48), location: 0.79),
                                       .init(color: .clear, location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityValue(String(format: "%02d", selection))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: selection = min(selection + 1, count - 1)
                case .decrement: selection = max(selection - 1, 0)
                @unknown default: break
                }
            }
    }
}

private struct NativeWheel: NSViewRepresentable {
    let count: Int
    @Binding var selection: Int
    let reduceMotion: Bool

    func makeNSView(context: Context) -> WheelScrollView {
        WheelScrollView(count: count, initialValue: selection)
    }

    func updateNSView(_ view: WheelScrollView, context: Context) {
        let binding = $selection
        view.onSelection = { binding.wrappedValue = $0 }
        view.reduceMotion = reduceMotion
        if view.selection != selection { view.choose(selection, animated: !reduceMotion) }
    }
}

private final class WheelScrollView: NSScrollView {
    static let rowHeight: CGFloat = 25
    static let width: CGFloat = 62
    static let height = rowHeight * 5
    static let inset = rowHeight * 2

    var onSelection: ((Int) -> Void)?
    var reduceMotion = false
    private(set) var selection: Int
    private let count: Int
    private let numbers: WheelNumbersView
    private var settling: DispatchWorkItem?
    private var trackingScroll = false
    private var dragStartOrigin: CGFloat = 0

    init(count: Int, initialValue: Int) {
        self.count = count
        selection = initialValue
        numbers = WheelNumbersView(count: count, selection: initialValue)
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: Self.height))
        drawsBackground = false
        hasVerticalScroller = false
        verticalScrollElasticity = .none
        horizontalScrollElasticity = .none
        documentView = numbers
        numbers.wheel = self
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(boundsChanged), name: NSView.boundsDidChangeNotification, object: contentView
        )
        move(to: initialValue, animated: false)
    }

    required init?(coder: NSCoder) { nil }

    override func scrollWheel(with event: NSEvent) {
        trackingScroll = true
        super.scrollWheel(with: event)
        reportPosition()
        settleAfterScrolling()
    }

    func choose(_ value: Int, animated: Bool, notify: Bool = false) {
        settling?.cancel()
        trackingScroll = false
        updateSelection(value, notify: notify)
        move(to: value, animated: animated && !reduceMotion)
    }

    fileprivate func beginDrag() {
        settling?.cancel()
        trackingScroll = false
        dragStartOrigin = contentView.bounds.minY
    }

    fileprivate func drag(by distance: CGFloat) {
        let maxOffset = CGFloat(count - 1) * Self.rowHeight
        let offset = min(max(dragStartOrigin + distance, 0), maxOffset)
        contentView.scroll(to: NSPoint(x: 0, y: offset))
        reflectScrolledClipView(contentView)
        reportPosition()
    }

    fileprivate func endDrag() {
        choose(selection, animated: true)
    }

    @objc private func boundsChanged() {
        guard trackingScroll else { return }
        reportPosition()
        settleAfterScrolling()
    }

    private func reportPosition() {
        let row = Int((contentView.bounds.minY / Self.rowHeight).rounded())
        updateSelection(min(max(row, 0), count - 1), notify: true)
    }

    private func settleAfterScrolling() {
        settling?.cancel()
        let task = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.choose(self.selection, animated: true)
        }
        settling = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.13, execute: task)
    }

    private func updateSelection(_ value: Int, notify: Bool) {
        guard selection != value else { return }
        selection = value
        numbers.selection = value
        if notify { onSelection?(value) }
    }

    private func move(to value: Int, animated: Bool) {
        let origin = NSPoint(x: 0, y: CGFloat(value) * Self.rowHeight)
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.19
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                contentView.animator().setBoundsOrigin(origin)
            }
        } else {
            contentView.scroll(to: origin)
            reflectScrolledClipView(contentView)
        }
    }
}

private final class WheelNumbersView: NSView {
    let count: Int
    var selection: Int { didSet { needsDisplay = true } }
    weak var wheel: WheelScrollView?
    private var pressY: CGFloat?
    private var dragging = false
    override var isFlipped: Bool { true }

    init(count: Int, selection: Int) {
        self.count = count
        self.selection = selection
        super.init(frame: NSRect(x: 0, y: 0, width: WheelScrollView.width,
                                 height: CGFloat(count) * WheelScrollView.rowHeight + 2 * WheelScrollView.inset))
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let height = WheelScrollView.rowHeight
        let font = NSFont.monospacedDigitSystemFont(ofSize: 19, weight: .medium)
        for value in 0..<count {
            let row = NSRect(x: 0, y: WheelScrollView.inset + CGFloat(value) * height, width: bounds.width, height: height)
            guard row.intersects(dirtyRect) else { continue }
            let text = String(format: "%02d", value) as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: NSColor(value == selection ? accent : muted)
            ]
            let textSize = text.size(withAttributes: attributes)
            text.draw(at: NSPoint(x: row.midX - textSize.width / 2, y: row.midY - textSize.height / 2),
                      withAttributes: attributes)
        }
    }

    override func resetCursorRects() {
        addCursorRect(visibleRect, cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        pressY = event.locationInWindow.y
        dragging = false
        wheel?.beginDrag()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressY else { return }
        let distance = event.locationInWindow.y - pressY
        guard dragging || abs(distance) >= 3 else { return }
        if !dragging {
            dragging = true
            NSCursor.closedHand.set()
        }
        wheel?.drag(by: distance)
    }

    override func mouseUp(with event: NSEvent) {
        guard pressY != nil else { return }
        pressY = nil
        if dragging {
            dragging = false
            NSCursor.openHand.set()
            wheel?.endDrag()
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        let row = Int(floor((point.y - WheelScrollView.inset) / WheelScrollView.rowHeight))
        if (0..<count).contains(row) {
            wheel?.choose(row, animated: true, notify: true)
        } else {
            wheel?.endDrag()
        }
    }

    override var acceptsFirstResponder: Bool { false }
}

func scheduleSelfTest() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("schedule.json")
    let schedule = ScheduleBook(file: file)
    let day = "2026-11-18"
    let nextDay = "2026-11-19"
    let late = Appointment(day: day, title: "晚餐", minutes: 1080, endMinutes: 60)
    let allDay = Appointment(day: day, title: "出差")
    var early = Appointment(day: day, title: "项目会议", minutes: 540, note: "会议室")
    precondition((try? schedule.upsert(Appointment(day: day))) == nil)
    precondition(late.endsNextDay)
    precondition((try? schedule.upsert(Appointment(day: day, title: "相同时间", minutes: 540, endMinutes: 540))) == nil)
    try schedule.upsert(late)
    try schedule.upsert(allDay)
    try schedule.upsert(early)
    precondition(schedule.on(day) == [allDay, early, late])
    precondition(schedule.byDay[day] == [allDay, early, late])
    early.day = nextDay
    precondition(early.endMinutes == nil && !early.endsNextDay)
    early.endMinutes = 600
    try schedule.upsert(early)
    let reopened = ScheduleBook(file: file)
    precondition(reopened.on(day) == [allDay, late] && reopened.on(nextDay) == [early])
    let now = BookCalendar().date(for: day)!.addingTimeInterval(1080 * 60)
    precondition(MiniAgenda.next([allDay, late], now: now) == late)
    var done = late
    done.done = true
    precondition(MiniAgenda.next([done], now: now) == nil)
    precondition(MiniAgenda.next([allDay, done], now: now) == allDay)
    precondition(MiniAgenda.delayed(allDay, by: 15) == nil)
    var night = late
    night.minutes = 1435
    let moved = MiniAgenda.delayed(night, by: 15)!
    precondition(moved.day == nextDay && moved.minutes == 10 && moved.endMinutes == 75)
    precondition(MiniAgenda.delayed(late, by: 60)?.endMinutes == 120)
    try reopened.replace(late, with: moved)
    try reopened.replace(moved, with: late)
    try reopened.toggleDone(late)
    precondition((try? reopened.replace(late, with: moved)) == nil)
    try reopened.toggleDone(done)
    try reopened.remove(allDay)
    precondition(ScheduleBook(file: file).on(day) == [late])
    try Data("broken".utf8).write(to: file)
    let damaged = ScheduleBook(file: file)
    precondition(damaged.loadError != nil && (try? damaged.upsert(early)) == nil)
    let rawFile = try String(contentsOf: file, encoding: .utf8)
    precondition(rawFile == "broken")
}

// 小组件统一使用日历日和本地钟表分钟，与存档的跨午夜表示一致。
enum MiniAgenda {
    static func minute(_ date: Date) -> Int {
        let c = BookCalendar().calendar
        return c.component(.hour, from: date) * 60 + c.component(.minute, from: date)
    }

    static func delayed(_ item: Appointment, by delta: Int) -> Appointment? {
        let c = BookCalendar()
        guard let start = item.minutes, let date = c.date(for: item.day), delta > 0 else { return nil }
        var result = item
        result.day = c.day(c.addingDays((start + delta) / 1440, to: date))
        result.minutes = (start + delta) % 1440
        result.endMinutes = item.endMinutes.map { ($0 + delta) % 1440 }
        return result
    }

    // 输入由 ScheduleBook.on 按时间排序。
    static func next(_ rows: [Appointment], now: Date) -> Appointment? {
        let pending = rows.filter { !$0.done }
        guard let first = pending.first else { return nil }
        let today = BookCalendar().day(now)
        let m = first.day == today ? minute(now) : (first.day < today ? 1440 : -1)
        let timed = pending.filter { $0.minutes != nil }
        if let active = timed.last(where: { item in
            guard let start = item.minutes, start <= m, m < 1440 else { return false }
            return start == m || item.endsNextDay || (item.endMinutes ?? start) > m
        }) { return active }
        return timed.first { ($0.minutes ?? -1) > m }
            ?? pending.first { $0.minutes == nil } ?? timed.last
    }
}
