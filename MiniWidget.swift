import SwiftUI
import AppKit
import QuartzCore

extension Notification.Name {
    static let miniRequestEntry = Notification.Name("rising.mini.requestEntry")
    static let miniRequestSchedule = Notification.Name("rising.mini.requestSchedule")
}

// MARK: - Mini 桌面小组件（小日历）
// 默认只显示当前一周一行日期；点侧边图标展开整月，再点收起。
// 纯图标化交互，星期与日期用同一套列定义保证对齐。

enum MiniLevel: Int {
    case compact = 0
    case overview = 1
}

// 桌面常驻面板：普通窗口之下一层 —— 能被窗口盖住，又能收到鼠标事件。
// 快速添加面板：需要文本输入，因此允许成为 key 窗口（与 MiniPanel 的非激活策略不同）
final class QuickAddPanel: NSPanel {
    let voice = MiniVoice()
    override func resignKey() {
        super.resignKey()
        if voice.phase == .listening { voice.stop() }
    }
    override init(contentRect: NSRect, styleMask style: NSWindow.StyleMask,
                  backing backingStoreType: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel],
                   backing: backingStoreType, defer: flag)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false           // 原生阴影在透明窗口上会画出一圈黑边，改由 SwiftUI 画柔影
        level = .floating
        isMovableByWindowBackground = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    }
    override var canBecomeKey: Bool { true }

    /// 卡片外扩留白：给 SwiftUI 柔影留出绘制空间
    static let margin: CGFloat = 16
}

final class MiniPanel: NSPanel {
    override init(contentRect: NSRect, styleMask style: NSWindow.StyleMask,
                  backing backingStoreType: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel],
                   backing: backingStoreType, defer: flag)
        isFloatingPanel = false
        level = NSWindow.Level(rawValue: -1)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        ignoresMouseEvents = false
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

// 关键：小组件面板永远不是 key 窗口（它是桌面层的非激活面板）。
// NSView.acceptsFirstMouse 默认 false —— 窗口非 key 时，第一次点击会被系统
// 吞掉只用于激活窗口，视图根本收不到。这正是「按不住、拖不动、按钮点不动」的根因。
// 重写为 true，让点击直接送达 SwiftUI。
final class MiniHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // 阻止 SwiftUI 内容的理想尺寸反过来驱动窗口尺寸。
    // 收起时内容由整月变回一周，若让 intrinsicContentSize 主导，
    // 窗口会在动画落位后突然被内容拽小一截（实测 146 → 297 的弹跳）。
    override var intrinsicContentSize: NSSize { .zero }
}

final class MiniController: ObservableObject {
    static let shared = MiniController()
    private static let positionKey = "rising.mini.position"
    // 用户是否希望小组件常驻桌面：由「个人信息」开关与 Mini 右键菜单共同维护。
    // 单独存一份偏好，启动时据此决定是否挂载，而不是无条件显示。
    private static let desktopVisibleKey = "rising.mini.desktopVisible"

    // 传入 defaults 便于自测使用独立 suite，避免污染用户真实偏好
    static func desktopVisible(_ defaults: UserDefaults = .standard) -> Bool {
        // 缺省视为开启（老用户升级后行为不变）
        defaults.object(forKey: desktopVisibleKey) as? Bool ?? true
    }

    static func setDesktopVisible(_ value: Bool, defaults: UserDefaults = .standard) {
        defaults.set(value, forKey: desktopVisibleKey)
    }

    private func setDesktopVisible(_ value: Bool) {
        if persistsPosition { Self.setDesktopVisible(value) }
    }

    @Published var isVisible = MiniController.desktopVisible()
    @Published var level: MiniLevel = .compact
    @Published var size: CGSize = CGSize(width: 236, height: 139)
    /// 初始/已提交的位置（发布给视图读取）
    @Published var origin: CGPoint = MiniController.restorePosition()
    /// 实际位置：拖动过程中高频更新，不发布，避免整棵视图树反复重绘
    private(set) var currentOrigin: CGPoint = MiniController.restorePosition()

    private var panel: MiniPanel?
    private weak var ledger: Ledger?
    private weak var schedule: ScheduleBook?
    private var onOpenFull: (() -> Void)?
    /// 自测实例不读写用户的位置存档，避免测试污染真实数据
    private let persistsPosition: Bool

    /// 当前鼠标在全局屏幕坐标（AppKit 坐标系，左下原点）中的位置。
    /// 抽成闭包是为了让自测能注入可控的模拟值。
    var mouseScreenPosition: () -> NSPoint = { NSEvent.mouseLocation }

    /// 按下瞬间的锚点：鼠标屏幕位置 + 面板原点 + 面板尺寸。
    /// 之后所有移动/缩放都基于这个锚点做绝对差值，绝不累加相对位移。
    private struct DragAnchor {
        var mouse: NSPoint
        var origin: CGPoint
        var size: CGSize
    }
    private var dragAnchor: DragAnchor?
    private var mouseDownMonitor: Any?

    // 两个状态的高度基准：折叠 / 展开。右下角把手缩放时更新「当前态」的基准，
    // 展开/收起动效在这两个基准之间插值。窗口永不参与动画 ——
    // 窗口逐帧 resize 时 backing buffer 会闪出未绘制的方形，这正是
    // 「中间帧变正方形」的根源；窗口只做瞬时调整后此问题彻底消失。
    var compactHeight: CGFloat = 139
    var expandedHeight: CGFloat = 436

    init(persistsPosition: Bool = true) {
        self.persistsPosition = persistsPosition
        let p = persistsPosition ? MiniController.restorePosition() : MiniController.defaultPosition()
        origin = p
        currentOrigin = p
    }

    /// 记住上次摆放的位置，下次启动还在原处
    private static func restorePosition() -> CGPoint {
        if let arr = UserDefaults.standard.array(forKey: positionKey) as? [Double], arr.count == 2 {
            return CGPoint(x: arr[0], y: arr[1])
        }
        return defaultPosition()
    }

    /// 默认位置：屏幕左上角
    static func defaultPosition() -> CGPoint {
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return CGPoint(x: 8, y: screen.maxY - 166)
    }

    func configure(ledger: Ledger, schedule: ScheduleBook, onOpenFull: @escaping () -> Void) {
        self.ledger = ledger
        self.schedule = schedule
        self.onOpenFull = onOpenFull
    }

    func show(temporary: Bool = false) {
        guard let ledger, let schedule else { return }
        if panel == nil {
            let p = MiniPanel(contentRect: NSRect(origin: currentOrigin, size: size),
                              styleMask: .borderless, backing: .buffered, defer: false)
            let root = MiniRootView(controller: self, ledger: ledger, schedule: schedule)
            // 用自定义宿主视图：acceptsFirstMouse = true，保证面板不是 key 窗口时
            // 第一次点击也能送达（否则按不住、拖不动、按钮点不动）
            let host = MiniHostingView(rootView: root)
            // 宿主视图永远跟随窗口尺寸，尺寸只由窗口说了算
            host.autoresizingMask = [.width, .height]
            p.contentView = host
            p.orderFrontRegardless()
            panel = p
            installMouseDownMonitor()
        } else {
            panel?.orderFrontRegardless()
        }
        if !temporary { isVisible = true; setDesktopVisible(true) }
        if let panel { VoiceOrb.shared.attach(self,to:panel) }
    }

    /// 记录鼠标按下瞬间的位置，作为后续移动/缩放的锚点。
    /// 只认落在本面板上的按下事件。
    private func installMouseDownMonitor() {
        guard mouseDownMonitor == nil else { return }
        mouseDownMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
            guard let self, let panel = self.panel, event.window === panel else { return event }
            self.didDrag = false
            self.clickCount = event.clickCount
            self.dragAnchor = DragAnchor(mouse: self.mouseScreenPosition(),
                                         origin: panel.frame.origin,
                                         size: panel.frame.size)
            return event
        }
    }

    func hide() {
        if persistsPosition && RisingAssistant.shared.visible { RisingAssistant.shared.close() }
        panel?.orderOut(nil)
        isVisible = false
        VoiceOrb.shared.refresh()
        setDesktopVisible(false)
        suspendForm()
        endTemporary()
    }

    /// 快速添加卡片窗口：日程 / 账目双模式表单
    @Published var quickAddVisible = false
    fileprivate var quickAddPanel: QuickAddPanel?
    // 当前正在编辑的日程 id：用于「再点同一支铅笔关闭编辑卡片」
    private var editingAppointmentID: UUID?

    @Published var selected = Date()
    @Published var undoMove: (id: UUID, before: Appointment, after: Appointment)?
    @Published var issue: String?

    func remember(_ before: Appointment, _ after: Appointment) {
        let id = UUID()
        undoMove = (id, before, after)
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            if self?.undoMove?.id == id { self?.undoMove = nil }
        }
    }

    func moveItem(_ item: Appointment, to target: Appointment) {
        guard let schedule, item != target else { return }
        do {
            try schedule.replace(item, with: target)
            remember(item, target)
        } catch { issue = error.localizedDescription }
    }

    var quickAddAnchor: CGRect?
    private var temporary = false
    private var previous: NSRunningApplication?
    private var drafts: [String: QuickAddPanel] = [:]
    fileprivate var modified = false
    private var formID = ""
    func confirmQuit() -> Bool {
        guard hasDrafts else { return true }
        let alert = NSAlert()
        alert.messageText = "退出并放弃快速记录草稿？"
        alert.informativeText = "暂存的内容只在本次运行期间保留。"
        alert.addButton(withTitle: "继续使用")
        alert.addButton(withTitle: "放弃并退出")
        return alert.runModal() == .alertSecondButtonReturn
    }
    fileprivate var searchPanel: QuickAddPanel?
    var testReduceMotion = false
    var testDiary: DiaryBook?
    var hasDrafts: Bool { !drafts.isEmpty || (quickAddPanel != nil && modified) || OrbConversation.shared.hasDraft }

    private var assistantRaised = false
    func endAssistantFocus() {
        guard assistantRaised else { return }
        assistantRaised = false
        if !temporary { panel?.level = NSWindow.Level(rawValue:-1) }
        if !isVisible && !temporary { panel?.orderOut(nil) }
        VoiceOrb.shared.refresh()
    }
    @Published var assistantGrid: (id: UUID, open: Bool)?
    func focusAssistant(_ date: Date, open: Bool) {
        if panel?.isVisible != true { show(temporary: true) }
        assistantRaised = true
        panel?.level = .floating
        selected = date
        assistantGrid = (UUID(),open)
        panel?.orderFrontRegardless()
    }

    func stopVoice() { quickAddPanel?.voice.suspend() }

    func voiceAction() {
        if let p = quickAddPanel, p.voice.busy { p.voice.stop(); return }
        if quickAddPanel == nil || editingAppointmentID != nil {
            quickAddAnchor = nil
            showQuickAdd()
        }
        guard let p = quickAddPanel, !p.voice.saved else { return }
        VoiceOrb.shared.positionForm(p)
        p.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { [weak self, weak p] in
            guard let p, self?.quickAddPanel === p, !p.voice.busy else { return }
            p.voice.toggle()
        }
    }

    func invoke(_ action: Int) {
        if action == MiniKey.recording {
            OrbConversation.shared.press()
            return
        }
        if action == 3 {
            if !persistsPosition { voiceAction(); return }
            if quickAddPanel?.voice.busy == true { stopVoice(); return }
            suspendForm()
            searchPanel?.orderOut(nil); searchPanel = nil
            RisingAssistant.shared.present()
            return
        }
        if persistsPosition && RisingAssistant.shared.visible { RisingAssistant.shared.close() }
        stopVoice()
        if action == 0 && temporary { _ = escape(quickAddPanel ?? searchPanel ?? panel); return }
        if !temporary {
            previous = NSWorkspace.shared.frontmostApplication
            temporary = true
            show(temporary: true)
            panel?.level = .floating
        }
        VoiceOrb.shared.refresh()
        panel?.makeKeyAndOrderFront(nil)
        if action != 0 {
            quickAddAnchor = nil
            showQuickAdd(action == 2 ? .diary : .schedule)
        } else { quickAddPanel?.makeKeyAndOrderFront(nil) }
    }

    private func endTemporary() {
        guard temporary else { return }
        temporary = false
        panel?.level = NSWindow.Level(rawValue: -1)
        panel?.resignKey()
        if !isVisible { panel?.orderOut(nil) }
        VoiceOrb.shared.refresh()
        if let previous, !previous.isActive, !previous.isTerminated { previous.activate() }
        previous = nil
    }

    func escape(_ window: NSWindow?) -> Bool {
        if window is OrbConversationPanel { OrbConversation.shared.close(); return true }
        if window is AssistantPanel { RisingAssistant.shared.close(); return true }
        guard let window, window === panel || window === quickAddPanel || window === searchPanel else { return false }
        searchPanel?.orderOut(nil)
        searchPanel = nil
        suspendForm()
        endTemporary()
        return true
    }

    private func suspendForm() {
        guard let p = quickAddPanel else { return }
        p.voice.suspend()
        if modified { drafts[formID] = p } else { p.voice.commit = nil }
        modified = false
        p.orderOut(nil)
        quickAddPanel = nil
        quickAddVisible = false
        editingAppointmentID = nil
    }

    func navigate(_ date: Date, planner: Bool) {
        endTemporary()
        openFull()
        DispatchQueue.main.async {
            guard !NSApp.windows.contains(where: { $0.attachedSheet != nil }) else { return }
            NotificationCenter.default.post(name: .miniNavigate, object: date, userInfo: ["planner": planner])
        }
    }

    func search() {
        if persistsPosition && RisingAssistant.shared.visible { RisingAssistant.shared.close() }
        guard let schedule else { return }
        suspendForm()
        if let searchPanel { searchPanel.makeKeyAndOrderFront(nil); return }
        let p = QuickAddPanel(contentRect: NSRect(x: 0, y: 0, width: 308, height: 340),
                              styleMask: .borderless, backing: .buffered, defer: false)
        p.appearance = NSAppearance(named: .aqua)
        p.contentView = NSHostingView(rootView: MiniSearch(schedule: schedule) { [weak self] item in
            guard let self else { return }
            self.searchPanel?.orderOut(nil)
            self.searchPanel = nil
            if let item, let date = BookCalendar().date(for: item.day) {
                self.selected = date
                self.quickAddAnchor = nil
                self.showEditAppointment(item)
            }
        })
        if let panel, let screen = panel.screen?.visibleFrame {
            let x = min(screen.maxX - p.frame.width - 8, panel.frame.maxX + 8)
            let top = max(screen.minY + p.frame.height + 8, panel.frame.maxY)
            p.setFrameTopLeftPoint(NSPoint(x: x, y: top))
        }
        searchPanel = p
        p.makeKeyAndOrderFront(nil)
    }

    func toggleQuickAdd() {
        quickAddVisible ? suspendForm() : showQuickAdd()
    }

    func toggleEditAppointment(_ item: Appointment) {
        if quickAddVisible && editingAppointmentID == item.id { suspendForm() }
        else { showEditAppointment(item) }
    }

    func showEditAppointment(_ item: Appointment) { showQuickAdd(.schedule, editing: item) }

    func showQuickAdd(_ mode: CaptureMode = .schedule, editing item: Appointment? = nil) {
        if persistsPosition && RisingAssistant.shared.visible { RisingAssistant.shared.close() }
        guard let ledger, let schedule else { return }
        searchPanel?.orderOut(nil)
        searchPanel = nil
        suspendForm()
        formID = item?.id.uuidString ?? BookCalendar().day(selected) + mode.rawValue
        if let draft = drafts.removeValue(forKey: formID) {
            modified = true
            quickAddPanel = draft
            editingAppointmentID = item?.id
            quickAddVisible = true
            if VoiceOrb.shared.window?.frame.intersects(draft.frame) == true { VoiceOrb.shared.positionForm(draft) }
            draft.makeKeyAndOrderFront(nil)
            return
        }
        let cardW: CGFloat = 304
        let cardH: CGFloat = item == nil ? 524 : 350
        let margin = QuickAddPanel.margin
        let winW = cardW + margin * 2
        let winH = cardH + margin * 2
        var origin = MiniController.defaultPosition()
        if let anchor = quickAddAnchor {
            let cardTop = anchor.minY - 8
            origin = NSPoint(x: anchor.midX - cardW / 2 - margin,
                             y: cardTop - cardH - margin)
        } else if let mini = panel {
            origin = NSPoint(x: mini.frame.maxX + 12, y: mini.frame.maxY - winH)
        }
        if let screen = panel?.screen?.visibleFrame ?? NSScreen.main?.visibleFrame {
            origin.x = max(screen.minX + 8, min(origin.x, screen.maxX - winW - 8))
            origin.y = max(screen.minY + 8, min(origin.y, screen.maxY - winH - 8))
        }
        let p = QuickAddPanel(contentRect: NSRect(origin: origin, size: CGSize(width: winW, height: winH)),
                              styleMask: .borderless, backing: .buffered, defer: false)
        p.voice.panel = p
        p.voice.simulated = !persistsPosition
        let root = QuickAddRootView(ledger: ledger, schedule: schedule, voice: p.voice,
                                    editing: item, controller: self, mode: mode) { [weak self, weak p] in
            guard let self, let p else { return }
            if self.quickAddPanel === p {
                self.hideQuickAdd()
                self.endTemporary()
            } else {
                self.drafts = self.drafts.filter { $0.value !== p }
            }
        }
        let host = NSHostingView(rootView: root)
        host.autoresizingMask = [.width, .height]
        p.contentView = host
        p.orderFrontRegardless()
        p.makeKeyAndOrderFront(nil)
        modified = false
        quickAddPanel = p
        quickAddVisible = true
        if VoiceOrb.shared.window?.isVisible == true && VoiceOrb.shared.window?.frame.intersects(p.frame) == true { VoiceOrb.shared.positionForm(p) }
        editingAppointmentID = item?.id
    }

    func hideQuickAdd() {
        if quickAddPanel?.voice.busy == true { suspendForm(); return }
        quickAddPanel?.voice.cancelPreview()
        quickAddPanel?.voice.commit = nil
        if let p = quickAddPanel {
            // 轻淡出收场，避免瞬间消失的生硬感
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.15
                p.animator().alphaValue = 0
            }, completionHandler: {
                p.orderOut(nil)
                p.alphaValue = 1
            })
        }
        quickAddPanel = nil
        quickAddVisible = false
        editingAppointmentID = nil
    }

    /// 供自测读取窗口
    var panelForTesting: MiniPanel? { panel }
    var visibleWidgetFrame: CGRect? { panel?.isVisible == true ? panel?.frame : nil }

    /// 由 SwiftUI 动画逐帧调用：视图尺寸同步到窗口，顶部固定、向下展开
    func syncSizeFromAnimation() {
        guard let panel, panel.frame.size != size else { return }
        let top = currentOrigin.y + panel.frame.size.height
        var f = panel.frame
        f.size = size
        f.origin.y = top - size.height
        panel.setFrame(f, display: true)
        currentOrigin = f.origin
        origin = f.origin
    }

    func resize(to newSize: CGSize) {
        let clamped = CGSize(
            width: min(max(newSize.width, 208), 460),
            height: min(max(newSize.height, 120), 640)
        )
        guard clamped != size else { return }
        // 把手拖的是「当前状态」的高度：离哪个基准近就更新哪个
        if abs(size.height - expandedHeight) < abs(size.height - compactHeight) {
            expandedHeight = clamped.height
        } else {
            compactHeight = clamped.height
        }
        size = clamped
        syncSizeFromAnimation()
    }

    /// 瞬时把窗口调到目标高度（无任何动画）：窗口只是透明的画布，
    /// 真正的展开/收起动效由 SwiftUI 圆角卡片自己承担。
    func snapHeight(_ height: CGFloat) {
        guard let panel else { return }
        let top = currentOrigin.y + panel.frame.size.height
        var f = panel.frame
        f.size.height = height
        f.origin.y = top - height
        panel.setFrame(f, display: true)
        currentOrigin = f.origin
        size = CGSize(width: f.size.width, height: height)
    }

    /// 移动面板（拖动中每帧调用）
    func move(to point: CGPoint) {
        guard let panel else { return }
        let frame = (NSScreen.screens.first { $0.frame.contains(point) } ?? panel.screen ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let maxX = max(frame.minX, frame.maxX - size.width)
        let maxY = max(frame.minY, frame.maxY - size.height)
        let clamped = CGPoint(
            x: min(max(point.x, frame.minX), maxX),
            y: min(max(point.y, frame.minY), maxY)
        )
        panel.setFrameOrigin(clamped)
        currentOrigin = clamped
        VoiceOrb.shared.refresh()
    }

    /// 拖动中：按鼠标的屏幕绝对位置更新面板原点。
    ///
    /// 为什么不用 SwiftUI 的 translation：translation 是视图坐标系里的相对位移，
    /// 而我们正在移动的正是这个视图所在的窗口 —— 窗口一动，视图坐标系原点就跟着动，
    /// 下一帧的 translation 便少了「已经走过的那段」，形成反馈回路，
    /// 表现为面板滞后、左右颤抖。改用屏幕绝对坐标做差值，天然免疫这个问题。
    private(set) var clickCount = 0
    fileprivate(set) var didDrag = false
    func dragToCurrentMouse() {
        didDrag = true
        guard let anchor = dragAnchor else { return }
        let mouse = mouseScreenPosition()
        let dx = mouse.x - anchor.mouse.x
        let dy = mouse.y - anchor.mouse.y
        move(to: CGPoint(x: anchor.origin.x + dx, y: anchor.origin.y + dy))
    }

    /// 缩放中：左上角固定，右下角跟随鼠标。
    /// 同样基于绝对坐标，避免「边缩边抖」。
    func resizeToCurrentMouse() {
        guard let anchor = dragAnchor else { return }
        let mouse = mouseScreenPosition()
        let dx = mouse.x - anchor.mouse.x
        let dy = mouse.y - anchor.mouse.y
        // 屏幕坐标 y 向上：往下拖 dy 为负，高度应当增加
        let newSize = CGSize(width: anchor.size.width + dx,
                             height: anchor.size.height - dy)
        resizeAnchored(to: newSize, keepingTopLeftAt: CGPoint(x: anchor.origin.x,
                                                               y: anchor.origin.y + anchor.size.height))
    }

    /// 以指定的左上角为锚点设置面板尺寸（屏幕坐标，左上角 y 为上边缘）
    private func resizeAnchored(to newSize: CGSize, keepingTopLeftAt topLeft: CGPoint) {
        let clamped = CGSize(
            width: min(max(newSize.width, 208), 460),
            height: min(max(newSize.height, 120), 640)
        )
        size = clamped
        guard let panel else { return }
        var f = panel.frame
        f.size = clamped
        f.origin.x = topLeft.x
        f.origin.y = topLeft.y - clamped.height
        panel.setFrame(f, display: true)
        currentOrigin = f.origin
        origin = f.origin
    }

    /// 拖动结束：清除锚点，提交并记住新位置
    func endDrag() {
        dragAnchor = nil
        finishMove()
    }

    /// 拖动结束：提交并记住新位置
    func finishMove() {
        origin = currentOrigin
        guard persistsPosition else { return }
        UserDefaults.standard.set([currentOrigin.x, currentOrigin.y], forKey: MiniController.positionKey)
    }

    func openFull(requestEntry: Bool = false, requestSchedule: Bool = false) {
        stopVoice()
        onOpenFull?()
        if requestEntry {
            NotificationCenter.default.post(name: .miniRequestEntry, object: nil)
        } else if requestSchedule {
            NotificationCenter.default.post(name: .miniRequestSchedule, object: nil)
        }
    }
}


// MARK: - 快速添加卡片（⊕ 弹出）：日程 / 账目双模式，渐进式分层表单
// 第一层：选择类型；第二层：主字段（标题/金额）与常用项；第三层：次要字段按需展开
struct QuickAddRootView: View {
    @ObservedObject var ledger: Ledger
    @ObservedObject var voice: MiniVoice
    @ObservedObject var diary: DiaryBook
    let schedule: ScheduleBook
    let onClose: () -> Void
    /// 非空 = 编辑既有日程；nil = 新建
    let editing: Appointment?

    let controller: MiniController
    init(ledger: Ledger, schedule: ScheduleBook, voice: MiniVoice, editing: Appointment? = nil, controller: MiniController, mode: CaptureMode,
         onClose: @escaping () -> Void) {
        self.ledger = ledger
        self.schedule = schedule
        self.voice = voice
        self.editing = editing
        _mode = State(initialValue: mode)
        self.diary = controller.testDiary ?? DiaryBook.shared
        self.controller = controller
        _date = State(initialValue: editing.flatMap { BookCalendar().date(for: $0.day) } ?? controller.selected)
        self.onClose = onClose
        // 编辑态：预填原日程字段（省略 @State 默认初始化的重复代码）
        if let item = editing {
            _mode = State(initialValue: .schedule)
            _title = State(initialValue: item.title)
            _startText = State(initialValue: item.minutes.map(Appointment.timeLabel) ?? "")
            _showEnd = State(initialValue: item.endMinutes != nil)
            _endText = State(initialValue: item.endMinutes.map(Appointment.timeLabel) ?? "")
            _showNote = State(initialValue: !item.note.isEmpty)
            _note = State(initialValue: item.note)
        }
    }

    @ObservedObject private var theme = ThemeStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var mode: CaptureMode = .schedule
    @State private var line = ""
    @State private var mood = ""
    @State private var sentence = ""
    @State private var previewed = ""
    private var key: String { BookCalendar().day(date) }
    private var existing: DiaryEntry? { diary.on(key).first }
    // 日程
    @State private var title = ""
    @State private var date: Date
    @State private var startText = ""
    @State private var showEnd = false
    @State private var endText = ""
    @State private var showNote = false
    @State private var note = ""
    // 账目
    @State private var amountText = ""
    @State private var direction: Direction = .expense
    @State private var category = "餐饮"
    @State private var showLedgerNote = false
    @State private var ledgerNote = ""
    @State private var errorMessage: String?
    @State private var saved = false
    @State private var appeared = false
    @FocusState private var focusedPrimary: Bool

    private var isDark: Bool { theme.mode == .noir }
    private var primaryText: Color { isDark ? .white : Color(red: 0.13, green: 0.14, blue: 0.16) }
    private var secondaryText: Color { isDark ? .white.opacity(0.72) : Color(red: 0.34, green: 0.35, blue: 0.38) }
    private var tertiaryText: Color { isDark ? .white.opacity(0.55) : Color(red: 0.48, green: 0.49, blue: 0.52) }
    private var fieldFill: Color { isDark ? Color.white.opacity(0.05) : Color.black.opacity(0.028) }

    private var categories: [String] {
        direction == .expense ? ["餐饮", "交通", "购物", "居家", "其他"] : ["工资","兼职","奖金","其他"]
    }
    private let motion = Animation.spring(response: 0.32, dampingFraction: 0.86, blendDuration: 0.1)

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(paper)
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(isDark ? Color.white.opacity(0.14) : Color.white.opacity(0.8), lineWidth: 1))
                // 柔影在窗口外扩留白里绘制（原生阴影在透明窗口上会产生黑边）
                .shadow(color: .black.opacity(0.16), radius: 16, x: 0, y: 6)

            VStack(alignment: .leading, spacing: 0) {
                header
                if editing == nil {
                    modeChips
                        .padding(.horizontal, 14)
                        .padding(.top, 10)
                }

                Group {
                    VStack(alignment: .leading, spacing: 9) {
                        if editing == nil && mode != .diary {
                            HStack {
                                TextField("一句话识别 · 明天下午三点开会", text: $sentence)
                                    .textFieldStyle(.roundedBorder).font(.system(size: 12))
                                Button { recognize() } label: { Image(systemName: "text.magnifyingglass") }
                                    .buttonStyle(.plain).help("本地识别，确认后保存").accessibilityLabel("本地识别")
                                    .disabled(sentence.isEmpty || voice.busy || voice.parsing)
                                micButton
                            }
                        }
                        if voice.busy {
                            HStack(spacing: 6) {
                                Circle().fill(voice.phase == .listening ? Color.red : Color.orange).frame(width: 7, height: 7)
                                Image(systemName: "mic.fill")
                                Text(voice.phase.rawValue).fixedSize()
                                Text(voice.partial).lineLimit(2).truncationMode(.head)
                            }.font(.system(size: 12)).frame(maxWidth: .infinity, alignment: .leading)
                            if mode != .diary && voice.modelEnabled {
                                Text("停录后仅将本段文字与日期发给当前模型").font(.caption).foregroundStyle(secondaryText)
                            }
                        } else if !voice.message.isEmpty {
                            HStack {
                                Text(voice.message).font(.caption).foregroundStyle(secondaryText).lineLimit(2)
                                if voice.needsPrivacySettings {
                                    Button("打开设置", action: voice.openPrivacySettings).font(.caption)
                                }
                            }
                        }
                        dateRow
                        switch mode {
                        case .schedule: scheduleForm
                        case .ledger: ledgerForm
                        case .diary: diaryForm
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .transition(.opacity.combined(with: .move(edge: .trailing)))

                Spacer(minLength: 0)

                if let errorMessage {
                    Text(errorMessage)
                        .font(.system(size: 11, design: .rounded))
                        .foregroundStyle(DS.expense)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 6)
                }
                saveButton
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)
            }
        }
        .foregroundStyle(primaryText)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        // 与小卡片一致：主题为经典模式时强制浅色磨砂（否则跟随系统深色）
        .environment(\.colorScheme, isDark ? .dark : .light)
        .overlay {
            if saved {
                savedBadge
            }
        }
        // 弹出动画：自加号下方轻缩放浮入
        .scaleEffect(appeared ? 1 : 0.94, anchor: .top)
        .opacity(appeared ? 1 : 0)
        // 窗口外扩留白：居中卡片并给柔影留空间
        .padding(QuickAddPanel.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onSubmit { save() }
        .onAppear { voice.commit = mergeVoice }
        .onChange(of: [sentence, title, startText, endText, note, amountText, ledgerNote, line, mood, key, category]) {
            if !saved { controller.modified = true }
        }
        .onAppear {
            withAnimation(reduceMotion ? nil : Animation.spring(response: 0.38, dampingFraction: 0.82, blendDuration: 0.1)) {
                appeared = true
            }
            DispatchQueue.main.async { focusedPrimary = true }
        }
    }

    // MARK: 头部
    private var header: some View {
        HStack(spacing: 8) {
            Text(editing == nil ? "新建" : "编辑日程")
                .font(.system(size: 15, weight: .semibold, design: .rounded))
            Spacer(minLength: 0)
            Button {
                if voice.busy { controller.toggleQuickAdd() } else { onClose() }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(secondaryText)
                    .frame(width: 24, height: 24)
                    .background(fieldFill, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭快速添加")
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
    }

    // MARK: 类型切换（第一层）
    private var modeChips: some View {
        HStack(spacing: 6) {
            ForEach(CaptureMode.allCases) { option in
                Button {
                    voice.suspend()
                    withAnimation(reduceMotion ? nil : motion) { mode = option; errorMessage = nil }
                    DispatchQueue.main.async { focusedPrimary = true }
                } label: {
                    Text(option.rawValue)
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(mode == option ? .white : secondaryText)
                        .padding(.horizontal, 14)
                        .frame(height: 26)
                        .background(mode == option ? AnyShapeStyle(DS.tint) : AnyShapeStyle(fieldFill),
                                    in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(mode == option ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: 字段样式
    private func field(_ placeholder: String, text: Binding<String>) -> some View {
        TextField(placeholder, text: text)
            .textFieldStyle(.plain)
            .font(.system(size: 13, design: .rounded))
            .padding(.horizontal, 11)
            .frame(height: 34)
            .background(fieldFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(primaryText.opacity(0.07), lineWidth: 1))
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium, design: .rounded))
            .foregroundStyle(tertiaryText)
    }

    // 可展开的次要字段入口（第三层）
    private func expandChip(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : motion) { action() }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                Text(label)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
            }
            .foregroundStyle(DS.tint)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(DS.tint.opacity(0.1), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: 日程表单
    private var dateRow: some View {
            HStack(spacing: 6) {
                DatePicker("日期", selection: $date, displayedComponents: .date)
                    .labelsHidden().datePickerStyle(.field).controlSize(.small)
                    .accessibilityLabel("日程日期")
                Spacer(minLength: 0)
                ForEach(0..<2) { offset in
                    let day = BookCalendar().addingDays(offset, to: Date())
                    chip(label: offset == 0 ? "今天" : "明天",
                         selected: Calendar.current.isDate(day, inSameDayAs: date)) { date = day }
                }
            }

    }

    private var diaryForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let entry = existing {
                Text("续写 · " + entry.displayTitle).font(.headline).lineLimit(1)
                Text(entry.body.suffix(82)).font(VerseFont.light(13)).foregroundStyle(secondaryText).lineLimit(3)
            }
            HStack {
            TextField("写下此刻…", text: $line, axis: .vertical)
                .lineLimit(2...4).font(VerseFont.light(15)).focused($focusedPrimary)
                .textFieldStyle(.plain).padding(10).background(fieldFill, in: RoundedRectangle(cornerRadius: 10))
                micButton
            }
            if let old = existing?.mood, !old.isEmpty {
                Label(old, systemImage: "leaf").font(.callout).foregroundStyle(secondaryText)
            } else {
                Picker("心情", selection: $mood) {
                    ForEach(DiaryMood.all, id: \.self) { Text($0.isEmpty ? "不选择" : $0).tag($0) }
                }
            }
        }
    }

    private var micButton: some View {
        Button { voice.toggle() } label: {
            Image(systemName: voice.busy ? "stop.circle.fill" : "mic.fill")
                .foregroundStyle(voice.busy ? Color.red : DS.tint)
                .font(.system(size: 16)).frame(width: 26, height: 26).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(saved || voice.parsing || voice.phase == .ending)
        .accessibilityLabel(voice.busy ? "停止录音" : "语音录入")
        .help(voice.busy ? "停止录音" : "本机普通话识别")
    }

    private func mergeVoice(_ text: String) {
        controller.modified = true
        if mode == .diary {
            line += (line.isEmpty || line.last?.isPunctuation == true ? "" : "，") + text
            return
        }
        let fresh = sentence.isEmpty
        sentence += (fresh ? "" : " ") + text
        guard fresh, voice.allowModel, voice.modelEnabled, title.isEmpty, amountText.isEmpty,
              startText.isEmpty, endText.isEmpty, ledgerNote.isEmpty, note.isEmpty else {
            recognize(protect:true); return
        }
        let base = key, initial = mode, flow = direction, group = category
        let input = "今天 " + BookCalendar().day(Date()) + "，选中日 " + base + "，口述：" + text
        voice.parsing = true
        let requestID = voice.token
        voice.message = "正在理解口述…"
        voice.lookup = Task { @MainActor in
            guard !Task.isCancelled else { return }
            var reply: VoicePreview?
            do {
                let raw: String
                if voice.simulated { raw = voice.fixture ?? "" }
                else {
                    let connection = try ProfileStore().connection()
                    raw = try await ModelClient().complete(connection,instructions:VoicePreview.instructions,input:input)
                }
                let json = raw.replacingOccurrences(of:"```json",with:"").replacingOccurrences(of:"```",with:"")
                reply = try JSONDecoder().decode(VoicePreview.self,from:Data(json.utf8))
            } catch {}
            guard !Task.isCancelled else { return }
            complete(reply)
        }
        func complete(_ reply: VoicePreview?) {
            voice.cancelPreview()
            guard !saved, sentence == text, key == base, mode == initial, direction == flow, category == group,
                  title.isEmpty, amountText.isEmpty, startText.isEmpty, endText.isEmpty, ledgerNote.isEmpty, note.isEmpty else {
                voice.message = "已保留手动修改，请核对后保存。"
                if sentence == text { previewed = text }
                return
            }
            guard let reply else {
                recognize(protect:true)
                if voice.message.isEmpty { voice.message = "模型不可用，已用本机规则，请核对。" }
                return
            }
            previewed = text
            voice.message = "口述有歧义，请核对原话并手动填写。"
            guard let d = BookCalendar().date(for:reply.day), BookCalendar().day(d) == reply.day,
                  !reply.title.trimmed.isEmpty else { return }
            switch reply.kind {
            case "schedule":
                let from = reply.time ?? "", to = reply.end ?? ""
                for value in [from,to] where !value.isEmpty {
                    guard let n = Self.parseMinutes(value), Appointment.timeLabel(n) == value else { return }
                }
                guard to.isEmpty || (!from.isEmpty && from != to) else { return }
                mode = .schedule; title = reply.title; startText = from; endText = to; showEnd = !to.isEmpty
                note = reply.note ?? ""; showNote = !note.isEmpty
            case "income","expense":
                guard let amount = reply.amount, let cents = Self.parseCents(amount), cents > 0 else { return }
                let local = LocalCapture.parse(text,base:date)
                if let dir = local.direction, !local.amount.isEmpty,
                   (Self.parseCents(local.amount) != cents || (dir == .expense) != (reply.kind == "expense")) { return }
                mode = .ledger; direction = reply.kind == "income" ? .income : .expense
                amountText = amount
                category = categories.contains(reply.category ?? "") ? reply.category! : "其他"
                ledgerNote = (reply.note ?? "").isEmpty ? reply.title : reply.note!
                showLedgerNote = true
            default: return
            }
            date = d; errorMessage = nil
            voice.message = "模型已填入，请核对后保存。"
        }
        Task { @MainActor [weak voice] in
            try? await Task.sleep(nanoseconds:12_000_000_000)
            if let voice, voice.parsing, voice.token == requestID { complete(nil) }
        }
    }

    private func recognize(protect: Bool = false) {
        guard !sentence.isEmpty else { return }
        let value = LocalCapture.parse(sentence, base: date)
        if value.uncertain {
            voice.message = "日期或金额不明确，请修改原话或手动填写。"
            previewed = sentence
            return
        }
        voice.message = ""
        if protect && (!title.isEmpty || !amountText.isEmpty || !startText.isEmpty || !ledgerNote.isEmpty || !note.isEmpty || !endText.isEmpty) {
            voice.message = "已保留手填内容。点识别图标可重新填入。"
            previewed = sentence
            return
        }
        date = value.date
        previewed = sentence
        errorMessage = nil
        if let flow = value.direction {
            mode = .ledger
            direction = flow
            amountText = value.amount
            category = value.category
            ledgerNote = value.title
            showLedgerNote = true
        } else {
            mode = .schedule
            title = value.title
            startText = value.minutes.map(Appointment.timeLabel) ?? ""
            showEnd = false
        }
        DispatchQueue.main.async { focusedPrimary = true }
    }

    private var scheduleForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            field("日程名称", text: $title)
                .focused($focusedPrimary)

            // 时间：开始必填位（留空 = 全天）；结束时间按需展开
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    fieldLabel("开始时间")
                    field("09:00", text: $startText)
                }
                if showEnd {
                    VStack(alignment: .leading, spacing: 4) {
                        fieldLabel("结束时间")
                        field("10:00", text: $endText)
                            .transition(.opacity.combined(with: .move(edge: .trailing)))
                    }
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        fieldLabel(" ")
                        expandChip("plus", "结束时间") { showEnd = true }
                    }
                }
            }

            if showNote {
                field("备注", text: $note)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            } else {
                expandChip("plus", "备注") { showNote = true }
            }
        }
    }

    // MARK: 账目表单
    private var ledgerForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("当日支出  " + money(Totals(ledger.entries.filter { $0.day == key }).expense))
                .font(.caption).foregroundStyle(secondaryText)
            // 金额：主字段，¥ 前缀
            HStack(spacing: 6) {
                Text("¥")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(tertiaryText)
                TextField("0.00", text: $amountText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .focused($focusedPrimary)
            }
            .padding(.horizontal, 11)
            .frame(height: 38)
            .background(fieldFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(primaryText.opacity(0.07), lineWidth: 1))

            // 方向：支出 / 收入
            HStack(spacing: 6) {
                fieldLabel("方向")
                chip(label: "支出", selected: direction == .expense, tint: DS.expense) {
                    direction = .expense; category = "餐饮"
                }
                chip(label: "收入", selected: direction == .income, tint: DS.income) {
                    direction = .income; category = "工资"
                }
                Spacer(minLength: 0)
            }

            // 分类：预设一键选（自适应网格自动换行，避免胶囊被压缩成省略号）
            fieldLabel("分类")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 58), spacing: 5)],
                      alignment: .leading, spacing: 5) {
                ForEach(categories, id: \.self) { c in
                    chip(label: c, selected: category == c, fill: true) {
                        category = c
                    }
                }
            }

            if showLedgerNote {
                field("备注", text: $ledgerNote)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            } else {
                expandChip("plus", "备注") { showLedgerNote = true }
            }
        }
    }

    // 小胶囊选择块
    private func chip(label: String, selected: Bool, tint: Color = DS.tint,
                      fill: Bool = false, action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: DS.Motion.quick)) { action() }
        } label: {
            Text(label)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(selected ? tint : secondaryText)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .frame(maxWidth: fill ? .infinity : nil)
                .background(selected ? tint.opacity(0.14) : fieldFill, in: Capsule())
                .overlay(Capsule().strokeBorder(selected ? tint.opacity(0.4) : .clear, lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: 保存
    private var saveButton: some View {
        Button {
            save()
        } label: {
            Text(needsPreview ? "识别并预览" : (mode == .diary && existing != nil ? "追加到日记" : "保存"))
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background(DS.tint, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.defaultAction)
        .disabled(voice.busy || voice.parsing || saved)
        .accessibilityLabel("保存")
    }

    // 保存成功的瞬时反馈：勾选圆浮起，随即自动关闭
    private var savedBadge: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(paper)
            .overlay(
                VStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 34, weight: .medium))
                        .foregroundStyle(DS.tint)
                    Text("已保存")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(secondaryText)
                }
            )
            .transition(.opacity)
    }

    private var needsPreview: Bool { mode != .diary && !sentence.isEmpty && previewed != sentence }
    private func save() {
        guard !voice.busy, !voice.parsing else { return }
        if needsPreview { recognize(); return }
        guard !saved else { return }
        do {
            let calendar = BookCalendar()
            switch mode {
            case .schedule:
                let trimmed = title.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty else {
                    errorMessage = "请输入日程名称。"
                    return
                }
                let start = Self.parseMinutes(startText)
                let end = showEnd ? Self.parseMinutes(endText) : nil
                if showEnd && endText.isEmpty { errorMessage = "结束时间未填写。"; return }
                if showEnd && end == nil { errorMessage = "结束时间格式应为 HH:MM。"; return }
                if !startText.isEmpty && start == nil { errorMessage = "开始时间格式应为 HH:MM。"; return }
                if end != nil, start == nil {
                    errorMessage = "设置了结束时间时，开始时间不能为空。"
                    return
                }
                if let start, let end, start == end {
                    errorMessage = "开始时间和结束时间需要不同。"
                    return
                }
                if var item = editing {
                    item.day = calendar.day(date)
                    item.title = trimmed
                    item.minutes = start
                    item.endMinutes = end
                    item.note = note
                    if let original = editing {
                        try schedule.replace(original, with: item)
                        if original.day != item.day { controller.remember(original, item) }
                    }
                } else {
                    let day = calendar.day(date)
                    try schedule.upsert(Appointment(day: day, title: trimmed,
                                                    minutes: start, endMinutes: end, note: note))
                }
            case .ledger:
                guard let cents64 = Self.parseCents(amountText).map(Int64.init) else {
                    errorMessage = "请输入大于 0 的金额，例如 12.50。"
                    return
                }
                try ledger.upsert(Entry(day: key, direction: direction,
                                        cents: cents64, category: category, note: ledgerNote))
            case .diary:
                guard !NSApp.windows.contains(where: { $0.attachedSheet != nil }) else { throw CaptureError.editing }
                try diary.appendLine(line, day: key, mood: mood)
            }
            voice.saved = true
            controller.modified = false
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { saved = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { onClose() }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // "9" / "9:30" / "09:05" → 分钟数；非法返回 nil
    static func parseMinutes(_ text: String) -> Int? {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return nil }
        let comps = t.split(separator: ":").compactMap { Int($0) }
        switch comps.count {
        case 1:
            let h = comps[0]
            return (0..<24).contains(h) ? h * 60 : nil
        case 2:
            let h = comps[0], m = comps[1]
            return (0..<24).contains(h) && (0..<60).contains(m) ? h * 60 + m : nil
        default:
            return nil
        }
    }

    // "12.5" / "¥12.50" → 分
    static func parseCents(_ text: String) -> Int? {
        let t = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "¥", with: "")
        return (try? parseAmount(t)).map(Int.init)
    }
}

// MARK: - 小组件根视图
struct MiniRootView: View {
    @ObservedObject var controller: MiniController
    @ObservedObject var ledger: Ledger
    @ObservedObject var schedule: ScheduleBook
    @ObservedObject private var theme = ThemeStore.shared
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private var reduceMotion: Bool { systemReduceMotion || controller.testReduceMotion }

    @State private var hitFrames: [String:CGRect] = [:]
    @State private var dragging: Appointment?
    @State private var dropDay: String?
    @State private var month: Date = BookCalendar().monthStart(Date())
    @State private var now = Date()
    private var chosenDay: String { calendar.day(controller.selected) }
    private func select(_ date: Date) {
        controller.selected = date
        month = calendar.monthStart(date)
    }
    // 展开进度 0→1：月历部分的动画变量。卡片高度由它插值，窗口只在首尾瞬时调整。
    @State private var reveal: CGFloat = 0
    // 日程行尾的编辑按钮：展开态才出现，点击弹出编辑卡片
    private func editPencil(_ item: Appointment) -> some View {
        GeometryReader { geo in
            Button {
                let local = geo.frame(in: .global)
                if let panel = controller.panelForTesting {
                    let x = panel.frame.minX + local.minX
                    let bottom = panel.frame.maxY - local.maxY
                    controller.quickAddAnchor = CGRect(x: x, y: bottom,
                                                       width: local.width, height: local.height)
                }
                controller.toggleEditAppointment(item)
            } label: {
                Image(systemName: "pencil")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(secondaryText)
                    .frame(width: 20, height: 20)
                    .background(bentoFill, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("编辑 \(item.title)")
        }
        .frame(width: 20, height: 20)
    }

    // 日程展开进度 0→1：由右下角小箭头独立控制，只滑日程、不动日历
    @State private var agendaReveal: CGFloat = 0
    // 收起动画落位后的窗口回缩任务（可取消，避免连点竞态）
    @State private var pendingSnap: DispatchWorkItem?

    private var expanded: Bool { reveal > 0.5 }

    private var calendar: BookCalendar { BookCalendar() }
    private var isDark: Bool { theme.mode == .noir }

    private var primaryText: Color { isDark ? .white : Color(red: 0.13, green: 0.14, blue: 0.16) }
    private var secondaryText: Color { isDark ? .white.opacity(0.6) : Color(red: 0.46, green: 0.47, blue: 0.50) }
    private var tertiaryText: Color { isDark ? .white.opacity(0.42) : Color(red: 0.62, green: 0.63, blue: 0.65) }
    private var hairline: Color { isDark ? Color.white.opacity(0.11) : Color.black.opacity(0.07) }
    // 便当盒浅底：再调浅一档，让白色磨砂卡片更通透（原 0.035 灰感偏重）
    private var bentoFill: Color { isDark ? Color.white.opacity(0.03) : Color.black.opacity(0.018) }

    private var motion: Animation? {
        // 减速收尾（ease-out）：起步轻、末端缓，像抽屉慢慢滑开而不是弹开
        reduceMotion ? nil : .timingCurve(0.22, 0.61, 0.36, 1, duration: 0.55)
    }


    var body: some View {
        // 最底层：铺满整个窗口的透明层。窗口是瞬时放大的透明画布，
        // 卡片之外的区域若没有视图覆盖，会残留上一帧的像素——
        // 看起来就是「闪现的正方形/重影」。这层保证窗口每个像素
        // 每帧都被明确绘制（alpha=0 即擦除）。
        Color.clear
            .overlay(alignment: .topLeading) {
                card
            }
            .onAppear { syncAgendaHeight(); applyAssistantGrid() }
            .onChange(of: controller.assistantGrid?.id) { _,_ in applyAssistantGrid() }
            .onChange(of: dateGrow) { _, _ in syncAgendaHeight() }
            .onChange(of: agendaCount) { _, _ in syncAgendaHeight() }
            .onReceive(Timer.publish(every: 15, on: .main, in: .common).autoconnect()) { tick in
                if chosenDay == todayKey && calendar.day(tick) != todayKey { select(tick) }
                now = tick
            }
            .onChange(of: chosenDay) { _, _ in
                if !expanded || calendar.monthStart(controller.selected) != month { select(controller.selected) }
            }
            .onChange(of: expanded) { _, open in
                if !open { select(controller.selected) }
            }
            .alert("无法修改日程", isPresented: Binding(get: { controller.issue != nil },
                set: { if !$0 { controller.issue = nil } })) {
                Button("好") { controller.issue = nil }
            } message: { Text(controller.issue ?? "") }
    }

    // 圆角卡片：透明画布上的真正主角。
    // 高度不显式声明，由内容（两个插值视口）自然撑出 ——
    // 显式 frame 会让 NSHostingView 的命中测试失准（日期按钮吞掉拖动手势），
    // 内容撑高则与 v44 已验证的命中行为一致。
    private var card: some View {
        ZStack(alignment: .topLeading) {
            // 便当盒：大圆角 + 不透明纸白原色（看似通透、实则不透桌面），
            // 细白描边维持浮在桌面上方的层次感。必须显式跟随 cardHeight——
            // 否则 shape 会吃满窗口提议，展开瞬间背景就全高、收起时背景不收缩
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(paper)
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(isDark ? Color.white.opacity(0.14) : Color.white.opacity(0.8),
                                      lineWidth: 1)
                )
                .frame(height: cardHeight)

            VStack(alignment: .leading, spacing: 0) {
                topBar
                    .padding(.horizontal, 12)
                    .padding(.top, 8)

                weekStrip
                    .padding(.horizontal, 14)
                    .padding(.top, 3)

                Divider().background(hairline).padding(.top, 6).padding(.horizontal, 14)

                agendaRow
                    .padding(.horizontal, 14)
                    .padding(.top, 6)

                // 固定底部留白：让卡片自然高度恰好等于 compact/expanded 基准，
                // 窗口 snap 后与卡片严丝合缝，不留透明区
                Color.clear.frame(height: 8)
            }
            .frame(maxWidth: .infinity)
        }
        .foregroundStyle(primaryText)
        // 圆角裁切挂在卡片层：底边滑到哪，圆角就跟到哪
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .environment(\.colorScheme, isDark ? .dark : .light)
        // simultaneous：与卡片内的日期/日程按钮并行识别 ——
        // 按住日期拖动也能移动组件，纯点击仍归按钮
        .coordinateSpace(name: "miniCard")
        .onPreferenceChange(MiniFrames.self) { hitFrames = $0 }
        .simultaneousGesture(dragGesture)
        // 触控板双指点击（= 右键 / 辅助点击）弹出菜单，可从桌面移除小组件。
        // 菜单里保留文字：菜单项需要明确语义，与"图标按钮去文字"并不冲突。
        .contextMenu {
            Button("Rising 助手…") { controller.invoke(3) }
            Button { controller.search() } label: {
                Label("搜索日程", systemImage: "magnifyingglass")
            }
            Divider()
            Button(role: .destructive) {
                controller.hide()
            } label: {
                Label("从桌面移除小组件", systemImage: "rectangle.on.rectangle.slash")
            }
        }
    }

    // 按住面板任意空白处拖动即可移动。
    // 位移一律由「鼠标屏幕绝对坐标 − 按下时的锚点」算出，
    // 不使用 SwiftUI 的 translation（视图坐标系会随窗口移动而漂移，导致滞后与颤抖）。
    private func destination(at point: CGPoint) -> String? {
        guard let frame = hitFrames["dates"], frame.contains(point) else { return nil }
        return hitFrames.first { $0.key.count == 10 && $0.value.contains(point) }?.key
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named("miniCard"))
            .onChanged { value in
                if !controller.didDrag, hitFrames["list"]?.contains(value.startLocation) == true {
                    dragging = schedule.on(chosenDay).first { hitFrames[$0.id.uuidString]?.contains(value.startLocation) == true }
                }
                if dragging != nil {
                    controller.didDrag = true
                    dropDay = destination(at: value.location)
                } else { controller.dragToCurrentMouse() }
            }
            .onEnded { value in
                if let item = dragging {
                    if let key = destination(at: value.location) {
                        var copy = item
                        copy.day = key
                        controller.moveItem(item, to: copy)
                    }
                    dragging = nil
                    dropDay = nil
                } else { controller.endDrag() }
            }
    }

    private func capture(_ mode: CaptureMode, on date: Date) {
        controller.selected = date
        controller.quickAddAnchor = nil
        controller.showQuickAdd(mode)
    }

    private func toggleExpanded() {
        let start = cardHeight                    // 改状态前记录动画起点
        let next: CGFloat = reveal > 0.5 ? 0 : 1
        let end = steadyHeight(r: next, a: agendaReveal)
        // 画布瞬时撑到动画全程的最大高度（无动画，用户看不见），卡片随后平滑滑动
        controller.snapHeight(max(start, end))
        withAnimation(motion) { reveal = next }
        scheduleSnap(end)
    }

    // 小箭头：只滑日程，日历保持不动
    private func toggleAgenda() {
        let start = cardHeight
        let next: CGFloat = agendaReveal > 0.5 ? 0 : 1
        let end = steadyHeight(r: reveal, a: next)
        controller.snapHeight(max(start, end))
        withAnimation(motion) { agendaReveal = next }
        scheduleSnap(end)
    }

    private func scheduleSnap(_ height: CGFloat) {
        pendingSnap?.cancel()
        let work = DispatchWorkItem { controller.snapHeight(height) }
        pendingSnap = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (reduceMotion ? 0.05 : 0.62), execute: work)
    }

    private var monthName: String {
        let names = ["January","February","March","April","May","June",
                     "July","August","September","October","November","December"]
        return names[calendar.calendar.component(.month, from: month) - 1]
    }

    private func monthArrow(_ step: Int) -> some View {
        let label = step < 0 ? "上个月" : "下个月"
        return Button {
            guard !controller.didDrag,
                  let next = calendar.calendar.date(byAdding: .month, value: step, to: controller.selected) else { return }
            select(next)
        } label: {
            Image(systemName: step < 0 ? "chevron.left" : "chevron.right")
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(secondaryText)
                .frame(width: 20, height: 26).contentShape(Rectangle())
        }.buttonStyle(.plain).help(label).accessibilityLabel(label)
    }

    private func titleButton(monthly: Bool) -> some View {
        let undo = controller.undoMove
        let hint = undo != nil ? "撤销改期" : "回到今天"
        return Button {
            guard !controller.didDrag else { return }
            if let change = undo {
                controller.undoMove = nil
                do { try schedule.replace(change.after, with: change.before) }
                catch { controller.issue = error.localizedDescription }
            } else { select(Date()) }
        } label: {
            HStack(spacing: 6) {
                if !monthly { RixinIcon(size: 24) }
                VStack(alignment: monthly ? .center : .leading, spacing: 0) {
                    Text(monthly ? monthName : "Rising")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .lineLimit(1).minimumScaleFactor(0.72)
                        .contentTransition(.opacity)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: monthName)
                    if monthly || chosenDay != todayKey || undo != nil {
                        HStack(spacing: 2) {
                            if undo != nil || chosenDay != todayKey { Image(systemName: "arrow.uturn.left") }
                            Text(undo != nil ? "撤销" : (monthly ? chosenDay : String(chosenDay.suffix(5))))
                        }.font(.system(size: 9, design: .rounded))
                        .foregroundStyle(chosenDay == todayKey && undo == nil ? secondaryText : DS.tint)
                        .lineLimit(1).minimumScaleFactor(0.7)
                    }
                }
            }.frame(maxWidth: .infinity, alignment: monthly ? .center : .leading).frame(height: 26)
            .contentShape(Rectangle())
        }.buttonStyle(.plain).help(hint).accessibilityLabel((monthly ? monthName : "Rising") + " " + chosenDay + " " + hint)
    }

    private var topBar: some View {
        HStack(spacing: 7) {
            ZStack {
                titleButton(monthly: false)
                    .opacity(1 - reveal).offset(y: reduceMotion ? 0 : -6 * reveal)
                    .allowsHitTesting(!expanded).accessibilityHidden(expanded)
                HStack(spacing: 0) {
                    monthArrow(-1)
                    titleButton(monthly: true)
                    monthArrow(1)
                }
                .opacity(reveal).offset(y: reduceMotion ? 0 : 6 * (1 - reveal))
                .allowsHitTesting(expanded).accessibilityHidden(!expanded)
            }
            .frame(maxWidth: .infinity).frame(height: 26).clipped()
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: expanded)
            Button {
                toggleExpandAll()
            } label: {
                expandAllIcon
                    .foregroundStyle(secondaryText)
                    .frame(width: 24, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(allOpen ? "全部收起" : "全部展开")
            GeometryReader { geo in
                iconButton("plus.circle", label: "快速添加") {
                    // SwiftUI 的 .global 即窗口坐标（原点左上、y 向下），换算成 AppKit 屏幕坐标
                    let local = geo.frame(in: .global)
                    if let panel = controller.panelForTesting {
                        let x = panel.frame.minX + local.minX
                        let bottom = panel.frame.maxY - local.maxY
                        controller.quickAddAnchor = CGRect(x: x, y: bottom,
                                                           width: local.width, height: local.height)
                    }
                    controller.toggleQuickAdd()
                }
            }
            .frame(width: 24, height: 26)
            iconButton("macwindow", label: "打开完整窗口") {
                controller.openFull()
            }
        }
        .frame(height: 26)
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityHint("按住并拖动可移动小组件")
    }

    // 月历与日程是否全部展开
    private var allOpen: Bool { reveal > 0.5 && agendaReveal > 0.5 }

    // 双 chevron：线条简单、方向明确（往下拉开 = 展开全部）。
    // 收起时整组平滑旋转 180°，与日程小箭头的旋转语言一致。
    private var expandAllIcon: some View {
        VStack(spacing: 0) {
            Image(systemName: "chevron.down")
            Image(systemName: "chevron.down")
        }
        .font(.system(size: 7, weight: .semibold))
        .rotationEffect(.degrees(allOpen ? 180 : 0))
    }

    // 顶栏左侧按钮：月历与日程一起展开 / 一起收起
    private func applyAssistantGrid() {
        guard let request = controller.assistantGrid else { return }
        select(controller.selected)
        let target: CGFloat = request.open ? 1 : 0
        let end = steadyHeight(r:target,a:target)
        controller.snapHeight(max(cardHeight,end))
        withAnimation(motion) { reveal = target; agendaReveal = target }
        scheduleSnap(end)
    }

    private func toggleExpandAll() {
        let target: CGFloat = allOpen ? 0 : 1
        let start = cardHeight
        let end = steadyHeight(r: target, a: target)
        controller.snapHeight(max(start, end))
        withAnimation(motion) { reveal = target; agendaReveal = target }
        scheduleSnap(end)
    }

    private func iconButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(secondaryText)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // 今日在「周一开头」周序中的位置（0=一 … 6=日）
    private var todayWeekdayIndex: Int {
        let wd = Calendar.current.component(.weekday, from: Date()) // 1=日 … 7=六
        return (wd + 5) % 7
    }
    private func isTodayWeekday(_ w: String) -> Bool {
        let names = ["一", "二", "三", "四", "五", "六", "日"]
        guard let i = names.firstIndex(of: w) else { return false }
        return i == todayWeekdayIndex
    }

    // 星期行固定，日期网格套视口裁切：视口高度随 reveal 插值
    // （折叠=1行，展开=自然周数），与卡片底边下滑完全同步，逐行露出整月。
    private var weekStrip: some View {
        VStack(spacing: 6) {
            HStack(spacing: 0) {
                ForEach(["一", "二", "三", "四", "五", "六", "日"], id: \.self) { w in
                    // 与主界面日历同一套配色规则：今日蓝字白圆片，周末强调色，
                    // 工作日深色正文（0.28 灰，浅底对比度约 9:1）——
                    // 原 tertiaryText(0.62) 在灰底上只有约 2.8:1，太淡看不清。
                    Text(w)
                        .font(.system(size: 11, weight: isTodayWeekday(w) ? .semibold : .medium, design: .rounded))
                        .foregroundStyle(
                            isTodayWeekday(w) ? DS.tint :
                            (w == "六" || w == "日" ? DS.tint :
                             (isDark ? .white.opacity(0.75) : Color(red: 0.28, green: 0.29, blue: 0.31)))
                        )
                        .frame(maxWidth: .infinity, minHeight: 20, maxHeight: 20)
                        .background {
                            // 今日：白色小圆片浮起，Apple 日历的经典手法
                            if isTodayWeekday(w) {
                                Circle()
                                    .fill(Color.white)
                                    .frame(width: 20, height: 20)
                                    .shadow(color: .black.opacity(0.08), radius: 1.5, y: 1)
                            }
                        }
                }
            }
            // 不铺灰底，只在下沿留一条极细浅线分隔星期与日期，干净又层次分明
            .overlay(alignment: .bottom) {
                Rectangle().fill(hairline).frame(height: 0.5)
            }

            let days = visibleDays
            VStack(spacing: 3) {
                ForEach(Array(stride(from: 0, to: days.count, by: 7)), id: \.self) { start in
                    let row = CGFloat(start / 7)
                    HStack(spacing: 0) {
                        ForEach(days[start..<min(start + 7, days.count)], id: \.self) { date in
                            if expanded && calendar.monthStart(date) != month {
                                Color.clear.frame(maxWidth: .infinity).allowsHitTesting(false).accessibilityHidden(true)
                            } else { dayCell(date) }
                        }
                    }
                    // 关键守卫：视口 .clipped() 只裁绘制、不裁命中——
                    // 折叠时点分隔线附近会「穿透」点中下一行日期、把月份跳走。
                    // 只有已露出（哪怕部分露出）的行才允许响应点击。
                    .allowsHitTesting(row * 32 < dateViewportHeight - 0.5)
                }
            }
            .frame(height: dateViewportHeight, alignment: .top)
            .miniFrame("dates")
            .clipped()
        }
    }

    // 卡片自然高度的「非内容」部分：顶栏(8+26) + 星期(3+20) + 周日间距6
    // + 分隔线(6+1) + 日程上边距6 + 日程行26 + 底部留白8 = 110
    // 改动这些 padding 时必须同步此常量，否则窗口 snap 与卡片高度错缝
    private let chromeHeight: CGFloat = 110
    // 注意：chromeHeight 依赖底布局 padding 与 agendaItemHeight(26)+底部留白(10)，
    // 改动它们必须同步此常量
    private let agendaItemHeight: CGFloat = 26
    private let agendaItemPitch: CGFloat = 30
    // 展开后小箭头独占的窄行高度：压紧留白，只留箭头本身，避免空旷
    private let arrowNarrowHeight: CGFloat = 14

    // 日期视口：折叠只露当前周一行；展开逐行露出全部（基准跟随把手缩放）
    private var dateGrow: CGFloat { CGFloat(calendar.dates(in: month).count / 7 - 1) * 32 }

    private var dateViewportHeight: CGFloat {
        (controller.compactHeight - chromeHeight) + dateGrow * reveal
    }

    private var visibleDays: [Date] {
        if expanded { return calendar.dates(in: month) }
        let selected = controller.selected
        let offset = (calendar.calendar.component(.weekday, from: selected) + 5) % 7
        return (0..<7).map { calendar.addingDays($0 - offset, to: selected) }
    }

    private func dayCell(_ date: Date) -> some View {
        let key = calendar.day(date)
        let inMonth = calendar.monthStart(date) == calendar.monthStart(month)
        let isToday = key == todayKey
        let isChosen = key == chosenDay
        let items = appointments(on: key)
        return Button {
            guard !controller.didDrag else { return }
            let twice = controller.clickCount == 2 && calendar.day(controller.selected) == key
            controller.selected = date
            if twice {
                controller.quickAddAnchor = nil
                controller.showQuickAdd()
            }
        } label: {
            VStack(spacing: 1) {
                Text(String(calendar.calendar.component(.day, from: date)))
                    .font(.system(size: 12, weight: (isChosen || isToday) ? .semibold : .regular, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(isChosen ? .white : (isToday ? DS.tint : (inMonth ? primaryText : tertiaryText)))
                    .frame(maxWidth: .infinity, minHeight: 24, maxHeight: 24)
                    // 选中=蓝色实心圆圈；今天未选中=蓝色描边
                    .background(Circle().fill(isChosen ? AnyShapeStyle(DS.tint) : AnyShapeStyle(Color.clear)))
                    .overlay(
                        Circle().strokeBorder(isToday && !isChosen ? DS.tint.opacity(0.65) : Color.clear, lineWidth: 1.2)
                    )
                    .frame(maxWidth: 26)
                HStack(spacing: 1.5) {
                    ForEach(Array(items.prefix(3).enumerated()), id: \.offset) { _, item in
                        Circle()
                            .fill(item.done ? Color.clear : (isChosen ? Color.white : DS.tint))
                            .overlay(Circle().strokeBorder((isChosen ? Color.white : DS.tint).opacity(0.5), lineWidth: 0.6))
                            .frame(width: 3, height: 3)
                    }
                }
                .frame(height: 4)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .miniFrame(key)
        .overlay {
            if dropDay == key {
                RoundedRectangle(cornerRadius: 8).stroke(DS.tint, lineWidth: 2)
                    .background(DS.tint.opacity(0.14)).allowsHitTesting(false)
            }
        }
        .contextMenu {
            Button("新建日程") { capture(.schedule, on: date) }
            Button("记一笔") { capture(.ledger, on: date) }
            Button("写日记") { capture(.diary, on: date) }
            Divider()
            Button("智能规划") { controller.navigate(date, planner: true) }
            Button("在主窗口查看") { controller.navigate(date, planner: false) }
        }
        .help("单击查看，双击新建日程")
        .accessibilityLabel(key)
    }

    private var agendaRow: some View {
        let rows = schedule.on(chosenDay)
        let open = agendaReveal > 0.5
        return VStack(alignment: .leading, spacing: 0) {
            if open && !rows.isEmpty {
                Text("\(rows.count) 条日程")
                    .font(.system(size: 10)).foregroundStyle(secondaryText)
                    .frame(height: arrowNarrowHeight).padding(.bottom, 2)
            }
            if open && !rows.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(rows) { item in agendaLine(item, compact: false) }
                    }
                }
                .scrollDisabled(rows.count <= 6)
                .id(chosenDay)
            } else if let next = MiniAgenda.next(rows, now: now) {
                agendaLine(next, compact: true)
            } else {
                Text(rows.isEmpty ? (chosenDay == todayKey ? "今天没有安排" : "当天没有安排") : "全部完成")
                    .font(.system(size: 13, design: .rounded)).foregroundStyle(secondaryText)
                    .frame(height: agendaItemHeight)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: agendaViewportHeight, alignment: .top)
        .miniFrame("list")
        .clipped()
        .overlay(alignment: .topTrailing) { agendaToggle }
    }

    private func agendaLine(_ item: Appointment, compact: Bool) -> some View {
        HStack(spacing: 6) {
            agendaCircle(item)
            if let m = item.minutes {
                let left = m - MiniAgenda.minute(now)
                if compact && chosenDay == todayKey && (1...60).contains(left) {
                    Text("\(left)分钟后").font(.system(size: 11, weight: .medium)).foregroundStyle(DS.tint)
                } else { timeText(m) }
            }
            Button {
                guard !controller.didDrag else { return }
                controller.quickAddAnchor = CGRect(origin: NSEvent.mouseLocation, size: .zero)
                controller.showEditAppointment(item)
            } label: {
                Text(item.title)
                    .font(.system(size: 13, design: .rounded))
                    .foregroundStyle(item.done ? secondaryText : primaryText)
                    .strikethrough(item.done).lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("单击编辑，拖到日期改期 · " + item.title)
            .miniFrame(item.id.uuidString)
            .opacity(dragging?.id == item.id ? 0.5 : 1)
            if compact { Color.clear.frame(width: 22) } else { editPencil(item) }
        }
        .frame(height: agendaItemHeight)
        .contentShape(Rectangle())
        .contextMenu {
            Button("编辑") { controller.showEditAppointment(item) }
            Button(item.done ? "取消完成" : "标记完成") {
                do { try schedule.toggleDone(item) } catch { controller.issue = error.localizedDescription }
            }
            Button("复制日程") {
                var copy = item
                copy.id = UUID()
                copy.done = false
                do { try schedule.upsert(copy) } catch { controller.issue = error.localizedDescription }
            }
            Divider()
            if item.minutes != nil {
                ForEach([15, 60], id: \.self) { delta in
                    Button(delta == 15 ? "推迟 15 分钟" : "推迟 1 小时") {
                        if let moved = MiniAgenda.delayed(item, by: delta) {
                            controller.moveItem(item, to: moved)
                        }
                    }
                }
            }
            Button("移至明天") {
                var moved = item
                moved.day = calendar.day(calendar.addingDays(1, to: Date()))
                controller.moveItem(item, to: moved)
            }
            Button("选择其他日期…") {
                controller.quickAddAnchor = CGRect(origin: NSEvent.mouseLocation, size: .zero)
                controller.showEditAppointment(item)
            }
            Divider()
            Menu("删除日程") {
                Button("确认删除", role: .destructive) {
                    do {
                        guard schedule.items.contains(item) else { throw ScheduleError.changed }
                        try schedule.remove(item)
                    } catch { controller.issue = error.localizedDescription }
                }
            }
        }
    }

    private func agendaCircle(_ item: Appointment) -> some View {
        Button {
            guard !controller.didDrag else { return }
            do { try schedule.toggleDone(item) } catch { controller.issue = error.localizedDescription }
        } label: {
            Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 15))
                .foregroundStyle(item.done ? DS.tint : tertiaryText)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.done ? "取消完成 \(item.title)" : "标记完成 \(item.title)")
    }

    private func timeText(_ minutes: Int) -> some View {
        Text(Appointment.timeLabel(minutes))
            .font(.system(size: 13, weight: .semibold, design: .rounded))
            .foregroundStyle(DS.tint)
    }

    // 视口最多六行，其余可滚动。
    private var agendaCount: Int {
        min(schedule.on(chosenDay).count, 6)
    }

    // 展开时日程区增长量：箭头窄行(含间距) + (实际条数 - 1) × 行距
    private var agendaGrow: CGFloat {
        let count = agendaCount
        guard count > 0 else { return 0 }
        return (arrowNarrowHeight + 2) + CGFloat(count - 1) * agendaItemPitch
    }

    // 日程数变化时同步窗口：若日程已展开（或整月展开），画布跟随新高度
    private func syncAgendaHeight() {
        let target = steadyHeight(r: reveal, a: agendaReveal)
        if expanded || agendaReveal > 0.5 { pendingSnap?.cancel(); controller.snapHeight(target) }
    }

    // 日程视口：折叠只露一条；由 agendaReveal 独立驱动逐条放出
    private var agendaViewportHeight: CGFloat {
        agendaItemHeight + agendaGrow * agendaReveal
    }

    // 卡片高度插值：日历与日程两项独立增长，与两视口内容严格等量
    private var cardHeight: CGFloat {
        steadyHeight(r: reveal, a: agendaReveal)
    }

    // 目标稳态高度（按 reveal / agendaReveal 的目标值组合）
    private func steadyHeight(r: CGFloat, a: CGFloat) -> CGFloat {
        controller.compactHeight + dateGrow * r + agendaGrow * a
    }

    // 右下角小箭头：点击只向下滑出/收起日程，日历保持不动
    private var agendaToggle: some View {
        Button {
            toggleAgenda()
        } label: {
            // 固定一个向下 chevron，随日程状态平滑旋转 180°：
            // 比瞬间换图标的过渡更连续、优雅（Apple 常用手法）
            Image(systemName: "chevron.down")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(secondaryText)
                .rotationEffect(.degrees(agendaReveal > 0.5 ? 180 : 0))
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(agendaReveal > 0.5 ? "收起日程" : "展开日程")
    }

    // MARK: 数据
    private var todayKey: String { calendar.day(now) }
    private func appointments(on key: String) -> [Appointment] {
        schedule.items.filter { $0.day == key }.sorted { ($0.minutes ?? 0) < ($1.minutes ?? 0) }
    }
}

// MARK: - 自测：小组件拖动与按钮可用性
// 用合成鼠标事件走完整事件链，验证「按住能拖动」和「按钮仍可点击」，
// 不依赖人工观察，避免写了守卫却从未真正生效。

private func miniSpin(_ seconds: TimeInterval) {
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
}

/// 走真实命中测试路由的事件投递：NSApp.sendEvent 会先做 hitTest 再发给目标窗口。
/// 这才能验证「用户真实点击时事件是否落到小组件上」。
private func miniSendViaApp(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow, clicks: Int = 1) {
    guard let event = NSEvent.mouseEvent(
        with: type,
        location: point,
        modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber,
        context: nil,
        eventNumber: 0,
        clickCount: clicks,
        pressure: (type == .leftMouseUp || type == .leftMouseDragged) ? 0 : 1
    ) else { return }
    NSApplication.shared.sendEvent(event)
}

// 桌面小组件偏好自测：写入后读回一致，缺省为开，且不影响用户真实偏好
func miniDesktopPreferenceSelfTest() throws {
    struct Bad: Error { let message: String }
    let suite = "rising.mini.selftest.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suite) else { throw Bad(message: "无法创建测试偏好域") }
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

    // 缺省为开（老用户升级后行为不变）
    guard MiniController.desktopVisible(defaults) else { throw Bad(message: "缺省应为显示") }
    // 关闭后读回为关
    MiniController.setDesktopVisible(false, defaults: defaults)
    guard !MiniController.desktopVisible(defaults) else { throw Bad(message: "关闭偏好未生效") }
    // 再打开读回为开
    MiniController.setDesktopVisible(true, defaults: defaults)
    guard MiniController.desktopVisible(defaults) else { throw Bad(message: "开启偏好未生效") }
}

@MainActor func miniInteractionSelfTest() throws {
    struct Bad: Error { let message: String }

    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)

    // 自测实例：不写入用户的位置存档，避免测试坐标污染真实数据
    let controller = MiniController(persistsPosition: false)
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: temp) }
    let ledger = Ledger(file: temp.appendingPathComponent("ledger.json"))
    let book = ScheduleBook(file: temp.appendingPathComponent("schedule.json"))
    controller.testReduceMotion = ProcessInfo.processInfo.environment["RISING_TEST_REDUCE"] == "1"
    controller.testDiary = DiaryBook(file: temp.appendingPathComponent("diary.json"))
    controller.configure(ledger: ledger, schedule: book) {}
    controller.show()
    guard let panel = controller.panelForTesting else {
        struct E: Error {}
        throw E()
    }
    panel.makeKeyAndOrderFront(nil)
    miniSpin(0.3)

    // 自测不得污染用户的位置存档（否则真实 App 启动会跑到测试坐标）
    let savedBefore = UserDefaults.standard.array(forKey: "rising.mini.position") as? [Double]

    // 关键前提：真实使用时小组件面板不是 key 窗口（桌面层非激活面板）。
    // 如果自测把它设成 key，就等于掩盖了真实 bug —— 这里主动验证首击接收能力。
    let acceptsFirst = panel.contentView?.acceptsFirstMouse(for: nil) ?? false
    guard acceptsFirst else {
        throw Bad(message: "面板不接受首次点击：非 key 窗口下第一次点击会被系统吞掉，导致拖不动、按钮点不动")
    }

    // 关键：让小组件处于「非 key」状态 —— 这才是真实使用条件
    panel.resignKey()
    miniSpin(0.1)

    // 注入可控的鼠标位置：真实拖动里鼠标在屏幕上连续移动，
    // 合成事件不会自动带动 NSEvent.mouseLocation，所以这里手动驱动。
    var fakeMouse = NSPoint.zero
    controller.mouseScreenPosition = { fakeMouse }

    panel.setFrameOrigin(NSPoint(x: 300, y: 300))
    miniSpin(0.1)

    // 按下点：面板顶条左侧（屏幕坐标，AppKit 左下原点）
    let pressScreen = NSPoint(x: 300 + 18, y: 300 + panel.frame.height - 24)
    fakeMouse = pressScreen
    miniSendViaApp(.leftMouseDown, at: NSPoint(x: 18, y: panel.frame.height - 24), in: panel)
    miniSpin(0.05)

    // 分多步匀速拖动，逐步记录面板位置：应严格 1:1 跟手，且不得左右抖动
    var samples: [(mouse: NSPoint, origin: NSPoint)] = []
    for step in 1...8 {
        let dx = Double(step) * 10.0
        let dy = Double(step) * 6.0
        fakeMouse = NSPoint(x: pressScreen.x + dx, y: pressScreen.y - dy)
        miniSendViaApp(.leftMouseDragged,
                       at: NSPoint(x: 18 + dx, y: panel.frame.height - 24 - dy),
                       in: panel)
        miniSpin(0.03)
        samples.append((fakeMouse, panel.frame.origin))
    }
    miniSendViaApp(.leftMouseUp, at: NSPoint(x: 18 + 80, y: panel.frame.height - 24 - 48), in: panel)
    miniSpin(0.1)

    // 断言 1：每一帧都必须严格 1:1 跟手（鼠标走多少，面板就走多少）
    for (mouse, origin) in samples {
        let expectedX = 300 + (mouse.x - pressScreen.x)
        let expectedY = 300 + (mouse.y - pressScreen.y)
        let errX = abs(origin.x - expectedX)
        let errY = abs(origin.y - expectedY)
        guard errX < 1.5, errY < 1.5 else {
            throw Bad(message: "拖动不跟手：期望(\(Int(expectedX)),\(Int(expectedY))) 实际(\(Int(origin.x)),\(Int(origin.y))) 误差(\(Int(errX)),\(Int(errY)))")
        }
    }

    // 断言 2：不得左右抖动 —— X 方向必须单调递增，不能来回摆
    var prevX = samples[0].origin.x
    for s in samples.dropFirst() {
        guard s.origin.x >= prevX - 0.5 else {
            throw Bad(message: "拖动出现左右抖动：X 从 \(Int(prevX)) 回退到 \(Int(s.origin.x))")
        }
        prevX = s.origin.x
    }

    // 断言 3：整体确实移动了
    let movedReal = hypot(panel.frame.origin.x - 300, panel.frame.origin.y - 300)
    guard movedReal > 20 else {
        throw Bad(message: "拖动未生效：面板不是 key 窗口时拖不动（moved=\(Int(movedReal))）")
    }

    // ── 端到端：真实光标移动 + 真实事件投递 ──────────────────────
    // 上面用注入的模拟鼠标验证了「算法正确」；这里再验证
    // 「真实光标移动时，NSEvent.mouseLocation 确实被读到」，
    // 避免算法再正确、却因为读不到真实鼠标位置而失效。
    panel.setFrameOrigin(NSPoint(x: 300, y: 300))
    miniSpin(0.15)

    let screenH = NSScreen.main?.frame.height ?? 956
    func toCG(_ p: NSPoint) -> CGPoint { CGPoint(x: p.x, y: screenH - p.y) }

    // 恢复真实鼠标位置来源
    controller.mouseScreenPosition = { NSEvent.mouseLocation }

    let press = NSPoint(x: 300 + 18, y: 300 + panel.frame.height - 24)
    let initialCursor = NSEvent.mouseLocation
    defer { CGWarpMouseCursorPosition(toCG(initialCursor)) }
    CGWarpMouseCursorPosition(toCG(press))
    miniSpin(0.2)

    // 真实按下 + 真实拖动事件（通过 NSApp 路由，含命中测试）
    miniSendViaApp(.leftMouseDown, at: NSPoint(x: 18, y: panel.frame.height - 24), in: panel)
    miniSpin(0.08)

    for step in 1...6 {
        let target = NSPoint(x: press.x + Double(step) * 12, y: press.y - Double(step) * 7)
        CGWarpMouseCursorPosition(toCG(target))
        miniSpin(0.12)
        miniSendViaApp(.leftMouseDragged,
                       at: NSPoint(x: 18 + Double(step) * 12, y: panel.frame.height - 24 - Double(step) * 7),
                       in: panel)
        miniSpin(0.08)
    }
    miniSendViaApp(.leftMouseUp, at: NSPoint(x: 18 + 72, y: panel.frame.height - 24 - 42), in: panel)
    miniSpin(0.15)

    let realMoved = hypot(panel.frame.origin.x - 300, panel.frame.origin.y - 300)
    guard realMoved > 20 else {
        throw Bad(message: "真实光标拖动未生效（moved=\(Int(realMoved)))：mouseScreenPosition 读不到真实鼠标位置")
    }
    print("REAL_CURSOR moved=\(Int(realMoved))")

    // 回拖归位：把光标拖回按下的位置，面板必须精确回到起点。
    // 这条最能暴露「相对累加」实现的漂移 —— 旧实现会停在半路来回甩。
    // 回拖的起点：面板当前顶条上、光标所在处。先把光标挪过去再按下，
    // 保证「事件坐标」与「真实鼠标位置」一致（否则锚点会取到错的值）。
    let backStartLocal = NSPoint(x: 90, y: panel.frame.height - 66)
    let backStartScreen = NSPoint(x: panel.frame.origin.x + backStartLocal.x,
                                  y: panel.frame.origin.y + backStartLocal.y)
    CGWarpMouseCursorPosition(toCG(backStartScreen))
    miniSpin(0.15)
    miniSendViaApp(.leftMouseDown, at: backStartLocal, in: panel)
    miniSpin(0.1)
    for step in 1...6 {
        let targetScreen = NSPoint(x: backStartScreen.x - Double(step) * 12,
                                   y: backStartScreen.y + Double(step) * 7)
        CGWarpMouseCursorPosition(toCG(targetScreen))
        miniSpin(0.12)
        miniSendViaApp(.leftMouseDragged,
                       at: NSPoint(x: backStartLocal.x - Double(step) * 12,
                                   y: backStartLocal.y + Double(step) * 7),
                       in: panel)
        miniSpin(0.08)
    }
    miniSendViaApp(.leftMouseUp, at: NSPoint(x: backStartLocal.x - 72, y: backStartLocal.y + 42), in: panel)
    miniSpin(0.2)

    let backErr = hypot(panel.frame.origin.x - 300, panel.frame.origin.y - 300)
    guard backErr < 12 else {
        throw Bad(message: "回拖未归位（偏差 \(Int(backErr))pt）：拖回去却停在半路，说明位移被重复累加")
    }
    print("BACK_TO_START err=\(Int(backErr))")

    func snapshot(_ window: NSWindow, _ name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["RISING_TEST_RENDER"],
              let view = window.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"))
    }
    func attachedShot(_ name: String, form: NSWindow? = nil) throws {
        guard let ball = VoiceOrb.shared.window, ball.isVisible,
              abs(ball.frame.maxY - panel.frame.maxY) <= 1,
              abs(ball.frame.minX-panel.frame.maxX-2) <= 1 || abs(panel.frame.minX-ball.frame.maxX-2) <= 1
        else { throw Bad(message:"贴边定位异常 " + name) }
        guard let path = ProcessInfo.processInfo.environment["RISING_TEST_RENDER"] else { return }
        var views: [NSWindow] = [panel,ball]
        if let form { views.append(form) }
        let box = views.reduce(NSRect.null) { $0.union($1.frame) }.insetBy(dx:-12,dy:-12)
        let image = NSImage(size:box.size)
        image.lockFocus()
        NSColor(calibratedWhite:0.90,alpha:1).setFill()
        NSRect(origin:.zero,size:box.size).fill()
        for w in views {
            guard let v = w.contentView, let bitmap = v.bitmapImageRepForCachingDisplay(in:v.bounds) else { continue }
            v.cacheDisplay(in:v.bounds,to:bitmap)
            let layer = NSImage(size:w.frame.size)
            layer.addRepresentation(bitmap)
            layer.draw(in:w.frame.offsetBy(dx:-box.minX,dy:-box.minY),from:.zero,operation:.sourceOver,fraction:1)
        }
        image.unlockFocus()
        if let data = image.tiffRepresentation, let rep = NSBitmapImageRep(data:data) {
            try rep.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:path).appendingPathComponent(name+".png"))
        }
    }
    guard let badge = VoiceOrb.shared.window, badge.level == panel.level, !badge.canBecomeKey else { throw Bad(message:"闲置浮球层级失败") }
    try attachedShot("attachedIdle")
    VoiceOrb.shared.pinned = false
    guard !badge.isVisible else { throw Bad(message:"未关闭语音球") }
    VoiceOrb.shared.pinned = true
    let originalPoint = panel.frame.origin
    if let f = panel.screen?.visibleFrame {
        controller.move(to:NSPoint(x:f.maxX-1,y:originalPoint.y))
        miniSpin(0.2)
        guard badge.frame.maxX < panel.frame.minX else { throw Bad(message:"右侧贴边反转失败") }
        try attachedShot("attachedLeft")
        controller.move(to:originalPoint)
        miniSpin(0.2)
    }
    func click(_ x: CGFloat, _ top: CGFloat, count: Int = 1) {
        let pt = NSPoint(x: x, y: panel.frame.height - top)
        miniSendViaApp(.leftMouseDown, at: pt, in: panel, clicks: count)
        miniSendViaApp(.leftMouseUp, at: pt, in: panel, clicks: count)
        miniSpin(0.15)
    }
    let cal = BookCalendar()
    func checkMonth(_ key: String, _ height: CGFloat) throws {
        guard cal.day(controller.selected) == key, abs(panel.frame.height - height) <= 1 else {
            throw Bad(message: "月历高度异常 \(key) 选中 \(cal.day(controller.selected)) 高度 \(panel.frame.height)")
        }
    }
    controller.selected = cal.date(for: "2026-12-16")!
    miniSpin(0.3)
    try snapshot(panel, "week")
    miniSpin(0.25)
    click(150, 21)
    miniSpin(0.7)
    try checkMonth("2026-12-16", 267)
    try snapshot(panel, "december")
    try attachedShot("attachedMonth")
    click(29, 76)
    click(207, 204)
    try checkMonth("2026-12-16", 267)
    click(59, 76)
    try checkMonth("2026-12-01", 267)
    click(22, 21)
    try checkMonth("2026-11-01", 299)
    try snapshot(panel, "november")
    click(29, 236)
    try checkMonth("2026-11-30", 299)
    click(122, 21)
    try checkMonth("2026-12-30", 267)
    click(122, 21)
    try checkMonth("2027-01-30", 267)
    try snapshot(panel, "january")
    click(22, 21)
    try checkMonth("2026-12-30", 267)
    click(119, 204)
    try checkMonth("2026-12-31", 267)
    controller.selected = cal.date(for: "2021-02-01")!
    miniSpin(0.25)
    try checkMonth("2021-02-01", 235)
    try snapshot(panel, "february")
    click(207, 172)
    try checkMonth("2021-02-28", 235)
    click(150, 21)
    click(150, 21)
    click(150, 21)
    miniSpin(0.75)
    try checkMonth("2021-02-28", 139)
    controller.selected = Date()
    miniSpin(0.3)
    print("4/5/6 weeks, adjacent months, last row and rapid collapse passed.")
    let index = (cal.calendar.component(.weekday, from: Date()) + 5) % 7
    let column = (index + 1) % 7
    let target = cal.day(cal.addingDays(column - index, to: Date()))
    let x = 14 + (CGFloat(column) + 0.5) * (panel.frame.width - 28) / 7
    click(x, 76)
    guard cal.day(controller.selected) == target else { throw Bad(message: "日期选择失败") }
    click(x, 76, count: 2)
    guard let form = controller.quickAddPanel else { throw Bad(message: "双击新建失败 \(controller.clickCount)") }
    miniSpin(0.4)

    if !(form.firstResponder is NSTextView) {
        let pt = NSPoint(x: 90, y: form.frame.height - 183)
        miniSendViaApp(.leftMouseDown, at: pt, in: form)
        miniSendViaApp(.leftMouseUp, at: pt, in: form)
        miniSpin(0.2)
    }
    if let field = form.firstResponder as? NSTextView {
        field.insertText("日期测试", replacementRange: field.selectedRange())
        miniSpin(0.1)
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: form.windowNumber,
                context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
            form.sendEvent(event)
        }
        miniSpin(0.9)
        guard let saved = book.on(target).first, saved.title == "日期测试" else {
            throw Bad(message: "回车保存或默认日期失败")
        }
        try book.remove(saved)
        print("Mini Return save passed.")
    } else {
        throw Bad(message: "标题输入未聚焦")
    }
    controller.hideQuickAdd()
    miniSpin(0.25)
    for number in 0..<8 {
        try book.upsert(Appointment(day: target, title: "测试日程 \(number)"))
    }
    miniSpin(0.25)
    click(90, 116)
    guard controller.quickAddVisible else { throw Bad(message: "折叠标题编辑失败") }
    controller.hideQuickAdd()
    click(panel.frame.width - 24, 116)
    miniSpin(0.7)
    guard abs(panel.frame.height - 305) <= 1 else { throw Bad(message: "八条日程展开失败") }
    try snapshot(panel, "longList")
    click(90, 132)
    guard controller.quickAddVisible else { throw Bad(message: "展开标题编辑失败") }
    controller.hideQuickAdd()
    click(22, 132)
    guard book.on(target).first?.done == true else { throw Bad(message: "勾选失败") }
    let from = NSPoint(x: 90, y: panel.frame.height - 132)
    let to = NSPoint(x: 14 + (CGFloat(index) + 0.5) * (panel.frame.width - 28) / 7, y: panel.frame.height - 76)
    let initialOrigin = panel.frame.origin
    miniSendViaApp(.leftMouseDown, at: from, in: panel)
    miniSpin(0.08)
    for step in 1...8 {
        let scale = CGFloat(step) / 8
        let point = NSPoint(x: from.x + (to.x - from.x) * scale, y: from.y + (to.y - from.y) * scale)
        miniSendViaApp(.leftMouseDragged, at: point, in: panel)
        miniSpin(0.05)
    }
    miniSendViaApp(.leftMouseUp, at: to, in: panel)
    miniSpin(0.3)
    guard book.on(cal.day(Date())).count == 1, !controller.quickAddVisible, panel.frame.origin == initialOrigin else {
        throw Bad(message: "拖动改期失败")
    }
    click(38, 21)
    guard book.on(target).count == 8 else { throw Bad(message: "拖动撤销失败") }
    print("Mini drag to date and undo passed.")
    click(38, 21)
    miniSpin(0.7)
    guard cal.day(controller.selected) == cal.day(Date()), abs(panel.frame.height - 139) <= 1 else {
        throw Bad(message: "回今天或高度同步失败")
    }
    print("Mini date, double-click, titles, completion and height checks passed.")

    let original = book.on(target)[0]
    var shifted = original
    shifted.day = cal.day(Date())
    controller.moveItem(original, to: shifted)
    miniSpin(0.25)
    click(38, 21)
    guard book.items.contains(original), controller.undoMove == nil else {
        throw Bad(message: "撤销失败")
    }
    print("Mini undo passed.")

    guard book.matches("测试日程").count == 8 else { throw Bad(message: "搜索失败") }
    try snapshot(panel, "noEvents")
    controller.showQuickAdd(.diary)
    guard let journal = controller.quickAddPanel else { throw Bad(message: "快速日记失败") }
    miniSpin(0.4)
    guard let editor = journal.firstResponder as? NSTextView else { throw Bad(message: "日记输入焦点失败") }
    editor.insertText("独立日记测试", replacementRange: editor.selectedRange())
    miniSpin(0.1)
    journal.voice.toggle()
    journal.voice.receive("晚")
    journal.voice.receive("晚风", final: true)
    journal.voice.receive("晚风", final: true)
    journal.voice.toggle()
    journal.voice.receive("晴天")
    miniSpin(0.2)
    try snapshot(journal, "voiceDiary")
    guard controller.escape(journal), !controller.quickAddVisible else { throw Bad(message: "Esc 失败") }
    controller.invoke(2)
    guard controller.quickAddPanel === journal else { throw Bad(message: "草稿恢复失败") }
    func saveForm(_ form: NSWindow) {
        let point = NSPoint(x: 150, y: 46)
        miniSendViaApp(.leftMouseDown, at: point, in: form)
        miniSendViaApp(.leftMouseUp, at: point, in: form)
        miniSpin(0.95)
    }
    miniSpin(0.3)
    saveForm(journal)
    guard controller.testDiary?.on(cal.day(Date())).first?.body == "独立日记测试，晚风，晴天" else {
        throw Bad(message: "日记暂存恢复后保存失败")
    }
    controller.selected = cal.date(for: target)!
    controller.showQuickAdd(.ledger)
    miniSpin(0.6)
    guard let cash = controller.quickAddPanel, let amount = cash.firstResponder as? NSTextView else {
        throw Bad(message: "金额输入焦点失败")
    }
    amount.insertText("25.50", replacementRange: amount.selectedRange())
    miniSpin(0.1)
    saveForm(cash)
    guard ledger.entries.count == 1, ledger.entries.first?.day == target, ledger.entries.first?.cents == 2550 else {
        throw Bad(message: "选日记账失败")
    }
    controller.selected = Date()
    print("Diary and ledger independent form save passed.")
    controller.hideQuickAdd()
    _ = controller.escape(panel)
    print("Mini heights, search and draft restore passed.")

    controller.showQuickAdd()
    miniSpin(0.5)
    guard let natural = controller.quickAddPanel else { throw Bad(message: "识别面板未打开") }
    // NSTextField 在 mouseDown 内部同步跟踪鼠标，先将松开事件放入队列。
    let fieldPoint = NSPoint(x: 100, y: natural.frame.height - 111)
    let up = NSEvent.mouseEvent(with: .leftMouseUp, location: fieldPoint, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: natural.windowNumber,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 0)!
    NSApp.postEvent(up, atStart: true)
    miniSendViaApp(.leftMouseDown, at: fieldPoint, in: natural)
    miniSpin(0.15)
    guard let sentenceField = natural.firstResponder as? NSTextView else { throw Bad(message: "识别输入失败") }
    sentenceField.insertText("收到兼职工资1500", replacementRange: sentenceField.selectedRange())
    miniSpin(0.1)
    func submitSentence(_ form: NSWindow = natural) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let key = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: form.windowNumber,
                context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
            form.sendEvent(key)
        }
        miniSpin(0.45)
    }
    submitSentence()
    guard ledger.entries.count == 1, book.items.count == 8 else { throw Bad(message: "预览发生写入") }
    submitSentence()
    miniSpin(0.6)
    guard ledger.entries.count == 2, ledger.entries.last?.direction == .income,
          ledger.entries.last?.cents == 150000 else { throw Bad(message: "确认后识别保存失败") }
    print("Local preview before Return confirmation passed.")
    let ballCenter = NSPoint(x:22,y:22)
    func dragBall() throws {
        let before = badge.frame
        miniSendViaApp(.leftMouseDown,at:ballCenter,in:badge)
        miniSendViaApp(.leftMouseDragged,at:NSPoint(x:22,y:-40),in:badge)
        miniSendViaApp(.leftMouseUp,at:ballCenter,in:badge)
        guard badge.frame != before else { throw Bad(message:"拖动未移动") }
        VoiceOrb.shared.place(nil,save:true)
        miniSpin(0.15)
    }
    try dragBall()
    guard controller.quickAddPanel == nil else { throw Bad(message:"拖动误触录音") }
    func spectrum(_ tones:[Double]) -> [Double] {
        var samples = [Float](repeating:0,count:2048)
        for hz in tones {
            for j in samples.indices { samples[j] += Float(0.12*sin(Double(j)*hz*2*Double.pi/48000)) }
        }
        return SpeechBands().sample(samples,2048,1,48000,1)!
    }
    let low = spectrum([220]), high = spectrum([2000])
    guard low[1] > low[6], high[6] > high[1], spectrum([]).allSatisfy({ $0 == 0 }) else { throw Bad(message:"频段响应错误") }

    let conversation = OrbConversation.shared
    conversation.configure(book: book, ledger: ledger, mini: controller, test: true)
    miniSendViaApp(.leftMouseDown,at:ballCenter,in:badge)
    miniSendViaApp(.leftMouseUp,at:ballCenter,in:badge)
    miniSpin(0.4)
    guard let chat = conversation.panel, conversation.voice.busy, controller.quickAddPanel == nil,
          !chat.frame.intersects(badge.frame) else {
        throw Bad(message: "语音球未打开紧邻的对话框：\(conversation.visible), \(conversation.voice.phase), \(String(describing: conversation.panel?.frame)), \(badge.frame), form=\(controller.quickAddPanel != nil), \(conversation.voice.message), simulated=\(conversation.voice.simulated)")
    }
    conversation.voice.receive("你好，聊聊")
    miniSpin(0.2)
    try attachedShot("orbConversationListening", form:chat)
    conversation.fixture = #"{"reply":"你好！要聊点什么？"}"#
    miniSendViaApp(.leftMouseDown,at:ballCenter,in:badge)
    miniSendViaApp(.leftMouseUp,at:ballCenter,in:badge)
    guard conversation.voice.phase == .ending else { throw Bad(message:"点击球未停止语音") }
    conversation.voice.receive("你好，聊聊", final:true)
    miniSpin(0.4)
    guard conversation.reply.contains("聊点"), conversation.draft == nil, controller.quickAddPanel == nil,
          ledger.entries.count == 2, book.items.count == 8 else { throw Bad(message:"闲聊误写") }
    try attachedShot("orbConversationReply", form:chat)
    conversation.fixture = #"{"reply":"我们可以接着聊。"}"#
    conversation.edit("继续吧")
    conversation.send()
    miniSpin(0.35)
    guard conversation.lastPrompt.contains("你好，聊聊"), conversation.reply.contains("接着聊") else {
        throw Bad(message:"追问没有上下文")
    }
    conversation.fixture = #"{"draft":{"kind":"schedule","day":"2026-12-18","title":"对话日程","time":"15:00"}}"#
    conversation.edit("新增明天下午三点的对话日程")
    conversation.send()
    miniSpin(0.35)
    guard conversation.draft?.title == "对话日程", book.items.count == 8 else { throw Bad(message:"日程确认前已写入") }
    try attachedShot("orbConversationSchedule", form:chat)
    conversation.draft?.title = "已修改日程"
    conversation.save()
    guard let item = book.items.first(where: { $0.title == "已修改日程" }) else { throw Bad(message:"编辑后未保存") }
    try book.remove(item)
    conversation.fixture = #"{"draft":{"kind":"expense","day":"2026-12-17","title":"午饭","amount":"25","category":"餐饮"}}"#
    conversation.edit("记账 午饭25")
    conversation.send()
    miniSpin(0.35)
    guard conversation.draft?.amount == "25", ledger.entries.count == 2 else { throw Bad(message:"记账确认前已写入") }
    try attachedShot("orbConversationLedger", form:chat)
    conversation.save()
    guard let entry = ledger.entries.last, ledger.entries.count == 3, entry.cents == 2500 else { throw Bad(message:"记账确认未保存") }
    try ledger.remove(entry)
    conversation.press()
    miniSpin(0.25)
    conversation.voice.receive("保留我的原话")
    guard controller.escape(chat), conversation.input.contains("原话"), !conversation.visible else { throw Bad(message:"Esc 丢失转写") }
    conversation.press()
    miniSpin(0.25)
    conversation.voice.fail(.mic)
    conversation.send()
    miniSpin(0.35)
    guard conversation.notice.contains("模型不可用"), conversation.input.contains("原话") else { throw Bad(message:"模型失败丢失原话") }
    conversation.close()
    conversation.edit("")
    print("Orb conversation: live text, chat, follow-up, editable schedule, ledger confirmation, Esc and offline passed.")
    let testKeys = MiniKeys()
    testKeys.onAction = controller.invoke
    controller.hide()
    VoiceOrb.shared.pinned = false
    testKeys.receive(MiniKey.recording, pressed: true)
    miniSpin(0.3)
    guard conversation.voice.phase == .listening, conversation.visible, badge.isVisible,
          !panel.isVisible, !chat.frame.intersects(badge.frame), controller.quickAddPanel == nil else {
        throw Bad(message: "隐藏小组件时快捷键未直录")
    }
    testKeys.receive(MiniKey.recording, pressed: true)
    guard conversation.voice.phase == .listening else { throw Bad(message: "长按重复结束录音") }
    testKeys.receive(MiniKey.recording, pressed: false)
    conversation.fixture = #"{"reply":"听到了快捷键。"}"#
    conversation.voice.receive("快捷键测试")
    testKeys.receive(MiniKey.recording, pressed: true)
    guard conversation.voice.phase == .ending else { throw Bad(message: "第二次按键未停止录音") }
    testKeys.receive(MiniKey.recording, pressed: false)
    conversation.voice.receive("快捷键测试", final: true)
    miniSpin(0.35)
    guard conversation.reply.contains("听到了"), conversation.draft == nil else {
        throw Bad(message: "快捷键录音未进入对话")
    }
    conversation.close()
    guard !badge.isVisible else { throw Bad(message: "临时语音球未收起") }
    VoiceOrb.shared.pinned = true
    controller.show()
    miniSpin(0.3)
    print("Recording hotkey: hidden widget and orb, repeat suppression, stop and submit passed.")
    controller.voiceAction()
    miniSpin(0.7)
    guard let audio = controller.quickAddPanel, audio.voice.simulated, audio.voice.busy else {
        throw Bad(message: "语音快捷键未启动")
    }
    try dragBall()
    guard audio.voice.phase == .listening else { throw Bad(message:"拖动误停") }
    try attachedShot("attachedSilent",form:audio)
    VoiceOrb.shared.bands = spectrum([220,530,800,2000])
    audio.voice.fixture = #"{"kind":"expense","day":"2026-12-17","amount":"25","title":"午饭","category":"餐饮","note":"午餐费用"}"#
    audio.voice.receive("午饭花了二十五")
    submitSentence(audio)
    try snapshot(audio, "voiceLive")
    guard ledger.entries.count == 2, book.items.count == 8, audio.voice.busy else { throw Bad(message: "录音误写") }
    miniSpin(0.25)
    try attachedShot("attachedSpeaking",form:audio)
    try attachedShot("attachedListening", form:audio)
    miniSpin(0.25)
    guard let orb = VoiceOrb.shared.window, !orb.frame.intersects(audio.frame) else { throw Bad(message: "悬浮球遮挡录入") }
    try snapshot(orb, "voiceOrb")
    let center = NSPoint(x: 22, y: 22)
    miniSendViaApp(.leftMouseDown, at: center, in: orb)
    miniSendViaApp(.leftMouseUp, at: center, in: orb)
    miniSpin(0.15)
    guard audio.voice.phase == .ending else { throw Bad(message: "悬浮球停止失败") }
    print("Voice orb geometry and stop click passed.")
    audio.voice.receive("午饭花了二十五块", final: true)
    miniSpin(0.45)
    try snapshot(audio, "voicePreview")
    guard ledger.entries.count == 2, !audio.voice.busy else { throw Bad(message: "语音预览误写") }
    submitSentence(audio)
    miniSpin(0.55)
    guard ledger.entries.count == 3, ledger.entries.last?.cents == 2500, ledger.entries.last?.category == "餐饮", ledger.entries.last?.note == "午餐费用" else {
        throw Bad(message: "语音金额确认失败")
    }
    controller.showQuickAdd()
    miniSpin(0.5)
    guard let test = controller.quickAddPanel else { throw Bad(message: "语音权限提示") }
    for reason in [MiniVoice.Failure.mic, .speech, .unsupported, .device] {
        test.voice.toggle()
        test.voice.fail(reason)
        guard !test.voice.busy, test.voice.message == reason.rawValue else { throw Bad(message: "异常恢复失败") }
    }
    test.voice.toggle()
    test.voice.fixture = #"{"kind":"schedule","day":"2026-12-18","title":"与导师开会","time":"15:00"}"#
    test.voice.receive("明天下午三点和导师开会", final: true)
    miniSpin(0.4)
    try snapshot(test, "voiceSchedule")
    guard book.items.count == 8 else { throw Bad(message: "日程误写") }
    submitSentence(test)
    miniSpin(0.8)
    guard let added = book.items.first(where:{ $0.title == "与导师开会" && $0.minutes == 900 }) else { throw Bad(message:"模型日程确认失败") }
    try book.remove(added)
    controller.hideQuickAdd()
    print("Simulated speech, interrupted drafts, errors and explicit confirmation passed.")
    if ProcessInfo.processInfo.environment["RISING_TEST_RENDER"] != nil {
        let observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification,
            object: nil, queue: .main) { note in
            guard let menu = note.object as? NSMenu else { return }
            let timer = Timer(timeInterval: 0.2, repeats: false) { _ in
                let index = menu.indexOfItem(withTitle: "搜索日程")
                menu.cancelTracking()
                if index >= 0 {
                    DispatchQueue.main.async { menu.performActionForItem(at: index) }
                }
            }
            RunLoop.main.add(timer, forMode: .common)
        }
        let point = NSPoint(x: 113, y: panel.frame.height - 20)
        miniSendViaApp(.rightMouseDown, at: point, in: panel)
        miniSendViaApp(.rightMouseUp, at: point, in: panel)
        miniSpin(0.45)
        NotificationCenter.default.removeObserver(observer)
        guard controller.searchPanel != nil else { throw Bad(message: "右键搜索入口失败") }
        print("Search context menu passed.")
    } else { controller.search() }
    miniSpin(0.35)
    guard let finder = controller.searchPanel else { throw Bad(message: "无法搜索") }
    guard finder.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua,
          let searchField = finder.firstResponder as? NSTextView else { throw Bad(message: "搜索外观或焦点失败") }
    try snapshot(finder, "search")
    searchField.insertText("不存在的日程", replacementRange: searchField.selectedRange())
    miniSpin(0.25)
    try snapshot(finder, "empty")
    searchField.insertText("测试日程 3", replacementRange: NSRange(location: 0, length: searchField.string.utf16.count))
    miniSpin(0.25)
    try snapshot(finder, "filtered")
    let row = NSPoint(x: 55, y: finder.frame.height - 75)
    miniSendViaApp(.leftMouseDown, at: row, in: finder)
    miniSendViaApp(.leftMouseUp, at: row, in: finder)
    miniSpin(0.4)
    guard cal.day(controller.selected) == target && controller.quickAddVisible else {
        throw Bad(message: "搜索定位与编辑失败")
    }
    controller.hideQuickAdd()
    controller.selected = Date()
    controller.hide()
    guard !badge.isVisible else { throw Bad(message:"隐藏后浮球仍在") }
    controller.invoke(0)
    miniSpin(0.3)
    guard !controller.isVisible, panel.isVisible, panel.level == .floating, controller.escape(panel),
          !panel.isVisible else { throw Bad(message: "隐藏时临时呼出失败") }
    controller.show()
    miniSpin(0.4)
    try attachedShot("attachedRestored")
    controller.voiceAction()
    miniSpin(0.45)
    guard let trial = controller.quickAddPanel else { throw Bad(message:"空语音测试面板未打开") }
    trial.voice.suspend()
    guard !trial.voice.busy, !trial.voice.message.isEmpty, badge.level == panel.level else { throw Bad(message:"空录音未复位") }
    trial.voice.toggle()
    trial.voice.fail(.mic)
    guard !trial.voice.busy, badge.level == panel.level, badge.isVisible else { throw Bad(message:"拒绝权限后未复位") }
    controller.hideQuickAdd()
    miniSpin(0.25)
    print("Attached orb: idle, toggle, edge flip, month, start, stop, hide and restore passed.")
    print("Search selection and hidden widget invocation passed.")

    // 顶条按钮在同样的非 key 状态下仍可点击：扫描命中「快速添加」即算通过
    var clicked = false
    for x in stride(from: 100.0, through: 224.0, by: 2.0) {
        let p = NSPoint(x: x, y: panel.frame.height - 24)
        miniSendViaApp(.leftMouseDown, at: p, in: panel)
        miniSendViaApp(.leftMouseUp, at: p, in: panel)
        miniSpin(0.02)
        if controller.quickAddVisible {
            clicked = true
            break
        }
    }
    controller.hideQuickAdd()
    guard clicked else {
        throw Bad(message: "顶条按钮点击失效：没有任何按钮响应")
    }

    let demo = ScheduleBook(file: temp.appendingPathComponent("assistant.json"))
    let cashbook = Ledger(file: temp.appendingPathComponent("assistant-money.json"))
    let nextDay = cal.day(cal.addingDays(1,to:Date()))
    let morning = Appointment(day:nextDay,title:"项目组会",minutes:600,endMinutes:660)
    let meeting = Appointment(day:nextDay,title:"导师会议",minutes:900,endMinutes:960)
    try demo.upsert(morning); try demo.upsert(meeting)
    let agent = RisingAssistant.shared
    controller.selected = Date()
    agent.configure(book:demo,ledger:cashbook,mini:controller,test:true)
    agent.present()
    miniSpin(0.4)
    guard let capsule = agent.testWindow else { throw Bad(message:"助手窗口未打开") }
    agent.voice.receive("明天有什么安排")
    miniSpin(0.25)
    try snapshot(capsule,"assistantListening")
    agent.voice.receive("明天有什么安排",final:true)
    miniSpin(0.8)
    guard agent.reply.contains("项目组会"), agent.reply.contains("导师会议"), cal.day(controller.selected) == nextDay else { throw Bad(message:"日程查询失败 "+agent.reply) }
    try snapshot(capsule,"assistantList")
    agent.send("下午那个改到四点")
    miniSpin(0.4)
    guard demo.on(nextDay).last?.minutes == 960, demo.on(nextDay).last?.endMinutes == 1020 else { throw Bad(message:"改期失败 "+agent.reply) }
    try snapshot(capsule,"assistantMoved")
    agent.send("再推迟半小时")
    miniSpin(0.35)
    guard demo.on(nextDay).last?.minutes == 990 else { throw Bad(message:"连续改期失败 "+agent.reply) }
    agent.send("撤销")
    guard demo.on(nextDay).last?.minutes == 960 else { throw Bad(message:"助手撤销失败") }
    agent.send("删除导师会议")
    miniSpin(0.35)
    guard demo.items.count == 2 && agent.confirm else { throw Bad(message:"缺少删除确认 "+agent.reply) }
    try snapshot(capsule,"assistantConfirm")
    agent.send("确认")
    guard demo.items.count == 1 else { throw Bad(message:"确认删除失败") }
    agent.send("撤销")
    agent.send("删除明天全部日程")
    miniSpin(0.4)
    guard agent.confirm, demo.items.count == 2 else { throw Bad(message:"批量确认缺失") }
    agent.send("确认")
    guard demo.items.isEmpty else { throw Bad(message:"批量执行失败") }
    agent.send("撤销")
    guard demo.items.count == 2 else { throw Bad(message:"批量撤销失败") }
    agent.send("午饭花了二十五块")
    miniSpin(0.35)
    guard cashbook.entries.first?.cents == 2500 else { throw Bad(message:"助手收支失败 "+agent.reply) }
    agent.send("撤销")
    guard cashbook.entries.isEmpty else { throw Bad(message:"撤销记账失败") }
    agent.modelFixture = #"{"action":"complete","title":"导师会议"}"#
    agent.send("导师会议已完成")
    miniSpin(0.3)
    guard demo.on(nextDay).last?.done == true else { throw Bad(message:"模型完成日程失败") }
    agent.send("撤销")
    agent.send("收起来")
    miniSpin(0.8)
    guard panel.frame.height < 145 else { throw Bad(message:"助手收起失败") }
    agent.close()
    let tools = AssistantActions(book,ledger,controller)
    let parsed = try AssistantIntent.decode(#"{"action":"create","title":"阅读","time":"10:00","duration":60}"#)
    _ = try tools.execute(parsed,raw:"上午十点阅读")
    guard book.on(nextDay).contains(where:{$0.title == "阅读"}) else { throw Bad(message:"模型指令执行失败") }
    _ = try tools.execute(parsed,raw:"上午十点阅读")
    guard tools.pending != nil else { throw Bad(message:"冲突未确认") }
    _ = try tools.immediate("取消")
    print("Rising assistant: simulated voice, JSON tools, reference, movement, confirmation, undo and calendar passed.")

    let tasks = WorkspaceTasks()
    tasks.request = "保留晚上休息时间。"
    let planningVoice = tasks.planningVoice
    planningVoice.simulated = true
    let planningWindow = NSWindow(contentRect: NSRect(x: 60, y: 120, width: 870, height: 460),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
    planningWindow.isReleasedWhenClosed = false
    planningWindow.contentView = MiniHostingView(rootView: PlannerPage(
        profile: ProfileStore(file: temp.appendingPathComponent("planner-profile.json")), schedule: demo, tasks: tasks
    ))
    planningWindow.makeKeyAndOrderFront(nil)
    planningVoice.panel = planningWindow
    miniSpin(0.25)
    planningVoice.toggle()
    planningVoice.receive("下周安排两场模拟面试")
    miniSpin(0.25)
    try snapshot(planningWindow, "planningVoiceListening")
    guard tasks.request == "保留晚上休息时间。", !tasks.planning else { throw Bad(message:"临时识别覆盖手写内容") }
    planningVoice.receive("下周安排两场模拟面试", final:true)
    planningVoice.toggle()
    tasks.request += "\n周日空出来。"
    planningVoice.receive("每场后留半小时复盘", final:true)
    planningVoice.receive("每场后留半小时复盘", final:true)
    planningVoice.toggle()
    planningVoice.fail(.mic)
    guard planningVoice.needsPrivacySettings, !planningVoice.busy else { throw Bad(message:"规划页权限失败未复位") }
    planningVoice.toggle()
    planningVoice.receive("最后补一句")
    planningWindow.close()
    miniSpin(0.25)
    guard !planningVoice.busy, !tasks.planning,
          tasks.request == "保留晚上休息时间。\n下周安排两场模拟面试\n周日空出来。\n每场后留半小时复盘\n最后补一句" else {
        throw Bad(message:"规划录音追加或关闭丢失内容")
    }
    print("Planner dictation: live transcript, segment append, denied permission and window close passed.")

    let savedAfter = UserDefaults.standard.array(forKey: "rising.mini.position") as? [Double]
    if savedBefore != savedAfter {
        UserDefaults.standard.set(savedBefore, forKey: "rising.mini.position")
        throw Bad(message: "自测污染了用户的位置存档")
    }

    panel.orderOut(nil)
    print("Mini drag + button interaction checks passed.")
}
