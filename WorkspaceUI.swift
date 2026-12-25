import Charts
import SwiftUI

struct WorkspaceNavigation: View {
    @Binding var selection: WorkspaceTab

    var body: some View {
        HStack(spacing: DS.Space.xs) {
            ForEach(WorkspaceTab.allCases) { tab in
                Button { withAnimation(.easeInOut(duration: DS.Motion.quick)) { selection = tab } } label: {
                    Image(systemName: tab.icon)
                        .font(.system(size: 17, weight: selection == tab ? .semibold : .medium))
                        .foregroundStyle(selection == tab ? .white : muted)
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .background(
                            selection == tab ? accent : Color.clear,
                            in: RoundedRectangle(cornerRadius: DS.Radius.control)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(tab.rawValue)                       // 悬停仍能看到名字
                .accessibilityLabel(tab.rawValue)         // 读屏保留语义
                .accessibilityAddTraits(selection == tab ? .isSelected : [])
            }
        }
        .padding(.top, DS.Space.s)
        .overlay(alignment: .top) { Rectangle().fill(line).frame(height: 1) }
    }
}

private struct SectionTitle: View {
    let title: String

    var body: some View {
        Text(title)
            .font(DS.FontRole.hero)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct BlockTitle: View {
    let title: String

    var body: some View {
        Text(title)
            .font(DS.FontRole.section)
            .accessibilityAddTraits(.isHeader)
    }
}

private extension View {
    func workspaceCard() -> some View {
        self
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .bentoCard()
    }
}

// 区间选择器：与日历页右栏 tab 同款的蓝色胶囊组，替换系统 segmented——
// 全 App 最后一个系统控件残留，保证四页控件语言一致。
private struct PeriodPicker: View {
    @Binding var selection: SpendingPeriod
    @State private var hovering: SpendingPeriod?

    var body: some View {
        HStack(spacing: 2) {
            ForEach(SpendingPeriod.allCases) { period in
                Button {
                    withAnimation(.easeInOut(duration: DS.Motion.quick)) { selection = period }
                } label: {
                    Text(period.label)
                        .font(.system(size: 12, weight: selection == period ? .semibold : .medium, design: .rounded))
                        .foregroundStyle(selection == period ? .white : muted)
                        .padding(.horizontal, 15)
                        .frame(height: 28)
                        .background(
                            selection == period ? AnyShapeStyle(accent)
                                : (hovering == period ? AnyShapeStyle(DS.tintSoft) : AnyShapeStyle(Color.clear)),
                            in: Capsule()
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering = $0 ? period : nil }
                .accessibilityAddTraits(selection == period ? .isSelected : [])
            }
        }
        .padding(3)
        .background(DS.surface.opacity(0.72), in: Capsule())
        .overlay(Capsule().strokeBorder(line, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("统计区间")
    }
}

struct StatisticsPage: View {
    let entries: [Entry]
    let today: Date
    @ObservedObject var profile: ProfileStore
    @ObservedObject var tasks: WorkspaceTasks

    var body: some View {
        let report = SpendingReport(entries: entries, period: tasks.period, today: today)
        VStack(alignment: .leading, spacing: DS.Space.m) {
            HStack {
                SectionTitle(title: WorkspaceTab.statistics.rawValue)
                Spacer()
                PeriodPicker(selection: $tasks.period)
            }
            ScrollView {
                VStack(spacing: DS.bentoGap) {
                    summary(report)
                    HStack(alignment: .top, spacing: DS.bentoGap) {
                        trend(report).frame(maxWidth: .infinity)
                        categories(report).frame(width: 300)
                    }
                    analysis(report)
                }
                .padding(.trailing, 1)
                .padding(.bottom, 4)
            }
        }
    }

    @ViewBuilder
    private func summary(_ report: SpendingReport) -> some View {
        // Hero 带：一张卡讲完"钱"的故事——左侧累计结余大数字，
        // 右侧三个区间指标以细线分隔，替代四张卡各自为政的碎片布局。
        HStack(alignment: .center, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("累计结余")
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(muted)
                Text(money(Totals(entries).balance))
                    .font(.system(size: 38, weight: .bold, design: .rounded))
                    .foregroundStyle(Totals(entries).balance < 0 ? DS.expense : ink)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                Text("全部账目的最终余额")
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)

            HStack(spacing: 0) {
                periodMetric("区间支出", amount: report.spendingCents,
                             tone: DS.expense, detail: "\(report.transactionCount) 笔")
                hairline
                periodMetric("区间收入", amount: report.incomeCents,
                             tone: DS.income, detail: "\(report.start) 至 \(report.end)")
                hairline
                periodMetric("区间结余", amount: report.netCents,
                             tone: report.netCents >= 0 ? DS.income : DS.expense, detail: "区间收入减支出")
            }
            .frame(width: 408)
        }
        .bentoCard(highlighted: true)
    }

    private var hairline: some View {
        Rectangle().fill(DS.separatorSoft).frame(width: 1, height: 56)
    }

    private func periodMetric(_ title: String, amount: Int64, tone: Color, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Circle().fill(tone).frame(width: 6, height: 6)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(muted)
            }
            Text(money(amount))
                .font(.system(size: 20, weight: .semibold, design: .rounded))
                .foregroundStyle(ink)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            Text(detail)
                .font(.system(size: 10, design: .rounded))
                .foregroundStyle(muted)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .accessibilityElement(children: .combine)
    }

    private func trend(_ report: SpendingReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            BlockTitle(title: "每日支出")
            if report.spendingCents == 0 {
                Text("所选区间暂无支出记录")
                    .font(.system(size: 13, design: .rounded)).foregroundStyle(muted)
                    .frame(maxWidth: .infinity, minHeight: 108)
            } else {
                // 日均参考线：一眼看出哪些天超出日常水平
                let dailyAverage = Double(report.spendingCents) / 100 / Double(report.days.count)
                let averageLabel = dailyAverage >= 100
                    ? String(format: "日均 ¥%.0f", dailyAverage)
                    : String(format: "日均 ¥%.2f", dailyAverage)
                Chart {
                    ForEach(report.days) { day in
                        BarMark(x: .value("日期", day.id), y: .value("支出", Double(day.cents) / 100))
                            .foregroundStyle(accent)
                            .cornerRadius(2.5)
                            .accessibilityLabel(day.id)
                            .accessibilityValue(money(day.cents))
                    }
                    RuleMark(y: .value("日均", dailyAverage))
                        .foregroundStyle(DS.separator)
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                        .annotation(position: .top, alignment: .trailing, spacing: 3) {
                            Text(averageLabel)
                                .font(.system(size: 10, weight: .medium, design: .rounded))
                                .foregroundStyle(muted)
                        }
                }
                .chartXAxis(.hidden)
                .frame(height: 128)
                HStack {
                    Text(report.start)
                    Spacer()
                    Text(report.end)
                }
                .font(.system(size: 10, design: .rounded)).foregroundStyle(muted)
            }
        }
        .workspaceCard()
    }

    private func categories(_ report: SpendingReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            BlockTitle(title: "支出类别")
            if report.categories.isEmpty {
                Text("记录一笔支出后，这里会按类别汇总。")
                    .font(.system(size: 12, design: .rounded)).foregroundStyle(muted)
                    .frame(maxWidth: .infinity, minHeight: 64, alignment: .center)
            } else {
                ForEach(report.categories.prefix(6)) { category in
                    let share = Double(category.cents) / Double(max(report.spendingCents, 1))
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 8) {
                            Text(category.name).lineLimit(1)
                            Spacer(minLength: 0)
                            Text("\(Int((share * 100).rounded()))%")
                                .foregroundStyle(muted)
                                .monospacedDigit()
                            Text(money(category.cents))
                                .monospacedDigit()
                        }
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        GeometryReader { geometry in
                            ZStack(alignment: .leading) {
                                Capsule().fill(DS.tintMid.opacity(0.35))
                                Capsule().fill(accent)
                                    .frame(width: max(6, geometry.size.width * share))
                            }
                        }
                        .frame(height: 6)
                        .accessibilityHidden(true)
                    }
                    .accessibilityElement(children: .combine)
                }
                if report.categories.count > 6 {
                    Text("按金额显示前 6 个类别")
                        .font(.system(size: 10, design: .rounded)).foregroundStyle(muted)
                }
            }
        }
        .workspaceCard()
    }

    private func analysis(_ report: SpendingReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                BlockTitle(title: "消费分析")
                Spacer()
                if tasks.analyzing { ProgressView().controlSize(.small) }
                QuickButton(title: tasks.analyzing ? "分析中" : "生成分析", icon: "sparkles", filled: true) {
                    Task { await tasks.analyze(report, settings: profile) }
                }
                .disabled(tasks.analyzing || report.spendingCents == 0)
            }
            Text("生成时会将所选区间的收支汇总和支出类别发送至 \(profile.model.serviceName)。")
                .font(.system(size: 11, design: .rounded)).foregroundStyle(muted)
            if let error = tasks.analysisError {
                Text(error).font(.system(size: 12, design: .rounded)).foregroundStyle(clay)
            }
            if let analyzed = tasks.report, !tasks.analysis.isEmpty {
                if analyzed != report {
                    Text("下方分析基于 \(analyzed.start) 至 \(analyzed.end) 当时的账目。")
                        .font(.system(size: 11, design: .rounded)).foregroundStyle(accent)
                }
                Text(tasks.analysis).font(.system(size: 13, design: .rounded)).lineSpacing(4).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .workspaceCard()
    }
}

struct PlannerPage: View {
    @ObservedObject var profile: ProfileStore
    @ObservedObject var schedule: ScheduleBook
    @ObservedObject var tasks: WorkspaceTasks
    @ObservedObject private var voice: MiniVoice

    init(profile: ProfileStore, schedule: ScheduleBook, tasks: WorkspaceTasks) {
        self.profile = profile
        self.schedule = schedule
        self.tasks = tasks
        self.voice = tasks.planningVoice
    }

    @State private var confirming = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            SectionTitle(title: WorkspaceTab.planner.rawValue)
            HStack(alignment: .top, spacing: 14) {
                requestForm.frame(width: 375)
                proposals
            }
        }
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .overlay {
            if confirming {
                ConfirmCard(title: "将选中的日程加入日历？",
                            message: "已选中 \(tasks.approved.count) 项，写入后可在日历中查看和打卡。",
                            confirmLabel: "加入日历",
                            destructive: false) {
                    tasks.confirm(schedule: schedule)
                    withAnimation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.86)) {
                        confirming = false
                    }
                } onCancel: {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.86)) {
                        confirming = false
                    }
                }
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.86), value: confirming)
        .onDisappear { voice.suspend() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { event in
            if let window = event.object as? NSWindow, window === voice.panel { voice.suspend() }
        }
    }

    private var requestForm: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 13) {
                HStack {
                    BlockTitle(title: "你想怎么安排？")
                    Spacer()
                    if voice.busy {
                        Text(voice.phase == .listening ? "正在听" : voice.phase.rawValue)
                            .font(.caption).foregroundStyle(muted)
                    }
                    Button {
                        if !voice.busy { voice.panel = NSApp.keyWindow }
                        voice.toggle()
                    } label: {
                        Image(systemName: voice.busy ? "stop.fill" : "mic.fill")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(voice.busy ? Color.red : accent)
                            .frame(width: 30, height: 30)
                            .background((voice.busy ? Color.red : accent).opacity(0.10), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(tasks.planning || voice.phase == .ending)
                    .accessibilityLabel(voice.busy ? "停止规划录音" : "语音输入规划需求")
                    .help(voice.busy ? "停止并追加转写" : "语音输入规划需求")
                }
                VStack(alignment: .leading, spacing: 0) {
                TextEditor(text: $tasks.request)
                    .font(.system(size: 13, design: .rounded))
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .frame(height: voice.partial.isEmpty ? 133 : 102)
                    .overlay(alignment: .topLeading) {
                        if tasks.request.isEmpty {
                            Text("例如：下周准备两场面试，给我安排练习和复盘，晚上八点以后留给休息。")
                                .font(.system(size: 12, design: .rounded)).foregroundStyle(muted)
                                .padding(.horizontal, 12).padding(.top, 10)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    .accessibilityLabel("输入计划和要求")
                    if !voice.partial.isEmpty {
                        Text(voice.partial).font(.caption)
                            .foregroundStyle(accent)
                            .lineLimit(1).truncationMode(.head)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12).frame(height: 31)
                    }
                }
                .editorField()
                if !voice.message.isEmpty {
                    HStack {
                        Text(voice.message).font(.caption).foregroundStyle(muted)
                        if voice.needsPrivacySettings {
                            Button("打开设置", action: voice.openPrivacySettings).font(.caption)
                        }
                    }
                }
                HStack(spacing: 9) {
                    editorLabel("从")
                    EditorDateControl(date: $tasks.start)
                    Picker("时长", selection: $tasks.duration) {
                        ForEach([7, 14, 30], id: \.self) { span in Text("\(span) 天").tag(span) }
                    }
                    .labelsHidden()
                    .frame(width: 77)
                }
                Toggle("参考已保存的个人信息", isOn: $tasks.includeProfile)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12, design: .rounded))
                Text("生成时会将你的计划、已占用时段及勾选的个人信息发送至 \(profile.model.serviceName)。")
                    .font(.system(size: 11, design: .rounded)).foregroundStyle(muted)
                HStack {
                    QuickButton(title: tasks.planning ? "生成中" : "生成日程草稿", icon: "sparkles", filled: true) {
                        Task { await tasks.generate(settings: profile, schedule: schedule) }
                    }
                    .disabled(tasks.request.trimmed.isEmpty || tasks.planning || voice.busy)
                    if tasks.planning { ProgressView().controlSize(.small) }
                }
                if let error = tasks.planningError {
                    Text(error).foregroundStyle(clay).font(.system(size: 12, design: .rounded))
                }
            }
            .workspaceCard()
            .padding(.bottom, 4)
        }
    }

    private var proposals: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                BlockTitle(title: "待确认日程")
                Spacer()
                if !tasks.drafts.isEmpty {
                    Button(tasks.approved.count == tasks.drafts.count ? "取消全选" : "全选") {
                        tasks.approved = tasks.approved.count == tasks.drafts.count ? [] : Set(tasks.drafts.map(\.id))
                    }
                    .buttonStyle(.link)
                    .disabled(tasks.planning)
                }
            }
            if let count = tasks.imported {
                Text(count > 0 ? "已加入 \(count) 项日程。" : "所选日程已存在。")
                    .font(.system(size: 12, design: .rounded)).foregroundStyle(incomeGreen)
            }
            if !tasks.drafts.isEmpty {
                Text(tasks.draftRange).font(.system(size: 11, design: .rounded)).foregroundStyle(muted)
            }
            if tasks.ignoredCount > 0 && !tasks.drafts.isEmpty {
                Text("已跳过 \(tasks.ignoredCount) 项重复、超出日期范围或格式有误的安排。")
                    .font(.system(size: 11, design: .rounded)).foregroundStyle(muted)
            }
            if tasks.drafts.isEmpty {
                Text(tasks.planning ? "正在根据你的计划安排时间…" : "生成后可在这里核对时间并勾选要加入日历的安排。")
                    .font(.system(size: 13, design: .rounded)).foregroundStyle(muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(tasks.drafts) { item in
                            draftRow(item)
                            if item.id != tasks.drafts.last?.id { Divider() }
                        }
                    }
                }
                HStack {
                    Text("已选 \(tasks.approved.count) 项")
                        .font(.system(size: 12, design: .rounded)).foregroundStyle(muted)
                    Spacer()
                    QuickButton(title: "加入日历", icon: "calendar.badge.plus", filled: true) { confirming = true }
                        .disabled(tasks.approved.isEmpty || tasks.planning || schedule.loadError != nil)
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .workspaceCard()
    }

    private func draftRow(_ item: Appointment) -> some View {
        let calendar = BookCalendar()
        let clashes = schedule.items.contains { $0.overlaps(item, using: calendar) }
            || tasks.drafts.contains { $0.id != item.id && tasks.approved.contains($0.id) && $0.overlaps(item, using: calendar) }
        let checked = Binding(get: { tasks.approved.contains(item.id) }, set: { value in
            if value { tasks.approved.insert(item.id) } else { tasks.approved.remove(item.id) }
        })
        return HStack(alignment: .top, spacing: 9) {
            Toggle(isOn: checked) { Text(item.title) }
                .labelsHidden()
                .toggleStyle(.checkbox)
                .disabled(tasks.planning)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(item.day).font(.system(size: 11, design: .rounded)).foregroundStyle(muted)
                    if clashes {
                        Text("时间可能冲突").font(.system(size: 10, weight: .semibold, design: .rounded)).foregroundStyle(clay)
                    }
                }
                AppointmentSummary(item: item)
            }
        }
        .padding(.vertical, 8)
    }
}
