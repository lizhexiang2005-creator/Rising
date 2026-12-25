import SwiftUI

private enum ProfileDestination: String, Identifiable {
    case identity = "编辑个人资料"
    case goals = "近期目标"
    case routine = "作息与偏好"

    var id: Self { self }
}

// 服务编辑弹窗：新增 / 编辑指定服务
private enum ServiceSheet: Identifiable {
    case add
    case edit(UUID)

    var id: String {
        switch self {
        case .add: "service-add"
        case .edit(let id): "service-edit-\(id)"
        }
    }

    func account(from store: ProfileStore) -> ServiceAccount? {
        if case .edit(let id) = self { return store.services.first { $0.id == id } }
        return nil
    }
}

struct ProfilePage: View {
    @ObservedObject var store: ProfileStore
    @State private var destination: ProfileDestination?
    @State private var serviceSheet: ServiceSheet?
    // 桌面小组件开关：直接观察 MiniController，桌面右键移除后开关自动跟着变
    @ObservedObject private var mini = MiniController.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                identityCard
                settingsGroup("外观") {
                    appearancePicker
                    divider
                    miniWidgetToggle
                }
                settingsGroup("全局快捷键") { MiniKeySettings() }
                settingsGroup("规划偏好") {
                    ProfileRow(title: "近期目标", symbol: "target",
                               summary: value(store.profile.goals, fallback: "添加你想实现的目标")) {
                        destination = .goals
                    }
                    divider
                    ProfileRow(title: "作息与偏好", symbol: "clock",
                               summary: value(store.profile.preferences, fallback: "设置可用时段和安排习惯")) {
                        destination = .routine
                    }
                }
                settingsGroup("模型与连接") {
                    // 层级：每家已接入的服务一行（点击编辑），末尾"添加服务商"
                    ForEach(Array(store.services.enumerated()), id: \.element.id) { index, service in
                        serviceRow(service)
                        if index < store.services.count - 1 { divider }
                    }
                    if !store.services.isEmpty { divider }
                    ProfileRow(title: store.services.isEmpty ? "接入模型服务" : "添加服务商",
                               symbol: store.services.isEmpty ? "cpu" : "plus.circle",
                               summary: store.services.isEmpty ? "从预设快速接入 DeepSeek、OpenAI 等" : "接入更多服务商，各自管理密钥") {
                        serviceSheet = .add
                    }
                }
                if let error = store.loadError {
                    Text(error).font(.system(size: 12, design: .rounded)).foregroundStyle(clay)
                }
            }
            .frame(maxWidth: 714)
            .padding(.vertical, 9)
            .padding(.horizontal, 3)
            .frame(maxWidth: .infinity)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .sheet(item: $destination, onDismiss: { }) { destination in
            switch destination {
            case .identity, .goals, .routine:
                PersonalDetailsEditor(store: store, destination: destination)
                    .presentationBackground(.regularMaterial)
            }
        }
        .sheet(item: $serviceSheet) { sheet in
            ServiceEditor(store: store, existing: sheet.account(from: store))
                .presentationBackground(.regularMaterial)
        }
    }

    // 桌面小组件开关：开则挂载到桌面，关则移除。与 Mini 右键菜单共用同一份偏好。
    private var miniWidgetToggle: some View {
        HStack(spacing: 11) {
            Image(systemName: "rectangle.on.rectangle")
                .font(.system(size: 14, weight: .medium, design: .rounded))
                .foregroundStyle(accent)
                .frame(width: 29, height: 29)
                .background(blush.opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("桌面小组件").font(.system(size: 13, weight: .semibold, design: .rounded)).foregroundStyle(ink)
                Text("在桌面常驻，双指点击可移除").font(.system(size: 11, design: .rounded)).foregroundStyle(muted).lineLimit(1)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: Binding(
                get: { mini.isVisible },
                set: { newValue in
                    if newValue { mini.show() } else { mini.hide() }
                }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .accessibilityLabel("桌面小组件")
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
    }

    private var appearancePicker: some View {
        HStack(spacing: 10) {
            ForEach(ThemeMode.allCases) { mode in
                AppearanceOption(mode: mode, selected: ThemeStore.shared.mode == mode)
            }
        }
        .padding(.horizontal, 1)
    }

    private var identityCard: some View {
        HStack(spacing: 16) {
            ZStack {
                Circle().fill(DS.tintMid)
                if let initial = store.profile.name.first {
                    Text(String(initial).uppercased())
                        .font(.system(size: 28, weight: .semibold, design: .rounded))
                } else {
                    Image(systemName: "person.fill")
                        .font(.system(size: 26, weight: .medium, design: .rounded))
                }
            }
            .foregroundStyle(accent)
            .frame(width: 64, height: 64)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                Text(value(store.profile.name, fallback: "本机用户"))
                    .font(DS.FontRole.hero)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Text(value(store.profile.occupation, fallback: "添加你的称呼与身份"))
                    .font(.system(size: 13, design: .rounded))
                    .foregroundStyle(muted)
                    .lineLimit(1)
            }
            Spacer(minLength: 12)
            QuickButton(title: "编辑资料", icon: "pencil") { destination = .identity }
                .disabled(store.loadError != nil)
        }
        .padding(DS.Space.xl)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: DS.Radius.panel, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.panel, style: .continuous).strokeBorder(DS.glassStroke))
        .shadow(color: DS.cardShadow, radius: 10, x: 0, y: 4)
    }

    private func settingsGroup<Content: View>(_ title: String, @ViewBuilder rows: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(muted)
                .padding(.leading, 4)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0, content: rows)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).strokeBorder(DS.glassStroke).allowsHitTesting(false))
                .shadow(color: DS.cardShadow, radius: 8, x: 0, y: 3)
        }
    }

    private var divider: some View {
        Rectangle().fill(line).frame(height: 1).padding(.leading, 53)
    }

    private func serviceRow(_ service: ServiceAccount) -> some View {
        let settings = ModelSettings(endpoint: service.endpoint, model: service.model)
        let isActive = service.id == store.activeServiceID
        let keyed = store.hasKey(for: settings)
        return ProfileRow(title: service.name, symbol: "cpu",
                          summary: "\(settings.serviceName) · \(service.model)",
                          indicator: isActive ? "当前使用" : (keyed ? "密钥已保存" : "未配置密钥"),
                          configured: isActive || keyed) {
            serviceSheet = .edit(service.id)
        }
    }

    private func value(_ text: String, fallback: String) -> String {
        let parts = text.components(separatedBy: .newlines).map(\.trimmed).filter { !$0.isEmpty }
        return parts.isEmpty ? fallback : parts.joined(separator: " · ")
    }
}

private struct ProfileRow: View {
    let title: String
    let symbol: String
    let summary: String
    var indicator: String?
    var configured = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 11) {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .medium, design: .rounded))
                    .foregroundStyle(accent)
                    .frame(width: 29, height: 29)
                    .background(blush.opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.system(size: 13, weight: .semibold, design: .rounded)).foregroundStyle(ink)
                    Text(summary).font(.system(size: 11, design: .rounded)).foregroundStyle(muted).lineLimit(1)
                }
                Spacer(minLength: 8)
                if let indicator {
                    Text(indicator)
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(configured ? incomeGreen : muted)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background((configured ? incomeGreen : muted).opacity(0.08), in: Capsule())
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold, design: .rounded))
                    .foregroundStyle(muted)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 13)
            .frame(height: 59)
            .background(hovering ? blush.opacity(0.26) : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(title)
        .accessibilityValue([summary, indicator].compactMap { $0 }.joined(separator: "，"))
    }
}

enum ProfilePresets {
    static let occupations = ["在校学生", "实习生", "求职中", "企业职员", "科研 / 教育", "自由职业", "创业者", "全职照护"]
    static let goals = ["求职与面试", "备考学习", "提升专业技能", "推进个人项目", "规律运动", "改善作息", "保持阅读", "预留休息时间"]
    static let routine = ["上午专注", "下午安排沟通", "晚上不排任务", "保持午休", "周末留白", "预留通勤时间", "同类事项集中", "任务间留缓冲"]
}

struct ProfilePresetSelection {
    private let options: [String]
    private(set) var selected: Set<String>
    var custom: String

    init(text: String, options: [String]) {
        self.options = options
        let rows = text.components(separatedBy: .newlines)
        let optionSet = Set(options)
        selected = Set(rows.map(\.trimmed)).intersection(optionSet)
        custom = rows.filter { !optionSet.contains($0.trimmed) }.joined(separator: "\n").trimmed
    }

    mutating func toggle(_ option: String) {
        if !selected.insert(option).inserted { selected.remove(option) }
    }

    var value: String {
        var lines = options.filter { selected.contains($0) }
        if !custom.trimmed.isEmpty { lines.append(custom.trimmed) }
        return lines.joined(separator: "\n")
    }
}

private struct PersonalDetailsEditor: View {
    @Environment(\.dismiss) private var dismiss
    let store: ProfileStore
    let destination: ProfileDestination
    @State private var draft: PersonalProfile
    @State private var occupationPreset: String?
    @State private var customOccupation: String
    @State private var goals: ProfilePresetSelection
    @State private var routine: ProfilePresetSelection
    @State private var error: String?

    init(store: ProfileStore, destination: ProfileDestination) {
        self.store = store
        self.destination = destination
        let profile = store.profile
        _draft = State(initialValue: profile)
        let matchesPreset = ProfilePresets.occupations.contains(profile.occupation)
        _occupationPreset = State(initialValue: matchesPreset ? profile.occupation : nil)
        _customOccupation = State(initialValue: matchesPreset ? "" : profile.occupation)
        _goals = State(initialValue: ProfilePresetSelection(text: profile.goals, options: ProfilePresets.goals))
        _routine = State(initialValue: ProfilePresetSelection(text: profile.preferences, options: ProfilePresets.routine))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            EditorHeading(title: destination.rawValue)
            switch destination {
            case .identity:
                ProfileTextField(title: "称呼", hint: "怎么称呼你", text: $draft.name)
                VStack(alignment: .leading, spacing: 7) {
                    editorLabel("身份 / 职业 · 单选")
                    ProfilePresetGrid(options: ProfilePresets.occupations,
                                      selected: Set(occupationPreset.map { [$0] } ?? [])) { option in
                        occupationPreset = occupationPreset == option ? nil : option
                        customOccupation = ""
                    }
                }
                ProfileTextField(title: "自定义身份 / 职业", hint: "例如：在读研究生", text: $customOccupation)
                    .onChange(of: customOccupation) {
                        if !customOccupation.trimmed.isEmpty { occupationPreset = nil }
                    }
            case .goals:
                ProfileMultipleChoice(options: ProfilePresets.goals, choices: $goals,
                                      hint: "例如：下个月完成两场模拟面试")
            case .routine:
                ProfileMultipleChoice(options: ProfilePresets.routine, choices: $routine,
                                      hint: "例如：周二上午需要上课")
            }
            if let message = store.loadError ?? error {
                Text(message).font(.system(size: 12, design: .rounded)).foregroundStyle(clay)
            }
            EditorActions(saveTitle: "保存", cancel: { dismiss() }, save: save)
                .disabled(store.loadError != nil)
        }
        .editorSurface()
    }

    private func save() {
        var updated = draft
        switch destination {
        case .goals: updated.goals = goals.value
        case .routine: updated.preferences = routine.value
        case .identity: updated.occupation = occupationPreset ?? customOccupation
        }
        do {
            try store.save(profile: updated)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct ProfileMultipleChoice: View {
    let options: [String]
    @Binding var choices: ProfilePresetSelection
    let hint: String

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 7) {
                editorLabel("常用选项 · 可多选")
                ProfilePresetGrid(options: options, selected: choices.selected) { choices.toggle($0) }
            }
            ProfileTextField(title: "自定义补充", hint: hint, text: $choices.custom, multiline: true)
        }
    }
}

private struct ProfilePresetGrid: View {
    let options: [String]
    let selected: Set<String>
    let choose: (String) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 136), spacing: 8)], spacing: 7) {
            ForEach(options, id: \.self) { option in
                let active = selected.contains(option)
                Button { choose(option) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 9, weight: .semibold, design: .rounded))
                            .opacity(active ? 1 : 0)
                            .accessibilityHidden(true)
                        Text(option).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 12, weight: active ? .semibold : .medium, design: .rounded))
                    .padding(.horizontal, 9)
                    .frame(height: 33)
                    .foregroundStyle(active ? accent : ink)
                    .background(active ? DS.tintMid : DS.surface, in: RoundedRectangle(cornerRadius: DS.Radius.control))
                    .overlay(RoundedRectangle(cornerRadius: DS.Radius.control).strokeBorder(active ? DS.tintMid : line))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
    }
}

private struct ServiceEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let store: ProfileStore
    let existing: ServiceAccount?   // nil = 新增接入
    @State private var name: String
    @State private var model: ModelSettings
    @State private var key = ""
    @State private var keySaved = false
    @State private var message: String?
    @State private var isError = false
    @State private var testing = false
    @State private var removingKey = false
    @State private var removingService = false
    @State private var activate: Bool
    @State private var presetID: String?
    @State private var showAdvanced = false
    @FocusState private var keyFocused: Bool

    init(store: ProfileStore, existing: ServiceAccount?) {
        self.store = store
        self.existing = existing
        let initial = existing.map { ModelSettings(endpoint: $0.endpoint, model: $0.model) } ?? store.model
        _model = State(initialValue: initial)
        _name = State(initialValue: existing?.name ?? "")
        _activate = State(initialValue: existing.map { $0.id == store.activeServiceID } ?? store.services.isEmpty)
    }

    // 当前设置命中的服务商预设；没有命中即为"自定义"
    private var matchedPreset: ServicePreset? {
        ServicePreset.all.first { $0.endpoint == model.endpoint && $0.model == model.model }
    }
    private var selectedPreset: ServicePreset? {
        ServicePreset.all.first { $0.id == presetID }
    }

    private func applyPreset(_ preset: ServicePreset) {
        guard !testing else { return }
        model = ModelSettings(endpoint: preset.endpoint, model: preset.model)
        name = preset.name
        presetID = preset.id
        showAdvanced = false
        message = nil
        isError = false
        keyFocused = true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            EditorHeading(title: existing == nil ? "接入模型服务" : "编辑服务商")
            Text(existing == nil
                 ? "选一个服务商，把拿到的 API Key 粘贴进来即可；进阶用户可在「高级」里自定义接口。"
                 : "修改名称、接口或密钥；可随时把它设为当前使用的服务。Key 只保存在本机钥匙串。")
                .font(.system(size: 12, design: .rounded)).foregroundStyle(muted)
            VStack(alignment: .leading, spacing: 11) {
                // 服务商预设：点一下自动填好接口地址与模型；放不下时自动换成两行
                VStack(alignment: .leading, spacing: 8) {
                    editorLabel("服务商")
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) {
                            ForEach(ServicePreset.all) { presetChip($0) }
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                ForEach(ServicePreset.all.prefix(3)) { presetChip($0) }
                            }
                            HStack(spacing: 6) {
                                ForEach(ServicePreset.all.dropFirst(3)) { presetChip($0) }
                            }
                        }
                    }
                    if let preset = selectedPreset {
                        HStack(spacing: 6) {
                            Text(preset.keyHint)
                                .font(.system(size: 11, design: .rounded))
                                .foregroundStyle(muted)
                            if let urlString = preset.keyURL, let url = URL(string: urlString) {
                                Button("前往获取") { NSWorkspace.shared.open(url) }
                                    .buttonStyle(.link)
                                    .font(.system(size: 11, weight: .medium, design: .rounded))
                            }
                        }
                    } else {
                        Text("自定义接口：展开「高级」查看并修改地址与模型。")
                            .font(.system(size: 11, design: .rounded))
                            .foregroundStyle(muted)
                    }
                }
                ProfileTextField(title: "显示名称", hint: selectedPreset?.name ?? "例如：DeepSeek", text: $name)
                VStack(alignment: .leading, spacing: 6) {
                    editorLabel("API Key")
                    SecureField(keySaved ? "已保存密钥，可输入新密钥替换" : (selectedPreset?.keyURL != nil ? "粘贴服务商提供的 API Key" : "本机服务可留空"),
                                text: $key)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13, design: .rounded))
                        .padding(.horizontal, 10)
                        .frame(height: 34)
                        .editorField()
                        .focused($keyFocused)
                        .accessibilityLabel("API Key")
                }
                // 进阶字段：默认折叠，普通用户不需要碰
                DisclosureGroup("高级：接口地址与模型", isExpanded: $showAdvanced) {
                    VStack(alignment: .leading, spacing: 11) {
                        ProfileTextField(title: "接口地址", hint: "https://…/chat/completions", text: $model.endpoint)
                        ProfileTextField(title: "模型名称", hint: "deepseek-v4-flash", text: $model.model)
                    }
                    .padding(.top, 4)
                }
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(muted)
            }
            .disabled(testing)
            Toggle("设为当前使用的服务", isOn: $activate)
                .toggleStyle(.checkbox)
                .font(.system(size: 12, design: .rounded))
                .disabled(testing)
            HStack(spacing: 8) {
                QuickButton(title: "测试连接", icon: "bolt") { Task { await test() } }
                    .disabled(testing)
                if testing { ProgressView().controlSize(.small) }
                Spacer()
                if keySaved {
                    Button("移除密钥") { removingKey = true }
                        .buttonStyle(.link)
                        .disabled(testing)
                }
                if existing != nil {
                    Button("删除此服务") { removingService = true }
                        .buttonStyle(.link)
                        .tint(DS.expense)
                        .foregroundStyle(DS.expense)
                        .disabled(testing)
                }
            }
            if let text = store.loadError ?? message {
                Text(text).font(.system(size: 12, design: .rounded)).foregroundStyle(isError || store.loadError != nil ? clay : incomeGreen)
            }
            EditorActions(saveTitle: existing == nil ? "保存接入" : "保存修改", cancel: { dismiss() }, save: save)
                .disabled(testing || store.loadError != nil)
        }
        .editorSurface()
        .onAppear {
            refreshKeyStatus()
            presetID = matchedPreset?.id
            showAdvanced = matchedPreset == nil
        }
        .onChange(of: model.endpoint) { refreshKeyStatus(); message = nil }
        .onChange(of: model.model) { presetID = matchedPreset?.id; message = nil }
        .onChange(of: key) { message = nil }
        .overlay {
            if removingKey {
                ConfirmCard(title: "移除当前接口的 API Key？",
                            message: "移除后需要重新填写密钥才能继续使用智能规划。",
                            confirmLabel: "移除密钥") {
                    removeKey()
                    withAnimation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.86)) {
                        removingKey = false
                    }
                } onCancel: {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.86)) {
                        removingKey = false
                    }
                }
            }
            if removingService {
                ConfirmCard(title: "删除「\(name)」这个服务？",
                            message: "该服务的密钥会一并从钥匙串移除；智能规划和消费分析将改用其他已接入的服务。",
                            confirmLabel: "删除服务") {
                    removeService()
                    withAnimation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.86)) {
                        removingService = false
                    }
                } onCancel: {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.86)) {
                        removingService = false
                    }
                }
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.86), value: removingKey)
        .animation(.spring(response: 0.4, dampingFraction: 0.86), value: removingService)
        .animation(.spring(response: 0.4, dampingFraction: 0.86), value: showAdvanced)
    }

    private func presetChip(_ preset: ServicePreset) -> some View {
        Button {
            applyPreset(preset)
        } label: {
            Text(preset.name)
                .font(.system(size: 12, weight: presetID == preset.id ? .semibold : .medium, design: .rounded))
                .foregroundStyle(presetID == preset.id ? .white : muted)
                .padding(.horizontal, 12)
                .frame(height: 27)
                .background(
                    presetID == preset.id ? AnyShapeStyle(accent) : AnyShapeStyle(DS.tintSoft.opacity(0.55)),
                    in: Capsule()
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(presetID == preset.id ? .isSelected : [])
        .accessibilityLabel("使用 \(preset.name) 预设")
    }

    private func save() {
        do {
            if let existing {
                var updated = existing
                updated.name = name
                updated.endpoint = model.endpoint
                updated.model = model.model
                try store.updateService(updated, previousEndpoint: existing.endpoint, key: key)
                if activate, existing.id != store.activeServiceID {
                    try store.setActiveService(existing.id)
                }
            } else {
                _ = try store.addService(name: name, settings: model, key: key, activate: activate)
            }
            dismiss()
        } catch {
            showError(error)
        }
    }

    private func removeService() {
        guard let existing else { return }
        do {
            try store.removeService(existing.id)
            dismiss()
        } catch {
            showError(error)
        }
    }

    @MainActor private func test() async {
        guard !testing else { return }
        testing = true
        message = nil
        defer { testing = false }
        do {
            let connection = try store.connection(for: model, draftKey: key)
            _ = try await ModelClient().complete(connection, instructions: "请简短回复。",
                                                 input: "连接测试。请回复 OK。")
            isError = false
            message = "连接成功。"
        } catch {
            showError(error)
        }
    }

    private func removeKey() {
        do {
            try store.removeKey(for: model)
            key = ""
            refreshKeyStatus()
            isError = false
            message = "密钥已移除。"
        } catch {
            showError(error)
        }
    }

    private func refreshKeyStatus() { keySaved = store.hasKey(for: model) }

    private func showError(_ error: Error) {
        isError = true
        message = error.localizedDescription
    }
}

private struct ProfileTextField: View {
    let title: String
    let hint: String
    @Binding var text: String
    var multiline = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            editorLabel(title)
            if multiline {
                TextField(hint, text: $text, axis: .vertical)
                    .lineLimit(3...7)
                    .padding(10)
                    .editorField()
            } else {
                TextField(hint, text: $text)
                    .padding(.horizontal, 10)
                    .frame(height: 34)
                    .editorField()
            }
        }
        .textFieldStyle(.plain)
        .font(.system(size: 13, design: .rounded))
    }
}

// 外观选项卡片：拆成独立视图避免编译期表达式过复杂
private struct AppearanceOption: View {
    let mode: ThemeMode
    let selected: Bool

    var body: some View {
        Button { ThemeStore.shared.mode = mode } label: {
            VStack(alignment: .leading, spacing: 6) {
                swatch
                Text(mode.rawValue)
                    .font(DS.FontRole.body)
                    .foregroundStyle(selected ? accent : ink)
                Text(mode.subtitle)
                    .font(DS.FontRole.secondary)
                    .foregroundStyle(muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(selected ? AnyShapeStyle(tintSoft) : AnyShapeStyle(Color.clear),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(selected ? accent : Color.clear, lineWidth: selected ? 1.5 : 0)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(mode.rawValue)皮肤")
    }

    private var swatch: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(mode == .classic ? Color(red: 0.96, green: 0.97, blue: 0.98)
                                       : Color(red: 0.043, green: 0.043, blue: 0.051))
            HStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(mode == .classic ? Color(red: 0, green: 0.478, blue: 1)
                                           : Color(red: 1, green: 0.231, blue: 0.188))
                    .frame(width: 14, height: 14)
                RoundedRectangle(cornerRadius: 3)
                    .fill(mode == .classic ? Color.white : Color(red: 0.11, green: 0.11, blue: 0.12))
                    .frame(width: 14, height: 14)
                RoundedRectangle(cornerRadius: 3)
                    .fill(mode == .classic ? Color(red: 0.85, green: 0.85, blue: 0.87)
                                           : Color(red: 0.30, green: 0.30, blue: 0.32))
                    .frame(width: 14, height: 14)
            }
        }
        .frame(height: 44)
    }
}
