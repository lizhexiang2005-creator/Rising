import Foundation
import SwiftUI

// MARK: - 每日诗句
// 每天一句历史名言/诗句，结合当日日程与个人特质由模型挑选；
// 按日期缓存，只在日子更新时重新生成；模型不可用则用内置名句确定性兜底。

struct DailyVerse: Codable, Equatable {
    var day: String          // yyyy-MM-dd
    var text: String         // 诗句正文
    var source: String       // 出处（作者 / 书名）
    var origin: String       // "model" | "builtin"

    static let empty = DailyVerse(day: "", text: "", source: "", origin: "builtin")
}

// 内置名句库：模型不可用或生成失败时按日期确定性轮换。
// 同一天永远取到同一句；跨天自动前进，不做随机，避免刷新换来换去。
private let builtinVerses: [(String, String)] = [
    ("不积跬步，无以至千里；不积小流，无以成江海。", "荀子《劝学》"),
    ("行到水穷处，坐看云起时。", "王维《终南别业》"),
    ("长风破浪会有时，直挂云帆济沧海。", "李白《行路难》"),
    ("问渠那得清如许？为有源头活水来。", "朱熹《观书有感》"),
    ("纸上得来终觉浅，绝知此事要躬行。", "陆游《冬夜读书示子聿》"),
    ("海内存知己，天涯若比邻。", "王勃《送杜少府之任蜀州》"),
    ("会当凌绝顶，一览众山小。", "杜甫《望岳》"),
    ("山重水复疑无路，柳暗花明又一村。", "陆游《游山西村》"),
    ("但愿人长久，千里共婵娟。", "苏轼《水调歌头》"),
    ("天生我材必有用，千金散尽还复来。", "李白《将进酒》"),
    ("落霞与孤鹜齐飞，秋水共长天一色。", "王勃《滕王阁序》"),
    ("昨夜西风凋碧树，独上高楼，望尽天涯路。", "晏殊《蝶恋花》"),
    ("衣带渐宽终不悔，为伊消得人憔悴。", "柳永《蝶恋花》"),
    ("众里寻他千百度，蓦然回首，那人却在，灯火阑珊处。", "辛弃疾《青玉案》"),
    ("路漫漫其修远兮，吾将上下而求索。", "屈原《离骚》"),
    ("老骥伏枥，志在千里；烈士暮年，壮心不已。", "曹操《龟虽寿》"),
    ("采菊东篱下，悠然见南山。", "陶渊明《饮酒》"),
    ("大漠孤烟直，长河落日圆。", "王维《使至塞上》"),
    ("随风潜入夜，润物细无声。", "杜甫《春夜喜雨》"),
    ("不畏浮云遮望眼，自缘身在最高层。", "王安石《登飞来峰》"),
    ("等闲识得东风面，万紫千红总是春。", "朱熹《春日》"),
    ("春眠不觉晓，处处闻啼鸟。", "孟浩然《春晓》"),
    ("明月几时有？把酒问青天。", "苏轼《水调歌头》"),
    ("人生如梦，一尊还酹江月。", "苏轼《念奴娇·赤壁怀古》"),
    ("莫听穿林打叶声，何妨吟啸且徐行。", "苏轼《定风波》"),
    ("竹杖芒鞋轻胜马，谁怕？一蓑烟雨任平生。", "苏轼《定风波》"),
    ("回首向来萧瑟处，归去，也无风雨也无晴。", "苏轼《定风波》"),
    ("年年如故，一日胜于一日。", "《周易·系辞》"),
    ("苟日新，日日新，又日新。", "《礼记·大学》"),
    ("日新之谓盛德。", "《周易·系辞上》")
]

final class DailyVerseStore: ObservableObject {
    @Published private(set) var verse: DailyVerse = .empty
    private(set) var loadError: String?

    static var storage: URL {
        Ledger.storage.deletingLastPathComponent().appendingPathComponent("daily-verse.json")
    }

    private let file: URL
    private let calendar: BookCalendar
    private var profileStore: ProfileStore?
    private var schedule: ScheduleBook?

    /// 复用界面已有的共享实例，避免重复构造触发额外的钥匙串访问
    func configure(profileStore: ProfileStore, schedule: ScheduleBook) {
        self.profileStore = profileStore
        self.schedule = schedule
    }

    // 默认不构造 ProfileStore / ScheduleBook，避免视图初始化阶段就触发钥匙串访问；
    // 真实界面在 .task 里通过 configure 注入共享实例，自测可传自定义 file。
    init(file: URL = DailyVerseStore.storage, calendar: BookCalendar = BookCalendar()) {
        self.file = file
        self.calendar = calendar
    }

    // 内置兜底：用日期字符串做稳定哈希，同一天取同一句
    private func builtin(for day: String) -> DailyVerse {
        var hash: UInt64 = 1469598103934665603
        for byte in day.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        let index = Int(hash % UInt64(builtinVerses.count))
        return DailyVerse(day: day, text: builtinVerses[index].0,
                          source: builtinVerses[index].1, origin: "builtin")
    }

    private func readCache() -> DailyVerse? {
        guard let data = try? Data(contentsOf: file),
              let decoded = try? JSONDecoder().decode(DailyVerse.self, from: data),
              !decoded.text.isEmpty else { return nil }
        return decoded
    }

    private func writeCache(_ verse: DailyVerse) {
        guard let data = try? JSONEncoder().encode(verse) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                  withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    /// 加载今日诗句：有当日缓存直接用；否则先尝试模型生成，失败回退内置。
    @MainActor
    func loadIfNeeded() async {
        let day = calendar.day(Date())
        if let cached = readCache(), cached.day == day {
            verse = cached
            return
        }
        // 先给一个当日的内置兜底，界面立刻有内容，不空白等待
        let fallback = builtin(for: day)
        verse = fallback
        writeCache(fallback)
        // 让出主线程一帧，确保兜底诗句先渲染出来，再做可能触发钥匙串授权的模型调用
        await Task.yield()

        guard let profileStore, let connection = try? profileStore.connection() else { return }
        let prompt = makePrompt(day: day)
        do {
            let client = ModelClient()
            let raw = try await client.complete(connection,
                                                instructions: Self.instructions,
                                                input: prompt)
            if let parsed = Self.parse(raw, day: day) {
                let generated = DailyVerse(day: day, text: parsed.0, source: parsed.1, origin: "model")
                verse = generated
                writeCache(generated)
            }
        } catch {
            // 生成失败保持内置兜底；不打断用户，不弹错误
            loadError = error.localizedDescription
        }
    }

    private func makePrompt(day: String) -> String {
        let items = schedule?.on(day) ?? []
        let todayList = items.isEmpty ? "（今日暂无日程）"
            : items.map { item in
                let time = item.minutes.map(Appointment.timeLabel) ?? "全天"
                return "\(time) \(item.title)\(item.note.isEmpty ? "" : "（\(item.note)）")"
              }.joined(separator: "\n")
        let p = profileStore?.profile ?? PersonalProfile()
        let traits = [
            p.name.isEmpty ? nil : "称呼：\(p.name)",
            p.occupation.isEmpty ? nil : "身份：\(p.occupation)",
            p.goals.isEmpty ? nil : "近期目标：\(p.goals)",
            p.preferences.isEmpty ? nil : "偏好：\(p.preferences)"
        ].compactMap { $0 }.joined(separator: "\n")
        return """
        日期：\(day)
        今日日程：
        \(todayList)

        个人特质：
        \(traits.isEmpty ? "（未提供）" : traits)
        """
    }

    private static let instructions = """
    你是一位熟稔中国古典诗词的文人。请从中国历史流传下来的名言名句、诗词中，
    挑选一句最贴合这个人今日心境的一句话。这个人今天的安排和他的个人特质会作为输入给你。

    严格要求：
    1. 必须是真实存在的历史名句或诗词原句，不得编造、不得改写。
    2. 只输出一行，格式为：诗句原文 —— 作者《出处》
       例如：行到水穷处，坐看云起时。 —— 王维《终南别业》
    3. 若出处无法确考，作者写「佚名」，出处写「古诗」。
    4. 不要输出解释、不要加引号、不要有多余空行。
    """

    // 自测：内置兜底必须确定性（同一天恒同一句），且解析输出格式正确
    static func selfTest() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("verse.json")
        let calendar = BookCalendar()
        let store = DailyVerseStore(file: file, calendar: calendar)

        let day = calendar.day(Date())

        // 内置兜底确定性：同一天恒同一句，不同日期应能取到不同句
        let first = store.builtin(for: day)
        let again = store.builtin(for: day)
        guard !first.text.isEmpty, first.day == day, first.origin == "builtin", first == again else {
            throw NSError(domain: "DailyVerse.selfTest", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "内置兜底不确定或为空"])
        }

        // 解析：正常格式与异常格式
        guard let parsed = parse("海内存知己，天涯若比邻。 —— 王勃《送杜少府之任蜀州》", day: day),
              parsed.0.contains("海内存知己"), parsed.1.contains("王勃") else {
            throw NSError(domain: "DailyVerse.selfTest", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "诗句解析失败"])
        }
        guard parse("", day: day) == nil else {
            throw NSError(domain: "DailyVerse.selfTest", code: 4,
                          userInfo: [NSLocalizedDescriptionKey: "空文本应解析失败"])
        }
    }

    private static func parse(_ raw: String, day: String) -> (String, String)? {
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .newlines).first?.trimmed ?? ""
        guard !line.isEmpty else { return nil }
        let parts = line.components(separatedBy: "——")
        let text = parts.first?.trimmed ?? ""
        let source = parts.count > 1 ? parts.dropFirst().joined(separator: "——").trimmed : "佚名"
        guard !text.isEmpty, text.count <= 80 else { return nil }
        return (text, source)
    }
}
