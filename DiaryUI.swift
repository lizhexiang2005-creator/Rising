import SwiftUI
import AppKit

// MARK: - 日记页
// 设计语言：一页素纸。文楷承载日期与正文，去掉所有标签与按钮文字，
// 只留图标与时间轴；与日程共用同一天，写日记时能看见当日安排。
struct DiaryPage: View {
    @ObservedObject var book: DiaryBook
    let calendar: BookCalendar
    let today: Date
    let schedule: ScheduleBook
    @ObservedObject var verseStore: DailyVerseStore

    // 由外部（日程面板的羽毛笔）请求写某一天的日记
    @Binding var composeDay: String?

    @State private var draft: DiaryEntry?
    @State private var errorMessage: String?

    private var entries: [DiaryEntry] { book.sorted }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            // 页头：文楷标题 + 图标式新建，去掉说明文字
            HStack(alignment: .firstTextBaseline) {
                Text(WorkspaceTab.diary.rawValue)
                    .font(VerseFont.regular(26))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button { startNew(calendar.day(today)) } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(accent, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("写日记")
                .help("写日记")
            }

            if entries.isEmpty {
                emptyState
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: DS.Space.s) {
                        ForEach(entries) { entry in
                            diaryCard(entry)
                        }
                    }
                    .padding(.trailing, 1)
                    .padding(.bottom, 4)
                }
            }
        }
        // 外部请求（日程点羽毛笔）→ 打开那天的日记。
        // onAppear 处理"切页时视图刚创建、composeDay 已有值"的情况；
        // onChange 处理"已经在本页、之后才有请求"的情况。
        .onAppear {
            if let day = composeDay {
                startNew(day)
                composeDay = nil
            }
        }
        .onChange(of: composeDay) { _, day in
            guard let day else { return }
            startNew(day)
            composeDay = nil
        }
        .sheet(item: $draft) { item in
            DiaryEditor(entry: item, calendar: calendar, book: book, schedule: schedule,
                        verse: verseStore.verse) { _ in
                draft = nil
            }
            .frame(width: 480, height: 540)
        }
        .alert("提示", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "book.closed")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(accent)
                .frame(width: 60, height: 60)
                .background(accent.opacity(0.08), in: Circle())
            Text("纸页尚空")
                .font(VerseFont.regular(19))
            Text("写下第一行，日子便有了回响。")
                .font(VerseFont.light(12))
                .foregroundStyle(muted)
            Button { startNew(calendar.day(today)) } label: {
                Image(systemName: "plus")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(accent)
                    .frame(width: 28, height: 28)
                    .background(accent.opacity(0.10), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("写日记")
            .help("写日记")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .bentoCard()
    }

    private func startNew(_ day: String) {
        // 已有当天日记则直接编辑，否则新建
        if let existing = book.on(day).first {
            draft = existing
        } else {
            draft = DiaryEntry(day: day)
        }
    }

    private func diaryCard(_ entry: DiaryEntry) -> some View {
        HStack(alignment: .top, spacing: DS.Space.m) {
            VStack(spacing: 2) {
                Text(calendar.label(calendar.date(for: entry.day) ?? today, "d"))
                    .font(VerseFont.regular(21))
                    .foregroundStyle(accent)
                Text(calendar.label(calendar.date(for: entry.day) ?? today, "MMM"))
                    .font(.system(size: 9, design: .rounded))
                    .foregroundStyle(muted)
            }
            .frame(width: 30)

            Rectangle()
                .fill(DS.separator.opacity(0.5))
                .frame(width: 1)
                .frame(maxHeight: .infinity)

            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text(entry.displayTitle)
                        .font(VerseFont.regular(17))
                        .foregroundStyle(ink)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if !entry.mood.isEmpty {
                        Text(entry.mood)
                            .font(VerseFont.light(10))
                            .foregroundStyle(muted)
                    }
                }
                if !entry.excerpt.isEmpty {
                    Text(entry.excerpt)
                        .font(.system(size: 12, design: .rounded))
                        .foregroundStyle(muted)
                        .lineLimit(2)
                        .lineSpacing(3)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 72, alignment: .center)
            .contentShape(Rectangle())
            .onTapGesture { draft = entry }
        }
        // 灰底占比加大：上下留白更宽，让磨砂卡片更饱满
        .padding(.vertical, 6)
        .padding(DS.Space.m)
        .bentoCard()
        .contextMenu {
            Button { draft = entry } label: { Label("编辑", systemImage: "pencil") }
            Button(role: .destructive) {
                do { try book.remove(entry) }
                catch { errorMessage = error.localizedDescription }
            } label: { Label("删除", systemImage: "trash") }
        }
    }
}

// MARK: - 日记编辑器：一页素纸
// 没有标签、没有按钮文字、没有系统原生日期控件。
// 关闭三重保障：右上 ✕ / Esc / 点击纸外空白。
struct DiaryEditor: View {
    let entry: DiaryEntry
    let calendar: BookCalendar
    @ObservedObject var book: DiaryBook
    let schedule: ScheduleBook
    let verse: DailyVerse
    let done: (Bool) -> Void

    @State private var title: String
    @State private var bodyText: String
    @State private var mood: String
    @State private var day: Date
    @State private var showDatePicker = false
    @State private var showDeleteConfirm = false
    @State private var deleteError: String?
    @Environment(\.dismiss) private var dismiss

    init(entry: DiaryEntry, calendar: BookCalendar, book: DiaryBook,
         schedule: ScheduleBook, verse: DailyVerse, done: @escaping (Bool) -> Void) {
        self.entry = entry
        self.calendar = calendar
        self.book = book
        self.schedule = schedule
        self.verse = verse
        self.done = done
        _title = State(initialValue: entry.title)
        _bodyText = State(initialValue: entry.body)
        _mood = State(initialValue: entry.mood)
        _day = State(initialValue: calendar.date(for: entry.day) ?? Date())
    }

    private var canSave: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
        !bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // 档案引文风格：冷灰纸（浅色皮肤）/ 深灰纸（暗夜皮肤），随主题切换
    private var paperColor: Color {
        ThemeStore.shared.palette.isDark
            ? Color(red: 0.13, green: 0.13, blue: 0.14)
            : Color(red: 0.957, green: 0.949, blue: 0.929)
    }
    private var quoteRuleColor: Color {
        ThemeStore.shared.palette.isDark
            ? Color(red: 0.47, green: 0.43, blue: 0.34)
            : Color(red: 0.72, green: 0.66, blue: 0.55)
    }
    // 诗句在逗号处断行，形成引文块的两行节奏
    private var quoteText: String {
        verse.text.contains("，")
            ? verse.text.replacingOccurrences(of: "，", with: "，\n")
            : verse.text
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            // 纸外空白：点击即关闭
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { close() }

            // 纸页
            VStack(alignment: .leading, spacing: DS.Space.l) {
                // 页首：档案式日期标签（英文月日 + 中文星期），点按换日期
                HStack(alignment: .firstTextBaseline) {
                    Button { showDatePicker.toggle() } label: {
                        Text(calendar.label(day, "MMM d", locale: "en_US").uppercased() + " · " + calendar.label(day, "EEEE"))
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                            .foregroundStyle(muted)
                            .kerning(1)
                    }
                    .buttonStyle(.plain)
                    .popover(isPresented: $showDatePicker, arrowEdge: .bottom) {
                        FullDatePicker(month: $day, calendar: calendar) { picked in
                            day = picked
                            showDatePicker = false
                        }
                        .frame(width: 300, height: 340)
                    }
                    Spacer()
                }

                // 标题：文楷大字，淡色占位
                TextField("无题", text: $title)
                    .font(VerseFont.regular(24))
                    .textFieldStyle(.plain)
                    .foregroundStyle(ink)

                Rectangle().fill(quoteRuleColor.opacity(0.55)).frame(height: 0.5)

                // 正文：文楷，宽松行距，像写在纸上
                TextEditor(text: $bodyText)
                    .font(VerseFont.light(15))
                    .foregroundStyle(ink)
                    .lineSpacing(6)
                    .scrollContentBackground(.hidden)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .overlay(alignment: .topLeading) {
                        if bodyText.isEmpty {
                            Text("此刻的心情，记下来……")
                                .font(VerseFont.light(14))
                                .foregroundStyle(muted.opacity(0.6))
                                .padding(.top, 6)
                                .allowsHitTesting(false)
                        }
                    }

                // 每日诗句：档案引文块，左侧一道细竖线，出处另起一行收尾
                if !verse.text.isEmpty {
                    HStack(alignment: .top, spacing: 10) {
                        Rectangle()
                            .fill(quoteRuleColor)
                            .frame(width: 2)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(quoteText)
                                .font(VerseFont.light(13))
                                .foregroundStyle(muted.opacity(0.9))
                                .kerning(0.3)
                                .lineSpacing(4)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityLabel("今日诗句：\(verse.text)")
                            Text(verse.source)
                                .font(VerseFont.light(11))
                                .foregroundStyle(muted.opacity(0.75))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // 按内容自身高度布局：竖线只包住诗句，不被撑长，整块自然落到纸页下部
                    .fixedSize(horizontal: false, vertical: true)
                }

                // 页脚：心情（点一下循环）+ 保存图标，去掉所有文字
                HStack {
                    Button {
                        mood = DiaryMood.next(after: mood)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "leaf")
                                .font(.system(size: 11))
                            if !mood.isEmpty {
                                Text(mood)
                                    .font(VerseFont.light(12))
                            }
                        }
                        .foregroundStyle(mood.isEmpty ? muted.opacity(0.6) : accent)
                    }
                    .buttonStyle(.plain)
                    .help("切换今日心境")

                    // 删除：与心情同排的图标按钮，淡色不抢戏
                    Button { showDeleteConfirm = true } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(muted.opacity(0.7))
                            .frame(width: 26, height: 26)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("删除这篇日记")
                    .accessibilityLabel("删除这篇日记")

                    Spacer()

                    Button { save() } label: {
                        Image(systemName: "checkmark")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(canSave ? .white : muted.opacity(0.5))
                            .frame(width: 30, height: 30)
                            .background(canSave ? AnyShapeStyle(accent) : AnyShapeStyle(DS.tintSoft), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSave)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityLabel("保存日记")
                    .help("保存")
                }
            }
            .padding(DS.Space.xl)
            .frame(width: 480, height: 540)
            .background(paperColor, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(quoteRuleColor.opacity(0.45), lineWidth: 1)
            }
            .shadow(color: DS.cardShadow, radius: 24, y: 10)

            // 右上关闭图标
            Button { close() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(muted)
                    .frame(width: 24, height: 24)
                    .background(muted.opacity(0.10), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .padding([.top, .trailing], 14)
            .keyboardShortcut(.escape, modifiers: [])
            .accessibilityLabel("关闭")
            .help("关闭")
        }
        // 底层铺纸色，填掉圆角纸页与方形 sheet 之间的四个白角
        .background(paperColor)
        .overlay {
            if showDeleteConfirm {
                ConfirmCard(title: "删除这篇日记？",
                            message: "删除后无法恢复。",
                            confirmLabel: "删除",
                            onConfirm: { deleteEntry() },
                            onCancel: { showDeleteConfirm = false })
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.86), value: showDeleteConfirm)
        .alert("删除失败", isPresented: Binding(
            get: { deleteError != nil },
            set: { if !$0 { deleteError = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(deleteError ?? "")
        }
    }

    // 删除当前日记（含本地图片目录），失败则提示并留在编辑器
    private func deleteEntry() {
        do {
            try book.remove(entry)
            showDeleteConfirm = false
            done(false)
            dismiss()
        } catch {
            showDeleteConfirm = false
            deleteError = error.localizedDescription
        }
    }

    private func close() {
        done(false)
        dismiss()
    }

    private func save() {
        guard canSave else { return }
        var updated = entry
        updated.title = String(title.filter { !$0.isControlCharacter }).trimmingCharacters(in: .whitespacesAndNewlines)
        updated.body = String(bodyText.filter { !$0.isControlCharacter }).trimmingCharacters(in: .whitespacesAndNewlines)
        updated.mood = mood
        updated.day = calendar.day(day)
        updated.updatedAt = Date()
        do {
            try book.upsert(updated)
            done(true)
            dismiss()
        } catch {
            // 保存失败保持编辑器打开
        }
    }
}
