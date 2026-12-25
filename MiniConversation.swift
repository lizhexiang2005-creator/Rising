import SwiftUI

final class OrbConversationPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

struct ConversationDraft: Decodable, Equatable {
    let kind: String
    var day: String
    var title: String
    var time: String?
    var end: String?
    var amount: String?
    var category: String?
    var note: String?
    var schedule: Bool { kind == "schedule" }
}

final class OrbConversation: ObservableObject {
    static let shared = OrbConversation()
    let voice = MiniVoice()
    @Published var input = ""
    @Published var reply = ""
    @Published var notice = ""
    @Published var draft: ConversationDraft?
    @Published var working = false
    private(set) var panel: OrbConversationPanel?
    private var actions: AssistantActions?
    private var history: [String] = []
    private var job: Task<Void, Never>?
    private var timeout: DispatchWorkItem?
    private var stopAfterSilence: DispatchWorkItem?
    private var generation = UUID()
    private var pausing = false
    private var sendAfterRecording = false
    var fixture: String?
    private(set) var lastPrompt = ""
    var replyHeight: CGFloat { min(105, max(24, CGFloat((reply.count + 21) / 22) * 20)) }
    private(set) var anchorFrame = CGRect.zero
    var visible: Bool { panel?.isVisible == true }
    var hasDraft: Bool { draft != nil || !input.trimmed.isEmpty || !voice.partial.isEmpty }

    func configure(book: ScheduleBook, ledger: Ledger, mini: MiniController, test: Bool = false) {
        actions = AssistantActions(book, ledger, mini)
        voice.simulated = test
        voice.orbConversation = true
        voice.commit = { [weak self] text in
            guard let self else { return }
            self.input += (self.input.isEmpty ? "" : " ") + text
            if self.voice.allowModel && !self.pausing && self.sendAfterRecording { self.send() }
        }
        voice.interrupted = { [weak self] in self?.pausing = true }
        voice.progress = { [weak self] in
            guard let self, !self.voice.simulated else { return }
            self.stopAfterSilence?.cancel()
            let item = DispatchWorkItem { [weak self] in
                if self?.voice.phase == .listening { self?.voice.stop() }
            }
            self.stopAfterSilence = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: item)
        }
    }

    func press() {
        guard actions != nil else { return }
        if voice.busy { voice.stop(); return }
        if working { pause(); return }
        if RisingAssistant.shared.visible { RisingAssistant.shared.close() }
        actions?.mini.stopVoice()
        if !visible { anchorFrame = VoiceOrb.shared.conversationAnchor() }
        if panel == nil {
            let window = OrbConversationPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 42),
                                             styleMask: [.borderless, .nonactivatingPanel],
                                             backing: .buffered, defer: false)
            window.backgroundColor = .clear
            window.isOpaque = false
            window.level = .floating
            window.hidesOnDeactivate = false
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.contentView = MiniHostingView(rootView: OrbConversationView(conversation: self, voice: voice))
            panel = window
            voice.panel = window
        }
        reposition()
        panel?.makeKeyAndOrderFront(nil)
        VoiceOrb.shared.refresh()
        reposition()
        pausing = false
        sendAfterRecording = input.trimmed.isEmpty && draft == nil
        let id = generation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.visible, !self.voice.busy, self.generation == id else { return }
            self.actions?.mini.stopVoice()
            self.voice.toggle()
        }
    }

    func reposition() {
        guard let panel else { return }
        let anchor = VoiceOrb.shared.window.flatMap { $0.isVisible ? $0.frame : nil } ?? anchorFrame
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: anchor.midX, y: anchor.midY)) })
                           ?? NSScreen.main else { return }
        let bounds = screen.visibleFrame.insetBy(dx: 6, dy: 6)
        let height: CGFloat = draft != nil && !voice.busy ? 216 : !reply.isEmpty ? replyHeight + 53 : (notice.isEmpty && voice.message.isEmpty) ? 42 : 72
        let width = min(300, bounds.width)
        let below = anchor.minY - 2 - height
        let y = below >= bounds.minY ? below : anchor.maxY + 2
        var left = anchor.midX - width / 2
        if let widget = actions?.mini.visibleWidgetFrame {
            if anchor.minX >= widget.maxX && anchor.minX + width <= bounds.maxX {
                left = anchor.minX
            } else if anchor.maxX <= widget.minX && anchor.maxX - width >= bounds.minX {
                left = anchor.maxX - width
            }
        }
        let x = min(max(left, bounds.minX), bounds.maxX - width)
        let frame = CGRect(x: x, y: min(max(y, bounds.minY), bounds.maxY - height),
                           width: width, height: height)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    func pause() {
        pausing = true
        let interrupted = working
        generation = UUID()
        job?.cancel()
        timeout?.cancel()
        stopAfterSilence?.cancel()
        working = false
        voice.finish()
        if interrupted { notice = "请求已停止，原话已保留。" }
        pausing = false
    }

    func close() {
        pause()
        panel?.orderOut(nil)
        VoiceOrb.shared.refresh()
    }

    func edit(_ text: String) {
        if voice.busy { pause() }
        input = text
    }

    func send() {
        let text = input.trimmed
        guard !text.isEmpty, !voice.busy, !working, draft == nil, let actions else { return }
        stopAfterSilence?.cancel()
        voice.message = ""
        notice = ""
        reply = ""
        working = true
        reposition()
        let id = UUID()
        generation = id
        let date = actions.cal.day(Date())
        let prompt = (["今天：\(date)"] + history + ["用户：\(String(text.prefix(2400)))"]).joined(separator: "\n")
        if voice.simulated { lastPrompt = prompt }
        job = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let raw: String
                if self.voice.simulated {
                    guard let fixture = self.fixture else { self.failed("模型不可用。请重试。", id: id); return }
                    self.fixture = nil
                    raw = fixture
                } else {
                    guard self.voice.modelEnabled else { self.failed("请在设置中开启模型理解。", id: id); return }
                    guard let connection = try? ProfileStore().connection() else {
                        self.failed("请先在设置中配置模型。", id: id); return
                    }
                    raw = try await ModelClient().complete(connection, instructions: Self.instructions, input: prompt)
                }
                guard !Task.isCancelled, self.generation == id else { return }
                let json = raw.trimmed.replacingOccurrences(of: "```json", with: "").replacingOccurrences(of: "```", with: "")
                let result = try JSONDecoder().decode(ModelReply.self, from: Data(json.utf8))
                guard result.draft != nil || result.reply?.trimmed.isEmpty == false,
                      result.draft.map({ ["schedule", "expense", "income"].contains($0.kind) }) ?? true else {
                    self.failed("没有获得有效回复。请重试。", id: id); return
                }
                self.timeout?.cancel()
                self.working = false
                if self.input.trimmed == text { self.input = "" }
                self.draft = result.draft
                self.reply = result.draft == nil ? String((result.reply ?? "").prefix(3500)) : ""
                let response = result.draft == nil ? self.reply : "已拟定一条待确认记录"
                self.history = Array((self.history + ["用户：" + String(text.prefix(500)),
                                                       "助手：" + String(response.prefix(800))]).suffix(6))
                self.reposition()
            } catch { self.failed("模型暂时无法回复，原话已保留。", id: id) }
        }
        let deadline = DispatchWorkItem { [weak self] in self?.failed("模型响应超时，原话已保留。", id: id) }
        timeout = deadline
        DispatchQueue.main.asyncAfter(deadline: .now() + 18, execute: deadline)
    }

    private func failed(_ text: String, id: UUID) {
        guard generation == id else { return }
        generation = UUID()
        timeout?.cancel()
        job?.cancel()
        working = false
        notice = text
        reposition()
    }

    func discardDraft() {
        draft = nil
        notice = ""
        reposition()
    }

    func save() {
        guard let draft, let actions else { return }
        let day = draft.day.trimmed
        guard let date = actions.cal.date(for: day), actions.cal.day(date) == day else {
            notice = "日期请用 YYYY-MM-DD。"; return
        }
        do {
            if draft.schedule {
                let title = draft.title.trimmed
                let time = draft.time?.trimmed ?? "", end = draft.end?.trimmed ?? ""
                func minutes(_ value: String) -> Int? {
                    guard let result = QuickAddRootView.parseMinutes(value),
                          Appointment.timeLabel(result) == value else { return nil }
                    return result
                }
                let first = minutes(time), last = minutes(end)
                guard !title.isEmpty, time.isEmpty || first != nil,
                      end.isEmpty || (last != nil && first != nil && first != last) else {
                    notice = "请补全标题，时间用 HH:MM。"; return
                }
                try actions.book.upsert(Appointment(day: day, title: title, minutes: first,
                                                    endMinutes: last, note: draft.note ?? ""))
            } else {
                guard let amount = draft.amount, let cents = try? parseAmount(amount), cents > 0 else {
                    notice = "请输入大于零的金额。"; return
                }
                let direction: Direction = draft.kind == "income" ? .income : .expense
                let category = (draft.category ?? "").trimmed
                let note = (draft.note ?? "").trimmed
                try actions.ledger.upsert(Entry(day: day, direction: direction, cents: cents,
                                                category: category.isEmpty ? "其他" : category,
                                                note: note.isEmpty ? draft.title : note))
            }
            self.draft = nil
            notice = ""
            reply = draft.schedule ? "已添加日程。" : "已保存到帐本。"
            reposition()
        } catch { notice = error.localizedDescription }
    }

    private struct ModelReply: Decodable {
        let reply: String?
        let draft: ConversationDraft?
    }

    private static let instructions = """
    你是 Rising 的通用中文助手。正常回答闲聊和提问，参考最近对话，输出 JSON {"reply":"自然回答"}。
    仅当用户明确要求新增一条日程或明确要登记一笔收入或支出，且必要信息齐全，才输出 {"draft":{...}}。
    draft 的 kind 只能是 schedule、expense 或 income，day 必须是 YYYY-MM-DD（按今天解释相对日期），
    title 是简短名称。可选字段 time、end 为 24 小时 HH:mm，amount 是以元为单位的十进制字符串，
    category 是收支分类，note 是备注。日程若无法确定日期或时间请先追问，全天可省略时间。
    收支缺金额或方向请先追问。示例、假设、问句、取消和多个操作等用 reply。不要声称已经写入。
    不编造记录或用户资料。不读取或修改已有记录。输出单一 JSON 对象。
    """
}

struct OrbConversationView: View {
    @ObservedObject var conversation: OrbConversation
    @ObservedObject var voice: MiniVoice
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let item = conversation.draft, !voice.busy {
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.schedule ? "确认日程" : item.kind == "income" ? "确认收入" : "确认支出")
                        .font(.subheadline.weight(.semibold))
                    HStack {
                        field("名称", item.title) { $0.title = $1 }
                        field("日期", item.day) { $0.day = $1 }
                    }
                    HStack {
                        if item.schedule {
                            field("开始时间", item.time ?? "") { $0.time = $1 }
                            field("结束时间", item.end ?? "") { $0.end = $1 }
                        } else {
                            field("金额（元）", item.amount ?? "") { $0.amount = $1 }
                            field("分类", item.category ?? "") { $0.category = $1 }
                        }
                    }
                    field("备注", item.note ?? "") { $0.note = $1 }
                    HStack {
                        Button("取消", action: conversation.discardDraft)
                        Spacer()
                        Button("确认保存", action: conversation.save).tint(.blue)
                    }
                }
            } else {
                if !conversation.reply.isEmpty {
                    ScrollView {
                        Text(conversation.reply).font(.system(size: 13)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(height: conversation.replyHeight)
                }
                HStack(spacing: 7) {
                    if voice.busy {
                        let transcript = [conversation.input, voice.partial].filter { !$0.isEmpty }.joined(separator: " ")
                        Button(action: voice.stop) {
                            Text(transcript.isEmpty ? "正在聆听…" : transcript)
                                .foregroundStyle(transcript.isEmpty ? Color.secondary : Color.primary)
                                .lineLimit(1)
                                .truncationMode(.head)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain).help("停止录音后可编辑转写")
                    } else {
                        TextField("和 Rising 聊聊", text: $conversation.input)
                            .textFieldStyle(.plain).focused($focused)
                            .help("语音在本机转写。文字交给已配置的模型。")
                            .onSubmit { conversation.send() }
                    }
                    if conversation.working { ProgressView().controlSize(.small).accessibilityLabel("正在回答") }
                    Button {
                        if voice.busy { voice.stop() } else { conversation.send() }
                    } label: {
                        Image(systemName: voice.busy ? "stop.circle.fill" : "arrow.up.circle.fill")
                            .font(.system(size: 18)).foregroundStyle(voice.busy ? Color.red : Color.blue)
                    }
                    .buttonStyle(.plain).accessibilityLabel(voice.busy ? "停止录音" : "发送")
                    .disabled(!voice.busy && (conversation.working || conversation.input.trimmed.isEmpty))
                    Button(action: conversation.close) {
                        Image(systemName: "xmark").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain).accessibilityLabel("关闭")
                }.frame(height: 26)
            }
            let message = conversation.notice.isEmpty ? voice.message : conversation.notice
            if !message.isEmpty {
                HStack {
                    Text(message).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                    if voice.needsPrivacySettings && conversation.notice.isEmpty {
                        Button("打开设置", action: voice.openPrivacySettings).font(.caption)
                    }
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.white, in: RoundedRectangle(cornerRadius: 15))
        .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(.black.opacity(0.13)) }
        .environment(\.colorScheme, .light)
        .onAppear { focused = true }
        .onChange(of: voice.busy) { if !voice.busy { focused = true } }
        .onChange(of: voice.message) { conversation.reposition() }
        .onExitCommand(perform: conversation.close)
    }

    private func field(_ label: String, _ value: String,
                       update: @escaping (inout ConversationDraft, String) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            TextField(label, text: Binding(get: { value }, set: { text in
                guard var model = conversation.draft else { return }
                update(&model, text)
                conversation.draft = model
            })).labelsHidden().textFieldStyle(.roundedBorder)
        }
    }
}
