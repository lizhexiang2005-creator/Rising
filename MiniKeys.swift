import SwiftUI
import Carbon.HIToolbox

struct MiniKey: Codable, Equatable {
    var enabled = true
    var modifiers: Int
    var key: Int
    static let labels = ["呼出小组件", "新建日程", "快速日记", "Rising 助手", "开始/停止录音"]
    static let options = [optionKey, optionKey | shiftKey, controlKey | optionKey,
                          cmdKey | optionKey, controlKey | shiftKey, cmdKey | controlKey | optionKey]
    static let symbols = ["⌥", "⌥⇧", "⌃⌥", "⌥⌘", "⌃⇧", "⌃⌥⌘"]
    static let names = ["空格"] + "ABCDEFGHIJKLMNOPQRSTUVWXYZ".map(String.init)
    static let codes = [49,0,11,8,2,14,3,5,4,34,38,40,37,46,45,31,35,12,15,1,17,32,9,13,7,16,6]
    static let recording = 4
    static let defaults = [MiniKey(modifiers: optionKey, key: 49),
                           MiniKey(modifiers: optionKey | shiftKey, key: 45),
                           MiniKey(modifiers: optionKey | shiftKey, key: 38),
                           MiniKey(modifiers: optionKey | shiftKey, key: 9),
                           MiniKey(modifiers: optionKey | shiftKey, key: 15)]
}

final class MiniKeys: ObservableObject {
    static let shared = MiniKeys()
    static let signature: UInt32 = 0x52534D49
    private let storage = "rising.mini.shortcuts"
    @Published private(set) var bindings = MiniKey.defaults
    @Published private(set) var conflicts = [Int:String]()
    private var refs = [Int:EventHotKeyRef]()
    private var handler: EventHandlerRef?
    private var escape: Any?
    private var held = Set<Int>()
    var onAction: (Int) -> Void = { MiniController.shared.invoke($0) }

    func receive(_ index: Int, pressed: Bool) {
        guard bindings.indices.contains(index) else { return }
        if pressed {
            if held.insert(index).inserted { onAction(index) }
        } else {
            held.remove(index)
        }
    }

    func start() {
        guard handler == nil else { return }
        if let data = UserDefaults.standard.data(forKey: storage),
           let saved = try? JSONDecoder().decode([MiniKey].self, from: data),
           (3...MiniKey.defaults.count).contains(saved.count), saved.allSatisfy({ MiniKey.options.contains($0.modifiers) && MiniKey.codes.contains($0.key) }) {
            bindings = saved + MiniKey.defaults.dropFirst(saved.count)
        }
        let types = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                  id.signature == MiniKeys.signature else { return OSStatus(eventNotHandledErr) }
            let index = Int(id.id)
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            DispatchQueue.main.async { MiniKeys.shared.receive(index, pressed: pressed) }
            return noErr
        }, types.count, types, nil, &handler)
        if status == noErr { register() }
        else { conflicts[0] = "无法启动快捷键" }
        escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53, (event.window?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return event }
            return MiniController.shared.escape(event.window) ? nil : event
        }
    }

    func change(_ i: Int, _ key: MiniKey) {
        bindings[i] = key
        register()
        if let data = try? JSONEncoder().encode(bindings) { UserDefaults.standard.set(data, forKey: storage) }
    }

    static func reserve(_ key: MiniKey, index: Int) -> EventHotKeyRef? {
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: signature, id: UInt32(index))
        guard RegisterEventHotKey(UInt32(key.key), UInt32(key.modifiers), id, GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &ref) == noErr else { return nil }
        return ref
    }

    func register() {
        refs.values.forEach { UnregisterEventHotKey($0) }
        refs.removeAll()
        held.removeAll()
        conflicts.removeAll()
        var list: Unmanaged<CFArray>?
        let system: [[String:Any]]
        if CopySymbolicHotKeys(&list) == noErr {
            system = list?.takeRetainedValue() as? [[String:Any]] ?? []
        } else { system = [] }
        for (i,key) in bindings.enumerated() where key.enabled {
            if bindings[..<i].contains(key) { conflicts[i] = "与上方快捷键重复" }
            else if system.contains(where: {
                $0["kHISymbolicHotKeyEnabled"] as? Bool == true &&
                $0["kHISymbolicHotKeyCode"] as? Int == key.key &&
                $0["kHISymbolicHotKeyModifiers"] as? Int == key.modifiers
            }) { conflicts[i] = "与系统快捷键冲突" }
            else if let ref = Self.reserve(key, index: i) { refs[i] = ref }
            else { conflicts[i] = "组合已占用或不可用" }
        }
    }

    static func selfTest() {
        let key = MiniKey(modifiers: controlKey | optionKey | cmdKey | shiftKey, key: 16)
        if let ref = reserve(key, index: 90) {
            defer { UnregisterEventHotKey(ref) }
            let duplicate = reserve(key, index: 91)
            if let duplicate { UnregisterEventHotKey(duplicate) }
            precondition(duplicate == nil)
            print("Hotkey registration and conflict detection passed.")
        } else { print("Test shortcut already reserved.") }
    }
}

struct MiniKeySettings: View {
    @AppStorage("rising.assistant.model") private var model = true
    @AppStorage("rising.assistant.follow") private var follow = true
    @AppStorage("rising.assistant.speech") private var speech = 1
    @ObservedObject var orb = VoiceOrb.shared
    @ObservedObject var keys = MiniKeys.shared
    var body: some View {
        VStack(spacing: 10) {
            Toggle("用当前大模型理解助手指令和语音录入", isOn:$model).toggleStyle(.switch)
            Text("开启后发送本次指令文字、日期和上轮条数。关闭后仅使用本机规则。助手明确指令会直接执行。小球仅发送本段转写和日期，不传音频或日记，确认后保存。").font(.caption).foregroundStyle(.secondary)
            Toggle("回答后继续聆听（最多五轮）", isOn:$follow).toggleStyle(.switch)
            Picker("回答方式",selection:$speech) {
                Text("仅文字").tag(0)
                Text("简短语音").tag(1)
                Text("完整语音").tag(2)
            }.pickerStyle(.segmented)
            Toggle("小组件旁显示语音球", isOn: $orb.pinned).toggleStyle(.switch)
            ForEach(MiniKey.defaults.indices, id: \.self) { i in
                let binding = Binding(get: { keys.bindings[i] }, set: { keys.change(i, $0) })
                HStack {
                    Toggle(MiniKey.labels[i], isOn: binding.enabled).toggleStyle(.switch)
                    Spacer()
                    if let message = keys.conflicts[i] { Text(message).font(.caption).foregroundStyle(.orange) }
                    Picker("修饰键", selection: binding.modifiers) {
                        ForEach(MiniKey.options.indices, id: \.self) { j in
                            Text(MiniKey.symbols[j]).tag(MiniKey.options[j])
                        }
                    }.labelsHidden().frame(width: 85)
                    Picker("按键", selection: binding.key) {
                        ForEach(MiniKey.codes.indices, id: \.self) { j in
                            Text(MiniKey.names[j]).tag(MiniKey.codes[j])
                        }
                    }.labelsHidden().frame(width: 80)
                }
            }
            HStack {
                Text("Esc 暂存并收起，再次呼出继续填写").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if keys.conflicts.isEmpty { Text("未发现冲突").font(.caption).foregroundStyle(.secondary) }
                Button("检查冲突") { keys.register() }
            }
        }.padding(12)
    }
}
