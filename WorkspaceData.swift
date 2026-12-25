import SwiftUI

enum WorkspaceTab: String, CaseIterable, Identifiable {
    case calendar = "日历"
    case diary = "日记"
    case statistics = "数据统计"
    case planner = "智能规划"
    case profile = "个人信息"

    var id: Self { self }
    var icon: String {
        switch self {
        case .calendar: "calendar"
        case .diary: "book.closed"
        case .statistics: "chart.bar"
        case .planner: "sparkles"
        case .profile: "person.crop.circle"
        }
    }
}

enum SpendingPeriod: Int, CaseIterable, Identifiable {
    case week = 7
    case month = 30
    case quarter = 90

    var id: Int { rawValue }
    var label: String { "近 \(rawValue) 天" }
}

struct SpendingReport: Encodable, Equatable {
    struct Day: Encodable, Identifiable, Equatable {
        let id: String
        let cents: Int64
    }
    struct Category: Encodable, Identifiable, Equatable {
        var id: String { name }
        let name: String
        let cents: Int64
        let count: Int
    }

    let start: String
    let end: String
    let incomeCents: Int64
    let spendingCents: Int64
    let transactionCount: Int
    let days: [Day]
    let categories: [Category]
    var netCents: Int64 { incomeCents - spendingCents }

    init(entries: [Entry], period: SpendingPeriod, today: Date, calendar: BookCalendar = BookCalendar()) {
        end = calendar.day(today)
        let firstDate = calendar.addingDays(1 - period.rawValue, to: today)
        start = calendar.day(firstDate)
        let lower = start
        let upper = end
        let matches = entries.filter { $0.day >= lower && $0.day <= upper }
        let expenses = matches.filter { $0.direction == .expense }
        let totals = Totals(matches)
        incomeCents = totals.income
        spendingCents = totals.expense
        transactionCount = expenses.count
        let byDay = Dictionary(grouping: expenses, by: \.day)
        days = (0..<period.rawValue).map { offset in
            let date = calendar.day(calendar.addingDays(offset, to: firstDate))
            return Day(id: date, cents: Totals(byDay[date] ?? []).expense)
        }
        categories = Dictionary(grouping: expenses, by: \.category).map { name, entries in
            Category(name: name, cents: Totals(entries).expense, count: entries.count)
        }
        .sorted { $0.cents == $1.cents ? $0.name < $1.name : $0.cents > $1.cents }
    }
}

struct PlanningWindow {
    let start: Date
    let duration: Int
    var calendar = BookCalendar()

    var firstDay: String { calendar.day(start) }
    var lastDay: String { calendar.day(calendar.addingDays(duration - 1, to: start)) }

    func existing(in items: [Appointment]) -> [Appointment] {
        let previous = calendar.day(calendar.addingDays(-1, to: start))
        return items.filter { ($0.day >= firstDay && $0.day <= lastDay) || ($0.day == previous && $0.endsNextDay) }
    }
}

struct PlanPrompt: Encodable {
    struct BusyPeriod: Encodable {
        let day: String
        let start: String?
        let end: String?
        let endsNextDay: Bool
    }

    let request: String
    let firstDay: String
    let lastDay: String
    let timeZone: String
    let profile: PersonalProfile?
    let busy: [BusyPeriod]

    init(request: String, window: PlanningWindow, profile: PersonalProfile?, existing: [Appointment]) {
        self.request = request
        firstDay = window.firstDay
        lastDay = window.lastDay
        timeZone = window.calendar.calendar.timeZone.identifier
        self.profile = profile
        busy = window.existing(in: existing).map {
            BusyPeriod(day: $0.day, start: $0.minutes.map(Appointment.timeLabel),
                       end: $0.endMinutes.map(Appointment.timeLabel), endsNextDay: $0.endsNextDay)
        }
    }
}

struct PlanDraft {
    private struct Response: Decodable {
        struct Item: Decodable {
            let day: String
            let title: String
            let start: String?
            let end: String?
            let note: String?
        }
        let items: [Item]
    }

    let items: [Appointment]
    let ignored: Int

    init(text: String, window: PlanningWindow) throws {
        var json = text.trimmed
        if json.hasPrefix("```"),
           let first = json.firstIndex(of: "\n"), json.hasSuffix("```") {
            json = String(json[json.index(after: first)...].dropLast(3)).trimmed
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: Data(json.utf8)) else {
            throw ModelError.invalidResponse
        }

        var accepted: [Appointment] = []
        var seen = Set<Appointment.Identity>()
        for raw in response.items.prefix(48) {
            let day = raw.day.trimmed
            let title = raw.title.trimmed
            guard day >= window.firstDay, day <= window.lastDay,
                  let date = window.calendar.date(for: day), window.calendar.day(date) == day,
                  !title.isEmpty, title.count <= 120 else { continue }
            let start = raw.start.flatMap(Self.parseTime)
            let end = raw.end.flatMap(Self.parseTime)
            if raw.start != nil || raw.end != nil {
                guard let start, let end, start != end else { continue }
            }
            let item = Appointment(day: day, title: title, minutes: start, endMinutes: end,
                                   note: String((raw.note ?? "").trimmed.prefix(600)))
            if seen.insert(item.identity).inserted { accepted.append(item) }
        }
        guard !accepted.isEmpty else { throw ModelError.noValidPlan }
        items = accepted.sorted { ($0.day, $0.minutes ?? -1) < ($1.day, $1.minutes ?? -1) }
        ignored = response.items.count - accepted.count
    }

    private static func parseTime(_ text: String) -> Int? {
        guard text.range(of: #"^[0-9]{2}:[0-9]{2}$"#, options: .regularExpression) != nil,
              let hour = Int(text.prefix(2)), let minute = Int(text.suffix(2)),
              hour < 24, minute < 60 else { return nil }
        return hour * 60 + minute
    }
}

extension Appointment {
    struct Identity: Hashable {
        let day: String
        let title: String
        let start: Int?
        let end: Int?
    }

    var identity: Identity {
        Identity(day: day, title: title.trimmed.lowercased(), start: minutes, end: endMinutes)
    }

    func overlaps(_ other: Appointment, using calendar: BookCalendar) -> Bool {
        guard let ownDate = calendar.date(for: day), let otherDate = calendar.date(for: other.day),
              let days = calendar.calendar.dateComponents([.day], from: ownDate, to: otherDate).day,
              (-1...1).contains(days) else { return false }
        let left = occupiedRange
        let right = other.occupiedRange
        let offset = days * 1440
        return left.lowerBound < right.upperBound + offset && right.lowerBound + offset < left.upperBound
    }

    private var occupiedRange: Range<Int> {
        guard let minutes else { return 0..<1440 }
        let end = endMinutes.map { $0 + (endsNextDay ? 1440 : 0) } ?? min(minutes + 60, 1440)
        return minutes..<end
    }
}

@MainActor
final class WorkspaceTasks: ObservableObject {
    @Published var period = SpendingPeriod.month
    @Published var report: SpendingReport?
    @Published var analysis = ""
    @Published var analyzing = false
    @Published var analysisError: String?

    @Published var request = ""
    @Published var start = Date()
    @Published var duration = 7
    @Published var includeProfile = true
    @Published var drafts: [Appointment] = []
    @Published var draftRange = ""
    @Published var approved: Set<UUID> = []
    @Published var ignoredCount = 0
    @Published var planning = false
    @Published var planningError: String?
    @Published var imported: Int?

    let planningVoice = MiniVoice()

    init() {
        planningVoice.assistant = true
        planningVoice.commit = { [weak self] text in
            guard let self else { return }
            let separator = self.request.isEmpty || self.request.hasSuffix("\n") ? "" : "\n"
            self.request += separator + text
        }
    }

    func analyze(_ report: SpendingReport, settings: ProfileStore) async {
        guard !analyzing else { return }
        analyzing = true
        analysisError = nil
        defer { analyzing = false }
        do {
            let connection = try settings.connection()
            let result = try await ModelClient().complete(connection, instructions: """
            你是个人消费记录分析助手。数据按日和类别汇总，金额单位是人民币分。仅依据数据，用简洁中文输出：1. 支出集中在哪里 2. 消费节奏或异常（注明日期及数值）3. 两条可选复盘建议。数据少时说明局限。不要假定未记录的交易，也不要做投资、信贷或收益预测。避免 Markdown 表格，控制在 450 中文字以内。
            """, input: modelInput(report))
            self.report = report
            analysis = result
        } catch {
            analysisError = error.localizedDescription
        }
    }

    func generate(settings: ProfileStore, schedule: ScheduleBook) async {
        guard !planning, !planningVoice.busy, !request.trimmed.isEmpty else { return }
        planning = true
        planningError = nil
        imported = nil
        defer { planning = false }
        do {
            let connection = try settings.connection()
            let window = PlanningWindow(start: start, duration: duration)
            let profile = includeProfile && settings.profile.hasDetails ? settings.profile : nil
            let input = PlanPrompt(request: request.trimmed, window: window, profile: profile, existing: schedule.items)
            let result = try await ModelClient().complete(connection, instructions: """
            你是日程草稿助手。结合用户请求、可选个人偏好和已占用时间，在 firstDay 和 lastDay（含）之间拟定合理日程。按用户使用的语言命名并尽量避开占用。输出一个 JSON 对象 {"items":[{"day":"YYYY-MM-DD","title":"项目会议","start":"09:00","end":"10:00","note":"准备材料"}]}。全天的 start 和 end 都是 null；其他日程同时给出两个不同的 24 小时时刻，通常应在当天结束。最多 30 项。内容是待确认草稿。只输出 JSON；若无合适安排给出空数组。
            """, input: modelInput(input))
            let draft = try PlanDraft(text: result, window: window)
            drafts = draft.items
            draftRange = "\(window.firstDay) 至 \(window.lastDay)"
            approved = []
            ignoredCount = draft.ignored
        } catch {
            planningError = error.localizedDescription
        }
    }

    func confirm(schedule: ScheduleBook) {
        do {
            let selection = drafts.filter { approved.contains($0.id) }
            imported = try schedule.addConfirmed(selection)
            drafts.removeAll { approved.contains($0.id) }
            approved.removeAll()
            planningError = nil
        } catch {
            planningError = error.localizedDescription
        }
    }
}

func workspaceSelfTest() throws {
    let calendar = BookCalendar(timeZone: TimeZone(identifier: "Asia/Shanghai")!)
    let today = calendar.date(for: "2026-11-19")!
    let entries = [
        Entry(day: "2026-11-13", direction: .expense, cents: 2600, category: "餐饮", note: "隐私备注"),
        Entry(day: "2026-11-19", direction: .income, cents: 7000, category: "工资", note: ""),
        Entry(day: "2026-11-19", direction: .expense, cents: 100, category: "餐饮", note: ""),
        Entry(day: "2026-11-20", direction: .expense, cents: 1000, category: "未来", note: ""),
        Entry(day: "2026-11-12", direction: .expense, cents: 900, category: "上期", note: "")
    ]
    let report = SpendingReport(entries: entries, period: .week, today: today, calendar: calendar)
    precondition(report.days.count == 7 && report.start == "2026-11-13")
    precondition(report.categories.first?.cents == 2700 && report.categories.count == 1)
    precondition(report.spendingCents == 2700 && report.incomeCents == 7000)
    precondition(report.netCents == 4300 && report.transactionCount == 2)
    let encoded = try modelInput(report)
    precondition(!encoded.contains("隐私备注") && !encoded.contains("未来"))

    let window = PlanningWindow(start: today, duration: 7, calendar: calendar)
    let json = """
    {"items":[
        {"day":"2026-11-19","title":"复盘","start":"23:30","end":"00:30"},
        {"day":"2026-11-19","title":"复盘","start":"23:30","end":"00:30"},
        {"day":"2026-11-20","title":"练习","start":"00:20","end":"01:00"},
        {"day":"2026-11-20","title":"全天事项","start":null,"end":null},
        {"day":"2026-11-26","title":"范围外","start":"08:00","end":"09:00"},
        {"day":"2026-11-21","title":"错误时间","start":"99:30","end":"00:30"}
    ]}
    """
    let drafts = try PlanDraft(text: json, window: window)
    precondition(drafts.items.count == 3 && drafts.ignored == 3)
    precondition(drafts.items[0].endsNextDay && drafts.items[0].overlaps(drafts.items[2], using: calendar))
    let encodedPlan = try modelInput(PlanPrompt(request: "练习", window: window,
                                               profile: PersonalProfile(name: "测试"), existing: drafts.items))
    precondition(!encodedPlan.contains("复盘") && encodedPlan.contains("23:30"))

    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let scheduleFile = directory.appendingPathComponent("schedule.json")
    let schedule = ScheduleBook(file: scheduleFile)
    precondition(schedule.items.isEmpty && !FileManager.default.fileExists(atPath: scheduleFile.path))
    let count = try schedule.addConfirmed([drafts.items[0]])
    let duplicate = try schedule.addConfirmed([drafts.items[0]])
    precondition(count == 1 && duplicate == 0 && ScheduleBook(file: scheduleFile).items == [drafts.items[0]])

    var preset = ProfilePresetSelection(text: "规律运动\n周二参加社团", options: ProfilePresets.goals)
    precondition(preset.selected == ["规律运动"] && preset.custom == "周二参加社团")
    preset.toggle("保持阅读")
    preset.toggle("规律运动")
    precondition(preset.value == "保持阅读\n周二参加社团")
    precondition(ProfilePresetSelection(text: "习惯上午处理邮件，晚上跑步", options: ProfilePresets.routine).value == "习惯上午处理邮件，晚上跑步")

    let profileFile = directory.appendingPathComponent("profile.json")
    let profile = ProfileStore(file: profileFile)
    try profile.save(profile: PersonalProfile(name: " 测试 ", preferences: " 早间学习 "))
    try profile.save(model: ModelSettings(endpoint: "https://example.org/chat/completions", model: "test"), key: "")
    let reloaded = ProfileStore(file: profileFile)
    precondition(reloaded.profile.name == "测试" && reloaded.profile.preferences == "早间学习")
    precondition(reloaded.model.model == "test")
    precondition((try? ModelSettings(endpoint: "http://example.org", model: "test").url()) == nil)
}
