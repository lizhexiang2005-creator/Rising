import SwiftUI
import AVFoundation

// 模型只能返回一条白名单指令。所有目标、金额、记录和撤销快照都在本机解析。
struct AssistantIntent: Decodable {
    var action: String
    var day: String?
    var title: String?
    var time: String?
    var duration: Int?
    var shift: Int?
    var ordinal: Int?
    var period: String?
    var category: String?
    var amount: String?
    var detail: String?
    static let instructions = """
    你是日新的中文指令解析器。仅输出单一 JSON 对象，禁止 Markdown，不执行指令。
    action 只能是 list(日程查询), show(查看日期), expand, collapse, today, nextMonth, prevMonth,
    create, move, complete, reopen, delete, expense, income, totals, undo, clarify。
    其余字段可选，不确定请省略。day 是明确指定的日期 yyyy-MM-dd，移动时是目标日期。
    title 是原话里的日程名或关键词，不含日期时间动词。time 为 HH:mm，duration 为分钟整数，
    shift 为相对移动的有符号分钟整数。ordinal 为刚才列表序号从1起，刚才那个为0。
    上午那个/下午那个用 detail=am/pm。period=month 表示整月。category 是收支分类。
    amount 为元数字符串。查询支出或收入用 totals，不得当成记账。含糊、否定、多个操作、
    无法支持或缺少必要信息用 clarify。针对某天全部日程的删除、完成、相对移动仍输出相应 action。
    改期时没指定新日期就省略 day。下午那个改到四点即 detail=pm,time=16:00，无需 title。
    不得编造日期、时间、金额或目标。不要给出操作结果。
    """
    static func decode(_ raw: String) throws -> Self {
        let json = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "```json", with: "").replacingOccurrences(of: "```", with: "")
        return try JSONDecoder().decode(Self.self, from: Data(json.utf8))
    }
}

final class AssistantActions {
    let book: ScheduleBook
    let ledger: Ledger
    let mini: MiniController
    let cal = BookCalendar()
    var contextDay: String?
    var last: [Appointment] = []
    var pending: (() throws -> String)?
    var undo: (() throws -> String)?
    var clarify: AssistantIntent?
    init(_ book: ScheduleBook, _ ledger: Ledger, _ mini: MiniController) {
        self.book = book; self.ledger = ledger; self.mini = mini
    }

    func local(_ raw: String) -> AssistantIntent? {
        let t = raw.trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
        let value = LocalCapture.parse(t, base: contextDay.flatMap(cal.date) ?? mini.selected)
        let day = cal.day(value.date)
        if ["撤销","撤回","撤销刚才的操作","还是算了"].contains(t) { return .init(action:"undo") }
        if ["展开","展开日历","展开小组件","打开月历"].contains(t) { return .init(action:"expand") }
        if ["收起","收起来","收起日历","收起小组件"].contains(t) { return .init(action:"collapse") }
        if ["今天","回今天","回到今天"].contains(t) { return .init(action:"today") }
        if ["下个月","下一月"].contains(t) { return .init(action:"nextMonth") }
        if ["上个月","上一月"].contains(t) { return .init(action:"prevMonth") }
        if t.contains("不要") || t.contains("别删") || t.contains("不用") { return .init(action:"clarify") }
        if t.contains("多少") && ["花","支出","收入","账","消费"].contains(where:t.contains) {
            let category = ["餐饮","交通","居家","购物","工资","兼职"].first(where:t.contains) ?? (t.contains("吃饭") ? "餐饮" : nil)
            return .init(action:"totals", day:t.contains("本月") || t.contains("这个月") ? cal.day(Date()) : day, period:t.contains("月") && !t.contains("日") ? "month" : nil, category:category)
        }
        if ["有什么","有哪些","什么安排","什么事","还有什么","查看日程","查一下日程"].contains(where:t.contains) && !value.uncertain {
            return .init(action:"list",day:day)
        }
        if ["看一下","切换到","跳到","查看"].contains(where:t.contains) && !value.uncertain {
            return .init(action:"show", day:day)
        }
        if !value.uncertain, let dir = value.direction, !t.contains("吗"), !t.contains("删除") {
            return .init(action:dir == .income ? "income":"expense",day:day,category:value.category,amount:value.amount)
        }
        if t.contains("完成") || t.contains("打卡") {
            let name = ["把","今天","的","已经","完成了","完成","打卡","取消","标记","了"].reduce(t) { $0.replacingOccurrences(of:$1,with:"") }
            return .init(action:t.contains("取消") ? "reopen":"complete",day:day,title:name)
        }
        if t.contains("删除") || t.contains("删掉") {
            let name = ["把","今天","明天","的","删除","删掉","日程"].reduce(t) { $0.replacingOccurrences(of:$1,with:"") }
            return .init(action:"delete",day:day,title:name)
        }
        let time = value.minutes.map(Appointment.timeLabel)
        if t.contains("刚才") && last.count == 1 && t.contains("删") { return .init(action:"delete",ordinal:0) }
        if ["改到","改成","推迟","往后","移到","提前"].contains(where:t.contains) {
            var shift = t.contains("半小时") ? 30 : t.contains("一小时") ? 60 : nil
            if let range = t.range(of: #"[0-9]{1,3}(?=分钟)"#,options:.regularExpression) { shift = Int(t[range]) }
            let name = last.first(where:{t.contains($0.title)})?.title
            return .init(action:"move",day:day,title:name,time:time,shift:shift.map{ t.contains("提前") ? -$0 : $0 },
                         ordinal:name == nil && last.count == 1 ? 0 : nil,detail:t.contains("下午那个") ? "pm" : t.contains("上午那个") ? "am":nil)
        }
        if time != nil && !value.uncertain && !value.title.isEmpty {
            let duration = t.contains("半小时") ? 30 : t.contains("一小时") ? 60 : nil
            let cleaned = ["帮我","安排","一小时","半小时","添加日程"].reduce(value.title) { $0.replacingOccurrences(of:$1,with:"") }
            return .init(action:"create",day:day,title:cleaned,time:time,duration:duration)
        }
        return nil
    }

    func immediate(_ text: String) throws -> String? {
        let t = text.trimmingCharacters(in:.punctuationCharacters.union(.whitespacesAndNewlines))
        if ["取消","算了","不确认","不用了","还是算了"].contains(t), pending != nil || clarify != nil {
            pending = nil; clarify = nil; return "已取消。"
        }
        if ["确认","确定","确认删除","是的","继续执行"].contains(t) {
            guard let go = pending else { return "当前没有待确认的操作。" }
            pending = nil
            return try go()
        }
        pending = nil
        if var choice = clarify {
            clarify = nil
            if let index = Self.number(t) {
                choice.ordinal = index; choice.title = nil; choice.detail = nil
                return try execute(choice, raw:t)
            }
        }
        if ["撤销","撤回","撤销刚才的操作","还是算了"].contains(t) { return try reverse() }
        return nil
    }

    static func number(_ t: String) -> Int? {
        for (i,n) in ["一","二","三","四","五","六","七","八","九","十"].enumerated()
            where t.contains("第" + n) || t.contains("第" + String(i+1) + "个") { return i+1 }
        return nil
    }

    func reverse() throws -> String {
        guard let go = undo else { return "当前没有可撤销的操作。" }
        let result = try go()
        undo = nil
        return result
    }

    func describe(_ item: Appointment) -> String {
        (item.minutes.map(Appointment.timeLabel) ?? "全天") + " " + item.title + (item.done ? "（已完成）" : "")
    }
    func focus(_ day: String, open: Bool = true) {
        guard let date = cal.date(for:day) else { return }
        contextDay = day
        mini.focusAssistant(date, open:open)
    }

    func batch(_ intent: AssistantIntent, day: String, raw: String) throws -> String {
        let rows = book.on(day)
        guard !rows.isEmpty else { return "这天没有日程。" }
        let a = intent.action
        var edits = [Appointment]()
        for old in rows {
            var item = old
            switch a {
            case "delete": continue
            case "complete","reopen": item.done = a == "complete"
            case "move":
                guard let shift = intent.shift, shift != 0, (-1440...1440).contains(shift),
                      let m = old.minutes, let date = cal.date(for:day) else { return "请指定推迟或提前的分钟数，全天日程请单独调整。" }
                item.day = cal.day(cal.addingDays(Int(floor(Double(m+shift)/1440)),to:date))
                item.minutes = (m+shift+1440)%1440
                item.endMinutes = old.endMinutes.map { ($0+shift+1440)%1440 }
            default: return "请逐条说明。"
            }
            edits.append(item)
        }
        let result = edits
        let action = a == "delete" ? "删除" : a == "move" ? "调整时间（\(intent.shift ?? 0) 分钟）" : a == "complete" ? "标为完成" : "恢复未完成"
        pending = { [unowned self] in
            guard self.book.on(day) == rows else { throw ScheduleError.changed }
            try self.book.replaceGroup(rows,with:result)
            self.last = result
            self.undo = { [unowned self] in
                try self.book.replaceGroup(result,with:rows)
                self.last = rows
                return "已恢复 \(rows.count) 条日程。"
            }
            return "已\(action) \(rows.count) 条日程。"
        }
        return "确认将 \(day) 全部 \(rows.count) 条日程\(action)？\n" + rows.map(describe).joined(separator:"\n")
    }

    func execute(_ intent: AssistantIntent, raw: String) throws -> String {
        let a = intent.action
        let base = contextDay.flatMap(cal.date) ?? mini.selected
        let value = LocalCapture.parse(raw,base:base)
        var day = intent.day ?? cal.day(value.date)
        guard let date = cal.date(for:day), cal.day(date) == day, (1900...2200).contains(cal.calendar.component(.year,from:date)) else { return "请再说一次具体日期。" }
        let title = (intent.title ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
        let m = intent.time.flatMap(QuickAddRootView.parseMinutes)
        if intent.time != nil && m == nil { return "请核对时间。" }
        let prompt = "请再说清楚日期、事项或金额。没有修改记录。"
        if ["不要","别删","不用","假如","如果","能不能","是否"].contains(where:raw.contains) && !["list","totals"].contains(a) { return prompt }
        if ["complete","reopen","move","delete"].contains(a) {
            guard !raw.contains("？"), !raw.contains("吗"), !raw.contains("怎么") else { return prompt }
            if ["全部","所有","都"].contains(where:raw.contains) {
                guard title.isEmpty || ["日程","安排","全部","所有"].contains(title) || raw.contains("全部日程") || raw.contains("所有日程") else { return "请逐条说明要操作的日程。" }
                return try batch(intent,day:day,raw:raw)
            }
        }
        switch a {
        case "expand","collapse","today","show","nextMonth","prevMonth","list":
            if a == "today" { day = cal.day(Date()) }
            if a == "expand" || a == "collapse" { day = cal.day(mini.selected) }
            if a == "nextMonth" || a == "prevMonth" {
                day = cal.day(cal.calendar.date(byAdding:.month,value:a == "nextMonth" ? 1 : -1,to:mini.selected)!)
            }
            focus(day,open:a != "collapse")
            if a == "collapse" { return "已收起月历。" }
            last = book.on(day).filter { !raw.contains("还有") || !$0.done }
            return day + (last.isEmpty ? " 没有安排。" : "\n" + last.enumerated().map { "\($0.offset+1). " + describe($0.element) }.joined(separator:"\n"))
        case "totals":
            let month = intent.period == "month"
            let key = month ? String(day.prefix(7)) : day
            let entries = ledger.entries.filter { $0.day.hasPrefix(key) && (intent.category == nil || $0.category == intent.category) }
            let totals = Totals(entries)
            return key + " " + (intent.category ?? "") + "支出 " + money(totals.expense) + "，收入 " + money(totals.income) + "。"
        case "income","expense":
            guard !raw.contains("多少"), !value.uncertain, let amount = intent.amount ?? (value.amount.isEmpty ? nil : value.amount),
                  let cents = try? parseAmount(amount), cents > 0 else { return prompt }
            let dir: Direction = a == "income" ? .income : .expense
            let category = intent.category ?? (value.category.isEmpty ? "其他" : value.category)
            let entry = Entry(day:day,direction:dir,cents:cents,category:category,note:raw)
            let label = day + " " + category + dir.rawValue + " " + money(cents)
            let write = { [unowned self] () throws -> String in
                try self.ledger.upsert(entry)
                self.undo = { [unowned self] in
                    guard self.ledger.entries.contains(entry) else { throw ScheduleError.changed }
                    try self.ledger.remove(entry); return "已撤销记账。"
                }
                return "已记录 " + label
            }
            if day != cal.day(value.date) || value.direction != dir || (try? parseAmount(value.amount)) != cents || ledger.entries.contains(where:{$0 == entry || ($0.day == day && $0.cents == cents && $0.note == raw)}) {
                pending = write; return "请确认记账：\(label)"
            }
            return try write()
        case "create":
            guard !title.isEmpty, title.count <= 200, !value.uncertain else { return prompt }
            let duration = intent.duration ?? 0
            guard (0..<1440).contains(duration) else { return prompt }
            let end = duration > 0 ? m.map { ($0 + duration) % 1440 } : nil
            let item = Appointment(day:day,title:title,minutes:m,endMinutes:end)
            return try plan(nil,item,confirm:!raw.contains(title) || m == nil || m != value.minutes || day != cal.day(value.date))
        case "complete","reopen","delete","move":
            var choices = last
            let ordinal = intent.ordinal ?? Self.number(raw)
            if let ordinal, ordinal > 0 {
                guard choices.indices.contains(ordinal-1) else { return prompt }
                choices = [choices[ordinal-1]]
            } else if !title.isEmpty && !["那个","刚才","刚才那个","它","这个"].contains(title) {
                let source = a == "move" ? (contextDay ?? cal.day(mini.selected)) : day
                choices = book.on(source).filter { $0.title.localizedCaseInsensitiveContains(title) }
                if choices.isEmpty && a == "move" { choices = last.filter { $0.title.contains(title) } }
            }
            if let detail = intent.detail, ["am","pm"].contains(detail) {
                choices = choices.filter { item in item.minutes.map { ($0 >= 720) == (detail == "pm") } ?? false }
            }
            guard !choices.isEmpty else { return "没找到对应日程，请说出日期和名称。" }
            if choices.count > 1 {
                last = choices; clarify = intent
                return "要操作第几个？\n" + choices.enumerated().map { "\($0.offset+1). " + describe($0.element) }.joined(separator:"\n")
            }
            let old = choices[0]
            guard book.items.contains(old) else { throw ScheduleError.changed }
            if a == "delete" {
                pending = { [unowned self] in
                    guard self.book.items.contains(old) else { throw ScheduleError.changed }
                    try self.book.remove(old)
                    self.undo = { [unowned self] in
                        guard !self.book.items.contains(where:{$0.id == old.id}) else { throw ScheduleError.changed }
                        try self.book.upsert(old); return "已恢复 " + old.title
                    }
                    self.last = []
                    return "已删除 " + old.title
                }
                return "确认删除 \(old.day) \(describe(old))？"
            }
            var item = old
            if a == "move" {
                if let shift = intent.shift, (-10080...10080).contains(shift), let start = old.minutes, let d = cal.date(for:old.day) {
                    let total = start + shift
                    item.day = cal.day(cal.addingDays(Int(floor(Double(total)/1440)),to:d))
                    item.minutes = (total % 1440 + 1440) % 1440
                } else {
                    if intent.day != nil { item.day = day }
                    if var time = m {
                        if raw.contains("下午那个") && time < 720 { time += 720 }
                        item.minutes = time
                    }
                }
                if let start = old.minutes, let end = old.endMinutes, let next = item.minutes {
                    item.endMinutes = (end - start + next + 1440) % 1440
                }
            } else { item.done = a == "complete" }
            guard item != old else { return "这条日程没有变化。" }
            let targeted = (!title.isEmpty && raw.contains(title)) || (ordinal != nil && (Self.number(raw) == ordinal || ordinal == 0)) ||
                (intent.detail == "pm" && raw.contains("下午")) || (intent.detail == "am" && raw.contains("上午"))
            let explicitChange = a == "move" ? ["改","推","移","延","提前","往后","挪"].contains(where:raw.contains) : ["完成","打卡","勾","恢复"].contains(where:raw.contains)
            let shiftedUnexpectedly = a == "move" && item.day != old.day && intent.shift == nil && item.day != cal.day(value.date)
            return try plan(old,item,confirm:!targeted || !explicitChange || shiftedUnexpectedly)
        default: return prompt
        }
    }

    func plan(_ old: Appointment?, _ item: Appointment, confirm: Bool) throws -> String {
        let conflict = book.items.first { other in
            guard item.id != other.id, !other.done, let a = item.minutes, let b = other.minutes else { return false }
            guard let base = cal.date(for:item.day), let otherDate = cal.date(for:other.day),
                  let offset = cal.calendar.dateComponents([.day],from:base,to:otherDate).day, (-1...1).contains(offset) else { return false }
            let end = (item.endMinutes ?? a+1) + (item.endsNextDay ? 1440 : 0)
            let secondEnd = (other.endMinutes ?? b+1) + (other.endsNextDay ? 1440 : 0)
            return a < secondEnd + offset*1440 && b + offset*1440 < end
        }
        let label = item.day + " " + describe(item)
        let write = { [unowned self] () throws -> String in
            if let old { try self.book.replace(old,with:item) } else { try self.book.upsert(item) }
            self.last = [item]; self.focus(item.day)
            self.undo = { [unowned self] in
                guard self.book.items.contains(item) else { throw ScheduleError.changed }
                if let old { try self.book.replace(item,with:old); self.last = [old]; self.focus(old.day) }
                else { try self.book.remove(item); self.last = [] }
                return "已撤销对“\(item.title)”的操作。"
            }
            return (old == nil ? "已添加 " : "已更新 ") + label
        }
        if confirm || (conflict != nil && old?.done != true && !item.done) {
            pending = write
            return (conflict.map { "与“\($0.title)”时间重叠。" } ?? "") + "请确认：" + label
        }
        return try write()
    }
}

final class AssistantPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func resignKey() {
        super.resignKey()
        if !isKeyWindow { RisingAssistant.shared.pause() }
    }
}

final class RisingAssistant: NSObject, ObservableObject {
    static let shared = RisingAssistant()
    let voice = MiniVoice()
    private let synth = AVSpeechSynthesizer()
    private var panel: AssistantPanel?
    private var actions: AssistantActions?
    private var job: Task<Void,Never>?
    private var timer: DispatchWorkItem?
    private var generation = UUID()
    private var turn = 0
    private var submittedByVoice = false
    private var lastTurn = Date.distantPast
    @Published var reply = ""
    @Published var input = ""
    @Published var working = false
    @Published var speaking = false
    @Published var confirm = false
    @Published var reversible = false
    @Published var listeningAgain = false
    var visible: Bool { panel?.isVisible == true }
    var active: Bool { voice.busy || working || speaking || listeningAgain }
    var testWindow: NSWindow? { panel }
    private var simulated = false
    var modelFixture: String?
    func configure(book: ScheduleBook, ledger: Ledger, mini: MiniController, test: Bool = false) {
        actions = AssistantActions(book,ledger,mini)
        OrbConversation.shared.configure(book: book, ledger: ledger, mini: mini, test: test)
        simulated = test
        voice.simulated = test
        voice.assistant = true
        voice.commit = { [weak self] text in
            guard let self else { return }
            if !self.voice.allowModel || self.pausing || !self.input.isEmpty {
                self.input += (self.input.isEmpty ? "" : " ") + text
            } else { self.send(text,voiceInput:true) }
        }
        voice.progress = { [weak self] in self?.silence() }
        voice.interrupted = { [weak self] in self?.pausing = true }
    }

    func present(listen: Bool = true) {
        guard actions != nil else { return }
        if visible && active { control(); return }
        OrbConversation.shared.close()
        if Date().timeIntervalSince(lastTurn) > 120 { resetContext() }
        if panel == nil {
            let p = AssistantPanel(contentRect: NSRect(x:0,y:0,width:336,height:116),
                styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            p.backgroundColor = .clear; p.isOpaque = false; p.level = .floating
            p.hidesOnDeactivate = false; p.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary]
            p.isMovableByWindowBackground = true
            p.contentView = MiniHostingView(rootView: AssistantCard(agent:self,voice:voice))
            panel = p; voice.panel = p
        }
        guard let p = panel else { return }
        if !visible {
            let orb = VoiceOrb.shared.window
            let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
            if let frame = screen?.visibleFrame {
                let anchor = orb?.isVisible == true && orb?.screen == screen ? orb?.frame : nil
                let x = min(frame.maxX - 348,max(frame.minX + 8,(anchor?.maxX ?? frame.maxX - 12) - 336))
                let y = min(frame.maxY - 124,max(frame.minY + 12,(anchor?.midY ?? frame.midY) - 58))
                p.setFrame(NSRect(x:x,y:y,width:336,height:116),display:false)
            }
            if !simulated { VoiceOrb.shared.window?.orderOut(nil) }
            p.makeKeyAndOrderFront(nil)
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && !simulated {
                let target = p.frame
                p.alphaValue = 0
                p.setFrame(NSRect(x:target.maxX-48,y:target.midY-24,width:48,height:48),display:false)
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.19
                    p.animator().setFrame(target,display:true)
                    p.animator().alphaValue = 1
                }
            }
        } else { p.makeKeyAndOrderFront(nil) }
        turn = 0
        if listen && input.isEmpty { start() }
        else { resize() }
    }

    private func resetContext() {
        actions?.last = []; actions?.contextDay = nil; actions?.undo = nil
        actions?.pending = nil; actions?.clarify = nil
        confirm = false; reversible = false; reply = ""
    }

    private func resize() {
        guard let p = panel, let screen = p.screen?.visibleFrame else { return }
        var rect = p.frame
        let h: CGFloat = reply.isEmpty ? 116 : 208
        rect.origin.y = min(screen.maxY-h,max(screen.minY,rect.midY-h/2))
        rect.size = CGSize(width:336,height:h)
        rect.origin.x = max(screen.minX,min(rect.origin.x, screen.maxX-336))
        p.setFrame(rect,display:true,animate:false)
    }

    func control() {
        if voice.busy { voice.stop() }
        else if working || speaking || listeningAgain { pause() }
        else { turn = 0; start() }
    }

    private var pausing = false
    func pause() {
        pausing = true
        generation = UUID()
        timer?.cancel(); job?.cancel(); job = nil
        if voice.busy { voice.finish() }
        synth.stopSpeaking(at:.immediate)
        speaking = false; working = false; listeningAgain = false
        pausing = false
    }

    func close() {
        pause()
        actions?.pending = nil
        actions?.clarify = nil
        confirm = false
        reply = ""
        actions?.mini.endAssistantFocus()
        panel?.orderOut(nil)
        if !simulated { VoiceOrb.shared.display(nil) }
    }

    private func later(_ seconds: Double, _ body: @escaping () -> Void) {
        timer?.cancel()
        let id = generation
        let task = DispatchWorkItem { [weak self] in
            guard self?.generation == id else { return }
            body()
        }
        timer = task
        DispatchQueue.main.asyncAfter(deadline:.now()+seconds, execute:task)
    }

    private func start() {
        guard visible, !working, !voice.busy else { return }
        pausing = false
        timer?.cancel()
        voice.toggle()
        if !simulated {
            later(10) { [weak self] in
                guard let self, self.voice.phase == .listening, self.voice.partial.isEmpty else { return }
                self.close()
            }
        }
    }
    private func silence() {
        guard !simulated else { return }
        later(1.8) { [weak self] in self?.voice.stop() }
    }

    func send(_ raw: String, voiceInput: Bool = false) {
        guard !working, !voice.busy, let actions else { return }
        let text = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        pause()
        if Date().timeIntervalSince(lastTurn) > 120 { resetContext() }
        lastTurn = Date()
        input = ""; voice.message = ""; submittedByVoice = voiceInput
        if ["结束","再见","停止聆听","退出助手","不用了"].contains(text.trimmingCharacters(in:.punctuationCharacters)) {
            actions.pending = nil; close(); return
        }
        do {
            if let result = try actions.immediate(text) { respond(result); return }
        } catch { respond(error.localizedDescription); return }
        working = true
        let id = generation
        let local = actions.local(text)
        if local?.action == "clarify" { respond("没有执行操作，请重新说明。"); return }
        let context = actions.contextDay ?? actions.cal.day(actions.mini.selected)
        let prompt = "今天 \(actions.cal.day(Date()))，上下文日期 \(context)，上轮有 \(actions.last.count) 条日程。用户说：" + text
        job = Task { @MainActor [weak self] in
            guard let self, self.generation == id else { return }
            var intent = local
            if self.simulated, let fixture = self.modelFixture {
                intent = try? AssistantIntent.decode(fixture)
                self.modelFixture = nil
            }
            let simple = ["expand","collapse","today","nextMonth","prevMonth","totals"]
            if !self.simulated && !simple.contains(local?.action ?? "") &&
                UserDefaults.standard.object(forKey:"rising.assistant.model") as? Bool != false,
                let connection = try? ProfileStore().connection() {
                do {
                    let raw = try await ModelClient().complete(connection,instructions:AssistantIntent.instructions,input:prompt)
                    let parsed = try AssistantIntent.decode(raw)
                    let writes = ["create","move","complete","reopen","delete","expense","income"]
                    if let local, !writes.contains(local.action), writes.contains(parsed.action) {
                        intent = local
                    } else if let local, writes.contains(parsed.action) && writes.contains(local.action) && parsed.action != local.action {
                        intent = AssistantIntent(action:"clarify")
                    } else { intent = parsed }
                } catch { intent = local }
            }
            guard !Task.isCancelled, self.generation == id else { return }
            do {
                guard let intent else { self.respond("没听明白。可以说“明天有什么安排”或“展开日历”。"); return }
                self.respond(try actions.execute(intent,raw:text))
            } catch { self.respond(error.localizedDescription) }
        }
        later(16) { [weak self] in
            guard let self, self.working else { return }
            self.pause(); self.respond("模型响应超时，未操作。请重试。")
        }
    }

    private func respond(_ text: String) {
        timer?.cancel()
        if visible { panel?.orderFrontRegardless() }
        working = false; reply = text
        confirm = actions?.pending != nil
        reversible = actions?.undo != nil
        resize()
        guard !simulated else { return }
        let mode = UserDefaults.standard.object(forKey:"rising.assistant.speech") as? Int ?? 1
        if mode != 0, let speaker = AVSpeechSynthesisVoice(language:"zh-CN") {
            let short = text.count > 55 ? (confirm ? "需要确认，请查看操作内容。" : String(text.prefix(48)) + "，详情请看卡片。") : text
            let phrase = AVSpeechUtterance(string:mode == 1 ? short : text)
            phrase.voice = speaker
            speaking = true
            synth.speak(phrase)
        }
        waitForSpeech()
    }

    private func waitForSpeech() {
        later(0.35) { [weak self] in
            guard let self, self.visible else { return }
            if self.synth.isSpeaking { self.waitForSpeech(); return }
            self.speaking = false; self.turn += 1
            if self.submittedByVoice && self.turn < 5 && self.panel?.isKeyWindow == true &&
                UserDefaults.standard.object(forKey:"rising.assistant.follow") as? Bool != false {
                self.listeningAgain = true
                self.later(0.45) { [weak self] in
                    guard let self, self.listeningAgain else { return }
                    self.listeningAgain = false
                    if self.input.isEmpty && self.panel?.isKeyWindow == true { self.start() }
                }
            } else {
                self.later(12) { [weak self] in
                    if self?.input.isEmpty == true && self?.confirm == false { self?.close() }
                }
            }
        }
    }
}

struct AssistantCard: View {
    @ObservedObject var agent: RisingAssistant
    @ObservedObject var voice: MiniVoice
    @Environment(\.accessibilityReduceMotion) var reduced
    var body: some View {
        VStack(spacing:8) {
            HStack(spacing:10) {
                Button { agent.control() } label: {
                    Image(systemName: agent.active ? "stop.fill" : "mic.fill")
                        .font(.system(size:15,weight:.medium)).foregroundStyle(voice.busy ? Color.red : Color.blue)
                        .frame(width:34,height:34).background(Color.blue.opacity(0.08),in:Circle())
                }.buttonStyle(.plain).accessibilityLabel(agent.active ? "停止":"开始对话")
                VStack(alignment:.leading,spacing:3) {
                    HStack(spacing:5) {
                        if voice.busy {
                            Image(systemName:"waveform").foregroundStyle(.red)
                                .symbolEffect(.variableColor.iterative, isActive:!reduced && voice.phase == .listening)
                        }
                        Text(status).font(.system(size:13,weight:.semibold,design:.rounded))
                        if agent.working { ProgressView().controlSize(.small) }
                    }
                    Text(subtitle).font(.system(size:11)).foregroundStyle(.secondary)
                        .lineLimit(2).truncationMode(.head)
                }.frame(maxWidth:.infinity,alignment:.leading)
                Button { agent.close() } label: { Image(systemName:"xmark.circle.fill").foregroundStyle(.secondary).font(.system(size:17)) }
                    .buttonStyle(.plain).accessibilityLabel("关闭对话")
            }.frame(height:42)
            if !agent.reply.isEmpty {
                ScrollView {
                    Text(agent.reply).font(.system(size:13)).textSelection(.enabled)
                        .frame(maxWidth:.infinity,alignment:.leading)
                }.frame(height:58)
                HStack {
                    if agent.confirm {
                        Button("取消") { agent.pause(); agent.send("取消") }
                        Button("确认") { agent.pause(); agent.send("确认") }.foregroundStyle(.blue)
                    } else if agent.reversible {
                        Button("撤销") { agent.pause(); agent.send("撤销") }
                    }
                    Spacer()
                    Text("说“结束”或按 Esc").foregroundStyle(.secondary).font(.caption)
                }.frame(height:18)
            }
            HStack {
                TextField("问日程、记一笔，或控制日历", text:$agent.input)
                    .textFieldStyle(.plain).onSubmit { agent.send(agent.input) }
                Button { agent.send(agent.input) } label: { Image(systemName:"arrow.up.circle.fill").font(.system(size:18)) }
                    .buttonStyle(.plain).disabled(voice.busy || agent.working || agent.input.isEmpty).accessibilityLabel("发送")
            }.padding(.horizontal,10).frame(height:30).background(Color.black.opacity(0.045),in:Capsule())
        }
        .padding(.horizontal,16).frame(maxWidth:.infinity,maxHeight:.infinity)
        .background(Color.white,in:RoundedRectangle(cornerRadius:26,style:.continuous))
        .overlay { RoundedRectangle(cornerRadius:26,style:.continuous).strokeBorder(Color.black.opacity(0.12)) }
        .environment(\.colorScheme,.light)
        .animation(reduced ? nil : .easeOut(duration:0.16),value:status)
    }
    var status: String {
        if voice.busy { return voice.phase == .listening ? "正在聆听" : voice.phase.rawValue }
        if agent.working { return "正在理解…" }
        if agent.speaking { return "正在回答" }
        if agent.listeningAgain { return "可以继续说" }
        return agent.confirm ? "等待确认" : "Rising"
    }
    var subtitle: String {
        if !voice.message.isEmpty { return voice.message }
        if voice.busy { return voice.partial.isEmpty ? "停顿后执行 · 说“结束”退出" : voice.partial }
        return "日程 · 收支 · 日历控制"
    }
}
