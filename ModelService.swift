import Foundation
import Security
import SwiftUI

struct PersonalProfile: Codable, Equatable {
    var name = ""
    var occupation = ""
    var goals = ""
    var preferences = ""

    var hasDetails: Bool {
        [name, occupation, goals, preferences].contains { !$0.isEmpty }
    }

    func normalized() -> Self {
        PersonalProfile(name: name.trimmed, occupation: occupation.trimmed,
                        goals: goals.trimmed, preferences: preferences.trimmed)
    }
}

struct ModelSettings: Codable, Equatable {
    var endpoint = "https://api.openai.com/v1/chat/completions"
    var model = "gpt-4o-mini"

    func url() throws -> URL {
        guard let parts = URLComponents(string: endpoint.trimmed),
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.fragment == nil,
              let result = parts.url else { throw ModelError.invalidEndpoint }
        let loopback = ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host.lowercased())
        guard parts.scheme?.lowercased() == "https" || (loopback && parts.scheme == "http") else {
            throw ModelError.invalidEndpoint
        }
        return result
    }

    var serviceName: String { (try? url().host) ?? "模型服务" }
}

// 服务商预设：小白只需选择服务商、粘贴 API Key，接口地址与模型自动填好。
// 地址与模型名以各平台官方文档为准（DeepSeek 2026-11 核实：api.deepseek.com/chat/completions，
// 现行模型 deepseek-v4-flash；deepseek-chat 将于 2026-07-24 弃用，不作为预设）。
struct ServicePreset: Identifiable, Equatable {
    let id: String
    let name: String
    let endpoint: String
    let model: String
    let keyHint: String
    let keyURL: String?

    static let all: [ServicePreset] = [
        ServicePreset(id: "deepseek", name: "DeepSeek",
                      endpoint: "https://api.deepseek.com/chat/completions",
                      model: "deepseek-v4-flash",
                      keyHint: "在 DeepSeek 开放平台创建 API Key",
                      keyURL: "https://platform.deepseek.com/api_keys"),
        ServicePreset(id: "openai", name: "OpenAI",
                      endpoint: "https://api.openai.com/v1/chat/completions",
                      model: "gpt-4o-mini",
                      keyHint: "在 OpenAI 平台创建 API Key",
                      keyURL: "https://platform.openai.com/api-keys"),
        ServicePreset(id: "kimi", name: "Kimi 月之暗面",
                      endpoint: "https://api.moonshot.cn/v1/chat/completions",
                      model: "moonshot-v1-8k",
                      keyHint: "在月之暗面开放平台创建 API Key",
                      keyURL: "https://platform.moonshot.cn/console/api-keys"),
        ServicePreset(id: "zhipu", name: "智谱 GLM",
                      endpoint: "https://open.bigmodel.cn/api/paas/v4/chat/completions",
                      model: "glm-4-flash",
                      keyHint: "在智谱开放平台创建 API Key",
                      keyURL: "https://open.bigmodel.cn/usercenter/apikeys"),
        ServicePreset(id: "ollama", name: "本机 Ollama",
                      endpoint: "http://127.0.0.1:11434/v1/chat/completions",
                      model: "qwen2.5:7b",
                      keyHint: "本机离线运行，无需 API Key（需先安装并启动 Ollama）",
                      keyURL: nil),
    ]
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

enum ModelError: LocalizedError {
    case invalidEndpoint, missingModel, missingKey, keychain(OSStatus), rejected(Int), invalidResponse, noValidPlan, profileRead

    var errorDescription: String? {
        switch self {
        case .invalidEndpoint: "请输入完整的 HTTPS 接口地址，例如 https://api.openai.com/v1/chat/completions。"
        case .missingModel: "请填写模型名称。"
        case .missingKey: "请先在「个人信息」里保存此接口的 API Key。"
        case .keychain(let status): "无法访问 macOS 钥匙串（\(status)）。"
        case .rejected(401), .rejected(403): "服务拒绝了这把 API Key。请检查密钥和模型权限。"
        case .rejected(404): "接口或模型不存在。请核对完整接口地址及模型名称。"
        case .rejected(429): "模型服务限制了请求频率或账户额度。请稍后重试或检查额度。"
        case .rejected(let status): "模型请求失败（HTTP \(status)）。请核对个人信息中的模型设置。"
        case .invalidResponse: "模型返回的格式无法读取。请重试或换一个模型。"
        case .noValidPlan: "模型没给出所选日期内可用的日程。请补充计划细节后重试。"
        case .profileRead: "无法读取本机个人信息文件，原文件已保留。"
        }
    }
}

// 已接入的服务账号：可保存多家服务商，各自管理密钥，随时切换当前使用。
struct ServiceAccount: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var endpoint: String
    var model: String
}

// API 密钥存储：从 macOS 钥匙串迁移到应用自己的数据文件。
// 原因：app 是 ad-hoc 签名，每次重新编译指纹都会变，钥匙串里"始终允许"的授权
// 绑定到旧指纹上而失效，导致每次访问 API 都弹系统授权框。
// 改为本地文件（仅当前用户可读、权限 600），彻底不经过钥匙串，永不弹窗。
struct CredentialVault {
    private struct Store: Codable {
        var keys: [String: String] = [:]   // endpoint 绝对地址 → 密钥
    }

    private var file: URL {
        Ledger.storage.deletingLastPathComponent().appendingPathComponent("credentials.json")
    }

    // 进程内只读一次盘：个人信息页每重绘一次，就会对每个已接入服务调用一次 hasKey。
    // 若每次都 Data(contentsOf:) + JSON 解码，切页签、改账目都会白等磁盘。
    // 本 App 单实例运行，所有写入都走 writeStore（它会同步更新缓存），不会过期。
    private static var cachedStore: Store?

    private func readStore() -> Store {
        if let cached = Self.cachedStore { return cached }
        let store: Store
        if let data = try? Data(contentsOf: file),
           let decoded = try? JSONDecoder().decode(Store.self, from: data) {
            store = decoded
        } else {
            store = Store()
        }
        Self.cachedStore = store
        return store
    }

    private func writeStore(_ store: Store) throws {
        let dir = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(store)
        guard FileManager.default.createFile(atPath: file.path, contents: data) else {
            throw ModelError.keychain(errSecIO)
        }
        // 仅本人可读写，防止同机其他用户读到密钥
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        Self.cachedStore = store
    }

    func exists(for endpoint: URL) -> Bool {
        readStore().keys[endpoint.absoluteString] != nil
    }

    func read(for endpoint: URL) throws -> String {
        guard let secret = readStore().keys[endpoint.absoluteString], !secret.isEmpty else {
            throw ModelError.missingKey
        }
        return secret
    }

    func save(_ secret: String, for endpoint: URL) throws {
        var store = readStore()
        store.keys[endpoint.absoluteString] = secret.trimmed
        try writeStore(store)
    }

    func remove(for endpoint: URL) throws {
        var store = readStore()
        store.keys.removeValue(forKey: endpoint.absoluteString)
        try writeStore(store)
    }

    /// 一次性迁移：把旧钥匙串里的密钥搬到应用本地文件。
    /// 仅当本地没有该 endpoint 的密钥时才尝试；成功后以后都不再访问钥匙串。
    /// 返回是否迁移成功（需要用户授权一次钥匙串访问）。
    @discardableResult
    func migrateFromKeychainIfNeeded(for endpoint: URL) -> Bool {
        guard readStore().keys[endpoint.absoluteString] == nil else { return true }
        // 先只列账号（kSecReturnData 与 kSecMatchLimitAll 不能共用，否则报 -50），
        // 再逐条按账号读密钥。按 host 匹配，兼容历史上存过的不同 endpoint 写法。
        let listQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.local.calendarledger.model",
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(listQuery as CFDictionary, &result) == errSecSuccess,
              let items = result as? [[String: Any]] else { return false }
        let host = endpoint.host?.lowercased() ?? ""
        // 优先精确匹配当前 endpoint，其次按 host 模糊匹配
        let candidates = items.compactMap { item -> String? in
            item[kSecAttrAccount as String] as? String
        }.sorted { a, b in
            (a == endpoint.absoluteString ? 0 : 1) < (b == endpoint.absoluteString ? 0 : 1)
        }
        for account in candidates {
            let accountHost = (URLComponents(string: account)?.host ?? "").lowercased()
            guard account == endpoint.absoluteString ||
                  (!host.isEmpty && (accountHost.contains(host) || host.contains(accountHost))) else { continue }
            let readQuery: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "com.local.calendarledger.model",
                kSecAttrAccount as String: account,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne
            ]
            var dataResult: CFTypeRef?
            guard SecItemCopyMatching(readQuery as CFDictionary, &dataResult) == errSecSuccess,
                  let bytes = dataResult as? Data,
                  let secret = String(data: bytes, encoding: .utf8), !secret.isEmpty else { continue }
            var store = readStore()
            store.keys[endpoint.absoluteString] = secret
            try? writeStore(store)
            return true
        }
        return false
    }
}

final class ProfileStore: ObservableObject {
    private struct Document: Codable {
        var profile = PersonalProfile()
        var model = ModelSettings()
        var services: [ServiceAccount] = []
        var activeServiceID: UUID?

        enum CodingKeys: String, CodingKey { case profile, model, services, activeServiceID }

        init() {}

        // 旧版 profile.json 没有 services 字段——缺失时按空列表处理，保证老数据可读
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            profile = try container.decodeIfPresent(PersonalProfile.self, forKey: .profile) ?? PersonalProfile()
            model = try container.decodeIfPresent(ModelSettings.self, forKey: .model) ?? ModelSettings()
            services = try container.decodeIfPresent([ServiceAccount].self, forKey: .services) ?? []
            activeServiceID = try container.decodeIfPresent(UUID.self, forKey: .activeServiceID)
        }
    }

    @Published private var document = Document()
    private let file: URL
    private let vault = CredentialVault()
    private(set) var loadError: String?

    var profile: PersonalProfile { document.profile }

    var services: [ServiceAccount] { document.services }
    var activeServiceID: UUID? { document.activeServiceID }

    // 当前生效的模型设置：取激活的服务；无服务列表时回退到旧字段（兼容旧数据）
    var model: ModelSettings {
        if let id = document.activeServiceID,
           let active = document.services.first(where: { $0.id == id }) {
            return ModelSettings(endpoint: active.endpoint, model: active.model)
        }
        return document.model
    }

    init(file: URL = Ledger.storage.deletingLastPathComponent().appendingPathComponent("profile.json")) {
        self.file = file
        do {
            document = try JSONDecoder().decode(Document.self, from: Data(contentsOf: file))
            migrateLegacyIfNeeded()
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            // New profiles start empty.
        } catch {
            loadError = ModelError.profileRead.localizedDescription
        }
    }

    // 旧版单接口且已存密钥 → 迁移为服务列表第一条
    private func migrateLegacyIfNeeded() {
        guard document.services.isEmpty,
              let url = try? document.model.url(),
              vault.exists(for: url) else { return }
        let legacy = ServiceAccount(name: url.host ?? "自定义服务",
                                    endpoint: url.absoluteString, model: document.model.model)
        document.services.append(legacy)
        document.activeServiceID = legacy.id
        try? persist(document)
    }

    func save(profile: PersonalProfile) throws {
        var updated = document
        updated.profile = profile.normalized()
        try persist(updated)
    }

    // 兼容旧流程与自测：保存单一模型设置 → 写入服务列表（无列表则新建并激活）
    func save(model settings: ModelSettings, key: String) throws {
        guard loadError == nil else { throw ModelError.profileRead }
        let url = try settings.url()
        guard !settings.model.trimmed.isEmpty else { throw ModelError.missingModel }
        if !key.trimmed.isEmpty { try vault.save(key.trimmed, for: url) }
        let normalized = ModelSettings(endpoint: url.absoluteString, model: settings.model.trimmed)
        if document.services.isEmpty {
            let service = ServiceAccount(name: url.host ?? "自定义服务",
                                         endpoint: url.absoluteString, model: normalized.model)
            document.services.append(service)
            document.activeServiceID = service.id
        } else if let id = document.activeServiceID,
                  let index = document.services.firstIndex(where: { $0.id == id }) {
            document.services[index].endpoint = normalized.endpoint
            document.services[index].model = normalized.model
        } else if let first = document.services.first {
            document.services[0].endpoint = normalized.endpoint
            document.services[0].model = normalized.model
            document.activeServiceID = first.id
        }
        document.model = normalized
        try persist(document)
    }

    @discardableResult
    func addService(name: String, settings: ModelSettings, key: String, activate: Bool) throws -> ServiceAccount {
        guard loadError == nil else { throw ModelError.profileRead }
        let url = try settings.url()
        guard !settings.model.trimmed.isEmpty else { throw ModelError.missingModel }
        if !key.trimmed.isEmpty { try vault.save(key.trimmed, for: url) }
        let service = ServiceAccount(name: name.trimmed.isEmpty ? (url.host ?? "自定义服务") : name.trimmed,
                                     endpoint: url.absoluteString, model: settings.model.trimmed)
        document.services.append(service)
        if document.activeServiceID == nil || activate { document.activeServiceID = service.id }
        try persist(document)
        return service
    }

    func updateService(_ updated: ServiceAccount, previousEndpoint: String? = nil, key: String) throws {
        guard loadError == nil else { throw ModelError.profileRead }
        let settings = ModelSettings(endpoint: updated.endpoint, model: updated.model)
        let url = try settings.url()
        guard !settings.model.trimmed.isEmpty else { throw ModelError.missingModel }
        if let previous = previousEndpoint, let previousURL = URLComponents(string: previous)?.url, previousURL != url {
            try? vault.remove(for: previousURL) // 接口地址变了，旧密钥一并清理
        }
        if !key.trimmed.isEmpty { try vault.save(key.trimmed, for: url) }
        guard let index = document.services.firstIndex(where: { $0.id == updated.id }) else { return }
        let name = updated.name.trimmed.isEmpty ? (url.host ?? "自定义服务") : updated.name.trimmed
        document.services[index] = ServiceAccount(id: updated.id, name: name,
                                                  endpoint: url.absoluteString, model: updated.model.trimmed)
        try persist(document)
    }

    func removeService(_ id: UUID) throws {
        guard loadError == nil else { throw ModelError.profileRead }
        guard let service = document.services.first(where: { $0.id == id }) else { return }
        if let url = URLComponents(string: service.endpoint)?.url { try? vault.remove(for: url) }
        document.services.removeAll { $0.id == id }
        if document.activeServiceID == id { document.activeServiceID = document.services.first?.id }
        try persist(document)
    }

    func setActiveService(_ id: UUID) throws {
        guard loadError == nil else { throw ModelError.profileRead }
        guard document.services.contains(where: { $0.id == id }) else { return }
        document.activeServiceID = id
        try persist(document)
    }

    /// 启动时把旧钥匙串里的密钥一次性搬到应用本地文件。
    /// 迁移成功后所有 API 调用都读本地，不再触发系统钥匙串授权框。
    func migrateKeysToLocal() {
        for service in document.services {
            guard let url = URLComponents(string: service.endpoint)?.url,
                  !vault.exists(for: url) else { continue }
            vault.migrateFromKeychainIfNeeded(for: url)
        }
    }

    func hasKey(for settings: ModelSettings) -> Bool {
        guard let url = try? settings.url() else { return false }
        return vault.exists(for: url)
    }

    func removeKey(for settings: ModelSettings) throws {
        try vault.remove(for: settings.url())
    }

    func connection(for settings: ModelSettings? = nil, draftKey: String = "") throws -> ModelClient.Connection {
        let settings = settings ?? model
        let url = try settings.url()
        guard !settings.model.trimmed.isEmpty else { throw ModelError.missingModel }
        let key: String
        do {
            key = try draftKey.trimmed.isEmpty ? vault.read(for: url) : draftKey.trimmed
        } catch ModelError.missingKey {
            // 本机回环服务（如 Ollama）无需 API Key，放行空密钥
            let host = url.host?.lowercased() ?? ""
            let loopback = ["localhost", "127.0.0.1", "::1"].contains(host)
            guard loopback else { throw ModelError.missingKey }
            key = ""
        }
        return ModelClient.Connection(url: url, model: settings.model.trimmed, key: key)
    }

    private func persist(_ updated: Document) throws {
        guard loadError == nil else { throw ModelError.profileRead }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(updated).write(to: file, options: .atomic)
        document = updated
    }
}

private final class ModelSessionDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct ModelClient {
    struct Connection {
        let url: URL
        let model: String
        let key: String
    }

    private struct Message: Codable {
        let role: String
        let content: String
    }

    private struct Payload: Encodable {
        let model: String
        let messages: [Message]
    }

    private struct Reply: Decodable {
        struct Choice: Decodable {
            struct Content: Decodable { let content: String? }
            let message: Content
        }
        let choices: [Choice]
    }

    private static let directSession = URLSession(configuration: .ephemeral,
                                                   delegate: ModelSessionDelegate(), delegateQueue: nil)
    var session = ModelClient.directSession

    func complete(_ connection: Connection, instructions: String, input: String) async throws -> String {
        var request = URLRequest(url: connection.url)
        request.httpMethod = "POST"
        request.timeoutInterval = 85
        request.setValue("Bearer \(connection.key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Payload(model: connection.model, messages: [
            Message(role: "system", content: instructions), Message(role: "user", content: input)
        ]))
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ModelError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw ModelError.rejected(http.statusCode) }
        guard data.count < 2_000_000,
              let reply = try? JSONDecoder().decode(Reply.self, from: data),
              let text = reply.choices.first?.message.content?.trimmed, !text.isEmpty else {
            throw ModelError.invalidResponse
        }
        return text
    }
}

func modelInput<T: Encodable>(_ data: T) throws -> String {
    String(decoding: try JSONEncoder().encode(data), as: UTF8.self)
}
