import Foundation

// 当前登录的号：邮箱和额度都来自 agy 的官方 statusLine（DESIGN §3、§8.3）。
// agy 以交互模式启动时，会把一份状态 JSON 通过 stdin 交给 statusLine 命令，
// 里面有 `email`（登录的账号）和 `quota`（每条额度的精确剩余比例和恢复时间）。
// 文档：https://antigravity.google/docs/cli/statusline/
//
// 为什么不用 `agy -p "/usage"`：它不给邮箱，只能假设"当前账号"没变；而且要 8–11 秒。
// statusLine 约 0.5 秒给出邮箱、约 3.5 秒给出额度，邮箱和额度在同一份数据里，归属一定对（2026-11-30 实测）。

public enum AgyStatusError: Error, Equatable, Sendable {
    /// agy 没有登录（正在等待登录）
    case notLoggedIn
    /// 等太久还没拿到邮箱 / 额度
    case timedOut
    /// 还没给出状态，agy 就退出了
    case exited
    /// agy 检查状态时报错（例如刷新过期 token 时网络或代理异常），附带它的原话
    case failed(String)
    /// agy 是登录着的（`agy login --status` 确认过），但这次启动一直没完成登录验证。
    /// 常见原因：保存的 token 过期后要联网刷新、确认身份，网络或代理不通（DESIGN §10.7）
    case authenticationStalled
    /// quota 里没有认识的额度（agy 可能改了格式）
    case unrecognized
}

/// agy 现在登录的账号，以及（需要时）它的额度。
public struct AgyStatus: Sendable, Equatable {
    /// 登录的邮箱（已转小写）
    public let email: String
    /// 只确认账号、不查额度时为 nil
    public let snapshot: QuotaSnapshot?

    public init(email: String, snapshot: QuotaSnapshot?) {
        self.email = email
        self.snapshot = snapshot
    }
}

/// 读取 agy 当前状态的接口。真实实现是 AgyStatusProbe；测试时用假的。
public protocol AgyStatusReading: Sendable {
    /// includeQuota 为 false 时只确认登录的是谁（约 0.5 秒），不等额度。
    /// 拿到数据就返回；agy 在后台正常退出（约 4 秒），用 waitUntilStopped() 等它退完。
    func read(includeQuota: Bool) async throws -> AgyStatus
    /// 只确认当前登录的邮箱（不查额度）。默认走 read(includeQuota: false)；
    /// 真实实现优先用 `agy login --status`（不启动交互式界面或 MCP、不写日志；
    /// access_token 过期时仍会联网校验/刷新凭据，校验失败时抛出错误而不误判为未登录）。
    func readCurrentEmail() async throws -> String
    /// 等之前启动的 agy 全部退出（以前的 AgySwitch 留下的也结束掉）。
    /// 再启动 agy 之前要等（比如切换账号：否则会把正在退出的它当成"agy 在运行"）
    func waitUntilStopped() async
    /// App 退出前调用：结束所有还开着的 agy（包括还在读数据的），等它们退完；之后不再启动新的。
    func stopAll() async
}

extension AgyStatusReading {
    public func readCurrentEmail() async throws -> String {
        try await read(includeQuota: false).email
    }
    /// 默认没有在后台退出的 agy（测试用的假 agy）
    public func waitUntilStopped() async {}
    public func stopAll() async {}
}

/// statusLine JSON 里用到的部分，以及怎么把它变成额度快照。
enum AgyStatusLine {
    struct Payload: Decodable {
        struct Bucket: Decodable {
            let remainingFraction: Double?
            let resetTime: String?
            /// 暂不适用（例如周额度用完后的 5 小时额度）。文档里写的是"可选"，实测还没见过
            let disabled: Bool?

            enum CodingKeys: String, CodingKey {
                case disabled
                case remainingFraction = "remaining_fraction"
                case resetTime = "reset_time"
            }
        }

        let email: String?
        /// "initializing"、"idle"、"authenticating"（等待登录）……
        let agentState: String?
        /// 刚启动时还是 null，约 3 秒后才有
        let quota: [String: Bucket]?

        enum CodingKeys: String, CodingKey {
            case email, quota
            case agentState = "agent_state"
        }

        /// 去掉空白、转小写；没有邮箱时为 nil
        var normalizedEmail: String? {
            let email = email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            return email.isEmpty ? nil : email
        }
    }

    /// statusLine 的额度编号 → 分组和类型。分组名用网页上的写法，两种来源的快照才能放在同一列显示。
    static let buckets: [(id: String, group: String, kind: QuotaWindowKind)] = [
        ("gemini-weekly", "Gemini Models", .weekly),
        ("gemini-5h", "Gemini Models", .fiveHour),
        ("3p-weekly", "Claude and GPT models", .weekly),
        ("3p-5h", "Claude and GPT models", .fiveHour),
    ]

    static func decode(_ data: Data) -> Payload? {
        try? JSONDecoder().decode(Payload.self, from: data)
    }

    /// 把 quota 变成分组。顺序和网页一致：Gemini 在前；每组先 weekly 再 5h。
    static func groups(from quota: [String: Payload.Bucket]) throws -> [QuotaGroup] {
        var groups: [QuotaGroup] = []
        for name in ["Gemini Models", "Claude and GPT models"] {
            let windows = buckets.filter { $0.group == name }.compactMap { bucket in
                quota[bucket.id].map { window(kind: bucket.kind, from: $0) }
            }
            if !windows.isEmpty {
                groups.append(QuotaGroup(name: name, windows: windows))
            }
        }
        guard !groups.isEmpty else { throw AgyStatusError.unrecognized }
        return groups
    }

    /// 一条额度。比例是精确值（不是四舍五入的百分比），所以可以直接按数字判断是否用完。
    static func window(kind: QuotaWindowKind, from bucket: Payload.Bucket) -> QuotaWindow {
        let status: QuotaWindow.Status
        if bucket.disabled == true {
            status = .notApplicable
        } else if let fraction = bucket.remainingFraction, fraction <= 0 {
            status = .exhausted
        } else {
            status = .available
        }
        return QuotaWindow(kind: kind, remainingFraction: bucket.remainingFraction, status: status,
                           detail: nil, reset: bucket.resetTime.flatMap(resetTime(from:)))
    }

    /// `1970-01-01T00:00:00Z` 表示"没有恢复时间"（还没用过），不能当真实时间。
    static func resetTime(from text: String) -> ResetTime? {
        guard let date = try? Date(text, strategy: .iso8601), date.timeIntervalSince1970 > 0 else { return nil }
        return ResetTime(date: date, precision: .exact)
    }
}
