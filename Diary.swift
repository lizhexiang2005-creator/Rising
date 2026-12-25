import Foundation
import SwiftUI

extension Character {
    // 控制字符（含 \0）不算有效内容；换行/制表保留
    var isControlCharacter: Bool {
        guard let scalar = unicodeScalars.first else { return false }
        return scalar.value < 0x20 && scalar != "\n" && scalar != "\t" && scalar != "\r"
    }
}

// MARK: - 日记数据模型
// 一篇日记 = 一天的一条记录。标题可空（空时以日期为题），正文必填其一。
// 心情用一组文艺词汇，避免 emoji 破坏整体的克制气质。
struct DiaryEntry: Codable, Identifiable, Equatable {
    var id = UUID()
    var day: String          // yyyy-MM-dd
    var title: String = ""
    var body: String = ""
    var mood: String = ""    // 心情词，见 DiaryMood.all
    var createdAt = Date()
    var updatedAt = Date()

    // 剔除控制字符（如 \0）：避免不可见字符被当作有效内容存进去
    private static func clean(_ s: String) -> String {
        s.filter { !$0.isControlCharacter }
    }

    var hasContent: Bool {
        !Self.clean(title).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
        !Self.clean(body).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // 列表显示的标题：有标题用标题，否则用正文首行，再否则用日期
    var displayTitle: String {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { return t }
        let firstLine = body.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .newlines).first?.trimmed ?? ""
        if !firstLine.isEmpty { return firstLine }
        return day
    }

    var excerpt: String {
        body.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ")
    }
}

// 文艺心情词：克制、书面，不用 emoji
enum DiaryMood {
    static let all = ["", "欣然", "平静", "充实", "怅然", "倦怠", "雀跃", "若有所思", "心安"]

    // 点一下换一个心境，空 → 欣然 → … → 心安 → 空，循环
    static func next(after current: String) -> String {
        guard let index = all.firstIndex(of: current) else { return all[0] }
        return all[(index + 1) % all.count]
    }
}

// 存储路径放在非隔离的枚举里，才能作为 @MainActor 类的初始化默认参数
enum DiaryStorage {
    static var url: URL {
        Ledger.storage.deletingLastPathComponent().appendingPathComponent("diary.json")
    }
}

// MARK: - 日记本（持久化 + 查询）
@MainActor
final class DiaryBook: ObservableObject {
    static let shared = DiaryBook()
    @Published private(set) var entries: [DiaryEntry] = []
    private(set) var loadError: String?
    private let file: URL

    init(file: URL = DiaryStorage.url) {
        self.file = file
        do {
            let decoded = try JSONDecoder().decode([DiaryEntry].self, from: Data(contentsOf: file))
            guard Set(decoded.map(\.id)).count == decoded.count,
                  decoded.allSatisfy({ $0.hasContent }) else {
                throw DiaryError.invalidFile
            }
            entries = decoded
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            // 新日记本从空开始
        } catch {
            loadError = "无法打开本地日记。原文件已保留。\n\(file.path)\n\(error.localizedDescription)"
        }
    }

    // 按日期倒序、同日内按更新时间倒序
    var sorted: [DiaryEntry] {
        entries.sorted {
            if $0.day != $1.day { return $0.day > $1.day }
            return $0.updatedAt > $1.updatedAt
        }
    }

    func on(_ day: String) -> [DiaryEntry] {
        entries.filter { $0.day == day }.sorted { $0.updatedAt > $1.updatedAt }
    }

    func upsert(_ entry: DiaryEntry) throws {
        guard entry.hasContent else { throw DiaryError.empty }
        var updated = entries
        if let index = updated.firstIndex(where: { $0.id == entry.id }) {
            updated[index] = entry
        } else {
            updated.append(entry)
        }
        try persist(updated)
    }

    func remove(_ entry: DiaryEntry) throws {
        try persist(entries.filter { $0.id != entry.id })
    }

    private func persist(_ updated: [DiaryEntry]) throws {
        guard loadError == nil else { throw DiaryError.locked }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                  withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(updated).write(to: file, options: .atomic)
        entries = updated
    }
}

enum DiaryError: LocalizedError {
    case invalidFile, empty, locked

    var errorDescription: String? {
        switch self {
        case .invalidFile: "日记文件格式无法识别，原文件已保留。"
        case .empty: "写点什么再保存吧。"
        case .locked: "日记文件无法读取，未做改动。"
        }
    }
}

// MARK: - 自测
extension DiaryBook {
    static func selfTest() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("diary.json")
        let book = DiaryBook(file: file)

        var entry = DiaryEntry(day: "2026-11-26", title: "雨夜", body: "读了一本书。", mood: "平静")
        try book.upsert(entry)
        guard book.entries.count == 1, book.on("2026-11-26").count == 1 else {
            throw NSError(domain: "Diary.selfTest", code: 1, userInfo: [NSLocalizedDescriptionKey: "写入失败"])
        }
        entry.body = "读了一本书，很有回味。"
        try book.upsert(entry)
        guard book.entries.count == 1, book.entries.first?.body == "读了一本书，很有回味。" else {
            throw NSError(domain: "Diary.selfTest", code: 2, userInfo: [NSLocalizedDescriptionKey: "更新失败"])
        }
        // 空内容必须拒绝
        var empty = DiaryEntry(day: "2026-11-26")
        empty.id = UUID()
        do {
            try book.upsert(empty)
            throw NSError(domain: "Diary.selfTest", code: 3, userInfo: [NSLocalizedDescriptionKey: "空日记应被拒绝"])
        } catch DiaryError.empty {}
        try book.remove(entry)
        guard book.entries.isEmpty else {
            throw NSError(domain: "Diary.selfTest", code: 4, userInfo: [NSLocalizedDescriptionKey: "删除失败"])
        }
    }
}
