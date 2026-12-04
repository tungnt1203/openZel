import CryptoKit
import Foundation
import OpenZelCore

/// Chạy lần lượt các việc đụng tới trạng thái MLS. Actor thôi chưa đủ,
/// vì việc khác có thể chen vào ở mỗi `await`.
actor SerialQueue {
    var last: Task<Void, Never>?

    func run<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let previous = last
        let task = Task { () async throws -> T in
            await previous?.value
            return try await work()
        }
        last = Task { _ = try? await task.value }
        return try await task.value
    }
}

/// Nối câu trả lời trên WebSocket với lời gửi đang chờ.
actor Pending {
    var waiting: [String: CheckedContinuation<Reply, Error>] = [:]

    struct Reply: Sendable { let conversationId: String; let seq: Int }

    func wait(_ id: String, send: @escaping @Sendable () async throws -> Void) async throws -> Reply {
        try await withCheckedThrowingContinuation { continuation in
            waiting[id] = continuation
            Task {
                do { try await send() } catch { self.resolve(id, .failure(APIError("offline"))) }
            }
            Task {
                try? await Task.sleep(for: .seconds(10))
                self.resolve(id, .failure(APIError("offline")))
            }
        }
    }

    func resolve(_ id: String, _ result: Result<Reply, Error>) {
        waiting.removeValue(forKey: id)?.resume(with: result)
    }

    func failAll() {
        for continuation in waiting.values { continuation.resume(throwing: APIError("offline")) }
        waiting = [:]
    }
}

struct Frame: Encodable {
    let type = "send"
    let to: String
    let client_msg_id: String
    let kind: String
    let epoch: UInt64
    let ciphertext: Data
    var group_info: Data?
    var welcome: Data?
}

struct ServerFrame: Decodable {
    let type: String
    let from: String?
    let group: String?
    let client_msg_id: String?
    let conversation_id: String?
    let seq: Int?
    let code: String?
}

let maxPins = 3
