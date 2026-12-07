import Foundation

// 本地数据：账号表和额度快照，存在 ~/Library/Application Support/AgySwitch/（DESIGN §5、§6）。
//
// 设计：AccountList / SnapshotList 是普通的值类型，改动都在内存里完成（mutating 方法），
// 什么时候存盘由调用方（App）决定。这样它们是纯逻辑，测试不需要碰文件。

// MARK: - 账号表

/// 账号表，按看板上的顺序排列（用户可以拖动调整）。存成 accounts.json：一个数组，每项 `{ "email", "tier" }`（DESIGN §6.2）。
public struct AccountList: Equatable, Sendable {
    public private(set) var accounts: [Account]

    public init(_ accounts: [Account] = []) {
        self.accounts = accounts
    }

    public func account(for email: String) -> Account? {
        accounts.first { $0.email == Self.normalize(email) }
    }

    /// 添加账号（第一次登录成功后调用）。邮箱统一成小写；已经在表里就不重复添加，返回 false。
    @discardableResult
    public mutating func add(email: String) -> Bool {
        let email = Self.normalize(email)
        guard account(for: email) == nil else { return false }
        accounts.append(Account(email: email))
        return true
    }

    public mutating func remove(email: String) {
        accounts.removeAll { $0.email == Self.normalize(email) }
    }

    /// 调整顺序（看板上拖动）。参数和 SwiftUI 的 onMove 一样：
    /// source 是要移动的行，destination 是"移动之前"的表里，插到第几行前面。
    public mutating func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        let moving = source.map { accounts[$0] }
        // 先拿掉要移动的行；destination 前面被拿掉了几行，插入位置就往前挪几行
        for index in source.reversed() {
            accounts.remove(at: index)
        }
        let insertAt = destination - source.count(in: 0..<destination)
        accounts.insert(contentsOf: moving, at: insertAt)
    }

    /// 用户手动设置等级（nil = 清除，回到"等级未知"）。
    public mutating func setTier(_ tier: Tier?, for email: String) {
        guard let index = accounts.firstIndex(where: { $0.email == Self.normalize(email) }) else { return }
        accounts[index].tier = tier
    }

    /// 用快照里识别出的等级补全：只在还没有等级时填入。用户设过的等级不覆盖。
    public mutating func fillTier(from snapshot: QuotaSnapshot) {
        guard let detected = snapshot.detectedTier, account(for: snapshot.email)?.tier == nil else { return }
        setTier(detected, for: snapshot.email)
    }

    /// 账号表里的等级和快照识别出的不一致（比如订阅等级变了）。界面据此提示，但不自动修改。
    public func tierMismatch(with snapshot: QuotaSnapshot) -> Bool {
        guard let detected = snapshot.detectedTier, let tier = account(for: snapshot.email)?.tier else { return false }
        return detected != tier
    }

    /// 邮箱不区分大小写，前后的空格也去掉
    static func normalize(_ email: String) -> String {
        email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

// 存盘格式就是一个数组，所以编码 / 解码都直接交给 [Account]
extension AccountList: Codable {
    public init(from decoder: any Decoder) throws {
        accounts = try [Account](from: decoder)
    }

    public func encode(to encoder: any Encoder) throws {
        try accounts.encode(to: encoder)
    }
}

// MARK: - 快照表

/// 每个账号最近一次的额度快照。存成 snapshots.json：一个数组，每个账号一条。
public struct SnapshotList: Equatable, Sendable {
    public private(set) var snapshots: [QuotaSnapshot]

    public init(_ snapshots: [QuotaSnapshot] = []) {
        self.snapshots = snapshots
    }

    public func latest(for email: String) -> QuotaSnapshot? {
        let email = AccountList.normalize(email)
        return snapshots.first { AccountList.normalize($0.email) == email }
    }

    /// 记录一次查询结果，替换该账号原来的那条。
    /// 如果它比已有的还旧（写入的先后顺序乱了），保留原来的。
    /// 页面没给的恢复时间，沿用原来那条里还没到的（`QuotaSnapshot.carryingResets`）。
    public mutating func record(_ snapshot: QuotaSnapshot) {
        let email = AccountList.normalize(snapshot.email)
        if let index = snapshots.firstIndex(where: { AccountList.normalize($0.email) == email }) {
            if snapshots[index].fetchedAt <= snapshot.fetchedAt {
                snapshots[index] = snapshot.carryingResets(from: snapshots[index])
            }
        } else {
            snapshots.append(snapshot)
        }
    }

    public mutating func remove(email: String) {
        let email = AccountList.normalize(email)
        snapshots.removeAll { AccountList.normalize($0.email) == email }
    }
}

extension SnapshotList: Codable {
    public init(from decoder: any Decoder) throws {
        snapshots = try [QuotaSnapshot](from: decoder)
    }

    public func encode(to encoder: any Encoder) throws {
        try snapshots.encode(to: encoder)
    }
}

// MARK: - JSON 文件

/// 把一个值存成 JSON 文件，或者从文件读回来。
public struct JSONFile<Value: Codable>: Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    /// 文件还不存在时返回 nil（第一次启动）。文件损坏时抛出错误：
    /// 不能当成"没有数据"，否则下一次保存会把用户原来的数据覆盖掉。
    public func load() throws -> Value? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Value.self, from: Data(contentsOf: url))
    }

    /// 保存。`.atomic`：先写到一个临时文件，写完再替换原文件，写到一半出错原文件也不会坏。
    public func save(_ value: Value) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        // 有换行缩进、键按字母排序：出问题时人也能直接打开看
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(value).write(to: url, options: .atomic)
    }

    /// 删除文件（没有就什么也不做）。之后 load() 返回 nil。
    public func remove() throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }
}

/// App 的数据文件夹和里面的文件。
public struct AppData: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// ~/Library/Application Support/AgySwitch/
    public static func standard() throws -> AppData {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: false)
        return AppData(directory: support.appendingPathComponent("AgySwitch", isDirectory: true))
    }

    public var accounts: JSONFile<AccountList> {
        JSONFile(url: directory.appendingPathComponent("accounts.json"))
    }

    public var snapshots: JSONFile<SnapshotList> {
        JSONFile(url: directory.appendingPathComponent("snapshots.json"))
    }

    public var current: JSONFile<CurrentAccount> {
        JSONFile(url: directory.appendingPathComponent("current.json"))
    }
}

/// agy 当前登录的账号（DESIGN §8.3）：通过本工具登录成功时记下；
/// App 启动时和用本地 agy 查额度时，按 agy 实际登录的邮箱更正。
public struct CurrentAccount: Codable, Equatable, Sendable {
    public let email: String
    /// 什么时候确认的（登录成功，或者发现 agy 换了号）
    public let since: Date

    public init(email: String, since: Date) {
        self.email = email
        self.since = since
    }
}
