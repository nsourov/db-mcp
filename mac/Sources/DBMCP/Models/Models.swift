import Foundation

enum Engine: String, Codable, CaseIterable, Identifiable {
    case postgres, mysql

    var id: String { rawValue }
    var label: String { self == .postgres ? "PostgreSQL" : "MySQL" }
    var short: String { self == .postgres ? "Pg" : "My" }
    var defaultPort: Int { self == .postgres ? 5432 : 3306 }
}

enum Mode: String, Codable, CaseIterable, Identifiable {
    case read, ask, allow

    var id: String { rawValue }

    var label: String {
        switch self {
        case .read: "Read only"
        case .ask: "Ask before writes"
        case .allow: "Allow writes"
        }
    }

    var help: String {
        switch self {
        case .read: "Agents can only read. Every write is blocked."
        case .ask: "Agents can read freely. Each write shows you a dry run and waits for your approval."
        case .allow: "Agents can write without asking. Use only for local or throwaway databases."
        }
    }

    var symbol: String {
        switch self {
        case .read: "lock.fill"
        case .ask: "hand.raised.fill"
        case .allow: "bolt.fill"
        }
    }
}

enum SslMode: String, Codable, CaseIterable, Identifiable {
    case disable, prefer, require

    var id: String { rawValue }

    var label: String {
        switch self {
        case .disable: "Off"
        case .prefer: "Use if available"
        case .require: "Required"
        }
    }
}

struct Connection: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var engine: Engine
    var host: String
    var port: Int
    var database: String
    var user: String
    var ssl: SslMode
    var mode: Mode
    var hasPassword: Bool?

    var address: String { "\(host):\(port)" }
}

struct ConnectionInput: Encodable {
    var id: String?
    var name: String
    var engine: Engine
    var host: String
    var port: Int
    var database: String
    var user: String
    var ssl: SslMode
    var mode: Mode
}

struct Overview: Codable {
    var connections: [Connection]
    var url: String
    var token: String
    var serverError: String?
}

enum Cell: Codable, Hashable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let b = try? c.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? c.decode(Double.self) {
            self = .number(n)
        } else if let s = try? c.decode(String.self) {
            self = .string(s)
        } else {
            self = .string("…")
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n): try c.encode(n)
        case .string(let s): try c.encode(s)
        }
    }

    var text: String {
        switch self {
        case .null: "NULL"
        case .bool(let b): b ? "true" : "false"
        case .number(let n):
            n.rounded() == n && abs(n) < 1e15 ? String(Int64(n)) : String(n)
        case .string(let s): s
        }
    }

    var isNull: Bool { self == .null }
}

struct DryRun: Codable, Hashable {
    var supported: Bool
    var needsNoTransaction: Bool
    var previewKind: String
    var rowsAffected: Int?
    var columns: [String]
    var before: [[Cell]]
    var after: [[Cell]?]?
    var truncated: Bool
    var note: String?
}

struct WriteRequest: Codable, Identifiable, Hashable {
    var id: String
    var agent: String
    var connectionId: String
    var connectionName: String
    var engine: String
    var sql: String
    var reason: String
    var dryRun: DryRun
    var createdAt: String

    var created: Date { parseTime(createdAt) }

    var hasNoWhere: Bool {
        let s = sql.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return (s.hasPrefix("update") || s.hasPrefix("delete")) && s.range(of: #"\bwhere\b"#, options: .regularExpression) == nil
    }
}

enum LogStatus: String, Codable {
    case ok, approved, rejected, blocked, error

    var label: String {
        switch self {
        case .ok: "Done"
        case .approved: "Approved"
        case .rejected: "Rejected"
        case .blocked: "Blocked"
        case .error: "Error"
        }
    }
}

struct LogEntry: Codable, Identifiable, Hashable {
    var time: String
    var agent: String
    var connection: String
    var tool: String
    var sql: String
    var status: LogStatus
    var result: String
    var seq: Int = 0

    enum CodingKeys: String, CodingKey {
        case time, agent, connection, tool, sql, status, result
    }

    var id: Int { seq }
    var date: Date { parseTime(time) }
    var isWrite: Bool { tool == "request_write" }
}

private let timeFormatter: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    return f
}()

func parseTime(_ s: String) -> Date {
    timeFormatter.date(from: s) ?? .distantPast
}
