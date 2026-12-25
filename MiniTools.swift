import SwiftUI
import AppKit

enum CaptureMode: String, CaseIterable, Identifiable {
    case schedule = "日程", ledger = "记账", diary = "日记"
    var id: Self { self }
}

extension Notification.Name {
    static let miniNavigate = Notification.Name("rising.mini.navigate")
}

extension DiaryBook {
    func appendLine(_ raw: String, day: String, mood: String) throws {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw DiaryError.empty }
        var entry = on(day).first ?? DiaryEntry(day: day)
        if entry.body.components(separatedBy: "\n\n").last == text { throw CaptureError.duplicate }
        entry.body += (entry.body.isEmpty ? "" : "\n\n") + text
        if entry.mood.isEmpty { entry.mood = mood }
        entry.updatedAt = Date()
        try upsert(entry)
    }
}

enum CaptureError: LocalizedError {
    case duplicate, editing
    var errorDescription: String? {
        switch self {
        case .duplicate: "这句话刚刚已写入。"
        case .editing: "请先保存主窗口中的编辑。"
        }
    }
}

struct LocalCapture {
    var date: Date
    var title: String
    var minutes: Int?
    var direction: Direction?
    var uncertain = false
    var amount = ""
    var category = ""

    static func parse(_ input: String, base: Date, now: Date = Date()) -> Self {
        let c = BookCalendar()
        var draft = Self(date: base, title: input.trimmingCharacters(in: .whitespacesAndNewlines))
        func take(_ pattern: String) -> [String]? {
            let s = draft.title
            guard let re = try? NSRegularExpression(pattern: pattern),
                  let match = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
                  let range = Range(match.range, in: s) else { return nil }
            draft.title = s.replacingCharacters(in: range, with: "").trimmingCharacters(in: .whitespaces)
            return (0..<match.numberOfRanges).map { i in
                Range(match.range(at: i), in: s).map { String(s[$0]) } ?? ""
            }
        }
        let financial = ["收到","工资","收入","到账","奖金","花了","支付","支出","买了","¥"].contains(where: input.contains)
            || input.range(of: #"[0-9零一二两三四五六七八九十百千万]\s*[元块]"#, options: .regularExpression) != nil
        if financial || input.contains("月") { draft.title = SpokenNumber.normalize(input) }
        else {
            draft.title = draft.title.trimmingCharacters(in: .punctuationCharacters)
                .replacingOccurrences(of: #"(?<=[\p{Han}0-9:])\s+(?=[\p{Han}0-9:])"#, with: "", options: .regularExpression)
        }
        if let explicit = take(#"(?:([0-9]{4})年)?([0-9]{1,2})月([0-9]{1,2})[日号]"#) {
            let year = Int(explicit[1]) ?? c.calendar.component(.year, from: base)
            let key = String(format: "%04d-%02d-%02d", year, Int(explicit[2])!, Int(explicit[3])!)
            guard let date = c.date(for: key), c.day(date) == key else { draft.uncertain = true; return draft }
            draft.date = date
        } else if let relative = take("今天|明天|后天|昨天") {
            draft.date = c.addingDays(["昨天":-1, "今天":0, "明天":1, "后天":2][relative[0]]!, to: now)
        } else if let weekday = take("(下)?(?:周|星期)([一二三四五六日天])") {
            let current = (c.calendar.component(.weekday, from: now) + 5) % 7
            let target = ["一","二","三","四","五","六","日"].firstIndex(of: weekday[2]) ?? 6
            let offset = weekday[1].isEmpty ? (target - current + 7) % 7 : 7 + target - current
            draft.date = c.addingDays(offset, to: now)
        }
        if draft.title.range(of: #"今天|明天|后天|昨天|星期|周[一二三四五六日天]|[0-9一二三四五六七八九十]+月|下个月|下周|\d+[/-]\d+"#, options: .regularExpression) != nil {
            draft.uncertain = true; return draft
        }
        let income = ["收到","工资","收入","到账","奖金"].contains(where: draft.title.contains)
        let expense = ["花了","支付","支出","买了","元","块","¥"].contains(where: draft.title.contains)
        if financial {
            let amounts = draft.title.matches(of: try! Regex(#"[0-9]+(?:\.[0-9]+)?"#))
            guard amounts.count == 1, income != expense || (income && !draft.title.contains("花了")),
                  (try? parseAmount(String(draft.title[amounts[0].range]))) != nil,
                  draft.title.range(of: #"大概|大约|左右|几|多元|或|[十百千万]|[0-9]点|[0-9]折|[0-9]多|[0-9]至|[-负][0-9]|[元块][零一二三四五六七八九]"#, options: .regularExpression) == nil else {
                draft.uncertain = true; return draft
            }
        }
        if financial && (income || expense), let cash = take(#"([0-9]+(?:\.[0-9]{1,2})?)\s*(?:元|块)?"#) {
            draft.direction = income ? .income : .expense
            draft.amount = cash[1]
            let groups = income ? [("工资","工资|薪水"),("兼职","兼职"),("奖金","奖金")] :
                [("餐饮","饭|餐|奶茶|咖啡|吃"),("交通","打车|地铁|公交|车票"),("购物","买|购物"),("居家","房租|电费|水费")]
            draft.category = groups.first { draft.title.range(of: $0.1, options: .regularExpression) != nil }?.0 ?? "其他"
            return draft
        }
        if let clock = take(#"(凌晨|早上|上午|中午|下午|晚上|傍晚)?\s*([01]?[0-9]|2[0-3]|十二|十一|[一二两三四五六七八九十])(?:点|时|:|：)(半|[0-5]?[0-9]分?)?"#) {
            let numbers = ["零","一","二","三","四","五","六","七","八","九","十","十一","十二"]
            var hour = Int(clock[2]) ?? numbers.firstIndex(of: clock[2]) ?? 2
            if ["下午","晚上","傍晚","中午"].contains(clock[1]) && hour < 12 { hour += 12 }
            if ["凌晨","早上","上午"].contains(clock[1]) && hour == 12 { hour = 0 }
            let minute = clock[3] == "半" ? 30 : Int(clock[3].replacingOccurrences(of:"分",with:"")) ?? 0
            draft.minutes = hour * 60 + minute
            draft.title = draft.title.trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
        }
        return draft
    }

    @MainActor static func selfTest() throws {
        let c = BookCalendar()
        let date = c.date(for: "2026-12-15")!
        func parse(_ text: String) -> Self { Self.parse(text, base: date, now: date) }
        let talk = parse("明天下午三点和导师开会")
        precondition(talk.title == "和导师开会" && talk.minutes == 900 && c.day(talk.date) == "2026-12-16")
        let gym = parse("周五晚上七点健身")
        precondition(gym.minutes == 1140 && gym.title == "健身" && c.day(gym.date) == "2026-12-18")
        let meal = parse("午饭花了25元"), pay = parse("收到兼职工资1500")
        precondition(meal.amount == "25" && meal.category == "餐饮" && meal.direction == .expense)
        precondition(pay.amount == "1500" && pay.category == "工资" && pay.direction == .income)
        precondition(parse("明天，下午 3:00，和导师开会。").minutes == 900)
        precondition(parse("午饭花了二十五块").amount == "25")
        precondition(parse("午饭 花了 二十五点五 元。").amount == "25.5")
        precondition(parse("收到兼职工资1,500元。").amount == "1500")
        precondition(parse("明天后天下午开会").uncertain && parse("花了25或26元").uncertain)
        precondition(c.day(parse("12月20日下午三点开会").date) == "2026-12-20")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("diary.json")
        let book = DiaryBook(file: url)
        let e = DiaryEntry(day: c.day(date), title: "原题", body: "原文", mood: "心安")
        try book.upsert(e)
        try book.appendLine("晚风", day: e.day, mood: "欣然")
        precondition((try? book.appendLine("晚风", day: e.day, mood: "")) == nil)
        let result = DiaryBook(file: url).on(e.day).first!
        precondition(result.id == e.id && result.title == e.title && result.body == "原文\n\n晚风" && result.mood == e.mood)
        print("Local Chinese capture and diary append passed.")
    }
}

struct MiniSearch: View {
    @ObservedObject var schedule: ScheduleBook
    let choose: (Appointment?) -> Void
    @State private var query = ""
    @FocusState private var focused: Bool
    @State private var hovered: UUID?
    @State private var closeHovered = false
    private let ink = Color(white: 0.13)
    private let muted = Color(white: 0.38)

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                TextField("", text: $query)
                    .textFieldStyle(.plain).focused($focused)
                    .accessibilityLabel("搜索日程、备注或日期")
                    .overlay(alignment: .leading) {
                        if query.isEmpty {
                            Text("搜索日程、备注或日期").foregroundStyle(muted)
                                .padding(.leading, 2).allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                    .padding(.horizontal, 10).frame(height: 30)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 8))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(focused ? Color.blue.opacity(0.65) : Color.black.opacity(0.2))
                            .allowsHitTesting(false)
                    }
                Button { choose(nil) } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 16))
                        .foregroundStyle(closeHovered ? ink : muted)
                        .frame(width: 24, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain).onHover { closeHovered = $0 }
                .help("关闭搜索").accessibilityLabel("关闭搜索")
            }
            let rows = schedule.matches(query)
            if rows.isEmpty {
                Label("没有匹配的日程", systemImage: "magnifyingglass")
                    .foregroundStyle(muted).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { item in
                            Button { choose(item) } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.title).lineLimit(1).strikethrough(item.done)
                                    Text(item.day + "  " + (item.minutes.map(Appointment.timeLabel) ?? "全天"))
                                        .font(.caption).foregroundStyle(muted)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 8).padding(.vertical, 7)
                                .background(hovered == item.id ? Color.blue.opacity(0.08) : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 7))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).help("定位并编辑")
                            .onHover { inside in
                                if inside { hovered = item.id } else if hovered == item.id { hovered = nil }
                            }
                            Rectangle().fill(Color.black.opacity(0.1)).frame(height: 0.5).padding(.horizontal, 8)
                        }
                    }
                }
            }
        }
        .padding(16)
        .foregroundStyle(ink)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 18))
        .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(Color.black.opacity(0.12)).allowsHitTesting(false) }
        .environment(\.colorScheme, .light)
        .onAppear { DispatchQueue.main.async { focused = true } }
    }
}

extension ScheduleBook {
    func matches(_ query: String) -> [Appointment] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return items.filter { q.isEmpty || [$0.title, $0.note, $0.day].contains { $0.localizedCaseInsensitiveContains(q) } }
            .sorted { $0.day > $1.day }
    }
}

struct MiniFrames: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}
extension View {
    func miniFrame(_ key: String) -> some View {
        background(GeometryReader { g in
            Color.clear.preference(key: MiniFrames.self, value: [key: g.frame(in: .named("miniCard"))])
        })
    }
}

private enum SpokenNumber {
    static func convert(_ token: String) -> Int? {
        if let n = Int(token) { return n }
        let chars = Array("零一二三四五六七八九")
        var total = 0, digit: Int?, last = 10000
        for ch in token {
            if let unit = ["十":10,"百":100,"千":1000][String(ch)] {
                guard unit < last else { return nil }
                total += (digit ?? 1) * unit
                digit = nil
                last = unit
            } else {
                guard let n = chars.firstIndex(of: ch == "两" ? "二" : ch), digit == nil || digit == 0 else { return nil }
                digit = n
            }
        }
        if last >= 100 && last < 10000 && digit != nil && !token.contains("零") { return nil }
        return total + (digit ?? 0)
    }

    static func normalize(_ raw: String) -> String {
        var text = raw.folding(options: .widthInsensitive, locale: nil)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            .replacingOccurrences(of: #"(?<=[\p{Han}0-9.])\s+(?=[\p{Han}0-9.])"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?<=\d),(?=\d{3}(?:\D|$))"#, with: "", options: .regularExpression)
        let re = try! NSRegularExpression(pattern: #"([零一二两三四五六七八九十百千]+|[0-9]+)(?:点([零一二三四五六七八九0-9]{1,2}))?(?=元|块|月|日|号|$)"#)
        for match in re.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let r = Range(match.range, in: text), let whole = Range(match.range(at: 1), in: text),
                  let n = convert(String(text[whole])) else { continue }
            var value = String(n)
            if let fraction = Range(match.range(at: 2), in: text) {
                value += "." + text[fraction].compactMap { convert(String($0)).map(String.init) }.joined()
            }
            text.replaceSubrange(r, with: value)
        }
        return text
    }
}
