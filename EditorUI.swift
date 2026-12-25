import SwiftUI

struct EditorHeading: View {
    let title: String

    var body: some View {
        HStack(alignment: .center, spacing: DS.Space.m) {
            VStack(alignment: .leading, spacing: 7) {
                Rectangle().fill(accent).frame(width: 23, height: 2)
                Text(title)
                    .font(.system(size: 26, weight: .semibold, design: .rounded))
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer()
            RixinIcon(size: 40)
        }
    }
}

struct EditorActions: View {
    let saveTitle: String
    let cancel: () -> Void
    let save: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Rectangle().fill(line).frame(height: 1)
            HStack(spacing: 9) {
                Spacer()
                QuickButton(title: "取消", icon: "xmark", action: cancel)
                    .keyboardShortcut(.cancelAction)
                QuickButton(title: saveTitle, icon: "checkmark", filled: true, action: save)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }
}

struct EditorNotes: View {
    @Binding var note: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            editorLabel("备注")
            TextField("选填", text: $note, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(2...3)
                .font(.system(size: 13, design: .rounded))
                .padding(8)
                .editorField()
                .accessibilityLabel("备注")
        }
    }
}

func editorLabel(_ title: String) -> some View {
    Text(title).font(.system(size: 12, weight: .semibold, design: .rounded)).foregroundStyle(muted)
}

extension View {
    func editorSurface() -> some View {
        padding(DS.Space.xl)
            .frame(width: 516)
            .foregroundStyle(ink)
            .background(.regularMaterial)
            .environment(\.locale, Locale(identifier: "zh_CN"))
            .environment(\.calendar, BookCalendar().calendar)
    }

    func editorField(focused: Bool = false) -> some View {
        background(DS.surface, in: RoundedRectangle(cornerRadius: DS.Radius.control))
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.control).strokeBorder(focused ? accent : line))
    }
}

struct EditorDateControl: View {
    @Binding var date: Date
    @State private var isOpen = false
    private let calendar = BookCalendar()

    var body: some View {
        Button { isOpen.toggle() } label: {
            HStack(spacing: 8) {
                Image(systemName: "calendar")
                    .foregroundStyle(accent)
                Text(calendar.label(date, "yyyy年M月d日"))
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(ink)
                Text(calendar.label(date, "EEEE"))
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(muted)
                Spacer(minLength: 12)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold, design: .rounded))
                    .foregroundStyle(accent)
                    .rotationEffect(.degrees(isOpen ? 180 : 0))
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(isOpen ? DS.tintSoft : DS.surface, in: RoundedRectangle(cornerRadius: DS.Radius.control))
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.control).strokeBorder(isOpen ? accent : line))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("选择日期")
        .accessibilityValue(calendar.label(date, "yyyy年M月d日 EEEE"))
        .popover(isPresented: $isOpen, attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
            EditorDatePopover(date: date) { newDate in
                date = newDate
                isOpen = false
            }
        }
    }
}

private struct EditorDatePopover: View {
    let date: Date
    let onPick: (Date) -> Void
    @State private var month: Date
    private let calendar = BookCalendar()
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 3), count: 7)

    init(date: Date, onPick: @escaping (Date) -> Void) {
        self.date = date
        self.onPick = onPick
        _month = State(initialValue: date)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            MonthPager(month: month, calendar: calendar) { pageMonth in
                monthPage(pageMonth)
            }
            .frame(height: 245)
            .overlay(alignment: .topTrailing) { monthControls }
            HStack {
                Spacer(minLength: 0)
                QuickButton(title: "今天", icon: "location") { onPick(Date()) }
            }
        }
        .padding(13)
        .frame(width: 279)
        .foregroundStyle(ink)
        .background(paper.opacity(0.6))
        .background(.regularMaterial)
    }

    private var monthControls: some View {
        HStack(spacing: 3) {
            monthButton("chevron.left", "上个月", -1)
            monthButton("chevron.right", "下个月", 1)
        }
        .padding(.leading, 8)
        .background(paper)
    }

    private func monthPage(_ pageMonth: Date) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(calendar.label(pageMonth, "yyyy年M月"))
                .font(DS.FontRole.section)
                .frame(height: 26)
                .accessibilityAddTraits(.isHeader)
            Rectangle().fill(line).frame(height: 1)
            LazyVGrid(columns: columns, spacing: 3) {
                ForEach(["一", "二", "三", "四", "五", "六", "日"], id: \.self) { day in
                    Text(day)
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundStyle(muted)
                        .frame(maxWidth: .infinity)
                        .frame(height: 17)
                }
            }
            LazyVGrid(columns: columns, spacing: 3) {
                ForEach(calendar.dates(in: pageMonth, minimumWeeks: 1), id: \.self) { day in
                    dayButton(day, month: pageMonth)
                }
            }
        }
    }

    private func monthButton(_ icon: String, _ label: String, _ shift: Int) -> some View {
        Button {
            let start = calendar.monthStart(month)
            if let newMonth = calendar.calendar.date(byAdding: .month, value: shift, to: start) {
                month = newMonth
            }
        } label: {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundStyle(accent)
                .frame(width: 26, height: 26)
                .background(blush.opacity(0.55), in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func dayButton(_ day: Date, month pageMonth: Date) -> some View {
        let selected = calendar.calendar.isDate(day, inSameDayAs: date)
        let inMonth = calendar.calendar.isDate(day, equalTo: pageMonth, toGranularity: .month)
        let today = calendar.calendar.isDate(day, inSameDayAs: Date())
        return Button {
            onPick(day)
        } label: {
            Text(String(calendar.calendar.component(.day, from: day)))
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .frame(width: 28, height: 26)
                .foregroundStyle(selected ? .white : (inMonth ? ink : muted))
                .background(selected ? accent : (today ? blush : .clear), in: Circle())
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(calendar.label(day, "yyyy年M月d日"))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
