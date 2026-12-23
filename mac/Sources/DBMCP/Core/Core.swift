import CDbMcp
import Foundation

struct CoreError: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

extension Notification.Name {
    static let coreEvent = Notification.Name("DBMCPCoreEvent")
}

private func onCoreEvent(_ raw: UnsafePointer<CChar>?) {
    guard let raw else { return }
    let name = String(cString: raw)
    DispatchQueue.main.async {
        NotificationCenter.default.post(name: .coreEvent, object: name)
    }
}

enum Core {
    private static let queue = DispatchQueue(label: "dbmcp.core", attributes: .concurrent)

    static var dataDirectory: URL {
        if let custom = UserDefaults.standard.string(forKey: "dataDir"), !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("com.narahman.dbmcp", isDirectory: true)
    }

    static func start() -> String? {
        guard let err = dbmcp_start(dataDirectory.path, onCoreEvent) else { return nil }
        defer { dbmcp_free(err) }
        return String(cString: err)
    }

    private struct Envelope<T: Decodable>: Decodable {
        var ok: T?
        var error: String?
    }

    private struct Empty: Encodable {}
    private struct Nothing: Decodable {}

    private static func raw(_ method: String, _ args: some Encodable) async throws -> Data {
        let json = String(data: try JSONEncoder().encode(args), encoding: .utf8) ?? "{}"
        return await withCheckedContinuation { cont in
            queue.async {
                let out = dbmcp_call(method, json)
                defer { dbmcp_free(out) }
                cont.resume(returning: out.map { Data(String(cString: $0).utf8) } ?? Data())
            }
        }
    }

    static func call<T: Decodable>(_ method: String, _ args: some Encodable = Empty()) async throws -> T {
        let env = try JSONDecoder().decode(Envelope<T>.self, from: try await raw(method, args))
        if let e = env.error { throw CoreError(message: e) }
        guard let v = env.ok else { throw CoreError(message: "Empty answer from core") }
        return v
    }

    static func run(_ method: String, _ args: some Encodable = Empty()) async throws {
        let env = try JSONDecoder().decode(Envelope<Nothing>.self, from: try await raw(method, args))
        if let e = env.error { throw CoreError(message: e) }
    }
}
